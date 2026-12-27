#!/bin/bash

CURRENT_DIR=$(pwd)

# Create temp directory - prefer dotfiles/tmp if available, fallback to system tmp
if [[ -d "$HOME/dotfiles" ]]; then
    TMP_DIR="$HOME/dotfiles/tmp"
    mkdir -p "$TMP_DIR" &>/dev/null
else
    TMP_DIR=$(mktemp -d)
fi

cd "$TMP_DIR"

# https://github.com/fullstorydev/grpcurl
VERSION=1.9.4
ARCH=$(get_arch)
# the release names its arm archive arm64, and its intel archive x86_64
[[ "$ARCH" == "aarch64" ]] && ARCH=arm64
mkdir grpcurl  # Temp dir for this binary
gh_download "https://github.com/fullstorydev/grpcurl/releases/download/v${VERSION}/grpcurl_${VERSION}_linux_${ARCH}.tar.gz" grpcurl.tar.gz || exit 1
tar -xzf grpcurl.tar.gz -C grpcurl || exit 1
sudo mv -f grpcurl/grpcurl /usr/bin/ || exit 1
sudo rm -rf grpcurl  # Remove temp dir

cd "$CURRENT_DIR"

# Clean up if we used system tmp
if [[ "$TMP_DIR" != "$HOME/dotfiles/tmp" ]]; then
    rm -rf "$TMP_DIR"
fi