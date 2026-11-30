-- Minimal stand-in for atelier.icons, used by atelier/tree.lua.
-- Plain Unicode only (no Nerd Font). Set M.nerd = true if you install a
-- Nerd Font and want the tree's box-drawing rails (│ ├ ╰) instead of ASCII.
local M = {}

M.nerd = false

function M.on() return M.nerd end

M.ui = {
  bar = "▌",          -- marks the file you're editing
  fold_open = "▾",
  fold_closed = "▸",
  modified = "•",     -- folder contains changes
}

-- Indexed by severity (1 = error ... 4 = hint) and by name.
M.diagnostics = { "E", "W", "I", "H", ERROR = "E", WARN = "W", INFO = "I", HINT = "H" }

M.git = {
  modified = "M", added = "A", staged = "S", untracked = "?",
  removed = "D", renamed = "R", conflict = "U", ignored = "◌",
}

-- No file/folder icons: an empty glyph tells the tree to skip the icon column.
function M.file(_) return "", nil end
function M.folder(_, _) return "", nil end

return M
