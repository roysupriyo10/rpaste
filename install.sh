#!/usr/bin/env bash
# Set up rpaste on this machine. Safe to re-run.
#
#   ./install.sh                 set up every module that fits here, and every agent
#   ./install.sh --config FILE   set up what FILE declares (see below)
#   ./install.sh --check         only check; change nothing
#   ./install.sh --list          show the modules and agents, and what they need
#   ./install.sh --deps          show the packages needed here, for this package manager
#   --skip a,b                   leave these modules out (also RPASTE_SKIP="a b")
#   --path-only                  leave out native clipboard support (also RPASTE_NATIVE=0)
#
# A config file declares what to set up:
#   modules core ssh shell tmux
#   agents claude codex
# A declared module that doesn't fit a machine (native-macos on Linux) is
# skipped there. Agents that are no longer declared are turned off.
#
# Exits 1 when something required is still missing. Runs on Linux (pacman, dnf
# or Homebrew) and macOS (Homebrew), including macOS's Bash 3.2.
#
# Each modules/<name>/module.sh sets DESCRIPTION, and optionally SYSTEMS
# ("Linux", "Darwin" or both), NEEDS (names from deps.table) and LINKS
# ("<file in this repo>=<path under $HOME>" pairs). It may also define fits
# (print why and return 1 when it doesn't apply), setup and verify (report
# with ok and missing).
set -uo pipefail

ROOT="$(CDPATH= cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
OS="$(uname -s)"
NATIVE="${RPASTE_NATIVE:-1}"
SKIP="${RPASTE_SKIP:-}"
ACTION=install
CONFIG=""
PROBLEMS=0
CONFIG_DIR="$HOME/.config/rpaste"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/rpaste"
ETC_SSH="${RPASTE_ETC_SSH:-/etc/ssh}" # overridden by the tests

# Noninteractive shells often lack these. Appended, so existing choices win.
PATH="$PATH:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin:/home/linuxbrew/.linuxbrew/bin"
export PATH

log() { printf 'rpaste: %s\n' "$*"; }
ok() { printf 'rpaste:   ok       %s\n' "$*"; }
note() { printf 'rpaste:   -        %s\n' "$*"; }
missing() {
  printf 'rpaste:   MISSING  %s\n' "$*" >&2
  PROBLEMS=$((PROBLEMS + 1))
}

# A check never stops to ask for a password.
as_root() {
  if [ "$(id -u)" = 0 ]; then
    "$@"
  elif [ "$ACTION" = install ]; then
    sudo "$@"
  else
    sudo -n "$@" 2>/dev/null
  fi
}

# Fedora-family systems keep some files readable by root only.
peek() {
  local path=$1
  shift
  if [ -r "$path" ]; then "$@"; else as_root "$@"; fi
}

# --- dependencies (deps.table) ----------------------------------------------

dep_field() {
  awk -v name="$1" -v field="$2" '$1 == name { print $field; exit }' "$ROOT/deps.table"
}

dep_known() {
  [ -n "$(dep_field "$1" 1)" ]
}

dep_label() {
  awk -v name="$1" '$1 == name {
    for (i = 7; i <= NF; i++) printf "%s%s", $i, (i < NF ? " " : "")
    exit
  }' "$ROOT/deps.table"
}

# dep_package <dependency> <pacman|dnf|brew> — its package name there.
dep_package() {
  local column package
  case "$2" in
    pacman) column=3 ;;
    dnf) column=4 ;;
    brew) column=5 ;;
    *) return 0 ;;
  esac
  package=$(dep_field "$1" "$column")
  [ "$package" = - ] || printf '%s\n' "$package"
}

dep_present() {
  case "$(dep_field "$1" 2)" in
    python39) python3 -c 'import sys; sys.exit(sys.version_info < (3, 9))' ;;
    # Skips the optional xclip shim, which is rpaste itself.
    real-xclip) "$ROOT/rpaste" real-xclip ;;
    # /usr/bin/clang exists without the tools and opens a dialog when run.
    apple-clt) xcode-select -p && command -v clang ;;
    "") false ;;
    *) command -v "$(dep_field "$1" 2)" ;;
  esac >/dev/null 2>&1
}

package_managers() {
  local manager
  for manager in pacman dnf brew; do
    [ "$OS" = Linux ] || [ "$manager" = brew ] || continue
    command -v "$manager" >/dev/null 2>&1 && echo "$manager"
  done
  return 0
}

# Homebrew can belong to a separate account, and only its owner may install.
brew_install() {
  local brew cellar owner
  brew=$(command -v brew) || return 1
  cellar="$(dirname "$(dirname "$brew")")/Cellar"
  if [ ! -d "$cellar" ] || [ -w "$cellar" ]; then
    "$brew" install "$1"
  else
    owner=$(ls -ld "$cellar" | awk '{ print $3 }')
    # The owner may not be able to read the current directory.
    (cd / && sudo -Hu "$owner" "$brew" install "$1")
  fi
}

install_dep() {
  local manager package
  for manager in $(package_managers); do
    package=$(dep_package "$1" "$manager")
    [ -n "$package" ] || continue
    log "installing $package ($manager)"
    case "$manager" in
      pacman) as_root pacman -S --needed --noconfirm "$package" ;;
      dnf) as_root dnf install -y "$package" ;;
      brew) brew_install "$package" ;;
    esac
    hash -r
    if dep_present "$1"; then return 0; fi
  done
  return 1
}

# --- links ------------------------------------------------------------------

install_link() {
  local source=$1 target=$2 previous
  previous=$(readlink "$target" 2>/dev/null) || previous=""
  [ "$previous" != "$source" ] || return 0
  # A real file here is somebody else's; the check reports it.
  if [ -e "$target" ] && [ ! -L "$target" ]; then return 0; fi
  mkdir -p "$(dirname "$target")" && ln -sfn "$source" "$target" || return 0
  log "linked $target${previous:+ (was $previous)}"
}

check_link() {
  if [ "$(readlink "$2" 2>/dev/null)" = "$1" ]; then
    ok "$2"
  elif [ -e "$2" ] && [ ! -L "$2" ]; then
    missing "$2 is a separate file; move it away and run install.sh again"
  else
    missing "$2"
  fi
}

# --- modules ----------------------------------------------------------------

module_names() {
  echo core
  ls "$ROOT/modules" | grep -vx core
}

module_known() {
  [ -f "$ROOT/modules/$1/module.sh" ]
}

load_module() {
  DESCRIPTION=""
  SYSTEMS="Linux Darwin"
  NEEDS=""
  LINKS=""
  unset -f fits setup verify 2>/dev/null
  MODULE_DIR="$ROOT/modules/$1"
  . "$MODULE_DIR/module.sh"
}

# Prints why when the module doesn't apply here.
module_fits() (
  load_module "$1"
  case " $SYSTEMS " in
    *" $OS "*) ;;
    *)
      echo "only for $SYSTEMS"
      exit 1
      ;;
  esac
  if declare -F fits >/dev/null; then fits; fi
)

module_skipped() {
  case " $(printf '%s' "$SKIP" | tr ',' ' ') " in
    *" $1 "*) return 0 ;;
  esac
  case "$1" in
    native-*) [ "$NATIVE" != 1 ] ;;
    *) return 1 ;;
  esac
}

DECLARED_MODULES=""
DECLARED_AGENTS=""

read_config() {
  local line kind rest
  [ -r "$CONFIG" ] || {
    log "cannot read $CONFIG" >&2
    return 1
  }
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%%#*}
    read -r kind rest <<<"$line"
    case "${kind:-}" in
      "") ;;
      modules) DECLARED_MODULES="$DECLARED_MODULES $rest" ;;
      agents) DECLARED_AGENTS="$DECLARED_AGENTS $rest" ;;
      *)
        log "unknown line in $CONFIG: $line" >&2
        return 1
        ;;
    esac
  done <"$CONFIG"
}

# The modules to act on here. core is always part of it.
selected_modules() {
  local name candidates
  if [ -n "$CONFIG" ]; then
    candidates="core $DECLARED_MODULES"
  else
    candidates=$(module_names)
  fi
  for name in $(printf '%s\n' $candidates | awk '!seen[$0]++'); do
    module_known "$name" || continue
    module_skipped "$name" && continue
    module_fits "$name" >/dev/null || continue
    echo "$name"
  done
}

install_module() (
  local dep pair
  load_module "$1"
  for dep in $NEEDS; do
    dep_present "$dep" || install_dep "$dep" || true
  done
  for pair in $LINKS; do
    install_link "$ROOT/${pair%%=*}" "$HOME/${pair#*=}"
  done
  if declare -F setup >/dev/null; then setup; fi
  exit 0
)

# Exits with the number of problems found.
check_module() (
  local dep pair
  PROBLEMS=0
  load_module "$1"
  log "$1: $DESCRIPTION"
  for dep in $NEEDS; do
    if dep_present "$dep"; then ok "$(dep_label "$dep")"; else missing "$(dep_label "$dep")"; fi
  done
  for pair in $LINKS; do
    check_link "$ROOT/${pair%%=*}" "$HOME/${pair#*=}"
  done
  if declare -F verify >/dev/null; then verify; fi
  exit "$PROBLEMS"
)

# --- agents -----------------------------------------------------------------

agent_names() {
  ls "$ROOT/agents" | sed -n 's/\.conf$//p'
}

selected_agents() {
  local name
  if [ -n "$CONFIG" ]; then
    for name in $DECLARED_AGENTS; do
      [ -f "$ROOT/agents/$name.conf" ] && echo "$name"
    done
  else
    agent_names
  fi
  return 0
}

# Agents rpaste ships but this machine shouldn't use any more.
undeclared_agent_links() {
  local link
  for link in "$CONFIG_DIR"/agents/*.conf; do
    [ -L "$link" ] || continue
    case "$(readlink "$link")" in
      "$ROOT"/agents/*) ;;
      *) continue ;;
    esac
    selected_agents | grep -qx "$(basename "$link" .conf)" || echo "$link"
  done
}

install_agents() {
  local name link
  for name in $(selected_agents); do
    install_link "$ROOT/agents/$name.conf" "$CONFIG_DIR/agents/$name.conf"
  done
  for link in $(undeclared_agent_links); do
    rm -f "$link" && log "turned off $(basename "$link" .conf)"
  done
}

check_agents() {
  local name link
  log "agents: how each agent app receives images"
  for name in $(selected_agents); do
    check_link "$ROOT/agents/$name.conf" "$CONFIG_DIR/agents/$name.conf"
    command -v "$name" >/dev/null 2>&1 || note "$name: the app isn't installed here"
  done
  for link in $(undeclared_agent_links); do
    missing "$(basename "$link" .conf) is still on but no longer declared"
  done
  for link in "$CONFIG_DIR"/agents/*.conf; do
    [ -f "$link" ] && [ ! -L "$link" ] && note "$(basename "$link" .conf): your own agent file"
  done
  return 0
}

# --- reports ----------------------------------------------------------------

list() {
  local name reason state selected
  selected=" $(selected_modules | tr '\n' ' ') "
  log "modules on $OS $(uname -m)$([ -z "$CONFIG" ] || echo ", as declared in $CONFIG")"
  for name in $(module_names); do
    reason=$(module_fits "$name")
    if case "$selected" in *" $name "*) true ;; *) false ;; esac; then
      state=on
    elif module_skipped "$name"; then
      state="off: skipped"
    elif [ -n "$reason" ]; then
      state="off: $reason"
    else
      state="off: not declared"
    fi
    (
      load_module "$name"
      printf '  %-14s %-34s needs: %-24s %s\n' "$name" "$state" "${NEEDS:--}" "$DESCRIPTION"
    )
  done
  log "agents"
  for name in $(agent_names); do
    if selected_agents | grep -qx "$name"; then state=on; else state="off: not declared"; fi
    printf '  %-14s %-34s %s\n' "$name" "$state" \
      "$(grep -E '^[a-z_]+ *=' "$ROOT/agents/$name.conf" | tr -d ' ' | tr '\n' ' ')"
  done
}

deps() {
  local manager dep package state
  manager=$(package_managers | head -n 1)
  log "packages for the modules on here, using ${manager:-no package manager}"
  for dep in $(for name in $(selected_modules); do (load_module "$name" && echo $NEEDS); done | tr ' ' '\n' | awk 'NF && !seen[$0]++'); do
    package=$(dep_package "$dep" "$manager")
    if dep_present "$dep"; then state=installed; else state=missing; fi
    printf '  %-14s %-24s %s\n' "$dep" "${package:--}" "$state"
  done
}

# --- main -------------------------------------------------------------------

main() {
  local name count
  while [ $# -gt 0 ]; do
    case "$1" in
      --check) ACTION=check ;;
      --list) ACTION=list ;;
      --deps) ACTION=deps ;;
      --path-only) NATIVE=0 ;;
      --skip)
        SKIP="$SKIP ${2:-}"
        shift
        ;;
      --skip=*) SKIP="$SKIP ${1#--skip=}" ;;
      --config)
        CONFIG=${2:-}
        shift
        ;;
      --config=*) CONFIG=${1#--config=} ;;
      -h | --help)
        sed -n '2,19p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
        return 0
        ;;
      *)
        log "unknown option: $1" >&2
        return 2
        ;;
    esac
    shift
  done
  case "$OS" in
    Linux | Darwin) ;;
    *)
      log "unsupported system: $OS" >&2
      return 1
      ;;
  esac
  if [ -n "$CONFIG" ]; then read_config || return 2; fi
  for name in $DECLARED_MODULES $(printf '%s' "$SKIP" | tr ',' ' '); do
    module_known "$name" || missing "there is no module named $name"
  done
  for name in $DECLARED_AGENTS; do
    [ -f "$ROOT/agents/$name.conf" ] || missing "there is no agent file agents/$name.conf"
  done
  for name in $(module_names); do
    (load_module "$name" && for dep in $NEEDS; do dep_known "$dep" || echo "$dep"; done) |
      while read -r dep; do log "module $name needs $dep, which deps.table doesn't list" >&2; done
  done

  case "$ACTION" in
    list)
      list
      return 0
      ;;
    deps)
      deps
      return 0
      ;;
    install)
      for name in $(selected_modules); do install_module "$name"; done
      install_agents
      ;;
  esac

  log "version $(git -C "$ROOT" describe --always --dirty 2>/dev/null || echo unknown) on $OS $(uname -m)"
  for name in $(selected_modules); do
    check_module "$name"
    count=$?
    PROBLEMS=$((PROBLEMS + count))
  done
  check_agents
  if [ "$PROBLEMS" -gt 0 ]; then
    log "$PROBLEMS thing(s) still missing" >&2
    return 1
  fi
  log "ready"
}

# Sourcing defines the functions without running anything (used by the tests).
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
