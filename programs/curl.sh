#!/bin/bash

# https://github.com/stunnel/static-curl (curl.se lists these builds), because the curl of macOS and of Ubuntu has no post-quantum key exchange
VERSION=8.24.0
# change VERSION and all three sha256 values together; each value is of the curl program in the archive, also to see a rebuild of the same version
case "$(uname -s)-$(uname -m)" in
    Darwin-arm64) PLATFORM=macos-arm64; SHA256=e680ad9f5cc9c5a921ed81ab9d47a105dbddb6091f0d8a2fdc02b3083c3d50cb ;;
    Linux-x86_64) PLATFORM=linux-x86_64-musl; SHA256=1163713151c5c50a9c0bca1dfc3d9a1789d84fd99177ef81c94fbc6a1b1a885c ;;
    Linux-aarch64|Linux-arm64) PLATFORM=linux-aarch64-musl; SHA256=da4d3e5d72771f45c864a72fb90c4bbd283339acd5a113a08066de74821c7da4 ;;
    *) echo "curl: no pinned checksum for $(uname -s) $(uname -m)" >&2; exit 1 ;;
esac
PREFIX=/usr/local
COMMAND="$PREFIX/bin/curl"
PROGRAM="$COMMAND"
WRAPPER=""
if [[ "$(uname -s)" == Linux ]]; then
    PROGRAM="$PREFIX/libexec/curl"
    # the build trusts only its own list of authorities, so this gives it the list of the system, as the curl of Ubuntu does
    WRAPPER="#!/bin/sh
if [ -z \"\$CURL_CA_BUNDLE\$SSL_CERT_FILE\$SSL_CERT_DIR\" ] && [ -r /etc/ssl/certs/ca-certificates.crt ]; then
    export CURL_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt
fi
exec $PROGRAM \"\$@\""
fi

is_pinned() {
    local digest
    digest=$(shasum -a 256 2>/dev/null <"$1") && [[ "${digest%% *}" == "$SHA256" ]]
}

is_installed() {
    [[ -x "$PROGRAM" ]] && is_pinned "$PROGRAM" || return 1
    [[ -z "$WRAPPER" ]] || [[ -x "$COMMAND" && "$(cat "$COMMAND")" == "$WRAPPER" ]]
}

if is_installed; then
    exit 0
fi

TMP_DIR=$(mktemp -d) || exit 1
trap 'rm -rf -- "$TMP_DIR"' EXIT
trap 'exit 1' HUP INT TERM

# the curl of the system, so that a broken pinned copy cannot stop its own repair
/usr/bin/curl -qfsSL --retry 3 --retry-delay 2 -o "$TMP_DIR/curl.tar.xz" \
    "https://github.com/stunnel/static-curl/releases/download/${VERSION}/curl-${PLATFORM}-${VERSION}.tar.xz" || exit 1
tar -xJOf "$TMP_DIR/curl.tar.xz" curl >"$TMP_DIR/program" || exit 1
if ! is_pinned "$TMP_DIR/program"; then
    echo "curl: checksum mismatch for curl-${PLATFORM}-${VERSION}.tar.xz" >&2
    exit 1
fi
chmod 755 "$TMP_DIR/program" || exit 1
if ! "$TMP_DIR/program" -q --version >/dev/null; then
    echo "curl: the downloaded program does not run, so nothing was replaced" >&2
    exit 1
fi

# the program goes first, because the wrapper needs it
PUBLISH='
umask 022
publish() {
    if [ -d "$2" ]; then
        echo "curl: $2 is a directory" >&2
        exit 1
    fi
    mkdir -p "$(dirname "$2")" && install -m 755 "$1" "$2.new.$$" && mv -f "$2.new.$$" "$2" && return
    rm -f "$2.new.$$"
    exit 1
}
publish "$1" "$2"
[ -z "$3" ] || publish "$3" "$4"
'
if [[ -n "$WRAPPER" ]]; then
    printf '%s\n' "$WRAPPER" >"$TMP_DIR/wrapper" || exit 1
    sudo /bin/bash -c "$PUBLISH" bash "$TMP_DIR/program" "$PROGRAM" "$TMP_DIR/wrapper" "$COMMAND" || exit 1
else
    sudo /bin/bash -c "$PUBLISH" bash "$TMP_DIR/program" "$PROGRAM" || exit 1
fi

if ! is_installed; then
    echo "curl: $COMMAND is not the pinned $VERSION after the install" >&2
    exit 1
fi
