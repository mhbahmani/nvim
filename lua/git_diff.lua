-- See a file's changes side by side: your file on the left, the last commit on
-- the right, using Neovim's built-in diff view.
--
--   click a git marker   open at that line; click a marker again to close
--   Space g p            open / close (keymap in init.lua)
--   q                    close, from the "last commit" side
--   ]c / [c              next / previous change (built into Neovim's diff view)
--
-- You keep editing in your own window, and the colors follow as you type. The
-- "last commit" side is read-only and a side pane (lua/panes.lua): no ":" commands.
local M = {}
local api = vim.api
local signs = require("git_signs")

-- The open view: { buf, win = your file; base_buf, base_win = last commit;
-- saved = your window's settings before }. Only one is open at a time.
local view
local TITLE = " YOUR FILE"

-- Colors per side, instead of Neovim's default diff colors: a line that only
-- one side has is green in your file (added) and red in the last commit (removed).
-- The empty space opposite it gets no color at all.
local COLORS = {
  file = "DiffAdd:GitDiffAdded,DiffDelete:GitDiffFiller,DiffChange:GitDiffChanged,DiffText:GitDiffText",
  base = "DiffAdd:GitDiffRemoved,DiffDelete:GitDiffFiller,DiffChange:GitDiffChanged,DiffText:GitDiffText",
}
-- Missing lines are blank, not a row of "-".
local FILL = "diff: "

-- Window settings this view changes that :diffoff doesn't put back.
local SAVED = { "winbar", "winhighlight", "fillchars" }
local function local_opt(win, name)
  return api.nvim_get_option_value(name, { scope = "local", win = win })
end

local function set_base_text(base_buf, text)
  vim.bo[base_buf].modifiable = true
  api.nvim_buf_set_lines(base_buf, 0, -1, false, vim.split((text:gsub("\n$", "")), "\n", { plain = true }))
  vim.bo[base_buf].modifiable = false
end

function M.close()
  local v = view
  if not v then return end
  view = nil  -- first, because closing the window below calls this again
  if api.nvim_win_is_valid(v.win) then
    api.nvim_win_call(v.win, function() vim.cmd("diffoff") end)  -- also restores scrolling, wrap, folds
    for name, value in pairs(v.saved) do
      api.nvim_set_option_value(name, value, { scope = "local", win = v.win })
    end
  end
  if api.nvim_win_is_valid(v.base_win) then
    if api.nvim_get_current_win() == v.base_win and api.nvim_win_is_valid(v.win) then
      api.nvim_set_current_win(v.win)
    end
    pcall(api.nvim_win_close, v.base_win, true)
  end
end

function M.open()
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  local base = signs.base(buf)
  if not base or not signs.has_marker(buf) then
    vim.notify(base and "No changes since the last commit" or "This file is not in the last commit")
    return
  end
  if vim.wo[win].diff then return end  -- already in someone else's diff (nvim -d, a merge tool)

  local base_buf = api.nvim_create_buf(false, true)
  vim.bo[base_buf].bufhidden = "wipe"
  set_base_text(base_buf, base)
  -- Same colors as your file, without starting anything tied to its filetype.
  if vim.treesitter.highlighter.active[buf] then
    pcall(vim.treesitter.start, base_buf, vim.treesitter.language.get_lang(vim.bo[buf].filetype))
  else
    vim.bo[base_buf].syntax = vim.bo[buf].syntax
  end

  local base_win = api.nvim_open_win(base_buf, false, { split = "right", win = win })
  local saved = {}
  for _, name in ipairs(SAVED) do saved[name] = local_opt(win, name) end
  view = { buf = buf, win = win, base_buf = base_buf, base_win = base_win, saved = saved }
  vim.w[base_win].side_pane = true  -- no ":" commands here (see CLAUDE.md)

  for _, w in ipairs({ base_win, win }) do
    api.nvim_win_call(w, function() vim.cmd("diffthis") end)
    vim.wo[w].foldenable, vim.wo[w].foldcolumn = false, "0"  -- show the whole file
  end
  -- Both sides get a title, so their lines stay level with each other.
  vim.wo[base_win].winbar = " LAST COMMIT"
  vim.wo[win].winbar = TITLE
  vim.wo[base_win].winhighlight, vim.wo[win].winhighlight = COLORS.base, COLORS.file
  vim.wo[base_win].fillchars, vim.wo[win].fillchars = FILL, FILL
  vim.wo[base_win].relativenumber = false
  vim.wo[base_win].signcolumn = "no"
  vim.wo[base_win].winfixbuf = true  -- never open another file in here
  for _, key in ipairs({ "q", "<leader>gp" }) do
    vim.keymap.set("n", key, M.close, { buffer = base_buf, nowait = true, desc = "Close the side-by-side view" })
  end
  -- Line both sides up at the cursor. Neovim does this itself only once the
  -- cursor moves; until then the "last commit" side would still be on line 1.
  local line = signs.base_line(buf, api.nvim_win_get_cursor(win)[1])
  api.nvim_win_set_cursor(base_win, { math.min(line, api.nvim_buf_line_count(base_buf)), 0 })
  vim.cmd("syncbind")
end

function M.toggle()
  local same = view and view.win == api.nvim_get_current_win()
  M.close()
  if not same then M.open() end
end

-- A click on a marker opens the view at that line. Any other click is passed on.
local function click()
  local pos = vim.fn.getmousepos()
  if pos.line == 0 or pos.wincol > 2 or not api.nvim_win_is_valid(pos.winid) then return "<LeftMouse>" end
  if not signs.has_marker(api.nvim_win_get_buf(pos.winid), pos.line) then return "<LeftMouse>" end
  vim.schedule(function()
    vim.cmd("stopinsert")
    api.nvim_set_current_win(pos.winid)
    api.nvim_win_set_cursor(pos.winid, { pos.line, 0 })
    M.toggle()
  end)
  return "<Ignore>"
end

function M.setup()
  -- Fallback colors; a theme can set these groups itself (see init.lua).
  for group, link in pairs({
    GitDiffAdded = "DiffAdd", GitDiffRemoved = "DiffDelete", GitDiffChanged = "DiffChange",
    GitDiffText = "DiffText", GitDiffFiller = "Normal",
  }) do
    api.nvim_set_hl(0, group, { link = link, default = true })
  end

  vim.keymap.set({ "n", "i" }, "<LeftMouse>", click, { expr = true, desc = "Click a git marker: show changes" })

  local group = api.nvim_create_augroup("GitDiff", { clear = true })
  -- Either window closed: end the view.
  api.nvim_create_autocmd("WinClosed", { group = group, callback = function(ev)
    local win = tonumber(ev.match)
    if view and (win == view.win or win == view.base_win) then vim.schedule(M.close) end
  end })
  api.nvim_create_autocmd({ "BufWinEnter", "BufEnter" }, { group = group, callback = function()
    -- Another file opened in your window: end the view.
    if view and api.nvim_win_is_valid(view.win) and api.nvim_win_get_buf(view.win) ~= view.buf then M.close() end
    -- Neovim remembers window settings per file, so coming back to the first
    -- file later would bring its half of the ended view back. Clear that.
    local win = api.nvim_get_current_win()
    if vim.wo[win].winbar == TITLE and not (view and view.win == win) then
      vim.cmd("diffoff")
      for _, name in ipairs(SAVED) do api.nvim_set_option_value(name, "", { scope = "local", win = win }) end
    end
  end })
  -- A new commit: the "last commit" side follows.
  api.nvim_create_autocmd("User", { group = group, pattern = "GitBaseChanged", callback = function(ev)
    if not view or ev.data.buf ~= view.buf then return end
    local base = signs.base(view.buf)
    if base then set_base_text(view.base_buf, base) else M.close() end
  end })
end

return M
