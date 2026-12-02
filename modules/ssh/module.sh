DESCRIPTION="ssh wrapper that adds the clipboard tunnel; server setting where this machine accepts SSH"
NEEDS="ssh"
LINKS="modules/ssh/ssh=.local/bin/ssh modules/ssh/rssh=.local/bin/rssh"

SSHD_DROPIN="$ETC_SSH/sshd_config.d/50-rpaste.conf"

# Without host keys the server has never been set up, so nothing can connect.
has_ssh_server() {
  local key
  command -v sshd >/dev/null 2>&1 && [ -f "$ETC_SSH/sshd_config" ] || return 1
  for key in "$ETC_SSH"/ssh_host_*_key; do
    [ ! -e "$key" ] || return 0
  done
  return 1
}

sshd_reads_dropins() {
  peek "$ETC_SSH/sshd_config" grep -qiE \
    '^[[:space:]]*Include[[:space:]]+([^[:space:]]*/)?sshd_config\.d/\*' "$ETC_SSH/sshd_config"
}

dropin_current() {
  peek "$ETC_SSH/sshd_config.d" cmp -s "$MODULE_DIR/sshd.conf" "$SSHD_DROPIN"
}

write_dropin() {
  # Numeric ids: root's group is "wheel" on macOS.
  as_root install -m 644 -o 0 -g 0 "$1" "$SSHD_DROPIN"
}

reload_sshd() {
  # launchd starts a fresh sshd for each connection, so macOS needs no reload.
  [ "$OS" = Linux ] && command -v systemctl >/dev/null 2>&1 || return 0
  local unit
  for unit in sshd ssh; do
    if systemctl is-active --quiet "$unit" 2>/dev/null; then
      as_root systemctl reload "$unit"
      return
    fi
  done
}

# Adds one file and edits none. A configuration sshd rejects is undone.
setup() {
  local work previous=0
  has_ssh_server && sshd_reads_dropins && ! dropin_current || return 0
  if ! as_root "$(command -v sshd)" -t; then
    log "sshd already rejects its configuration; leaving it alone" >&2
    return 0
  fi
  work=$(mktemp -d) || return 0
  if peek "$ETC_SSH/sshd_config.d" test -e "$SSHD_DROPIN"; then
    previous=1
    if ! peek "$SSHD_DROPIN" cat "$SSHD_DROPIN" >"$work/previous"; then
      log "could not back up $SSHD_DROPIN; leaving it alone" >&2
      rm -rf "$work"
      return 0
    fi
  fi
  log "installing $SSHD_DROPIN"
  if write_dropin "$MODULE_DIR/sshd.conf" && as_root "$(command -v sshd)" -t; then
    reload_sshd || log "warning: could not reload the SSH server" >&2
  else
    log "sshd rejected the new setting; undoing it" >&2
    if [ "$previous" = 1 ]; then write_dropin "$work/previous"; else as_root rm -f "$SSHD_DROPIN"; fi
  fi
  rm -rf "$work"
}

verify() {
  if ! has_ssh_server; then
    ok "no SSH server here, so no server setting is needed"
  elif ! sshd_reads_dropins; then
    missing "SSH server setting; $ETC_SSH/sshd_config has no readable Include for sshd_config.d/*"
  elif dropin_current; then
    ok "SSH server setting"
  else
    missing "SSH server setting ($SSHD_DROPIN)"
  fi
}
