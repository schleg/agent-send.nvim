-- Built-in prompts for :AgentPrompt. The `prompts` option replaces this list.
-- Placeholders are listed at message.expand(); `text` may also be a
-- function(ctx) -> string. :AgentPrompt presses Enter unless `submit = false`.
-- `diagnostics = true` adds the diagnostics on the lines to {context}.

---@class agent_send.Prompt
---@field name string
---@field text string|fun(ctx: agent_send.Context): string
---@field submit? boolean       press Enter after sending (default true)
---@field diagnostics? boolean  needs the diagnostics on the lines

---@type agent_send.Prompt[]
return {
  { name = "Explain", text = "Explain what this code does:\n\n{context}" },
  { name = "Find bugs", text = "Review this code for bugs. For each one, give the line and a fix:\n\n{context}" },
  { name = "Write tests", text = "Write tests for this code. Follow the project's existing test style:\n\n{context}" },
  { name = "Simplify", text = "Simplify this code without changing what it does:\n\n{context}" },
  { name = "Fix diagnostics", text = "Fix the problems in these diagnostics:\n\n{context}", diagnostics = true },
}
