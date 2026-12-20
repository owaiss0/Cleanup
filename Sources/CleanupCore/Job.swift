import Foundation

public enum JobKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case cleanup, script

    public var id: String { rawValue }
    public var title: String { self == .cleanup ? "Folder Cleanup" : "Shell Script" }
    public var icon: String { self == .cleanup ? "folder.badge.minus" : "terminal" }
}

public enum Frequency: String, Codable, CaseIterable, Identifiable, Sendable {
    case manual, daily, weekly

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .manual: "Manual only"
        case .daily: "Daily"
        case .weekly: "Weekly"
        }
    }
}

public struct Schedule: Codable, Equatable, Sendable {
    public var frequency: Frequency = .manual
    public var enabled = false
    public var hour = 21
    public var minute = 0
    public var weekday = 1

    public var isActive: Bool { enabled && frequency != .manual }

    public var launchCalendar: [String: Int] {
        var interval = ["Hour": hour, "Minute": minute]
        if frequency == .weekly { interval["Weekday"] = weekday - 1 }
        return interval
    }

    public func nextDate(after date: Date = .now, calendar: Calendar = .current) -> Date? {
        guard isActive else { return nil }
        var components = DateComponents(hour: hour, minute: minute, second: 0)
        if frequency == .weekly { components.weekday = weekday }
        return calendar.nextDate(after: date, matching: components, matchingPolicy: .nextTime)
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
}

public struct ScriptOptions: Codable, Equatable, Sendable {
    public var shell: Shell = .zsh
    public var source = ""
    public var workingDirectory = ""
}

public struct Job: Identifiable, Codable, Equatable, Sendable {
    public var id = UUID()
    public var name: String
    public var kind: JobKind
    public var cleanup = CleanupOptions()
    public var script = ScriptOptions()
    public var schedule = Schedule()

    public init(kind: JobKind) {
        self.kind = kind
        name = kind.title
    }

    public func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CleanupError.message("Give this job a name.")
        }
        guard (0...23).contains(schedule.hour), (0...59).contains(schedule.minute),
              (1...7).contains(schedule.weekday) else {
            throw CleanupError.message("Choose a valid schedule time.")
        }
        switch kind {
        case .cleanup:
            try cleanup.validate()
        case .script:
            guard !script.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CleanupError.message("Enter or import a shell script.")
            }
            guard script.workingDirectory.isEmpty || script.workingDirectory.hasPrefix("/") else {
                throw CleanupError.message("Choose an absolute working directory for the script.")
            }
        }
    }
}

public enum CleanupError: LocalizedError {
    case message(String)
    case busy

    public var errorDescription: String? {
        switch self {
        case .message(let message): message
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

    public init(trigger: RunTrigger) { self.trigger = trigger }
}
