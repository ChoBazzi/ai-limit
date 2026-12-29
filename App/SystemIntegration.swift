import AppKit
import Network
import ServiceManagement
import UserNotifications

enum LoginItemStatus { case off, on, needsApproval }

@MainActor
protocol LoginItemControlling {
    var status: LoginItemStatus { get }
    func setEnabled(_ enabled: Bool) throws
    func openSystemSettings()
}

@MainActor
struct SystemLoginItem: LoginItemControlling {
    var status: LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .needsApproval
        default: .off
        }
    }
    func setEnabled(_ enabled: Bool) throws {
        if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}

@MainActor
protocol ConnectivityMonitoring: AnyObject {
    /// Reports the current state once, then every change.
    func start(_ changed: @escaping @MainActor (Bool) -> Void)
    func stop()
}

@MainActor
final class SystemConnectivity: ConnectivityMonitoring {
    private var monitor: NWPathMonitor?
    func start(_ changed: @escaping @MainActor (Bool) -> Void) {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            // Connections on demand (VPN) count as reachable; only a definite outage pauses queries.
            let online = path.status != .unsatisfied
            Task { @MainActor in changed(online) }
        }
        monitor.start(queue: DispatchQueue(label: "dev.bazzi.ai-limit.connectivity", qos: .utility))
        self.monitor = monitor
    }
    func stop() { monitor?.cancel(); monitor = nil }
}

@MainActor
protocol AlertDelivering: AnyObject {
    func activate()
    func requestAuthorization() async -> Bool
    func isAuthorized() async -> Bool
    /// Replaces the account's previous notification.
    func deliver(accountID: String, title: String, body: String, link: URL)
    func withdraw(accountIDs: [String])
    func openSystemSettings()
}

@MainActor
final class SystemNotifier: NSObject, AlertDelivering, UNUserNotificationCenterDelegate {
    private var center: UNUserNotificationCenter { .current() }
    private static func identifier(_ accountID: String) -> String { "quota." + accountID }

    /// Must run before launch finishes to receive the click that started the app.
    func activate() { center.delegate = self }
    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }
    func isAuthorized() async -> Bool {
        await center.notificationSettings().authorizationStatus == .authorized
    }
    func deliver(accountID: String, title: String, body: String, link: URL) {
        let content = UNMutableNotificationContent()
        content.title = title; content.body = body; content.sound = .default
        content.threadIdentifier = accountID
        content.userInfo = ["link": link.absoluteString]
        center.add(UNNotificationRequest(identifier: Self.identifier(accountID), content: content, trigger: nil))
    }
    func withdraw(accountIDs: [String]) {
        center.removeDeliveredNotifications(withIdentifiers: accountIDs.map(Self.identifier))
    }
    func openSystemSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=" + id) else { return }
        NSWorkspace.shared.open(url)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        // The same route as a widget click, addressed to this copy of the app.
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let text = response.notification.request.content.userInfo["link"] as? String, let url = URL(string: text), url.scheme == "ailimit" {
            NSWorkspace.shared.open([url], withApplicationAt: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
        }
        completionHandler()
    }
}
