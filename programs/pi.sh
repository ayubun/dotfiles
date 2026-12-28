#!/bin/bash

# The versioned npm prefix avoids read-only system npm installations.

set -euo pipefail

pi_prefix_root() { printf '%s\n' "${PI_PREFIX_ROOT:-$HOME/.local/share/ai-brain/pi}"; }

pi_pinned_version() {
  local pin_file="${1:-$HOME/ai-brain/adapters/pi/pi-version}"
  local version
  version="$(tr -d '[:space:]' <"$pin_file")"
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { printf 'pi.sh: bad pin %s\n' "$version" >&2; return 1; }
  printf '%s\n' "$version"
}

load_pi_nvm() {
  export NVM_DIR="$HOME/.nvm"
  if [[ -s "$NVM_DIR/nvm.sh" ]]; then
    set +u
    source "$NVM_DIR/nvm.sh" --no-use || true
    nvm use default >/dev/null 2>&1 || true
    set -u
  fi
}

ensure_pi_node() {
  local message="${1:-pi.sh: node is required to install pi; install Node or configure the nvm default}"
  command -v node >/dev/null 2>&1 || load_pi_nvm
  command -v node >/dev/null 2>&1 || { printf '%s\n' "$message" >&2; return 1; }
}

write_pi_launcher() {
  local launcher="$1" binary="$2" node="$3" content
  local node_file="$(dirname "$launcher")/.pi-node"
  printf -v content '#!/bin/bash\nnode=%q\nif [[ ! -x "$node" ]]; then\n  node="$(command -v node)" || {\n    printf "%%s\\n" %q >&2\n    exit 127\n  }\nfi\nexport PATH="${PATH:+$PATH:}"%q\nexec "$node" %q "$@"\n' \
    "$node" "pi: pinned node $node is missing; rerun ~/dotfiles/programs/pi.sh" "$(dirname "$node")" "$binary"
  if ! cmp -s "$launcher" <(printf '%s' "$content"); then
    printf '%s' "$content" >"$launcher.tmp" || return 1
    chmod +x "$launcher.tmp" || return 1
    mv "$launcher.tmp" "$launcher" || return 1
  fi
  if ! cmp -s "$node_file" <(printf '%s\n' "$node"); then
    printf '%s\n' "$node" >"$node_file.tmp" || return 1
    mv "$node_file.tmp" "$node_file" || return 1
  fi
}

refresh_pi_launcher() {
  local link="$HOME/.local/bin/pi" binary launcher node_file node=""
  [[ -L "$link" ]] || return 0
  binary="$(readlink "$link")"
  case "$binary" in
    "$(pi_prefix_root)"/*/bin/pi|"$(pi_prefix_root)"/*/bin/pi-launcher) ;;
    *) return 0 ;;
  esac
  binary="$(dirname "$binary")/pi"
  [[ -x "$binary" ]] || return 0
  node_file="$(dirname "$binary")/.pi-node"
  [[ ! -r "$node_file" ]] || node="$(<"$node_file")"
  if [[ ! -x "$node" ]]; then
    ensure_pi_node "warning: pi launcher refresh skipped; no node found; keeping the existing launcher" || return 0
    node="$(command -v node)"
  fi
  launcher="${binary}-launcher"
  write_pi_launcher "$launcher" "$binary" "$node" || return 1
  [[ "$(readlink "$link")" == "$launcher" ]] || ln -sfn "$launcher" "$link"
}

install_pi() {
  local version="$1" root="$2" link="$3"
  local prefix="$root/$version"
  local binary="$prefix/bin/pi"
  local launcher="$prefix/bin/pi-launcher" node
  local manifest="$prefix/lib/node_modules/@earendil-works/pi-coding-agent/package.json"
  local installed_version=""
  ensure_pi_node || return 1
  node="$(command -v node)"
  if [[ -f "$manifest" ]]; then
    installed_version="$(node -p 'require(process.argv[1]).version' "$manifest" 2>/dev/null)" || installed_version=""
  fi
  if [[ ! -x "$binary" || "$installed_version" != "$version" ]]; then
    command -v npm >/dev/null 2>&1 || load_pi_nvm
    command -v npm >/dev/null 2>&1 || { printf 'pi.sh: npm is required to install pi; install npm or configure the nvm default\n' >&2; return 1; }
    node="$(command -v node)"
    rm -rf "$prefix.tmp"
    npm install -g --prefix "$prefix.tmp" "@earendil-works/pi-coding-agent@$version" || return 1
    write_pi_launcher "$prefix.tmp/bin/pi-launcher" "$binary" "$node" || return 1
    rm -rf "$prefix.old"
    if [[ -e "$prefix" ]]; then
      mv "$prefix" "$prefix.old" || return 1
    fi
    if ! mv "$prefix.tmp" "$prefix"; then
      if [[ -e "$prefix.old" ]]; then
        mv "$prefix.old" "$prefix" || return 1
      fi
      return 1
    fi
    rm -rf "$prefix.old"
  fi
  write_pi_launcher "$launcher" "$binary" "$node" || return 1
  mkdir -p "$(dirname "$link")"
  [[ "$(readlink "$link" 2>/dev/null)" == "$launcher" ]] || ln -sfn "$launcher" "$link"
}

# ai-brain.sh runs before pi is installed, so generate again after the binary exists.
link_pi() {
  local reconciler="$1" cli="$2"
  bash "$reconciler"
  if [[ ! -x "$cli" ]]; then
    printf 'warning: ai-brain generate did not run; pi skills and agents are linked on the next update\n' >&2
  elif ! "$cli" generate; then
    printf 'warning: ai-brain generate failed; pi skills and agents may be stale\n' >&2
    return 1
  fi
}

manifest_version() {
  sed -n 's/.*"version": *"\([0-9][^"]*\)".*/\1/p' "$1/lib/node_modules/@earendil-works/pi-coding-agent/package.json" 2>/dev/null | head -n 1 || true
}

# The kernel frees this lock when the holder ends, and macOS has no flock command. Exit 75 means busy.
run_locked() {
  local root="$1"
  shift
  [[ -d "$root" ]] || mkdir -p "$root" || return 1
  /usr/bin/perl -e 'use Fcntl ":flock"; $^F = 255; open(my $file, ">>", shift) or exit 1; flock($file, LOCK_EX | LOCK_NB) or exit 75; exec @ARGV or exit 1' \
    "$root/.install-lock" "$@"
}

write_update_state() {
  local file="$1"
  printf '{"schema":1,"status":"%s","wanted":"%s","installed":"%s","reason":"%s","at":"%s"}\n' \
    "$2" "$3" "$4" "$5" "$(date -u +%FT%TZ)" >"$file.tmp" || return 1
  mv "$file.tmp" "$file"
}

state_is() { grep -q "\"status\":\"$2\",\"wanted\":\"$3\"" "$1" 2>/dev/null; }

# Only the version on the fetched main branch is approved, not an edit in the checkout.
approved_pi_version() {
  local version
  version="$(git -C "$HOME/ai-brain" show refs/remotes/origin/main:adapters/pi/pi-version 2>/dev/null | tr -d '[:space:]')" || return 1
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  printf '%s\n' "$version"
}

pi_passes_checks() {
  local output
  output="$("$1" --version)" && [[ "$output" == "$2" ]] && (cd "$HOME" && "$3" check --pi "$1")
}

# A rename is atomic on Linux and macOS, and `mv` has no common option that replaces a link to a directory.
switch_link() {
  ln -sfn "$1" "$2.new" && /usr/bin/perl -e 'rename($ARGV[0], $ARGV[1]) or exit 1' "$2.new" "$2"
}

pi_link_is_current() {
  local version="$1" root="$2" link="$3"
  [[ "$(readlink "$link")" == "$root/$version/bin/pi-launcher" && -x "$link" && -x "$root/$version/bin/pi" && "$(manifest_version "$root/$version")" == "$version" ]]
}

# The live link moves only after every check passed, so an interrupted run leaves the old version in use.
update_pi() {
  local version="$1" root="$2" link="$3" cli="$4" state="$5"
  local target installed node_file reason="" log="$state.log" candidate="$root/.candidate"
  target="$(readlink "$link")"
  installed="$(manifest_version "$(dirname "$(dirname "$target")")")"
  node_file="$(dirname "$target")/.pi-node"
  [[ ! -r "$node_file" ]] || PATH="$(dirname "$(<"$node_file")"):$PATH"
  if [[ -e "$root/$version" && "$(manifest_version "$root/$version")" != "$version" ]]; then
    reason="the version directory holds another version"
  elif ! install_pi "$version" "$root" "$candidate" >"$log" 2>&1; then
    reason="install failed"
  elif ! pi_passes_checks "$candidate" "$version" "$cli" >>"$log" 2>&1; then
    reason="checks failed"
  elif [[ "$(approved_pi_version)" != "$version" ]]; then
    # The approval changed during the install, and the next tick handles the new version.
    rm -f "$candidate"
    return 0
  elif ! switch_link "$root/$version/bin/pi-launcher" "$link"; then
    reason="the link did not change"
  fi
  rm -f "$candidate"
  if [[ -n "$reason" ]]; then
    write_update_state "$state" failed "$version" "$installed" "$reason"
    printf 'pi update to %s failed (%s); %s stays in use; see %s\n' "$version" "$reason" "${installed:-the old link}" "$log" >&2
    return 1
  fi
  write_update_state "$state" ok "$version" "$version" ""
  printf 'pi updated from %s to %s\n' "${installed:-a broken install}" "$version"
}

# Each cron tick calls this. It returns fast when the approved version is in use.
update_pi_if_needed() {
  local root="$1" link="$2" cli="$3" state="$4" version target status=0
  [[ -L "$link" ]] || return 0
  target="$(readlink "$link")"
  case "$target" in "$root"/*/bin/*) ;; *) return 0 ;; esac
  version="$(approved_pi_version)" || return 0
  mkdir -p "$(dirname "$state")" && [[ ! -e "$state" || -w "$state" ]] || return 0
  # A failed state stays until the checks pass, also when the live link already names the version.
  if pi_link_is_current "$version" "$root" "$link" && ! state_is "$state" failed "$version"; then
    state_is "$state" ok "$version" || write_update_state "$state" ok "$version" "$version" ""
    return
  fi
  # The extensions are links into the checkout, so a new pi waits for the adapter that was approved with it.
  git -C "$HOME/ai-brain" diff --quiet refs/remotes/origin/main -- adapters/pi 2>/dev/null || return 0
  if state_is "$state" failed "$version" && [[ -n "$(find "$state" -mmin -360)" ]]; then
    return 0
  fi
  run_locked "$root" "$BASH" "${BASH_SOURCE[0]}" --update-locked "$version" "$root" "$link" "$cli" "$state" || status=$?
  [[ "$status" -eq 75 ]] || return "$status"
}

main() {
  local root link="$HOME/.local/bin/pi" cli="$HOME/.local/bin/ai-brain" state="$HOME/.local/state/ai-brain/pi-update.json" version
  root="$(pi_prefix_root)"
  case "${1:-}" in
    --refresh-launcher)
      [[ -L "$link" ]] || return 0
      run_locked "$root" "$BASH" "${BASH_SOURCE[0]}" --refresh-locked || [[ $? -eq 75 ]]
      return
      ;;
    --refresh-locked) refresh_pi_launcher; return ;;
    --update) update_pi_if_needed "$root" "$link" "$cli" "$state"; return ;;
    --update-locked) update_pi "${@:2}"; return ;;
    --install-locked) install_pi "${@:2}"; return ;;
  esac
  version="$(pi_pinned_version)"
  if [[ $UID -eq 0 && -n "${ORIGINAL_USER:-}" && "$ORIGINAL_USER" != "root" ]]; then
    sudo -u "$ORIGINAL_USER" -H bash "${BASH_SOURCE[0]}"
    return
  fi
  if [[ "$(readlink "$link" 2>/dev/null)" == "$root"/* ]] && "$link" --version >/dev/null 2>&1; then
    # A working install changes only through the checks. A manual run skips the wait after a failure.
    rm -f "$state"
    update_pi_if_needed "$root" "$link" "$cli" "$state"
  elif ! run_locked "$root" "$BASH" "${BASH_SOURCE[0]}" --install-locked "$version" "$root" "$link"; then
    printf 'pi.sh: the install failed or another install runs\n' >&2
    return 1
  fi
  link_pi "$HOME/dotfiles/dependencies/reconcile-pi-links.bash" "$cli"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
