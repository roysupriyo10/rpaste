DESCRIPTION="clipboard library that lets macOS agents paste images natively"
SYSTEMS="Darwin"
NEEDS="clang"

setup() {
  "$ROOT/rpaste" inject-build || true
}

verify() {
  local file
  for file in rpaste-get rpaste-inject.dylib; do
    if [ -f "$STATE_DIR/$file" ]; then ok "$file"; else missing "$file (built from source here)"; fi
  done
}
