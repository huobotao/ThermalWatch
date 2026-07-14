#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
REMOTE="${1:-${APP_SYNC_REMOTE:-}}"
REMOTE_DIR="${APP_SYNC_BOOTSTRAP_DIR:-codex-app-receiver-bootstrap}"
REMOTE_INBOX="${APP_SYNC_REMOTE_INBOX:-IncomingApps}"

if [[ -z "$REMOTE" ]]; then
  print -u2 -r -- "Usage: deploy/bootstrap-receiver.zsh user@other-mac.local"
  print -u2 -r -- "Or set APP_SYNC_REMOTE=user@other-mac.local"
  exit 2
fi

if [[ "$REMOTE_DIR" == *" "* || "$REMOTE_DIR" == /* || "$REMOTE_INBOX" == *" "* || "$REMOTE_INBOX" == /* ]]; then
  print -u2 -r -- "Remote bootstrap dir and inbox must be simple paths relative to the remote home."
  exit 1
fi

print -r -- "==> Copying receiver to $REMOTE:$REMOTE_DIR"
/usr/bin/ssh "$REMOTE" "rm -rf '$REMOTE_DIR' && mkdir -p '$REMOTE_DIR'"
/usr/bin/rsync -a "$SCRIPT_DIR/receiver/" "$REMOTE:$REMOTE_DIR/"

print -r -- "==> Installing LaunchAgent on peer Mac"
/usr/bin/ssh "$REMOTE" "zsh '$REMOTE_DIR/install-receiver.zsh' '$REMOTE_INBOX'"

print -r -- "==> Receiver bootstrap complete"
