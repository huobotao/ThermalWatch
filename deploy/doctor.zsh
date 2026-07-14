#!/bin/zsh
set -euo pipefail

REMOTE="${1:-${APP_SYNC_REMOTE:-}}"
LABEL="com.codex.app-receiver"

if [[ -z "$REMOTE" ]]; then
  print -u2 -r -- "Usage: deploy/doctor.zsh user@other-mac.local"
  print -u2 -r -- "Or set APP_SYNC_REMOTE=user@other-mac.local"
  exit 2
fi

print -r -- "==> Checking SSH: $REMOTE"
/usr/bin/ssh -o ConnectTimeout=6 "$REMOTE" 'echo "remote: $(hostname)"; sw_vers -productName; sw_vers -productVersion'

print -r -- ""
print -r -- "==> Checking receiver files and LaunchAgent"
/usr/bin/ssh "$REMOTE" 'zsh -s' <<'REMOTE_SCRIPT'
set -u
LABEL="com.codex.app-receiver"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
STATE="$HOME/Library/Application Support/CodexAppReceiver"
INBOX="$HOME/IncomingApps"
RECEIVER="$STATE/bin/app-receiver.zsh"

echo "plist: $PLIST"
if [[ -f "$PLIST" ]]; then
  echo "  exists"
else
  echo "  missing"
fi

echo "receiver: $RECEIVER"
if [[ -x "$RECEIVER" ]]; then
  echo "  executable"
else
  echo "  missing or not executable"
fi

echo "inbox: $INBOX"
if [[ -d "$INBOX" ]]; then
  /bin/ls -ld "$INBOX"
else
  echo "  missing"
fi

echo "launchctl:"
/bin/launchctl print "gui/$(/usr/bin/id -u)/$LABEL" 2>/dev/null | /usr/bin/sed -n '1,35p' || echo "  not loaded"

echo "recent receiver log:"
if [[ -f "$STATE/receiver.log" ]]; then
  /usr/bin/tail -n 25 "$STATE/receiver.log"
else
  echo "  no receiver.log yet"
fi
REMOTE_SCRIPT
