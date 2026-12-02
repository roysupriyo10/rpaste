DESCRIPTION="kssh: kitty's ssh kitten with the clipboard tunnel"
LINKS="modules/kitty/kitty.sh=.config/rpaste/kitty.sh"

fits() {
  command -v kitten >/dev/null 2>&1 || command -v kitty >/dev/null 2>&1 \
    || [ -d /Applications/kitty.app ] || { echo "kitty is not installed"; return 1; }
}
