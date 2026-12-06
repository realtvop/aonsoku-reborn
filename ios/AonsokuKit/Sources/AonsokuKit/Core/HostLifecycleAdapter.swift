import AonsokuCoreGenerated
import Foundation
import Network

public struct HostLifecycleAdapter: HostLifecycleService {
    private let observe: @Sendable (AsyncThrowingStream<HostLifecycleEvent, Error>.Continuation) async -> ObservationToken

    public init() {
        observe = { continuation in await Self.observePlatform(continuation) }
    }

    init(observe: @escaping @Sendable (AsyncThrowingStream<HostLifecycleEvent, Error>.Continuation) async -> ObservationToken) {
        self.observe = observe
    }

    public func events(
        emit: @escaping @Sendable ([HostLifecycleEvent]) async throws -> Void
    ) async throws {
        let (stream, continuation) = AsyncThrowingStream<HostLifecycleEvent, Error>
            .makeStream(bufferingPolicy: .bufferingNewest(64))
        let observation = await observe(continuation)
        defer { observation.cancel() }
        do {
            for try await event in stream { try await emit([event]) }
        } catch {
            throw HostLifecycleEventsError.hostError(kind: CoreHostFailure.kind(for: error))
        }
    }

    @MainActor
    private static func observePlatform(
        _ continuation: AsyncThrowingStream<HostLifecycleEvent, Error>.Continuation
    ) -> ObservationToken {
        let path = NWPathMonitor()
        path.pathUpdateHandler = { value in
            continuation.yield(.networkChanged(metered: value.isExpensive, online: value.status == .satisfied))
        }
        path.start(queue: DispatchQueue(label: "aonsoku.core.lifecycle.network"))

        let app = SystemApplicationLifecycle().observe { event in
            continuation.yield(.appState(foreground: event == .willEnterForeground))
        }
        let power = PlatformPower.makeSource().observe { event in
            continuation.yield(.power(event: event == .willSleep ? .sleep : .wake))
        }
        let audio = PlatformAudio.makeSession()
        let routes = audio.observeRouteChanges { event in
            continuation.yield(.audioRouteChanged(outputUnavailable: event.reason == .oldDeviceUnavailable))
        }
        let interruptions = audio.observeInterruptions { event in
            switch event {
            case .began: continuation.yield(.audioInterruption(phase: .began, shouldResume: false))
            case .ended(let resume): continuation.yield(.audioInterruption(phase: .ended, shouldResume: resume))
            }
        }
        // Observation APIs may keep weak references to their audio source.
        return ObservationToken {
            withExtendedLifetime(audio) {
                interruptions.cancel()
                routes.cancel()
            }
            app.cancel()
            power.cancel()
            path.cancel()
            continuation.finish()
        }
    }
}
