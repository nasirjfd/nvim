#!/bin/zsh
# Deliberately limited to personal Claude app/state paths, never project files.
set -eu
setopt nullglob
mode=${1:---check}
if [[ $mode != --check && $mode != --apply ]]; then
  print -u2 "Usage: zsh machine/remove-claude.sh [--check|--apply]"
  exit 2
fi
paths=(
  "$HOME/.claude" "$HOME/.claude.json" "$HOME"/.claude.json.backup*
  "$HOME/.claude-code-gui" "$HOME/.cache/claude"
  "$HOME/.local/bin/claude" "$HOME/.local/share/claude" "$HOME/.local/state/claude"
  "$HOME/Applications/Claude.app" "$HOME/Applications/Claude Code URL Handler.app"
  "$HOME/Library/Application Support/Claude"
  "$HOME/Library/Application Support/Claude-3p"
)
for dir in "Application Support" Caches Preferences Logs HTTPStorages WebKit \
  "Saved Application State" Containers "Group Containers"; do
  paths+=("$HOME/Library/$dir"/com.anthropic.claude* "$HOME/Library/$dir"/claude-cli-*)
done
paths+=("$HOME/Library/Application Support/CrashReporter"/Claude_*.plist)
for editor in Code "Code - Insiders" Cursor Windsurf; do
  base="$HOME/Library/Application Support/$editor"
  paths+=(
    "$base/User/globalStorage/anthropic.claude-code"
    "$base/CachedExtensionVSIXs"/anthropic.claude-code-*
    "$base/User/profiles"/*/globalStorage/anthropic.claude-code
  )
done
for editor in .vscode .vscode-insiders .cursor .windsurf; do
  paths+=("$HOME/$editor/extensions"/anthropic.claude-code-*)
done
paths+=("$HOME/.vscode/agent-plugins"/vscode-synced-customization-agent-host-claude-*)
found=0
for target in "${paths[@]}"; do
  if [[ -e $target || -L $target ]]; then
    found=1
    if [[ $mode == --apply ]]; then
      rm -rf -- "$target"
      print -r -- "Removed $target"
    else
      print -r -- "$target"
    fi
  fi
done
# Shared editor databases: remove only Claude-owned keys, not other extensions.
predicate="lower(key) = 'anthropic.claude-code' OR lower(key) GLOB 'workbench.view.extension.claude-*' OR lower(key) GLOB 'memento/webviewview.claudevscode*'"
for editor in Code "Code - Insiders" Cursor Windsurf; do
  base="$HOME/Library/Application Support/$editor/User"
  for db in "$base"/**/state.vscdb(N.) "$base"/**/state.vscdb.backup(N.); do
    count=$(sqlite3 -readonly "$db" "SELECT count(*) FROM ItemTable WHERE $predicate;")
    if (( count > 0 )); then
      found=1
      if [[ $mode == --apply ]]; then
        sqlite3 "$db" "PRAGMA secure_delete=ON; DELETE FROM ItemTable WHERE $predicate;" >/dev/null
        print -r -- "Removed $count Claude-only editor state keys from $db"
      else
        print -r -- "$db ($count Claude-only state keys)"
      fi
    fi
  done
done
[[ $mode == --apply || $found == 0 ]]
