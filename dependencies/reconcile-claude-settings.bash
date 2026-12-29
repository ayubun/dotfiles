#!/bin/bash

# Merges the dotfiles settings into ~/.claude/settings.json, which Claude Code writes itself, so it stays a regular file.
# By default a local value wins and only missing keys are added. --prefer-dotfiles lets the dotfiles value win.

set -uo pipefail

settings="$HOME/.claude/settings.json"
source_settings="$HOME/dotfiles/configs/claude/settings.json"
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"
[[ -d "$HOME/.claude" && -f "$source_settings" ]] || exit 0

fail() {
  printf 'reconcile-claude-settings: %s\n' "$1" >&2
  exit 1
}

# an old install linked the file into dotfiles; any other link belongs to the machine, so its target is updated
if [[ -L "$settings" ]]; then
  target="$(realpath "$settings")" || fail "the settings link leads nowhere; it is unchanged"
  [[ "$target" == "$(realpath "$HOME/dotfiles" 2>/dev/null)/"* ]] || settings="$target"
fi
command -v jq >/dev/null || fail "jq is required to update $settings"
order='.[1] * .[0]'
[[ "${1:-}" == --prefer-dotfiles ]] && order='.[0] * .[1]'
current='{}'
if [[ -s "$settings" ]]; then
  current="$(jq -c . "$settings")" || fail "$settings is not valid JSON; it is unchanged"
fi
merged="$(jq -s "$order" <(printf '%s' "$current") "$source_settings")" || fail "cannot merge $source_settings"
# the dotfiles set this model before ai-brain set the default, and a saved model outranks that default
merged="$(jq 'if .model == "opus[1m]" and (.env.ANTHROPIC_DEFAULT_MODEL? // false) then del(.model) else . end' <<<"$merged")" || fail "cannot update $settings"
[[ -n "$merged" ]] || fail "the merge of $settings gave no settings; it is unchanged"
[[ ! -L "$settings" && -s "$settings" && "$(jq -cS . <<<"$merged")" == "$(jq -cS . <<<"$current")" ]] && exit 0

tmp="$(mktemp "${settings}.XXXXXX")" || exit 1
# an existing regular file keeps its owner and mode; a new file starts at 600
[[ -f "$settings" && ! -L "$settings" ]] && cp -p "$settings" "$tmp"
if printf '%s\n' "$merged" >"$tmp" && mv -f "$tmp" "$settings"; then
  exit 0
fi
rm -f "$tmp"
fail "failed to write $settings"
