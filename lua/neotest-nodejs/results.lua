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

---@alias neotest-nodejs.PositionEventKind "test:enqueue"|"test:start"|"test:pass"|"test:fail"
---@alias neotest-nodejs.MessageEventKind "test:diagnostic"|"test:stdout"|"test:stderr"

---@class neotest-nodejs.NodeEvent
---@field type neotest-nodejs.PositionEventKind|neotest-nodejs.MessageEventKind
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

local position_events = {
  ["test:enqueue"] = true,
  ["test:start"] = true,
  ["test:pass"] = true,
  ["test:fail"] = true,
}
local message_events = {
  ["test:diagnostic"] = true,
  ["test:stdout"] = true,
  ["test:stderr"] = true,
}

local function valid_flags(data)
  for _, key in ipairs({ "skip", "todo" }) do
    local value = data[key]
    if value ~= nil and type(value) ~= "boolean" and type(value) ~= "string" then
      return false
    end
  end
  return true
end

---@param line string
---@return neotest-nodejs.NodeEvent|false|nil event False for events the adapter does not consume.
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
  local kind = event.type
  if not position_events[kind] and not message_events[kind] then
    return false
  end
  local data = event.data
  if
    (message_events[kind] and type(data.message) ~= "string")
    or (position_events[kind] and not (data.name or data.testId or data.line))
  then
    return
  end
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
  if not valid_flags(data) then
    return
  end
  local details = data.details
  if details ~= nil then
    if type(details) ~= "table" or not valid_flags(details) then
      return
    end
    if details.type ~= nil and type(details.type) ~= "string" then
      return
    end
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
  local positions = data.name and (index.by_name[data.name] or {})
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
---@return neotest.Result
local function completed_result(event)
  local data = event.data
  local details = data.details or {}
  local failed = event.type == "test:fail"
  local skipped = data.skip or data.todo or details.skip or details.todo
  local status = skipped and Status.skipped or (failed and Status.failed or Status.passed)
  local result = {
    status = status,
    short = (data.name or "Node.js test") .. ": " .. status,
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

---@class neotest-nodejs.Report
---@field index neotest-nodejs.PositionIndex
---@field results table<string, neotest.Result>
---@field by_id table<integer, neotest.Tree|false>
---@field active table<integer, neotest.Tree?>
---@field messages table<string, string[]>
---@field dirty table<string, boolean>
---@field malformed integer
---@field completed boolean
---@field pending string
local Report = {}
Report.__index = Report

---@param index neotest-nodejs.PositionIndex
---@return neotest-nodejs.Report
function M.new(index)
  return setmetatable({
    index = index,
    results = {},
    by_id = {},
    active = {},
    messages = {},
    dirty = {},
    malformed = 0,
    completed = false,
    pending = "",
  }, Report)
end

---@param id string
---@param result neotest.Result
function Report:record(id, result)
  record_result(self.results, id, result)
  self.dirty[id] = true
end

---@param line string
function Report:consume_line(line)
  if line == "" or line == "\r" then
    return
  end
  local event = decode(line)
  if event == nil then
    self.malformed = self.malformed + 1
    return
  elseif not event then
    return
  end
  local index = self.index
  local data, kind = event.data, event.type
  local depth = data.nesting or 0
  local event_file = data.entryFile or data.file
  local in_file = same_file(index, event_file)
    or (not event_file and data.testId and self.by_id[data.testId])
  if is_file_event(index, data) then
    if kind == "test:fail" then
      self.completed = true
      self:record(index.file:data().id, completed_result(event))
    elseif kind == "test:pass" then
      self.completed = true
    end
  elseif in_file and position_events[kind] then
    local parent = data.parentId and self.by_id[data.parentId] or nil
    if not data.parentId then
      parent = self.active[depth - 1]
    end
    local node = (data.testId and self.by_id[data.testId])
      or find_position(index, data, parent or nil)
    if data.testId then
      self.by_id[data.testId] = node or false
    end
    if kind == "test:start" then
      self.active[depth] = node or nil
    elseif kind == "test:pass" or kind == "test:fail" then
      self.completed = true
      if node and should_report(node:data(), event, index) then
        local result = completed_result(event)
        self:record(node:data().id, result)
        if result.status == Status.skipped then
          for _, child in node:iter() do
            if child.id ~= node:data().id then
              self:record(child.id, {
                status = Status.skipped,
                short = child.name .. ": skipped",
              })
            end
          end
        end
      end
      self.active[depth] = nil
    end
  elseif in_file and data.message and message_events[kind] then
    local node = data.testId and self.by_id[data.testId]
      or (data.line and find_position(index, data, nil))
    local id = node and node:data().id or index.file:data().id
    local messages = self.messages[id] or {}
    self.messages[id] = messages
    table.insert(messages, ("[%s] %s"):format(kind:sub(6), data.message:gsub("%s+$", "")))
    if self.results[id] then
      self.dirty[id] = true
    end
  end
end

---@param chunk string
function Report:push(chunk)
  local data = self.pending .. chunk
  local offset = 1
  while true do
    local newline = data:find("\n", offset, true)
    if not newline then
      self.pending = data:sub(offset)
      return
    end
    self:consume_line(data:sub(offset, newline - 1))
    offset = newline + 1
  end
end

---@param ids table<string, any>
---@param output string?
---@return table<string, neotest.Result>
function Report:snapshot(ids, output)
  local results = {}
  for id in pairs(ids) do
    local result = vim.deepcopy(self.results[id])
    result.output = output
    append_messages(result, self.messages[id] or {})
    results[id] = result
  end
  return results
end

---@return table<string, neotest.Result>
function Report:changes()
  local results = self:snapshot(self.dirty)
  self.dirty = {}
  return results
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

---@param readable boolean
---@param selection neotest.Position
---@param strategy neotest.StrategyResult
---@return table<string, neotest.Result>
function Report:final(readable, selection, strategy)
  self:consume_line(self.pending)
  self.pending = ""
  local results = self:snapshot(self.results, strategy.output)
  local index = self.index
  local file_id = index.file:data().id
  local file_messages = self.messages[file_id] or {}
  local file_has_messages = results[file_id] ~= nil

  if not readable then
    report_run_failure(results, strategy, selection.id, "Could not read the Node.js test report")
  elseif self.malformed > 0 then
    local id = results[selection.id] and file_id or selection.id
    report_run_failure(
      results,
      strategy,
      id,
      ("Node.js test report contains %d invalid line(s)"):format(self.malformed)
    )
  end

  if selection.type ~= types.PositionType.file and not results[selection.id] then
    local reason = ('Node.js did not report a result for "%s"'):format(selection.name)
    report_run_failure(results, strategy, selection.id, reason)
  elseif next(results) == nil then
    if strategy.code == 0 and self.completed and #index.file:children() == 0 then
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
