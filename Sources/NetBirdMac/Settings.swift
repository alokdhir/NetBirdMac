// Settings window: one grouped form (Profiles, About); a profile's
// settings open in an Edit sheet. Opened only from the menu's "Settings…" item. Reads/writes the
// daemon via GetConfig/SetConfig keyed by profile ID; changes take effect on
// the next connect, so saving the active, connected profile offers Reconnect.
import AppKit
import NetBirdCore
import SwiftUI

@Observable
@MainActor
final class SettingsModel {
    let app: AppModel
    var daemon: Daemon { app.daemon }

    /// The profile whose settings are shown (defaults to the active one).
    var editingID: String?
    var managementURL = ""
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
        return managementURL != c.managementURL || autoConnect == c.disableAutoConnect
            || allowRoutes == c.disableClientRoutes || useNetBirdDNS == c.disableDns || blockLAN != c.blockLanAccess
    }

    func load() async {
        error = nil
        await app.refreshLists()
        if editingID == nil || !app.profiles.contains(where: { $0.id == editingID }) { editingID = activeID }
        guard let id = editingID else { return }
        var req = Daemon_GetConfigRequest()
        req.profileName = id
        req.username = NSUserName()
        do {
            let c = try await daemon.call(DaemonRPC.getConfig, req)
            guard editingID == id else { return }  // another profile was opened meanwhile
            loaded = c
            managementURL = c.managementURL
            autoConnect = !c.disableAutoConnect
            allowRoutes = !c.disableClientRoutes
            useNetBirdDNS = !c.disableDns
            blockLAN = c.blockLanAccess
            logFile = c.logFile
        } catch {
            guard editingID == id else { return }
            self.error = AppModel.describe(error)
        }
    }

    /// Loads one profile's settings, before the Edit sheet opens so that it
    /// opens complete. False if that failed (`error` says why).
    func edit(_ p: Daemon_Profile) async -> Bool {
        loaded = nil  // never show, or save, another profile's values
        editingID = p.id
        await load()
        return loaded != nil && editingID == p.id
    }

    func save(name: String? = nil) async {
        guard let id = editingID, let c = loaded else { return }
        saving = true
        defer { saving = false }
        let changed = dirty
        if let name, let p = app.profiles.first(where: { $0.id == id }), name != p.name {
            guard await rename(p, to: name) else { return }
        }
        guard changed else { return }
        var req = Daemon_SetConfigRequest()
        req.profileName = id
        req.username = NSUserName()
        // Strings: empty means "unchanged" to the daemon, so only send edits.
        let newServer = managementURL != c.managementURL
        if newServer {
            guard let url = ServerAddress.normalize(managementURL) else {
                error = ServerPicker.invalid
                return
            }
            req.managementURL = url
        }
        req.disableAutoConnect = !autoConnect
        req.disableClientRoutes = !allowRoutes
        req.disableDns = !useNetBirdDNS
        req.blockLanAccess = blockLAN
        do {
            _ = try await daemon.call(DaemonRPC.setConfig, req)
            error = nil
            if id == activeID, app.phase == .connected || app.phase == .connecting { needsReconnect = true }
            if newServer, id == activeID { app.restartSignIn() }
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
            guard let url = ServerAddress.normalize(managementURL) else {
                error = ServerPicker.invalid
                return
            }
            var add = Daemon_AddProfileRequest()
            add.username = NSUserName()
            add.profileName = name
            let id = try await daemon.call(DaemonRPC.addProfile, add).id
            if !ServerAddress.isCloud(url) {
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

    /// False if it failed (`error` says why).
    func rename(_ p: Daemon_Profile, to name: String) async -> Bool {
        do {
            var req = Daemon_RenameProfileRequest()
            req.username = NSUserName()
            req.handle = p.id
            req.newProfileName = name
            _ = try await daemon.call(DaemonRPC.renameProfile, req)
            error = nil
            await app.refreshLists()
            return true
        } catch {
            self.error = AppModel.describe(error)
            return false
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
    @State private var adding = false
    @State private var editing: Daemon_Profile?
    @State private var removing: Daemon_Profile?

    var body: some View {
        VStack(spacing: 0) {
            form
            HStack {
                Spacer()
                Button("Done") { NSApp.keyWindow?.close() }.keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 520)
    }

    private var form: some View {
        Form {
            Section {
                ForEach(model.app.profiles, id: \.id) { p in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.app.label(p))
                            if p.isActive {
                                Text(model.app.statusLine.text).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if p.isActive {
                            Image(nsImage: Icons.dot(model.app.statusLine.color))
                        } else {
                            Button("Switch To") { model.app.switchProfile(p) }.disabled(model.app.switching)
                        }
                        Button("Edit…") { Task { if await model.edit(p) { editing = p } } }
                        Menu {
                            Button("Remove…", role: .destructive) { removing = p }.disabled(p.isActive)
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                    }
                }
                Button("Add Profile…") { adding = true }
            } header: {
                Text("Profiles")
            } footer: {
                Footer(model: model)
            }

            Section("About") {
                LabeledContent("App", value: Self.appVersion)
                LabeledContent {
                    Button(Updater.shared.checking ? "Checking…" : "Check Now") {
                        Updater.shared.checkNow()
                        Task { await model.app.installer.check() }
                    }
                        .disabled(Updater.shared.checking)
                } label: {
                    Text("Updates")
                    Text("NetBirdMac and NetBird are each checked daily for a newer release.")
                }
                LabeledContent("NetBird daemon") {
                    Text(model.app.status?.daemonVersion ?? (model.app.daemonInstalled ? "not running" : "not installed"))
                    if let v = model.app.installer.available, model.app.installer.phase == .idle {
                        Button("Update to \(v)…") { model.app.installer.update() }
                    }
                }
                if !model.logFile.isEmpty {
                    LabeledContent("Daemon log") {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: model.logFile)])
                        }
                    }
                }
                LabeledContent {
                    Button("Create…") { Task { await model.debugBundle() } }
                } label: {
                    Text("NetBird debug bundle")
                    Text(model.bundleStatus ?? "A file with the NetBird daemon's logs and system details, anonymized, to send to NetBird's support. Not for problems with NetBirdMac.")
                        .textSelection(.enabled)
                }
            }

            Section {
                Text("Unofficial client for the NetBird daemon. NetBird icons and daemon API © NetBird GmbH, BSD-3-Clause.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .task { await model.load() }
        .onChange(of: model.activeID) {
            if editing == nil { Task { await model.load() } }  // don't reload under an open Edit sheet
        }
        .sheet(isPresented: $adding) {
            ProfileSheet(title: "Add Profile", askURL: true) { name, url in
                Task { await model.addProfile(name: name, managementURL: url) }
            }
        }
        .sheet(item: Binding(get: { editing.map(Ident.init) }, set: { editing = $0?.p })) { e in
            EditProfileSheet(model: model, profile: e.p)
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

    static var appVersion: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "dev") (\(i?["CFBundleVersion"] as? String ?? "?"))"
    }
}

/// Error and reconnect notes under the profiles.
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

/// All of one profile's settings.
private struct EditProfileSheet: View {
    @Bindable var model: SettingsModel
    let profile: Daemon_Profile
    @State private var name: String
    @Environment(\.dismiss) private var dismiss

    init(model: SettingsModel, profile: Daemon_Profile) {
        self.model = model
        self.profile = profile
        _name = State(initialValue: profile.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Edit Profile").font(.headline)
            if model.loaded == nil || model.editingID != profile.id {
                if model.error == nil { ProgressView().frame(maxWidth: .infinity) }
            } else {
                Form {
                    Section {
                        TextField("Name", text: $name)
                        ServerPicker(url: $model.managementURL)
                        Toggle("Connect automatically when the NetBird service starts", isOn: $model.autoConnect)
                    }
                    Section("Network") {
                        Toggle("Use routes from the NetBird network", isOn: $model.allowRoutes)
                        Text("Needed for exit nodes and routed subnets.").font(.callout).foregroundStyle(.secondary)
                        Toggle("Use NetBird DNS", isOn: $model.useNetBirdDNS)
                        Text("Resolve names the network's DNS settings cover (e.g. work hostnames) through NetBird.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Section("When this Mac is a router or exit node") {
                        Toggle("Block peers from reaching this Mac's local network", isOn: $model.blockLAN)
                        Text("Peers routing through this Mac can still reach the internet, but not devices on its LAN. No effect otherwise.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .formStyle(.grouped)
            }
            if let e = model.error { Text(e).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    Task {
                        await model.save(name: name.trimmingCharacters(in: .whitespaces))
                        if model.error == nil { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.saving || model.loaded == nil || name.trimmingCharacters(in: .whitespaces).isEmpty
                    || (!model.dirty && name == profile.name))
            }
        }
        .padding()
        .frame(width: 460)
    }
}

private struct ProfileSheet: View {
    let title: String
    var initialName = ""
    let askURL: Bool
    let done: (String, String) -> Void
    @State private var name = ""
    @State private var url = ServerAddress.cloud
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Text(title).font(.headline)
            TextField("Name", text: $name)
            if askURL {
                ServerPicker(url: $url)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(askURL ? "Add" : "Rename") {
                    done(name.trimmingCharacters(in: .whitespaces), url)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || (askURL && ServerAddress.normalize(url) == nil))
            }
        }
        .padding()
        .frame(width: 380)
        .onAppear { name = initialName }
    }
}
