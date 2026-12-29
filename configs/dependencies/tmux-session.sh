#!/bin/zsh

if [[ -z "$1" ]]; then
  echo "usage: . tmux-session.sh <session name>" >&2
  return 1
fi
if ! command -v tmux >/dev/null; then
  echo "tmux is not installed" >&2
  return 1
fi

if ! tmux has-session -t "=$1" 2>/dev/null; then
  # tmux starts both windows in the caller's directory by itself, and it would expand formats in a -c path
  if tmux new-session -d -s "$1" -n dev 'nvim .; exec zsh -l'; then
    tmux new-window -d -t "=${1}:" -n term || return 1
  fi
fi

if [[ -n "$TMUX" ]]; then
  tmux switch-client -t "=$1"
  return
fi
tmux attach-session -t "=$1" || return 1

exec zsh -l
