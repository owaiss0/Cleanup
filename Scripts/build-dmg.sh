#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
signing_identity="${CLEANUP_CODESIGN_IDENTITY:--}"
notary_profile="${CLEANUP_NOTARY_PROFILE:-}"
if [[ -n "$notary_profile" && "$signing_identity" == "-" ]]; then
    printf 'Set CLEANUP_CODESIGN_IDENTITY to a Developer ID Application identity for notarization.\n' >&2
    exit 64
fi
if ! command -v uv >/dev/null 2>&1; then
    printf 'Install uv before packaging Cleanup. See the build guide in README.md.\n' >&2
    exit 69
fi
./Scripts/build-app.sh release

staging="$(mktemp -d "$PWD/build/.dmg.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
swift Scripts/InstallerArtwork.swift "$staging/Installer.png"
uv tool run --from 'dmgbuild==2.0.0' dmgbuild \
    -s Scripts/dmg-layout.py \
    -D "app=$PWD/build/Cleanup.app" \
    -D "background=$staging/Installer.png" \
    Cleanup "$staging/Cleanup.dmg"
if [[ "$signing_identity" != "-" ]]; then
    /usr/bin/codesign --force --sign "$signing_identity" --identifier local.cleanup.disk-image --timestamp "$staging/Cleanup.dmg"
fi
if [[ -n "$notary_profile" ]]; then
    xcrun notarytool submit "$staging/Cleanup.dmg" --keychain-profile "$notary_profile" --wait
    xcrun stapler staple "$staging/Cleanup.dmg"
    xcrun stapler validate "$staging/Cleanup.dmg"
fi
hdiutil verify "$staging/Cleanup.dmg"
(
    cd "$staging"
    shasum -a 256 Cleanup.dmg > Cleanup.dmg.sha256
)
mv "$staging/Cleanup.dmg" "$staging/Cleanup.dmg.sha256" build/
printf '%s\n' "$PWD/build/Cleanup.dmg"
