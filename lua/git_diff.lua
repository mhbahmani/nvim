-- See a file's changes side by side: the last commit on the left, your file on
-- the right, using Neovim's built-in diff view.
--
--   click a git marker   open at that line; click a marker again to close
--   Space g p            open / close (keymap in init.lua)
--   q                    close, from the left side
--   ]c / [c              next / previous change (built into Neovim's diff view)
--
-- You keep editing in your own window, and the colors follow as you type. The
-- left side is read-only and a side pane (lua/panes.lua): no ":" commands.
local M = {}
local api = vim.api
local signs = require("git_signs")

-- The open view: { buf, win = your file; base_buf, base_win = last commit;
-- winbar = your window's winbar before }. Only one is open at a time.
local view
local TITLE = " YOUR FILE"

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
    vim.wo[v.win].winbar = v.winbar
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

  local base_win = api.nvim_open_win(base_buf, false, { split = "left", win = win })
  view = { buf = buf, win = win, base_buf = base_buf, base_win = base_win, winbar = vim.wo[win].winbar }
  vim.w[base_win].side_pane = true  -- no ":" commands here (see CLAUDE.md)

  for _, w in ipairs({ base_win, win }) do
    api.nvim_win_call(w, function() vim.cmd("diffthis") end)
    vim.wo[w].foldenable, vim.wo[w].foldcolumn = false, "0"  -- show the whole file
  end
  -- Both sides get a title, so their lines stay level with each other.
  vim.wo[base_win].winbar = " LAST COMMIT"
  vim.wo[win].winbar = TITLE
  vim.wo[base_win].relativenumber = false
  vim.wo[base_win].signcolumn = "no"
  vim.wo[base_win].winfixbuf = true  -- never open another file in here
  for _, key in ipairs({ "q", "<leader>gp" }) do
    vim.keymap.set("n", key, M.close, { buffer = base_buf, nowait = true, desc = "Close the side-by-side view" })
  end
  -- Line both sides up at the cursor. Neovim does this itself only once the
  -- cursor moves; until then the left side would still be on line 1.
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
      vim.wo[win].winbar = ""
    end
  end })
  -- A new commit: the left side follows.
  api.nvim_create_autocmd("User", { group = group, pattern = "GitBaseChanged", callback = function(ev)
    if not view or ev.data.buf ~= view.buf then return end
    local base = signs.base(view.buf)
    if base then set_base_text(view.base_buf, base) else M.close() end
  end })
end

return M
