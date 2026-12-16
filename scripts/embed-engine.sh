#!/bin/bash
set -euo pipefail
cd "$SRCROOT"
if [[ ! -x .build/engine/MacOS/transmission-daemon || scripts/prepare-engine.sh -nt .build/engine/MacOS/transmission-daemon ]]; then
    scripts/prepare-engine.sh
fi
contents="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH"
ditto .build/engine "$contents"
resources="$contents/Resources"
ditto "$SRCROOT/WebUI" "$resources/Dashboard"
cp LICENSE "$resources/Licenses/swiftTorrent"
mkdir -p "$resources/ArrScripts"
cp scripts/*_swifttorrent_grab.sh "$resources/ArrScripts/"
chmod +x "$resources"/ArrScripts/*.sh
for binary in "$contents"/Frameworks/*.dylib "$contents/MacOS/transmission-daemon"; do
    if otool -L "$binary" | grep -E '@@HOMEBREW|/opt/homebrew|/usr/local'; then
        echo "External dependency in $binary" >&2; exit 1
    fi
    identity="${EXPANDED_CODE_SIGN_IDENTITY:--}"
    if [[ "$identity" = "-" ]]; then
        codesign --force --sign - "$binary"
    else
        codesign --force --options runtime --timestamp --sign "$identity" "$binary"
    fi
done
