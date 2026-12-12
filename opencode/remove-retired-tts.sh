#!/bin/zsh
# Remove only the V1 TTS plugin that fails to load in OpenCode V2.
set -eu
dir=${XDG_CONFIG_HOME:-$HOME/.config}/opencode
config=$dir/opencode.json
if [[ -f $dir/opencode.jsonc ]]; then
  print -u2 "Remove @semirhuduti/opencode-tts-voice from $dir/opencode.jsonc manually; preserve other settings."
  exit 1
fi
[[ -f $config ]] || exit 0
definition='
  def retired:
    (if type == "string" then . elif type == "object" then .package // "" else "" end)
    | . == "@semirhuduti/opencode-tts-voice"
      or startswith("@semirhuduti/opencode-tts-voice@");'
if ! jq -e "$definition [(.plugins // [])[], (.plugin // [])[]] | any(retired) | not" "$config" >/dev/null; then
  [[ ${1:-} == --check ]] && exit 1
  # Invalid JSON must not be mistaken for an empty configuration.
  jq empty "$config"
  tmp=$(mktemp "$dir/.remove-retired-tts.XXXXXX")
  trap 'rm -f "$tmp"' EXIT
  cp -p "$config" "$tmp"
  jq "$definition
    reduce [\"plugins\", \"plugin\"][] as \$key (.;
      if .[\$key] | type == \"array\" then .[\$key] |= map(select(retired | not))
      else . end)" "$config" > "$tmp"
  mv "$tmp" "$config"
fi
