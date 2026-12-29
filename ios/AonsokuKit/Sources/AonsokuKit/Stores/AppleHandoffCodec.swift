import Compression
import Foundation

extension AppleHandoffPlayerState {
    private static let legacyEnvelopeMagic: [UInt8] = [0x41, 0x48, 0x01]
    private static let legacyRawMagic: [UInt8] = [0x41, 0x50, 0x01]
    private static let envelopeMagic: [UInt8] = [0x41, 0x48, 0x02]
    private static let rawMagic: [UInt8] = [0x41, 0x50, 0x02]
    private static let payloadVersion: UInt8 = 2

    private static let maxIDCount: UInt64 = 10_000
    private static let maxQueueElements: UInt64 = 10_000
    private static let maxStringLength: UInt64 = 4_096
    private static let maxDecodedBodyBytes = 1_048_576

    private struct Features {
        static let idTable: UInt8 = 1 << 0
        static let userQueue: UInt8 = 1 << 1
        static let restorePrevious: UInt8 = 1 << 2
        static let contextIndicesOmitted: UInt8 = 1 << 3
        static let nonHexStringIDs: UInt8 = 1 << 4
        static let reduced: UInt8 = 1 << 5
        static let hexCaseMasks: UInt8 = 1 << 6
        static let knownMask: UInt8 = idTable | userQueue | restorePrevious |
            contextIndicesOmitted | nonHexStringIDs | reduced | hexCaseMasks
    }

    private enum CompressionAlgorithm: UInt8 {
        case zlib = 0
        case brotli = 1
        // 2 is reserved for an externally tuned Brotli encoder. It is never
        // emitted by this target, but a future target can add it without
        // changing the payload framing.
        case highQualityBrotli = 2
        case lzfse = 3

        var compressionAlgorithm: compression_algorithm? {
            switch self {
            case .zlib: COMPRESSION_ZLIB
            case .brotli: COMPRESSION_BROTLI
            case .highQualityBrotli: nil
            case .lzfse: COMPRESSION_LZFSE
            }
        }
    }

    private struct EncodedRaw {
        let data: Data
        let features: UInt8
    }

    private enum IDKind {
        case number(UInt64)
        case string(Data)
        case hex(Data, uppercaseMask: UInt32)

        var usesStringEncoding: Bool {
            if case .string = self { return true }
            return false
        }
    }

    /// Encodes the player snapshot into the versioned v2 binary payload.
    ///
    /// The ID table is encoded before compression. A 32-character hexadecimal
    /// ID occupies its original 16 bytes, while decimal IDs and other strings
    /// retain their exact representation. Brotli is preferred when available,
    /// followed by zlib and LZFSE for receivers on older Apple systems.
    public func compactData() -> Data {
        let raw = encodeV2Raw()
        let candidates: [(CompressionAlgorithm, Data)] = [
            CompressionAlgorithm.brotli,
            CompressionAlgorithm.zlib,
            CompressionAlgorithm.lzfse,
        ].compactMap { algorithm in
            guard let compressed = Self.compress(raw.data, algorithm: algorithm) else {
                return nil
            }
            return (algorithm, compressed)
        }

        // zlib is available on every supported Apple target. If a platform
        // unexpectedly exposes none of the compressors, return an empty
        // payload so the activity is rejected safely instead of publishing an
        // envelope whose algorithm does not match its body.
        guard let selected = candidates.min(by: { lhs, rhs in lhs.1.count < rhs.1.count }) else {
            return Data()
        }

        var result = Data(Self.envelopeMagic)
        result.append(Self.payloadVersion)
        result.append(selected.0.rawValue)
        result.append(raw.features)
        result.append(selected.1)
        return result
    }

    /// Returns the largest useful context window that fits the activity
    /// budget. The current song and following context songs are retained
    /// first. If room remains, preceding context songs are added while the
    /// original order and current index are preserved. User-queued songs are
    /// retained as far as the budget allows, while restore history is dropped.
    public func activityPayload(
        maxBytes: Int,
        fullData: Data? = nil
    ) -> (state: Self, data: Data)? {
        guard maxBytes > 0 else { return nil }
        let full = fullData ?? compactData()
        if full.count <= maxBytes { return (self, full) }

        let context: [String]
        if contextQueue.isEmpty {
            context = [songId]
        } else if contextQueue.contains(songId) {
            context = contextQueue
        } else {
            context = [songId] + contextQueue
        }
        let current = context.indices.contains(contextIndex) &&
            context[contextIndex] == songId
            ? contextIndex
            : (context.firstIndex(of: songId) ?? 0)

        func candidate(
            contextSongs: ArraySlice<String>,
            contextIndex: Int,
            userSongs: Array<String>
        ) -> Self {
            Self(
                version: version,
                songId: songId,
                progressSeconds: progressSeconds,
                durationSeconds: durationSeconds,
                contextQueue: Array(contextSongs),
                contextIndex: contextIndex,
                userQueue: userSongs,
                inUserQueue: inUserQueue && userSongs.contains(songId),
                restorePrevious: [],
                shuffle: shuffle,
                repeatMode: repeatMode,
                sourceId: sourceId,
                sourceName: sourceName,
                sourceWasPlaying: sourceWasPlaying,
                sampledAt: sampledAt,
                queueWasReduced: true
            )
        }

        let reduced = reducedForActivity()
        let reducedData = reduced.compactData()
        guard reducedData.count <= maxBytes else { return nil }

        var best = reduced
        var bestData = reducedData
        var bestEnd = current + 1
        var retainedUserQueue = [String]()

        // Keep the user's explicit queue before spending the remaining
        // budget on context songs. A prefix preserves its order and keeps the
        // operation bounded even when an imported queue is unusually large.
        if !userQueue.isEmpty {
            var low = 0
            var high = userQueue.count
            while low <= high {
                let middle = low + (high - low) / 2
                let item = candidate(
                    contextSongs: context[current..<current + 1],
                    contextIndex: 0,
                    userSongs: Array(userQueue.prefix(middle))
                )
                let data = item.compactData()
                if data.count <= maxBytes {
                    retainedUserQueue = Array(userQueue.prefix(middle))
                    best = item
                    bestData = data
                    low = middle + 1
                } else {
                    high = middle - 1
                }
            }
        }

        // Find the longest suffix beginning at the current song. Payload size
        // is monotonic for this bounded binary representation, so this avoids
        // recompressing every possible queue length.
        var low = current + 1
        var high = context.count
        while low <= high {
            let middle = low + (high - low) / 2
            let item = candidate(
                contextSongs: context[current..<middle],
                contextIndex: 0,
                userSongs: retainedUserQueue
            )
            let data = item.compactData()
            if data.count <= maxBytes {
                best = item
                bestData = data
                bestEnd = middle
                low = middle + 1
            } else {
                high = middle - 1
            }
        }

        // With the upcoming queue fixed, add as much played context as the
        // budget allows. The earliest fitting start keeps the most songs.
        low = 0
        high = current
        while low <= high {
            let middle = low + (high - low) / 2
            let item = candidate(
                contextSongs: context[middle..<bestEnd],
                contextIndex: current - middle,
                userSongs: retainedUserQueue
            )
            let data = item.compactData()
            if data.count <= maxBytes {
                best = item
                bestData = data
                high = middle - 1
            } else {
                low = middle + 1
            }
        }
        return (best, bestData)
    }

    /// Decodes the v2 payload, the compact v1 payload, or the original JSON
    /// activity format. Unknown versions and compression algorithms fail
    /// closed so a malformed activity cannot alter the local player.
    public init(compactData data: Data) throws {
        if data.count >= Self.envelopeMagic.count,
           Array(data.prefix(Self.envelopeMagic.count)) == Self.envelopeMagic {
            try self.init(v2CompactData: data)
            return
        }
        if data.count >= Self.legacyEnvelopeMagic.count,
           Array(data.prefix(Self.legacyEnvelopeMagic.count)) == Self.legacyEnvelopeMagic {
            try self.init(legacyCompactData: data)
            return
        }
        self = try JSONDecoder().decode(Self.self, from: data)
    }

    private init(v2CompactData data: Data) throws {
        let headerSize = Self.envelopeMagic.count + 3
        guard data.count >= headerSize else { throw CodecError.truncated }
        let bytes = Array(data.prefix(headerSize))
        guard Array(bytes.prefix(Self.envelopeMagic.count)) == Self.envelopeMagic,
              bytes[3] == Self.payloadVersion else {
            throw CodecError.invalidFormat
        }
        guard let algorithm = CompressionAlgorithm(rawValue: bytes[4]),
              algorithm != .highQualityBrotli,
              bytes[5] & ~Features.knownMask == 0 else {
            throw CodecError.invalidFormat
        }
        guard let compression = algorithm.compressionAlgorithm else {
            throw CodecError.invalidFormat
        }
        let body = Data(data.dropFirst(headerSize))
        guard !body.isEmpty else { throw CodecError.truncated }
        let raw = try Self.decompress(
            body,
            algorithm: compression,
            maximumSize: Self.maxDecodedBodyBytes
        )
        try self.init(v2RawData: raw, features: bytes[5])
    }

    private init(legacyCompactData data: Data) throws {
        guard data.count >= Self.legacyEnvelopeMagic.count + 1 else {
            throw CodecError.truncated
        }
        let compressionFlag = data[data.startIndex + Self.legacyEnvelopeMagic.count]
        guard compressionFlag <= 1 else { throw CodecError.invalidFormat }
        let compressed = compressionFlag == 1
        let body = Data(data.dropFirst(Self.legacyEnvelopeMagic.count + 1))
        let raw = compressed
            ? try Self.decompress(
                body,
                algorithm: COMPRESSION_ZLIB,
                maximumSize: Self.maxDecodedBodyBytes
            )
            : body
        try self.init(legacyRawData: raw)
    }

    private init(v2RawData data: Data, features: UInt8) throws {
        var reader = BinaryReader(data: data)
        guard reader.readBytes(count: Self.rawMagic.count) == Self.rawMagic else {
            throw CodecError.invalidFormat
        }
        let flags = try reader.readByte()
        let tableCount = try reader.readCount(limit: Self.maxIDCount)
        guard tableCount > 0 else { throw CodecError.invalidFormat }

        var ids = [String]()
        ids.reserveCapacity(tableCount)
        var decodedNonHexString = false
        var hexTableIndexes = Set<Int>()
        for _ in 0..<tableCount {
            let kind = try reader.readByte()
            switch kind {
            case 0:
                let number = try reader.readVarint()
                ids.append(String(number))
            case 1:
                let length = try reader.readCount(limit: Self.maxStringLength)
                ids.append(try reader.readString(length: length))
                decodedNonHexString = true
            case 2:
                ids.append(try reader.readHexID())
                hexTableIndexes.insert(ids.count - 1)
            default:
                throw CodecError.invalidFormat
            }
        }
        guard decodedNonHexString == (features & Features.nonHexStringIDs != 0),
              features & Features.idTable != 0,
              features & Features.contextIndicesOmitted == 0 ||
                  features & (Features.userQueue | Features.restorePrevious) == 0 else {
            throw CodecError.invalidFormat
        }
        if features & Features.hexCaseMasks != 0 {
            let maskCount = try reader.readCount(limit: Self.maxIDCount)
            var maskedIndexes = Set<Int>()
            for _ in 0..<maskCount {
                let index = try reader.readIndex(limit: ids.count)
                guard hexTableIndexes.contains(index), maskedIndexes.insert(index).inserted else {
                    throw CodecError.invalidFormat
                }
                ids[index] = try reader.uppercasedHexID(ids[index])
            }
        }

        let songIndex = try reader.readIndex(limit: ids.count)
        let progress = Double(try reader.readUInt32()) / 1_000
        let duration = Double(try reader.readUInt32()) / 1_000
        let contextIndex = try reader.readIndex(limit: Int(Self.maxQueueElements))

        let contextQueue: [String]
        if features & Features.contextIndicesOmitted != 0 {
            let contextCount = try reader.readCount(limit: Self.maxQueueElements)
            guard contextCount > 0, contextCount <= ids.count else {
                throw CodecError.invalidFormat
            }
            contextQueue = Array(ids.prefix(contextCount))
        } else {
            contextQueue = try Self.readIDs(&reader, table: ids)
        }

        let userQueue: [String]
        if features & Features.userQueue != 0 {
            userQueue = try Self.readIDs(&reader, table: ids)
        } else {
            userQueue = []
        }

        let restorePrevious: [String]
        if features & Features.restorePrevious != 0 {
            restorePrevious = try Self.readIDs(&reader, table: ids)
        } else {
            restorePrevious = []
        }

        guard reader.isAtEnd,
              contextIndex < contextQueue.count,
              (!userQueue.isEmpty) == (features & Features.userQueue != 0),
              (!restorePrevious.isEmpty) == (features & Features.restorePrevious != 0),
              ids.indices.contains(songIndex) else {
            throw CodecError.invalidFormat
        }
        let repeatBits = (flags >> 1) & 0x03
        guard repeatBits != 0x03 else { throw CodecError.invalidFormat }
        let repeatMode: AudioRepeatMode = switch repeatBits {
        case 1: .all
        case 2: .one
        default: .off
        }
        guard flags & 0xC0 == 0,
              (features & Features.reduced != 0) == (flags & 0x20 != 0) else {
            throw CodecError.invalidFormat
        }
        self.init(
            songId: ids[songIndex],
            progressSeconds: progress,
            durationSeconds: duration,
            contextQueue: contextQueue,
            contextIndex: contextIndex,
            userQueue: userQueue,
            inUserQueue: flags & 0x08 != 0,
            restorePrevious: restorePrevious,
            shuffle: flags & 0x01 != 0,
            repeatMode: repeatMode,
            sourceId: nil,
            sourceName: nil,
            sourceWasPlaying: flags & 0x10 != 0,
            sampledAt: Date().timeIntervalSince1970,
            queueWasReduced: features & Features.reduced != 0
        )
    }

    private init(legacyRawData data: Data) throws {
        var reader = BinaryReader(data: data)
        guard reader.readBytes(count: Self.legacyRawMagic.count) == Self.legacyRawMagic else {
            throw CodecError.invalidFormat
        }
        let flags = try reader.readByte()
        let tableCount = try reader.readCount(limit: Self.maxIDCount)
        var ids = [String]()
        ids.reserveCapacity(tableCount)
        for _ in 0..<tableCount {
            let kind = try reader.readByte()
            if kind == 0 {
                ids.append(String(try reader.readVarint()))
            } else if kind == 1 {
                let length = try reader.readCount(limit: Self.maxStringLength)
                ids.append(try reader.readString(length: length))
            } else {
                throw CodecError.invalidFormat
            }
        }
        let songIndex = try reader.readIndex(limit: ids.count)
        let progress = Double(try reader.readUInt32()) / 1_000
        let duration = Double(try reader.readUInt32()) / 1_000
        let contextIndex = try reader.readIndex(limit: Int(Self.maxQueueElements))
        let contextQueue = try Self.readIDs(&reader, table: ids)
        let userQueue = try Self.readIDs(&reader, table: ids)
        let restorePrevious = try Self.readIDs(&reader, table: ids)
        guard reader.isAtEnd,
              contextIndex < contextQueue.count,
              ids.indices.contains(songIndex) else {
            throw CodecError.invalidFormat
        }
        let repeatMode: AudioRepeatMode = switch (flags >> 1) & 0x03 {
        case 1: .all
        case 2: .one
        default: .off
        }
        self.init(
            songId: ids[songIndex],
            progressSeconds: progress,
            durationSeconds: duration,
            contextQueue: contextQueue,
            contextIndex: contextIndex,
            userQueue: userQueue,
            inUserQueue: flags & 0x08 != 0,
            restorePrevious: restorePrevious,
            shuffle: flags & 0x01 != 0,
            repeatMode: repeatMode,
            sourceId: nil,
            sourceName: nil,
            sourceWasPlaying: flags & 0x10 != 0,
            sampledAt: Date().timeIntervalSince1970,
            queueWasReduced: flags & 0x20 != 0
        )
    }

    private func encodeV2Raw() -> EncodedRaw {
        let contextSongs = contextQueue.isEmpty ? [songId] : contextQueue
        let contextPosition = contextQueue.isEmpty
            ? 0
            : min(max(0, contextIndex), contextSongs.count - 1)
        let isReduced = queueWasReduced || contextQueue.isEmpty
        var ids = [String]()
        var indices = [String: Int]()
        func add(_ id: String) {
            guard indices[id] == nil else { return }
            indices[id] = ids.count
            ids.append(id)
        }

        // Context order comes first so a normal context-only queue can omit
        // its index array entirely. The other queues retain their order after
        // the context table, and the current song is added if it is separate.
        contextSongs.forEach(add)
        userQueue.forEach(add)
        restorePrevious.forEach(add)
        add(songId)

        let uniqueContext = Set(contextSongs).count == contextSongs.count
        let contextIndicesOmitted = userQueue.isEmpty &&
            restorePrevious.isEmpty &&
            !contextSongs.isEmpty &&
            uniqueContext &&
            ids.prefix(contextSongs.count).elementsEqual(contextSongs)

        var features = Features.idTable
        if !userQueue.isEmpty { features |= Features.userQueue }
        if !restorePrevious.isEmpty { features |= Features.restorePrevious }
        if contextIndicesOmitted { features |= Features.contextIndicesOmitted }
        if ids.contains(where: { Self.classifyID($0).usesStringEncoding }) {
            features |= Features.nonHexStringIDs
        }
        let uppercaseHexMasks = ids.enumerated().compactMap { index, id -> (Int, UInt32)? in
            guard case let .hex(_, uppercaseMask) = Self.classifyID(id), uppercaseMask != 0 else {
                return nil
            }
            return (index, uppercaseMask)
        }
        if !uppercaseHexMasks.isEmpty { features |= Features.hexCaseMasks }
        if isReduced { features |= Features.reduced }

        var writer = BinaryWriter()
        writer.append(Self.rawMagic)
        var flags: UInt8 = 0
        if shuffle { flags |= 0x01 }
        if repeatMode == .all { flags |= 0x02 }
        if repeatMode == .one { flags |= 0x04 }
        if inUserQueue { flags |= 0x08 }
        if sourceWasPlaying { flags |= 0x10 }
        if isReduced { flags |= 0x20 }
        writer.append(flags)
        writer.appendVarint(UInt64(ids.count))
        for id in ids {
            switch Self.classifyID(id) {
            case let .number(number):
                writer.append(0)
                writer.appendVarint(number)
            case let .string(value):
                writer.append(1)
                writer.appendVarint(UInt64(value.count))
                writer.append(value)
            case let .hex(value, _):
                writer.append(2)
                writer.append(value)
            }
        }
        if !uppercaseHexMasks.isEmpty {
            writer.appendVarint(UInt64(uppercaseHexMasks.count))
            for (index, mask) in uppercaseHexMasks {
                writer.appendVarint(UInt64(index))
                writer.appendUInt32(mask)
            }
        }
        writer.appendVarint(UInt64(indices[songId] ?? 0))
        writer.appendUInt32(Self.milliseconds(progressSeconds))
        writer.appendUInt32(Self.milliseconds(durationSeconds))
        writer.appendVarint(UInt64(contextPosition))
        if contextIndicesOmitted {
            writer.appendVarint(UInt64(contextSongs.count))
        } else {
            writer.appendIDs(contextSongs, indices: indices)
        }
        if !userQueue.isEmpty {
            writer.appendIDs(userQueue, indices: indices)
        }
        if !restorePrevious.isEmpty {
            writer.appendIDs(restorePrevious, indices: indices)
        }
        return EncodedRaw(data: writer.data, features: features)
    }

    private static func classifyID(_ id: String) -> IDKind {
        if let number = UInt64(id), String(number) == id {
            return .number(number)
        }
        if let hex = hexData(id) {
            return .hex(hex.data, uppercaseMask: hex.uppercaseMask)
        }
        return .string(Data(id.utf8))
    }

    private static func hexData(_ value: String) -> (data: Data, uppercaseMask: UInt32)? {
        let bytes = Array(value.utf8)
        guard bytes.count == 32 else { return nil }
        var result = [UInt8]()
        result.reserveCapacity(16)
        var uppercaseMask: UInt32 = 0
        for index in stride(from: 0, to: bytes.count, by: 2) {
            guard let high = hexNibble(bytes[index]),
                  let low = hexNibble(bytes[index + 1]) else {
                return nil
            }
            if bytes[index] >= 65, bytes[index] <= 70 {
                uppercaseMask |= UInt32(1) << UInt32(index)
            }
            if bytes[index + 1] >= 65, bytes[index + 1] <= 70 {
                uppercaseMask |= UInt32(1) << UInt32(index + 1)
            }
            result.append((high << 4) | low)
        }
        return (Data(result), uppercaseMask)
    }

    private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: byte - 48
        case 65...70: byte - 55
        case 97...102: byte - 87
        default: nil
        }
    }

    private static func milliseconds(_ value: Double) -> UInt32 {
        guard value.isFinite else { return 0 }
        let maximum = Double(UInt32.max) / 1_000
        let clamped = min(max(0, value), maximum)
        return UInt32((clamped * 1_000).rounded(.towardZero))
    }

    private static func readIDs(_ reader: inout BinaryReader, table: [String]) throws -> [String] {
        let count = try reader.readCount(limit: Self.maxQueueElements)
        return try (0..<count).map { _ in
            let index = try reader.readIndex(limit: table.count)
            return table[index]
        }
    }

    private static func compress(
        _ data: Data,
        algorithm: CompressionAlgorithm
    ) -> Data? {
        guard let algorithm = algorithm.compressionAlgorithm, !data.isEmpty else {
            return nil
        }
        var capacity = max(data.count + 64, data.count * 2)
        let scratchSize = compression_encode_scratch_buffer_size(algorithm)
        var scratch = Data(count: scratchSize)
        for _ in 0..<4 {
            var output = Data(count: capacity)
            let size = data.withUnsafeBytes { source in
                output.withUnsafeMutableBytes { destination in
                    scratch.withUnsafeMutableBytes { scratchBytes in
                        compression_encode_buffer(
                            destination.bindMemory(to: UInt8.self).baseAddress!,
                            capacity,
                            source.bindMemory(to: UInt8.self).baseAddress!,
                            data.count,
                            scratchBytes.baseAddress,
                            algorithm
                        )
                    }
                }
            }
            if size > 0 {
                output.count = size
                return output
            }
            capacity *= 2
        }
        return nil
    }

    private static func decompress(
        _ data: Data,
        algorithm: compression_algorithm,
        maximumSize: Int
    ) throws -> Data {
        guard !data.isEmpty else { throw CodecError.truncated }
        var capacity = min(max(1_024, data.count * 4), maximumSize)
        let scratchSize = compression_decode_scratch_buffer_size(algorithm)
        var scratch = Data(count: scratchSize)
        while true {
            var output = Data(count: capacity)
            let size = data.withUnsafeBytes { source in
                output.withUnsafeMutableBytes { destination in
                    scratch.withUnsafeMutableBytes { scratchBytes in
                        compression_decode_buffer(
                            destination.bindMemory(to: UInt8.self).baseAddress!,
                            capacity,
                            source.bindMemory(to: UInt8.self).baseAddress!,
                            data.count,
                            scratchBytes.baseAddress,
                            algorithm
                        )
                    }
                }
            }
            if size > 0 {
                output.count = size
                return output
            }
            guard capacity < maximumSize else { throw CodecError.invalidFormat }
            capacity = min(capacity * 2, maximumSize)
        }
    }

    private enum CodecError: Error {
        case invalidFormat
        case truncated
    }

    private struct BinaryWriter {
        var data = Data()

        mutating func append(_ value: UInt8) { data.append(value) }
        mutating func append(_ bytes: [UInt8]) { data.append(contentsOf: bytes) }
        mutating func append(_ value: Data) { data.append(value) }

        mutating func appendVarint(_ value: UInt64) {
            var value = value
            while value >= 0x80 {
                append(UInt8(truncatingIfNeeded: value) | 0x80)
                value >>= 7
            }
            append(UInt8(truncatingIfNeeded: value))
        }

        mutating func appendUInt32(_ value: UInt32) {
            append(contentsOf: withUnsafeBytes(of: value.littleEndian, Array.init))
        }

        mutating func append(contentsOf bytes: [UInt8]) {
            data.append(contentsOf: bytes)
        }

        mutating func appendIDs(_ values: [String], indices: [String: Int]) {
            appendVarint(UInt64(values.count))
            for value in values {
                appendVarint(UInt64(indices[value] ?? 0))
            }
        }
    }

    private struct BinaryReader {
        let data: Data
        var index = 0

        var isAtEnd: Bool { index == data.count }

        mutating func readByte() throws -> UInt8 {
            guard index < data.count else { throw CodecError.truncated }
            defer { index += 1 }
            return data[index]
        }

        mutating func readBytes(count: Int) -> [UInt8] {
            guard count >= 0, index + count <= data.count else { return [] }
            defer { index += count }
            return Array(data[index..<index + count])
        }

        mutating func readData(count: Int) throws -> Data {
            guard count >= 0, index + count <= data.count else {
                throw CodecError.truncated
            }
            defer { index += count }
            return Data(data[index..<index + count])
        }

        mutating func readVarint() throws -> UInt64 {
            var result: UInt64 = 0
            for byteIndex in 0..<10 {
                let byte = try readByte()
                if byteIndex == 9, byte > 1 { throw CodecError.invalidFormat }
                result |= UInt64(byte & 0x7f) << UInt64(byteIndex * 7)
                if byte & 0x80 == 0 { return result }
            }
            throw CodecError.invalidFormat
        }

        mutating func readCount(limit: UInt64) throws -> Int {
            let value = try readVarint()
            guard value <= limit, value <= UInt64(Int.max) else {
                throw CodecError.invalidFormat
            }
            return Int(value)
        }

        mutating func readIndex(limit: Int) throws -> Int {
            let value = try readVarint()
            guard value < UInt64(limit), value <= UInt64(Int.max) else {
                throw CodecError.invalidFormat
            }
            return Int(value)
        }

        mutating func readUInt32() throws -> UInt32 {
            let bytes = try (0..<4).map { _ in try readByte() }
            return bytes.enumerated().reduce(UInt32(0)) {
                $0 | UInt32($1.element) << UInt32($1.offset * 8)
            }
        }

        mutating func readString(length: Int) throws -> String {
            let bytes = try readData(count: length)
            guard let value = String(data: bytes, encoding: .utf8) else {
                throw CodecError.invalidFormat
            }
            return value
        }

        mutating func readHexID() throws -> String {
            let bytes = try readData(count: 16)
            let alphabet = Array("0123456789abcdef".utf8)
            var output = [UInt8]()
            output.reserveCapacity(32)
            for byte in bytes {
                output.append(alphabet[Int(byte >> 4)])
                output.append(alphabet[Int(byte & 0x0f)])
            }
            return String(decoding: output, as: UTF8.self)
        }

        mutating func uppercasedHexID(_ value: String) throws -> String {
            let mask = try readUInt32()
            var bytes = Array(value.utf8)
            guard bytes.count == 32 else { throw CodecError.invalidFormat }
            for index in 0..<bytes.count where mask & (UInt32(1) << UInt32(index)) != 0 {
                guard bytes[index] >= 97, bytes[index] <= 102 else {
                    throw CodecError.invalidFormat
                }
                bytes[index] -= 32
            }
            return String(decoding: bytes, as: UTF8.self)
        }
    }
}
