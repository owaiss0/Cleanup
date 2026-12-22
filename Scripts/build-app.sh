#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
configuration="${1:-release}"
if [[ ( "$configuration" != release && "$configuration" != debug ) || "$#" -gt 1 ]]; then
    printf 'Usage: %s [release|debug]\n' "$0" >&2
    exit 64
fi
if [[ "$(uname -m)" != arm64 ]]; then
    printf 'Build Cleanup from a native Apple silicon terminal.\n' >&2
    exit 64
fi

mkdir -p build
staging="$(mktemp -d "$PWD/build/.staging.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
app="$staging/Cleanup.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources" "$staging/Cleanup.iconset"
cp Scripts/Info.plist "$contents/Info.plist"

swift build -c "$configuration"
bin_path="$(swift build -c "$configuration" --show-bin-path)"
for executable in Cleanup CleanupRunner; do
    if [[ "$(xcrun lipo -archs "$bin_path/$executable")" != arm64 ]]; then
        printf 'Expected an arm64-only executable at %s.\n' "$bin_path/$executable" >&2
        exit 1
    fi
    install -m 755 "$bin_path/$executable" "$contents/MacOS/$executable"
done

swift Scripts/AppIcon.swift "$staging/Cleanup.iconset"
iconutil --convert icns "$staging/Cleanup.iconset" --output "$contents/Resources/Cleanup.icns"
signing_identity="${CLEANUP_CODESIGN_IDENTITY:--}"
if [[ "$signing_identity" == "-" ]]; then
    /usr/bin/codesign --force --sign - --identifier local.cleanup.runner "$contents/MacOS/CleanupRunner"
    /usr/bin/codesign --force --sign - "$app"
else
    /usr/bin/codesign --force --sign "$signing_identity" --options runtime --timestamp \
        --identifier local.cleanup.runner "$contents/MacOS/CleanupRunner"
    /usr/bin/codesign --force --sign "$signing_identity" --options runtime --timestamp "$app"
fi
/usr/bin/codesign --verify --deep --strict "$app"
if [[ -e build/Cleanup.app ]]; then
    mv build/Cleanup.app "$staging/previous.app"
fi
if ! mv "$app" build/Cleanup.app; then
    if [[ -e "$staging/previous.app" ]]; then mv "$staging/previous.app" build/Cleanup.app; fi
    exit 1
fi
printf '%s\n' "$PWD/build/Cleanup.app"
