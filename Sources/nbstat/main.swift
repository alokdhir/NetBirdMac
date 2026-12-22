// nbstat: smoke test for the NetBirdCore socket client.
import Foundation
import NetBirdCore

@main
struct NBStat {
    static func main() async {
        do {
            let st = try await Daemon().status()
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
        } catch {
            FileHandle.standardError.write("nbstat: \(error)\n".data(using: .utf8)!)
            exit(1)
        }
    }
}
