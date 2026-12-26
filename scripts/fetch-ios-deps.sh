#!/bin/bash
# Fetch the two C libraries the streaming client needs, and check out the
# streaming protocol.
#
# Nothing here is Dusk's code and nothing here is in the repository:
#
#   ios/vendor/moonlight-common-c    a submodule, pinned by commit
#   ios/vendor/deps/opus             libopus, prebuilt for iOS
#   ios/vendor/deps/openssl          libcrypto, prebuilt for iOS
#
# # Why prebuilt rather than built here
#
# Both are upstream's own, from the same pinned release the streaming client
# is built against, with the archive's digest checked. Building OpenSSL for
# four Apple slices from source is twenty minutes of a build that currently
# takes six, and a libcrypto Dusk compiled itself would be a libcrypto nobody
# has ever run this client against. The alternative — committing 34 MB of
# static libraries — makes every clone of the repository carry them.
#
# # Why this is not a manual step
#
# `.github/workflows/ios.yml` runs it, and so does anyone building locally;
# it is idempotent and skips what is already there. The two libraries are
# what `ios/vendor/moonlight-ios/Connection.m` means by "Run
# scripts/fetch-ios-deps.sh" if a build ever reaches that #error.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"
VENDOR="$ROOT/ios/vendor"
DEPS="$VENDOR/deps"

# moonlight-stream/moonlight-mobile-deps, the release moonlight-ios
# e4ba712ac79d5821d16c907625ce9e8f5fd89bcc builds against. Pinned by tag and
# checked by digest: an asset a tag points at can be replaced, and a silently
# different libcrypto is the kind of thing nobody notices until a stream
# will not decrypt.
DEPS_TAG="v4"
DEPS_ASSET="moonlight-apple-deps.zip"
DEPS_SHA256="977ad42fa611ee7556b742b1c6aa7e4661a8b4fa8ddcb076e231806f9c9e8e27"
DEPS_URL="https://github.com/moonlight-stream/moonlight-mobile-deps/releases/download/$DEPS_TAG/$DEPS_ASSET"

# ---------------------------------------------------------------- submodule

if [[ ! -f "$VENDOR/moonlight-common-c/src/Limelight.h" ]]; then
    echo "==> Checking out moonlight-common-c"
    git -C "$ROOT" submodule update --init --recursive ios/vendor/moonlight-common-c
else
    # Its own submodules — enet and nanors — are not optional: the library
    # does not compile without them, and a shallow clone of the outer one
    # leaves them empty.
    git -C "$ROOT" submodule update --init --recursive ios/vendor/moonlight-common-c >/dev/null
fi

# ----------------------------------------------------------- opus, libcrypto

# The marker is the tag, so bumping `DEPS_TAG` refetches rather than silently
# keeping the old libraries.
STAMP="$DEPS/.tag"
if [[ -f "$STAMP" && "$(cat "$STAMP")" == "$DEPS_TAG" ]]; then
    echo "==> opus and libcrypto are already here ($DEPS_TAG)"
    exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "==> Downloading $DEPS_ASSET ($DEPS_TAG)"
curl -fsSL -o "$TMP/$DEPS_ASSET" "$DEPS_URL"

echo "==> Checking its digest"
ACTUAL="$(shasum -a 256 "$TMP/$DEPS_ASSET" | cut -d' ' -f1)"
if [[ "$ACTUAL" != "$DEPS_SHA256" ]]; then
    echo "The archive does not match the digest this repository pins." >&2
    echo "  expected $DEPS_SHA256" >&2
    echo "  got      $ACTUAL" >&2
    exit 1
fi

# Only what is linked. The archive also carries FFmpeg, SDL3, libexpat and
# tvOS slices of everything: Dusk's client has no AV1 path to need FFmpeg
# for, plays its audio through AudioQueue rather than SDL, and does not
# compile the one file (Pairing.c) that wanted expat.
echo "==> Extracting opus and openssl"
rm -rf "$DEPS"
mkdir -p "$DEPS"
unzip -q "$TMP/$DEPS_ASSET" \
    "opus/include/*" "opus/lib/iOS/*" "opus/lib/iOS-Sim/*" \
    "openssl/include/*" "openssl/lib/iOS/libcrypto.a" "openssl/lib/iOS-Sim/libcrypto.a" \
    -d "$DEPS"

echo "$DEPS_TAG" > "$STAMP"
du -sh "$DEPS"
echo "Fetched into $DEPS"
