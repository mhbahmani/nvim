-- Git markers next to the line numbers, like the gutter in JetBrains IDEs.
--
--   green ┃  line added          blue ┃  line changed
--   red   ▁  lines were removed below this one (▔ = above the first line)
--
-- The buffer, including unsaved edits, is compared with the last commit (HEAD).
-- Files git doesn't know yet, and files outside a repository, get no markers.
-- There are no keymaps or commands here; lua/git_diff.lua opens the changes.
local M = {}
local api = vim.api
local ns = api.nvim_create_namespace("GitSigns")

local SIGNS = {
  added       = { "┃", "GitSignAdded" },
  changed     = { "┃", "GitSignChanged" },
  removed     = { "▁", "GitSignRemoved" },
  removed_top = { "▔", "GitSignRemoved" },
}

-- Per buffer: { base = text in HEAD or nil, load = n, edit = n }. The counters
-- let a newer request cancel an older one that is still waiting.
local state = {}

-- Compare HEAD with the buffer. Returns a list of changed blocks:
-- { first old line, number of old lines, first new line, number of new lines }.
local function diff(base, buf)
  local text = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
  -- Same line ending at the end of both, so only real changes count.
  if text ~= "" then text = text .. "\n" end
  if base ~= "" and base:sub(-1) ~= "\n" then base = base .. "\n" end
  -- linematch pairs up similar lines, so a line inserted next to an edited
  -- one shows as "added" instead of the whole block showing as "changed".
  return vim.text.diff(base, text, { result_type = "indices", linematch = 60 })
end

-- Which marker goes on which line: { [line number] = kind }.
local function compare(base, buf)
  local marks = {}
  for _, hunk in ipairs(diff(base, buf)) do
    local old_count, first, new_count = hunk[2], hunk[3], hunk[4]
    if new_count == 0 then
      -- Only removed: `first` is the line above the gap (0 = top of the file).
      if first == 0 then marks[1] = "removed_top" else marks[first] = "removed" end
    else
      for i = 0, new_count - 1 do
        marks[first + i] = i < old_count and "changed" or "added"
      end
    end
  end
  return marks
end

local function draw(buf)
  if not api.nvim_buf_is_loaded(buf) then return end
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local base = state[buf] and state[buf].base
  if not base then return end
  for line, kind in pairs(compare(base, buf)) do
    api.nvim_buf_set_extmark(buf, ns, line - 1, 0, {
      sign_text = SIGNS[kind][1], sign_hl_group = SIGNS[kind][2],
    })
  end
end

-- Read the file's last committed version in the background, then draw.
local function load(buf)
  if not api.nvim_buf_is_loaded(buf) or vim.bo[buf].buftype ~= "" then return end
  -- Follow symlinks: git tracks the real file.
  local path = vim.uv.fs_realpath(api.nvim_buf_get_name(buf))
  if not path or vim.fn.isdirectory(path) == 1 then return end

  state[buf] = state[buf] or { load = 0, edit = 0 }
  local s = state[buf]
  s.load = s.load + 1
  local request = s.load
  vim.system(
    { "git", "-C", vim.fs.dirname(path), "cat-file", "blob", "HEAD:./" .. vim.fs.basename(path) },
    {},
    vim.schedule_wrap(function(result)
      if state[buf] ~= s or s.load ~= request then return end
      local before = s.base
      s.base = result.code == 0 and result.stdout or nil
      -- Windows line endings: Neovim keeps the \r out of the buffer's lines.
      if s.base and api.nvim_buf_is_loaded(buf) and vim.bo[buf].fileformat == "dos" then
        s.base = s.base:gsub("\r\n", "\n")
      end
      draw(buf)
      if s.base ~= before then
        api.nvim_exec_autocmds("User", { pattern = "GitBaseChanged", data = { buf = buf } })
      end
    end)
  )
end

-- Redraw shortly after the last edit instead of on every key.
local function edited(buf)
  local s = state[buf]
  if not s or not s.base then return end
  s.edit = s.edit + 1
  local edit = s.edit
  vim.defer_fn(function()
    if state[buf] == s and s.edit == edit then draw(buf) end
  end, 100)
end

-- The file's text in the last commit, or nil when git doesn't have it.
function M.base(buf)
  return state[buf] and state[buf].base
end

-- The line in the last commit that matches `line` in the buffer.
function M.base_line(buf, line)
  local shift = 0
  for _, hunk in ipairs(diff(M.base(buf), buf)) do
    local old, old_count, new, new_count = unpack(hunk)
    if new_count == 0 then
      if line > new then shift = shift + old_count end        -- removed above this line
    elseif line >= new + new_count then
      shift = shift + old_count - new_count                   -- changed above this line
    elseif line >= new then
      return math.max(1, math.min(old + line - new, old + old_count - 1))  -- inside the change
    end
  end
  return line + shift
end

-- Is there a marker on this line (or, without `line`, anywhere in the buffer)?
function M.has_marker(buf, line)
  local from, to = 0, -1
  if line then from, to = { line - 1, 0 }, { line - 1, -1 } end
  return #api.nvim_buf_get_extmarks(buf, ns, from, to, { limit = 1 }) > 0
end

function M.setup()
  if vim.fn.executable("git") ~= 1 then return end

  -- Always reserve the marker column, so text doesn't jump sideways when the
  -- first marker appears.
  vim.opt.signcolumn = "yes"

  -- Fallback colors; a theme can set these three groups itself.
  for group, link in pairs({ GitSignAdded = "Added", GitSignChanged = "Changed", GitSignRemoved = "Removed" }) do
    api.nvim_set_hl(0, group, { link = link, default = true })
  end

  local group = api.nvim_create_augroup("GitSigns", { clear = true })
  api.nvim_create_autocmd({ "BufReadPost", "BufWritePost", "BufEnter" }, {
    group = group, callback = function(ev) load(ev.buf) end,
  })
  -- Coming back from another app or a terminal: there may be a new commit.
  api.nvim_create_autocmd({ "FocusGained", "TermClose", "ShellCmdPost" }, {
    group = group, callback = function()
      for _, win in ipairs(api.nvim_list_wins()) do load(api.nvim_win_get_buf(win)) end
    end,
  })
  api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP" }, {
    group = group, callback = function(ev) edited(ev.buf) end,
  })
  api.nvim_create_autocmd("BufUnload", {
    group = group, callback = function(ev) state[ev.buf] = nil end,
  })
end

return M
