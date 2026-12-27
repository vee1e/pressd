#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_OUT="$ROOT_DIR/build/tests"
SDK_PATH="$(xcrun --show-sdk-path)"
HOST_ARCH="$(uname -m)"
TARGET="${HOST_ARCH}-apple-macos14.0"

mkdir -p "$TEST_OUT"

clang -O2 -Wall -Wextra -Werror -fobjc-arc \
    -isysroot "$SDK_PATH" \
    -target "$TARGET" \
    "$ROOT_DIR/Tests/test_pressd.m" \
    -framework AppKit \
    -framework ApplicationServices \
    -framework Carbon \
    -framework CoreGraphics \
    -framework Foundation \
    -framework IOKit \
    -o "$TEST_OUT/pressd_tests"

"$TEST_OUT/pressd_tests"
