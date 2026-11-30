-- Minimal stand-in for atelier.find, backed by fzf-lua.
local M = {}

-- Project folder: the tab's chosen root (set by `C` in the tree), otherwise
-- the git repository containing the current directory, otherwise the cwd.
function M.project_dir()
  local cwd = vim.fn.getcwd()
  return vim.t.atelier_root or vim.fs.root(cwd, ".git") or cwd
end

-- Fuzzy-find files under `dir` and hand the chosen path to `on_select`.
function M.files(dir, on_select)
  local fzf = require("fzf-lua")
  fzf.files({
    cwd = dir,
    actions = {
      ["default"] = function(selected, opts)
        if not selected or not selected[1] then return end
        local entry = require("fzf-lua.path").entry_to_file(selected[1], opts)
        on_select(entry.path)
      end,
    },
  })
end

return M
