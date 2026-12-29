#!/bin/zsh

# .zshenv - Environment variables for ALL zsh instances
# Sourced first for every zsh (interactive, non-interactive, scripts)

# Core environment variables
export DOTFILES_FOLDER=$HOME/dotfiles
export WORK_FOLDER=$HOME/work
export XDG_CONFIG_HOME=$HOME/.config
if [ -d "$WORK_FOLDER" ]; then
  export WORK=true
else
  export WORK=false
fi

# Core aliases - for use in scripts
alias ai-agent="opencode"

# Load any pre-configured functions
if [ -f "$DOTFILES_FOLDER/configs/dependencies/functions.sh" ]; then
  source "$DOTFILES_FOLDER/configs/dependencies/functions.sh"
fi

# PATHs

# opencode
add_to_path "$HOME/.opencode/bin"
# local bin
path=("$HOME/.local/bin" ${path:#"$HOME/.local/bin"})
export PATH
if $WORK; then
  # discord bin
  add_to_path "$HOME/discord/.local/bin"
  if [[ "$OSTYPE" == "linux-gnu"* ]]; then
    add_to_path "/nix/var/nix/profiles/default/bin"
    add_to_path "$HOME/.nix-profile/bin"
  fi
fi
# bun
export BUN_INSTALL="$HOME/.bun"
add_to_path "$BUN_INSTALL/bin"
# pnpm
export PNPM_HOME="$HOME/.local/share/pnpm"
case ":$PATH:" in
  *":$PNPM_HOME:"*) ;;
  *) export PATH="$PNPM_HOME:$PATH" ;;
esac
# vscode (code)
# if [[ "$OSTYPE" == "darwin"* ]]; then
#   # Add code cmd (only works on mac)
#   add_to_path "/Applications/Visual Studio Code.app/Contents/Resources/app/bin"
# fi


# Development tools
export VISUAL="nvim"
export EDITOR="nvim"
# specifying term to fix ghostty incompatibilities
export TERM=xterm-256color

# Rust/Cargo
[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"

if [ -f $HOME/work/.zshenv ]; then
  source ~/work/.zshenv
fi

# the native Claude Code goes ahead of the discord wrapper; .zshrc repeats this because a macOS login shell reorders PATH
path=("$DOTFILES_FOLDER/configs/claude/bin" ${path:#"$DOTFILES_FOLDER/configs/claude/bin"})

# API keys decrypted from ai-brain secrets; loaded last so they override older copies
if [ -r "$XDG_CONFIG_HOME/ai-brain-keys/api-keys.env" ]; then
  source "$XDG_CONFIG_HOME/ai-brain-keys/api-keys.env"
fi
