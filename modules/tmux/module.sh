DESCRIPTION="Ctrl+V and prefix+v/V paste keys in tmux"
NEEDS="tmux"
LINKS="modules/tmux/tmux.conf=.config/rpaste/tmux.conf"

setup() {
  if tmux has-session >/dev/null 2>&1; then
    tmux source-file "$HOME/.config/rpaste/tmux.conf" || true
  fi
}

# tmux.conf belongs to the user, so it is never edited.
verify() {
  if grep -qs 'rpaste/tmux\.conf' "$HOME/.tmux.conf" "${XDG_CONFIG_HOME:-$HOME/.config}/tmux/tmux.conf"; then
    ok "loaded from tmux.conf"
  else
    missing "not loaded; add to tmux.conf: source-file -q ~/.config/rpaste/tmux.conf"
  fi
}
