-- agent-send.nvim
-- Send a visual selection (with file path + line numbers) to an AI agent
-- (see agents.lua) running in another terminal pane.
--
-- Modules:
--   config     options, defaults, validation
--   agents     the agent program names
--   message    the text to send (path, lines, code, diagnostics)
--   target     which pane to send to
--   backends/  terminals: tmux, rex, and any registered with register_backend()
--   processes  program names from `ps`, matched against the agents list
--   system     running commands with a time limit
--
-- Requires Neovim 0.11+.

local backends = require("agent-send.backends")
local config = require("agent-send.config")
local message = require("agent-send.message")
local system = require("agent-send.system")
local target = require("agent-send.target")

local M = {}

-- require("agent-send").config reads the current options
setmetatable(M, {
  __index = function(_, key)
    if key == "config" then
      return config.values
    end
  end,
})

M.default_format = message.default_format

--- Paste text into the agent's pane, pressing Enter after it if submit.
--- The text is built once the pane is known, so paths can be relative to
--- the agent's directory.
---@param build fun(pane: agent_send.Pane?): string  pane is nil for the clipboard
---@param submit boolean
---@param retried? boolean
local function deliver(build, submit, retried)
  target.resolve(false, function(name, backend, pane)
    if not backend or not pane then
      vim.fn.setreg("+", build(nil))
      return system.notify("No supported terminal found. Copied to the clipboard; paste it into your agent.")
    end
    local err = backend.send(pane.id, build(pane))
    if err then
      target.forget()
      if not retried and not config.values.target then
        -- The remembered pane is probably gone; find the agent again
        return deliver(build, submit, true)
      end
      return system.notify(
        string.format("%s: could not send to %s: %s", name, target.describe(pane), err),
        vim.log.levels.ERROR
      )
    end
    if submit then
      vim.defer_fn(function()
        local e = backend.enter(pane.id)
        if e then
          system.notify(name .. ": could not press Enter: " .. e, vim.log.levels.WARN)
        end
      end, config.values.submit_delay_ms)
    end
    if config.values.focus and backend.focus then
      backend.focus(pane.id)
    end
    system.notify("Sent to " .. target.describe(pane))
  end)
end

---@param submit? boolean nil = the `submit` option
---@return boolean
local function should_submit(submit)
  if submit == nil then
    return config.values.submit
  end
  return submit
end

--- A builder for deliver() that renders ctx for the pane it goes to.
---@param ctx agent_send.Context
---@param before? string text to put first, e.g. a question
---@return fun(pane: agent_send.Pane?): string
local function rendered(ctx, before)
  return function(pane)
    return (before or "") .. message.render(message.for_pane(ctx, pane))
  end
end

--- Warn when ctx has no diagnostics. Returns true if it has some.
---@param ctx agent_send.Context
---@return boolean
local function has_diagnostics(ctx)
  if #(ctx.diagnostics or {}) > 0 then
    return true
  end
  system.notify("No diagnostics on " .. message.range_text(ctx), vim.log.levels.WARN)
  return false
end

---------------------------------------------------------------------------
-- Public API
---------------------------------------------------------------------------

--- Send lines line1..line2 of the current buffer.
---@param line1 integer
---@param line2 integer
---@param opts? { submit?: boolean }
function M.send(line1, line2, opts)
  deliver(rendered(message.context(line1, line2)), should_submit(opts and opts.submit))
end

--- Ask for a question, then send it with lines line1..line2 and press Enter.
---@param line1 integer
---@param line2 integer
function M.ask(line1, line2)
  -- Read the lines now, before the input prompt changes anything
  local ctx = message.context(line1, line2)
  vim.ui.input({ prompt = "Ask agent: " }, function(question)
    if not question or vim.trim(question) == "" then
      return
    end
    deliver(rendered(ctx, question .. "\n\n"), true)
  end)
end

--- Send lines line1..line2 with the diagnostics on them.
---@param line1 integer
---@param line2 integer
---@param opts? { submit?: boolean }
function M.send_diagnostics(line1, line2, opts)
  local ctx = message.context(line1, line2, { diagnostics = true })
  if has_diagnostics(ctx) then
    deliver(rendered(ctx), should_submit(opts and opts.submit))
  end
end

--- Send the current file's path, after the file_prefix option ("@"), with
--- "#L3-9" when given a line range.
---@param line1? integer
---@param line2? integer
function M.send_file(line1, line2)
  local ctx = message.context(line1 or 1, line2 or 1)
  local suffix = ""
  if line1 then
    suffix = ctx.start_line == ctx.end_line and ("#L" .. ctx.start_line)
      or string.format("#L%d-%d", ctx.start_line, ctx.end_line)
  end
  deliver(function(pane)
    return config.values.file_prefix .. message.for_pane(ctx, pane).path .. suffix .. " "
  end, false)
end

--- Send lines line1..line2 inside a prompt. With no name, choose the prompt
--- with the picker. Presses Enter unless the prompt has submit = false.
---@param line1 integer
---@param line2 integer
---@param name? string a prompt's name (the prompts option)
function M.prompt(line1, line2, name)
  local prompts = config.values.prompts
  local function run(prompt)
    if not prompt then
      return
    end
    local ctx = message.context(line1, line2, { diagnostics = prompt.diagnostics })
    if prompt.diagnostics and not has_diagnostics(ctx) then
      return
    end
    deliver(function(pane)
      return message.expand(prompt, message.for_pane(ctx, pane))
    end, prompt.submit ~= false)
  end
  if name and name ~= "" then
    for _, p in ipairs(prompts) do
      if p.name == name then
        return run(p)
      end
    end
    return system.notify("No prompt named '" .. name .. "'", vim.log.levels.ERROR)
  end
  if #prompts == 0 then
    return system.notify("No prompts. Add some with the prompts option.", vim.log.levels.WARN)
  end
  vim.ui.select(prompts, {
    prompt = "Prompt:",
    format_item = function(p)
      return p.name
    end,
  }, run)
end

--- Forget the remembered agent pane; the next send looks for it again.
function M.reset()
  if target.forget() then
    system.notify("Forgot the agent pane. The next send looks for it again.")
  else
    system.notify("No agent pane was remembered.")
  end
end

--- Choose the agent's pane with the picker. The choice is remembered like
--- any other, including a pane outside the scope option.
---@param opts? { scope?: agent_send.Scope } panes to list; nil = the scope option
function M.pick_target(opts)
  target.resolve(true, function(name, _, pane)
    if pane then
      system.notify(string.format("Sending to %s via %s", target.describe(pane), name))
    end
  end, opts and opts.scope)
end

--- Add a terminal backend, or replace one with the same name. See the
--- agent_send.Backend type in lua/agent-send/backends/init.lua.
---@param name string
---@param backend agent_send.Backend
function M.register_backend(name, backend)
  backends.register(name, backend)
end

---@param opts? agent_send.Options
function M.setup(opts)
  config.set(opts)
  target.forget()

  local cmd = vim.api.nvim_create_user_command
  cmd("AgentSend", function(o)
    M.send(o.line1, o.line2, { submit = o.bang or nil })
  end, { range = true, bang = true, desc = "Send lines to the agent pane (! = also press Enter)" })
  cmd("AgentAsk", function(o)
    M.ask(o.line1, o.line2)
  end, { range = true, desc = "Ask the agent a question about these lines" })
  cmd("AgentDiagnostics", function(o)
    M.send_diagnostics(o.line1, o.line2, { submit = o.bang or nil })
  end, { range = true, bang = true, desc = "Send lines with their diagnostics (! = also press Enter)" })
  cmd("AgentFile", function(o)
    if o.range > 0 then
      M.send_file(o.line1, o.line2)
    else
      M.send_file()
    end
  end, { range = true, desc = "Send the current file path (with a range: and its line numbers)" })
  cmd("AgentPrompt", function(o)
    M.prompt(o.line1, o.line2, table.concat(o.fargs, " "))
  end, {
    range = true,
    nargs = "*",
    complete = function()
      return vim.tbl_map(function(p)
        return p.name
      end, config.values.prompts)
    end,
    desc = "Send lines inside a prompt (no name: choose one)",
  })
  cmd("AgentReset", M.reset, { desc = "Forget the agent pane; the next send looks for it again" })
  cmd("AgentTarget", function(o)
    M.pick_target({ scope = o.bang and "all" or nil })
  end, { bang = true, desc = "Choose the agent pane (! = from all sessions)" })

  local km = config.values.keymaps
  local map = vim.keymap.set
  if km.send then
    map("x", km.send, ":AgentSend<CR>", { silent = true, desc = "Send selection to agent" })
    map("n", km.send, "<Cmd>AgentSend<CR>", { desc = "Send line to agent" })
  end
  if km.ask then
    map("x", km.ask, ":AgentAsk<CR>", { silent = true, desc = "Ask agent about selection" })
    map("n", km.ask, "<Cmd>AgentAsk<CR>", { desc = "Ask agent about line" })
  end
  if km.diagnostics then
    map("x", km.diagnostics, ":AgentDiagnostics<CR>", { silent = true, desc = "Send selection with diagnostics" })
    map("n", km.diagnostics, "<Cmd>AgentDiagnostics<CR>", { desc = "Send line with diagnostics" })
  end
  if km.prompt then
    map("x", km.prompt, ":AgentPrompt<CR>", { silent = true, desc = "Send selection inside a prompt" })
    map("n", km.prompt, "<Cmd>AgentPrompt<CR>", { desc = "Send line inside a prompt" })
  end
  if km.file then
    map("x", km.file, ":AgentFile<CR>", { silent = true, desc = "Send file path and lines to agent" })
    map("n", km.file, "<Cmd>AgentFile<CR>", { desc = "Send file path to agent" })
  end
  if km.target then
    map("n", km.target, "<Cmd>AgentTarget<CR>", { desc = "Choose agent pane" })
  end
end

return M
