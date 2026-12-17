#!/bin/bash
# Build dusk-ffi for iOS and wrap it as an XCFramework an Xcode target can
# link directly.
#
# Device and simulator are separate slices rather than one fat library: both
# are arm64 on Apple silicon, so `lipo` cannot tell them apart and refuses to
# combine them. An XCFramework is the supported way to ship both.
#
# Usage: ./build-xcframework.sh [--debug]
set -euo pipefail

PROFILE="release"
PROFILE_FLAG="--release"
if [[ "${1:-}" == "--debug" ]]; then
    PROFILE="debug"
    PROFILE_FLAG=""
fi

cd "$(dirname "$0")"
FFI_DIR="$PWD"
TARGET_DIR="$FFI_DIR/../target"
OUT="$FFI_DIR/build"
XCFRAMEWORK="$OUT/DuskFFI.xcframework"

DEVICE="aarch64-apple-ios"
SIM="aarch64-apple-ios-sim"

echo "==> Building for $DEVICE and $SIM ($PROFILE)"
for target in "$DEVICE" "$SIM"; do
    rustup target add "$target" >/dev/null 2>&1 || true
    cargo build -p dusk-ffi $PROFILE_FLAG --target "$target"
done

# Each slice needs the header beside it, in a directory of its own: an
# XCFramework records one headers path per slice and copies what it finds.
echo "==> Staging headers"
rm -rf "$OUT/headers" "$XCFRAMEWORK"
mkdir -p "$OUT/headers/include"
cp "$FFI_DIR/include/dusk.h" "$OUT/headers/include/"

# A module map, so Swift can `import DuskFFI` instead of needing a bridging
# header — which a Swift package cannot have.
cat > "$OUT/headers/include/module.modulemap" <<'EOF'
module DuskFFI {
    header "dusk.h"
    export *
}
EOF

echo "==> Assembling $XCFRAMEWORK"
xcodebuild -create-xcframework \
    -library "$TARGET_DIR/$DEVICE/$PROFILE/libdusk_ffi.a" \
    -headers "$OUT/headers/include" \
    -library "$TARGET_DIR/$SIM/$PROFILE/libdusk_ffi.a" \
    -headers "$OUT/headers/include" \
    -output "$XCFRAMEWORK"

echo
echo "Built $XCFRAMEWORK"
du -sh "$XCFRAMEWORK"
