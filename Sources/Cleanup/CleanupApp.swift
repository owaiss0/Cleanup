import AppKit
import CleanupCore
import SwiftUI
import UserNotifications

// Keep using the State property wrapper with standalone Command Line Tools.
typealias ViewState<Value> = State<Value>

@main
struct CleanupApp: App {
    @NSApplicationDelegateAdaptor(CleanupAppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Cleanup", id: "main") {
            WorkspaceView(appDelegate: appDelegate)
                .frame(minWidth: 820, minHeight: 600)
                .tint(Palette.accent)
        }
        .defaultSize(width: 1030, height: 740)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}

@MainActor
final class CleanupAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate, ObservableObject {
    @Published var notificationDestination: RunLocation?
    var showMainWindow: (() -> Void)?

    func applicationWillFinishLaunching(_ notification: Notification) {
        if FailureNotification.hasAppBundle { UNUserNotificationCenter.current().delegate = self }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                           willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                           didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let destination = RunLocation(notificationInfo: response.notification.request.content.userInfo) else { return }
        await MainActor.run {
            notificationDestination = destination
            showMainWindow?()
            NSApp.activate()
        }
    }
}

enum Palette {
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return dark ? NSColor(srgbRed: 0.50, green: 0.78, blue: 0.64, alpha: 1)
                    : NSColor(srgbRed: 0.13, green: 0.40, blue: 0.30, alpha: 1)
    })
    static let backdrop = Color(nsColor: .windowBackgroundColor)
    static let surface = Color(nsColor: .controlBackgroundColor)
}

struct JobIcon: View {
    let kind: JobKind
    var size: CGFloat = 36

    var body: some View {
        let color = kind == .cleanup ? Palette.accent : Color.indigo
        Image(systemName: kind.icon)
            .font(.system(size: size * 0.45, weight: .medium))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: size * 0.29))
            .accessibilityHidden(true)
    }
}

struct Card<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label(title, systemImage: icon)
                .font(.headline)
                .labelStyle(.titleAndIcon)
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.08))
        }
    }
}
