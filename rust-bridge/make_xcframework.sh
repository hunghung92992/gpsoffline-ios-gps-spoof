#!/bin/bash
# Build script: create IdeviceFFI.xcframework from rust-bridge (aarch64-apple-ios)
# Requires: cargo, xcodebuild (macOS)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TARGET="${RUST_TARGET:-aarch64-apple-ios}"
OUT_XCFW="${1:-$REPO_ROOT/ios-app/IdeviceFFI.xcframework}"

echo "=== Building rust-bridge ($TARGET) ==="
cd "$SCRIPT_DIR"
cargo build --release --target "$TARGET"

LIB="$SCRIPT_DIR/target/$TARGET/release/librust_bridge.a"
if [[ ! -f "$LIB" ]]; then
    echo "Error: librust_bridge.a not found at $LIB"
    exit 1
fi

echo "=== Creating IdeviceFFI.xcframework at $OUT_XCFW ==="
rm -rf "$OUT_XCFW"
xcodebuild -create-xcframework \
    -library "$LIB" \
    -headers "$SCRIPT_DIR/include" \
    -output "$OUT_XCFW"

echo "=== Done ==="
ls -la "$OUT_XCFW"
