local M = {}

local test_extensions = { js = true, mjs = true, cjs = true, ts = true, mts = true, cts = true }

---@param path string
---@return string
function M.getNodeCommand(path)
  return "node"
end

---@param context neotest-nodejs.NodeArgumentContext
---@return string[]
function M.getNodeDefaultArguments(context)
  return {
    "--test",
    "--test-reporter=" .. context.reporterPath,
    "--test-reporter=spec",
    "--test-reporter-destination=" .. context.resultsPath,
    "--test-reporter-destination=stdout",
    "--test-name-pattern=" .. context.testNamePattern,
  }
end

---@param defaultArguments string[]
---@param context neotest-nodejs.NodeArgumentContext
---@return string[]
---@diagnostic disable-next-line: unused-local
function M.getNodeArguments(defaultArguments, context)
  return defaultArguments
end

---@param file_path string?
---@return boolean
function M.defaultIsTestFile(file_path)
  if not file_path then
    return false
  end

  local path = "/" .. file_path:gsub("\\", "/")
  local stem, extension = path:match("/([^/]+)%.([^/.]+)$")
  if not stem or not test_extensions[extension] or stem:sub(1, 1) == "." then
    return false
  end

  -- Node's default glob skips node_modules regardless of the file name.
  if path:find("/node_modules/", 1, true) then
    return false
  end

  return stem == "test"
    or stem:match("^test%-") ~= nil
    or stem:match("[._%-]test$") ~= nil
    or path:find("/test/", 1, true) ~= nil
end

return M
