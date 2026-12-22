import Foundation

public struct JobRunner: Sendable {
    private let store: JobStore

    public init(store: JobStore) { self.store = store }

    public func runQuickCleanup(_ preview: QuickScanPreview, selectedPaths: Set<String>) throws -> RunRecord {
        let id = JobStore.quickScanHistoryID
        var approved = preview.result
        approved.candidates = approved.candidates.filter { selectedPaths.contains($0.path) }
        guard !approved.candidates.isEmpty else { throw CleanupError.message("Select folders in the preview first.") }
        return try store.withJobLock(id) {
            try recordRun(RunRecord(trigger: .manual), jobID: id) { run in
                try clean(preview.options, preview: approved, run: &run, jobID: id)
            }
        }
    }

    public func run(_ id: UUID, trigger: RunTrigger, preview: ScanResult? = nil,
                    expectedJob: Job? = nil, onOutput: (@Sendable (String) -> Void)? = nil) throws -> RunRecord? {
        let requested = Date.now
        let waitUntil = ContinuousClock.now.advanced(by: .seconds(60))
        while true {
            if trigger == .scheduled && store.schedulesPaused { return nil }
            do {
                return try store.withJobLock(id) {
                    try runLocked(id, trigger: trigger, requested: requested, preview: preview,
                                  expectedJob: expectedJob, onOutput: onOutput)
                }
            } catch CleanupError.busy where trigger == .scheduled {
                if let job = try? store.load(id), job.schedule.waitWhenBusy == true,
                   job.schedule.isActive, ContinuousClock.now < waitUntil {
                    Thread.sleep(forTimeInterval: 0.25)
                    continue
                }
                var run = RunRecord(trigger: trigger)
                run.started = requested
                run.finished = .now
                run.disposition = .skipped
                run.summary = "Skipped · Job was busy"
                run.output = "Cleanup skipped this scheduled attempt because another operation held the job lock."
                return try store.recordSkipped(run, jobID: id) ? run : nil
            }
        }
    }

    private func runLocked(_ id: UUID, trigger: RunTrigger, requested: Date, preview: ScanResult?,
                           expectedJob: Job?, onOutput: (@Sendable (String) -> Void)?) throws -> RunRecord? {
        guard !store.isArchived(id) else { return nil }
        let job = try store.load(id)
        if trigger == .scheduled && (!job.schedule.isActive || store.schedulesPaused) { return nil }
        if let expectedJob, job != expectedJob {
            throw CleanupError.message("This job changed after the preview. Preview it again before running it.")
        }
        var run = RunRecord(trigger: trigger)
        run.started = requested
        if trigger == .scheduled && job.schedule.isLate(at: requested) {
            run.finished = .now
            run.disposition = .skipped
            run.summary = "Skipped · Missed calendar time"
            run.output = "This job skips calendar attempts that arrive more than five minutes late."
            try store.writeRun(run, jobID: id)
            return run
        }

        return try recordRun(run, jobID: id) { run in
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
                try execute(job, run: &run, onOutput: onOutput)
            }
        }
    }

    private func recordRun(_ newRun: RunRecord, jobID: UUID, operation: (inout RunRecord) throws -> Void) throws -> RunRecord {
        if let previous = try store.activeRunID(jobID) {
            _ = try recoverRun(previous, jobID: jobID)
            try store.setActiveRun(nil, jobID: jobID)
        }
        var run = newRun
        try store.setActiveRun(run.id, jobID: jobID)
        try store.writeRun(run, jobID: jobID)
        do {
            try Task.checkCancellation()
            try operation(&run)
        } catch is CancellationError {
            let moved = run.trashedFolders?.count ?? 0
            run.disposition = .cancelled
            run.summary = moved == 0 ? "Cancelled" : "Cancelled · \(moved) moved to Trash"
            run.exitCode = 130
        } catch {
            run.summary = "Job failed"
            let detail = error.localizedDescription
            run.output = run.output.isEmpty ? detail : run.output + "\n" + detail
            run.exitCode = 1
        }
        run.finished = .now
        try store.writeRun(run, jobID: jobID)
        try store.setActiveRun(nil, jobID: jobID)
        return run
    }

    public func recoverInterruptedRuns(_ jobID: UUID, runs: [RunRecord]) throws -> Bool {
        let unfinished = runs.filter { $0.finished == nil }
        guard !unfinished.isEmpty else { return false }
        do {
            return try store.withJobLock(jobID) {
                var changed = false
                for entry in unfinished {
                    if try recoverRun(entry.id, jobID: jobID) { changed = true }
                }
                return changed
            }
        } catch CleanupError.busy {
            return false
        }
    }

    private func recoverRun(_ runID: UUID, jobID: UUID) throws -> Bool {
        let previous: RunRecord
        do {
            previous = try store.loadRun(runID, jobID: jobID)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // A run may have stopped after setting its marker but before writing any effects.
            return false
        } catch is DecodingError {
            // The original file remains available for History diagnostics.
            return false
        }
        guard previous.finished == nil else { return false }
        var run = previous
        reconcileTrashMove(in: &run)
        run.disposition = .interrupted
        run.summary = "Interrupted"
        run.finished = .now
        if !run.output.isEmpty { run.output += "\n" }
        run.output += "The runner exited before recording a result."
        try store.writeRun(run, jobID: jobID)
        return true
    }

    public func restore(jobID: UUID, runID: UUID, folderID: UUID, selectedTrashURL: URL? = nil) throws -> RunRecord {
        try store.withJobLock(jobID) {
            var run = try store.loadRun(runID, jobID: jobID)
            if let pending = run.pendingTrashMove, pending.id == folderID {
                if pending.originalIsPresent {
                    run.pendingTrashMove = nil
                    try store.writeRun(run, jobID: jobID)
                    return run
                }
                let folder: TrashedFolder
                if let selectedTrashURL {
                    let path = canonicalPath(selectedTrashURL.path)
                    guard pending.matches(at: path) else {
                        throw CleanupError.message("The selected folder is not the folder moved by this run.")
                    }
                    folder = pending.record(in: path)
                } else if let located = pending.locate() {
                    folder = located
                } else {
                    throw CleanupError.trashAccessRequired(pending.record(in: nil).trashPath)
                }
                try TrashRestore.restore(folder)
                run.pendingTrashMove = nil
                append(folder, to: &run, restored: true)
            } else {
                guard let index = run.trashedFolders?.firstIndex(where: { $0.id == folderID }),
                      let folder = run.trashedFolders?[index] else {
                    throw CleanupError.message("This run has no restore information for that folder.")
                }
                if folder.restoredAt != nil { return run }
                if let selectedTrashURL, canonicalPath(selectedTrashURL.path) != folder.trashPath {
                    throw CleanupError.message("Choose the exact folder recorded in Trash for this run.")
                }
                try TrashRestore.restore(folder)
                run.trashedFolders?[index].restoredAt = .now
            }
            try store.writeRun(run, jobID: jobID)
            return run
        }
    }

    public func forgetRestore(jobID: UUID, runID: UUID, folderID: UUID) throws {
        try store.withJobLock(jobID) {
            var run = try store.loadRun(runID, jobID: jobID)
            guard run.finished != nil else { throw CleanupError.busy }
            if run.pendingTrashMove?.id == folderID { run.pendingTrashMove = nil }
            run.trashedFolders?.removeAll { $0.id == folderID && $0.restoredAt == nil }
            try store.writeRun(run, jobID: jobID)
        }
    }

    private func append(_ folder: TrashedFolder, to run: inout RunRecord, restored: Bool = false) {
        var folder = folder
        if restored { folder.restoredAt = .now }
        if run.trashedFolders == nil { run.trashedFolders = [] }
        run.trashedFolders?.append(folder)
    }

    private func reconcileTrashMove(in run: inout RunRecord) {
        guard let pending = run.pendingTrashMove else { return }
        if pending.originalIsPresent {
            run.pendingTrashMove = nil
        } else if let folder = pending.locate() {
            append(folder, to: &run)
            run.pendingTrashMove = nil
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
        if preview == nil && result.isIncomplete {
            run.summary = "Cleanup skipped · Scan incomplete"
            run.exitCode = 1
            run.disposition = .skipped
            run.output = result.notes.joined(separator: "\n")
            return
        }
        var lines = result.notes
        run.output = lines.joined(separator: "\n")
        var moved = 0
        var missed = 0
        for candidate in result.candidates {
            try Task.checkCancellation()
            // Keep the write error distinct from an error raised by the Trash operation.
            var journalError: Error?
            let snapshot = run
            let trashed: TrashedFolder?
            do {
                trashed = try scanner.moveToTrash(candidate, options: options) { intent in
                    var checkpoint = snapshot
                    checkpoint.pendingTrashMove = intent
                    do { try store.writeRun(checkpoint, jobID: jobID) }
                    catch {
                        journalError = error
                        throw error
                    }
                    run.pendingTrashMove = intent
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if let journalError { throw journalError }
                reconcileTrashMove(in: &run)
                missed += 1
                lines.append("Skipped \(candidate.path): \(error.localizedDescription)")
                run.output = lines.joined(separator: "\n")
                if run.pendingTrashMove != nil { throw error }
                try store.writeRun(run, jobID: jobID)
                continue
            }

            moved += 1
            lines.append("Moved to Trash: \(candidate.path)")
            if let trashed {
                append(trashed, to: &run)
                run.pendingTrashMove = nil
                lines.append("Trash location: \(trashed.trashPath)")
            }
            run.summary = "Moved \(moved) to Trash"
            run.output = lines.joined(separator: "\n")
            try store.writeRun(run, jobID: jobID)
            if run.pendingTrashMove != nil {
                throw CleanupError.message("Use Restore in History to locate the moved folder before running this cleanup again.")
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

    private func execute(_ job: Job, run: inout RunRecord, onOutput: (@Sendable (String) -> Void)?) throws {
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
        environment.merge(options.environment ?? [:]) { _, configured in configured }
        let command = try Command.run(options.shell.path, options.interpreterArguments() + [file.path],
                                      directory: directory, environment: environment,
                                      timeout: options.timeoutMinutes.map { .seconds($0 * 60) },
                                      cancellable: true, onOutput: onOutput)
        run.disposition = command.disposition
        run.exitCode = command.status
        switch command.disposition {
        case .cancelled: run.summary = "Script stopped"
        case .timedOut: run.summary = "Script timed out"
        default: run.summary = command.status == 0 ? "Script completed" : "Script exited with code \(command.status)"
        }
        run.output = command.output
    }
}
