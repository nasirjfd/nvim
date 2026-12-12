#!/usr/bin/env bash
# Fast automated checks of this configuration. Usage: tests/run.sh [--changed|--serial|--jobs N] [name filter]
cd "$(dirname "$0")/.." || exit 2
# Every clone refuses a failing push (.githooks/pre-push): switch it on the first time the tests run here.
if [ -d .git ] && [ "$(git config core.hooksPath)" != ".githooks" ]; then
  git config core.hooksPath .githooks && echo "tests/run.sh: enabled the pre-push test gate (git config core.hooksPath .githooks)"
fi
# Keep the workers below interactive work in priority, including background pre-push runs.
renice -n 20 $$ >/dev/null 2>&1
# Keep an owner outside Neovim: crashed/interrupted workers cannot run Lua cleanups.
exec python3 tests/supervise.py nvim --headless --noplugin -u NONE -i NONE -l tests/run.lua "$@"
