#!/bin/zsh
# Claude Code file links -> Neovim in herdr. Builds ~/Applications/NvimOpenLink.app, which handles only the
# private nvimopen:// scheme (no file type or browser defaults change), and adds a `claude` function to
# ~/.zshrc that runs claude through claude-nvim.py. Re-run after pulling changes or switching Node versions.
set -e
D=${0:A:h}
APP=~/Applications/NvimOpenLink.app
NODE=$(command -v node) || { echo "node not found (nvm install --lts)" >&2; exit 1; }
src=$(mktemp -d)/NvimOpenLink.applescript
sed -e "s|__NODE__|$NODE|" -e "s|__SCRIPT__|$D/open-in-nvim.mjs|" "$D/NvimOpenLink.applescript" > "$src"
mkdir -p ~/Applications
rm -rf "$APP"
osacompile -o "$APP" "$src"
rm -rf "${src:h}"
P="$APP/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string dev.local.nvimopenlink "$P"
plutil -replace CFBundleName -string NvimOpenLink "$P"
plutil -replace LSUIElement -bool true "$P"
plutil -remove CFBundleDocumentTypes "$P" 2>/dev/null || true
plutil -replace CFBundleURLTypes -json '[{"CFBundleURLName":"Neovim file link","CFBundleURLSchemes":["nvimopen"]}]' "$P"
codesign --force --sign - "$APP" 2>/dev/null
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"

RC=~/.zshrc
if ! grep -q 'claude-links/claude-nvim.py' "$RC"; then
  cat >> "$RC" <<RCEOF

# Claude Code: file paths become Cmd+click links that open in the herdr Neovim ($D/README.md)
claude() { "$D/claude-nvim.py" "\$@" }
RCEOF
fi
echo "Installed. Open a new shell (or: source ~/.zshrc), then start claude."
