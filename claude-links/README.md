# Claude Code file links → Neovim in herdr

Cmd+click a file path in Claude Code's output and it opens in the running Neovim in herdr, at the line.
https links keep opening in the browser. Only the `claude` CLI is affected: no default apps change.

- `claude-nvim.py`: `claude` (a ~/.zshrc function) runs through it inside herdr. It passes Claude's output
  through, wrapping paths of files that exist (absolute or relative to the cwd, with optional `:line[:col]`)
  in `nvimopen://` OSC 8 links. Outside herdr or without a terminal it simply execs claude.
- `NvimOpenLink.app` (built by `install.sh` into ~/Applications): handles only the `nvimopen://` scheme and
  runs `open-in-nvim.mjs`.
- `open-in-nvim.mjs`: picks the Neovim registered by `lua/core/herdr-open.lua` whose pane directory contains
  the file (deepest wins; ties prefer Claude's tab, then workspace), opens the file over RPC and focuses it.
  Errors show as a notification and go to ~/Library/Logs/nvim-open.log.

Install / update: `zsh claude-links/install.sh`, then open a new shell. Remove: delete the `claude()` line in
~/.zshrc and ~/Applications/NvimOpenLink.app.
