DESCRIPTION="the rpaste command and its private image store"
NEEDS="python ssh"
LINKS="rpaste=.local/bin/rpaste"

setup() {
  (umask 077 && mkdir -p "$STATE_DIR/images")
}
