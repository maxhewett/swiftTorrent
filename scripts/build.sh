#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
if [[ ! -x .build/engine/MacOS/transmission-daemon || scripts/prepare-engine.sh -nt .build/engine/MacOS/transmission-daemon ]]; then
    scripts/prepare-engine.sh
fi
xcrun swift build -c release
products="$(xcrun swift build -c release --show-bin-path)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
app="$scratch/swiftTorrent Next.app"
contents="$app/Contents"
resources="$contents/Resources"
ditto .build/engine "$contents"
cp "$products/swiftTorrent" "$contents/MacOS/"
cp Packaging/Info.plist "$contents/"
cp LICENSE "$resources/Licenses/swiftTorrent"
mkdir -p "$resources/ArrScripts"
cp scripts/*_swifttorrent_grab.sh "$resources/ArrScripts/"
chmod +x "$resources"/ArrScripts/*.sh
mkdir "$scratch/Services.xcassets"
cp swiftTorrent/Assets.xcassets/Contents.json "$scratch/Services.xcassets/"
ditto swiftTorrent/Assets.xcassets/SonarrBadge.imageset "$scratch/Services.xcassets/SonarrBadge.imageset"
ditto swiftTorrent/Assets.xcassets/RadarrBadge.imageset "$scratch/Services.xcassets/RadarrBadge.imageset"
xcrun actool swiftTorrent/swiftTorrent.icon "$scratch/Services.xcassets" --platform macosx --minimum-deployment-target 15.0 \
    --app-icon swiftTorrent --compile "$resources" --output-partial-info-plist "$scratch/icons.plist"
/usr/libexec/PlistBuddy -c "Merge '$scratch/icons.plist'" "$contents/Info.plist"
identity="${SIGN_IDENTITY:--}"
sign() {
    if [[ "$identity" = "-" ]]; then
        codesign --force --sign - "$1"
    else
        codesign --force --options runtime --timestamp --sign "$identity" "$1"
    fi
}
for binary in "$contents"/Frameworks/*.dylib "$contents"/MacOS/*; do
    if ! otool -l "$binary" | awk '$1 == "minos" && $2 + 0 <= 15 { ok=1 } END {exit !ok}'; then
        echo "Incompatible macOS deployment target in $binary" >&2; exit 1
    fi
    if otool -L "$binary" | grep -E '@@HOMEBREW|/opt/homebrew|/usr/local'; then
        echo "External dependency in $binary" >&2; exit 1
    fi
    sign "$binary"
done
sign "$app"
codesign --verify --strict --deep "$app"
"$contents/MacOS/transmission-daemon" --version
output="${ARTIFACT_DIR:-release-artifacts}"
mkdir -p "$output"
ditto -c -k --keepParent "$app" "$output/swiftTorrent-Next.zip"
ditto "$app" "$output/swiftTorrent Next.app"
echo "Built $output/swiftTorrent Next.app"
