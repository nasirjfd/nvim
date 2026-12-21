#!/bin/zsh
# Is this machine in sync with the repo (and so with every other machine)? Report only: changes nothing.
# Each "FIX:" line says what to do; exit status 1 when anything needs fixing.
# Paths that differ per machine can be overridden:
#   NVIM_PLUGIN_SRC   multi-repo-code-diff source checkout (default ~/Can/Develop/nvim/multi-repo-code-diff)
#   SUPERNOVA_VENDOR  supernova-env-dev/vendor            (default ~/Can/Develop/php/supernova-env-dev/vendor)
# Whatever is set up on a machine outside this repo must be checked here (see AGENTS.md, "Machines stay in sync").

REPO=${0:A:h:h}
PLUGIN_SRC=${NVIM_PLUGIN_SRC:-$HOME/Can/Develop/nvim/multi-repo-code-diff}
VENDOR=${SUPERNOVA_VENDOR:-$HOME/Can/Develop/php/supernova-env-dev/vendor}
LAZY=${XDG_DATA_HOME:-$HOME/.local/share}/nvim/lazy
GHOSTTY_MIN=1.4.0
TEST_DBS=32
fails=0

ok() { print -r -- "ok    $1"; }
fix() { print -r -- "FIX:  $1"; fails=$((fails + 1)); }
skip() { print -r -- "skip  $1"; }
same() { [[ -f $1 && -f $2 ]] && cmp -s "$1" "$2"; }

repo_state() { # name dir
  local name=$1 dir=$2
  if ! git -C "$dir" rev-parse 2>/dev/null; then fix "$name: no checkout at $dir (clone it or set the override)"; return; fi
  git -C "$dir" fetch -q 2>/dev/null || { fix "$name: git fetch failed"; return; }
  local behind ahead dirty
  behind=$(git -C "$dir" rev-list --count HEAD..@{u} 2>/dev/null)
  ahead=$(git -C "$dir" rev-list --count @{u}..HEAD 2>/dev/null)
  dirty=$(git -C "$dir" status --porcelain | wc -l | tr -d ' ')
  if [[ $behind != 0 ]]; then fix "$name: $behind commit(s) behind origin: git -C $dir pull --ff-only"; fi
  if [[ $ahead != 0 ]]; then fix "$name: $ahead local commit(s) not pushed: push them"; fi
  if [[ $dirty != 0 ]]; then fix "$name: $dirty uncommitted change(s): commit + push, or ask the user"; fi
  [[ $behind == 0 && $ahead == 0 && $dirty == 0 ]] && ok "$name: up to date with origin"
}

print "== repositories"
repo_state "nvim config" "$REPO"
repo_state "multi-repo-code-diff source" "$PLUGIN_SRC"
if [[ -f $PLUGIN_SRC/VERSION ]]; then # the plugin's own tests load its native diff library from the checkout
  lib=$PLUGIN_SRC/libvscode_diff_$(<"$PLUGIN_SRC/VERSION").$([[ $(uname) == Darwin ]] && echo dylib || echo so)
  [[ -f $lib ]] && ok "plugin source has ${lib:t}" ||
    fix "${lib:t} missing in the plugin source (its tests fail): cp $LAZY/multi-repo-code-diff/${lib:t} $PLUGIN_SRC/ (or make build there)"
fi
[[ $(git -C "$REPO" config core.hooksPath) == .githooks ]] && ok "git hooks (.githooks)" ||
  fix "git hooks: git -C $REPO config core.hooksPath .githooks"

print "== tools"
typeset -A pkg=(rg ripgrep magick imagemagick gs ghostscript)
# magick + gs: Snacks' image viewer turns PDFs (and heic, video frames...) into images with them
for cmd in nvim git glab jq fd rg tree-sitter fribidi herdr stylua luacheck magick gs python3; do
  command -v $cmd >/dev/null && ok "$cmd" || fix "$cmd missing: brew install ${pkg[$cmd]:-$cmd}"
done
if command -v glab >/dev/null; then
  glab_version=$(glab --version 2>/dev/null | sed -n 's/^glab \([0-9.]*\).*/\1/p' | head -1)
  if [[ -n $glab_version && $(printf '%s\n%s\n' 1.135.0 "$glab_version" | sort -V | head -1) == 1.135.0 ]]; then
    ok "glab $glab_version (>= 1.135.0, secure token sign-in)"
  else
    fix "glab must be >= 1.135.0 for secure token sign-in: brew upgrade glab"
  fi
fi
node=$(command -v node 2>/dev/null || find "$HOME/.nvm/versions/node" -path '*/bin/node' -type f -perm -111 -print -quit 2>/dev/null)
[[ -n $node ]] && ok "node" || fix "node missing: install an LTS release with nvm (nvm install --lts)"
if [[ -n $node ]]; then
  node_version=$("$node" --version | sed 's/^v//')
  [[ $(printf '%s\n%s\n' 22.18.0 "$node_version" | sort -V | head -1) == 22.18.0 ]] &&
    ok "node $node_version (>= 22.18.0, OpenCode plugin tests)" ||
    fix "Node.js >= 22.18.0 required for plugin tests: nvm install --lts"
fi

print "== OpenCode"
if command -v opencode >/dev/null; then
  oc_version=$(opencode --version 2>/dev/null | sed 's/^opencode v//')
  [[ $(printf '%s\n%s\n' 2.5.1 "$oc_version" | sort -V | head -1) == 2.5.1 ]] &&
    ok "OpenCode $oc_version (>= 2.5.1, Neovim TUI plugin)" ||
    fix "OpenCode >= 2.5.1 required: update OpenCode"
else
  fix "OpenCode missing: install OpenCode >= 2.5.1 from https://opencode.ai"
fi
opencode_config=${XDG_CONFIG_HOME:-$HOME/.config}/opencode/opencode.json
if zsh "$REPO/opencode/remove-retired-tts.sh" --check >/dev/null 2>&1; then
  ok "Retired V1 OpenCode TTS plugin is not configured"
else
  fix "Remove failed V1 TTS plugin: zsh $REPO/opencode/remove-retired-tts.sh (JSONC: remove its entry manually), then /reload"
fi
if command -v npm >/dev/null || [[ -n $node && -x ${node:h}/npm ]]; then
  ok "npm (pinned OpenCode speech dependencies)"
else
  fix "npm missing: nvm install --lts (Node.js >= 22.18.0 with npm)"
fi
if [[ $(uname -s) == Darwin ]] && xcrun --find swiftc >/dev/null 2>&1; then
  ok "Swift compiler (native continuous speech helper)"
else
  fix "Continuous OpenCode speech requires macOS and Swift: xcode-select --install"
fi
if [[ -n $node ]] && "$node" "$REPO/opencode/spoken-replies/manage.mjs" check >/dev/null 2>&1; then
  ok "OpenCode macOS say with Aqua/Siri adapter, continuous playback and slash commands installed"
else
  fix "OpenCode say/Aqua adapter outdated or retired model installed: zsh $REPO/opencode/sync.sh (macOS /usr/bin/python3, launchctl, Node >= 22.18.0 with npm and Swift; then /reload)"
fi
if jq -e '((.agents | has("sol-deepseek") | not) or .agents["sol-deepseek"].mode == "primary")
    and (.agents | has("sol-orchestrator") | not)' "$opencode_config" >/dev/null 2>&1; then
  ok "Any existing OpenCode DeepSeek profile keeps its current name"
else
  fix "OpenCode Sol-DeepSeek setup in $opencode_config: follow 'OpenCode agents' in AGENTS.md"
fi
if jq -e --slurpfile profile "$REPO/opencode/sol-luna.json" \
    '$profile[0].agents.build as $build
    | .agents.build as $actual
    | .default_agent == $profile[0].default_agent
    and all($build | del(.permissions) | to_entries[]; $actual[.key] == .value)
    and $actual.permissions[-($build.permissions | length):] == $build.permissions
    and .agents["luna-worker"] == $profile[0].agents["luna-worker"]' \
    "$opencode_config" >/dev/null 2>&1; then
  ok "OpenCode defaults to Sol–Luna on Build with external directory access"
else
  fix "OpenCode Sol-Luna setup in $opencode_config: zsh $REPO/opencode/install.sh (see opencode/README.md)"
fi
nvim_refs=${XDG_CONFIG_HOME:-$HOME/.config}/opencode/plugins/nvim-references
if same "$REPO/opencode/nvim-references/tui.ts" "$nvim_refs/tui.ts" &&
   same "$REPO/opencode/nvim-references/references.mjs" "$nvim_refs/references.mjs"; then
  ok "OpenCode Neovim file-link clicks installed"
else
  fix "OpenCode Neovim file-link clicks: zsh $REPO/opencode/install-nvim.sh (then /reload)"
fi
claude_links_app=$HOME/Applications/NvimOpenLink.app
claude_links_src=$(osadecompile "$claude_links_app/Contents/Resources/Scripts/main.scpt" 2>/dev/null)
claude_links_node=$(command -v node)
if grep -qF "claude() { \"$REPO/claude-links/claude-nvim.py\"" ~/.zshrc 2>/dev/null &&
   [[ $claude_links_src == *"$REPO/claude-links/open-in-nvim.mjs"* && -n $claude_links_node &&
      $claude_links_src == *"$claude_links_node"* ]] &&
   [[ $(osascript -l JavaScript -e 'ObjC.import("AppKit"); $.NSWorkspace.sharedWorkspace.URLForApplicationToOpenURL($.NSURL.URLWithString("nvimopen://x")).path.js' 2>/dev/null) == "$claude_links_app" ]] &&
   herdr plugin list 2>/dev/null | grep -qF "local.nvim-links (Neovim file links) enabled [local:$REPO/claude-links/herdr-plugin]" &&
   [[ $(cat "$(herdr plugin config-dir local.nvim-links 2>/dev/null)/node" 2>/dev/null) == "$claude_links_node" ]]; then
  ok "Claude Code file links open in the herdr Neovim"
else
  fix "Claude Code file links -> Neovim: zsh $REPO/claude-links/install.sh (then a new shell; see claude-links/README.md)"
fi

print "== plugins (installed = lazy-lock.json)"
plugin_fails=0
# Disabled specs (enabled = false) stay in the lock but are never installed: ask lazy which ones are enabled.
enabled=" $(cd "$REPO" && NVIM_CONFIG_TESTS=1 nvim --headless -c \
  'lua io.stdout:write(table.concat(vim.tbl_keys(require("lazy.core.config").plugins), " "))' +qa 2>/dev/null) "
while read -r name commit; do
  dir=$LAZY/$name
  [[ $enabled != "  " && $enabled != *" $name "* ]] && continue
  if [[ ! -d $dir/.git && ! -f $dir/.git ]]; then fix "plugin $name not installed"; plugin_fails=1; continue; fi
  head=$(git -C "$dir" rev-parse HEAD 2>/dev/null)
  if [[ $head != $commit ]]; then fix "plugin $name at ${head:0:7}, lock says ${commit:0:7}"; plugin_fails=1; fi
  if ! st=$(git -C "$dir" status --porcelain --untracked-files=no 2>&1) || [[ -n $st ]]; then
    fix "plugin $name has modified files (half-finished checkout?): git -C $dir reset --hard $commit"; plugin_fails=1
  fi
done < <(jq -r 'to_entries[] | "\(.key) \(.value.commit)"' "$REPO/lazy-lock.json")
if [[ $plugin_fails == 0 ]]; then ok "every plugin at its locked commit"
else print -r -- "      -> cd $REPO && NVIM_CONFIG_TESTS=1 nvim --headless '+Lazy! restore' +qa  (never without NVIM_CONFIG_TESTS=1: the daily sync races it)"; fi
# Copilot was removed from the config: its plugins must not linger in the lazy folder.
leftover=()
for p in copilot.lua CopilotChat.nvim; do [[ -e $LAZY/$p ]] && leftover+=$p; done
if (( ${#leftover} )); then fix "Copilot was removed, still installed: ${leftover[*]}: cd $REPO && NVIM_CONFIG_TESTS=1 nvim --headless '+Lazy! clean' +qa"
else ok "Copilot plugins not installed (removed from the config)"; fi

# A parser added to the list (gdscript) is installed by the first startup; until then every test
# Neovim starts installing it and the whole suite times out at startup.
parser_dir=${XDG_DATA_HOME:-$HOME/.local/share}/nvim/site/parser
missing=()
for p in $(awk '/local parsers = \{/{f=1;next} f&&/\}/{exit} f' "$REPO/lua/plugins/coding.lua" | grep -o '"[a-z_]*"' | tr -d '"'); do
  [[ -f $parser_dir/$p.so ]] || missing+=$p
done
if (( ${#missing} == 0 )); then ok "every tree-sitter parser of lua/plugins/coding.lua installed"
else fix "tree-sitter parsers missing (${missing[*]}): cd $REPO && nvim --headless -u ./init.lua '+lua vim.wait(180000, function() return #vim.api.nvim_get_runtime_file(\"parser/${missing[-1]}.so\", false) > 0 end, 500)' +qa"; fi

if [[ $(uname) == Darwin ]]; then
  print "== Ghostty"
  G=/Applications/Ghostty.app/Contents/MacOS/ghostty
  if [[ -x $G ]]; then
    v=$($G +version 2>/dev/null | sed -n 's/^Ghostty //p' | head -1)
    if [[ $(printf '%s\n%s\n' "$GHOSTTY_MIN" "$v" | sort -V | head -1) == "$GHOSTTY_MIN" ]]; then ok "Ghostty $v (>= $GHOSTTY_MIN)"
    else fix "Ghostty $v is older than $GHOSTTY_MIN (the config needs it): update it (tip channel if stable is older)"; fi
    if $G +validate-config --config-file="$REPO/ghostty/config" >/dev/null 2>&1; then ok "ghostty/config validates"
    else fix "ghostty/config does not validate: $G +validate-config --config-file=$REPO/ghostty/config"; fi
  else
    fix "Ghostty not installed: brew install --cask ghostty"
  fi
  [[ ${HOME}/.config/ghostty/config.ghostty -ef $REPO/ghostty/config ]] && ok "~/.config/ghostty/config.ghostty -> repo" ||
    fix "~/.config/ghostty/config.ghostty must be a symlink: ln -sf $REPO/ghostty/config ~/.config/ghostty/config.ghostty"
  [[ -e $HOME/.config/ghostty/config ]] && fix "~/.config/ghostty/config exists next to config.ghostty (both load): remove it if it only repeats the repo's includes"
  keys=$(defaults read com.mitchellh.ghostty NSUserKeyEquivalents 2>/dev/null)
  [[ $keys == *'"Hide Others"'* && $keys == *'"Hide Ghostty"'* ]] && ok "Ghostty Hide Others / Hide Ghostty moved off cmd+alt+h / cmd+h" ||
    fix "Ghostty menu shortcuts not moved: run herdr/install.sh, then quit and reopen Ghostty"
fi

print "== herdr"
herdr_ok=1
# zen.sh rewrites the four pane_* lines while a pane is zoomed: compare config.toml without them
unzoomed() { grep -vE '^pane_(borders|outer_borders|gaps|scrollbars) = ' "$1" 2>/dev/null; }
if [[ -f $HOME/.config/herdr/config.toml ]] && [[ "$(unzoomed "$REPO/herdr/config.toml")" == "$(unzoomed "$HOME/.config/herdr/config.toml")" ]]; then :
else fix "~/.config/herdr/config.toml differs from herdr/config.toml"; herdr_ok=0; fi
for f in zen.sh send-ref.sh; do
  same "$REPO/herdr/$f" "$HOME/.config/herdr/$f" || { fix "~/.config/herdr/$f differs from herdr/$f"; herdr_ok=0; }
done
same "$REPO/herdr/ghostty-passthrough.conf" "$HOME/.config/ghostty/herdr-passthrough.conf" ||
  { fix "~/.config/ghostty/herdr-passthrough.conf differs from herdr/ghostty-passthrough.conf"; herdr_ok=0; }
if [[ $herdr_ok == 1 ]]; then ok "herdr files match the repo"
else print -r -- "      -> if the repo is newer: $REPO/herdr/install.sh ; if this machine's copy is the newer one: copy it into herdr/, commit, push"; fi

print "== gtab (retired, see AGENTS.md)"
gtab=()
command -v gtab >/dev/null && gtab+=("command $(command -v gtab)")
[[ -e $HOME/.config/gtab ]] && gtab+=("~/.config/gtab")
grep -lis gtab "$REPO/ghostty/config" "$HOME/.config/ghostty/config" \
  "$HOME/Library/Application Support/com.mitchellh.ghostty/config" 2>/dev/null | while read -r f; do gtab+=("include in $f"); done
(( ${#gtab} )) && fix "gtab still present (${(j:, :)gtab}): remove it, steps in AGENTS.md" || ok "no gtab"

print "== project files (local-projects/)"
if [[ -d $VENDOR ]]; then
  same "$REPO/local-projects/supernova-env-dev.nvim.lua" "$VENDOR/.nvim.lua" && ok "supernova .nvim.lua matches" ||
    fix "$VENDOR/.nvim.lua differs from local-projects/supernova-env-dev.nvim.lua (newer side wins; copy, re-trust, commit + push)"
  same "$REPO/local-projects/supernova-env-dev.ignore" "$VENDOR/.ignore" && ok "supernova .ignore matches" ||
    fix "$VENDOR/.ignore differs from local-projects/supernova-env-dev.ignore"
  # every repository of the Git pane (scm.repositories) must be searchable from vendor/: grep, file and symbol search
  # and intelephense's index (core/intelephense-scope.lua) all go through the same ignore rules
  searchable=" $(cd "$VENDOR" && rg --files </dev/null 2>/dev/null | cut -d/ -f1-2 | sort -u | tr '\n' ' ') "
  unsearchable=()
  for pkg in $(sed -n 's/^[[:space:]]*"\([A-Za-z0-9_.-]*\/[A-Za-z0-9_.-]*\)",$/\1/p' "$REPO/local-projects/supernova-env-dev.nvim.lua"); do
    [[ -d $VENDOR/$pkg && $searchable != *" $pkg "* ]] && unsearchable+=($pkg)
  done
  (( ${#unsearchable} )) && fix "not searchable in supernova (grep, files, symbols, LSP references miss them): ${(j:, :)unsearchable}; add \"!/<package>/\" to local-projects/supernova-env-dev.ignore, copy it to $VENDOR/.ignore, commit + push" ||
    ok "every Git pane repository of supernova is searchable"
  if command -v docker >/dev/null && docker ps --format '{{.Names}}' 2>/dev/null | grep -qx supernova-env-dev-mysql-1; then
    n=$(docker exec supernova-env-dev-mysql-1 sh -c 'mysql -uroot -p"${MYSQL_ROOT_PASSWORD:-root}" -N -e "select count(distinct table_schema) from information_schema.tables where table_schema regexp \"^digiexpress(_log)?_[0-9]+$\""' 2>/dev/null)
    [[ $n == $((TEST_DBS * 2)) ]] && ok "test databases 1..$TEST_DBS" ||
      fix "test databases: $n of $((TEST_DBS * 2)); see local-projects/README.md (supernova-digiexpress-test-dbs.sh)"
  else
    skip "test databases (supernova mysql container not running)"
  fi
else
  skip "supernova not at $VENDOR (set SUPERNOVA_VENDOR if it lives elsewhere)"
fi

print
if [[ $fails == 0 ]]; then print "in sync"; else print "$fails thing(s) to fix"; exit 1; fi
