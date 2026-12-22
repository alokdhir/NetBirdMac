// Thin async wrapper around the NetBird daemon's gRPC API on its Unix socket.
//
// The daemon (stock NetBird, Go, root) listens on /var/run/netbird.sock with
// plaintext gRPC; the socket is local-only and the daemon identifies the caller
// from kernel peer credentials (LOCAL_PEERCRED), so there's no TLS here.
//
// Generated types live in Generated/ (scripts/gen-proto.sh, from NetBird's
// client/proto/daemon.proto, BSD-3-Clause, see Generated/LICENSE-NetBird).
import Foundation
import GRPCCore
import GRPCNIOTransportHTTP2

public let defaultDaemonSocket = "/var/run/netbird.sock"

public enum DaemonError: Error, CustomStringConvertible {
    case unreachable(String)

    public var description: String {
        switch self {
        case .unreachable(let why): "NetBird daemon unreachable: \(why)"
        }
    }
}

/// One connection to the daemon. `run` keeps the gRPC client alive for the
/// duration of the body; use it for both one-shot calls and long streams.
public struct Daemon: Sendable {
    public let socketPath: String

    public init(socketPath: String = defaultDaemonSocket) {
        self.socketPath = socketPath
    }

    public func run<T: Sendable>(
        _ body: @Sendable (Daemon_DaemonService.Client<HTTP2ClientTransport.Posix>) async throws -> T
    ) async throws -> T {
        let transport = try HTTP2ClientTransport.Posix(
            target: .unixDomainSocket(path: socketPath),
            transportSecurity: .plaintext
        )
        return try await withGRPCClient(transport: transport) { grpc in
            try await body(Daemon_DaemonService.Client(wrapping: grpc))
        }
    }

    /// Current status snapshot.
    public func status(full: Bool = true) async throws -> Daemon_StatusResponse {
        try await run { client in
            var req = Daemon_StatusRequest()
            req.getFullPeerStatus = full
            return try await client.status(req)
        }
    }
}
