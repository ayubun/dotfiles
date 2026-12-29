#!/bin/bash

# Usage: all.test.sh [path of an ai-brain binary that has the ledger command, with or without the cap command]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ALL_SH="$SCRIPT_DIR/../all.sh"
REAL_AI_BRAIN="${1:-}"
REAL_DATE="$(command -v date)"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/updater-all-test.XXXXXX")"

trap 'chmod -R u+w "$TEST_ROOT" 2>/dev/null || true; rm -rf "$TEST_ROOT"' EXIT

STAMP="ledger-failure-report.stamp"
CAP_STAMP="cap-import-failure-report.stamp"
UPDATE_ONLY="update-repos,"
PROBE_ONLY="${UPDATE_ONLY}ai-brain ledger --help,"
PROBE_AND_SYNC="${PROBE_ONLY}ai-brain ledger sync --if-due,"
CAP_PROBE="ai-brain cap --help,"
CAP_PROBE_AND_IMPORT="${CAP_PROBE}ai-brain cap import --if-due,"
IMPORTED="cap import: projects=0 imported=1 syncs=0"
IMPORT_ERROR="Error: t3 request failed: no server
  cause: no network"
IMPORT_REPORT="<time> cap import failed (exit 1): Error: t3 request failed: no server
<time>   cause: no network"
PUSHED="ledger: pushed abc1234 for test"
COST_WARNING="ledger: cost rows skipped: the pi sessions cannot be read"
SYNC_ERROR="Error: ledger: could not fetch ledger
  cause: no network"
SYNC_REPORT="<time> ledger sync failed (exit 1): Error: ledger: could not fetch ledger
<time>   cause: no network"

fail() {
  printf 'fail: %s\n' "$1" >&2
  exit 1
}

[[ "$(id -u)" -ne 0 ]] || fail "run as a normal user: root can write to read-only files"

# UTC, because a local hour can repeat. BSD date reads the seconds after -r, GNU date after -d @.
set_age_in_minutes() {
  local then
  then=$(($("$REAL_DATE" +%s) - $2 * 60))
  TZ=UTC0 touch -t "$(TZ=UTC0 "$REAL_DATE" -r "$then" +%Y%m%d%H%M.%S 2>/dev/null ||
    TZ=UTC0 "$REAL_DATE" -d "@$then" +%Y%m%d%H%M.%S)" "$1"
}

write_program() {
  cat >"$1"
  chmod 755 "$1"
}

new_fixture() {
  local root="$TEST_ROOT/$1"

  mkdir -p "$root/updaters" "$root/programs" "$root/home/.local/bin" "$root/state" "$root/bin"
  printf '#!/bin/bash\nexit 0\n' >"$root/programs/pi.sh"
  printf '#!/bin/bash\nexit 0\n' >"$root/updaters/update-ai-tools.sh"
  cp "$ALL_SH" "$root/updaters/all.sh"
  write_program "$root/bin/date" <<EOF
#!/bin/bash
if [[ "\$1" == "+%M" ]]; then
  cat "$root/minute" 2>/dev/null || printf '%s\n' "\$FAKE_MINUTE"
else
  exec "$REAL_DATE" "\$@"
fi
EOF
  set_update_repos "$root" 0
  printf '%s\n' "$root"
}

set_update_repos() {
  cat >"$1/updaters/update-repos.sh" <<EOF
#!/bin/bash
echo update-repos >>"$1/calls"
exit $2
EOF
}

write_ai_brain_with_cap() {
  {
    cat <<EOF
#!/bin/bash
if [[ "\$*" == "secrets sync --if-login-changed" ]]; then
  echo call >>"$1/login-calls"
  cat "$1/login-output" 2>/dev/null
  exit "\$(cat "$1/login-status" 2>/dev/null || echo 0)"
fi
echo "ai-brain \$*" >>"$1/calls"
EOF
    cat
  } | write_program "$1/home/.local/bin/ai-brain"
}

# A binary from before the cap command, so the cases of the ledger step do not change.
write_ai_brain() {
  {
    cat <<'EOF'
if [[ "$1" == cap ]]; then
  echo "error: unrecognized subcommand 'cap'" >&2
  exit 2
fi
EOF
    cat
  } | write_ai_brain_with_cap "$1"
}

set_ai_brain() {
  local root="$1" kind="$2"
  local bin="$root/home/.local/bin/ai-brain"

  rm -f "$bin"
  case "$kind" in
    missing) ;;
    link-to-nothing) ln -s "$root/nowhere" "$bin" ;;
    no-execute-bit) printf '#!/bin/bash\nexit 0\n' >"$bin" ;;
    not-a-program) printf 'not a program\n' | write_program "$bin" ;;
    real) write_program "$bin" <"$REAL_AI_BRAIN" ;;
    not-due) write_ai_brain "$root" </dev/null ;;
    older)
      write_ai_brain "$root" <<'EOF'
echo "error: unrecognized subcommand 'ledger'" >&2
exit 2
EOF
      ;;
    pushed)
      write_ai_brain "$root" <<EOF
[[ "\$2" == "--help" ]] && exit 0
echo "$PUSHED"
EOF
      ;;
    pushed-with-cost-warning)
      write_ai_brain "$root" <<EOF
[[ "\$2" == "--help" ]] && exit 0
echo "$COST_WARNING" >&2
echo "$PUSHED"
EOF
      ;;
    fails)
      write_ai_brain "$root" <<EOF
[[ "\$2" == "--help" ]] && exit 0
echo "$SYNC_ERROR" >&2
exit 1
EOF
      ;;
    killed)
      write_ai_brain "$root" <<'EOF'
kill -KILL $$
EOF
      ;;
    killed-in-sync)
      write_ai_brain "$root" <<'EOF'
[[ "$2" == "--help" ]] && exit 0
kill -KILL $$
EOF
      ;;
    cap-not-due) write_ai_brain_with_cap "$root" </dev/null ;;
    cap-imported)
      write_ai_brain_with_cap "$root" <<EOF
[[ "\$2" == "--help" ]] && exit 0
[[ "\$1" == cap ]] && echo "$IMPORTED"
exit 0
EOF
      ;;
    cap-fails)
      write_ai_brain_with_cap "$root" <<EOF
[[ "\$2" == "--help" || "\$1" != cap ]] && exit 0
echo "$IMPORT_ERROR" >&2
exit 1
EOF
      ;;
    cap-killed)
      write_ai_brain_with_cap "$root" <<'EOF'
[[ "$1" == cap ]] && kill -KILL $$
exit 0
EOF
      ;;
    cap-killed-in-import)
      write_ai_brain_with_cap "$root" <<'EOF'
[[ "$2" == "--help" || "$1" != cap ]] && exit 0
kill -KILL $$
EOF
      ;;
    *) fail "unknown kind of ai-brain: $kind" ;;
  esac
}

# An empty third argument runs the script without REPO_UPDATER_STATE_ROOT, as cron does.
run_all() {
  local root="$1" minute="${2:-17}" state_root="${3-$1/state}"
  local -a environment=(PATH="$root/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$root/home" FAKE_MINUTE="$minute")

  [[ -z "$state_root" ]] || environment+=(REPO_UPDATER_STATE_ROOT="$state_root")
  : >"$root/calls"
  RUN_STATUS=0
  RUN_OUTPUT="$(env -i "${environment[@]}" /bin/bash "$root/updaters/all.sh" 2>&1)" || RUN_STATUS=$?
  RUN_OUTPUT="$(printf '%s\n' "$RUN_OUTPUT" | sed -E 's/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z /<time> /')"
  RUN_CALLS="$(tr '\n' ',' <"$root/calls")"
}

expect_run() {
  local label="$1" status="$2" output="$3" calls="$4"

  [[ "$RUN_STATUS" == "$status" ]] || fail "$label: expected exit $status, got $RUN_STATUS"
  [[ "$RUN_OUTPUT" == "$output" ]] || fail "$label: expected output '$output', got '$RUN_OUTPUT'"
  [[ "$RUN_CALLS" == "$calls" ]] || fail "$label: expected calls '$calls', got '$RUN_CALLS'"
}

test_ledger_step_needs_a_binary_with_the_ledger_command() {
  local root
  root="$(new_fixture no-ledger-command)"

  set_ai_brain "$root" missing
  run_all "$root"
  expect_run "no binary" 0 "" "$UPDATE_ONLY"

  set_ai_brain "$root" older
  run_all "$root"
  expect_run "older binary" 0 "" "$PROBE_ONLY$CAP_PROBE"
}

test_claude_login_step_reports_changes_and_repeating_failures() {
  local root
  root="$(new_fixture claude-login)"
  set_ai_brain "$root" not-due

  run_all "$root"
  expect_run "no login change" 0 "" "$PROBE_AND_SYNC$CAP_PROBE"
  [[ "$(wc -l <"$root/login-calls" | tr -d ' ')" == 1 ]] || fail "the login step must run one time"

  echo "t3: updated claudeAgent (subscription)" >"$root/login-output"
  run_all "$root"
  expect_run "login change" 0 "<time> t3: updated claudeAgent (subscription)" "$PROBE_AND_SYNC$CAP_PROBE"

  echo "no answer" >"$root/login-output"
  echo 1 >"$root/login-status"
  run_all "$root"
  expect_run "login failure" 1 "<time> claude login sync failed (exit 1): no answer" "$PROBE_AND_SYNC$CAP_PROBE"
  run_all "$root"
  expect_run "second login failure in the hour" 1 "" "$PROBE_AND_SYNC$CAP_PROBE"

  echo 101 >"$root/login-status"
  set_age_in_minutes "$root/state/claude-login-failure-report.stamp" 65
  run_all "$root"
  expect_run "login crash" 1 "<time> claude login sync failed (exit 101): no answer" "$PROBE_AND_SYNC$CAP_PROBE"

  echo 2 >"$root/login-status"
  run_all "$root"
  expect_run "older binary without the flag" 0 "" "$PROBE_AND_SYNC$CAP_PROBE"
}

test_sync_output_is_written_with_a_time() {
  local root
  root="$(new_fixture sync-output)"

  set_ai_brain "$root" not-due
  run_all "$root"
  expect_run "sync not due" 0 "" "$PROBE_AND_SYNC$CAP_PROBE"

  set_ai_brain "$root" pushed
  run_all "$root"
  expect_run "sync pushed" 0 "<time> $PUSHED" "$PROBE_AND_SYNC$CAP_PROBE"

  set_ai_brain "$root" pushed-with-cost-warning
  run_all "$root"
  expect_run "sync pushed with a cost warning" 0 "<time> $COST_WARNING
<time> $PUSHED" "$PROBE_AND_SYNC$CAP_PROBE"
}

test_repeating_sync_failure_is_reported_one_time_each_hour() {
  local root
  root="$(new_fixture sync-fails)"

  set_ai_brain "$root" not-due
  run_all "$root"
  [[ -n "$(find "$root/state/$STAMP" -mmin +60)" ]] || fail "a new stamp must be older than one hour"

  set_ai_brain "$root" fails
  run_all "$root"
  expect_run "first sync failure" 1 "$SYNC_REPORT" "$PROBE_AND_SYNC"
  run_all "$root"
  expect_run "second sync failure in the hour" 1 "" "$PROBE_AND_SYNC"

  set_age_in_minutes "$root/state/$STAMP" 55
  run_all "$root"
  expect_run "sync failure 55 minutes after a report" 1 "" "$PROBE_AND_SYNC"
  [[ -n "$(find "$root/state/$STAMP" -mmin +50)" ]] || fail "a report that is not written must not update the stamp"

  set_age_in_minutes "$root/state/$STAMP" 65
  run_all "$root"
  expect_run "sync failure 65 minutes after a report" 1 "$SYNC_REPORT" "$PROBE_AND_SYNC"
}

test_stamp_is_in_the_state_directory_of_the_updater_by_default() {
  local root default_state
  root="$(new_fixture default-state)"
  default_state="$root/home/dotfiles/logs/updater-state"
  mkdir -p "$default_state"

  set_ai_brain "$root" fails
  run_all "$root" 17 ""
  expect_run "sync failure with the default state directory" 1 "$SYNC_REPORT" "$PROBE_AND_SYNC"
  [[ -e "$default_state/$STAMP" ]] || fail "the stamp must be in the default state directory"
  run_all "$root" 17 ""
  expect_run "second sync failure with the default state directory" 1 "" "$PROBE_AND_SYNC"
}

expect_one_report_for_a_binary_that_cannot_run() {
  local kind="$1" status="$2" calls="$3" root
  root="$(new_fixture "cannot-run-$kind")"
  set_ai_brain "$root" "$kind"

  run_all "$root"
  expect_run "$kind" 1 "<time> ai-brain cannot run (exit $status)" "$calls"
  run_all "$root"
  expect_run "$kind, second run in the hour" 1 "" "$calls"
}

test_binary_that_cannot_run_is_reported_one_time_each_hour() {
  expect_one_report_for_a_binary_that_cannot_run not-a-program 127 "$UPDATE_ONLY"
  expect_one_report_for_a_binary_that_cannot_run no-execute-bit 126 "$UPDATE_ONLY"
  expect_one_report_for_a_binary_that_cannot_run link-to-nothing 127 "$UPDATE_ONLY"
  expect_one_report_for_a_binary_that_cannot_run killed 137 "$PROBE_ONLY"
}

test_killed_sync_is_reported_with_its_exit_status() {
  local root
  root="$(new_fixture sync-killed)"
  set_ai_brain "$root" killed-in-sync

  run_all "$root"
  expect_run "killed sync" 1 "<time> ledger sync failed (exit 137)" "$PROBE_AND_SYNC"
  run_all "$root"
  expect_run "killed sync, second run in the hour" 1 "" "$PROBE_AND_SYNC"
}

test_update_repos_status_is_kept() {
  local root
  root="$(new_fixture update-repos-status)"
  set_update_repos "$root" 3

  set_ai_brain "$root" missing
  run_all "$root"
  expect_run "update-repos fails, no binary" 3 "" "$UPDATE_ONLY"

  set_ai_brain "$root" pushed
  run_all "$root"
  expect_run "update-repos fails, sync pushed" 3 "<time> $PUSHED" "$PROBE_AND_SYNC$CAP_PROBE"

  set_ai_brain "$root" fails
  run_all "$root"
  expect_run "update-repos fails, sync fails" 1 "$SYNC_REPORT" "$PROBE_AND_SYNC"
}

expect_ledger_step_only_at_minute_00() {
  local label="$1" root="$2"
  set_ai_brain "$root" fails

  run_all "$root" 17
  expect_run "$label, minute 17" 0 "" "$UPDATE_ONLY"
  run_all "$root" 00
  expect_run "$label, minute 00" 1 "$SYNC_REPORT" "$PROBE_AND_SYNC"
  run_all "$root" 00
  expect_run "$label, minute 00 of the next hour" 1 "$SYNC_REPORT" "$PROBE_AND_SYNC"
  run_all "$root" 01
  expect_run "$label, minute 01" 0 "" "$UPDATE_ONLY"
}

test_without_a_usable_stamp_only_minute_00_does_the_ledger_step() {
  local root

  root="$(new_fixture no-state-directory)"
  rm -rf "$root/state"
  expect_ledger_step_only_at_minute_00 "no state directory" "$root"
  set_ai_brain "$root" not-a-program
  run_all "$root" 17
  expect_run "no state directory, binary cannot run, minute 17" 0 "" "$UPDATE_ONLY"
  run_all "$root" 00
  expect_run "no state directory, binary cannot run, minute 00" 1 "<time> ai-brain cannot run (exit 127)" "$UPDATE_ONLY"
  set_ai_brain "$root" pushed
  run_all "$root" 17
  expect_run "no state directory, sync would push, minute 17" 0 "" "$UPDATE_ONLY"
  run_all "$root" 00
  expect_run "no state directory, sync pushed, minute 00" 0 "<time> $PUSHED" "$PROBE_AND_SYNC$CAP_PROBE"
  set_update_repos "$root" 3
  run_all "$root" 17
  expect_run "no state directory, update-repos fails, minute 17" 3 "" "$UPDATE_ONLY"

  root="$(new_fixture read-only-state-directory)"
  chmod 555 "$root/state"
  expect_ledger_step_only_at_minute_00 "read-only state directory" "$root"

  root="$(new_fixture read-only-recent-stamp)"
  : >"$root/state/$STAMP"
  chmod 444 "$root/state/$STAMP"
  expect_ledger_step_only_at_minute_00 "read-only recent stamp" "$root"

  root="$(new_fixture read-only-old-stamp)"
  touch -t 202001010000 "$root/state/$STAMP"
  chmod 444 "$root/state/$STAMP"
  expect_ledger_step_only_at_minute_00 "read-only old stamp" "$root"
}

test_cap_import_runs_after_the_ledger_step() {
  local root
  root="$(new_fixture cap-import)"

  set_ai_brain "$root" cap-not-due
  run_all "$root"
  expect_run "import not due" 0 "" "$PROBE_AND_SYNC$CAP_PROBE_AND_IMPORT"

  set_ai_brain "$root" cap-imported
  run_all "$root"
  expect_run "import done" 0 "<time> $IMPORTED" "$PROBE_AND_SYNC$CAP_PROBE_AND_IMPORT"

  set_update_repos "$root" 3
  run_all "$root"
  expect_run "update-repos fails, import done" 3 "<time> $IMPORTED" "$PROBE_AND_SYNC$CAP_PROBE_AND_IMPORT"

  set_ai_brain "$root" fails
  run_all "$root"
  expect_run "sync fails, no import" 1 "$SYNC_REPORT" "$PROBE_AND_SYNC"
}

test_repeating_cap_import_failure_is_reported_one_time_each_hour() {
  local root
  root="$(new_fixture cap-import-fails)"
  set_ai_brain "$root" cap-fails

  run_all "$root"
  expect_run "first import failure" 1 "$IMPORT_REPORT" "$PROBE_AND_SYNC$CAP_PROBE_AND_IMPORT"
  [[ -n "$(find "$root/state/$STAMP" -mmin +60)" ]] || fail "an import report must not update the stamp of the ledger step"
  run_all "$root"
  expect_run "second import failure in the hour" 1 "" "$PROBE_AND_SYNC$CAP_PROBE_AND_IMPORT"

  set_age_in_minutes "$root/state/$CAP_STAMP" 55
  run_all "$root"
  expect_run "import failure 55 minutes after a report" 1 "" "$PROBE_AND_SYNC$CAP_PROBE_AND_IMPORT"

  set_age_in_minutes "$root/state/$CAP_STAMP" 65
  run_all "$root"
  expect_run "import failure 65 minutes after a report" 1 "$IMPORT_REPORT" "$PROBE_AND_SYNC$CAP_PROBE_AND_IMPORT"
}

test_killed_cap_command_is_reported_with_its_exit_status() {
  local root
  root="$(new_fixture cap-killed)"

  set_ai_brain "$root" cap-killed
  run_all "$root"
  expect_run "killed cap probe" 1 "<time> ai-brain cap cannot run (exit 137)" "$PROBE_AND_SYNC$CAP_PROBE"
  run_all "$root"
  expect_run "killed cap probe, second run in the hour" 1 "" "$PROBE_AND_SYNC$CAP_PROBE"

  root="$(new_fixture cap-killed-in-import)"
  set_ai_brain "$root" cap-killed-in-import
  run_all "$root"
  expect_run "killed import" 1 "<time> cap import failed (exit 137)" "$PROBE_AND_SYNC$CAP_PROBE_AND_IMPORT"
}

# The stamp of the ledger step is usable here, so the ledger step runs in each minute.
expect_cap_import_only_at_minute_00() {
  local label="$1" root="$2"
  set_ai_brain "$root" cap-fails

  run_all "$root" 17
  expect_run "$label, minute 17" 0 "" "$PROBE_AND_SYNC"
  run_all "$root" 00
  expect_run "$label, minute 00" 1 "$IMPORT_REPORT" "$PROBE_AND_SYNC$CAP_PROBE_AND_IMPORT"
  run_all "$root" 00
  expect_run "$label, minute 00 of the next hour" 1 "$IMPORT_REPORT" "$PROBE_AND_SYNC$CAP_PROBE_AND_IMPORT"
  run_all "$root" 01
  expect_run "$label, minute 01" 0 "" "$PROBE_AND_SYNC"
}

test_without_a_usable_stamp_only_minute_00_does_the_cap_import() {
  local root
  root="$(new_fixture cap-no-state-directory)"
  rm -rf "$root/state"
  set_ai_brain "$root" cap-fails

  run_all "$root" 17
  expect_run "no state directory, import fails, minute 17" 0 "" "$UPDATE_ONLY"
  run_all "$root" 00
  expect_run "no state directory, import fails, minute 00" 1 "$IMPORT_REPORT" "$PROBE_AND_SYNC$CAP_PROBE_AND_IMPORT"
  run_all "$root" 00
  expect_run "no state directory, import fails, minute 00 of the next hour" 1 "$IMPORT_REPORT" "$PROBE_AND_SYNC$CAP_PROBE_AND_IMPORT"

  root="$(new_fixture cap-read-only-recent-stamp)"
  : >"$root/state/$CAP_STAMP"
  chmod 444 "$root/state/$CAP_STAMP"
  expect_cap_import_only_at_minute_00 "read-only recent cap stamp" "$root"

  root="$(new_fixture cap-read-only-old-stamp)"
  touch -t 202001010000 "$root/state/$CAP_STAMP"
  chmod 444 "$root/state/$CAP_STAMP"
  expect_cap_import_only_at_minute_00 "read-only old cap stamp" "$root"
}

set_update_repos_that_ends_in_minute() {
  cat >"$1/updaters/update-repos.sh" <<EOF
#!/bin/bash
echo update-repos >>"$1/calls"
echo "$2" >"$1/minute"
EOF
}

test_minute_of_the_run_is_read_before_update_repos_runs() {
  local root
  root="$(new_fixture minute-changes)"
  rm -rf "$root/state"
  set_ai_brain "$root" fails

  echo 00 >"$root/minute"
  set_update_repos_that_ends_in_minute "$root" 01
  run_all "$root"
  expect_run "run of minute 00 that ends in minute 01" 1 "$SYNC_REPORT" "$PROBE_AND_SYNC"

  echo 59 >"$root/minute"
  set_update_repos_that_ends_in_minute "$root" 00
  run_all "$root"
  expect_run "run of minute 59 that ends in minute 00" 0 "" "$UPDATE_ONLY"
}

test_replaced_script_does_not_run_its_new_content() {
  local root
  root="$(new_fixture replaced)"
  # The new file is longer than the old one, so a shell that reads on gets new commands.
  cat >"$root/updaters/update-repos.sh" <<EOF
#!/bin/bash
for _ in {1..400}; do
  echo "echo replaced content ran"
done >"$root/updaters/all.sh"
EOF

  run_all "$root"
  [[ "$RUN_STATUS" == 0 && -z "$RUN_OUTPUT" ]] ||
    fail "replaced script: expected exit 0 and no output, got exit $RUN_STATUS and '$RUN_OUTPUT'"
}

expect_reported_sync_failure() {
  [[ "$RUN_STATUS" == 1 && "$RUN_OUTPUT" == "<time> ledger sync failed (exit 1): "* ]] ||
    fail "$1: expected a reported sync failure, got exit $RUN_STATUS and '$RUN_OUTPUT'"
  ! grep -qv '^<time> ' <<<"$RUN_OUTPUT" || fail "$1: each line of a report starts with the time, got '$RUN_OUTPUT'"
}

test_real_binary_behaves_as_the_stubs_do() {
  local root
  "$REAL_AI_BRAIN" ledger --help >/dev/null 2>&1 || fail "$REAL_AI_BRAIN has no ledger command"

  root="$(new_fixture real-state-not-writable)"
  set_ai_brain "$root" real
  mkdir "$root/home/.local/state"
  chmod 555 "$root/home/.local/state"
  run_all "$root"
  expect_reported_sync_failure "real binary, its state cannot be written"
  run_all "$root"
  expect_run "real binary, its state cannot be written, second run in the hour" 1 "" "$UPDATE_ONLY"

  root="$(new_fixture real-not-due)"
  set_ai_brain "$root" real
  run_all "$root"
  expect_reported_sync_failure "real binary, no ai-brain repository"
  run_all "$root"
  expect_run "real binary, attempt less than one hour old" 0 "" "$UPDATE_ONLY"

  root="$(new_fixture real-no-usable-stamp)"
  set_ai_brain "$root" real
  rm -rf "$root/state"
  run_all "$root" 17
  expect_run "real binary, no usable stamp, minute 17" 0 "" "$UPDATE_ONLY"
  # A sync that the run of minute 17 started would make this run not due and quiet.
  run_all "$root" 00
  expect_reported_sync_failure "real binary, no usable stamp, minute 00"
}

test_pi_update_failure_is_reported_and_later_steps_run() {
  local root
  root="$(new_fixture pi-update)"
  set_ai_brain "$root" cap-not-due
  cat >"$root/programs/pi.sh" <<EOF
#!/bin/bash
echo "pi.sh \$*" >>"$root/calls"
echo "pi update failed" >&2
exit 1
EOF
  run_all "$root" 17
  expect_run "pi update fails" 1 "<time> pi update failed" "${UPDATE_ONLY}pi.sh --update,${PROBE_AND_SYNC#"$UPDATE_ONLY"}${CAP_PROBE_AND_IMPORT}"
}

set_ai_tools_update() {
  cat >"$1/updaters/update-ai-tools.sh" <<EOF
#!/bin/bash
echo "update-ai-tools.sh \$*" >>"$1/calls"
echo "codex updated from 0.1.0 to 0.2.0"
echo "claude code update failed: no network" >&2
exit $2
EOF
}

test_ai_tools_update_runs_after_the_other_steps_also_when_they_stop_early() {
  local root tools_output tools_call
  root="$(new_fixture ai-tools-update)"
  tools_output="<time> codex updated from 0.1.0 to 0.2.0
<time> claude code update failed: no network"
  tools_call="update-ai-tools.sh --if-due,"

  set_ai_brain "$root" cap-not-due
  set_ai_tools_update "$root" 1
  run_all "$root" 17
  expect_run "tool update fails" 1 "$tools_output" "$PROBE_AND_SYNC$CAP_PROBE_AND_IMPORT$tools_call"

  set_ai_tools_update "$root" 0
  run_all "$root" 17
  expect_run "tool update passes" 0 "$tools_output" "$PROBE_AND_SYNC$CAP_PROBE_AND_IMPORT$tools_call"

  set_ai_brain "$root" fails
  run_all "$root" 17
  expect_run "ledger sync fails first" 1 "$SYNC_REPORT
$tools_output" "$PROBE_AND_SYNC$tools_call"

  set_ai_brain "$root" missing
  run_all "$root" 17
  expect_run "no ai-brain binary" 0 "$tools_output" "$UPDATE_ONLY$tools_call"
}

test_ledger_step_needs_a_binary_with_the_ledger_command
test_pi_update_failure_is_reported_and_later_steps_run
test_ai_tools_update_runs_after_the_other_steps_also_when_they_stop_early
test_claude_login_step_reports_changes_and_repeating_failures
test_sync_output_is_written_with_a_time
test_repeating_sync_failure_is_reported_one_time_each_hour
test_stamp_is_in_the_state_directory_of_the_updater_by_default
test_binary_that_cannot_run_is_reported_one_time_each_hour
test_killed_sync_is_reported_with_its_exit_status
test_update_repos_status_is_kept
test_cap_import_runs_after_the_ledger_step
test_repeating_cap_import_failure_is_reported_one_time_each_hour
test_killed_cap_command_is_reported_with_its_exit_status
test_without_a_usable_stamp_only_minute_00_does_the_cap_import
test_without_a_usable_stamp_only_minute_00_does_the_ledger_step
test_minute_of_the_run_is_read_before_update_repos_runs
test_replaced_script_does_not_run_its_new_content
if [[ -n "$REAL_AI_BRAIN" ]]; then
  test_real_binary_behaves_as_the_stubs_do
else
  printf 'skipped: the cases with a real ai-brain binary (give its path as the first argument)\n'
fi

printf 'ok\n'
