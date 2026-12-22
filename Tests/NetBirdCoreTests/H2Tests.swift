// HTTP/2 client + gRPC call state, driven by scripted server bytes.
import Testing
@testable import NetBirdCore

// MARK: helpers acting as the server

private func frames(_ bytes: [UInt8]) throws -> [Frame] {
    var r = FrameReader()
    r.maxFrameSize = 1 << 24
    r.feed(bytes)
    var out: [Frame] = []
    while let f = try r.next() { out.append(f) }
    return out
}

private func serverHeaders(_ stream: UInt32, _ h: [Header], end: Bool) -> [UInt8] {
    Frame(.headers, flags: Flag.endHeaders | (end ? Flag.endStream : 0), stream: stream, payload: HPACKEncoder.encode(h)).encoded()
}

private let okHeaders = [Header(":status", "200"), Header("content-type", "application/grpc")]
private let okTrailers = [Header("grpc-status", "0")]

/// Feeds bytes one at a time to prove the parser copes with any split.
private func feedBytewise(_ c: inout H2Client, _ bytes: [UInt8]) throws -> (events: [H2Event], write: [UInt8]) {
    var events: [H2Event] = []
    var write: [UInt8] = []
    for b in bytes {
        let r = try c.receive([b])
        events += r.events
        write += r.write
    }
    return (events, write)
}

private func run(_ state: inout GRPCCallState, _ events: [H2Event]) throws -> [GRPCCallState.Output] {
    try events.flatMap { try state.handle($0) }
}

// MARK: tests

@Test func startSendsPrefaceAndSettings() throws {
    let out = H2Client().start()
    #expect(Array(out.prefix(24)) == H2Client.preface)
    let fs = try frames(Array(out.dropFirst(24)))
    #expect(fs[0].type == FrameType.settings.rawValue && fs[0].flags == 0)
    #expect(fs[0].payload == be16(2) + be32(0) + be16(4) + be32(H2Client.ourInitialWindow))
    #expect(fs[1].type == FrameType.windowUpdate.rawValue && fs[1].stream == 0)
}

@Test func requestEncodesHeadersAndBody() throws {
    var c = H2Client()
    let body = GRPCWire.frame([1, 2, 3])
    let (id, out) = try c.request(headers: GRPCWire.requestHeaders(path: "/daemon.DaemonService/Status"), body: body)
    #expect(id == 1)
    let fs = try frames(out)
    #expect(fs.count == 2)
    #expect(fs[0].type == FrameType.headers.rawValue && fs[0].flags == Flag.endHeaders && fs[0].stream == 1)
    var dec = HPACKDecoder()
    let hs = try dec.decode(fs[0].payload)
    #expect(hs.contains(Header(":path", "/daemon.DaemonService/Status")))
    #expect(hs.contains(Header("te", "trailers")))
    #expect(fs[1].type == FrameType.data.rawValue && fs[1].flags == Flag.endStream)
    #expect(fs[1].payload == [0, 0, 0, 0, 3, 1, 2, 3])
    let (id2, _) = try c.request(headers: [], body: [])
    #expect(id2 == 3)
}

@Test func hugeHeaderBlockUsesContinuation() throws {
    var c = H2Client()
    let (_, out) = try c.request(headers: [Header("x-big", String(repeating: "z", count: 40000))], body: nil)
    let fs = try frames(out)
    #expect(fs.map(\.type) == [1, 9, 9])
    #expect(fs[0].flags == Flag.endStream)  // no END_HEADERS yet; no body
    #expect(fs[2].flags == Flag.endHeaders)
    var dec = HPACKDecoder()
    #expect(try dec.decode(fs.flatMap(\.payload)).first?.value.count == 40000)
}

@Test func acksSettingsAndPing() throws {
    var c = H2Client()
    let settings = Frame(.settings, payload: be16(5) + be32(32768)).encoded()
    let ping = Frame(.ping, payload: [1, 2, 3, 4, 5, 6, 7, 8]).encoded()
    let settingsAck = Frame(.settings, flags: Flag.ack).encoded()
    let r = try c.receive(settings + ping + settingsAck)
    #expect(r.events.isEmpty)
    #expect(try frames(r.write) == [Frame(.settings, flags: Flag.ack), Frame(.ping, flags: Flag.ack, payload: [1, 2, 3, 4, 5, 6, 7, 8])])
}

@Test func fullResponseSplitAnywhere() throws {
    var c = H2Client()
    let (id, _) = try c.request(headers: [], body: [])
    let m1: [UInt8] = Array(repeating: 7, count: 300)
    let m2: [UInt8] = [9]
    let payload = GRPCWire.frame(m1) + GRPCWire.frame(m2)
    var server = serverHeaders(id, okHeaders, end: false)
    server += Frame(.data, stream: id, payload: Array(payload[0..<100])).encoded()
    server += Frame(.data, stream: id, payload: Array(payload[100...])).encoded()
    server += serverHeaders(id, okTrailers, end: true)

    let r = try feedBytewise(&c, server)
    var st = GRPCCallState()
    #expect(try run(&st, r.events) == [.message(m1), .message(m2), .finished(.ok)])
    #expect(c.openStreams.isEmpty)

    // Every DATA byte is returned at connection and stream level.
    let wu = try frames(r.write).filter { $0.type == FrameType.windowUpdate.rawValue }
    #expect(wu.map(\.stream) == [0, id, 0, id])
    #expect(wu.map { readBE32($0.payload[...]) } == [100, 100, UInt32(payload.count - 100), UInt32(payload.count - 100)])
}

@Test func continuationPaddingAndPriority() throws {
    var c = H2Client()
    let (id, _) = try c.request(headers: [], body: [])
    let block = HPACKEncoder.encode(okHeaders)
    // HEADERS: PADDED + PRIORITY, first half of the block; CONTINUATION carries the rest.
    let half = block.count / 2
    let headersPayload: [UInt8] = [3] + [0, 0, 0, 0, 16] + Array(block[..<half]) + [0, 0, 0]
    var server = Frame(.headers, flags: Flag.padded | Flag.priority, stream: id, payload: headersPayload).encoded()
    server += Frame(.continuation, flags: Flag.endHeaders, stream: id, payload: Array(block[half...])).encoded()
    // Padded DATA with END_STREAM-less body, then trailers.
    server += Frame(.data, flags: Flag.padded, stream: id, payload: [2] + GRPCWire.frame([5]) + [0, 0]).encoded()
    server += serverHeaders(id, okTrailers, end: true)
    let r = try c.receive(server)
    #expect(r.events.first == .headers(stream: id, okHeaders, endStream: false))
    var st = GRPCCallState()
    #expect(try run(&st, r.events) == [.message([5]), .finished(.ok)])
}

@Test func interleavedFrameDuringHeadersIsAnError() throws {
    var c = H2Client()
    let (id, _) = try c.request(headers: [], body: [])
    var server = Frame(.headers, stream: id, payload: []).encoded()  // no END_HEADERS
    server += Frame(.ping, payload: Array(repeating: 0, count: 8)).encoded()
    #expect(throws: H2Error.self) { try c.receive(server) }
}

@Test func trailersOnlyErrorWithPercentEncodedMessage() throws {
    var c = H2Client()
    let (id, _) = try c.request(headers: [], body: [])
    let h = [Header(":status", "200"), Header("content-type", "application/grpc"), Header("grpc-status", "5"), Header("grpc-message", "profile %22home%22 not found")]
    let r = try c.receive(serverHeaders(id, h, end: true))
    var st = GRPCCallState()
    #expect(try run(&st, r.events) == [.finished(GRPCStatus(code: 5, message: "profile \"home\" not found"))])
}

@Test func nonOKHTTPStatus() throws {
    var st = GRPCCallState()
    let out = try st.handle(.headers(stream: 1, [Header(":status", "503")], endStream: true))
    #expect(out == [.finished(GRPCStatus(code: 14, message: "HTTP status 503"))])
}

@Test func missingTrailersIsAnError() throws {
    var st = GRPCCallState()
    _ = try st.handle(.headers(stream: 1, okHeaders, endStream: false))
    let out = try st.handle(.data(stream: 1, GRPCWire.frame([1]), endStream: true))
    #expect(out == [.message([1]), .finished(.internal("stream ended without trailers"))])
}

@Test func cancelSendsRstAndIgnoresLateFrames() throws {
    var c = H2Client()
    let (id, _) = try c.request(headers: [], body: [])
    #expect(try frames(c.cancel(stream: id)) == [Frame(.rstStream, stream: id, payload: be32(8))])
    #expect(c.cancel(stream: id).isEmpty)
    // Late frames for the cancelled stream: no events, HPACK still consumed,
    // connection-level window still returned.
    let r = try c.receive(serverHeaders(id, okHeaders, end: false) + Frame(.data, stream: id, payload: [1, 2, 3]).encoded())
    #expect(r.events.isEmpty)
    #expect(try frames(r.write) == [Frame(.windowUpdate, payload: be32(3))])
}

@Test func resetAndGoaway() throws {
    var c = H2Client()
    let (a, _) = try c.request(headers: [], body: [])
    let (b, _) = try c.request(headers: [], body: [])
    var r = try c.receive(Frame(.rstStream, stream: a, payload: be32(2)).encoded())
    #expect(r.events == [.reset(stream: a, code: 2)])
    var st = GRPCCallState()
    #expect(try run(&st, r.events) == [.finished(.unavailable("stream reset (HTTP/2 error 2)"))])

    r = try c.receive(Frame(.goaway, payload: be32(1) + be32(0) + Array("bye".utf8)).encoded())
    #expect(r.events == [.goaway(lastStream: 1, code: 0, debug: "bye")])
    #expect(c.goingAway)
    #expect(throws: H2Error.self) { try c.request(headers: [], body: nil) }
    _ = b
}

@Test func peerSettingsAffectFramingAndWindows() throws {
    var c = H2Client()
    _ = try c.receive(Frame(.settings, payload: be16(4) + be32(10)).encoded())  // tiny initial window
    #expect(throws: H2Error.self) { try c.request(headers: [], body: Array(repeating: 0, count: 11)) }
    #expect(throws: Never.self) { try c.request(headers: [], body: Array(repeating: 0, count: 10)) }
    // MAX_FRAME_SIZE below the protocol minimum is a connection error.
    #expect(throws: H2Error.self) { try c.receive(Frame(.settings, payload: be16(5) + be32(100)).encoded()) }
}

@Test func rejectsOversizedFrameAndPush() throws {
    var c = H2Client()
    #expect(throws: H2Error.self) { try c.receive([0x00, 0x40, 0x01, 0, 0, 0, 0, 0, 0]) }  // 16385 bytes
    var d = H2Client()
    #expect(throws: H2Error.self) { try d.receive(Frame(.pushPromise, stream: 1, payload: be32(2)).encoded()) }
}

@Test func deframerHandlesSplitsAndCompression() throws {
    var d = GRPCDeframer()
    let bytes = GRPCWire.frame([1, 2]) + GRPCWire.frame([]) + GRPCWire.frame([3])
    var got: [[UInt8]] = []
    for b in bytes { got += try d.feed([b]) }
    #expect(got == [[1, 2], [], [3]])
    #expect(d.isEmpty)
    var e = GRPCDeframer()
    #expect(throws: GRPCStatus.self) { try e.feed([1, 0, 0, 0, 0]) }
}
