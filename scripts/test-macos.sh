#!/bin/sh
set -eu

repository_root=$(cd "$(dirname "$0")/.." && pwd)
app_root="$repository_root/apps/macos"

"$repository_root/scripts/build-macos.sh" --skip-app
xcodegen generate --quiet --spec "$app_root/project.yml" --project "$app_root"
test_log="$app_root/build/test.log"
if xcodebuild \
    -project "$app_root/Plura.xcodeproj" \
    -scheme Plura \
    -configuration Debug \
    -destination "platform=macOS" \
    -derivedDataPath "$app_root/build/DerivedData" \
    CODE_SIGN_IDENTITY=- \
    test >"$test_log" 2>&1; then
    grep -E "Test run with|\*\* TEST" "$test_log" || true
else
    grep -E "✘|error:|Expectation failed|recorded an issue|Failing tests|^	[A-Za-z]|\*\* TEST" "$test_log" | tail -n 200 || true
    exit 1
fi
