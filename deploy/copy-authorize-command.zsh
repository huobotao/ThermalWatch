#!/bin/zsh
set -euo pipefail

PUBKEY_PATH="${1:-$HOME/.ssh/id_ed25519.pub}"

if [[ ! -f "$PUBKEY_PATH" ]]; then
  print -u2 -r -- "Missing public key: $PUBKEY_PATH"
  print -u2 -r -- "Create one with: ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519 -N ''"
  exit 1
fi

PUBKEY="$(/bin/cat "$PUBKEY_PATH")"
COMMAND="mkdir -p ~/.ssh && chmod 700 ~/.ssh && touch ~/.ssh/authorized_keys && grep -qxF '$PUBKEY' ~/.ssh/authorized_keys || printf '%s\n' '$PUBKEY' >> ~/.ssh/authorized_keys; chmod 600 ~/.ssh/authorized_keys; echo 'Authorized this Mac for SSH app sync.'"

print -r -- "$COMMAND" | /usr/bin/pbcopy

print -r -- "Copied authorization command to clipboard."
print -r -- "Paste it once in Terminal on the peer Mac, then run:"
print -r -- "  deploy/doctor.zsh ${USER:-user}@Peer-LocalHostName.local"
