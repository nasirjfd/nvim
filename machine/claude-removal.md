# Personal Claude cleanup

Claude apps and personal state were removed at the user's request. Project
instructions, source code, and other AI tools are preserved.

On another Mac, quit Claude, Claude Code, and the code editors first, then:

1. Uninstall any Homebrew/npm-managed Claude installation with its package manager.
   Remove `/Applications/Claude.app` if installed manually.
2. Uninstall `anthropic.claude-code` using the editor's extension manager, for each
   editor/profile where installed (for VS Code: `code --uninstall-extension anthropic.claude-code`).
3. Run `zsh machine/remove-claude.sh --apply` to delete the known personal state
   paths. This is irreversible, including local conversation history.
4. Remove the Keychain generic-password services `Claude Safe Storage`,
   `Claude Code-credentials`, and `Claude Code-write-check` using
   `security delete-generic-password -s '<service>'`. Check for additional
   Claude-named items without revealing passwords. Missing items are normal.
5. Confirm `/Applications/Claude.app` is absent. Check `command -v claude`,
   the editor's extensions, running processes, and
   `zsh machine/remove-claude.sh --check`. Inspect custom `CLAUDE_CONFIG_DIR`
   locations and Claude-only environment settings if configured.

The script also clears Claude-specific keys from editor state databases and
their editor-created backups, preserving other extensions' keys. Keep editors
closed during cleanup so they cannot rewrite cached state.

The machine check reports known personal state, apps, or the CLI reappearing;
it never automatically deletes anything. An intentional reinstall is allowed:
update that check when choosing to keep Claude again.

This is an application reset, not forensic erasure or account deletion.
Backups, APFS snapshots, OS logs, browser/account records, shell history, and
shared package caches may still contain traces. User-created artifacts (for
example `~/Claude`) and project-local `.claude`/`CLAUDE.md` are not deleted.
Signing into the same account can restore server-side identity/history.
