#!/bin/sh
# Copy the pinned libopaque/liboprf C sources and the iOS/macOS slices of Clibsodium.xcframework
# into the Expo app's native module (app/modules/portcullis-device/ios/Vendor) and the native app's
# Swift package (ios/PortcullisKit). Run after changing PINS.
# Usage: vendor-ios.sh [WORKDIR]
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/PINS"
WORK=${1:-$(mktemp -d)}
DEST="$HERE/../../app/modules/portcullis-device/ios/Vendor"
sh "$HERE/fetch.sh" "$WORK"

rm -rf "$DEST/opaque"
mkdir -p "$DEST/opaque/oprf"
for file in opaque.c opaque.h common.c common.h; do
    cp "$WORK/libopaque/src/$file" "$DEST/opaque/$file"
done
cp "$WORK/libopaque/LICENSE" "$DEST/opaque/LICENSE.libopaque"
for file in oprf.c oprf.h toprf.c toprf.h utils.c utils.h; do
    cp "$WORK/liboprf/src/$file" "$DEST/opaque/oprf/$file"
done
cp "$WORK/liboprf/LICENSE" "$DEST/opaque/LICENSE.liboprf"
cat >"$DEST/opaque/PROVENANCE.md" <<EOT
# Vendored OPAQUE sources

Unmodified copies of the files below, at the commits pinned in \`third_party/opaque/PINS\`
(refresh with \`sh third_party/opaque/vendor-ios.sh\`). Both libraries are LGPL-3.0-or-later;
see LICENSE.libopaque and LICENSE.liboprf.

| Here | From |
| --- | --- |
| \`opaque.c\`, \`opaque.h\`, \`common.c\`, \`common.h\` | $LIBOPAQUE_REPO \`src/\` @ $LIBOPAQUE_COMMIT |
| \`oprf/{oprf,toprf,utils}.{c,h}\` | $LIBOPRF_REPO \`src/\` @ $LIBOPRF_COMMIT |

Only the files libopaque needs are included (no threshold DKG code). libsodium comes from
\`../Clibsodium.xcframework\` ($SWIFT_SODIUM_REPO @ $SWIFT_SODIUM_COMMIT); its HKDF is used
(\`HAVE_SODIUM_HKDF=1\`).
EOT

# Clibsodium: keep the iOS device, iOS simulator and macOS slices (macOS builds the interop test).
SLICES="ios-arm64_arm64e ios-arm64_arm64e_x86_64-simulator macos-arm64_arm64e_x86_64"
git -C "$WORK" init -q swift-sodium 2>/dev/null || true
git -C "$WORK/swift-sodium" remote add origin "$SWIFT_SODIUM_REPO" 2>/dev/null || true
git -C "$WORK/swift-sodium" fetch -q --depth 1 origin "$SWIFT_SODIUM_COMMIT"
git -C "$WORK/swift-sodium" checkout -q --detach FETCH_HEAD
rm -rf "$DEST/Clibsodium.xcframework"
mkdir -p "$DEST/Clibsodium.xcframework"
for slice in $SLICES; do
    cp -R "$WORK/swift-sodium/Clibsodium.xcframework/$slice" "$DEST/Clibsodium.xcframework/$slice"
done
cp "$WORK/swift-sodium/LICENSE" "$DEST/Clibsodium.xcframework/LICENSE.swift-sodium"
python3 - "$WORK/swift-sodium/Clibsodium.xcframework/Info.plist" "$DEST/Clibsodium.xcframework/Info.plist" $SLICES <<'PY'
import plistlib, sys
source, target, *keep = sys.argv[1:]
with open(source, "rb") as handle:
    plist = plistlib.load(handle)
plist["AvailableLibraries"] = [lib for lib in plist["AvailableLibraries"] if lib["LibraryIdentifier"] in keep]
with open(target, "wb") as handle:
    plistlib.dump(plist, handle)
PY
# The native app's package keeps the same files: C sources in its COpaque target, the
# xcframework next to Package.swift.
KIT="$HERE/../../ios/PortcullisKit"
rm -rf "$KIT/Sources/COpaque/opaque" "$KIT/Vendor/Clibsodium.xcframework"
cp -R "$DEST/opaque" "$KIT/Sources/COpaque/opaque"
mkdir -p "$KIT/Vendor"
cp -R "$DEST/Clibsodium.xcframework" "$KIT/Vendor/Clibsodium.xcframework"
echo "vendored into $DEST and $KIT"
