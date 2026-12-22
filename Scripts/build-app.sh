#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
configuration="${1:-release}"
architecture="${2:-native}"
if [[ ( "$configuration" != release && "$configuration" != debug ) ||
      ( "$architecture" != native && "$architecture" != universal ) || "$#" -gt 2 ]]; then
    printf 'Usage: %s [release|debug] [native|universal]\n' "$0" >&2
    exit 64
fi

mkdir -p build
staging="$(mktemp -d "$PWD/build/.staging.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
app="$staging/Cleanup.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources" "$staging/Cleanup.iconset"
cp Scripts/Info.plist "$contents/Info.plist"

build_executables() {
    local destination="$1"
    shift
    local bin_path
    swift build -c "$configuration" "$@"
    bin_path="$(swift build -c "$configuration" "$@" --show-bin-path)"
    install -m 755 "$bin_path/Cleanup" "$bin_path/CleanupRunner" "$destination"
}

if [[ "$architecture" == universal ]]; then
    native_arch="$(uname -m)"
    minimum_os="$(plutil -extract LSMinimumSystemVersion raw Scripts/Info.plist)"
    for arch in arm64 x86_64; do
        mkdir -p "$staging/$arch"
        if [[ "$arch" == "$native_arch" ]]; then
            build_executables "$staging/$arch"
        else
            build_executables "$staging/$arch" --scratch-path ".build/distribution-$arch" \
                --triple "$arch-apple-macosx$minimum_os"
        fi
    done
    for executable in Cleanup CleanupRunner; do
        xcrun lipo -create "$staging/arm64/$executable" "$staging/x86_64/$executable" \
            -output "$contents/MacOS/$executable"
        xcrun lipo "$contents/MacOS/$executable" -verify_arch arm64
        xcrun lipo "$contents/MacOS/$executable" -verify_arch x86_64
    done
else
    build_executables "$contents/MacOS"
fi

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
