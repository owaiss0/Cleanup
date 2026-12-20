import Foundation

public struct JobRunner: Sendable {
    private let store: JobStore

    public init(store: JobStore) { self.store = store }

    public func run(_ id: UUID, trigger: RunTrigger, preview: ScanResult? = nil,
                    expectedJob: Job? = nil) throws -> RunRecord? {
        try store.withJobLock(id) {
            let job = try store.load(id)
            if trigger == .scheduled && !job.schedule.isActive { return nil }
            if let expectedJob, job != expectedJob {
                throw CleanupError.message("This job changed after the preview. Preview it again before running it.")
            }
            var run = RunRecord(trigger: trigger)
            do {
                try job.validate()
                switch job.kind {
                case .cleanup:
                    guard trigger == .scheduled || preview != nil else {
                        throw CleanupError.message("Preview the cleanup before moving folders to Trash.")
                    }
                    try clean(job.cleanup, preview: preview, run: &run)
                case .script:
                    try execute(job, run: &run)
                }
            } catch {
                run.summary = "Job failed"
                run.output = error.localizedDescription
                run.exitCode = 1
            }
            run.finished = .now
            try store.record(run, jobID: id)
            return run
        }
    }

    private func clean(_ options: CleanupOptions, preview: ScanResult?, run: inout RunRecord) throws {
        let scanner = Scanner()
        let result = try preview ?? scanner.scan(options, measureSize: false)
        var lines = result.notes
        var moved = 0
        var missed = 0
        for candidate in result.candidates {
            do {
                let destination = try scanner.moveToTrash(candidate, options: options)
                moved += 1
                lines.append("Moved to Trash: \(candidate.path)")
                if let destination { lines.append("Trash location: \(destination.path)") }
            } catch {
                missed += 1
                lines.append("Skipped \(candidate.path): \(error.localizedDescription)")
            }
        }
        if missed > 0 || !result.notes.isEmpty {
            run.summary = "Moved \(moved) to Trash · \(missed + result.notes.count) notes"
            run.exitCode = 1
        } else {
            run.summary = moved == 0 ? "No matching folders" : "Moved \(moved) to Trash"
            run.exitCode = 0
        }
        run.output = lines.joined(separator: "\n")
    }

    private func execute(_ job: Job, run: inout RunRecord) throws {
        let options = job.script
        let folder = store.jobDirectory(job.id).appending(path: "Temporary")
        try store.makeDirectory(folder)
        let file = folder.appending(path: "\(run.id).sh")
        try Data(options.source.utf8).write(to: file, options: .atomic)
        defer { try? FileManager.default.removeItem(at: file) }

        let home = FileManager.default.homeDirectoryForCurrentUser
        let directory = options.workingDirectory.isEmpty ? home : URL(fileURLWithPath: options.workingDirectory)
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        let command = try Command.run(options.shell.path, [file.path], directory: directory, environment: environment)
        run.exitCode = command.status
        run.summary = command.status == 0 ? "Script completed" : "Script exited with code \(command.status)"
        run.output = command.output
    }
}
