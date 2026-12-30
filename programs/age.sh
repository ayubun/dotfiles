#!/bin/bash

# https://github.com/FiloSottile/age
VERSION=1.4.0
# change VERSION and all three sha256 values together (the digests that the github release lists)
case "$(uname -s)-$(uname -m)" in
    Darwin-arm64) PLATFORM=darwin-arm64; SHA256=4df1e454ac5385da12332df159e74c1c834cd59aac80dc084d0dcac3a9ce4876 ;;
    Linux-x86_64) PLATFORM=linux-amd64; SHA256=63d2f666efd5456eff86c956449ecb322f2b6eb6c5a5af4714ebb318650867cd ;;
    Linux-aarch64|Linux-arm64) PLATFORM=linux-arm64; SHA256=2d6f8a8c3eb30f365103993601a71fce71e57eeccf6a4c43c42192f899eab436 ;;
    *) echo "age: no pinned checksum for $(uname -s) $(uname -m)" >&2; exit 1 ;;
esac
TARGET_DIR=/usr/local/bin

# a link does not count, because it can point into the package that this script removes
pinned_age_works_in() {
    local program found
    for program in age age-keygen; do
        [[ -f "$1/$program" && ! -L "$1/$program" ]] || return 1
        found=$("$1/$program" --version 2>/dev/null) && [[ "$found" == "v$VERSION" ]] || return 1
    done
}

install_age() {
    local digest publish
    TMP_DIR=$(mktemp -d) || return 1
    trap 'rm -rf -- "$TMP_DIR"' EXIT
    trap 'exit 1' HUP INT TERM

    # plain curl, because this script also runs without the shared functions, and the public asset needs no token
    curl -qfsSL --retry 3 --retry-delay 2 -o "$TMP_DIR/age.tar.gz" \
        "https://github.com/FiloSottile/age/releases/download/v${VERSION}/age-v${VERSION}-${PLATFORM}.tar.gz" || return 1
    digest=$(shasum -a 256 <"$TMP_DIR/age.tar.gz") || return 1
    if [[ "${digest%% *}" != "$SHA256" ]]; then
        echo "age: checksum mismatch for age-v${VERSION}-${PLATFORM}.tar.gz" >&2
        return 1
    fi
    tar -xzf "$TMP_DIR/age.tar.gz" -C "$TMP_DIR" || return 1
    if ! pinned_age_works_in "$TMP_DIR/age"; then
        echo "age: the downloaded programs do not run as $VERSION, so nothing was replaced" >&2
        return 1
    fi

    publish='
        mkdir -p -- "$2" || exit 1
        for program in "$1"/age*; do
            target="$2/${program##*/}"
            install -m 755 "$program" "$target.new.$$" && mv -f "$target.new.$$" "$target" || {
                rm -f "$target.new.$$"
                exit 1
            }
        done
    '
    sudo /bin/bash -c "$publish" bash "$TMP_DIR/age" "$TARGET_DIR"
}

if ! pinned_age_works_in "$TARGET_DIR"; then
    install_age || exit 1
    if ! pinned_age_works_in "$TARGET_DIR"; then
        echo "age: the programs in $TARGET_DIR do not run as $VERSION" >&2
        exit 1
    fi
fi

# the package copies come earlier in the search order of the updater, so they go now that the pinned copy works
if [[ "$(uname -s)" == Darwin ]]; then
    export HOMEBREW_NO_ANALYTICS=1 HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_AUTOREMOVE=1
    eval "$(/opt/homebrew/bin/brew shellenv 2>/dev/null)"
    if brew list --formula age >/dev/null 2>&1; then
        brew uninstall --formula age || exit 1
    fi
elif [[ "$(dpkg-query -W -f='${Status}' age 2>/dev/null)" == *" installed" ]]; then
    sudo DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 remove -y age || exit 1
fi

# the search order of `ai-brain secrets sync` under cron
for dir in /usr/bin /bin /usr/sbin /sbin /opt/homebrew/bin /usr/local/bin; do
    [[ -f "$dir/age" ]] || continue
    FOUND=$("$dir/age" --version 2>/dev/null) && [[ "$FOUND" == "v$VERSION" ]] && exit 0
    echo "age: $dir/age is ${FOUND:-broken} and hides the pinned $VERSION" >&2
    exit 1
done
echo "age: no program found after the install" >&2
exit 1
