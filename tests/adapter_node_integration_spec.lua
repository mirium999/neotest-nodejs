local nio = require("nio")
local lib = require("neotest.lib")
local adapter = require("neotest-nodejs")()
local ResultStatus = require("neotest.types").ResultStatus

require("neotest-nodejs.test-utils").prepare_vim_treesitter()

local run_process = nio.wrap(function(command, opts, callback)
  vim.system(command, opts, callback)
end, 3)

describe("adapter integration with node:test", function()
  local function run_fixture(filename, selection, expected)
    local path = vim.fn.fnamemodify("node-test-fixture/test/" .. filename, ":p")
    local discovered = assert(adapter.discover_positions(path))
    local tree = selection and assert(discovered:get_key(path .. "::" .. selection)) or discovered

    local spec = assert(adapter.build_spec({ tree = tree }))
    nio.scheduler()
    local started, process = pcall(run_process, spec.command, {
      cwd = spec.cwd,
      env = spec.env,
      text = true,
      timeout = 10000,
    })
    if not started then
      spec.context.stop_stream()
      os.remove(spec.context.results_path)
      error(process, 0)
    end

    local output_path = nio.fn.tempname()
    lib.files.write(output_path, process.stdout .. process.stderr)
    local ok, results =
      pcall(adapter.results, spec, { code = process.code, output = output_path }, tree)
    os.remove(output_path)
    os.remove(spec.context.results_path)

    assert.are.equal(0, process.code, process.stdout .. process.stderr)
    assert.is_true(ok, tostring(results))

    local expected_by_id = {}
    for name, status in pairs(expected) do
      local id = path .. "::" .. name
      assert.is_not_nil(tree:get_key(id), "Undiscovered test: " .. id)
      expected_by_id[id] = status
    end
    local actual_by_id = {}
    for id, result in pairs(results) do
      actual_by_id[id] = result.status
    end
    assert.are.same(expected_by_id, actual_by_id, process.stdout)
  end

  nio.tests.it("runs every test in a file", function()
    run_fixture("top-level.test.js", nil, {
      ["top-level node:test works"] = ResultStatus.passed,
    })
  end)

  nio.tests.it("runs only the tests in the selected suite", function()
    run_fixture("calculator.test.js", "calculator::add", {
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
end)
