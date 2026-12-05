import Foundation

/// Serves Effect core calls to native handlers over channel 1.
public final class HostRpcServer: @unchecked Sendable {
    private typealias Emit = @Sendable ([RpcJSON]) async throws -> Void
    private typealias Handler = @Sendable (RpcJSON, @escaping Emit, @Sendable () -> Void) async -> RpcExit
    private typealias EncodeFailure = @Sendable (any Error) throws -> RpcJSON?

    private struct Active {
        let generation: UUID
        let task: Task<Void, Never>
        var ack: CheckedContinuation<Void, any Error>?
        var discardReplied = false
    }

    private let transport: any RpcFrameTransport
    private let queue = DispatchQueue(label: "aonsoku.rpc.host")
    private let handlerLock = NSLock()
    private let running = DispatchGroup()
    private var handlers: [String: Handler] = [:]
    private var active: [RpcRequestID: Active] = [:]
    private var ending = false
    private var closed = false
    private var unsubscribeFailure: (@Sendable () -> Void)?
    private var unsubscribe: (@Sendable () -> Void)?

    public init(transport: any RpcFrameTransport) {
        self.transport = transport
        unsubscribe = transport.onFrame { [weak self] frame in
            guard let self else { return }
            queue.async { self.receive(frame) }
        }
        unsubscribeFailure = transport.onFailure { [weak self] _ in
            guard let self else { return }
            queue.async { self.transportFailed() }
        }
    }

    deinit {
        unsubscribe?()
        unsubscribeFailure?()
        for request in active.values {
            request.task.cancel()
            request.ack?.resume(throwing: CancellationError())
        }
    }

    /// Stops accepting requests, cancels handlers, and waits for their cleanup.
    public func shutdown() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.transportFailed()
                self.running.notify(queue: self.queue) { continuation.resume() }
            }
        }
    }

    public func registerUnary<Payload: Decodable & Sendable, Success: Encodable & Sendable, Err: Encodable & Error & Sendable>(
        tag: String, payloadType: Payload.Type, errorType: Err.Type,
        handler: @escaping @Sendable (Payload) async throws -> Success
    ) {
        register(tag: tag, payloadType: payloadType, encodeFailure: Self.domainEncoder(errorType)) { payload, _ in
            try RpcJSON(encoding: await handler(payload))
        }
    }

    public func registerUnary<Payload: Decodable & Sendable, Success: Encodable & Sendable>(
        tag: String, payloadType: Payload.Type, handler: @escaping @Sendable (Payload) async throws -> Success
    ) {
        register(tag: tag, payloadType: payloadType, encodeFailure: { _ in nil }) { payload, _ in
            try RpcJSON(encoding: await handler(payload))
        }
    }

    /// Await each emission before producing the next chunk. The call resumes when the peer sends Ack.
    public func registerStream<Payload: Decodable & Sendable, Item: Encodable & Sendable, Err: Encodable & Error & Sendable>(
        tag: String, payloadType: Payload.Type, errorType: Err.Type,
        handler: @escaping @Sendable (Payload, @escaping @Sendable ([Item]) async throws -> Void) async throws -> Void
    ) {
        registerStream(tag: tag, payloadType: payloadType, encodeFailure: Self.domainEncoder(errorType), handler: handler)
    }

    public func registerStream<Payload: Decodable & Sendable, Item: Encodable & Sendable>(
        tag: String, payloadType: Payload.Type,
        handler: @escaping @Sendable (Payload, @escaping @Sendable ([Item]) async throws -> Void) async throws -> Void
    ) {
        registerStream(tag: tag, payloadType: payloadType, encodeFailure: { _ in nil }, handler: handler)
    }

    private func registerStream<Payload: Decodable & Sendable, Item: Encodable & Sendable>(
        tag: String, payloadType: Payload.Type, encodeFailure: @escaping EncodeFailure,
        handler: @escaping @Sendable (Payload, @escaping @Sendable ([Item]) async throws -> Void) async throws -> Void
    ) {
        register(tag: tag, payloadType: payloadType, encodeFailure: encodeFailure) { payload, emit in
            try await handler(payload) { items in
                if !items.isEmpty { try await emit(items.map { try RpcJSON(encoding: $0) }) }
            }
            return .null
        }
    }

    private func register<Payload: Decodable & Sendable>(
        tag: String, payloadType: Payload.Type, encodeFailure: @escaping EncodeFailure,
        operation: @escaping @Sendable (Payload, @escaping Emit) async throws -> RpcJSON
    ) {
        handlerLock.withLock {
            handlers[tag] = { wire, emit, started in
                let payload: Payload
                do { payload = try wire.decode(payloadType) }
                catch { return Self.die(RpcDefectError.protocolViolation("Could not decode host RPC payload for \(tag): \(error)")) }
                do {
                    try Task.checkCancellation()
                    started()
                    return .success(try await operation(payload, emit))
                } catch is CancellationError {
                    return .failure([.interrupt(nil)])
                } catch {
                    do {
                        if let domainError = try encodeFailure(error) {
                            return .failure([.fail(domainError)])
                        }
                    } catch {
                        return Self.die(RpcDefectError.protocolViolation("Could not encode host RPC domain error: \(error)"))
                    }
                    return Self.die(error)
                }
            }
        }
    }

    private func transportFailed() {
        closed = true
        for request in active.values {
            request.task.cancel()
            request.ack?.resume(throwing: CancellationError())
        }
        active.removeAll()
        handlerLock.withLock { handlers.removeAll() }
    }

    private func receive(_ frame: String) {
        guard !closed else { return }
        do {
            guard let message = try RpcFrame.decode(frame, on: .host) else { return }
            switch message {
            case .request(let request):
                start(request)
            case .ack(let id):
                let ack = active[id]?.ack
                active[id]?.ack = nil
                ack?.resume()
            case .interrupt(let id):
                let request = remove(id)
                request?.task.cancel()
                request?.ack?.resume(throwing: CancellationError())
            case .ping:
                send(.pong)
            case .eof:
                ending = !active.isEmpty
            default:
                throw RpcDefectError.protocolViolation("Unexpected host-bound RPC message")
            }
        } catch {
            let defect = RpcDefectError.protocolViolation("Could not receive host RPC frame: \(error)")
            send(.defect(defect.encodedDefect))
        }
    }

    private func start(_ request: RpcRequest) {
        let notification = request.isNotification != nil
        let discard = request.discard != nil && !notification
        let id: RpcRequestID = notification ? .string(UUID().uuidString) : request.id
        guard !ending, active[id] == nil else {
            if !notification {
                let defect = RpcDefectError.protocolViolation("Host RPC request arrived after Eof or reused an active ID")
                send(.defect(defect.encodedDefect))
            }
            return
        }
        guard let handler = handlerLock.withLock({ handlers[request.tag] }) else {
            if !notification {
                send(.exit(id, Self.die(RpcDefectError.protocolViolation("Unknown host RPC tag: \(request.tag)"))))
            }
            return
        }
        let generation = UUID()
        running.enter()
        let task = Task { [weak self, running] in
            defer { running.leave() }
            let emit: Emit = { [weak self] values in
                try Task.checkCancellation()
                if notification || discard { return }
                try await withCheckedThrowingContinuation { (ack: CheckedContinuation<Void, any Error>) in
                    guard let self else {
                        ack.resume(throwing: CancellationError())
                        return
                    }
                    self.queue.async {
                        self.emit(values, id: id, generation: generation, ack: ack)
                    }
                }
            }
            let started: @Sendable () -> Void = { [weak self] in
                guard discard, let self else { return }
                queue.async {
                    guard self.active[id]?.generation == generation else { return }
                    self.active[id]?.discardReplied = true
                    self.send(.exit(id, .success(.null)))
                }
            }
            let exit = await handler(request.payload, emit, started)
            guard let self else { return }
            queue.async {
                guard self.active[id]?.generation == generation else { return }
                let finished = self.remove(id)
                finished?.ack?.resume(throwing: CancellationError())
                if !notification && finished?.discardReplied == false { self.send(.exit(id, exit)) }
            }
        }
        active[id] = Active(generation: generation, task: task)
    }

    private func emit(
        _ values: [RpcJSON], id: RpcRequestID, generation: UUID, ack: CheckedContinuation<Void, any Error>
    ) {
        guard let request = active[id], request.generation == generation else {
            ack.resume(throwing: CancellationError())
            return
        }
        guard request.ack == nil else {
            ack.resume(throwing: RpcDefectError.protocolViolation("Concurrent host RPC chunk emissions"))
            return
        }
        active[id]?.ack = ack
        send(.chunk(id, values))
    }

    private func remove(_ id: RpcRequestID) -> Active? {
        let request = active.removeValue(forKey: id)
        if active.isEmpty { ending = false }
        return request
    }

    private func send(_ message: RpcMessage) {
        if let frame = try? RpcFrame(c: .host, m: message).encode() {
            transport.sendFrame(frame)
        }
    }

    private static func domainEncoder<Err: Encodable & Error & Sendable>(_ type: Err.Type) -> EncodeFailure {
        { error in
            guard let domainError = error as? Err else { return nil }
            return try RpcJSON(encoding: domainError)
        }
    }

    private static func die(_ error: any Error) -> RpcExit {
        let defect = error as? RpcDefectError
            ?? RpcDefectError(code: "hostDefect", message: String(describing: error))
        return .failure([.die(defect.encodedDefect)])
    }
}
