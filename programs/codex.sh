#!/bin/bash

set -eo pipefail

# --update is the unattended mode of updaters/update-ai-tools.sh: it never goes back to an older release, and it leaves the login and ~/.codex alone
update_only=false
[[ "${1:-}" != --update ]] || update_only=true

case "$(uname -s)" in
  Linux) platform=unknown-linux-musl ;;
  Darwin) platform=apple-darwin ;;
  *)
    echo "unsupported os for codex: $(uname -s)" >&2
    exit 1
    ;;
esac
target="codex-$(get_arch)-${platform}"
codex="$HOME/.local/bin/codex"
# codex runs its tools through this program, and looks for it beside itself
host="$HOME/.local/bin/codex-code-mode-host"

as_user() {
  if [[ $UID -eq 0 && -n "${ORIGINAL_USER:-}" && "$ORIGINAL_USER" != "root" ]]; then
    sudo -u "$ORIGINAL_USER" -H "$@"
  else
    "$@"
  fi
}

if $update_only && [[ ! -e "$codex" ]]; then
  exit 0
fi

tmp_dir="$(mktemp -d)"
stage_dir=""
trap 'rm -rf "$tmp_dir" ${stage_dir:+"$stage_dir"}' EXIT

latest="$(curl -fsSI https://github.com/openai/codex/releases/latest | sed -nE 's#^[Ll]ocation:.*/tag/rust-v([^[:space:]]+).*#\1#p' | tr -d '\r' || true)"
# codex creates ~/.codex state on any run, so a root rerun must not probe it as root
as_user "$codex" --version >"$tmp_dir/version" 2>/dev/null </dev/null || true
installed="$(awk '{print $2; exit}' "$tmp_dir/version")"

is_older() {
  [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n 1)" == "$1" ]]
}

# a running codex starts the host program beside it, and a host from another release can break that session
wait_while_codex_runs() {
  local status=0
  # without -a, a mac leaves out the codex session that runs this script
  pgrep -a -x codex >/dev/null || status=$?
  if [[ "$status" -gt 1 ]]; then
    echo "cannot look for a running codex: pgrep exit $status" >&2
    exit 1
  fi
  # a mac can also run the codex of the desktop app or of homebrew, and those have their own host program
  if [[ "$status" -eq 0 && "$platform" == apple-darwin && -z "$(PATH="$PATH:/usr/sbin" lsof -t "$codex" 2>/dev/null)" ]]; then
    status=1
  fi
  if [[ "$status" -eq 0 ]]; then
    echo "codex update to $latest waits until no codex runs"
    exit 75
  fi
}

if $update_only; then
  if [[ -z "$latest" ]]; then
    echo "cannot read the newest codex release" >&2
    exit 1
  fi
  # a repair must not replace a newer release with an older one
  if [[ -n "$installed" ]] && is_older "$latest" "$installed"; then
    latest="$installed"
  fi
  if [[ "$installed" == "$latest" && -x "$host" ]]; then
    exit 0
  fi
  wait_while_codex_runs
fi

if $update_only || [[ -z "$installed" || ! -x "$host" || ( -n "$latest" && "$installed" != "$latest" ) ]]; then
  # both programs must come from one release
  release="https://github.com/openai/codex/releases/latest/download"
  [[ -n "$latest" ]] && release="https://github.com/openai/codex/releases/download/rust-v${latest}"
  host_target="${target/#codex-/codex-code-mode-host-}"
  for name in "$target" "$host_target"; do
    curl -fsSL --retry 3 --retry-delay 2 -o "$tmp_dir/$name.tar.gz" "$release/$name.tar.gz"
    tar -xzf "$tmp_dir/$name.tar.gz" -C "$tmp_dir" "$name"
  done
  mkdir -p "$HOME/.local/bin"
  # a private directory on the same filesystem, so that mv is atomic and a second installer cannot touch these files
  stage_dir="$(mktemp -d "$HOME/.local/bin/.codex-install.XXXXXX")"
  install -m 755 "$tmp_dir/$host_target" "$stage_dir/codex-code-mode-host"
  install -m 755 "$tmp_dir/$target" "$stage_dir/codex"
  # a codex can start during the download
  if $update_only; then
    wait_while_codex_runs
  fi
  # codex comes last, so that an interrupted switch still has the old version and is tried again
  if [[ -e "$host" ]]; then
    ln "$host" "$stage_dir/old-host"
  fi
  mv -f "$stage_dir/codex-code-mode-host" "$host"
  if ! mv -f "$stage_dir/codex" "$codex"; then
    # the old codex needs its old host program
    [[ ! -e "$stage_dir/old-host" ]] || mv -f "$stage_dir/old-host" "$host"
    exit 1
  fi
fi

if [[ $UID -eq 0 && -n "${ORIGINAL_USER:-}" && "$ORIGINAL_USER" != "root" ]]; then
  chown "$ORIGINAL_USER" "$HOME/.local" "$HOME/.local/bin" "$codex" "$host"
fi
if $update_only; then
  exit 0
fi
as_user zsh -lc 'zsh "$HOME/dotfiles/dependencies/sync-codex-auth.zsh"'

# ai-brain owns the instructions, skills, agents, settings, and guards in ~/.codex
as_user mkdir -p "$HOME/.codex"
if [[ -x "$HOME/.local/bin/ai-brain" ]]; then
  as_user "$HOME/.local/bin/ai-brain" generate
else
  echo "ai-brain is not installed; codex has no ai-brain skills or guards until programs/ai-brain.sh runs" >&2
fi
