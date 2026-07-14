#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
INBOX="${1:-$HOME/IncomingApps}"
LABEL="com.codex.app-receiver"
STATE_DIR="$HOME/Library/Application Support/CodexAppReceiver"
BIN_DIR="$STATE_DIR/bin"
LOG_DIR="$STATE_DIR"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
RECEIVER="$BIN_DIR/app-receiver.zsh"

if [[ "$INBOX" != /* ]]; then
  INBOX="$HOME/$INBOX"
fi

/bin/mkdir -p "$INBOX" "$BIN_DIR" "$LOG_DIR" "$HOME/Library/LaunchAgents"
/usr/bin/ditto "$SCRIPT_DIR/app-receiver.zsh" "$RECEIVER"
/bin/chmod +x "$RECEIVER"

/bin/cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/zsh</string>
    <string>$RECEIVER</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>APP_RECEIVER_INBOX</key>
    <string>$INBOX</string>
  </dict>
  <key>RunAtLoad</key>
  <true/>
  <key>WatchPaths</key>
  <array>
    <string>$INBOX</string>
  </array>
  <key>StandardOutPath</key>
  <string>$LOG_DIR/launchd.out.log</string>
  <key>StandardErrorPath</key>
  <string>$LOG_DIR/launchd.err.log</string>
</dict>
</plist>
PLIST

/bin/launchctl bootout "gui/$(/usr/bin/id -u)" "$PLIST" >/dev/null 2>&1 || true
if ! /bin/launchctl bootstrap "gui/$(/usr/bin/id -u)" "$PLIST" 2>/dev/null; then
  /bin/launchctl load "$PLIST"
fi
/bin/launchctl kickstart -k "gui/$(/usr/bin/id -u)/$LABEL" >/dev/null 2>&1 || true

print -r -- "Installed receiver LaunchAgent: $PLIST"
print -r -- "Inbox: $INBOX"
print -r -- "Log: $STATE_DIR/receiver.log"
