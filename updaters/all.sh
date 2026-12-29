#!/bin/bash

run_minute_steps() {
  local script_dir ai_brain stamp cap_stamp minute status probe sync_status cap_status output login_stamp login_status
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  ai_brain="$HOME/.local/bin/ai-brain"
  stamp="${REPO_UPDATER_STATE_ROOT:-$HOME/dotfiles/logs/updater-state}/ledger-failure-report.stamp"
  cap_stamp="${REPO_UPDATER_STATE_ROOT:-$HOME/dotfiles/logs/updater-state}/cap-import-failure-report.stamp"
  minute="$(date +%M)"

  bash "$script_dir/update-repos.sh"
  status=$?
  output="$(bash "$script_dir/../programs/pi.sh" --update 2>&1 </dev/null)" || status=1
  [[ -z "$output" ]] || print_with_time "$output"

  [[ -e "$ai_brain" || -L "$ai_brain" ]] || return "$status"
  # A claude login or logout changes no repository, so this step finds it. An older ai-brain binary exits with 2, and the ledger step reports a binary that cannot start.
  login_stamp="${REPO_UPDATER_STATE_ROOT:-$HOME/dotfiles/logs/updater-state}/claude-login-failure-report.stamp"
  stamp_is_usable "$login_stamp" || login_stamp=""
  output="$({ "$ai_brain" secrets sync --if-login-changed; } 2>&1 </dev/null)"
  login_status=$?
  case "$login_status" in
    0) [[ -z "$output" ]] || print_with_time "$output" ;;
    2 | 126 | 127) ;;
    *)
      status=1
      report_ledger_failure "$login_stamp" "claude login sync failed (exit $login_status)${output:+: $output}"
      ;;
  esac
  # Without a usable stamp, only the cron run of minute 00 does the ledger step, and it reports each failure.
  if ! stamp_is_usable "$stamp"; then
    [[ "$minute" == 00 ]] || return "$status"
    stamp=""
  fi
  # The braces put the message that bash prints for a killed binary inside the redirect.
  { "$ai_brain" ledger --help; } >/dev/null 2>&1
  probe=$?
  case "$probe" in
    0)
      output="$("$ai_brain" ledger sync --if-due 2>&1)"
      sync_status=$?
      if [[ "$sync_status" -ne 0 ]]; then
        report_ledger_failure "$stamp" "ledger sync failed (exit $sync_status)${output:+: $output}"
        return 1
      fi
      [[ -z "$output" ]] || print_with_time "$output"
      ;;
    # An older ai-brain binary exits with 2 for the unknown ledger command.
    2) ;;
    *)
      report_ledger_failure "$stamp" "ai-brain cannot run (exit $probe)"
      return 1
      ;;
  esac
  # Without a usable stamp, only the cron run of minute 00 does the cap import, and it reports each failure.
  if ! stamp_is_usable "$cap_stamp"; then
    [[ "$minute" == 00 ]] || return "$status"
    cap_stamp=""
  fi
  { "$ai_brain" cap --help; } >/dev/null 2>&1
  probe=$?
  case "$probe" in
    0)
      output="$("$ai_brain" cap import --if-due 2>&1)"
      cap_status=$?
      if [[ "$cap_status" -ne 0 ]]; then
        report_ledger_failure "$cap_stamp" "cap import failed (exit $cap_status)${output:+: $output}"
        return 1
      fi
      [[ -z "$output" ]] || print_with_time "$output"
      ;;
    # An older ai-brain binary exits with 2 for the unknown cap command.
    2) ;;
    *)
      report_ledger_failure "$cap_stamp" "ai-brain cap cannot run (exit $probe)"
      return 1
      ;;
  esac
  return "$status"
}

main() {
  local script_dir status=0 output
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

  run_minute_steps || status=$?
  # A tool update can take minutes, so it comes after the steps that are due each minute.
  output="$(bash "$script_dir/update-ai-tools.sh" --if-due 2>&1 </dev/null)" || status=1
  [[ -z "$output" ]] || print_with_time "$output"
  return "$status"
}

# A new stamp gets an old time, so that it does not count as a report.
stamp_is_usable() {
  [[ -w "$1" ]] || { [[ ! -e "$1" ]] && touch -t 200001010000 "$1" 2>/dev/null; }
}

# The cron log has no rotation, so a failure that repeats is written about one time each hour.
report_ledger_failure() {
  if [[ -n "$1" ]]; then
    find "$1" -mmin -60 2>/dev/null | grep -q . && return 0
    { : >"$1"; } 2>/dev/null
  fi
  print_with_time "$2" >&2
}

# A pipe needs no temporary file. A here-string can need one.
print_with_time() {
  local now line
  now="$(date -u +%FT%TZ)"
  printf '%s\n' "$1" | while IFS= read -r line; do
    printf '%s %s\n' "$now" "$line"
  done
}

# Bash parses this line before update-repos.sh can replace the file.
main; exit $?
