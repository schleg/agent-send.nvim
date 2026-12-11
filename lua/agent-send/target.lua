-- Choosing the pane to send to: the pinned one, the remembered one, the one
-- agent found by its programs, or the user's pick.

local backends = require("agent-send.backends")
local config = require("agent-send.config")
local processes = require("agent-send.processes")
local system = require("agent-send.system")

local M = {}

---@class agent_send.Choice
---@field backend string
---@field pane agent_send.Pane

-- The pane chosen this session, by detection or the picker
---@type agent_send.Choice?
local remembered = nil

--- Forget the remembered pane, so the next send looks for the agent again.
---@return boolean had whether a pane was remembered
function M.forget()
  local had = remembered ~= nil
  remembered = nil
  return had
end

--- Short description for messages: "claude (%3)".
---@param pane agent_send.Pane
---@return string
function M.describe(pane)
  local id = pane.id
  if #id > 14 then
    id = "…" .. id:sub(-6)
  end
  local agent = processes.agent_name(pane.names)
  return agent and string.format("%s (%s)", agent, id) or ("pane " .. id)
end

---@param name string
---@param backend agent_send.Backend
---@param pane agent_send.Pane
---@param cb fun(name: string, backend: agent_send.Backend?, pane: agent_send.Pane?)
local function choose(name, backend, pane, cb)
  remembered = { backend = name, pane = pane }
  cb(name, backend, pane)
end

--- Find the pane to send to, then call cb. For the clipboard fallback, cb
--- gets no backend and no pane. cb may run later (after the picker) or never
--- (picker cancelled, no panes).
---@param force_pick boolean always show the picker
---@param cb fun(name: string, backend: agent_send.Backend?, pane: agent_send.Pane?)
---@param scope? agent_send.Scope panes to search; nil = the scope option
function M.resolve(force_pick, cb, scope)
  scope = scope or config.values.scope
  local name = config.values.backend or backends.detect()
  if name == "clipboard" then
    return cb(name, nil, nil)
  end
  local backend = backends.get(name)
  if not backend then
    return system.notify("unknown backend: " .. name, vim.log.levels.ERROR)
  end

  if not force_pick then
    if config.values.target then
      return cb(name, backend, { id = config.values.target, label = config.values.target, names = {} })
    end
    if remembered and remembered.backend == name then
      local pane = remembered.pane
      -- Backends that report a foreground pid: drop the remembered pane if
      -- its program changed (the agent exited, leaving a shell behind)
      if not backend.foreground or pane.pid == nil or backend.foreground(pane.id) == pane.pid then
        return cb(name, backend, pane)
      end
      remembered = nil
    end
  end

  local panes, err = backend.panes(scope)
  if not panes then
    return system.notify(name .. ": could not list panes: " .. tostring(err), vim.log.levels.ERROR)
  end
  if #panes == 0 then
    return system.notify(
      string.format("%s: no other panes found (scope: %s). Start your agent in another pane first.", name, scope),
      vim.log.levels.WARN
    )
  end

  if not force_pick then
    local hits = vim.tbl_filter(function(p)
      return processes.is_agent(p.names)
    end, panes)
    if #hits == 1 then
      return choose(name, backend, hits[1], cb)
    end
  end

  -- Agent panes first
  table.sort(panes, function(a, b)
    local ia, ib = processes.is_agent(a.names), processes.is_agent(b.names)
    if ia ~= ib then
      return ia
    end
    return a.label < b.label
  end)

  vim.ui.select(panes, {
    prompt = "Send to which pane?",
    format_item = function(p)
      return (processes.is_agent(p.names) and "★ " or "  ") .. p.label
    end,
  }, function(choice)
    if choice then
      choose(name, backend, choice, cb)
    end
  end)
end

return M
