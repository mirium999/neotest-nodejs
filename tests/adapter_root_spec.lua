local adapter = require("neotest-nodejs")()
local nio = require("nio")
local Tree = require("neotest.types").Tree

describe("project root and working directory", function()
  local directory

  before_each(function()
    directory = vim.fn.tempname() .. " workspace"
    vim.fn.mkdir(directory, "p")
  end)

  after_each(function()
    vim.fn.delete(directory, "rf")
  end)

  local function file_tree(path)
    return Tree.from_list(
      { { path = path, id = path, type = "file", name = vim.fs.basename(path) } },
      function(position)
        return position.id
      end
    )
  end

  nio.tests.it("uses the nearest package or Git root", function()
    local repo = directory .. "/repo"
    local package = repo .. "/packages/child"
    vim.fn.mkdir(package .. "/test", "p")
    vim.fn.writefile({ "gitdir: ../metadata" }, repo .. "/.git")
    vim.fn.writefile({ "{}" }, package .. "/package.json")
    local file = package .. "/test/example.test.js"

    assert.are.equal(package, adapter.root(file))
    assert.are.equal(package, adapter.root(package .. "/test"))
    assert.are.equal(repo, adapter.root(repo .. "/other.test.js"))

    local repo_with_git_dir = directory .. "/second repo"
    vim.fn.mkdir(repo_with_git_dir .. "/.git", "p")
    vim.fn.writefile({ "ref: refs/heads/main" }, repo_with_git_dir .. "/.git/HEAD")
    assert.are.equal(repo_with_git_dir, adapter.root(repo_with_git_dir .. "/other.test.js"))

    local spec = assert(adapter.build_spec({ tree = file_tree(file) }))
    assert.are.equal(package, spec.cwd)
    spec.context.stop_stream()
  end)

  nio.tests.it("uses the test file's directory when no project root exists", function()
    vim.fn.mkdir(directory .. "/.git")
    local file = directory .. "/example.test.js"
    assert.is_nil(adapter.root(file))

    local spec = assert(adapter.build_spec({ tree = file_tree(file) }))
    assert.are.equal(directory, spec.cwd)
    spec.context.stop_stream()
  end)

  nio.tests.it("prefers the run cwd over the adapter configuration", function()
    local file = directory .. "/example.test.js"
    local tree = file_tree(file)
    local configured = require("neotest-nodejs")({
      cwd = function(path)
        assert.are.equal(file, path)
        return directory .. "/configured"
      end,
    })

    local spec = assert(configured.build_spec({ tree = tree }))
    assert.are.equal(directory .. "/configured", spec.cwd)
    spec.context.stop_stream()
    local overridden = assert(configured.build_spec({ tree = tree, cwd = directory .. "/run" }))
    assert.are.equal(directory .. "/run", overridden.cwd)
    overridden.context.stop_stream()

    local default_cwd = require("neotest-nodejs")({ cwd = function() end })
    local fallback = assert(default_cwd.build_spec({ tree = tree }))
    assert.are.equal(directory, fallback.cwd)
    fallback.context.stop_stream()
  end)
end)
