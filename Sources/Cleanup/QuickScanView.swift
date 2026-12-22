import AppKit
import CleanupCore
import SwiftUI

struct QuickScanView: View {
    @Binding var request: QuickScanRequest
    @ViewState private var folderName = ""
    @ViewState private var toolQuery = ""

    private var customName: String { folderName.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Card(title: "Scan Location", icon: "folder") {
                    Picker("Scan location", selection: $request.scope) {
                        ForEach(QuickScanRequest.Scope.allCases) { scope in
                            Text(scope.rawValue).tag(scope)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()

                    if request.scope == .selectedFolders {
                        if request.folders.isEmpty {
                            Text("Choose one or more project folders. You can also choose a folder on an external drive.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        ForEach(request.folders, id: \.self) { path in
                            HStack {
                                FolderPathLabel(path: path)
                                Spacer()
                                Button {
                                    request.folders.removeAll { $0 == path }
                                } label: {
                                    Image(systemName: "xmark.circle").foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove \(path) from the scan")
                            }
                        }
                        Button("Choose Folders…", systemImage: "folder.badge.plus", action: chooseFolders)
                    } else if request.scope == .thisMac {
                        Text("Searches your home folder, Shared, and accessible project locations on the startup disk. System folders and other volumes are skipped.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        Text("Scans the selected tools’ default cache folders in your user account.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Divider()
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Minimum Folder Age").font(.callout.weight(.semibold))
                            if request.scope != .selectedFolders && !request.toolCaches.isEmpty {
                                Text("Tool caches must also have no recently changed contents.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        FolderAgeMenu(days: $request.minimumAgeDays)
                    }
                }
                if request.scope != .toolCaches {
                    Card(title: "Project Folders", icon: "slider.horizontal.3") {
                        Toggle("Node.js dependencies (node_modules)", isOn: $request.includeNodeModules)
                        CleanupPresetChoices(presets: $request.presets)
                    }
                }
                if request.scope != .selectedFolders { toolCaches }
                if request.scope != .toolCaches { customFolders }
            }
            .frame(maxWidth: 760)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }

    private var toolCaches: some View {
        let term = toolQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = ToolCache.allCases.filter { term.isEmpty || $0.title.localizedCaseInsensitiveContains(term) }
        return Card(title: "Tool Caches", icon: "archivebox") {
            Text("Finish active installs and builds before moving their caches. Tools may need to download files again.")
                .font(.callout).foregroundStyle(.secondary)
            WorkspaceSearchField(prompt: "Find a tool", text: $toolQuery)
            if matches.isEmpty {
                Text("No tools match your search.").font(.callout).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 218), alignment: .leading)],
                          alignment: .leading, spacing: 10) {
                    ForEach(matches) { cache in
                        Toggle(cache.title, isOn: Binding(get: { request.toolCaches.contains(cache) }, set: { on in
                            if on { request.toolCaches.insert(cache) } else { request.toolCaches.remove(cache) }
                        }))
                        .fixedSize(horizontal: false, vertical: true)
                        .help(cache.note ?? cache.title)
                    }
                }
            }
            ForEach(ToolCache.allCases.filter { request.toolCaches.contains($0) && $0.note != nil }) { cache in
                if let note = cache.note {
                    Label(note, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                }
            }
            let hidden = request.toolCaches.subtracting(matches).count
            if hidden > 0 {
                Text("\(hidden) selected tools outside this search").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var customFolders: some View {
        Card(title: "Custom Folder Names", icon: "text.magnifyingglass") {
            Text("Add an exact name, like build-cache. These matches don’t require a project marker, so check each path in the preview.")
                .font(.callout).foregroundStyle(.secondary)
            ForEach(request.customFolderNames.sorted(), id: \.self) { name in
                HStack {
                    Text(name).font(.system(.callout, design: .monospaced))
                    Spacer()
                    Button {
                        request.customFolderNames.remove(name)
                    } label: {
                        Image(systemName: "xmark.circle").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove custom name \(name)")
                }
            }
            HStack(spacing: 10) {
                TextField("Exact folder name", text: $folderName)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                Button("Add Name", action: addName)
                    .disabled(!canAddName)
            }
        }
    }

    private var canAddName: Bool {
        QuickScanRequest.isValidFolderName(customName) && !request.customFolderNames.contains(customName)
    }

    private func addName() {
        guard canAddName else { return }
        request.customFolderNames.insert(customName)
        folderName = ""
    }

    private func chooseFolders() {
        let panel = NSOpenPanel()
        panel.title = "Choose Folders to Scan"
        panel.prompt = "Add Folders"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            let path = canonicalPath(url.path)
            if !request.folders.contains(path) { request.folders.append(path) }
        }
    }
}

struct FolderAgeMenu: View {
    @Binding var days: Int
    @ViewState private var showsCustom = false
    private let choices = [0, 1, 2, 3, 5, 7, 10, 14, 21, 30, 45, 60, 90, 180, 365]

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            Menu {
                ForEach(choices, id: \.self) { value in
                    Button {
                        days = value
                        showsCustom = false
                    } label: {
                        if days == value {
                            Label(title(for: value), systemImage: "checkmark")
                        } else {
                            Text(title(for: value))
                        }
                    }
                }
                Divider()
                Button("Custom…") { showsCustom = true }
            } label: {
                Text(title(for: days)).monospacedDigit()
            }
            .fixedSize()
            .accessibilityLabel("Minimum folder age")
            .accessibilityValue(title(for: days))
            if showsCustom {
                HStack(spacing: 5) {
                    TextField("Days", value: Binding(get: { days }, set: {
                        days = min(3650, max(0, $0))
                    }), format: .number.grouping(.never))
                    .frame(width: 60)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .accessibilityLabel("Custom minimum age in days")
                    Text("days").font(.callout).foregroundStyle(.secondary)
                    Button("Done") { showsCustom = false }
                        .controlSize(.small)
                }
            }
        }
    }

    private func title(for value: Int) -> String {
        if value == 0 { return "0 days · Any age" }
        return value == 1 ? "1 day" : "\(value) days"
    }
}

struct CleanupPresetChoices: View {
    @Binding var presets: Set<CleanupPreset>
    @ViewState private var query = ""

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = CleanupPreset.allCases.filter { term.isEmpty || $0.title.localizedCaseInsensitiveContains(term) }
        VStack(alignment: .leading, spacing: 10) {
            WorkspaceSearchField(prompt: "Find a preset", text: $query)
            if matching.isEmpty {
                Text("No presets match your search.").font(.callout).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), alignment: .leading)],
                          alignment: .leading, spacing: 9) {
                    ForEach(matching) { preset in
                        Toggle(preset.title, isOn: Binding(get: { presets.contains(preset) }, set: { enabled in
                            if enabled { presets.insert(preset) } else { presets.remove(preset) }
                        }))
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !term.isEmpty && presets.subtracting(matching).count > 0 {
                Text("\(presets.subtracting(matching).count) enabled presets outside this search")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
