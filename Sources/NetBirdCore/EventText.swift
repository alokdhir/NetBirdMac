// Which daemon events to show and how to word them: same filters and wording
// as NetBird's tray (client/ui/tray_events.go, tray_session.go).
import Foundation

public enum EventText {
    public static func skip(_ e: Daemon_SystemEvent) -> Bool {
        let m = e.metadata
        if m["type"] == "policy_applied" { return true }
        if m["new_version_available"] != nil || m["progress_window"] != nil { return true }
        if e.category == .network && m["network"] == "::/0" { return true }
        return false
    }

    public static func title(_ e: Daemon_SystemEvent) -> String {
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
    public static func remaining(until d: Date, now: Date = Date()) -> String {
        let s = d.timeIntervalSince(now)
        if s < 60 { return "less than a minute" }
        func up(_ unit: Double) -> Int { Int((s / unit).rounded(.up)) }
        if s <= 59 * 60 { let m = up(60); return m == 1 ? "1 minute" : "\(m) minutes" }
        if s <= 23 * 3600 { let h = up(3600); return h == 1 ? "1 hour" : "\(h) hours" }
        let days = up(86400)
        return days == 1 ? "1 day" : "\(days) days"
    }
}
