#!/bin/bash

set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
root="$(mktemp -d "${TMPDIR:-/tmp}/claude-code-test.XXXXXX")"
trap 'rm -rf "$root"' EXIT
helper='zsh ${HOME}/dotfiles/dependencies/claude-api-key.zsh'

fail() {
  printf 'fail: %s\n' "$1" >&2
  exit 1
}

setup_case() {
  home="$(mktemp -d "$root/home.XXXXXX")"
  mkdir -p "$home/ai-brain/adapters/claude" "$home/dotfiles/dependencies" "$home/.local/bin" "$home/.claude" "$home/stubs"
  cat >"$home/ai-brain/adapters/claude/settings.json" <<'JSON'
{"statusLine":{"type":"command","command":"bash ${HOME}/ai-brain/adapters/claude/statusline-command.sh"},"env":{"BASH_MAX_TIMEOUT_MS":"21600000"}}
JSON
  cp "$repo/dependencies/reconcile-claude-api-key-helper.bash" "$repo/dependencies/reconcile-claude-settings.bash" "$home/dotfiles/dependencies/"
  printf '#!/bin/bash\nexit 0\n' >"$home/stubs/curl"
  printf '#!/bin/bash\n[[ "$*" == generate ]] && { touch "$HOME/generated"; exit 0; }\n[[ "$*" == "secrets provider-mode claudeAgent" ]] || exit 99\nprintf "%%s\\n" "$STUB_MODE"\n' >"$home/.local/bin/ai-brain"
  chmod +x "$home/stubs/curl" "$home/.local/bin/ai-brain"
  printf "export ANTHROPIC_API_KEY='fixture-not-a-key'\n" >"$home/.zshenv"
  jq -n --arg helper "$helper" '{apiKeyHelper:$helper,theme:"dark"}' >"$home/.claude/settings.json"
}

run_program() {
  local program
  program="$(<"$repo/programs/claude-code.sh")"
  program="${program//\$UID/\$TEST_UID}"
  env -i HOME="$home" TEST_UID=1000 STUB_MODE="$1" PATH="$home/stubs:/usr/bin:/bin" /bin/bash -c "$program" \
    >"$home/output" 2>&1 || fail "claude-code.sh failed: $(<"$home/output")"
}

test_subscription_mode_drops_the_helper_and_merges_the_shared_settings() {
  setup_case
  run_program subscription
  local settings="$home/.claude/settings.json"
  [[ "$(jq -r '.apiKeyHelper // "none"' "$settings")" == none ]] || fail "subscription mode kept the helper"
  [[ "$(jq -r .theme "$settings")" == dark ]] || fail "a local setting was lost"
  [[ "$(jq -r .statusLine.command "$settings")" == "$(jq -r .statusLine.command "$home/ai-brain/adapters/claude/settings.json")" ]] ||
    fail "the shared settings were not merged"
  [[ -e "$home/generated" ]] || fail "the installer did not link the ai-brain files"
}

test_the_updater_adds_missing_settings_and_keeps_local_values() {
  setup_case
  local settings="$home/.claude/settings.json" before
  printf '{"model":"mine","env":{"A":"b"}}\n' >"$settings"
  chmod 640 "$settings"
  env -i HOME="$home" PATH=/usr/bin:/bin /bin/bash "$repo/dependencies/reconcile-claude-settings.bash" || fail "the settings merge failed"
  [[ "$(jq -r .model "$settings")" == mine && "$(jq -r .env.A "$settings")" == b ]] || fail "a local value was replaced"
  [[ "$(jq -r .env.BASH_MAX_TIMEOUT_MS "$settings")" == 21600000 ]] || fail "a missing setting was not added"
  [[ "$(stat -c %a "$settings" 2>/dev/null || stat -f %Lp "$settings")" == 640 ]] || fail "the file mode changed"
  before="$(stat -c '%i' "$settings" 2>/dev/null || stat -f '%i' "$settings")"
  env -i HOME="$home" PATH=/usr/bin:/bin /bin/bash "$repo/dependencies/reconcile-claude-settings.bash" || fail "the second merge failed"
  [[ "$(stat -c '%i' "$settings" 2>/dev/null || stat -f '%i' "$settings")" == "$before" ]] || fail "an unchanged file was rewritten"
}

test_the_old_default_model_goes_away_once_ai_brain_sets_one() {
  setup_case
  local settings="$home/.claude/settings.json"
  printf '{"model":"opus[1m]"}\n' >"$settings"
  env -i HOME="$home" PATH=/usr/bin:/bin /bin/bash "$repo/dependencies/reconcile-claude-settings.bash" || fail "the settings merge failed"
  [[ "$(jq -r .model "$settings")" == "opus[1m]" ]] || fail "the model was removed without a new default"
  printf '{"model":"opus[1m]","env":{"ANTHROPIC_DEFAULT_MODEL":"x"}}\n' >"$settings"
  env -i HOME="$home" PATH=/usr/bin:/bin /bin/bash "$repo/dependencies/reconcile-claude-settings.bash" || fail "the settings merge failed"
  [[ "$(jq -r '.model // "none"' "$settings")" == none ]] || fail "the old model still outranks the default"
  printf '{"model":"opus[1m]","theme":"dark","env":[]}\n' >"$settings"
  env -i HOME="$home" PATH=/usr/bin:/bin /bin/bash "$repo/dependencies/reconcile-claude-settings.bash" || true
  [[ "$(jq -r .theme "$settings")" == dark ]] || fail "an invalid env lost the settings"
}

test_a_dangling_link_into_dotfiles_becomes_a_file() {
  setup_case
  local settings="$home/.claude/settings.json"
  ln -sf "$home/dotfiles/configs/claude/settings.json" "$settings"
  env -i HOME="$home" PATH=/usr/bin:/bin /bin/bash "$repo/dependencies/reconcile-claude-settings.bash" || fail "the settings merge failed on a dangling link"
  [[ ! -L "$settings" && "$(jq -r .env.BASH_MAX_TIMEOUT_MS "$settings")" == 21600000 ]] || fail "the dangling link was not replaced"
}

test_the_old_status_line_path_moves_to_ai_brain() {
  setup_case
  local settings="$home/.claude/settings.json"
  printf '%s\n' '{"statusLine":{"type":"command","command":"bash ${HOME}/dotfiles/configs/claude/statusline-command.sh","padding":1}}' >"$settings"
  env -i HOME="$home" PATH=/usr/bin:/bin /bin/bash "$repo/dependencies/reconcile-claude-settings.bash" || fail "the settings merge failed"
  [[ "$(jq -r .statusLine.command "$settings")" == *'/ai-brain/adapters/claude/statusline-command.sh' ]] || fail "the old status line path stayed"
  [[ "$(jq -r .statusLine.padding "$settings")" == 1 ]] || fail "a local status line key was lost"
  printf '{"statusLine":{"type":"command","command":"mine"}}\n' >"$settings"
  env -i HOME="$home" PATH=/usr/bin:/bin /bin/bash "$repo/dependencies/reconcile-claude-settings.bash" || fail "the settings merge failed"
  [[ "$(jq -r .statusLine.command "$settings")" == mine ]] || fail "a custom status line was replaced"
  printf '{"statusLine":"odd"}\n' >"$settings"
  env -i HOME="$home" PATH=/usr/bin:/bin /bin/bash "$repo/dependencies/reconcile-claude-settings.bash" || fail "a status line without a command stopped the merge"
}

test_api_key_mode_keeps_the_helper() {
  setup_case
  run_program api-key
  [[ "$(jq -r '.apiKeyHelper // "none"' "$home/.claude/settings.json")" == "$helper" ]] || fail "api-key mode dropped the helper"
}

test_a_linked_settings_file_is_updated_through_the_link() {
  setup_case
  local settings="$home/.claude/settings.json" script
  rm "$settings"
  printf '{"model":"mine"}\n' >"$home/shared.json"
  ln -s "$home/shared.json" "$settings"
  for script in reconcile-claude-settings reconcile-claude-api-key-helper; do
    env -i HOME="$home" STUB_MODE=subscription PATH=/usr/bin:/bin /bin/bash "$repo/dependencies/$script.bash" || fail "$script failed on a link"
    [[ -L "$settings" ]] || fail "$script replaced the link"
  done
  [[ "$(jq -r '.model + .env.BASH_MAX_TIMEOUT_MS + "|" + .env.ANTHROPIC_API_KEY' "$home/shared.json")" == "mine21600000|" ]] || fail "the target was not updated"
}

test_a_relative_link_into_dotfiles_becomes_a_file() {
  setup_case
  mv "$home/dotfiles" "$home/checkout"
  ln -s "$home/checkout" "$home/dotfiles"
  local settings="$home/.claude/settings.json" source="$home/dotfiles/configs/claude/settings.json" script before
  mkdir -p "${source%/*}"
  printf '{"theme":"dark"}\n' >"$source"
  before="$(<"$source")"
  for script in reconcile-claude-settings reconcile-claude-api-key-helper; do
    ln -sf ../dotfiles/configs/claude/settings.json "$settings"
    env -i HOME="$home" STUB_MODE=subscription PATH=/usr/bin:/bin /bin/bash "$repo/dependencies/$script.bash" || fail "$script failed on a dotfiles link"
    [[ "$(<"$source")" == "$before" ]] || fail "$script changed the dotfiles settings"
    [[ ! -L "$settings" ]] || fail "$script kept the dotfiles link"
  done
}

if [[ $# -gt 0 ]]; then
  "$1"
  exit
fi

test_subscription_mode_drops_the_helper_and_merges_the_shared_settings
test_the_old_default_model_goes_away_once_ai_brain_sets_one
test_a_dangling_link_into_dotfiles_becomes_a_file
test_the_old_status_line_path_moves_to_ai_brain
test_api_key_mode_keeps_the_helper
test_the_updater_adds_missing_settings_and_keeps_local_values
test_a_linked_settings_file_is_updated_through_the_link
test_a_relative_link_into_dotfiles_becomes_a_file
printf 'ok: 8 tests passed\n'
