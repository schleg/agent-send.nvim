# agent-send.nvim

Select lines in Neovim, then send them to an AI agent CLI (the ones listed in [`lua/agent-send/agents.lua`](lua/agent-send/agents.lua)) running in another terminal pane. The agent gets the file path, the line numbers and the code:

````
src/billing/invoice.ts (lines 42-58):
```typescript
...selected code...
```
````

The plugin sends the text as a **bracketed paste**, so newlines do not submit the prompt. The text appears in the agent's input box. Then you type your question after it. To type the question in Neovim instead, use `:AgentAsk`. It sends the question with the lines and presses Enter.

## Install

Requires Neovim 0.11+.

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "schleg/agent-send.nvim",
  opts = {},   -- calls require("agent-send").setup({})
}
```

With Neovim's built-in plugin manager (Neovim 0.12+):

```lua
vim.pack.add({ "https://github.com/schleg/agent-send.nvim" })
require("agent-send").setup()
```

To work on the plugin, make lazy.nvim use your clone. Put `dir = "~/src/agent-send.nvim"` in place of `"schleg/agent-send.nvim"`.

## Use

| Keys (default) | Command | What it does |
|---|---|---|
| `<leader>as` (visual) | `:'<,'>AgentSend` | Paste the selection into the agent's prompt |
| `<leader>as` (normal) | `:AgentSend` | Paste the current line |
| | `:'<,'>AgentSend!` | Paste and press Enter |
| `<leader>aa` (visual/normal) | `:AgentAsk` | Type a question. Send it with the selection and press Enter |
| `<leader>ad` (visual/normal) | `:AgentDiagnostics` | Paste the selection and the diagnostics on those lines (`!` presses Enter) |
| `<leader>ap` (visual/normal) | `:AgentPrompt [name]` | Send the selection inside a prompt. Without a name, choose the prompt in a picker ([Prompts](#prompts)) |
| `<leader>af` (normal) | `:AgentFile` | Paste the current file's path as a mention: `@src/a.py` |
| `<leader>af` (visual) | `:'<,'>AgentFile` | Paste the path with the line numbers: `@src/a.py#L3-9` |
| `<leader>at` | `:AgentTarget` | Choose the agent pane in a picker |
| | `:AgentTarget!` | Choose from the panes of all sessions, whatever `scope` is |
| | `:AgentReset` | Forget the agent pane. The next send searches for the agent pane again |

After each send, a message names the pane, for example `Sent to claude (%3)`.

The same reference is in Neovim's help: `:help agent-send`.

## Demo

Claude Code runs on the left and Neovim on the right, in Rex. The bar at the top of Neovim names each step.

**`<leader>as`** pastes the current line, with the file path and the line number.

![Paste the current line](docs/demo/01-paste-current-line.gif)

**`<leader>as` in visual mode** pastes the selected lines. Claude Code shows a long paste as one short line.

![Paste the selected lines](docs/demo/02-paste-selected-lines.gif)

**`<leader>af`** pastes a file mention. In visual mode it adds the line range: `@src/invoice.lua#L9-16`.

![Paste a file mention](docs/demo/03-file-mention.gif)

**`<leader>ad`** pastes the lines and the LSP diagnostics on them.

![Paste lines with their diagnostics](docs/demo/04-lines-with-lsp-diagnostics.gif)

**`<leader>aa`**: type a question in Neovim. The plugin sends it with the lines and presses Enter, which submits the whole prompt.

![Ask a question from Neovim](docs/demo/05-ask-a-question-from-neovim.gif)

**`<leader>ap`**: choose a built-in prompt. The plugin sends it around the selection and presses Enter.

![Choose a built-in prompt](docs/demo/06-built-in-prompts.gif)

**The `format` option** here sends only `@file#L9-16`. Claude Code reads the file itself.

![Send only a file reference](docs/demo/07-file-reference-only-option.gif)

**`:AgentTarget!`** shows the panes of every session in a picker, and each agent pane has a star. If you cancel the picker, the plugin sends nothing. **`:AgentReset`** forgets the agent pane.

![AgentTarget! and AgentReset](docs/demo/08-agenttarget-and-agentreset.gif)

**`backend = "clipboard"`** copies the text to the clipboard. The plugin also uses the clipboard outside tmux and Rex.

![The clipboard backend](docs/demo/09-clipboard-backend.gif)

**`register_backend()`** adds a custom backend, here a Neovim buffer. The `agents` option adds `my-agent`, so the plugin finds the pane without the picker.

![A custom backend and agent](docs/demo/10-custom-backend-and-agent.gif)

**`setup()`** raises an error for a badly typed option.

![setup() rejects a bad option](docs/demo/11-setup-rejects-bad-option.gif)

**When the agent stops**, the next send does not type into the shell that remains. The plugin finds no agent and shows the picker.

![No agent after claude quits](docs/demo/12-quit-claude-and-no-agent-fallback.gif)

## Finding the agent pane

The plugin uses the environment to find the terminal. It checks in this order:

1. Backends that you add with `register_backend()` (see [Custom backends](#custom-backends)), in the order that you add them.
2. **tmux** (`$TMUX`). It works in any terminal app.
3. **Rex** (`$REX_BLOCK`).
4. If the plugin finds none of these, it copies the text to the clipboard.

The `scope` option sets which panes the plugin searches: Neovim's window, its session (the default), or all sessions.

The plugin searches for a pane that runs one of the programs in [`lua/agent-send/agents.lua`](lua/agent-send/agents.lua). A program name must equal a list entry exactly, so `pi` does not match `pip`. The plugin reads program names from the terminal (tmux, Rex) and from `ps`. With `ps`, it also finds agents that run as a `node` or `bun` script. It also finds Claude Code, whose process name is its version number. The plugin does not use pane titles. For an agent in a remote pane (over ssh), you must use the picker.

If exactly one pane matches, the plugin uses it. If not, the plugin shows a picker, and each agent pane has a star. The plugin remembers your choice for the session. If that pane closes, the plugin shows the picker again. With Rex, the plugin also checks that the remembered pane still runs the same program. If the agent stops and a shell remains, the plugin searches for the agent again.

## File paths

The plugin writes the path in each send for the agent that receives it. tmux and Rex report the agent's working directory. If the file is inside that directory, the path is relative to it. Thus an agent that started in a subfolder still finds the file. If the file is outside that directory, the path is absolute. An example is an agent in another project that you chose with `:AgentTarget!`.

Sometimes the plugin does not know the directory: with a pinned `target`, with the clipboard, or with a custom backend that has no `cwd`. Then the path is relative to the git root. To always use the git root or Neovim's cwd, set `relative_to = "git"` or `"cwd"`.

## Prompts

`:AgentPrompt` sends the selection inside a prompt and presses Enter. The built-in prompts are in [`lua/agent-send/prompts.lua`](lua/agent-send/prompts.lua). The `prompts` option replaces them:

```lua
prompts = {
  { name = "Explain", text = "Explain what this code does:\n\n{context}" },
  { name = "Fix", text = "Fix the problems in these diagnostics:\n\n{context}", diagnostics = true },
  { name = "Draft", text = "Suggest a better name for {file}, {lines}", submit = false },
},
```

| Placeholder | Becomes |
|---|---|
| `{context}` | The lines as `:AgentSend` sends them (path, range, code). The `format` option applies |
| `{file}` | The file's path ([File paths](#file-paths)) |
| `{lines}` | `line 3` or `lines 3-9` |
| `{code}` | The lines, with no fence |
| `{filetype}` | The buffer's filetype |
| `{diagnostics}` | One `- line N: SEVERITY: message` item per diagnostic |

Any other `{word}` stays as it is. `diagnostics = true` adds the diagnostics on the lines to `{context}`. If there are none, the plugin does not send the prompt. `submit = false` pastes without pressing Enter. `text` can also be a function that gets `ctx` (see [Custom format](#custom-format)) and returns the text.

## Options

```lua
require("agent-send").setup({
  backend = nil,          -- backend name, e.g. "tmux" | "rex" | "clipboard". nil = detect
  target = nil,           -- pin a pane id, e.g. "%3" (tmux) or "block:01a2..." (rex)
  scope = "session",      -- panes to search: "window" | "session" | "all"
  agents = nil,           -- program names. nil = lua/agent-send/agents.lua (a list replaces it)
  relative_to = "agent",  -- paths for the agent's directory ("agent"), the git root ("git"), or Neovim's cwd ("cwd")
  submit = false,         -- AgentSend and AgentDiagnostics press Enter too
  submit_delay_ms = 150,  -- pause between paste and Enter
  focus = false,          -- move the focus to the agent pane after each send (Rex: see Notes)
  format = nil,           -- function(ctx) -> string, see below
  file_prefix = "@",      -- before :AgentFile's path. "@" is a file mention in Claude Code. "" for none
  prompts = nil,          -- for :AgentPrompt. nil = lua/agent-send/prompts.lua (a list replaces it)
  keymaps = {             -- set any to false to skip that mapping
    send = "<leader>as", ask = "<leader>aa", diagnostics = "<leader>ad",
    prompt = "<leader>ap", file = "<leader>af", target = "<leader>at",
  },
})
```

`setup()` raises an error for an unknown or badly typed option.

To add an agent and keep the built-in agents:

```lua
agents = vim.list_extend(vim.deepcopy(require("agent-send.agents")), { "my-agent" }),
```

### Custom format

`ctx` has `path`, `abs_path`, `start_line`, `end_line`, `filetype` and `code`. For `:AgentDiagnostics`, it also has `diagnostics`, a list of `{ line, severity, message, source }`. For example, to send only an `@file#L10-20` reference and let Claude Code read the file itself:

```lua
format = function(ctx)
  return string.format("@%s#L%d-%d ", ctx.path, ctx.start_line, ctx.end_line)
end
```

## Custom backends

A backend connects the plugin to one terminal multiplexer. Add one, or replace a built-in one with the same name:

```lua
require("agent-send").register_backend("my-term", {
  -- true when Neovim runs inside this terminal
  available = function() return vim.env.MY_TERM_PANE ~= nil end,
  -- every pane in scope except Neovim's own, or nil + an error message.
  -- names: program names in the pane, matched against the agents list.
  panes = function(scope)
    return { { id = "7", label = "pane 7  claude", names = { "claude" } } }
  end,
  -- paste text so that newlines do not submit. Return an error message or nil.
  send = function(id, text) end,
  -- press Enter. Return an error message or nil.
  enter = function(id) end,
  -- optional: move focus to the pane
  focus = function(id) end,
  -- (panes may also set cwd, the agent's directory. See File paths.)
  -- optional: pid of the pane's foreground program, so the plugin notices
  -- when the agent exits and finds it again
  foreground = function(id) end,
})
```

`register_backend()` raises an error if a required function is missing. The full interface is the `agent_send.Backend` type in [`lua/agent-send/backends/init.lua`](lua/agent-send/backends/init.lua). To get program names, a backend can use [`require("agent-send.processes")`](lua/agent-send/processes.lua). Its `list()` returns every process from `ps`, with its terminal device and names. Its `program_names(args)` reads the names from one command line. To run commands with the plugin's 5-second time limit, use `require("agent-send.system").run(cmd, stdin)`.

## Development

Run the unit tests. They do not need tmux or Rex:

```sh
nvim --headless -u NONE -l tests/run.lua
```

The live tests use real tmux and Rex panes, with fake agents that record what they receive. They take about 15 seconds. They check:

- agent detection and every scope
- `:AgentTarget!` across sessions
- paths relative to the agent's directory, and absolute paths outside it
- `:AgentFile` ranges and `:AgentPrompt`
- that the plugin types nothing into a shell after the agent stops

Run them:

```sh
tests/live/run.sh          # or: tests/live/run.sh tmux | rex
```

They need tmux, Rex or both. The Rex part must run inside a Rex pane. The script makes a tmux server on its own socket, two Rex sessions that the app does not show, and a temp directory. It removes all of them when it exits.

`.luarc.json` configures [lua-language-server](https://luals.github.io) with Neovim's API types. Your editor uses it automatically. To check from the shell:

```sh
VIMRUNTIME=$(nvim --clean --headless +'lua io.write(vim.env.VIMRUNTIME)' +qa) \
  lua-language-server --check=. --checklevel=Information
```

You must set `VIMRUNTIME`. Without it, the types do not load, and lua-language-server reports every `vim` reference as an undefined global. Neovim sets it for the language servers it starts.

## Notes

- Claude Code shows a long paste as `[Pasted text #1 +N lines]`. Claude Code still gets the full text.
- Selections are always whole lines, including in charwise visual mode.
- With `focus = true` in Rex, the plugin can also show the agent in the Rex app. This applies to an agent in another session (`scope = "all"`). It needs exactly one app attached to Neovim's session. It also needs the app's Remote Control setting (Settings > General). If that setting is off, you get one warning. The agent pane still gets the focus inside its session.
- Each tmux, Rex or `ps` command may take at most 5 seconds. If a command hangs, the plugin stops it. Then the send fails with an error, and Neovim does not freeze.

## License

MIT. See [LICENSE](LICENSE).
