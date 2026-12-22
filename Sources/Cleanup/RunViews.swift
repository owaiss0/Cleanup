import CleanupCore
import SwiftUI

struct PreviewView: View {
    let result: ScanResult
    let quickScan: Bool
    let onClose: () -> Void
    let onMove: (ScanResult) -> Void
    @ViewState private var selection: Set<String>
    @ViewState private var query = ""
    @ViewState private var sortBySize = false

    init(result: ScanResult, quickScan: Bool, onClose: @escaping () -> Void, onMove: @escaping (ScanResult) -> Void) {
        self.result = result
        self.quickScan = quickScan
        self.onClose = onClose
        self.onMove = onMove
        _selection = State(initialValue: quickScan ? [] : Set(result.candidates.map(\.id)))
    }

    private var selected: [Candidate] { result.candidates.filter { selection.contains($0.id) } }
    private var visible: [Candidate] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = result.candidates.filter { term.isEmpty || $0.path.localizedCaseInsensitiveContains(term) }
        if sortBySize { return matches.sorted { $0.size == $1.size ? $0.path < $1.path : $0.size > $1.size } }
        return matches
    }

    var body: some View {
        let visible = visible
        let selected = selected
        let hiddenCount = selected.count - visible.filter { selection.contains($0.id) }.count
        let size = selected.reduce(Int64(0)) { $0 + $1.size }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    JobIcon(kind: .cleanup, size: 42)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(quickScan ? "Quick Scan Results" : "Cleanup Preview")
                            .font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        Text("\(result.candidates.count) matching folders · \(result.estimatedBytes.formatted(.byteCount(style: .file))) estimated")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                if result.isIncomplete {
                    Label("Scan incomplete. Check the notes before moving folders.", systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 7))
                }
            }
            .padding(20)
            Divider()
            if !result.candidates.isEmpty {
                HStack(spacing: 12) {
                    WorkspaceSearchField(prompt: "Filter paths", text: $query)
                    Toggle("Largest first", isOn: $sortBySize)
                        .fixedSize()
                    Menu("Selection") {
                        Button("Select Visible Folders") { selection.formUnion(visible.map(\.id)) }
                            .disabled(visible.isEmpty)
                        Button("Deselect Visible Folders") { selection.subtract(visible.map(\.id)) }
                            .disabled(visible.isEmpty)
                        Button("Clear Selection") { selection.removeAll() }
                            .disabled(selection.isEmpty)
                    }
                    .fixedSize()
                }
                .controlSize(.small)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            if result.candidates.isEmpty && result.notes.isEmpty {
                ContentUnavailableView("No Matching Folders", systemImage: "checkmark.circle",
                                       description: Text("The selected folders have nothing that matches these rules."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if !visible.isEmpty {
                        Section("Matching folders") {
                            ForEach(visible) { item in
                                Toggle(isOn: Binding(get: { selection.contains(item.id) }, set: { enabled in
                                    if enabled { selection.insert(item.id) } else { selection.remove(item.id) }
                                })) {
                                    HStack(spacing: 14) {
                                        FolderPathLabel(path: item.path, displayName: item.toolCache?.title)
                                        Spacer(minLength: 0)
                                        Text(item.size.formatted(.byteCount(style: .file)))
                                            .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                                    }
                                }
                                .toggleStyle(.checkbox)
                                .padding(.vertical, 3)
                            }
                        }
                    } else if !query.isEmpty {
                        Text("No matching paths").foregroundStyle(.secondary).padding(.vertical, 5)
                    }
                    if !result.notes.isEmpty {
                        Section("Scan Notes") {
                            ForEach(Array(result.notes.enumerated()), id: \.offset) { _, note in
                                Text(note).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
            Divider()
            HStack(spacing: 10) {
                if quickScan && !result.candidates.isEmpty && selected.isEmpty {
                    Text("Select the folders you want to move.").font(.callout).foregroundStyle(.secondary)
                } else if !result.candidates.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(selected.count) selected · \(size.formatted(.byteCount(style: .file)))")
                            .font(.callout.weight(.medium))
                            .monospacedDigit()
                        if hiddenCount > 0 {
                            Text("\(hiddenCount) selected outside this filter")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
                Button("Done", action: onClose).keyboardShortcut(.cancelAction)
                if !result.candidates.isEmpty {
                    Button(selected.isEmpty ? "Move to Trash" : "Move \(selected.count) to Trash", role: .destructive) {
                        var approved = result
                        approved.candidates = selected
                        onMove(approved)
                    }
                    .buttonStyle(.bordered)
                    .disabled(selected.isEmpty)
                }
            }
            .padding(16)
            .background(Palette.surface)
        }
        .frame(minWidth: 620, idealWidth: 700, minHeight: 425, idealHeight: 505)
    }
}

struct HistoryView: View {
    let records: [RunRecord]
    @Binding var selection: UUID?
    let reveal: UUID
    let onReview: (ScheduledPreview) -> Void
    let onRestore: (UUID, UUID) -> Void
    var allowReview = true
    @ViewState private var query = ""

    private var visible: [RunRecord] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return records.filter {
            term.isEmpty || $0.summary.localizedCaseInsensitiveContains(term)
                || $0.trigger.title.localizedCaseInsensitiveContains(term)
        }
    }

    var body: some View {
        if records.isEmpty {
            ContentUnavailableView("No Runs Yet", systemImage: "clock",
                                   description: Text("Run this job to see its result here."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let runs = visible
            HSplitView {
                VStack(spacing: 0) {
                    WorkspaceSearchField(prompt: "Filter runs", text: $query)
                        .padding(10)
                    Divider()
                    ScrollViewReader { proxy in
                        List(runs, selection: $selection) { record in
                            historyRow(record)
                                .tag(record.id)
                                .id(record.id)
                        }
                        .listStyle(.inset)
                        .overlay {
                            if runs.isEmpty {
                                Text("No matching runs").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        .onChange(of: reveal, initial: true) { _, _ in
                            scrollToSelectedRun(proxy)
                        }
                    }
                }
                .frame(minWidth: 190, idealWidth: 220, maxWidth: 270)
                Group {
                    if let run = runs.first(where: { $0.id == selection }) {
                        runDetails(run)
                    } else {
                        ContentUnavailableView("Select a Run", systemImage: "clock",
                                               description: Text("Choose a run to see its output and details."))
                    }
                }
                .frame(minWidth: 295, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func scrollToSelectedRun(_ proxy: ScrollViewProxy) {
        query = ""
        guard let selection else { return }
        Task { @MainActor in
            // Let the list rebuild its rows after clearing the filter.
            await Task.yield()
            proxy.scrollTo(selection)
        }
    }

    private func historyRow(_ run: RunRecord) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: statusIcon(run))
                .foregroundStyle(selection == run.id ? Color.primary : statusColor(run))
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(run.summary).font(.callout.weight(.semibold)).lineLimit(2)
                Text(run.started.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }

    private func statusColor(_ run: RunRecord) -> Color {
        if run.disposition == .skipped || run.disposition == .cancelled { return .secondary }
        if run.disposition != nil || run.exitCode.map({ $0 != 0 }) == true { return .orange }
        return run.exitCode == 0 ? Palette.accent : .secondary
    }

    private func statusIcon(_ run: RunRecord) -> String {
        if run.disposition == .skipped { return "arrowshape.turn.up.right" }
        if run.disposition != nil { return "exclamationmark.circle" }
        guard let code = run.exitCode else { return "clock" }
        if code != 0 { return "exclamationmark.circle" }
        return run.preview == nil ? "checkmark.circle" : "eye"
    }

    private func runDetails(_ run: RunRecord) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(run.summary).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    HStack(spacing: 12) {
                        Text(run.trigger.title)
                        if let finish = run.finished {
                            Text(finish.timeIntervalSince(run.started).formatted(.number.precision(.fractionLength(2))) + " s")
                        }
                        if let code = run.exitCode { Text("Exit \(code)") }
                    }
                    .font(.callout).foregroundStyle(.secondary)
                }
                if let preview = run.preview { previewDetails(preview) }
                let folders = (run.trashedFolders ?? []) + [run.pendingTrashFolder].compactMap { $0 }
                if !folders.isEmpty { restoreDetails(folders, runID: run.id) }
                if run.preview == nil || !run.output.isEmpty {
                    outputDetails(run.output, title: run.preview == nil ? "Output" : "Scan Notes")
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func previewDetails(_ preview: ScheduledPreview) -> some View {
        Card(title: "Scheduled Preview", icon: "eye") {
            let result = preview.result
            if result.candidates.isEmpty {
                Text(result.isIncomplete ? "No matches in the folders Cleanup could scan." : "No matching folders")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text("\(result.candidates.count) folders · \(result.estimatedBytes.formatted(.byteCount(style: .file))) estimated")
                    .font(.callout).foregroundStyle(.secondary)
                if allowReview {
                    Button("Review & Clean…") { onReview(preview) }
                        .buttonStyle(.borderedProminent)
                }
                LazyVStack(alignment: .leading, spacing: 9) {
                    ForEach(result.candidates) { candidate in
                        HStack(alignment: .firstTextBaseline) {
                            FolderPathLabel(path: candidate.path)
                            Spacer(minLength: 8)
                            Text(candidate.size.formatted(.byteCount(style: .file)))
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
            }
        }
    }

    private func restoreDetails(_ folders: [TrashedFolder], runID: UUID) -> some View {
        Card(title: "Folders Moved to Trash", icon: "trash") {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(folders) { folder in
                    HStack {
                        FolderPathLabel(path: folder.originalPath)
                        Spacer(minLength: 8)
                        if let restored = folder.restoredAt {
                            Label("Restored", systemImage: "checkmark.circle")
                                .font(.caption).foregroundStyle(.secondary)
                                .help(restored.formatted())
                        } else {
                            Button("Restore") { onRestore(runID, folder.id) }
                                .accessibilityLabel("Restore \(URL(fileURLWithPath: folder.originalPath).lastPathComponent)")
                                .help("Restore to the original folder")
                        }
                    }
                }
            }
        }
    }

    private func outputDetails(_ output: String, title: String) -> some View {
        Card(title: title, icon: "text.alignleft") {
            ScrollView(.horizontal) {
                Text(output.isEmpty ? "No output" : output)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(output.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .background(Palette.inset, in: RoundedRectangle(cornerRadius: 7))
        }
    }
}

struct HistoryDeletionView: View {
    let runs: [RunRecord]
    let onDelete: ([UUID]) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var countText = "1"
    @ViewState private var pendingIDs: [UUID]?

    private var eligible: [RunRecord] { runs.reversed().filter(\.canDelete) }
    private var validCount: Int? {
        guard let count = Int(countText.trimmingCharacters(in: .whitespacesAndNewlines)),
              count > 0, count <= eligible.count else { return nil }
        return count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Manage History").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text("\(runs.count) runs saved · \(eligible.count) eligible for deletion")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(20)
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                if eligible.count < runs.count {
                    Label("Unfinished runs and runs awaiting Restore stay protected.", systemImage: "lock")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if !eligible.isEmpty {
                    HStack {
                        Text("Oldest eligible runs to delete")
                        Spacer()
                        TextField("Count", text: $countText)
                            .frame(width: 64)
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel("Number of oldest runs to delete")
                        Button("All Eligible") { countText = String(eligible.count) }
                    }
                    if validCount == nil {
                        Text("Enter a whole number from 1 to \(eligible.count).")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(20)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                if !eligible.isEmpty {
                    Button("Delete Runs…", role: .destructive) {
                        if let validCount { pendingIDs = eligible.prefix(validCount).map(\.id) }
                    }
                    .disabled(validCount == nil)
                }
            }
            .padding(16)
            .background(Palette.surface)
        }
        .frame(width: 465)
        .alert("Delete \(pendingIDs?.count ?? 0) oldest eligible runs?", isPresented: Binding(get: {
            pendingIDs != nil
        }, set: { if !$0 { pendingIDs = nil } }), presenting: pendingIDs) { ids in
            Button("Delete Runs", role: .destructive) {
                dismiss()
                onDelete(ids)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The selected History records will be permanently removed.")
        }
    }
}

struct RecoveryView: View {
    let records: [RunRecord]
    let folders: (RunRecord) -> [TrashedFolder]
    let onRestore: (UUID, UUID) -> Void
    let onRestoreAll: () -> Void
    let onForget: (UUID, UUID) -> Void

    private var runs: [RunRecord] { records.filter { !folders($0).isEmpty } }

    var body: some View {
        if runs.isEmpty {
            ContentUnavailableView("Nothing to Restore", systemImage: "trash",
                                   description: Text("Folders awaiting Restore for this job appear here."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Folders Awaiting Restore").font(.headline).accessibilityAddTraits(.isHeader)
                        Text("\(runs.reduce(0) { $0 + folders($1).count }) folders from \(runs.count) runs")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Restore All", action: onRestoreAll)
                        .buttonStyle(.borderedProminent)
                        .fixedSize()
                }
                .padding(16)
                Divider()
                List {
                    ForEach(runs) { run in
                        Section(run.started.formatted(date: .abbreviated, time: .shortened)) {
                            ForEach(folders(run)) { folder in
                                HStack {
                                    FolderPathLabel(path: folder.originalPath)
                                    Spacer()
                                    Button(run.pendingTrashFolder?.id == folder.id ? "Locate & Restore…" : "Restore") {
                                        onRestore(run.id, folder.id)
                                    }
                                    Menu {
                                        Button("Forget Restore Entry…", role: .destructive) {
                                            onForget(run.id, folder.id)
                                        }
                                    } label: {
                                        Image(systemName: "ellipsis.circle")
                                    }
                                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                    .accessibilityLabel("Restore options")
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }
}

struct WorkspaceReportView: View {
    let report: Workspace.Report
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(report.title)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(20)
            Divider()
            ScrollView {
                Text(report.text)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(20)
            }
            .frame(minHeight: 160, idealHeight: 290)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(16)
            .background(Palette.surface)
        }
        .frame(minWidth: 460, idealWidth: 580)
    }
}
