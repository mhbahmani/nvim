-- Project sidebar: icons, indent guides, Git and diagnostic decorations,
-- follow-the-current-file, and file operations (add, rename, delete, cut, copy, paste).
--
--   require("atelier.tree").setup({ follow = true, show_ignored = true, git = true })
local M = {}
local frame = require("atelier.frame")
local api, fn, fs, uv = vim.api, vim.fn, vim.fs, vim.uv
local palette = require("atelier.palette")
local icons = require("atelier.icons")
local ns = api.nvim_create_namespace("AtelierTree")
local tabs = {}
local clipboard -- { op = "copy" | "cut", paths = { ... } }

local config = { follow = true, show_ignored = true, git = true }

-- Small helpers -----------------------------------------------------------------

local function visible(tree)
  return tree and tree.win and api.nvim_win_is_valid(tree.win)
    and api.nvim_win_get_buf(tree.win) == tree.buf
end

local function in_changes(tree, win)
  win = win or api.nvim_get_current_win()
  return tree.changes_win ~= nil and win == tree.changes_win and api.nvim_win_is_valid(win)
end

-- The row under the cursor: in the Changes panel when it has focus,
-- otherwise in the tree.
local function current_row(tree)
  if in_changes(tree) then
    return tree.change_rows and tree.change_rows[api.nvim_win_get_cursor(tree.changes_win)[1]]
  end
  local row = api.nvim_win_get_cursor(tree.win)[1]
  return tree.rows[row] or tree.rows[row - 1]
end

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "Tree" })
end

local timers = {}
local function debounce(key, ms, callback)
  local timer = timers[key]
  if not timer then
    timer = uv.new_timer()
    timers[key] = timer
  end
  timer:stop()
  timer:start(ms, 0, vim.schedule_wrap(callback))
end

local function each_visible(callback)
  for _, tree in pairs(tabs) do
    if visible(tree) then callback(tree) end
  end
end

local function escape_bar(text)
  return (text:gsub("%%", "%%%%"))
end

-- Cut text to a display width from the start: "…/web/tasks/main.yml".
-- Used for paths, where the end (the file name) is what matters.
local function fit_start(text, max)
  max = math.max(1, max)
  if fn.strdisplaywidth(text) <= max then return text end
  local out = text
  while out ~= "" and fn.strdisplaywidth(out) > max - 1 do
    out = fn.strcharpart(out, 1)
  end
  return "…" .. out
end

-- Cut text to a display width, ending with an ellipsis.
local function fit(text, max)
  max = math.max(1, max)
  if fn.strdisplaywidth(text) <= max then return text end
  local out = fn.strcharpart(text, 0, math.max(0, max - 1))
  while out ~= "" and fn.strdisplaywidth(out) > max - 1 do
    out = fn.strcharpart(out, 0, fn.strchars(out) - 1)
  end
  return out .. "…"
end

-- Directory reading -------------------------------------------------------------

-- Read one directory when it is expanded. Entries in unopened subtrees cost nothing.
local function children(tree, path)
  if tree.children[path] then return tree.children[path] end
  local handle, err = uv.fs_scandir(path)
  if not handle then return {}, err end
  local entries = {}
  while true do
    local name, kind = uv.fs_scandir_next(handle)
    if not name then break end
    local child = fs.joinpath(path, name)
    local target
    if kind == "link" or not kind then target = uv.fs_stat(child) end
    entries[#entries + 1] = {
      name = name, path = child, dir = kind == "directory" or (target and target.type == "directory") or false,
      link = kind == "link", order = name:lower(),
    }
  end
  table.sort(entries, function(a, b)
    if a.dir ~= b.dir then return a.dir end
    if a.order == b.order then return a.name < b.name end
    return a.order < b.order
  end)
  tree.children[path] = entries
  return entries
end

-- Git status -----------------------------------------------------------------------

local STATUS = {
  conflict = { rank = 5, group = "AtelierTreeGitConflict" },
  modified = { rank = 4, group = "AtelierTreeGitModified" },
  removed = { rank = 4, group = "AtelierTreeGitRemoved" },
  added = { rank = 3, group = "AtelierTreeGitAdded" },
  renamed = { rank = 3, group = "AtelierTreeGitRenamed" },
  staged = { rank = 3, group = "AtelierTreeGitStaged" },
  untracked = { rank = 2, group = "AtelierTreeGitUntracked" },
  ignored = { rank = 0, group = "AtelierTreeGitIgnored" },
}

local function classify(x, y)
  if x == "?" then return "untracked" end
  if x == "!" then return "ignored" end
  if x == "U" or y == "U" or (x == "A" and y == "A") or (x == "D" and y == "D") then return "conflict" end
  if x == "A" or x == "C" then return "added" end
  if x == "R" then return "renamed" end
  if y == "M" or y == "T" then return "modified" end
  if x == "D" or y == "D" then return "removed" end
  if x == "M" or x == "T" then return "staged" end
  return "modified"
end

local function parse_branch(text)
  text = text:gsub("^No commits yet on ", ""):gsub("^Initial commit on ", "")
  local name = text:match("^(.-)%.%.%.") or text:match("^(%S+)")
  if text:find("^HEAD %(no branch%)") then name = "HEAD" end
  return name, tonumber(text:match("ahead (%d+)")), tonumber(text:match("behind (%d+)"))
end

local function empty_git()
  return { map = {}, dirs = {}, count = 0, sig = "" }
end

-- `prefix` is the project root relative to the repository top ("" or "sub/dir/").
-- Everything is keyed by path relative to the project root so symlinked
-- temp folders (/tmp -> /private/tmp) never break the lookup.
local function parse_status(output, prefix)
  local git = empty_git()
  git.sig = output
  local entries = vim.split(output, "\0", { plain = true })
  local i = 1
  while i <= #entries do
    local entry = entries[i]
    i = i + 1
    if entry:sub(1, 3) == "## " then
      git.branch, git.ahead, git.behind = parse_branch(entry:sub(4))
    elseif #entry > 3 then
      local x, y, path = entry:sub(1, 1), entry:sub(2, 2), entry:sub(4)
      -- A rename or copy is followed by its original path.
      if x == "R" or x == "C" or y == "R" or y == "C" then i = i + 1 end
      path = path:gsub("/$", "")
      local rel
      if prefix == "" then
        rel = path
      elseif vim.startswith(path, prefix) then
        rel = path:sub(#prefix + 1)
      elseif path .. "/" == prefix then
        rel = ""
      end
      if rel then
        local cat = classify(x, y)
        git.map[rel] = cat
        if cat ~= "ignored" then
          git.count = git.count + 1
          -- Parents show a dot colored by their most important change.
          local parent = rel
          while true do
            parent = parent:match("^(.*)/[^/]*$") or (parent ~= "" and "" or nil)
            if not parent then break end
            local old = git.dirs[parent]
            if not old or STATUS[old].rank < STATUS[cat].rank then git.dirs[parent] = cat end
            if parent == "" then break end
          end
        end
      end
    end
  end
  return git
end
M._parse_status = parse_status

local render -- forward declaration
local bindings -- forward declaration (the Changes panel reuses the tree's keys)

-- Changes panel ------------------------------------------------------------------
-- A second window pinned under the tree, listing every changed file in the
-- git repository (below the tree's root). Shown only inside a git repo.

local function close_changes(tree)
  if tree.changes_win and api.nvim_win_is_valid(tree.changes_win) then
    pcall(api.nvim_win_close, tree.changes_win, true)
  end
  tree.changes_win, tree.changes_buf = nil, nil
end

local function open_changes(tree)
  if tree.changes_win and api.nvim_win_is_valid(tree.changes_win) then return end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "atelier-tree" -- same side-pane rules as the tree
  local win = api.nvim_open_win(buf, false, { split = "below", win = tree.win, height = 3 })
  local display = vim.wo[win][0]
  display.number, display.relativenumber, display.wrap, display.list = false, false, false, false
  display.signcolumn, display.foldcolumn, display.cursorline = "no", "0", true
  display.spell, display.colorcolumn, display.statuscolumn = false, "", ""
  vim.wo[win].winfixwidth, vim.wo[win].winfixheight, vim.wo[win].winfixbuf = true, true, true
  vim.wo[win].winhighlight = "Normal:AtelierTreePanel,NormalNC:AtelierTreePanel,CursorLine:AtelierTreeFocus,"
    .. "WinBar:AtelierTreeHeader,WinBarNC:AtelierTreeHeader"
  tree.changes_win, tree.changes_buf = win, buf
  bindings(tree, buf)
end

local function remember(tree)
  local node = visible(tree) and current_row(tree)
  if node then tree.selected = node.path end
  return tree.selected
end

local function git_refresh(tree)
  if not config.git or fn.executable("git") == 0 or not visible(tree) then return end
  tree.git_req = (tree.git_req or 0) + 1
  local req, root = tree.git_req, tree.root
  local function apply(git)
    if tree.git_req ~= req or tree.root ~= root or not visible(tree) then return end
    if git.sig == tree.git.sig then return end
    tree.git = git
    render(tree, remember(tree))
  end
  local function status(prefix)
    vim.system({
      "git", "--no-optional-locks", "-C", root, "status", "--porcelain=v1", "-b", "-z", "--ignored=matching",
    }, { text = true }, vim.schedule_wrap(function(result)
      apply(result.code == 0 and parse_status(result.stdout, prefix) or empty_git())
    end))
  end
  if tree.git_prefix then
    status(tree.git_prefix)
  elseif tree.git_prefix == nil then
    vim.system({ "git", "-C", root, "rev-parse", "--show-prefix" }, { text = true }, vim.schedule_wrap(function(result)
      if tree.git_req ~= req then return end
      if result.code ~= 0 then
        tree.git_prefix = false -- not a repository; `r` checks again
        apply(empty_git())
        return
      end
      tree.git_prefix = vim.trim(result.stdout)
      status(tree.git_prefix)
    end))
  end
end

local function git_refresh_all()
  each_visible(git_refresh)
end

-- Diagnostics ------------------------------------------------------------------------

local function collect_diagnostics(tree)
  local map, totals = {}, { 0, 0, 0, 0 }
  local names = {}
  local prefix = tree.root .. "/"
  for _, d in ipairs(vim.diagnostic.get()) do
    local name = names[d.bufnr]
    if name == nil then
      name = api.nvim_buf_is_valid(d.bufnr) and api.nvim_buf_get_name(d.bufnr) or false
      names[d.bufnr] = name
    end
    if name and vim.startswith(name, prefix) then
      local sev = d.severity or 4
      totals[sev] = totals[sev] + 1
      local file = map[name]
      if not file then
        file = { sev = sev, n = 0 }
        map[name] = file
      end
      file.n = file.n + 1
      file.sev = math.min(file.sev, sev)
      local dir = fs.dirname(name)
      while dir and #dir >= #tree.root do
        local entry = map[dir]
        if not entry then
          entry = { sev = sev, n = 0, dir = true }
          map[dir] = entry
        end
        entry.sev = math.min(entry.sev, sev)
        if dir == tree.root then break end
        local up = fs.dirname(dir)
        if up == dir then break end
        dir = up
      end
    end
  end
  local parts = {}
  for path, entry in pairs(map) do parts[#parts + 1] = path .. ":" .. entry.sev .. ":" .. entry.n end
  table.sort(parts)
  return map, totals, table.concat(parts, "\n")
end

local function diagnostics_refresh(tree)
  local map, totals, sig = collect_diagnostics(tree)
  if sig == tree.diag_sig then return end
  tree.diag, tree.diag_totals, tree.diag_sig = map, totals, sig
  render(tree, remember(tree))
end

-- Winbar ----------------------------------------------------------------------------------

local pointer_ns = api.nvim_create_namespace("AtelierTreePointer")
local function pointer(tree, leaving)
  api.nvim_buf_clear_namespace(tree.buf, pointer_ns, 0, -1)
  if not leaving and visible(tree) and api.nvim_get_current_win() == tree.win then
    local line = api.nvim_win_get_cursor(tree.win)[1]
    local row = tree.rows and tree.rows[line]
    api.nvim_buf_set_extmark(tree.buf, pointer_ns, line - 1, 0, {
      virt_text = { { icons.on() and "›" or ">", "AtelierPaneFocus" } }, virt_text_pos = "overlay",
      line_hl_group = row and row.path ~= tree.active and "AtelierTreeFocus" or nil,
    })
  end
end

local function winbar(tree)
  local width = api.nvim_win_get_width(tree.win)
  local browsing = vim.t[tree.tab].atelier_root and tree.root ~= vim.t[tree.tab].atelier_root
  local left_text = width >= 20 and "  FILE INDEX  " or " FILES "
  local left_width = fn.strdisplaywidth(left_text)
  local right, right_width = {}, 0
  local budget = width - left_width - 2
  local function add(text, group)
    local w = fn.strdisplaywidth(text)
    if w <= budget - right_width then
      right[#right + 1] = "%#" .. group .. "#" .. escape_bar(text)
      right_width = right_width + w
      return true
    end
  end
  if browsing then add("= root ", "AtelierTreeBarMuted") end
  local git = tree.git
  local totals = tree.diag_totals
  if totals[1] > 0 then add(icons.diagnostics.ERROR .. totals[1] .. " ", "AtelierTreeBarError") end
  if totals[2] > 0 then add(icons.diagnostics.WARN .. totals[2] .. " ", "AtelierTreeBarWarn") end
  if git.count > 0 then add(icons.ui.modified .. git.count .. " ", "AtelierTreeBarChange") end
  if git.ahead then add("↑" .. git.ahead .. " ", "AtelierTreeBarBranch") end
  if git.behind then add("↓" .. git.behind .. " ", "AtelierTreeBarBranch") end
  if #right == 0 and width >= 24 then add("? keys ", "AtelierTreeBarMuted") end
  vim.wo[tree.win].winbar = "%#AtelierTreeHeader#" .. escape_bar(left_text) .. "%#AtelierTreeBarMuted#%=" .. table.concat(right)
end

-- Rendering ---------------------------------------------------------------------------------

local DIAG_GROUP = { "DiagnosticError", "DiagnosticWarn", "DiagnosticInfo", "DiagnosticHint" }

render = function(tree, focus)
  if not visible(tree) then return end
  local active = tree.active
  vim.b[tree.buf].atelier_file = active and active ~= ""
    and (fs.relpath(tree.root, active) or fn.fnamemodify(active, ":~")) or nil

  local width = api.nvim_win_get_width(tree.win)
  local lines, rows, line_marks, line_virt = {}, {}, {}, {}
  local selected
  local clip = {}
  if clipboard then
    for _, path in ipairs(clipboard.paths) do clip[path] = clipboard.op end
  end
  local diag = tree.diag
  local git = tree.git
  local nerd = icons.on()
  local continuation = {} -- rails for ancestors that have another visible sibling
  local ancestors = {}

  local function open_line() return { text = "", marks = {} } end
  local function put(l, text, group)
    if text == "" then return end
    local start = #l.text
    l.text = l.text .. text
    if group then l.marks[#l.marks + 1] = { start, #l.text, group } end
  end
  local function commit(l, row, virt)
    lines[#lines + 1] = l.text
    rows[#lines] = row
    line_marks[#lines] = l.marks
    line_virt[#lines] = virt
    if row and row.path == focus then selected = #lines end
  end

  -- Leave room for the filename even several packages deep in a narrow split.
  local allowed = math.min(math.floor(width / 6), math.floor((width - 16) / 2))
  local function guides(l, depth)
    local levels = depth - 1
    if levels <= 0 or allowed <= 0 then return end
    local first = 1
    if levels > allowed then
      put(l, "⋯ ", "AtelierMuted")
      first = levels - allowed + 2
    end
    for level = first, levels do
      local rail = continuation[level]
      put(l, rail and (nerd and "│ " or "| ") or "  ", rail)
    end
  end

  local function badges(path, rel, dir, cat, inherited)
    local virt, w = {}, 0
    local d = diag[path]
    if d then
      local glyph = icons.diagnostics[d.sev]
      local text = glyph .. ((not dir and d.n > 1) and tostring(d.n) or "")
      virt[#virt + 1] = { text, DIAG_GROUP[d.sev] }
      w = w + fn.strdisplaywidth(text)
    end
    local shown, show_dot
    if cat and not (inherited and cat == "ignored") then
      shown = cat
    elseif dir and git.dirs[rel] then
      shown, show_dot = git.dirs[rel], true
    end
    if shown then
      if #virt > 0 then virt[#virt + 1] = { " ", "AtelierTreeBadge" }; w = w + 1 end
      local text = show_dot and icons.ui.modified or icons.git[shown]
      virt[#virt + 1] = { text, STATUS[shown].group }
      w = w + fn.strdisplaywidth(text)
    end
    if #virt > 0 then virt[#virt + 1] = { " ", "AtelierTreeBadge" }; w = w + 1 end
    return virt, w
  end

  local function visible_entries(entries, rel, inherit)
    local list = {}
    for _, entry in ipairs(entries) do
      if tree.hidden or entry.name:sub(1, 1) ~= "." then
        local erel = rel == "" and entry.name or (rel .. "/" .. entry.name)
        local cat = git.map[erel] or inherit
        if tree.show_ignored or cat ~= "ignored" then
          list[#list + 1] = { entry = entry, rel = erel, cat = cat, own = git.map[erel] ~= nil }
        end
      end
    end
    return list
  end

  local function walk(entry, depth, rel, real, cat, inherited, last)
    local cycle = entry.dir and ancestors[real]
    local expanded = entry.dir and tree.expanded[entry.path] and not cycle
    local is_active = entry.path == tree.active
    local is_root = depth == 0
    local l = open_line()
    put(l, is_active and icons.ui.bar or " ", is_active and "AtelierKey" or nil)
    local row = {
      name = entry.name, path = entry.path, dir = entry.dir, link = entry.link,
      cycle = cycle, rel = rel, depth = depth, cat = cat,
    }
    if is_root then
      put(l, (expanded and icons.ui.fold_open or icons.ui.fold_closed) .. " ", "AtelierTreeChevron")
      row.col = #l.text
      local name = entry.name ~= "" and fn.strtrans(entry.name) or "/"
      put(l, fit(name, width - fn.strdisplaywidth(l.text) - 1), "AtelierTreeRoot")
      local room = width - fn.strdisplaywidth(l.text) - 3
      if room >= 5 and entry.path ~= "/" then
        local parent = fn.fnamemodify(fs.dirname(entry.path), ":~")
        if fn.strdisplaywidth(fn.strtrans(parent)) > room then parent = fs.basename(parent) end
        put(l, "  " .. fit(fn.strtrans(parent), room), "AtelierTreeLocation")
      end
      commit(l, row, nil)
    else
      guides(l, depth)
      if width >= 12 then
        local arm = last and (nerd and "╰" or "`") or (nerd and "├" or "|")
        put(l, arm, "AtelierTreeRail")
      end
      if entry.dir then
        -- With icons, the open/closed folder icon already shows the state.
        if not nerd then put(l, (expanded and icons.ui.fold_open or icons.ui.fold_closed) .. " ", "AtelierTreeChevron") end
        if nerd and width >= 12 then put(l, "─ ", "AtelierTreeRail") end  -- line up with files
      elseif width >= 12 then
        put(l, nerd and "─ " or "- ", "AtelierTreeRail")
      end
      local glyph, group
      if entry.dir then
        glyph, group = icons.folder(expanded, entry.name)
      else
        glyph, group = icons.file(entry.name)
      end
      if glyph ~= "" and width >= 16 then put(l, glyph .. " ", group) end
      row.col = #l.text
      local virt, w = badges(entry.path, rel, entry.dir, cat, inherited)
      local suffix = (entry.dir and not nerd and "/" or "") .. (entry.link and (nerd and " ↗" or "@") or "")
      local room = width - fn.strdisplaywidth(l.text) - w - fn.strdisplaywidth(suffix) - 1
      local label = fit(fn.strtrans(entry.name), room) .. suffix
      -- Keep status color in the right-hand badges so filenames form a quiet column.
      local name_group
      if is_active then
        name_group = "AtelierTreeActive"
      elseif cat == "ignored" or cat == "conflict" then
        name_group = STATUS[cat].group
      elseif entry.dir then
        name_group = expanded and "AtelierTreeDirOpen" or "AtelierTreeDir"
      end
      if clip[entry.path] == "cut" then name_group = "AtelierTreeCut" end
      put(l, label, name_group)
      if is_active then
        l.marks[#l.marks + 1] = { row.col, #l.text, "AtelierTreeBold", 120 }
      elseif clip[entry.path] == "copy" then
        l.marks[#l.marks + 1] = { row.col, #l.text, "AtelierTreeCopy", 120 }
      end
      commit(l, row, virt)
    end
    if not expanded then return end

    local on_path = active and vim.startswith(active, entry.path .. "/")
    continuation[depth] = not last and (on_path and "AtelierTreePathRail" or "AtelierTreeRail")
    ancestors[real] = true
    local entries, err = children(tree, entry.path)
    local inherit = (cat == "ignored" or cat == "untracked") and cat or nil
    local list = visible_entries(entries, rel, inherit)
    for index, item in ipairs(list) do
      local child = item.entry
      local resolved = child.link and child.dir and uv.fs_realpath(child.path)
      walk(child, depth + 1, item.rel, resolved or fs.joinpath(real, child.name), item.cat,
        inherit ~= nil and not item.own, index == #list)
    end
    if #list == 0 then
      local hint = err and "Cannot read folder"
        or (#entries > 0 and "Hidden items · . dotfiles · I ignored" or "Empty folder")
      local h = open_line()
      put(h, " ")
      guides(h, depth + 1)
      put(h, "  ")
      put(h, fit(hint, width - fn.strdisplaywidth(h.text) - 1), "AtelierMuted")
      commit(h, nil, nil)
    end
    ancestors[real] = nil
    continuation[depth] = nil
  end

  local root_real = uv.fs_realpath(tree.root) or tree.root
  walk({ path = tree.root, name = fs.basename(tree.root), dir = true }, 0, "", root_real, git.map[""], false)

  local old = api.nvim_win_get_cursor(tree.win)[1]
  vim.bo[tree.buf].modifiable = true
  api.nvim_buf_set_lines(tree.buf, 0, -1, false, lines)
  api.nvim_buf_clear_namespace(tree.buf, ns, 0, -1)
  for lnum, marks in ipairs(line_marks) do
    for _, mark in ipairs(marks) do
      api.nvim_buf_set_extmark(tree.buf, ns, lnum - 1, mark[1], {
        end_col = mark[2], hl_group = mark[3], priority = mark[4] or 100,
      })
    end
    if rows[lnum] and rows[lnum].path == active then
      api.nvim_buf_set_extmark(tree.buf, ns, lnum - 1, 0, { line_hl_group = "AtelierTreeSelection", priority = 40 })
    end
    local virt = line_virt[lnum]
    if virt and #virt > 0 then
      api.nvim_buf_set_extmark(tree.buf, ns, lnum - 1, 0, { virt_text = virt, virt_text_pos = "right_align", hl_mode = "combine" })
    end
  end
  vim.bo[tree.buf].modifiable = false
  vim.bo[tree.buf].modified = false
  tree.rows = rows
  local lnum = selected or math.min(old, #lines)
  local row = rows[lnum]
  api.nvim_win_set_cursor(tree.win, { lnum, row and row.col or 0 })
  pointer(tree)
  winbar(tree)

  -- Changes panel: open/close it with the repo state, then fill it.
  if not (config.git and type(tree.git_prefix) == "string") then
    close_changes(tree)
    return
  end
  open_changes(tree)
  local cwin, cbuf = tree.changes_win, tree.changes_buf
  local cwidth = api.nvim_win_get_width(cwin)

  local changed = {}
  for rel, cat in pairs(git.map) do
    if cat ~= "ignored" and rel ~= "" then changed[#changed + 1] = rel end
  end
  table.sort(changed)

  local clines, cmarks, cvirt, crows = {}, {}, {}, {}
  if #changed == 0 then
    clines[1], cmarks[1] = "   No changes", { { 0, 13, "AtelierMuted" } }
  end
  for _, rel in ipairs(changed) do
    local cat = git.map[rel]
    local path = fs.joinpath(tree.root, rel)
    local stat = uv.fs_stat(path)
    local is_dir = stat and stat.type == "directory" or false
    local is_active = path == active
    local l = open_line()
    put(l, is_active and icons.ui.bar or " ", is_active and "AtelierKey" or nil)
    put(l, " ")
    local crow = { name = fs.basename(rel), path = path, dir = is_dir, rel = rel, depth = 1, cat = cat, change = true, col = #l.text }
    local virt, w = badges(path, rel, false, cat, false)
    local label = fn.strtrans(rel) .. (is_dir and "/" or "")
    local room = cwidth - fn.strdisplaywidth(l.text) - w - 1
    local name_group = is_active and "AtelierTreeActive" or (cat == "conflict" and STATUS[cat].group) or nil
    -- Too long? Cut from the start so the file name stays visible.
    local shown = fit_start(label, room)
    local base = fs.basename(rel)
    if not is_dir and #shown > #base and shown:sub(-#base) == base then
      -- Folder part dimmed, file name in normal color: "…/web/tasks/ main.yml"
      put(l, shown:sub(1, #shown - #base), "AtelierTreeLocation")
      put(l, base, name_group)
    else
      put(l, shown, name_group)
    end
    if is_active then l.marks[#l.marks + 1] = { crow.col, #l.text, "AtelierTreeBold", 120 } end
    local n = #clines + 1
    clines[n], cmarks[n], cvirt[n], crows[n] = l.text, l.marks, virt, crow
  end

  -- Keep the cursor on the same file across refreshes.
  local cold = api.nvim_win_get_cursor(cwin)[1]
  local cold_path = tree.change_rows and tree.change_rows[cold] and tree.change_rows[cold].path
  vim.bo[cbuf].modifiable = true
  api.nvim_buf_set_lines(cbuf, 0, -1, false, clines)
  api.nvim_buf_clear_namespace(cbuf, ns, 0, -1)
  for i = 1, #clines do
    for _, mark in ipairs(cmarks[i] or {}) do
      api.nvim_buf_set_extmark(cbuf, ns, i - 1, mark[1], { end_col = mark[2], hl_group = mark[3], priority = mark[4] or 100 })
    end
    if crows[i] and crows[i].path == active then
      api.nvim_buf_set_extmark(cbuf, ns, i - 1, 0, { line_hl_group = "AtelierTreeSelection", priority = 40 })
    end
    if cvirt[i] and #cvirt[i] > 0 then
      api.nvim_buf_set_extmark(cbuf, ns, i - 1, 0, { virt_text = cvirt[i], virt_text_pos = "right_align", hl_mode = "combine" })
    end
  end
  vim.bo[cbuf].modifiable = false
  vim.bo[cbuf].modified = false
  tree.change_rows = crows
  local cline = math.min(cold, #clines)
  for i, r in pairs(crows) do if r.path == cold_path then cline = i end end
  api.nvim_win_set_cursor(cwin, { cline, crows[cline] and crows[cline].col or 0 })

  -- Height: room for at least 6 files; grows with the list up to 40% of the
  -- sidebar; the tree always keeps at least 5 lines.
  local min_rows = 6
  local total = api.nvim_win_get_height(tree.win) + api.nvim_win_get_height(cwin)
  local height = math.max(min_rows, math.min(#clines, math.floor(total * 0.4)))
  api.nvim_win_set_height(cwin, math.max(1, math.min(height, total - 5)))
  local count = #changed > 0 and (tostring(#changed) .. " ") or ""
  vim.wo[cwin].winbar = "%#AtelierTreeHeader#" .. (cwidth >= 20 and "  CHANGES  " or " CHANGES ")
    .. "%#AtelierTreeBarMuted#%=%#AtelierTreeBarChange#" .. count
end

-- Windows -------------------------------------------------------------------------------------

local function editor_window(tree, win)
  if not win or not api.nvim_win_is_valid(win) or api.nvim_win_get_tabpage(win) ~= tree.tab
      or api.nvim_win_get_config(win).relative ~= "" or win == tree.win then return false end
  local bo = vim.bo[api.nvim_win_get_buf(win)]
  return bo.buftype == "" or bo.filetype == "atelier"
end

local function target_window(tree)
  if editor_window(tree, tree.target) then return tree.target end
  for _, win in ipairs(api.nvim_tabpage_list_wins(tree.tab)) do
    if editor_window(tree, win) then return win end
  end
end

function M.focus_editor()
  local tree = tabs[api.nvim_get_current_tabpage()]
  if not visible(tree) then return api.nvim_get_current_win() end
  local win = target_window(tree) or api.nvim_open_win(api.nvim_create_buf(true, false), true, { split = "right", win = tree.win })
  api.nvim_set_current_win(win)
  return win
end

function M.open_file(path)
  local stat = uv.fs_stat(path)
  if not stat or stat.type ~= "file" then
    vim.notify("Cannot open " .. fn.strtrans(path), vim.log.levels.WARN)
    return
  end
  M.focus_editor()
  -- :hide preserves a changed buffer, including when 'hidden' is disabled.
  api.nvim_cmd({ cmd = "edit", args = { path }, mods = { hide = true }, magic = { file = false, bar = false } }, {})
end

-- Keep writing space on small terminals and restore the chosen width when
-- there is room again. Mouse drags and :vertical resize use native splits.
local function sidebar_width(preferred)
  local columns = vim.o.columns
  local default = math.min(32, math.floor(columns * 0.24 + 0.5))
  local maximum = columns - math.min(32, math.floor(columns / 2)) - 1
  return math.max(1, math.min(preferred or default, maximum))
end

local function remember_width(tree)
  local width = api.nvim_win_get_width(tree.win)
  if tree.columns ~= vim.o.columns or width == tree.width then return false end
  tree.width, tree.preferred_width = width, width
  return true
end

local function resize(tree, delta)
  local preferred = delta and api.nvim_win_get_width(tree.win) + delta or tree.preferred_width
  api.nvim_win_set_width(tree.win, sidebar_width(preferred))
  tree.width, tree.columns = api.nvim_win_get_width(tree.win), vim.o.columns
  if delta then tree.preferred_width = tree.width end
  render(tree, remember(tree))
end

local function close(tree)
  remember(tree)
  remember_width(tree)
  local origin = api.nvim_get_current_win()
  local target = (origin ~= tree.win and not in_changes(tree, origin)) and origin or target_window(tree)
  close_changes(tree)
  if fn.winlayout()[1] == "leaf" then
    local buf = tree.active and fn.bufnr(tree.active)
    target = api.nvim_open_win(buf and buf > 0 and buf or api.nvim_create_buf(true, false), true,
      { split = "right", win = tree.win })
  end
  api.nvim_win_close(tree.win, false)
  if target and api.nvim_win_is_valid(target) then api.nvim_set_current_win(target) end
end

-- Revealing --------------------------------------------------------------------------------------

-- Expand every folder above `path` (inside the project) and select it.
local function reveal(tree, path, focus_row)
  local rel = path and path ~= "" and fs.relpath(tree.root, path)
  if rel and rel ~= "." then
    if ("/" .. rel):find("/%.") then tree.hidden = true end
    local first = true
    for dir in fs.parents(path) do
      tree.expanded[dir] = true
      if first then tree.children[dir] = nil; first = false end
      if dir == tree.root then break end
    end
    if focus_row ~= false then tree.selected = path end
  end
end

function M.reveal(path)
  local tree = tabs[api.nvim_get_current_tabpage()]
  if not visible(tree) then return end
  reveal(tree, path)
  render(tree, path)
end

-- File operations --------------------------------------------------------------------------------

local ops = {}
M.ops = ops

local function exists(path) return uv.fs_lstat(path) ~= nil end

local function under(path, dir)
  return path == dir or vim.startswith(path, dir .. "/")
end

-- Create a file, or a folder when `path` ends in "/". Missing parents are created.
function ops.create(path)
  local is_dir = path:sub(-1) == "/"
  path = fs.normalize(path)
  if exists(path) then return nil, "already exists" end
  if is_dir then
    if fn.mkdir(path, "p") ~= 1 then return nil, "cannot create folder" end
    return path
  end
  fn.mkdir(fs.dirname(path), "p")
  local fd, err = uv.fs_open(path, "wx", 420)
  if not fd then return nil, err end
  uv.fs_close(fd)
  return path
end

-- Point open buffers at their new location after a rename or move.
local function rename_buffers(old, new)
  for _, buf in ipairs(api.nvim_list_bufs()) do
    local name = api.nvim_buf_get_name(buf)
    if name ~= "" and under(name, old) then
      local renamed = new .. name:sub(#old + 1)
      pcall(api.nvim_buf_set_name, buf, renamed)
      -- The old name lingers as an unlisted alternate; drop it.
      local stale = fn.bufnr("^" .. fn.escape(name, "\\.*$^~[]") .. "$")
      if stale > 0 and stale ~= buf then pcall(api.nvim_buf_delete, stale, { force = true }) end
      if api.nvim_buf_is_loaded(buf) then
        if vim.bo[buf].modified then
          notify(fn.fnamemodify(renamed, ":t") .. " has unsaved changes. Save it with :w!", vim.log.levels.WARN)
        else
          api.nvim_buf_call(buf, function() vim.cmd("silent! edit!") end)
        end
      end
    end
  end
end

local function copy_path(src, dst)
  local stat = uv.fs_lstat(src)
  if not stat then return nil, "missing source" end
  if stat.type == "directory" then
    local ok, err = uv.fs_mkdir(dst, stat.mode % 512)
    if not ok then return nil, err end
    local handle = uv.fs_scandir(src)
    while handle do
      local name = uv.fs_scandir_next(handle)
      if not name then break end
      local copied, copy_err = copy_path(fs.joinpath(src, name), fs.joinpath(dst, name))
      if not copied then return nil, copy_err end
    end
    return true
  elseif stat.type == "link" then
    return uv.fs_symlink(uv.fs_readlink(src), dst)
  end
  return uv.fs_copyfile(src, dst)
end

function ops.copy(src, dst)
  src, dst = fs.normalize(src), fs.normalize(dst)
  if exists(dst) then return nil, "target exists" end
  if under(dst, src) then return nil, "cannot copy a folder into itself" end
  fn.mkdir(fs.dirname(dst), "p")
  local ok, err = copy_path(src, dst)
  if not ok then return nil, err end
  return dst
end

-- Rename or move, updating any open buffers.
function ops.move(src, dst)
  src, dst = fs.normalize(src), fs.normalize(dst)
  if src == dst then return dst end
  if exists(dst) then return nil, "target exists" end
  if under(dst, src) then return nil, "cannot move a folder into itself" end
  fn.mkdir(fs.dirname(dst), "p")
  local ok, err = uv.fs_rename(src, dst)
  if not ok then
    if tostring(err):find("EXDEV") then
      local copied, copy_err = ops.copy(src, dst)
      if not copied then return nil, copy_err end
      vim.fs.rm(src, { recursive = true, force = true })
    else
      return nil, err
    end
  end
  rename_buffers(src, dst)
  return dst
end

function ops.trash_available() return fn.executable("trash") == 1 end

-- Delete through the system trash when possible. `done(ok, err)` runs on the main loop.
function ops.delete(path, done)
  path = fs.normalize(path)
  local function finish(ok, err)
    if ok then
      for _, buf in ipairs(api.nvim_list_bufs()) do
        local name = api.nvim_buf_get_name(buf)
        if name ~= "" and under(name, path) and not vim.bo[buf].modified then
          pcall(api.nvim_buf_delete, buf, { force = true })
        end
      end
    end
    if done then done(ok, err) end
  end
  if ops.trash_available() then
    vim.system({ "trash", path }, { text = true }, vim.schedule_wrap(function(result)
      finish(result.code == 0, result.code ~= 0 and vim.trim(result.stderr or "") or nil)
    end))
  else
    local ok, err = pcall(fs.rm, path, { recursive = true, force = true })
    finish(ok, not ok and tostring(err) or nil)
  end
end

local function unique_copy(dir, name)
  local base, ext = name:match("^(.+)(%.[^.]+)$")
  if not base then base, ext = name, "" end
  local candidate = fs.joinpath(dir, base .. " copy" .. ext)
  local n = 2
  while exists(candidate) do
    candidate = fs.joinpath(dir, base .. " copy " .. n .. ext)
    n = n + 1
  end
  return candidate
end

-- Paste the clipboard into `dir`. Returns the new paths.
function ops.paste(dir)
  if not clipboard then return {}, "Nothing to paste" end
  local created, errors = {}, {}
  for _, src in ipairs(clipboard.paths) do
    local name = fs.basename(src)
    local dst = fs.joinpath(dir, name)
    if clipboard.op == "cut" then
      if fs.dirname(src) == dir then
        created[#created + 1] = src
      else
        local result, err = ops.move(src, dst)
        if result then created[#created + 1] = result else errors[#errors + 1] = name .. ": " .. tostring(err) end
      end
    else
      if exists(dst) then dst = unique_copy(dir, name) end
      local result, err = ops.copy(src, dst)
      if result then created[#created + 1] = result else errors[#errors + 1] = name .. ": " .. tostring(err) end
    end
  end
  if clipboard.op == "cut" then clipboard = nil end
  return created, #errors > 0 and table.concat(errors, "; ") or nil
end

-- After changing the disk: drop caches, redraw, and ask Git again.
local function after_change(tree, focus)
  if not visible(tree) then return end
  tree.children = {}
  render(tree, focus or remember(tree))
  git_refresh(tree)
end

local function node_dir(node)
  return node.dir and node.path or fs.dirname(node.path)
end

-- Key help -----------------------------------------------------------------------------------------

local help = {
  { "Move around", {
    { "<CR>", "Open file / fold folder" }, { "l  h", "Expand / go to parent" },
    { "p", "Preview file (stay here)" }, { "-", "Browse parent folder" },
    { "=", "Return to project root" }, { "C", "Open folder as project" }, { "<C-p>", "Find files in this folder" },
    { "]g  [g", "Next / previous change" }, { "W", "Collapse all" },
    { "<Tab>", "Tree <-> Changes panel" },
  } },
  { "Files", {
    { "a", "Add file (end with / for folder)" }, { "R", "Rename or move" },
    { "d", "Delete (trash)" }, { "x  c  P", "Cut / copy / paste" },
    { "y  Y", "Copy relative / absolute path" },
  } },
  { "Open", {
    { "s", "Vertical split" }, { "v", "Horizontal split" }, { "o", "Open with system app" },
  } },
  { "View", {
    { ".", "Toggle dotfiles" }, { "I", "Toggle gitignored" }, { "F", "Follow current file" },
    { "r", "Refresh" }, { "<  >", "Narrow / widen" }, { "q", "Close sidebar" },
  } },
}

local function show_help()
  local lines, marks = {}, {}
  local key_width = 8
  for _, section in ipairs(help) do
    if #lines > 0 then lines[#lines + 1] = "" end
    lines[#lines + 1] = " " .. section[1]
    marks[#marks + 1] = { #lines - 1, 1, #lines[#lines], "AtelierTitle" }
    for _, item in ipairs(section[2]) do
      local key = item[1]
      lines[#lines + 1] = string.format("   %-" .. key_width .. "s %s ", key, item[2])
      marks[#marks + 1] = { #lines - 1, 3, 3 + #key, "AtelierKey" }
    end
  end
  lines[#lines + 1] = ""
  local width = 0
  for _, line in ipairs(lines) do width = math.max(width, fn.strdisplaywidth(line)) end
  width = math.min(width + 2, vim.o.columns - 4)
  local height = math.min(#lines, vim.o.lines - 4)
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local hns = api.nvim_create_namespace("AtelierTreeHelp")
  for _, mark in ipairs(marks) do
    api.nvim_buf_set_extmark(buf, hns, mark[1], mark[2], { end_col = mark[3], hl_group = mark[4] })
  end
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = "wipe"
  local win = api.nvim_open_win(buf, true, {
    relative = "editor", width = width, height = height, style = "minimal", border = frame.border,
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
    title = frame.title("Tree keys"), title_pos = "left", footer = frame.footer("q close"), footer_pos = "right",
  })
  vim.wo[win].winhighlight = "Normal:NormalFloat,CursorLine:NormalFloat"
  vim.wo[win].winblend = 0
  local function dismiss()
    if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
  end
  for _, key in ipairs({ "q", "<Esc>", "?", "<CR>", "<C-c>" }) do
    vim.keymap.set("n", key, dismiss, { buffer = buf, nowait = true, silent = true })
  end
  api.nvim_create_autocmd("WinLeave", { buffer = buf, once = true, callback = function() vim.schedule(dismiss) end })
end

-- Bindings --------------------------------------------------------------------------------------------

local function change_marker(tree, step)
  local current = api.nvim_win_get_cursor(tree.win)[1]
  local count = #tree.rows
  for offset = 1, count do
    local lnum = ((current - 1 + step * offset) % count) + 1
    local row = tree.rows[lnum]
    if row and row.cat and row.cat ~= "ignored" and not (row.dir and tree.git.dirs[row.rel] and not tree.git.map[row.rel]) then
      api.nvim_win_set_cursor(tree.win, { lnum, row.col })
      return
    end
  end
  notify("No Git changes in view")
end

-- `buf` is the tree buffer or the Changes panel buffer; keys act on the row
-- under the cursor in whichever of the two has focus.
bindings = function(tree, buf)
  buf = buf or tree.buf
  local function map(keys, action, desc)
    for _, key in ipairs(keys) do
      vim.keymap.set("n", key, action, { buffer = buf, nowait = true, silent = true, desc = desc })
    end
  end
  local function enter(right)
    local node = current_row(tree)
    if not node then return end
    if not node.dir then M.open_file(node.path); return end
    if node.cycle then vim.notify("This link returns to a parent folder"); return end
    if right and tree.expanded[node.path] then
      local line = api.nvim_win_get_cursor(tree.win)[1] + 1
      if tree.rows[line] and fs.dirname(tree.rows[line].path) == node.path then
        api.nvim_win_set_cursor(tree.win, { line, tree.rows[line].col })
      end
    else
      tree.expanded[node.path] = not tree.expanded[node.path]
      render(tree, node.path)
    end
  end
  map({ "<CR>", "<2-LeftMouse>" }, function() enter(false) end, "Open file or fold folder")
  map({ "p" }, function()
    local node = current_row(tree)
    if not node or node.dir then return end
    local origin = api.nvim_get_current_win() -- the tree or the Changes panel
    local view = fn.winsaveview()
    local ok, err = pcall(M.open_file, node.path)
    if api.nvim_win_is_valid(origin) then
      api.nvim_set_current_win(origin)
      fn.winrestview(view)
    end
    if not ok then vim.notify(tostring(err), vim.log.levels.WARN) end
  end, "Open file, stay in tree")
  map({ "l", "<Right>" }, function() enter(true) end, "Expand folder or enter child")
  map({ "h", "<Left>" }, function()
    local node = current_row(tree)
    if not node then return end
    if node.dir and tree.expanded[node.path] and node.path ~= tree.root then
      tree.expanded[node.path] = false
      render(tree, node.path)
    else
      render(tree, node.path == tree.root and node.path or fs.dirname(node.path))
    end
  end, "Fold folder or go to parent")
  local function toggle_hidden()
    tree.hidden = not tree.hidden
    render(tree, remember(tree))
  end
  map({ "." }, toggle_hidden, "Toggle dotfiles")
  map({ "I" }, function()
    tree.show_ignored = not tree.show_ignored
    render(tree, remember(tree))
    notify(tree.show_ignored and "Showing gitignored files" or "Hiding gitignored files")
  end, "Toggle gitignored files")
  map({ "F" }, function()
    config.follow = not config.follow
    notify(config.follow and "Following the current file" or "Not following the current file")
  end, "Toggle following the current file")
  map({ "r" }, function()
    tree.children = {}
    tree.git_prefix = nil
    render(tree, remember(tree))
    git_refresh(tree)
  end, "Refresh project tree")
  map({ "W" }, function()
    tree.expanded = { [tree.root] = true }
    render(tree, tree.root)
  end, "Collapse all folders")
  map({ "-" }, function()
    local previous = tree.root
    local parent = fs.dirname(previous)
    if parent ~= previous then
      M.open(parent)
      render(tree, previous)
    end
  end, "Browse parent folder")
  map({ "=" }, function()
    M.open(require("atelier.project").root(), true)
  end, "Return to project root and reveal file")
  map({ "C" }, function()
    local node = current_row(tree)
    if not node or not node.dir or node.cycle then return end
    local project = require("atelier.project")
    if project.open(node.path) == tree.tab then M.open(project.root(), true) end
  end, "Open selected folder as project")
  map({ "<C-p>" }, function()
    local node = current_row(tree)
    local dir = node and node_dir(node) or tree.root
    require("atelier.find").files(dir, M.open_file)
  end, "Find files in this folder")
  map({ "?" }, show_help, "Show tree controls")
  map({ "<Tab>" }, function()
    if in_changes(tree) then
      api.nvim_set_current_win(tree.win)
    elseif tree.changes_win and api.nvim_win_is_valid(tree.changes_win) then
      api.nvim_set_current_win(tree.changes_win)
    end
  end, "Switch between the tree and the Changes panel")
  map({ "<lt>" }, function() resize(tree, -4) end, "Narrow sidebar")
  map({ ">" }, function() resize(tree, 4) end, "Widen sidebar")
  map({ "q" }, function() close(tree) end, "Close sidebar")
  map({ "]g" }, function() change_marker(tree, 1) end, "Next Git change")
  map({ "[g" }, function() change_marker(tree, -1) end, "Previous Git change")

  -- Copying paths and opening elsewhere.
  local function copy_path_text(absolute)
    local node = current_row(tree)
    if not node then return end
    local text = absolute and node.path or (node.rel ~= "" and node.rel or ".")
    fn.setreg('"', text)
    pcall(fn.setreg, "+", text)
    notify("Copied " .. text)
  end
  map({ "y" }, function() copy_path_text(false) end, "Copy relative path")
  map({ "Y" }, function() copy_path_text(true) end, "Copy absolute path")
  map({ "o" }, function()
    local node = current_row(tree)
    if not node then return end
    local ok, _, err = pcall(vim.ui.open, node.path)
    if not ok or err then notify("Cannot open " .. node.name .. " with the system app", vim.log.levels.WARN) end
  end, "Open with the system app")
  local function split(command)
    return function()
      local node = current_row(tree)
      if not node or node.dir then return end
      M.focus_editor()
      vim.cmd(command .. " " .. fn.fnameescape(node.path))
    end
  end
  map({ "s" }, split("vsplit"), "Open in vertical split")
  map({ "v" }, split("split"), "Open in horizontal split")

  -- File operations.
  map({ "a" }, function()
    local node = current_row(tree)
    local dir = node and node_dir(node) or tree.root
    local shown = fs.relpath(tree.root, dir)
    shown = (shown and shown ~= ".") and (shown .. "/") or ""
    vim.ui.input({ prompt = "New in " .. (shown ~= "" and shown or "./") .. " (end with / for a folder): " }, function(name)
      if not name or vim.trim(name) == "" then return end
      name = vim.trim(name)
      if name:sub(1, 1) == "/" then notify("Use a path relative to the selected folder", vim.log.levels.WARN); return end
      local path, err = ops.create(fs.joinpath(dir, name))
      if not path then notify("Could not create " .. name .. ": " .. tostring(err), vim.log.levels.ERROR); return end
      if visible(tree) then
        tree.expanded[dir] = true
        reveal(tree, path)
        after_change(tree, path)
      end
    end)
  end, "Add file or folder")
  map({ "R" }, function()
    local node = current_row(tree)
    if not node or node.path == tree.root then return end
    vim.ui.input({ prompt = "Rename or move to: ", default = node.rel }, function(name)
      if not name or vim.trim(name) == "" or name == node.rel then return end
      local target = vim.trim(name)
      target = (target:sub(1, 1) == "/" or target:sub(1, 1) == "~") and fn.expand(target) or fs.joinpath(tree.root, target)
      local path, err = ops.move(node.path, target)
      if not path then notify("Could not rename: " .. tostring(err), vim.log.levels.ERROR); return end
      if visible(tree) then
        if tree.expanded[node.path] then tree.expanded[node.path], tree.expanded[path] = nil, true end
        reveal(tree, path)
        after_change(tree, path)
      end
    end)
  end, "Rename or move")
  map({ "d" }, function()
    local node = current_row(tree)
    if not node or node.path == tree.root then return end
    local trash = ops.trash_available()
    local function perform()
      ops.delete(node.path, function(ok, err)
        if not ok then notify("Could not delete: " .. tostring(err), vim.log.levels.ERROR); return end
        notify((trash and "Moved to trash: " or "Deleted: ") .. node.name)
        after_change(tree, fs.dirname(node.path))
      end)
    end
    local verb = trash and "Move to the trash" or "PERMANENTLY delete"
    if node.dir then
      -- Folders take their contents with them, so ask for the name.
      vim.ui.input({ prompt = verb .. " folder and everything inside? Type '" .. node.name .. "' to confirm: " }, function(answer)
        if answer == node.name then perform() else notify("Delete cancelled") end
      end)
    else
      local choice = fn.confirm(verb .. " " .. node.name .. "?", "&Yes\n&No", 2)
      if choice == 1 then perform() else notify("Delete cancelled") end
    end
  end, "Delete file or folder")
  local function stash(op)
    return function()
      local node = current_row(tree)
      if not node or node.path == tree.root then return end
      clipboard = { op = op, paths = { node.path } }
      each_visible(function(t) render(t, remember(t)) end)
      notify((op == "cut" and "Cut " or "Copied ") .. node.name .. ". Press P in a folder to paste")
    end
  end
  map({ "x" }, stash("cut"), "Cut file or folder")
  map({ "c" }, stash("copy"), "Copy file or folder")
  map({ "P" }, function()
    local node = current_row(tree)
    local dir = node and node_dir(node) or tree.root
    local created, err = ops.paste(dir)
    if err then notify(err, vim.log.levels.WARN) end
    if #created > 0 then
      tree.expanded[dir] = true
      reveal(tree, created[1])
      after_change(tree, created[1])
      each_visible(function(t) if t ~= tree then after_change(t) end end)
    elseif not err then
      each_visible(function(t) render(t, remember(t)) end)
    end
  end, "Paste cut or copied file")

  -- Keep the cursor on the file name so motions never land in the indentation.
  if buf ~= tree.buf then
    api.nvim_create_autocmd("CursorMoved", { buffer = buf, callback = function()
      if not in_changes(tree) or not tree.change_rows then return end
      local pos = api.nvim_win_get_cursor(tree.changes_win)
      local row = tree.change_rows[pos[1]]
      if row and row.col and pos[2] ~= row.col and vim.fn.mode() == "n" then
        api.nvim_win_set_cursor(tree.changes_win, { pos[1], row.col })
      end
    end })
    return
  end
  api.nvim_create_autocmd({ "CursorMoved", "WinEnter", "WinLeave", "BufEnter" }, {
    buffer = tree.buf, callback = function(event) pointer(tree, event.event == "WinLeave") end,
  })
  api.nvim_create_autocmd("CursorMoved", { buffer = tree.buf, callback = function()
    if not visible(tree) or api.nvim_get_current_win() ~= tree.win or not tree.rows then return end
    local pos = api.nvim_win_get_cursor(tree.win)
    local row = tree.rows[pos[1]]
    if row and row.col and pos[2] ~= row.col and vim.fn.mode() == "n" then
      api.nvim_win_set_cursor(tree.win, { pos[1], row.col })
    end
  end })
end

-- Opening ----------------------------------------------------------------------------------------------

function M.open(root, reveal_active)
  local tab, origin = api.nvim_get_current_tabpage(), api.nvim_get_current_win()
  local tree = tabs[tab]
  if visible(tree) and origin == tree.win and not root then close(tree); return end
  if visible(tree) then remember(tree) end
  local source = tree and origin == tree.win and target_window(tree) or origin
  local buf = api.nvim_win_get_buf(source)
  local filename = vim.bo[buf].buftype == "" and api.nvim_buf_get_name(buf) or ""
  local explicit = root ~= nil
  root = fs.normalize(root or (tree and filename ~= "" and fs.relpath(tree.root, filename) and tree.root)
    or require("atelier.find").project_dir())
  -- A definition may take us into a dependency outside the tab's project.
  if not explicit and filename ~= "" and not fs.relpath(root, filename) then
    root = fs.root(filename, ".git") or fs.dirname(filename)
  end
  if fn.isdirectory(root) ~= 1 then vim.notify("Folder unavailable: " .. root, vim.log.levels.WARN); return end
  if not tree then tree = { tab = tab }; tabs[tab] = tree end
  if tree.root ~= root then
    tree.root, tree.expanded, tree.children, tree.selected, tree.hidden = root, { [root] = true }, {}, root, false
    tree.show_ignored = config.show_ignored
    tree.git, tree.git_prefix, tree.git_req = empty_git(), nil, 0
    tree.diag, tree.diag_totals, tree.diag_sig = {}, { 0, 0, 0, 0 }, nil
  end
  if editor_window(tree, origin) then tree.target = origin end
  if not visible(tree) then
    tree.buf = api.nvim_create_buf(false, true)
    vim.bo[tree.buf].bufhidden = "wipe"
    vim.bo[tree.buf].swapfile = false
    vim.bo[tree.buf].filetype = "atelier-tree"
    local width = sidebar_width(tree.preferred_width)
    tree.win = api.nvim_open_win(tree.buf, true, { split = "left", win = -1, width = width })
    local display = vim.wo[tree.win][0]
    display.number, display.relativenumber, display.wrap, display.list = false, false, false, false
    display.signcolumn, display.foldcolumn, display.cursorline = "no", "0", false
    display.cursorlineopt, display.spell, display.colorcolumn = "line", false, ""
    display.statuscolumn = ""
    vim.wo[tree.win].winfixwidth, vim.wo[tree.win].winfixbuf = true, true
    -- The initial split obeys 'winwidth'. Explicit resizing can go narrower.
    api.nvim_win_set_width(tree.win, width)
    tree.width, tree.columns = api.nvim_win_get_width(tree.win), vim.o.columns
    vim.wo[tree.win].winhighlight = "Normal:AtelierTreePanel,NormalNC:AtelierTreePanel,CursorLine:AtelierTreeSelection,"
      .. "WinBar:AtelierTreeHeader,WinBarNC:AtelierTreeHeader"
    bindings(tree)
    -- However the tree window goes away, take the Changes panel with it.
    api.nvim_create_autocmd("WinClosed", { pattern = tostring(tree.win), once = true, callback = function()
      vim.schedule(function() close_changes(tree) end)
    end })
  else
    api.nvim_set_current_win(tree.win)
  end
  vim.b[tree.buf].atelier_root = root
  tree.active = filename ~= "" and filename or nil
  local rel = tree.active and fs.relpath(root, filename)
  if (not explicit or reveal_active) and rel and rel ~= "." then
    tree.selected = filename
    reveal(tree, filename)
  end
  tree.diag_sig = nil
  tree.diag, tree.diag_totals, tree.diag_sig = collect_diagnostics(tree)
  render(tree, tree.selected)
  git_refresh(tree)
end

function M.toggle()
  local tree = tabs[api.nvim_get_current_tabpage()]
  if visible(tree) then close(tree) else M.open() end
end

-- Open the tree, or move to it when it's already open (never closes it).
function M.focus()
  local tree = tabs[api.nvim_get_current_tabpage()]
  local win = api.nvim_get_current_win()
  if visible(tree) and (win == tree.win or win == tree.changes_win) then
    api.nvim_set_current_win(tree.win)
  else
    M.open()  -- opens it, or jumps to it and shows the current file
  end
end

-- Jump into the Changes panel, opening the tree first if needed.
function M.focus_changes()
  local tree = tabs[api.nvim_get_current_tabpage()]
  if not visible(tree) then
    M.open()
    tree = tabs[api.nvim_get_current_tabpage()]
  end
  -- git status runs in the background; give it a moment on first open.
  vim.wait(1000, function() return tree.git_prefix == false or tree.changes_win ~= nil end, 20)
  if tree.changes_win and api.nvim_win_is_valid(tree.changes_win) then
    api.nvim_set_current_win(tree.changes_win)
  else
    notify("Not a git repository: no Changes panel")
  end
end

-- Redraw every visible tree, optionally rescanning folders and asking Git again.
function M.refresh(hard)
  each_visible(function(tree)
    if hard then tree.children = {} end
    render(tree, remember(tree))
    git_refresh(tree)
  end)
end

function M.toggle_follow()
  config.follow = not config.follow
  notify(config.follow and "Following the current file" or "Not following the current file")
end

-- Setup ------------------------------------------------------------------------------------------------------

local function define_highlights(c)
  local blend = palette.blend
  return {
    AtelierTreeHeader = { fg = c.sidebar, bg = c.mint, bold = true },
    AtelierTreeRoot = { fg = c.gold, bold = true },
    AtelierTreeDir = { fg = c.accent },
    AtelierTreeDirOpen = { fg = c.accent, bold = true },
    AtelierTreeSelection = { bg = blend(c.accent, c.sidebar, 0.14) },
    AtelierTreeLocation = { fg = c.number },
    AtelierTreeRail = { fg = c.guide },
    AtelierTreePathRail = { fg = blend(c.mint, c.sidebar, 0.45) },
    AtelierTreeFocus = { bg = blend(c.mint, c.sidebar, 0.15) },
    AtelierTreeChevron = { fg = c.number },
    AtelierTreeActive = { fg = c.accent, bold = true },
    AtelierTreeBold = { bold = true },
    AtelierTreeBadge = {},
    AtelierTreeCut = { fg = blend(c.quiet, c.sidebar, 0.7), italic = true },
    AtelierTreeCopy = { italic = true },
    AtelierTreeGitModified = { fg = c.blue },
    AtelierTreeGitAdded = { fg = c.leaf },
    AtelierTreeGitStaged = { fg = c.leaf },
    AtelierTreeGitUntracked = { fg = c.leaf, italic = true },
    AtelierTreeGitRemoved = { fg = c.rose },
    AtelierTreeGitRenamed = { fg = c.violet },
    AtelierTreeGitConflict = { fg = c.rose, bold = true },
    AtelierTreeGitIgnored = { fg = blend(c.quiet, c.sidebar, c.variant == "light" and 0.82 or 0.65) },
    AtelierTreeBarBranch = { fg = c.violet, bg = c.sidebar },
    AtelierTreeBarChange = { fg = c.blue, bg = c.sidebar },
    AtelierTreeBarError = { fg = c.rose, bg = c.sidebar },
    AtelierTreeBarWarn = { fg = c.gold, bg = c.sidebar },
    AtelierTreeBarMuted = { fg = c.quiet, bg = c.sidebar },
  }
end

local function refresh_after_change()
  debounce("tree-git", 120, git_refresh_all)
end

function M.setup(opts)
  config = vim.tbl_extend("force", config, opts or {})
  palette.extend(define_highlights, "tree")
  local group = api.nvim_create_augroup("AtelierTree", { clear = true })
  api.nvim_create_user_command("AtelierTreeToggle", M.toggle, { desc = "Show or hide the project tree" })

  local ok, actions = pcall(require, "atelier.actions")
  if ok then
    actions.add({ group = "Tree", label = "Toggle following the current file", run = M.toggle_follow })
    actions.add({ group = "Tree", label = "Refresh project tree and Git status", run = function() M.refresh(true) end })
    actions.add({ group = "Tree", label = "Collapse all folders", run = function()
      each_visible(function(tree)
        tree.expanded = { [tree.root] = true }
        render(tree, tree.root)
      end)
    end })
  end

  local function follow(tree, win)
    local filename = api.nvim_buf_get_name(api.nvim_win_get_buf(win))
    if vim.bo[api.nvim_win_get_buf(win)].buftype ~= "" then filename = "" end
    if tree.active == filename or (tree.active == nil and filename == "") then return end
    tree.active = filename
    if config.follow and filename ~= "" and fs.relpath(tree.root, filename) then
      reveal(tree, filename)
      render(tree, filename)
    else
      render(tree, remember(tree))
    end
  end
  api.nvim_create_autocmd({ "BufEnter", "WinEnter" }, { group = group, callback = function()
    local tree = tabs[api.nvim_get_current_tabpage()]
    local win = api.nvim_get_current_win()
    if visible(tree) and editor_window(tree, win) then
      tree.target = win
      debounce("tree-follow", 30, function()
        local current = tabs[api.nvim_get_current_tabpage()]
        local now = api.nvim_get_current_win()
        if visible(current) and editor_window(current, now) then follow(current, now) end
      end)
    end
  end })
  api.nvim_create_autocmd({ "BufWritePost", "FocusGained", "ShellCmdPost", "TermClose" }, { group = group, callback = function(event)
    debounce("tree-fs", 100, function()
      each_visible(function(tree)
        if event.event == "BufWritePost" then
          local file = fs.normalize(event.file ~= "" and fn.fnamemodify(event.file, ":p") or "")
          tree.children[fs.dirname(file)] = nil
        else
          tree.children = {}
        end
        render(tree, remember(tree))
        git_refresh(tree)
      end)
    end)
  end })
  api.nvim_create_autocmd("User", { group = group, pattern = "AtelierGitChanged", callback = refresh_after_change })
  api.nvim_create_autocmd("User", { group = group, pattern = "AtelierIcons", callback = function() M.refresh() end })
  api.nvim_create_autocmd("DiagnosticChanged", { group = group, callback = function()
    debounce("tree-diag", 150, function() each_visible(diagnostics_refresh) end)
  end })
  api.nvim_create_autocmd("VimResized", { group = group, callback = function()
    for _, tree in pairs(tabs) do
      if visible(tree) and tree.columns ~= vim.o.columns then resize(tree) end
    end
  end })
  api.nvim_create_autocmd("WinResized", { group = group, callback = function()
    for _, tree in pairs(tabs) do
      if visible(tree) and remember_width(tree) then render(tree, remember(tree)) end
    end
  end })
  api.nvim_create_autocmd("TabClosed", { group = group, callback = function()
    for tab in pairs(tabs) do
      if not api.nvim_tabpage_is_valid(tab) then tabs[tab] = nil end
    end
  end })
  api.nvim_create_autocmd("VimEnter", { group = group, once = true, callback = function()
    if #api.nvim_list_uis() == 0 then return end
    -- Keep netrw's URL handlers and explicit commands. Use Atelier for local directories.
    if fn.exists("#FileExplorer") == 1 then
      api.nvim_clear_autocmds({ group = "FileExplorer", event = { "BufEnter", "VimEnter" } })
    end
    local function visit()
      local dir = api.nvim_buf_get_name(0)
      if vim.bo.buftype ~= "" or dir == "" or fn.isdirectory(dir) ~= 1 then return end
      local buf, win, alternate = api.nvim_get_current_buf(), api.nvim_get_current_win(), fn.bufnr("#")
      vim.schedule(function()
        if not api.nvim_win_is_valid(win) or api.nvim_get_current_win() ~= win
            or api.nvim_win_get_buf(win) ~= buf then return end
        vim.bo[buf].buflisted = false
        if alternate > 0 and api.nvim_buf_is_valid(alternate) and fn.isdirectory(api.nvim_buf_get_name(alternate)) == 0 then
          api.nvim_win_set_buf(win, alternate)
        else
          vim.cmd.enew()
        end
        M.open(dir)
      end)
    end
    api.nvim_create_autocmd("BufEnter", { group = group, callback = visit })
    visit()
  end })
end

-- For tests and other modules.
function M._state()
  return tabs[api.nvim_get_current_tabpage()]
end

return M
