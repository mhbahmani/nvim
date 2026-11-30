-- Markdown preview with glow (https://github.com/charmbracelet/glow).
--
-- :Glow (or Space m p in a markdown file) renders the current buffer,
-- including unsaved edits, in a floating window. glow's pager is `less`:
--   j / k, Ctrl-d / Ctrl-u, g / G, /search   move around
--   q or Esc                                 close the preview
-- The preview is a side pane (lua/panes.lua): ":" there closes it and opens
-- the command line in the editor.
local M = {}
local api = vim.api

function M.preview()
  if vim.fn.executable("glow") ~= 1 then
    vim.notify("glow is not installed (expected in ~/.local/bin)", vim.log.levels.ERROR)
    return
  end

  -- Render what's in the buffer right now, saved or not.
  local file = vim.fn.tempname() .. ".md"
  vim.fn.writefile(api.nvim_buf_get_lines(0, 0, -1, false), file)
  local title = vim.fn.expand("%:t")
  if title == "" then title = "[No Name]" end

  local width = math.min(vim.o.columns - 8, 110)
  local height = vim.o.lines - 6
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"  -- closing the window also stops glow
  local win = api.nvim_open_win(buf, true, {
    relative = "editor", style = "minimal", border = "rounded",
    width = width, height = height,
    row = math.floor((vim.o.lines - height) / 2) - 1,
    col = math.floor((vim.o.columns - width) / 2),
    title = " " .. title .. " ", title_pos = "center",
    footer = " q close ", footer_pos = "right",
  })
  vim.w[win].side_pane = true  -- no ":" commands here (see CLAUDE.md)

  local function close()
    if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
    vim.fn.delete(file)
  end

  -- -p: page through `less`; -s dark: fixed style (auto-detect can't see
  -- the real background inside Neovim); -w: wrap to the window width.
  vim.fn.jobstart({ "glow", "-p", "-s", "dark", "-w", tostring(width - 4), file }, {
    term = true,
    env = { PAGER = "less -r" },
    on_exit = function() vim.schedule(close) end,
  })
  vim.keymap.set("t", "<Esc>", close, { buffer = buf, desc = "Close glow preview" })
  vim.cmd.startinsert()  -- keys go straight to the pager
end

function M.setup()
  api.nvim_create_user_command("Glow", M.preview, { desc = "Preview markdown with glow" })
  api.nvim_create_autocmd("FileType", {
    pattern = "markdown",
    group = api.nvim_create_augroup("GlowPreview", { clear = true }),
    callback = function(ev)
      vim.keymap.set("n", "<leader>mp", M.preview, { buffer = ev.buf, desc = "Markdown preview (glow)" })
    end,
  })
end

return M
