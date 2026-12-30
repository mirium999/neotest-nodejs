local uv = require("neotest-nodejs.compat").uv
local types = require("neotest.types")

local M = {}
local Status = types.ResultStatus
local has_encoding_index = vim.fn.has("nvim-0.11") == 1

---@class neotest-nodejs.EventError
---@field cause? neotest-nodejs.EventError|string|number|boolean
---@field name? string
---@field message? string
---@field stack? string
---@field failureType? string
---@field code? string

---@class neotest-nodejs.EventDetails
---@field type? string
---@field error? neotest-nodejs.EventError|string
---@field skip? boolean|string
---@field todo? boolean|string

---@class neotest-nodejs.EventData
---@field name? string
---@field file? string
---@field entryFile? string
---@field type? string
---@field line? integer
---@field column? integer
---@field nesting? integer
---@field testId? integer
---@field parentId? integer
---@field message? string
---@field skip? boolean|string
---@field todo? boolean|string
---@field details? neotest-nodejs.EventDetails

---@class neotest-nodejs.NodeEvent
---@field type string
---@field data neotest-nodejs.EventData

---@class neotest-nodejs.PositionIndex
---@field file neotest.Tree
---@field absolute_file string
---@field paths table<string, boolean>
---@field by_name table<string, neotest.Tree[]>
---@field by_line table<integer, neotest.Tree[]>
---@field depths table<neotest.Tree, integer>
---@field selected_suites table<string, boolean>
---@field source_lines? string[]

---@param tree neotest.Tree
---@param absolute_file string
---@return neotest-nodejs.PositionIndex
function M.index(tree, absolute_file)
  local file = tree
  while file:data().type ~= types.PositionType.file do
    local parent = file:parent()
    if not parent then
      break
    end
    file = parent
  end

  local paths = { [absolute_file] = true }
  local realpath = uv.fs_realpath(absolute_file)
  if realpath then
    paths[vim.fs.normalize(realpath)] = true
  end

  local selected_suites = {}
  for _, position in tree:iter() do
    if position.type == types.PositionType.namespace then
      selected_suites[position.id] = true
    end
  end

  local index = {
    file = file,
    absolute_file = absolute_file,
    paths = paths,
    by_name = {},
    by_line = {},
    depths = {},
    selected_suites = selected_suites,
  }
  index.depths[file] = -1
  for _, node in file:iter_nodes() do
    if node ~= file then
      local position = node:data()
      index.by_name[position.name] = index.by_name[position.name] or {}
      table.insert(index.by_name[position.name], node)
      if position.range then
        local line = position.range[1] + 1
        index.by_line[line] = index.by_line[line] or {}
        table.insert(index.by_line[line], node)
      end
      index.depths[node] = index.depths[node:parent()] + 1
    end
  end
  return index
end

---@param line string
---@return neotest-nodejs.NodeEvent?
local function decode(line)
  local ok, event = pcall(vim.json.decode, line, { luanil = { object = true } })
  if
    not ok
    or type(event) ~= "table"
    or type(event.type) ~= "string"
    or type(event.data) ~= "table"
  then
    return
  end
  local data = event.data
  for _, field in ipairs({ "name", "file", "entryFile", "message", "type" }) do
    if data[field] ~= nil and type(data[field]) ~= "string" then
      return
    end
  end
  for _, field in ipairs({ "line", "column", "nesting", "testId", "parentId" }) do
    local value = data[field]
    if value ~= nil and (type(value) ~= "number" or value < 0 or value % 1 ~= 0) then
      return
    end
  end
  if data.details ~= nil and type(data.details) ~= "table" then
    return
  end
  return event
end

---@param err neotest-nodejs.EventError|string|number|boolean|nil
---@return string?
local function error_message(err)
  if type(err) == "string" and err ~= "" then
    return err
  elseif type(err) == "number" or type(err) == "boolean" then
    return tostring(err)
  elseif type(err) ~= "table" then
    return
  end

  local cause = error_message(err.cause)
  local message = err.stack or err.message or cause or err.failureType or err.code
  if cause and err.code == "ERR_TEST_FAILURE" and type(err.message) == "string" then
    message = err.message
  end
  if type(message) ~= "string" or message == "" then
    return cause
  end
  if cause and cause ~= message then
    return message .. "\nCaused by: " .. cause
  end
  return message
end

---@param index neotest-nodejs.PositionIndex
---@param path string?
---@return boolean
local function same_file(index, path)
  return path ~= nil and index.paths[vim.fs.normalize(path)] == true
end

---@param index neotest-nodejs.PositionIndex
---@param data neotest-nodejs.EventData
---@return boolean
local function is_file_event(index, data)
  -- The runner and its worker can both use testId=1. Keep the file wrapper out of the worker's ID map.
  return not data.entryFile
    and data.nesting == 0
    and same_file(index, data.file)
    and same_file(index, data.name)
end

---@param index neotest-nodejs.PositionIndex
---@param line integer
---@param column integer
---@return integer
local function byte_column(index, line, column)
  if not index.source_lines then
    local source = io.open(index.absolute_file, "r")
    index.source_lines = {}
    if source then
      for text in source:lines() do
        table.insert(index.source_lines, text)
      end
      source:close()
    end
  end

  local text = index.source_lines[line]
  if not text then
    return column - 1
  end
  if has_encoding_index then
    local encoding_index = vim.str_byteindex --[[@as fun(s: string, encoding: string, index: integer, strict: boolean): integer]]
    return encoding_index(text, "utf-16", column - 1, false)
  end
  local legacy_index = vim.str_byteindex --[[@as fun(s: string, index: integer, use_utf16: boolean): integer]]
  local ok, byte = pcall(legacy_index, text, column - 1, true)
  return ok and byte or column - 1
end

---@param index neotest-nodejs.PositionIndex
---@param data neotest-nodejs.EventData
---@param parent neotest.Tree?
---@return neotest.Tree?
local function find_position(index, data, parent)
  if data.file and not same_file(index, data.file) then
    return
  end

  local candidates = {}
  local event_kind = (data.details and data.details.type) or data.type
  local positions = data.name and index.by_name[data.name]
    or (data.line and index.by_line[data.line])
  for _, node in ipairs(positions or {}) do
    local pos = node:data()
    local kind = pos.type == types.PositionType.namespace and "suite" or "test"
    if
      (not event_kind or event_kind == kind)
      and (not parent or node:parent() == parent)
      and (not data.nesting or index.depths[node] == data.nesting)
      and (not data.line or (pos.range and pos.range[1] == data.line - 1))
    then
      table.insert(candidates, node)
    end
  end
  if #candidates < 2 then
    return candidates[1]
  end
  if not data.line or not data.column or data.column < 1 then
    return
  end

  -- V8 can report a column inside the callee (for example t.test) in UTF-16
  -- units. Break same-line ties with the closest preceding Tree-sitter byte column.
  local column = byte_column(index, data.line, data.column)
  local best, best_column = nil, -1
  for _, node in ipairs(candidates) do
    local start = node:data().range[2]
    if start <= column and start > best_column then
      best, best_column = node, start
    elseif start == best_column then
      best = nil
    end
  end
  return best
end

local rank = { skipped = 1, passed = 2, failed = 3 }

---@param results table<string, neotest.Result>
---@param id string
---@param result neotest.Result
local function record_result(results, id, result)
  local previous = results[id]
  -- Distinct declarations may still share one Neotest ID. Preserve failures in either event order.
  if not previous or rank[result.status] > rank[previous.status] then
    results[id] = result
  elseif result.errors then
    previous.errors = vim.list_extend(previous.errors or {}, result.errors)
  end
end

---@param event neotest-nodejs.NodeEvent
---@param output string?
---@return neotest.Result
local function completed_result(event, output)
  local data = event.data
  local details = data.details or {}
  local failed = event.type == "test:fail"
  local skipped = data.skip or data.todo or details.skip or details.todo
  local status = skipped and Status.skipped or (failed and Status.failed or Status.passed)
  local result = {
    status = status,
    short = (data.name or "Node.js test") .. ": " .. status,
    output = output,
  }
  if status == Status.failed then
    local message = error_message(details.error) or "Node.js reported a test failure"
    result.short = result.short .. "\n" .. message
    result.errors = {
      {
        line = data.line and data.line - 1,
        column = data.column and data.column - 1,
        message = message,
      },
    }
  end
  return result
end

---@param position neotest.Position
---@param event neotest-nodejs.NodeEvent
---@param index neotest-nodejs.PositionIndex
---@return boolean
local function should_report(position, event, index)
  if position.type ~= types.PositionType.namespace or index.selected_suites[position.id] then
    return true
  end

  -- A child-only run can emit an aggregate for its parent suite. A hook failure
  -- belongs to the suite itself and should still point to that suite.
  local err = event.data.details and event.data.details.error
  return event.type == "test:fail" and type(err) == "table" and err.failureType == "hookFailed"
end

---@param result neotest.Result
---@param messages string[]
local function append_messages(result, messages)
  if #messages > 0 then
    local short = result.short and (result.short .. "\n\n") or ""
    result.short = short .. "Node test output:\n" .. table.concat(messages, "\n")
  end
end

---@param raw string
---@param index neotest-nodejs.PositionIndex
---@param output string?
---@return table<string, neotest.Result> results
---@return integer malformed
---@return boolean completed
---@return string[] file_messages
function M.parse(raw, index, output)
  ---@type table<string, neotest.Result>
  local results = {}
  ---@type table<integer, neotest.Tree|false>
  local by_id = {}
  ---@type table<integer, neotest.Tree?>
  local active = {}
  local file_messages, position_messages = {}, {}
  local malformed = 0
  local completed = false

  for line in raw:gmatch("[^\r\n]+") do
    local event = decode(line)
    if not event then
      malformed = malformed + 1
    else
      local data, kind = event.data, event.type
      local depth = data.nesting or 0
      local event_file = data.entryFile or data.file
      local in_file = same_file(index, event_file)
        or (not event_file and data.testId and by_id[data.testId])
      if is_file_event(index, data) then
        if kind == "test:fail" then
          completed = true
          record_result(results, index.file:data().id, completed_result(event, output))
        elseif kind == "test:pass" then
          completed = true
        end
      elseif
        in_file
        and (
          kind == "test:enqueue"
          or kind == "test:start"
          or kind == "test:pass"
          or kind == "test:fail"
        )
      then
        local parent = data.parentId and by_id[data.parentId] or nil
        if not data.parentId then
          parent = active[depth - 1]
        end
        local node = (data.testId and by_id[data.testId])
          or find_position(index, data, parent or nil)
        if data.testId then
          by_id[data.testId] = node or false
        end
        if kind == "test:start" then
          active[depth] = node or nil
        elseif kind == "test:pass" or kind == "test:fail" then
          completed = true
          if node and should_report(node:data(), event, index) then
            local result = completed_result(event, output)
            record_result(results, node:data().id, result)
            if result.status == Status.skipped then
              for _, child in node:iter() do
                if child.id ~= node:data().id then
                  record_result(results, child.id, {
                    status = Status.skipped,
                    short = child.name .. ": skipped",
                    output = output,
                  })
                end
              end
            end
          end
          active[depth] = nil
        end
      elseif
        in_file
        and data.message
        and (kind == "test:diagnostic" or kind == "test:stdout" or kind == "test:stderr")
      then
        local node = data.testId and by_id[data.testId]
          or (data.line and find_position(index, data, nil))
        local messages = file_messages
        if node then
          local id = node:data().id
          position_messages[id] = position_messages[id] or {}
          messages = position_messages[id]
        end
        table.insert(messages, ("[%s] %s"):format(kind:sub(6), data.message:gsub("%s+$", "")))
      end
    end
  end

  position_messages[index.file:data().id] = file_messages
  for id, result in pairs(results) do
    append_messages(result, position_messages[id] or {})
  end
  return results, malformed, completed, file_messages
end

---@param output string?
---@return string?
local function console_excerpt(output)
  if not output or output == "" then
    return
  end
  local file = io.open(output, "rb")
  if not file then
    return
  end
  local data = file:read(4097)
  file:close()
  if not data then
    return
  end

  -- Keep the full log available through result.output.
  local truncated = #data > 4096
  local excerpt = vim.trim(data:sub(1, 4096):gsub("\27%[[%d;]*m", ""))
  if excerpt ~= "" then
    return truncated and (excerpt .. "\n…") or excerpt
  end
end

---@param results table<string, neotest.Result>
---@param strategy neotest.StrategyResult
---@param id string
---@param reason string
local function report_run_failure(results, strategy, id, reason)
  local message = reason
  if strategy.code ~= 0 then
    message = ("%s (Node.js exited with code %d)"):format(message, strategy.code)
  end
  local excerpt = console_excerpt(strategy.output)
  local short = excerpt and (message .. "\n\n" .. excerpt) or message
  local result = results[id]
  if result and result.status == Status.failed then
    result.short = (result.short or "") .. "\n\n" .. short
    result.errors = result.errors or {}
    table.insert(result.errors, { message = message })
  else
    results[id] = {
      status = Status.failed,
      short = short,
      output = strategy.output,
      errors = { { message = message } },
    }
  end
end

---@param raw string?
---@param index neotest-nodejs.PositionIndex
---@param selection neotest.Position
---@param strategy neotest.StrategyResult
---@return table<string, neotest.Result>
function M.final(raw, index, selection, strategy)
  local results, malformed, completed, file_messages = M.parse(raw or "", index, strategy.output)
  local file_id = index.file:data().id
  local file_has_messages = results[file_id] ~= nil

  if raw == nil then
    report_run_failure(results, strategy, selection.id, "Could not read the Node.js test report")
  elseif malformed > 0 then
    local id = results[selection.id] and file_id or selection.id
    report_run_failure(
      results,
      strategy,
      id,
      ("Node.js test report contains %d invalid line(s)"):format(malformed)
    )
  end

  if selection.type ~= types.PositionType.file and not results[selection.id] then
    local reason = ('Node.js did not report a result for "%s"'):format(selection.name)
    report_run_failure(results, strategy, selection.id, reason)
  elseif next(results) == nil then
    if strategy.code == 0 and completed and #index.file:children() == 0 then
      results[file_id] = { status = Status.passed, output = strategy.output }
    else
      report_run_failure(results, strategy, file_id, "Node.js did not report any test results")
    end
  end

  if strategy.code ~= 0 then
    local failed = false
    for _, result in pairs(results) do
      failed = failed or result.status == Status.failed
    end
    if not failed then
      report_run_failure(
        results,
        strategy,
        file_id,
        "Node.js execution failed after reporting test results"
      )
    end
  end

  if #file_messages > 0 and not file_has_messages then
    if not results[file_id] and selection.type == types.PositionType.file then
      results[file_id] = {
        status = strategy.code == 0 and Status.passed or Status.failed,
        output = strategy.output,
      }
    end
    if results[file_id] then
      append_messages(results[file_id], file_messages)
    end
  end

  return results
end

return M
