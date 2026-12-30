#!/bin/bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."
repo="$PWD"
wrapper="$repo/configs/nvim/bin/minuet-curl"
for tool in nvim python3 git; do
  command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 1; }
done
bash5="${BASH5:-$(command -v bash)}"
if [[ -z "${BASH5:-}" && -x /opt/homebrew/bin/bash ]]; then bash5=/opt/homebrew/bin/bash; fi
"$bash5" -c '(( BASH_VERSINFO[0] >= 5 ))' || { echo 'Missing Bash 5 (set BASH5)' >&2; exit 1; }

root="$(mktemp -d /tmp/nvim-ai.XXXXXX)"
pid=
code=
cleanup() {
  local attempt
  if [[ -n "$pid" ]]; then kill -KILL "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi
  if [[ -n "$code" ]]; then rm -rf -- "$code"; fi
  for ((attempt=0; attempt<20; attempt++)); do
    if rm -rf -- "$root" 2>/dev/null; then return; fi
    sleep 0.05
  done
  rm -rf -- "$root"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
fail() { printf 'fail: %s\n' "$1" >&2; exit 1; }

export OPENAI_API_KEY=fixture-openai ANTHROPIC_API_KEY=fixture-anthropic AYUAI_API_KEY=fixture-ayuai
export TEST_ROOT="$root" PATH="$root/bin:$PATH"
export TMPDIR="$root/tmp" NVIM_LOG_FILE="$root/nvim.log"
export XDG_CONFIG_HOME="$root/config" XDG_STATE_HOME="$root/state" XDG_CACHE_HOME="$root/cache" XDG_DATA_HOME="$root/data"
export XDG_RUNTIME_DIR="$root/runtime" GH_NO_TELEMETRY=1 GH_NO_UPDATE_NOTIFIER=1
unset AI_COMPLETION_HOSTS NVIM NVIM_APPNAME
mkdir -p "$root/bin" "$TMPDIR" "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"

cat >"$root/bin/curl" <<'PY'
#!/usr/bin/env python3
import json
import os
import sys
import time
from pathlib import Path

root = Path(os.environ['TEST_ROOT'])
args = sys.argv[1:]
header = Path(args[args.index('--config') + 1]).read_text()
body, linked = '', False
if '-d' in args:
    source = args[args.index('-d') + 1]
    if source == '@-':
        body = sys.stdin.read()
    else:
        path = Path(source[1:])
        linked = path.exists()
        body = path.read_text()
mode = (root / 'response').read_text().splitlines()
record = json.dumps(dict(program=sys.argv[0], args=args, header=header, body=body, linked=linked)) + '\n'
with (root / 'requests').open('a') as log:
    log.write(record)
if args[-1].endswith('/wake'):
    sys.exit(0)
if mode[0] in ('hold', 'hold_success'):
    for _ in range(300):
        if not root.exists():
            sys.exit(28)
        if (root / 'release').exists():
            break
        time.sleep(0.02)
    (root / 'released').touch()
    if mode[0] == 'hold':
        sys.exit(28)
if mode[0] in ('success', 'partial_timeout', 'hold_success'):
    print('data: {"choices":[{"text":"completion_marker","delta":{"content":"completion_marker"}}]}\n')
    sys.exit(28 if mode[0] == 'partial_timeout' else 0)
if len(mode) > 1:
    print('\n'.join(mode[1:]), file=sys.stderr)
sys.exit(int(mode[0]))
PY
chmod +x "$root/bin/curl"
mkdir "$root/pinned"
ln -s "$root/bin/curl" "$root/pinned/curl"
export MINUET_PINNED_CURL="$root/pinned/curl"
printf 'success\n' >"$root/response"

check_wrapper() {
  local interpreter="$1" url status
  export AI_COMPLETION_HOSTS='api.ayu.ai=AYUAI_API_KEY=bearer'
  printf 'untouched body\n' >"$root/body"
  : >"$root/requests"
  "$interpreter" "$wrapper" -L --fail -d "@$root/body" https://api.ayu.ai/v1/completions >/dev/null || fail 'Ayu AI wrapper request refused'
  for url in https://api.ayu.ai.example.com/ https://api.ayu.ai@example.com/ https://api.ayu.ai:444/ http://api.ayu.ai/ https://example.com/; do
    printf 'private\n' >"$root/body"
    status=0
    "$interpreter" "$wrapper" -d "@$root/body" "$url" >/dev/null 2>"$root/refusal" || status=$?
    [[ "$status" == 2 && ! -e "$root/body" ]] || fail "did not refuse and unlink body for $url"
  done
  unset AI_COMPLETION_HOSTS
  for url in https://api.openai.com/v1/chat/completions https://api.anthropic.com/v1/messages; do
    printf 'untouched body\n' >"$root/body"
    "$interpreter" "$wrapper" -L -d "@$root/body" "$url" >/dev/null
  done
  printf 'untouched body\n' >"$root/body"
  status=0
  MINUET_PINNED_CURL="$root/absent" "$interpreter" "$wrapper" -d "@$root/body" https://api.openai.com/v1/chat/completions >/dev/null 2>"$root/refusal" || status=$?
  [[ "$status" == 2 && ! -e "$root/body" ]] && grep -q 'programs/curl.sh' "$root/refusal" || fail 'did not refuse without the pinned curl'
  python3 - <<'PY'
import json, os
from pathlib import Path
records = [json.loads(line) for line in (Path(os.environ['TEST_ROOT']) / 'requests').read_text().splitlines()]
assert len(records) == 3, 'refused request reached curl'
for record in records:
    assert record['program'].endswith('/pinned/curl'), 'wrong curl program'
    assert record['args'][3:6] == ['--tlsv1.3', '--curves', 'X25519MLKEM768'], 'a weaker key exchange is allowed'
headers = ['Authorization: Bearer fixture-ayuai', 'Authorization: Bearer fixture-openai', 'x-api-key: fixture-anthropic']
for record, header in zip(records, headers):
    assert record['header'] == f'header = "{header}"\n'
    assert record['args'][:3] == ['-q', '--max-redirs', '0']
    assert not any('fixture-' in arg for arg in record['args']), 'key reached argv'
    assert not record['linked'] and record['body'] == 'untouched body\n', 'body must arrive unchanged and unlinked'
PY
  printf 'Wrapper passed: %s\n' "$interpreter"
}
if [[ "${1:-}" != --editor-only ]]; then
  check_wrapper /bin/bash
  check_wrapper "$bash5"
fi
if [[ "${1:-}" == --wrapper-only ]]; then exit 0; fi

code="$(mktemp -d "$HOME/nvim-ai-completion-test.XXXXXX")"
export TEST_CODE="$code"
git init -q "$code"
mkdir "$code/.hidden"
printf 'ignored.lua\n' >"$code/.gitignore"
for file in main.lua .hidden/private.lua ignored.lua private.env; do printf 'local marker = 123\n' >"$code/$file"; done

installed_config="${NVIM_TEST_CONFIG:-$HOME/.config/nvim}"
installed_data="${NVIM_TEST_DATA:-$HOME/.local/share/nvim}"
mkdir -p "$XDG_CONFIG_HOME/nvim" "$XDG_DATA_HOME/nvim"
if [[ "$(uname -s)" == Darwin ]]; then
  cp -Rc "$installed_config/." "$XDG_CONFIG_HOME/nvim/"
  cp -Rc "$installed_data/lazy" "$XDG_DATA_HOME/nvim/"
else
  cp -R "$installed_config/." "$XDG_CONFIG_HOME/nvim/"
  cp -R "$installed_data/lazy" "$XDG_DATA_HOME/nvim/"
fi
config="$XDG_CONFIG_HOME/nvim"
mkdir -p "$config/lua" "$config/after"
rm -rf "$config/lua/config" "$config/lua/plugins" "$config/after/ftplugin"
ln -s "$repo/configs/nvim/config" "$config/lua/config"
ln -s "$repo/configs/nvim/plugins" "$config/lua/plugins"
ln -s "$repo/configs/nvim/after/ftplugin" "$config/after/ftplugin"
minuet="$XDG_DATA_HOME/nvim/lazy/minuet-ai.nvim"
pin=c54445d81c9f92dbac2539325c98e014e9603b21
if [[ ! -d "$minuet/.git" ]]; then git clone -q "${NVIM_TEST_MINUET_SOURCE:-https://github.com/milanglacier/minuet-ai.nvim.git}" "$minuet"; fi
if ! git -C "$minuet" cat-file -e "$pin^{commit}"; then git -C "$minuet" fetch origin "$pin"; fi
git -C "$minuet" checkout -q --detach "$pin"

socket="$root/editor.sock"
helper="$repo/programs/tests/nvim-ai-completion.lua"
start() {
  rm -f "$socket"
  # The private-path check treats only hidden entries directly under HOME as private.
  HOME="$code" nvim --headless -i NONE --listen "$socket" --cmd "luafile $helper" >"$root/editor.log" 2>&1 &
  pid=$!
  for ((i=0; i<200; i++)); do
    if [[ -S "$socket" ]] && [[ "$(nvim --server "$socket" --remote-expr 'v:vim_did_enter' 2>/dev/null)" == 1 ]]; then return; fi
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.05
  done
  fail 'Neovim did not start'
}
stop() { send '<Esc><Cmd>qa!<CR>'; wait "$pid"; pid=; }
send() { nvim --server "$socket" --remote-send "$1"; }
check() {
  local result
  result="$(nvim --server "$socket" --remote-expr "luaeval('AiTest.run(_A)', '$1')")"
  [[ "$result" == ok ]] || fail "line ${BASH_LINENO[0]}, $1: $result"
}
edit_code() { check "edit(\"$1\")"; }
insert() {
  if [[ "${1:-}" != cold ]]; then check 'prime_git()'; fi
  send 'A'
  check 'in_insert()'
}
request() { send "$1"; check "finished($2, ${BASH_LINENO[0]})"; }
provider_file="$XDG_STATE_HOME/nvim/ai-completion-provider"

start
check 'picker("ayuai,openai,claude", "Ayu AI", "openai")'
check 'picker("ayuai,openai,claude", "OpenAI", "cancel")'
stop

start
check 'picker("ayuai,openai,claude", "OpenAI", "ayuai")'
edit_code main.lua
check 'reset("success")'
insert cold
check 'wake(1)'
check 'finished(1)'
check 'ayuai_body()'
check 'shown()'
send '<Tab>'
check 'accepted()'
send '<Esc>'
check 'reset("success")'
insert
check 'finished(1)'
check 'wake(0)'
send '<Esc>'
check 'reset("success"); age_clock()'
insert
check 'wake(1)'
check 'finished(1)'
send '<Esc>'
check 'reset("success"); age_clock(); delay_git()'
insert cold
send '<C-c>'
check 'in_normal(); release_git(); quiet_buffer("after CTRL-C")'
send '<Space>uo'
check 'reset("success")'
insert
check 'quiet_buffer("with completion off")'
send '<Esc><Space>uo'
stop

start
check 'picker("ayuai,openai,claude", "Ayu AI")'
for provider in ayuai openai claude; do
  check "select(\"$provider\")"
  for file in .hidden/private.lua ignored.lua private.env unnamed; do
    edit_code "$file"
    check 'reset("success"); age_clock()'
    insert
    send 'x'
    check 'quiet_buffer()'
    send '<Esc>'
  done
  edit_code main.lua
  check 'reset("success")'
  insert
  check 'finished(1)'
  check "host(\"$provider\")"
  if [[ "$provider" != ayuai ]]; then check 'wake(0)'; fi
  send '<Esc>'
done

check 'defaults(); native_change("change_provider openai")'
edit_code main.lua
check 'reset("success")'
insert
check 'quiet_buffer(); manual_is_quiet()'
check 'picker("ayuai,openai,claude", "Ayu AI", "ayuai"); prime_git()'
request x 1
check 'host("ayuai"); shown()'
send '<C-c>'
check 'in_normal(); dismissed()'
insert
check 'finished(2)'
check 'shown()'
check 'select("openai"); dismissed(); native_change("change_model openai:fixture-model"); reset("success")'
check 'manual_is_quiet(); select("claude"); native_change("change_preset original"); keyless_options(); select("ayuai")'
send '<Esc>'
check 'reset("hold_success"); auto_trigger(false)'
insert
send '<A-]>'
check 'pending(); keep_held_job(); select("openai"); release(true)'
send '<Esc>'
check 'select("ayuai"); reset("hold_success")'
insert
send '<A-]>'
check 'pending()'
send '<C-c>'
check 'in_normal()'
insert
check 'release(false)'
send '<Esc>'
check 'auto_trigger(true); reset("success")'
insert
check 'idle()'
check 'reset("partial_timeout")'
request x 1
check 'notices(0); shown()'
send '<A-e>'
for scenario in refused gateway wrapper empty timeout busy limited; do
  check "reset(\"$scenario\")"
  for number in 1 2 3 4 5; do
    request x "$number"
    check "failure(\"$scenario\", $number)"
  done
  check 'response("success")'
  request x 6
  check 'shown()'
  send '<A-e>'
done
check 'reset("busy")'
request x 1
check 'notices(0)'
check 'response("success")'
request x 2
send '<A-e>'
check 'reset("timeout")'
request x 1
check 'notices(0)'
check 'response("success")'
request x 2
send '<A-e>'
check 'reset("refused")'
request x 1
check 'notices(1)'
check 'response("success")'
request x 2
send '<A-e>'
check 'response("refused")'
request x 3
check 'notices(2)'
check 'reset("hold")'
send x
check 'pending()'
check 'response("success")'
request x 2
check 'canceled()'
send '<Esc>'
check 'window()'

edit_code main.lua
check 'reset("hold")'
insert
check 'pending()'
kill -KILL "$pid"
wait "$pid" 2>/dev/null || true
pid=
python3 - <<'PY'
import os
from pathlib import Path
root = Path(os.environ['TEST_ROOT'])
try:
    for path in (root / 'tmp').rglob('*'):
        if path.is_file():
            assert b'local marker = 123' not in path.read_bytes(), 'crash left a request body'
finally:
    (root / 'release').touch()
PY
for ((i=0; i<200; i++)); do
  if [[ -f "$root/released" ]]; then break; fi
  sleep 0.05
done
[[ -f "$root/released" ]] || fail 'held curl did not exit'

export AYUAI_API_KEY=
start
check 'picker("openai,claude", "none")'
check 'missing_key()'
edit_code main.lua
check 'reset("success")'
insert
send x
check 'quiet_buffer(); manual_is_quiet()'
send '<Esc>'
stop
rm "$provider_file"

start
check 'picker("openai,claude", "OpenAI")'
edit_code main.lua
check 'reset("success")'
insert
check 'finished(1)'
check 'openai_body()'
stop

export ANTHROPIC_API_KEY=
start
check 'picker("openai", "OpenAI")'
stop
printf 'Neovim completion tests passed\n'
