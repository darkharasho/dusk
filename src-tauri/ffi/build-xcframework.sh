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
SIM_ARM="aarch64-apple-ios-sim"
SIM_X86="x86_64-apple-ios"

# The GitHub OAuth client ID is baked into dusk-core at compile time (it is
# public by design — the device flow has no secret). Passed through
# explicitly rather than left to inheritance so it is obvious that a build
# without it produces an app that says sign-in is unavailable in this build,
# and so a changed value reaches cargo's `rerun-if-env-changed`.
export DUSK_GITHUB_CLIENT_ID="${DUSK_GITHUB_CLIENT_ID:-}"
if [[ -z "$DUSK_GITHUB_CLIENT_ID" ]]; then
    echo "==> No DUSK_GITHUB_CLIENT_ID: this build will have no GitHub sign-in"
fi

echo "==> Building for $DEVICE, $SIM_ARM and $SIM_X86 ($PROFILE)"
for target in "$DEVICE" "$SIM_ARM" "$SIM_X86"; do
    rustup target add "$target" >/dev/null 2>&1 || true
    cargo build -p dusk-ffi $PROFILE_FLAG --target "$target"
done

# One simulator library covering both architectures. Without the x86_64 half,
# an app builds only where the simulator happens to be arm64: Xcode asks for
# whatever the Mac is, and on an Intel one — or any build that does not pin
# ARCHS — the link fails with "found architecture arm64, required x86_64" and
# a hundred lines of ignored objects. `lipo` rather than two slices, because
# an XCFramework may carry only one per platform-variant.
echo "==> Fattening the simulator library"
SIM_FAT="$OUT/libdusk_ffi-sim.a"
mkdir -p "$OUT"
lipo -create \
    "$TARGET_DIR/$SIM_ARM/$PROFILE/libdusk_ffi.a" \
    "$TARGET_DIR/$SIM_X86/$PROFILE/libdusk_ffi.a" \
    -output "$SIM_FAT"
lipo -info "$SIM_FAT"

# Each slice needs the header beside it, in a directory of its own: an
# XCFramework records one headers path per slice and copies what it finds.
echo "==> Staging headers"
# NB: not the fat simulator library — it was built in the step above and is
# consumed below. Removing it here is how this broke once.
rm -rf "$OUT/headers" "$XCFRAMEWORK"
mkdir -p "$OUT/headers/include"
cp "$FFI_DIR/include/dusk.h" "$OUT/headers/include/"

# A module map, so Swift can `import CDuskFFI` without a bridging header.
#
# The name matches `ios/DuskKit/Sources/CDuskFFI` deliberately. DuskKit's Swift
# says `import CDuskFFI`, and those files are compiled both by `swift test`
# (where the package's own C target provides the module) and into the iOS app
# target (where this XCFramework does). One name means those sources need no
# conditional import.
cat > "$OUT/headers/include/module.modulemap" <<'EOF'
module CDuskFFI {
    header "dusk.h"
    export *
}
EOF

echo "==> Assembling $XCFRAMEWORK"
xcodebuild -create-xcframework \
    -library "$TARGET_DIR/$DEVICE/$PROFILE/libdusk_ffi.a" \
    -headers "$OUT/headers/include" \
    -library "$SIM_FAT" \
    -headers "$OUT/headers/include" \
    -output "$XCFRAMEWORK"

echo
echo "Built $XCFRAMEWORK"
du -sh "$XCFRAMEWORK"
