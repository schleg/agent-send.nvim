-- Rex backend (https://rex.superlogical.com). A pane is a "block"; pane ids
-- are full block ids. Unlike tmux, Rex reports each block's foreground
-- process and its terminal modes.
--
-- Every call passes the block id as the session too (`-s ID -b ID`): Rex
-- resolves a block id given as a session to the session holding the block.
-- Without -s, Rex only finds blocks in Neovim's own session.

local processes = require("agent-send.processes")
local system = require("agent-send.system")

---@param id string
---@param method string
---@return table?, string?
local function call(id, method)
  return system.json({ "rex", "block", "call", "-s", id, "-b", id, method })
end

local function available()
  return vim.env.REX_BLOCK ~= nil
end

local function panes(scope)
  local self_id = vim.env.REX_BLOCK
  local info, err = system.json({ "rex", "block", "inspect", self_id, "--json" })
  if not info then
    return nil, err
  end
  if type(info.session_id) ~= "string" then
    return nil, "`rex block inspect` gave no session id"
  end
  local own_window = type(info.block) == "table" and info.block.window_id or nil

  -- Sessions to search, with a label to show when there are several
  local sessions = { { id = info.session_id } }
  if scope == "all" then
    local data
    data, err = system.json({ "rex", "ls", "--json" })
    if not data then
      return nil, err
    end
    sessions = {}
    for _, s in ipairs(data.sessions or {}) do
      if type(s.session_id) == "string" then
        table.insert(sessions, { id = s.session_id, label = s.label })
      end
    end
  end

  local listings = system.run_all(vim.tbl_map(function(s)
    return { "rex", "block", "ls", "-s", s.id, "--json" }
  end, sessions))

  local blocks = {}
  for i, s in ipairs(sessions) do
    local data = system.decode(listings[i])
    for _, blk in ipairs(data and data.blocks or {}) do
      local id = blk.block_id
      -- Only terminal blocks take text input; skip Neovim's own block
      if
        type(id) == "string"
        and id ~= self_id
        and (blk.flavor or ""):find("^com%.superlogical%.terminal")
        and (scope ~= "window" or blk.window_id == own_window)
      then
        table.insert(blocks, { id = id, label = blk.label or "", session = s.label })
      end
    end
  end

  local cmds = {}
  for _, blk in ipairs(blocks) do
    table.insert(cmds, { "rex", "block", "call", "-s", blk.id, "-b", blk.id, "process" })
    table.insert(cmds, { "rex", "block", "call", "-s", blk.id, "-b", blk.id, "title" })
  end
  local results = system.run_all(cmds)
  -- Rex gives the foreground process's argv0 but not its arguments, so a
  -- script agent (`node .../pi`) shows only "node". Look up the full command
  -- line by pid. Blocks on other hosts aren't in this `ps`.
  local by_pid = {}
  for _, proc in ipairs(processes.list()) do
    by_pid[proc.pid] = proc.names
  end

  local panes = {}
  for i, blk in ipairs(blocks) do
    local fg = (system.decode(results[2 * i - 1]) or {}).foreground or {}
    local title = (system.decode(results[2 * i]) or {}).title or ""
    -- name can be a versioned binary (Claude Code's is e.g. "2.1.345"), so
    -- use argv0 and the invoked path too
    local names = {
      processes.base_name(fg.argv0),
      processes.base_name(fg.invoked_path),
      processes.base_name(fg.name),
    }
    vim.list_extend(names, by_pid[fg.pid] or {})
    local where = blk.session and (blk.session .. "/" .. blk.label) or blk.label
    table.insert(panes, {
      id = blk.id,
      pid = fg.pid,
      cwd = type(fg.cwd) == "string" and fg.cwd or nil,
      label = string.format("%-12s %-12s %s", where, processes.agent_name(names) or names[1], title),
      names = names,
    })
  end
  return panes
end

-- Checks that a remembered block still runs the same program (e.g. the
-- agent didn't exit back to a shell)
local function foreground(id)
  local proc = call(id, "process")
  return proc and type(proc.foreground) == "table" and proc.foreground.pid or nil
end

local function send(id, text)
  -- `rex send` types bytes exactly as given, so do what a terminal paste does
  local modes, err = call(id, "modes")
  if not modes then
    return err
  end
  local bracketed = false
  for _, m in ipairs(modes.modes or {}) do
    if m.number == 2004 then
      bracketed = m.set == true
    end
  end
  -- A paste-end marker inside the text would end the paste early and turn
  -- the rest into typed input
  text = text:gsub("\27%[201~", "")
  text = text:gsub("\r?\n", "\r")
  if bracketed then
    text = "\27[200~" .. text .. "\27[201~"
  end
  local _
  _, err = system.run({ "rex", "send", "-s", id, "-b", id }, text)
  return err
end

local function enter(id)
  local _, err = system.run({ "rex", "send-key", "-s", id, "-b", id, "enter" })
  return err
end

-- The Rex app showing Neovim's session: the one app attached to it. nil when
-- no app is attached, or several are (e.g. two Macs), since then there's no
-- telling which one you're looking at.
---@return string? client_id
local function own_app()
  local data = system.json({ "rex", "client", "ls", "-s", vim.env.REX_BLOCK, "--json" })
  local apps = {}
  for _, client in ipairs(data and data.clients or {}) do
    if type(client.info) == "table" and client.info.kind == "app" and type(client.client_id) == "string" then
      table.insert(apps, client.client_id)
    end
  end
  return #apps == 1 and apps[1] or nil
end

-- Set after the first refusal from the app
local warned_app = false

-- `rex focus` only changes the focused block inside the block's session; the
-- app keeps showing the session it shows. When the block is in another
-- session than Neovim's, ask the app to show that session and window.
-- This is a separate step so an option can turn it off later.
---@param id string
local function show_in_app(id)
  -- -s: without it, inspect only finds blocks in Neovim's own session
  local target = system.json({ "rex", "block", "inspect", "-s", id, id, "--json" })
  local own = system.json({ "rex", "block", "inspect", vim.env.REX_BLOCK, "--json" })
  if not (target and own) or target.session_id == own.session_id or type(target.session_id) ~= "string" then
    return
  end
  local app = own_app()
  if not app then
    return
  end
  local cmd = { "rex", "-C", app, "do", "session.select", "session_id=" .. target.session_id }
  if type(target.block) == "table" and type(target.block.window_id) == "string" then
    table.insert(cmd, "window_id=" .. target.block.window_id)
  end
  local _, err = system.run(cmd)
  -- e.g. the app's Remote Control setting is off. Say so once, not on every send.
  if err and not warned_app then
    warned_app = true
    system.notify("rex: could not show the agent's session in the app: " .. err, vim.log.levels.WARN)
  end
end

local function focus(id)
  local _, err = system.run({ "rex", "focus", "-s", id, id })
  if err then
    return system.notify("rex: could not focus the agent's block: " .. err, vim.log.levels.WARN)
  end
  show_in_app(id)
end

-- A typed table literal, so LuaLS reports any missing interface function
---@type agent_send.Backend
return {
  available = available,
  panes = panes,
  foreground = foreground,
  send = send,
  enter = enter,
  focus = focus,
}
