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

    var savedJob: Job? { jobs.first { $0.id == draft?.id } }
    var hasChanges: Bool { draft != savedJob }

    func open() {
        do {
            jobs = try store.jobs()
            select(jobs.first)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func select(_ job: Job?) {
        draft = job
        reviewedOptions = nil
        records = []
        selectedRun = nil
        page = .job
        registered = false
        if let job, jobs.contains(where: { $0.id == job.id }) {
            refresh(id: job.id, checkRegistration: job.schedule.isActive)
        }
    }

    func refresh(id: UUID, checkRegistration: Bool = false) {
        let store = store
        let runner = runner
        Task {
            do {
                let result = try await Task.detached {
                    let history = try store.history(id)
                    let isRegistered = checkRegistration ? store.scheduleIsRegistered(id, runner: runner) : nil
                    return (history, isRegistered)
                }.value
                guard draft?.id == id else { return }
                records = result.0
                if selectedRun == nil || !records.contains(where: { $0.id == selectedRun }) {
                    selectedRun = records.first?.id
                }
                if let isRegistered = result.1 { registered = isRegistered }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func needsReview(_ job: Job) -> Bool {
        guard job.kind == .cleanup, job.schedule.isActive else { return false }
        let previouslyApproved = savedJob?.schedule.isActive == true && savedJob?.cleanup == job.cleanup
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
        }
    }

    private func perform(_ progress: String, action: @escaping () async throws -> Void) {
        guard self.progress == nil else { return }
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
