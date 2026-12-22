#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
signing_identity="${CLEANUP_CODESIGN_IDENTITY:--}"
notary_profile="${CLEANUP_NOTARY_PROFILE:-}"
if [[ -n "$notary_profile" && "$signing_identity" == "-" ]]; then
    printf 'Set CLEANUP_CODESIGN_IDENTITY to a Developer ID Application identity for notarization.\n' >&2
    exit 64
fi
./Scripts/build-app.sh release universal

staging="$(mktemp -d "$PWD/build/.dmg.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
mkdir "$staging/volume"
ditto build/Cleanup.app "$staging/volume/Cleanup.app"
ln -s /Applications "$staging/volume/Applications"

hdiutil create -volname Cleanup -srcfolder "$staging/volume" -fs HFS+ -format UDZO "$staging/Cleanup.dmg"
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
