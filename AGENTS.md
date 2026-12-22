# Working on Cleanup

- Keep changes local unless the user explicitly asks to push them to GitHub for the current task. Never infer push permission from an earlier push.
- For routine verification, run `swift build` to check for compilation errors. It may produce SwiftPM output in `.build/`.
- Create or replace a packaged app or disk image only when the user explicitly requests it. This includes running `Scripts/build-app.sh` or `Scripts/build-dmg.sh`, preparing a release build, signing or notarizing distribution artifacts, and manually triggering a remote packaging workflow.
- Publish releases only when the user explicitly requests publication.

## Supported Macs

- Support macOS 26 and macOS 27 on Apple silicon Macs with an M1 or newer chip.
- Keep the deployment target at macOS 26. Build and package for `arm64` only. Do not add Intel, Rosetta, universal binaries, or older macOS targets.
- Keep the README, website, package manifest, bundle metadata, and CI aligned with these targets.
