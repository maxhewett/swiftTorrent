#!/bin/bash
# Build the same app target and nested executables ShipHook archives.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
archive="$scratch/swiftTorrent.xcarchive"
signing=(CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=${SIGN_IDENTITY:--}")
# Local ad hoc signatures have no Team ID for validating Sparkle at launch.
# ShipHook and Developer ID archives retain the target's hardened runtime.
if [[ "${SIGN_IDENTITY:--}" == "-" ]]; then
    signing+=(DEVELOPMENT_TEAM= ENABLE_HARDENED_RUNTIME=NO)
fi
xcodebuild -project swiftTorrent.xcodeproj -scheme swiftTorrent -configuration Release \
    -destination 'generic/platform=macOS' -disableAutomaticPackageResolution \
    "${signing[@]}" archive -archivePath "$archive"
app="$archive/Products/Applications/swiftTorrent.app"
contents="$app/Contents"
codesign --verify --strict --deep "$app"
"$contents/MacOS/transmission-daemon" --version
test -x "$contents/Frameworks/Sparkle.framework/Sparkle"
test "$(plutil -extract CFBundleIdentifier raw "$contents/Info.plist")" = com.maxhewett.swiftTorrent
test "$(plutil -extract SUPublicEDKey raw "$contents/Info.plist")" = "rxaJsfCpTKtpqRubSfkJwKnztT5S8RHsdAueuT+jKck="
output="${ARTIFACT_DIR:-release-artifacts}"
mkdir -p "$output"
ditto -c -k --keepParent "$app" "$output/swiftTorrent.zip"
ditto "$app" "$output/swiftTorrent.app"
codesign --verify --strict --deep "$output/swiftTorrent.app"
echo "Built $output/swiftTorrent.app"
