import AppKit
import CleanupCore
import SwiftUI

struct JobEditor: View {
    @Binding var job: Job
    var needsReview: Bool
    var notificationPermission: NotificationPermission
    let onRequestNotifications: () -> Void
    @ViewState private var importError: String?
    @ViewState private var environmentKey = ""
    @ViewState private var environmentValue = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Text("Name").font(.callout.weight(.medium))
                TextField("Job name", text: $job.name)
                    .labelsHidden()
            }
            .padding(.horizontal, 2)
            if job.kind == .cleanup { folderSettings } else { scriptSettings }
            scheduleSettings
            notificationSettings
        }
        .alert("Couldn’t import script", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("OK", role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? "")
        }
    }

    private var folderSettings: some View {
        VStack(spacing: 16) {
            Card(title: "Project Folders", icon: "folder") {
                pathRows(paths: $job.cleanup.roots, empty: "Add a project or a folder that contains your projects.")
                Button { appendFolders(to: $job.cleanup.roots, prompt: "Add Project Folders") } label: {
                    Label("Add Project Folders…", systemImage: "plus")
                }
            }
            Card(title: "Cleanup Rules", icon: "slider.horizontal.3") {
                Toggle(isOn: $job.cleanup.includeNodeModules) {
                    Text("Find node_modules beside a package.json")
                }
                DisclosureGroup("Generated Folder Presets") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(CleanupPreset.allCases) { preset in
                            Toggle(preset.title, isOn: Binding(get: {
                                job.cleanup.presets?.contains(preset) == true
                            }, set: { enabled in
                                var presets = job.cleanup.presets ?? []
                                if enabled { presets.insert(preset) } else { presets.remove(preset) }
                                job.cleanup.presets = presets.isEmpty ? nil : presets
                            }))
                        }
                    }
                    .padding(.top, 8)
                }
                Divider()
                VStack(alignment: .leading, spacing: 9) {
                    Text("Output Folders").font(.callout.weight(.semibold))
                    pathRows(paths: $job.cleanup.outFolders, empty: "Choose the exact out folders you want Cleanup to manage.")
                    Button { addOutputFolders() } label: {
                        Label("Add out Folders…", systemImage: "plus")
                    }
                    .disabled(job.cleanup.roots.isEmpty)
                }
                Divider()
                VStack(alignment: .leading, spacing: 9) {
                    Text("Exclusions").font(.callout.weight(.semibold))
                    pathRows(paths: $job.cleanup.exclusions, empty: "Exclude active projects or subfolders you want to keep.")
                    Button { appendFolders(to: $job.cleanup.exclusions, prompt: "Exclude Folders") } label: {
                        Label("Exclude Folders…", systemImage: "minus.circle")
                    }
                }
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Minimum Folder Age").font(.callout.weight(.semibold))
                        Text("Based on the folder’s modification date.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Stepper(value: $job.cleanup.minimumAgeDays, in: 0...3650) {
                        Text(job.cleanup.minimumAgeDays == 0 ? "Any age" : "\(job.cleanup.minimumAgeDays) days")
                            .monospacedDigit()
                    }
                    .fixedSize()
                }
            }
        }
    }

    private var scriptSettings: some View {
        Card(title: "Script", icon: "terminal") {
            HStack {
                Picker("Shell", selection: $job.script.shell) {
                    ForEach(Shell.allCases) { shell in Text(shell.rawValue).tag(shell) }
                }
                .fixedSize()
                Spacer()
                Button("Import Script…", action: importScript)
            }
            ZStack(alignment: .topLeading) {
                if job.script.source.isEmpty {
                    Text("Paste or write your shell script")
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 12)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $job.script.source)
                    .font(.system(.body, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(7)
                    .frame(minHeight: 190)
                    .accessibilityLabel("Shell script source")
            }
            .background(Palette.backdrop, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.08)).allowsHitTesting(false) }
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Working Directory").font(.callout.weight(.semibold))
                    Text(job.script.workingDirectory.isEmpty ? "Home folder" : job.script.workingDirectory)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                if !job.script.workingDirectory.isEmpty {
                    Button("Reset") { job.script.workingDirectory = "" }
                }
                Button("Choose…") {
                    if let path = chooseFolders(prompt: "Choose Working Directory", multiple: false).first {
                        job.script.workingDirectory = path
                    }
                }
            }
            Divider()
            Toggle("Stop after a time limit", isOn: Binding(get: { job.script.timeoutMinutes != nil }, set: {
                job.script.timeoutMinutes = $0 ? 30 : nil
            }))
            if job.script.timeoutMinutes != nil {
                Stepper(value: Binding(get: { job.script.timeoutMinutes ?? 30 }, set: {
                    job.script.timeoutMinutes = $0
                }), in: 1...1440) {
                    Text("\(job.script.timeoutMinutes ?? 30) minutes")
                }
            }
            environmentSettings
        }
    }

    private var environmentSettings: some View {
        DisclosureGroup("Environment Variables") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Saved and exported with this job as text.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach((job.script.environment ?? [:]).keys.sorted(), id: \.self) { key in
                    HStack {
                        Text(key).font(.system(.callout, design: .monospaced))
                            .frame(minWidth: 130, alignment: .leading)
                        TextField("Value", text: Binding(get: { job.script.environment?[key] ?? "" }, set: {
                            job.script.environment?[key] = $0
                        }))
                        .accessibilityLabel("Value for \(key)")
                        Button {
                            job.script.environment?.removeValue(forKey: key)
                            if job.script.environment?.isEmpty == true { job.script.environment = nil }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .accessibilityLabel("Remove \(key)")
                    }
                }
                HStack {
                    TextField("NAME", text: $environmentKey)
                        .font(.system(.callout, design: .monospaced))
                        .frame(minWidth: 130)
                    TextField("Value", text: $environmentValue)
                    Button("Add") {
                        var environment = job.script.environment ?? [:]
                        environment[environmentKey] = environmentValue
                        job.script.environment = environment
                        environmentKey = ""
                        environmentValue = ""
                    }
                    .disabled(!validEnvironmentKey || job.script.environment?[environmentKey] != nil)
                }
            }
            .padding(.top, 8)
        }
    }

    private var validEnvironmentKey: Bool {
        guard let first = environmentKey.first, first.isASCII, first.isLetter || first == "_" else { return false }
        return environmentKey.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    private var scheduleSettings: some View {
        Card(title: "Schedule", icon: "calendar") {
            HStack {
                Picker("Repeat", selection: $job.schedule.frequency) {
                    ForEach(Frequency.allCases) { frequency in Text(frequency.title).tag(frequency) }
                }
                .fixedSize()
                .onChange(of: job.schedule.frequency) { previous, current in
                    if current == .manual { job.schedule.enabled = false }
                    if previous == .manual && current != .manual { job.schedule.enabled = true }
                }
                Spacer()
                if job.schedule.frequency != .manual {
                    Toggle("Enabled", isOn: $job.schedule.enabled).toggleStyle(.switch)
                }
            }
            if job.schedule.frequency != .manual {
                if job.schedule.frequency == .interval {
                    Stepper(value: Binding(get: { job.schedule.repeatMinutes }, set: {
                        job.schedule.intervalMinutes = $0
                    }), in: 1...1440) {
                        Text("Every \(job.schedule.repeatMinutes) minutes")
                    }
                } else {
                    HStack(spacing: 18) {
                        if job.schedule.frequency == .weekly {
                            Picker("Day", selection: $job.schedule.weekday) {
                                ForEach(Array(Calendar.current.weekdaySymbols.enumerated()), id: \.offset) { offset, name in
                                    Text(name).tag(offset + 1)
                                }
                            }
                            .fixedSize()
                        }
                        DatePicker("Time", selection: time, displayedComponents: .hourAndMinute)
                            .fixedSize()
                    }
                    Toggle("Skip calendar runs more than 5 minutes late", isOn: Binding(get: {
                        job.schedule.skipLateCalendarRuns == true
                    }, set: { job.schedule.skipLateCalendarRuns = $0 }))
                }
                Toggle("Wait up to a minute if the job is busy", isOn: Binding(get: {
                    job.schedule.waitWhenBusy == true
                }, set: { job.schedule.waitWhenBusy = $0 }))
                if job.kind == .cleanup {
                    Picker("Scheduled action", selection: $job.scheduledCleanupMode) {
                        ForEach(ScheduledCleanupMode.allCases) { mode in Text(mode.title).tag(mode) }
                    }
                    .fixedSize()
                    if job.scheduledCleanupMode == .preview {
                        Text("Each run saves matching paths and estimated sizes to History for review.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        Text("If a project folder is unavailable or the scan is incomplete, the scheduled cleanup is skipped.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                if needsReview {
                    Label("Preview these folder rules before enabling the schedule.", systemImage: "eye")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("Runs while you’re logged in, even when Cleanup is closed.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var notificationSettings: some View {
        Card(title: "Notifications", icon: "bell") {
            Toggle("Notify me when this job fails", isOn: $job.notifyOnFailures)
                .onChange(of: job.notifyOnFailures) { _, enabled in
                    if enabled && notificationPermission == .notDetermined { onRequestNotifications() }
                }
            if job.notifyOnFailures {
                switch notificationPermission {
                case .allowed:
                    Text("Open a failure notification to see the run in History.")
                        .font(.callout).foregroundStyle(.secondary)
                case .notDetermined:
                    Button("Allow Notifications", action: onRequestNotifications)
                case .denied:
                    Text("Allow Cleanup notifications in System Settings → Notifications.")
                        .font(.callout).foregroundStyle(.secondary)
                case .unavailable:
                    Text("Open the packaged Cleanup app to use notifications.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var time: Binding<Date> {
        Binding(get: {
            Calendar.current.date(bySettingHour: job.schedule.hour, minute: job.schedule.minute, second: 0, of: .now) ?? .now
        }, set: { value in
            let calendar = Calendar.current
            job.schedule.hour = calendar.component(.hour, from: value)
            job.schedule.minute = calendar.component(.minute, from: value)
        })
    }

    @ViewBuilder private func pathRows(paths: Binding<[String]>, empty: String) -> some View {
        if paths.wrappedValue.isEmpty {
            Text(empty).font(.callout).foregroundStyle(.secondary)
        } else {
            ForEach(paths.wrappedValue, id: \.self) { path in
                HStack(spacing: 8) {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text(path).lineLimit(1).truncationMode(.middle).help(path)
                    Spacer(minLength: 0)
                    Button { paths.wrappedValue.removeAll { $0 == path } } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(URL(fileURLWithPath: path).lastPathComponent)")
                }
                .font(.callout)
            }
        }
    }

    private func addOutputFolders() {
        let paths = chooseFolders(prompt: "Add out Folders", multiple: true)
        guard !paths.isEmpty else { return }
        let eligible = paths.filter { path in
            URL(fileURLWithPath: path).lastPathComponent == "out" && job.cleanup.roots.contains { root in
                path != root && path.hasPrefix(root == "/" ? root : root + "/")
            }
        }
        append(eligible, to: $job.cleanup.outFolders)
        if eligible.count != paths.count {
            let alert = NSAlert()
            alert.messageText = "Choose folders named out"
            alert.informativeText = "Output folders must be inside one of this job’s project folders."
            alert.runModal()
        }
    }

    private func appendFolders(to binding: Binding<[String]>, prompt: String) {
        append(chooseFolders(prompt: prompt, multiple: true), to: binding)
    }

    private func append(_ paths: [String], to binding: Binding<[String]>) {
        for path in paths where !binding.wrappedValue.contains(path) { binding.wrappedValue.append(path) }
    }

    private func chooseFolders(prompt: String, multiple: Bool) -> [String] {
        let panel = NSOpenPanel()
        panel.title = prompt
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = multiple
        guard panel.runModal() == .OK else { return [] }
        return panel.urls.map { canonicalPath($0.path) }
    }

    private func importScript() {
        let panel = NSOpenPanel()
        panel.title = "Import a Shell Script"
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let source = try String(contentsOf: url, encoding: .utf8)
            job.script.source = source
            if let shell = job.script.shebangShell { job.script.shell = shell }
        } catch {
            importError = error.localizedDescription
        }
    }
}
