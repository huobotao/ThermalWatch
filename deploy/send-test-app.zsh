#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
REMOTE="${1:-${APP_SYNC_REMOTE:-}}"
TMP_DIR="$(/usr/bin/mktemp -d)"
APP_NAME="CodexReceiverTest.app"
APP_DIR="$TMP_DIR/$APP_NAME"

cleanup() {
  /bin/rm -rf "$TMP_DIR"
}
trap cleanup EXIT

if [[ -z "$REMOTE" ]]; then
  print -u2 -r -- "Usage: deploy/send-test-app.zsh user@other-mac.local"
  print -u2 -r -- "Or set APP_SYNC_REMOTE=user@other-mac.local"
  exit 2
fi

/bin/mkdir -p "$APP_DIR/Contents/MacOS"
/bin/cp /bin/echo "$APP_DIR/Contents/MacOS/CodexReceiverTest"
/bin/chmod +x "$APP_DIR/Contents/MacOS/CodexReceiverTest"
/bin/cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>CodexReceiverTest</string>
  <key>CFBundleDisplayName</key><string>CodexReceiverTest</string>
  <key>CFBundleIdentifier</key><string>com.codex.receiver-test</string>
  <key>CFBundleExecutable</key><string>CodexReceiverTest</string>
  <key>CFBundlePackageType</key><string>APPL</string>
</dict>
</plist>
PLIST

APP_SYNC_DESTINATION="$HOME/Applications" "$SCRIPT_DIR/send-app.zsh" "$REMOTE" "$APP_DIR" "com.codex.receiver-test"

print -r -- "==> Sent test app. On the peer Mac it should appear at:"
print -r -- "    ~/Applications/CodexReceiverTest.app"
