#!/bin/zsh
set -u

INBOX="${APP_RECEIVER_INBOX:-$HOME/IncomingApps}"
STATE_DIR="${APP_RECEIVER_STATE_DIR:-$HOME/Library/Application Support/CodexAppReceiver}"
LOG_FILE="$STATE_DIR/receiver.log"
WORK_DIR="$STATE_DIR/work"
PROCESSED_DIR="$STATE_DIR/processed"
FAILED_DIR="$STATE_DIR/failed"

mkdir -p "$INBOX" "$STATE_DIR" "$WORK_DIR" "$PROCESSED_DIR" "$FAILED_DIR"
exec >>"$LOG_FILE" 2>&1

log() {
  print -r -- "[$(/bin/date '+%Y-%m-%d %H:%M:%S')] $*"
}

plist_get() {
  local plist="$1"
  local key="$2"
  /usr/libexec/PlistBuddy -c "Print :$key" "$plist" 2>/dev/null || true
}

finish_dir() {
  local source_dir="$1"
  local target_root="$2"
  local status_name="$3"
  local base
  base="$(/usr/bin/basename "$source_dir")"
  /bin/mv "$source_dir" "$target_root/$(/bin/date '+%Y%m%d-%H%M%S')-$status_name-$base" 2>/dev/null || {
    /usr/bin/touch "$source_dir/.$status_name"
  }
}

fail_package() {
  local package_dir="$1"
  local reason="$2"
  log "FAILED $package_dir: $reason"
  /bin/rm -f "$package_dir/.processing"
  finish_dir "$package_dir" "$FAILED_DIR" "failed"
}

install_package() {
  local manifest="$1"
  local package_dir archive archive_path app_name bundle_id destination launch_after quit_before work app_src dest_app embedded_id

  package_dir="$(/usr/bin/dirname "$manifest")"
  [[ -e "$package_dir/.processing" || -e "$package_dir/.done" || -e "$package_dir/.failed" ]] && return 0
  /usr/bin/touch "$package_dir/.processing"

  app_name="$(plist_get "$manifest" app_name)"
  bundle_id="$(plist_get "$manifest" bundle_id)"
  archive="$(plist_get "$manifest" archive)"
  destination="$(plist_get "$manifest" destination)"
  launch_after="$(plist_get "$manifest" launch_after_install)"
  quit_before="$(plist_get "$manifest" quit_before_install)"

  [[ -n "$app_name" ]] || { fail_package "$package_dir" "missing app_name"; return 0; }
  [[ "$app_name" == *.app ]] || { fail_package "$package_dir" "app_name must end with .app"; return 0; }
  [[ "$app_name" != */* ]] || { fail_package "$package_dir" "app_name must not contain /"; return 0; }
  [[ -n "$archive" ]] || archive="payload.tgz"
  [[ "$archive" != */* ]] || { fail_package "$package_dir" "archive must not contain /"; return 0; }
  [[ -n "$destination" ]] || destination="/Applications"

  if [[ "$destination" != "/Applications" && "$destination" != "$HOME/Applications" ]]; then
    fail_package "$package_dir" "destination is not allowed: $destination"
    return 0
  fi

  archive_path="$package_dir/$archive"
  [[ -f "$archive_path" ]] || { fail_package "$package_dir" "missing archive $archive"; return 0; }

  work="$WORK_DIR/$(/usr/bin/uuidgen)"
  /bin/mkdir -p "$work"
  if ! /usr/bin/tar -xzf "$archive_path" -C "$work"; then
    /bin/rm -rf "$work"
    fail_package "$package_dir" "archive extraction failed"
    return 0
  fi

  app_src="$work/$app_name"
  [[ -d "$app_src/Contents" ]] || {
    /bin/rm -rf "$work"
    fail_package "$package_dir" "archive did not contain $app_name"
    return 0
  }

  embedded_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app_src/Contents/Info.plist" 2>/dev/null || true)"
  if [[ -n "$bundle_id" && -n "$embedded_id" && "$bundle_id" != "$embedded_id" ]]; then
    /bin/rm -rf "$work"
    fail_package "$package_dir" "bundle id mismatch: manifest=$bundle_id app=$embedded_id"
    return 0
  fi
  [[ -n "$bundle_id" ]] || bundle_id="$embedded_id"

  log "Installing $app_name to $destination (bundle=$bundle_id)"
  if [[ "$quit_before" != "false" && -n "$bundle_id" ]]; then
    /usr/bin/osascript -e "tell application id \"$bundle_id\" to quit" >/dev/null 2>&1 || true
    /bin/sleep 0.5
  fi

  /bin/mkdir -p "$destination"
  dest_app="$destination/$app_name"
  /bin/rm -rf "$dest_app"
  if ! /usr/bin/ditto "$app_src" "$dest_app"; then
    /bin/rm -rf "$work"
    fail_package "$package_dir" "copy to $dest_app failed"
    return 0
  fi

  /usr/bin/xattr -cr "$dest_app" 2>/dev/null || true
  if ! /usr/bin/codesign --force --deep --sign - "$dest_app"; then
    /bin/rm -rf "$work"
    fail_package "$package_dir" "codesign failed"
    return 0
  fi
  if ! /usr/bin/codesign --verify --deep --strict "$dest_app"; then
    /bin/rm -rf "$work"
    fail_package "$package_dir" "codesign verify failed"
    return 0
  fi

  if [[ "$launch_after" != "false" ]]; then
    /usr/bin/open "$dest_app" || true
  fi

  /bin/rm -rf "$work"
  /bin/rm -f "$package_dir/.processing"
  /usr/bin/touch "$package_dir/.done"
  finish_dir "$package_dir" "$PROCESSED_DIR" "installed"
  log "Installed $dest_app"
}

main() {
  local manifests manifest
  LOCK_DIR="$STATE_DIR/.lock"
  if ! /bin/mkdir "$LOCK_DIR" 2>/dev/null; then
    log "Receiver is already running"
    exit 0
  fi
  trap '/bin/rmdir "$LOCK_DIR" 2>/dev/null || true' EXIT

  log "Scanning $INBOX"
  manifests=("$INBOX"/*/manifest.plist(N))
  for manifest in "${manifests[@]}"; do
    install_package "$manifest"
  done
}

main "$@"
