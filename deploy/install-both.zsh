#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
PROJECT_DIR="${SCRIPT_DIR:h}"
REMOTE="${1:-${APP_SYNC_REMOTE:-}}"
APP_PATH="${APP_SYNC_APP_PATH:-热感.app}"
BUNDLE_ID="${APP_SYNC_BUNDLE_ID:-com.claude.thermalwatch}"

if [[ -z "$REMOTE" ]]; then
  print -u2 -r -- "Usage: deploy/install-both.zsh user@other-mac.local"
  print -u2 -r -- "Or set APP_SYNC_REMOTE=user@other-mac.local"
  exit 2
fi

cd "$PROJECT_DIR"

print -r -- "==> Building"
./build.sh

print -r -- "==> Installing on this Mac"
"$SCRIPT_DIR/install-local.zsh" "$APP_PATH" "$BUNDLE_ID"

print -r -- "==> Sending to peer Mac"
"$SCRIPT_DIR/send-app.zsh" "$REMOTE" "$APP_PATH" "$BUNDLE_ID"

print -r -- "==> Done"
