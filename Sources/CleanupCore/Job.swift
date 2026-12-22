import Foundation

#if !arch(arm64)
#error("Cleanup requires an Apple silicon Mac with an M1 or newer chip.")
#endif

public enum JobKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case cleanup, script

    public var id: String { rawValue }
    public var title: String { self == .cleanup ? "Folder Cleanup" : "Shell Script" }
    public var icon: String { self == .cleanup ? "folder.badge.minus" : "terminal" }
}

public enum Frequency: String, Codable, CaseIterable, Identifiable, Sendable {
    case manual, daily, weekly, weekdays, interval

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .manual: "Manual only"
        case .daily: "Daily"
        case .weekly: "Weekly"
        case .weekdays: "Weekdays"
        case .interval: "Every N minutes"
        }
    }
}

public enum ScheduledCleanupMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case preview, moveToTrash

    public var id: String { rawValue }
    public var title: String { self == .preview ? "Preview only" : "Move to Trash" }
}

public struct Schedule: Codable, Equatable, Sendable {
    public var frequency: Frequency = .manual
    public var enabled = false
    public var hour = 21
    public var minute = 0
    public var weekday = 1
    public var intervalMinutes: Int?
    public var skipLateCalendarRuns: Bool?
    public var waitWhenBusy: Bool?

    public var isActive: Bool { enabled && frequency != .manual }

    public var launchCalendar: [String: Int] {
        var interval = ["Hour": hour, "Minute": minute]
        if frequency == .weekly { interval["Weekday"] = weekday - 1 }
        return interval
    }

    var calendarArgument: Any {
        if frequency == .weekdays {
            return (1...5).map { ["Hour": hour, "Minute": minute, "Weekday": $0] }
        }
        return launchCalendar
    }

    public var repeatMinutes: Int { intervalMinutes ?? 60 }

    public func nextDate(after date: Date = .now, calendar: Calendar = .current) -> Date? {
        guard isActive, frequency != .interval else { return nil }
        return calendarDates(from: date, direction: .forward, calendar: calendar).min()
    }

    func isLate(at date: Date, calendar: Calendar = .current) -> Bool {
        guard skipLateCalendarRuns == true, frequency != .interval,
              let slot = calendarDates(from: date.addingTimeInterval(1), direction: .backward,
                                       calendar: calendar).max() else { return false }
        return date.timeIntervalSince(slot) > 5 * 60
    }

    private func calendarDates(from date: Date, direction: Calendar.SearchDirection, calendar: Calendar) -> [Date] {
        let days: [Int?]
        switch frequency {
        case .weekly: days = [weekday]
        case .weekdays: days = [2, 3, 4, 5, 6]
        default: days = [nil]
        }
        return days.compactMap { day in
            calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute, second: 0, weekday: day),
                              matchingPolicy: .nextTime, direction: direction)
        }
    }
}

public enum Shell: String, Codable, CaseIterable, Identifiable, Sendable {
    case zsh, bash, sh

    public var id: String { rawValue }
    public var path: String { "/bin/\(rawValue)" }
}

public struct CleanupOptions: Codable, Equatable, Sendable {
    public var roots: [String] = []
    public var exclusions: [String] = []
    public var outFolders: [String] = []
    public var includeNodeModules = true
    public var minimumAgeDays = 7
    public var presets: Set<CleanupPreset>?
    var customFolderNames: Set<String>?
    var toolCacheScan: ToolCacheScan?
}

public enum CleanupPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case next = ".next"
    case dist
    case python = "__pycache__"
    case rust = "target"
    case swiftPM = ".build"
    case svelteKit = ".svelte-kit"
    case nuxt = ".nuxt"
    case nuxtOutput = ".output"
    case pytest = ".pytest_cache"
    case ruff = ".ruff_cache"
    case mypy = ".mypy_cache"
    case gradleCache = ".gradle"
    case gradleBuild = "build"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .next: "Next.js builds (.next)"
        case .dist: "JavaScript build output (dist)"
        case .python: "Python bytecode (__pycache__)"
        case .rust: "Cargo builds (target)"
        case .swiftPM: "SwiftPM builds (.build)"
        case .svelteKit: "SvelteKit builds (.svelte-kit)"
        case .nuxt: "Nuxt generated files (.nuxt)"
        case .nuxtOutput: "Nuxt production output (.output)"
        case .pytest: "pytest cache (.pytest_cache)"
        case .ruff: "Ruff cache (.ruff_cache)"
        case .mypy: "mypy cache (.mypy_cache)"
        case .gradleCache: "Gradle project cache (.gradle)"
        case .gradleBuild: "Gradle build output (build)"
        }
    }
}

public struct ScriptOptions: Codable, Equatable, Sendable {
    public var shell: Shell = .zsh
    public var source = ""
    public var workingDirectory = ""
    public var timeoutMinutes: Int?
    public var environment: [String: String]?

    public var shebangShell: Shell? { shebang?.shell }

    private var shebang: (shell: Shell?, arguments: [String])? {
        guard let line = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).first,
              line.hasPrefix("#!") else { return nil }
        var tokens = line.dropFirst(2).split(whereSeparator: \.isWhitespace).map(String.init)
        if tokens.first.map({ URL(fileURLWithPath: $0).lastPathComponent }) == "env" {
            tokens.removeFirst()
            if tokens.first == "-S" { tokens.removeFirst() }
        }
        let interpreter = tokens.first.flatMap { Shell(rawValue: URL(fileURLWithPath: $0).lastPathComponent) }
        return (interpreter, Array(tokens.dropFirst()))
    }

    func interpreterArguments() throws -> [String] {
        guard let shebang else { return [] }
        guard let interpreter = shebang.shell else {
            throw CleanupError.message("Choose a Bash, Zsh, or POSIX shell script, or remove its unsupported shebang.")
        }
        guard interpreter == shell else { return [] }
        var arguments = shebang.arguments[...]
        while let argument = arguments.popFirst() {
            if argument == "-o" || argument == "+o" {
                if let option = arguments.popFirst(),
                   !option.isEmpty, option.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "_") }) { continue }
            } else if ["--noprofile", "--norc", "--posix", "--no-rcs", "--no-globalrcs"].contains(argument) {
                continue
            } else if argument.count > 1, argument.first == "-" || argument.first == "+",
                      argument.dropFirst().allSatisfy({ "aBCEefhkmnPptuvx".contains($0) }) {
                continue
            }
            throw CleanupError.message("Unsupported option in the shell script’s shebang. Set shell options in the script body.")
        }
        return shebang.arguments
    }
}

public struct Job: Identifiable, Codable, Equatable, Sendable {
    public var id = UUID()
    public var name: String
    public var kind: JobKind
    public var cleanup = CleanupOptions()
    public var script = ScriptOptions()
    public var schedule = Schedule()
    public var scheduledCleanupMode = ScheduledCleanupMode.preview
    public var notifyOnFailures = false

    public init(kind: JobKind) {
        self.kind = kind
        name = kind.title
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, cleanup, script, schedule, scheduledCleanupMode, previewScheduleEnabled, notifyOnFailures
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        kind = try values.decode(JobKind.self, forKey: .kind)
        cleanup = try values.decode(CleanupOptions.self, forKey: .cleanup)
        script = try values.decode(ScriptOptions.self, forKey: .script)
        schedule = try values.decode(Schedule.self, forKey: .schedule)
        // v0.1 only supported cleanup schedules that move folders to Trash.
        scheduledCleanupMode = try values.decodeIfPresent(ScheduledCleanupMode.self, forKey: .scheduledCleanupMode)
            ?? (schedule.frequency == .manual ? .preview : .moveToTrash)
        if kind == .cleanup && scheduledCleanupMode == .preview,
           try values.decodeIfPresent(Bool.self, forKey: .previewScheduleEnabled) == true {
            schedule.enabled = true
        }
        notifyOnFailures = try values.decodeIfPresent(Bool.self, forKey: .notifyOnFailures) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encode(kind, forKey: .kind)
        try values.encode(cleanup, forKey: .cleanup)
        try values.encode(script, forKey: .script)
        try values.encode(scheduledCleanupMode, forKey: .scheduledCleanupMode)
        try values.encode(notifyOnFailures, forKey: .notifyOnFailures)
        var compatibleSchedule = schedule
        if kind == .cleanup && scheduledCleanupMode == .preview && schedule.isActive {
            // A v0.1 runner sharing this data directory must never treat a preview as a cleanup.
            compatibleSchedule.enabled = false
            try values.encode(true, forKey: .previewScheduleEnabled)
        }
        try values.encode(compatibleSchedule, forKey: .schedule)
    }

    public func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CleanupError.message("Give this job a name.")
        }
        guard (0...23).contains(schedule.hour), (0...59).contains(schedule.minute),
              (1...7).contains(schedule.weekday), (1...1440).contains(schedule.repeatMinutes) else {
            throw CleanupError.message("Choose a valid schedule time.")
        }
        switch kind {
        case .cleanup:
            guard cleanup.customFolderNames?.isEmpty != false, cleanup.toolCacheScan == nil else {
                throw CleanupError.message("Custom folder names and tool caches are available in Quick Scan.")
            }
            try cleanup.validate()
        case .script:
            guard !script.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CleanupError.message("Enter or import a shell script.")
            }
            guard script.workingDirectory.isEmpty || script.workingDirectory.hasPrefix("/") else {
                throw CleanupError.message("Choose an absolute working directory for the script.")
            }
            if let minutes = script.timeoutMinutes, !(1...1440).contains(minutes) {
                throw CleanupError.message("Set the script timeout to between 1 and 1440 minutes.")
            }
            for (key, value) in script.environment ?? [:] {
                guard let first = key.first, first.isASCII, first.isLetter || first == "_",
                      key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }),
                      !value.contains("\0") else {
                    throw CleanupError.message("Use shell variable names and text values for the script’s environment.")
                }
            }
            _ = try script.interpreterArguments()
        }
    }
}

public enum CleanupError: LocalizedError {
    case message(String)
    case scanFailure(String)
    case trashAccessRequired(String)
    case busy

    public var errorDescription: String? {
        switch self {
        case .message(let message), .scanFailure(let message): message
        case .trashAccessRequired: "macOS blocked access to this Trash item. You can also use Put Back in Finder."
        case .busy: "This job is already running. Try again when it finishes."
        }
    }
}

public enum RunTrigger: String, Codable, Sendable {
    case manual, scheduled
    public var title: String { rawValue.capitalized }
}

public struct RunRecord: Identifiable, Codable, Sendable {
    public var id = UUID()
    public var started: Date = .now
    public var finished: Date?
    public var trigger: RunTrigger
    public var exitCode: Int32?
    public var summary = "Running…"
    public var output = ""
    public var preview: ScheduledPreview?
    public var trashedFolders: [TrashedFolder]?
    public var disposition: RunDisposition?
    var pendingTrashMove: TrashMove?

    public var pendingTrashFolder: TrashedFolder? { pendingTrashMove?.record(in: nil) }
    public var canDelete: Bool {
        finished != nil && pendingTrashMove == nil
            && trashedFolders?.contains(where: { $0.restoredAt == nil }) != true
    }

    public init(trigger: RunTrigger) { self.trigger = trigger }
}

public enum RunDisposition: String, Codable, Sendable {
    case skipped, interrupted, cancelled, timedOut
}

public struct ScheduledPreview: Codable, Sendable {
    public let options: CleanupOptions
    public let result: ScanResult
}
