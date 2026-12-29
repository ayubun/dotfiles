#!/bin/bash

# https://github.com/anchore/grype
# the exports keep a direct run from updating homebrew or removing other kegs
export HOMEBREW_NO_ANALYTICS=1
export HOMEBREW_NO_AUTO_UPDATE=1
export HOMEBREW_NO_INSTALL_CLEANUP=1

eval "$(/opt/homebrew/bin/brew shellenv)" 2>/dev/null

if brew list --formula grype >/dev/null 2>&1; then
    exit 0
fi
brew install --formula grype
