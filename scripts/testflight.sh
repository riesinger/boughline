#!/bin/zsh
# Archives Boughline and uploads it to App Store Connect for TestFlight.
# Uses the Apple ID signed in to Xcode (Settings › Accounts) for signing and upload.
set -euo pipefail
cd "$(dirname "$0")/.."

build_dir=$(mktemp -d -t boughline-testflight)
archive="$build_dir/Boughline.xcarchive"

xcodebuild archive \
  -project Boughline.xcodeproj -scheme Boughline -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$archive" \
  -derivedDataPath "$build_dir/DerivedData" -allowProvisioningUpdates

xcodebuild -exportArchive \
  -archivePath "$archive" -exportOptionsPlist Config/ExportOptions.plist \
  -exportPath "$build_dir/Export" -allowProvisioningUpdates

echo "Uploaded. Archive: $archive"
