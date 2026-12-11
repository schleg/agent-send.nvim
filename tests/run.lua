-- Tests for agent-send. Run from the repository root:
--
--   nvim --headless -u NONE -l tests/run.lua
--
-- vim.system is replaced by a fake with canned replies, so tmux, Rex and ps
-- are never run (except one real `sleep` for the timeout test). The canned
-- JSON has the shapes of real `rex` output.

-- Tests pass partial or wrong values on purpose (options, a backend missing a
-- function, failing replies) and stub vim.system with a simpler object.
---@diagnostic disable: missing-fields, missing-return-value, param-type-mismatch, assign-type-mismatch

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.rtp:prepend(root)

---------------------------------------------------------------------------
-- Harness
---------------------------------------------------------------------------
local tests = {}

---@param name string
---@param fn fun()
local function test(name, fn)
  table.insert(tests, { name = name, fn = fn })
end

local function eq(actual, expected, what)
  if not vim.deep_equal(actual, expected) then
    error(
      string.format("%s\n    expected: %s\n    actual:   %s", what or "values differ", vim.inspect(expected), vim.inspect(actual)),
      2
    )
  end
end

local function truthy(value, what)
  if not value then
    error(what or "expected a true value", 2)
  end
end

-- Stubs, undone after each test
local undo = {}
local function stub(tbl, key, value)
  table.insert(undo, { tbl, key, tbl[key] })
  tbl[key] = value
end
local function restore()
  for i = #undo, 1, -1 do
    local u = undo[i]
    u[1][u[2]] = u[3]
  end
  undo = {}
end

-- A fresh copy of the plugin, so no state leaks between tests
local function fresh()
  for name in pairs(package.loaded) do
    if name == "agent-send" or name:match("^agent%-send%.") then
      package.loaded[name] = nil
    end
  end
  return require("agent-send")
end

-- Clear the terminal variables the backends look for
local function no_terminal()
  for _, var in ipairs({ "TMUX", "TMUX_PANE", "REX_BLOCK" }) do
    stub(vim.env, var, nil)
  end
end

--- Replace vim.system. `replies` maps a command line (words joined by
--- spaces) to stdout, to { code, stdout, stderr }, or to a function of
--- (cmd, opts) returning one of those. Unknown commands fail.
---@return { cmd: string, stdin?: string }[] # every call, oldest first
local function fake_system(replies)
  local calls = {}
  stub(vim, "system", function(cmd, opts)
    local key = table.concat(cmd, " ")
    table.insert(calls, { cmd = key, stdin = opts and opts.stdin })
    local r = replies[key]
    if type(r) == "function" then
      r = r(cmd, opts)
    end
    if type(r) == "string" then
      r = { code = 0, stdout = r }
    end
    r = r or { code = 1, stderr = "no fake reply for: " .. key }
    return {
      wait = function()
        return { code = r.code or 0, stdout = r.stdout or "", stderr = r.stderr or "", signal = 0 }
      end,
    }
  end)
  return calls
end

local function commands(calls)
  return vim.tbl_map(function(c)
    return c.cmd
  end, calls)
end

local function capture_notify()
  local msgs = {}
  stub(vim, "notify", function(msg, level)
    table.insert(msgs, { msg = msg, level = level })
  end)
  return msgs
end

local function messages(msgs)
  return vim.tbl_map(function(m)
    return m.msg
  end, msgs)
end

--- Picker stub: records what was offered, then picks item `pick` (nil = cancel).
local function fake_picker(pick)
  local seen = {}
  stub(vim.ui, "select", function(items, opts, cb)
    seen.items = items
    seen.rows = vim.tbl_map(opts.format_item, items)
    cb(pick and items[pick] or nil)
  end)
  return seen
end

-- A git repository with src/a.py, opened in a new buffer
local repo = vim.fn.tempname()
vim.fn.mkdir(repo .. "/.git", "p")
vim.fn.mkdir(repo .. "/src", "p")

local function open_file(lines, ft)
  vim.cmd("enew!")
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.api.nvim_buf_set_name(buf, repo .. "/src/a" .. buf .. ".py")
  vim.bo[buf].filetype = ft or "python"
  return buf, "src/a" .. buf .. ".py"
end

--- A backend that records what it's asked to do.
local function fake_backend(panes, opts)
  opts = opts or {}
  local b = { sent = {}, entered = {}, focused = {}, listed = 0 }
  b.available = function()
    return opts.available ~= false
  end
  b.panes = function(scope)
    b.listed = b.listed + 1
    b.scope = scope
    if opts.panes_error then
      return nil, opts.panes_error
    end
    return vim.deepcopy(panes)
  end
  b.send = function(id, text)
    table.insert(b.sent, { id = id, text = text })
    return opts.send_error and opts.send_error(id) or nil
  end
  b.enter = function(id)
    table.insert(b.entered, id)
    return opts.enter_error
  end
  b.focus = function(id)
    table.insert(b.focused, id)
  end
  b.foreground = opts.foreground
  return b
end

local function pane(id, names, pid)
  return { id = id, label = "pane " .. id, names = names, pid = pid }
end

---------------------------------------------------------------------------
-- processes
---------------------------------------------------------------------------
test("program_names: the program, and the script a JS runtime runs", function()
  local p = fresh() and require("agent-send.processes")
  eq(p.program_names("claude --resume abc"), { "claude" })
  eq(p.program_names("/usr/local/bin/node /Users/me/.nvm/bin/codex"), { "node", "codex" })
  eq(p.program_names("node --use-system-ca /x/node_modules/.bin/pi --model y"), { "node", "pi" })
  eq(p.program_names("bun run.js"), { "bun", "run" })
  eq(p.program_names("nvim claude.md"), { "nvim" })
  eq(p.program_names("-zsh"), { "zsh" })
end)

test("agent_name: exact names, case ignored", function()
  local p = fresh() and require("agent-send.processes")
  eq(p.agent_name({ "zsh", "Claude" }), "claude")
  eq(p.agent_name({ "node", "pi" }), "pi")
  eq(p.agent_name({ "pip", "api", "spinner", "claude.md" }), nil)
end)

test("list: parses ps output", function()
  fake_system({
    ["ps -A -o pid=,tty=,args="] = "  12 ttys001  -zsh\n  34 ttys001  node /x/.bin/pi\n  56 ??       /usr/sbin/cron\n",
  })
  local p = fresh() and require("agent-send.processes")
  eq(p.list(), {
    { pid = 12, tty = "ttys001", names = { "zsh" } },
    { pid = 34, tty = "ttys001", names = { "node", "pi" } },
    { pid = 56, tty = "??", names = { "cron" } },
  })
end)

---------------------------------------------------------------------------
-- config
---------------------------------------------------------------------------
test("setup: an agents list replaces the defaults", function()
  local as = fresh()
  as.setup({ agents = { "my-agent" } })
  eq(as.config.agents, { "my-agent" })
  eq(#require("agent-send.agents"), 5, "agents.lua unchanged")
  as.setup({ agents = vim.list_extend(vim.deepcopy(require("agent-send.agents")), { "my-agent" }) })
  eq(#as.config.agents, 6)
end)

test("setup: rejects bad options", function()
  local as = fresh()
  for _, opts in ipairs({
    { scope = "galaxy" },
    { agents = { 1 } },
    { agents = "claude" },
    { submit_delay_ms = -1 },
    { relative_to = "home" },
    { keymaps = { nope = "x" } },
    { keymaps = { send = 1 } },
  }) do
    truthy(not pcall(as.setup, opts), "accepted " .. vim.inspect(opts))
  end
end)

test("setup: format must be a function", function()
  truthy(not pcall(fresh().setup, { format = "@{path}" }))
end)

test("setup: a prompts list replaces the defaults; bad prompts are rejected", function()
  local as = fresh()
  as.setup({ prompts = { { name = "Mine", text = "{code}" } } })
  eq(#as.config.prompts, 1)
  eq(#require("agent-send.prompts") > 1, true, "prompts.lua unchanged")
  for _, prompts in ipairs({
    { { name = "A" } },
    { { name = "", text = "x" } },
    { { name = "A", text = "x" }, { name = "A", text = "y" } },
    { { name = "A", text = "x", submit = "yes" } },
    { name = "A", text = "x" },
  }) do
    truthy(not pcall(as.setup, { prompts = prompts }), "accepted " .. vim.inspect(prompts))
  end
end)

-- Keymaps outlive fresh(): remove the default ones before checking
local function clear_keymaps()
  for _, lhs in pairs(require("agent-send.config").defaults.keymaps) do
    for _, mode in ipairs({ "n", "x" }) do
      pcall(vim.keymap.del, mode, lhs)
    end
  end
end

test("setup: creates the keymaps, and skips those set to false", function()
  clear_keymaps()
  fresh().setup({ keymaps = { diagnostics = false, file = false } })
  eq(vim.fn.maparg("<leader>as", "x", false, true).desc, "Send selection to agent")
  eq(vim.fn.maparg("<leader>as", "n", false, true).desc, "Send line to agent")
  eq(vim.fn.maparg("<leader>aa", "x", false, true).desc, "Ask agent about selection")
  eq(vim.fn.maparg("<leader>at", "n", false, true).desc, "Choose agent pane")
  eq(vim.fn.maparg("<leader>ap", "x", false, true).desc, "Send selection inside a prompt")
  eq(vim.fn.maparg("<leader>ad", "n"), "", "diagnostics = false")
  eq(vim.fn.maparg("<leader>af", "n"), "", "file = false")
  clear_keymaps()
end)

---------------------------------------------------------------------------
-- message
---------------------------------------------------------------------------
test("default_format: path relative to the git root, line range, filetype", function()
  local as = fresh()
  as.setup({})
  local _, path = open_file({ "def add(a, b):", "    return a + b" })
  local message = require("agent-send.message")
  eq(message.render(message.context(1, 2)), path .. " (lines 1-2):\n```python\ndef add(a, b):\n    return a + b\n```\n")
  eq(message.render(message.context(2, 2)), path .. " (line 2):\n```python\n    return a + b\n```\n")
  eq(message.context(2, 1).start_line, 1, "a reversed range is put in order")
end)

test("default_format: the fence is longer than any backtick run in the code", function()
  fresh().setup({})
  open_file({ "x = '```'" })
  local message = require("agent-send.message")
  truthy(message.render(message.context(1, 1)):find("````python\n", 1, true))
end)

test("format option replaces the default", function()
  local as = fresh()
  as.setup({
    format = function(ctx)
      return string.format("@%s#L%d-%d ", ctx.path, ctx.start_line, ctx.end_line)
    end,
  })
  local _, path = open_file({ "a", "b", "c" })
  local message = require("agent-send.message")
  eq(message.render(message.context(2, 3)), "@" .. path .. "#L2-3 ")
end)

test("rel_path: relative_to = \"cwd\"", function()
  local as = fresh()
  as.setup({ relative_to = "cwd" })
  local buf = open_file({ "x" })
  local cwd = vim.fn.getcwd()
  vim.fn.chdir(repo .. "/src")
  local ok, err = pcall(function()
    eq((require("agent-send.message").rel_path(buf)), "a" .. buf .. ".py")
  end)
  vim.fn.chdir(cwd)
  assert(ok, err)
end)

test("rel_path: a file outside the root is shown from ~", function()
  fresh().setup({})
  vim.cmd("enew!")
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_name(buf, vim.fn.expand("~") .. "/agent-send-outside.py")
  local cwd = vim.fn.getcwd()
  vim.fn.chdir(repo)
  local rel = require("agent-send.message").rel_path(buf)
  vim.fn.chdir(cwd)
  eq(rel, "~/agent-send-outside.py")
end)

test("rel_path: a buffer with no file", function()
  fresh().setup({})
  vim.cmd("enew!")
  eq({ require("agent-send.message").rel_path(0) }, { "[No Name]", "" })
end)

-- A real directory tree for path tests: <tmp>/proj/src/a.py
local tree = vim.fn.tempname()
vim.fn.mkdir(tree .. "/proj/src", "p")
-- A sibling whose name is a prefix of "proj"; it must exist so its real path
-- is compared like the others
vim.fn.mkdir(tree .. "/pro", "p")
vim.fn.writefile({ "x" }, tree .. "/proj/src/a.py")

test("agent_path: relative inside the agent's directory, absolute outside", function()
  local message = fresh() and require("agent-send.message")
  local file = tree .. "/proj/src/a.py"
  eq(message.agent_path(file, tree .. "/proj"), "src/a.py")
  eq(message.agent_path(file, tree .. "/proj/src/"), "a.py", "agent in a subfolder; trailing slash")
  eq(message.agent_path(file, tree .. "/proj/lib"), file, "agent elsewhere: absolute")
  eq(message.agent_path(file, tree .. "/pro"), file, "a name prefix is not a parent")
  eq(message.agent_path(tree .. "/proj/src/new.py", tree .. "/proj"), "src/new.py", "a file not saved yet")
end)

test("agent_path: symlinked directories compare by their real paths", function()
  local message = fresh() and require("agent-send.message")
  vim.uv.fs_symlink(tree .. "/proj", tree .. "/link")
  eq(message.agent_path(tree .. "/link/src/a.py", tree .. "/proj"), "src/a.py")
  eq(message.agent_path(tree .. "/proj/src/a.py", tree .. "/link"), "src/a.py")
end)

test("for_pane: only with relative_to = \"agent\" and a known directory", function()
  local as = fresh()
  local message = require("agent-send.message")
  local ctx = { path = "proj/src/a.py", abs_path = tree .. "/proj/src/a.py" }
  as.setup({})
  eq(message.for_pane(ctx, { id = "1", label = "", names = {}, cwd = tree .. "/proj/src" }).path, "a.py")
  eq(message.for_pane(ctx, { id = "1", label = "", names = {} }).path, "proj/src/a.py", "no directory")
  eq(message.for_pane(ctx, nil).path, "proj/src/a.py", "clipboard")
  as.setup({ relative_to = "git" })
  eq(message.for_pane(ctx, { id = "1", label = "", names = {}, cwd = tree .. "/proj/src" }).path, "proj/src/a.py")
end)

test("prompt placeholders", function()
  local as = fresh()
  as.setup({})
  local message = require("agent-send.message")
  local ctx = {
    path = "src/a.py",
    abs_path = "/x/src/a.py",
    start_line = 2,
    end_line = 3,
    filetype = "python",
    code = "a\nb",
    diagnostics = { { line = 3, severity = "ERROR", message = "bad" } },
  }
  eq(
    message.expand({ name = "t", text = "{file} {lines} {filetype} {unknown}\n{code}\n{diagnostics}" }, ctx),
    "src/a.py lines 2-3 python {unknown}\na\nb\n- line 3: ERROR: bad"
  )
  eq(message.expand({ name = "t", text = "Q:\n{context}" }, ctx), "Q:\n" .. message.render(ctx))
  eq(message.expand({ name = "t", text = function(c)
    return c.path .. "!"
  end }, ctx), "src/a.py!")
  eq(message.expand({ name = "t", text = "100% {file}" }, ctx), "100% src/a.py", "% in text or values")
end)

---------------------------------------------------------------------------
-- system
---------------------------------------------------------------------------
test("run: a command that hangs times out", function()
  local system = fresh() and require("agent-send.system")
  system.timeout_ms = 100
  local start = vim.uv.now()
  local out, err = system.run({ "sleep", "5" })
  eq(out, nil)
  truthy(err and err:find("timed out after 100 ms", 1, true), "error: " .. tostring(err))
  truthy(vim.uv.now() - start < 3000, "took " .. (vim.uv.now() - start) .. " ms")
end)

test("run: a failing command returns its stderr", function()
  fake_system({ ["tmux list-panes"] = { code = 1, stderr = "no server running\n" } })
  local system = fresh() and require("agent-send.system")
  local out, err = system.run({ "tmux", "list-panes" })
  eq(out, nil)
  eq(err, "no server running")
end)

test("run: a program that doesn't exist is an error, not a crash", function()
  local system = fresh() and require("agent-send.system")
  local out, err = system.run({ "agent-send-no-such-program" })
  eq(out, nil)
  truthy(type(err) == "string" and err ~= "", "error: " .. tostring(err))
end)

test("run: a failure with no output names the exit code", function()
  fake_system({ ["tmux kill-server"] = { code = 3 } })
  local system = fresh() and require("agent-send.system")
  eq({ system.run({ "tmux", "kill-server" }) }, { nil, "`tmux` exited with code 3" })
end)

test("json: output that isn't JSON is an error", function()
  fake_system({ ["rex ls --json"] = "Error: not JSON" })
  local system = fresh() and require("agent-send.system")
  eq({ system.json({ "rex", "ls", "--json" }) }, { nil, "could not parse the output of `rex ls --json`" })
end)

test("run_all: a failed command gives false; the others still give output", function()
  fake_system({ ["a"] = "one", ["b"] = { code = 1, stderr = "no" }, ["c"] = "three" })
  local system = fresh() and require("agent-send.system")
  eq(system.run_all({ { "a" }, { "b" }, { "c" } }), { "one", false, "three" })
end)

test("processes.list: ps failing gives an empty list", function()
  fake_system({ ["ps -A -o pid=,tty=,args="] = { code = 1, stderr = "ps: denied" } })
  local p = fresh() and require("agent-send.processes")
  eq(p.list(), {})
end)

---------------------------------------------------------------------------
-- backend registry
---------------------------------------------------------------------------
test("register_backend: checks the interface", function()
  local as = fresh()
  local b = fake_backend({})
  truthy(not pcall(as.register_backend, "clipboard", b), "accepted the name 'clipboard'")
  truthy(not pcall(as.register_backend, "", b), "accepted an empty name")
  truthy(not pcall(as.register_backend, "x", { available = b.available, panes = b.panes, send = b.send }))
  truthy(not pcall(as.register_backend, "x", vim.tbl_extend("force", b, { focus = "yes" })))
  truthy(pcall(as.register_backend, "x", b))
end)

test("detection: registered backends first, then tmux, then rex, then clipboard", function()
  no_terminal()
  local as = fresh()
  local backends = require("agent-send.backends")
  eq(backends.detect(), "clipboard")
  stub(vim.env, "REX_BLOCK", "block:me")
  eq(backends.detect(), "rex")
  stub(vim.env, "TMUX", "/tmp/tmux-501/default,1,0")
  eq(backends.detect(), "tmux")
  as.register_backend("off", fake_backend({}, { available = false }))
  eq(backends.detect(), "tmux", "an unavailable backend is skipped")
  as.register_backend("mine", fake_backend({}))
  eq(backends.detect(), "mine")
end)

test("register_backend: the same name replaces a backend, including a built-in", function()
  no_terminal()
  local as = fresh()
  local mine = fake_backend({ pane("1", { "claude" }) })
  as.register_backend("tmux", mine)
  stub(vim.env, "TMUX", "x")
  capture_notify()
  as.setup({})
  open_file({ "a" })
  as.send(1, 1)
  eq(#mine.sent, 1)
end)

test("detection: a backend whose available() errors is skipped", function()
  no_terminal()
  local as = fresh()
  local broken = fake_backend({})
  broken.available = function()
    error("boom")
  end
  as.register_backend("broken", broken)
  eq(require("agent-send.backends").detect(), "clipboard")
end)

---------------------------------------------------------------------------
-- choosing the pane, sending
---------------------------------------------------------------------------

--- Plugin set up with one registered fake backend.
local function with_backend(panes, backend_opts, setup_opts)
  no_terminal()
  local as = fresh()
  local b = fake_backend(panes, backend_opts)
  as.register_backend("fake", b)
  as.setup(setup_opts or {})
  return as, b
end

test("one agent pane: used without the picker, and the send is reported", function()
  local as, b = with_backend({ pane("1", { "zsh" }), pane("2", { "zsh", "claude" }) })
  local picker = fake_picker(nil)
  local msgs = capture_notify()
  local _, path = open_file({ "x = 1" })
  as.send(1, 1)
  eq(picker.rows, nil, "picker shown")
  eq(b.sent, { { id = "2", text = path .. " (line 1):\n```python\nx = 1\n```\n" } })
  eq(b.entered, {})
  eq(messages(msgs), { "Sent to claude (2)" })
  eq(b.scope, "session", "default scope")
end)

test("several agents: picker with agents first and starred; the choice is remembered", function()
  local as, b = with_backend({ pane("1", { "zsh" }), pane("2", { "codex" }), pane("3", { "pi" }) })
  local picker = fake_picker(2)
  capture_notify()
  open_file({ "x" })
  as.send(1, 1)
  eq(picker.rows, { "★ pane 2", "★ pane 3", "  pane 1" })
  eq(b.sent[1].id, "3")
  as.send(1, 1)
  eq(b.sent[2].id, "3")
  eq(b.listed, 1, "panes listed again")
end)

test("picker cancelled: nothing is sent", function()
  local as, b = with_backend({ pane("1", { "zsh" }), pane("2", { "zsh" }) })
  fake_picker(nil)
  capture_notify()
  open_file({ "x" })
  as.send(1, 1)
  eq(b.sent, {})
end)

test("remembered pane whose program changed: the agent is found again", function()
  local fg = { ["2"] = 100 }
  local as, b = with_backend({ pane("2", { "claude" }, 100) }, {
    foreground = function(id)
      return fg[id]
    end,
  })
  capture_notify()
  open_file({ "x" })
  as.send(1, 1)
  as.send(1, 1)
  eq(b.listed, 1, "same program: remembered pane reused")
  fg["2"] = 200 -- the agent exited; a shell is in front now
  as.send(1, 1)
  eq(b.listed, 2, "program changed: panes listed again")
end)

test("send fails: the remembered pane is dropped and the agent found once more", function()
  local fails = 1
  local as, b = with_backend({ pane("2", { "claude" }) }, {
    send_error = function()
      if fails > 0 then
        fails = fails - 1
        return "pane gone"
      end
    end,
  })
  local msgs = capture_notify()
  open_file({ "x" })
  as.send(1, 1)
  eq(#b.sent, 2, "tries")
  eq(b.listed, 2)
  eq(messages(msgs), { "Sent to claude (2)" })
end)

test("AgentSend!: Enter is pressed after the paste", function()
  local as, b = with_backend({ pane("2", { "claude" }) }, nil, { submit_delay_ms = 10 })
  capture_notify()
  open_file({ "x" })
  vim.cmd("1AgentSend!")
  truthy(vim.wait(1000, function()
    return #b.entered == 1
  end), "Enter not pressed")
  eq(b.entered, { "2" })
end)

test("target option: that pane is used without listing panes", function()
  local as, b = with_backend({ pane("2", { "claude" }) }, nil, { target = "%9" })
  capture_notify()
  open_file({ "x" })
  as.send(1, 1)
  eq(b.listed, 0)
  eq(b.sent[1].id, "%9")
end)

test("AgentTarget!: picks from all sessions once; the choice is then used", function()
  local as, b = with_backend({ pane("2", { "claude" }), pane("9", { "codex" }) })
  local picker = fake_picker(2)
  local msgs = capture_notify()
  open_file({ "x" })
  vim.cmd("AgentTarget!")
  eq(b.scope, "all")
  eq(#picker.rows, 2)
  eq(messages(msgs), { "Sending to codex (9) via fake" })
  as.send(1, 1)
  eq(b.sent[1].id, "9", "the picked pane")
  eq(b.listed, 1, "not searched again")
  vim.cmd("AgentTarget")
  eq(b.scope, "session", "without !, the scope option")
end)

test("scope option is passed to the backend", function()
  local as, b = with_backend({ pane("2", { "claude" }) }, nil, { scope = "all" })
  capture_notify()
  open_file({ "x" })
  as.send(1, 1)
  eq(b.scope, "all")
end)

test("no terminal: the text goes to the clipboard", function()
  no_terminal()
  local as = fresh()
  as.setup({})
  local reg = {}
  stub(vim.fn, "setreg", function(name, value)
    reg[name] = value
  end)
  local msgs = capture_notify()
  local _, path = open_file({ "x" })
  as.send(1, 1)
  eq(reg["+"], path .. " (line 1):\n```python\nx\n```\n")
  truthy(string.find(messages(msgs)[1], "clipboard", 1, true))
end)

test("AgentAsk: question, blank line, the lines; then Enter", function()
  local as, b = with_backend({ pane("2", { "claude" }) }, nil, { submit_delay_ms = 1 })
  stub(vim.ui, "input", function(_, cb)
    cb("why?")
  end)
  capture_notify()
  local _, path = open_file({ "x" })
  as.ask(1, 1)
  eq(b.sent[1].text, "why?\n\n" .. path .. " (line 1):\n```python\nx\n```\n")
  truthy(vim.wait(1000, function()
    return #b.entered == 1
  end), "Enter not pressed")
end)

test("AgentFile: @, the path and a space; file_prefix changes the @", function()
  local as, b = with_backend({ pane("2", { "claude" }) })
  capture_notify()
  local _, path = open_file({ "x" })
  as.send_file()
  eq(b.sent[1].text, "@" .. path .. " ")
  as.setup({ file_prefix = "" })
  as.send_file()
  eq(b.sent[2].text, path .. " ")
  truthy(not pcall(as.setup, { file_prefix = false }), "accepted file_prefix = false")
end)

test("AgentDiagnostics: the lines, then their diagnostics in order", function()
  local as, b = with_backend({ pane("2", { "claude" }) })
  capture_notify()
  local buf, path = open_file({ "a = 1", "b = c", "d = 2" })
  local ns = vim.api.nvim_create_namespace("agent-send-test")
  vim.diagnostic.set(ns, buf, {
    { lnum = 1, col = 4, severity = vim.diagnostic.severity.WARN, message = "unused", source = "lint" },
    { lnum = 1, col = 4, severity = vim.diagnostic.severity.ERROR, message = "undefined: c\nsee docs" },
    { lnum = 2, col = 0, severity = vim.diagnostic.severity.HINT, message = "outside the range" },
  })
  as.send_diagnostics(1, 2)
  eq(
    b.sent[1].text,
    path
      .. " (lines 1-2):\n```python\na = 1\nb = c\n```\n"
      .. "Diagnostics:\n"
      .. "- line 2: ERROR: undefined: c\n  see docs\n"
      .. "- line 2: WARN: unused [lint]\n"
  )
end)

test("AgentDiagnostics with no diagnostics: a warning, nothing sent", function()
  local as, b = with_backend({ pane("2", { "claude" }) })
  local msgs = capture_notify()
  open_file({ "a", "b" })
  as.send_diagnostics(1, 2)
  eq(b.sent, {})
  eq(messages(msgs), { "No diagnostics on lines 1-2" })
end)

test("no panes: a warning naming the scope, nothing sent", function()
  local as, b = with_backend({})
  local msgs = capture_notify()
  open_file({ "x" })
  as.send(1, 1)
  eq(b.sent, {})
  eq(msgs[1].level, vim.log.levels.WARN)
  truthy(msgs[1].msg:find("no other panes found (scope: session)", 1, true), msgs[1].msg)
end)

test("panes() fails: an error message, nothing sent", function()
  local as, b = with_backend({}, { panes_error = "server gone" })
  local msgs = capture_notify()
  open_file({ "x" })
  as.send(1, 1)
  eq(b.sent, {})
  eq(msgs, { { msg = "fake: could not list panes: server gone", level = vim.log.levels.ERROR } })
end)

test("backend option: an unknown name is an error", function()
  no_terminal()
  local as = fresh()
  as.setup({ backend = "nope" })
  local msgs = capture_notify()
  open_file({ "x" })
  as.send(1, 1)
  eq(msgs, { { msg = "unknown backend: nope", level = vim.log.levels.ERROR } })
end)

test("backend option: \"clipboard\" skips an available backend", function()
  local as, b = with_backend({ pane("2", { "claude" }) }, nil, { backend = "clipboard" })
  local reg = {}
  stub(vim.fn, "setreg", function(name, value)
    reg[name] = value
  end)
  capture_notify()
  open_file({ "x" })
  as.send(1, 1)
  eq(b.listed, 0)
  truthy(reg["+"], "nothing copied")
end)

test("send fails with target pinned: an error, no retry", function()
  local as, b = with_backend({ pane("2", { "claude" }) }, {
    send_error = function()
      return "gone"
    end,
  }, { target = "%9" })
  local msgs = capture_notify()
  open_file({ "x" })
  as.send(1, 1)
  eq(#b.sent, 1)
  eq(b.listed, 0)
  eq(msgs, { { msg = "fake: could not send to pane %9: gone", level = vim.log.levels.ERROR } })
end)

test("messages shorten long pane ids", function()
  local as = with_backend({ pane("block:01a266ee-ca88-75ad-a8ff-40109e42a8c8", { "claude" }) })
  local msgs = capture_notify()
  open_file({ "x" })
  as.send(1, 1)
  eq(messages(msgs), { "Sent to claude (…42a8c8)" })
end)

test("AgentAsk: a cancelled or blank question sends nothing", function()
  local as, b = with_backend({ pane("2", { "claude" }) })
  capture_notify()
  open_file({ "x" })
  for _, answer in ipairs({ false, "   " }) do
    stub(vim.ui, "input", function(_, cb)
      cb(answer or nil)
    end)
    as.ask(1, 1)
  end
  eq(b.sent, {})
end)

test("AgentDiagnostics!: Enter is pressed after the paste", function()
  local as, b = with_backend({ pane("2", { "claude" }) }, nil, { submit_delay_ms = 1 })
  capture_notify()
  local buf = open_file({ "a = b" })
  vim.diagnostic.set(vim.api.nvim_create_namespace("agent-send-test"), buf, {
    { lnum = 0, col = 4, severity = vim.diagnostic.severity.ERROR, message = "undefined: b" },
  })
  vim.cmd("1AgentDiagnostics!")
  eq(#b.sent, 1)
  truthy(vim.wait(1000, function()
    return #b.entered == 1
  end), "Enter not pressed")
end)

test("submit option: AgentSend presses Enter; an explicit submit = false wins", function()
  local as, b = with_backend({ pane("2", { "claude" }) }, nil, { submit = true, submit_delay_ms = 1 })
  capture_notify()
  open_file({ "x" })
  vim.cmd("1AgentSend")
  truthy(vim.wait(1000, function()
    return #b.entered == 1
  end), "Enter not pressed")
  as.send(1, 1, { submit = false })
  vim.wait(50)
  eq(#b.entered, 1)
end)

test("focus option: the backend focuses the pane after sending", function()
  local as, b = with_backend({ pane("2", { "claude" }) }, nil, { focus = true })
  capture_notify()
  open_file({ "x" })
  as.send(1, 1)
  eq(b.focused, { "2" })
end)

test("Enter fails: a warning", function()
  local as = with_backend({ pane("2", { "claude" }) }, { enter_error = "pane busy" }, { submit_delay_ms = 1 })
  local msgs = capture_notify()
  open_file({ "x" })
  as.send(1, 1, { submit = true })
  truthy(vim.wait(1000, function()
    return #msgs == 2
  end), "no warning")
  eq(msgs[2], { msg = "fake: could not press Enter: pane busy", level = vim.log.levels.WARN })
end)

test("send: the path is relative to the agent's directory, or absolute outside it", function()
  local as, b = with_backend({ { id = "2", label = "p", names = { "claude" }, cwd = tree .. "/proj/src" } })
  capture_notify()
  vim.cmd("edit! " .. tree .. "/proj/src/a.py")
  as.send(1, 1)
  eq(b.sent[1].text:match("^[^\n]*"), "a.py (line 1):")
  as.reset()
  b = select(2, with_backend({ { id = "3", label = "q", names = { "pi" }, cwd = tree } }))
  as = require("agent-send")
  vim.cmd("edit! " .. tree .. "/proj/src/a.py")
  as.send(1, 1)
  eq(b.sent[1].text:match("^[^\n]*"), "proj/src/a.py (line 1):")
  b = select(2, with_backend({ { id = "4", label = "r", names = { "pi" }, cwd = "/elsewhere" } }))
  as = require("agent-send")
  vim.cmd("edit! " .. tree .. "/proj/src/a.py")
  as.send(1, 1)
  local abs = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ":p")
  eq(b.sent[1].text:match("^[^\n]*"), abs .. " (line 1):")
  truthy(abs:find("^/"), "absolute")
end)

test("AgentFile: with a range, the line numbers too", function()
  local as, b = with_backend({ pane("2", { "claude" }) })
  capture_notify()
  local _, path = open_file({ "a", "b", "c" })
  vim.cmd("2,3AgentFile")
  vim.cmd("2AgentFile")
  vim.cmd("AgentFile")
  eq(vim.tbl_map(function(x)
    return x.text
  end, b.sent), { "@" .. path .. "#L2-3 ", "@" .. path .. "#L2 ", "@" .. path .. " " })
end)

test("AgentPrompt name: the prompt around the lines, then Enter", function()
  local as, b = with_backend({ pane("2", { "claude" }) }, nil, {
    submit_delay_ms = 1,
    prompts = { { name = "Explain it", text = "Explain {lines} of {file}:\n{code}" } },
  })
  capture_notify()
  local _, path = open_file({ "a", "b" })
  vim.cmd("1,2AgentPrompt Explain it")
  eq(b.sent[1].text, "Explain lines 1-2 of " .. path .. ":\na\nb")
  truthy(vim.wait(1000, function()
    return #b.entered == 1
  end), "Enter not pressed")
end)

test("AgentPrompt: the picker lists the prompts; submit = false skips Enter", function()
  local as, b = with_backend({ pane("2", { "claude" }) }, nil, {
    submit_delay_ms = 1,
    prompts = { { name = "One", text = "1" }, { name = "Two", text = "2 {code}", submit = false } },
  })
  local picker = fake_picker(2)
  capture_notify()
  open_file({ "x" })
  as.prompt(1, 1)
  eq(picker.rows, { "One", "Two" })
  eq(b.sent[1].text, "2 x")
  vim.wait(50)
  eq(b.entered, {})
end)

test("AgentPrompt: an unknown name is an error; a diagnostics prompt needs diagnostics", function()
  local as, b = with_backend({ pane("2", { "claude" }) }, nil, {
    prompts = { { name = "Fix", text = "{context}", diagnostics = true } },
  })
  local msgs = capture_notify()
  local buf = open_file({ "a = b" })
  as.prompt(1, 1, "Nope")
  as.prompt(1, 1, "Fix")
  eq(b.sent, {})
  eq(messages(msgs), { "No prompt named 'Nope'", "No diagnostics on line 1" })
  vim.diagnostic.set(vim.api.nvim_create_namespace("agent-send-test"), buf, {
    { lnum = 0, col = 4, severity = vim.diagnostic.severity.ERROR, message = "undefined: b" },
  })
  as.prompt(1, 1, "Fix")
  truthy(b.sent[1].text:find("- line 1: ERROR: undefined: b", 1, true), b.sent[1] and b.sent[1].text)
end)

test("AgentReset: the next send looks for the agent again", function()
  local as, b = with_backend({ pane("2", { "claude" }) })
  local msgs = capture_notify()
  open_file({ "x" })
  as.reset()
  as.send(1, 1)
  as.send(1, 1)
  eq(b.listed, 1)
  vim.cmd("AgentReset")
  as.send(1, 1)
  eq(b.listed, 2)
  eq(messages(msgs)[1], "No agent pane was remembered.")
  eq(messages(msgs)[4], "Forgot the agent pane. The next send looks for it again.")
end)

---------------------------------------------------------------------------
-- tmux backend
---------------------------------------------------------------------------
local tmux_format =
  "#{pane_id}\t#{pane_current_command}\t#{pane_title}\t#{pane_tty}\t#{pane_current_path}\t#{session_name}:#{window_index}.#{pane_index}"
local tmux_panes = table.concat({
  "%1\tnvim\tnvim\t/dev/ttys001\t/work\twork:1.1",
  "%2\tcat\tAgent-send setup\t/dev/ttys002\t/work/api\twork:1.2",
  "%3\ttail\tlogs\t/dev/ttys003\t\twork:1.3",
}, "\n") .. "\n"
local ps_output = table.concat({
  "  10 ttys002  -zsh",
  "  11 ttys002  claude --resume abc",
  "  20 ttys003  pip install requests",
  "  30 ttys004  node /x/node_modules/.bin/pi",
}, "\n") .. "\n"

test("tmux panes: scope flags, Neovim's pane left out, programs from ps", function()
  no_terminal()
  stub(vim.env, "TMUX_PANE", "%1")
  local tmux = fresh() and require("agent-send.backends.tmux")
  local calls = fake_system({
    ["tmux list-panes -s -t %1 -F " .. tmux_format] = tmux_panes,
    ["tmux list-panes -t %1 -F " .. tmux_format] = tmux_panes,
    ["tmux list-panes -a -F " .. tmux_format] = tmux_panes,
    ["ps -A -o pid=,tty=,args="] = ps_output,
  })
  local panes = assert(tmux.panes("session"))
  eq(vim.tbl_map(function(p)
    return p.id
  end, panes), { "%2", "%3" })
  eq(panes[1].names, { "cat", "zsh", "claude" })
  eq(panes[1].cwd, "/work/api", "the pane's directory")
  eq(panes[2].cwd, nil, "no directory reported")
  truthy(panes[1].label:find("claude", 1, true), "label: " .. panes[1].label)
  eq(require("agent-send.processes").agent_name(panes[2].names), nil, "pip is not pi")
  tmux.panes("window")
  tmux.panes("all")
  eq(commands(calls)[3], "tmux list-panes -t %1 -F " .. tmux_format)
  eq(commands(calls)[5], "tmux list-panes -a -F " .. tmux_format)
end)

test("tmux send: bracketed paste through a buffer; Enter with send-keys", function()
  local tmux = fresh() and require("agent-send.backends.tmux")
  local calls = fake_system({
    ["tmux load-buffer -b agent-send -"] = "",
    ["tmux paste-buffer -p -d -b agent-send -t %2"] = "",
    ["tmux send-keys -t %2 Enter"] = "",
  })
  eq(tmux.send("%2", "a\nb"), nil)
  eq(tmux.enter("%2"), nil)
  eq(calls[1].stdin, "a\nb")
  eq(commands(calls), {
    "tmux load-buffer -b agent-send -",
    "tmux paste-buffer -p -d -b agent-send -t %2",
    "tmux send-keys -t %2 Enter",
  })
end)

test("tmux panes: list-panes failing is an error", function()
  no_terminal()
  stub(vim.env, "TMUX_PANE", "%1")
  fake_system({ ["tmux list-panes -s -t %1 -F " .. tmux_format] = { code = 1, stderr = "no server running" } })
  local tmux = fresh() and require("agent-send.backends.tmux")
  eq({ tmux.panes("session") }, { nil, "no server running" })
end)

test("tmux focus: client, window, then pane", function()
  local calls = fake_system({
    ["tmux switch-client -t %2"] = "",
    ["tmux select-window -t %2"] = "",
    ["tmux select-pane -t %2"] = "",
  })
  local tmux = fresh() and require("agent-send.backends.tmux")
  tmux.focus("%2")
  eq(commands(calls), { "tmux switch-client -t %2", "tmux select-window -t %2", "tmux select-pane -t %2" })
end)

---------------------------------------------------------------------------
-- Rex backend
---------------------------------------------------------------------------
local json = vim.json.encode

local function rex_block(id, window, flavor)
  return { block_id = id, window_id = window, label = "shell", flavor = flavor or "com.superlogical.terminal.shell" }
end

local function rex_process(pid, name, argv0, invoked, cwd)
  return json({ foreground = { pid = pid, name = name, argv0 = argv0, invoked_path = invoked, cwd = cwd } })
end

local function rex_call(id, method)
  return "rex block call -s " .. id .. " -b " .. id .. " " .. method
end

local function rex_world()
  return {
    ["rex block inspect block:me --json"] = json({
      session_id = "session:a",
      block = rex_block("block:me", "window:1"),
    }),
    ["rex ls --json"] = json({
      sessions = { { session_id = "session:a", label = "a" }, { session_id = "session:b", label = "b" } },
    }),
    ["rex block ls -s session:a --json"] = json({
      blocks = {
        rex_block("block:me", "window:1"),
        rex_block("block:claude", "window:1"),
        rex_block("block:pi", "window:2"),
        rex_block("block:files", "window:1", "com.superlogical.fs.fs"),
      },
    }),
    ["rex block ls -s session:b --json"] = json({ blocks = { rex_block("block:other", "window:3") } }),
    [rex_call("block:claude", "process")] = rex_process(11, "2.1.345", "claude", "/Users/me/.local/bin/claude", "/work"),
    [rex_call("block:claude", "title")] = json({ title = "Agent-send setup" }),
    [rex_call("block:pi", "process")] = rex_process(30, "node", "node", "/usr/bin/env"),
    [rex_call("block:pi", "title")] = json({ title = "" }),
    [rex_call("block:other", "process")] = rex_process(40, "zsh", "-zsh", "/bin/zsh"),
    [rex_call("block:other", "title")] = json({ title = "~" }),
    ["ps -A -o pid=,tty=,args="] = ps_output,
  }
end

local function ids(panes)
  return vim.tbl_map(function(p)
    return p.id
  end, panes)
end

test("rex panes: session scope; terminals only; argv0 and ps by pid", function()
  no_terminal()
  stub(vim.env, "REX_BLOCK", "block:me")
  fake_system(rex_world())
  local rex = fresh() and require("agent-send.backends.rex")
  local panes = assert(rex.panes("session"))
  eq(ids(panes), { "block:claude", "block:pi" })
  eq(panes[1].pid, 11)
  eq(panes[1].cwd, "/work", "the agent's directory")
  eq(panes[2].cwd, nil, "no directory reported")
  local processes = require("agent-send.processes")
  eq(processes.agent_name(panes[1].names), "claude", "from argv0; the process name is a version")
  eq(processes.agent_name(panes[2].names), "pi", "from ps: argv0 is only node")
end)

test("rex panes: window and all scopes", function()
  no_terminal()
  stub(vim.env, "REX_BLOCK", "block:me")
  fake_system(rex_world())
  local rex = fresh() and require("agent-send.backends.rex")
  eq(ids(assert(rex.panes("window"))), { "block:claude" })
  local all = assert(rex.panes("all"))
  eq(ids(all), { "block:claude", "block:pi", "block:other" })
  truthy(string.find(all[3].label, "^b/shell"), "label names the session: " .. all[3].label)
end)

test("rex send: paste markers only when the program asked for them", function()
  local modes = true
  local calls = fake_system({
    [rex_call("block:x", "modes")] = function()
      return json({ modes = { { number = 2004, set = modes } } })
    end,
    ["rex send -s block:x -b block:x"] = "",
    ["rex send-key -s block:x -b block:x enter"] = "",
  })
  local rex = fresh() and require("agent-send.backends.rex")
  eq(rex.send("block:x", "a\nb\27[201~c"), nil)
  eq(calls[2].stdin, "\27[200~a\rbc\27[201~", "wrapped, LF to CR, inner end marker removed")
  modes = false
  rex.send("block:x", "a\nb")
  eq(calls[4].stdin, "a\rb", "not wrapped")
  eq(rex.enter("block:x"), nil)
  eq(commands(calls)[5], "rex send-key -s block:x -b block:x enter")
end)

test("rex foreground: the foreground pid", function()
  fake_system({ [rex_call("block:x", "process")] = rex_process(77, "zsh", "-zsh", "/bin/zsh") })
  local rex = fresh() and require("agent-send.backends.rex")
  eq(rex.foreground("block:x"), 77)
end)

test("rex panes: inspect failing is an error", function()
  no_terminal()
  stub(vim.env, "REX_BLOCK", "block:me")
  fake_system({ ["rex block inspect block:me --json"] = { code = 1, stderr = "server not running" } })
  local rex = fresh() and require("agent-send.backends.rex")
  eq({ rex.panes("session") }, { nil, "server not running" })
end)

test("rex panes: a session that can't be listed is skipped", function()
  no_terminal()
  stub(vim.env, "REX_BLOCK", "block:me")
  local world = rex_world()
  world["rex block ls -s session:a --json"] = { code = 1, stderr = "gone" }
  fake_system(world)
  local rex = fresh() and require("agent-send.backends.rex")
  eq(ids(assert(rex.panes("all"))), { "block:other" })
end)

test("rex panes: a block whose process can't be read is listed, not as an agent", function()
  no_terminal()
  stub(vim.env, "REX_BLOCK", "block:me")
  local world = rex_world()
  world[rex_call("block:claude", "process")] = { code = 1, stderr = "busy" }
  fake_system(world)
  local rex = fresh() and require("agent-send.backends.rex")
  local panes = assert(rex.panes("session"))
  eq(ids(panes), { "block:claude", "block:pi" })
  eq(require("agent-send.processes").is_agent(panes[1].names), false)
end)

test("rex send: modes failing is an error, and nothing is typed", function()
  local calls = fake_system({ [rex_call("block:x", "modes")] = { code = 1, stderr = "block gone" } })
  local rex = fresh() and require("agent-send.backends.rex")
  eq(rex.send("block:x", "hi"), "block gone")
  eq(commands(calls), { rex_call("block:x", "modes") })
end)

test("rex focus: focus failing is a warning, and the app is left alone", function()
  no_terminal()
  stub(vim.env, "REX_BLOCK", "block:me")
  local calls = fake_system({ ["rex focus -s block:agent block:agent"] = { code = 1, stderr = "gone" } })
  local msgs = capture_notify()
  local rex = fresh() and require("agent-send.backends.rex")
  rex.focus("block:agent")
  eq(msgs, { { msg = "rex: could not focus the agent's block: gone", level = vim.log.levels.WARN } })
  eq(#calls, 1)
end)

--- Replies for focusing block:agent from Neovim's block:me.
---@param agent_session string
---@param apps string[] client ids of the apps attached to Neovim's session
local function rex_focus_world(agent_session, apps)
  local clients = vim.tbl_map(function(id)
    return { client_id = id, info = { kind = "app" } }
  end, apps)
  table.insert(clients, { client_id = "client:cli", info = { kind = "cli" } })
  return {
    ["rex focus -s block:agent block:agent"] = "",
    ["rex block inspect -s block:agent block:agent --json"] = json({
      session_id = agent_session,
      block = rex_block("block:agent", "window:9"),
    }),
    ["rex block inspect block:me --json"] = json({ session_id = "session:a", block = rex_block("block:me", "window:1") }),
    ["rex client ls -s block:me --json"] = json({ clients = clients }),
    ["rex -C client:mac do session.select session_id=session:b window_id=window:9"] = "",
  }
end

local function selects(calls)
  return vim.tbl_filter(function(c)
    return c:find("session.select", 1, true) ~= nil
  end, commands(calls))
end

test("rex focus: an agent in another session is shown in the app", function()
  no_terminal()
  stub(vim.env, "REX_BLOCK", "block:me")
  local calls = fake_system(rex_focus_world("session:b", { "client:mac" }))
  local rex = fresh() and require("agent-send.backends.rex")
  rex.focus("block:agent")
  eq(commands(calls)[1], "rex focus -s block:agent block:agent")
  eq(selects(calls), { "rex -C client:mac do session.select session_id=session:b window_id=window:9" })
end)

test("rex focus: same session, or no single app, leaves the app alone", function()
  no_terminal()
  stub(vim.env, "REX_BLOCK", "block:me")
  local calls = fake_system(rex_focus_world("session:a", { "client:mac" }))
  local rex = fresh() and require("agent-send.backends.rex")
  rex.focus("block:agent")
  eq(selects(calls), {}, "same session")
  calls = fake_system(rex_focus_world("session:b", { "client:mac", "client:laptop" }))
  rex.focus("block:agent")
  eq(selects(calls), {}, "two apps")
  calls = fake_system(rex_focus_world("session:b", {}))
  rex.focus("block:agent")
  eq(selects(calls), {}, "no app")
end)

test("rex focus: the app refusing is one warning, not an error", function()
  no_terminal()
  stub(vim.env, "REX_BLOCK", "block:me")
  local world = rex_focus_world("session:b", { "client:mac" })
  world["rex -C client:mac do session.select session_id=session:b window_id=window:9"] =
    { code = 1, stderr = "Remote Control is off" }
  fake_system(world)
  local msgs = capture_notify()
  local rex = fresh() and require("agent-send.backends.rex")
  rex.focus("block:agent")
  rex.focus("block:agent")
  eq(messages(msgs), { "rex: could not show the agent's session in the app: Remote Control is off" }, "warned once")
  eq(msgs[1].level, vim.log.levels.WARN)
end)

---------------------------------------------------------------------------
-- Run
---------------------------------------------------------------------------
local failed = 0
for _, t in ipairs(tests) do
  local ok, err = pcall(t.fn)
  restore()
  if ok then
    io.stdout:write("ok    " .. t.name .. "\n")
  else
    failed = failed + 1
    io.stdout:write("FAIL  " .. t.name .. "\n    " .. tostring(err) .. "\n")
  end
end
io.stdout:write(string.format("\n%d tests, %d failed\n", #tests, failed))
vim.fn.delete(repo, "rf")
os.exit(failed > 0 and 1 or 0)
