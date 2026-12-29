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

    @Test func hexPayloadRoundTripsAThousandSongPlaylist() throws {
        let ids = (0..<1_000).map(Self.randomHexID)
        let state = AppleHandoffPlayerState(
            songId: ids[731],
            progressSeconds: 91.25,
            durationSeconds: 241.5,
            contextQueue: ids,
            contextIndex: 731,
            userQueue: [],
            inUserQueue: false,
            restorePrevious: [],
            shuffle: true,
            repeatMode: .all,
            sourceId: "playlist:large",
            sourceName: "Large playlist",
            sourceWasPlaying: true,
            sampledAt: 1_766_870_000
        )

        let compact = state.compactData()
        let restored = try AppleHandoffPlayerState(compactData: compact)
        #expect(compact.count < 20_000)
        #expect(restored.songId == state.songId)
        #expect(restored.contextQueue == state.contextQueue)
        #expect(restored.contextIndex == state.contextIndex)
        #expect(restored.shuffle)
        #expect(restored.repeatMode == .all)
    }

    @Test func mixedIDQueueKeepsUserAndRestoreOrder() throws {
        let state = AppleHandoffPlayerState(
            songId: "ABCDEF0123456789ABCDEF0123456789",
            progressSeconds: 10,
            durationSeconds: 20,
            contextQueue: [
                "ABCDEF0123456789ABCDEF0123456789",
                "custom-track",
                "00000000000000000000000000000001",
            ],
            contextIndex: 1,
            userQueue: ["00123", "user-track"],
            inUserQueue: true,
            restorePrevious: ["previous-track"],
            shuffle: false,
            repeatMode: .one,
            sourceId: nil,
            sourceName: nil,
            sourceWasPlaying: false,
            sampledAt: 1_766_870_000
        )

        let restored = try AppleHandoffPlayerState(compactData: state.compactData())
        #expect(restored.songId == state.songId)
        #expect(restored.contextQueue == [
            state.contextQueue[0],
            "custom-track",
            state.contextQueue[2],
        ])
        #expect(restored.contextIndex == state.contextIndex)
        #expect(restored.userQueue == state.userQueue)
        #expect(restored.restorePrevious == state.restorePrevious)
        #expect(restored.inUserQueue)
        #expect(restored.repeatMode == .one)
    }

    @Test func legacyV1PayloadStillDecodes() throws {
        var raw = Data([0x41, 0x50, 0x01, 0x11])
        appendVarint(3, to: &raw)
        raw.append(0)
        appendVarint(100, to: &raw)
        raw.append(0)
        appendVarint(101, to: &raw)
        raw.append(1)
        let custom = Data("custom".utf8)
        appendVarint(UInt64(custom.count), to: &raw)
        raw.append(custom)
        appendVarint(1, to: &raw)
        appendUInt32(91_250, to: &raw)
        appendUInt32(241_500, to: &raw)
        appendVarint(1, to: &raw)
        appendVarint(2, to: &raw)
        appendVarint(0, to: &raw)
        appendVarint(1, to: &raw)
        appendVarint(1, to: &raw)
        appendVarint(2, to: &raw)
        appendVarint(0, to: &raw)

        var payload = Data([0x41, 0x48, 0x01, 0x00])
        payload.append(raw)
        let restored = try AppleHandoffPlayerState(compactData: payload)
        #expect(restored.songId == "101")
        #expect(restored.contextQueue == ["100", "101"])
        #expect(restored.contextIndex == 1)
        #expect(restored.userQueue == ["custom"])
        #expect(restored.sourceWasPlaying)
    }

    @Test func unknownV2CompressionIsRejected() throws {
        let state = AppleHandoffPlayerState(
            songId: "song",
            progressSeconds: 1,
            durationSeconds: 2,
            contextQueue: ["song"],
            contextIndex: 0,
            userQueue: [],
            inUserQueue: false,
            restorePrevious: [],
            shuffle: false,
            repeatMode: .off,
            sourceId: nil,
            sourceName: nil,
            sourceWasPlaying: false,
            sampledAt: 1_766_870_000
        )
        var payload = state.compactData()
        payload[payload.startIndex + 4] = 99
        var rejected = false
        do {
            _ = try AppleHandoffPlayerState(compactData: payload)
        } catch {
            rejected = true
        }
        #expect(rejected)
    }

    @Test func emptyContextNormalizesToCurrentSong() throws {
        let state = AppleHandoffPlayerState(
            songId: "song",
            progressSeconds: 1,
            durationSeconds: 2,
            contextQueue: [],
            contextIndex: 0,
            userQueue: [],
            inUserQueue: false,
            restorePrevious: [],
            shuffle: false,
            repeatMode: .off,
            sourceId: nil,
            sourceName: nil,
            sourceWasPlaying: false,
            sampledAt: 1_766_870_000
        )
        let restored = try AppleHandoffPlayerState(compactData: state.compactData())
        #expect(restored.contextQueue == ["song"])
        #expect(restored.contextIndex == 0)
        #expect(restored.queueWasReduced)
    }

    @Test func oversizedQueueKeepsCurrentAndBudgetedContextSongs() throws {
        let ids = (0..<200).map(Self.randomHexID)
        let state = AppleHandoffPlayerState(
            songId: ids[150],
            progressSeconds: 1,
            durationSeconds: 2,
            contextQueue: ids,
            contextIndex: 150,
            userQueue: ["user-song"],
            inUserQueue: false,
            restorePrevious: ["previous-song"],
            shuffle: true,
            repeatMode: .off,
            sourceId: nil,
            sourceName: nil,
            sourceWasPlaying: false,
            sampledAt: 1_766_870_000
        )
        let payload = try #require(state.activityPayload(maxBytes: 1_000))
        #expect(payload.data.count <= 1_000)
        #expect(payload.state.contextQueue.count > 1)
        #expect(payload.state.contextQueue[payload.state.contextIndex] == state.songId)
        #expect(payload.state.contextQueue.contains(ids[199]))
        #expect(payload.state.userQueue == state.userQueue)
        #expect(payload.state.restorePrevious.isEmpty)
        #expect(payload.state.queueWasReduced)
    }

    private static func randomHexID(_ index: Int) -> String {
        var value = UInt64(index) &+ 0x9E3779B97F4A7C15
        func next() -> UInt64 {
            value &+= 0x9E3779B97F4A7C15
            var result = value
            result = (result ^ (result >> 30)) &* 0xBF58476D1CE4E5B9
            result = (result ^ (result >> 27)) &* 0x94D049BB133111EB
            return result ^ (result >> 31)
        }
        return String(format: "%016llx%016llx", next(), next())
    }

    private func appendVarint(_ value: UInt64, to data: inout Data) {
        var value = value
        while value >= 0x80 {
            data.append(UInt8(truncatingIfNeeded: value) | 0x80)
            value >>= 7
        }
        data.append(UInt8(truncatingIfNeeded: value))
    }

    private func appendUInt32(_ value: UInt32, to data: inout Data) {
        data.append(contentsOf: withUnsafeBytes(of: value.littleEndian, Array.init))
    }
}
