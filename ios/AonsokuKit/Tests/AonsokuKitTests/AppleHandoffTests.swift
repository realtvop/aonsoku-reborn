import Foundation
@testable import AonsokuKit
import Testing

@Suite("Apple Handoff")
struct AppleHandoffTests {
    @Test func compactRoundTripPreservesPlayerState() throws {
        let state = AppleHandoffPlayerState(
            songId: "123456",
            progressSeconds: 91.25,
            durationSeconds: 241.5,
            contextQueue: ["123456", "123457", "123458"],
            contextIndex: 1,
            userQueue: ["custom-track-id"],
            inUserQueue: false,
            restorePrevious: ["123455"],
            shuffle: true,
            repeatMode: .all,
            sourceId: "playlist:abc",
            sourceName: "Road Trip",
            sourceWasPlaying: true,
            sampledAt: 1_766_870_000,
            queueWasReduced: false
        )

        let restored = try AppleHandoffPlayerState(compactData: state.compactData())
        #expect(restored.songId == state.songId)
        #expect(restored.progressSeconds == state.progressSeconds)
        #expect(restored.durationSeconds == state.durationSeconds)
        #expect(restored.contextQueue == state.contextQueue)
        #expect(restored.contextIndex == state.contextIndex)
        #expect(restored.userQueue == state.userQueue)
        #expect(restored.restorePrevious == state.restorePrevious)
        #expect(restored.shuffle)
        #expect(restored.repeatMode == .all)
        #expect(restored.sourceWasPlaying)
    }

    @Test func compactPayloadIsSmallerThanJsonForLongQueues() throws {
        let ids = (0..<500).map { String($0) }
        let state = AppleHandoffPlayerState(
            songId: ids[0], progressSeconds: 1, durationSeconds: 200,
            contextQueue: ids, contextIndex: 0, userQueue: [], inUserQueue: false,
            restorePrevious: [], shuffle: true, repeatMode: .one,
            sourceId: nil, sourceName: nil, sourceWasPlaying: true,
            sampledAt: 1_766_870_000
        )
        let compact = state.compactData().count
        let json = try JSONEncoder().encode(state).count
        #expect(compact < json)
        #expect(compact < 2_800)
    }
}
