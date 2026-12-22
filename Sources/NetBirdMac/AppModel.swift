// Connection state from the daemon's SubscribeStatus stream, and the
// connect / disconnect / SSO actions. Mirrors NetBird's own UI flow
// (client/ui/services/connection.go): Login -> [browser + WaitSSOLogin] -> Up(async).
import AppKit
import NetBirdCore
import Observation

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
    /// A connect is in flight; `waitingForBrowser` while SSO is pending.
    private(set) var busy = false
    private(set) var waitingForBrowser = false
    /// Last action failure, shown until the next action or a connect.
    private(set) var lastError: String?

    struct ExitNode: Equatable { let id: String; let selected: Bool }
    private(set) var profiles: [Daemon_Profile] = []
    private(set) var email: String?
    private(set) var exitNodes: [ExitNode] = []

    @ObservationIgnored let daemon = Daemon()
    @ObservationIgnored private var connectTask: Task<Void, Never>?

    init() {
        Task { await watchStatus() }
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
            do {
                for try await st in daemon.stream(DaemonRPC.subscribeStatus, req) {
                    apply(st)
                    backoff = .milliseconds(500)
                }
                setDown("The daemon closed the status stream")
            } catch {
                setDown("\(error)")
            }
            try? await Task.sleep(for: backoff)
            backoff = min(backoff * 2, .seconds(15))
        }
    }

    private func apply(_ st: Daemon_StatusResponse) {
        let changed = status?.status != st.status
        status = st
        switch st.status {
        case "Connected": phase = .connected
        case "Connecting": phase = .connecting
        case "Idle": phase = .idle
        case "NeedsLogin", "SessionExpired", "LoginFailed": phase = .needsLogin(st.status)
        default: phase = .connecting
        }
        if phase == .connected { lastError = nil }
        if changed { Task { await refreshLists() } }
    }

    /// Profiles and exit nodes change rarely: reload on status transitions
    /// and after our own switches/toggles.
    func refreshLists() async {
        var lp = Daemon_ListProfilesRequest()
        lp.username = NSUserName()
        if let r = try? await daemon.call(DaemonRPC.listProfiles, lp) {
            profiles = r.profiles.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
            email = profiles.first(where: \.isActive).flatMap { Self.profileEmail(id: $0.id) }
        }
        if phase == .connected, let r = try? await daemon.call(DaemonRPC.listNetworks) {
            exitNodes = r.routes.filter { Self.isDefaultRoute($0.range) }
                .map { ExitNode(id: $0.id, selected: $0.selected) }
                .sorted { $0.id.lowercased() < $1.id.lowercased() }
        } else if phase != .connected {
            exitNodes = []
        }
    }

    /// NetBird's UI keeps the signed-in email in the user-side profile state
    /// (~/Library/Application Support/netbird/<id>.state.json).
    static func profileEmail(id: String) -> String? {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("netbird/\(id).state.json")
        guard let data = try? Data(contentsOf: url),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let e = obj["email"] as? String, !e.isEmpty
        else { return nil }
        return e
    }

    /// "0.0.0.0/0", "::/0", or a comma-joined pair: an exit node's route.
    static func isDefaultRoute(_ range: String) -> Bool {
        range.split(separator: ",").contains {
            let p = $0.trimmingCharacters(in: .whitespaces)
            return p == "0.0.0.0/0" || p == "::/0"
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
        guard !p.isActive else { return }
        lastError = nil
        Task {
            do {
                let wasUp = phase != .idle
                var req = Daemon_SwitchProfileRequest()
                req.profileName = p.id
                req.username = NSUserName()
                _ = try await daemon.call(DaemonRPC.switchProfile, req)
                let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("netbird")
                try? p.id.write(to: dir.appendingPathComponent("active_profile.txt"), atomically: true, encoding: .utf8)
                if wasUp { _ = try? await daemon.call(DaemonRPC.down) }
                await refreshLists()
                connect()
            } catch {
                lastError = Self.describe(error)
            }
        }
    }

    /// Append mode, like NetBird's tray: a non-append select would replace the
    /// whole route selection. The daemon keeps exit nodes mutually exclusive.
    func toggleExitNode(_ n: ExitNode) {
        lastError = nil
        Task {
            var req = Daemon_SelectNetworksRequest()
            req.networkIds = [n.id]
            req.append = true
            do {
                _ = try await daemon.call(n.selected ? DaemonRPC.deselectNetworks : DaemonRPC.selectNetworks, req)
            } catch {
                lastError = Self.describe(error)
            }
            await refreshLists()
        }
    }

    private func setDown(_ why: String) {
        status = nil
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
                let r = try await daemon.call(DaemonRPC.login, login)
                if r.needsSsologin {
                    let uri = r.verificationUricomplete.isEmpty ? r.verificationUri : r.verificationUricomplete
                    if let url = URL(string: uri) { NSWorkspace.shared.open(url) }
                    waitingForBrowser = true
                    var wait = Daemon_WaitSSOLoginRequest()
                    wait.userCode = r.userCode
                    _ = try await daemon.call(DaemonRPC.waitSSOLogin, wait)
                    waitingForBrowser = false
                }
                try Task.checkCancellation()
                var up = Daemon_UpRequest()
                up.async = true  // progress arrives on SubscribeStatus
                _ = try await daemon.call(DaemonRPC.up, up)
            } catch is CancellationError {
            } catch let s as GRPCStatus where s.code == 1 {  // cancelled
            } catch {
                lastError = Self.describe(error)
            }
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

    static func describe(_ error: Error) -> String {
        if let s = error as? GRPCStatus { return s.message.isEmpty ? s.description : s.message }
        return "\(error)"
    }
}
