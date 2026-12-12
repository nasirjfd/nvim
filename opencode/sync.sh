#!/bin/zsh
# Reproduce speech and file clicks without changing agents, models, or credentials.
set -eu
repo=${0:A:h:h}
node "$repo/opencode/spoken-replies/manage.mjs" validate
zsh "$repo/opencode/remove-retired-tts.sh"
zsh "$repo/opencode/install-tts.sh"
zsh "$repo/opencode/install-nvim.sh"
print "Speech and Neovim file-link clicks synced. Use /reload in OpenCode."
