#!/bin/bash
set -euo pipefail
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
cd "$SRCROOT/Native"
# SwiftPM Copus supplies the Opus symbols when Xcode links the final application.
export OPUS_LIB_DIR="$BUILT_PRODUCTS_DIR" OPUS_NO_PKG=1
unset SDKROOT
libs=()
for arch in $ARCHS; do
    case "$PLATFORM_NAME-$arch" in
        iphoneos-arm64) target=aarch64-apple-ios ;;
        iphonesimulator-arm64) target=aarch64-apple-ios-sim ;;
        iphonesimulator-x86_64) target=x86_64-apple-ios ;;
        *) echo "Unsupported platform $PLATFORM_NAME/$arch"; exit 1 ;;
    esac
    cargo build --locked --release --target "$target"
    libs+=("target/$target/release/libhxvoice.a")
done
xcrun lipo -create "${libs[@]}" -output "$BUILT_PRODUCTS_DIR/libhxvoice.a"
