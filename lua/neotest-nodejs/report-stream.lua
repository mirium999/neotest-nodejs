local nio = require("nio")
local uv = require("neotest-nodejs.compat").uv

local M = {}

---@class neotest-nodejs.ReportStream
---@field next async fun(): string?
---@field finish fun(consume: fun(chunk: string)): boolean
---@field close fun()

---@param path string
---@return neotest-nodejs.ReportStream
function M.open(path)
  local offset = 0
  local stopped = false
  local watcher
  local changed = nio.control.event()

  local function read()
    local fd = uv.fs_open(path, "r", 438)
    if not fd then
      return
    end
    -- The report is local and append-only. Keep the read bounded and close the
    -- descriptor before yielding, including when a read fails.
    local chunk = uv.fs_read(fd, 65536, offset)
    uv.fs_close(fd)
    if chunk then
      offset = offset + #chunk
    end
    return chunk
  end

  local function stop()
    if stopped then
      return
    end
    stopped = true
    if watcher then
      watcher:stop()
      watcher:close()
      watcher = nil
    end
    changed.set()
  end

  local function close()
    stop()
    uv.fs_unlink(path)
  end

  local function watch()
    -- Node creates the report after the process starts, so watch its directory.
    local dir, name = vim.fs.dirname(path), vim.fs.basename(path)
    local handle = uv.new_fs_event()
    if not handle then
      return
    end
    local started = handle:start(dir, {}, function(err, filename)
      if err or not filename or filename == name then
        vim.schedule(function()
          if err then
            stop()
          else
            changed.set()
          end
        end)
      end
    end)
    if not started then
      handle:close()
      return
    end
    handle:unref()
    watcher = handle
  end

  return {
    next = function()
      if stopped then
        return
      end
      if not watcher then
        watch()
      end
      while not stopped do
        changed.clear()
        local chunk = read()
        if chunk and chunk ~= "" then
          return chunk
        end
        if not watcher then
          return
        end
        changed.wait()
      end
    end,
    finish = function(consume)
      stop()
      local ok, readable = pcall(function()
        while true do
          local chunk = read()
          if not chunk or chunk == "" then
            return chunk ~= nil
          end
          consume(chunk)
        end
      end)
      close()
      if not ok then
        error(readable, 0)
      end
      return readable
    end,
    close = close,
  }
end

return M
