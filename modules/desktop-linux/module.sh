DESCRIPTION="read this Linux desktop's clipboard (Wayland and X11)"
SYSTEMS="Linux"
NEEDS="wl-clipboard xclip"

# A desktop is installed or running. DISPLAY alone isn't a sign of one: X11
# forwarding sets it on headless servers too.
fits() {
  local session
  for session in /usr/share/wayland-sessions/*.desktop /usr/share/xsessions/*.desktop; do
    [ ! -e "$session" ] || return 0
  done
  systemctl --user show-environment 2>/dev/null | grep -qE '^(WAYLAND_DISPLAY|DISPLAY)=' && return 0
  echo "no desktop session on this machine"
  return 1
}
