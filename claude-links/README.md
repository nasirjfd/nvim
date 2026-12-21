# Claude Code file links → Neovim in herdr

Ctrl+click a file path in Claude Code's output (inside herdr) and it opens in the Neovim pane of the same
herdr tab, at the line, like the OpenCode `nvim-references` plugin. https links keep opening in the browser.
Only the `claude` CLI is affected: no default apps change.

- `claude-nvim.py`: `claude` (a ~/.zshrc function) runs through it inside herdr. Claude Code prints paths as
  plain text (no links), so it passes Claude's output through, wrapping paths in `nvimopen://` OSC 8 links:
  files that exist under the cwd (absolute), other relative paths with the cwd as `root` (e.g.
  `src/Entity/A.php:155` printed in supernova's `vendor/` is found in its package on click). Outside herdr or
  without a terminal it simply execs claude. Shells started before the function was added do not have it:
  `exec zsh`, then start claude again.
- `herdr-plugin/` (linked with `herdr plugin link`): a herdr link handler for `^nvimopen://`. herdr's mouse
  capture gets the click (Ctrl is the link modifier; herdr itself only opens http(s) links) and runs
  `open.sh`, which runs `open-in-nvim.mjs` with the node `install.sh` recorded in the plugin config dir.
- `NvimOpenLink.app` (built by `install.sh` into ~/Applications): handles the `nvimopen://` scheme for a
  Cmd+click Ghostty handles itself (herdr mouse capture off).
- `open-in-nvim.mjs`: the Neovim registered by `lua/core/herdr-open.lua` in Claude's own tab (labelled
  `nvim` when there are several; else the one whose directory contains the file). A relative path is found
  under `root` with OpenCode's `resolveReference` (fd, path suffix); several matches: the one under that
  Neovim's directory, else a list to choose from. Opens over RPC and focuses the pane. Errors show as a
  notification and go to ~/Library/Logs/nvim-open.log. Tests: `open-in-nvim.test.mjs`,
  `tests/specs/100_claude_file_links.lua`.

Install / update: `zsh claude-links/install.sh`, then open a new shell. Remove: delete the `claude()` line in
~/.zshrc, `herdr plugin unlink local.nvim-links` and ~/Applications/NvimOpenLink.app.
