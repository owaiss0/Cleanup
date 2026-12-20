#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
configuration="${1:-release}"
if [[ "$configuration" != release && "$configuration" != debug ]]; then
    printf 'Usage: %s [release|debug]\n' "$0" >&2
    exit 64
fi

swift build -c "$configuration"
bin_path="$(swift build -c "$configuration" --show-bin-path)"
mkdir -p build
staging="$(mktemp -d "$PWD/build/.staging.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
app="$staging/Cleanup.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources" "$staging/Cleanup.iconset"
cp Scripts/Info.plist "$contents/Info.plist"
install -m 755 "$bin_path/Cleanup" "$bin_path/CleanupRunner" "$contents/MacOS"
swift Scripts/AppIcon.swift "$staging/Cleanup.iconset"
iconutil --convert icns "$staging/Cleanup.iconset" --output "$contents/Resources/Cleanup.icns"
/usr/bin/codesign --force --sign - "$contents/MacOS/CleanupRunner"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --deep --strict "$app"
if [[ -e build/Cleanup.app ]]; then
    mv build/Cleanup.app "$staging/previous.app"
fi
if ! mv "$app" build/Cleanup.app; then
    if [[ -e "$staging/previous.app" ]]; then mv "$staging/previous.app" build/Cleanup.app; fi
    exit 1
fi
printf '%s\n' "$PWD/build/Cleanup.app"
