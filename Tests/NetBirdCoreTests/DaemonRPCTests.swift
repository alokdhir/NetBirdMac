// Every RPC the app declares must exist in the vendored daemon.proto with the
// same request/response types and streaming-ness. Catches drift after
// regenerating for a new NetBird release.
import Foundation
import Testing
@testable import NetBirdCore

private struct ProtoRPC: Equatable {
    let request: String
    let response: String
    let streaming: Bool
}

private func protoRPCs() throws -> [String: ProtoRPC] {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/NetBirdCore/Generated/daemon.proto")
    let text = try String(contentsOf: url, encoding: .utf8)
    let re = try Regex(#"rpc\s+(\w+)\s*\(\s*(\w+)\s*\)\s*returns\s*\(\s*(stream\s+)?(\w+)\s*\)"#)
    var out: [String: ProtoRPC] = [:]
    for m in text.matches(of: re) {
        let s = { (i: Int) in m.output[i].substring.map(String.init) }
        out[s(1)!] = ProtoRPC(request: "daemon." + s(2)!, response: "daemon." + s(4)!, streaming: s(3) != nil)
    }
    return out
}

@Test func declaredRPCsMatchDaemonProto() throws {
    let proto = try protoRPCs()
    #expect(proto.count > 40)
    for rpc in DaemonRPC.all {
        let want = ProtoRPC(request: rpc.requestProtoName, response: rpc.responseProtoName, streaming: rpc.streaming)
        #expect(proto[rpc.name] == want, "\(rpc.name)")
    }
}
