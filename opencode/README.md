# Sol orchestrator + Luna High worker

Run `zsh opencode/install.sh`. The default **Build** agent uses the Sol–Luna
profile. In an existing session, select **Build** if another agent is active.
OpenCode stores the session model separately, so switching agents doesn't
change the model. Use `/reload` in OpenCode if needed.

Sol handles implementation and validation, delegating research and review to
`luna-worker` (`openai/gpt-6-luna#high`). Build can edit outside the workspace
without an external-directory approval prompt, subject to filesystem access and
any hard-deny policies. The worker cannot edit files or launch subagents; shell
commands require approval and its instructions allow only read-only commands.

The installer preserves other JSON settings and agents. It stops if a JSONC
config exists so comments and unrelated configuration are not overwritten.
The profile in `sol-luna.json` is the shared source of truth for both machines.

## Click file links to open Neovim

Run `zsh opencode/install-nvim.sh`, then `/reload` in OpenCode. No custom build,
dependencies or server plugin is needed. The click adapter is verified against
OpenCode 2.5.1's OpenTUI renderer; it uses the internal `sendMouseEvent` dispatch
boundary because the public plugin API has no link-opening hook. An incompatible
renderer reports an error instead of silently reverting to a shortcut.

- Label the Neovim pane **`nvim`** in the **same herdr tab** as OpenCode.
- **Click the file link in any response.** It opens that file at the referenced
  line in Neovim and focuses its pane. No shortcut or reference picker is registered.
  **HTTP/HTTPS links keep their normal browser behavior**, untouched.
  On first use per session, confirm that the session runs on this computer.
  Cancel for remote servers: their paths must not be interpreted as local files.
- Clickable relative/absolute paths and `file://` links with `:line[:column]` or
  `#Lline[-Lend]` are supported. Plain inline code without an actual hyperlink
  remains normal selectable text. Short paths are searched with fd under the
  session directory, respecting ignore rules; only ambiguous paths need a picker.
  Only existing files inside the session directory are opened.
- Hovering, dragging to select, right-clicks, and modified clicks are left alone.
  Plugin reload/disable restores the original mouse dispatcher.
- The plugin **never types into a terminal**, opens another Neovim or chooses a
  differently labeled pane. Missing/duplicate labels, disconnected sockets,
  missing files and a busy Neovim produce an actionable error.

`core.herdr-open` publishes the current Neovim socket in an owner-only temporary
registry keyed by herdr socket and pane ID. New Neovim instances register at
startup. In an already-running Neovim, run:

```vim
:lua require("core.herdr-open").setup()
```

Opening a reference preserves modified buffers and uses a normal editing window
instead of replacing the Git/HTTP/sidebar panes. This integration is local-only:
remote-workspace sessions are rejected; other connections require explicit
local-filesystem confirmation (the public API cannot prove server locality).
`machine/check.sh` checks the installed plugin copies. Tests:
`node --test opencode/nvim-references/references.test.mjs` and
`tests/run.sh "OpenCode Neovim"` (Node.js >= 22.18.0; `nvm install --lts`).
