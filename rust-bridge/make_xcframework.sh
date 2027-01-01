#!/bin/bash
# Build script: create IdeviceFFI.xcframework from idevice-ffi (aarch64-apple-ios)
# Requires: cargo, cbindgen

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUTPUT_DIR="$SCRIPT_DIR/build"

echo "=== Building IdeviceFFI.xcframework ==="

# Step 0: Install cbindgen if missing
if ! command -v cbindgen &>/dev/null; then
    echo "Installing cbindgen..."
    cargo install cbindgen --locked
fi

# Step 1: Build idevice-ffi static lib as a dependency
# The build produces libidevice_ffi.a in target/<triple>/release/
cd "$SCRIPT_DIR"

# Build with the features we need (dvt + location_simulation + rsd + core_device + tunnel)
RUSTFLAGS="-C link-arg=-lcrypto -C link-arg=-lz" \
    cargo build --release \
    --target aarch64-apple-ios \
    --features "dvt location_simulation core_device_proxy rsd tunnel_tcp_stack remote_pairing" \
    -Zbuild-std=std,palletinkit 2>/dev/null || \
    cargo build --release --target aarch64-apple-ios \
        --features "dvt location_simulation core_device_proxy rsd tunnel_tcp_stack remote_pairing"

# Step 2: Locate libidevice_ffi.a and our librust_bridge.a
DEV_FFI_LIB="$SCRIPT_DIR/target/aarch64-apple-ios/release/libidevice_ffi.a"
RSB_LIB="$SCRIPT_DIR/target/aarch64-apple-ios/release/librust_bridge.a"
HEADER_IN="$SCRIPT_DIR/include"

if [[ ! -f "$DEV_FFI_LIB" ]]; then
    echo "Error: libidevice_ffi.a not found at $DEV_FFI_LIB"
    exit 1
fi

# The idevice-ffi crate generates its header in its own build dir; copy it
IDEVICE_H_SRC="$SCRIPT_DIR/target/aarch64-apple-ios/release/build/idevice-ffi-*/out/idevice.h"
IDEVICE_H_DEST="$HEADER_IN/idevice.h"

if [[ -f "$IDEVICE_H_SRC" ]]; then
    # idevice-ffi generates idevice.h with embedded plist.h via cbindgen
    cp "$IDEVICE_H_SRC" "$IDEVICE_H_DEST"
else
    # Alternatively, use the idevice.h from git as fallback
    curl -sL "https://raw.githubusercontent.com/jkcoxson/idevice/master/ffi/idevice.h" > "$IDEVICE_H_DEST" 2>/dev/null || true
fi

# Generate combined header if needed
if [[ ! -f "$IDEVICE_H_DEST" ]]; then
    # cbindgen for rust_bridge
    cbindgen "$SCRIPT_DIR" --crate rust-bridge --output "$HEADER_IN/rust_bridge.h"
fi

# Step 3: Merge libraries (static archive merge requires nm/ar)
# We link both librust_bridge.a and libidevice_ffi.a into IdeviceFFI.xcframework.
# For Swift, the convention is to include both .a files.

FRAMEWORK_DIR="$OUTPUT_DIR/IdeviceFFI.xcframework"
FRAMEWORK="$FRAMEWORK_DIR/ios-arm64/IdeviceFFI.framework"

rm -rf "$FRAMEWORK_DIR"
mkdir -p "$FRAMEWORK/Headers"
mkdir -p "$FRAMEWORK"

# Copy header files
cp "$HEADER_IN"/rust_bridge.h "$FRAMEWORK/Headers/"
if [[ -f "$IDEVICE_H_DEST" ]]; then
    cp "$IDEVICE_H_DEST" "$FRAMEWORK/Headers/"
fi

# Copy module.modulemap (user must provide or use the one in Headers)
cp "$HEADER_IN"/module.modulemap "$FRAMEWORK/Headers/"

# Create merged static library for the framework
# Both .a archives need to be available; Swift links them via -l flags.
# Convention: libIdeviceFFI.a is the combined archive.
# We use ar rcs to merge.

if command -v lipo &>/dev/null; then
    # macOS ar/lipo path for xcframework packaging
    # For now, just place the two libs; Xcode will pick both.
    cp "$DEV_FFI_LIB" "$FRAMEWORK/libIdeviceFFI_idevice.a"
    cp "$RSB_LIB" "$FRAMEWORK/libIdeviceFFI_bridge.a"
    # Create a combined .a for the framework
    cd "$FRAMEWORK"
    ar -M <<EOF
    CREATE
    ADDLIB libIdeviceFFI_idevice.a
    ADDLIB libIdeviceFFI_bridge.a
    SAVE
EOF
    mv libIdeviceFFI.a libIdeviceFFI_combined.a 2>/dev/null || true
else
    echo "ar/lipo not available; copying libs separately"
    cp "$DEV_FFI_LIB" "$FRAMEWORK/libidevice_ffi.a"
    cp "$RSB_LIB" "$FRAMEWORK/librust_bridge.a"
fi

# Create xcframework plist
cat > "$FRAMEWORK_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>platform</key>
    <string>ios</string>
    <key>architecture</key>
    <string>arm64</string>
</dict>
</plist>
EOF

echo "=== IdeviceFFI.xcframework created at $FRAMEWORK_DIR ==="
ls -la "$FRAMEWORK_DIR"