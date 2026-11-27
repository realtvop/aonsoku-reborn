import XCTest
@testable import AonsokuKit

final class AudioAdapterTests: XCTestCase {
    func testRemoteCommandPayloadKeepsSelectedSongIdsAndPositions() {
        XCTAssertEqual(
            AudioPayloadCodec.decodeRemoteControlCommand([
                "type": "add_to_queue_next",
                "song_ids": ["a", "b"],
            ]),
            .addToQueue(songIds: ["a", "b"], position: "next")
        )
        XCTAssertEqual(
            AudioPayloadCodec.decodeRemoteControlCommand([
                "type": "reorder_queue",
                "from": 3,
                "to": 1,
            ]),
            .reorderQueue(from: 3, to: 1)
        )
    }

    func testRemoteCommandPayloadValidatesNumericRangesAndTypes() {
        XCTAssertEqual(
            AudioPayloadCodec.decodeRemoteControlCommand([
                "type": "seek", "seconds": 12.5,
            ]),
            .seek(12.5)
        )
        XCTAssertEqual(
            AudioPayloadCodec.decodeRemoteControlCommand([
                "type": "set_volume", "volume": 1,
            ]),
            .setVolume(1)
        )

        let invalidCommands: [[String: Any]] = [
            ["type": "seek"],
            ["type": "seek", "seconds": -1],
            ["type": "seek", "seconds": Double.infinity],
            ["type": "set_volume"],
            ["type": "set_volume", "volume": 1.1],
            ["type": "set_volume", "volume": Double.nan],
            ["type": "set_shuffle", "enabled": "true"],
            ["type": "set_repeat", "mode": "track"],
            ["type": "reorder_queue", "from": -1, "to": 0],
            ["type": "reorder_queue", "from": 0.5, "to": 1],
            [
                "type": "reorder_queue",
                "from": 9_223_372_036_854_775_808.0,
                "to": 0,
            ],
        ]
        for command in invalidCommands {
            XCTAssertNil(
                AudioPayloadCodec.decodeRemoteControlCommand(command),
                "Expected invalid command to be rejected: \(command)"
            )
        }
    }

    func testRemoteCommandPayloadValidatesIdsListsAndIndexes() {
        XCTAssertEqual(
            AudioPayloadCodec.decodeRemoteControlCommand([
                "type": "play_album", "album_id": "album-1",
            ]),
            .playAlbum(id: "album-1", index: 0, shuffle: false)
        )
        XCTAssertEqual(
            AudioPayloadCodec.decodeRemoteControlCommand([
                "type": "play_at_index",
                "song_ids": ["a", "b"],
                "index": 1,
            ]),
            .playAtIndex(songIds: ["a", "b"], index: 1)
        )

        let invalidCommands: [[String: Any]] = [
            ["type": "play_song", "song_id": ""],
            ["type": "play_album", "album_id": "album-1", "index": "0"],
            ["type": "play_playlist", "playlist_id": "playlist-1", "shuffle": 1],
            ["type": "add_to_queue_next"],
            ["type": "add_to_queue_last", "song_ids": ["a", 2]],
            ["type": "remove_from_queue", "song_ids": [""]],
            ["type": "play_at_index", "song_ids": ["a"], "index": 1],
            ["type": "play_at_index", "song_ids": [], "index": 0],
        ]
        for command in invalidCommands {
            XCTAssertNil(
                AudioPayloadCodec.decodeRemoteControlCommand(command),
                "Expected invalid command to be rejected: \(command)"
            )
        }
    }

    func testHandoffSnapshotPreservesQueueOrderAndSource() throws {
        let snapshot = try XCTUnwrap(AudioPayloadCodec.decodeHandoffSnapshot([
            "songId": "u1",
            "progressSeconds": 31.25,
            "contextQueue": ["a", "b"],
            "contextIndex": 0,
            "userQueue": ["u1", "u2"],
            "inUserQueue": true,
            "restorePrevious": ["old-u"],
            "shuffle": true,
            "repeat": "all",
            "sourceId": "playlist:mix:2026",
            "sourceName": "Mix",
            "volume": 0.6,
        ]))

        XCTAssertEqual(snapshot.contextQueue, ["a", "b"])
        XCTAssertEqual(snapshot.userQueue, ["u1", "u2"])
        XCTAssertEqual(snapshot.restorePrevious, ["old-u"])
        XCTAssertEqual(snapshot.songId, "u1")
        XCTAssertTrue(snapshot.inUserQueue)
        XCTAssertEqual(snapshot.repeatMode, .all)
        XCTAssertEqual(snapshot.sourceId, AudioQueueSource(type: "playlist", id: "mix:2026"))
        XCTAssertEqual(snapshot.progressSeconds, 31.25, accuracy: 0.001)
    }

    func testHandoffSnapshotSupportsEmptyContextWhileInUserQueue() throws {
        let snapshot = try XCTUnwrap(AudioPayloadCodec.decodeHandoffSnapshot([
            "songId": "u1",
            "contextQueue": [],
            "userQueue": ["u1", "u2"],
            "inUserQueue": true,
        ]))

        XCTAssertTrue(snapshot.contextQueue.isEmpty)
        XCTAssertEqual(snapshot.userQueue, ["u1", "u2"])
        XCTAssertTrue(snapshot.inUserQueue)
    }

    func testHandoffSnapshotSupportsLegacySingleSongPayload() throws {
        let snapshot = try XCTUnwrap(AudioPayloadCodec.decodeHandoffSnapshot([
            "songId": "song-1",
        ]))

        XCTAssertEqual(snapshot.contextQueue, ["song-1"])
        XCTAssertEqual(snapshot.contextIndex, 0)
        XCTAssertFalse(snapshot.inUserQueue)
    }

    func testHandoffSnapshotRejectsMissingCurrentSongId() {
        XCTAssertNil(AudioPayloadCodec.decodeHandoffSnapshot([:]))
        XCTAssertNil(AudioPayloadCodec.decodeHandoffSnapshot(["songId": ""]))
    }
}
