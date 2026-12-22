@testable import CleanupCore
import Darwin
import Foundation
import Testing

private struct Fixtures {
    let folder: URL
    let store: JobStore

    init() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "CleanupTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        folder = URL(fileURLWithPath: canonicalPath(base.path), isDirectory: true)
        store = JobStore(directory: folder.appending(path: "Data"), agentsDirectory: folder.appending(path: "Agents"),
                         labelPrefix: "local.cleanup.test")
    }

    func makeFolder(_ path: String) throws -> URL {
        let result = folder.appending(path: path)
        try FileManager.default.createDirectory(at: result, withIntermediateDirectories: true)
        return result
    }

    func project(_ name: String) throws -> URL {
        let modules = try makeFolder("\(name)/node_modules")
        try Data("{}".utf8).write(to: modules.deletingLastPathComponent().appending(path: "package.json"))
        return modules
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

@Test func scansOnlyConfiguredTargetsAndSkipsLinks() throws {
    let fixtures = try Fixtures()
    defer { fixtures.remove() }
    let wanted = try fixtures.project("workspace/wanted")
    _ = try fixtures.project("workspace/excluded")
    _ = try fixtures.makeFolder("workspace/unrelated/node_modules")
    _ = try fixtures.makeFolder("workspace/unrelated/out")
    let explicitOut = try fixtures.makeFolder("workspace/wanted/out")
    let external = try fixtures.project("outside")
    try FileManager.default.createSymbolicLink(at: fixtures.folder.appending(path: "workspace/link"),
                                              withDestinationURL: external.deletingLastPathComponent())
    var options = CleanupOptions()
    options.roots = [fixtures.folder.appending(path: "workspace").path]
    options.exclusions = [fixtures.folder.appending(path: "workspace/excluded").path]
    options.outFolders = [explicitOut.path]
    options.minimumAgeDays = 0

    let result = try Scanner().scan(options)
    #expect(Set(result.candidates.map(\.path)) == [wanted.path, explicitOut.path])
    #expect(result.notes.isEmpty)
}

@Test func skipsTrackedFilesAndKeepsReplacedFolders() throws {
    let fixtures = try Fixtures()
    defer { fixtures.remove() }
    let modules = try fixtures.project("repo")
    let project = modules.deletingLastPathComponent()
    let trackedOut = try fixtures.makeFolder("repo/out")
    try Data("keep this".utf8).write(to: trackedOut.appending(path: "source.txt"))
    let git = "/usr/bin/git"
    #expect(try Command.run(git, ["init", "--quiet"], directory: project).status == 0)
    #expect(try Command.run(git, ["add", "out/source.txt"], directory: project).status == 0)

    var options = CleanupOptions()
    options.roots = [project.path]
    options.outFolders = [trackedOut.path]
    options.minimumAgeDays = 7
    #expect(try Scanner().scan(options).candidates.isEmpty)
    options.minimumAgeDays = 0
    let result = try Scanner().scan(options)
    #expect(result.notes.contains { $0.contains("tracked by Git") })
    let candidate = try #require(result.candidates.first)
    #expect(candidate.path == modules.path)
    try FileManager.default.moveItem(at: modules, to: project.appending(path: "original-modules"))
    _ = try fixtures.makeFolder("repo/node_modules")
    #expect(throws: CleanupError.self) { try Scanner().moveToTrash(candidate, options: options) }
    #expect(FileManager.default.fileExists(atPath: modules.path))
}

@Test func runsScriptsAndPersistsOutputAndFailure() throws {
    let fixtures = try Fixtures()
    defer { fixtures.remove() }
    var job = Job(kind: .script)
    job.script.workingDirectory = fixtures.folder.path
    job.script.source = "printf 'stdout:%s\\n' \"$PWD\"\nprintf 'stderr\\n' >&2\nexit 7"
    let runner = fixtures.folder.appending(path: "UnusedRunner")
    try fixtures.store.save(job, runner: runner)
    #expect(try fixtures.store.jobs() == [job])
    let result = try JobRunner(store: fixtures.store).run(job.id, trigger: .manual)
    let record = try #require(result)
    #expect(record.exitCode == 7)
    #expect(record.output.contains("stdout:\(fixtures.folder.path)"))
    #expect(record.output.contains("stderr"))
    #expect(try fixtures.store.history(job.id).first?.id == record.id)
    #expect(try JobRunner(store: fixtures.store).run(job.id, trigger: .scheduled) == nil)
    #expect(throws: CleanupError.self) {
        try fixtures.store.withJobLock(job.id) {
            try JobRunner(store: fixtures.store).run(job.id, trigger: .manual)
        }
    }
    try fixtures.store.delete(job.id)
    #expect(try fixtures.store.jobs().isEmpty)
}

@Test func weeklyScheduleMatchesLaunchdCalendar() throws {
    var schedule = Schedule()
    schedule.frequency = .weekly
    schedule.enabled = true
    schedule.weekday = 1
    schedule.hour = 21
    schedule.minute = 10
    #expect(schedule.launchCalendar == ["Weekday": 0, "Hour": 21, "Minute": 10])
    let now = try #require(ISO8601DateFormatter().date(from: "2026-12-19T23:00:00Z"))
    let expected = try #require(ISO8601DateFormatter().date(from: "2026-12-20T21:10:00Z"))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
    #expect(schedule.nextDate(after: now, calendar: calendar) == expected)
}

@Test func legacyJobsAndHistoryPreserveTheirBehavior() throws {
    var job = Job(kind: .cleanup)
    job.schedule.frequency = .weekly
    job.schedule.enabled = true
    job.scheduledCleanupMode = .moveToTrash
    let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(job))
    var payload = try #require(object as? [String: Any])
    payload.removeValue(forKey: "scheduledCleanupMode")
    payload.removeValue(forKey: "notifyOnFailures")
    let data = try JSONSerialization.data(withJSONObject: payload)
    let decoded = try JSONDecoder().decode(Job.self, from: data)
    #expect(decoded.scheduledCleanupMode == .moveToTrash)
    #expect(!decoded.notifyOnFailures)
    #expect(Job(kind: .cleanup).scheduledCleanupMode == .preview)

    let legacyRun = """
    {"id":"\(UUID())","started":0,"finished":1,"trigger":"manual","exitCode":0,"summary":"Moved 1 to Trash","output":"Moved to Trash"}
    """
    let record = try JSONDecoder().decode(RunRecord.self, from: Data(legacyRun.utf8))
    #expect(record.preview == nil)
    #expect(record.trashedFolders == nil)
}

@Test func previewSchedulesReadAsDisabledToLegacyRunners() throws {
    struct LegacySettings: Decodable { let schedule: Schedule }
    var job = Job(kind: .cleanup)
    job.schedule.frequency = .daily
    job.schedule.enabled = true
    let data = try JSONEncoder().encode(job)
    #expect(try JSONDecoder().decode(Job.self, from: data) == job)
    #expect(try !JSONDecoder().decode(LegacySettings.self, from: data).schedule.enabled)
}

@Test func failureNotificationsRequireOptInAndKeepOutputPrivate() throws {
    var job = Job(kind: .script)
    var record = RunRecord(trigger: .scheduled)
    record.summary = "Script exited with code 7"
    record.output = "private script output"
    record.exitCode = 7
    #expect(FailureNotification(job: job, run: record) == nil)
    job.notifyOnFailures = true
    let notification = try #require(FailureNotification(job: job, run: record))
    #expect(notification.body == record.summary)
    let location = RunLocation(notificationInfo: ["jobID": notification.jobID.uuidString, "runID": notification.runID.uuidString])
    #expect(location?.jobID == job.id)
    #expect(location?.runID == record.id)
    record.exitCode = 0
    #expect(FailureNotification(job: job, run: record) == nil)
}

@Test func restoreRefusesReplacedFoldersAndDoesNotOverwrite() throws {
    let fixtures = try Fixtures()
    defer { fixtures.remove() }
    let original = try fixtures.project("repo")
    let parent = original.deletingLastPathComponent()
    let trash = try fixtures.makeFolder("Trash").appending(path: "node_modules")
    let displaced = trash.deletingLastPathComponent().appending(path: "displaced")
    var fileInfo = stat()
    var parentInfo = stat()
    try #require(lstat(original.path, &fileInfo) == 0)
    try #require(lstat(parent.path, &parentInfo) == 0)
    let entry = TrashedFolder(originalPath: original.path, trashPath: trash.path, identity: FolderIdentity(fileInfo),
                              originalParent: FolderIdentity(parentInfo))

    let files = FileManager.default
    try files.moveItem(at: original, to: trash)
    _ = try fixtures.makeFolder("repo/node_modules")
    #expect(throws: CleanupError.self) { try TrashRestore.restore(entry) }
    #expect(files.fileExists(atPath: trash.path))
    try files.removeItem(at: original)
    try files.moveItem(at: trash, to: displaced)
    _ = try fixtures.makeFolder("Trash/node_modules")
    #expect(throws: CleanupError.self) { try TrashRestore.restore(entry) }
    #expect(!files.fileExists(atPath: original.path))
    try files.removeItem(at: trash)
    try files.moveItem(at: displaced, to: trash)
    try TrashRestore.restore(entry)
    try TrashRestore.restore(entry)
    #expect(files.fileExists(atPath: original.path))
    #expect(!files.fileExists(atPath: trash.path))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CLEANUP_TEST_RUNNER"] != nil))
func launchdFiresCalendarJobAndPausesIt() async throws {
    let fixtures = try Fixtures()
    defer { fixtures.remove() }
    let runnerPath = try #require(ProcessInfo.processInfo.environment["CLEANUP_TEST_RUNNER"])
    let runner = URL(fileURLWithPath: runnerPath)
    let calendar = Calendar.current
    let target = Date.now.addingTimeInterval(75)
    var job = Job(kind: .script)
    job.script.source = "printf 'calendar fired\\n'"
    job.schedule.frequency = .daily
    job.schedule.enabled = true
    job.schedule.hour = calendar.component(.hour, from: target)
    job.schedule.minute = calendar.component(.minute, from: target)

    try fixtures.store.save(job, runner: runner)
    defer { try? fixtures.store.delete(job.id) }
    #expect(fixtures.store.scheduleIsRegistered(job.id))

    let previewModules = try fixtures.project("calendar-preview")
    let marker = UUID().uuidString
    try Data(repeating: 1, count: 4096).write(to: previewModules.appending(path: marker))
    var previewJob = Job(kind: .cleanup)
    previewJob.cleanup.roots = [previewModules.deletingLastPathComponent().path]
    previewJob.cleanup.minimumAgeDays = 0
    previewJob.schedule = job.schedule
    try fixtures.store.save(previewJob, runner: runner)
    defer { try? fixtures.store.delete(previewJob.id) }

    let ids = [job.id, previewJob.id]
    while try ids.contains(where: { try fixtures.store.history($0).first?.finished == nil }),
          Date.now < target.addingTimeInterval(10) {
        try await Task.sleep(for: .seconds(1))
    }
    let history = try fixtures.store.history(job.id)
    let record = try #require(history.first)
    #expect(record.trigger == .scheduled)
    #expect(record.exitCode == 0)
    #expect(record.output == "calendar fired\n")
    let previews = try fixtures.store.history(previewJob.id)
    let previewRun = try #require(previews.first)
    #expect(previewRun.exitCode == 0)
    #expect(previewRun.preview?.result.candidates.map(\.path) == [previewModules.path])
    #expect((previewRun.preview?.result.estimatedBytes ?? 0) > 0)
    #expect(FileManager.default.fileExists(atPath: previewModules.appending(path: marker).path))
    let preview = try #require(previewRun.preview)
    #expect(preview.options == previewJob.cleanup)
    let approved = try JobRunner(store: fixtures.store).run(previewJob.id, trigger: .manual, preview: preview.result)
    let approvedRun = try #require(approved)
    let approvedFolder = try #require(approvedRun.trashedFolders?.first, Comment(rawValue: approvedRun.output))
    defer {
        let trashFolder = URL(fileURLWithPath: approvedFolder.trashPath)
        if FileManager.default.fileExists(atPath: trashFolder.appending(path: marker).path) {
            try? FileManager.default.removeItem(at: trashFolder)
        }
    }
    #expect(!FileManager.default.fileExists(atPath: previewModules.path))
    let restored = try JobRunner(store: fixtures.store).restore(jobID: previewJob.id, runID: approvedRun.id,
                                                                  folderID: approvedFolder.id)
    #expect(restored.trashedFolders?.first?.restoredAt != nil)
    #expect(try fixtures.store.loadRun(approvedRun.id, jobID: previewJob.id).trashedFolders?.first?.restoredAt != nil)
    #expect(FileManager.default.fileExists(atPath: previewModules.appending(path: marker).path))
    job.schedule.enabled = false
    try fixtures.store.save(job, runner: runner)
    #expect(!fixtures.store.scheduleIsRegistered(job.id))
}

@Test func refusesNestedRepositoriesAndEditedPreviewContents() throws {
    let fixtures = try Fixtures()
    defer { fixtures.remove() }
    let out = try fixtures.makeFolder("work/out")
    let nested = try fixtures.makeFolder("work/out/nested")
    let file = nested.appending(path: "file.txt")
    try Data("old".utf8).write(to: file)
    var options = CleanupOptions()
    options.roots = [out.deletingLastPathComponent().path]
    options.outFolders = [out.path]
    options.minimumAgeDays = 0

    let candidate = try #require(Scanner().scan(options).candidates.first)
    try Data("changed in place".utf8).write(to: file)
    #expect(throws: CleanupError.self) { try Scanner().moveToTrash(candidate, options: options) }
    #expect(FileManager.default.fileExists(atPath: file.path))

    let git = "/usr/bin/git"
    #expect(try Command.run(git, ["init", "-q"], directory: nested).status == 0)
    #expect(try Command.run(git, ["add", "file.txt"], directory: nested).status == 0)
    let scan = try Scanner().scan(options)
    #expect(scan.candidates.isEmpty)
    #expect(scan.notes.contains { $0.contains("nested Git repository") })
}

@Test func presetsAreOptInAndCheckProjectMarkers() throws {
    let fixtures = try Fixtures()
    defer { fixtures.remove() }
    let modules = try fixtures.project("projects/javascript")
    let next = try fixtures.makeFolder("projects/javascript/.next")
    let dist = try fixtures.makeFolder("projects/javascript/dist")
    let unrelated = try fixtures.makeFolder("projects/unrelated/dist")
    let cargo = try fixtures.makeFolder("projects/rust/target")
    try Data("[package]".utf8).write(to: cargo.deletingLastPathComponent().appending(path: "Cargo.toml"))
    let python = try fixtures.makeFolder("projects/python/__pycache__")
    try Data([0]).write(to: python.appending(path: "sample.pyc"))

    var options = CleanupOptions()
    options.roots = [modules.deletingLastPathComponent().deletingLastPathComponent().path]
    options.minimumAgeDays = 0
    #expect(try Scanner().scan(options).candidates.map(\.path) == [modules.path])
    options.includeNodeModules = false
    options.presets = [.next, .dist, .rust, .python]
    let result = try Scanner().scan(options)
    #expect(Set(result.candidates.map(\.path)) == [next.path, dist.path, cargo.path, python.path])
    #expect(!result.candidates.contains { $0.path == unrelated.path })
}

@Test func lifetimeHistoryKeepsOldRunsAndDeletesOnlyRequestedIDs() throws {
    let fixtures = try Fixtures()
    defer { fixtures.remove() }
    let modules = try fixtures.project("project")
    var job = Job(kind: .cleanup)
    job.cleanup.roots = [modules.deletingLastPathComponent().path]
    job.schedule.frequency = .daily
    job.schedule.enabled = true
    try fixtures.writeJob(job)
    let runner = JobRunner(store: fixtures.store)
    for _ in 0..<61 {
        _ = try runner.run(job.id, trigger: .scheduled)
    }
    let history = try fixtures.store.history(job.id)
    #expect(history.count == 61)
    let toDelete = history.suffix(12).map(\.id)
    try fixtures.store.deleteRuns(toDelete, jobID: job.id)
    #expect(try fixtures.store.history(job.id).map(\.id) == history.prefix(49).map(\.id))
}

@Test func catalogAndHistoryKeepReadableEntries() throws {
    let fixtures = try Fixtures()
    defer { fixtures.remove() }
    var script = Job(kind: .script)
    script.script.source = "exit 0"
    try fixtures.writeJob(script)
    let damaged = try fixtures.makeFolder("Data/Jobs/\(UUID())")
    try Data("{".utf8).write(to: damaged.appending(path: "job.json"))
    let catalog = try fixtures.store.catalog()
    #expect(catalog.jobs == [script])
    #expect(catalog.issues.count == 1)

    let result = try JobRunner(store: fixtures.store).run(script.id, trigger: .manual)
    let run = try #require(result)
    let invalid = try fixtures.makeFolder("Data/Jobs/\(script.id)/Runs")
    try Data("{".utf8).write(to: invalid.appending(path: "\(UUID()).json"))
    let history = try fixtures.store.historyDetails(script.id)
    #expect(history.runs.map(\.id) == [run.id])
    #expect(history.issues.count == 1)
}

@Test func busyAndPausedSchedulesHaveDistinctOutcomes() throws {
    let fixtures = try Fixtures()
    defer { fixtures.remove() }
    var job = Job(kind: .script)
    job.script.source = "exit 0"
    job.schedule.frequency = .daily
    job.schedule.enabled = true
    try fixtures.writeJob(job)
    let runner = JobRunner(store: fixtures.store)
    let skipped = try fixtures.store.withJobLock(job.id) {
        try runner.run(job.id, trigger: .scheduled)
    }
    #expect(skipped?.disposition == .skipped)
    #expect(try fixtures.store.history(job.id).first?.id == skipped?.id)

    try fixtures.store.setSchedulesPaused(true)
    #expect(try runner.run(job.id, trigger: .scheduled) == nil)
    #expect(try fixtures.store.history(job.id).count == 1)
    try fixtures.store.setSchedulesPaused(false)
    #expect(try runner.run(job.id, trigger: .scheduled)?.exitCode == 0)
}

@Test func incompleteAutomaticCleanupLeavesHealthyRootsUntouched() throws {
    let fixtures = try Fixtures()
    defer { fixtures.remove() }
    let modules = try fixtures.project("available")
    var job = Job(kind: .cleanup)
    job.cleanup.roots = [modules.deletingLastPathComponent().path, fixtures.folder.appending(path: "offline").path]
    job.cleanup.minimumAgeDays = 0
    job.schedule.frequency = .daily
    job.schedule.enabled = true
    job.scheduledCleanupMode = .moveToTrash
    try fixtures.writeJob(job)
    let result = try JobRunner(store: fixtures.store).run(job.id, trigger: .scheduled)
    let run = try #require(result)
    #expect(run.disposition == .skipped)
    #expect(run.exitCode == 1)
    #expect(FileManager.default.fileExists(atPath: modules.path))
}

@Test func interruptedTrashMoveCanBeRecoveredAfterArchivingTheJob() throws {
    let fixtures = try Fixtures()
    defer { fixtures.remove() }
    let original = try fixtures.project("project")
    let parent = original.deletingLastPathComponent()
    let trash = try fixtures.makeFolder("Trash")
    let renamed = trash.appending(path: "node_modules collision")
    var job = Job(kind: .cleanup)
    job.cleanup.roots = [parent.path]
    try fixtures.writeJob(job)

    var info = stat()
    var parentInfo = stat()
    try #require(lstat(original.path, &info) == 0)
    try #require(lstat(parent.path, &parentInfo) == 0)
    let intent = TrashMove(originalPath: original.path, identity: FolderIdentity(info),
                           originalParent: FolderIdentity(parentInfo), trashDirectory: trash.path)
    var run = RunRecord(trigger: .manual)
    run.pendingTrashMove = intent
    try fixtures.store.writeRun(run, jobID: job.id)
    try FileManager.default.moveItem(at: original, to: renamed)
    let runner = JobRunner(store: fixtures.store)
    let recovered = try runner.recoverInterruptedRuns(job.id, runs: [run])
    #expect(recovered)
    let interrupted = try fixtures.store.loadRun(run.id, jobID: job.id)
    #expect(interrupted.disposition == .interrupted)
    #expect(interrupted.trashedFolders?.first?.trashPath == renamed.path)
    #expect(!interrupted.canDelete)
    #expect(throws: CleanupError.self) { try fixtures.store.deleteRuns([run.id], jobID: job.id) }
    try fixtures.store.delete(job.id)
    #expect(try fixtures.store.jobs().isEmpty)
    #expect(try fixtures.store.catalog().archived == [job])

    let restored = try runner.restore(jobID: job.id, runID: run.id, folderID: intent.id)
    #expect(restored.canDelete)
    #expect(FileManager.default.fileExists(atPath: original.path))
    try fixtures.store.deleteRuns([run.id], jobID: job.id)
    #expect(try fixtures.store.history(job.id).isEmpty)
}

@Test func scriptPreservesShebangAndEnvironment() throws {
    let fixtures = try Fixtures()
    defer { fixtures.remove() }
    var job = Job(kind: .script)
    job.script.shell = .bash
    job.script.source = "#!/usr/bin/env -S bash -e\nprintf '%s\\n' \"$CLEANUP_FIXTURE\"\nfalse\nprintf 'unreachable'"
    job.script.environment = ["CLEANUP_FIXTURE": "a value with spaces"]
    try fixtures.writeJob(job)
    let result = try JobRunner(store: fixtures.store).run(job.id, trigger: .manual)
    let run = try #require(result)
    #expect(job.script.shebangShell == .bash)
    #expect(run.exitCode == 1)
    #expect(run.output == "a value with spaces\n")
}

@Test func commandFinishesWhenShellExitsAndSupportsTimeout() throws {
    let start = ContinuousClock.now
    let command = try Command.run("/bin/sh", ["-c", "sleep 3 & printf 'finished'"])
    #expect(command.output == "finished")
    #expect(ContinuousClock.now - start < .seconds(2))
    let timedOut = try Command.run("/bin/sh", ["-c", "sleep 5"], timeout: .milliseconds(100))
    #expect(timedOut.disposition == .timedOut)
    #expect(timedOut.status != 0)
}

@Test func weekdaysAndLateCalendarPolicy() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
    var schedule = Schedule()
    schedule.enabled = true
    schedule.frequency = .weekdays
    schedule.hour = 9
    schedule.skipLateCalendarRuns = true
    let parser = ISO8601DateFormatter()
    let saturday = try #require(parser.date(from: "2026-12-19T10:00:00Z"))
    let monday = try #require(parser.date(from: "2026-12-21T09:00:00Z"))
    #expect(schedule.nextDate(after: saturday, calendar: calendar) == monday)
    #expect(!schedule.isLate(at: monday.addingTimeInterval(60), calendar: calendar))
    #expect(schedule.isLate(at: monday.addingTimeInterval(360), calendar: calendar))
    #expect((schedule.calendarArgument as? [[String: Int]])?.compactMap { $0["Weekday"] } == [1, 2, 3, 4, 5])
}

private extension Fixtures {
    func writeJob(_ job: Job) throws {
        let directory = try makeFolder("Data/Jobs/\(job.id)")
        try JSONEncoder().encode(job).write(to: directory.appending(path: "job.json"), options: .atomic)
    }
}

@Test func nextRunReconcilesInterruptedHistoryBeforeStarting() throws {
    let fixtures = try Fixtures()
    defer { fixtures.remove() }
    var job = Job(kind: .script)
    job.script.source = "exit 0"
    try fixtures.writeJob(job)
    let abandoned = RunRecord(trigger: .manual)
    try fixtures.store.setActiveRun(abandoned.id, jobID: job.id)
    try fixtures.store.writeRun(abandoned, jobID: job.id)

    let next = try JobRunner(store: fixtures.store).run(job.id, trigger: .manual)
    #expect(next?.exitCode == 0)
    #expect(try fixtures.store.loadRun(abandoned.id, jobID: job.id).disposition == .interrupted)
    #expect(try fixtures.store.activeRunID(job.id) == nil)
}

@Test func cancellingRunningCommandCapturesPriorOutput() async throws {
    let (updates, output) = AsyncStream<String>.makeStream()
    let task = Task.detached {
        defer { output.finish() }
        return try Command.run("/bin/sh", ["-c", "printf 'started'; sleep 3"], cancellable: true,
                               onOutput: { output.yield($0) })
    }
    for await update in updates {
        if update == "started" {
            task.cancel()
            break
        }
    }
    let result = try await task.value
    #expect(result.disposition == .cancelled)
    #expect(result.output == "started")
}

@Test func quickScanMatchesChosenRootsAndRequiresApprovedPaths() throws {
    let fixtures = try Fixtures()
    defer { fixtures.remove() }

    let project = try fixtures.makeFolder("chosen/swift-project")
    try Data().write(to: project.appending(path: "Package.swift"))
    let swiftBuild = try fixtures.makeFolder("chosen/swift-project/.build")
    let custom = try fixtures.makeFolder("chosen/generated-artifacts")
    _ = try fixtures.makeFolder("chosen/unrelated/.build")
    let outside = try fixtures.makeFolder("outside/generated-artifacts")
    var request = QuickScanRequest()
    request.folders = [fixtures.folder.appending(path: "chosen").path]
    request.includeNodeModules = false
    request.presets = [.swiftPM]
    request.customFolderNames = ["generated-artifacts"]
    request.minimumAgeDays = 0

    let preview = try request.scan()
    #expect(Set(preview.result.candidates.map(\.path)) == [swiftBuild.path, custom.path])
    let runner = JobRunner(store: fixtures.store)
    #expect(throws: CleanupError.self) {
        try runner.runQuickCleanup(preview, selectedPaths: [outside.path])
    }
    #expect(try fixtures.store.jobs().isEmpty)
    #expect(try fixtures.store.history(JobStore.quickScanHistoryID).isEmpty)
    #expect(FileManager.default.fileExists(atPath: outside.path))
}

@Test func quickScanRequiresTheExplicitThisMacScopeForWholeDiskSearches() {
    var request = QuickScanRequest()
    request.folders = ["/"]
    #expect(throws: CleanupError.self) { try request.scan() }
    #expect(!QuickScanRequest.isValidFolderName(".git"))
    #expect(!QuickScanRequest.isValidFolderName(".Trash"))
    #expect(!QuickScanRequest.isValidFolderName("project/out"))
    #expect(QuickScanRequest.isValidFolderName("generated-artifacts"))
}

@Test func toolCachePreviewKeepsStoresAndUnselectedToolsOutOfTheResults() throws {
    let fixtures = try Fixtures()
    defer { fixtures.remove() }

    let npm = try fixtures.makeFolder(".npm/_cacache")
    _ = try fixtures.makeFolder(".npm/_npx")
    let pnpm = try fixtures.makeFolder("Library/Caches/pnpm/v12/metadata")
    _ = try fixtures.makeFolder("Library/pnpm/store")
    _ = try fixtures.makeFolder("Library/Caches/Homebrew/downloads")
    let bunStore = try fixtures.makeFolder(".bun/install/cache/links")

    var options = CleanupOptions()
    options.includeNodeModules = false
    options.minimumAgeDays = 0
    options.toolCacheScan = ToolCacheScan(caches: [.npm, .pnpm, .bun], home: fixtures.folder.path)
    let result = try Scanner().scan(options)

    #expect(Set(result.candidates.map(\.path)) == [npm.path, pnpm.path])
    #expect(Set(result.candidates.compactMap(\.toolCache)) == [.npm, .pnpm])
    #expect(result.notes.contains { $0.contains("Bun’s shared package store") })
    #expect(FileManager.default.fileExists(atPath: bunStore.path))
}

@Test func toolCacheAgeRejectsRecentContentsInAnOldFolder() throws {
    let fixtures = try Fixtures()
    defer { fixtures.remove() }

    let npm = try fixtures.makeFolder(".npm/_cacache")
    let file = npm.appending(path: "recent-package")
    try Data([1]).write(to: file)
    try FileManager.default.setAttributes(
        [.modificationDate: Date.now.addingTimeInterval(-14 * 86_400)], ofItemAtPath: npm.path
    )

    var options = CleanupOptions()
    options.includeNodeModules = false
    options.toolCacheScan = ToolCacheScan(caches: [.npm], home: fixtures.folder.path)
    options.minimumAgeDays = 7
    #expect(try Scanner().scan(options).candidates.isEmpty)
    options.minimumAgeDays = 0
    #expect(try Scanner().scan(options).candidates.map(\.path) == [npm.path])
}

@Test func toolCachesRejectSymlinkedLocations() throws {
    let fixtures = try Fixtures()
    defer { fixtures.remove() }

    let outside = try fixtures.makeFolder("unrelated")
    let npm = try fixtures.makeFolder(".npm").appending(path: "_cacache")
    try FileManager.default.createSymbolicLink(at: npm, withDestinationURL: outside)
    var options = CleanupOptions()
    options.includeNodeModules = false
    options.minimumAgeDays = 0
    options.toolCacheScan = ToolCacheScan(caches: [.npm], home: fixtures.folder.path)

    let result = try Scanner().scan(options)
    #expect(result.candidates.isEmpty)
    #expect(result.notes.contains { $0.contains("symbolic link") })
    #expect(FileManager.default.fileExists(atPath: outside.path))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["CLEANUP_TEST_RUNNER"] != nil))
func quickScanMovesOnlyApprovedFoldersAndRestoresWithoutCreatingAJob() throws {
    let fixtures = try Fixtures()
    defer { fixtures.remove() }

    let approved = try fixtures.makeFolder("projects/approved/generated")
    let unchecked = try fixtures.makeFolder("projects/unchecked/generated")
    let marker = UUID().uuidString
    try Data(marker.utf8).write(to: approved.appending(path: marker))
    var request = QuickScanRequest()
    request.folders = [fixtures.folder.appending(path: "projects").path]
    request.includeNodeModules = false
    request.presets = []
    request.customFolderNames = ["generated"]
    request.minimumAgeDays = 0
    let preview = try request.scan()
    #expect(Set(preview.result.candidates.map(\.path)) == [approved.path, unchecked.path])

    let runner = JobRunner(store: fixtures.store)
    let run = try runner.runQuickCleanup(preview, selectedPaths: [approved.path])
    let folder = try #require(run.trashedFolders?.first, Comment(rawValue: run.output))
    defer {
        let remaining = URL(fileURLWithPath: folder.trashPath)
        if FileManager.default.fileExists(atPath: remaining.appending(path: marker).path) {
            try? FileManager.default.removeItem(at: remaining)
        }
    }
    #expect(run.exitCode == 0)
    #expect(!FileManager.default.fileExists(atPath: approved.path))
    #expect(FileManager.default.fileExists(atPath: unchecked.path))
    #expect(try fixtures.store.jobs().isEmpty)
    #expect(try fixtures.store.history(JobStore.quickScanHistoryID).first?.id == run.id)

    let restored = try runner.restore(jobID: JobStore.quickScanHistoryID, runID: run.id, folderID: folder.id)
    #expect(restored.trashedFolders?.first?.restoredAt != nil)
    #expect(FileManager.default.fileExists(atPath: approved.appending(path: marker).path))
}
