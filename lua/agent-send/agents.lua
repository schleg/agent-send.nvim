-- The agent CLIs agent-send looks for, by program name. This is the one
-- list: the `agents` option defaults to it, and the README points here.
--
-- A pane is an agent pane when one of its program names equals an entry
-- exactly (case ignored). Substrings don't count, so "pi" doesn't match
-- "pip" or "api".
return { "claude", "codex", "agy", "opencode", "pi" }
