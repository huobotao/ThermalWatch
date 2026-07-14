# ThermalWatch / 热感

[中文](#中文) | [English](#english)

## 中文

ThermalWatch（热感）是一款使用 SwiftUI 和 AppKit 编写的原生 macOS 菜单栏监控工具。它把最常用的硬件与系统遥测集中在紧凑面板中，并为深入检查提供更大的历史图表窗口。

### 功能

- 风扇转速、CPU/GPU 使用率与温度
- 芯片功耗、电源适配器输入、充电与电池放电历史
- 网络吞吐、延迟、数据包成功率、Wi-Fi 链路质量与按 App 统计的流量
- 内存构成、压缩、缓存、可用内存与交换空间
- SSD 容量、可回收空间与抽样得到的高占用路径
- 点击打开历史窗口，并通过可缩放图表查看变化
- 针对 MacBook Pro 刘海区域优化、持续可见的紧凑菜单栏布局
- 可选的双 Mac 接收器，可通过 SSH 安装调试版本

所有监控与历史数据都保留在 Mac 本机。部分硬件数据依赖 Apple Silicon SMC 键；完整磁盘检查或按 App 统计可能受到 macOS 隐私权限限制。

### 系统要求

- Apple Silicon Mac
- macOS 26 或更高版本
- Xcode Command Line Tools
- Python 3 与 Pillow 为可选依赖，仅用于重新生成 App 图标

### 构建

```zsh
./build.sh
```

构建脚本会在项目目录中生成 `热感.app`，并为本机使用应用 ad-hoc 签名。

在当前 Mac 上安装构建结果：

```zsh
deploy/install-local.zsh 热感.app com.claude.thermalwatch
```

### 安装到第二台 Mac

另一台 Mac 必须启用“远程登录”，并接受当前 Mac 的 SSH 密钥。

```zsh
deploy/discover-peer.zsh
deploy/bootstrap-receiver.zsh user@peer-mac.local
deploy/install-both.zsh user@peer-mac.local
```

接收器会监视 `~/IncomingApps`，校验安装包清单和 bundle identifier，只允许安装到 `/Applications` 或 `~/Applications`，随后在目标 Mac 上重新签名并启动 App。设置与故障排查请参阅 [deploy/README.md](deploy/README.md)。

### 说明

- 仓库包含源代码和构建工具，不包含预构建 App。
- 当前构建使用 ad-hoc 签名。若要向自己的 Mac 之外分发可下载版本，需要 Apple Developer ID 签名与公证。
- 当前没有授予开源许可证。代码可以公开查看，但仍受通常的版权限制。

## English

ThermalWatch is a native macOS menu-bar monitor written in SwiftUI and AppKit. It keeps the most useful hardware and system telemetry in one compact panel, with larger history windows for deeper inspection.

### Features

- Fan speed, CPU/GPU utilization, and temperature
- Chip power, adapter input, charging, and battery-discharge history
- Network throughput, latency, packet success, Wi-Fi link quality, and per-app traffic
- Memory composition, compression, cache, free memory, and swap
- SSD capacity, reclaimable space, and sampled high-usage paths
- Click-to-open history windows with zoomable charts
- An always-visible, notch-aware compact menu-bar layout for MacBook Pro displays
- An optional two-Mac receiver for installing debug builds over SSH

All monitoring and history data stays on the Mac. Some hardware values depend on Apple Silicon SMC keys, and full-disk or per-app inspection can be limited by macOS privacy permissions.

### Requirements

- Apple Silicon Mac
- macOS 26 or later
- Xcode Command Line Tools
- Python 3 with Pillow is optional and is used only to regenerate the app icon

### Build

```zsh
./build.sh
```

The build script creates `热感.app` in the project directory and applies an ad-hoc signature for local use.

To install the current build locally:

```zsh
deploy/install-local.zsh 热感.app com.claude.thermalwatch
```

### Install on a second Mac

The peer Mac must have Remote Login enabled and accept your SSH key.

```zsh
deploy/discover-peer.zsh
deploy/bootstrap-receiver.zsh user@peer-mac.local
deploy/install-both.zsh user@peer-mac.local
```

The receiver watches `~/IncomingApps`, validates the package manifest and bundle identifier, installs only into `/Applications` or `~/Applications`, re-signs the app locally, and relaunches it. See [deploy/README.md](deploy/README.md) for setup and troubleshooting.

### Notes

- The repository contains source code and build tooling, not prebuilt app bundles.
- The current build uses an ad-hoc signature. Distributing a downloadable release outside your own Macs requires an Apple Developer ID signature and notarization.
- No open-source license has been granted yet. The code is publicly viewable, but normal copyright restrictions still apply.

