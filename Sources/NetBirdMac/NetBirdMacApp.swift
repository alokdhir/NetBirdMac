// NetBirdMac: native menu bar client for the NetBird daemon. No window;
// everything lives in the menu.
import AppKit
import NetBirdCore
import SwiftUI

@main
struct NetBirdMacApp: App {
    @State private var model: AppModel
    @State private var settings: SettingsModel

    init() {
        // `NetBirdMac.app/Contents/MacOS/NetBirdMac --update-test` downloads
        // and verifies the latest release, then exits.
        if CommandLine.arguments.contains("--update-test") { exit(Updater.selfTest()) }
        let m = AppModel()
        _model = State(initialValue: m)
        _settings = State(initialValue: SettingsModel(app: m))
    }

    var body: some Scene {
        MenuBarExtra {
            AppMenu(model: model)
        } label: {
            Image(nsImage: Icons.tray(model.trayIcon))
        }
        Settings {
            SettingsView(model: settings)
        }
    }
}

/// Opens the Settings window and brings it forward (a menu bar app isn't
/// active, so without activate() the window opens behind everything).
struct SettingsButton: View {
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        Button("Settings…") {
            NSApp.activate()
            openSettings()
        }
        .keyboardShortcut(",")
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
        // Never signed in is just disconnected (the menu says why). NetBird's
        // needs-login icon is the same X as its error icon, so it's only for
        // a session that ran out.
        case .needsLogin(let why):
            if busy { return .connecting }
            switch why {
            case "SessionExpired": return .needsLogin
            case "LoginFailed": return .error
            default: return .disconnected
            }
        }
    }

    /// The first line of the menu: color and words.
    var statusLine: (color: NSColor, text: String) {
        if waitingForBrowser { return (.systemOrange, "Waiting for sign-in in your browser…") }
        switch phase {
        case .daemonDown: return (.systemRed, daemonInstalled ? "NetBird daemon isn't running" : "NetBird isn't installed")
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

    var needsInstall: Bool {
        if case .daemonDown = phase { return !daemonInstalled }
        return false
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

    // NetBird's tray layout, minus the window items and the exit-node picker
    // (exit nodes follow the server's route settings).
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
        Divider()
        if model.waitingForBrowser {
            Button("Cancel Sign-in") { model.cancelConnect() }
        } else if model.needsInstall {
            InstallMenu(installer: model.installer)
        } else if model.canDisconnect {
            Button("Disconnect") { model.disconnect() }
        } else {
            Button(model.phase == .idle ? "Connect" : "Sign In…") { model.connect() }
                .disabled(!model.canConnect)
        }
        Divider()
        Menu(model.activeProfileLabel) {
            ForEach(model.profiles, id: \.id) { p in
                Toggle(model.label(p), isOn: Binding(get: { p.isActive }, set: { _ in model.switchProfile(p) }))
            }
        }
        .disabled(model.profiles.isEmpty || model.busy || model.switching)
        if let email = model.email {
            Text("(\(email))")
        }
        if let st = model.status, st.hasSessionExpiresAt, model.phase == .connected {
            Text(Self.sessionLine(st.sessionExpiresAt.date))
            Button(model.extending ? "Restart Sign-in…" : "Extend Session…") { model.extendSession() }
        }
        UpdateMenu(updater: Updater.shared)
        if let v = model.installer.available, !model.needsInstall {
            Divider()
            InstallMenu(installer: model.installer, update: v)
        }
        Divider()
        SettingsButton()
        Toggle("Notifications", isOn: Binding(get: { model.notificationsEnabled }, set: { model.setNotifications($0) }))
        Toggle("Open at Login", isOn: Binding(get: { model.loginItem.enabled }, set: { model.loginItem.set($0) }))
        Divider()
        Button("Quit NetBird") { NSApplication.shared.terminate(nil) }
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
        if d.timeIntervalSinceNow <= 0 { return "Session expired" }
        // A time, not "in 2 hours": the menu isn't redrawn as time passes.
        let day = Calendar.current.isDateInToday(d) ? "" : d.formatted(.dateTime.weekday().month().day()) + ", "
        return "Session expires \(day)\(d.formatted(date: .omitted, time: .shortened))"
    }
}

/// Installing NetBird itself, in place of Connect when it isn't on this Mac,
/// or updating it.
struct InstallMenu: View {
    let installer: DaemonInstaller
    var update: String?
    var body: some View {
        switch installer.phase {
        case .idle:
            if let update {
                Button("Update NetBird to \(update)…") { installer.update() }
            } else {
                Button("Install NetBird…") { installer.install() }
            }
        case .downloading:
            Text("Downloading NetBird…")
        case .opened:
            Text("Finish \(update == nil ? "installing" : "updating") NetBird in Installer")
            Button("Open Installer Again") { installer.open() }
        case .failed(let reason):
            Text("NetBird wasn't \(update == nil ? "installed" : "updated"): \(reason)")
            Button("Try Again") { installer.download() }
        }
    }
}

/// The menu's line for a pending update; nothing when there is none.
struct UpdateMenu: View {
    let updater: Updater
    var body: some View {
        switch updater.phase {
        case .idle:
            EmptyView()
        case .available(let v):
            Divider()
            Button("Update to \(v)…") { updater.update() }
        case .downloading(let v):
            Divider()
            Text("Downloading \(v)…")
        case .failed(let v, let reason):
            Divider()
            Text("Update to \(v) failed: \(reason)")
            Button("Try Again") { updater.update() }
        }
    }
}
