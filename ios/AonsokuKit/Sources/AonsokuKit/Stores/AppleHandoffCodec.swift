import Compression
import Foundation

extension AppleHandoffPlayerState {
    private static let envelopeMagic: [UInt8] = [0x41, 0x48, 0x01]
    private static let rawMagic: [UInt8] = [0x41, 0x50, 0x01]

    /// Encodes the player snapshot into a compact, optionally zlib-compressed
    /// binary payload suitable for NSUserActivity.userInfo.
    public func compactData() -> Data {
        let raw = encodeRaw()
        let compressed = Self.compress(raw)
        let useCompressed = compressed.count + 1 < raw.count
        var result = Data(Self.envelopeMagic)
        result.append(useCompressed ? 1 : 0)
        result.append(useCompressed ? compressed : raw)
        return result
    }

    /// Decodes the compact format and accepts the original JSON format for
    /// activities already published by an older build.
    public init(compactData data: Data) throws {
        if data.count >= 4,
           Array(data.prefix(3)) == Self.envelopeMagic {
            let compressed = data[data.startIndex + 3] == 1
            let body = Data(data.dropFirst(4))
            let raw = compressed ? try Self.decompress(body) : body
            try self.init(rawData: raw)
            return
        }
        self = try JSONDecoder().decode(Self.self, from: data)
    }

    private init(rawData data: Data) throws {
        var reader = BinaryReader(data: data)
        guard reader.readBytes(count: 3) == Self.rawMagic else {
            throw CodecError.invalidFormat
        }
        let flags = try reader.readByte()
        let tableCount = try reader.readVarint()
        guard tableCount <= 10_000 else { throw CodecError.invalidFormat }
        var ids = [String]()
        ids.reserveCapacity(Int(tableCount))
        for _ in 0..<tableCount {
            let kind = try reader.readByte()
            if kind == 0 {
                ids.append(String(try reader.readVarint()))
            } else if kind == 1 {
                let length = try reader.readVarint()
                guard length <= 4096 else { throw CodecError.invalidFormat }
                ids.append(try reader.readString(length: Int(length)))
            } else {
                throw CodecError.invalidFormat
            }
        }
        let songIndex = Int(try reader.readVarint())
        let progress = Double(try reader.readUInt32()) / 1000
        let duration = Double(try reader.readUInt32()) / 1000
        let contextIndex = Int(try reader.readVarint())
        let contextQueue = try Self.readIDs(&reader, table: ids)
        let userQueue = try Self.readIDs(&reader, table: ids)
        let restorePrevious = try Self.readIDs(&reader, table: ids)
        guard ids.indices.contains(songIndex), contextIndex >= 0 else {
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

    private func encodeRaw() -> Data {
        var ids = [String]()
        var indices = [String: Int]()
        func add(_ id: String) -> Int {
            if let index = indices[id] { return index }
            let index = ids.count
            ids.append(id)
            indices[id] = index
            return index
        }
        let songIndex = add(songId)
        contextQueue.forEach { _ = add($0) }
        userQueue.forEach { _ = add($0) }
        restorePrevious.forEach { _ = add($0) }

        var writer = BinaryWriter()
        writer.append(Self.rawMagic)
        var flags: UInt8 = 0
        if shuffle { flags |= 0x01 }
        if repeatMode == .all { flags |= 0x02 }
        if repeatMode == .one { flags |= 0x04 }
        if inUserQueue { flags |= 0x08 }
        if sourceWasPlaying { flags |= 0x10 }
        if queueWasReduced { flags |= 0x20 }
        writer.append(flags)
        writer.appendVarint(UInt64(ids.count))
        for id in ids {
            if let number = UInt64(id) {
                writer.append(0)
                writer.appendVarint(number)
            } else {
                writer.append(1)
                let data = Data(id.utf8)
                writer.appendVarint(UInt64(data.count))
                writer.append(data)
            }
        }
        writer.appendVarint(UInt64(songIndex))
        writer.appendUInt32(UInt32(max(0, min(progressSeconds, 4_294_967.295)) * 1000))
        writer.appendUInt32(UInt32(max(0, min(durationSeconds, 4_294_967.295)) * 1000))
        writer.appendVarint(UInt64(contextIndex))
        writer.appendIDs(contextQueue, indices: indices)
        writer.appendIDs(userQueue, indices: indices)
        writer.appendIDs(restorePrevious, indices: indices)
        return writer.data
    }

    private static func readIDs(_ reader: inout BinaryReader, table: [String]) throws -> [String] {
        let count = try reader.readVarint()
        guard count <= 10_000 else { throw CodecError.invalidFormat }
        return try (0..<count).map { _ in
            let index = Int(try reader.readVarint())
            guard table.indices.contains(index) else { throw CodecError.invalidFormat }
            return table[index]
        }
    }

    private static func compress(_ data: Data) -> Data {
        guard !data.isEmpty else { return data }
        let capacity = max(data.count + 64, data.count * 2)
        var output = Data(count: capacity)
        let size = data.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination in
                compression_encode_buffer(
                    destination.bindMemory(to: UInt8.self).baseAddress!, capacity,
                    source.bindMemory(to: UInt8.self).baseAddress!, data.count,
                    nil, COMPRESSION_ZLIB
                )
            }
        }
        guard size > 0 else { return data }
        output.count = size
        return output
    }

    private static func decompress(_ data: Data) throws -> Data {
        var capacity = max(1024, data.count * 4)
        for _ in 0..<8 {
            var output = Data(count: capacity)
            let size = data.withUnsafeBytes { source in
                output.withUnsafeMutableBytes { destination in
                    compression_decode_buffer(
                        destination.bindMemory(to: UInt8.self).baseAddress!, capacity,
                        source.bindMemory(to: UInt8.self).baseAddress!, data.count,
                        nil, 0, COMPRESSION_ZLIB
                    )
                }
            }
            if size > 0 {
                output.count = size
                return output
            }
            capacity *= 2
        }
        throw CodecError.invalidFormat
    }

    private enum CodecError: Error { case invalidFormat, truncated }

    private struct BinaryWriter {
        var data = Data()
        mutating func append(_ value: UInt8) { data.append(value) }
        mutating func append(_ bytes: [UInt8]) { data.append(contentsOf: bytes) }
        mutating func append(_ value: Data) { data.append(value) }
        mutating func appendVarint(_ value: UInt64) {
            var value = value
            while value >= 0x80 {
                append(UInt8(value) | 0x80)
                value >>= 7
            }
            append(UInt8(value))
        }
        mutating func appendUInt32(_ value: UInt32) {
            append(contentsOf: withUnsafeBytes(of: value.littleEndian, Array.init))
        }
        mutating func append(contentsOf bytes: [UInt8]) { data.append(contentsOf: bytes) }
        mutating func appendIDs(_ values: [String], indices: [String: Int]) {
            appendVarint(UInt64(values.count))
            for value in values { appendVarint(UInt64(indices[value] ?? 0)) }
        }
    }

    private struct BinaryReader {
        let data: Data
        var index = 0
        mutating func readByte() throws -> UInt8 {
            guard index < data.count else { throw CodecError.truncated }
            defer { index += 1 }
            return data[index]
        }
        mutating func readBytes(count: Int) -> [UInt8] {
            guard index + count <= data.count else { return [] }
            defer { index += count }
            return Array(data[index..<index + count])
        }
        mutating func readVarint() throws -> UInt64 {
            var result: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                let byte = try readByte()
                result |= UInt64(byte & 0x7f) << UInt64(shift)
                if byte & 0x80 == 0 { return result }
            }
            throw CodecError.invalidFormat
        }
        mutating func readUInt32() throws -> UInt32 {
            let bytes = try (0..<4).map { _ in try readByte() }
            return bytes.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << UInt32($1.offset * 8) }
        }
        mutating func readString(length: Int) throws -> String {
            let bytes = readBytes(count: length)
            guard bytes.count == length, let value = String(bytes: bytes, encoding: .utf8) else {
                throw CodecError.invalidFormat
            }
            return value
        }
    }
}
