// nbstat: smoke test for the NetBirdCore socket clients.
//   nbstat             status via grpc-swift (reference)
//   nbstat --h2        status via our own HTTP/2 + gRPC client
//   nbstat --selftest  streaming, multiplexing, errors, cancellation (own client)
import Foundation
import NetBirdCore

@main
struct NBStat {
    static func main() async {
        do {
            if CommandLine.arguments.contains("--selftest") {
                try await selftest()
                return
            }
            let st: Daemon_StatusResponse
            if CommandLine.arguments.contains("--h2") {
                st = try await GRPCChannel(socketPath: defaultDaemonSocket).unary("/daemon.DaemonService/Status", statusReq())
            } else {
                st = try await Daemon().status()  // grpc-swift reference
            }
            printStatus(st)
        } catch {
            FileHandle.standardError.write("nbstat: \(error)\n".data(using: .utf8)!)
            exit(1)
        }
    }

    static func statusReq() -> Daemon_StatusRequest {
        var req = Daemon_StatusRequest()
        req.getFullPeerStatus = true
        return req
    }

    static func printStatus(_ st: Daemon_StatusResponse) {
        let fs = st.fullStatus
        print("daemon:      \(st.daemonVersion)")
        print("status:      \(st.status)")
        print("ip / fqdn:   \(fs.localPeerState.ip)  \(fs.localPeerState.fqdn)")
        print("management:  \(fs.managementState.connected ? "connected" : "disconnected")  \(fs.managementState.url)")
        let connected = fs.peers.filter { $0.connStatus == "Connected" }.count
        print("peers:       \(connected)/\(fs.peers.count) connected")
        for ns in fs.dnsServers {
            print("dns:         \(ns.servers.joined(separator: ",")) for \(ns.domains.joined(separator: ",")) \(ns.enabled ? "available" : "unavailable")")
        }
        if st.hasSessionExpiresAt {
            let d = st.sessionExpiresAt.date
            print("session:     expires \(d) (in \(Int(d.timeIntervalSinceNow / 60)) min)")
        }
    }

    static func check(_ ok: Bool, _ what: String) {
        print("\(ok ? "ok  " : "FAIL") \(what)")
        if !ok { exit(1) }
    }

    static func selftest() async throws {
        let ch = GRPCChannel(socketPath: defaultDaemonSocket)

        // 1. Server stream delivers the current status first; keep it open.
        let (firstSeen, firstCont) = AsyncStream<String>.makeStream()
        let statusSub = Task {
            for try await st in ch.serverStream("/daemon.DaemonService/SubscribeStatus", statusReq(), as: Daemon_StatusResponse.self) {
                firstCont.yield(st.status)
            }
        }
        var seen = firstSeen.makeAsyncIterator()
        let first = await seen.next()
        check(first?.isEmpty == false, "SubscribeStatus first message (status=\(first ?? "nil"))")

        // 2. Events stream open alongside it.
        let eventsSub = Task {
            for try await _ in ch.serverStream("/daemon.DaemonService/SubscribeEvents", Daemon_SubscribeRequest(), as: Daemon_SystemEvent.self) {}
        }

        // 3. Unary call multiplexed while both streams are open.
        let st: Daemon_StatusResponse = try await ch.unary("/daemon.DaemonService/Status", statusReq())
        check(!st.daemonVersion.isEmpty, "unary Status with 2 streams open (daemon \(st.daemonVersion), \(await ch.activeCalls) streams active)")

        // 4. Unknown method -> gRPC UNIMPLEMENTED (12).
        do {
            let _: Daemon_StatusResponse = try await ch.unary("/daemon.DaemonService/NoSuchMethod", Daemon_StatusRequest())
            check(false, "unknown method should fail")
        } catch let s as GRPCStatus {
            check(s.code == 12, "unknown method -> \(s)")
        }

        // 5. Cancel both subscriptions (RST_STREAM) and wait for them to end.
        statusSub.cancel()
        eventsSub.cancel()
        _ = await statusSub.result
        _ = await eventsSub.result
        check(true, "subscriptions cancelled")

        // 6. Connection still healthy after errors and cancellations.
        for i in 1...20 {
            let s: Daemon_StatusResponse = try await ch.unary("/daemon.DaemonService/Status", statusReq())
            if s.daemonVersion.isEmpty { check(false, "unary #\(i)") }
        }
        check(true, "20 more unary calls on the same connection (\(await ch.activeCalls) streams active)")

        // 7. Concurrent unary calls.
        try await withThrowingTaskGroup(of: String.self) { g in
            for _ in 0..<10 {
                g.addTask {
                    let s: Daemon_StatusResponse = try await ch.unary("/daemon.DaemonService/Status", statusReq())
                    return s.status
                }
            }
            var n = 0
            for try await _ in g { n += 1 }
            check(n == 10, "10 concurrent unary calls")
        }
        print("selftest passed")
    }
}
