-- Drives agent-send inside a real tmux pane or Rex block, for tests/live/run.sh.
-- Settings come from the environment:
--   OUT    directory for the log (<TAG>.log) and the done marker (<TAG>.done)
--   TAG    name of this run
--   FILE   file to open
--   SCOPE  the scope option (default "session")
--   PICK   picker answer: "cancel" (default) or "id:<pane id>"
--   STEPS  comma-separated: send | send! | ask | file | file-range |
--          prompt:<name> | target! | reset |
--          mark:<name> (create OUT/<name>) | wait:<name> (wait for OUT/<name>)

-- The driver replaces vim.notify and vim.ui functions on purpose
---@diagnostic disable: duplicate-set-field

local out, tag = assert(vim.env.OUT), assert(vim.env.TAG)
local log = {}
local function L(line)
  table.insert(log, line)
end

local function finish()
  vim.fn.writefile(log, out .. "/" .. tag .. ".log")
  vim.fn.writefile({}, out .. "/" .. tag .. ".done")
  vim.cmd("qa!")
end

-- Any error still writes the log, so run.sh reports it instead of timing out
local ok, err = pcall(function()
  vim.notify = function(msg)
    L("NOTIFY " .. msg)
  end
  vim.ui.select = function(items, opts, cb)
    L("PICKER " .. #items)
    local want = (vim.env.PICK or ""):match("^id:(.+)$")
    for _, item in ipairs(items) do
      L("ROW " .. opts.format_item(item))
    end
    for _, item in ipairs(items) do
      if want and item.id == want then
        L("PICKED " .. item.id)
        return cb(item)
      end
    end
    cb(nil)
  end
  vim.ui.input = function(_, cb)
    cb("why does this return a + b?")
  end

  local as = require("agent-send")
  as.setup({ scope = vim.env.SCOPE or "session", submit_delay_ms = 50 })
  vim.cmd.edit(assert(vim.env.FILE))

  for step in vim.gsplit(vim.env.STEPS or "", ",", { trimempty = true }) do
    local name = step:match("^mark:(.+)$")
    local waited = step:match("^wait:(.+)$")
    local prompt = step:match("^prompt:(.+)$")
    if step == "send" then
      vim.cmd("2,3AgentSend")
    elseif step == "send!" then
      vim.cmd("1AgentSend!")
    elseif step == "ask" then
      as.ask(6, 6)
    elseif step == "file" then
      vim.cmd("AgentFile")
    elseif step == "file-range" then
      vim.cmd("2,3AgentFile")
    elseif prompt then
      vim.cmd("2,3AgentPrompt " .. prompt)
    elseif step == "reset" then
      vim.cmd("AgentReset")
    elseif step == "target!" then
      vim.cmd("AgentTarget!")
    elseif name then
      vim.fn.writefile({}, out .. "/" .. name)
    elseif waited then
      if not vim.wait(15000, function()
        return vim.uv.fs_stat(out .. "/" .. waited) ~= nil
      end, 100) then
        error("timed out waiting for " .. waited)
      end
    else
      error("unknown step: " .. step)
    end
    -- Let a delayed Enter go out before the next step
    vim.wait(300)
  end
end)
if not ok then
  L("ERROR " .. tostring(err))
end
finish()
