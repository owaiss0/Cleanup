import AppKit
import CleanupCore
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceView: View {
    private enum Sheet: String, Identifiable {
        case preview, manageHistory, report, discard
        var id: Self { self }
    }

    private enum Destination {
        case job(Job, runID: UUID? = nil)
        case quickScan
        case cancelEdits
    }

    private enum Confirmation {
        case remove(jobID: UUID)
        case forget(jobID: UUID, runID: UUID, folderID: UUID)

        var title: String {
            switch self {
            case .remove: "Remove this job?"
            case .forget: "Forget this Restore entry?"
            }
        }

        var button: String {
            switch self {
            case .remove: "Remove Job"
            case .forget: "Forget Entry"
            }
        }

        var message: String {
            switch self {
            case .remove: "Jobs with unfinished runs or folders awaiting Restore will be archived. Other jobs are deleted with their History."
            case .forget: "Cleanup will remove the recovery information for this folder. The folder stays where it is."
            }
        }
    }

    @ObservedObject var appDelegate: CleanupAppDelegate
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    @ViewState private var workspace = Workspace()
    @ViewState private var loaded = false
    @ViewState private var sheet: Sheet?
    @ViewState private var dismissingSheet = false
    @ViewState private var confirmation: Confirmation?
    @ViewState private var pendingDestination: Destination?
    @ViewState private var jobQuery = ""
    @ViewState private var hoveredCreation: JobKind?

    var body: some View {
        HSplitView {
            sidebar
                .frame(minWidth: 210, idealWidth: 235, maxWidth: 300)
            detail
                .frame(minWidth: 565, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Palette.backdrop)
        .task {
            let action = openWindow
            appDelegate.showMainWindow = { action(id: "main") }
            if !loaded {
                workspace.open()
                loaded = true
            }
            presentPendingWork()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { break }
                if workspace.progress == nil { workspace.refreshSelection() }
                presentPendingWork()
            }
        }
        .onChange(of: appDelegate.notificationDestination) { _, _ in presentPendingWork() }
        .onChange(of: workspace.progress == nil) { _, _ in presentPendingWork() }
        .onChange(of: workspace.preview != nil) { _, _ in presentPendingWork() }
        .onChange(of: workspace.report?.id) { _, _ in presentPendingWork() }
        .onChange(of: workspace.error == nil) { _, _ in presentPendingWork() }
        .onChange(of: confirmation == nil) { _, _ in presentPendingWork() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { workspace.refreshNotificationPermission() }
        }
        .alert("Cleanup", isPresented: Binding(get: { workspace.error != nil }, set: { if !$0 { workspace.error = nil } })) {
            Button("OK", role: .cancel) { workspace.error = nil }
        } message: {
            Text(workspace.error ?? "")
        }
        .confirmationDialog(confirmation?.title ?? "", isPresented: Binding(get: { confirmation != nil }, set: {
            if !$0 { confirmation = nil }
        }), titleVisibility: .visible, presenting: confirmation) { request in
            Button(request.button, role: .destructive) { confirm(request) }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text(request.message)
        }
        .sheet(item: Binding(get: { sheet }, set: { value in
            if value == nil { closeSheet() } else { sheet = value }
        }), onDismiss: {
            dismissingSheet = false
            presentPendingWork()
        }) { presented in
            switch presented {
            case .preview:
                if let result = workspace.preview {
                    PreviewView(result: result, quickScan: workspace.isQuickScan, onClose: closeSheet) {
                        workspace.cleanPreview($0)
                        closeSheet()
                    }
                    .tint(Palette.accent)
                }
            case .manageHistory:
                HistoryDeletionView(runs: workspace.records, onDelete: workspace.deleteHistory)
            case .report:
                if let report = workspace.report {
                    WorkspaceReportView(report: report)
                }
            case .discard:
                discardSheet
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { requestNavigation(.quickScan) } label: {
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(Palette.accent)
                        .frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Quick Scan").font(.callout.weight(.semibold))
                        Text("One-off cleanup").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(7)
                .background(workspace.isQuickScan ? Palette.accent.opacity(0.17) : .clear,
                            in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(workspace.isQuickScan ? .isSelected : [])
            Divider()
            HStack(spacing: 10) {
                Text("Jobs").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: importJob) {
                    Image(systemName: "square.and.arrow.down").frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Import Job")
                .help("Import a saved job")
            }
            .padding(.horizontal, 6)
            VStack(spacing: 1) {
                createJobButton(.cleanup)
                Divider().padding(.leading, 35).padding(.trailing, 8)
                createJobButton(.script)
            }
            .padding(3)
            .background(Palette.backdrop, in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.border.opacity(0.5))
                    .allowsHitTesting(false)
            }

            if workspace.jobs.count + workspace.archived.count >= 5 || !jobQuery.isEmpty {
                WorkspaceSearchField(prompt: "Search jobs", text: $jobQuery)
                    .padding(.horizontal, 3)
            }

            if workspace.schedulesPaused {
                Label("Schedules paused", systemImage: "pause.circle")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Palette.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
            }
            if !workspace.jobIssues.isEmpty {
                Button(action: workspace.showDiagnostics) {
                    Label("\(workspace.jobIssues.count) job files need attention", systemImage: "exclamationmark.triangle")
                }
                .font(.caption)
                .padding(.horizontal, 10)
            }
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(sidebarJobs) { job in
                        jobRow(job, status: workspace.jobs.contains(where: { $0.id == job.id }) ? timing(job) : "Unsaved")
                    }
                    if !sidebarArchived.isEmpty {
                        Text("Archived")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 10)
                            .padding(.horizontal, 8)
                        ForEach(sidebarArchived) { job in
                            jobRow(job, status: "Saved for recovery")
                        }
                    }
                    if sidebarJobs.isEmpty && sidebarArchived.isEmpty && !jobQuery.isEmpty {
                        Text("No jobs match your search.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                }
            }
            Divider()
            Menu {
                Button(workspace.schedulesPaused ? "Resume Schedules" : "Pause All Schedules") {
                    workspace.setSchedulesPaused(!workspace.schedulesPaused)
                }
                Button("Repair All Schedules", action: workspace.repairSchedules)
                    .disabled(!workspace.jobs.contains { $0.schedule.isActive })
            } label: {
                Label(workspace.schedulesPaused ? "Schedules Paused" : "Schedules", systemImage: "calendar")
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 12)
        }
        .padding(.top, 14)
        .padding(.horizontal, 11)
        .background(Palette.surface)
        .disabled(workspace.progress != nil)
        .accessibilityLabel("Jobs")
    }

    private func createJobButton(_ kind: JobKind) -> some View {
        let color = kind == .cleanup ? Palette.accent : Color.blue
        return Button { navigate(to: Job(kind: kind)) } label: {
            HStack(spacing: 8) {
                Image(systemName: kind == .cleanup ? "folder.badge.plus" : "terminal")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(color)
                    .frame(width: 24, height: 24)
                    .background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityHidden(true)
                Text(kind == .cleanup ? "New Cleanup Job" : "New Script Job")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(hoveredCreation == kind ? color.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hoveredCreation = kind }
            else if hoveredCreation == kind { hoveredCreation = nil }
        }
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
            .background(selected ? Palette.accent.opacity(0.17) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(job.name)
    }

    private var sidebarJobs: [Job] {
        let jobs = workspace.jobs.filter(matchesJobSearch)
        if let draft = workspace.draft, workspace.savedJob == nil { return jobs + [draft] }
        return jobs
    }

    private var sidebarArchived: [Job] { workspace.archived.filter(matchesJobSearch) }

    private func matchesJobSearch(_ job: Job) -> Bool {
        let query = jobQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || job.name.localizedCaseInsensitiveContains(query)
            || job.kind.title.localizedCaseInsensitiveContains(query)
    }

    @ViewBuilder private var detail: some View {
        if workspace.isQuickScan {
            quickScanDetail
        } else if let job = workspace.draft {
            VStack(spacing: 0) {
                header(job)
                Divider()
                if workspace.isRunningScript {
                    liveScriptView
                } else if workspace.page == .job {
                    ScrollView {
                        JobEditor(job: workspace.draftBinding(for: job), needsReview: workspace.needsReview(job),
                                  notificationPermission: workspace.notificationPermission,
                                  onRequestNotifications: workspace.requestNotificationPermission)
                            .frame(maxWidth: 820)
                            .padding(24)
                            .frame(maxWidth: .infinity)
                            .id(workspace.editorSession)
                    }
                    .disabled(workspace.progress != nil)
                } else if workspace.page == .history {
                    historyPane(id: job.id, allowReview: !workspace.isArchived)
                } else {
                    restorePane(historyID: job.id)
                }
                Divider()
                actionBar(job)
            }
        } else {
            ContentUnavailableView("Choose a Job or Quick Scan", systemImage: "folder")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var quickScanDetail: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 13) {
                    Image(systemName: "magnifyingglass")
                        .font(.title2.weight(.medium))
                        .foregroundStyle(Palette.accent)
                        .frame(width: 44, height: 44)
                        .background(Palette.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Quick Scan").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        Text("Find generated folders for a one-off cleanup.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                pagePicker(firstTitle: "Scan")
            }
            .padding(.horizontal, 24)
            .padding(.top, 16)
            .padding(.bottom, 12)
            .background(Palette.surface)
            .disabled(workspace.progress != nil)
            Divider()
            switch workspace.page {
            case .job:
                QuickScanView(request: $workspace.quickScanRequest)
                    .disabled(workspace.progress != nil)
            case .history:
                historyPane(id: JobStore.quickScanHistoryID, allowReview: false)
            case .restore:
                restorePane(historyID: JobStore.quickScanHistoryID)
            }
            if workspace.page == .job || workspace.progress != nil {
                Divider()
                footer {
                    if workspace.progress == nil {
                        Button("Scan & Preview", systemImage: "magnifyingglass", action: workspace.scanQuickly)
                            .buttonStyle(.borderedProminent)
                            .disabled(!workspace.quickScanRequest.canScan)
                    }
                }
            }
        }
    }

    private func historyPane(id: UUID, allowReview: Bool) -> some View {
        VStack(spacing: 0) {
            historyToolbar
            Divider()
            historyContent {
                HistoryView(records: workspace.records, selection: $workspace.selectedRun,
                            reveal: workspace.historyReveal, onReview: workspace.review,
                            onRestore: workspace.restore, allowReview: allowReview)
                    .id(id)
            }
        }
        .disabled(workspace.progress != nil)
    }

    private func restorePane(historyID: UUID) -> some View {
        historyContent {
            RecoveryView(records: workspace.records, folders: workspace.recoveryFolders,
                         onRestore: workspace.restore, onRestoreAll: workspace.restoreAll) { run, folder in
                confirmation = .forget(jobID: historyID, runID: run, folderID: folder)
            }
        }
        .disabled(workspace.progress != nil)
    }

    @ViewBuilder private func historyContent<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if workspace.isLoadingHistory && workspace.records.isEmpty {
            ProgressView("Loading history…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = workspace.historyError, workspace.records.isEmpty {
            ContentUnavailableView {
                Label("History Unavailable", systemImage: "exclamationmark.circle")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again", action: retryHistory)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            content()
        }
    }

    private func retryHistory() {
        workspace.refreshSelection(force: true)
    }

    private var liveScriptView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Live Output", systemImage: "terminal")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ScrollView([.vertical, .horizontal]) {
                Text(workspace.liveOutput.isEmpty ? "Waiting for output…" : workspace.liveOutput)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .background(Palette.inset, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.border.opacity(0.55))
                    .allowsHitTesting(false)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var historyToolbar: some View {
        HStack(spacing: 12) {
            if !workspace.isLoadingHistory {
                Text("\(workspace.records.count) runs")
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
            }
            if let success = workspace.lastSuccessfulRun?.finished {
                Text("Last success \(success.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if workspace.historyError != nil && !workspace.records.isEmpty {
                Button(action: retryHistory) { Label("Refresh History", systemImage: "arrow.clockwise") }
                    .labelStyle(.iconOnly)
                    .help("Retry loading changes to History")
            }
            if !workspace.historyIssues.isEmpty {
                Button(action: workspace.showDiagnostics) {
                    Label("Unreadable Run Files", systemImage: "exclamationmark.triangle")
                }
                .labelStyle(.iconOnly)
                .help("Show unreadable run files")
            }
            Button("Manage History…") { sheet = .manageHistory }
                .disabled(workspace.records.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func header(_ job: Job) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 13) {
                JobIcon(kind: job.kind, size: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(job.name.isEmpty ? job.kind.title : job.name)
                        .font(.title2.weight(.semibold))
                        .lineLimit(1)
                        .help(job.name)
                        .accessibilityAddTraits(.isHeader)
                    Label(headerStatus(job), systemImage: headerStatusIcon)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(headerStatus(job))
                }
                Spacer(minLength: 12)
                jobActions(job)
            }
            pagePicker()
            .disabled(workspace.savedJob == nil)
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .background(Palette.surface)
        .disabled(workspace.progress != nil)
    }

    private func pagePicker(firstTitle: String = "Settings") -> some View {
        Picker("View", selection: $workspace.page) {
            ForEach(workspace.isArchived ? [.history, .restore] : Workspace.Page.allCases, id: \.self) { page in
                let title = page == .job ? firstTitle : page == .restore && workspace.recoveryCount > 0
                    ? "Restore (\(workspace.recoveryCount))" : page.rawValue
                Label(title, systemImage: workspace.isQuickScan && page == .job ? "magnifyingglass" : page.icon)
                    .tag(page)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .fixedSize()
    }

    private var headerStatusIcon: String {
        if workspace.isArchived { return "archivebox" }
        if workspace.savedJob == nil { return "pencil" }
        if needsRepair { return "exclamationmark.circle" }
        if workspace.schedulesPaused && workspace.savedJob?.schedule.isActive == true { return "pause.circle" }
        return workspace.savedJob?.schedule.isActive == true ? "calendar" : "clock"
    }

    private func jobActions(_ job: Job) -> some View {
        Menu {
            Button("Duplicate Job") { navigate(to: workspace.duplicate(job)) }
            Button("Export Job…") { exportJob(job) }
            Button("Runner Diagnostics", action: workspace.showDiagnostics)
                .disabled(workspace.savedJob == nil)
            Divider()
            Button("Remove Job…", role: .destructive) { confirmation = .remove(jobID: job.id) }
                .disabled(workspace.savedJob == nil || (workspace.isArchived && (
                    workspace.isLoadingHistory || workspace.historyError != nil
                        || workspace.recoveryCount > 0 || !workspace.historyIssues.isEmpty
                )))
        } label: {
            Image(systemName: "ellipsis.circle").font(.title3)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Job Actions")
        .help("Job actions")
    }

    private func actionBar(_ job: Job) -> some View {
        footer {
            if !workspace.isArchived && workspace.progress == nil {
                if workspace.hasChanges {
                    Button(workspace.savedJob == nil ? "Cancel Job" : "Cancel Edits") { requestNavigation(.cancelEdits) }
                }
                Button(needsRepair && !workspace.hasChanges ? "Repair Schedule" : "Save Job", action: workspace.save)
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
    }

    private func footer<Actions: View>(@ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 10) {
            if let progress = workspace.progress {
                ProgressView().controlSize(.small)
                Text(progress).foregroundStyle(.secondary)
            } else if workspace.hasChanges {
                Text("Unsaved changes").foregroundStyle(.secondary)
            }
            Spacer()
            if let work = workspace.cancellableWork {
                Button(work.button, action: workspace.cancelWork)
            }
            actions()
        }
        .controlSize(.large)
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(Palette.surface)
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
        if needsRepair { return "Schedule needs repair" }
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
        requestNavigation(.job(job))
    }

    private func requestNavigation(_ destination: Destination) {
        if case .quickScan = destination, workspace.isQuickScan { return }
        if workspace.hasEditsToDiscard {
            pendingDestination = destination
            sheet = .discard
        } else {
            open(destination)
        }
    }

    private func open(_ destination: Destination) {
        switch destination {
        case .job(let job, let runID):
            if let runID {
                workspace.showHistory(runID, for: job)
            } else {
                workspace.select(job)
            }
        case .quickScan:
            workspace.selectQuickScan()
        case .cancelEdits:
            workspace.cancelEdits()
        }
    }

    private var discardSheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Discard unsaved changes?")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if let job = workspace.draft {
                    Text("Edits to \(job.name.isEmpty ? job.kind.title : job.name) will be lost.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(20)
            Divider()
            HStack(spacing: 10) {
                Spacer()
                Button("Discard Changes") {
                    if let pendingDestination {
                        closeSheet()
                        open(pendingDestination)
                    }
                }
                .buttonStyle(.bordered)
                .tint(.secondary)
                Button("Keep Editing", action: closeSheet)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
            .background(Palette.surface)
        }
        .frame(width: 425)
        .onExitCommand(perform: closeSheet)
    }

    private func confirm(_ request: Confirmation) {
        switch request {
        case .remove(let jobID):
            if workspace.savedJob?.id == jobID { workspace.remove() }
        case .forget(let jobID, let runID, let folderID):
            if workspace.activeHistoryID == jobID { workspace.forgetRestore(runID: runID, folderID: folderID) }
        }
    }

    private func closeSheet() {
        guard let sheet else { return }
        dismissingSheet = true
        switch sheet {
        case .preview: workspace.closePreview()
        case .report: workspace.report = nil
        case .discard: pendingDestination = nil
        case .manageHistory: break
        }
        self.sheet = nil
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

    private func presentPendingWork() {
        guard loaded, sheet == nil, !dismissingSheet, confirmation == nil, NSApp.modalWindow == nil,
              workspace.progress == nil, workspace.error == nil else { return }
        if workspace.preview != nil {
            sheet = .preview
            return
        }
        if workspace.report != nil {
            sheet = .report
            return
        }
        guard let destination = appDelegate.notificationDestination else { return }
        appDelegate.notificationDestination = nil
        guard let job = (workspace.jobs + workspace.archived).first(where: { $0.id == destination.jobID }) else {
            workspace.error = "This job is no longer in Cleanup."
            return
        }
        if workspace.draft?.id != job.id {
            requestNavigation(.job(job, runID: destination.runID))
        } else {
            workspace.showHistory(destination.runID, for: job)
        }
    }
}
