# Cleanup

A native SwiftUI app for cleaning generated folders and scheduling shell scripts on macOS 14 or later. [Visit the Cleanup website](https://owaiss0.github.io/Cleanup/).

## Build and open

```sh
./Scripts/build-app.sh
open build/Cleanup.app
```

The script uses the Swift toolchain and macOS SDK and produces an ad hoc-signed local app for the current Mac. Keep the app at a stable path once you turn on schedules. If you move it, open it at the new location and save each scheduled job to update its runner path.

## Create a job

- **Folder Cleanup** scans project folders you choose. It matches `node_modules` next to `package.json` and specific `out` folders you add. Exclude projects you want to keep and adjust the minimum age, which defaults to seven days based on the folder’s modification date. Preview the exact paths before a manual cleanup or before enabling a schedule. Cleanup skips symlinked paths and folders that contain Git-tracked files. Matching folders go to the Trash.
- **Shell Script** runs pasted or imported Bash, Zsh, or POSIX shell scripts. Importing copies the text into Cleanup. Set a working directory if the script needs one. Shell jobs run as your account with the standard macOS and Homebrew directories on `PATH`.
- **Schedule** supports daily and weekly times through per-user `launchd` jobs. Schedules run while you’re logged in, including when Cleanup is closed. macOS runs a missed calendar job on wake if the Mac was asleep. Use the Enabled switch to pause a job and save the change.
- **History** shows the last 50 runs for each job with their exit status and output. Jobs and history are stored in `~/Library/Application Support/Cleanup`.

## Run the checks

```sh
swift test
CLEANUP_TEST_RUNNER="$PWD/build/Cleanup.app/Contents/MacOS/CleanupRunner" swift test --filter launchdFiresCalendarJobAndPausesIt
```

The second check creates temporary user LaunchAgents for a script and a disposable cleanup fixture, waits for both calendar runs, and removes the agents afterward.
