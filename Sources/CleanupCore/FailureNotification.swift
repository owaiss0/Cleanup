import Foundation
import UserNotifications

public enum NotificationPermission: Sendable {
    case unavailable, notDetermined, denied, allowed
}

public struct RunLocation: Equatable, Sendable {
    public let jobID: UUID
    public let runID: UUID

    public init?(notificationInfo: [AnyHashable: Any]) {
        guard let job = notificationInfo["jobID"] as? String, let jobID = UUID(uuidString: job),
              let run = notificationInfo["runID"] as? String, let runID = UUID(uuidString: run) else { return nil }
        self.jobID = jobID
        self.runID = runID
    }
}

public struct FailureNotification: Sendable {
    public let jobID: UUID
    public let runID: UUID
    public let title: String
    public let body: String

    public init?(job: Job, run: RunRecord) {
        guard job.notifyOnFailures, run.disposition != .cancelled, let code = run.exitCode, code != 0 else { return nil }
        jobID = job.id
        runID = run.id
        title = job.name
        body = run.summary
    }

    public static var hasAppBundle: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    public static func permission() async -> NotificationPermission {
        guard hasAppBundle else { return .unavailable }
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized, .provisional: return .allowed
        case .denied: return .denied
        @unknown default: return .unavailable
        }
    }

    public static func requestPermission() async throws -> NotificationPermission {
        guard hasAppBundle else { return .unavailable }
        _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
        return await permission()
    }

    public func deliver() async throws {
        guard await Self.permission() == .allowed else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = "Cleanup job needs attention"
        content.body = body
        content.userInfo = ["jobID": jobID.uuidString, "runID": runID.uuidString]
        try await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: runID.uuidString, content: content, trigger: nil)
        )
    }
}
