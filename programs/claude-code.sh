#!/bin/bash

status=0
# install.sh children do not inherit brew's PATH, where a fresh mac gets jq
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"

as_user() {
  if [[ $UID -eq 0 && -n "${ORIGINAL_USER:-}" && "$ORIGINAL_USER" != "root" ]]; then
    sudo -u "$ORIGINAL_USER" -H "$@"
  else
    "$@"
  fi
}

curl -fsSL https://claude.ai/install.sh | as_user bash
as_user mkdir -p "$HOME/.claude"

as_user bash "$HOME/dotfiles/dependencies/reconcile-claude-settings.bash" --prefer-dotfiles || status=1
# the apiKeyHelper follows the T3 claudeAgent mode; the post-update hook reruns this after every pull
as_user bash "$HOME/dotfiles/dependencies/reconcile-claude-api-key-helper.bash" || status=1

# ai-brain owns the links to the instructions, skills, agents, and guards in ~/.claude
if [[ -x "$HOME/.local/bin/ai-brain" ]]; then
  as_user "$HOME/.local/bin/ai-brain" generate || status=1
  # the old default model goes away only after generate set the new one
  as_user bash "$HOME/dotfiles/dependencies/reconcile-claude-settings.bash" || status=1
else
  echo "ai-brain is not installed; claude code has no ai-brain skills or guards until programs/ai-brain.sh runs" >&2
fi

# nothing reads ~/.claude/AGENTS.md; remove any stale copy
rm -f ~/.claude/AGENTS.md

exit "$status"
