#!/bin/bash
# 用 swiftc 编译并打包成 build/Ping.app
# 用法：./build_app.sh [build | run]
# 版本和 bundle id 的唯一来源是 Sources/PingCore/AppVersion.swift，
# 本脚本从那里读出它们生成 Info.plist，不要在这里硬编码版本号。
# 想跑单测用：swift test（需要能用 SwiftPM 的工具链）

set -euo pipefail
cd "$(dirname "$0")"

APP="build/Ping.app"
COMMAND="${1:-build}"

case "$COMMAND" in
    build|run) ;;
    *)
        echo "用法：./build_app.sh [build | run]"
        exit 1
        ;;
esac

VERSION_FILE="Sources/PingCore/AppVersion.swift"
APP_VERSION="$(sed -n 's/.*public static let marketing = "\(.*\)".*/\1/p' "$VERSION_FILE")"
APP_BUILD="$(sed -n 's/.*public static let build = "\(.*\)".*/\1/p' "$VERSION_FILE")"
BUNDLE_ID="$(sed -n 's/.*public static let bundleIdentifier = "\(.*\)".*/\1/p' "$VERSION_FILE")"
if [ -z "$APP_VERSION" ] || [ -z "$APP_BUILD" ] || [ -z "$BUNDLE_ID" ]; then
    echo "错误：无法从 $VERSION_FILE 解析版本 / bundle id，请检查 AppVersion.swift 的格式"
    exit 1
fi
echo "版本：$APP_VERSION ($APP_BUILD)，bundle id：$BUNDLE_ID"

# 先在临时目录里组装并签名：项目放在 iCloud 等同步目录时，系统会给 .app 加上
# Finder 属性，codesign 会拒绝签名（detritus not allowed）
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
STAGED_APP="$STAGE/Ping.app"
mkdir -p "$STAGED_APP/Contents/MacOS" "$STAGED_APP/Contents/Resources"

# 直接用 swiftc，只装了 Command Line Tools、没装 Xcode 也能编译
# PingCore 和 Ping 一起编译成一个模块，所以 UI 文件里的
# `#if SWIFT_PACKAGE import PingCore` 在这里会被跳过。
swiftc -O -parse-as-library \
    -target "$(uname -m)-apple-macosx13.0" \
    Sources/PingCore/*.swift Sources/Ping/*.swift \
    -o "$STAGED_APP/Contents/MacOS/Ping"

# 图标由 Icon/make_icon.swift 生成，改了图标设计后重新运行：swift Icon/make_icon.swift
cp Icon/AppIcon.icns "$STAGED_APP/Contents/Resources/AppIcon.icns"

cat > "$STAGED_APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>Ping</string>
    <key>CFBundleExecutable</key>
    <string>Ping</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Ping</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$APP_VERSION</string>
    <key>CFBundleVersion</key>
    <string>$APP_BUILD</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

# 本地 ad-hoc 签名，方便直接运行
codesign --force --sign - "$STAGED_APP"

rm -rf "$APP"
mkdir -p "$(dirname "$APP")"
ditto "$STAGED_APP" "$APP"

echo "已生成：$APP"

if [ "$COMMAND" = "run" ]; then
    # 已经在运行时 open 只会激活旧进程，先退出它才能跑到新编译的版本
    if pkill -f "$APP/Contents/MacOS/Ping"; then
        sleep 0.5
    fi
    open "$APP"
fi
