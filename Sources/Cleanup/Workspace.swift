import AppKit
import CleanupCore
import Foundation
import SwiftUI

@MainActor
@Observable
final class Workspace {
    enum Page: String, CaseIterable {
        case job = "Job", history = "History"
    }

    private let store = JobStore()
    @ObservationIgnored private var refreshToken = UUID()
    private var runner: URL {
        Bundle.main.executableURL!.deletingLastPathComponent().appending(path: "CleanupRunner")
    }

    var jobs: [Job] = []
    var draft: Job?
    var page = Page.job
    var records: [RunRecord] = []
    var selectedRun: UUID?
    var preview: ScanResult?
    var reviewedOptions: CleanupOptions?
    var progress: String?
    var error: String?
    var registered = false
    var notificationPermission = NotificationPermission.unavailable

    var savedJob: Job? { jobs.first { $0.id == draft?.id } }
    var hasChanges: Bool { draft != savedJob }

    func open() {
        do {
            jobs = try store.jobs()
            select(jobs.first)
            refreshNotificationPermission()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func select(_ job: Job?, runID: UUID? = nil) {
        refreshToken = UUID()
        draft = job
        reviewedOptions = nil
        records = []
        selectedRun = runID
        page = runID == nil ? .job : .history
        registered = false
        if let job, jobs.contains(where: { $0.id == job.id }) {
            refresh(id: job.id, checkRegistration: job.schedule.isActive)
        }
    }

    func showHistory(_ runID: UUID, for job: Job) {
        if draft?.id == job.id {
            selectedRun = runID
            page = .history
            refresh(id: job.id, checkRegistration: job.schedule.isActive)
        } else {
            select(job, runID: runID)
        }
    }

    func refresh(id: UUID, checkRegistration: Bool = false) {
        let store = store
        let runner = runner
        let token = UUID()
        refreshToken = token
        Task {
            do {
                let result = try await Task.detached {
                    let history = try store.history(id)
                    let isRegistered = checkRegistration ? store.scheduleIsRegistered(id, runner: runner) : nil
                    return (history, isRegistered)
                }.value
                guard draft?.id == id, refreshToken == token else { return }
                records = result.0
                if selectedRun == nil || !records.contains(where: { $0.id == selectedRun }) {
                    selectedRun = records.first?.id
                }
                if let isRegistered = result.1 { registered = isRegistered }
            } catch {
                if draft?.id == id, refreshToken == token { self.error = error.localizedDescription }
            }
        }
    }

    func needsReview(_ job: Job) -> Bool {
        guard job.kind == .cleanup, job.schedule.isActive, job.scheduledCleanupMode == .moveToTrash else { return false }
        let previouslyApproved = savedJob?.schedule.isActive == true && savedJob?.cleanup == job.cleanup
            && savedJob?.scheduledCleanupMode == .moveToTrash
        return !previouslyApproved && reviewedOptions != job.cleanup
    }

    func save() {
        guard let job = draft else { return }
        perform("Saving job…") { [store, runner] in
            guard !self.needsReview(job) else {
                throw CleanupError.message("Preview these folder rules before enabling the schedule.")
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
            self.jobs.removeAll { $0.id == job.id }
            self.select(self.jobs.first)
        }
    }

    func scan() {
        guard let job = draft else { return }
        perform("Scanning project folders…") {
            let result = try await Task.detached { try Scanner().scan(job.cleanup) }.value
            self.reviewedOptions = job.cleanup
            self.preview = result
        }
    }

    func review(_ historicalPreview: ScheduledPreview) {
        guard let job = draft else { return }
        guard job.cleanup == historicalPreview.options else {
            error = "The folder rules changed after this run. Use Preview Cleanup to scan with the current rules."
            return
        }
        reviewedOptions = job.cleanup
        preview = historicalPreview.result
    }

    func restore(runID: UUID, folderID: UUID) {
        guard let jobID = draft?.id else { return }
        perform("Restoring folder…") { [store] in
            let restore: @Sendable () throws -> RunRecord = {
                try JobRunner(store: store).restore(jobID: jobID, runID: runID, folderID: folderID)
            }
            let updated: RunRecord
            do {
                updated = try await Task.detached(operation: restore).value
            } catch CleanupError.trashAccessRequired(let path) {
                guard let folder = try self.selectTrashedFolder(path) else { return }
                let hasAccess = folder.startAccessingSecurityScopedResource()
                defer { if hasAccess { folder.stopAccessingSecurityScopedResource() } }
                updated = try await Task.detached(operation: restore).value
            }
            if let index = self.records.firstIndex(where: { $0.id == runID }) {
                self.records[index] = updated
            }
        }
    }

    private func selectTrashedFolder(_ path: String) throws -> URL? {
        let item = URL(fileURLWithPath: path)
        let panel = NSOpenPanel()
        panel.title = "Select the Folder in Trash"
        panel.message = "Select \(item.lastPathComponent) to let Cleanup restore that folder."
        panel.prompt = "Restore"
        panel.directoryURL = item.deletingLastPathComponent()
        panel.showsHiddenFiles = true
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let selected = panel.url else { return nil }
        guard canonicalPath(selected.path) == path else {
            throw CleanupError.message("Choose the exact folder recorded in Trash for this run.")
        }
        return selected
    }

    func refreshNotificationPermission() {
        Task { notificationPermission = await FailureNotification.permission() }
    }

    func requestNotificationPermission() {
        perform("Requesting notification permission…") {
            self.notificationPermission = try await FailureNotification.requestPermission()
        }
    }

    func run(preview: ScanResult? = nil) {
        guard let job = draft else { return }
        let wasEdited = hasChanges
        perform(job.kind == .cleanup ? "Moving folders to Trash…" : "Running script…") { [store, runner] in
            if wasEdited {
                guard !self.needsReview(job) else {
                    throw CleanupError.message("Preview these folder rules before enabling the schedule.")
                }
                let registered = try await Task.detached {
                    try store.save(job, runner: runner)
                    return job.schedule.isActive && store.scheduleIsRegistered(job.id, runner: runner)
                }.value
                self.updateSaved(job, registered: registered)
            }
            let result = try await Task.detached {
                let run = try JobRunner(store: store).run(job.id, trigger: .manual, preview: preview, expectedJob: job)
                return (run, try store.history(job.id))
            }.value
            self.records = result.1
            self.selectedRun = result.0?.id
            self.page = .history
            if let run = result.0 { try await FailureNotification(job: job, run: run)?.deliver() }
        }
    }

    private func perform(_ progress: String, action: @escaping () async throws -> Void) {
        guard self.progress == nil else { return }
        refreshToken = UUID()
        self.progress = progress
        Task {
            defer { self.progress = nil }
            do {
                try await action()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func updateSaved(_ job: Job, registered: Bool) {
        jobs.removeAll { $0.id == job.id }
        jobs.append(job)
        jobs.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        self.registered = registered
    }
}
