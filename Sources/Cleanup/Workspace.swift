import AppKit
import CleanupCore
import Foundation
import SwiftUI

@MainActor
@Observable
final class Workspace {
    private enum DraftOrigin {
        case quickScan
        case job(UUID)
    }

    enum Page: String, CaseIterable {
        case job = "Settings", history = "History", restore = "Restore"

        var icon: String {
            switch self {
            case .job: "slider.horizontal.3"
            case .history: "clock"
            case .restore: "arrow.uturn.backward"
            }
        }
    }

    struct Report: Identifiable {
        let id = UUID()
        let title: String
        let text: String
    }

    enum CancellableWork {
        case scan, cleanup, script

        var button: String {
            switch self {
            case .scan: "Cancel Scan"
            case .cleanup: "Cancel Cleanup"
            case .script: "Stop Script"
            }
        }
    }

    private let store: JobStore
    @ObservationIgnored private var refreshToken: UUID?
    @ObservationIgnored private var historyRevision: Date?
    @ObservationIgnored private var requestedRun: UUID?
    @ObservationIgnored private var missingRequestedRun = false
    @ObservationIgnored private var cancelTask: (() -> Void)?
    @ObservationIgnored private var draftBaseline: Job?
    @ObservationIgnored private var draftOrigin: DraftOrigin?
    @ObservationIgnored private var quickScanPreview: QuickScanPreview?
    private var runner: URL {
        let location = Bundle.main.executableURL?.deletingLastPathComponent() ?? Bundle.main.bundleURL
        return location.appending(path: "CleanupRunner")
    }

    var jobs: [Job] = []
    var archived: [Job] = []
    var jobIssues: [String] = []
    var historyIssues: [String] = []
    var historyError: String?
    var isLoadingHistory = false
    var draft: Job?
    private(set) var editorSession = UUID()
    var isQuickScan = false
    var quickScanRequest = QuickScanRequest()
    var page = Page.job
    var records: [RunRecord] = []
    var selectedRun: UUID?
    var historyReveal = UUID()
    var preview: ScanResult?
    var reviewedOptions: CleanupOptions?
    var progress: String?
    var error: String?
    var report: Report?
    var registered: Bool?
    var schedulesPaused = false
    var isRunningScript = false
    var cancellableWork: CancellableWork?
    var liveOutput = ""
    var notificationPermission = NotificationPermission.unavailable

    var savedJob: Job? { (jobs + archived).first { $0.id == draft?.id } }
    var isArchived: Bool { archived.contains { $0.id == draft?.id } }
    var activeHistoryID: UUID? { isQuickScan ? JobStore.quickScanHistoryID : savedJob?.id }
    var hasChanges: Bool { draft != savedJob }
    var hasEditsToDiscard: Bool { hasChanges && draft != draftBaseline }
    var lastSuccessfulRun: RunRecord? { records.first { $0.exitCode == 0 && $0.finished != nil } }
    var recoveryCount: Int {
        records.reduce(0) { $0 + recoveryFolders($1).count }
    }

    init(store: JobStore = JobStore()) {
        self.store = store
    }

    func draftBinding(for snapshot: Job) -> Binding<Job> {
        let session = editorSession
        return Binding(get: {
            guard self.editorSession == session, let current = self.draft, current.id == snapshot.id else {
                return snapshot
            }
            return current
        }, set: { updated in
            // SwiftUI can read or write an editor while its removal animation finishes.
            guard self.editorSession == session, self.draft?.id == snapshot.id, updated.id == snapshot.id else { return }
            self.draft = updated
        })
    }

    func recoveryFolders(_ run: RunRecord) -> [TrashedFolder] {
        (run.trashedFolders ?? []).filter { $0.restoredAt == nil } + [run.pendingTrashFolder].compactMap { $0 }
    }

    func open() {
        do {
            try reloadCatalog()
            if let first = jobs.first ?? archived.first { select(first) }
            else { selectQuickScan() }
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
        let saved = (jobs + archived).contains { $0.id == job?.id }
        if saved || job == nil {
            draftOrigin = nil
        } else if let previous = savedJob {
            draftOrigin = .job(previous.id)
        } else if isQuickScan || draftOrigin == nil {
            draftOrigin = .quickScan
        }
        isQuickScan = false
        draft = job
        draftBaseline = job
        resetHistory(runID: runID)
    }

    func selectQuickScan() {
        isQuickScan = true
        draft = nil
        draftBaseline = nil
        draftOrigin = nil
        resetHistory(runID: nil)
    }

    func cancelEdits() {
        if let job = savedJob {
            select(job)
        } else if case .job(let id) = draftOrigin,
                  let origin = (jobs + archived).first(where: { $0.id == id }) {
            select(origin)
        } else {
            selectQuickScan()
        }
    }

    private func resetHistory(runID: UUID?) {
        editorSession = UUID()
        refreshToken = nil
        historyRevision = nil
        reviewedOptions = nil
        records = []
        historyIssues = []
        historyError = nil
        selectedRun = nil
        requestedRun = runID
        missingRequestedRun = false
        page = runID != nil || isArchived ? .history : .job
        registered = nil
        isLoadingHistory = activeHistoryID != nil
        refreshSelection(force: true)
    }

    func refreshSelection(force: Bool = false) {
        if let id = activeHistoryID {
            refresh(id: id, checkRegistration: savedJob?.schedule.isActive == true && !isArchived,
                    forceHistory: force, supersede: force)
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
        let needsHistory = forceHistory || requestedRun != nil || isLoadingHistory || historyError != nil
        refreshToken = token
        Task {
            defer { if refreshToken == token { refreshToken = nil } }
            do {
                let result = try await Task.detached {
                    // Capture the revision before reading so a write during enumeration triggers another refresh.
                    let revision = store.historyRevision(id)
                    var history: JobHistory?
                    if needsHistory || wasRunning || previous != revision {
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
                guard activeHistoryID == id, refreshToken == token else { return }
                if let history = result.0 {
                    historyRevision = result.1
                    applyHistory(history)
                }
                if let isRegistered = result.2 { registered = isRegistered }
            } catch {
                if activeHistoryID == id, refreshToken == token {
                    isLoadingHistory = false
                    historyError = error.localizedDescription
                }
            }
        }
    }

    private func applyHistory(_ history: JobHistory) {
        records = history.runs
        historyIssues = history.issues
        historyError = nil
        isLoadingHistory = false
        if let requestedRun {
            self.requestedRun = nil
            selectedRun = records.first { $0.id == requestedRun }?.id
            historyReveal = UUID()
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
            if let next = self.archived.first(where: { $0.id == job.id }) ?? self.jobs.first ?? self.archived.first {
                self.select(next)
            } else {
                self.selectQuickScan()
            }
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
        report = Report(title: isQuickScan ? "History Diagnostics" : "Runner Diagnostics",
                        text: messages.isEmpty ? "There are no runner diagnostics for this job."
                            : messages.joined(separator: "\n\n"))
    }

    func scan() {
        guard let job = draft else { return }
        perform("Scanning project folders…") {
            let result = try await self.runCancellable(.scan) { try Scanner().scan(job.cleanup) }
            self.reviewedOptions = result.isIncomplete ? nil : job.cleanup
            self.preview = result
        }
    }

    func scanQuickly() {
        let request = quickScanRequest
        let progress: String
        switch request.scope {
        case .thisMac: progress = "Scanning this Mac…"
        case .selectedFolders: progress = "Scanning selected folders…"
        case .toolCaches: progress = "Scanning tool caches…"
        }
        perform(progress) {
            let scanned = try await self.runCancellable(.scan) { try request.scan() }
            self.quickScanPreview = scanned
            self.preview = scanned.result
        }
    }

    func closePreview() {
        preview = nil
        quickScanPreview = nil
    }

    func cleanPreview(_ selected: ScanResult) {
        guard let quickScanPreview else {
            run(preview: selected)
            return
        }
        let paths = Set(selected.candidates.map(\.path))
        perform("Moving folders to Trash…") { [store] in
            let run = try await self.runCancellable(.cleanup) {
                try JobRunner(store: store).runQuickCleanup(quickScanPreview, selectedPaths: paths)
            }
            try await self.showCompletedRun(run, historyID: JobStore.quickScanHistoryID)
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
        guard let jobID = activeHistoryID, !ids.isEmpty else { return }
        perform("Deleting runs…") { [store] in
            defer { self.refresh(id: jobID, forceHistory: true) }
            try await Task.detached { try store.deleteRuns(ids, jobID: jobID) }.value
        }
    }

    func forgetRestore(runID: UUID, folderID: UUID) {
        guard let jobID = activeHistoryID else { return }
        perform("Removing Restore entry…") { [store] in
            try await Task.detached {
                try JobRunner(store: store).forgetRestore(jobID: jobID, runID: runID, folderID: folderID)
            }.value
            self.refresh(id: jobID, forceHistory: true)
        }
    }

    func restore(runID: UUID, folderID: UUID) {
        guard let jobID = activeHistoryID else { return }
        perform("Restoring folder…") {
            if let updated = try await self.restoreItem(jobID: jobID, runID: runID, folderID: folderID, allowPicker: true),
               let index = self.records.firstIndex(where: { $0.id == runID }) {
                self.records[index] = updated
            }
        }
    }

    func restoreAll() {
        guard let jobID = activeHistoryID else { return }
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
            self.report = Report(title: "Restore Results",
                                 text: (["Restored \(restored) of \(results.count) folders."] + results).joined(separator: "\n"))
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

    func cancelWork() {
        guard let cancelTask else { return }
        cancelTask()
        cancellableWork = nil
        progress = isRunningScript ? "Stopping script…" : "Cancelling…"
    }

    private func runCancellable<Value: Sendable>(_ work: CancellableWork,
                                                  operation: @escaping @Sendable () throws -> Value) async throws -> Value {
        let task = Task.detached(operation: operation)
        cancelTask = { task.cancel() }
        cancellableWork = work
        defer {
            cancelTask = nil
            cancellableWork = nil
        }
        let result = try await task.value
        if work == .scan && task.isCancelled { throw CancellationError() }
        return result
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
                self.isRunningScript = true
                output = { [weak self] text in
                    Task { @MainActor [weak self] in
                        guard self?.isRunningScript == true else { return }
                        self?.liveOutput = text
                    }
                }
            } else {
                output = nil
            }
            defer {
                self.isRunningScript = false
                self.liveOutput = ""
            }
            let run = try await self.runCancellable(job.kind == .script ? .script : .cleanup) {
                try JobRunner(store: store).run(job.id, trigger: .manual, preview: preview,
                                                expectedJob: job, onOutput: output)
            }
            try await self.showCompletedRun(run, historyID: job.id)
            if let run { try await FailureNotification(job: job, run: run)?.deliver() }
        }
    }

    private func showCompletedRun(_ run: RunRecord?, historyID: UUID) async throws {
        let store = store
        let history = try await Task.detached { try store.historyDetails(historyID) }.value
        applyHistory(history)
        selectedRun = run?.id
        historyReveal = UUID()
        page = .history
    }

    private func perform(_ progress: String, action: @escaping () async throws -> Void) {
        guard self.progress == nil else { return }
        refreshToken = nil
        self.progress = progress
        Task {
            defer { self.progress = nil }
            do { try await action() }
            catch is CancellationError {}
            catch { self.error = error.localizedDescription }
        }
    }

    private func updateSaved(_ job: Job, registered: Bool) {
        jobs.removeAll { $0.id == job.id }
        jobs.append(job)
        jobs.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        draftBaseline = job
        draftOrigin = nil
        self.registered = registered
    }
}
