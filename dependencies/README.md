# Dependencies Directory

This directory contains essential setup scripts that **must** be run before other installation scripts can function properly. Dependencies are automatically executed by both `install.sh` and `with-deps` to ensure a consistent, properly configured environment.

`reconcile-pi-links.bash` links the pi adapter settings, models, and extensions into the agent directory and keeps machine-local additions.

`reconcile-claude-api-key-helper.bash` adds the Claude Code `apiKeyHelper` to `~/.claude/settings.json` while `ai-brain secrets provider-mode claudeAgent` prints `api-key` and removes it for `subscription`. `ai-brain secrets sync` runs it too. In `subscription` mode it also sets an empty `ANTHROPIC_API_KEY` in the settings, which hides the key that the login shell exports.

`reconcile-claude-settings.bash` adds the missing keys of `~/ai-brain/adapters/claude/settings.json` to `~/.claude/settings.json`. A local value wins, except in `programs/claude-code.sh`, which passes `--prefer-shared`. The default model is not in that file: `ai-brain generate` sets it from the `strong` tier.

`configs/claude/bin/claude` starts the newest native Claude Code build. `.zshenv` and `.zshrc` put it first on `PATH`, ahead of the discord wrapper, which starts an old build and repoints `~/.local/bin/claude`.

`sync-codex-auth.zsh` logs codex in with `OPENAI_API_KEY`, except while `ai-brain secrets provider-mode codex` prints `subscription`; then it leaves the ChatGPT login in place. It runs after a key change, and after `codex logout`.
