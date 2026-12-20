import Darwin
import Foundation

public struct JobStore: Sendable {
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
    func jobDirectory(_ id: UUID) -> URL { jobsDirectory.appending(path: id.uuidString) }
    private func configurationURL(_ id: UUID) -> URL { jobDirectory(id).appending(path: "job.json") }
    private func historyDirectory(_ id: UUID) -> URL { jobDirectory(id).appending(path: "Runs") }

    public func jobs() throws -> [Job] {
        guard fileManager.fileExists(atPath: jobsDirectory.path) else { return [] }
        return try fileManager.contentsOfDirectory(at: jobsDirectory, includingPropertiesForKeys: nil,
                                                    options: .skipsHiddenFiles)
            .compactMap { UUID(uuidString: $0.lastPathComponent) }
            .compactMap { id in
                guard fileManager.fileExists(atPath: configurationURL(id).path) else { return nil }
                return try load(id)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func load(_ id: UUID) throws -> Job {
        let job = try JSONDecoder().decode(Job.self, from: Data(contentsOf: configurationURL(id)))
        guard job.id == id else { throw CleanupError.message("This job’s identifier doesn’t match its file.") }
        return job
    }

    public func history(_ id: UUID) throws -> [RunRecord] {
        let folder = historyDirectory(id)
        guard fileManager.fileExists(atPath: folder.path) else { return [] }
        return try fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                    options: .skipsHiddenFiles)
            .filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(RunRecord.self, from: Data(contentsOf: $0)) }
            .sorted { $0.started > $1.started }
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

    func record(_ run: RunRecord, jobID: UUID) throws {
        try writeRun(run, jobID: jobID)
        let folder = historyDirectory(jobID)
        let olderRuns = try history(jobID).dropFirst(50)
        for run in olderRuns {
            try? fileManager.removeItem(at: folder.appending(path: "\(run.id).json"))
        }
    }

    public func save(_ job: Job, runner: URL) throws {
        try job.validate()
        try withJobLock(job.id) {
            let url = configurationURL(job.id)
            let previous = try dataIfPresent(url)
            let agent = LaunchAgent(store: self, id: job.id)
            let previousAgent = try dataIfPresent(agent.url)
            let wasRegistered = previousAgent != nil && agent.isRegistered
            let desiredAgent = job.schedule.isActive ? try agent.definition(for: job, runner: runner) : nil
            // Most edits only change the job configuration. Leave an identical agent loaded.
            let replaceAgent = desiredAgent != previousAgent || (desiredAgent != nil && !wasRegistered)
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
                        if wasRegistered { try agent.load() }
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
            _ = try load(id)
            let agent = LaunchAgent(store: self, id: id)
            let agentData = try dataIfPresent(agent.url)
            let wasRegistered = agentData != nil && agent.isRegistered
            if wasRegistered { try agent.unload() }
            do {
                try write(nil, to: agent.url)
                // Remove the configuration atomically before disposing of its history.
                let archived = jobsDirectory.appending(path: ".deleted-\(UUID().uuidString)")
                try fileManager.moveItem(at: jobDirectory(id), to: archived)
                try? fileManager.removeItem(at: archived)
            } catch {
                try write(agentData, to: agent.url)
                if wasRegistered { try agent.load() }
                throw error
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
        let folder = directory.appending(path: "Locks")
        try makeDirectory(folder)
        let path = folder.appending(path: id.uuidString).path
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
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
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [runner.path, store.directory.path, id.uuidString],
            "StartCalendarInterval": job.schedule.launchCalendar,
            "ProcessType": "Background",
            "StandardErrorPath": store.jobDirectory(id).appending(path: "runner.log").path
        ]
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
