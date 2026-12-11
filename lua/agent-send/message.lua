-- Building the text to send: file path, line range, code, and optionally
-- the diagnostics on those lines or a prompt around them.

local config = require("agent-send.config")

local M = {}

---@class agent_send.Diagnostic
---@field line integer      1-based
---@field severity string   "ERROR" | "WARN" | "INFO" | "HINT"
---@field message string
---@field source? string

---@class agent_send.Context
---@field path string         as the agent should see it (see the relative_to option)
---@field abs_path string
---@field start_line integer
---@field end_line integer
---@field filetype string
---@field code string
---@field diagnostics? agent_send.Diagnostic[]  only for :AgentDiagnostics

--- Path of the buffer's file relative to the git root (or cwd), and its
--- absolute path. With relative_to = "agent" this is the fallback for when
--- the agent's directory isn't known, so it uses the git root.
---@param bufnr integer
---@return string rel, string abs
function M.rel_path(bufnr)
  local name = vim.api.nvim_buf_get_name(bufnr)
  if name == "" then
    return "[No Name]", ""
  end
  local abs = vim.fn.fnamemodify(name, ":p")
  local root
  if config.values.relative_to ~= "cwd" then
    root = vim.fs.root(bufnr, { ".git" })
  end
  root = vim.fn.fnamemodify(root or vim.fn.getcwd(), ":p") -- adds a trailing slash
  if abs:sub(1, #root) == root then
    return abs:sub(#root + 1), abs
  end
  return vim.fn.fnamemodify(abs, ":~"), abs
end

--- The file's path as an agent working in `cwd` should see it: relative to
--- cwd when the file is inside it, otherwise absolute. Symlinks are resolved
--- before comparing (macOS: /var is /private/var).
---@param abs string absolute path of the file
---@param cwd string the agent's working directory
---@return string
function M.agent_path(abs, cwd)
  local function real(path)
    return vim.uv.fs_realpath(path) or path
  end
  -- The file may not exist yet; its directory usually does
  local file = real(vim.fs.dirname(abs)) .. "/" .. vim.fs.basename(abs)
  local dir = real(cwd):gsub("/+$", "")
  if dir ~= "" and file:sub(1, #dir + 1) == dir .. "/" then
    return file:sub(#dir + 2)
  end
  return abs
end

--- ctx with its path set for the pane it's going to. Unchanged when the
--- relative_to option isn't "agent", or the pane's directory is unknown.
---@param ctx agent_send.Context
---@param pane? agent_send.Pane
---@return agent_send.Context
function M.for_pane(ctx, pane)
  if config.values.relative_to ~= "agent" or not (pane and pane.cwd) or ctx.abs_path == "" then
    return ctx
  end
  local copy = vim.deepcopy(ctx)
  copy.path = M.agent_path(ctx.abs_path, pane.cwd)
  return copy
end

--- Diagnostics on lines line1..line2, sorted by line then severity.
---@param bufnr integer
---@param line1 integer
---@param line2 integer
---@return agent_send.Diagnostic[]
function M.diagnostics(bufnr, line1, line2)
  local found = {}
  for _, d in ipairs(vim.diagnostic.get(bufnr)) do
    local line = d.lnum + 1
    if line >= line1 and line <= line2 then
      table.insert(found, {
        line = line,
        severity = vim.diagnostic.severity[d.severity] or "INFO",
        rank = d.severity or 99,
        message = d.message,
        source = d.source,
      })
    end
  end
  table.sort(found, function(a, b)
    if a.line ~= b.line then
      return a.line < b.line
    end
    return a.rank < b.rank
  end)
  for _, d in ipairs(found) do
    d.rank = nil
  end
  return found
end

---@param ctx agent_send.Context
---@return string
function M.default_format(ctx)
  local range = M.range_text(ctx)
  -- A fence longer than any backtick run in the code
  local fence = "```"
  while ctx.code:find(fence, 1, true) do
    fence = fence .. "`"
  end
  local text = string.format("%s (%s):\n%s%s\n%s\n%s\n", ctx.path, range, fence, ctx.filetype, ctx.code, fence)
  if ctx.diagnostics and #ctx.diagnostics > 0 then
    text = text .. "Diagnostics:\n" .. M.diagnostics_text(ctx.diagnostics) .. "\n"
  end
  return text
end

--- One list item per diagnostic: "- line 3: ERROR: message [source]".
---@param diagnostics agent_send.Diagnostic[]
---@return string
function M.diagnostics_text(diagnostics)
  local lines = {}
  for _, d in ipairs(diagnostics) do
    local source = d.source and (" [" .. d.source .. "]") or ""
    -- Indent continuation lines so each diagnostic stays one list item
    local msg = d.message:gsub("\n", "\n  ")
    table.insert(lines, string.format("- line %d: %s: %s%s", d.line, d.severity, msg, source))
  end
  return table.concat(lines, "\n")
end

--- "line 3" or "lines 3-9".
---@param ctx agent_send.Context
---@return string
function M.range_text(ctx)
  if ctx.start_line == ctx.end_line then
    return "line " .. ctx.start_line
  end
  return string.format("lines %d-%d", ctx.start_line, ctx.end_line)
end

--- A prompt's text with its placeholders filled in from ctx. A placeholder
--- that isn't listed below is left as it is.
---   {context}      the lines as :AgentSend sends them (the format option applies)
---   {file}         the file's path
---   {lines}        "line 3" or "lines 3-9"
---   {code}         the lines, without a fence
---   {filetype}
---   {diagnostics}  one "- line N: SEVERITY: message" item per diagnostic
---@param prompt agent_send.Prompt
---@param ctx agent_send.Context
---@return string
function M.expand(prompt, ctx)
  if type(prompt.text) == "function" then
    return prompt.text(ctx)
  end
  local values = {
    context = M.render(ctx),
    file = ctx.path,
    lines = M.range_text(ctx),
    code = ctx.code,
    filetype = ctx.filetype,
    diagnostics = M.diagnostics_text(ctx.diagnostics or {}),
  }
  return (prompt.text:gsub("{(%w+)}", values))
end

--- Context for lines line1..line2 of the current buffer.
---@param line1 integer
---@param line2 integer
---@param opts? { diagnostics?: boolean }
---@return agent_send.Context
function M.context(line1, line2, opts)
  local bufnr = vim.api.nvim_get_current_buf()
  if line1 > line2 then
    line1, line2 = line2, line1
  end
  local path, abs = M.rel_path(bufnr)
  return {
    path = path,
    abs_path = abs,
    start_line = line1,
    end_line = line2,
    filetype = vim.bo[bufnr].filetype or "",
    code = table.concat(vim.api.nvim_buf_get_lines(bufnr, line1 - 1, line2, false), "\n"),
    diagnostics = opts and opts.diagnostics and M.diagnostics(bufnr, line1, line2) or nil,
  }
end

---@param ctx agent_send.Context
---@return string
function M.render(ctx)
  return (config.values.format or M.default_format)(ctx)
end

return M
