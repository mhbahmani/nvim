-- Minimal stand-in for atelier.palette.
-- Builds the color table tree.lua expects from the active colorscheme's own
-- highlight groups, so the tree follows whatever theme is loaded, and
-- re-applies the tree's highlights whenever the colorscheme changes.
local M = {}
local api = vim.api
local definers = {}

local function hex(n) return n and string.format("#%06x", n) or nil end
local function fg(group) return hex(api.nvim_get_hl(0, { name = group, link = false }).fg) end
local function bg(group) return hex(api.nvim_get_hl(0, { name = group, link = false }).bg) end

-- Mix two "#rrggbb" colors: alpha = 1 gives `a`, alpha = 0 gives `b`.
function M.blend(a, b, alpha)
  if not a or not b then return a or b end
  local function ch(c, i) return tonumber(c:sub(i, i + 1), 16) end
  local out = "#"
  for _, i in ipairs({ 2, 4, 6 }) do
    out = out .. string.format("%02x", math.floor(ch(a, i) * alpha + ch(b, i) * (1 - alpha) + 0.5))
  end
  return out
end

function M.colors()
  local light = vim.o.background == "light"
  return {
    variant = light and "light" or "dark",
    text    = fg("Normal") or (light and "#3760bf" or "#c0caf5"),
    paper   = fg("Normal") or (light and "#3760bf" or "#c0caf5"),
    -- Normal has no background when the theme is transparent; floats usually do.
    sidebar = bg("NormalFloat") or bg("Normal") or (light and "#e1e2e7" or "#16161e"),
    mint    = fg("@property") or fg("Identifier") or "#73daca",
    gold    = fg("DiagnosticWarn") or "#e0af68",
    accent  = fg("Function") or "#7aa2f7",
    number  = fg("NonText") or "#545c7e",
    guide   = fg("Whitespace") or fg("LineNr") or "#3b4261",  -- subtle tree rails
    quiet   = fg("Comment") or "#565f89",
    blue    = fg("Function") or "#7aa2f7",
    leaf    = fg("DiagnosticOk") or fg("String") or "#9ece6a",
    rose    = fg("DiagnosticError") or "#f7768e",
    violet  = fg("Statement") or "#bb9af7",
  }
end

-- Shared groups that the full atelier setup would define elsewhere.
local function base(c)
  return {
    AtelierTreePanel = { link = "Normal" },  -- keeps the sidebar transparent
    AtelierPaneFocus = { fg = c.accent, bold = true },
    AtelierKey       = { fg = c.accent, bold = true },
    AtelierMuted     = { fg = c.quiet, italic = true },
    AtelierTitle     = { fg = c.gold, bold = true },
  }
end

local function apply()
  local c = M.colors()
  for _, define in pairs(definers) do
    for group, spec in pairs(define(c)) do api.nvim_set_hl(0, group, spec) end
  end
end

-- `define(colors) -> { Group = spec, ... }`, re-run on every :colorscheme.
function M.extend(define, name)
  definers[name] = define
  definers.base = definers.base or base
  apply()
end

api.nvim_create_autocmd("ColorScheme", {
  group = api.nvim_create_augroup("AtelierPalette", { clear = true }),
  callback = apply,
})

return M
