#!/bin/bash

# Moves Claude Code and the Codex CLI to their newest release; with --if-due it does this one time a day, and each hour after a run that failed or waits.

set -uo pipefail

dotfiles="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
state_root="${REPO_UPDATER_STATE_ROOT:-$dotfiles/logs/updater-state}"
attempt_stamp="$state_root/ai-tools-update.attempt"
done_stamp="$state_root/ai-tools-update.done"
# A file, not a pipe, so that a child that outlives its step cannot keep this run open.
step_output="$state_root/ai-tools-update.output"
wait_report="$state_root/ai-tools-update.waits"
step_seconds="${AI_TOOLS_STEP_SECONDS:-1800}"
if_due=false
work_waits=false
# Cron gives a short PATH, and Claude Code warns when its own directory is not in it.
export PATH="$HOME/.local/bin:$PATH"

younger_than() {
  [[ -n "$(find "$1" -mmin "-$2" 2>/dev/null)" ]]
}

# The kernel frees this lock when the run ends. Exit 75 means that another run has it, and 74 that the file cannot be opened.
locked() {
  /usr/bin/perl -e 'use Fcntl ":flock"; $^F = 255; open(my $file, ">>", shift) or exit 74; flock($file, LOCK_EX | LOCK_NB) or exit 75; exec @ARGV or exit 1' "$@"
}

# Runs a command in its own process group and without the lock of this run. Ends the group at the limit (exit 124), and when a signal stops this run.
bounded() {
  /usr/bin/perl -e '
    use POSIX ();
    my $limit = shift;
    my $pid = fork() // exit 1;
    if (!$pid) {
      setpgrp(0, 0);
      POSIX::close($_) for 3 .. 255;
      exec @ARGV or exit 127;
    }
    setpgrp($pid, $pid);
    my $late = 0;
    $SIG{ALRM} = sub { $late = 1; kill "TERM", -$pid; sleep 5; kill "KILL", -$pid };
    $SIG{INT} = $SIG{TERM} = $SIG{HUP} = sub { kill "TERM", -$pid; $SIG{$_[0]} = "DEFAULT"; kill $_[0], $$ };
    alarm $limit;
    waitpid($pid, 0);
    exit($late ? 124 : $? & 127 ? 128 + ($? & 127) : $? >> 8);
  ' "$@"
}

run_step() {
  bounded "$step_seconds" "$@" >"$step_output" 2>&1 </dev/null
}

# The first line that starts with "error" says more than the last line of a long output.
print_failure() {
  local label="$1" status="$2" reason
  if [[ "$status" -eq 124 ]]; then
    reason="no result after $step_seconds seconds"
  elif [[ "$status" -gt 128 && "$status" -le 192 ]]; then
    reason="stopped by signal $((status - 128))"
  else
    reason="$(grep -m 1 -i '^error' "$step_output" 2>/dev/null || tail -n 1 "$step_output" 2>/dev/null)"
  fi
  echo "$label failed: ${reason:-no output}"
}

# Nothing limits the runs without the state files, so cron does no work and reports this one time each hour.
report_unwritable_state() {
  ! $if_due || [[ "$(date +%M)" == 00 ]] || return 0
  echo "ai tools update failed: cannot write to $state_root"
  return 1
}

newest_claude_code() {
  local file
  for file in "$HOME/.local/share/claude/versions"/*; do
    if [[ -f "$file" && -x "$file" && "${file##*/}" =~ ^[0-9]+(\.[0-9]+)+$ ]]; then
      printf '%s\n' "${file##*/}"
    fi
  done | sort -V | tail -n 1
}

update_claude_code() {
  local before after status=0
  before="$(newest_claude_code)"
  [[ -n "$before" ]] || return 0
  run_step "$HOME/.local/share/claude/versions/$before" update || status=$?
  if [[ "$status" -ne 0 ]]; then
    print_failure "claude code update" "$status"
    return 1
  fi
  after="$(newest_claude_code)"
  [[ "$after" == "$before" ]] || echo "claude code updated from $before to $after"
}

codex_version() {
  bounded 30 "$HOME/.local/bin/codex" --version >"$step_output" 2>/dev/null </dev/null
  awk '{print $2; exit}' "$step_output"
}

update_codex() {
  local before after status=0
  [[ -e "$HOME/.local/bin/codex" ]] || return 0
  before="$(codex_version)"
  # programs/codex.sh uses the functions that install.sh exports.
  run_step bash -c 'source "$1/dependencies/shared-functions.sh" && exec bash "$1/programs/codex.sh" --update' _ "$dotfiles" || status=$?
  if [[ "$status" -eq 75 ]]; then
    work_waits=true
    # codex.sh printed why the update waits. Cron reports that one time for each release.
    if ! $if_due || ! cmp -s "$step_output" "$wait_report"; then
      cat "$step_output"
      cp "$step_output" "$wait_report"
    fi
    return 0
  elif [[ "$status" -ne 0 ]]; then
    print_failure "codex update" "$status"
    return 1
  fi
  after="$(codex_version)"
  if [[ -z "$after" ]]; then
    echo "codex update failed: $HOME/.local/bin/codex prints no version"
    return 1
  fi
  [[ "$after" == "$before" ]] || echo "codex updated from ${before:-a broken install} to $after"
}

main() {
  local status=0
  if $if_due; then
    ! younger_than "$attempt_stamp" 60 || return 0
    ! younger_than "$done_stamp" 1440 || return 0
  fi
  if ! touch "$attempt_stamp" 2>/dev/null; then
    report_unwritable_state
    return $?
  fi
  # A new attempt ends the day of the last good run, so that a failure is tried again after an hour.
  rm -f "$done_stamp"
  update_claude_code || status=1
  update_codex || status=1
  # Only a run in which nothing failed and nothing waits counts for the day.
  [[ "$status" -ne 0 ]] || $work_waits || touch "$done_stamp"
  return "$status"
}

if [[ "${1:-}" == --locked ]]; then
  [[ "${2:-}" != --if-due ]] || if_due=true
  main
  exit $?
fi
[[ "${1:-}" != --if-due ]] || if_due=true
mkdir -p "$state_root" 2>/dev/null
locked "$state_root/ai-tools-update.lock" "$BASH" "${BASH_SOURCE[0]}" --locked "$@"
status=$?
case "$status" in
  75) exit 0 ;;
  74) report_unwritable_state; exit $? ;;
  *) exit "$status" ;;
esac
