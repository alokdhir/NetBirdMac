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
        status = st
        switch st.status {
        case "Connected": phase = .connected
        case "Connecting": phase = .connecting
        case "Idle": phase = .idle
        case "NeedsLogin", "SessionExpired", "LoginFailed": phase = .needsLogin(st.status)
        default: phase = .connecting
        }
        if phase == .connected { lastError = nil }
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
