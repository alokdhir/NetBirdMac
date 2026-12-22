// HPACK (RFC 7541): header compression for HTTP/2.
//
// Decoder is complete (static + dynamic table, Huffman, size updates) because
// the peer may use any of it. Encoder only emits "literal without indexing"
// with raw strings: always valid, keeps no state, and our headers are tiny.

public struct HPACKError: Error, Equatable, CustomStringConvertible {
    public let reason: String
    init(_ reason: String) { self.reason = reason }
    public var description: String { "HPACK: \(reason)" }
}

public struct Header: Equatable, Sendable {
    public var name: String
    public var value: String
    public init(_ name: String, _ value: String) {
        self.name = name
        self.value = value
    }
}

// MARK: - Integers and strings (RFC 7541 §5)

enum HPACKPrimitive {
    /// Decodes an N-bit-prefix integer starting at `pos`; the prefix byte's
    /// high bits (flags) are ignored.
    static func decodeInt(_ b: [UInt8], _ pos: inout Int, prefix: Int) throws -> Int {
        guard pos < b.count else { throw HPACKError("truncated integer") }
        let mask = (1 << prefix) - 1
        var value = Int(b[pos]) & mask
        pos += 1
        if value < mask { return value }
        var shift = 0
        while true {
            guard pos < b.count else { throw HPACKError("truncated integer") }
            let byte = Int(b[pos])
            pos += 1
            guard shift <= 28 else { throw HPACKError("integer overflow") }
            value += (byte & 0x7f) << shift
            shift += 7
            if byte & 0x80 == 0 { return value }
        }
    }

    static func encodeInt(_ value: Int, prefix: Int, flags: UInt8, into out: inout [UInt8]) {
        let mask = (1 << prefix) - 1
        if value < mask {
            out.append(flags | UInt8(value))
            return
        }
        out.append(flags | UInt8(mask))
        var v = value - mask
        while v >= 128 {
            out.append(UInt8(v & 0x7f) | 0x80)
            v >>= 7
        }
        out.append(UInt8(v))
    }

    static func decodeString(_ b: [UInt8], _ pos: inout Int) throws -> String {
        guard pos < b.count else { throw HPACKError("truncated string") }
        let huffman = b[pos] & 0x80 != 0
        let len = try decodeInt(b, &pos, prefix: 7)
        guard len <= b.count - pos else { throw HPACKError("string length past end") }
        let raw = Array(b[pos..<pos + len])
        pos += len
        let bytes = huffman ? try Huffman.decode(raw) : raw
        return String(decoding: bytes, as: UTF8.self)
    }

    static func encodeString(_ s: String, into out: inout [UInt8]) {
        let bytes = Array(s.utf8)
        encodeInt(bytes.count, prefix: 7, flags: 0, into: &out)
        out.append(contentsOf: bytes)
    }
}

// MARK: - Huffman (RFC 7541 §5.2, Appendix B)

enum Huffman {
    /// Binary decoding tree: node i has children [2i] (bit 0) and [2i+1]
    /// (bit 1); a child value >= 0 is a node index, < 0 is -(symbol+1).
    private static let tree: [Int32] = {
        var children: [Int32] = [0, 0]  // root's two child slots
        for (sym, entry) in HPACKTables.huffman.enumerated() {
            var node = 0
            for i in stride(from: Int(entry.bits) - 1, through: 0, by: -1) {
                let bit = Int((entry.code >> UInt32(i)) & 1)
                let slot = node * 2 + bit
                if i == 0 {
                    children[slot] = -Int32(sym + 1)
                } else {
                    if children[slot] == 0 {
                        children.append(contentsOf: [0, 0])
                        children[slot] = Int32(children.count / 2 - 1)
                    }
                    node = Int(children[slot])
                }
            }
        }
        return children
    }()

    static func decode(_ input: [UInt8]) throws -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(input.count * 8 / 5)
        var node = 0
        var depth = 0  // bits consumed since the last symbol
        var allOnes = true
        for byte in input {
            for i in stride(from: 7, through: 0, by: -1) {
                let bit = Int((byte >> UInt8(i)) & 1)
                let next = tree[node * 2 + bit]
                depth += 1
                if bit == 0 { allOnes = false }
                if next < 0 {
                    let sym = Int(-next - 1)
                    if sym == 256 { throw HPACKError("EOS in Huffman string") }
                    out.append(UInt8(sym))
                    node = 0
                    depth = 0
                    allOnes = true
                } else {
                    guard next != 0 else { throw HPACKError("invalid Huffman code") }
                    node = Int(next)
                }
            }
        }
        // Leftover must be a prefix of EOS: at most 7 bits, all ones.
        if depth > 7 || !allOnes { throw HPACKError("invalid Huffman padding") }
        return out
    }
}

// MARK: - Decoder

public struct HPACKDecoder: Sendable {
    private var dynamic: [Header] = []  // newest first
    private var size = 0
    /// Our SETTINGS_HEADER_TABLE_SIZE: the most the peer may set via updates.
    public private(set) var maxAllowed: Int
    private var maxSize: Int

    public init(maxTableSize: Int = 4096) {
        maxAllowed = maxTableSize
        maxSize = maxTableSize
    }

    private static func entrySize(_ h: Header) -> Int { h.name.utf8.count + h.value.utf8.count + 32 }

    private mutating func evict(toFit extra: Int) {
        while size + extra > maxSize, let last = dynamic.popLast() {
            size -= Self.entrySize(last)
        }
    }

    private mutating func insert(_ h: Header) {
        let s = Self.entrySize(h)
        evict(toFit: s)
        if s <= maxSize {  // bigger-than-table entries just empty it (§4.4)
            dynamic.insert(h, at: 0)
            size += s
        }
    }

    private func lookup(_ index: Int) throws -> Header {
        let st = HPACKTables.staticTable
        if index >= 1 && index <= st.count {
            return Header(st[index - 1].name, st[index - 1].value)
        }
        let d = index - st.count - 1
        guard index > 0, d < dynamic.count else { throw HPACKError("index \(index) out of range") }
        return dynamic[d]
    }

    public mutating func decode(_ block: [UInt8]) throws -> [Header] {
        var out: [Header] = []
        var pos = 0
        var sawHeader = false
        while pos < block.count {
            let b = block[pos]
            if b & 0x80 != 0 {  // §6.1 indexed
                let idx = try HPACKPrimitive.decodeInt(block, &pos, prefix: 7)
                guard idx != 0 else { throw HPACKError("index 0") }
                out.append(try lookup(idx))
                sawHeader = true
            } else if b & 0x40 != 0 {  // §6.2.1 literal with incremental indexing
                let h = try literal(block, &pos, prefix: 6)
                insert(h)
                out.append(h)
                sawHeader = true
            } else if b & 0x20 != 0 {  // §6.3 dynamic table size update
                guard !sawHeader else { throw HPACKError("size update after header") }
                let n = try HPACKPrimitive.decodeInt(block, &pos, prefix: 5)
                guard n <= maxAllowed else { throw HPACKError("table size \(n) over limit") }
                maxSize = n
                evict(toFit: 0)
            } else {  // §6.2.2 without indexing / §6.2.3 never indexed
                out.append(try literal(block, &pos, prefix: 4))
                sawHeader = true
            }
        }
        return out
    }

    private func literal(_ b: [UInt8], _ pos: inout Int, prefix: Int) throws -> Header {
        let idx = try HPACKPrimitive.decodeInt(b, &pos, prefix: prefix)
        let name = idx == 0 ? try HPACKPrimitive.decodeString(b, &pos) : try lookup(idx).name
        let value = try HPACKPrimitive.decodeString(b, &pos)
        return Header(name, value)
    }

    /// Dynamic table contents, newest first (for tests).
    var table: [Header] { dynamic }
    var tableSize: Int { size }
}

// MARK: - Encoder

public enum HPACKEncoder {
    /// Literal header field without indexing, new name, raw strings (§6.2.2).
    public static func encode(_ headers: [Header]) -> [UInt8] {
        var out: [UInt8] = []
        for h in headers {
            out.append(0x00)
            HPACKPrimitive.encodeString(h.name, into: &out)
            HPACKPrimitive.encodeString(h.value, into: &out)
        }
        return out
    }
}
