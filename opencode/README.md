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
