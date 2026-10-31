import AppKit
import UserNotifications

/// Mac notifications and the dock badge for consoles that need attention.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    /// Called with the console's ID when the user clicks one of its notifications.
    var onOpen: ((UUID) -> Void)?
    /// Called with a workflow run's ID when the user clicks its notification.
    var onOpenRun: ((String) -> Void)?

    func setUp() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func post(title: String, body: String, tileID: UUID) {
        post(title: title, body: body, userInfo: ["tile": tileID.uuidString])
    }

    func post(title: String, body: String, runID: String) {
        post(title: title, body: body, userInfo: ["run": runID])
    }

    func post(title: String, body: String) {
        post(title: title, body: body, userInfo: [:])
    }

    private func post(title: String, body: String, userInfo: [String: String]) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = userInfo
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    func setBadge(count: Int) {
        NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        if let value = info["tile"] as? String, let id = UUID(uuidString: value) {
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                self.onOpen?(id)
            }
        } else if let runID = info["run"] as? String {
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                self.onOpenRun?(runID)
            }
        }
        completionHandler()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
