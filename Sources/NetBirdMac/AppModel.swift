// Connection state from the daemon's SubscribeStatus stream, and the
// connect / disconnect / SSO actions. Mirrors NetBird's own UI flow
// (client/ui/services/connection.go): Login -> [browser + WaitSSOLogin] -> Up(async).
import AppKit
import NetBirdCore
import Observation
import os

@Observable
@MainActor
final class AppModel {
    enum Phase: Equatable {
        case daemonDown(String)
        case idle
        case connecting
        case connected
        case needsLogin(String)  // NeedsLogin / SessionExpired / LoginFailed, as the daemon names it
    }

    private(set) var phase: Phase = .connecting
    private(set) var status: Daemon_StatusResponse?
    /// False when the daemon is down because NetBird isn't on this Mac.
    private(set) var daemonInstalled = true
    /// A connect is in flight; `waitingForBrowser` while SSO is pending.
    private(set) var busy = false
    private(set) var waitingForBrowser = false
    /// Last action failure, shown until the next action or a connect.
    private(set) var lastError: String?

    private(set) var profiles: [Daemon_Profile] = []
    private(set) var email: String?

    /// The daemon's per-profile notifications setting (disable_notifications).
    private(set) var notificationsEnabled = true
    private(set) var extending = false
    private(set) var switching = false

    @ObservationIgnored let daemon = Daemon()
    @ObservationIgnored let notifier = Notifier()
    @ObservationIgnored let loginItem = LoginItem()
    @ObservationIgnored let userState = UserState()
    @ObservationIgnored let installer = DaemonInstaller()
    @ObservationIgnored private let log = Logger(subsystem: Updater.bundleID, category: "app")
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var extendTask: Task<Void, Never>?
    /// Outlives a dropped stream (`status` doesn't), so a daemon restart isn't taken for a change.
    @ObservationIgnored private var lastStatus: String?

    init() {
        notifier.start(model: self)
        Updater.shared.start(notifier: notifier)
        Task { await watchStatus() }
        Task { await watchEvents() }
    }

    /// Follows SubscribeEvents for the life of the app, like watchStatus.
    private func watchEvents() async {
        var backoff: Duration = .milliseconds(500)
        while !Task.isCancelled {
            do {
                for try await e in daemon.stream(DaemonRPC.subscribeEvents) {
                    notifier.handle(e, enabled: notificationsEnabled)
                    backoff = .milliseconds(500)
                }
            } catch {}
            try? await Task.sleep(for: backoff)
            backoff = min(backoff * 2, .seconds(15))
        }
    }

    // MARK: status stream

    /// Follows SubscribeStatus for the life of the app. The daemon sends a
    /// snapshot on subscribe and after every change. If the daemon goes away
    /// (restart, upgrade) the stream ends; resubscribe with backoff.
    private func watchStatus() async {
        var req = Daemon_StatusRequest()
        req.getFullPeerStatus = true
        var backoff: Duration = .milliseconds(500)
        while !Task.isCancelled {
            // A stream that worked and then ended may just be a daemon restart:
            // it's down only once resubscribing fails.
            var worked = false
            var why = "The daemon closed the status stream"
            do {
                for try await st in daemon.stream(DaemonRPC.subscribeStatus, req) {
                    apply(st)
                    worked = true
                    backoff = .milliseconds(500)
                }
            } catch {
                why = Self.describe(error)
            }
            if !worked { setDown(why) }
            // Someone is waiting for the daemon to appear while it's being installed.
            if installer.phase == .opened { backoff = .seconds(1) }
            try? await Task.sleep(for: backoff)
            backoff = min(backoff * 2, .seconds(15))
        }
    }

    private func apply(_ st: Daemon_StatusResponse) {
        let previous = lastStatus
        let changed = previous != st.status
        let wasDown = status == nil
        lastStatus = st.status
        status = st
        let installed = installer.daemonIsUp(version: st.daemonVersion)
        if changed && st.status == "SessionExpired" { notifier.sessionExpired() }
        if changed && st.status == "Connected" && previous != nil { notifier.clearSessionNotices() }
        switch st.status {
        case "Connected": phase = .connected
        case "Connecting": phase = .connecting
        case "Idle": phase = .idle
        case "NeedsLogin", "SessionExpired", "LoginFailed": phase = .needsLogin(st.status)
        default: phase = .connecting
        }
        if phase == .connected { lastError = nil }
        if changed || wasDown { Task { await refreshLists() } }
        // A first install goes straight on to choosing the server and signing in.
        if installed, st.status == "NeedsLogin" { connect() }
    }

    /// Profiles change rarely: reload on status transitions and after our
    /// own switches.
    func refreshLists() async {
        var lp = Daemon_ListProfilesRequest()
        lp.username = NSUserName()
        if let r = try? await daemon.call(DaemonRPC.listProfiles, lp) {
            profiles = r.profiles.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
            email = profiles.first(where: \.isActive).flatMap { userState.email(profile: $0.id) }
        }
        if let id = profiles.first(where: \.isActive)?.id {
            var gc = Daemon_GetConfigRequest()
            gc.profileName = id
            gc.username = NSUserName()
            if let c = try? await daemon.call(DaemonRPC.getConfig, gc) { notificationsEnabled = !c.disableNotifications }
        }
    }

    var activeProfileLabel: String {
        guard let a = profiles.first(where: \.isActive) else { return "Profile" }
        return label(a)
    }

    /// Display names can collide; disambiguate with a short ID, like NetBird.
    func label(_ p: Daemon_Profile) -> String {
        profiles.filter { $0.name == p.name }.count > 1 ? "\(p.name) (\(p.id.prefix(8)))" : p.name
    }

    /// Switches the daemon's active profile and connects, mirroring the
    /// choice into the user-side active_profile.txt that `netbird up` reads.
    func switchProfile(_ p: Daemon_Profile) {
        guard !p.isActive, !switching else { return }
        lastError = nil
        switching = true
        Task {
            defer { switching = false }
            // A sign-in still waiting for the browser belongs to the old profile.
            if let t = connectTask {
                t.cancel()
                await t.value
            }
            do {
                let wasUp = phase != .idle
                var req = Daemon_SwitchProfileRequest()
                req.profileName = p.id
                req.username = NSUserName()
                _ = try await daemon.call(DaemonRPC.switchProfile, req)
                do {
                    try userState.setActiveProfile(p.id)
                } catch {
                    log.error("active_profile.txt not written, so netbird up will use the old profile: \(error)")
                }
                if wasUp { _ = try? await daemon.call(DaemonRPC.down) }
                await refreshLists()
                connect()
            } catch {
                lastError = Self.describe(error)
            }
        }
    }


    private func setDown(_ why: String) {
        status = nil
        daemonInstalled = DaemonPackage.isInstalled
        phase = .daemonDown(why)
    }

    // MARK: actions

    func connect() {
        guard connectTask == nil else { return }
        lastError = nil
        busy = true
        connectTask = Task {
            defer {
                busy = false
                waitingForBrowser = false
                connectTask = nil
            }
            do {
                // Address the active profile by ID, like NetBird's UI does.
                let active = try await daemon.call(DaemonRPC.getActiveProfile)
                var login = Daemon_LoginRequest()
                login.isUnixDesktopClient = true
                if !active.id.isEmpty { login.profileName = active.id }
                login.username = active.username.isEmpty ? NSUserName() : active.username
                if phase == .needsLogin("NeedsLogin"), !active.id.isEmpty, userState.email(profile: active.id) == nil {
                    guard try await chooseServer(profile: active.id, username: login.username) else { return }
                }
                if let email = userState.email(profile: active.id) { login.hint = email }
                let r = try await daemon.call(DaemonRPC.login, login)
                if r.needsSsologin {
                    let uri = r.verificationUricomplete.isEmpty ? r.verificationUri : r.verificationUricomplete
                    if let url = URL(string: uri) { NSWorkspace.shared.open(url) }
                    waitingForBrowser = true
                    var wait = Daemon_WaitSSOLoginRequest()
                    wait.userCode = r.userCode
                    let email = try await daemon.call(DaemonRPC.waitSSOLogin, wait).email
                    waitingForBrowser = false
                    do {
                        try userState.setEmail(email, profile: active.id)
                    } catch {
                        log.error("sign-in email not saved: \(error)")
                    }
                    await refreshLists()
                }
                try Task.checkCancellation()
                var up = Daemon_UpRequest()
                up.async = true  // progress arrives on SubscribeStatus
                _ = try await daemon.call(DaemonRPC.up, up)
            } catch let s as GRPCStatus where s.code == 1 {  // cancelled by the daemon
            } catch {
                if Task.isCancelled { return }  // by us: not an error, whatever it surfaced as
                lastError = Self.describe(error)
            }
        }
    }

    /// Before a profile's first sign-in: a new one is set to NetBird Cloud, so
    /// ask, unless a server of one's own is already set. False if cancelled.
    private func chooseServer(profile: String, username: String) async throws -> Bool {
        var get = Daemon_GetConfigRequest()
        get.profileName = profile
        get.username = username
        let current = try await daemon.call(DaemonRPC.getConfig, get).managementURL
        guard ServerAddress.isCloud(current) else { return true }
        guard let url = await ServerPrompt.ask() else { return false }
        if !ServerAddress.isCloud(url) {
            var set = Daemon_SetConfigRequest()
            set.profileName = profile
            set.username = username
            set.managementURL = url
            _ = try await daemon.call(DaemonRPC.setConfig, set)
        }
        return true
    }

    /// The server changed while the browser waits for a sign-in to the old
    /// one: start over with the new one.
    func restartSignIn() {
        guard waitingForBrowser, let t = connectTask else { return }
        t.cancel()
        Task {
            await t.value
            connect()
        }
    }

    /// Abandons a pending browser sign-in.
    func cancelConnect() {
        connectTask?.cancel()
        Task { _ = try? await daemon.call(DaemonRPC.down) }
    }

    func disconnect() {
        lastError = nil
        Task {
            do {
                _ = try await daemon.call(DaemonRPC.down)
            } catch {
                lastError = Self.describe(error)
            }
        }
    }

    /// Session extend: same daemon flow as NetBird's "Extend now", browser only.
    /// Again while one is pending starts over: the browser tab may be long gone.
    func extendSession() {
        extendTask?.cancel()
        extending = true
        extendTask = Task {
            defer { if !Task.isCancelled { extending = false } }  // else the newer one owns it
            do {
                var req = Daemon_RequestExtendAuthSessionRequest()
                req.hasGraphicalSession_p = true  // swift-protobuf's rename of hasGraphicalSession
                if let email { req.hint = email }
                let start = try await daemon.call(DaemonRPC.requestExtendAuthSession, req)
                let uri = start.verificationUricomplete.isEmpty ? start.verificationUri : start.verificationUricomplete
                if let url = URL(string: uri), !uri.isEmpty { NSWorkspace.shared.open(url) }
                var wait = Daemon_WaitExtendAuthSessionRequest()
                wait.deviceCode = start.deviceCode
                wait.userCode = start.userCode
                _ = try await daemon.call(DaemonRPC.waitExtendAuthSession, wait)
                notifier.extendResult(nil)
            } catch let s as GRPCStatus where s.code == 1 {  // cancelled / preempted by a newer flow
            } catch {
                if Task.isCancelled { return }
                notifier.extendResult(Self.describe(error))
            }
        }
    }

    func dismissSessionWarning() {
        Task { _ = try? await daemon.call(DaemonRPC.dismissSessionWarning) }
    }

    func setNotifications(_ on: Bool) {
        guard let id = profiles.first(where: \.isActive)?.id else { return }
        notificationsEnabled = on
        Task {
            var req = Daemon_SetConfigRequest()
            req.profileName = id
            req.username = NSUserName()
            req.disableNotifications = !on
            do {
                _ = try await daemon.call(DaemonRPC.setConfig, req)
            } catch {
                lastError = Self.describe(error)
                await refreshLists()
            }
        }
    }

    static func describe(_ error: Error) -> String {
        if let s = error as? GRPCStatus { return s.message.isEmpty ? s.description : s.message }
        return "\(error)"
    }
}
