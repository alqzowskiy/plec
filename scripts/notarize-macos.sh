#!/bin/sh
set -eu

app_path=${1:?usage: notarize-macos.sh <Plura.app>}

for required in APPLE_DEVELOPER_ID APPLE_CERTIFICATE_P12 APPLE_CERTIFICATE_PASSWORD APPLE_ID APPLE_APP_PASSWORD APPLE_TEAM_ID; do
    eval "value=\${$required:-}"
    if [ -z "$value" ]; then
        echo "missing environment variable $required" >&2
        exit 1
    fi
done

work_dir=$(mktemp -d)
keychain_path="$work_dir/signing.keychain-db"
keychain_password=$(uuidgen)
certificate_path="$work_dir/certificate.p12"
archive_path="$work_dir/Plura.zip"

remove_signing_material() {
    security delete-keychain "$keychain_path" >/dev/null 2>&1 || true
    rm -rf "$work_dir"
}
trap remove_signing_material EXIT

printf '%s' "$APPLE_CERTIFICATE_P12" | base64 --decode > "$certificate_path"
security create-keychain -p "$keychain_password" "$keychain_path"
security set-keychain-settings -lut 3600 "$keychain_path"
security unlock-keychain -p "$keychain_password" "$keychain_path"
security import "$certificate_path" -P "$APPLE_CERTIFICATE_PASSWORD" -A -t cert -f pkcs12 -k "$keychain_path"
security set-key-partition-list -S apple-tool:,apple: -k "$keychain_password" "$keychain_path" >/dev/null
security list-keychains -d user -s "$keychain_path" login.keychain-db

sign_with_hardened_runtime() {
    codesign --force --timestamp --options runtime --keychain "$keychain_path" --sign "$APPLE_DEVELOPER_ID" "$1"
}

sign_with_hardened_runtime "$app_path/Contents/Helpers/plura-mcp"
sign_with_hardened_runtime "$app_path"
codesign --verify --deep --strict "$app_path"

ditto -c -k --keepParent "$app_path" "$archive_path"
xcrun notarytool submit "$archive_path" \
    --apple-id "$APPLE_ID" \
    --password "$APPLE_APP_PASSWORD" \
    --team-id "$APPLE_TEAM_ID" \
    --wait
xcrun stapler staple "$app_path"
spctl --assess --type execute "$app_path"
