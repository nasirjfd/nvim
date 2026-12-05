# Sol orchestrator + Luna High worker

Run `zsh opencode/install.sh`, then `opencode reload`. Select **sol-luna** in
OpenCode's agent selector. Build remains the default. Select **GPT-6.1 Sol**
in the model selector too when switching an existing session: OpenCode stores
the session model separately from the agent.

Sol handles implementation and validation, delegating research and review to
`luna-worker` (`openai/gpt-6-luna#high`). The worker cannot edit files or launch
subagents; shell commands require approval and its instructions allow only
read-only commands.

The installer preserves other JSON settings and agents. It stops if a JSONC
config exists so comments and unrelated configuration are not overwritten.
The profile in `sol-luna.json` is the shared source of truth for both machines.
