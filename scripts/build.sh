#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
OBJ_DIR="$BUILD_DIR/obj"
APP_BUNDLE="$BUILD_DIR/pressd.app"
DIST_DIR="$ROOT_DIR/dist"
MIN_MACOS="14.0"

MODE="${1:-}"

for tool in clang lipo strip codesign; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: required build tool '$tool' not found (install Xcode Command Line Tools)" >&2
        exit 1
    fi
done

if [[ ! -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
    echo "==> Generating AppIcon.icns..."
    swift "$ROOT_DIR/scripts/make_icon.swift" "$ROOT_DIR/Resources/AppIcon.icns"
fi

SDK_PATH="$(xcrun --show-sdk-path)"
rm -rf "$OBJ_DIR" "$APP_BUNDLE"
mkdir -p "$OBJ_DIR" "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

build_slice() {
    local arch="$1"
    local target="${arch}-apple-macos${MIN_MACOS}"
    local bin_out="$OBJ_DIR/pressd_${arch}"

    echo "==> Building $arch slice ($target)..."
    clang -Os -flto -fvisibility=hidden -fobjc-arc \
        -Wall -Wextra -Werror \
        -isysroot "$SDK_PATH" \
        -target "$target" \
        "$ROOT_DIR/pressd.m" \
        -Wl,-dead_strip \
        -framework AppKit \
        -framework ApplicationServices \
        -framework Carbon \
        -framework CoreGraphics \
        -framework Foundation \
        -framework IOKit \
        -o "$bin_out"
    strip -x "$bin_out"
}

build_slice "arm64"
build_slice "x86_64"

echo "==> Creating universal Mach-O binary..."
lipo -create \
    "$OBJ_DIR/pressd_arm64" \
    "$OBJ_DIR/pressd_x86_64" \
    -output "$APP_BUNDLE/Contents/MacOS/pressd"
chmod 755 "$APP_BUNDLE/Contents/MacOS/pressd"

cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion $MIN_MACOS" "$APP_BUNDLE/Contents/Info.plist"
printf "APPL????" > "$APP_BUNDLE/Contents/PkgInfo"
cp "$ROOT_DIR/Resources/config.example.json" "$APP_BUNDLE/Contents/Resources/config.example.json"
cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

echo "==> Codesigning pressd.app..."
if [[ "$MODE" == "--release" ]]; then
    codesign --force --deep --sign - --identifier com.local.pressd "$APP_BUNDLE"
else
    SIGN_IDENTITY="${PRESSD_SIGN_IDENTITY:-pressd Dev}"
    if security find-identity -v -p codesigning 2>/dev/null | grep -q "\"$SIGN_IDENTITY\""; then
        codesign --force --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
    else
        codesign --force --deep --sign - --identifier com.local.pressd "$APP_BUNDLE"
    fi
fi
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Build complete:"
ls -lh "$APP_BUNDLE/Contents/MacOS/pressd"
lipo -info "$APP_BUNDLE/Contents/MacOS/pressd"

if [[ "$MODE" == "--install-app" ]]; then
    mkdir -p "$HOME/Applications"
    rm -rf "$HOME/Applications/pressd.app"
    ditto "$APP_BUNDLE" "$HOME/Applications/pressd.app"
    echo "==> Installed bundle to $HOME/Applications/pressd.app"
elif [[ "$MODE" == "--release" ]]; then
    rm -rf "$DIST_DIR"
    mkdir -p "$DIST_DIR"
    ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$DIST_DIR/pressd-macos-universal.zip"
    ls -lh "$DIST_DIR/pressd-macos-universal.zip"
fi
