# Peer Mac app receiver

This folder adds a small two-Mac install loop for local macOS app debugging.

## 1. Install the receiver on the other Mac

Find candidate peer names:

```zsh
deploy/discover-peer.zsh
```

If SSH is reachable but rejects this Mac, copy an authorization command:

```zsh
deploy/copy-authorize-command.zsh
```

Paste the copied command once in Terminal on the peer Mac.

If SSH already works:

```zsh
deploy/bootstrap-receiver.zsh user@other-mac.local
```

Or copy this project folder, or at least `deploy/receiver`, to the other Mac. Then run:

```zsh
cd /path/to/ThermalWatch
deploy/receiver/install-receiver.zsh
```

It creates:

- inbox: `~/IncomingApps`
- LaunchAgent: `~/Library/LaunchAgents/com.codex.app-receiver.plist`
- logs: `~/Library/Application Support/CodexAppReceiver/receiver.log`

The receiver only installs packages that contain `payload.tgz` plus `manifest.plist`.

## 2. Send and install from this Mac

Check the peer first:

```zsh
deploy/doctor.zsh user@other-mac.local
```

Optionally test the receiver with a harmless dummy app:

```zsh
deploy/send-test-app.zsh user@other-mac.local
```

From this project on the main Mac:

```zsh
deploy/install-both.zsh user@other-mac.local
```

This builds `热感.app`, installs it locally, sends it to the other Mac, and asks the
other Mac receiver to install and relaunch it.

You can also set:

```zsh
export APP_SYNC_REMOTE=user@other-mac.local
deploy/install-both.zsh
```

## 3. Only send an already-built app

```zsh
deploy/send-app.zsh user@other-mac.local 热感.app com.claude.thermalwatch
```

## 4. Uninstall the receiver

On the other Mac:

```zsh
deploy/receiver/uninstall-receiver.zsh
```
