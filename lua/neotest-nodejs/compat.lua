local compat = {}

---@type uv
compat.uv = vim.uv or vim.loop

---@param tbl unknown[]
---@return table
function compat.tbl_flatten(tbl)
  local iter = vim.iter(tbl)
  iter:flatten()
  return iter:totable()
end

---@param tbl table
---@return boolean
function compat.tbl_islist(tbl)
  return vim.islist(tbl)
end

return compat
