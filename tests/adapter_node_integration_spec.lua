local nio = require("nio")
local lib = require("neotest.lib")
local uv = require("neotest-nodejs.compat").uv
local adapter = require("neotest-nodejs")()
local ResultStatus = require("neotest.types").ResultStatus

require("neotest-nodejs.test-utils").prepare_vim_treesitter()

local run_process = nio.wrap(function(command, opts, callback)
  vim.system(command, opts, callback)
end, 3)

describe("adapter integration with node:test", function()
  local function run_fixture(filename, selection, expected, opts)
    opts = opts or {}
    local path = vim.fs.normalize(vim.fn.fnamemodify("node-test-fixture/test/" .. filename, ":p"))
    local discovered = assert(adapter.discover_positions(path))
    local tree = selection and assert(discovered:get_key(path .. "::" .. selection)) or discovered

    local runner = opts.adapter or adapter
    local spec = assert(runner.build_spec(vim.tbl_extend("force", opts.run_args or {}, {
      tree = tree,
      extra_args = opts.extra_args,
    })))
    nio.scheduler()
    local started, process = pcall(run_process, spec.command, {
      cwd = spec.cwd,
      env = spec.env,
      text = true,
      timeout = 10000,
    })
    if not started then
      spec.context.stop_stream()
      error(process, 0)
    end

    local output_path = nio.fn.tempname()
    lib.files.write(output_path, process.stdout .. process.stderr)
    local ok, results =
      pcall(adapter.results, spec, { code = process.code, output = output_path }, tree)
    os.remove(output_path)
    assert.is_nil(uv.fs_stat(spec.context.results_path))

    assert.are.equal(opts.exit_code or 0, process.code, process.stdout .. process.stderr)
    assert.is_true(ok, tostring(results))

    local expected_by_id = {}
    for suffix, status in pairs(expected) do
      local id = suffix == "" and path or path .. "::" .. suffix
      assert.is_not_nil(discovered:get_key(id), "Undiscovered position: " .. id)
      expected_by_id[id] = status
    end
    local actual_by_id = {}
    for id, result in pairs(results) do
      local node = discovered:get_key(id)
      assert.is_not_nil(node, "Result without a discovered position: " .. id)
      if node:data().type == "test" or expected_by_id[id] then
        actual_by_id[id] = result.status
      end
    end
    assert.are.same(expected_by_id, actual_by_id, process.stdout)
    return results
  end

  nio.tests.it(
    "runs from the package directory with literal arguments and merged environment",
    function()
      local runner = require("neotest-nodejs")({
        nodeCommand = { "node", "--title=Node test runner" },
        env = { NEOTEST_SHARED = "configured", NEOTEST_DEFAULT = "default value" },
      })
      run_fixture("../packages/spaced project/fixtures/project-settings.cjs", nil, {
        ["uses the package directory and run configuration"] = ResultStatus.passed,
      }, {
        adapter = runner,
        run_args = { env = { NEOTEST_SHARED = "run value" } },
      })
    end
  )

  nio.tests.it("runs every test in a file", function()
    run_fixture("top-level.test.js", nil, {
      ["top-level node%3Atest works"] = ResultStatus.passed,
    })
  end)

  nio.tests.it("runs only the tests in the selected suite", function()
    run_fixture("calculator.test.js", "calculator::add", {
      ["calculator::add"] = ResultStatus.passed,
      ["calculator::add::adds positive numbers"] = ResultStatus.passed,
      ["calculator::add::adds negative numbers"] = ResultStatus.passed,
    })
  end)

  nio.tests.it("runs only the selected nested test", function()
    local name = "calculator::add::adds positive numbers"
    run_fixture("calculator.test.js", name, { [name] = ResultStatus.passed })
  end)

  nio.tests.it("reports discovered subtests when running their parent test", function()
    run_fixture("commonjs.test.cjs", "parent", {
      ["parent"] = ResultStatus.passed,
      ["parent::child"] = ResultStatus.skipped,
      ["parent::child::grandchild"] = ResultStatus.skipped,
    })
  end)

  nio.tests.it("reports a skipped test at its discovered position", function()
    local name = "calculator::skipped example"
    run_fixture("calculator.test.js", name, { [name] = ResultStatus.skipped })
  end)
  nio.tests.it("reports skip and todo options at their discovered positions", function()
    local skipped = "calculator::skipped example"
    local todo = "calculator::todo example"
    run_fixture("calculator.test.js", nil, {
      ["calculator::add::adds positive numbers"] = ResultStatus.passed,
      ["calculator::add::adds negative numbers"] = ResultStatus.passed,
      ["calculator::divide::divides two numbers"] = ResultStatus.passed,
      ["calculator::divide::throws when dividing by zero"] = ResultStatus.passed,
      ["calculator::async work::resolves doubled value"] = ResultStatus.passed,
      [skipped] = ResultStatus.skipped,
      [todo] = ResultStatus.skipped,
    })
  end)

  nio.tests.it(
    "selects a literal name containing the position delimiter and regex characters",
    function()
      local selected = "match::literal%3A%3A .{x}|\\name"
      run_fixture("selection.test.js", selected, { [selected] = ResultStatus.passed })
    end
  )

  nio.tests.it("distinguishes suites with common prefixes", function()
    run_fixture("selection.test.js", "match", {
      ["match::same"] = ResultStatus.passed,
      ["match::literal%3A%3A .{x}|\\name"] = ResultStatus.passed,
    })
  end)

  nio.tests.it("uses the suite name to select between tests with the same name", function()
    run_fixture("selection.test.js", "match::same", { ["match::same"] = ResultStatus.passed })
  end)

  nio.tests.it("keeps separate results when Node matches two tests by the same name", function()
    for _, selected in ipairs({ "foo bar::baz", "foo::bar baz" }) do
      run_fixture("../fixtures/colliding-filter-names.mjs", selected, {
        ["foo bar::baz"] = ResultStatus.passed,
        ["foo::bar baz"] = ResultStatus.failed,
      }, { exit_code = 1 })
    end
  end)

  local position_collision_fixture = "../fixtures/colliding-position-names.cjs"
  local position_collision_outcomes = {
    ["foo%3A%3Abar::baz"] = ResultStatus.passed,
    ["foo::bar%3A%3Abaz"] = ResultStatus.failed,
    ["foo::bar%253A%253Abaz"] = ResultStatus.passed,
    ["edge%3A::test"] = ResultStatus.passed,
    ["edge::%3Atest"] = ResultStatus.failed,
  }

  nio.tests.it("reports distinct results for names containing position delimiters", function()
    run_fixture(position_collision_fixture, nil, position_collision_outcomes, { exit_code = 1 })
  end)

  for id, status in pairs(position_collision_outcomes) do
    nio.tests.it("runs only the selected test for position suffix " .. id, function()
      run_fixture(position_collision_fixture, id, { [id] = status }, {
        exit_code = status == ResultStatus.failed and 1 or 0,
      })
    end)
  end

  for _, selected in ipairs({ "parent::child", "parent::child::grandchild" }) do
    nio.tests.it("runs the containing test when selecting " .. selected, function()
      run_fixture("selection.test.js", selected, {
        ["parent"] = ResultStatus.passed,
        ["parent::child"] = ResultStatus.passed,
        ["parent::child::grandchild"] = ResultStatus.passed,
        ["parent::sibling"] = ResultStatus.passed,
      })
    end)
  end

  nio.tests.it("reports a missing selected result even when Node exits successfully", function()
    local selected = "match::same"
    local results = run_fixture(
      "selection.test.js",
      selected,
      { [selected] = ResultStatus.failed },
      { extra_args = { "--test-skip-pattern=^match same$" } }
    )
    local _, result = next(results)
    assert.matches("Node.js did not report a result", result.short, 1, true)
  end)

  nio.tests.it("reports failing hooks at their suites and preserves child outcomes", function()
    local results = run_fixture("../fixtures/suite-failures.cjs", nil, {
      ["before hook failure"] = ResultStatus.failed,
      ["before hook failure::cancelled test"] = ResultStatus.failed,
      ["after hook failure"] = ResultStatus.failed,
      ["after hook failure::completed test"] = ResultStatus.passed,
      ["skipped suite"] = ResultStatus.skipped,
      ["skipped suite::skipped descendant"] = ResultStatus.skipped,
    }, { exit_code = 1 })
    for id, result in pairs(results) do
      if vim.endswith(id, "before hook failure") then
        assert.matches("setup failed", result.errors[1].message, 1, true)
        assert.matches("hook dependency failed", result.errors[1].message, 1, true)
        assert.matches("suite-failures.cjs:4:", result.errors[1].message, 1, true)
      elseif vim.endswith(id, "after hook failure") then
        assert.matches("teardown failed", result.errors[1].message, 1, true)
      elseif vim.endswith(id, "cancelled test") then
        assert.matches("cancelled", result.errors[1].message, 1, true)
      end
    end
  end)

  nio.tests.it("reports a suite's own hook failure when selecting its child", function()
    local selected = "before hook failure::cancelled test"
    run_fixture("../fixtures/suite-failures.cjs", selected, {
      ["before hook failure"] = ResultStatus.failed,
      [selected] = ResultStatus.failed,
    }, { exit_code = 1 })
  end)

  nio.tests.it(
    "attributes diagnostics by source position and keeps console output on the file",
    function()
      local results = run_fixture("../fixtures/output-attribution.cjs", nil, {
        [""] = ResultStatus.passed,
        ["first log"] = ResultStatus.passed,
        ["second log"] = ResultStatus.passed,
      })
      for id, result in pairs(results) do
        if vim.endswith(id, "::first log") then
          assert.matches("[diagnostic] first note", result.short, 1, true)
          assert.is_nil(result.short:find("second note", 1, true))
          assert.is_nil(result.short:find("unscoped", 1, true))
        elseif vim.endswith(id, "::second log") then
          assert.matches("[diagnostic] second note", result.short, 1, true)
          assert.is_nil(result.short:find("first note", 1, true))
          assert.is_nil(result.short:find("unscoped", 1, true))
        else
          assert.matches("[stdout] unscoped stdout", result.short, 1, true)
          assert.matches("[stderr] unscoped stderr", result.short, 1, true)
          assert.is_nil(result.short:find("note", 1, true))
        end
      end
    end
  )

  nio.tests.it("reports a module load failure at the file position", function()
    local results = run_fixture("../fixtures/load-failure.cjs", nil, {
      [""] = ResultStatus.failed,
    }, { exit_code = 1 })
    local _, result = next(results)
    assert.matches("missing-dependency.cjs", result.short, 1, true)
  end)

  nio.tests.it(
    "reports command-line launch errors with the exit code and console output",
    function()
      -- Node.js documents exit code 9 (Invalid Argument) for an unknown option.
      local invalid_argument_exit_code = 9
      local results = run_fixture("top-level.test.js", nil, { [""] = ResultStatus.failed }, {
        extra_args = { "--invalid-neotest-option" },
        exit_code = invalid_argument_exit_code,
      })
      local _, result = next(results)
      assert.matches(
        ("exited with code %d"):format(invalid_argument_exit_code),
        result.short,
        1,
        true
      )
      assert.matches("--invalid-neotest-option", result.short, 1, true)
    end
  )

  nio.tests.it("keeps the suite status independent of individual test runs", function()
    local project = vim.fs.normalize(vim.fn.fnamemodify("node-test-fixture", ":p"))
    local path = project .. "/fixtures/partial-suite.cjs"
    local suite_id = path .. "::foo"
    local completed, suite_updates
    local neotest = require("neotest")
    neotest.setup({
      adapters = {
        require("neotest-nodejs")({
          isTestFile = function(file)
            return file == path
          end,
        }),
      },
      consumers = {
        integration = function(client)
          client.listeners.results = function(adapter_id, run_results, partial)
            if run_results[suite_id] then
              suite_updates = suite_updates + 1
            end
            if not partial then
              local suite = client:get_results(adapter_id)[suite_id]
              completed.set({ results = run_results, suite_status = suite and suite.status })
            end
          end
        end,
      },
    })

    local previous_dir = nio.fn.chdir(project)
    local function run(id)
      completed = nio.control.future()
      suite_updates = 0
      neotest.run.run({ id, concurrent = false })
      return completed.wait()
    end
    local ok, err = pcall(function()
      local bar = run(suite_id .. "::bar")
      assert.are.equal(ResultStatus.passed, bar.results[suite_id .. "::bar"].status)
      assert.is_nil(bar.suite_status)
      assert.are.equal(0, suite_updates)

      local baz = run(suite_id .. "::baz")
      assert.are.equal(ResultStatus.failed, baz.results[suite_id .. "::baz"].status)
      assert.is_nil(baz.suite_status)
      assert.are.equal(0, suite_updates)

      local suite = run(suite_id)
      assert.are.equal(ResultStatus.failed, suite.suite_status)
      assert.are.equal(ResultStatus.passed, suite.results[suite_id .. "::bar"].status)
      assert.are.equal(ResultStatus.failed, suite.results[suite_id .. "::baz"].status)

      local passing_child = run(suite_id .. "::bar")
      assert.are.equal(ResultStatus.passed, passing_child.results[suite_id .. "::bar"].status)
      assert.are.equal(ResultStatus.failed, passing_child.suite_status)
      assert.are.equal(0, suite_updates)
    end)
    nio.fn.chdir(previous_dir)
    assert.is_true(ok, tostring(err))
  end)

  nio.tests.it("keeps results separate when Node processes run concurrently", function()
    nio.gather({
      function()
        local selected = "calculator::add::adds positive numbers"
        run_fixture("calculator.test.js", selected, { [selected] = ResultStatus.passed })
      end,
      function()
        local selected = "foo::baz"
        run_fixture(
          "../fixtures/partial-suite.cjs",
          selected,
          { [selected] = ResultStatus.failed },
          {
            exit_code = 1,
          }
        )
      end,
    })
  end)

  nio.tests.it("runs only the file positions Neotest included in a directory", function()
    local project = vim.fs.normalize(vim.fn.fnamemodify("node-test-fixture", ":p"))
    local directory = project .. "/test"
    local top_level = directory .. "/top-level.test.js"
    local calculator = directory .. "/calculator.test.js"
    local included_files = { [top_level] = true, [calculator] = true }
    local completed = nio.control.future()
    local neotest = require("neotest")
    neotest.setup({
      adapters = {
        require("neotest-nodejs")({
          isTestFile = function(path)
            return included_files[path] == true
          end,
        }),
      },
      consumers = {
        integration = function(client)
          client.listeners.results = function(_, run_results, partial)
            if not partial then
              completed.set(run_results)
            end
          end
        end,
      },
    })

    local previous_dir = nio.fn.chdir(project)
    local ok, err = pcall(neotest.run.run, { directory, concurrent = false })
    nio.fn.chdir(previous_dir)
    assert.is_true(ok, tostring(err))
    local results = nio.first({
      completed.wait,
      function()
        nio.sleep(5000)
        error("Neotest did not report final directory results")
      end,
    })
    assert.are.equal(
      ResultStatus.passed,
      results[top_level .. "::top-level node%3Atest works"].status
    )
    assert.are.equal(
      ResultStatus.passed,
      results[calculator .. "::calculator::add::adds positive numbers"].status
    )
    for id in pairs(results) do
      assert.is_true(
        id == directory or vim.startswith(id, top_level) or vim.startswith(id, calculator),
        "Unexpected result: " .. id
      )
    end
  end)
end)
