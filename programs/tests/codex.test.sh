#!/bin/bash

set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
root="$(mktemp -d "${TMPDIR:-/tmp}/codex-test.XXXXXX")"
trap 'rm -rf "$root"' EXIT
WAIT_STATUS=75
CHILD_SECONDS=15

fail() {
  printf 'fail: %s\n' "$1" >&2
  exit 1
}

write_program() {
  cat >"$1"
  chmod 755 "$1"
}

# The stub curl answers the release lookup with "$home/latest" and builds each release archive from the version in its URL.
setup_case() {
  home="$(mktemp -d "$root/home.XXXXXX")"
  mkdir -p "$home/stubs" "$home/.local/bin"
  : >"$home/calls"
  echo 0.2.0 >"$home/latest"
  echo 1 >"$home/pgrep-status"
  echo Linux >"$home/platform"

  write_program "$home/stubs/curl" <<EOF
#!/bin/bash
for url in "\$@"; do :; done
if [[ "\$1" == -fsSI ]]; then
  echo lookup >>"$home/calls"
  [[ ! -e "$home/offline" ]] || { echo "curl: (6) Could not resolve host: github.com" >&2; exit 6; }
  printf 'HTTP/2 302\r\nlocation: https://github.com/openai/codex/releases/tag/rust-v%s\r\n\r\n' "\$(cat "$home/latest")"
  exit 0
fi
while [[ "\$1" != -o ]]; do shift; done
name="\$(basename "\$url" .tar.gz)"
version="\${url#*/rust-v}"
program=codex
[[ "\$name" != codex-code-mode-host-* ]] || program=host
echo "download \$program \${version%%/*}" >>"$home/calls"
[[ ! -e "$home/codex-starts-during-download" ]] || echo 0 >"$home/pgrep-status"
work="\$(mktemp -d)"
printf '#!/bin/bash\necho "codex-cli %s"\n' "\${version%%/*}" >"\$work/\$name"
chmod 755 "\$work/\$name"
tar -czf "\$2" -C "\$work" "\$name"
rm -rf "\$work"
EOF
  write_program "$home/stubs/pgrep" <<EOF
#!/bin/bash
[[ "\$*" == "-a -x codex" ]] || exit 2
exit "\$(cat "$home/pgrep-status")"
EOF
  # Only the mac branch asks lsof, which prints the pids that have the installed codex open.
  write_program "$home/stubs/lsof" <<EOF
#!/bin/bash
[[ "\$*" == "-t $home/.local/bin/codex" ]] || exit 1
cat "$home/lsof-pids" 2>/dev/null
EOF
  write_program "$home/stubs/uname" <<EOF
#!/bin/bash
if [[ "\$1" == -s ]]; then cat "$home/platform"; else exec /usr/bin/uname "\$@"; fi
EOF
  write_program "$home/stubs/zsh" <<EOF
#!/bin/bash
echo "auth sync" >>"$home/calls"
EOF
  write_program "$home/.local/bin/ai-brain" <<EOF
#!/bin/bash
echo "ai-brain \$*" >>"$home/calls"
EOF
}

# An empty version makes a program that prints no version, as a broken install does.
install_program() {
  write_program "$home/.local/bin/$1" <<EOF
#!/bin/bash
echo "codex-cli $2"
EOF
}

installed_versions() {
  printf '%s and %s\n' "$("$home/.local/bin/codex" --version | awk '{print $2}')" \
    "$("$home/.local/bin/codex-code-mode-host" --version 2>/dev/null | awk '{print $2}')"
}

# install.sh and the updater both give the installer the exported shared functions.
run_program() {
  RUN_STATUS=0
  RUN_OUTPUT="$(env -i HOME="$home" PATH="$home/stubs:/usr/bin:/bin" /bin/bash -c \
    'source "$1/dependencies/shared-functions.sh" && exec bash "$1/programs/codex.sh" "${@:2}"' _ "$repo" "$@" 2>&1)" || RUN_STATUS=$?
  RUN_CALLS="$(tr '\n' ',' <"$home/calls")"
  : >"$home/calls"
}

expect_run() {
  local label="$1" status="$2" output="$3" calls="$4" versions="$5"

  [[ "$RUN_STATUS" == "$status" ]] || fail "$label: expected exit $status, got $RUN_STATUS with output '$RUN_OUTPUT'"
  [[ "$RUN_OUTPUT" == "$output" ]] || fail "$label: expected output '$output', got '$RUN_OUTPUT'"
  [[ "$RUN_CALLS" == "$calls" ]] || fail "$label: expected calls '$calls', got '$RUN_CALLS'"
  [[ "$(installed_versions)" == "$versions" ]] || fail "$label: expected versions '$versions', got '$(installed_versions)'"
}

expect_no_staged_programs() {
  [[ -z "$(find "$home/.local/bin" -name '.codex-install.*')" ]] || fail "$1: a staged program is left"
}

test_update_installs_both_programs_of_a_newer_release() {
  setup_case
  install_program codex 0.1.0
  install_program codex-code-mode-host 0.1.0

  run_program --update
  expect_run "newer release" 0 "" "lookup,download codex 0.2.0,download host 0.2.0," "0.2.0 and 0.2.0"
  run_program --update
  expect_run "same release" 0 "" "lookup," "0.2.0 and 0.2.0"

  echo 0.1.9 >"$home/latest"
  run_program --update
  expect_run "older release" 0 "" "lookup," "0.2.0 and 0.2.0"
}

test_update_repairs_an_install_that_is_not_complete() {
  setup_case
  install_program codex 0.2.0

  run_program --update
  expect_run "no host program" 0 "" "lookup,download codex 0.2.0,download host 0.2.0," "0.2.0 and 0.2.0"

  install_program codex ""
  run_program --update
  expect_run "codex prints no version" 0 "" "lookup,download codex 0.2.0,download host 0.2.0," "0.2.0 and 0.2.0"

  chmod 644 "$home/.local/bin/codex"
  run_program --update
  expect_run "codex is not executable" 0 "" "lookup,download codex 0.2.0,download host 0.2.0," "0.2.0 and 0.2.0"

  install_program codex 0.3.0
  rm "$home/.local/bin/codex-code-mode-host"
  run_program --update
  expect_run "no host program for a newer codex" 0 "" "lookup,download codex 0.3.0,download host 0.3.0," "0.3.0 and 0.3.0"
}

test_failed_switch_keeps_the_old_programs_and_is_tried_again() {
  setup_case
  install_program codex 0.1.0
  install_program codex-code-mode-host 0.1.0
  write_program "$home/stubs/mv" <<EOF
#!/bin/bash
echo "switch \$(basename "\${@: -1}")" >>"$home/calls"
[[ "\${@: -1}" != */codex ]] || { echo "mv: no space" >&2; exit 1; }
exec /bin/mv "\$@"
EOF

  run_program --update
  expect_run "codex cannot be switched" 1 "mv: no space" \
    "lookup,download codex 0.2.0,download host 0.2.0,switch codex-code-mode-host,switch codex,switch codex-code-mode-host," "0.1.0 and 0.1.0"
  expect_no_staged_programs "codex cannot be switched"

  rm "$home/stubs/mv"
  run_program --update
  expect_run "next run" 0 "" "lookup,download codex 0.2.0,download host 0.2.0," "0.2.0 and 0.2.0"
}

test_update_fails_when_the_newest_release_is_not_known() {
  setup_case
  install_program codex 0.1.0
  install_program codex-code-mode-host 0.1.0
  touch "$home/offline"

  run_program --update
  expect_run "no network" 1 "curl: (6) Could not resolve host: github.com
cannot read the newest codex release" "lookup," "0.1.0 and 0.1.0"
}

test_update_waits_while_codex_runs() {
  setup_case
  install_program codex 0.1.0
  install_program codex-code-mode-host 0.1.0

  echo 0 >"$home/pgrep-status"
  run_program --update
  expect_run "codex runs" "$WAIT_STATUS" "codex update to 0.2.0 waits until no codex runs" "lookup," "0.1.0 and 0.1.0"

  echo 3 >"$home/pgrep-status"
  run_program --update
  expect_run "pgrep fails" 1 "cannot look for a running codex: pgrep exit 3" "lookup," "0.1.0 and 0.1.0"

  echo 1 >"$home/pgrep-status"
  touch "$home/codex-starts-during-download"
  run_program --update
  expect_run "codex starts during the download" "$WAIT_STATUS" "codex update to 0.2.0 waits until no codex runs" \
    "lookup,download codex 0.2.0,download host 0.2.0," "0.1.0 and 0.1.0"
  expect_no_staged_programs "codex starts during the download"
}

test_update_on_a_mac_waits_only_for_the_installed_codex() {
  setup_case
  install_program codex 0.1.0
  install_program codex-code-mode-host 0.1.0
  echo Darwin >"$home/platform"
  echo 0 >"$home/pgrep-status"

  echo 4242 >"$home/lsof-pids"
  run_program --update
  expect_run "installed codex runs" "$WAIT_STATUS" "codex update to 0.2.0 waits until no codex runs" "lookup," "0.1.0 and 0.1.0"

  rm "$home/lsof-pids"
  run_program --update
  expect_run "only another codex runs" 0 "" "lookup,download codex 0.2.0,download host 0.2.0," "0.2.0 and 0.2.0"
}

test_child_of_the_version_check_does_not_hold_the_update() {
  local start=$SECONDS
  setup_case
  install_program codex-code-mode-host 0.2.0
  write_program "$home/.local/bin/codex" <<EOF
#!/bin/bash
sleep $CHILD_SECONDS &
echo "codex-cli 0.2.0"
EOF

  run_program --update
  ((SECONDS - start < CHILD_SECONDS)) || fail "version check leaves a child: the update waited for it"
  [[ "$RUN_STATUS" == 0 && "$RUN_CALLS" == lookup, ]] || fail "version check leaves a child: exit $RUN_STATUS and calls '$RUN_CALLS'"
}

test_update_does_nothing_without_codex() {
  setup_case

  run_program --update
  [[ "$RUN_STATUS" == 0 && -z "$RUN_OUTPUT" && -z "$RUN_CALLS" ]] ||
    fail "no codex: expected exit 0 and no call, got exit $RUN_STATUS, output '$RUN_OUTPUT', and calls '$RUN_CALLS'"
  [[ ! -e "$home/.local/bin/codex" ]] || fail "no codex: the update installed codex"
}

test_install_without_the_flag_installs_codex_and_sets_it_up() {
  setup_case

  run_program
  expect_run "first install" 0 "" "lookup,download codex 0.2.0,download host 0.2.0,auth sync,ai-brain generate," "0.2.0 and 0.2.0"
}

test_update_installs_both_programs_of_a_newer_release
test_update_repairs_an_install_that_is_not_complete
test_update_fails_when_the_newest_release_is_not_known
test_failed_switch_keeps_the_old_programs_and_is_tried_again
test_update_waits_while_codex_runs
test_update_on_a_mac_waits_only_for_the_installed_codex
test_child_of_the_version_check_does_not_hold_the_update
test_update_does_nothing_without_codex
test_install_without_the_flag_installs_codex_and_sets_it_up
printf 'pass: codex.test.sh\n'
