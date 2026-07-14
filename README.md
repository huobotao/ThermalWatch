# ThermalWatch (热感)

ThermalWatch is a native macOS menu-bar monitor written in SwiftUI and AppKit. It keeps the most useful hardware and system telemetry in one compact panel, with larger history windows for deeper inspection.

## Features

- Fan speed, CPU/GPU utilization and temperature
- Chip power, adapter input, charging and battery discharge history
- Network throughput, latency, packet success, Wi-Fi link quality and per-app traffic
- Memory composition, compression, cache, free memory and swap
- SSD capacity, reclaimable space and sampled high-usage paths
- Click-to-open history windows with zoomable charts
- Always-visible, notch-aware compact menu-bar layout on MacBook Pro displays
- Optional two-Mac receiver for installing debug builds over SSH

All monitoring and history data stays on the Mac. Some hardware values depend on Apple Silicon SMC keys, and full disk or per-app inspection can be limited by macOS privacy permissions.

## Requirements

- Apple Silicon Mac
- macOS 26 or later
- Xcode Command Line Tools
- Python 3 with Pillow is optional and only used to regenerate the app icon

## Build

```zsh
./build.sh
```

The build script creates `热感.app` in the project directory and applies an ad-hoc signature for local use.

To install the current build locally:

```zsh
deploy/install-local.zsh 热感.app com.claude.thermalwatch
```

## Install on a second Mac

The peer Mac must have Remote Login enabled and accept your SSH key.

```zsh
deploy/discover-peer.zsh
deploy/bootstrap-receiver.zsh user@peer-mac.local
deploy/install-both.zsh user@peer-mac.local
```

The receiver watches `~/IncomingApps`, validates the package manifest and bundle identifier, installs only into `/Applications` or `~/Applications`, re-signs the app locally, and relaunches it. See [deploy/README.md](deploy/README.md) for setup and troubleshooting.

## Notes

- The repository contains source code and build tooling, not prebuilt app bundles.
- The current build uses an ad-hoc signature. Distributing a downloadable release outside your own Macs requires an Apple Developer ID signature and notarization.
- No open-source license has been granted yet; the code is publicly viewable, but normal copyright restrictions still apply.
