local async = require("neotest.async")
local compat = require("neotest-nodejs.compat")
local discovery = require("neotest-nodejs.discovery")
local lib = require("neotest.lib")
local logger = require("neotest.logging")
local util = require("neotest-nodejs.util")
local node_util = require("neotest-nodejs.node-util")
local types = require("neotest.types")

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

local function read_node_test_events(data)
  local events = {}

  for line in data:gmatch("[^\r\n]+") do
    local ok, event = pcall(vim.json.decode, line, { luanil = { object = true } })

    if ok and event.type then
      table.insert(events, event)
    end
  end

  return events
end

local function node_error_message(err)
  if not err then
    return ""
  end

  if type(err) == "string" then
    return err
  end

  local cause = err.cause
  if type(cause) == "string" then
    return cause
  end

  if type(cause) == "table" then
    if cause.stack then
      return cause.stack
    end
    if cause.message then
      return cause.message
    end
  end

  return err.message or err.failureType or err.code or ""
end

local function node_result_file(file, target_file)
  if not target_file then
    return file
  end

  local real_target = compat.uv.fs_realpath(target_file)

  if real_target and vim.fs.normalize(file) == vim.fs.normalize(real_target) then
    return target_file
  end

  if vim.fs.normalize(file) == vim.fs.normalize(target_file) then
    return target_file
  end

  return file
end

local function node_event_key(file, target_file, active, nesting, name)
  local keyid = node_result_file(file, target_file)

  for index = 0, nesting - 1 do
    if active[index] then
      keyid = keyid .. "::" .. active[index]
    end
  end

  if name then
    keyid = keyid .. "::" .. name
  end

  return keyid
end

local function node_active_key(file, target_file, active, nesting)
  if not active[nesting] then
    return
  end

  local keyid = node_result_file(file, target_file)

  for index = 0, nesting do
    if active[index] then
      keyid = keyid .. "::" .. active[index]
    end
  end

  return keyid
end

local function add_message(messages, key, message)
  if not key or not message or message == "" then
    return
  end

  messages[key] = messages[key] or {}
  table.insert(messages[key], message)
end

local function node_event_message(kind, data)
  local message = data.message

  if not message or message == "" then
    return
  end

  return ("[%s] %s"):format(kind, message:gsub("%s+$", ""))
end

local function append_result_messages(result, messages)
  if not messages or #messages == 0 then
    return
  end

  result.short = result.short .. "\n\nNode test output:\n" .. table.concat(messages, "\n")
end

local function parsed_node_events_to_results(events, consoleOut, target_file)
  local tests = {}
  local active = {}
  local result_files = {}
  local messages_by_key = {}
  local messages_by_file = {}

  for _, event in ipairs(events) do
    local data = event.data or {}
    local details = data.details or {}
    local nesting = data.nesting or 0

    if event.type == "test:start" then
      active[nesting] = data.name
      for index = nesting + 1, #active do
        active[index] = nil
      end
    elseif
      (event.type == "test:pass" or event.type == "test:fail")
      and details.type == "test"
      and data.file
      and data.name ~= data.file
    then
      local result_file = node_result_file(data.file, target_file)
      local keyid = node_event_key(data.file, target_file, active, nesting, data.name)

      local status = event.type == "test:fail" and ResultStatus.failed or ResultStatus.passed

      if data.skip or data.todo or details.skip or details.todo then
        status = ResultStatus.skipped
      end

      tests[keyid] = {
        status = status,
        short = data.name .. ": " .. status,
        output = consoleOut,
        location = {
          line = data.line,
          column = data.column,
        },
      }
      result_files[keyid] = result_file

      if event.type == "test:fail" then
        local msg = node_error_message(details.error)
        tests[keyid].short = tests[keyid].short .. "\n" .. msg
        tests[keyid].errors = {
          {
            line = (data.line or 1) - 1,
            column = (data.column or 1) - 1,
            message = msg,
          },
        }
      end
    elseif event.type == "test:diagnostic" then
      local message = node_event_message("diagnostic", data)
      local keyid = data.file and node_active_key(data.file, target_file, active, nesting)

      if keyid then
        add_message(messages_by_key, keyid, message)
      elseif data.file then
        add_message(messages_by_file, node_result_file(data.file, target_file), message)
      end
    elseif event.type == "test:stdout" or event.type == "test:stderr" then
      local kind = event.type == "test:stdout" and "stdout" or "stderr"
      local message = node_event_message(kind, data)
      local keyid = data.file and node_active_key(data.file, target_file, active, nesting)

      if keyid then
        add_message(messages_by_key, keyid, message)
      elseif data.file then
        add_message(messages_by_file, node_result_file(data.file, target_file), message)
      end
    end
  end

  for keyid, result in pairs(tests) do
    local messages = {}

    for _, message in ipairs(messages_by_key[keyid] or {}) do
      table.insert(messages, message)
    end

    for _, message in ipairs(messages_by_file[result_files[keyid]] or {}) do
      table.insert(messages, message)
    end

    append_result_messages(result, messages)
  end

  return tests
end

local function parsed_output_to_results(data, consoleOut, target_file)
  return parsed_node_events_to_results(read_node_test_events(data), consoleOut, target_file)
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

  return {
    command = command,
    cwd = cwd,
    context = {
      results_path = results_path,
      file = target.file,
      stop_stream = stop_stream,
    },
    stream = function()
      return function()
        local new_results = stream_data()

        if new_results == "" then
          return {}
        end

        return parsed_output_to_results(new_results, nil, target.file)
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
  spec.context.stop_stream()

  local output_file = spec.context.results_path

  local success, data = pcall(lib.files.read, output_file)

  if not success then
    logger.error("No test output file found ", output_file)
    return {}
  end

  local parsed = parsed_output_to_results(data, result.output, spec.context.file)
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
