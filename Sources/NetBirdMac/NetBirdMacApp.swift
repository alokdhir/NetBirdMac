// netbird-mac: native menu bar client for the NetBird daemon. No window;
// everything lives in the menu.
import AppKit
import NetBirdCore
import ServiceManagement
import SwiftUI

@main
struct NetBirdMacApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            AppMenu(model: model)
        } label: {
            Image(nsImage: Icons.tray(model.trayIcon))
        }
    }
}

extension AppModel {
    var trayIcon: Icons.Tray {
        if lastError != nil { return .error }
        switch phase {
        case .daemonDown: return .error
        case .idle: return .disconnected
        case .connecting: return .connecting
        case .connected: return .connected
        case .needsLogin: return busy ? .connecting : .needsLogin
        }
    }

    /// The first line of the menu: color and words.
    var statusLine: (color: NSColor, text: String) {
        if waitingForBrowser { return (.systemOrange, "Waiting for sign-in in your browser…") }
        switch phase {
        case .daemonDown: return (.systemRed, "NetBird daemon isn't running")
        case .idle: return (.systemGray, busy ? "Connecting…" : "Disconnected")
        case .connecting: return (.systemOrange, "Connecting…")
        case .connected: return (.systemGreen, "Connected")
        case .needsLogin(let why):
            switch why {
            case "SessionExpired": return (.systemOrange, "Session expired")
            case "LoginFailed": return (.systemRed, "Sign-in failed")
            default: return (.systemOrange, "Sign-in required")
            }
        }
    }

    var canConnect: Bool {
        switch phase {
        case .idle, .needsLogin: return !busy
        default: return false
        }
    }

    var canDisconnect: Bool {
        switch phase {
        case .connected, .connecting: return true
        default: return false
        }
    }
}

struct AppMenu: View {
    let model: AppModel
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        let line = model.statusLine
        Label {
            Text(line.text)
        } icon: {
            Image(nsImage: Icons.dot(line.color))
        }
        if let err = model.lastError {
            Text(err)
        }
        if let st = model.status, model.phase == .connected {
            let fs = st.fullStatus
            info(fs.localPeerState.fqdn)
            info(fs.localPeerState.ip)
            let up = fs.peers.filter { $0.connStatus == "Connected" }.count
            info("\(up) of \(fs.peers.count) peer\(fs.peers.count == 1 ? "" : "s") connected")
            if st.hasSessionExpiresAt {
                info(Self.sessionLine(st.sessionExpiresAt.date))
            }
        }
        Divider()
        if model.waitingForBrowser {
            Button("Cancel Sign-in") { model.cancelConnect() }
        } else if model.canDisconnect {
            Button("Disconnect") { model.disconnect() }
        } else {
            Button(model.phase == .idle ? "Connect" : "Sign In…") { model.connect() }
                .disabled(!model.canConnect)
        }
        Divider()
        Toggle("Open at Login", isOn: $openAtLogin)
            .onChange(of: openAtLogin) { _, on in
                do {
                    if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                } catch {
                    openAtLogin = SMAppService.mainApp.status == .enabled
                }
            }
        Button("Quit") { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }

    /// Information only: an empty action keeps the normal font, where a
    /// disabled item would be greyed out.
    @ViewBuilder
    private func info(_ s: String) -> some View {
        if !s.isEmpty {
            Button(s) {}
        }
    }

    static func sessionLine(_ d: Date) -> String {
        let left = d.timeIntervalSinceNow
        if left <= 0 { return "Session expired" }
        let f = DateComponentsFormatter()
        f.allowedUnits = left >= 3600 ? [.hour, .minute] : [.minute]
        f.unitsStyle = .abbreviated
        return "Session expires in \(f.string(from: left) ?? "?")"
    }
}
