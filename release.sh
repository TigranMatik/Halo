#!/bin/zsh
# Makes the version other people can download: signed with Developer ID, checked by Apple
# (notarized), and packed into build/release/Halo.dmg, plus the appcast.xml that tells installed
# copies about it. Uses the Apple account signed in to Xcode and the update key in the Keychain.
# Raise both version numbers in project.yml first, then attach both files to a GitHub release
# tagged v<version>.
set -e
cd "$(dirname "$0")"
xcodegen generate --quiet
OUT=.build/release
rm -rf $OUT build/release
mkdir -p $OUT build/release
xcodebuild archive -project Halo.xcodeproj -scheme Halo -configuration Release \
  -destination 'generic/platform=macOS' -archivePath $OUT/Halo.xcarchive \
  -derivedDataPath .build/xcode -allowProvisioningUpdates -quiet
cat > $OUT/options.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>destination</key><string>upload</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>N7KNLMFGTQ</string>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath $OUT/Halo.xcarchive -exportPath $OUT/upload \
  -exportOptionsPlist $OUT/options.plist -allowProvisioningUpdates
echo "Waiting for Apple to approve it…"
for i in {1..60}; do
  xcodebuild -exportNotarizedApp -archivePath $OUT/Halo.xcarchive -exportPath $OUT/app >$OUT/notary.log 2>&1 && break
  sleep 20
done
[[ -d $OUT/app/Halo.app ]] || { cat $OUT/notary.log; exit 1; }
xcrun stapler validate $OUT/app/Halo.app
spctl -a -vv $OUT/app/Halo.app
# Packed outside the project folder: iCloud tags files on the Desktop, which breaks the signature.
DMG=$(mktemp -d)
ditto --norsrc --noextattr $OUT/app/Halo.app $DMG/Halo.app
codesign --verify --deep --strict $DMG/Halo.app
ln -s /Applications $DMG/Applications
hdiutil create -volname Halo -srcfolder $DMG -format UDZO -quiet build/release/Halo.dmg
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" $OUT/app/Halo.app/Contents/Info.plist)
.build/xcode/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast \
  --download-url-prefix "https://github.com/TigranMatik/Halo/releases/download/v$VERSION/" build/release
echo "Made Halo $VERSION in build/release"
