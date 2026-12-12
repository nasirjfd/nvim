#!/bin/zsh
# Install the local TUI-only plugin without replacing any OpenCode settings.
set -eu
repo=${0:A:h:h}
dir=${XDG_CONFIG_HOME:-$HOME/.config}/opencode
target=$dir/plugins/nvim-references
mkdir -p "$target"
for file in references.mjs tui.ts; do
  cp "$repo/opencode/nvim-references/$file" "$target/$file"
done
print 'Installed Neovim file-link clicks. Use /reload, then click a file link.'
