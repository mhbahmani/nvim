# Neovim config

This repo *is* the config: `init.lua`, `lua/`, `after/`, `nvim-pack-lock.json`.
`~/.config/nvim` is a symlink to this folder, so Neovim loads it from here.
Built step by step and kept small: add only what is asked for, explain each line.

Prefer a small module in `lua/` over a plugin when the feature is easy to build
with Neovim's own API: plugins bring features and shortcuts nobody asked for.
Suggest a plugin only when doing it by hand would be hard, and say why. Add only
the keymaps that were asked for.

## Rule: nothing personal in the repo

The config and scripts must work for anyone who clones this repo. They must
not contain settings that only make sense for the repo owner's machine or
accounts:

- No names, usernames, emails, hostnames, tokens, keys or other credentials.
- No absolute or user-specific paths (`/home/<user>/…`, a personal projects
  folder, where one person happened to install a tool). Use `$HOME` / `~`,
  `vim.fn.stdpath()`, `PATH` lookups, or standard locations
  (`~/.local/bin`, `/usr/local/bin`).
- No assumptions about one person's terminal, shell, desktop, fonts or
  installed apps. Detect them, or fall back to something that works everywhere.
- Anything that has to be chosen per person or per machine is a default that
  can be overridden (an environment variable in scripts, a clearly named
  setting in Lua), never hard-coded.
- The only allowed exception: the repo's own GitHub URL, as the default
  source in `install.sh` and in the documented `curl` command.

Personal preferences that should not be shared belong outside this repo.

## Rule: side panes don't take `:` commands

Panes and windows that help the editor — the file tree, the fuzzy finder
(prompt and preview), and any similar pane added later — must not run Ex
commands themselves.

- Pressing `:` in a side pane closes it if it is a picker, moves focus to the
  main editor window, and opens the command line there. So `:q!` typed
  anywhere acts on the editor, never on a pane.
- Quitting the last editor window in a tab also closes that tab's side panes,
  so `:q` / `:q!` / `:wq` quits Neovim instead of leaving a lone pane behind.
- Anything that opens files (pickers, Quick Open, …) runs from the editor
  window, even when its key is pressed in a side pane, so files never open
  inside a pane's column. Wrap such keymaps with `panes.from_editor(fn)`.
- Every new pane or window type must state whether it allows `:` commands.
  Default: **not allowed**. Allow it only when the pane really needs Ex
  commands (for example a buffer you edit and `:w` in place, which is a
  normal editor window rather than a side pane).

Implementation: `lua/panes.lua`.
- Mark a pane as a side pane: add its filetype to `M.side_filetypes`, or set
  `vim.w.side_pane = true` on its window.
- Let a specific window accept `:` commands: `vim.w.allow_cmdline = true`.

Current side panes (`:` not allowed):

| Pane | How it's detected |
|---|---|
| File tree (`lua/atelier/tree.lua`, `Space e`) | filetype `atelier-tree` |
| Changes panel (pinned under the tree, git repos only; `Space g c`, `Tab`) | filetype `atelier-tree` |
| fzf-lua prompt (all pickers, `Ctrl-p`, `Space f…`) | filetype `fzf` |
| fzf-lua preview | fzf-lua's preview window id |
| csvview's `:CsvViewInfo` popup | filetype `csvview-info`; `:` closes the popup first |
| glow markdown preview (`lua/glow.lua`, `:Glow`, `Space m p`) | `vim.w.side_pane = true`; `:` closes the popup first |
| "Last commit" side of the git changes view (`lua/git_diff.lua`, click a marker, `Space g p`) | `vim.w.side_pane = true` |
