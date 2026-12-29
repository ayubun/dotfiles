#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOTFILES="$SCRIPT_DIR/../.."
REAL_DATE="$(command -v date)"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/update-ai-tools-test.XXXXXX")"
HOUR_IN_MINUTES=60
DAY_IN_MINUTES=1440
RUN_LIMIT_SECONDS=30
# The process id makes the value unique, so the test finds only its own sleeps.
STUCK_SECONDS="613.$$"
STUCK_PATTERN="^sleep 613[.]$$\$"
WAIT_LINE="codex update to 0.2.0 waits until no codex runs"

trap 'chmod -R u+w "$TEST_ROOT" 2>/dev/null || true; rm -rf "$TEST_ROOT"' EXIT

stop_stuck_programs() {
  pkill -f "$STUCK_PATTERN" || true
}

fail() {
  stop_stuck_programs
  printf 'fail: %s\n' "$1" >&2
  exit 1
}

[[ "$(id -u)" -ne 0 ]] || fail "run as a normal user: root can write to read-only directories"

# BSD date reads the seconds after -r, GNU date after -d @.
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

# The stub programs read their behavior from files of the fixture and append their calls to "$root/calls".
new_fixture() {
  local root="$TEST_ROOT/$1"

  mkdir -p "$root/dotfiles/updaters" "$root/dotfiles/programs" "$root/dotfiles/dependencies" "$root/home/.local/bin" \
    "$root/state" "$root/bin"
  cp "$DOTFILES/updaters/update-ai-tools.sh" "$root/dotfiles/updaters/"
  cp "$DOTFILES/dependencies/shared-functions.sh" "$root/dotfiles/dependencies/"
  : >"$root/calls"

  write_program "$root/bin/date" <<EOF
#!/bin/bash
if [[ "\$1" == "+%M" ]]; then
  cat "$root/minute" 2>/dev/null || echo 17
else
  exec "$REAL_DATE" "\$@"
fi
EOF
  # The real installer needs get_arch from shared-functions.sh, so the stub needs it too.
  write_program "$root/dotfiles/programs/codex.sh" <<EOF
#!/bin/bash
echo "codex.sh \$*" >>"$root/calls"
declare -F get_arch >/dev/null || { echo "get_arch is not defined" >&2; exit 1; }
[[ ! -e "$root/codex-slow" ]] || sleep 3
[[ ! -e "$root/codex-fails" ]] || { echo "cannot read the newest codex release" >&2; exit 1; }
[[ ! -e "$root/codex-waits" ]] || { echo "$WAIT_LINE"; exit 75; }
[[ ! -e "$root/codex-next" ]] || cp "$root/codex-next" "$root/codex-version"
EOF
  printf '%s\n' "$root"
}

set_claude_code() {
  local root="$1" version="$2"
  mkdir -p "$root/home/.local/share/claude/versions"
  write_program "$root/home/.local/share/claude/versions/$version" <<EOF
#!/bin/bash
[[ "\$1" == update ]] || exit 1
echo "claude \$(basename "\$0") update" >>"$root/calls"
if [[ -e "$root/claude-hangs" ]]; then
  sleep $STUCK_SECONDS &
  sleep $STUCK_SECONDS
fi
[[ ! -e "$root/claude-leaves-a-child" ]] || sleep $STUCK_SECONDS &
if [[ -e "$root/claude-fails" ]]; then
  echo "Checking for updates"
  echo "Error: release server unreachable" >&2
  echo "Try again later" >&2
  exit 1
fi
[[ ! -e "$root/claude-next" ]] || cp "\$0" "\$(dirname "\$0")/\$(cat "$root/claude-next")"
EOF
}

# An empty version makes a codex that prints no version, as a broken install does.
set_codex() {
  local root="$1" version="$2"
  echo "$version" >"$root/codex-version"
  write_program "$root/home/.local/bin/codex" <<EOF
#!/bin/bash
[[ ! -e "$root/codex-leaves-a-child" ]] || sleep $STUCK_SECONDS &
echo "codex-cli \$(cat "$root/codex-version")"
EOF
}

start_update() {
  local root="$1"
  shift
  env -i PATH="$root/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$root/home" REPO_UPDATER_STATE_ROOT="$root/state" \
    ${STEP_SECONDS:+AI_TOOLS_STEP_SECONDS="$STEP_SECONDS"} /bin/bash "$root/dotfiles/updaters/update-ai-tools.sh" "$@" \
    >"$root/output" 2>&1 &
}

# The run is in the background, so a run that does not end fails its case and cannot block the suite.
finish_update() {
  local root="$1" run="$2" start
  start="$("$REAL_DATE" +%s)"
  while kill -0 "$run" 2>/dev/null; do
    if (($("$REAL_DATE" +%s) - start >= RUN_LIMIT_SECONDS)); then
      kill "$run" 2>/dev/null || true
      fail "the run did not end in $RUN_LIMIT_SECONDS seconds"
    fi
    sleep 0.2
  done
  RUN_STATUS=0
  wait "$run" || RUN_STATUS=$?
  RUN_OUTPUT="$(cat "$root/output")"
  RUN_CALLS="$(tr '\n' ',' <"$root/calls")"
}

run_update() {
  local root="$1"
  : >"$root/calls"
  start_update "$@"
  finish_update "$root" $!
}

expect_run() {
  local label="$1" status="$2" output="$3" calls="$4"

  [[ "$RUN_STATUS" == "$status" ]] || fail "$label: expected exit $status, got $RUN_STATUS with output '$RUN_OUTPUT'"
  [[ "$RUN_OUTPUT" == "$output" ]] || fail "$label: expected output '$output', got '$RUN_OUTPUT'"
  [[ "$RUN_CALLS" == "$calls" ]] || fail "$label: expected calls '$calls', got '$RUN_CALLS'"
}

test_due_run_updates_each_tool_and_the_next_run_waits_a_day() {
  local root
  root="$(new_fixture due)"
  set_claude_code "$root" 2.0.0
  set_codex "$root" 0.1.0
  echo 2.0.1 >"$root/claude-next"
  echo 0.2.0 >"$root/codex-next"

  run_update "$root" --if-due
  expect_run "first run" 0 "claude code updated from 2.0.0 to 2.0.1
codex updated from 0.1.0 to 0.2.0" "claude 2.0.0 update,codex.sh --update,"

  rm "$root/claude-next" "$root/codex-next"
  set_age_in_minutes "$root/state/ai-tools-update.attempt" $((DAY_IN_MINUTES - 5))
  set_age_in_minutes "$root/state/ai-tools-update.done" $((DAY_IN_MINUTES - 5))
  run_update "$root" --if-due
  expect_run "almost a day later" 0 "" ""

  set_age_in_minutes "$root/state/ai-tools-update.attempt" $((DAY_IN_MINUTES + 5))
  set_age_in_minutes "$root/state/ai-tools-update.done" $((DAY_IN_MINUTES + 5))
  run_update "$root" --if-due
  expect_run "a day later" 0 "" "claude 2.0.1 update,codex.sh --update,"
}

test_run_without_the_flag_ignores_the_stamps() {
  local root
  root="$(new_fixture forced)"
  set_claude_code "$root" 2.0.0
  touch "$root/state/ai-tools-update.attempt" "$root/state/ai-tools-update.done"

  run_update "$root"
  expect_run "manual run" 0 "" "claude 2.0.0 update,"

  touch "$root/claude-fails"
  run_update "$root"
  expect_run "manual run fails after a good run" 1 "claude code update failed: Error: release server unreachable" "claude 2.0.0 update,"
  rm "$root/claude-fails"
  set_age_in_minutes "$root/state/ai-tools-update.attempt" $((HOUR_IN_MINUTES + 5))
  run_update "$root" --if-due
  expect_run "an hour after the manual run that failed" 0 "" "claude 2.0.0 update,"
}

test_first_run_makes_the_state_directory() {
  local root
  root="$(new_fixture first)"
  set_codex "$root" 0.1.0
  rmdir "$root/state"

  run_update "$root" --if-due
  expect_run "no state directory" 0 "" "codex.sh --update,"
  [[ -e "$root/state/ai-tools-update.done" ]] || fail "no state directory: the run wrote no stamp"
}

test_failed_step_is_reported_and_the_run_is_tried_again_after_an_hour() {
  local root
  root="$(new_fixture failures)"
  set_claude_code "$root" 2.0.0
  set_codex "$root" 0.1.0
  touch "$root/claude-fails"
  echo 0.2.0 >"$root/codex-next"

  run_update "$root" --if-due
  expect_run "claude code fails" 1 "claude code update failed: Error: release server unreachable
codex updated from 0.1.0 to 0.2.0" "claude 2.0.0 update,codex.sh --update,"

  run_update "$root" --if-due
  expect_run "same hour" 0 "" ""

  rm "$root/claude-fails" "$root/codex-next"
  touch "$root/codex-fails"
  set_age_in_minutes "$root/state/ai-tools-update.attempt" $((HOUR_IN_MINUTES + 5))
  run_update "$root" --if-due
  expect_run "an hour later, codex fails" 1 "codex update failed: cannot read the newest codex release" "claude 2.0.0 update,codex.sh --update,"

  rm "$root/codex-fails"
  set_age_in_minutes "$root/state/ai-tools-update.attempt" $((HOUR_IN_MINUTES + 5))
  run_update "$root" --if-due
  expect_run "an hour later, all pass" 0 "" "claude 2.0.0 update,codex.sh --update,"
  set_age_in_minutes "$root/state/ai-tools-update.attempt" $((HOUR_IN_MINUTES + 5))
  run_update "$root" --if-due
  expect_run "an hour after the run that passed" 0 "" ""
}

test_tools_that_are_not_installed_are_skipped() {
  local root
  root="$(new_fixture absent)"

  run_update "$root"
  expect_run "nothing installed" 0 "" ""
}

test_codex_update_that_waits_is_tried_again_after_an_hour() {
  local root
  root="$(new_fixture waits)"
  set_codex "$root" 0.1.0
  touch "$root/codex-waits"

  run_update "$root" --if-due
  expect_run "codex runs" 0 "$WAIT_LINE" "codex.sh --update,"
  run_update "$root" --if-due
  expect_run "same hour" 0 "" ""

  set_age_in_minutes "$root/state/ai-tools-update.attempt" $((HOUR_IN_MINUTES + 5))
  run_update "$root" --if-due
  expect_run "an hour later, codex still runs" 0 "" "codex.sh --update,"
  run_update "$root"
  expect_run "manual run, codex still runs" 0 "$WAIT_LINE" "codex.sh --update,"

  rm "$root/codex-waits"
  echo 0.2.0 >"$root/codex-next"
  set_age_in_minutes "$root/state/ai-tools-update.attempt" $((HOUR_IN_MINUTES + 5))
  run_update "$root" --if-due
  expect_run "an hour later, no codex runs" 0 "codex updated from 0.1.0 to 0.2.0" "codex.sh --update,"
}

test_codex_update_is_checked_with_the_version_that_codex_prints() {
  local root
  root="$(new_fixture versions)"
  set_codex "$root" ""

  run_update "$root"
  expect_run "no version after the update" 1 "codex update failed: $root/home/.local/bin/codex prints no version" "codex.sh --update,"

  echo 0.2.0 >"$root/codex-next"
  run_update "$root"
  expect_run "no version before the update" 0 "codex updated from a broken install to 0.2.0" "codex.sh --update,"
}

test_newest_claude_code_is_an_executable_file_with_a_version_name() {
  local root versions
  root="$(new_fixture newest)"
  versions="$root/home/.local/share/claude/versions"
  set_claude_code "$root" 2.0.0
  set_claude_code "$root" 2.0.10
  set_claude_code "$root" 2.0.9
  : >"$versions/2.0.11"
  mkdir "$versions/2.0.12"
  write_program "$versions/2.0.13.download" </dev/null

  run_update "$root"
  expect_run "partial and odd entries" 0 "" "claude 2.0.10 update,"
}

test_step_that_outlasts_its_limit_is_stopped_with_its_children() {
  local root
  root="$(new_fixture hangs)"
  set_claude_code "$root" 2.0.0
  set_codex "$root" 0.1.0
  touch "$root/claude-hangs"

  STEP_SECONDS=1 run_update "$root"
  expect_run "claude code hangs" 1 "claude code update failed: no result after 1 seconds" "claude 2.0.0 update,codex.sh --update,"
  ! pgrep -f "$STUCK_PATTERN" >/dev/null || fail "claude code hangs: a child of the stuck step is still alive"
}

test_child_that_outlives_its_step_keeps_neither_the_run_nor_its_lock() {
  local root
  root="$(new_fixture child)"
  set_claude_code "$root" 2.0.0
  touch "$root/claude-leaves-a-child"

  run_update "$root"
  expect_run "claude code leaves a child" 0 "" "claude 2.0.0 update,"
  pgrep -f "$STUCK_PATTERN" >/dev/null || fail "claude code leaves a child: the fixture left no child"

  rm "$root/claude-leaves-a-child"
  run_update "$root"
  expect_run "next run while the child lives" 0 "" "claude 2.0.0 update,"
  stop_stuck_programs

  set_codex "$root" 0.1.0
  touch "$root/codex-leaves-a-child"
  run_update "$root"
  expect_run "codex --version leaves a child" 0 "" "claude 2.0.0 update,codex.sh --update,"
  stop_stuck_programs
}

test_signal_to_the_runner_of_a_step_stops_the_step() {
  local root run runner waited=0
  root="$(new_fixture signal)"
  set_claude_code "$root" 2.0.0
  touch "$root/claude-hangs"

  start_update "$root"
  run=$!
  until pgrep -f "$STUCK_PATTERN" >/dev/null; do
    ((waited < 50)) || fail "signal: the step did not start"
    sleep 0.2
    waited=$((waited + 1))
  done
  runner="$(pgrep -f "perl .*$root/home/.local/share/claude/versions/2.0.0 update")" || fail "signal: the runner of the step is not found"
  kill -TERM "$runner"
  finish_update "$root" "$run"
  expect_run "signal" 1 "claude code update failed: stopped by signal 15" "claude 2.0.0 update,"
  ! pgrep -f "$STUCK_PATTERN" >/dev/null || fail "signal: the step is still alive"
}

test_two_runs_at_the_same_time_do_the_work_one_time() {
  local root first
  root="$(new_fixture overlap)"
  set_codex "$root" 0.1.0
  touch "$root/codex-slow"

  start_update "$root"
  first=$!
  sleep 1
  env -i PATH="$root/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$root/home" REPO_UPDATER_STATE_ROOT="$root/state" \
    /bin/bash "$root/dotfiles/updaters/update-ai-tools.sh" >"$root/second-output" 2>&1 ||
    fail "second run during the first: expected exit 0, got $?"
  [[ ! -s "$root/second-output" ]] || fail "second run during the first: it printed '$(cat "$root/second-output")'"
  finish_update "$root" "$first"
  expect_run "first run" 0 "" "codex.sh --update,"
}

test_state_that_cannot_be_written_is_reported_one_time_each_hour() {
  local root message
  root="$(new_fixture read-only)"
  set_codex "$root" 0.1.0
  chmod a-w "$root/state"
  message="ai tools update failed: cannot write to $root/state"

  run_update "$root" --if-due
  expect_run "cron run in minute 17" 0 "" ""

  echo 00 >"$root/minute"
  run_update "$root" --if-due
  expect_run "cron run in minute 00" 1 "$message" ""

  echo 17 >"$root/minute"
  run_update "$root"
  expect_run "manual run" 1 "$message" ""

  chmod u+w "$root/state"
  : >"$root/state/ai-tools-update.lock"
  chmod a-w "$root/state/ai-tools-update.lock"
  run_update "$root"
  expect_run "lock file that cannot be opened" 1 "$message" ""
}

test_due_run_updates_each_tool_and_the_next_run_waits_a_day
test_run_without_the_flag_ignores_the_stamps
test_first_run_makes_the_state_directory
test_failed_step_is_reported_and_the_run_is_tried_again_after_an_hour
test_tools_that_are_not_installed_are_skipped
test_codex_update_that_waits_is_tried_again_after_an_hour
test_codex_update_is_checked_with_the_version_that_codex_prints
test_newest_claude_code_is_an_executable_file_with_a_version_name
test_step_that_outlasts_its_limit_is_stopped_with_its_children
test_child_that_outlives_its_step_keeps_neither_the_run_nor_its_lock
test_signal_to_the_runner_of_a_step_stops_the_step
test_two_runs_at_the_same_time_do_the_work_one_time
test_state_that_cannot_be_written_is_reported_one_time_each_hour
printf 'pass: update-ai-tools.test.sh\n'
