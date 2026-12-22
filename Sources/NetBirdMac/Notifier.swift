// macOS notifications from the daemon's SubscribeEvents stream and session
// state, mirroring NetBird's tray (client/ui/tray_events.go, tray_session.go):
//   - session warning (T-10 min, final T-2 min) with Extend now / Dismiss
//   - session expired / deadline rejected, with Sign In
//   - every other event that carries a user message ("Warning: DNS", …)
// Clicking a notification never opens a window: Extend/Sign In open only the
// browser (the bug NetBird discussion #9077 is about).
import AppKit
import NetBirdCore
import UserNotifications

@MainActor
final class Notifier: NSObject {
    static let categorySession = "netbird-session"
    static let actionExtend = "extend-now"
    static let actionDismiss = "dismiss"
    static let actionSignIn = "sign-in"
    static let categoryExpired = "netbird-expired"
    static let categoryUpdate = "netbird-update"
    static let actionUpdate = "update"

    private let center = UNUserNotificationCenter.current()
    weak var model: AppModel?

    func start(model: AppModel) {
        self.model = model
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Self.categorySession,
                actions: [
                    UNNotificationAction(identifier: Self.actionExtend, title: "Extend now"),
                    UNNotificationAction(identifier: Self.actionDismiss, title: "Dismiss"),
                ], intentIdentifiers: []),
            UNNotificationCategory(
                identifier: Self.categoryExpired,
                actions: [UNNotificationAction(identifier: Self.actionSignIn, title: "Sign In")],
                intentIdentifiers: []),
            UNNotificationCategory(
                identifier: Self.categoryUpdate,
                actions: [UNNotificationAction(identifier: Self.actionUpdate, title: "Update")],
                intentIdentifiers: []),
        ])
        // `open -a NetBirdMac --args --notify-test` posts a sample session
        // warning (its Extend button runs the real extend flow) and a DNS notice.
        let test = CommandLine.arguments.contains("--notify-test")
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted, test else { return }
            Task { @MainActor in
                self.post(id: "netbird-session-warning", title: "Session expires soon",
                          body: "Your NetBird session expires in 10 minutes. Click Extend now to renew. (test)",
                          category: Self.categorySession)
                self.post(id: "netbird-dns", title: "Warning: DNS",
                          body: "Unable to reach one or more DNS servers. (test)")
            }
        }
    }

    // MARK: events

    /// Routes one daemon SystemEvent. `enabled` is the daemon's notifications
    /// setting; critical events and session prompts ignore it, as in NetBird.
    func handle(_ e: Daemon_SystemEvent, enabled: Bool) {
        let meta = e.metadata
        if e.category == .system, meta["type"] == "config_changed" {
            Task { await model?.refreshLists() }
            return
        }
        if e.category == .approval { return }  // SSH/VNC approval prompts: servers are off here
        if meta["session_deadline_rejected"] != nil {
            post(id: "netbird-session-expired", title: "Session deadline rejected",
                 body: "The server sent an invalid session deadline. Please sign in again.", category: Self.categoryExpired)
            return
        }
        if meta["session_warning"] == "true" {
            let deadline = meta["session_expires_at"].flatMap { ISO8601DateFormatter().date(from: $0) }
            let body = deadline.map { "Your NetBird session expires in \(Self.remaining($0)). Click Extend now to renew." }
                ?? "Your NetBird session is about to expire. Click Extend now to renew."
            // The final (T-2 min) warning replaces the first one.
            post(id: "netbird-session-warning", title: "Session expires soon", body: body, category: Self.categorySession)
            return
        }
        if e.userMessage.isEmpty || Self.skip(e) { return }
        guard enabled || e.severity == .critical else { return }
        var body = e.userMessage
        if let id = meta["id"], !id.isEmpty { body += " ID: \(id)" }
        // DNS warnings and their "reachable again" follow-up share an ID, so
        // recovery replaces the warning instead of stacking under it.
        let id = e.category == .dns ? "netbird-dns" : "netbird-event-\(e.id)"
        post(id: id, title: Self.title(e), body: body)
    }

    func sessionExpired() {
        center.removeDeliveredNotifications(withIdentifiers: ["netbird-session-warning"])
        post(id: "netbird-session-expired", title: "NetBird session expired",
             body: "Your NetBird session has expired. Please sign in again.", category: Self.categoryExpired)
    }

    func clearSessionNotices() {
        center.removeDeliveredNotifications(withIdentifiers: ["netbird-session-warning", "netbird-session-expired"])
    }

    func extendResult(_ error: String?) {
        if let error {
            post(id: "netbird-session-extend", title: "Failed to extend NetBird session", body: error)
        } else {
            clearSessionNotices()
            post(id: "netbird-session-extend", title: "NetBird session extended", body: "Your session has been refreshed.")
        }
    }

    func postUpdate(version: String) {
        post(id: "netbird-update-\(version)", title: "NetBirdMac \(version) is available",
             body: "Click to update. Your NetBird connection stays up.", category: Self.categoryUpdate)
    }

    func post(id: String, title: String, body: String, category: String? = nil) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        if let category { c.categoryIdentifier = category }
        center.add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    // MARK: helpers (same filters and wording as NetBird's tray)

    static func skip(_ e: Daemon_SystemEvent) -> Bool {
        let m = e.metadata
        if m["type"] == "policy_applied" { return true }
        if m["new_version_available"] != nil || m["progress_window"] != nil { return true }
        if e.category == .network && m["network"] == "::/0" { return true }
        return false
    }

    static func title(_ e: Daemon_SystemEvent) -> String {
        let sev = switch e.severity {
        case .warning: "Warning"
        case .error: "Error"
        case .critical: "Critical"
        default: "Info"
        }
        let cat = switch e.category {
        case .network: "Network"
        case .dns: "DNS"
        case .authentication: "Authentication"
        case .connectivity: "Connectivity"
        case .approval: "Approval"
        default: "System"
        }
        return "\(sev): \(cat)"
    }

    /// Largest unit, rounded up ("10 minutes", "less than a minute").
    static func remaining(_ d: Date) -> String {
        let s = d.timeIntervalSinceNow
        if s < 60 { return "less than a minute" }
        func up(_ unit: Double) -> Int { Int((s / unit).rounded(.up)) }
        if s <= 59 * 60 { let m = up(60); return m == 1 ? "1 minute" : "\(m) minutes" }
        if s <= 23 * 3600 { let h = up(3600); return h == 1 ? "1 hour" : "\(h) hours" }
        let days = up(86400)
        return days == 1 ? "1 day" : "\(days) days"
    }
}

extension Notifier: UNUserNotificationCenterDelegate {
    // A menu bar app always counts as frontmost; without this banners are swallowed.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let category = response.notification.request.content.categoryIdentifier
        let action = response.actionIdentifier
        await MainActor.run {
            guard let model = self.model else { return }
            switch (category, action) {
            case (Self.categorySession, Self.actionExtend), (Self.categorySession, UNNotificationDefaultActionIdentifier):
                model.extendSession()
            case (Self.categorySession, Self.actionDismiss):
                model.dismissSessionWarning()
            case (Self.categoryExpired, Self.actionSignIn), (Self.categoryExpired, UNNotificationDefaultActionIdentifier):
                model.connect()
            case (Self.categoryUpdate, Self.actionUpdate), (Self.categoryUpdate, UNNotificationDefaultActionIdentifier):
                Updater.shared.update()
            default:
                break  // informational: no window, nothing to open
            }
        }
    }
}
