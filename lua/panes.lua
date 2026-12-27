-- Side panes vs. the main editor.
--
-- Side panes (the file tree, the fzf picker and its preview) are helpers for
-- the editor, not places to run Ex commands:
--   * Pressing ":" in a side pane closes the picker if one is open, moves
--     focus to the main editor window, and opens the command line there.
--     So ":q!" typed anywhere acts on the editor, never on a pane.
--   * Quitting the last editor window in a tab also closes that tab's side
--     panes, so ":q" / ":q!" / ":wq" quits Neovim instead of leaving a lone
--     tree behind.
--
-- Which windows are side panes:
--   * filetypes listed in M.side_filetypes
--   * the fzf-lua preview window
--   * any window with `vim.w.side_pane = true`
-- A window can opt back in to ":" commands with `vim.w.allow_cmdline = true`.
local M = {}
local api = vim.api

M.side_filetypes = {
  ["atelier-tree"] = true,  -- lua/atelier/tree.lua (Space e)
  ["fzf"] = true,           -- fzf-lua prompt, when in normal mode
  ["csvview-info"] = true,  -- csvview's :CsvViewInfo popup
}

local function fzf_win()
  local ok, win = pcall(function() return require("fzf-lua.win").__SELF() end)
  if ok and win and win.fzf_winid and api.nvim_win_is_valid(win.fzf_winid) then return win end
end

local function floating(win)
  return api.nvim_win_get_config(win).relative ~= ""
end

function M.is_side_pane(win)
  win = win or api.nvim_get_current_win()
  if vim.w[win].allow_cmdline then return false end
  if vim.w[win].side_pane then return true end
  if M.side_filetypes[vim.bo[api.nvim_win_get_buf(win)].filetype] then return true end
  local fzf = fzf_win()
  return fzf ~= nil and win == fzf.preview_winid
end

-- A window that shows file content: not a side pane and not a popup.
local function is_editor(win)
  return not floating(win) and not M.is_side_pane(win)
end

-- Abort the open fzf picker (as if Esc was pressed) and wait for it to close.
local function close_picker()
  local fzf = fzf_win()
  if not fzf then return end
  local chan = vim.bo[fzf.fzf_bufnr].channel
  if chan and chan > 0 then api.nvim_chan_send(chan, "\27") end
  vim.wait(1000, function() return not api.nvim_win_is_valid(fzf.fzf_winid) end, 10)
end

local function focus_editor()
  local cur = api.nvim_get_current_win()
  if vim.bo[api.nvim_win_get_buf(cur)].filetype == "atelier-tree" then
    require("atelier.tree").focus_editor()  -- returns to the last file window
    return
  end
  local prev = vim.fn.win_getid(vim.fn.winnr("#"))
  if prev ~= 0 and is_editor(prev) then api.nvim_set_current_win(prev); return end
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if is_editor(win) then api.nvim_set_current_win(win); return end
  end
end

-- Start the command line *now*: "i" puts ":" in front of any keys already
-- typed (fast typing, pasted keys, macros), so "q!<CR>" still follows it.
local function open_cmdline(count)
  api.nvim_feedkeys((count and count > 0 and tostring(count) or "") .. ":", "ni", false)
end

function M.cmdline_in_editor()
  close_picker()
  -- A floating side pane (e.g. the glow preview) is closed rather than left on top.
  local cur = api.nvim_get_current_win()
  if floating(cur) and M.is_side_pane(cur) then api.nvim_win_close(cur, true) end
  if M.is_side_pane() or floating(api.nvim_get_current_win()) then focus_editor() end
  open_cmdline()
end

-- Wrap an action that opens files (a picker, Quick Open...) so it always runs
-- from the editor window: started from a side pane, it would open the file
-- inside that pane's column. A floating side pane is closed first.
function M.from_editor(action)
  return function(...)
    local cur = api.nvim_get_current_win()
    if M.is_side_pane(cur) then
      if floating(cur) then api.nvim_win_close(cur, true) end
      if M.is_side_pane() then focus_editor() end
    end
    return action(...)
  end
end

function M.setup()
  -- ":" in a side pane -> command line in the editor. Elsewhere ":" behaves
  -- as usual (counts like 5: still give :.,.+4).
  vim.keymap.set("n", ":", function()
    if M.is_side_pane() then
      M.cmdline_in_editor()
    else
      open_cmdline(vim.v.count)
    end
  end, { desc = "Command line (side panes send it to the editor)" })

  -- Closing the last editor window in a tab closes its side panes too.
  api.nvim_create_autocmd("QuitPre", {
    group = api.nvim_create_augroup("SidePanes", { clear = true }),
    callback = function()
      local cur = api.nvim_get_current_win()
      if not is_editor(cur) then return end
      local panes = {}
      for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        if win ~= cur and not floating(win) then
          if not M.is_side_pane(win) then return end  -- another editor window stays
          panes[#panes + 1] = win
        end
      end
      -- Plain ":q" with unsaved changes must be refused, and the panes stay.
      -- Neovim only refuses by itself when no other window is left; with a pane
      -- open it would close the file and keep the changes in a hidden buffer.
      -- Turning 'hidden' off for this one command makes it refuse here too.
      if #panes > 0 and vim.bo.modified and vim.fn.histget(":", -1):match("^%s*q[uit]*%s*$") then
        local hidden = vim.o.hidden
        vim.o.hidden = false
        vim.schedule(function() vim.o.hidden = hidden end)
        return
      end
      for _, win in ipairs(panes) do pcall(api.nvim_win_close, win, true) end
    end,
  })
end

return M
