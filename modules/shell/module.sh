DESCRIPTION="ssh function for bash and zsh, plus other modules' shell functions"
LINKS="modules/shell/shell.sh=.config/rpaste/shell.sh"

# The rc file belongs to the user, so it is never edited.
verify() {
  local rc
  case "${SHELL:-}" in
    */bash) rc="$HOME/.bashrc" ;;
    *) rc="$HOME/.zshrc" ;;
  esac
  if grep -qs 'rpaste/shell\.sh' "$rc"; then
    ok "loaded from $rc"
  else
    missing "not loaded; add to $rc: [ -r ~/.config/rpaste/shell.sh ] && . ~/.config/rpaste/shell.sh"
  fi
}
