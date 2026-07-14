#!/bin/zsh
set -euo pipefail

APP_PATH="${1:-${APP_SYNC_APP_PATH:-热感.app}}"
BUNDLE_ID="${2:-${APP_SYNC_BUNDLE_ID:-}}"
DESTINATION="${APP_INSTALL_DESTINATION:-/Applications}"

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

if [[ "$DESTINATION" != "/Applications" && "$DESTINATION" != "$HOME/Applications" ]]; then
  print -u2 -r -- "Refusing destination outside /Applications or ~/Applications: $DESTINATION"
  exit 1
fi

DEST_APP="$DESTINATION/$APP_NAME"

print -r -- "==> Installing local app: $APP_NAME"
if [[ -n "$BUNDLE_ID" ]]; then
  /usr/bin/osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  /bin/sleep 0.5
fi

/bin/mkdir -p "$DESTINATION"
/bin/rm -rf "$DEST_APP"
/usr/bin/ditto "$APP_PATH" "$DEST_APP"
/usr/bin/xattr -cr "$DEST_APP" 2>/dev/null || true
/usr/bin/codesign --force --deep --sign - "$DEST_APP"
/usr/bin/codesign --verify --deep --strict "$DEST_APP"
/usr/bin/open "$DEST_APP"

print -r -- "==> Installed: $DEST_APP"
