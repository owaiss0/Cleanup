# Cleanup

A native SwiftUI app for cleaning generated folders and scheduling shell scripts. The current source supports macOS 26 and 27 on Apple silicon Macs with an M1 or newer chip. [Visit the Cleanup website](https://owaiss0.github.io/Cleanup/).

## Install Cleanup

[Download Cleanup.dmg](https://github.com/owaiss0/Cleanup/releases/latest/download/Cleanup.dmg) and check the published release notes for its system requirements. Open the disk image, drag Cleanup into Applications, and open it from there.

The [published GitHub release](https://github.com/owaiss0/Cleanup/releases/latest) lists the download version and features. Save the disk image and its [SHA-256 file](https://github.com/owaiss0/Cleanup/releases/latest/download/Cleanup.dmg.sha256) in Downloads, then check the download before opening it.

```sh
cd ~/Downloads && shasum -a 256 -c Cleanup.dmg.sha256
```

If macOS shows **“Cleanup.app” Not Opened** for an ad hoc-signed release you trust, click **Done**. Make sure Cleanup is in **Applications** and try opening that copy. Then open **System Settings → Privacy & Security**, choose **Open Anyway** for Cleanup, and confirm. [Apple’s guide to opening an app you trust](https://support.apple.com/en-us/102445)

The rest of this README describes the current source build.

## Build from source

```sh
./Scripts/build-app.sh
open build/Cleanup.app
```

Use a native Apple silicon terminal with Xcode 26 or later, or the matching Command Line Tools. The script builds an ad hoc-signed arm64 app by default. Install [uv](https://docs.astral.sh/uv/getting-started/installation/) to package it, then run `./Scripts/build-dmg.sh`. The script writes the drag-to-Applications disk image and its checksum in `build/`.

Keep the app in a stable location while using schedules. After moving or upgrading it, use **Schedules → Repair All Schedules** so each agent points at the current runner.

### Sign and notarize a release

Install your **Developer ID Application** certificate and private key in Keychain. Set up a `notarytool` keychain profile called `cleanup-notary`. Replace the example signing identity with the exact name from your keychain. [Apple’s notarization setup guide](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)

```sh
CLEANUP_CODESIGN_IDENTITY="Developer ID Application: YOUR NAME (TEAM ID)" \
CLEANUP_NOTARY_PROFILE="cleanup-notary" \
./Scripts/build-dmg.sh
```

This signs the app and disk image, submits the disk image to Apple, and staples the approved ticket before generating the checksum. Distribute the new DMG and checksum together. [Apple’s distribution guide](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)

## Jobs and schedules

- **Quick Scan** is a one-off cleanup with its own History and Restore. Choose folders, including folders on an external drive, or search your home folder, Shared, and accessible project locations on the startup disk with **This Mac**. Pick tool presets or include an exact custom folder name. Review the results and select folders before moving them to Trash. Cancel a scan at any time, or stop an active cleanup between folder moves.
- **Tool Caches** in Quick Scan searches the default cache paths in your user account. Choose individual tools for a cache-only preview, or include them in **This Mac**. The age dropdown offers common day counts and a custom value. A tool cache qualifies only when its folder and contents are old enough.
- **Folder Cleanup** saves roots, exclusions, minimum age, and generated folder rules so you can run them again or put them on a schedule. Match `node_modules` beside `package.json`, explicitly chosen `out` folders, or a supported preset. Cleanup skips symlinked paths, tracked files, and nested Git repositories. If a folder has changed since the preview, scan it again before moving it.
- **Shell Script** runs Bash, Zsh, or POSIX shell scripts as your user. Import copies script text into Cleanup. It preserves supported shebang options when the interpreter matches the selected shell. Set a working directory, per-job environment variables, and an optional timeout. Manual runs show live output and can be stopped. **Save & Run** also saves draft edits. Environment values and script text are saved as plain text and included in exports.
- **Schedule** supports daily, weekly, weekdays, and intervals from 1 to 1,440 minutes through per-user `launchd` jobs. Schedules run while logged in, including when Cleanup is closed. Set how calendar runs delivered more than five minutes late are handled. A busy scheduled attempt can wait up to a minute or be recorded as skipped. **Pause All Schedules** pauses future attempts while preserving individual settings.
- **Scheduled cleanup** defaults to **Preview only**. Review those runs from History. A new or changed automatic **Move to Trash** schedule requires a complete preview. If a scheduled Trash scan is incomplete, including when a project drive is offline, the run is skipped without moving any folders.
- **Duplicate and export** are in each job’s options menu. Use **Import Job** next to the Jobs heading to import a job definition. Copies and imports start with schedules paused, ready for reviewing local paths and settings.

Search the preset list in Quick Scan or Folder Cleanup settings. It includes SwiftPM `.build`, SvelteKit `.svelte-kit`, Nuxt `.nuxt` and `.output`, Gradle project caches and build output, plus pytest, Ruff, and mypy caches. Production output and broad build names are opt-in. [SwiftPM](https://docs.swift.org/latest/documentation/packagemanagerdocs/packageclean/) · [SvelteKit](https://svelte.dev/docs/kit/project-structure) · [Nuxt generated files](https://nuxt.com/docs/4.x/directory-structure/nuxt) · [Nuxt production output](https://nuxt.com/docs/4.x/directory-structure/output) · [Gradle](https://docs.gradle.org/current/userguide/gradle_directories.html) · [pytest](https://docs.pytest.org/en/stable/how-to/cache.html) · [Ruff](https://docs.astral.sh/ruff/settings/#cache-dir) · [mypy](https://mypy.readthedocs.io/en/stable/command_line.html#cmdoption-mypy-cache-dir)

The tool-cache list covers Bun, npm, Yarn Classic, Yarn global archives, pnpm registry metadata, Homebrew downloads, pip wheels and HTTP responses, Gradle dependency downloads, Composer archives, and Go build output. Cleanup skips a Bun cache that contains its shared package store. Yarn Plug’n’Play projects can require `yarn install` after their global archives are moved. Use `pnpm store prune` for unused packages in the pnpm store, and `uv cache clean` for the uv cache. [Bun](https://bun.sh/docs/pm/cli/pm#cache) · [npm](https://docs.npmjs.com/cli-commands/cache.html/) · [Yarn Classic](https://classic.yarnpkg.com/en/docs/cli/cache/) · [Yarn Plug’n’Play](https://yarnpkg.com/concepts/hardlinks) · [pnpm](https://pnpm.io/13.x/cli/store) · [Homebrew](https://docs.brew.sh/Tips-N%27-Tricks#pre-download-a-file-for-a-formula) · [pip](https://pip.pypa.io/en/stable/topics/caching/) · [Gradle](https://docs.gradle.org/current/userguide/dependency_caching.html) · [Composer](https://getcomposer.org/doc/06-config.md#cache-files-dir) · [Go](https://go.dev/doc/manage-install) · [uv](https://docs.astral.sh/uv/concepts/cache/)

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

The notification smoke check verifies that the packaged runner can read macOS notification authorization settings without requesting permission. The launchd check creates temporary user agents, waits for their scheduled runs, moves and restores a disposable folder, and removes the agents afterward. GitHub Actions compiles on macOS 26 and 27. Unit tests and Apple silicon packaging are available through a manually dispatched workflow.
