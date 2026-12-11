-- Program names: reading them from `ps`, and matching them against the
-- agents list. Public, so a custom backend can reuse it.

local config = require("agent-send.config")
local system = require("agent-send.system")

local M = {}

--- Program name from a path or argv0: "/usr/local/bin/codex" -> "codex",
--- "-zsh" (login shell) -> "zsh", "codex.js" -> "codex".
---@param s? string
---@return string
function M.base_name(s)
  return (vim.fs.basename(s or ""):gsub("^%-", ""):gsub("%.[%w]+$", ""))
end

-- JS runtimes that run an agent as a script: `ps` shows the runtime first
-- (`node /Users/me/.pi/.../node_modules/.bin/pi`), so the script names it.
local script_runners = { node = true, bun = true }

--- Program names in a `ps` command line: the program, plus the script when the
--- program is a JS runtime. Other arguments are ignored, so `nvim claude.md`
--- doesn't look like an agent.
---@param args string
---@return string[]
function M.program_names(args)
  local words = vim.split(vim.trim(args), "%s+", { trimempty = true })
  local prog = M.base_name(words[1])
  local names = { prog }
  if script_runners[prog] then
    for i = 2, #words do
      if words[i]:sub(1, 1) ~= "-" then
        table.insert(names, M.base_name(words[i]))
        break
      end
    end
  end
  return names
end

---@class agent_send.Process
---@field pid integer
---@field tty string   as `ps` prints it: "ttys004" (macOS), "pts/3" (Linux), "??"/"?" for none
---@field names string[]

--- Every process, from one `ps` call. Terminals report a pane's device or
--- foreground pid but not the script a runtime runs, and Claude Code's
--- process name is its version (e.g. "2.1.345"), so `ps` fills the gaps.
---@return agent_send.Process[]
function M.list()
  local out = system.run({ "ps", "-A", "-o", "pid=,tty=,args=" })
  local list = {}
  for line in (out or ""):gmatch("[^\n]+") do
    local pid, tty, args = line:match("^%s*(%d+)%s+(%S+)%s+(.+)$")
    if pid then
      table.insert(list, { pid = tonumber(pid), tty = tty, names = M.program_names(args) })
    end
  end
  return list
end

--- The first of `names` that is in the agents list, or nil.
---@param names? string[]
---@return string?
function M.agent_name(names)
  for _, name in ipairs(names or {}) do
    name = name:lower()
    for _, agent in ipairs(config.values.agents) do
      if name == agent:lower() then
        return name
      end
    end
  end
  return nil
end

---@param names? string[]
---@return boolean
function M.is_agent(names)
  return M.agent_name(names) ~= nil
end

return M
