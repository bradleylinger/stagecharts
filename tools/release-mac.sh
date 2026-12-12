#!/bin/bash
# Builds, signs (Developer ID), notarizes and publishes a Mac release with a Sparkle update feed.
#   tools/release-mac.sh 1.0.1 "What's new in this version"
# One-time setup:
#   xcrun notarytool store-credentials electron-notarize --apple-id <you> --team-id 7XA8LJU26H
#   (Sparkle signing key lives in the login keychain, account "stagecharts")
set -euo pipefail
VERSION="${1:?usage: release-mac.sh <version> [notes]}"
NOTES="${2:-Cues $VERSION}"
cd "$(dirname "$0")/.."
# Stem splitting (mlx-swift) needs Swift 6.3, i.e. Xcode 26.6 or newer.
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode-26.6.app ]; then
  export DEVELOPER_DIR=/Applications/Xcode-26.6.app/Contents/Developer
fi
REPO=bradleylinger/stagecharts
BUILD=$(git rev-list --count HEAD)
OUT=.build/release/$VERSION
FEED=.build/release/appcast
SPARKLE=.build/xcode/SourcePackages/artifacts/sparkle/Sparkle/bin
rm -rf "$OUT"; mkdir -p "$OUT" "$FEED"

echo "▸ Archive $VERSION ($BUILD)"
xcodegen generate >/dev/null
xcodebuild archive -project StageCharts.xcodeproj -scheme StageCharts -configuration Release \
  -destination 'generic/platform=macOS' -archivePath "$OUT/StageCharts.xcarchive" \
  -derivedDataPath .build/xcode -skipPackagePluginValidation MTL_IGNORE_WARNINGS=YES \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM=7XA8LJU26H \
  ENABLE_HARDENED_RUNTIME=YES OTHER_CODE_SIGN_FLAGS=--timestamp -quiet

echo "▸ Export (Developer ID)"
xcodebuild -exportArchive -archivePath "$OUT/StageCharts.xcarchive" \
  -exportOptionsPlist tools/ExportOptions-mac.plist -exportPath "$OUT/export" -quiet
# The app's product is Cues.app (the Xcode target is still StageCharts). Sparkle updates keep whatever name an
# installed copy has, so older installs stay "StageCharts.app" in Finder but show Cues everywhere else.
APP="$OUT/export/Cues.app"

echo "▸ Notarize"
ditto -c -k --keepParent "$APP" "$OUT/notarize.zip"
xcrun notarytool submit "$OUT/notarize.zip" --keychain-profile "${NOTARY_PROFILE:-electron-notarize}" --wait
xcrun stapler staple "$APP"
spctl -a -vv "$APP"

echo "▸ Package"
ZIP="Cues-$VERSION.zip"
ditto -c -k --keepParent "$APP" "$FEED/$ZIP"
hdiutil create -volname "Cues" -srcfolder "$APP" -ov -format UDZO "$OUT/Cues-$VERSION.dmg" >/dev/null

echo "▸ Appcast"
"$SPARKLE/generate_appcast" --account stagecharts \
  --download-url-prefix "https://github.com/$REPO/releases/download/v$VERSION/" "$FEED"

echo "▸ Publish GitHub release v$VERSION"
gh release create "v$VERSION" "$FEED/$ZIP" "$OUT/Cues-$VERSION.dmg" "$FEED/appcast.xml" \
  --repo "$REPO" --title "Cues $VERSION" --notes "$NOTES"
echo "✓ Released https://github.com/$REPO/releases/tag/v$VERSION"
