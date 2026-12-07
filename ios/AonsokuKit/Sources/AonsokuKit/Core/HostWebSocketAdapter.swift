import AonsokuCoreGenerated
import Foundation

public protocol CoreWebSocketBackend: Sendable {
    func wsConnect(_ payload: HostWebSocketRequest,
                   emit: @escaping @Sendable ([HostWebSocketEvent]) async throws -> Void) async throws
    func wsSend(_ payload: HostWsSendPayload) async throws
    func wsClose(_ payload: HostWsClosePayload) async throws
}

public actor HostWebSocketAdapter: CoreWebSocketBackend {
    private var sockets: [String: URLSessionWebSocketTask] = [:]

    public init() {}

    private func connect(
        _ payload: HostWebSocketRequest
    ) async throws -> (String, URLSession, AsyncThrowingStream<HostWebSocketEvent, Error>) {
        let request = try CoreHostFailure.request(url: payload.url, schemes: ["ws", "wss"], headers: payload.headers)
        guard let url = request.url else { throw CoreHostFailure(.other) }
        let id = UUID().uuidString
        let (events, continuation) = AsyncThrowingStream<HostWebSocketEvent, Error>
            .makeStream(bufferingPolicy: .bufferingOldest(64))
        let delegate = CoreSocketDelegate(id: id, events: continuation)
        let session = try await NetworkService.streamingSession(
            for: url, delegate: delegate, configuration: .ephemeral
        )
        guard !Task.isCancelled else {
            session.invalidateAndCancel()
            throw CancellationError()
        }
        let socket = session.webSocketTask(with: request)
        sockets[id] = socket
        continuation.onTermination = { [weak self] _ in
            session.invalidateAndCancel()
            Task { await self?.remove(id) }
        }
        socket.resume()
        return (id, session, events)
    }

    private func remove(_ id: String) { sockets.removeValue(forKey: id) }

    public func wsConnect(
        _ payload: HostWebSocketRequest,
        emit: @escaping @Sendable ([HostWebSocketEvent]) async throws -> Void
    ) async throws {
        do {
            let (id, session, events) = try await connect(payload)
            defer {
                remove(id)
                session.invalidateAndCancel()
            }
            for try await event in events { try await emit([event]) }
            try Task.checkCancellation()
        } catch {
            let kind = CoreHostFailure.kind(for: error)
            if kind != .cancelled {
                NativeLogger.shared.warn("WebSocket connection failed kind=\(kind.rawValue)", source: "CoreWebSocket")
            }
            throw HostWsConnectError.hostError(kind: kind)
        }
    }

    public func wsSend(_ payload: HostWsSendPayload) async throws {
        guard let socket = sockets[payload.connectionId] else {
            throw HostWsSendError.hostError(kind: .connection)
        }
        do { try await socket.send(.string(payload.payload)) }
        catch { throw HostWsSendError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func wsClose(_ payload: HostWsClosePayload) throws {
        guard let socket = sockets.removeValue(forKey: payload.connectionId) else { return }
        guard let code = URLSessionWebSocketTask.CloseCode(rawValue: Int(payload.code)) else {
            sockets[payload.connectionId] = socket
            throw HostWsCloseError.hostError(kind: .other)
        }
        socket.cancel(with: code, reason: Data(payload.reason.utf8))
    }
}

private final class CoreSocketDelegate: NSObject, URLSessionWebSocketDelegate {
    let id: String
    private let terminalLock = NSLock()
    private var isFinished = false
    let events: AsyncThrowingStream<HostWebSocketEvent, Error>.Continuation

    init(id: String, events: AsyncThrowingStream<HostWebSocketEvent, Error>.Continuation) {
        self.id = id
        self.events = events
    }

    func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?
    ) {
        NativeLogger.shared.info("WebSocket opened", source: "CoreWebSocket")
        events.yield(.rpcOpen(connectionId: id))
        Task {
            do {
                while !Task.isCancelled {
                    let payload: String
                    switch try await webSocketTask.receive() {
                    case .string(let value): payload = value
                    case .data(let value): payload = value.base64EncodedString()
                    @unknown default: throw CoreHostFailure(.other)
                    }
                    switch events.yield(.message(payload: payload)) {
                    case .enqueued: continue
                    case .terminated: return
                    case .dropped: throw CoreHostFailure(.network)
                    @unknown default: throw CoreHostFailure(.other)
                    }
                }
            } catch {
                complete(webSocketTask, error: error)
            }
        }
    }

    func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?
    ) {
        finish(.closed(code: Int64(closeCode.rawValue),
                       reason: reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let socket = task as? URLSessionWebSocketTask else { return }
        complete(socket, error: error)
    }

    private func complete(_ socket: URLSessionWebSocketTask, error: Error?) {
        if socket.closeCode != .invalid {
            finish(.closed(code: Int64(socket.closeCode.rawValue),
                           reason: socket.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""))
        } else if let error {
            finish(.error(kind: CoreHostFailure.kind(for: error)))
        } else {
            finish(nil)
        }
    }

    private func finish(_ event: HostWebSocketEvent?) {
        terminalLock.withLock {
            guard !isFinished else { return }
            isFinished = true
            switch event {
            case .closed(let code, _):
                NativeLogger.shared.info("WebSocket closed code=\(code)", source: "CoreWebSocket")
            case .error(let kind) where kind != .cancelled:
                NativeLogger.shared.warn("WebSocket failed kind=\(kind.rawValue)", source: "CoreWebSocket")
            default: break
            }
            if let event, case .dropped = events.yield(event) {
                events.finish(throwing: CoreHostFailure(.network))
            } else {
                events.finish()
            }
        }
    }
}
