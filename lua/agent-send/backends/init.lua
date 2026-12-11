-- Backend registry. A backend connects agent-send to one terminal
-- multiplexer: it lists the panes and types text into one. Backends are
-- interchangeable (Strategy pattern): the rest of the plugin only uses the
-- interface below. tmux and Rex are built in; register_backend() adds more.

---@class agent_send.Pane
---@field id string       passed back to send/enter/focus/foreground
---@field label string    one picker row
---@field names string[]  program names running in the pane, matched against the agents list
---@field pid? integer    foreground process id, for backends that have foreground()
---@field cwd? string     the agent's working directory; file paths are sent relative to it

---@class agent_send.Backend
---@field available fun(): boolean  true when Neovim runs inside this terminal
---@field panes fun(scope: agent_send.Scope): agent_send.Pane[]?, string?  every pane in scope but Neovim's own, or nil + error
---@field send fun(id: string, text: string): string?  paste text (newlines must not submit); returns an error or nil
---@field enter fun(id: string): string?  press Enter; returns an error or nil
---@field focus? fun(id: string)  move focus to the pane
---@field foreground? fun(id: string): integer?  pid of the pane's foreground program; lets agent-send notice the agent exited

local M = {}

---@type table<string, agent_send.Backend>
local registered = {}
-- Detection order: user backends first, in registration order, then tmux
-- before rex (tmux inside Rex should use tmux panes).
---@type string[]
local user_order = {}
local builtin_order = { "tmux", "rex" }

local required = { "available", "panes", "send", "enter" }
local optional = { "focus", "foreground" }

--- Add a backend, or replace one with the same name.
---@param name string
---@param backend agent_send.Backend
function M.register(name, backend)
  if type(name) ~= "string" or name == "" or name == "clipboard" then
    error("agent-send: backend name must be a non-empty string other than 'clipboard'", 2)
  end
  if type(backend) ~= "table" then
    error("agent-send: backend '" .. name .. "' must be a table", 2)
  end
  for _, field in ipairs(required) do
    if type(backend[field]) ~= "function" then
      error(("agent-send: backend '%s' needs a function '%s'"):format(name, field), 2)
    end
  end
  for _, field in ipairs(optional) do
    if backend[field] ~= nil and type(backend[field]) ~= "function" then
      error(("agent-send: backend '%s': '%s' must be a function"):format(name, field), 2)
    end
  end
  if not registered[name] and not vim.tbl_contains(builtin_order, name) then
    table.insert(user_order, name)
  end
  registered[name] = backend
end

---@param name string
---@return agent_send.Backend?
function M.get(name)
  if registered[name] == nil and vim.tbl_contains(builtin_order, name) then
    registered[name] = require("agent-send.backends." .. name)
  end
  return registered[name]
end

--- Name of the first available backend, or "clipboard".
---@return string
function M.detect()
  for _, list in ipairs({ user_order, builtin_order }) do
    for _, name in ipairs(list) do
      local ok, available = pcall(M.get(name).available)
      if ok and available then
        return name
      end
    end
  end
  return "clipboard"
end

return M
