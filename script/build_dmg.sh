#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="${1:-$ROOT_DIR/dist/PortDeck.app}"
if [[ $# -gt 2 || ! -d "$APP_BUNDLE" ]]; then
    echo "usage: $0 [PortDeck.app] [output.dmg]" >&2
    echo "Build the app first with ./script/build_and_run.sh --build-only." >&2
    exit 2
fi

/usr/bin/codesign --verify --deep --strict "$APP_BUNDLE"
APP_PLIST="$APP_BUNDLE/Contents/Info.plist"
APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PLIST")"
APP_EXECUTABLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP_PLIST")"
ARCHITECTURES="$(/usr/bin/lipo -archs "$APP_BUNDLE/Contents/MacOS/$APP_EXECUTABLE")"
case "$ARCHITECTURES" in
    arm64|x86_64) ARCH_LABEL="$ARCHITECTURES" ;;
    *arm64*x86_64*|*x86_64*arm64*) ARCH_LABEL="universal" ;;
    *) echo "Unsupported architectures: $ARCHITECTURES" >&2; exit 1 ;;
esac
OUTPUT="${2:-$ROOT_DIR/dist/PortDeck-$APP_VERSION-$ARCH_LABEL.dmg}"
if [[ "$OUTPUT" != *.dmg ]]; then
    echo "Output must end in .dmg" >&2
    exit 2
fi
/bin/mkdir -p "$(dirname "$OUTPUT")"
WORK_DIR="$(mktemp -d "$(dirname "$OUTPUT")/.portdeck-dmg.XXXXXX")"
cleanup() { /bin/rm -rf "$WORK_DIR"; }
trap cleanup EXIT
PAYLOAD="$WORK_DIR/payload"
/bin/mkdir -p "$PAYLOAD"
/usr/bin/ditto "$APP_BUNDLE" "$PAYLOAD/PortDeck.app"
/usr/bin/codesign --verify --deep --strict "$PAYLOAD/PortDeck.app"
/bin/cp "$ROOT_DIR/LICENSE" "$PAYLOAD/LICENSE"
/bin/ln -s /Applications "$PAYLOAD/Applications"
cat >"$PAYLOAD/安装说明.txt" <<'TEXT'
PortDeck 安装

1. 正常退出已运行的 PortDeck，按提示选择如何处理服务。
2. 将 PortDeck.app 拖到 Applications 文件夹，按系统提示替换旧版。
3. 从“应用程序”打开 PortDeck，然后推出此磁盘映像。

替换应用会保留用户的服务配置与偏好。
支持 macOS 14 或更新版本；请选用与电脑 CPU 架构匹配的构建。

此磁盘映像保留源应用的签名，不执行 Developer ID 签名或 Apple 公证。
本地默认构建使用 ad-hoc 签名，无个人开发证书或 provisioning profile。
通过网络下载后，macOS 仍会执行 Gatekeeper 检查。
TEXT
/usr/bin/hdiutil create -quiet -volname PortDeck -srcfolder "$PAYLOAD" \
    -format UDZO "$WORK_DIR/PortDeck.dmg"
/usr/bin/hdiutil verify -quiet "$WORK_DIR/PortDeck.dmg"
/bin/mv -f "$WORK_DIR/PortDeck.dmg" "$OUTPUT"
(
    cd "$(dirname "$OUTPUT")"
    /usr/bin/shasum -a 256 "$(basename "$OUTPUT")" >"$(basename "$OUTPUT").sha256"
)
echo "DMG: $OUTPUT"
echo "Architectures: $ARCHITECTURES"
echo "SHA-256: $OUTPUT.sha256"
