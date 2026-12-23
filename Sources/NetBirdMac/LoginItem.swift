// Open at Login. macOS owns this setting (System Settings > General > Login
// Items changes it too), so it's read again each time the menu opens.
import AppKit
import ServiceManagement

@Observable
@MainActor
final class LoginItem {
    private(set) var enabled = SMAppService.mainApp.status == .enabled

    init() {
        // An update puts a new bundle in the old one's place; registering
        // again points macOS at it.
        if enabled { try? SMAppService.mainApp.register() }
        NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("open at login: \(error)")
        }
        // Turned off in System Settings: only the user can turn it back on, there.
        if on, SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        refresh()
    }

    private func refresh() {
        let now = SMAppService.mainApp.status == .enabled
        if now != enabled { enabled = now }
    }
}
