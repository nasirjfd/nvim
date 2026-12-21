# Repository guidance

- For this repository only, validate your changes, then commit and push them to `main` before reporting the work as complete. Commit only changes belonging to the task; do not include unrelated user work. Use a short, single-line commit message without agent attribution. If validation, commit, or push fails, report the blocker rather than claiming completion. Explicit user instructions not to commit or push take precedence.
- This is a Neovim configuration, not an application with a standalone test suite. The entry point is `init.lua`; `lua/core/init.lua` loads core setup, and `lua/plugins/*.lua` are lazy.nvim plugin specs imported by `lua/core/lazy.lua`.
- Plugin versions are recorded in `lazy-lock.json`. Keep it in sync when intentionally changing plugin versions/specs; inspect lockfile changes rather than reverting them as incidental noise.
- Standing user authorization: inspect, validate, commit and push existing plugin-version updates in `lazy-lock.json` without asking again. Keep them in a separate commit from task changes; this is an exception to leaving unrelated changes uncommitted, not permission to bundle unrelated user code.
- Lua formatting is configured by `stylua.toml` (2 spaces, 100-column width, double quotes preferred). Format changed Lua with `stylua <files>` when available.
- Tests: while working run `tests/run.sh --changed` (only the specs for the files changed since HEAD, in seconds); before committing run `tests/run.sh` (every spec in parallel workers, about a minute). Add a spec in `tests/specs/` for every feature or fix; wait on real state with `h.wait(...)`, not fixed `vim.wait(ms)` sleeps. A failed wait prints the editor's screen and messages: read it before re-running. Never push a failing suite: `.githooks/pre-push` runs it. On a machine or clone where `git config core.hooksPath` is not `.githooks`, run `git config core.hooksPath .githooks` before anything else (`tests/run.sh` also does it the first time it runs). Details: `CLAUDE.md`, "Automated tests".
- For focused validation, run `nvim --headless -u ./init.lua '+qa'` to catch startup/config errors; this may bootstrap or update plugins and needs Neovim plus network access on a fresh setup. Interactive `:checkhealth` is the broader runtime diagnostic.
- `lua/core/lazy.lua` may install `tree-sitter-cli` via Cargo on startup if absent, and runs a throttled silent `lazy.sync()` once daily. Startup can therefore trigger installs/network activity.
- System dependency: GNU FriBidi (`brew install fribidi`; `libfribidi0` on Linux). `lua/core/rtl.lua` loads it through LuaJIT FFI to draw right-to-left text (Persian, Arabic, Hebrew) in visual order. On a new machine, or when `tests/specs/57_rtl_text.lua` fails with "GNU FriBidi is not installed", install it before anything else. Without it the module does nothing except a one-time message when RTL text is shown. The module is display-only (ephemeral overlays, never on the cursor line, only buffers with `buftype == ""`); never make it change the buffer, options (`conceallevel`, `guicursor`), keymaps or the cursor: an earlier version that did broke typing and search in English.
- System dependency: ImageMagick + Ghostscript (`brew install imagemagick ghostscript`). Snacks' image viewer converts a PDF opened in Neovim into an image with them; without them it shows "Image Conversion Failed" instead (the buffer is kept unmodified by `lua/plugins/snacks.lua`, spec `tests/specs/69_image_viewer_failure.lua`, so quitting does not ask to save the PDF).
- `init.lua` enables `exrc`; project-local `.nvim.lua` files may execute when opening a project. Treat them as executable configuration and inspect before enabling trust.

## Machines stay in sync (rule)

The user works on this config from more than one machine; every machine must end up with the same setup. This repo is the only channel between them, so whatever one machine has, the repo must record.

- **At the start of every session**, before other work: `git pull --ff-only`, then run `machine/check.sh`. It is report-only; fix every `FIX:` line it prints (each says how), tell the user what you changed, and re-run it until it prints `in sync`. Paths that differ per machine: `NVIM_PLUGIN_SRC`, `SUPERNOVA_VENDOR` (see the top of the script); if a checkout is not at the default path, find it, or ask the user.
- **If a pull is blocked only by unstaged `lazy-lock.json` changes on `main`**, use the freshly fetched `origin/main` and verify that `HEAD` is its ancestor. Compare the working file, `HEAD`, and `origin/main` as JSON: every plugin entry changed, added, or removed locally relative to `HEAD` must have the same value or absence upstream. Upstream may have additional changes. If the comparison proves all local changes are redundant and the index is clean, run `git restore --worktree -- lazy-lock.json` and retry `git pull --ff-only` without asking. For any other pull blocker, or if the retry fails, preserve local work and stop and ask. Do not stash, reset, or discard other changes to make a pull succeed.
- **Whenever you set something up outside the repo** (install a tool, a Homebrew package or cask, change a file under `~/.config` or `~/Library`, `defaults write`, a project's `.nvim.lua`/`.ignore`, a database, a minimum app version, anything else another machine would also need), in the same turn:
  1. put the file or the steps in the repo (the config itself, `herdr/`, `local-projects/`, `ghostty/`, or a section here),
  2. add a check for it to `machine/check.sh` (expected state + a `FIX:` line saying how to get there),
  3. commit and push.
  Something only written in chat, or only done on one machine, is lost for the other one.
- **Removing something** works the same way: remove it here, and leave a check (and a short section like "gtab is retired" below) so the other machine's agent removes it too.
- **Plugins**: `lazy-lock.json` is the truth. Restore with `NVIM_CONFIG_TESTS=1 nvim --headless '+Lazy! restore' +qa`; without `NVIM_CONFIG_TESTS=1` the daily auto-sync starts in the same process, races the restore and can leave clones half checked out (it happened with kulala.nvim). The plugin source repo (`multi-repo-code-diff`) is pulled like this repo.
- When the two machines disagree (the check reports a local file newer than the repo's copy), the newer side wins only after you have looked at the diff; if it is not clear which is newer, ask the user.

## Claude Code file links

Ctrl+click on a file path in Claude Code (inside herdr) opens it in the Neovim pane of the same herdr tab, like the OpenCode plugin (`claude-links/`, see its README); relative paths are found under Claude's directory. Install or update with `zsh claude-links/install.sh`: a `claude()` function in `~/.zshrc`, the herdr plugin `local.nvim-links` (`claude-links/herdr-plugin`, the Ctrl+click link handler) and `~/Applications/NvimOpenLink.app` (only the `nvimopen://` scheme; no default apps change). Re-run it after switching Node versions; `machine/check.sh` reports when it is missing or stale. Shells started before the function existed need `exec zsh`.

## OpenCode agents

OpenCode speech and clickable file links are also managed here. On each machine,
run `zsh opencode/sync.sh` whenever `machine/check.sh` reports the TTS or
file-link integration missing/outdated. It switches Spoken Replies to macOS
`say`, replaces the old package and its private Kokoro cache, installs the slash
commands, removes the incompatible V1 TTS registration, and installs the Neovim
click adapter. It preserves agents, models, credentials
and unrelated settings. See `opencode/README.md` for prerequisites, `/reload`,
the `nvim` pane label, and first-use local-session confirmation. Do not copy
another machine's binary, package-cache symlinks, voice/model caches or credentials.

In `~/.config/opencode/opencode.json` (or `$XDG_CONFIG_HOME/opencode/opencode.json`), rename the `agents` key `sol-orchestrator` to `sol-deepseek` if present, and keep the primary agent's existing definition and the `deepseek-worker` subagent unchanged. If both keys already exist, compare their definitions before removing the old key.

Install the Sol–Luna profile on the default Build agent with `zsh opencode/install.sh`. The source of truth is `opencode/sol-luna.json`: Sol (`openai/gpt-6.1-sol`) orchestrates and can edit outside the workspace, while the read-only Luna worker (`openai/gpt-6-luna#high`) researches and reviews. Preserve unrelated settings and any existing DeepSeek agents; do not create a DeepSeek profile on machines that do not have one. See `opencode/README.md` for switching an existing session to Build.

## gtab is retired (removed 2026-11-23): clean it up on every machine

herdr (`herdr/`) replaces gtab. The include `config-file = ".../.config/gtab/ghostty-shortcut.conf"` (with its `# gtab managed include` comment) was removed from `ghostty/config`; never add it back. On a machine where gtab is still around, when you start working there, tell the user and remove it:

- Ghostty configs outside this repo (`~/.config/ghostty/config`, a `config.ghostty` that is not the symlink to `ghostty/config`, `~/Library/Application Support/com.mitchellh.ghostty/config`): delete any gtab include line. If gtab wrote it back into `ghostty/config`, delete it there too and commit.
- gtab itself: find how it was installed (`command -v gtab`, `brew list | grep -i gtab`, `~/Library/LaunchAgents/*gtab*`) and uninstall it the same way, then remove `~/.config/gtab`. Ask the user first if anything there looks like their own data rather than gtab's generated files.
- Reload Ghostty (Cmd+Shift+,) afterwards.

## Related projects and real-project testing

- GitLab merge request review (`m` in Source Control) uses the official GitLab CLI >= 1.135.0 (`brew install glab`, or `brew upgrade glab`). Sign in through the picker's token action on each machine: a persistent guide automatically opens the host's personal access token page with name and `api` scope prefilled; choose an expiry, create/copy the token, then Enter opens Neovim's native masked `inputsecret` prompt. No OAuth application or localhost callback is needed. The token goes only through stdin to `glab auth login --stdin --use-keyring`, with `GLAB_USE_KEYRING=true` to force keyring storage or an error (the flag alone can fall back to plaintext). The flow then persists the host's nonsecret `use_keyring=true` setting and verifies `GET /user` before reloading MRs. Never commit tokens, read them back for debugging, set a Git credential helper, or post/approve/merge merely to test sign-in. Do not use Snacks input for tokens: it records input history. Each machine signs in independently; credential environment overrides must be removed before guided sign-in.

- Reports of Git conflicts, missing changes, or broken merge UI in Supernova are requests to fix the Neovim/Git-pane tooling, not to resolve application conflicts. Never edit, stage, commit, merge, abort, reset, or otherwise change Supernova repositories for these tasks unless the user explicitly asks for that project operation. Use read-only inspection for real-project validation and isolated repositories for tests that need file changes or conflicts.
- Requests to change the Git pane may require edits in the separate source repository `~/Can/Develop/nvim/multi-repo-code-diff` (`https://github.com/nasirjfd/multi-repo-code-diff`). Read that repository's own agent guidance before editing it. Do not confuse it with Lazy's installed copy at `~/.local/share/nvim/lazy/multi-repo-code-diff`; make source changes in the source checkout, not the installed copy.
- For changes to that fork: validate, commit and push the source changes; update the installed plugin through Lazy (`:Lazy update multi-repo-code-diff`); verify the installed commit and test in Neovim; then commit and push this config repository's updated `lazy-lock.json` and any related config changes before reporting completion. Do not include unrelated work or force-push. Report any blocker instead of claiming completion.
- In testing/performance discussions, "the project" means `~/Can/Develop/php/supernova-env-dev/vendor` (on the current machine, `/Users/nasirjd/Can/Develop/php/supernova-env-dev/vendor`), not the plugin source or a temporary fixture.
- Normally use focused automated tests. When the user explicitly asks to "test on the project" or reports slowness/a problem "on the project", also reproduce and validate in that real working directory. Inspect its `.nvim.lua` before executing/trusting it; do not modify project files or run destructive operations merely to test the editor.
- These paths describe this machine's layout. On another machine, locate the corresponding checkouts; if unavailable, ask for their locations rather than silently substituting temporary fixtures. Guidance is repository-scoped, not a global rule for unrelated projects.
