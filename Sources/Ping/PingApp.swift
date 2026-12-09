import AppKit
import SwiftUI
import UserNotifications

/// Shows notifications as banners while the app itself is frontmost; without a
/// delegate they are posted silently — exactly when a loss alert matters most.
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationPresenter()

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Unbundled runs (`swift run`) have no notification center to attach to.
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().delegate = NotificationPresenter.shared
    }

    // Single-window utility: closing the window quits instead of leaving an empty app in the Dock.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct PingApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // Needed when launched as a bare executable (`swift run`) rather than from a .app bundle.
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    var body: some Scene {
        // `Window` instead of `WindowGroup`: a second window would be a fully
        // independent instance (its own view model and sessions), which
        // contradicts the single-window design.
        Window("Ping", id: "main") {
            ContentView()
        }
    }
}
