#!/bin/zsh
# Builds Halo.app into ./build (signed with your Apple Development team so WeatherKit works).
set -e
cd "$(dirname "$0")"
xcodegen generate --quiet
xcodebuild -project Halo.xcodeproj -scheme Halo -configuration Release \
  -derivedDataPath .build/xcode -allowProvisioningUpdates -quiet build
rm -rf build/Halo.app
mkdir -p build
cp -R .build/xcode/Build/Products/Release/Halo.app build/Halo.app
# Only the copy in /Applications should answer Spotify's sign-in link, not these build copies.
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
$LSREG -u "$PWD/.build/xcode/Build/Products/Release/Halo.app" 2>/dev/null || true
$LSREG -u "$PWD/build/Halo.app" 2>/dev/null || true
echo "Built build/Halo.app"
