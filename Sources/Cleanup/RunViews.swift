import CleanupCore
import SwiftUI

struct PreviewView: View {
    let result: ScanResult
    let onClose: () -> Void
    let onMove: (ScanResult) -> Void
    @ViewState private var selection: Set<String>
    @ViewState private var query = ""
    @ViewState private var sortBySize = false

    init(result: ScanResult, onClose: @escaping () -> Void, onMove: @escaping (ScanResult) -> Void) {
        self.result = result
        self.onClose = onClose
        self.onMove = onMove
        _selection = State(initialValue: Set(result.candidates.map(\.id)))
    }

    private var selected: [Candidate] { result.candidates.filter { selection.contains($0.id) } }
    private var visible: [Candidate] {
        let matches = result.candidates.filter { query.isEmpty || $0.path.localizedCaseInsensitiveContains(query) }
        if sortBySize { return matches.sorted { $0.size == $1.size ? $0.path < $1.path : $0.size > $1.size } }
        return matches
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                JobIcon(kind: .cleanup, size: 42)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Cleanup Preview").font(.title2.weight(.semibold))
                    Text("Review the folders before moving them to Trash.").foregroundStyle(.secondary)
                }
            }
            .padding(20)
            Divider()
            if !result.candidates.isEmpty {
                HStack(spacing: 12) {
                    TextField("Filter paths", text: $query)
                        .accessibilityLabel("Filter preview paths")
                    Toggle("Largest first", isOn: $sortBySize)
                    Button("Select All") { selection.formUnion(visible.map(\.id)) }
                        .disabled(visible.isEmpty)
                        .help("Select all visible folders")
                    Button("Deselect All") { selection.subtract(visible.map(\.id)) }
                        .disabled(visible.isEmpty)
                        .help("Deselect all visible folders")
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
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(URL(fileURLWithPath: item.path).lastPathComponent).font(.callout.weight(.semibold))
                                            Text(item.path).font(.caption).foregroundStyle(.secondary)
                                                .lineLimit(1).truncationMode(.middle).help(item.path)
                                        }
                                        Spacer(minLength: 0)
                                        Text(item.size.formatted(.byteCount(style: .file)))
                                            .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                                    }
                                }
                                .toggleStyle(.checkbox)
                            }
                        }
                    } else if !query.isEmpty {
                        Text("No matching paths").foregroundStyle(.secondary)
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
                if !result.candidates.isEmpty {
                    let total = selected.reduce(Int64(0)) { $0 + $1.size }
                    Text("\(selected.count) selected · \(total.formatted(.byteCount(style: .file)))")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done", action: onClose).keyboardShortcut(.cancelAction)
                if !result.candidates.isEmpty {
                    Button("Move to Trash", role: .destructive) {
                        var approved = result
                        approved.candidates = selected
                        onMove(approved)
                    }
                    .disabled(selected.isEmpty)
                }
            }
            .padding(16)
        }
        .frame(width: 650, height: 445)
    }
}

struct HistoryView: View {
    let records: [RunRecord]
    @Binding var selection: UUID?
    let onReview: (ScheduledPreview) -> Void
    let onRestore: (UUID, UUID) -> Void
    var allowReview = true
    @ViewState private var query = ""

    private var visible: [RunRecord] {
        records.filter {
            query.isEmpty || $0.summary.localizedCaseInsensitiveContains(query)
                || $0.trigger.title.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        if records.isEmpty {
            ContentUnavailableView("No Runs Yet", systemImage: "clock",
                                   description: Text("Run this job to see its result here."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HSplitView {
                VStack(spacing: 0) {
                    TextField("Filter runs", text: $query)
                        .accessibilityLabel("Filter run history")
                        .padding(10)
                    List(visible, selection: $selection) { record in
                        VStack(alignment: .leading, spacing: 5) {
                            Label(record.summary, systemImage: statusIcon(record))
                                .font(.callout.weight(.semibold))
                            Text(record.started.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                        .tag(record.id)
                    }
                    .listStyle(.inset)
                }
                .frame(minWidth: 190, idealWidth: 230, maxWidth: 270)
                if let run = records.first(where: { $0.id == selection }) {
                    runDetails(run)
                }
            }
        }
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
                    Text(run.summary).font(.title3.weight(.semibold))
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
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func previewDetails(_ preview: ScheduledPreview) -> some View {
        Card(title: "Scheduled Preview", icon: "eye") {
            let result = preview.result
            if result.candidates.isEmpty {
                Text("No matching folders").font(.callout).foregroundStyle(.secondary)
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
                            folderPath(candidate.path)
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
                        folderPath(folder.originalPath)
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

    private func folderPath(_ path: String) -> some View {
        Text(path).font(.callout).lineLimit(1).truncationMode(.middle)
            .help(path).textSelection(.enabled)
    }

    private func outputDetails(_ output: String, title: String) -> some View {
        Card(title: title, icon: "text.alignleft") {
            ScrollView(.horizontal) {
                Text(output.isEmpty ? "No output" : output)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(output.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }
}

struct HistoryDeletionView: View {
    let runs: [RunRecord]
    let onDelete: ([UUID]) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var count = 1
    @ViewState private var confirmation = false

    private var eligible: [RunRecord] { runs.reversed().filter(\.canDelete) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Manage History").font(.title2.weight(.semibold))
            Text("\(runs.count) runs saved for this job.")
            if eligible.count < runs.count {
                Text("\(runs.count - eligible.count) runs are protected while unfinished or awaiting Restore.")
                    .foregroundStyle(.secondary)
            }
            if !eligible.isEmpty {
                HStack {
                    TextField("Delete oldest runs", value: $count, format: .number)
                        .frame(width: 205)
                    Button("All Eligible") { count = eligible.count }
                }
                Text("Enter a number from 1 to \(eligible.count).").font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                if !eligible.isEmpty {
                    Button("Delete Runs…", role: .destructive) { confirmation = true }
                        .disabled(!(1...eligible.count).contains(count))
                }
            }
        }
        .padding(24)
        .frame(width: 440)
        .alert("Delete \(count) oldest eligible runs?", isPresented: $confirmation) {
            Button("Delete Runs", role: .destructive) {
                let ids = eligible.prefix(max(0, count)).map(\.id)
                dismiss()
                onDelete(ids)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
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
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Folders Awaiting Restore").font(.headline)
                    Spacer()
                    Button("Restore All", action: onRestoreAll).buttonStyle(.borderedProminent)
                }
                .padding(16)
                List {
                    ForEach(runs) { run in
                        Section(run.started.formatted(date: .abbreviated, time: .shortened)) {
                            ForEach(folders(run)) { folder in
                                HStack {
                                    Text(folder.originalPath)
                                        .truncationMode(.middle).lineLimit(1)
                                        .help(folder.originalPath)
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
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }
}
