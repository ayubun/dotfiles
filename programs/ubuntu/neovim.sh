#!/bin/bash


# Create temp directory - prefer dotfiles/tmp if available, fallback to system tmp
if [[ -d "$HOME/dotfiles" ]]; then
  TMP_DIR="$HOME/dotfiles/tmp"
  mkdir -p "$TMP_DIR" &>/dev/null
else
  TMP_DIR=$(mktemp -d)
fi

cd "$TMP_DIR"

ARCH=$(get_arch)
# the release names its arm archive arm64, and its intel archive x86_64
[[ "$ARCH" == "aarch64" ]] && ARCH=arm64
rm -rf ./nvim-linux-${ARCH}.tar.gz

gh_download "https://github.com/neovim/neovim/releases/latest/download/nvim-linux-${ARCH}.tar.gz" "nvim-linux-${ARCH}.tar.gz" || exit 1
tar -xzf "nvim-linux-${ARCH}.tar.gz" || exit 1
sudo mv -f ./nvim-linux-${ARCH}/bin/nvim /usr/local/bin || exit 1
sudo mv -f ./nvim-linux-${ARCH}/lib/nvim /usr/local/lib || exit 1
sudo mv -f ./nvim-linux-${ARCH}/share/nvim /usr/local/share || exit 1

# Ensure all users can read and execute
sudo chmod 755 /usr/local/bin/nvim
sudo chmod -R a+rX /usr/local/lib/nvim /usr/local/share/nvim

echo ""
echo "neovim is now installed~"

cd ..

# Clean up if we used system tmp
if [[ "$TMP_DIR" != "$HOME/dotfiles/tmp" ]]; then
  rm -rf "$TMP_DIR"
fi
