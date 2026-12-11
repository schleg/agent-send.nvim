-- Running external commands (tmux, rex, ps) with a time limit, so a command
-- that hangs can't freeze Neovim.

local M = {}

-- Longest wait for one command, or for one batch in run_all(). Tests lower it.
M.timeout_ms = 5000

---@param cmd string[]
---@param r vim.SystemCompleted
---@return string? err nil when the command succeeded
local function failure(cmd, r)
  if r.code == 124 then
    return string.format("`%s` timed out after %d ms", table.concat(cmd, " "), M.timeout_ms)
  end
  if r.code ~= 0 then
    local out = (r.stderr and r.stderr ~= "") and r.stderr or (r.stdout or "")
    return vim.trim(out) ~= "" and vim.trim(out) or ("`" .. cmd[1] .. "` exited with code " .. r.code)
  end
end

---@param cmd string[]
---@param stdin? string
---@return vim.SystemObj|nil, string? err
local function start(cmd, stdin)
  local ok, obj = pcall(vim.system, cmd, { stdin = stdin, text = true })
  if not ok then
    return nil, tostring(obj)
  end
  return obj
end

--- Run a command and wait for it.
---@param cmd string[]
---@param stdin? string
---@return string? stdout, string? err
function M.run(cmd, stdin)
  local obj, err = start(cmd, stdin)
  if not obj then
    return nil, err
  end
  local r = obj:wait(M.timeout_ms)
  err = failure(cmd, r)
  if err then
    return nil, err
  end
  return r.stdout or ""
end

--- Start every command at once, then wait for all of them, sharing one time
--- limit. Returns each command's stdout, or false where it failed.
---@param cmds string[][]
---@return (string|false)[]
function M.run_all(cmds)
  local objs = {}
  for i, cmd in ipairs(cmds) do
    objs[i] = start(cmd) or false
  end
  local deadline = vim.uv.now() + M.timeout_ms
  local out = {}
  for i, obj in ipairs(objs) do
    out[i] = false
    if obj then
      local r = obj:wait(math.max(1, deadline - vim.uv.now()))
      if not failure(cmds[i], r) then
        out[i] = r.stdout or ""
      end
    end
  end
  return out
end

--- Decode a command's JSON output.
---@param text string|false|nil
---@return table?
function M.decode(text)
  if not text then
    return nil
  end
  local ok, data = pcall(vim.json.decode, text)
  return ok and type(data) == "table" and data or nil
end

--- Run a command and decode its JSON output.
---@param cmd string[]
---@return table?, string? err
function M.json(cmd)
  local out, err = M.run(cmd)
  if not out then
    return nil, err
  end
  local data = M.decode(out)
  if not data then
    return nil, "could not parse the output of `" .. table.concat(cmd, " ", 1, math.min(#cmd, 3)) .. "`"
  end
  return data
end

---@param msg string
---@param level? integer
function M.notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = "agent-send" })
end

return M
