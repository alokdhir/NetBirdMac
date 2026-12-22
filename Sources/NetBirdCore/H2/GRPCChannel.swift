// gRPC channel over a Unix socket using Network.framework. This is the only
// file here that does I/O; protocol logic lives in H2Client / GRPCCallState.
import Foundation
import Network
import SwiftProtobuf

public actor GRPCChannel {
    public let socketPath: String
    private let queue = DispatchQueue(label: "netbird-mac.grpc")

    private var conn: NWConnection?
    private var h2 = H2Client()
    private var ready: [CheckedContinuation<Void, Error>] = []
    private var isReady = false
    private var calls: [UInt32: Call] = [:]

    private struct Call {
        var state = GRPCCallState()
        let deliver: @Sendable (GRPCCallState.Output) -> Void
    }

    public init(socketPath: String) {
        self.socketPath = socketPath
    }

    deinit { conn?.cancel() }

    // MARK: public API

    public func unary<Req: Message, Resp: Message>(_ path: String, _ request: Req, as _: Resp.Type = Resp.self) async throws -> Resp {
        let (stream, cont) = AsyncThrowingStream<[UInt8], Error>.makeStream()
        let id = try await startCall(path, request, cont)
        var result: Resp?
        do {
            for try await bytes in stream {
                guard result == nil else { throw GRPCStatus.internal("unary call returned more than one message") }
                result = try Resp(serializedBytes: bytes)
            }
        } catch {
            cancelCall(id)
            throw error
        }
        guard let result else { throw GRPCStatus.internal("unary call returned no message") }
        return result
    }

    /// Server-streaming call. Cancelling the consuming task cancels the call.
    public nonisolated func serverStream<Req: Message, Resp: Message>(
        _ path: String, _ request: Req, as _: Resp.Type = Resp.self
    ) -> AsyncThrowingStream<Resp, Error> {
        let (raw, rawCont) = AsyncThrowingStream<[UInt8], Error>.makeStream()
        return AsyncThrowingStream { cont in
            let task = Task {
                var id: UInt32?
                var failure: Error?
                do {
                    id = try await self.startCall(path, request, rawCont)
                    for try await bytes in raw {
                        cont.yield(try Resp(serializedBytes: bytes))
                    }
                } catch {
                    failure = error
                }
                // No-op if the call already finished; otherwise RST_STREAM.
                if let id { await self.cancelCall(id) }
                if let failure { cont.finish(throwing: failure) } else { cont.finish() }
            }
            cont.onTermination = { _ in task.cancel(); rawCont.finish() }
        }
    }

    /// Calls currently in flight (diagnostics).
    public var activeCalls: Int { calls.count }

    // MARK: calls

    private func startCall<Req: Message>(
        _ path: String, _ request: Req, _ sink: AsyncThrowingStream<[UInt8], Error>.Continuation
    ) async throws -> UInt32 {
        try await connect()
        let body: [UInt8] = try request.serializedBytes()
        let (id, bytes) = try h2.request(headers: GRPCWire.requestHeaders(path: path), body: GRPCWire.frame(body))
        calls[id] = Call { out in
            switch out {
            case .message(let m): sink.yield(m)
            case .finished(let s): s == .ok ? sink.finish() : sink.finish(throwing: s)
            }
        }
        send(bytes)
        return id
    }

    private func cancelCall(_ id: UInt32) {
        guard calls.removeValue(forKey: id) != nil else { return }
        send(h2.cancel(stream: id))
    }

    // MARK: connection

    private func connect() async throws {
        if isReady { return }
        if conn == nil { open() }
        try await withCheckedThrowingContinuation { ready.append($0) }
    }

    private func open() {
        h2 = H2Client()
        let c = NWConnection(to: .unix(path: socketPath), using: .tcp)
        conn = c
        c.stateUpdateHandler = { [weak self] st in
            guard let self else { return }
            Task { await self.stateChanged(c, st) }
        }
        c.start(queue: queue)
    }

    private func stateChanged(_ c: NWConnection, _ st: NWConnection.State) {
        guard c === conn else { return }
        switch st {
        case .ready:
            isReady = true
            send(h2.start())
            receiveLoop(c)
            ready.forEach { $0.resume() }
            ready = []
        case .waiting(let e), .failed(let e):
            teardown(GRPCStatus.unavailable("NetBird daemon socket \(socketPath): \(e.localizedDescription)"))
        case .cancelled:
            teardown(GRPCStatus.unavailable("connection closed"))
        default:
            break
        }
    }

    /// Chunks are handed to the actor in order through one AsyncStream.
    private func receiveLoop(_ c: NWConnection) {
        let (chunks, cont) = AsyncStream<Result<Data, Error>>.makeStream()
        @Sendable func pump() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, eof, err in
                if let data, !data.isEmpty { cont.yield(.success(data)) }
                if let err {
                    cont.yield(.failure(err))
                    cont.finish()
                } else if eof {
                    cont.yield(.failure(GRPCStatus.unavailable("daemon closed the connection")))
                    cont.finish()
                } else {
                    pump()
                }
            }
        }
        pump()
        Task { [weak self] in
            for await chunk in chunks {
                guard let self else { return }
                await self.received(c, chunk)
            }
        }
    }

    private func received(_ c: NWConnection, _ chunk: Result<Data, Error>) {
        guard c === conn else { return }
        do {
            let (events, write) = try h2.receive(chunk.get())
            if !write.isEmpty { send(write) }
            for e in events { dispatch(e) }
        } catch {
            let s = error as? GRPCStatus ?? .unavailable("\(error)")
            send(Frame(.goaway, payload: be32(0) + be32(H2ErrorCode.protocolError.rawValue)).encoded())
            teardown(s)
        }
    }

    private func dispatch(_ e: H2Event) {
        switch e {
        case .goaway(let last, _, _):
            // Streams the daemon accepted (<= last) still complete normally.
            for id in calls.keys where id > last { deliver(id, e) }
            if calls.isEmpty { teardown(.unavailable("connection closed by daemon")) }
        case .headers(let id, _, _), .data(let id, _, _), .reset(let id, _):
            deliver(id, e)
        }
    }

    private func deliver(_ id: UInt32, _ e: H2Event) {
        guard var call = calls[id] else { return }
        let outs: [GRPCCallState.Output]
        do {
            outs = try call.state.handle(e)
        } catch {
            outs = [.finished(error as? GRPCStatus ?? .internal("\(error)"))]
            send(h2.cancel(stream: id))
        }
        calls[id] = call
        for o in outs {
            call.deliver(o)
            if case .finished = o { calls[id] = nil }
        }
        if h2.goingAway && calls.isEmpty { teardown(.unavailable("connection closed by daemon")) }
    }

    private func send(_ bytes: [UInt8]) {
        guard !bytes.isEmpty, let conn else { return }
        conn.send(content: Data(bytes), completion: .contentProcessed { _ in })
    }

    /// Fails everything in flight; the next call reconnects.
    private func teardown(_ status: GRPCStatus) {
        conn?.stateUpdateHandler = nil
        conn?.cancel()
        conn = nil
        isReady = false
        ready.forEach { $0.resume(throwing: status) }
        ready = []
        let pending = calls
        calls = [:]
        for (_, call) in pending { call.deliver(.finished(status)) }
    }
}
