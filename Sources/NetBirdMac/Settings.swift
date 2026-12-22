// Settings window: Profiles, Connection, Network, About. Opened only from the
// menu's "Settings…" item. Reads/writes the daemon via GetConfig/SetConfig,
// keyed by profile ID; changes take effect on the next connect, so a
// connected session gets a Reconnect button.
import AppKit
import NetBirdCore
import SwiftUI

@Observable
@MainActor
final class SettingsModel {
    let app: AppModel
    var daemon: Daemon { app.daemon }

    var managementURL = ""
    var adminURL = ""
    var autoConnect = true
    var allowRoutes = true
    var useNetBirdDNS = true
    var blockLAN = false
    var logFile = ""

    private(set) var loaded: Daemon_GetConfigResponse?
    private(set) var error: String?
    private(set) var saving = false
    private(set) var needsReconnect = false
    private(set) var bundleStatus: String?

    init(app: AppModel) { self.app = app }

    var activeID: String? { app.profiles.first(where: \.isActive)?.id }

    var dirty: Bool {
        guard let c = loaded else { return false }
        return managementURL != c.managementURL || adminURL != c.adminURL || autoConnect == c.disableAutoConnect
            || allowRoutes == c.disableClientRoutes || useNetBirdDNS == c.disableDns || blockLAN != c.blockLanAccess
    }

    func load() async {
        error = nil
        await app.refreshLists()
        guard let id = activeID else { return }
        var req = Daemon_GetConfigRequest()
        req.profileName = id
        req.username = NSUserName()
        do {
            let c = try await daemon.call(DaemonRPC.getConfig, req)
            loaded = c
            managementURL = c.managementURL
            adminURL = c.adminURL
            autoConnect = !c.disableAutoConnect
            allowRoutes = !c.disableClientRoutes
            useNetBirdDNS = !c.disableDns
            blockLAN = c.blockLanAccess
            logFile = c.logFile
        } catch {
            self.error = AppModel.describe(error)
        }
    }

    func save() async {
        guard let id = activeID, let c = loaded else { return }
        saving = true
        defer { saving = false }
        var req = Daemon_SetConfigRequest()
        req.profileName = id
        req.username = NSUserName()
        // Strings: empty means "unchanged" to the daemon, so only send edits.
        if managementURL != c.managementURL { req.managementURL = managementURL.trimmingCharacters(in: .whitespaces) }
        if adminURL != c.adminURL { req.adminURL = adminURL.trimmingCharacters(in: .whitespaces) }
        req.disableAutoConnect = !autoConnect
        req.disableClientRoutes = !allowRoutes
        req.disableDns = !useNetBirdDNS
        req.blockLanAccess = blockLAN
        do {
            _ = try await daemon.call(DaemonRPC.setConfig, req)
            error = nil
            needsReconnect = app.phase == .connected || app.phase == .connecting
            await load()
        } catch {
            self.error = AppModel.describe(error)
        }
    }

    func reconnect() {
        needsReconnect = false
        Task {
            _ = try? await daemon.call(DaemonRPC.down)
            app.connect()
        }
    }

    // MARK: profiles

    func addProfile(name: String, managementURL: String) async {
        do {
            var add = Daemon_AddProfileRequest()
            add.username = NSUserName()
            add.profileName = name
            let id = try await daemon.call(DaemonRPC.addProfile, add).id
            let url = managementURL.trimmingCharacters(in: .whitespaces)
            if !url.isEmpty {
                // Written to the new, not-yet-active profile by ID.
                var set = Daemon_SetConfigRequest()
                set.profileName = id
                set.username = NSUserName()
                set.managementURL = url
                _ = try await daemon.call(DaemonRPC.setConfig, set)
            }
            error = nil
            await app.refreshLists()
        } catch {
            self.error = AppModel.describe(error)
        }
    }

    func rename(_ p: Daemon_Profile, to name: String) async {
        do {
            var req = Daemon_RenameProfileRequest()
            req.username = NSUserName()
            req.handle = p.id
            req.newProfileName = name
            _ = try await daemon.call(DaemonRPC.renameProfile, req)
            error = nil
            await app.refreshLists()
        } catch {
            self.error = AppModel.describe(error)
        }
    }

    func remove(_ p: Daemon_Profile) async {
        do {
            var req = Daemon_RemoveProfileRequest()
            req.username = NSUserName()
            req.profileName = p.id
            _ = try await daemon.call(DaemonRPC.removeProfile, req)
            error = nil
            await app.refreshLists()
        } catch {
            self.error = AppModel.describe(error)
        }
    }

    // MARK: troubleshooting

    func debugBundle() async {
        bundleStatus = "Creating debug bundle…"
        var req = Daemon_DebugBundleRequest()
        req.anonymize = true
        req.systemInfo = true
        do {
            let r = try await daemon.call(DaemonRPC.debugBundle, req)
            bundleStatus = r.path
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: r.path)])
        } catch {
            bundleStatus = "Failed: \(AppModel.describe(error))"
        }
    }
}

struct SettingsView: View {
    @State var model: SettingsModel

    var body: some View {
        TabView {
            ProfilesTab(model: model).tabItem { Label("Profiles", systemImage: "person.2") }
            ConnectionTab(model: model).tabItem { Label("Connection", systemImage: "server.rack") }
            NetworkTab(model: model).tabItem { Label("Network", systemImage: "network") }
            AboutTab(model: model).tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 520)
        .task { await model.load() }
        .onChange(of: model.activeID) { Task { await model.load() } }
    }
}

/// Error and reconnect notes shared by the tabs.
private struct Footer: View {
    let model: SettingsModel
    var body: some View {
        if let e = model.error {
            Text(e).foregroundStyle(.red).font(.callout)
        }
        if model.needsReconnect {
            HStack {
                Text("Changes apply the next time NetBird connects.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Reconnect Now") { model.reconnect() }
            }
        }
    }
}

private struct SaveButton: View {
    let model: SettingsModel
    var body: some View {
        HStack {
            Spacer()
            Button("Save") { Task { await model.save() } }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.dirty || model.saving)
        }
    }
}

private struct ProfilesTab: View {
    let model: SettingsModel
    @State private var selection: String?
    @State private var adding = false
    @State private var renaming: Daemon_Profile?
    @State private var removing: Daemon_Profile?

    private var selected: Daemon_Profile? { model.app.profiles.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            List(model.app.profiles, id: \.id, selection: $selection) { p in
                HStack {
                    Text(model.app.label(p))
                    Spacer()
                    if p.isActive { Text("Active").foregroundStyle(.secondary) }
                }
            }
            .frame(height: 160)
            HStack {
                Button("Add…") { adding = true }
                Button("Rename…") { renaming = selected }.disabled(selected == nil)
                Button("Remove…") { removing = selected }.disabled(selected == nil || selected?.isActive == true)
                Spacer()
                Button("Switch To") { if let s = selected { model.app.switchProfile(s) } }
                    .disabled(selected == nil || selected?.isActive == true)
            }
            Text("Switching disconnects from the current server and connects with the selected profile.")
                .font(.callout).foregroundStyle(.secondary)
            Footer(model: model)
        }
        .padding()
        .sheet(isPresented: $adding) {
            ProfileSheet(title: "Add Profile", askURL: true) { name, url in
                Task { await model.addProfile(name: name, managementURL: url) }
            }
        }
        .sheet(item: Binding(get: { renaming.map(Ident.init) }, set: { renaming = $0?.p })) { r in
            ProfileSheet(title: "Rename Profile", initialName: r.p.name, askURL: false) { name, _ in
                Task { await model.rename(r.p, to: name) }
            }
        }
        .confirmationDialog(
            "Remove profile \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
        ) {
            Button("Remove", role: .destructive) {
                if let p = removing { Task { await model.remove(p) } }
            }
        } message: {
            Text("Its settings and sign-in on this Mac are deleted.")
        }
    }

    struct Ident: Identifiable {
        let p: Daemon_Profile
        var id: String { p.id }
    }
}

private struct ProfileSheet: View {
    let title: String
    var initialName = ""
    let askURL: Bool
    let done: (String, String) -> Void
    @State private var name = ""
    @State private var url = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Text(title).font(.headline)
            TextField("Name", text: $name)
            if askURL {
                TextField("Management URL", text: $url, prompt: Text("https://vpn.example.com"))
                Text("Leave empty for NetBird Cloud.").font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(askURL ? "Add" : "Rename") {
                    done(name.trimmingCharacters(in: .whitespaces), url)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding()
        .frame(width: 380)
        .onAppear { name = initialName }
    }
}

private struct ConnectionTab: View {
    @Bindable var model: SettingsModel
    var body: some View {
        Form {
            Text("Profile: \(model.app.activeProfileLabel)").font(.headline)
            TextField("Management URL", text: $model.managementURL)
            TextField("Admin URL", text: $model.adminURL)
            Toggle("Connect automatically when the NetBird service starts", isOn: $model.autoConnect)
            Footer(model: model)
            SaveButton(model: model)
        }
        .padding()
    }
}

private struct NetworkTab: View {
    @Bindable var model: SettingsModel
    var body: some View {
        Form {
            Text("Profile: \(model.app.activeProfileLabel)").font(.headline)
            Toggle("Use routes from the NetBird network", isOn: $model.allowRoutes)
            Text("Needed for exit nodes and routed subnets.").font(.callout).foregroundStyle(.secondary)
            Toggle("Use NetBird DNS", isOn: $model.useNetBirdDNS)
            Toggle("Block access to the local network while connected", isOn: $model.blockLAN)
            Footer(model: model)
            SaveButton(model: model)
        }
        .padding()
    }
}

private struct AboutTab: View {
    let model: SettingsModel
    var body: some View {
        Form {
            LabeledContent("App", value: Self.appVersion)
            LabeledContent("NetBird daemon", value: model.app.status?.daemonVersion ?? "not running")
            if !model.logFile.isEmpty {
                LabeledContent("Daemon log") {
                    Button(model.logFile) {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: model.logFile)])
                    }
                    .buttonStyle(.link)
                }
            }
            HStack {
                Button("Create Debug Bundle") { Task { await model.debugBundle() } }
                if let s = model.bundleStatus { Text(s).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
            }
            Text("Logs and system details, anonymized, for NetBird support.").font(.callout).foregroundStyle(.secondary)
            Text("Unofficial client for the NetBird daemon. NetBird icons and daemon API © NetBird GmbH, BSD-3-Clause.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding()
    }

    static var appVersion: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "dev") (\(i?["CFBundleVersion"] as? String ?? "?"))"
    }
}
