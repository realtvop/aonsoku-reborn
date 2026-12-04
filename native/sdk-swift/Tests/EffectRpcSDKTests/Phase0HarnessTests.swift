import Darwin
@testable import EffectRpcSDK
import Foundation
import QuickJSHost
import XCTest

final class Phase0HarnessTests: XCTestCase {
    func testEffectBundleAndBenchmarks() async throws {
        let bundle = try makeBundle(entry: "packages/core/src/phase0-entry.ts")
        let bundleKB = Double(bundle.utf8.count) / 1024

        try await withDeadline(seconds: 30) {
            let text = "音楽 🎵"
            let service = Phase0HostFixture()
            let coldStart = ContinuousClock.now
            let host = try QuickJSHost()
            let client = Phase0CoreClient(client: EffectRpcClient(transport: host))
            let server = HostRpcServer(transport: host)
            Phase0HostDispatcher.register(on: server, host: service)
            defer { withExtendedLifetime(server) {} }

            try host.evalModule(bundle, filename: "phase0-core.bundle.js")
            let echo = try await client.echo(.init(text: text))
            let coldStartMs = milliseconds(since: coldStart)
            let idleRssMB = try residentMiB()
            XCTAssertEqual(echo, text)

            let streamStart = ContinuousClock.now
            var count = 0
            for try await song in client.streamSongs(.init(count: 10_000)) {
                count += 1
                guard song.id == "song-\(count)" else {
                    XCTFail("Out of order at song \(count): \(song.id)")
                    break
                }
            }
            let stream10kMs = milliseconds(since: streamStart)
            let peakRssMB = try residentMiB()
            XCTAssertEqual(count, 10_000)
            host.runGC()
            // The echo queues behind GC on the same worker, so GC has finished when it returns.
            _ = try await client.echo(.init(text: text))
            let postGcRssMB = try residentMiB()

            // Inspect wire batches outside the timed transfer.
            let frames = FrameLog()
            let unsubscribe = host.onFrame { frames.append($0) }
            for try await _ in client.streamSongs(.init(count: 401)) {}
            unsubscribe()
            let chunkSizes = frames.messages(on: .core).compactMap { message -> Int? in
                if case .chunk(_, let values) = message { return values.count }
                return nil
            }
            XCTAssertEqual(chunkSizes, [200, 200, 1])

            let label = try await client.callHost(.init(text: text))
            XCTAssertEqual(label, "native:\(text)")
            let before = try await client.cleanupCount()
            XCTAssertEqual(before, 0)

            let pending = Task { try await client.slowCancellable(.init(label: text)) }
            defer { pending.cancel() }
            var events = service.events.makeAsyncIterator()
            let started = await events.next()
            XCTAssertEqual(started, .started(text))
            guard started == .started(text) else { return }
            pending.cancel()
            do {
                _ = try await pending.value
                XCTFail("Expected Swift task cancellation")
            } catch is CancellationError {}

            let stopped = await events.next()
            XCTAssertEqual(stopped, .finished(cancelled: true))
            let active = await service.active
            XCTAssertEqual(active, 0)
            // The reverse Interrupt can reach the host before the Effect finalizer completes.
            while try await client.cleanupCount() == 0 {
                try await Task.sleep(for: .milliseconds(1))
            }
            let cleanups = try await client.cleanupCount()
            XCTAssertEqual(cleanups, 1)

            let format = "[PHASE0_BENCH] bundleKB=%.2f coldStartMs=%.2f idleRssMB=%.2f "
                + "stream10kMs=%.2f peakRssMB=%.2f postGcRssMB=%.2f"
            print(String(
                format: format,
                locale: Locale(identifier: "en_US_POSIX"),
                bundleKB, coldStartMs, idleRssMB, stream10kMs, peakRssMB, postGcRssMB
            ))
        }
    }

    func testGoldenContractVectors() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "contract-vectors", withExtension: "json"))
        let vectors = try JSONDecoder().decode(ContractVectors.self, from: Data(contentsOf: url))
        XCTAssertEqual(vectors.version, 1)
        XCTAssertEqual(vectors.core.channel, 0)
        XCTAssertEqual(vectors.host.channel, 1)
        XCTAssertEqual(vectors.core.schemas.count, 3)
        XCTAssertTrue(vectors.host.schemas.isEmpty)
        try assertRoundTrips(XCTUnwrap(vectors.core.schemas["Song"]), as: Song.self)
        try assertRoundTrips(XCTUnwrap(vectors.core.schemas["Phase0Event"]), as: Phase0Event.self)
        try assertRoundTrips(XCTUnwrap(vectors.core.schemas["Phase0Status"]), as: Phase0EventLabelChangedStatus.self)

        let core = vectors.core.rpcs
        XCTAssertEqual(core.count, 5)
        try XCTUnwrap(core["echo"]).assertPayloadAndSuccess(CoreEchoPayload.self, String.self)
        let callHost = try XCTUnwrap(core["callHost"])
        try callHost.assertPayloadAndSuccess(CoreCallHostPayload.self, String.self)
        try assertRoundTrips(XCTUnwrap(callHost.error), as: CoreCallHostError.self)
        try XCTUnwrap(core["cleanupCount"]).assertPayloadAndSuccess(RpcVoid.self, Int64.self)
        try XCTUnwrap(core["slowCancellable"]).assertPayloadAndSuccess(CoreSlowCancellablePayload.self, String.self)
        let streamSongs = try XCTUnwrap(core["streamSongs"])
        XCTAssertTrue(streamSongs.stream)
        try streamSongs.assertPayloadAndSuccess(CoreStreamSongsPayload.self, Song.self)

        let host = vectors.host.rpcs
        XCTAssertEqual(host.count, 2)
        try XCTUnwrap(host["Host.fetchLabel"]).assertPayloadAndSuccess(HostFetchLabelPayload.self, String.self)
        try XCTUnwrap(host["Host.awaitCancel"]).assertPayloadAndSuccess(HostAwaitCancelPayload.self, String.self)
    }
}

private actor Phase0HostFixture: Phase0HostService {
    enum Event: Equatable {
        case started(String)
        case finished(cancelled: Bool)
    }

    let (events, continuation) = AsyncStream<Event>.makeStream()
    private(set) var active = 0

    func fetchLabel(_ payload: HostFetchLabelPayload) async throws -> String {
        "native:\(payload.text)"
    }

    func awaitCancel(_ payload: HostAwaitCancelPayload) async throws -> String {
        active += 1
        continuation.yield(.started(payload.label))
        defer {
            active -= 1
            continuation.yield(.finished(cancelled: Task.isCancelled))
            continuation.finish()
        }
        try await Task.sleep(for: .seconds(60))
        return payload.label
    }
}

private func milliseconds(since start: ContinuousClock.Instant) -> Double {
    let elapsed = start.duration(to: .now).components
    return Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
}

private func residentMiB() throws -> Double {
    var info = mach_task_basic_info()
    // task_info counts integer_t words.
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    guard result == KERN_SUCCESS else { throw NSError(domain: NSMachErrorDomain, code: Int(result)) }
    return Double(info.resident_size) / (1024 * 1024)
}

private struct ContractVectors: Decodable {
    struct Channel: Decodable {
        let channel: Int
        let schemas: [String: [RpcJSON]]
        let groups: [Group]

        var rpcs: [String: Rpc] {
            Dictionary(uniqueKeysWithValues: groups.flatMap(\.rpcs).map { ($0.tag, $0) })
        }
    }

    struct Group: Decodable {
        let rpcs: [Rpc]
    }

    struct Rpc: Decodable {
        let tag: String
        let stream: Bool
        let payload: [RpcJSON]
        let success: [RpcJSON]
        let error: [RpcJSON]?

        func assertPayloadAndSuccess<P: Codable, S: Codable>(_ payloadType: P.Type, _ successType: S.Type) throws {
            try assertRoundTrips(payload, as: payloadType)
            try assertRoundTrips(success, as: successType)
        }
    }

    let version: Int
    let core: Channel
    let host: Channel
}

private func assertRoundTrips<T: Codable>(_ samples: [RpcJSON], as type: T.Type) throws {
    XCTAssertFalse(samples.isEmpty, "\(type)")
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    for sample in samples {
        let decoded = try sample.decode(type)
        XCTAssertEqual(try encoder.encode(decoded), try encoder.encode(sample), "\(type)")
    }
}
