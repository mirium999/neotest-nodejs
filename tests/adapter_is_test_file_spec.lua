local adapter = require("neotest-nodejs")()
local async = require("nio").tests

describe("adapter.is_test_file", function()
  async.it("matches Node.js 24 file conventions for JavaScript and TypeScript", function()
    for _, extension in ipairs({ "js", "mjs", "cjs", "ts", "mts", "cts" }) do
      for _, path in ipairs({
        "src/test",
        "src/test-example",
        "src/example.test",
        "src/example-test",
        "src/example_test",
        "test/ordinary",
        "src/test/nested/ordinary",
      }) do
        local file = path .. "." .. extension
        assert.is_true(adapter.is_test_file(file), file)
      end
    end
    assert.is_true(adapter.is_test_file([[C:\project\test\nested\example.cjs]]))
  end)

  async.it("ignores files outside Node's default conventions", function()
    assert.is_false(adapter.is_test_file(nil))
    for _, file in ipairs({
      "index.js",
      "src/index.ts",
      "src/example.spec.ts",
      "__tests__/ordinary.js",
      "testing/ordinary.js",
      "test/example.jsx",
      "test/example.tsx",
      "test/example.coffee",
      "test/.hidden.js",
      ".hidden.test.js",
      "node_modules/pkg/example.test.js",
      "test/helpers/node_modules/pkg/example.js",
    }) do
      assert.is_false(adapter.is_test_file(file), file)
    end
  end)

  async.it("uses isTestFile overrides in place of the default conventions", function()
    local custom = require("neotest-nodejs")({
      isTestFile = function(file_path)
        return file_path ~= nil and vim.endswith(file_path, ".spec.tsx")
      end,
    })

    assert.is_false(custom.is_test_file(nil))
    assert.is_false(custom.is_test_file("test/example.test.js"))
    assert.is_true(custom.is_test_file("src/example.spec.tsx"))
  end)
end)
