local async = require("neotest.async")
local compat = require("neotest-nodejs.compat")
local discovery = require("neotest-nodejs.discovery")
local lib = require("neotest.lib")
local logger = require("neotest.logging")
local util = require("neotest-nodejs.util")
local node_util = require("neotest-nodejs.node-util")
local types = require("neotest.types")

local node_results = require("neotest-nodejs.results")
local ResultStatus = types.ResultStatus

---@class neotest-nodejs.NodeArgumentContext
---@field reporterPath string
---@field resultsPath string
---@field testNamePattern string

---@alias neotest-nodejs.NodeCommand string | string[]

---@class neotest.NodejsOptions
---@field nodeCommand? neotest-nodejs.NodeCommand | fun(path: string): neotest-nodejs.NodeCommand
---@field nodeArguments? fun(defaultArguments: string[], nodeArgsContext: neotest-nodejs.NodeArgumentContext): string[]
---@field env? table<string, string> | fun(specEnv: table<string, string>): table<string, string>
---@field cwd? string | fun(path: string): string?
---@field strategy_config? table<string, unknown> | fun(default_config: table<string, unknown>, args: neotest-nodejs.RunArgs): table<string, unknown>
---@field isTestFile? async fun(file_path: string?): boolean

---@class neotest-nodejs.RunArgs : neotest.RunArgs
---@field nodeCommand? neotest-nodejs.NodeCommand
---@field cwd? string
---@field env? table<string, string>

---@class neotest-nodejs.ResolvedOptions
---@field getNodeCommand fun(path: string): neotest-nodejs.NodeCommand
---@field getNodeArguments fun(defaultArguments: string[], context: neotest-nodejs.NodeArgumentContext): string[]
---@field getCwd fun(path: string): string?
---@field getStrategyConfig fun(default_config: table<string, unknown>, args: neotest-nodejs.RunArgs): table<string, unknown>
---@field getEnv fun(specEnv: table<string, string>): table<string, string>
---@field isTestFile async fun(file_path: string?): boolean

local M = {}

local function has_project_marker(directory)
  local package = compat.uv.fs_stat(vim.fs.joinpath(directory, "package.json"))
  if package and package.type == "file" then
    return true
  end

  local git = vim.fs.joinpath(directory, ".git")
  local marker = compat.uv.fs_stat(git)
  return marker ~= nil
    and (
      marker.type == "file"
      or (marker.type == "directory" and lib.files.exists(vim.fs.joinpath(git, "HEAD")))
    )
end

---@async
---@param path string
---@return string?
local function root(path)
  local absolute_path = vim.fs.normalize(async.fn.fnamemodify(path, ":p"))
  if has_project_marker(absolute_path) then
    return absolute_path
  end
  for parent in vim.fs.parents(absolute_path) do
    if has_project_marker(parent) then
      return parent
    end
  end
end

local reporter_path =
  util.path.join(debug.getinfo(1, "S").source:sub(2):match("(.*/)"), "reporter.cjs")

local function filter_dir(name)
  return name ~= "node_modules" and not vim.startswith(name, ".")
end

local function get_default_strategy_config(strategy, command, cwd)
  local config = {
    dap = function()
      return {
        name = "Debug Node.js Tests",
        type = "pwa-node",
        request = "launch",
        args = { unpack(command, 2) },
        runtimeExecutable = command[1],
        console = "integratedTerminal",
        internalConsoleOptions = "neverOpen",
        rootPath = "${workspaceFolder}",
        cwd = cwd or "${workspaceFolder}",
      }
    end,
  }
  if config[strategy] then
    return config[strategy]()
  end
end

local function default_env()
  return {}
end

---@param path string
---@return string|nil
local function getCwd(path)
  return nil
end

local function getStrategyConfig(default_strategy_config, args)
  return default_strategy_config
end

---@class neotest-nodejs.RunTarget
---@field file string
---@field name_pattern string

---@param tree neotest.Tree
---@return neotest-nodejs.RunTarget?
local function run_target(tree)
  local position = tree:data()
  if position.type == types.PositionType.dir then
    -- Neotest delegates a directory run to the file positions it discovered.
    return
  elseif position.type == types.PositionType.file then
    return { file = position.path, name_pattern = ".*" }
  end

  local target = tree
  for parent in tree:iter_parents() do
    if parent:data().type == types.PositionType.test then
      -- A test callback has to run before Node can see any of its subtests.
      target = parent
    end
  end
  if target ~= tree then
    lib.notify(
      ('Running "%s" and its subtests for "%s"'):format(target:data().name, position.name),
      vim.log.levels.INFO
    )
  end

  local names = { target:data().name }
  for parent in target:iter_parents() do
    local ancestor = parent:data()
    if ancestor.type == types.PositionType.file then
      break
    end
    table.insert(names, 1, ancestor.name)
  end

  -- Matching the suite itself runs its children, including dynamically named tests.
  return {
    file = position.path,
    name_pattern = "^" .. util.escapeTestPattern(table.concat(names, " ")) .. "$",
  }
end

---@param value any
---@return string? error_message
local function argument_list_error(value)
  if not compat.tbl_islist(value) then
    return ("must be a list, got '%s'"):format(type(value))
  end
  for i, argument in ipairs(value) do
    if type(argument) ~= "string" then
      return ("must be strings, got '%s' at index %d"):format(type(argument), i)
    end
  end
end

---@async
---@param value neotest-nodejs.NodeCommand
---@return string[]?
local function command_argv(value)
  local argv = value
  if type(value) == "string" then
    if value:find("%s") and async.fn.executable(value) == 1 then
      argv = { value }
    else
      argv = vim.split(value, "%s+", { trimempty = true })
    end
  end
  local validation_error = argument_list_error(argv)
  if not validation_error and (not argv[1] or argv[1] == "") then
    validation_error = "must start with a non-empty executable"
  end
  if validation_error then
    vim.notify("Node command " .. validation_error, vim.log.levels.ERROR)
    return
  end
  ---@cast argv string[]
  return vim.list_extend({}, argv)
end

---@class neotest-nodejs.RunContext
---@field results_path string
---@field file string
---@field positions neotest-nodejs.PositionIndex
---@field stop_stream fun()

---@param adapter_config neotest-nodejs.ResolvedOptions
---@param args neotest-nodejs.RunArgs
---@return neotest.RunSpec | nil
local function build_spec(adapter_config, args)
  local target = args.tree and run_target(args.tree)
  if not target then
    return
  end

  local binary = args.nodeCommand or adapter_config.getNodeCommand(target.file)
  local command = command_argv(binary)
  if not command then
    return
  end

  ---@type string
  local results_path = async.fn.tempname() .. ".json"

  local nodeArgsContext = {
    reporterPath = reporter_path,
    resultsPath = results_path,
    testNamePattern = target.name_pattern,
  }

  local options = adapter_config.getNodeArguments(
    node_util.getNodeDefaultArguments(nodeArgsContext),
    nodeArgsContext
  )

  local option_error = argument_list_error(options)
  if option_error then
    vim.notify("Node arguments " .. option_error, vim.log.levels.ERROR)
    options = node_util.getNodeDefaultArguments(nodeArgsContext)
  end
  vim.list_extend(command, options)

  if args.extra_args ~= nil then
    local extra_error = argument_list_error(args.extra_args)
    if extra_error then
      vim.notify("Extra arguments " .. extra_error, vim.log.levels.ERROR)
    else
      vim.list_extend(command, args.extra_args)
    end
  end

  local file_path = vim.fs.normalize(async.fn.fnamemodify(target.file, ":p"))
  table.insert(command, file_path)

  local cwd = args.cwd
    or adapter_config.getCwd(target.file)
    or root(file_path)
    or vim.fs.dirname(file_path)

  local run_env = args.env or {}
  local env = vim.tbl_extend("force", adapter_config.getEnv(vim.deepcopy(run_env)), run_env)

  -- Creating empty file for streaming results
  lib.files.write(results_path, "")
  local stream_data, stop_stream = util.stream(results_path)

  ---@type neotest-nodejs.RunContext
  local context = {
    results_path = results_path,
    file = target.file,
    positions = node_results.index(args.tree, file_path),
    stop_stream = stop_stream,
  }
  return {
    command = command,
    cwd = cwd,
    context = context,
    stream = function()
      return function()
        local new_results = stream_data()

        if new_results == "" then
          return {}
        end

        local parsed = node_results.parse(new_results, context.positions)
        return parsed
      end
    end,
    strategy = adapter_config.getStrategyConfig(
      get_default_strategy_config(args.strategy, command, cwd) or {},
      args
    ),
    env = env,
  }
end

---@async
---@param spec neotest.RunSpec
---@param result neotest.StrategyResult
---@param tree neotest.Tree
---@return table<string, neotest.Result>
local function results(spec, result, tree)
  local context = spec.context --[[@as neotest-nodejs.RunContext]]
  context.stop_stream()

  local output_file = context.results_path

  local success, data = pcall(lib.files.read, output_file)

  if not success then
    logger.error("No test output file found ", output_file)
    return {}
  end

  local parsed = node_results.parse(data, context.positions, result.output)
  if result.code == 0 then
    local position = tree:data()
    if position.type == types.PositionType.test and not parsed[position.id] then
      local message = ('Node.js did not report a result for "%s"'):format(position.name)
      parsed[position.id] = {
        status = ResultStatus.failed,
        short = message,
        output = result.output,
        errors = { { message = message } },
      }
    end
  end
  return parsed
end

---@generic T
---@param value T | fun(...: any): T
---@param default fun(...: any): T
---@param reject_value boolean?
---@return fun(...: any): T
local function resolve_config_option(value, default, reject_value)
  if util.is_callable(value) then
    return value
  elseif value and not reject_value then
    return function()
      return value
    end
  end

  return default
end

---@param opts? neotest.NodejsOptions
---@return neotest.Adapter
local function create_adapter(opts)
  opts = opts or {}

  ---@type neotest-nodejs.ResolvedOptions
  local adapter_config = {
    getNodeCommand = resolve_config_option(opts.nodeCommand, node_util.getNodeCommand),
    getNodeArguments = resolve_config_option(opts.nodeArguments, node_util.getNodeArguments, true),
    getCwd = resolve_config_option(opts.cwd, getCwd),
    getStrategyConfig = resolve_config_option(opts.strategy_config, getStrategyConfig),
    getEnv = resolve_config_option(opts.env, default_env),
    isTestFile = resolve_config_option(opts.isTestFile, node_util.defaultIsTestFile, true),
  }

  ---@type neotest.Adapter
  local adapter = {
    name = "neotest-nodejs",
    root = root,
    filter_dir = filter_dir,
    discover_positions = discovery.discover_positions,
    results = results,
  }

  function adapter.is_test_file(file_path)
    return adapter_config.isTestFile(file_path)
  end

  function adapter.build_spec(args)
    ---@cast args neotest-nodejs.RunArgs
    return build_spec(adapter_config, args)
  end

  return adapter
end

setmetatable(M, {
  __call = function(_, opts)
    return create_adapter(opts)
  end,
})

return M
