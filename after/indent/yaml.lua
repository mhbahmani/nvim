-- Runs after Neovim's built-in indent/yaml.vim, so these changes win.
--
-- The built-in YAML indent re-indents the current line whenever you type
-- ":" anywhere (<:>) or "-" at the start of a line (0-). That's what makes
-- lines jump left/right while typing. Keep auto-indent on new lines (o, O,
-- Enter), but stop re-indenting the line you're typing on.
vim.opt_local.indentkeys:remove({ "<:>", "0-" })
