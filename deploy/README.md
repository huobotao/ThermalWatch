
# Peer Mac App Receiver / 另一台 Mac 的 App 接收器

[中文](#中文) | [English](#english)

## 中文

本目录提供一个用于本地 macOS App 调试的双 Mac 安装流程。

### 1. 在另一台 Mac 上安装接收器

查找候选目标 Mac：

```zsh
deploy/discover-peer.zsh
```

如果 SSH 可以连接但目标 Mac 拒绝当前 Mac，请生成授权命令：

```zsh
deploy/copy-authorize-command.zsh
```

在目标 Mac 的“终端”中粘贴并运行一次复制出的命令。

如果 SSH 已经可用：

```zsh
deploy/bootstrap-receiver.zsh user@other-mac.local
```

也可以把整个项目目录，或至少把 `deploy/receiver`，复制到另一台 Mac，然后运行：

```zsh
cd /path/to/ThermalWatch
deploy/receiver/install-receiver.zsh
```

安装器会创建：

- 收件目录：`~/IncomingApps`
- LaunchAgent：`~/Library/LaunchAgents/com.codex.app-receiver.plist`
- 日志：`~/Library/Application Support/CodexAppReceiver/receiver.log`

接收器只安装同时包含 `payload.tgz` 和 `manifest.plist` 的安装包。

### 2. 从当前 Mac 发送并安装

先检查目标 Mac：

```zsh
deploy/doctor.zsh user@other-mac.local
```

可以先使用无害的测试 App 验证接收器：

```zsh
deploy/send-test-app.zsh user@other-mac.local
```

从 ThermalWatch 项目根目录运行：

```zsh
deploy/install-both.zsh user@other-mac.local
```

该命令会构建 `热感.app`、安装到当前 Mac、发送到另一台 Mac，并请求目标机上的接收器完成安装和重新启动。

也可以设置：

```zsh
export APP_SYNC_REMOTE=user@other-mac.local
deploy/install-both.zsh
```

### 3. 只发送已经构建的 App

```zsh
deploy/send-app.zsh user@other-mac.local 热感.app com.claude.thermalwatch
```

### 4. 卸载接收器

在另一台 Mac 上运行：

```zsh
deploy/receiver/uninstall-receiver.zsh
```

## English

This folder provides a two-Mac installation loop for local macOS app debugging.

### 1. Install the receiver on the other Mac

Find candidate peer names:

```zsh
deploy/discover-peer.zsh
```

If SSH is reachable but rejects this Mac, generate an authorization command:

```zsh
deploy/copy-authorize-command.zsh
```

Paste and run the copied command once in Terminal on the peer Mac.

If SSH already works:

```zsh
deploy/bootstrap-receiver.zsh user@other-mac.local
```

Alternatively, copy this project folder, or at least `deploy/receiver`, to the other Mac and run:

```zsh
cd /path/to/ThermalWatch
deploy/receiver/install-receiver.zsh
```

The installer creates:

- Inbox: `~/IncomingApps`
- LaunchAgent: `~/Library/LaunchAgents/com.codex.app-receiver.plist`
- Logs: `~/Library/Application Support/CodexAppReceiver/receiver.log`

The receiver installs only packages that contain both `payload.tgz` and `manifest.plist`.

### 2. Send and install from this Mac

Check the peer first:

```zsh
deploy/doctor.zsh user@other-mac.local
```

You can first test the receiver with a harmless dummy app:

```zsh
deploy/send-test-app.zsh user@other-mac.local
```

From the ThermalWatch project root:

```zsh
deploy/install-both.zsh user@other-mac.local
```

This command builds `热感.app`, installs it locally, sends it to the other Mac, and asks the receiver on that Mac to install and relaunch it.

You can also set:

```zsh
export APP_SYNC_REMOTE=user@other-mac.local
deploy/install-both.zsh
```

### 3. Send an already-built app only

```zsh
deploy/send-app.zsh user@other-mac.local 热感.app com.claude.thermalwatch
```

### 4. Uninstall the receiver

Run this on the other Mac:

```zsh
deploy/receiver/uninstall-receiver.zsh
```
