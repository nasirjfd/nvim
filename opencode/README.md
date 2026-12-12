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

## Open response references in Neovim

Run `zsh opencode/install-nvim.sh`, then `/reload` in OpenCode. No custom build,
dependencies or server plugin is needed (OpenCode 2.5.1+ TUI plugin API).

- Label the Neovim pane **`nvim`** in the **same herdr tab** as OpenCode.
- Press **Ctrl+X, then O** (the default leader followed by `o`), or run **`/nvim`**.
  Choose a file reference from the latest assistant text response, then Enter.
  On first use per session, confirm that the session runs on this computer.
  Cancel for remote servers: their paths must not be interpreted as local files.
- Override `local.nvim-references.open` in `keybinds` in global `cli.json` to
  change the shortcut. It is also in Ctrl+P as **Open response reference in Neovim**.
- Paths with `:line[:column]` or `#Lline[-Lend]`, Markdown links and inline code
  are supported. Short paths are searched with fd under the session directory,
  respecting project ignore rules; ambiguous matches get a second picker.
  Only existing files inside the session directory are opened; URLs are ignored.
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
