# Sol orchestrator + Luna High worker

## Sync speech and file-link clicks on another Mac

After pulling this repo, run `machine/check.sh` and fix its reports. For speech
and file links together, run **`zsh opencode/sync.sh`**, then `/reload` in
OpenCode. Agents syncing this repo must do this when the check reports either
integration missing or outdated. This command does not change models, agents,
credentials, unrelated plugins or other settings.

Prerequisites: OpenCode >= 2.5.1, Node.js >= 22.18.0 with npm
(`nvm install --lts`), Apple Command Line Tools (`xcode-select --install`),
and the repo's existing herdr/Neovim setup. Continuous playback is macOS-only;
the installer reports an error on other systems, not a silent fallback.

The speech installer fetches the hash-pinned Spoken Replies **1.0.10** archive
for its UI and server entry points only, applies `spoken-replies/build.mjs`,
and compiles `coreaudio-player.swift` locally. It preserves the upstream MIT
license. The npm lockfile installs only UI dependencies, not the upstream
speech engine. The staged upgrade replaces the old local package, including
the Kokoro model inside it. It does not touch external/shared model caches.
No compiled binary, `node_modules`, account data or credentials are committed.

One CoreAudio stream schedules audio and pauses continuously, with three
segments prepared ahead and a 30-second idle release. Shared playback options
are in `spoken-replies/options.json`. Speech uses macOS `say` and needs no
first-use model download. **Choose voice** lists the Mac's voices and can
preview them; old Kokoro voice selections fall back to the system voice.
Voice, speed and enabled-state UI choices remain per-machine. Speed `1×`
uses 175 words per minute; Ctrl+F6 slows it down and Ctrl+F7 speeds it up.
F5 replays from history, F6 toggles speech on or off, and F7 replays the latest
reply. F8 pauses or resumes from the same point without clearing queued audio.
Ctrl+F9 opens the voice menu. `/tts-on` and `/tts-off` still enable or disable
speech; `/tts-stop` clears playback without disabling it. Old Kokoro-specific
model, cache and helper launch options
do not control the macOS backend.

On `/reload`, the speech UI waits briefly for the server's voice-state RPC
registration before registering its controls. A temporary reload-time RPC
failure must not silently remove the F-key shortcuts.

`machine/check.sh` verifies the installed sources, patch, dependency lock,
native build fingerprint, shared options and command adapter, and flags any
remaining model dependencies inside the local package. To update,
change the repo source and rerun `sync.sh`; do not edit installed copies.
Installers refuse JSONC rather than deleting comments: merge the documented
plugin entry/options by hand when a machine uses JSONC. JSONC remains a blocker
for automated installation/checking; an agent must report it and handle that
machine's manual setup separately, never overwrite it or claim it is in sync.

The equivalent server plugin registration is:

```json
{
  "plugins": [{
    "package": "./local-packages/spoken-replies-continuous",
    "options": {
      "normalPauseMs": 100,
      "sentencePauseMs": 50,
      "streamFlushChars": 80,
      "trimSilenceThreshold": 0
    }
  }]
}
```

Merge this entry into the existing plugin list; do not replace the entire config.

### Agent profile (separate from speech/file-link sync)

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

## Failed V1 TTS plugin is retired

`@semirhuduti/opencode-tts-voice` 0.6.0 exports V1 `server`/`tui`
definitions, which OpenCode V2 rejects before initialization. Remove its global
registration on every machine with `zsh opencode/remove-retired-tts.sh`, then
`/reload` if needed. The script preserves unrelated settings and plugins and
refuses to overwrite JSONC. `machine/check.sh` detects remaining registrations.
The compatible Spoken Replies replacement above is installed by `sync.sh`.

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
