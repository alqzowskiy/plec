#!/bin/sh
set -eu

repository_root=$(cd "$(dirname "$0")/.." && pwd)
app_root="$repository_root/apps/macos"

"$repository_root/scripts/build-macos.sh" --skip-app
xcodegen generate --quiet --spec "$app_root/project.yml" --project "$app_root"
xcodebuild \
    -project "$app_root/Plura.xcodeproj" \
    -scheme Plura \
    -configuration Debug \
    -destination "platform=macOS" \
    -derivedDataPath "$app_root/build/DerivedData" \
    -quiet \
    CODE_SIGN_IDENTITY=- \
    test
