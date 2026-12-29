#!/bin/bash

set -eo pipefail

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

latest="$(curl -fsSI https://github.com/openai/codex/releases/latest | sed -nE 's#^[Ll]ocation:.*/tag/rust-v([^[:space:]]+).*#\1#p' | tr -d '\r' || true)"
# codex creates ~/.codex state on any run, so a root rerun must not probe it as root
installed="$(as_user "$codex" --version 2>/dev/null | awk '{print $2}' || true)"

if [[ -z "$installed" || ! -x "$host" || ( -n "$latest" && "$installed" != "$latest" ) ]]; then
  tmp_dir="$(mktemp -d)"
  trap 'rm -rf "$tmp_dir"' EXIT
  # both programs must come from one release
  release="https://github.com/openai/codex/releases/latest/download"
  [[ -n "$latest" ]] && release="https://github.com/openai/codex/releases/download/rust-v${latest}"
  host_target="${target/#codex-/codex-code-mode-host-}"
  for name in "$target" "$host_target"; do
    curl -fsSL --retry 3 --retry-delay 2 -o "$tmp_dir/$name.tar.gz" "$release/$name.tar.gz"
    tar -xzf "$tmp_dir/$name.tar.gz" -C "$tmp_dir" "$name"
  done
  mkdir -p "$HOME/.local/bin"
  install -m 755 "$tmp_dir/$host_target" "$host"
  install -m 755 "$tmp_dir/$target" "$codex"
fi

if [[ $UID -eq 0 && -n "${ORIGINAL_USER:-}" && "$ORIGINAL_USER" != "root" ]]; then
  chown "$ORIGINAL_USER" "$HOME/.local" "$HOME/.local/bin" "$codex" "$host"
fi
as_user zsh -lc 'zsh "$HOME/dotfiles/dependencies/sync-codex-auth.zsh"'

# ai-brain owns the instructions, skills, agents, settings, and guards in ~/.codex
as_user mkdir -p "$HOME/.codex"
if [[ -x "$HOME/.local/bin/ai-brain" ]]; then
  as_user "$HOME/.local/bin/ai-brain" generate
else
  echo "ai-brain is not installed; codex has no ai-brain skills or guards until programs/ai-brain.sh runs" >&2
fi
