// Typed access to the NetBird daemon (stock Go daemon, root) over
// /var/run/netbird.sock: plaintext gRPC on a local socket via NWgRPC; the
// daemon identifies callers by kernel peer credentials (LOCAL_PEERCRED).
//
// Message types are generated from NetBird's client/proto/daemon.proto
// (BSD-3-Clause, see Generated/LICENSE-NetBird) by scripts/gen-proto.sh.
// RPC paths are declared below and checked against that proto by tests.
import NWgRPC
import NWgRPCProtobuf
import SwiftProtobuf

@_exported import struct NWgRPC.GRPCStatus

public let defaultDaemonSocket = "/var/run/netbird.sock"

public protocol AnyRPC: Sendable {
    var name: String { get }
    var streaming: Bool { get }
    var requestProtoName: String { get }
    var responseProtoName: String { get }
}

public struct RPC<Request: Message, Response: Message>: AnyRPC {
    public let name: String
    public let streaming: Bool
    init(_ name: String, streaming: Bool = false) {
        self.name = name
        self.streaming = streaming
    }
    public var path: String { "/daemon.DaemonService/\(name)" }
    public var requestProtoName: String { Request.protoMessageName }
    public var responseProtoName: String { Response.protoMessageName }
}

/// The subset of daemon.proto the app uses.
public enum DaemonRPC {
    public static let status = RPC<Daemon_StatusRequest, Daemon_StatusResponse>("Status")
    public static let subscribeStatus = RPC<Daemon_StatusRequest, Daemon_StatusResponse>("SubscribeStatus", streaming: true)
    public static let subscribeEvents = RPC<Daemon_SubscribeRequest, Daemon_SystemEvent>("SubscribeEvents", streaming: true)
    public static let up = RPC<Daemon_UpRequest, Daemon_UpResponse>("Up")
    public static let down = RPC<Daemon_DownRequest, Daemon_DownResponse>("Down")
    public static let login = RPC<Daemon_LoginRequest, Daemon_LoginResponse>("Login")
    public static let waitSSOLogin = RPC<Daemon_WaitSSOLoginRequest, Daemon_WaitSSOLoginResponse>("WaitSSOLogin")
    public static let getConfig = RPC<Daemon_GetConfigRequest, Daemon_GetConfigResponse>("GetConfig")
    public static let listProfiles = RPC<Daemon_ListProfilesRequest, Daemon_ListProfilesResponse>("ListProfiles")
    public static let getActiveProfile = RPC<Daemon_GetActiveProfileRequest, Daemon_GetActiveProfileResponse>("GetActiveProfile")
    public static let switchProfile = RPC<Daemon_SwitchProfileRequest, Daemon_SwitchProfileResponse>("SwitchProfile")
    public static let listNetworks = RPC<Daemon_ListNetworksRequest, Daemon_ListNetworksResponse>("ListNetworks")
    public static let selectNetworks = RPC<Daemon_SelectNetworksRequest, Daemon_SelectNetworksResponse>("SelectNetworks")
    public static let deselectNetworks = RPC<Daemon_SelectNetworksRequest, Daemon_SelectNetworksResponse>("DeselectNetworks")
    public static let requestExtendAuthSession = RPC<Daemon_RequestExtendAuthSessionRequest, Daemon_RequestExtendAuthSessionResponse>("RequestExtendAuthSession")
    public static let waitExtendAuthSession = RPC<Daemon_WaitExtendAuthSessionRequest, Daemon_WaitExtendAuthSessionResponse>("WaitExtendAuthSession")
    public static let dismissSessionWarning = RPC<Daemon_DismissSessionWarningRequest, Daemon_DismissSessionWarningResponse>("DismissSessionWarning")
    public static let setConfig = RPC<Daemon_SetConfigRequest, Daemon_SetConfigResponse>("SetConfig")
    public static let addProfile = RPC<Daemon_AddProfileRequest, Daemon_AddProfileResponse>("AddProfile")
    public static let renameProfile = RPC<Daemon_RenameProfileRequest, Daemon_RenameProfileResponse>("RenameProfile")
    public static let removeProfile = RPC<Daemon_RemoveProfileRequest, Daemon_RemoveProfileResponse>("RemoveProfile")
    public static let debugBundle = RPC<Daemon_DebugBundleRequest, Daemon_DebugBundleResponse>("DebugBundle")

    public static let all: [any AnyRPC] = [
        status, subscribeStatus, subscribeEvents, up, down, login, waitSSOLogin, getConfig,
        listProfiles, getActiveProfile, switchProfile, listNetworks, selectNetworks, deselectNetworks,
        requestExtendAuthSession, waitExtendAuthSession, dismissSessionWarning,
        setConfig, addProfile, renameProfile, removeProfile, debugBundle,
    ]
}

public struct Daemon: Sendable {
    public let channel: GRPCChannel

    public init(socketPath: String = defaultDaemonSocket) {
        channel = GRPCChannel(socketPath: socketPath)
    }

    public func call<Req, Resp>(_ rpc: RPC<Req, Resp>, _ request: Req = Req()) async throws -> Resp {
        precondition(!rpc.streaming, "\(rpc.name) is streaming; use stream()")
        return try await channel.unary(rpc.path, request, as: Resp.self)
    }

    public func stream<Req, Resp>(_ rpc: RPC<Req, Resp>, _ request: Req = Req()) -> AsyncThrowingStream<Resp, Error> {
        precondition(rpc.streaming, "\(rpc.name) is unary; use call()")
        return channel.serverStream(rpc.path, request, as: Resp.self)
    }

    /// Current status including peers.
    public func status() async throws -> Daemon_StatusResponse {
        var req = Daemon_StatusRequest()
        req.getFullPeerStatus = true
        return try await call(DaemonRPC.status, req)
    }

    /// Calls in flight on the shared connection (diagnostics).
    public var activeCalls: Int { get async { await channel.activeCalls } }
}
