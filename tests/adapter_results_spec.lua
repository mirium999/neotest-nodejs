local nio = require("nio")
local lib = require("neotest.lib")
local types = require("neotest.types")
local adapter = require("neotest-nodejs")()

local path = "/tmp/node.test.js"

local function position(id, kind, name, range)
  return { path = path, id = id, type = kind, name = name, range = range }
end

local function run_results(positions, events, opts)
  opts = opts or {}
  local tree = types.Tree.from_list(positions, function(pos)
    return pos.id
  end)
  local spec = assert(adapter.build_spec({ tree = tree }))
  local lines = {}
  for _, event in ipairs(events) do
    table.insert(lines, type(event) == "string" and event or vim.json.encode(event))
  end
  lib.files.write(spec.context.results_path, table.concat(lines, "\n") .. "\n")
  if opts.missing_report then
    assert(os.remove(spec.context.results_path))
  end
  local selection = opts.selection and assert(tree:get_key(opts.selection)) or tree
  local results =
    adapter.results(spec, { code = opts.code or 0, output = "node-output.log" }, selection)
  assert.is_nil(require("neotest-nodejs.compat").uv.fs_stat(spec.context.results_path))
  return results
end

local function terminal(kind, data)
  return { type = "test:" .. kind, data = vim.tbl_extend("keep", data, { file = path }) }
end

describe("adapter.results", function()
  local file = position(path, "file", "node.test.js")

  nio.tests.it("matches positions by file and source even when results are interleaved", function()
    local first = position("first", "test", "same", { 4, 0, 4, 30 })
    local second = position("second", "test", "same", { 4, 32, 4, 64 })
    local results = run_results({ file, first, second }, {
      terminal("enqueue", { name = "same", nesting = 0, testId = 1, line = 5, column = 1 }),
      terminal("enqueue", { name = "same", nesting = 0, testId = 2, line = 5, column = 33 }),
      terminal("pass", { name = "same", testId = 1, details = { type = "test" } }),
      terminal("fail", {
        name = "same",
        testId = 1,
        file = "/tmp/foreign.test.js",
        details = { type = "test", error = "foreign failure" },
      }),
      terminal("fail", {
        name = "same",
        testId = 2,
        line = 5,
        column = 33,
        details = { type = "test", error = { cause = { message = "expected equality" } } },
      }),
    })

    assert.are.equal("passed", results.first.status)
    assert.are.equal("failed", results.second.status)
    assert.are.equal("node-output.log", results.second.output)
    assert.are.same(
      { { line = 4, column = 32, message = "expected equality" } },
      results.second.errors
    )
    assert.are.equal(2, vim.tbl_count(results))
  end)

  nio.tests.it("matches V8 UTF-16 columns to Tree-sitter byte columns", function()
    local source = nio.fn.tempname() .. ".cjs"
    local prefix = "const text = '日本語'; "
    local call = "test('same', () => {}); "
    nio.fn.writefile({ prefix .. call .. call }, source)
    local root = { path = source, id = source, type = "file", name = "utf16.cjs" }
    local first = {
      path = source,
      id = "first",
      type = "test",
      name = "same",
      range = { 0, #prefix, 0, #prefix + #call },
    }
    local second = {
      path = source,
      id = "second",
      type = "test",
      name = "same",
      range = { 0, #prefix + #call, 0, #prefix + 2 * #call },
    }
    local results = run_results({ root, first, second }, {
      terminal("pass", { file = source, name = "same", line = 1, column = 21 }),
      terminal("fail", {
        file = source,
        name = "same",
        line = 1,
        column = 45,
        details = { error = "second failed" },
      }),
    })
    os.remove(source)

    assert.are.equal("passed", results.first.status)
    assert.are.equal("failed", results.second.status)
  end)

  nio.tests.it("uses an event's parent ID without source coordinates", function()
    local left = position("left", "namespace", "left", { 0, 0, 3, 0 })
    local right = position("right", "namespace", "right", { 4, 0, 7, 0 })
    local one = position("one", "test", "same", { 1, 2, 1, 30 })
    local two = position("two", "test", "same", { 5, 2, 5, 30 })
    local results = run_results({ file, { left, one }, { right, two } }, {
      terminal("enqueue", { name = "left", nesting = 0, testId = 1 }),
      terminal("enqueue", { name = "right", nesting = 0, testId = 2 }),
      terminal("start", { name = "right", nesting = 0, testId = 2 }),
      terminal("pass", { name = "same", nesting = 1, testId = 3, parentId = 1 }),
    })

    assert.are.equal("passed", results.one.status)
    assert.is_nil(results.two)
  end)

  nio.tests.it("uses the active parent when events lack IDs and source coordinates", function()
    local left = position("left", "namespace", "left", { 0, 0, 3, 0 })
    local right = position("right", "namespace", "right", { 4, 0, 7, 0 })
    local one = position("one", "test", "same", { 1, 2, 1, 30 })
    local two = position("two", "test", "same", { 5, 2, 5, 30 })
    local results = run_results({ file, { left, one }, { right, two } }, {
      terminal("start", { name = "left", nesting = 0 }),
      terminal("pass", { name = "same", nesting = 1 }),
    })

    assert.are.equal("passed", results.one.status)
    assert.is_nil(results.two)
  end)

  nio.tests.it("keeps a failure when two positions share a Neotest ID", function()
    local first = position("same", "test", "same", { 4, 0, 4, 30 })
    local second = position("same", "test", "same", { 5, 0, 5, 30 })
    local failed =
      terminal("fail", { name = "same", line = 5, details = { error = "first failed" } })
    local passed = terminal("pass", { name = "same", line = 6 })
    for _, events in ipairs({ { failed, passed }, { passed, failed } }) do
      local results = run_results({ file, first, second }, events)
      assert.are.equal("failed", results.same.status)
      assert.are.equal("first failed", results.same.errors[1].message)
    end
  end)

  nio.tests.it("preserves skip, todo and cancellation from Node", function()
    local results = run_results({
      file,
      position("skip", "test", "skip"),
      position("todo", "test", "todo"),
      position("cancelled", "test", "cancelled"),
    }, {
      terminal("pass", { name = "skip", skip = true }),
      terminal("fail", { name = "todo", todo = "later", details = { error = "expected failure" } }),
      terminal("fail", {
        name = "cancelled",
        details = { error = { failureType = "cancelledByParent", cause = "parent cancelled it" } },
      }),
    })

    assert.are.equal("skipped", results.skip.status)
    assert.are.equal("skipped", results.todo.status)
    assert.is_nil(results.todo.errors)
    assert.are.equal("failed", results.cancelled.status)
    assert.are.equal("parent cancelled it", results.cancelled.errors[1].message)
  end)

  nio.tests.it(
    "keeps unscoped output on the file and attributed diagnostics on the test",
    function()
      local results = run_results({ file, position("logs", "test", "logs") }, {
        terminal("start", { name = "logs", testId = 1 }),
        terminal("stdout", { message = "hello stdout\n" }),
        terminal("stderr", { message = "hello stderr\n" }),
        terminal("pass", { name = "logs", testId = 1 }),
        terminal("diagnostic", { testId = 1, message = "created useful diagnostic" }),
      })

      assert.matches("[stdout] hello stdout", results[path].short, 1, true)
      assert.matches("[stderr] hello stderr", results[path].short, 1, true)
      assert.is_nil(results[path].short:find("created useful diagnostic", 1, true))
      assert.matches("[diagnostic] created useful diagnostic", results.logs.short, 1, true)
      assert.is_nil(results.logs.short:find("hello stdout", 1, true))
      assert.is_nil(results.logs.short:find("hello stderr", 1, true))
    end
  )
  nio.tests.it("preserves valid results alongside a corrupt report", function()
    local results = run_results({ file, position("observed", "test", "observed") }, {
      terminal("pass", { name = "observed" }),
      '{"type":"test:pass"',
      [[{"type":"test:pass","data":{"file":false}}]],
    })

    assert.are.equal("passed", results.observed.status)
    assert.are.equal("failed", results[path].status)
    assert.matches("2 invalid line(s)", results[path].errors[1].message, 1, true)
  end)

  nio.tests.it("reports a missing report for the selected position", function()
    local results = run_results({ file, position("selected", "test", "selected") }, {}, {
      missing_report = true,
      selection = "selected",
      code = 1,
    })

    assert.are.equal("failed", results.selected.status)
    assert.matches("Could not read", results.selected.errors[1].message, 1, true)
    assert.matches("exited with code 1", results.selected.short, 1, true)
  end)

  nio.tests.it(
    "keeps reported passes when Node exits unsuccessfully without a failure event",
    function()
      local results = run_results({ file, position("observed", "test", "observed") }, {
        terminal("pass", { name = "observed" }),
      }, { code = 137 })

      assert.are.equal("passed", results.observed.status)
      assert.are.equal("failed", results[path].status)
      assert.matches("exited with code 137", results[path].short, 1, true)
    end
  )
end)
