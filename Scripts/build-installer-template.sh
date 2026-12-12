#!/bin/sh
set -eu

SRC_ROOT="${SRCROOT:-$(cd -- "$(dirname -- "$0")/.." && pwd)}"
INSTALLER_DIR="${FNMAC_INSTALLER_DIR:-$SRC_ROOT/../FnMacInstaller}"

if [ -n "${TARGET_BUILD_DIR:-}" ] && [ -n "${UNLOCALIZED_RESOURCES_FOLDER_PATH:-}" ]; then
  RESOURCES="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
else
  RESOURCES="${1:?usage: build-installer-template.sh <resources-dir>}"
fi

if [ ! -f "$INSTALLER_DIR/Sources/Fortnite.swift" ]; then
  echo "warning: FnMacInstaller sources not found at $INSTALLER_DIR. The Install section will report that the Fortnite.app template is missing. Set FNMAC_INSTALLER_DIR or clone FnMacInstaller next to FnMacAssistant."
  exit 0
fi

SDK="$(xcrun --sdk macosx --show-sdk-path)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/FnMacTemplate.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT HUP INT TERM
mkdir -p "$WORK/module-cache"

GAME="$RESOURCES/Fortnite.app"
rm -rf "$GAME"
mkdir -p "$GAME/Contents/MacOS" "$GAME/Contents/Resources"

S="$INSTALLER_DIR/Sources"
cp "$INSTALLER_DIR/Resources/Fortnite-Info.plist" "$GAME/Contents/Info.plist"
cp "$INSTALLER_DIR/Assets/UpdatePublicKey.bin" "$GAME/Contents/Resources/UpdatePublicKey.bin"
cp "$INSTALLER_DIR/Assets/UpdatePublicKey-macbook.bin" "$GAME/Contents/Resources/UpdatePublicKey-macbook.bin"

SET="$WORK/Fortnite.iconset"
mkdir -p "$SET"
for SIZE in 16 32 128 256 512; do
  /usr/bin/sips -z "$SIZE" "$SIZE" "$INSTALLER_DIR/Assets/Fortnite.png" --out "$SET/icon_${SIZE}x${SIZE}.png" >/dev/null
  DOUBLE=$((SIZE * 2))
  /usr/bin/sips -z "$DOUBLE" "$DOUBLE" "$INSTALLER_DIR/Assets/Fortnite.png" --out "$SET/icon_${SIZE}x${SIZE}@2x.png" >/dev/null
done
/usr/bin/iconutil -c icns "$SET" -o "$GAME/Contents/Resources/Fortnite.icns"

CFLAGS="-O2 -arch arm64 -mmacosx-version-min=13.1 -fobjc-arc -isysroot $SDK"
xcrun clang $CFLAGS -c "$S/SessionDiscovery.m" -o "$WORK/SessionDiscovery.o"
xcrun clang $CFLAGS -Wno-deprecated-declarations -c "$S/SessionStore.m" -o "$WORK/SessionStore.o"
cp "$S/Fortnite.swift" "$WORK/main.swift"
xcrun swiftc -O -sdk "$SDK" -target arm64-apple-macos13.1 -module-cache-path "$WORK/module-cache" \
  -import-objc-header "$S/SessionStore.h" \
  "$S/ReleaseUpdater.swift" "$S/AdapterLoader.swift" "$S/DiscordRPC.swift" "$S/Options.swift" \
  "$S/StartupDiagnostics.swift" "$S/SessionBroker.swift" \
  "$WORK/SessionStore.o" "$WORK/SessionDiscovery.o" "$WORK/main.swift" \
  -framework Security -o "$GAME/Contents/MacOS/Fortnite"

DYFLAGS="-isysroot $SDK -dynamiclib -arch arm64 -mmacosx-version-min=13.1 -O2 -fobjc-arc"
xcrun clang $DYFLAGS -Wno-deprecated-declarations -framework Foundation -framework Security \
  -install_name @rpath/FnMacMemoryCompat.dylib \
  "$S/MemoryCompat.c" "$S/SessionDiscovery.m" "$S/SessionCompat.m" "$S/StoreCompat.m" "$S/ProcessScope.m" \
  -o "$GAME/Contents/Resources/FnMacMemoryCompat.dylib"
xcrun clang $DYFLAGS -framework Foundation -framework AppKit -framework QuartzCore \
  -install_name @rpath/FnMacFrameCompat.dylib \
  "$S/FrameCompat.m" "$S/FramePacing.m" "$S/ProcessScope.m" "$S/PointerCompat.m" "$S/TitleBarCompat.m" \
  -o "$GAME/Contents/Resources/FnMacFrameCompat.dylib"
xcrun clang $DYFLAGS -framework Foundation \
  -install_name @rpath/FnMacAudioCompat.dylib \
  "$S/AudioCompat.m" "$S/MovieCompat.m" "$S/ProcessScope.m" \
  -o "$GAME/Contents/Resources/FnMacAudioCompat.dylib"

for LIB in "$GAME/Contents/Resources/"*.dylib; do
  /usr/bin/codesign --force --sign - --timestamp=none "$LIB"
done
/usr/bin/xattr -rd com.apple.FinderInfo "$GAME" 2>/dev/null || true
/usr/bin/codesign --force --sign - --timestamp=none --entitlements "$INSTALLER_DIR/Resources/Fortnite.entitlements" "$GAME"
/usr/bin/codesign --verify --deep --strict "$GAME"

mkdir -p "$RESOURCES/ThirdPartyNotices"
if [ -f "$INSTALLER_DIR/THIRD_PARTY_NOTICES/FnMacAssistant.txt" ]; then
  cp "$INSTALLER_DIR/THIRD_PARTY_NOTICES/FnMacAssistant.txt" "$RESOURCES/ThirdPartyNotices/"
fi

echo "Fortnite.app template built at $GAME"
