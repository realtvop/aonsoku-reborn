@testable import EffectRpcSDK
import Foundation
import QuickJSHost
import XCTest

final class DuplexTests: XCTestCase {
    func testInMemoryDuplex() async throws {
        try await withDeadline {
            let wire = MemoryTransport()
            let client = EffectRpcClient(transport: wire)
            let server = HostRpcServer(transport: wire)
            server.registerUnary(tag: "label", payloadType: String.self) { "native:\($0)" }
            registerNumbers(on: server)
            let wait = registerWait(on: server)

            async let unary: String = client.callUnary(tag: "echo", payload: "音楽 🎵")
            let request = try await wire.request("echo")
            XCTAssertEqual(request.payload.string, "音楽 🎵")
            try wire.deliver(.exit(request.id, .success(request.payload)), on: .core)
            let echoed = try await unary
            XCTAssertEqual(echoed, "音楽 🎵")

            async let failure: String = client.callUnary(tag: "failure", payload: RpcVoid(), errorType: DomainError.self)
            let failed = try await wire.request("failure")
            try wire.deliver(.exit(failed.id, .failure([.fail(.string("blocked"))])), on: .core)
            do {
                _ = try await failure
                XCTFail("Expected typed domain failure")
            } catch DomainError.blocked {}

            let stream: AsyncThrowingStream<Int, Error> = client.callStream(tag: "stream", payload: RpcVoid())
            var iterator = stream.makeAsyncIterator()
            let streamed = try await wire.request("stream")
            try wire.deliver(.chunk(streamed.id, [.integer(1), .integer(2)]), on: .core)
            let first = try await iterator.next()
            XCTAssertEqual(first, 1)
            XCTAssertFalse(wire.sent.hasAck(streamed.id))
            let second = try await iterator.next()
            XCTAssertEqual(second, 2)
            XCTAssertFalse(wire.sent.hasAck(streamed.id))
            let peer = Task {
                _ = try await wire.sent.wait(on: .core) {
                    if case .ack(streamed.id) = $0 { return true }
                    return false
                }
                try wire.deliver(.exit(streamed.id, .success(.null)), on: .core)
            }
            defer { peer.cancel() }
            let end = try await iterator.next()
            XCTAssertNil(end)
            try await peer.value

            wire.deliver(#"{"c":1,"m":{"_tag":"Request","id":7,"tag":"label","payload":"音楽","headers":[]}}"#)
            let reverse = try await wire.sent.wait(on: .host) {
                if case .exit(.number(7), .success) = $0 { return true }
                return false
            }
            guard case .exit(_, .success(.string(let label))) = reverse else { throw TestError.unexpectedResponse }
            XCTAssertEqual(label, "native:音楽")

            wire.deliver(#"{"c":1,"m":{"_tag":"Request","id":8,"tag":"numbers","payload":null,"headers":[]}}"#)
            _ = try await wire.sent.wait(on: .host) {
                if case .chunk(.number(8), let values) = $0 { return values.count == 2 }
                return false
            }
            XCTAssertEqual(wire.sent.messages(on: .host).filter {
                if case .chunk(.number(8), _) = $0 { return true }
                return false
            }.count, 1)
            try wire.deliver(.ack(.number(8)), on: .host)
            _ = try await wire.sent.wait(on: .host) {
                guard case .chunk(.number(8), let values) = $0, values.count == 1,
                      case .integer(3) = values[0] else { return false }
                return true
            }
            try wire.deliver(.ack(.number(8)), on: .host)
            _ = try await wire.sent.wait(on: .host) {
                if case .exit(.number(8), .success(.null)) = $0 { return true }
                return false
            }

            let pending = Task { try await client.callUnary(tag: "wait", payload: RpcVoid()) as RpcVoid }
            defer { pending.cancel() }
            let waiting = try await wire.request("wait")
            pending.cancel()
            _ = try await wire.sent.wait(on: .core) {
                if case .interrupt(waiting.id) = $0 { return true }
                return false
            }
            do {
                _ = try await pending.value
                XCTFail("Expected Swift cancellation")
            } catch is CancellationError {}

            wire.deliver(#"{"c":1,"m":{"_tag":"Request","id":"wait","tag":"wait","payload":null,"headers":[]}}"#)
            var events = wait.makeAsyncIterator()
            let started = await events.next()
            XCTAssertEqual(started, "started")
            try wire.deliver(.interrupt(.string("wait")), on: .host)
            let stopped = await events.next()
            XCTAssertEqual(stopped, "stopped")
            try wire.deliver(.ping, on: .host)
            _ = try await wire.sent.wait(on: .host) {
                if case .pong = $0 { return true }
                return false
            }
            XCTAssertFalse(wire.sent.messages(on: .host).contains {
                if case .exit(.string("wait"), _) = $0 { return true }
                return false
            })
            withExtendedLifetime(server) {}
        }
    }

    func testBundledEffectThroughQuickJS() async throws {
        let bundle = try makeBundle(entry: "native/sdk-swift/Tests/EffectRpcSDKTests/Fixtures/duplex.ts")
        try await withDeadline {
            let host = try QuickJSHost()
            XCTAssertThrowsError(try host.evalModule(
                "await Promise.resolve(); throw new Error('ESM rejection');", filename: "rejection.mjs"
            )) { error in
                XCTAssertTrue(String(describing: error).contains("ESM rejection"))
            }
            let client = EffectRpcClient(transport: host)
            let server = HostRpcServer(transport: host)
            server.registerUnary(tag: "label", payloadType: RpcVoid.self) { _ in "native" }
            registerNumbers(on: server)
            let wait = registerWait(on: server)

            try host.evalModule(bundle, filename: "duplex.mjs")
            let result: String = try await client.callUnary(tag: "bridge", payload: ["text": "音楽 🎵"])
            XCTAssertEqual(result, "native:音楽 🎵:16")

            let stream: AsyncThrowingStream<Int, Error> = client.callStream(tag: "numbers", payload: RpcVoid())
            var numbers = [Int]()
            for try await number in stream { numbers.append(number) }
            XCTAssertEqual(numbers, [1, 2, 3])
            let reversed: [Int] = try await client.callUnary(tag: "reverseNumbers", payload: RpcVoid())
            XCTAssertEqual(reversed, [1, 2, 3])

            let pending = Task { try await client.callUnary(tag: "wait", payload: RpcVoid()) as RpcVoid }
            defer { pending.cancel() }
            var events = wait.makeAsyncIterator()
            let started = await events.next()
            XCTAssertEqual(started, "started")
            pending.cancel()
            do {
                _ = try await pending.value
                XCTFail("Expected Swift cancellation")
            } catch is CancellationError {}
            let stopped = await events.next()
            XCTAssertEqual(stopped, "stopped")
            host.runGC()
            withExtendedLifetime(server) {}
        }
    }
}

private enum TestError: Error { case timeout, bundleFailed(Int32), unexpectedResponse }
private enum DomainError: String, Codable, Error { case blocked }

func withDeadline(
    seconds: UInt64 = 5,
    _ operation: @escaping @Sendable () async throws -> Void
) async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask(operation: operation)
        group.addTask {
            try await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            throw TestError.timeout
        }
        defer { group.cancelAll() }
        _ = try await group.next()
    }
}

private func registerNumbers(on server: HostRpcServer) {
    server.registerStream(tag: "numbers", payloadType: RpcVoid.self) { _, emit in
        try await emit([1, 2] as [Int])
        try await emit([3] as [Int])
    }
}

private func registerWait(on server: HostRpcServer) -> AsyncStream<String> {
    let (events, continuation) = AsyncStream<String>.makeStream()
    server.registerUnary(tag: "wait", payloadType: RpcVoid.self) { _ -> RpcVoid in
        continuation.yield("started")
        defer {
            continuation.yield("stopped")
            continuation.finish()
        }
        try await Task.sleep(nanoseconds: 60_000_000_000)
        return RpcVoid()
    }
    return events
}

func makeBundle(entry: String) throws -> String {
    #if os(iOS)
    let name = URL(fileURLWithPath: entry).deletingPathExtension().lastPathComponent
    let url = try XCTUnwrap(sdkTestResources.url(
        forResource: name, withExtension: "bundle.js", subdirectory: "DeviceFixtures"
    ), "Run scripts/prepare-ios-device-tests.sh before building the iOS tests")
    return try String(contentsOf: url, encoding: .utf8)
    #else
    let suite = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let root = (0..<4).reduce(suite) { url, _ in url.deletingLastPathComponent() }
    let directory = root.appendingPathComponent("native/sdk-swift/.build/\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let bundle = directory.appendingPathComponent("fixture.bundle.js")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.currentDirectoryURL = root
    process.arguments = [
        "node", "packages/core-protocol/scripts/build-bundle.mjs",
        entry, bundle.path,
    ]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw TestError.bundleFailed(process.terminationStatus) }
    return try String(contentsOf: bundle, encoding: .utf8)
    #endif
}

var sdkTestResources: Bundle {
    #if SWIFT_PACKAGE
    Bundle.module
    #else
    Bundle(for: DuplexTests.self)
    #endif
}

final class FrameLog: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [String] = []

    func append(_ frame: String) { lock.withLock { frames.append(frame) } }

    func messages(on channel: RpcChannel) -> [RpcMessage] {
        let snapshot = lock.withLock { frames }
        return snapshot.compactMap { try? RpcFrame.decode($0, on: channel) }
    }

    func wait(on channel: RpcChannel, matching predicate: (RpcMessage) -> Bool) async throws -> RpcMessage {
        while true {
            if let message = messages(on: channel).first(where: predicate) { return message }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    func hasAck(_ id: RpcRequestID) -> Bool {
        messages(on: .core).contains {
            if case .ack(id) = $0 { return true }
            return false
        }
    }
}

private final class MemoryTransport: RpcFrameTransport, @unchecked Sendable {
    let sent = FrameLog()
    private let lock = NSLock()
    private var subscribers: [UUID: @Sendable (String) -> Void] = [:]

    func sendFrame(_ utf8Json: String) { sent.append(utf8Json) }

    func onFrame(_ handler: @escaping @Sendable (String) -> Void) -> @Sendable () -> Void {
        let id = UUID()
        lock.withLock { subscribers[id] = handler }
        return { [weak self] in
            guard let self else { return }
            _ = lock.withLock { self.subscribers.removeValue(forKey: id) }
        }
    }

    func deliver(_ frame: String) {
        for handler in lock.withLock({ Array(subscribers.values) }) { handler(frame) }
    }

    func deliver(_ message: RpcMessage, on channel: RpcChannel) throws {
        deliver(try RpcFrame(c: channel, m: message).encode())
    }

    func request(_ tag: String) async throws -> RpcRequest {
        let message = try await sent.wait(on: .core) {
            if case .request(let request) = $0 { return request.tag == tag }
            return false
        }
        guard case .request(let request) = message else { throw TestError.unexpectedResponse }
        return request
    }
}
