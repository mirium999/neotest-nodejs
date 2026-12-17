local nio = require("nio")
local adapter = require("neotest-nodejs")()

require("neotest-nodejs.test-utils").prepare_vim_treesitter()

describe("adapter.discover_positions", function()
  local function fixture(filename)
    local path = vim.fs.normalize("node-test-fixture/test/" .. filename)
    local positions = assert(adapter.discover_positions(path))
    return positions, path
  end

  local function ids_in(tree)
    local ids = {}
    for _, position in tree:iter() do
      ids[#ids + 1] = position.id
    end
    return ids
  end

  nio.tests.it("detects ESM imports, aliases, options, modifiers and typed subtests", function()
    local tree, path = fixture("discovery.test.ts")
    assert.are.same({
      path,
      path .. "::suite",
      path .. "::suite::later",
      path .. "::suite::skip",
      path .. "::suite::a 🚀 name",
      path .. "::test with context",
      path .. "::test with context::nested",
      path .. "::aliased default",
      path .. "::a 🚀 pair",
    }, ids_in(tree))
    local suite = tree:get_key(path .. "::suite"):data()
    local later = tree:get_key(path .. "::suite::later"):data()
    assert.are.equal("namespace", suite.type)
    assert.are.equal("test", later.type)
    assert.are.same({ 6, 2, 6, 21 }, later.range)
    assert.are.same({ 6, 13, 6, 20 }, later.test_name_range)
  end)

  nio.tests.it("detects CommonJS bindings and nests subtests under their parents", function()
    local tree, path = fixture("commonjs.test.cjs")
    assert.are.same({
      path,
      path .. "::outer",
      path .. "::outer::middle",
      path .. "::outer::middle::inner",
      path .. "::outer::middle::inner::first",
      path .. "::outer::middle::inner::this has a '",
      path .. "::parent",
      path .. "::parent::child",
      path .. "::parent::child::grandchild",
      path .. "::direct skip",
      path .. "::CommonJS default",
      path .. "::skipped suite",
      path .. "::skipped suite::suite child",
    }, ids_in(tree))
  end)
end)
