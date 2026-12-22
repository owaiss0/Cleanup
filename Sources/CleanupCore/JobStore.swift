import Darwin
import Foundation

public struct JobCatalog: Sendable {
    public var jobs: [Job] = []
    public var archived: [Job] = []
    public var issues: [String] = []
}

public struct JobHistory: Sendable {
    public let runs: [RunRecord]
    public let issues: [String]
}

public struct JobStore: Sendable {
    public static let quickScanHistoryID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))
    public let directory: URL
    let agentsDirectory: URL
    let labelPrefix: String
    private var fileManager: FileManager { .default }

    public init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/Cleanup"),
        agentsDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents"),
        labelPrefix: String = "local.cleanup.job") {
        self.directory = directory
        self.agentsDirectory = agentsDirectory
        self.labelPrefix = labelPrefix
    }

    private var jobsDirectory: URL { directory.appending(path: "Jobs") }
    func jobDirectory(_ id: UUID) -> URL {
        id == Self.quickScanHistoryID ? directory.appending(path: "Quick Scan") : jobsDirectory.appending(path: id.uuidString)
    }
    private func configurationURL(_ id: UUID) -> URL { jobDirectory(id).appending(path: "job.json") }
    private func historyDirectory(_ id: UUID) -> URL { jobDirectory(id).appending(path: "Runs") }
    private func archiveMarker(_ id: UUID) -> URL { jobDirectory(id).appending(path: "Archived") }
    private func activeRunURL(_ id: UUID) -> URL { jobDirectory(id).appending(path: "ActiveRun") }

    public func isArchived(_ id: UUID) -> Bool { fileManager.fileExists(atPath: archiveMarker(id).path) }
    private var pauseMarker: URL { directory.appending(path: "SchedulesPaused") }
    public var schedulesPaused: Bool { fileManager.fileExists(atPath: pauseMarker.path) }

    public func setSchedulesPaused(_ paused: Bool) throws {
        try write(paused ? Data() : nil, to: pauseMarker)
    }

    public func jobs() throws -> [Job] { try catalog().jobs }

    public func catalog() throws -> JobCatalog {
        var result = JobCatalog()
        guard fileManager.fileExists(atPath: jobsDirectory.path) else { return result }
        let entries = try fileManager.contentsOfDirectory(at: jobsDirectory, includingPropertiesForKeys: nil,
                                                          options: .skipsHiddenFiles)
        for id in entries.compactMap({ UUID(uuidString: $0.lastPathComponent) }) {
            guard fileManager.fileExists(atPath: configurationURL(id).path) else { continue }
            do {
                let job = try load(id)
                if isArchived(id) { result.archived.append(job) } else { result.jobs.append(job) }
            } catch {
                result.issues.append("Job \(id.uuidString): \(error.localizedDescription)")
            }
        }
        result.jobs.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        result.archived.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return result
    }

    public func load(_ id: UUID) throws -> Job {
        let job = try JSONDecoder().decode(Job.self, from: Data(contentsOf: configurationURL(id)))
        guard job.id == id else { throw CleanupError.message("This job’s identifier doesn’t match its file.") }
        return job
    }

    public func history(_ id: UUID) throws -> [RunRecord] { try historyDetails(id).runs }

    public func historyRevision(_ id: UUID) -> Date? {
        try? historyDirectory(id).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    public func historyDetails(_ id: UUID) throws -> JobHistory {
        let folder = historyDirectory(id)
        guard fileManager.fileExists(atPath: folder.path) else { return JobHistory(runs: [], issues: []) }
        var runs: [RunRecord] = []
        var issues: [String] = []
        let files = try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                         options: .skipsHiddenFiles)
        for file in files where file.pathExtension == "json" {
            do {
                let run = try JSONDecoder().decode(RunRecord.self, from: Data(contentsOf: file))
                guard UUID(uuidString: file.deletingPathExtension().lastPathComponent) == run.id else {
                    throw CleanupError.message("The run identifier does not match its file.")
                }
                runs.append(run)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                continue
            } catch {
                issues.append("\(file.lastPathComponent): \(error.localizedDescription)")
            }
        }
        runs.sort { ($0.started, $0.id.uuidString) > ($1.started, $1.id.uuidString) }
        return JobHistory(runs: runs, issues: issues)
    }

    func loadRun(_ id: UUID, jobID: UUID) throws -> RunRecord {
        let url = historyDirectory(jobID).appending(path: "\(id).json")
        let run = try JSONDecoder().decode(RunRecord.self, from: Data(contentsOf: url))
        guard run.id == id else { throw CleanupError.message("This run’s identifier doesn’t match its file.") }
        return run
    }

    func writeRun(_ run: RunRecord, jobID: UUID) throws {
        let folder = historyDirectory(jobID)
        try makeDirectory(folder)
        try JSONEncoder().encode(run).write(to: folder.appending(path: "\(run.id).json"), options: .atomic)
    }

    func activeRunID(_ jobID: UUID) throws -> UUID? {
        guard let data = try dataIfPresent(activeRunURL(jobID)) else { return nil }
        return String(data: data, encoding: .utf8).flatMap(UUID.init(uuidString:))
    }

    func setActiveRun(_ runID: UUID?, jobID: UUID) throws {
        try write(runID.map { Data($0.uuidString.utf8) }, to: activeRunURL(jobID))
    }

    public func deleteRuns(_ ids: [UUID], jobID: UUID) throws {
        try withJobLock(jobID) {
            let runs = try Set(ids).map { try loadRun($0, jobID: jobID) }
            guard runs.allSatisfy(\.canDelete) else {
                throw CleanupError.message("History with unfinished runs or folders still awaiting Restore is protected.")
            }
            for run in runs {
                try fileManager.removeItem(at: historyDirectory(jobID).appending(path: "\(run.id).json"))
            }
        }
    }

    func recordSkipped(_ run: RunRecord, jobID: UUID) throws -> Bool {
        try withLock(named: "lifecycle-\(jobID)", wait: true) {
            guard !schedulesPaused, !isArchived(jobID), let job = try? load(jobID), job.schedule.isActive else { return false }
            try writeRun(run, jobID: jobID)
            return true
        }
    }

    public func save(_ job: Job, runner: URL, forceRegistration: Bool = false) throws {
        guard job.id != Self.quickScanHistoryID else { throw CleanupError.message("Choose a unique job identifier.") }
        try job.validate()
        try withJobLock(job.id) {
            guard !isArchived(job.id) else { throw CleanupError.message("Duplicate the archived job to run it again.") }
            let url = configurationURL(job.id)
            let previous = try dataIfPresent(url)
            let agent = LaunchAgent(store: self, id: job.id)
            let previousAgent = try dataIfPresent(agent.url)
            let wasRegistered = agent.isRegistered
            let desiredAgent = job.schedule.isActive ? try agent.definition(for: job, runner: runner) : nil
            // Most edits only change the job configuration. Leave an identical agent loaded.
            let replaceAgent = desiredAgent != previousAgent || (desiredAgent != nil) != wasRegistered
                || (desiredAgent != nil && forceRegistration)
            if replaceAgent && wasRegistered { try agent.unload() }
            do {
                try makeDirectory(jobDirectory(job.id))
                try JSONEncoder().encode(job).write(to: url, options: .atomic)
                if replaceAgent {
                    try write(desiredAgent, to: agent.url)
                    if desiredAgent != nil { try agent.load() }
                }
            } catch {
                let originalError = error
                do {
                    try write(previous, to: url)
                    if replaceAgent {
                        try write(previousAgent, to: agent.url)
                        if wasRegistered && previousAgent != nil { try agent.load() }
                    }
                } catch {
                    throw CleanupError.message("Couldn’t save the job: \(originalError.localizedDescription) Rollback failed: \(error.localizedDescription)")
                }
                throw originalError
            }
        }
    }

    public func delete(_ id: UUID) throws {
        try withJobLock(id) {
            try withLock(named: "lifecycle-\(id)", wait: true) {
                _ = try load(id)
                let history = try historyDetails(id)
                let keepForRecovery = !history.issues.isEmpty || history.runs.contains { !$0.canDelete }
                let agent = LaunchAgent(store: self, id: id)
                let agentData = try dataIfPresent(agent.url)
                let wasRegistered = agent.isRegistered
                if wasRegistered { try agent.unload() }
                do {
                    try write(nil, to: agent.url)
                    if keepForRecovery {
                        try write(Data(), to: archiveMarker(id))
                    } else {
                        // Remove the configuration atomically before disposing of its history.
                        let deleted = jobsDirectory.appending(path: ".deleted-\(UUID().uuidString)")
                        try fileManager.moveItem(at: jobDirectory(id), to: deleted)
                        try? fileManager.removeItem(at: deleted)
                    }
                } catch {
                    try write(agentData, to: agent.url)
                    if wasRegistered && agentData != nil { try agent.load() }
                    throw error
                }
            }
        }
    }

    public func scheduleIsRegistered(_ id: UUID, runner: URL? = nil) -> Bool {
        let agent = LaunchAgent(store: self, id: id)
        if let runner {
            guard let data = try? Data(contentsOf: agent.url),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let arguments = plist["ProgramArguments"] as? [String], arguments.first == runner.path,
                  fileManager.isExecutableFile(atPath: runner.path) else { return false }
        }
        return agent.isRegistered
    }

    func withJobLock<Value>(_ id: UUID, _ operation: () throws -> Value) throws -> Value {
        try withLock(named: id.uuidString, operation)
    }

    private func withLock<Value>(named name: String, wait: Bool = false, _ operation: () throws -> Value) throws -> Value {
        let folder = directory.appending(path: "Locks")
        try makeDirectory(folder)
        let path = folder.appending(path: name).path
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        guard flock(descriptor, wait ? LOCK_EX : LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { throw CleanupError.busy }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return try operation()
    }

    func makeDirectory(_ url: URL) throws {
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
    }

    private func dataIfPresent(_ url: URL) throws -> Data? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    private func write(_ data: Data?, to url: URL) throws {
        if let data {
            if !fileManager.fileExists(atPath: url.deletingLastPathComponent().path) {
                try makeDirectory(url.deletingLastPathComponent())
            }
            try data.write(to: url, options: .atomic)
        } else if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }
}

private struct LaunchAgent {
    let store: JobStore
    let id: UUID

    var label: String { "\(store.labelPrefix).\(id.uuidString.lowercased())" }
    var url: URL { store.agentsDirectory.appending(path: "\(label).plist") }
    var domain: String { "gui/\(getuid())" }
    var service: String { "\(domain)/\(label)" }

    var isRegistered: Bool {
        (try? Command.run("/bin/launchctl", ["print", service]).status) == 0
    }

    func definition(for job: Job, runner: URL) throws -> Data {
        guard FileManager.default.isExecutableFile(atPath: runner.path) else {
            throw CleanupError.message("The background runner is missing. Open the packaged Cleanup app.")
        }
        var plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [runner.path, store.directory.path, id.uuidString],
            "ProcessType": "Background",
            "StandardErrorPath": store.jobDirectory(id).appending(path: "runner.log").path
        ]
        if job.schedule.frequency == .interval {
            plist["StartInterval"] = job.schedule.repeatMinutes * 60
        } else {
            plist["StartCalendarInterval"] = job.schedule.calendarArgument
        }
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }

    func load() throws { try launchControl(["bootstrap", domain, url.path]) }
    func unload() throws { try launchControl(["bootout", service]) }

    private func launchControl(_ arguments: [String]) throws {
        let result = try Command.run("/bin/launchctl", arguments)
        guard result.status == 0 else {
            let detail = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            throw CleanupError.message("macOS couldn’t update this schedule. \(detail)")
        }
    }
}
