#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
APP_NAME="PortDeck"
BUNDLE_ID="dev.portdeck.app"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="$ROOT_DIR/dist/$APP_NAME.app"
APP_CONTENTS="$APP_BUNDLE/Contents"
APP_BINARY="$APP_CONTENTS/MacOS/$APP_NAME"
INSTALLED_APP="/Applications/$APP_NAME.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
VERSION_PLIST="$ROOT_DIR/Sources/PortDeck/Resources/Info.plist"
APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$VERSION_PLIST")"
APP_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$VERSION_PLIST")"

case "$MODE" in
    run|--debug|debug|--logs|logs|--telemetry|telemetry|--verify|verify|--build-only|--install|--install-desktop|install-desktop) ;;
    *)
        echo "usage: $0 [run|--debug|--logs|--telemetry|--verify|--build-only|--install|--install-desktop]" >&2
        exit 2
        ;;
esac

# The same executable also runs a headless log relay for retained services.
# Those relays must not be mistaken for a GUI instance or terminated by an update.
gui_process_ids() {
    local pid command
    for pid in $(pgrep -x "$APP_NAME" || true); do
        command="$(ps -ww -p "$pid" -o command=)"
        case "$command" in
            *" --portdeck-log-relay "*) continue ;;
        esac
        if [[ -n "$command" ]]; then echo "$pid"; fi
    done
}

# Rebuilding an executable underneath a running app can interrupt its services.
if [[ -n "$(gui_process_ids)" ]]; then
    echo "请先退出 PortDeck，再构建或安装；脚本不会终止应用或它管理的服务。" >&2
    exit 1
fi

cd "$ROOT_DIR"
swift build
BUILD_BINARY="$(swift build --show-bin-path)/$APP_NAME"

/bin/mkdir -p "$ROOT_DIR/dist"
STAGING_DIR="$(mktemp -d "$ROOT_DIR/dist/.portdeck-build.XXXXXX")"
STAGED_APP="$STAGING_DIR/$APP_NAME.app"
cleanup() { /bin/rm -rf "$STAGING_DIR"; }
trap cleanup EXIT
/bin/mkdir -p "$STAGED_APP/Contents/MacOS" "$STAGED_APP/Contents/Resources"
/bin/cp "$BUILD_BINARY" "$STAGED_APP/Contents/MacOS/$APP_NAME"
/bin/chmod +x "$STAGED_APP/Contents/MacOS/$APP_NAME"
/bin/cp "$ROOT_DIR/Sources/PortDeck/Resources/AppIcon.icns" "$STAGED_APP/Contents/Resources/AppIcon.icns"

cat >"$STAGED_APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIconFile</key><string>AppIcon.icns</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$APP_VERSION</string>
  <key>CFBundleVersion</key><string>$APP_BUILD</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleURLTypes</key>
  <array><dict><key>CFBundleURLSchemes</key><array><string>portdeck</string></array></dict></array>
</dict>
</plist>
PLIST

# Local ad-hoc signing has no Apple identity or expiring provisioning profile.
/usr/bin/codesign --force --sign - --timestamp=none "$STAGED_APP"
/usr/bin/codesign --verify --deep --strict "$STAGED_APP"
if [[ -d "$APP_BUNDLE" ]]; then
    "$LSREGISTER" -u "$APP_BUNDLE" >/dev/null 2>&1 || true
    /bin/rm -rf "$APP_BUNDLE"
fi
/bin/mv "$STAGED_APP" "$APP_BUNDLE"

verify_running() {
    local binary="$1/Contents/MacOS/$APP_NAME"
    local pid
    for pid in $(gui_process_ids); do
        if [[ "$(ps -p "$pid" -o comm=)" == "$binary" ]]; then
            return 0
        fi
    done
    echo "未检测到目标应用进程：$binary" >&2
    return 1
}

install_app() {
    local target="$1"
    local archive=""
    local parent
    parent="$(dirname "$target")"
    /bin/mkdir -p "$parent" "$ROOT_DIR/.old-portdeck-copies"
    local install_stage
    install_stage="$(mktemp -d "$parent/.portdeck-install.XXXXXX")"
    if ! /usr/bin/ditto "$APP_BUNDLE" "$install_stage/$APP_NAME.app"; then
        /bin/rm -rf "$install_stage"
        return 1
    fi
    if [[ -e "$target" ]]; then
        archive="$ROOT_DIR/.old-portdeck-copies/$APP_NAME-$(date +%Y%m%d-%H%M%S)-$$.app"
        if [[ -d "$target/Contents/PlugIns/PortDeckWidget.appex" ]]; then
            /usr/bin/pluginkit -r "$target/Contents/PlugIns/PortDeckWidget.appex" >/dev/null 2>&1 || true
            local widget_pid
            for widget_pid in $(pgrep -x PortDeckWidget || true); do
                if [[ "$(ps -ww -p "$widget_pid" -o comm=)" == "$target/Contents/PlugIns/PortDeckWidget.appex/Contents/MacOS/PortDeckWidget" ]]; then
                    kill -TERM "$widget_pid" 2>/dev/null || true
                fi
            done
        fi
        "$LSREGISTER" -u "$target" >/dev/null 2>&1 || true
        /bin/mv "$target" "$archive"
        "$LSREGISTER" -u "$archive" >/dev/null 2>&1 || true
        echo "旧应用已备份：$archive"
    fi
    if ! /bin/mv "$install_stage/$APP_NAME.app" "$target"; then
        if [[ -n "$archive" ]]; then /bin/mv "$archive" "$target"; fi
        /bin/rm -rf "$install_stage"
        return 1
    fi
    /bin/rmdir "$install_stage"
    /usr/bin/codesign --verify --deep --strict "$target"
    echo "已安装：$target"
}

case "$MODE" in
    --build-only) ;;
    --install)
        install_app "$INSTALLED_APP"
        "$LSREGISTER" -u "$APP_BUNDLE" >/dev/null 2>&1 || true
        "$LSREGISTER" -f "$INSTALLED_APP"
        /usr/bin/open "$INSTALLED_APP"
        sleep 2
        verify_running "$INSTALLED_APP"
        ;;
    --install-desktop|install-desktop)
        install_app "$HOME/Desktop/$APP_NAME.app"
        ;;
    --debug|debug) lldb -- "$APP_BINARY" ;;
    --logs|logs)
        /usr/bin/open "$APP_BUNDLE"
        /usr/bin/log stream --info --style compact --predicate "process == \"$APP_NAME\""
        ;;
    --telemetry|telemetry)
        /usr/bin/open "$APP_BUNDLE"
        /usr/bin/log stream --info --style compact --predicate "subsystem == \"$BUNDLE_ID\""
        ;;
    --verify|verify)
        /usr/bin/open "$APP_BUNDLE"
        sleep 2
        verify_running "$APP_BUNDLE"
        ;;
    run) /usr/bin/open "$APP_BUNDLE" ;;
esac
