-- Icons for atelier/tree.lua: file-type icons, folder icons and the tree's
-- curved lines (│ ├ ╰). The icons need a Nerd Font, or Nerd Fonts' symbols-only
-- font next to your normal one (install.sh installs it). Without one, set
-- vim.g.nerd_font = false in init.lua: the tree goes back to plain characters.
local M = {}

function M.on() return vim.g.nerd_font ~= false end

M.ui = {
  bar = "▌",          -- marks the file you're editing
  fold_open = "▾",
  fold_closed = "▸",
  modified = "•",     -- folder contains changes
}

-- Indexed by severity (1 = error ... 4 = hint) and by name.
M.diagnostics = { "E", "W", "I", "H", ERROR = "E", WARN = "W", INFO = "I", HINT = "H" }

M.git = {
  modified = "M", added = "A", staged = "S", untracked = "?",
  removed = "D", renamed = "R", conflict = "U", ignored = "◌",
}

-- Icon colors, from Tokyo Night's palette.
local COLORS = {
  blue = "#7aa2f7", cyan = "#7dcfff", teal = "#73daca", green = "#9ece6a",
  yellow = "#e0af68", orange = "#ff9e64", red = "#f7768e", magenta = "#bb9af7",
  grey = "#737aa2",
}

-- kind = { Nerd Font icon, color }
local KINDS = {
  lua = { "\u{e620}", "blue" },      markdown = { "\u{e609}", "yellow" },
  yaml = { "\u{e6a8}", "red" },      json = { "\u{e60b}", "yellow" },
  config = { "\u{e615}", "grey" },   shell = { "\u{e691}", "green" },
  python = { "\u{e606}", "yellow" }, go = { "\u{e627}", "cyan" },
  rust = { "\u{e68b}", "orange" },   javascript = { "\u{e60c}", "yellow" },
  typescript = { "\u{e628}", "blue" }, html = { "\u{e60e}", "orange" },
  css = { "\u{e614}", "blue" },      docker = { "\u{e650}", "blue" },
  make = { "\u{e673}", "orange" },   git = { "\u{e65d}", "orange" },
  image = { "\u{e60d}", "magenta" }, svg = { "\u{e698}", "yellow" },
  pdf = { "\u{e67d}", "red" },       terraform = { "\u{e69a}", "magenta" },
  c = { "\u{e649}", "blue" },        cpp = { "\u{e646}", "blue" },
  java = { "\u{e66d}", "red" },      ruby = { "\u{e605}", "red" },
  php = { "\u{e608}", "magenta" },   database = { "\u{e64d}", "grey" },
  csv = { "\u{e64a}", "green" },     xml = { "\u{e619}", "orange" },
  vim = { "\u{e62b}", "green" },     text = { "\u{e64e}", "grey" },
  lock = { "\u{e672}", "grey" },     archive = { "\u{e6aa}", "yellow" },
  video = { "\u{e69f}", "magenta" }, audio = { "\u{e638}", "magenta" },
  font = { "\u{e659}", "grey" },     powershell = { "\u{e683}", "blue" },
  nix = { "\u{f313}", "cyan" },      license = { "\u{e60a}", "yellow" },
  secret = { "\u{f0306}", "yellow" }, npm = { "\u{e616}", "red" },
  file = { "\u{e64e}", "grey" },     -- anything not listed here
}

-- Whole file names first, then extensions.
local NAMES = {
  makefile = "make", ["gnumakefile"] = "make", dockerfile = "docker", [".dockerignore"] = "docker",
  ["docker-compose.yml"] = "docker", ["docker-compose.yaml"] = "docker",
  [".gitignore"] = "git", [".gitattributes"] = "git", [".gitmodules"] = "git", [".gitkeep"] = "git",
  license = "license", ["license.md"] = "license", ["license.txt"] = "license", copying = "license",
  ["package.json"] = "npm", [".env"] = "secret", ["flake.lock"] = "lock",
}
local EXTENSIONS = {
  lua = "lua", md = "markdown", markdown = "markdown", yml = "yaml", yaml = "yaml",
  json = "json", jsonc = "json", toml = "config", ini = "config", conf = "config", cfg = "config",
  sh = "shell", bash = "shell", zsh = "shell", fish = "shell", py = "python", go = "go", rs = "rust",
  js = "javascript", mjs = "javascript", cjs = "javascript", jsx = "javascript",
  ts = "typescript", tsx = "typescript", html = "html", htm = "html", css = "css", scss = "css",
  png = "image", jpg = "image", jpeg = "image", gif = "image", webp = "image", ico = "image",
  svg = "svg", pdf = "pdf", tf = "terraform", tfvars = "terraform", hcl = "terraform",
  c = "c", h = "c", cpp = "cpp", cc = "cpp", hpp = "cpp", java = "java", rb = "ruby", php = "php",
  sql = "database", db = "database", sqlite = "database", csv = "csv", xml = "xml", vim = "vim",
  txt = "text", log = "text", lock = "lock", zip = "archive", tar = "archive", gz = "archive",
  tgz = "archive", xz = "archive", bz2 = "archive", ["7z"] = "archive",
  mp4 = "video", mkv = "video", mov = "video", webm = "video", mp3 = "audio", wav = "audio",
  flac = "audio", ogg = "audio", ttf = "font", otf = "font", woff = "font", woff2 = "font",
  ps1 = "powershell", nix = "nix", key = "secret", pem = "secret", env = "secret",
}

local function group(color) return "AtelierIcon" .. color:sub(1, 1):upper() .. color:sub(2) end

-- Returns the icon and its highlight group for a file name ("" = no icon).
function M.file(name)
  if not M.on() then return "", nil end
  local lower = name:lower()
  local kind = NAMES[lower] or (lower:match("^%.env%.") and "secret")
    or EXTENSIONS[lower:match("%.([^.]+)$") or ""] or "file"
  return KINDS[kind][1], group(KINDS[kind][2])
end

function M.folder(expanded, _)
  if not M.on() then return "", nil end
  return expanded and "\u{f07c}" or "\u{f07b}", "AtelierIconFolder"
end

-- Colors follow the colorscheme being reloaded.
require("atelier.palette").extend(function()
  local groups = { AtelierIconFolder = { fg = COLORS.blue } }
  for color, hex in pairs(COLORS) do groups[group(color)] = { fg = hex } end
  return groups
end, "icons")

return M
