# Cleanup

A native SwiftUI app for cleaning generated folders and scheduling shell scripts on macOS 14 or later. [Visit the Cleanup website](https://owaiss0.github.io/Cleanup/).

## Install Cleanup

[Download Cleanup.dmg](https://github.com/owaiss0/Cleanup/releases/latest/download/Cleanup.dmg) for Apple silicon and Intel Macs. Open the disk image, drag Cleanup into Applications, and open it from there.

The [published GitHub release](https://github.com/owaiss0/Cleanup/releases/latest) lists the download version, features, and SHA-256 checksum. This README describes the current source build. If macOS blocks an ad hoc-signed build, follow [Apple’s guide to opening an app you trust](https://support.apple.com/en-us/102445).

## Build from source

```sh
./Scripts/build-app.sh
open build/Cleanup.app
```

The script builds an ad hoc-signed app for the current Mac by default. Run `./Scripts/build-dmg.sh` to build a universal disk image with a checksum in `build/`.

Keep the app in a stable location while using schedules. After moving or upgrading it, use **Schedules → Repair All Schedules** so each agent points at the current runner.

For distribution, set `CLEANUP_CODESIGN_IDENTITY` to a Developer ID Application identity in the keychain. Set `CLEANUP_NOTARY_PROFILE` to a configured `notarytool` keychain profile when building the disk image to submit it and staple the approved ticket. This requires Xcode and an Apple developer account with signing and notarization access. [Apple’s notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution/)

## Jobs and schedules

- **Folder Cleanup** scans your project roots for `node_modules` beside `package.json`, explicitly chosen `out` folders, or enabled presets for Next.js output, JavaScript `dist`, Python bytecode, and Cargo builds. Use exclusions and minimum folder age to narrow matches. Preview paths, filter the list, sort by size, and choose which folders go to Trash. Cleanup skips symlinked paths, tracked files, and nested Git repositories. If a folder has changed since the preview, scan it again before moving it.
- **Shell Script** runs Bash, Zsh, or POSIX shell scripts as your user. Import copies script text into Cleanup. It preserves supported shebang options when the interpreter matches the selected shell. Set a working directory, per-job environment variables, and an optional timeout. Manual runs show live output and can be stopped. **Save & Run** also saves draft edits. Environment values and script text are saved as plain text and included in exports.
- **Schedule** supports daily, weekly, weekdays, and intervals from 1 to 1,440 minutes through per-user `launchd` jobs. Schedules run while logged in, including when Cleanup is closed. Set how calendar runs delivered more than five minutes late are handled. A busy scheduled attempt can wait up to a minute or be recorded as skipped. **Pause All Schedules** pauses future attempts while preserving individual settings.
- **Scheduled cleanup** defaults to **Preview only**. Review those runs from History. A new or changed automatic **Move to Trash** schedule requires a complete preview. If a scheduled Trash scan is incomplete, including when a project drive is offline, the run is skipped without moving any folders.
- **Duplicate and export** are in each job’s options menu. Import a job definition with **+ → Import Job**. Copies and imports start with schedules paused, ready for reviewing local paths and settings.

## History and Restore

**History keeps runs for the lifetime of the job.** It includes output, duration, exit status, and any skipped or interrupted outcomes. Open **Manage History** to delete a chosen number of the oldest eligible runs, or all eligible runs. Unfinished runs and entries with unresolved folders in Trash are protected.

Use the **Restore** tab to return a folder to its original location, individually or with **Restore All**. Occupied paths and replaced folders are reported per item. When access is blocked or recovery needs help locating a folder, use the individual Restore action to select the folder in Trash. If an item has already been put back or permanently removed, you can choose **Forget Restore Entry** to release its History protection. Removing a job with unresolved recovery information archives it so its History and Restore tab stay accessible.

Jobs, History, and diagnostics are stored in `~/Library/Application Support/Cleanup`. Enable **Notify me when this job fails** for job-specific macOS alerts. Click a notification to open the matching History record.

## Run the checks

```sh
swift test
./Scripts/build-app.sh
build/Cleanup.app/Contents/MacOS/CleanupRunner --notification-smoke-test
CLEANUP_TEST_RUNNER="$PWD/build/Cleanup.app/Contents/MacOS/CleanupRunner" swift test --filter launchdFiresCalendarJobAndPausesIt
```

The notification smoke check verifies that the packaged runner can read macOS notification authorization settings without requesting permission. The launchd check creates temporary user agents, waits for their scheduled runs, moves and restores a disposable folder, and removes the agents afterward. GitHub Actions tests on Intel and Apple silicon and builds the universal DMG.
