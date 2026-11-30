# Neovim config

This repo *is* the config: `init.lua`, `lua/`, `after/`, `nvim-pack-lock.json`.
`~/.config/nvim` is a symlink to this folder, so Neovim loads it from here.
Built step by step and kept small: add only what is asked for, explain each line.

## Rule: side panes don't take `:` commands

Panes and windows that help the editor — the file tree, the fuzzy finder
(prompt and preview), and any similar pane added later — must not run Ex
commands themselves.

- Pressing `:` in a side pane closes it if it is a picker, moves focus to the
  main editor window, and opens the command line there. So `:q!` typed
  anywhere acts on the editor, never on a pane.
- Quitting the last editor window in a tab also closes that tab's side panes,
  so `:q` / `:q!` / `:wq` quits Neovim instead of leaving a lone pane behind.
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
| glow markdown preview (`lua/glow.lua`, `:Glow`, `Space m p`) | `vim.w.side_pane = true`; `:` closes the popup first |
