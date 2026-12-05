#!/bin/zsh
# Merge only the Sol-Luna profile into global OpenCode configuration.
set -eu
repo=${0:A:h:h}
dir=${XDG_CONFIG_HOME:-$HOME/.config}/opencode
config=$dir/opencode.json
if [[ -f $dir/opencode.jsonc ]]; then
  print -u2 "Merge opencode/sol-luna.json into $dir/opencode.jsonc manually (preserve unrelated settings)."
  exit 1
fi
mkdir -p "$dir"
tmp=$(mktemp "$dir/.sol-luna.XXXXXX")
trap 'rm -f "$tmp"' EXIT
if [[ -f $config ]]; then
  jq --slurpfile profile "$repo/opencode/sol-luna.json" \
    '.default_agent = "build" | .agents = ((.agents // {}) + $profile[0].agents)' "$config" > "$tmp"
else
  cat "$repo/opencode/sol-luna.json" > "$tmp"
fi
chmod 600 "$tmp"
mv "$tmp" "$config"
print "Installed sol-luna in $config. Run: opencode reload"
