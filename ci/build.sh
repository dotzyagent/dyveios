#!/bin/bash
set -euo pipefail
brew list xcodegen >/dev/null 2>&1 || brew install xcodegen
xcodegen generate
xcodebuild -project DyveIOS.xcodeproj -scheme DyveIOS -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
APP=$(find build/Build/Products/Release-iphoneos -maxdepth 1 -name '*.app' | head -1)
test -n "$APP"
rm -rf Payload DyveIOS.ipa
mkdir Payload
cp -R "$APP" Payload/
zip -qry DyveIOS.ipa Payload
ls -lh DyveIOS.ipa
unzip -l DyveIOS.ipa | head -40
