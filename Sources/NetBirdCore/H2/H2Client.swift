// HTTP/2 framing (RFC 9113 §4) and a sans-I/O client connection state
// machine: bytes in -> events out (+ bytes to write). No sockets here, so
// every protocol path is unit-testable.
//
// Scope is what a gRPC client on a local socket needs: prior-knowledge h2c,
// client-initiated streams, no push, no priorities. Receive flow control is
// handled by returning every consumed byte immediately via WINDOW_UPDATE.

public struct H2Error: Error, Equatable, CustomStringConvertible {
    public let reason: String
    public init(_ reason: String) { self.reason = reason }
    public var description: String { "HTTP/2: \(reason)" }
}

enum FrameType: UInt8 {
    case data = 0, headers, priority, rstStream, settings, pushPromise, ping, goaway, windowUpdate, continuation
}

enum Flag {
    static let endStream: UInt8 = 0x1
    static let ack: UInt8 = 0x1
    static let endHeaders: UInt8 = 0x4
    static let padded: UInt8 = 0x8
    static let priority: UInt8 = 0x20
}

enum SettingID: UInt16 {
    case headerTableSize = 1, enablePush, maxConcurrentStreams, initialWindowSize, maxFrameSize, maxHeaderListSize
}

public enum H2ErrorCode: UInt32 {
    case noError = 0, protocolError, internalError, flowControlError, settingsTimeout, streamClosed,
        frameSizeError, refusedStream, cancel, compressionError, connectError, enhanceYourCalm,
        inadequateSecurity, http11Required
}

struct Frame: Equatable {
    var type: UInt8
    var flags: UInt8
    var stream: UInt32
    var payload: [UInt8]

    init(_ type: FrameType, flags: UInt8 = 0, stream: UInt32 = 0, payload: [UInt8] = []) {
        self.type = type.rawValue
        self.flags = flags
        self.stream = stream
        self.payload = payload
    }

    init(rawType: UInt8, flags: UInt8, stream: UInt32, payload: [UInt8]) {
        type = rawType
        self.flags = flags
        self.stream = stream
        self.payload = payload
    }

    func encoded() -> [UInt8] {
        let n = payload.count
        var out: [UInt8] = [UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff), type, flags]
        out += be32(stream & 0x7fff_ffff)
        out += payload
        return out
    }
}

func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }
func be16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xff)] }
func readBE32(_ b: ArraySlice<UInt8>) -> UInt32 {
    let i = b.startIndex
    return UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
}

/// Splits an incoming byte stream into frames.
struct FrameReader {
    var maxFrameSize: Int = 16384
    private var buf: [UInt8] = []
    private var pos = 0

    mutating func feed(_ bytes: some Sequence<UInt8>) { buf.append(contentsOf: bytes) }

    mutating func next() throws -> Frame? {
        guard buf.count - pos >= 9 else { compact(); return nil }
        let len = Int(buf[pos]) << 16 | Int(buf[pos + 1]) << 8 | Int(buf[pos + 2])
        guard len <= maxFrameSize else { throw H2Error("frame of \(len) bytes exceeds max \(maxFrameSize)") }
        guard buf.count - pos >= 9 + len else { compact(); return nil }
        let f = Frame(
            rawType: buf[pos + 3], flags: buf[pos + 4],
            stream: readBE32(buf[pos + 5..<pos + 9]) & 0x7fff_ffff,
            payload: Array(buf[pos + 9..<pos + 9 + len]))
        pos += 9 + len
        return f
    }

    private mutating func compact() {
        if pos > 0 {
            buf.removeFirst(pos)
            pos = 0
        }
    }
}

public enum H2Event: Equatable {
    case headers(stream: UInt32, [Header], endStream: Bool)
    case data(stream: UInt32, [UInt8], endStream: Bool)
    case reset(stream: UInt32, code: UInt32)
    case goaway(lastStream: UInt32, code: UInt32, debug: String)
}

/// Client side of one HTTP/2 connection, sans I/O.
public struct H2Client {
    public static let preface = Array("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".utf8)
    /// Our receive window per stream; large so bodies rarely wait on updates.
    static let ourInitialWindow: UInt32 = 1 << 20

    private var reader = FrameReader()
    private var decoder = HPACKDecoder()
    private var nextStream: UInt32 = 1
    private var peerMaxFrame = 16384
    private var peerInitialWindow = 65535
    private var connSendWindow = 65535
    private var streamSendWindow: [UInt32: Int] = [:]
    private var open: Set<UInt32> = []
    // HEADERS/CONTINUATION assembly
    private var pendingHeaders: (stream: UInt32, block: [UInt8], endStream: Bool)?
    public private(set) var goingAway = false

    public init() {}

    /// Bytes to send first: preface, our SETTINGS, and a connection window bump.
    public func start() -> [UInt8] {
        var s: [UInt8] = []
        s += be16(SettingID.enablePush.rawValue) + be32(0)
        s += be16(SettingID.initialWindowSize.rawValue) + be32(Self.ourInitialWindow)
        var out = Self.preface
        out += Frame(.settings, payload: s).encoded()
        out += Frame(.windowUpdate, payload: be32(Self.ourInitialWindow - 65535)).encoded()
        return out
    }

    /// Opens a stream sending headers and (optionally) a body. Returns the
    /// stream id and the bytes to write.
    public mutating func request(headers: [Header], body: [UInt8]?, endStream: Bool = true) throws -> (UInt32, [UInt8]) {
        guard !goingAway else { throw H2Error("connection is going away") }
        guard nextStream < 0x7fff_ffff else { throw H2Error("stream ids exhausted") }
        let id = nextStream
        nextStream += 2
        open.insert(id)
        streamSendWindow[id] = peerInitialWindow

        var out: [UInt8] = []
        let block = HPACKEncoder.encode(headers)
        let noBody = body == nil
        var chunks = stride(from: 0, to: max(block.count, 1), by: peerMaxFrame).map {
            Array(block[$0..<min($0 + peerMaxFrame, block.count)])
        }
        let first = chunks.removeFirst()
        out += Frame(
            .headers, flags: (chunks.isEmpty ? Flag.endHeaders : 0) | (noBody && endStream ? Flag.endStream : 0),
            stream: id, payload: first
        ).encoded()
        for (i, c) in chunks.enumerated() {
            out += Frame(.continuation, flags: i == chunks.count - 1 ? Flag.endHeaders : 0, stream: id, payload: c).encoded()
        }
        if let body {
            out += try dataFrames(stream: id, body, endStream: endStream)
        }
        return (id, out)
    }

    private mutating func dataFrames(stream: UInt32, _ body: [UInt8], endStream: Bool) throws -> [UInt8] {
        // Requests here are small; rather than queueing, refuse to exceed the
        // peer's windows (would need WINDOW_UPDATE-driven buffering).
        guard body.count <= connSendWindow, body.count <= streamSendWindow[stream, default: 0] else {
            throw H2Error("request body of \(body.count) bytes exceeds peer flow-control window")
        }
        connSendWindow -= body.count
        streamSendWindow[stream, default: 0] -= body.count
        var out: [UInt8] = []
        var off = 0
        repeat {
            let end = min(off + peerMaxFrame, body.count)
            let last = end == body.count
            out += Frame(.data, flags: last && endStream ? Flag.endStream : 0, stream: stream, payload: Array(body[off..<end])).encoded()
            off = end
        } while off < body.count
        return out
    }

    /// Abandons a stream (e.g. the caller cancelled a subscription).
    public mutating func cancel(stream: UInt32) -> [UInt8] {
        guard open.remove(stream) != nil else { return [] }
        streamSendWindow[stream] = nil
        return Frame(.rstStream, stream: stream, payload: be32(H2ErrorCode.cancel.rawValue)).encoded()
    }

    /// Feeds received bytes. Returns events for the caller plus bytes that
    /// must be written back (SETTINGS/PING acks, WINDOW_UPDATEs).
    public mutating func receive(_ bytes: some Sequence<UInt8>) throws -> (events: [H2Event], write: [UInt8]) {
        reader.feed(bytes)
        var events: [H2Event] = []
        var write: [UInt8] = []
        while let f = try reader.next() {
            try handle(f, &events, &write)
        }
        return (events, write)
    }

    private mutating func handle(_ f: Frame, _ events: inout [H2Event], _ write: inout [UInt8]) throws {
        if let p = pendingHeaders {
            guard f.type == FrameType.continuation.rawValue, f.stream == p.stream else {
                throw H2Error("expected CONTINUATION for stream \(p.stream)")
            }
        }
        guard let type = FrameType(rawValue: f.type) else { return }  // unknown types are ignored (§4.1)
        switch type {
        case .settings:
            guard f.stream == 0 else { throw H2Error("SETTINGS on a stream") }
            if f.flags & Flag.ack != 0 { return }
            guard f.payload.count % 6 == 0 else { throw H2Error("bad SETTINGS length") }
            for i in stride(from: 0, to: f.payload.count, by: 6) {
                let id = UInt16(f.payload[i]) << 8 | UInt16(f.payload[i + 1])
                let v = Int(readBE32(f.payload[i + 2..<i + 6]))
                switch SettingID(rawValue: id) {
                case .maxFrameSize:
                    guard (16384...16_777_215).contains(v) else { throw H2Error("bad MAX_FRAME_SIZE \(v)") }
                    peerMaxFrame = v
                case .initialWindowSize:
                    guard v <= 0x7fff_ffff else { throw H2Error("bad INITIAL_WINDOW_SIZE") }
                    let delta = v - peerInitialWindow
                    peerInitialWindow = v
                    for k in streamSendWindow.keys { streamSendWindow[k]! += delta }
                default: break  // header table size only affects the peer's decoder; we never index
                }
            }
            write += Frame(.settings, flags: Flag.ack).encoded()

        case .ping:
            guard f.payload.count == 8 else { throw H2Error("bad PING length") }
            if f.flags & Flag.ack == 0 {
                write += Frame(.ping, flags: Flag.ack, payload: f.payload).encoded()
            }

        case .windowUpdate:
            guard f.payload.count == 4 else { throw H2Error("bad WINDOW_UPDATE length") }
            let inc = Int(readBE32(f.payload[...]) & 0x7fff_ffff)
            if f.stream == 0 { connSendWindow += inc } else if streamSendWindow[f.stream] != nil { streamSendWindow[f.stream]! += inc }

        case .goaway:
            guard f.payload.count >= 8 else { throw H2Error("bad GOAWAY length") }
            goingAway = true
            events.append(.goaway(
                lastStream: readBE32(f.payload[0..<4]) & 0x7fff_ffff, code: readBE32(f.payload[4..<8]),
                debug: String(decoding: f.payload[8...], as: UTF8.self)))

        case .rstStream:
            guard f.payload.count == 4 else { throw H2Error("bad RST_STREAM length") }
            if open.remove(f.stream) != nil {
                streamSendWindow[f.stream] = nil
                events.append(.reset(stream: f.stream, code: readBE32(f.payload[...])))
            }

        case .headers:
            var p = try unpad(f)
            if f.flags & Flag.priority != 0 {
                guard p.count >= 5 else { throw H2Error("short HEADERS priority") }
                p = Array(p[5...])
            }
            pendingHeaders = (f.stream, p, f.flags & Flag.endStream != 0)
            if f.flags & Flag.endHeaders != 0 { try finishHeaders(&events) }

        case .continuation:
            guard pendingHeaders != nil else { throw H2Error("unexpected CONTINUATION") }
            pendingHeaders!.block += f.payload
            if f.flags & Flag.endHeaders != 0 { try finishHeaders(&events) }

        case .data:
            let p = try unpad(f)
            // Return the full flow-controlled length (incl. padding) at once.
            let n = UInt32(f.payload.count)
            let end = f.flags & Flag.endStream != 0
            if n > 0 {
                write += Frame(.windowUpdate, payload: be32(n)).encoded()
                if !end && open.contains(f.stream) {
                    write += Frame(.windowUpdate, stream: f.stream, payload: be32(n)).encoded()
                }
            }
            guard open.contains(f.stream) else { return }  // late data for a cancelled stream
            if end { close(f.stream) }
            events.append(.data(stream: f.stream, p, endStream: end))

        case .pushPromise:
            throw H2Error("PUSH_PROMISE with push disabled")

        case .priority:
            break
        }
    }

    private mutating func finishHeaders(_ events: inout [H2Event]) throws {
        guard let p = pendingHeaders else { return }
        pendingHeaders = nil
        // Always decode (keeps HPACK state in sync), even for cancelled streams.
        let headers = try decoder.decode(p.block)
        guard open.contains(p.stream) else { return }
        if p.endStream { close(p.stream) }
        events.append(.headers(stream: p.stream, headers, endStream: p.endStream))
    }

    private mutating func close(_ s: UInt32) {
        open.remove(s)
        streamSendWindow[s] = nil
    }

    private func unpad(_ f: Frame) throws -> [UInt8] {
        guard f.flags & Flag.padded != 0 else { return f.payload }
        guard let padLen = f.payload.first, Int(padLen) < f.payload.count else { throw H2Error("bad padding") }
        return Array(f.payload[1..<f.payload.count - Int(padLen)])
    }

    var openStreams: Set<UInt32> { open }
}
