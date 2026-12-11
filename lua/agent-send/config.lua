-- Options: defaults, validation, and the current values.

local M = {}

---@alias agent_send.Scope "window"|"session"|"all"

---@class agent_send.Keymaps
---@field send? string|false        visual/normal: paste the selection into the agent's prompt
---@field ask? string|false         visual/normal: type a question, send it with the selection
---@field file? string|false        normal/visual: paste the current file's path (visual: with the line range)
---@field prompt? string|false      visual/normal: choose a prompt to send with the lines
---@field diagnostics? string|false visual/normal: send the lines with their diagnostics
---@field target? string|false      normal: choose which pane is the agent

---@class agent_send.Config
---@field backend? string            backend name; nil = detect from the environment
---@field target? string             pane id to always send to; nil = find the agent
---@field scope agent_send.Scope     which panes to search: Neovim's window, session, or all sessions
---@field agents string[]            program names that mark an agent's pane (exact, case ignored)
---@field relative_to "agent"|"git"|"cwd"  paths relative to the agent's directory (else absolute), the git root, or Neovim's cwd
---@field submit boolean             :AgentSend also presses Enter
---@field submit_delay_ms integer    wait between the paste and Enter
---@field focus boolean              move focus to the agent's pane after sending
---@field format? fun(ctx: agent_send.Context): string  nil = require("agent-send").default_format
---@field file_prefix string         put before the path :AgentFile sends ("@" makes it a file mention in Claude Code)
---@field prompts agent_send.Prompt[]  for :AgentPrompt
---@field keymaps agent_send.Keymaps

--- What setup() accepts: any subset of agent_send.Config.
---@class agent_send.Options
---@field backend? string
---@field target? string
---@field scope? agent_send.Scope
---@field agents? string[]
---@field relative_to? "agent"|"git"|"cwd"
---@field submit? boolean
---@field submit_delay_ms? integer
---@field focus? boolean
---@field format? fun(ctx: agent_send.Context): string
---@field file_prefix? string
---@field prompts? agent_send.Prompt[]
---@field keymaps? agent_send.Keymaps

---@type agent_send.Config
M.defaults = {
  backend = nil,
  target = nil,
  scope = "session",
  agents = require("agent-send.agents"),
  relative_to = "agent",
  submit = false,
  -- Lets the agent's input box finish handling the paste before Enter
  submit_delay_ms = 150,
  focus = false,
  format = nil,
  file_prefix = "@",
  prompts = require("agent-send.prompts"),
  keymaps = {
    send = "<leader>as",
    ask = "<leader>aa",
    file = "<leader>af",
    diagnostics = "<leader>ad",
    prompt = "<leader>ap",
    target = "<leader>at",
  },
}

---@type agent_send.Config
M.values = vim.deepcopy(M.defaults)

local function one_of(choices)
  return function(v)
    return vim.tbl_contains(choices, v), "one of: " .. table.concat(choices, ", ")
  end
end

local function list_of_strings(v)
  if not vim.islist(v) then
    return false
  end
  for _, s in ipairs(v) do
    if type(s) ~= "string" or s == "" then
      return false
    end
  end
  return true
end

local function valid_prompts(v)
  if not vim.islist(v) then
    return false
  end
  local seen = {}
  for _, p in ipairs(v) do
    if
      type(p) ~= "table"
      or type(p.name) ~= "string"
      or p.name == ""
      or seen[p.name]
      or (type(p.text) ~= "string" and type(p.text) ~= "function")
      or (p.submit ~= nil and type(p.submit) ~= "boolean")
      or (p.diagnostics ~= nil and type(p.diagnostics) ~= "boolean")
    then
      return false
    end
    seen[p.name] = true
  end
  return true
end

--- Check user options. Raises an error naming the first bad option.
---@param opts agent_send.Options
local function validate(opts)
  vim.validate("backend", opts.backend, "string", true)
  vim.validate("target", opts.target, "string", true)
  vim.validate("scope", opts.scope, one_of({ "window", "session", "all" }), true)
  vim.validate("agents", opts.agents, list_of_strings, true, "list of program names")
  vim.validate("relative_to", opts.relative_to, one_of({ "agent", "git", "cwd" }), true)
  vim.validate("submit", opts.submit, "boolean", true)
  vim.validate("submit_delay_ms", opts.submit_delay_ms, function(v)
    return type(v) == "number" and v >= 0
  end, true, "number >= 0")
  vim.validate("focus", opts.focus, "boolean", true)
  vim.validate("format", opts.format, "function", true)
  vim.validate("file_prefix", opts.file_prefix, "string", true)
  vim.validate("prompts", opts.prompts, valid_prompts, true, "list of { name, text, submit?, diagnostics? }")
  vim.validate("keymaps", opts.keymaps, "table", true)
  for name, lhs in pairs(opts.keymaps or {}) do
    if M.defaults.keymaps[name] == nil then
      error("keymaps: unknown key '" .. tostring(name) .. "'", 0)
    end
    vim.validate("keymaps." .. name, lhs, function(v)
      return v == false or type(v) == "string"
    end, false, "string or false")
  end
end

--- Replace the current values with defaults + opts.
---@param opts? agent_send.Options
function M.set(opts)
  opts = opts or {}
  validate(opts)
  M.values = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts)
  -- tbl_deep_extend merges lists by index: { "my-agent" } would replace only
  -- the first default entry. A given list replaces the defaults instead.
  -- Same for prompts
  local agents, prompts = opts.agents, opts.prompts
  if agents then
    M.values.agents = vim.deepcopy(agents)
  end
  if prompts then
    M.values.prompts = vim.deepcopy(prompts)
  end
end

return M
