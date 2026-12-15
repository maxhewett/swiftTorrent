#!/bin/bash
# Pin Homebrew's arm64_sequoia bottles so building on a newer OS cannot
# silently raise the app's deployment target. No Homebrew installation needed.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
stage="$scratch/engine"
mkdir -p "$stage"/{MacOS,Frameworks,Resources/Licenses} .build/bottles
fetch() {
    local name="$1" digest="$2" token
    local archive=".build/bottles/$digest.tar.gz"
    if [[ ! -f "$archive" ]]; then
        token="$(curl -fsSL --retry 2 "https://ghcr.io/token?service=ghcr.io&scope=repository:homebrew/core/$name:pull" | plutil -extract token raw -o - -)"
        curl -fsSL --retry 2 -H "Authorization: Bearer $token" \
            "https://ghcr.io/v2/homebrew/core/$name/blobs/sha256:$digest" -o "$scratch/bottle"
        mv "$scratch/bottle" "$archive"
    fi
    echo "$digest  $archive" | shasum -a 256 -c -
    tar -xzf "$archive" -C "$scratch"
}
fetch transmission-cli 997bb2a09ba63d543124bf0f7b8bafac98bc93960e3d3d1f588679491b03af33
fetch libevent 55344e687f9be992ae9dca23aad5bf6f3bbaa9e63031915cd2738da11787500b
fetch miniupnpc 0d558e5433fcfdd53179c65082a62ba42abaa55b6589f76bb553e3927e6fba42
fetch libpsl 392f0aceca4e4febcb583688fa4bb701853e4a41a3d11446b0deac5231c32a53
bin="$stage/MacOS/transmission-daemon"
cp "$scratch"/transmission-cli/*/bin/transmission-daemon "$bin"
cp "$scratch"/transmission-cli/*/COPYING "$stage/Resources/Licenses/Transmission"
ditto "$scratch"/transmission-cli/*/share/transmission/public_html "$stage/Resources/Web"
chmod u+w "$bin"
for formula in libevent miniupnpc libpsl; do
    original="$(otool -L "$bin" | awk -v f="/opt/$formula/lib/" 'index($1,f) {print $1}')"
    [[ -n "$original" ]] || { echo "Unrecognized linkage for $formula" >&2; exit 1; }
    name="$(basename "$original")"
    lib="$stage/Frameworks/$name"
    cp "$scratch"/"$formula"/*/LICENSE "$stage/Resources/Licenses/$formula"
    cp "$scratch"/"$formula"/*/lib/"$name" "$lib"
    chmod u+w "$lib"
    install_name_tool -id "@rpath/$name" "$lib"
    install_name_tool -change "$original" "@executable_path/../Frameworks/$name" "$bin"
    codesign --force --sign - "$lib"
done
codesign --force --sign - "$bin"
"$bin" --version
if [[ -d .build/engine ]]; then mv .build/engine "$scratch/previous"; fi
mv "$stage" .build/engine
