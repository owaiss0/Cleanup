import CleanupCore
import SwiftUI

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
                    workspace.refresh(id: job.id, checkRegistration: job.schedule.isActive)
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
        .confirmationDialog("Remove this job and its run history?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Remove Job", role: .destructive) { workspace.remove() }
            Button("Cancel", role: .cancel) {}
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
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("Jobs").font(.title3.weight(.semibold))
                Spacer()
                Menu {
                    newJobButtons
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

            ScrollView {
                VStack(spacing: 5) {
                    ForEach(sidebarJobs) { job in
                        let selected = workspace.draft?.id == job.id
                        Button { navigate(to: job) } label: {
                            HStack(spacing: 9) {
                                JobIcon(kind: job.kind, size: 30)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(job.name.isEmpty ? job.kind.title : job.name)
                                        .font(.callout.weight(.semibold))
                                        .lineLimit(1)
                                    Text(workspace.jobs.contains(where: { $0.id == job.id }) ? timing(job) : "Unsaved")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 7)
                            .padding(.horizontal, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(selected ? Palette.accent.opacity(0.15) : .clear,
                                        in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
        .padding(.top, 19)
        .padding(.horizontal, 11)
        .background(.quaternary.opacity(0.32))
        .disabled(workspace.progress != nil)
        .accessibilityLabel("Jobs")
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
                if workspace.page == .job {
                    ScrollView {
                        if let binding = Binding($workspace.draft) {
                            JobEditor(job: binding, needsReview: workspace.needsReview(job),
                                      notificationPermission: workspace.notificationPermission,
                                      onRequestNotifications: workspace.requestNotificationPermission)
                                .frame(maxWidth: 820)
                                .padding(24)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .disabled(workspace.progress != nil)
                } else {
                    HistoryView(records: workspace.records, selection: $workspace.selectedRun, onReview: workspace.review) {
                        workspace.restore(runID: $0, folderID: $1)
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
                ForEach(Workspace.Page.allCases, id: \.self) { page in Text(page.rawValue).tag(page) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 156)
            Menu {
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
            Button("Save Job", action: workspace.save)
                .keyboardShortcut("s", modifiers: .command)
                .disabled((!workspace.hasChanges && !needsRepair) || workspace.needsReview(job))
            if job.kind == .cleanup {
                Button { workspace.scan() } label: { Label("Preview Cleanup", systemImage: "magnifyingglass") }
                    .buttonStyle(.borderedProminent)
                    .disabled(job.cleanup.roots.isEmpty || (!job.cleanup.includeNodeModules && job.cleanup.outFolders.isEmpty))
            } else {
                Button { workspace.run() } label: { Label("Run Now", systemImage: "play.fill") }
                    .buttonStyle(.borderedProminent)
                    .disabled(job.script.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .disabled(workspace.progress != nil)
    }

    private var needsRepair: Bool {
        workspace.savedJob?.schedule.isActive == true && !workspace.registered
    }

    private func timing(_ job: Job) -> String {
        if job.schedule.frequency == .manual { return "Manual" }
        return job.schedule.enabled ? job.schedule.frequency.title : "Paused"
    }

    private func headerStatus(_ job: Job) -> String {
        guard let saved = workspace.savedJob else { return job.kind.title }
        if needsRepair { return "Schedule unavailable · Save Job to retry" }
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

    private func openNotificationHistory() {
        guard loaded, workspace.progress == nil, let destination = appDelegate.notificationDestination else { return }
        appDelegate.notificationDestination = nil
        guard let job = workspace.jobs.first(where: { $0.id == destination.jobID }) else {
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
