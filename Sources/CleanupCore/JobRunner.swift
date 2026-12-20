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
                    if trigger == .scheduled && job.scheduledCleanupMode == .preview {
                        try scan(job.cleanup, run: &run)
                    } else if trigger == .scheduled || preview != nil {
                        try clean(job.cleanup, preview: preview, run: &run, jobID: id)
                    } else {
                        throw CleanupError.message("Preview the cleanup before moving folders to Trash.")
                    }
                case .script:
                    try execute(job, run: &run)
                }
            } catch {
                run.summary = "Job failed"
                let detail = error.localizedDescription
                run.output = run.output.isEmpty ? detail : run.output + "\n" + detail
                run.exitCode = 1
            }
            run.finished = .now
            try store.record(run, jobID: id)
            return run
        }
    }

    public func restore(jobID: UUID, runID: UUID, folderID: UUID) throws -> RunRecord {
        try store.withJobLock(jobID) {
            var run = try store.loadRun(runID, jobID: jobID)
            guard var folders = run.trashedFolders, let index = folders.firstIndex(where: { $0.id == folderID }) else {
                throw CleanupError.message("This run has no restore information for that folder.")
            }
            if folders[index].restoredAt != nil { return run }
            try TrashRestore.restore(folders[index])
            folders[index].restoredAt = .now
            run.trashedFolders = folders
            try store.record(run, jobID: jobID)
            return run
        }
    }

    private func scan(_ options: CleanupOptions, run: inout RunRecord) throws {
        let result = try Scanner().scan(options)
        run.preview = ScheduledPreview(options: options, result: result)
        let count = result.candidates.count
        run.summary = result.isIncomplete ? "Preview incomplete · \(count) found" : "Preview · \(count) found"
        run.exitCode = result.isIncomplete ? 1 : 0
        run.output = result.notes.joined(separator: "\n")
    }

    private func clean(_ options: CleanupOptions, preview: ScanResult?, run: inout RunRecord, jobID: UUID) throws {
        let scanner = Scanner()
        let result = try preview ?? scanner.scan(options, measureSize: false)
        var lines = result.notes
        var moved = 0
        var missed = 0
        for candidate in result.candidates {
            let trashed: TrashedFolder?
            do {
                trashed = try scanner.moveToTrash(candidate, options: options)
            } catch {
                missed += 1
                lines.append("Skipped \(candidate.path): \(error.localizedDescription)")
                continue
            }
            moved += 1
            lines.append("Moved to Trash: \(candidate.path)")
            if let trashed {
                if run.trashedFolders == nil { run.trashedFolders = [] }
                run.trashedFolders?.append(trashed)
                lines.append("Trash location: \(trashed.trashPath)")
                run.summary = "Moved \(moved) to Trash"
                run.output = lines.joined(separator: "\n")
                try store.writeRun(run, jobID: jobID)
            }
        }
        if missed > 0 || !result.notes.isEmpty {
            run.summary = "Moved \(moved) to Trash · \(missed + result.notes.count) notes"
            run.exitCode = missed > 0 || result.isIncomplete ? 1 : 0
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
