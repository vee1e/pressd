#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_OUT="$ROOT_DIR/build/tests"
SDK_PATH="$(xcrun --show-sdk-path)"
HOST_ARCH="$(uname -m)"
TARGET="${HOST_ARCH}-apple-macos14.0"

mkdir -p "$TEST_OUT"

clang -O2 -fobjc-arc \
    -isysroot "$SDK_PATH" \
    -target "$TARGET" \
    -c "$ROOT_DIR/Sources/Bridge/SafeNSEvent.m" \
    -o "$TEST_OUT/SafeNSEvent.o"

swiftc -O -swift-version 5 \
    -sdk "$SDK_PATH" \
    -target "$TARGET" \
    -import-objc-header "$ROOT_DIR/Sources/Bridge/SafeNSEvent.h" \
    "$ROOT_DIR/Sources/Logger.swift" \
    "$ROOT_DIR/Sources/KeyComboParser.swift" \
    "$ROOT_DIR/Sources/Config.swift" \
    "$ROOT_DIR/Sources/ForceClickEngine.swift" \
    "$ROOT_DIR/Tests/RunTests.swift" \
    "$TEST_OUT/SafeNSEvent.o" \
    -framework AppKit \
    -framework Carbon \
    -framework CoreGraphics \
    -framework Foundation \
    -o "$TEST_OUT/pressd_tests"

"$TEST_OUT/pressd_tests"
