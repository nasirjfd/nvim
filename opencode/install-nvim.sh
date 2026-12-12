#!/bin/zsh
# Install the local TUI-only plugin without replacing any OpenCode settings.
set -eu
repo=${0:A:h:h}
dir=${XDG_CONFIG_HOME:-$HOME/.config}/opencode
target=$dir/plugins/nvim-references
mkdir -p "$target"
for file in tui.ts references.mjs; do
  cp "$repo/opencode/nvim-references/$file" "$target/$file"
done
print 'Installed Neovim reference picker. Use /reload, then Ctrl+X O or /nvim.'
