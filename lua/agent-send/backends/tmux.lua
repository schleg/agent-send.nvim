-- tmux backend. Pane ids are tmux's, e.g. "%3".

local processes = require("agent-send.processes")
local system = require("agent-send.system")

local function available()
  return vim.env.TMUX ~= nil
end

-- list-panes flags per scope. Without -a, tmux lists around the -t target,
-- which is Neovim's own pane.
local scope_flags = {
  window = {},
  session = { "-s" },
  all = { "-a" },
}

local function panes(scope)
  local cmd = vim.list_extend({ "tmux", "list-panes" }, scope_flags[scope] or scope_flags.session)
  if scope ~= "all" and vim.env.TMUX_PANE then
    vim.list_extend(cmd, { "-t", vim.env.TMUX_PANE })
  end
  vim.list_extend(cmd, {
    "-F",
    "#{pane_id}\t#{pane_current_command}\t#{pane_title}\t#{pane_tty}\t#{pane_current_path}\t#{session_name}:#{window_index}.#{pane_index}",
  })
  local out, err = system.run(cmd)
  if not out then
    return nil, err
  end

  -- Program names on each terminal device. All processes count, not just
  -- the foreground one: tmux doesn't say which is in front.
  local by_tty = {}
  for _, proc in ipairs(processes.list()) do
    by_tty[proc.tty] = by_tty[proc.tty] or {}
    vim.list_extend(by_tty[proc.tty], proc.names)
  end

  local panes = {}
  for line in out:gmatch("[^\n]+") do
    local id, cmd_name, title, tty, cwd, loc = line:match("^([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t(.*)$")
    if id and id ~= vim.env.TMUX_PANE then
      local names = vim.list_extend({ cmd_name }, by_tty[(tty:gsub("^/dev/", ""))] or {})
      table.insert(panes, {
        id = id,
        label = string.format("%-12s %-10s %s", loc, processes.agent_name(names) or cmd_name, title),
        names = names,
        cwd = cwd ~= "" and cwd or nil,
      })
    end
  end
  return panes
end

local function send(id, text)
  local _, err = system.run({ "tmux", "load-buffer", "-b", "agent-send", "-" }, text)
  if err then
    return err
  end
  -- -p: bracketed paste (when the program asked for it), -d: delete the buffer afterwards
  _, err = system.run({ "tmux", "paste-buffer", "-p", "-d", "-b", "agent-send", "-t", id })
  return err
end

local function enter(id)
  local _, err = system.run({ "tmux", "send-keys", "-t", id, "Enter" })
  return err
end

local function focus(id)
  system.run({ "tmux", "switch-client", "-t", id })
  system.run({ "tmux", "select-window", "-t", id })
  system.run({ "tmux", "select-pane", "-t", id })
end

-- A typed table literal, so LuaLS reports any missing interface function
---@type agent_send.Backend
return {
  available = available,
  panes = panes,
  send = send,
  enter = enter,
  focus = focus,
}
