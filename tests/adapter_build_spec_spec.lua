describe("adapter.build_spec", function()
  local async = require("nio").tests
  local stub = require("luassert.stub")
  local Tree = require("neotest.types").Tree
  local node_util = require("neotest-nodejs.node-util")
  local util = require("neotest-nodejs.util")
  local test_utils = require("neotest-nodejs.test-utils")

  test_utils.prepare_vim_treesitter()

  require("neotest-nodejs-assertions")

  before_each(function()
    assert:set_parameter("TableFormatLevel", 10)
    stub(vim, "notify")
  end)

  after_each(function()
    ---@diagnostic disable-next-line: undefined-field
    vim.notify:revert()
  end)

  async.it("builds command for file test", function()
    local adapter = require("neotest-nodejs")({ nodeCommand = "node" })
    local path = "./node-test-fixture/test/calculator.test.js"
    local positions = adapter.discover_positions(path):to_list()
    local tree = Tree.from_list(positions, function(pos)
      return pos.id
    end)
    local spec = adapter.build_spec({ tree = tree })

    assert.is.truthy(spec)
    assert.are.equal(
      vim.fs.normalize(vim.fn.fnamemodify("node-test-fixture", ":p")):gsub("/$", ""),
      spec.cwd
    )
    local command = spec.command

    assert.is.truthy(command)
    assert.contains(command, "node")
    assert.contains(command, "--test")
    assert.contains(command, "--test-reporter=spec")
    assert.contains(command, "--test-reporter-destination=" .. spec.context.results_path)
    assert.contains(command, "--test-reporter-destination=stdout")
    assert.contains(command, "--test-name-pattern=.*")
    assert.contains(command, vim.fs.normalize(vim.fn.fnamemodify(path, ":p")))

    assert.are.same(spec.context.file, path)
    assert.is.truthy(vim.endswith(spec.context.results_path, ".json"))

    assert.stub(vim.notify).was_not_called()
  end)

  async.it("builds command for namespace", function()
    local adapter = require("neotest-nodejs")({ nodeCommand = "node" })
    local path = "./node-test-fixture/test/calculator.test.js"
    local positions = adapter.discover_positions(path):to_list()
    local tree = Tree.from_list(positions, function(pos)
      return pos.id
    end)
    local spec = adapter.build_spec({ tree = tree:children()[1] })

    assert.is.truthy(spec)
    local command = spec.command

    assert.is.truthy(command)
    assert.contains(command, "node")
    assert.contains(command, "--test")
    assert.contains(command, "--test-name-pattern=^calculator$")
    assert.contains(command, vim.fs.normalize(vim.fn.fnamemodify(path, ":p")))

    assert.are.same(spec.context.file, path)
    assert.is.truthy(vim.endswith(spec.context.results_path, ".json"))

    assert.stub(vim.notify).was_not_called()
  end)

  async.it("builds command for nested namespace", function()
    local adapter = require("neotest-nodejs")({ nodeCommand = "node" })
    local path = "./node-test-fixture/test/commonjs.test.cjs"
    local positions = adapter.discover_positions(path):to_list()

    local tree = Tree.from_list(positions, function(pos)
      return pos.id
    end)

    local spec = adapter.build_spec({ tree = tree:children()[1]:children()[1]:children()[1] })

    assert.is.truthy(spec)
    local command = spec.command

    assert.is.truthy(command)
    assert.contains(command, "node")
    assert.contains(command, "--test")
    assert.contains(command, "--test-name-pattern=^outer middle inner$")
    assert.contains(command, vim.fs.normalize(vim.fn.fnamemodify(path, ":p")))

    assert.are.same(spec.context.file, path)
    assert.is.truthy(vim.endswith(spec.context.results_path, ".json"))

    assert.stub(vim.notify).was_not_called()
  end)

  async.it("builds correct command for test name with '", function()
    local adapter = require("neotest-nodejs")({ nodeCommand = "node" })
    local path = "./node-test-fixture/test/commonjs.test.cjs"
    local positions = adapter.discover_positions(path):to_list()

    local tree = Tree.from_list(positions, function(pos)
      return pos.id
    end)

    local spec =
      adapter.build_spec({ tree = tree:children()[1]:children()[1]:children()[1]:children()[2] })

    assert.is.truthy(spec)

    local command = spec.command

    assert.is.truthy(command)
    assert.contains(command, "node")
    assert.contains(command, "--test")
    assert.contains(command, "--test-name-pattern=^outer middle inner this has a \\'$")
    assert.contains(command, vim.fs.normalize(vim.fn.fnamemodify(path, ":p")))

    assert.are.same(spec.context.file, path)
    assert.is.truthy(vim.endswith(spec.context.results_path, ".json"))

    assert.stub(vim.notify).was_not_called()
  end)

  async.it("builds command for file test with extra arguments", function()
    local adapter = require("neotest-nodejs")({ nodeCommand = "node" })
    local path = "./node-test-fixture/test/calculator.test.js"
    local positions =
      adapter.discover_positions("./node-test-fixture/test/calculator.test.js"):to_list()
    local tree = Tree.from_list(positions, function(pos)
      return pos.id
    end)

    local spec = adapter.build_spec({
      tree = tree,
      extra_args = { "--clearCache", "--updateSnapshot" },
    })

    assert.is.truthy(spec)
    local command = spec.command

    assert.is.truthy(command)
    assert.contains(command, "node")
    assert.contains(command, "--test-name-pattern=.*")
    assert.contains(command, "--clearCache")
    assert.contains(command, "--updateSnapshot")
    assert.contains(command, vim.fs.normalize(vim.fn.fnamemodify(path, ":p")))

    assert.are.same(spec.context.file, path)
    assert.is.truthy(vim.endswith(spec.context.results_path, ".json"))

    assert.stub(vim.notify).was_not_called()
  end)

  async.it("builds command for file test without extra arguments if not a list", function()
    local adapter = require("neotest-nodejs")({ nodeCommand = "node" })
    local path = "./node-test-fixture/test/calculator.test.js"
    local positions =
      adapter.discover_positions("./node-test-fixture/test/calculator.test.js"):to_list()
    local tree = Tree.from_list(positions, function(pos)
      return pos.id
    end)

    local spec = adapter.build_spec({
      tree = tree,
      extra_args = { arg1 = "--clearCache", arg2 = "--updateSnapshot" },
    })

    assert.is.truthy(spec)
    local command = spec.command

    assert.is.truthy(command)
    assert.contains(command, "node")
    assert.contains(command, "--test-name-pattern=.*")
    assert._not.contains(command, "--clearCache")
    assert._not.contains(command, "--updateSnapshot")
    assert.contains(command, vim.fs.normalize(vim.fn.fnamemodify(path, ":p")))

    assert.are.same(spec.context.file, path)
    assert.is.truthy(vim.endswith(spec.context.results_path, ".json"))

    assert
      .stub(vim.notify)
      .was_called_with("Extra arguments must be a list, got 'table'", vim.log.levels.ERROR)
  end)

  async.it("builds command for file test with nodeCommand arg", function()
    local adapter = require("neotest-nodejs")({ nodeCommand = "node" })
    local path = "./node-test-fixture/test/calculator.test.js"
    local positions = adapter.discover_positions(path):to_list()
    local tree = Tree.from_list(positions, function(pos)
      return pos.id
    end)
    local spec = adapter.build_spec({ tree = tree, nodeCommand = "node --watch" })

    assert.is.truthy(spec)
    local command = spec.command

    assert.is.truthy(command)
    assert.contains(command, "node")
    assert.contains(command, "--watch")
    assert.contains(command, "--test-name-pattern=.*")
    assert.contains(command, vim.fs.normalize(vim.fn.fnamemodify(path, ":p")))

    assert.are.same(spec.context.file, path)
    assert.is.truthy(vim.endswith(spec.context.results_path, ".json"))

    assert.stub(vim.notify).was_not_called()
  end)

  async.it("builds command with overridden node arguments", function()
    local adapter = require("neotest-nodejs")({
      nodeCommand = "node",
      nodeArguments = function(defaultArguments)
        local options = vim.tbl_filter(function(arg)
          return arg ~= "--no-coverage"
        end, defaultArguments)

        return vim.list_extend(options, { "--coverage", "--clearCache" })
      end,
    })

    local path = "./node-test-fixture/test/calculator.test.js"
    local positions = adapter.discover_positions(path):to_list()
    local tree = Tree.from_list(positions, function(pos)
      return pos.id
    end)
    local spec = adapter.build_spec({ tree = tree })

    assert.is.truthy(spec)
    local command = spec.command

    assert.is.truthy(command)
    assert.contains(command, "node")
    assert.contains(command, "--test-name-pattern=.*")
    assert.contains(command, "--coverage")
    assert.contains(command, "--clearCache")
    assert.contains(command, vim.fs.normalize(vim.fn.fnamemodify(path, ":p")))

    assert.are.same(spec.context.file, path)
    assert.is.truthy(vim.endswith(spec.context.results_path, ".json"))

    assert.stub(vim.notify).was_not_called()
  end)

  async.it("builds command with overridden node arguments and extra_args", function()
    local adapter = require("neotest-nodejs")({
      nodeCommand = "node",
      nodeArguments = function(defaultArguments)
        local options = vim.tbl_filter(function(arg)
          return arg ~= "--no-coverage"
        end, defaultArguments)

        return vim.list_extend(options, { "--coverage", "--clearCache" })
      end,
    })

    local path = "./node-test-fixture/test/calculator.test.js"
    local positions = adapter.discover_positions(path):to_list()
    local tree = Tree.from_list(positions, function(pos)
      return pos.id
    end)
    local spec = adapter.build_spec({
      tree = tree,
      extra_args = { "--useStderr", "--updateSnapshot" },
    })

    assert.is.truthy(spec)
    local command = spec.command

    assert.is.truthy(command)
    assert.contains(command, "node")
    assert.contains(command, "--test-name-pattern=.*")
    assert.contains(command, "--coverage")
    assert.contains(command, "--clearCache")
    assert.contains(command, "--useStderr")
    assert.contains(command, "--updateSnapshot")
    assert.contains(command, vim.fs.normalize(vim.fn.fnamemodify(path, ":p")))

    assert.are.same(spec.context.file, path)
    assert.is.truthy(vim.endswith(spec.context.results_path, ".json"))

    assert.stub(vim.notify).was_not_called()
  end)

  async.it("keeps node arguments isolated between adapter instances", function()
    local default_adapter = require("neotest-nodejs")({ nodeCommand = "node" })
    local custom_adapter = require("neotest-nodejs")({
      nodeCommand = "node",
      nodeArguments = function(defaultArguments)
        return vim.list_extend({ "--custom-loader" }, defaultArguments)
      end,
    })

    local path = "./node-test-fixture/test/calculator.test.js"
    local positions = default_adapter.discover_positions(path):to_list()
    local tree = Tree.from_list(positions, function(pos)
      return pos.id
    end)

    local default_spec = default_adapter.build_spec({ tree = tree })
    local custom_spec = custom_adapter.build_spec({ tree = tree })

    assert.is.truthy(default_spec)
    assert.is.truthy(custom_spec)
    assert._not.contains(default_spec.command, "--custom-loader")
    assert.contains(custom_spec.command, "--custom-loader")

    assert.stub(vim.notify).was_not_called()
  end)

  async.it("handles incorrect node arguments returned by function", function()
    local adapter = require("neotest-nodejs")({
      nodeCommand = "node",
      nodeArguments = function()
        return "hello"
      end,
    })

    local path = "./node-test-fixture/test/calculator.test.js"
    local positions = adapter.discover_positions(path):to_list()
    local tree = Tree.from_list(positions, function(pos)
      return pos.id
    end)
    local spec = adapter.build_spec({ tree = tree })

    assert.is.truthy(spec)
    local command = spec.command

    assert.is.truthy(command)
    assert.contains(command, "node")
    assert.contains(command, "--test-name-pattern=.*")
    assert.contains(command, vim.fs.normalize(vim.fn.fnamemodify(path, ":p")))

    assert.are.same(spec.context.file, path)
    assert.is.truthy(vim.endswith(spec.context.results_path, ".json"))

    assert
      .stub(vim.notify)
      .was_called_with("Node arguments must be a list, got 'string'", vim.log.levels.ERROR)
  end)

  async.it("preserves argv boundaries and per-run executable precedence", function()
    local path = "./node-test-fixture/test/calculator.test.js"
    local adapter = require("neotest-nodejs")({
      nodeCommand = function(file_path)
        assert.are.equal(path, file_path)
        return { "/configured/node binary", "--title=configured runner" }
      end,
      nodeArguments = function(defaultArguments)
        return vim.list_extend({ "--import", "/setup path/register.mjs" }, defaultArguments)
      end,
    })
    local tree = assert(adapter.discover_positions(path))
    local spec = assert(adapter.build_spec({
      tree = tree,
      nodeCommand = { "/another path/node", "--title=custom runner" },
      extra_args = { "--test-reporter-destination=/output path/log" },
    }))
    assert.are.same(
      { "/another path/node", "--title=custom runner", "--import", "/setup path/register.mjs" },
      vim.list_slice(spec.command, 1, 4)
    )
    assert.are.equal(
      "--test-reporter-destination=/output path/log",
      spec.command[#spec.command - 1]
    )
    spec.context.stop_stream()

    local default_spec = assert(adapter.build_spec({ tree = tree }))
    assert.are.same(
      { "/configured/node binary", "--title=configured runner" },
      vim.list_slice(default_spec.command, 1, 2)
    )
    default_spec.context.stop_stream()
  end)

  async.it("keeps commands independent across builds on the same adapter", function()
    local path = "./node-test-fixture/test/calculator.test.js"
    local file_path = vim.fs.normalize(vim.fn.fnamemodify(path, ":p"))
    local shared_command = { "node", "--enable-source-maps" }
    local adapter = require("neotest-nodejs")({
      nodeCommand = function()
        return shared_command
      end,
      nodeArguments = function(_, context)
        return { "--test", "--test-reporter-destination=" .. context.resultsPath }
      end,
    })
    local tree = assert(adapter.discover_positions(path))
    local first = assert(adapter.build_spec({
      tree = tree,
      extra_args = { "--title=first run" },
    }))
    first.context.stop_stream()
    local second = assert(adapter.build_spec({
      tree = tree,
      extra_args = { "--title=second run" },
    }))
    second.context.stop_stream()

    assert.are.same({
      "node",
      "--enable-source-maps",
      "--test",
      "--test-reporter-destination=" .. first.context.results_path,
      "--title=first run",
      file_path,
    }, first.command)
    assert.are.same({
      "node",
      "--enable-source-maps",
      "--test",
      "--test-reporter-destination=" .. second.context.results_path,
      "--title=second run",
      file_path,
    }, second.command)
  end)

  async.it("accepts an executable string containing spaces", function()
    local directory = vim.fn.tempname()
    vim.fn.mkdir(directory)
    local executable = directory .. "/node binary"
    assert(require("neotest-nodejs.compat").uv.fs_symlink(vim.fn.exepath("node"), executable))
    local adapter = require("neotest-nodejs")({ nodeCommand = executable })
    local tree = assert(adapter.discover_positions("./node-test-fixture/test/calculator.test.js"))
    local ok, spec = pcall(adapter.build_spec, { tree = tree })
    require("nio").fn.delete(directory, "rf")

    assert.is_true(ok, tostring(spec))
    assert.are.equal(executable, spec.command[1])
    assert.are.equal("--test", spec.command[2])
    spec.context.stop_stream()
  end)

  async.it("reports non-string arguments and types of invalid extra_args", function()
    local adapter = require("neotest-nodejs")({
      nodeArguments = function()
        return { 3 }
      end,
    })
    local tree = assert(adapter.discover_positions("./node-test-fixture/test/calculator.test.js"))
    local spec = assert(adapter.build_spec({ tree = tree, extra_args = "invalid" }))
    assert.contains(spec.command, "--test")
    assert
      .stub(vim.notify)
      .was_called_with("Node arguments must be strings, got 'number' at index 1", vim.log.levels.ERROR)
    assert
      .stub(vim.notify)
      .was_called_with("Extra arguments must be a list, got 'string'", vim.log.levels.ERROR)
    spec.context.stop_stream()

    assert.is_nil(adapter.build_spec({ tree = tree, nodeCommand = {} }))
    assert
      .stub(vim.notify)
      .was_called_with("Node command must start with a non-empty executable", vim.log.levels.ERROR)
  end)

  async.it("builds command with custom binary override", function()
    local binary_override = function()
      return "mybinaryoverride"
    end

    local adapter = require("neotest-nodejs")({
      nodeCommand = binary_override,
      nodeArguments = node_util.getNodeArguments,
      env = { shared = "adapter", adapter_override = "configured" },
    })

    local path = "./node-test-fixture/test/calculator.test.js"
    local positions = adapter.discover_positions(path):to_list()
    local tree = Tree.from_list(positions, function(pos)
      return pos.id
    end)
    local spec =
      adapter.build_spec({ env = { shared = "run", spec_override = "per-run" }, tree = tree })

    assert.is.truthy(spec)

    local command = spec.command
    assert.is.truthy(command)
    assert.contains(command, binary_override())
    assert.contains(command, "--test")
    assert.contains(command, "--test-name-pattern=.*")
    assert.contains(command, vim.fs.normalize(vim.fn.fnamemodify(path, ":p")))

    assert.are.same(spec.context.file, path)
    assert.is.truthy(vim.endswith(spec.context.results_path, ".json"))

    assert.is.same(
      spec.env,
      { shared = "run", adapter_override = "configured", spec_override = "per-run" }
    )

    assert.stub(vim.notify).was_not_called()
  end)
  async.it("passes cwd, executable and literal arguments into the DAP launch", function()
    local path = "./node-test-fixture/test/calculator.test.js"
    local cwd = vim.fn.getcwd()
    local env = { SHARED = "per-run", RUN_ONLY = "value with spaces" }
    local adapter = require("neotest-nodejs")({
      nodeCommand = { "/path with spaces/node", "--title=debug runner" },
      cwd = "/unused cwd",
      env = function(spec_env)
        assert.are.same(env, spec_env)
        spec_env.RUN_ONLY = "callback mutation"
        return { SHARED = "configured", DEFAULT_ONLY = "default value" }
      end,
    })
    local tree = assert(adapter.discover_positions(path))
    local spec = assert(adapter.build_spec({ tree = tree, strategy = "dap", cwd = cwd, env = env }))
    assert.are.equal(cwd, spec.strategy.cwd)
    assert.are.equal("/path with spaces/node", spec.strategy.runtimeExecutable)
    assert.are.same(vim.list_slice(spec.command, 2), spec.strategy.args)
    assert.are.equal("--title=debug runner", spec.strategy.args[1])
    assert.are.same(
      { SHARED = "per-run", RUN_ONLY = "value with spaces", DEFAULT_ONLY = "default value" },
      spec.env
    )
    assert.are.equal("value with spaces", env.RUN_ONLY)
    spec.context.stop_stream()
  end)
end)
