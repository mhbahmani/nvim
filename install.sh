#!/usr/bin/env bash
# Install this Neovim config and everything it needs (Debian/Ubuntu).
#
#   From a clone:        ./install.sh
#   Straight from GitHub (latest commit on the default branch):
#     curl -fsSL -H "Accept: application/vnd.github.raw" \
#       https://api.github.com/repos/mhbahmani/nvim/contents/install.sh | bash
#
# What it does:
#   1. apt packages: git, curl, ripgrep, trash-cli, clipboard tool
#   2. Neovim >= 0.12 (official release in /opt, linked to /usr/local/bin/nvim)
#   3. fzf >= 0.59 and glow (official releases, checksum-verified, in ~/.local/bin),
#      and the Nerd Fonts symbols font for the file tree's icons (~/.local/share/fonts,
#      plus its font rule in ~/.config/fontconfig/conf.d)
#   4. the config: cloned to ~/.local/share/nvim-config when run through curl,
#      then ~/.config/nvim is linked to it (an existing config is backed up)
#   5. the plugins, at the versions pinned in nvim-pack-lock.json
#
# Environment overrides:
#   NVIM_CONFIG_DIR   where to clone the config (default $XDG_DATA_HOME/nvim-config,
#                     i.e. ~/.local/share/nvim-config)
#   NVIM_CONFIG_REPO  repository to clone (default https://github.com/mhbahmani/nvim.git)
set -euo pipefail

REPO="${NVIM_CONFIG_REPO:-https://github.com/mhbahmani/nvim.git}"
CONFIG_DIR="${NVIM_CONFIG_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/nvim-config}"
BIN_DIR="$HOME/.local/bin"
MIN_NVIM="0.12.0"
MIN_FZF="0.59.0"

info() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

# version_ge 0.12.6 0.12.0 -> true
version_ge() { [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -1)" = "$2" ]; }

# Latest release tag of a GitHub repo, from the /releases/latest redirect.
latest_tag() {
  curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$1/releases/latest" | sed 's#.*/tag/##'
}

# verify <file> <checksums file>: the file's sha256 must be listed in the checksums file.
verify() {
  local sum
  sum=$(sha256sum "$1" | cut -d' ' -f1)
  grep -q "$sum" "$2" || die "checksum mismatch for $(basename "$1")"
}

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

command -v apt-get >/dev/null || die "this script supports Debian/Ubuntu (apt) only"
case "$(uname -m)" in
  x86_64)        NVIM_ARCH=x86_64; GLOW_ARCH=x86_64; FZF_ARCH=amd64 ;;
  aarch64|arm64) NVIM_ARCH=arm64;  GLOW_ARCH=arm64;  FZF_ARCH=arm64 ;;
  *) die "unsupported CPU architecture: $(uname -m)" ;;
esac

# 1. System packages ------------------------------------------------------
packages=(git curl ripgrep trash-cli xz-utils fontconfig)
if [ "${XDG_SESSION_TYPE:-}" = wayland ] || [ -n "${WAYLAND_DISPLAY:-}" ]; then
  packages+=(wl-clipboard)   # "+y / "+p on Wayland
else
  packages+=(xclip)          # "+y / "+p on X11
fi
missing=()
for p in "${packages[@]}"; do dpkg -s "$p" >/dev/null 2>&1 || missing+=("$p"); done
if [ ${#missing[@]} -gt 0 ]; then
  info "Installing packages: ${missing[*]}"
  sudo apt-get update -qq
  sudo apt-get install -y -qq "${missing[@]}"
else
  info "Packages already installed: ${packages[*]}"
fi

# 2. Neovim ---------------------------------------------------------------
current=$(nvim --version 2>/dev/null | head -1 | sed -n 's/^NVIM v\([0-9.]*\).*/\1/p' || true)
if [ -n "$current" ] && version_ge "$current" "$MIN_NVIM"; then
  info "Neovim $current already installed"
else
  info "Installing the latest Neovim release${current:+ (found $current, need >= $MIN_NVIM)}"
  name="nvim-linux-$NVIM_ARCH"
  tag=$(latest_tag neovim/neovim)
  curl -fsSL -o "$TMP/$name.tar.gz" "https://github.com/neovim/neovim/releases/download/$tag/$name.tar.gz"
  # Neovim ships no checksum file; GitHub's API lists each asset's sha256.
  curl -fsSL "https://api.github.com/repos/neovim/neovim/releases/tags/$tag" \
    | awk -v n="\"$name.tar.gz\"" '$0 ~ "\"name\": " n {f=1} f && /"digest":/ {gsub(/.*sha256:|".*/, ""); print; exit}' \
    > "$TMP/nvim-sum.txt"
  if [ -s "$TMP/nvim-sum.txt" ]; then verify "$TMP/$name.tar.gz" "$TMP/nvim-sum.txt"; else warn "no checksum published for $name.tar.gz; skipping verification"; fi
  sudo rm -rf "/opt/$name"
  sudo tar -C /opt -xzf "$TMP/$name.tar.gz"
  sudo ln -sf "/opt/$name/bin/nvim" /usr/local/bin/nvim
  info "Installed $(/usr/local/bin/nvim --version | head -1)"
fi

# 3. fzf and glow (user-local, no sudo) -----------------------------------
mkdir -p "$BIN_DIR"

current=$(fzf --version 2>/dev/null | cut -d' ' -f1 || true)
if [ -n "$current" ] && version_ge "$current" "$MIN_FZF"; then
  info "fzf $current already installed"
else
  tag=$(latest_tag junegunn/fzf); ver=${tag#v}
  info "Installing fzf $ver to $BIN_DIR${current:+ (found $current, need >= $MIN_FZF)}"
  base="https://github.com/junegunn/fzf/releases/download/$tag"
  curl -fsSL -o "$TMP/fzf.tar.gz" "$base/fzf-$ver-linux_$FZF_ARCH.tar.gz"
  curl -fsSL -o "$TMP/fzf-sums.txt" "$base/fzf_${ver}_checksums.txt"
  verify "$TMP/fzf.tar.gz" "$TMP/fzf-sums.txt"
  tar -xzf "$TMP/fzf.tar.gz" -C "$TMP" fzf
  install -m 755 "$TMP/fzf" "$BIN_DIR/fzf"
  found=$(command -v fzf || true)
  if [ -n "$found" ] && [ "$found" != "$BIN_DIR/fzf" ]; then
    warn "an older fzf at $found comes first in PATH; remove it or put $BIN_DIR first"
  fi
fi

if command -v glow >/dev/null; then
  info "glow already installed"
else
  tag=$(latest_tag charmbracelet/glow); ver=${tag#v}
  info "Installing glow $ver to $BIN_DIR"
  name="glow_${ver}_Linux_$GLOW_ARCH"
  base="https://github.com/charmbracelet/glow/releases/download/$tag"
  curl -fsSL -o "$TMP/$name.tar.gz" "$base/$name.tar.gz"
  curl -fsSL -o "$TMP/glow-sums.txt" "$base/checksums.txt"
  verify "$TMP/$name.tar.gz" "$TMP/glow-sums.txt"
  tar -xzf "$TMP/$name.tar.gz" -C "$TMP"
  install -m 755 "$TMP/$name/glow" "$BIN_DIR/glow"
fi

# Icons for the file tree: Nerd Fonts' symbols-only font. Your terminal keeps
# its own font for text and takes just the icons from this one. Skipped when a
# Nerd Font is already installed.
if ! command -v fc-list >/dev/null; then
  warn "fontconfig not found; skipping the icon font (set vim.g.nerd_font = false in init.lua)"
elif fc-list | grep -qi "nerd font"; then
  info "A Nerd Font is already installed"
else
  tag=$(latest_tag ryanoasis/nerd-fonts)
  info "Installing the Nerd Fonts symbols font ($tag)"
  base="https://github.com/ryanoasis/nerd-fonts/releases/download/$tag"
  curl -fsSL -o "$TMP/NerdFontsSymbolsOnly.tar.xz" "$base/NerdFontsSymbolsOnly.tar.xz"
  curl -fsSL -o "$TMP/nf-sums.txt" "$base/SHA-256.txt"
  verify "$TMP/NerdFontsSymbolsOnly.tar.xz" "$TMP/nf-sums.txt"
  font_dir="${XDG_DATA_HOME:-$HOME/.local/share}/fonts/NerdFontsSymbolsOnly"
  mkdir -p "$font_dir"
  tar -xJf "$TMP/NerdFontsSymbolsOnly.tar.xz" -C "$TMP" SymbolsNerdFontMono-Regular.ttf 10-nerd-font-symbols.conf
  install -m 644 "$TMP/SymbolsNerdFontMono-Regular.ttf" "$font_dir/"
  # The font's own rule: for icon characters, ask this font before others
  # (some fonts, like OpenSymbol, have different symbols at the same codes).
  # Pointed at the "Mono" variant installed above, sized to one terminal cell.
  rule_dir="${XDG_CONFIG_HOME:-$HOME/.config}/fontconfig/conf.d"
  mkdir -p "$rule_dir"
  sed 's|<family>Symbols Nerd Font</family>|<family>Symbols Nerd Font Mono</family>|' \
    "$TMP/10-nerd-font-symbols.conf" > "$rule_dir/10-nerd-font-symbols.conf"
  fc-cache -f >/dev/null
  info "Restart your terminal to see the icons"
fi

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) warn "$BIN_DIR is not in your PATH; add it in your shell's rc file" ;;
esac

# 4. The config -----------------------------------------------------------
# Run from a clone (./install.sh): use that clone. Through curl: clone/update.
here=""
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
  here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
fi
if [ -n "$here" ] && [ -f "$here/init.lua" ]; then
  CONFIG_DIR="$here"
  info "Using the config in $CONFIG_DIR"
elif [ -d "$CONFIG_DIR/.git" ]; then
  info "Updating the config in $CONFIG_DIR"
  git -C "$CONFIG_DIR" pull --ff-only
else
  info "Cloning $REPO to $CONFIG_DIR"
  mkdir -p "$(dirname "$CONFIG_DIR")"
  git clone "$REPO" "$CONFIG_DIR"
fi

target="$HOME/.config/nvim"
mkdir -p "$HOME/.config"
if [ -L "$target" ] && [ "$(readlink -f "$target")" = "$(readlink -f "$CONFIG_DIR")" ]; then
  info "$target already links to $CONFIG_DIR"
else
  if [ -e "$target" ] || [ -L "$target" ]; then
    backup="$target.bak-$(date +%Y%m%d-%H%M%S)"
    info "Backing up the existing $target to $backup"
    mv "$target" "$backup"
  fi
  ln -s "$CONFIG_DIR" "$target"
  info "Linked $target -> $CONFIG_DIR"
fi

# 5. Plugins --------------------------------------------------------------
# Starting Neovim once makes vim.pack install the plugins from the lockfile.
info "Installing Neovim plugins"
PATH="$BIN_DIR:$PATH" nvim --headless "+qa" >/dev/null 2>&1 || warn "plugin install reported a problem; start nvim to see it"

info "Done. Start Neovim with: nvim"
