// HPACK tests against RFC 7541 Appendix C (vectors extracted from the RFC text).
import Testing
@testable import NetBirdCore

private func hex(_ s: String) -> [UInt8] {
    var out: [UInt8] = []
    var i = s.startIndex
    while i < s.endIndex {
        let j = s.index(i, offsetBy: 2)
        out.append(UInt8(s[i..<j], radix: 16)!)
        i = j
    }
    return out
}

private struct Step {
    let id: String
    let block: String
    let headers: [Header]
    let tableSize: Int
    let table: [Header]
}

private let sequences: [(name: String, fresh: Bool, maxTable: Int, steps: [Step])] = [
    ("C.2", true, 4096, [
        Step(id: "C.2.1", block: "400a637573746f6d2d6b65790d637573746f6d2d686561646572", headers: [Header("custom-key", "custom-header")], tableSize: 55, table: [Header("custom-key", "custom-header")]),
        Step(id: "C.2.2", block: "040c2f73616d706c652f70617468", headers: [Header(":path", "/sample/path")], tableSize: 0, table: []),
        Step(id: "C.2.3", block: "100870617373776f726406736563726574", headers: [Header("password", "secret")], tableSize: 0, table: []),
        Step(id: "C.2.4", block: "82", headers: [Header(":method", "GET")], tableSize: 0, table: []),
    ]),
    ("C.3", false, 4096, [
        Step(id: "C.3.1", block: "828684410f7777772e6578616d706c652e636f6d", headers: [Header(":method", "GET"), Header(":scheme", "http"), Header(":path", "/"), Header(":authority", "www.example.com")], tableSize: 57, table: [Header(":authority", "www.example.com")]),
        Step(id: "C.3.2", block: "828684be58086e6f2d6361636865", headers: [Header(":method", "GET"), Header(":scheme", "http"), Header(":path", "/"), Header(":authority", "www.example.com"), Header("cache-control", "no-cache")], tableSize: 110, table: [Header("cache-control", "no-cache"), Header(":authority", "www.example.com")]),
        Step(id: "C.3.3", block: "828785bf400a637573746f6d2d6b65790c637573746f6d2d76616c7565", headers: [Header(":method", "GET"), Header(":scheme", "https"), Header(":path", "/index.html"), Header(":authority", "www.example.com"), Header("custom-key", "custom-value")], tableSize: 164, table: [Header("custom-key", "custom-value"), Header("cache-control", "no-cache"), Header(":authority", "www.example.com")]),
    ]),
    ("C.4", false, 4096, [
        Step(id: "C.4.1", block: "828684418cf1e3c2e5f23a6ba0ab90f4ff", headers: [Header(":method", "GET"), Header(":scheme", "http"), Header(":path", "/"), Header(":authority", "www.example.com")], tableSize: 57, table: [Header(":authority", "www.example.com")]),
        Step(id: "C.4.2", block: "828684be5886a8eb10649cbf", headers: [Header(":method", "GET"), Header(":scheme", "http"), Header(":path", "/"), Header(":authority", "www.example.com"), Header("cache-control", "no-cache")], tableSize: 110, table: [Header("cache-control", "no-cache"), Header(":authority", "www.example.com")]),
        Step(id: "C.4.3", block: "828785bf408825a849e95ba97d7f8925a849e95bb8e8b4bf", headers: [Header(":method", "GET"), Header(":scheme", "https"), Header(":path", "/index.html"), Header(":authority", "www.example.com"), Header("custom-key", "custom-value")], tableSize: 164, table: [Header("custom-key", "custom-value"), Header("cache-control", "no-cache"), Header(":authority", "www.example.com")]),
    ]),
    ("C.5", false, 256, [
        Step(id: "C.5.1", block: "4803333032580770726976617465611d4d6f6e2c203231204f637420323031332032303a31333a323120474d546e1768747470733a2f2f7777772e6578616d706c652e636f6d", headers: [Header(":status", "302"), Header("cache-control", "private"), Header("date", "Mon, 21 Oct 2013 20:13:21 GMT"), Header("location", "https://www.example.com")], tableSize: 222, table: [Header("location", "https://www.example.com"), Header("date", "Mon, 21 Oct 2013 20:13:21 GMT"), Header("cache-control", "private"), Header(":status", "302")]),
        Step(id: "C.5.2", block: "4803333037c1c0bf", headers: [Header(":status", "307"), Header("cache-control", "private"), Header("date", "Mon, 21 Oct 2013 20:13:21 GMT"), Header("location", "https://www.example.com")], tableSize: 222, table: [Header(":status", "307"), Header("location", "https://www.example.com"), Header("date", "Mon, 21 Oct 2013 20:13:21 GMT"), Header("cache-control", "private")]),
        Step(id: "C.5.3", block: "88c1611d4d6f6e2c203231204f637420323031332032303a31333a323220474d54c05a04677a69707738666f6f3d4153444a4b48514b425a584f5157454f50495541585157454f49553b206d61782d6167653d333630303b2076657273696f6e3d31", headers: [Header(":status", "200"), Header("cache-control", "private"), Header("date", "Mon, 21 Oct 2013 20:13:22 GMT"), Header("location", "https://www.example.com"), Header("content-encoding", "gzip"), Header("set-cookie", "foo=ASDJKHQKBZXOQWEOPIUAXQWEOIU; max-age=3600; version=1")], tableSize: 215, table: [Header("set-cookie", "foo=ASDJKHQKBZXOQWEOPIUAXQWEOIU; max-age=3600; version=1"), Header("content-encoding", "gzip"), Header("date", "Mon, 21 Oct 2013 20:13:22 GMT")]),
    ]),
    ("C.6", false, 256, [
        Step(id: "C.6.1", block: "488264025885aec3771a4b6196d07abe941054d444a8200595040b8166e082a62d1bff6e919d29ad171863c78f0b97c8e9ae82ae43d3", headers: [Header(":status", "302"), Header("cache-control", "private"), Header("date", "Mon, 21 Oct 2013 20:13:21 GMT"), Header("location", "https://www.example.com")], tableSize: 222, table: [Header("location", "https://www.example.com"), Header("date", "Mon, 21 Oct 2013 20:13:21 GMT"), Header("cache-control", "private"), Header(":status", "302")]),
        Step(id: "C.6.2", block: "4883640effc1c0bf", headers: [Header(":status", "307"), Header("cache-control", "private"), Header("date", "Mon, 21 Oct 2013 20:13:21 GMT"), Header("location", "https://www.example.com")], tableSize: 222, table: [Header(":status", "307"), Header("location", "https://www.example.com"), Header("date", "Mon, 21 Oct 2013 20:13:21 GMT"), Header("cache-control", "private")]),
        Step(id: "C.6.3", block: "88c16196d07abe941054d444a8200595040b8166e084a62d1bffc05a839bd9ab77ad94e7821dd7f2e6c7b335dfdfcd5b3960d5af27087f3672c1ab270fb5291f9587316065c003ed4ee5b1063d5007", headers: [Header(":status", "200"), Header("cache-control", "private"), Header("date", "Mon, 21 Oct 2013 20:13:22 GMT"), Header("location", "https://www.example.com"), Header("content-encoding", "gzip"), Header("set-cookie", "foo=ASDJKHQKBZXOQWEOPIUAXQWEOIU; max-age=3600; version=1")], tableSize: 215, table: [Header("set-cookie", "foo=ASDJKHQKBZXOQWEOPIUAXQWEOIU; max-age=3600; version=1"), Header("content-encoding", "gzip"), Header("date", "Mon, 21 Oct 2013 20:13:22 GMT")]),
    ]),
]

@Test(arguments: sequences.map(\.name))
func rfc7541AppendixC(_ name: String) throws {
    let seq = sequences.first { $0.name == name }!
    var dec = HPACKDecoder(maxTableSize: seq.maxTable)
    for step in seq.steps {
        if seq.fresh { dec = HPACKDecoder(maxTableSize: seq.maxTable) }
        let got = try dec.decode(hex(step.block))
        #expect(got == step.headers, "\(step.id) headers")
        #expect(dec.tableSize == step.tableSize, "\(step.id) table size")
        #expect(dec.table == step.table, "\(step.id) table")
    }
}

@Test func integerExamples() throws {
    // C.1.1-C.1.3
    var out: [UInt8] = []
    HPACKPrimitive.encodeInt(10, prefix: 5, flags: 0, into: &out)
    #expect(out == [0x0a])
    out = []
    HPACKPrimitive.encodeInt(1337, prefix: 5, flags: 0, into: &out)
    #expect(out == [0x1f, 0x9a, 0x0a])
    var p = 0
    #expect(try HPACKPrimitive.decodeInt([0x1f, 0x9a, 0x0a], &p, prefix: 5) == 1337)
    out = []
    HPACKPrimitive.encodeInt(42, prefix: 8, flags: 0, into: &out)
    #expect(out == [0x2a])
}

@Test func encoderRoundTrips() throws {
    let hs = [Header(":method", "POST"), Header(":path", "/daemon.DaemonService/Status"), Header("te", "trailers"), Header("x-long", String(repeating: "a", count: 300))]
    var dec = HPACKDecoder()
    #expect(try dec.decode(HPACKEncoder.encode(hs)) == hs)
    #expect(dec.tableSize == 0)
}

@Test func rejectsBadInput() {
    var dec = HPACKDecoder()
    #expect(throws: HPACKError.self) { try dec.decode([0x80]) }  // index 0
    #expect(throws: HPACKError.self) { try dec.decode([0xff, 0xff]) }  // truncated int
    #expect(throws: HPACKError.self) { try dec.decode([0xbe]) }  // index 62, empty dynamic table
    #expect(throws: HPACKError.self) { try dec.decode([0x00, 0x05, 0x61]) }  // string past end
    #expect(throws: HPACKError.self) { try dec.decode([0x3f, 0xe2, 0x1f]) }  // size update 4097 over limit
    // Huffman: padding of 8 one-bits is invalid
    #expect(throws: HPACKError.self) { try Huffman.decode([0xff]) }
}
