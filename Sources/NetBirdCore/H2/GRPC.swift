// gRPC over HTTP/2 (https://github.com/grpc/grpc/blob/master/doc/PROTOCOL-HTTP2.md),
// sans-I/O: request headers, length-prefixed message framing, and per-call
// response state (headers -> messages -> trailers).

public struct GRPCStatus: Error, Equatable, CustomStringConvertible {
    public let code: Int
    public let message: String
    public init(code: Int, message: String) {
        self.code = code
        self.message = message
    }
    public static let ok = GRPCStatus(code: 0, message: "")
    // Codes we produce locally (https://grpc.github.io/grpc/core/md_doc_statuscodes.html)
    static func cancelled(_ m: String) -> GRPCStatus { .init(code: 1, message: m) }
    static func unknown(_ m: String) -> GRPCStatus { .init(code: 2, message: m) }
    static func `internal`(_ m: String) -> GRPCStatus { .init(code: 13, message: m) }
    static func unavailable(_ m: String) -> GRPCStatus { .init(code: 14, message: m) }

    public var description: String { "gRPC status \(code)\(message.isEmpty ? "" : ": \(message)")" }
}

enum GRPCWire {
    static func requestHeaders(path: String, authority: String = "localhost") -> [Header] {
        [
            Header(":method", "POST"),
            Header(":scheme", "http"),
            Header(":path", path),
            Header(":authority", authority),
            Header("content-type", "application/grpc+proto"),
            Header("te", "trailers"),
        ]
    }

    /// 1-byte compressed flag (always 0) + 4-byte big-endian length + message.
    static func frame(_ message: [UInt8]) -> [UInt8] {
        [0] + be32(UInt32(message.count)) + message
    }

    /// Percent-decoding for grpc-message (spec: percent-encoded UTF-8).
    static func decodeMessage(_ s: String) -> String {
        guard s.contains("%") else { return s }
        var out: [UInt8] = []
        let b = Array(s.utf8)
        var i = 0
        while i < b.count {
            if b[i] == UInt8(ascii: "%"), i + 2 < b.count,
                let v = UInt8(String(decoding: b[i + 1...i + 2], as: UTF8.self), radix: 16)
            {
                out.append(v)
                i += 3
            } else {
                out.append(b[i])
                i += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }
}

/// Reassembles length-prefixed messages from DATA payloads.
struct GRPCDeframer {
    var maxMessage = 16 << 20
    private var buf: [UInt8] = []

    mutating func feed(_ bytes: [UInt8]) throws -> [[UInt8]] {
        buf += bytes
        var out: [[UInt8]] = []
        var pos = 0
        while buf.count - pos >= 5 {
            guard buf[pos] == 0 else { throw GRPCStatus.internal("compressed message (none requested)") }
            let len = Int(readBE32(buf[pos + 1..<pos + 5]))
            guard len <= maxMessage else { throw GRPCStatus.internal("message of \(len) bytes too large") }
            guard buf.count - pos - 5 >= len else { break }
            out.append(Array(buf[pos + 5..<pos + 5 + len]))
            pos += 5 + len
        }
        if pos > 0 { buf.removeFirst(pos) }
        return out
    }

    var isEmpty: Bool { buf.isEmpty }
}

/// Response side of one call.
struct GRPCCallState {
    enum Output: Equatable {
        case message([UInt8])
        case finished(GRPCStatus)
    }

    private var sawHeaders = false
    private var deframer = GRPCDeframer()
    private(set) var done = false

    mutating func handle(_ event: H2Event) throws -> [Output] {
        guard !done else { return [] }
        switch event {
        case .headers(_, let headers, let end):
            if !sawHeaders {
                sawHeaders = true
                let status = headers.first { $0.name == ":status" }?.value
                guard status == "200" else {
                    return finish(.init(code: httpToGRPC(status), message: "HTTP status \(status ?? "missing")"))
                }
                if end { return finish(trailerStatus(headers)) }  // trailers-only response
                if let ct = headers.first(where: { $0.name == "content-type" })?.value, !ct.hasPrefix("application/grpc") {
                    return finish(.internal("unexpected content-type \(ct)"))
                }
                return []
            }
            // Second HEADERS = trailers.
            return finish(end ? trailerStatus(headers) : .internal("trailers without END_STREAM"))

        case .data(_, let bytes, let end):
            guard sawHeaders else { return finish(.internal("DATA before HEADERS")) }
            var out = try deframer.feed(bytes).map(Output.message)
            if end {
                out += finish(.internal("stream ended without trailers"))
            }
            return out

        case .reset(_, let code):
            return finish(code == H2ErrorCode.cancel.rawValue ? .cancelled("stream cancelled") : .unavailable("stream reset (HTTP/2 error \(code))"))

        case .goaway(_, let code, let debug):
            return finish(.unavailable("connection closed by daemon (GOAWAY \(code))\(debug.isEmpty ? "" : ": \(debug)")"))
        }
    }

    private mutating func finish(_ s: GRPCStatus) -> [Output] {
        done = true
        return [.finished(s)]
    }

    private func trailerStatus(_ h: [Header]) -> GRPCStatus {
        guard let raw = h.first(where: { $0.name == "grpc-status" })?.value, let code = Int(raw) else {
            return .unknown("missing grpc-status")
        }
        let msg = h.first { $0.name == "grpc-message" }?.value ?? ""
        return GRPCStatus(code: code, message: GRPCWire.decodeMessage(msg))
    }

    private func httpToGRPC(_ s: String?) -> Int {
        switch s {
        case "400": 13
        case "401": 16
        case "403": 7
        case "404": 12
        case "429", "502", "503", "504": 14
        default: 2
        }
    }
}
