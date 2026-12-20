@testable import CleanupCore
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

    let modules = try fixtures.project("calendar-cleanup")
    let marker = UUID().uuidString
    try Data().write(to: modules.appending(path: marker))
    var cleanup = Job(kind: .cleanup)
    cleanup.cleanup.roots = [modules.deletingLastPathComponent().path]
    cleanup.cleanup.minimumAgeDays = 0
    cleanup.schedule = job.schedule
    try fixtures.store.save(cleanup, runner: runner)
    defer { try? fixtures.store.delete(cleanup.id) }
    while try (fixtures.store.history(job.id).isEmpty || fixtures.store.history(cleanup.id).isEmpty),
          Date.now < target.addingTimeInterval(10) {
        try await Task.sleep(for: .seconds(1))
    }
    let history = try fixtures.store.history(job.id)
    let record = try #require(history.first)
    #expect(record.trigger == .scheduled)
    #expect(record.exitCode == 0)
    #expect(record.output == "calendar fired\n")
    let cleanupHistory = try fixtures.store.history(cleanup.id)
    let cleanupRun = try #require(cleanupHistory.first)
    let destinationPrefix = "Trash location: "
    if let line = cleanupRun.output.split(separator: "\n").first(where: { $0.hasPrefix(destinationPrefix) }) {
        let folder = URL(fileURLWithPath: String(line.dropFirst(destinationPrefix.count)))
        if FileManager.default.fileExists(atPath: folder.appending(path: marker).path) {
            try? FileManager.default.removeItem(at: folder)
        }
    }
    #expect(cleanupRun.exitCode == 0, Comment(rawValue: cleanupRun.output))
    #expect(!FileManager.default.fileExists(atPath: modules.path))
    job.schedule.enabled = false
    try fixtures.store.save(job, runner: runner)
    #expect(!fixtures.store.scheduleIsRegistered(job.id))
}
