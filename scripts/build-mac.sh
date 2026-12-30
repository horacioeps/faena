#!/bin/bash
# Builds the Mac app into build/. --install copies it to /Applications; --zip makes the file for a GitHub release,
# signed with your Developer ID and, with an App Store Connect key in the environment, notarized by Apple.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
command -v xcodegen >/dev/null || { echo "Install XcodeGen first: brew install xcodegen"; exit 1; }
xcodegen generate -q
xcodebuild -quiet -project Faena.xcodeproj -scheme Faena -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath build CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= build
APP=build/Build/Products/Release/Faena.app
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
echo "Built $APP $VERSION"
if [[ " $* " == *" --zip "* ]]; then
  SIGN=$(security find-identity -v -p codesigning | awk '/"Developer ID Application:/ {print $2; exit}')
  [[ -n "$SIGN" ]] || { echo "No Developer ID certificate in the keychain"; exit 1; }
  codesign --force --options runtime --timestamp --entitlements scripts/mac.entitlements --sign "$SIGN" "$APP"
  Z="build/Faena-$VERSION-mac.zip"; rm -f "$Z"
  ditto -c -k --keepParent "$APP" "$Z"
  if [[ -n "${ASC_KEY_ID:-}" ]]; then
    xcrun notarytool submit "$Z" --key "${ASC_KEY_PATH/#\~/$HOME}" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID" --wait --timeout 9m
    xcrun stapler staple "$APP"
    rm -f "$Z"; ditto -c -k --keepParent "$APP" "$Z"
  fi
  shasum -a 256 "$Z"
fi
if [[ " $* " == *" --install "* ]]; then
  # Swapped in one go: a running Faena notices it and offers to restart.
  rm -rf /Applications/.Faena-new.app; ditto "$APP" /Applications/.Faena-new.app
  rm -rf /Applications/Faena.app; mv /Applications/.Faena-new.app /Applications/Faena.app; echo "Installed in /Applications"
fi
