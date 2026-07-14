#!/bin/zsh
set -euo pipefail

LABEL="com.codex.app-receiver"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

/bin/launchctl bootout "gui/$(/usr/bin/id -u)" "$PLIST" >/dev/null 2>&1 || true
/bin/launchctl remove "$LABEL" >/dev/null 2>&1 || true
/bin/rm -f "$PLIST"

print -r -- "Removed receiver LaunchAgent."
print -r -- "Logs and processed packages remain in:"
print -r -- "$HOME/Library/Application Support/CodexAppReceiver"
