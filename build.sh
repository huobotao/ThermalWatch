#!/bin/bash
# 构建「热感」.app
set -e
cd "$(dirname "$0")"
APP="热感.app"
BUNDLE_ID="com.claude.thermalwatch"

echo "==> 编译 smc_dump"
clang -O2 tools/smc_dump.c -framework IOKit -framework CoreFoundation -o tools/smc_dump

echo "==> 生成图标"
if python3 -c "import PIL" 2>/dev/null; then
  python3 generate_icon.py
  iconutil -c icns AppIcon.iconset -o AppIcon.icns
else
  echo "   (无 PIL，跳过图标)"
fi

echo "==> 编译 Swift"
mkdir -p build
swiftc -O Sources/main.swift -o build/ThermalWatch \
  -target arm64-apple-macos26.0 \
  -framework SwiftUI -framework AppKit -framework IOKit -framework CoreWLAN

echo "==> 组装 .app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp build/ThermalWatch "$APP/Contents/MacOS/热感"
cp tools/smc_dump "$APP/Contents/Resources/smc_dump"
chmod +x "$APP/Contents/Resources/smc_dump"
[ -f AppIcon.icns ] && cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>热感</string>
  <key>CFBundleDisplayName</key><string>热感</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleVersion</key><string>1.0</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleExecutable</key><string>热感</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHumanReadableCopyright</key><string>由 Claude 制作</string>
</dict>
</plist>
PLIST

# 临时签名，避免 Gatekeeper 杀进程
codesign --force --deep --sign - "$APP" 2>/dev/null || true

echo "==> 完成: $(pwd)/$APP"
