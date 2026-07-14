#!/bin/zsh
set -euo pipefail

REMOTE="${1:-${APP_SYNC_REMOTE:-}}"
APP_PATH="${2:-${APP_SYNC_APP_PATH:-热感.app}}"
BUNDLE_ID="${3:-${APP_SYNC_BUNDLE_ID:-}}"
REMOTE_INBOX="${APP_SYNC_REMOTE_INBOX:-IncomingApps}"
DESTINATION="${APP_SYNC_DESTINATION:-/Applications}"

if [[ -z "$REMOTE" ]]; then
  print -u2 -r -- "Usage: deploy/send-app.zsh user@other-mac.local [App.app] [bundle.id]"
  print -u2 -r -- "Or set APP_SYNC_REMOTE=user@other-mac.local"
  exit 2
fi

if [[ "$REMOTE_INBOX" == *" "* || "$REMOTE_INBOX" == /* ]]; then
  print -u2 -r -- "REMOTE_INBOX must be a simple path relative to the remote home, e.g. IncomingApps"
  exit 1
fi

if [[ "$APP_PATH" != /* ]]; then
  APP_PATH="$PWD/$APP_PATH"
fi
APP_PATH="${APP_PATH:A}"
APP_NAME="${APP_PATH:t}"

if [[ ! -d "$APP_PATH/Contents" ]]; then
  print -u2 -r -- "App bundle not found: $APP_PATH"
  exit 1
fi

if [[ -z "$BUNDLE_ID" ]]; then
  BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_PATH/Contents/Info.plist" 2>/dev/null || true)"
fi

DROP_NAME="$(/bin/date '+%Y%m%d-%H%M%S')-$(/usr/bin/uuidgen)"
TMP_DIR="$(/usr/bin/mktemp -d)"
ARCHIVE="$TMP_DIR/payload.tgz"
MANIFEST="$TMP_DIR/manifest.plist"
REMOTE_DROP="$REMOTE_INBOX/$DROP_NAME"
REMOTE_STAGE=".codex-app-sync-tmp/$DROP_NAME"

cleanup() {
  /bin/rm -rf "$TMP_DIR"
}
trap cleanup EXIT

print -r -- "==> Packaging $APP_NAME"
/usr/bin/tar -czf "$ARCHIVE" -C "${APP_PATH:h}" "$APP_NAME"

/bin/cat > "$MANIFEST" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict/></plist>
PLIST

SOURCE_HOST="$(/usr/sbin/scutil --get ComputerName 2>/dev/null || /bin/hostname)"
/usr/libexec/PlistBuddy -c "Add :app_name string $APP_NAME" "$MANIFEST"
if [[ -n "$BUNDLE_ID" ]]; then
  /usr/libexec/PlistBuddy -c "Add :bundle_id string $BUNDLE_ID" "$MANIFEST"
fi
/usr/libexec/PlistBuddy -c "Add :archive string payload.tgz" "$MANIFEST"
/usr/libexec/PlistBuddy -c "Add :destination string $DESTINATION" "$MANIFEST"
/usr/libexec/PlistBuddy -c "Add :launch_after_install bool true" "$MANIFEST"
/usr/libexec/PlistBuddy -c "Add :quit_before_install bool true" "$MANIFEST"
/usr/libexec/PlistBuddy -c "Add :source_host string $SOURCE_HOST" "$MANIFEST"
/usr/libexec/PlistBuddy -c "Add :created_at string $(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')" "$MANIFEST"

print -r -- "==> Sending to $REMOTE:$REMOTE_DROP"
/usr/bin/ssh "$REMOTE" "rm -rf '$REMOTE_STAGE' && mkdir -p '$REMOTE_STAGE' '$REMOTE_INBOX'"
/usr/bin/rsync -a "$ARCHIVE" "$REMOTE:$REMOTE_STAGE/payload.tgz"

# Manifest goes last; the receiver starts only after it sees this file.
/usr/bin/rsync -a "$MANIFEST" "$REMOTE:$REMOTE_STAGE/manifest.plist"
/usr/bin/ssh "$REMOTE" "rm -rf '$REMOTE_DROP' && mv '$REMOTE_STAGE' '$REMOTE_DROP' && touch '$REMOTE_INBOX' && (/bin/launchctl kickstart -k \"gui/\$(/usr/bin/id -u)/com.codex.app-receiver\" >/dev/null 2>&1 || true)"

print -r -- "==> Sent. Receiver log on remote:"
print -r -- "    ~/Library/Application Support/CodexAppReceiver/receiver.log"
