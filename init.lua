-- Leader key ------------------------------------------------------------
-- Space as <leader> for our own mappings (<leader>ff = Space f f).
-- Must be set before any mapping that uses <leader>.
vim.g.mapleader = " "
vim.g.maplocalleader = " "

-- Options ---------------------------------------------------------------

-- Hybrid line numbers: the current line shows its real number,
-- every other line shows its distance from the cursor (handy for 5j, 3dk, ...).
vim.opt.number = true
vim.opt.relativenumber = true

-- Clipboard -------------------------------------------------------------
-- Ctrl-c on a selection copies it to the system clipboard ("+y), so it can
-- be pasted in other apps. Only in visual mode: elsewhere Ctrl-c keeps its
-- usual meaning (cancel / interrupt). Ctrl-Shift-C can't be used for this:
-- terminals keep it for their own copy and never pass it to Neovim.
vim.keymap.set("x", "<C-c>", '"+y', { desc = "Copy selection to system clipboard" })

-- Plugins ---------------------------------------------------------------
-- vim.pack is Neovim's built-in plugin manager (0.12+). It clones plugins into
-- ~/.local/share/nvim/site/pack/core/opt and pins versions in nvim-pack-lock.json.
-- Update later with :lua vim.pack.update()
vim.pack.add({
  "https://github.com/folke/tokyonight.nvim",
  "https://github.com/ibhagwan/fzf-lua",
  "https://github.com/hat0uma/csvview.nvim",
})

-- Theme -----------------------------------------------------------------
require("tokyonight").setup({
  style = "night",     -- darkest, most saturated variant (others: storm, moon, day)
  transparent = true,  -- don't paint a background; the terminal's shows through
  -- YAML: without a tree-sitter parser, YAML uses Vim's old syntax groups,
  -- and Tokyo Night paints keys and "-" in purple/blue. Give them distinct,
  -- warmer colors from the same palette. Other languages are untouched.
  on_highlights = function(hl, c)
    hl.yamlMappingKey               = { fg = c.green1 }   -- keys (name:, hosts:)  teal
    hl.yamlBlockCollectionItemStart = { fg = c.red }      -- list "-"             coral
    hl.yamlKeyValueDelimiter        = { fg = c.comment }  -- ":"                  dim grey

    -- Line numbers: Tokyo Night's default (#3b4261) is hard to read on a
    -- transparent background, and the text grey (#a9b1d6) blends in with the
    -- code. Use the mid blue-grey: readable, but clearly dimmer than text.
    -- The cursor line keeps the theme's bold orange so it still stands out.
    hl.LineNr      = { fg = c.dark5 }  -- #737aa2
    hl.LineNrAbove = { fg = c.dark5 }
    hl.LineNrBelow = { fg = c.dark5 }

    -- Git markers (lua/git_signs.lua)
    hl.GitSignAdded   = { fg = c.green }
    hl.GitSignChanged = { fg = c.blue }
    hl.GitSignRemoved = { fg = c.red }

    -- Side-by-side changes view (lua/git_diff.lua): GitHub's dark diff
    -- colors instead of the theme's heavy diff blocks.
    hl.GitDiffAdded   = { bg = "#1f3a2b" }  -- line only in your file: deep green
    hl.GitDiffRemoved = { bg = "#3d2228" }  -- line only in the last commit: deep red
    hl.GitDiffChanged = { bg = "#232a3a" }  -- line changed on both sides: dark blue
    hl.GitDiffText    = { bg = "#33507a" }  -- the changed part of that line
    hl.GitDiffFiller  = {}                  -- empty space opposite a line
  end,
})
vim.cmd.colorscheme("tokyonight")

-- Fuzzy finder (fzf-lua) ------------------------------------------------
-- Git status letter in front of each file: M changed, A added, R renamed,
-- ? new (untracked). A green M is already staged; unchanged files have none.
-- This is the command the letters come from:
--   --short                  paths relative to the current folder, so it also
--                            works when Neovim is started in a subfolder
--   --untracked-files=all    every new file, not just the new folder's name
local git_status_cmd = {
  "git", "-c", "color.status=false", "-c", "core.quotePath=false",
  "-c", "status.relativePaths=true", "-c", "status.branch=false",
  "--no-optional-locks", "status", "--short", "--untracked-files=all",
}
require("fzf-lua").setup({
  -- fzf is found on PATH (install.sh puts it in ~/.local/bin).
  defaults = { file_icons = false }, -- icons need a Nerd Font; off for now
  -- --tiebreak=length: on equally good matches the shortest path comes first.
  -- fzf's own rule for paths counts the git letter as part of the path and
  -- would list app/README.md before README.md.
  files = {
    git_icons = true, git_status_cmd = git_status_cmd,
    fzf_opts = { ["--tiebreak"] = "length" },
  },
  grep  = { git_icons = true, git_status_cmd = git_status_cmd },
  -- Same colors as the file tree: blue = changed, green = new.
  git = { icons = {
    ["M"] = { icon = "M", color = "blue" },
    ["?"] = { icon = "?", color = "green" },
  } },
  -- Quick Open (Ctrl-p): plain prompt instead of the project path,
  -- and the preview below the list so the list (and its "$ @ #" guide line)
  -- gets the full window width.
  global = {
    git_icons = true,
    git_status_cmd = git_status_cmd,
    -- Search only the file name, not the git letter in front of it (fzf-lua
    -- puts a special space between the two). Otherwise "^name" never matches.
    fzf_opts = {
      ["--delimiter"] = "[" .. require("fzf-lua.utils").nbsp .. "]", ["--nth"] = "-1..",
      ["--tiebreak"] = "length",  -- see `files` above
    },
    prompt = "> ",
    cwd_prompt = false,
    cwd_header = false,
    winopts = { preview = { layout = "vertical", vertical = "down:45%" } },
  },
  keymap = {
    builtin = {
      true,                          -- keep all default keys, add the ones below
      ["<C-l>"] = "focus-preview",   -- jump into the preview (then j/k, /search, gg, G...)
    },
  },
})

-- Coming back to the prompt from the preview: start typing right away
-- instead of having to press `i` first.
vim.api.nvim_create_autocmd("BufEnter", {
  callback = function()
    if vim.bo.filetype == "fzf" then vim.cmd.startinsert() end
  end,
})

-- Ctrl-l switches focus:
--   fzf preview  -> fzf prompt   (the prompt side is mapped in fzf-lua above)
--   file tree / Changes panel -> last file window
--   file window  -> file tree    (when the tree is open in this tab)
-- Otherwise it keeps Neovim's default: clear search highlight + redraw.
vim.keymap.set("n", "<C-l>", function()
  local cur = vim.api.nvim_get_current_win()

  local fzf_win = require("fzf-lua.win").__SELF()
  if fzf_win and fzf_win.preview_winid == cur and fzf_win.fzf_winid and vim.api.nvim_win_is_valid(fzf_win.fzf_winid) then
    vim.api.nvim_set_current_win(fzf_win.fzf_winid)
    return
  end

  local tree = require("atelier.tree")._state()
  local tree_open = tree and tree.win and vim.api.nvim_win_is_valid(tree.win)
    and vim.api.nvim_win_get_buf(tree.win) == tree.buf
  if tree_open then
    if cur == tree.win or cur == tree.changes_win then
      require("atelier.tree").focus_editor()
    elseif vim.api.nvim_win_get_config(cur).relative == "" then  -- not from a popup
      vim.api.nvim_set_current_win(tree.win)
    end
    return
  end

  vim.cmd("nohlsearch | diffupdate | normal! \12")
end, { desc = "Switch focus: fzf preview/prompt, tree/file; else redraw" })

-- Every picker runs from the editor window (panes.from_editor): pressed in the
-- file tree, it would otherwise open the chosen file inside the tree's column.
local fzf = require("fzf-lua")
local from_editor = require("panes").from_editor
-- resume = true: reopen with the last search text (Ctrl-u clears it for a new search)
vim.keymap.set("n", "<leader>fg", from_editor(function() fzf.live_grep({ resume = true }) end), { desc = "Grep in project" })
vim.keymap.set("n", "<leader>fw", from_editor(fzf.grep_cword), { desc = "Grep word under cursor" })
vim.keymap.set("n", "<leader>fb", from_editor(fzf.buffers),    { desc = "Open buffers" })
vim.keymap.set("n", "<leader>fo", from_editor(fzf.oldfiles),   { desc = "Recent files" })
vim.keymap.set("n", "<leader>fh", from_editor(fzf.helptags),   { desc = "Help pages" })
vim.keymap.set("n", "<leader>fr", from_editor(fzf.resume),     { desc = "Resume last picker" })

-- Quick Open, like VS Code's Ctrl-p. Searches files by default (so there's no
-- separate "find files" key); prefixes switch source: $ open buffers,
-- @ symbols in file, # project symbols (symbols need an LSP). "name:42" opens
-- the file at line 42 (needs fzf >= 0.59).
-- Replaces Neovim's default Ctrl-p in normal mode, which is just "line up" (= k).
vim.keymap.set("n", "<C-p>", from_editor(fzf.global), { desc = "Quick open (files, $buffers, @symbols)" })

-- Sidebar tree (lua/atelier/tree.lua) -----------------------------------
-- Project tree on the left with git + diagnostic badges, following the
-- current file, plus a Changes panel pinned below it in git repos. Press ?
-- inside it for all keys. It also opens folders: `nvim .` and `:e some/dir`.
-- Its helper modules (icons, palette, frame, find, project) are small
-- stand-ins in lua/atelier/.
-- File-type icons and curved lines in the tree need a Nerd Font, or the Nerd
-- Fonts symbols font next to your usual one (install.sh installs it). Set this
-- to false without one: the tree then uses plain characters.
vim.g.nerd_font = true
require("atelier.tree").setup({
  follow = true,        -- reveal and highlight the file you're editing
  show_ignored = true,  -- show gitignored files (dimmed); I toggles
  git = true,           -- git status badges
})
vim.keymap.set("n", "<leader>e", function() require("atelier.tree").toggle() end, { desc = "Toggle file tree" })
vim.keymap.set("n", "<leader>ff", function() require("atelier.tree").focus() end, { desc = "Open / go to file tree" })
-- Inside the tree, Ctrl-p searches the folder under the cursor instead of the
-- whole project (a key of the tree itself, see `?` there).
vim.keymap.set("n", "<leader>gc", function() require("atelier.tree").focus_changes() end, { desc = "Go to git Changes panel" })

-- Side panes (lua/panes.lua) --------------------------------------------
-- The tree and fzf windows don't run ":" commands: ":" there jumps to the
-- editor first, and quitting the last editor window quits Neovim.
require("panes").setup()

-- Git markers (lua/git_signs.lua) ---------------------------------------
-- Bars next to the line numbers: green = added, blue = changed, red = removed,
-- compared with the last commit.
require("git_signs").setup()

-- See the changes (lua/git_diff.lua) ------------------------------------
-- Click a marker, or Space g p: the last commit and your file side by side.
-- The same again closes it.
require("git_diff").setup()
vim.keymap.set("n", "<leader>gp", from_editor(function() require("git_diff").toggle() end), { desc = "Show git changes side by side" })

-- CSV / TSV (csvview.nvim) ---------------------------------------------
-- Columns lined up like a table, each column in its own color, and the header
-- row stays at the top while scrolling. Only the display changes: the file
-- keeps its commas. :CsvViewToggle turns it off and on for a file.
-- Shortcuts, only inside CSV/TSV files (csvview has no others):
--   cif / dif / yif / vif   change / empty / copy / select one cell (af: with its comma)
--   Tab / Shift-Tab         end of the next / previous cell
--   Enter / Shift-Enter     same column, next / previous row
require("csvview").setup({
  view = {
    display_mode = "border",                 -- show the separator as │
    sticky_header = { enabled = true, separator = "─" },
  },
  keymaps = {
    textobject_field_inner = { "if", mode = { "o", "x" } },
    textobject_field_outer = { "af", mode = { "o", "x" } },
    jump_next_field_end = { "<Tab>", mode = { "n", "v" } },
    jump_prev_field_end = { "<S-Tab>", mode = { "n", "v" } },
    jump_next_row = { "<Enter>", mode = { "n", "v" } },
    jump_prev_row = { "<S-Enter>", mode = { "n", "v" } },
  },
})
vim.api.nvim_create_autocmd("FileType", {
  pattern = { "csv", "tsv" },
  group = vim.api.nvim_create_augroup("CsvView", { clear = true }),
  callback = function(ev) require("csvview").enable(ev.buf) end,
})

-- Markdown: strikethrough only for ~~text~~ -----------------------------
-- Neovim's markdown highlighting also treats a single ~ as strikethrough, so
-- paths like ~/config draw a line through everything up to the next ~, even
-- across lines. Load the built-in highlight rules, but only strike through text
-- wrapped in double tildes. If a future Neovim changes that rule, its own
-- version is kept as it is.
do
  local file = vim.treesitter.query.get_files("markdown_inline", "highlights")[1]
  local rules = file and table.concat(vim.fn.readfile(file), "\n")
  local default = "(strikethrough) @markup.strikethrough"
  if rules and rules:find(default, 1, true) then
    local double_only = '((strikethrough) @markup.strikethrough (#lua-match? @markup.strikethrough "^~~.*~~$"))'
    vim.treesitter.query.set("markdown_inline", "highlights", (rules:gsub(vim.pesc(default), double_only)))
  end
end

-- Markdown preview (lua/glow.lua) ---------------------------------------
-- :Glow, or Space m p in a markdown file: render it with glow in a popup.
require("glow").setup()
