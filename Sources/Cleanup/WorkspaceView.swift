import AppKit
import CleanupCore
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceView: View {
    @ObservedObject var appDelegate: CleanupAppDelegate
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    @ViewState private var workspace = Workspace()
    @ViewState private var pendingSelection: Job?
    @ViewState private var pendingRun: UUID?
    @ViewState private var loaded = false
    @ViewState private var confirmingDiscard = false
    @ViewState private var confirmingDelete = false
    @ViewState private var managingHistory = false
    @ViewState private var pendingForget: (UUID, UUID)?
    @ViewState private var confirmingForget = false

    var body: some View {
        HSplitView {
            sidebar
                .frame(minWidth: 208, idealWidth: 233, maxWidth: 290)
            detail
                .frame(minWidth: 575, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Palette.backdrop)
        .task {
            let action = openWindow
            appDelegate.showMainWindow = { action(id: "main") }
            workspace.open()
            loaded = true
            openNotificationHistory()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { break }
                if let job = workspace.savedJob, workspace.progress == nil {
                    workspace.refresh(id: job.id, checkRegistration: job.schedule.isActive && !workspace.isArchived)
                }
            }
        }
        .onChange(of: appDelegate.notificationDestination) { _, _ in openNotificationHistory() }
        .onChange(of: workspace.progress) { _, progress in
            if progress == nil { openNotificationHistory() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { workspace.refreshNotificationPermission() }
        }
        .alert("Cleanup", isPresented: Binding(get: { workspace.error != nil }, set: { if !$0 { workspace.error = nil } })) {
            Button("OK", role: .cancel) { workspace.error = nil }
        } message: {
            Text(workspace.error ?? "")
        }
        .confirmationDialog("Discard unsaved changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive) { workspace.select(pendingSelection, runID: pendingRun) }
            Button("Keep Editing", role: .cancel) {}
        }
        .confirmationDialog("Remove this job?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Remove Job", role: .destructive) { workspace.remove() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Jobs with unfinished runs or folders awaiting Restore are archived. Otherwise the job and its History are deleted.")
        }
        .confirmationDialog("Remove this Restore entry?", isPresented: $confirmingForget, titleVisibility: .visible) {
            Button("Forget Entry", role: .destructive) {
                if let (run, folder) = pendingForget { workspace.forgetRestore(runID: run, folderID: folder) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes Cleanup’s recovery information for the folder. It does not move or empty anything in Trash.")
        }
        .sheet(isPresented: Binding(get: { workspace.preview != nil }, set: { if !$0 { workspace.preview = nil } })) {
            if let result = workspace.preview {
                PreviewView(result: result, onClose: { workspace.preview = nil }) {
                    workspace.preview = nil
                    workspace.run(preview: $0)
                }
                .tint(Palette.accent)
            }
        }
        .sheet(isPresented: $managingHistory) {
            HistoryDeletionView(runs: workspace.records, onDelete: workspace.deleteHistory)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("Jobs").font(.title3.weight(.semibold))
                Spacer()
                Menu {
                    newJobButtons
                    Button("Import Job…", action: importJob)
                } label: {
                    Image(systemName: "plus").font(.body.weight(.medium))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Add Job")
                .help("Add a job")
            }
            .padding(.horizontal, 10)

            if workspace.schedulesPaused {
                Label("Schedules paused", systemImage: "pause.circle")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
            }
            if !workspace.jobIssues.isEmpty {
                Button(action: workspace.showDiagnostics) {
                    Label("\(workspace.jobIssues.count) job files need attention", systemImage: "exclamationmark.triangle")
                }
                .font(.caption)
                .padding(.horizontal, 10)
            }
            ScrollView {
                VStack(spacing: 5) {
                    ForEach(sidebarJobs) { job in
                        jobRow(job, status: workspace.jobs.contains(where: { $0.id == job.id }) ? timing(job) : "Unsaved")
                    }
                    if !workspace.archived.isEmpty {
                        Text("Archived")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 10)
                            .padding(.horizontal, 8)
                        ForEach(workspace.archived) { job in
                            jobRow(job, status: "Saved for recovery")
                        }
                    }
                }
            }
            Menu {
                Button(workspace.schedulesPaused ? "Resume Schedules" : "Pause All Schedules") {
                    workspace.setSchedulesPaused(!workspace.schedulesPaused)
                }
                Button("Repair All Schedules", action: workspace.repairSchedules)
                    .disabled(!workspace.jobs.contains { $0.schedule.isActive })
            } label: {
                Label("Schedules", systemImage: "calendar")
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
        }
        .padding(.top, 19)
        .padding(.horizontal, 11)
        .background(.quaternary.opacity(0.32))
        .disabled(workspace.progress != nil)
        .accessibilityLabel("Jobs")
    }

    private func jobRow(_ job: Job, status: String) -> some View {
        let selected = workspace.draft?.id == job.id
        return Button { navigate(to: job) } label: {
            HStack(spacing: 9) {
                JobIcon(kind: job.kind, size: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(job.name.isEmpty ? job.kind.title : job.name)
                        .font(.callout.weight(.semibold)).lineLimit(1)
                    Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Palette.accent.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var sidebarJobs: [Job] {
        if let draft = workspace.draft, workspace.savedJob == nil { return workspace.jobs + [draft] }
        return workspace.jobs
    }

    @ViewBuilder private var newJobButtons: some View {
        ForEach(JobKind.allCases) { kind in
            Button { navigate(to: Job(kind: kind)) } label: { Label(kind.title, systemImage: kind.icon) }
        }
    }

    @ViewBuilder private var detail: some View {
        if let job = workspace.draft {
            VStack(spacing: 0) {
                header(job)
                Divider()
                if workspace.canStopScript || workspace.progress == "Stopping script…" {
                    liveScriptView
                } else if workspace.page == .job {
                    ScrollView {
                        if let binding = Binding($workspace.draft) {
                            JobEditor(job: binding, needsReview: workspace.needsReview(job),
                                      notificationPermission: workspace.notificationPermission,
                                      onRequestNotifications: workspace.requestNotificationPermission)
                                .frame(maxWidth: 820)
                                .padding(24)
                                .frame(maxWidth: .infinity)
                                .id(job.id)
                        }
                    }
                    .disabled(workspace.progress != nil)
                } else if workspace.page == .history {
                    VStack(spacing: 0) {
                        historyToolbar
                        Divider()
                        HistoryView(records: workspace.records, selection: $workspace.selectedRun,
                                    onReview: workspace.review, onRestore: workspace.restore,
                                    allowReview: !workspace.isArchived)
                            .id(job.id)
                    }
                    .disabled(workspace.progress != nil)
                } else {
                    RecoveryView(records: workspace.records, folders: workspace.recoveryFolders, onRestore: workspace.restore,
                                 onRestoreAll: workspace.restoreAll) { run, folder in
                        pendingForget = (run, folder)
                        confirmingForget = true
                    }
                    .disabled(workspace.progress != nil)
                }
                Divider()
                actionBar(job)
            }
        } else {
            VStack(spacing: 15) {
                JobIcon(kind: .cleanup, size: 74)
                Text("Create your first job")
                    .font(.system(size: 30, weight: .semibold))
                Text("Clean generated project folders or run a shell script.\nRun jobs on demand or give them a schedule.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(4)
                HStack(spacing: 10) {
                    Button { navigate(to: Job(kind: .cleanup)) } label: {
                        Label("New Folder Cleanup", systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)
                    Button { navigate(to: Job(kind: .script)) } label: {
                        Label("New Script", systemImage: "terminal")
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.large)
                .padding(.top, 5)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var liveScriptView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Live Output").font(.headline)
            ScrollView([.vertical, .horizontal]) {
                Text(workspace.liveOutput.isEmpty ? "Waiting for output…" : workspace.liveOutput)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var historyToolbar: some View {
        HStack {
            if let success = workspace.lastSuccessfulRun?.finished {
                Text("Last success \(success.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !workspace.historyIssues.isEmpty {
                Button("Unreadable Run Files", action: workspace.showDiagnostics)
            }
            Button("Manage History…") { managingHistory = true }
                .disabled(workspace.records.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func header(_ job: Job) -> some View {
        HStack(spacing: 13) {
            JobIcon(kind: job.kind, size: 46)
            VStack(alignment: .leading, spacing: 4) {
                Text(job.name.isEmpty ? job.kind.title : job.name)
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                Text(headerStatus(job))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 18)
            Picker("View", selection: $workspace.page) {
                ForEach(workspace.isArchived ? [.history, .restore] : Workspace.Page.allCases, id: \.self) { page in
                    Text(page.rawValue).tag(page)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 210)
            Menu {
                Button("Duplicate Job") { navigate(to: workspace.duplicate(job)) }
                Button("Export Job…") { exportJob(job) }
                Button("Runner Diagnostics", action: workspace.showDiagnostics)
                    .disabled(workspace.savedJob == nil)
                Divider()
                Button("Remove Job", role: .destructive) { confirmingDelete = true }
                    .disabled(workspace.savedJob == nil)
            } label: {
                Image(systemName: "ellipsis.circle").font(.body.weight(.medium))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Job Actions")
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .disabled(workspace.progress != nil)
    }

    private func actionBar(_ job: Job) -> some View {
        HStack(spacing: 10) {
            if let progress = workspace.progress {
                ProgressView().controlSize(.small)
                Text(progress).foregroundStyle(.secondary)
            } else if workspace.hasChanges {
                Text("Unsaved changes").foregroundStyle(.secondary)
            }
            Spacer()
            if workspace.canStopScript {
                Button("Stop Script", role: .destructive, action: workspace.stopScript)
            }
            if !workspace.isArchived && workspace.progress == nil {
                Button("Save Job", action: workspace.save)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled((!workspace.hasChanges && !needsRepair) || workspace.needsReview(job))
                if job.kind == .cleanup {
                    Button { workspace.scan() } label: { Label("Preview Cleanup", systemImage: "magnifyingglass") }
                        .buttonStyle(.borderedProminent)
                        .disabled(job.cleanup.roots.isEmpty || !job.cleanup.hasTargets)
                } else {
                    Button { workspace.run() } label: {
                        Label(workspace.hasChanges ? "Save & Run" : "Run Now", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(job.script.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .disabled(workspace.progress != nil && !workspace.canStopScript)
    }

    private var needsRepair: Bool {
        !workspace.isArchived && workspace.savedJob?.schedule.isActive == true && workspace.registered == false
    }

    private func timing(_ job: Job) -> String {
        if job.schedule.frequency == .manual { return "Manual" }
        return job.schedule.enabled ? job.schedule.frequency.title : "Paused"
    }

    private func headerStatus(_ job: Job) -> String {
        guard let saved = workspace.savedJob else { return job.kind.title }
        if workspace.isArchived { return "Archived · History and Restore available" }
        if workspace.schedulesPaused && saved.schedule.isActive { return "All schedules paused" }
        if needsRepair { return "Schedule unavailable · Save Job to retry" }
        if saved.schedule.isActive && saved.schedule.frequency == .interval {
            return "Every \(saved.schedule.repeatMinutes) minutes"
        }
        if let next = saved.schedule.nextDate() {
            if saved.kind == .cleanup && saved.scheduledCleanupMode == .preview {
                return "Next preview \(next.formatted(date: .abbreviated, time: .shortened))"
            }
            return "Next run \(next.formatted(date: .abbreviated, time: .shortened))"
        }
        return saved.schedule.frequency == .manual ? "Runs on demand" : "Schedule paused"
    }

    private func navigate(to job: Job) {
        if workspace.draft?.id == job.id { return }
        if workspace.hasChanges {
            pendingSelection = job
            pendingRun = nil
            confirmingDiscard = true
        } else {
            workspace.select(job)
        }
    }

    private func importJob() {
        let panel = NSOpenPanel()
        panel.title = "Import Cleanup Job"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { navigate(to: try workspace.importJob(from: url)) }
        catch { workspace.error = error.localizedDescription }
    }

    private func exportJob(_ job: Job) {
        let panel = NSSavePanel()
        panel.title = "Export Cleanup Job"
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = (job.name.isEmpty ? "Cleanup Job" : job.name.replacingOccurrences(of: "/", with: "-")) + ".json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try workspace.exportJob(job, to: url) }
        catch { workspace.error = error.localizedDescription }
    }

    private func openNotificationHistory() {
        guard loaded, workspace.progress == nil, let destination = appDelegate.notificationDestination else { return }
        appDelegate.notificationDestination = nil
        guard let job = (workspace.jobs + workspace.archived).first(where: { $0.id == destination.jobID }) else {
            workspace.error = "This job is no longer in Cleanup."
            return
        }
        if workspace.draft?.id != job.id && workspace.hasChanges {
            pendingSelection = job
            pendingRun = destination.runID
            confirmingDiscard = true
        } else {
            workspace.showHistory(destination.runID, for: job)
        }
    }
}
