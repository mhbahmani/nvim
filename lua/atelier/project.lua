-- Minimal stand-in for atelier.project: one project folder per tab.
local M = {}

function M.root()
  return require("atelier.find").project_dir()
end

-- Make `path` this tab's project (tree key `C`) and cd the tab into it.
function M.open(path)
  vim.t.atelier_root = path
  vim.cmd.tcd(vim.fn.fnameescape(path))
  return vim.api.nvim_get_current_tabpage()
end

return M
