# Cleanup

A native SwiftUI app for cleaning generated folders and scheduling shell scripts on macOS 14 or later. [Visit the Cleanup website](https://owaiss0.github.io/Cleanup/).

## Install Cleanup

[Download Cleanup.dmg](https://github.com/owaiss0/Cleanup/releases/latest/download/Cleanup.dmg) for Apple silicon and Intel Macs running macOS 14 or later. Open the disk image, drag Cleanup into Applications, and open it from there.

Version 0.1.0 is ad hoc signed. If macOS blocks the first launch, follow [Apple’s guide to opening an app you trust](https://support.apple.com/en-us/102445). The [GitHub release](https://github.com/owaiss0/Cleanup/releases/latest) includes a SHA-256 checksum.

## Build from source

```sh
./Scripts/build-app.sh
open build/Cleanup.app
```

The script uses the Swift toolchain and macOS SDK and produces an ad hoc-signed local app for the current Mac. Keep the app at a stable path once you turn on schedules. If you move it, open it at the new location and save each scheduled job to update its runner path.

Run `./Scripts/build-dmg.sh` to build a universal disk image and checksum in `build/`.

## Create a job

- **Folder Cleanup** scans project folders you choose. It matches `node_modules` next to `package.json` and specific `out` folders you add. Exclude projects you want to keep and adjust the minimum age, which defaults to seven days based on the folder’s modification date. Preview the exact paths before a manual cleanup or before enabling a schedule. Cleanup skips symlinked paths and folders that contain Git-tracked files. Matching folders go to the Trash.
- **Shell Script** runs pasted or imported Bash, Zsh, or POSIX shell scripts. Importing copies the text into Cleanup. Set a working directory if the script needs one. Shell jobs run as your account with the standard macOS and Homebrew directories on `PATH`.
- **Schedule** supports daily and weekly times through per-user `launchd` jobs. New folder jobs default to **Preview only**, which records paths and estimated sizes in History. Choose **Move to Trash** to clean on a schedule. Existing enabled schedules keep their action. Schedules run while you’re logged in, including when Cleanup is closed. macOS runs a missed calendar job on wake if the Mac was asleep.
- **History** keeps the last 50 runs per job. Use **Review & Clean** to approve a scheduled preview or **Restore** to return a folder to its original location. Restore applies to folders moved by v0.2 while they’re still in Trash and skips occupied or replaced destination paths. If macOS blocks access, Cleanup asks you to select the specific folder in Trash. Jobs and history are stored in `~/Library/Application Support/Cleanup`.
- **Notifications** can be enabled per job. Once macOS grants permission, failures can notify you when Cleanup is closed. Open a notification to view the run in History.

## Run the checks

```sh
swift test
CLEANUP_TEST_RUNNER="$PWD/build/Cleanup.app/Contents/MacOS/CleanupRunner" swift test --filter launchdFiresCalendarJobAndPausesIt
```

The second check creates temporary user LaunchAgents for a script and a preview-only cleanup. It waits for both calendar runs, moves and restores a disposable folder from the saved preview, and removes the agents afterward.
