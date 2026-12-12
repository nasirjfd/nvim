#!/bin/zsh
# Rebuild the speech patch from pinned upstream + repo sources, not a machine's cache.
set -eu
umask 077
repo=${0:A:h:h}
src=$repo/opencode/spoken-replies
dir=${XDG_CONFIG_HOME:-$HOME/.config}/opencode
target=$dir/local-packages/spoken-replies-continuous
[[ $(uname -s) == Darwin ]] || { print -u2 "Continuous CoreAudio speech requires macOS."; exit 1; }
command -v node >/dev/null && command -v npm >/dev/null ||
  { print -u2 "Install Node.js >= 22.18.0 with npm (nvm install --lts)."; exit 1; }
node --input-type=module -e 'const [a,b] = process.versions.node.split(".").map(Number); if (a < 22 || (a === 22 && b < 18)) process.exit(1)' ||
  { print -u2 "Node.js >= 22.18.0 required."; exit 1; }
node "$src/manage.mjs" validate
if node "$src/manage.mjs" check >/dev/null 2>&1; then
  print "Spoken Replies is already in sync."
  exit 0
fi
xcrun --find swiftc >/dev/null ||
  { print -u2 "Install Apple Command Line Tools with xcode-select --install."; exit 1; }
mkdir -p "$dir/local-packages"
stage=$(mktemp -d "$dir/local-packages/.spoken-replies.XXXXXX")
backup=$stage.previous
cleanup() {
  if [[ -d $backup ]]; then
    rm -rf "$target"
    mv "$backup" "$target"
  fi
  rm -rf "$stage"
}
trap cleanup EXIT
cp "$src/package.json" "$src/package-lock.json" "$stage/"
(cd "$stage" && npm ci --omit=dev --no-audit --no-fund)
npm pack '@scotteza/opencode-spoken-replies@1.0.10' --ignore-scripts --silent --pack-destination "$stage"
archive=$stage/scotteza-opencode-spoken-replies-1.0.10.tgz
node "$src/build.mjs" build "$stage" "$archive"
rm "$archive"
swiftc -O "$stage/bin/coreaudio-player.swift" -o "$stage/bin/coreaudio-player"
node "$src/build.mjs" stamp "$stage"
[[ ! -e $target ]] || mv "$target" "$backup"
mv "$stage" "$target"
mkdir -p "$dir/plugins/spoken-replies-commands"
cp "$repo/opencode/spoken-replies-commands/"{commands.mjs,index.js,tui.js} "$dir/plugins/spoken-replies-commands/"
node "$src/manage.mjs" configure
node "$src/manage.mjs" check
rm -rf "$backup"
print "Installed macOS say with continuous speech and /tts-on, /tts-off, /tts-stop. Use /reload."
