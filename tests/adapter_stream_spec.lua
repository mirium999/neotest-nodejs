local nio = require("nio")
local uv = require("neotest-nodejs.compat").uv
local types = require("neotest.types")
local adapter = require("neotest-nodejs")()

local function append(path, data)
  local file = assert(io.open(path, "ab"))
  assert(file:write(data))
  assert(file:close())
end

describe("adapter report streaming", function()
  nio.tests.it(
    "buffers partial lines, reads only new events and isolates concurrent reports",
    function()
      local path = "/tmp/node-stream-test.cjs"
      local tree = types.Tree.from_list({
        { id = path, type = "file", path = path, name = "node-stream-test.cjs" },
        { id = "one", type = "test", path = path, name = "one", range = { 0, 0, 0, 10 } },
        { id = "two", type = "test", path = path, name = "two", range = { 1, 0, 1, 10 } },
      }, function(position)
        return position.id
      end)
      local first = assert(adapter.build_spec({ tree = tree }))
      local second = assert(adapter.build_spec({ tree = tree }))
      local first_path, second_path = first.context.results_path, second.context.results_path
      local first_next, second_next = first.stream(), second.stream()
      assert.is_nil(uv.fs_stat(first_path))
      assert.is_nil(uv.fs_stat(second_path))

      local function event(kind, data)
        return vim.json.encode({ type = kind, data = data })
      end
      local start = event("test:start", { testId = 1, name = "one", file = path })
      local pass = event("test:pass", { testId = 1 })
      local fail = event("test:fail", { testId = 1, details = { error = "second report failed" } })

      -- An iterator may begin before the reporter has created its file.
      local first_batch = nio.control.future()
      nio.run(function()
        first_batch.set(first_next())
      end)
      append(first_path, start .. "\r\n" .. pass:sub(1, 13))
      append(second_path, start .. "\n" .. fail .. "\n")
      assert.are.same({}, first_batch.wait())
      assert.are.equal("failed", second_next().one.status)

      append(first_path, pass:sub(14) .. "\n")
      local first_result = first_next()
      assert.are.equal("passed", first_result.one.status)
      append(first_path, event("test:diagnostic", { testId = 1, message = "later note" }) .. "\n")
      assert.matches("later note", first_next().one.short, 1, true)
      assert.is_nil(first_result.one.short:find("later note", 1, true))

      -- The final read must consume remaining complete events and flag a truncated line.
      append(first_path, event("test:pass", { file = path, name = "two" }) .. '\n{"type":')
      local results = adapter.results(first, { code = 0, output = "node-output.log" }, tree)
      assert.are.equal("passed", results.one.status)
      assert.are.equal("passed", results.two.status)
      assert.matches("1 invalid line", results[path].short, 1, true)
      assert.is_nil(uv.fs_stat(first_path))
      assert.is_nil(first_next())

      local waiting = nio.control.future()
      nio.run(function()
        waiting.set(second_next() == nil)
      end)
      assert.is_falsy(waiting.is_set())
      second.context.stop_stream()
      second.context.stop_stream()
      assert.is_true(waiting.wait())
      assert.is_nil(uv.fs_stat(second_path))
    end
  )
  nio.tests.it("cleans up the report after Neotest stops a running Node process", function()
    require("neotest-nodejs.test-utils").prepare_vim_treesitter()
    local project = vim.fs.normalize(vim.fn.fnamemodify("node-test-fixture", ":p"))
    local path = project .. "/fixtures/stoppable-run.cjs"
    local runner = require("neotest-nodejs")({
      isTestFile = function(file)
        return file == path
      end,
    })
    local report_path
    local build_spec = runner.build_spec
    runner.build_spec = function(args)
      local spec = assert(build_spec(args))
      report_path = spec.context.results_path
      return spec
    end

    local live = nio.control.future()
    local finished = nio.control.future()
    local test_id = path .. "::finishes before stop"
    local neotest = require("neotest")
    neotest.setup({
      adapters = { runner },
      consumers = {
        stream_test = function(client)
          client.listeners.results = function(_, results, partial)
            if partial and results[test_id] and not live.is_set() then
              live.set(results[test_id].status)
            elseif not partial then
              finished.set(results)
            end
          end
        end,
      },
    })
    local previous_dir = nio.fn.chdir(project)
    nio.run(function()
      neotest.run.run({ path, concurrent = false })
    end)
    local status = nio.first({
      live.wait,
      function()
        nio.sleep(1500)
      end,
    })
    local report_existed = report_path and uv.fs_stat(report_path) ~= nil
    neotest.run.stop(path)
    local results = finished.wait()
    nio.fn.chdir(previous_dir)

    assert.are.equal("passed", status)
    assert.is_true(report_existed)
    assert.are.equal("passed", results[test_id].status)
    assert.is_nil(uv.fs_stat(report_path))
  end)
end)
