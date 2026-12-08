#!/bin/sh
# Builds SuperAir.app (the menu-bar icon) into mac/dist. Signed with the first code-signing
# identity in the keychain, so macOS keeps its Screen Recording and Accessibility permissions
# across rebuilds; with none, signed ad hoc, and macOS asks again after each build.
set -e
cd "$(dirname "$0")/.."
swift build -c release --product SuperAirMac
APP=dist/SuperAir.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/SuperAirMac "$APP/Contents/MacOS/SuperAir"
cp Info.plist "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# The iPhone remote's fonts, for the desk under the menu-bar icon.
cp -R .build/release/SuperAirRemote_AirRemote.bundle "$APP/Contents/Resources/"
# The glasses as a sound device: built here, installed from the menu (it needs an administrator).
cmake -S Driver -B .build/driver -G "Unix Makefiles" >/dev/null
cmake --build .build/driver -j8 >/dev/null
cp -R .build/driver/SuperAirAudio.driver "$APP/Contents/Resources/"
IDENTITY=$(security find-identity -v -p codesigning | awk 'NR==1 && /\)/ {print $2}')
codesign --force --sign "${IDENTITY:--}" "$APP/Contents/Resources/SuperAirAudio.driver"
codesign --force --sign "${IDENTITY:--}" "$APP"
codesign --verify "$APP"
echo "$APP"
