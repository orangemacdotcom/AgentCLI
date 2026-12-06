import AppKit
import UserNotifications

/// Shows a macOS notification when a session you aren't looking at needs you: Claude asks
/// for permission or input, rings the bell, or ends on its own. Clicking it opens that tab.
final class SessionNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SessionNotifier()

    /// Called with the tab's id when a notification is clicked.
    var onOpenTab: ((UUID) -> Void)?

    private var center: UNUserNotificationCenter { .current() }
    /// Main thread only.
    private var askedForPermission = false
    /// Notifications waiting while macOS asks for permission. Main thread only.
    private var pending: [UNNotificationRequest] = []

    func start() {
        center.delegate = self
    }

    /// Posts a notification for a tab. macOS asks for permission the first time one is needed,
    /// not at launch. Call on main.
    func post(title: String, body: String, tabID: UUID) {
        guard AppSettings.shared.notifyWhenNeeded else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = tabID.uuidString
        content.userInfo = ["tab": tabID.uuidString]
        // One notification per tab: a newer one replaces the older.
        let request = UNNotificationRequest(identifier: tabID.uuidString, content: content, trigger: nil)
        center.getNotificationSettings { settings in
            DispatchQueue.main.async { self.deliver(request, status: settings.authorizationStatus) }
        }
    }

    private func deliver(_ request: UNNotificationRequest, status: UNAuthorizationStatus) {
        switch status {
        case .authorized, .provisional:
            center.add(request)
        case .notDetermined:
            // Anything posted while the permission prompt is up waits for the answer.
            pending.removeAll { $0.identifier == request.identifier }
            pending.append(request)
            guard !askedForPermission else { return }
            askedForPermission = true
            center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                DispatchQueue.main.async {
                    if granted { self.pending.forEach { self.center.add($0) } }
                    self.pending = []
                }
            }
        default:
            break
        }
    }

    /// Removes a tab's notification once you've looked at it.
    func clear(tabID: UUID) {
        pending.removeAll { $0.identifier == tabID.uuidString }
        center.removeDeliveredNotifications(withIdentifiers: [tabID.uuidString])
    }

    // MARK: UNUserNotificationCenterDelegate

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // The app can be frontmost while the session is in another tab or window: still show it.
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if let id = (response.notification.request.content.userInfo["tab"] as? String).flatMap(UUID.init) {
            DispatchQueue.main.async { self.onOpenTab?(id) }
        }
        completionHandler()
    }
}
