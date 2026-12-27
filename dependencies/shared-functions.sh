#!/bin/bash

# Shared dependencies for dotfiles scripts
# This file contains functions that are used across multiple installation scripts

# Simplified function for parallel execution
run_script_parallel() {
    local script_path="$1"
    local script_name=$(basename "$script_path")
    
    # Create a temporary output file for this script
    local temp_output="/tmp/script_output_$$_$(basename "$script_path").log"
    
    # Completely disable terminal formatting for child scripts
    # This prevents individual scripts from corrupting the terminal
    export TERM=dumb
    export NO_COLOR=1
    export DISABLE_COLORS=1
    
    # Run the script and capture exit code, suppressing all terminal control sequences
    if env TERM=dumb NO_COLOR=1 . "$script_path" >"$temp_output" 2>&1; then
        echo "[OK] $script_name completed successfully"
        rm -f "$temp_output"
        return 0
    else
        local exit_code=$?
        echo "[FAIL] $script_name failed (exit code: $exit_code)"
        echo "$script_path" >> "$FAILURE_LOG" 2>/dev/null || true
        rm -f "$temp_output"
        return 1
    fi
}

# APT recovery functions
# Seconds apt waits for the dpkg frontend lock. apt-fast drives apt-get, which defaults to 0.
export APT_LOCK_WAIT=300

# apt-fast exits when its lock file merely exists, so clear it only when no process holds the flock.
unlock-apt-fast() {
    local lock=/tmp/apt-fast.lock
    [[ -e $lock ]] || return 0
    sudo flock -n "$lock" true 2>/dev/null && sudo rm -f "$lock"
}

# Repair an interrupted dpkg run. dpkg and apt locks are fcntl locks; never delete them.
recover-apt() {
    unlock-apt-fast
    sudo dpkg --configure -a &>/dev/null
    sudo DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=$APT_LOCK_WAIT install -f -y &>/dev/null
}

# Keep stderr only when an installer is capturing logs (CAPTURE_OUTPUT set).
run-apt-command() {
    if [[ -n "${CAPTURE_OUTPUT:-}" ]]; then "$@"; else "$@" 2>/dev/null; fi
}

# Run an apt front end once, recover, then retry once. The 30s SIGTERM grace lets dpkg finish a package.
apt-with-recovery() {
    local manager=$1; shift
    local cmd=("$HOME/dotfiles/timeout" -t 900 -d 30 sudo DEBIAN_FRONTEND=noninteractive "$manager" -o DPkg::Lock::Timeout=$APT_LOCK_WAIT "$@" -y)
    run-apt-command "${cmd[@]}" || { recover-apt && run-apt-command "${cmd[@]}"; }
}

# The Coder image pins Redis 7.2; Redis 8 rewrites ~/var/redis/dump.rdb in a format 7.2 cannot load after the next restart.
hold-image-pinned-packages() {
    local package status
    for package in redis-server redis-tools; do
        status=$(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null) || continue
        [[ "$status" == installed ]] || continue
        sudo apt-mark -o DPkg::Lock::Timeout=$APT_LOCK_WAIT hold "$package" >/dev/null || return 1
    done
}

safer-apt() {
    apt-with-recovery apt "$@"
}

safer-apt-fast() {
    # Fall back to plain apt when apt-fast isn't installed (e.g., its PPA was unreachable
    # during dependency install). Keeps callers transparent to the missing binary.
    if ! command -v apt-fast >/dev/null 2>&1; then
        safer-apt "$@"
        return $?
    fi
    apt-with-recovery apt-fast "$@"
}

# Retry add-apt-repository on transient failures (e.g., launchpad PPA 504 / connection-refused).
# Returns 0 on success, non-zero after exhausting retries (caller can choose to ignore).
safer-add-apt-repository() {
    local repo="$1"
    local max_attempts=3
    local attempt=1
    local delay=5
    while (( attempt <= max_attempts )); do
        if sudo DEBIAN_FRONTEND=noninteractive add-apt-repository -y "$repo"; then
            return 0
        fi
        echo "add-apt-repository attempt $attempt failed for $repo; retrying in ${delay}s..." >&2
        sleep "$delay"
        delay=$(( delay * 2 ))
        (( attempt++ ))
    done
    echo "add-apt-repository failed for $repo after $max_attempts attempts; continuing without it" >&2
    return 1
}

# Safe tput function that falls back to empty strings if tput fails
safe_tput() {
    if command -v tput >/dev/null 2>&1 && tput "$@" 2>/dev/null; then
        return 0
    else
        return 1
    fi
}

# Detect system architecture and output the appropriate string for download URLs.
# Usage: get_arch [format]
#   format: "uname" (default) → x86_64/aarch64
#           "deb"             → amd64/arm64
#           "go"              → amd64/arm64
get_arch() {
    local format="${1:-uname}"
    local machine
    machine=$(uname -m)
    case "$format" in
        deb|go)
            case "$machine" in
                x86_64)  echo "amd64" ;;
                aarch64|arm64) echo "arm64" ;;
                *) echo "$machine" ;;
            esac
            ;;
        *)
            case "$machine" in
                aarch64) echo "aarch64" ;;
                arm64)   echo "aarch64" ;;
                *)       echo "$machine" ;;
            esac
            ;;
    esac
}

# resolve a github token from env or the gh cli, empty if none available
# never echoed to logs; callers pass it to curl only through gh_curl_auth_config
gh_token() {
    if [[ -n "${GITHUB_TOKEN:-}" ]]; then printf '%s' "${GITHUB_TOKEN}"; return 0; fi
    if [[ -n "${GH_TOKEN:-}" ]]; then printf '%s' "${GH_TOKEN}"; return 0; fi
    # when install.sh runs as root, gh's config lives under the original user
    if [[ "$(id -u)" -eq 0 && -n "${ORIGINAL_USER:-}" && "${ORIGINAL_USER}" != "root" ]]; then
        sudo -u "${ORIGINAL_USER}" -H gh auth token 2>/dev/null || true
    elif command -v gh >/dev/null 2>&1; then
        gh auth token 2>/dev/null || true
    fi
}

# callers feed this to `curl -q -K -` on stdin, so the token is never a process argument
gh_curl_auth_config() (
    # the subshell keeps the token out of a bash -x trace and leaves the caller's trace setting alone
    { set +x; } 2>/dev/null
    token="$(gh_token)"
    # a token with other characters could add curl options, so it is not used
    if [[ "$token" =~ ^[A-Za-z0-9_.-]+$ ]]; then
        printf 'header = "Authorization: Bearer %s"\n' "$token"
    elif [[ -n "$token" ]]; then
        echo "gh_curl_auth_config: ignoring a malformed github token" >&2
    fi
)

# echo the latest release version (no leading v) for owner/repo, or fail loudly
# dodges the 60/hr unauth api limit: prefers authenticated gh, else the
# github.com tag redirect, which is a plain redirect and not the metered api
gh_latest_version() {
    local repo="$1" ver=""
    if [[ -z "$repo" ]]; then
        echo "gh_latest_version: usage: gh_latest_version <owner/repo>" >&2
        return 2
    fi
    # gh api prints its error body to stdout and exits nonzero on 404/ratelimit,
    # so reset ver on failure or we'd treat the error json as a version
    if command -v gh >/dev/null 2>&1; then
        ver=$(gh api "repos/${repo}/releases/latest" --jq '.tag_name' 2>/dev/null) || ver=""
    fi
    if [[ -z "$ver" || "$ver" == "null" ]]; then
        ver=$(curl -q -fsSI -K - "https://github.com/${repo}/releases/latest" <<<"$(gh_curl_auth_config)" 2>/dev/null \
                | grep -i '^location:' | sed -E 's#.*/tag/v?([^[:space:]]+).*#\1#' | tr -d '\r')
    fi
    ver="${ver#v}"
    if [[ -z "$ver" ]]; then
        echo "gh_latest_version: could not resolve latest release for ${repo}" >&2
        return 1
    fi
    printf '%s\n' "$ver"
}

# download a url to a file with auth, retries, and hard failure on any error
# usage: gh_download <url> <dest>
gh_download() {
    local url="$1" dest="$2"
    if [[ -z "$url" || -z "$dest" ]]; then
        echo "gh_download: usage: gh_download <url> <dest>" >&2
        return 2
    fi
    # curl strips this header on cross-host redirects (the release cdn), so it
    # only ever reaches api/github.com where it lifts the rate limit
    if ! curl -q -fsSL --retry 3 --retry-delay 2 -K - -o "$dest" "$url" <<<"$(gh_curl_auth_config)"; then
        echo "gh_download: failed to download ${url}" >&2
        return 1
    fi
    if [[ ! -s "$dest" ]]; then
        echo "gh_download: downloaded empty file from ${url}" >&2
        return 1
    fi
}

# Export all functions for use in child scripts
export -f run_script_parallel
export -f unlock-apt-fast
export -f recover-apt
export -f run-apt-command
export -f apt-with-recovery
export -f hold-image-pinned-packages
export -f safer-apt
export -f safer-apt-fast
export -f safer-add-apt-repository
export -f safe_tput
export -f get_arch
export -f gh_token
export -f gh_curl_auth_config
export -f gh_latest_version
export -f gh_download

# Set up environment variables if not already set
if [[ -z "$DOTFILES_FOLDER" ]]; then
    export DOTFILES_FOLDER=$HOME/dotfiles
fi
