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
    '$profile[0] as $profile
    | ($profile.agents.build) as $build
    | (.agents.build // {}) as $existing
    | .default_agent = $profile.default_agent
    | .agents = ((.agents // {}) + $profile.agents)
    | .agents.build = ($existing + $build + {
        permissions: ((($existing.permissions // []) - $build.permissions) + $build.permissions)
      })' "$config" > "$tmp"
else
  cat "$repo/opencode/sol-luna.json" > "$tmp"
fi
chmod 600 "$tmp"
mv "$tmp" "$config"
print "Installed Sol–Luna as Build in $config. Use /reload in OpenCode if needed."
