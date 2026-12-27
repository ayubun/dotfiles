#!/bin/bash

# the directory is for every linux-gnu host, and a direct run has no dispatch at all
if ! grep -qx 'ID=ubuntu' /etc/os-release 2>/dev/null; then
    exit 0
fi

# https://github.com/anchore/grype
VERSION=0.124.0
# change VERSION and both sha256 values together (grype_${VERSION}_checksums.txt of the release)
case "$(uname -m)" in
    x86_64) ARCH=amd64; SHA256=eac3d7bfde660dcf286c32da3e470e1dd957fe5fe31bf4b32967587b35fb28fe ;;
    aarch64|arm64) ARCH=arm64; SHA256=aa47fcf12b17facbb55c7d620ce2eb819e2bc4a2fd3f1b5a67c416532cb5f145 ;;
    *) echo "grype: no pinned checksum for $(uname -m)" >&2; exit 1 ;;
esac

TARGET=/usr/bin/grype
if INSTALLED=$(GRYPE_CHECK_FOR_APP_UPDATE=false "$TARGET" version 2>/dev/null) \
    && [[ "$(awk '$1 == "Version:" { print $2 }' <<<"$INSTALLED")" == "$VERSION" ]]; then
    exit 0
fi

# a private directory, so that two runs at one time cannot remove each other's files
TMP_DIR=$(mktemp -d) || exit 1
trap 'rm -rf -- "$TMP_DIR"' EXIT
trap 'exit 1' HUP INT TERM

# plain curl, because this script also runs without the shared functions, and the public asset needs no token
curl -qfsSL --retry 3 --retry-delay 2 -o "$TMP_DIR/grype.tar.gz" \
    "https://github.com/anchore/grype/releases/download/v${VERSION}/grype_${VERSION}_linux_${ARCH}.tar.gz" || exit 1

# the archive is verified before it is unpacked, and nothing is installed when the check fails
DIGEST=$(sha256sum <"$TMP_DIR/grype.tar.gz") || exit 1
if [[ "${DIGEST%% *}" != "$SHA256" ]]; then
    echo "grype: checksum mismatch for grype_${VERSION}_linux_${ARCH}.tar.gz" >&2
    exit 1
fi
tar -xzf "$TMP_DIR/grype.tar.gz" -C "$TMP_DIR" grype || exit 1

# one root shell stages the program beside the target, renames it in one step, and removes the staged file itself
PUBLISH='
staged="$2.new.$$"
cleanup() { rm -f -- "$staged"; }
trap cleanup EXIT
trap "exit 1" HUP INT TERM
install -m 755 -- "$1" "$staged" && mv -fT -- "$staged" "$2"
'
sudo /bin/bash -c "$PUBLISH" bash "$TMP_DIR/grype" "$TARGET" || exit 1
