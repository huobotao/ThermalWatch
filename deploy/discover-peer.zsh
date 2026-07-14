#!/bin/zsh
set -euo pipefail

SECONDS_TO_BROWSE="${1:-5}"
CURRENT_USER="${USER:-user}"
TMP_DIR="$(/usr/bin/mktemp -d)"
BROWSE_LOG="$TMP_DIR/ssh-services.txt"
DEVICE_LOG="$TMP_DIR/device-services.txt"
SERVICES_FILE="$TMP_DIR/services.txt"

cleanup() {
  /bin/rm -rf "$TMP_DIR"
}
trap cleanup EXIT

print -r -- "==> This Mac"
print -r -- "ComputerName: $(/usr/sbin/scutil --get ComputerName 2>/dev/null || /bin/hostname)"
print -r -- "LocalHostName: $(/usr/sbin/scutil --get LocalHostName 2>/dev/null || true).local"
print -r -- ""

print -r -- "==> Browsing Bonjour SSH services for ${SECONDS_TO_BROWSE}s"
(
  /usr/bin/dns-sd -B _ssh._tcp local >"$BROWSE_LOG" 2>&1 &
  pid=$!
  /bin/sleep "$SECONDS_TO_BROWSE"
  /bin/kill "$pid" >/dev/null 2>&1 || true
  /bin/wait "$pid" >/dev/null 2>&1 || true
)

if /usr/bin/grep -q "_ssh._tcp" "$BROWSE_LOG"; then
  /usr/bin/awk '
    /_ssh\._tcp\./ && / Add / {
      line=$0
      sub(/^.*_ssh\._tcp\. */, "", line)
      if (line != "") print "SSH service: " line
    }
  ' "$BROWSE_LOG" | /usr/bin/sort -u
  /usr/bin/awk '
    /_ssh\._tcp\./ && / Add / {
      line=$0
      sub(/^.*_ssh\._tcp\. */, "", line)
      if (line != "") print line
    }
  ' "$BROWSE_LOG" | /usr/bin/sort -u > "$SERVICES_FILE"
else
  print -r -- "No Bonjour SSH service found. Remote Login may be off on the peer Mac."
  : > "$SERVICES_FILE"
fi

if [[ -s "$SERVICES_FILE" ]]; then
  print -r -- ""
  print -r -- "==> Resolving SSH services"
  while IFS= read -r service_name; do
    RESOLVE_LOG="$TMP_DIR/resolve-$(/bin/echo "$service_name" | /usr/bin/tr -cs '[:alnum:]' '_').txt"
    (
      /usr/bin/dns-sd -L "$service_name" _ssh._tcp local >"$RESOLVE_LOG" 2>&1 &
      pid=$!
      /bin/sleep 3
      /bin/kill "$pid" >/dev/null 2>&1 || true
      /bin/wait "$pid" >/dev/null 2>&1 || true
    )
    /usr/bin/awk -v service="$service_name" -v user="$CURRENT_USER" '
      /can be reached at/ {
        host=$0
        sub(/^.*can be reached at /, "", host)
        sub(/:22.*$/, "", host)
        sub(/\.$/, "", host)
        print "Resolved: " service " -> " host
        print "  try: deploy/doctor.zsh " user "@" host
      }
    ' "$RESOLVE_LOG"
  done < "$SERVICES_FILE"
fi

print -r -- ""
print -r -- "==> Browsing device-info services for ${SECONDS_TO_BROWSE}s"
(
  /usr/bin/dns-sd -B _device-info._tcp local >"$DEVICE_LOG" 2>&1 &
  pid=$!
  /bin/sleep "$SECONDS_TO_BROWSE"
  /bin/kill "$pid" >/dev/null 2>&1 || true
  /bin/wait "$pid" >/dev/null 2>&1 || true
)

/usr/bin/awk '
  /_device-info\._tcp\./ && / Add / {
    line=$0
    sub(/^.*_device-info\._tcp\. */, "", line)
    if (line != "") print "Device: " line
  }
' "$DEVICE_LOG" | /usr/bin/sort -u || true

print -r -- ""
print -r -- "==> Recent LAN neighbors from arp"
/usr/sbin/arp -a | /usr/bin/sed -n '1,30p'

print -r -- ""
print -r -- "Try one of these forms after Remote Login is enabled on the peer Mac:"
print -r -- "  deploy/doctor.zsh user@Peer-LocalHostName.local"
print -r -- "  deploy/bootstrap-receiver.zsh user@Peer-LocalHostName.local"
print -r -- "  deploy/install-both.zsh user@Peer-LocalHostName.local"
