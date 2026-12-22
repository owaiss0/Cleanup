import AppKit
import CleanupCore
import Foundation
import SwiftUI

@MainActor
@Observable
final class Workspace {
    enum Page: String, CaseIterable {
        case job = "Job", history = "History", restore = "Restore"
    }

    private let store = JobStore()
    @ObservationIgnored private var refreshToken: UUID?
    @ObservationIgnored private var historyRevision: Date?
    @ObservationIgnored private var requestedRun: UUID?
    @ObservationIgnored private var missingRequestedRun = false
    @ObservationIgnored private var scriptTask: Task<RunRecord?, Error>?
    private var runner: URL {
        Bundle.main.executableURL!.deletingLastPathComponent().appending(path: "CleanupRunner")
    }

    var jobs: [Job] = []
    var archived: [Job] = []
    var jobIssues: [String] = []
    var historyIssues: [String] = []
    var draft: Job?
    var page = Page.job
    var records: [RunRecord] = []
    var selectedRun: UUID?
    var preview: ScanResult?
    var reviewedOptions: CleanupOptions?
    var progress: String?
    var error: String?
    var registered: Bool?
    var schedulesPaused = false
    var canStopScript = false
    var liveOutput = ""
    var notificationPermission = NotificationPermission.unavailable

    var savedJob: Job? { (jobs + archived).first { $0.id == draft?.id } }
    var isArchived: Bool { archived.contains { $0.id == draft?.id } }
    var hasChanges: Bool { draft != savedJob }
    var lastSuccessfulRun: RunRecord? { records.first { $0.exitCode == 0 && $0.finished != nil } }
    var recoveryCount: Int {
        records.reduce(0) { $0 + recoveryFolders($1).count }
    }

    func recoveryFolders(_ run: RunRecord) -> [TrashedFolder] {
        (run.trashedFolders ?? []).filter { $0.restoredAt == nil } + [run.pendingTrashFolder].compactMap { $0 }
    }

    func open() {
        do {
            try reloadCatalog()
            select(jobs.first ?? archived.first)
            refreshNotificationPermission()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func reloadCatalog() throws {
        let catalog = try store.catalog()
        jobs = catalog.jobs
        archived = catalog.archived
        jobIssues = catalog.issues
        schedulesPaused = store.schedulesPaused
    }

    func select(_ job: Job?, runID: UUID? = nil) {
        refreshToken = nil
        historyRevision = nil
        draft = job
        reviewedOptions = nil
        records = []
        historyIssues = []
        selectedRun = nil
        requestedRun = runID
        missingRequestedRun = false
        page = runID != nil || isArchived ? .history : .job
        registered = nil
        if let job = savedJob {
            refresh(id: job.id, checkRegistration: job.schedule.isActive && !isArchived, forceHistory: true)
        }
    }

    func showHistory(_ runID: UUID, for job: Job) {
        if draft?.id == job.id {
            requestedRun = runID
            missingRequestedRun = false
            selectedRun = nil
            page = .history
            refresh(id: job.id, checkRegistration: job.schedule.isActive && !isArchived,
                    forceHistory: true, supersede: true)
        } else {
            select(job, runID: runID)
        }
    }

    func refresh(id: UUID, checkRegistration: Bool = false, forceHistory: Bool = false, supersede: Bool = false) {
        guard refreshToken == nil || supersede else { return }
        let store = store
        let runner = runner
        let token = UUID()
        let previous = historyRevision
        let wasRunning = records.contains { $0.finished == nil }
        refreshToken = token
        Task {
            defer { if refreshToken == token { refreshToken = nil } }
            do {
                let result = try await Task.detached {
                    // Capture the revision before reading so a write during enumeration triggers another refresh.
                    let revision = store.historyRevision(id)
                    var history: JobHistory?
                    if forceHistory || wasRunning || previous != revision {
                        let snapshot = try store.historyDetails(id)
                        if try JobRunner(store: store).recoverInterruptedRuns(id, runs: snapshot.runs) {
                            history = try store.historyDetails(id)
                        } else {
                            history = snapshot
                        }
                    }
                    let isRegistered = checkRegistration ? store.scheduleIsRegistered(id, runner: runner) : nil
                    return (history, revision, isRegistered)
                }.value
                guard draft?.id == id, refreshToken == token else { return }
                if let history = result.0 {
                    historyRevision = result.1
                    applyHistory(history)
                }
                if let isRegistered = result.2 { registered = isRegistered }
            } catch {
                if draft?.id == id, refreshToken == token { self.error = error.localizedDescription }
            }
        }
    }

    private func applyHistory(_ history: JobHistory) {
        records = history.runs
        historyIssues = history.issues
        if let requestedRun {
            self.requestedRun = nil
            selectedRun = records.first { $0.id == requestedRun }?.id
            missingRequestedRun = selectedRun == nil
            if missingRequestedRun { error = "That run is no longer available in this job’s History." }
        } else if let selectedRun, !records.contains(where: { $0.id == selectedRun }) {
            self.selectedRun = nil
        } else if selectedRun == nil, !missingRequestedRun {
            selectedRun = records.first?.id
        }
    }

    func needsReview(_ job: Job) -> Bool {
        guard job.kind == .cleanup, job.schedule.isActive, job.scheduledCleanupMode == .moveToTrash else { return false }
        let previouslyApproved = !isArchived && savedJob?.schedule.isActive == true && savedJob?.cleanup == job.cleanup
            && savedJob?.scheduledCleanupMode == .moveToTrash
        return !previouslyApproved && reviewedOptions != job.cleanup
    }

    func save() {
        guard let job = draft else { return }
        perform("Saving job…") { [store, runner] in
            guard !self.needsReview(job) else {
                throw CleanupError.message("Finish a complete preview before enabling automatic cleanup.")
            }
            let registered = try await Task.detached {
                try store.save(job, runner: runner)
                return job.schedule.isActive && store.scheduleIsRegistered(job.id, runner: runner)
            }.value
            self.updateSaved(job, registered: registered)
        }
    }

    func remove() {
        guard let job = savedJob else { return }
        perform("Removing job…") { [store] in
            try await Task.detached { try store.delete(job.id) }.value
            try self.reloadCatalog()
            self.select(self.archived.first { $0.id == job.id } ?? self.jobs.first ?? self.archived.first)
        }
    }

    func setSchedulesPaused(_ pause: Bool) {
        perform(pause ? "Pausing schedules…" : "Resuming schedules…") { [store] in
            try await Task.detached { try store.setSchedulesPaused(pause) }.value
            self.schedulesPaused = pause
        }
    }

    func repairSchedules() {
        let active = jobs.filter { $0.schedule.isActive }
        perform("Repairing schedules…") { [store, runner] in
            let failures = await Task.detached {
                active.compactMap { job -> String? in
                    do { try store.save(job, runner: runner, forceRegistration: true); return nil }
                    catch { return "\(job.name): \(error.localizedDescription)" }
                }
            }.value
            if let job = self.savedJob, job.schedule.isActive && !self.isArchived {
                self.refresh(id: job.id, checkRegistration: true)
            }
            if !failures.isEmpty { self.error = failures.joined(separator: "\n") }
        }
    }

    func importJob(from url: URL) throws -> Job {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let job = try JSONDecoder().decode(Job.self, from: Data(contentsOf: url))
        return duplicate(job, named: job.name)
    }

    func duplicate(_ job: Job, named name: String? = nil) -> Job {
        var copy = job
        copy.id = UUID()
        copy.name = name ?? job.name + " Copy"
        copy.schedule.enabled = false
        return copy
    }

    func exportJob(_ job: Job, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(job).write(to: url, options: .atomic)
    }

    func showDiagnostics() {
        var messages = jobIssues + historyIssues
        if let jobID = draft?.id,
           let file = try? FileHandle(forReadingFrom: store.directory
                .appending(path: "Jobs/\(jobID)/runner.log")) {
            defer { try? file.close() }
            do {
                let length = try file.seekToEnd()
                try file.seek(toOffset: length > 16_384 ? length - 16_384 : 0)
                if let data = try file.read(upToCount: 16_384), !data.isEmpty {
                    messages.append(String(decoding: data, as: UTF8.self))
                }
            } catch {
                messages.append(error.localizedDescription)
            }
        }
        error = messages.isEmpty ? "There are no runner diagnostics for this job." : messages.joined(separator: "\n\n")
    }

    func scan() {
        guard let job = draft else { return }
        perform("Scanning project folders…") {
            let result = try await Task.detached { try Scanner().scan(job.cleanup) }.value
            self.reviewedOptions = result.isIncomplete ? nil : job.cleanup
            self.preview = result
        }
    }

    func review(_ historicalPreview: ScheduledPreview) {
        guard let job = draft, !isArchived else { return }
        guard job.cleanup == historicalPreview.options else {
            error = "The folder rules changed after this run. Use Preview Cleanup to scan with the current rules."
            return
        }
        guard historicalPreview.result.supportsCleanup else {
            error = "This preview predates the current safety checks. Use Preview Cleanup to scan again."
            return
        }
        reviewedOptions = historicalPreview.result.isIncomplete ? nil : job.cleanup
        preview = historicalPreview.result
    }

    func deleteHistory(_ ids: [UUID]) {
        guard let jobID = draft?.id, !ids.isEmpty else { return }
        perform("Deleting runs…") { [store] in
            defer { self.refresh(id: jobID, forceHistory: true) }
            try await Task.detached { try store.deleteRuns(ids, jobID: jobID) }.value
        }
    }

    func forgetRestore(runID: UUID, folderID: UUID) {
        guard let jobID = draft?.id else { return }
        perform("Removing Restore entry…") { [store] in
            try await Task.detached {
                try JobRunner(store: store).forgetRestore(jobID: jobID, runID: runID, folderID: folderID)
            }.value
            self.refresh(id: jobID, forceHistory: true)
        }
    }

    func restore(runID: UUID, folderID: UUID) {
        guard let jobID = draft?.id else { return }
        perform("Restoring folder…") {
            if let updated = try await self.restoreItem(jobID: jobID, runID: runID, folderID: folderID, allowPicker: true),
               let index = self.records.firstIndex(where: { $0.id == runID }) {
                self.records[index] = updated
            }
        }
    }

    func restoreAll() {
        guard let jobID = draft?.id else { return }
        let runs = records
        perform("Restoring folders…") {
            var results: [String] = []
            var restored = 0
            for run in runs {
                for folder in self.recoveryFolders(run) {
                    do {
                        _ = try await self.restoreItem(jobID: jobID, runID: run.id, folderID: folder.id,
                                                       allowPicker: false)
                        restored += 1
                        results.append("Restored \(folder.originalPath)")
                    } catch {
                        results.append("\(folder.originalPath): \(error.localizedDescription)")
                    }
                }
            }
            self.error = (["Restored \(restored) of \(results.count) folders."] + results).joined(separator: "\n")
            self.refresh(id: jobID, forceHistory: true)
        }
    }

    private func restoreItem(jobID: UUID, runID: UUID, folderID: UUID, allowPicker: Bool) async throws -> RunRecord? {
        let runner = JobRunner(store: store)
        do {
            return try await Task.detached { try runner.restore(jobID: jobID, runID: runID, folderID: folderID) }.value
        } catch CleanupError.trashAccessRequired(let path) where allowPicker {
            guard let folder = selectTrashedFolder(path) else { return nil }
            let access = folder.startAccessingSecurityScopedResource()
            defer { if access { folder.stopAccessingSecurityScopedResource() } }
            return try await Task.detached {
                try runner.restore(jobID: jobID, runID: runID, folderID: folderID, selectedTrashURL: folder)
            }.value
        }
    }

    private func selectTrashedFolder(_ path: String) -> URL? {
        let item = URL(fileURLWithPath: path)
        let panel = NSOpenPanel()
        panel.title = "Select the Folder in Trash"
        panel.message = "Select the folder that was moved from \(item.lastPathComponent)."
        panel.prompt = "Restore"
        panel.directoryURL = item.deletingLastPathComponent()
        panel.showsHiddenFiles = true
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.resolvesAliases = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    func refreshNotificationPermission() {
        Task { notificationPermission = await FailureNotification.permission() }
    }

    func requestNotificationPermission() {
        perform("Requesting notification permission…") {
            self.notificationPermission = try await FailureNotification.requestPermission()
        }
    }

    func stopScript() {
        scriptTask?.cancel()
        canStopScript = false
        progress = "Stopping script…"
    }

    func run(preview: ScanResult? = nil) {
        guard let job = draft, !isArchived else { return }
        let wasEdited = hasChanges
        perform(job.kind == .cleanup ? "Moving folders to Trash…" : "Running script…") { [self, store, runner] in
            if wasEdited {
                guard !self.needsReview(job) else {
                    throw CleanupError.message("Finish a complete preview before enabling automatic cleanup, or pause the schedule first.")
                }
                let registered = try await Task.detached {
                    try store.save(job, runner: runner)
                    return job.schedule.isActive && store.scheduleIsRegistered(job.id, runner: runner)
                }.value
                self.updateSaved(job, registered: registered)
            }
            self.liveOutput = ""
            let output: (@Sendable (String) -> Void)?
            if job.kind == .script {
                self.page = .history
                output = { [weak self] text in
                    Task { @MainActor [weak self] in
                        guard self?.scriptTask != nil else { return }
                        self?.liveOutput = text
                    }
                }
            } else {
                output = nil
            }
            let task = Task.detached {
                try JobRunner(store: store).run(job.id, trigger: .manual, preview: preview, expectedJob: job,
                                                onOutput: output)
            }
            if job.kind == .script {
                self.scriptTask = task
                self.canStopScript = true
            }
            defer {
                self.scriptTask = nil
                self.canStopScript = false
                self.liveOutput = ""
            }
            let run = try await task.value
            let history = try await Task.detached { try store.historyDetails(job.id) }.value
            self.applyHistory(history)
            self.selectedRun = run?.id
            self.page = .history
            if let run { try await FailureNotification(job: job, run: run)?.deliver() }
        }
    }

    private func perform(_ progress: String, action: @escaping () async throws -> Void) {
        guard self.progress == nil else { return }
        refreshToken = nil
        self.progress = progress
        Task {
            defer { self.progress = nil }
            do { try await action() }
            catch { self.error = error.localizedDescription }
        }
    }

    private func updateSaved(_ job: Job, registered: Bool) {
        jobs.removeAll { $0.id == job.id }
        jobs.append(job)
        jobs.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        self.registered = registered
    }
}
