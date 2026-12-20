#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
./Scripts/build-app.sh release universal

staging="$(mktemp -d "$PWD/build/.dmg.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
mkdir "$staging/volume"
ditto build/Cleanup.app "$staging/volume/Cleanup.app"
ln -s /Applications "$staging/volume/Applications"

hdiutil create -volname Cleanup -srcfolder "$staging/volume" -fs HFS+ -format UDZO "$staging/Cleanup.dmg"
hdiutil verify "$staging/Cleanup.dmg"
(
    cd "$staging"
    shasum -a 256 Cleanup.dmg > Cleanup.dmg.sha256
)
mv "$staging/Cleanup.dmg" "$staging/Cleanup.dmg.sha256" build/
printf '%s\n' "$PWD/build/Cleanup.dmg"
