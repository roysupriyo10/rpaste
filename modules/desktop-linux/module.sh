DESCRIPTION="read this Linux desktop's clipboard (Wayland and X11)"
SYSTEMS="Linux"
NEEDS="wl-clipboard xclip"

fits() {
  [ -z "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ] || return 0
  ls /usr/share/wayland-sessions/*.desktop /usr/share/xsessions/*.desktop >/dev/null 2>&1 \
    || { echo "no desktop session on this machine"; return 1; }
}
