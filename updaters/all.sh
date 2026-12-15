#!/bin/bash

main() {
  local script_dir ai_brain stamp minute status probe sync_status output
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  ai_brain="$HOME/.local/bin/ai-brain"
  stamp="${REPO_UPDATER_STATE_ROOT:-$HOME/dotfiles/logs/updater-state}/ledger-failure-report.stamp"
  minute="$(date +%M)"

  bash "$script_dir/update-repos.sh"
  status=$?

  [[ -e "$ai_brain" || -L "$ai_brain" ]] || return "$status"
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
