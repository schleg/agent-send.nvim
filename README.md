# agent-send.nvim

Select lines in Neovim, then send them to an AI agent CLI (the ones listed in [`lua/agent-send/agents.lua`](lua/agent-send/agents.lua)) running in another terminal pane. The agent gets the file path, the line numbers and the code:

````
src/billing/invoice.ts (lines 42-58):
```typescript
...selected code...
```
````

The text goes in as a **bracketed paste**, so newlines don't submit the prompt. It lands in the agent's input box, and you type your question after it. Or use `:AgentAsk` to type the question in Neovim and send everything at once.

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

To work on the plugin, point lazy.nvim at your clone instead: `dir = "~/src/agent-send.nvim"` in place of `"schleg/agent-send.nvim"`.

## Use

| Keys (default) | Command | What it does |
|---|---|---|
| `<leader>as` (visual) | `:'<,'>AgentSend` | Paste the selection into the agent's prompt |
| `<leader>as` (normal) | `:AgentSend` | Same, current line |
| | `:'<,'>AgentSend!` | Paste and press Enter |
| `<leader>aa` (visual/normal) | `:AgentAsk` | Type a question; it's sent with the selection and submitted |
| `<leader>ad` (visual/normal) | `:AgentDiagnostics` | Paste the selection and the diagnostics on those lines (`!` presses Enter) |
| `<leader>ap` (visual/normal) | `:AgentPrompt [name]` | Send the selection inside a prompt; without a name, choose one ([Prompts](#prompts)) |
| `<leader>af` (normal) | `:AgentFile` | Paste the current file's path as a mention: `@src/a.py` |
| `<leader>af` (visual) | `:'<,'>AgentFile` | Same, with the line numbers: `@src/a.py#L3-9` |
| `<leader>at` | `:AgentTarget` | Choose which pane is the agent |
| | `:AgentTarget!` | Same, from all sessions, whatever `scope` is |
| | `:AgentReset` | Forget the agent pane; the next send looks for it again |

After each send, a message names the pane, for example `Sent to claude (%3)`.

The same reference is in Neovim's help: `:help agent-send`.

## Demo

Claude Code runs on the left and Neovim on the right, in Rex. The bar at the top of Neovim names each step.

**`<leader>as`** pastes the current line, with the file path and the line number.

![Paste the current line](docs/demo/01-paste-current-line.gif)

**`<leader>as` in visual mode** pastes the selected lines. Claude Code shows a long paste collapsed.

![Paste the selected lines](docs/demo/02-paste-selected-lines.gif)

**`<leader>af`** pastes a file mention. In visual mode it adds the line range: `@src/invoice.lua#L9-16`.

![Paste a file mention](docs/demo/03-file-mention.gif)

**`<leader>ad`** pastes the lines and the LSP diagnostics on them.

![Paste lines with their diagnostics](docs/demo/04-lines-with-lsp-diagnostics.gif)

**`<leader>aa`**: type a question in Neovim. It goes in with the lines, and Enter submits the whole prompt.

![Ask a question from Neovim](docs/demo/05-ask-a-question-from-neovim.gif)

**`<leader>ap`**: choose a built-in prompt. It's sent around the selection and submitted.

![Choose a built-in prompt](docs/demo/06-built-in-prompts.gif)

**The `format` option**, set to send only `@file#L9-16`. Claude Code reads the file itself.

![Send only a file reference](docs/demo/07-file-reference-only-option.gif)

**`:AgentTarget!`** lists the panes in every session, agents starred. Cancelling the picker sends nothing. **`:AgentReset`** forgets the agent pane.

![AgentTarget! and AgentReset](docs/demo/08-agenttarget-and-agentreset.gif)

**`backend = "clipboard"`** copies the text to the clipboard. It's also the fallback outside tmux and Rex.

![The clipboard backend](docs/demo/09-clipboard-backend.gif)

**`register_backend()`** adds a custom backend, here a Neovim buffer. The `agents` option adds `my-agent`, so the plugin finds the pane without the picker.

![A custom backend and agent](docs/demo/10-custom-backend-and-agent.gif)

**`setup()`** raises an error for a badly typed option.

![setup() rejects a bad option](docs/demo/11-setup-rejects-bad-option.gif)

**When the agent quits**, the next send doesn't type into the shell left behind. It finds no agent and shows the picker.

![No agent after claude quits](docs/demo/12-quit-claude-and-no-agent-fallback.gif)

## Finding the agent pane

The terminal is detected from the environment, in this order:

1. Backends added with `register_backend()` (see [Custom backends](#custom-backends)), in the order they were added.
2. **tmux** (`$TMUX`). It works in any terminal app.
3. **Rex** (`$REX_BLOCK`).
4. Otherwise the text is copied to the clipboard.

The `scope` option sets which panes are searched: Neovim's window, its session (the default), or all sessions.

The plugin looks for a pane running one of the programs in [`lua/agent-send/agents.lua`](lua/agent-send/agents.lua). A program name must equal a list entry exactly, so `pi` doesn't match `pip`. The plugin reads program names from the terminal (tmux, Rex) and from `ps`. With `ps` it also finds agents that run as a `node` or `bun` script, and Claude Code, whose process name is its version number. Pane titles aren't used, so an agent in a remote pane (over ssh) needs the picker.

If exactly one pane matches, the plugin uses it. Otherwise you get a picker with agents starred. The choice is remembered for the session. If that pane goes away, you get the picker again. With Rex, the plugin also checks that the remembered block still runs the same program. If the agent exited and left a shell, it looks for the agent again.

## File paths

The path in each send is written for the agent that receives it. tmux and Rex report the agent's working directory. If the file is inside that directory, the path is relative to it, so an agent started in a subfolder still finds the file. If the file is outside it, for example for an agent in another project that you chose with `:AgentTarget!`, the path is absolute. When the directory isn't known (a pinned `target`, the clipboard, a custom backend without `cwd`), the path is relative to the git root. Set `relative_to = "git"` or `"cwd"` to always use one of those.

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
| `{context}` | The lines as `:AgentSend` sends them (path, range, code); `format` applies |
| `{file}` | The file's path ([File paths](#file-paths)) |
| `{lines}` | `line 3` or `lines 3-9` |
| `{code}` | The lines, with no fence |
| `{filetype}` | The buffer's filetype |
| `{diagnostics}` | One `- line N: SEVERITY: message` item per diagnostic |

Any other `{word}` stays as it is. `diagnostics = true` adds the diagnostics on the lines to `{context}`, and the prompt isn't sent if there are none. `submit = false` pastes without pressing Enter. `text` can also be a function that gets `ctx` (see [Custom format](#custom-format)) and returns the text.

## Options

```lua
require("agent-send").setup({
  backend = nil,          -- backend name, e.g. "tmux" | "rex" | "clipboard"; nil = detect
  target = nil,           -- pin a pane id, e.g. "%3" (tmux) or "block:01a2..." (rex)
  scope = "session",      -- panes to search: "window" | "session" | "all"
  agents = nil,           -- program names; nil = lua/agent-send/agents.lua (a list replaces it)
  relative_to = "agent",  -- paths for the agent's directory ("agent"), the git root ("git"), or Neovim's cwd ("cwd")
  submit = false,         -- AgentSend and AgentDiagnostics press Enter too
  submit_delay_ms = 150,  -- pause between paste and Enter
  focus = false,          -- jump to the agent pane after sending (Rex: see Notes)
  format = nil,           -- function(ctx) -> string, see below
  file_prefix = "@",      -- before :AgentFile's path; "@" is a file mention in Claude Code, "" for none
  prompts = nil,          -- for :AgentPrompt; nil = lua/agent-send/prompts.lua (a list replaces it)
  keymaps = {             -- set any to false to skip that mapping
    send = "<leader>as", ask = "<leader>aa", diagnostics = "<leader>ad",
    prompt = "<leader>ap", file = "<leader>af", target = "<leader>at",
  },
})
```

`setup()` raises an error for an unknown or badly typed option.

To add an agent and keep the built-in ones:

```lua
agents = vim.list_extend(vim.deepcopy(require("agent-send.agents")), { "my-agent" }),
```

### Custom format

`ctx` has `path`, `abs_path`, `start_line`, `end_line`, `filetype`, `code`, and for `:AgentDiagnostics` also `diagnostics` (a list of `{ line, severity, message, source }`). For example, to send only an `@file#L10-20` reference and let Claude Code read the file itself:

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
  -- paste text so that newlines don't submit; return an error message or nil
  send = function(id, text) end,
  -- press Enter; return an error message or nil
  enter = function(id) end,
  -- optional: move focus to the pane
  focus = function(id) end,
  -- (panes may also set cwd, the agent's directory; see File paths)
  -- optional: pid of the pane's foreground program, so the plugin notices
  -- when the agent exits and finds it again
  foreground = function(id) end,
})
```

`register_backend()` raises an error if a required function is missing. The full interface is the `agent_send.Backend` type in [`lua/agent-send/backends/init.lua`](lua/agent-send/backends/init.lua). For program names, a backend can use [`require("agent-send.processes")`](lua/agent-send/processes.lua): `list()` returns every process from `ps` with its terminal device and names, and `program_names(args)` reads the names from one command line. To run commands with the plugin's 5-second time limit, use `require("agent-send.system").run(cmd, stdin)`.

## Development

Run the tests (they don't need tmux or Rex):

```sh
nvim --headless -u NONE -l tests/run.lua
```

The live tests use real tmux panes and Rex blocks, with fake agents that record what they receive. They check agent detection, every scope, `:AgentTarget!` across sessions, paths relative to the agent's directory (absolute outside it), `:AgentFile` ranges, `:AgentPrompt`, and that nothing is typed into a shell after the agent exits. They take about 15 seconds:

```sh
tests/live/run.sh          # or: tests/live/run.sh tmux | rex
```

They need tmux and/or Rex, and the Rex part must run inside a Rex block. The script makes a tmux server on its own socket, two Rex sessions that the app doesn't show, and a temp directory, and it removes all of them when it exits.

`.luarc.json` configures [lua-language-server](https://luals.github.io) with Neovim's API types. Your editor uses it automatically. To check from the shell:

```sh
VIMRUNTIME=$(nvim --clean --headless +'lua io.write(vim.env.VIMRUNTIME)' +qa) \
  lua-language-server --check=. --checklevel=Information
```

`VIMRUNTIME` must be set: without it the types don't load and every `vim` reference is reported as an undefined global. Neovim sets it for the language servers it starts.

## Notes

- In Claude Code, a long paste shows up collapsed as `[Pasted text #1 +N lines]`. The full text is still sent.
- Selections are always whole lines, including in charwise visual mode.
- With `focus = true` in Rex, an agent in another session (`scope = "all"`) is also shown in the Rex app, if exactly one app is attached to Neovim's session. This needs the app's Remote Control setting (Settings > General). If it's off, you get one warning, and the block still gets focus inside its session.
- Each tmux, Rex or `ps` command may take at most 5 seconds. A command that hangs is stopped, and the send fails with an error instead of freezing Neovim.

## License

MIT. See [LICENSE](LICENSE).
