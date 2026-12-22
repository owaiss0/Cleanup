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
                .frame(minWidth: 840, minHeight: 580)
                .tint(Palette.accent)
        }
        .defaultSize(width: 1050, height: 740)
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
    static let inset = Color(nsColor: .textBackgroundColor)
    static let border = Color(nsColor: .separatorColor)
}

struct JobIcon: View {
    let kind: JobKind
    var size: CGFloat = 36

    var body: some View {
        let color = kind == .cleanup ? Palette.accent : Color.blue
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
            Label {
                Text(title).font(.headline)
            } icon: {
                Image(systemName: icon).foregroundStyle(Palette.accent)
            }
            .accessibilityAddTraits(.isHeader)
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.border.opacity(0.45))
                .allowsHitTesting(false)
        }
    }
}

struct WorkspaceSearchField: View {
    let prompt: String
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .accessibilityLabel(prompt)
                .focused($focused)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .font(.callout)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(Palette.inset, in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(focused ? Palette.accent : Palette.border.opacity(0.55))
                .allowsHitTesting(false)
        }
    }
}

struct FolderPathLabel: View {
    let path: String
    var displayName: String?

    var body: some View {
        let url = URL(fileURLWithPath: path)
        VStack(alignment: .leading, spacing: 3) {
            Text(displayName ?? (url.lastPathComponent.isEmpty ? path : url.lastPathComponent))
                .font(.callout.weight(.medium))
                .lineLimit(1)
            Text(displayName == nil ? url.deletingLastPathComponent().path : path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .help(path)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(path)
    }
}
