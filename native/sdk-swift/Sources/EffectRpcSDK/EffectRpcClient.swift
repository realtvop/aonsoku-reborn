import Foundation

/// Calls the Effect core over channel 0 of a duplex connection.
public final class EffectRpcClient: @unchecked Sendable {
    private typealias DecodeFailure = @Sendable (RpcJSON) throws -> any Error

    private struct Pending: Sendable {
        var chunk: (@Sendable ([RpcJSON]) throws -> Void)?
        let finish: @Sendable (Result<RpcExit, any Error>) -> Void
    }

    private let transport: any RpcFrameTransport
    // Serialize registration, receive and cancellation, including their outgoing frames.
    private let queue = DispatchQueue(label: "aonsoku.rpc.client")
    private var pending: [RpcRequestID: Pending] = [:]
    private var transportError: RpcDefectError?
    private var unsubscribeFailure: (@Sendable () -> Void)?
    private var unsubscribe: (@Sendable () -> Void)?

    public init(transport: any RpcFrameTransport) {
        self.transport = transport
        unsubscribe = transport.onFrame { [weak self] frame in
            guard let self else { return }
            queue.async { self.receive(frame) }
        }
        unsubscribeFailure = transport.onFailure { [weak self] error in
            guard let self else { return }
            queue.async {
                let failure = RpcDefectError.protocolViolation("RPC transport failed: \(error)")
                self.transportError = failure
                self.fail(failure)
            }
        }
    }

    deinit {
        unsubscribe?()
        unsubscribeFailure?()
        let pending = pending
        let transport = transport
        queue.async {
            for (id, request) in pending {
                if let frame = try? RpcFrame(c: .core, m: .interrupt(id)).encode() {
                    transport.sendFrame(frame)
                }
                request.finish(.failure(CancellationError()))
            }
        }
    }

    public func callUnary<Payload: Encodable & Sendable, Success: Decodable & Sendable, Err: Decodable & Error & Sendable>(
        tag: String, payload: Payload, errorType: Err.Type
    ) async throws -> Success {
        try await unary(tag: tag, payload: payload, decodeFailure: Self.domainDecoder(errorType))
    }

    public func callUnary<Payload: Encodable & Sendable, Success: Decodable & Sendable>(
        tag: String, payload: Payload
    ) async throws -> Success {
        try await unary(tag: tag, payload: payload, decodeFailure: Self.unexpectedFailure)
    }

    /// Acknowledges a chunk when the consumer asks for the next item after that chunk's last item.
    /// Release the stream and iterator when ending iteration early to interrupt the remote request.
    public func callStream<Payload: Encodable & Sendable, ChunkItem: Decodable & Sendable, Err: Decodable & Error & Sendable>(
        tag: String, payload: Payload, errorType: Err.Type, windowSize: Int = 4
    ) -> AsyncThrowingStream<ChunkItem, Error> {
        stream(tag: tag, payload: payload, windowSize: windowSize, decodeFailure: Self.domainDecoder(errorType))
    }

    public func callStream<Payload: Encodable & Sendable, ChunkItem: Decodable & Sendable>(
        tag: String, payload: Payload, windowSize: Int = 4
    ) -> AsyncThrowingStream<ChunkItem, Error> {
        stream(tag: tag, payload: payload, windowSize: windowSize, decodeFailure: Self.unexpectedFailure)
    }

    private func unary<Payload: Encodable, Success: Decodable & Sendable>(
        tag: String, payload: Payload, decodeFailure: @escaping DecodeFailure
    ) async throws -> Success {
        let id = RpcRequestID.string(UUID().uuidString)
        let frame = try requestFrame(id: id, tag: tag, payload: payload)
        let cancellation = RpcCancellationFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Success, any Error>) in
                queue.async {
                    guard !cancellation.isCancelled else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    if let error = self.transportError {
                        continuation.resume(throwing: error)
                        return
                    }
                    self.pending[id] = Pending(chunk: nil, finish: { result in
                        continuation.resume(with: Result {
                            let value = try result.get().value(decodeFailure: decodeFailure)
                            return try Self.decode(value, as: Success.self, field: "unary response")
                        })
                    })
                    self.transport.sendFrame(frame)
                }
            }
        } onCancel: {
            cancellation.cancel()
            self.cancel(id)
        }
    }

    private func stream<Payload: Encodable, Item: Decodable & Sendable>(
        tag: String, payload: Payload, windowSize: Int, decodeFailure: @escaping DecodeFailure
    ) -> AsyncThrowingStream<Item, Error> {
        guard windowSize > 0 else {
            return AsyncThrowingStream { $0.finish(throwing: RpcDefectError.protocolViolation("RPC window must be positive")) }
        }
        let id = RpcRequestID.string(UUID().uuidString)
        let frame: String
        do { frame = try requestFrame(id: id, tag: tag, payload: payload) }
        catch { return AsyncThrowingStream { $0.finish(throwing: error) } }

        let buffer = RpcStreamBuffer<Item>(queue: queue, windowSize: windowSize) { [weak self] in
            guard let self, pending[id] != nil else { return }
            send(.ack(id))
        }
        let lifetime = RpcStreamLifetime { [self] in cancel(id) }
        queue.async {
            if let error = self.transportError {
                buffer.finish(.failure(error))
                return
            }
            self.pending[id] = Pending { values in
                try buffer.append(Self.decode(.array(values), as: [Item].self, field: "stream chunk"))
            } finish: { result in
                buffer.finish(Result {
                    let value = try result.get().value(decodeFailure: decodeFailure)
                    _ = try Self.decode(value, as: RpcVoid.self, field: "stream exit")
                })
            }
            self.transport.sendFrame(frame)
        }
        return AsyncThrowingStream(unfolding: {
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                let item = try await buffer.next()
                try Task.checkCancellation()
                return item
            } onCancel: {
                lifetime.cancel()
            }
        })
    }

    private func requestFrame(id: RpcRequestID, tag: String, payload: some Encodable) throws -> String {
        do {
            let request = RpcRequest(id: id, tag: tag, payload: try RpcJSON(encoding: payload))
            return try RpcFrame(c: .core, m: .request(request)).encode()
        } catch {
            throw RpcDefectError.protocolViolation("Could not encode RPC payload for \(tag): \(error)")
        }
    }

    private func cancel(_ id: RpcRequestID) {
        queue.async { [self] in
            guard let request = pending.removeValue(forKey: id) else { return }
            send(.interrupt(id))
            request.finish(.failure(CancellationError()))
        }
    }

    private func receive(_ frame: String) {
        do {
            guard let message = try RpcFrame.decode(frame, on: .core) else { return }
            switch message {
            case .chunk(let id, let values):
                guard let request = pending[id] else { return }
                do {
                    guard let chunk = request.chunk else {
                        throw RpcDefectError.protocolViolation("Received a stream chunk for a unary request")
                    }
                    try chunk(values)
                } catch {
                    pending.removeValue(forKey: id)
                    send(.interrupt(id))
                    request.finish(.failure(error))
                }
            case .exit(let id, let exit):
                pending.removeValue(forKey: id)?.finish(.success(exit))
            case .defect(let defect):
                fail(RpcDefectError(remote: defect))
            case .clientProtocolError(let error, let ids):
                fail(RpcDefectError(remote: error.reason, code: "clientProtocolError"), ids: ids)
            case .pong:
                break
            default:
                throw RpcDefectError.protocolViolation("Unexpected client-bound RPC message")
            }
        } catch {
            fail(RpcDefectError.protocolViolation("Could not receive RPC frame: \(error)"), interrupt: true)
        }
    }

    private func fail(_ error: RpcDefectError, ids: [RpcRequestID]? = nil, interrupt: Bool = false) {
        for id in ids ?? Array(pending.keys) {
            guard let request = pending.removeValue(forKey: id) else { continue }
            if interrupt { send(.interrupt(id)) }
            request.finish(.failure(error))
        }
    }

    private func send(_ message: RpcMessage) {
        // Control messages contain only a validated request ID.
        if let frame = try? RpcFrame(c: .core, m: message).encode() {
            transport.sendFrame(frame)
        }
    }

    private static func domainDecoder<Err: Decodable & Error & Sendable>(_ type: Err.Type) -> DecodeFailure {
        { value in try decode(value, as: type, field: "domain error") }
    }

    private static let unexpectedFailure: DecodeFailure = { RpcDefectError(remote: $0, code: "remoteFailure") }

    private static func decode<T: Decodable>(_ value: RpcJSON, as type: T.Type, field: String) throws -> T {
        do { return try value.decode(type) }
        catch { throw RpcDefectError.protocolViolation("Could not decode RPC \(field): \(error)") }
    }
}

private final class RpcCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

/// Owned by the outer AsyncThrowingStream, so dropping it can cancel an outstanding request.
private final class RpcStreamLifetime: Sendable {
    let cancel: @Sendable () -> Void

    init(cancel: @escaping @Sendable () -> Void) { self.cancel = cancel }

    deinit { cancel() }
}

/// The client queue owns all buffer state, including the chunk currently being consumed.
private final class RpcStreamBuffer<Item: Sendable>: @unchecked Sendable {
    private let queue: DispatchQueue
    private let windowSize: Int
    private let acknowledge: @Sendable () -> Void
    private var chunks: [[Item]] = []
    private var offset = 0
    private var ackDue = false
    private var terminal: Result<Void, any Error>?
    private var waiting: CheckedContinuation<Item?, any Error>?

    init(queue: DispatchQueue, windowSize: Int, acknowledge: @escaping @Sendable () -> Void) {
        self.queue = queue
        self.windowSize = windowSize
        self.acknowledge = acknowledge
    }

    func append(_ values: [Item]) throws {
        guard chunks.count + (ackDue ? 1 : 0) < windowSize else {
            throw RpcDefectError.protocolViolation("Peer exceeded the RPC chunk window")
        }
        chunks.append(values)
        if let receiver = waiting {
            waiting = nil
            receiver.resume(returning: takeItem())
        }
    }

    func finish(_ result: Result<Void, any Error>) {
        terminal = result
        if let receiver = waiting {
            waiting = nil
            receiver.resume(with: result.map { nil })
        }
    }

    func next() async throws -> Item? {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                if ackDue {
                    ackDue = false
                    acknowledge()
                }
                if !chunks.isEmpty {
                    continuation.resume(returning: takeItem())
                } else if let terminal {
                    continuation.resume(with: terminal.map { nil })
                } else if waiting == nil {
                    waiting = continuation
                } else {
                    continuation.resume(throwing: RpcDefectError.protocolViolation("Concurrent RPC stream reads"))
                }
            }
        }
    }

    private func takeItem() -> Item {
        let item = chunks[0][offset]
        offset += 1
        if offset == chunks[0].count {
            chunks.removeFirst()
            offset = 0
            ackDue = true
        }
        return item
    }
}
