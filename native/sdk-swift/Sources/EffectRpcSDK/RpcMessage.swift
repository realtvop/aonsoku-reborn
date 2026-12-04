import Foundation

/// The JSON encoding of Effect's Schema.Void.
public struct RpcVoid: Codable, Sendable, Equatable {
    public init() {}

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        guard value.decodeNil() else {
            throw DecodingError.typeMismatch(Self.self, .init(codingPath: decoder.codingPath, debugDescription: "Expected null"))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encodeNil()
    }
}

enum RpcJSON: Codable, Sendable {
    case null
    case bool(Bool)
    case integer(Int64)
    case unsigned(UInt64)
    case number(Double)
    case string(String)
    case array([Self])
    case object([String: Self])

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let bool = try? value.decode(Bool.self) { self = .bool(bool) }
        else if let integer = try? value.decode(Int64.self) { self = .integer(integer) }
        else if let unsigned = try? value.decode(UInt64.self) { self = .unsigned(unsigned) }
        else if let number = try? value.decode(Double.self) { self = .number(number) }
        else if let string = try? value.decode(String.self) { self = .string(string) }
        else if let array = try? value.decode([Self].self) { self = .array(array) }
        else { self = .object(try value.decode([String: Self].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case .bool(let bool): try value.encode(bool)
        case .integer(let integer): try value.encode(integer)
        case .unsigned(let unsigned): try value.encode(unsigned)
        case .number(let number): try value.encode(number)
        case .string(let string): try value.encode(string)
        case .array(let array): try value.encode(array)
        case .object(let object): try value.encode(object)
        }
    }

    init(encoding value: some Encodable) throws {
        self = try JSONDecoder().decode(Self.self, from: JSONEncoder().encode(value))
    }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(self))
    }

    var text: String? {
        (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) }
    }

    var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    subscript(key: String) -> Self? {
        if case .object(let object) = self { return object[key] }
        return nil
    }
}

enum RpcRequestID: Codable, Hashable, Sendable {
    case string(String)
    case number(Double)

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let string = try? value.decode(String.self) {
            self = .string(string)
        } else {
            self = .number(try value.decode(Double.self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .string(let string): try value.encode(string)
        case .number(let number): try value.encode(number)
        }
    }
}

struct RpcRequest: Codable, Sendable {
    let id: RpcRequestID
    let tag: String
    let payload: RpcJSON
    var headers: [[String]] = []
    var isNotification: RpcTrue?
    var discard: RpcTrue?
    var traceId: String?
    var spanId: String?
    var sampled: Bool?
}

/// Effect uses presence of the literal true to opt in to these request flags.
struct RpcTrue: Codable, Sendable {
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        guard try value.decode(Bool.self) else {
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "Expected true")
        }
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(true)
    }
}

enum RpcCause: Codable, Sendable {
    case fail(RpcJSON)
    case die(RpcJSON)
    case interrupt(Double?)

    private enum Field: String, CodingKey { case kind = "_tag", error, defect, fiberId }
    private enum Tag: String, Codable { case fail = "Fail", die = "Die", interrupt = "Interrupt" }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Field.self)
        switch try fields.decode(Tag.self, forKey: .kind) {
        case .fail: self = .fail(try fields.decode(RpcJSON.self, forKey: .error))
        case .die: self = .die(try fields.decode(RpcJSON.self, forKey: .defect))
        case .interrupt: self = .interrupt(try fields.decodeIfPresent(Double.self, forKey: .fiberId))
        }
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Field.self)
        switch self {
        case .fail(let error):
            try fields.encode(Tag.fail, forKey: .kind)
            try fields.encode(error, forKey: .error)
        case .die(let defect):
            try fields.encode(Tag.die, forKey: .kind)
            try fields.encode(defect, forKey: .defect)
        case .interrupt(let fiberId):
            try fields.encode(Tag.interrupt, forKey: .kind)
            try fields.encode(fiberId, forKey: .fiberId)
        }
    }
}

enum RpcExit: Codable, Sendable {
    case success(RpcJSON)
    case failure([RpcCause])

    private enum Field: String, CodingKey { case kind = "_tag", value, cause }
    private enum Tag: String, Codable { case success = "Success", failure = "Failure" }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Field.self)
        switch try fields.decode(Tag.self, forKey: .kind) {
        case .success: self = .success(try fields.decode(RpcJSON.self, forKey: .value))
        case .failure: self = .failure(try fields.decode([RpcCause].self, forKey: .cause))
        }
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Field.self)
        switch self {
        case .success(let value):
            try fields.encode(Tag.success, forKey: .kind)
            try fields.encode(value, forKey: .value)
        case .failure(let cause):
            try fields.encode(Tag.failure, forKey: .kind)
            try fields.encode(cause, forKey: .cause)
        }
    }
}

/// The reason is a tagged schema owned by Effect's HTTP, socket, worker or RPC module.
struct RpcClientError: Codable, Sendable {
    private enum Tag: String, Codable { case clientError = "RpcClientError" }
    private let _tag: Tag
    let reason: RpcJSON
}

enum RpcMessage: Codable, Sendable {
    case request(RpcRequest)
    case interrupt(RpcRequestID)
    case ack(RpcRequestID)
    case eof
    case ping
    case pong
    case chunk(RpcRequestID, [RpcJSON])
    case exit(RpcRequestID, RpcExit)
    case defect(RpcJSON)
    case clientProtocolError(RpcClientError, [RpcRequestID]?)

    private enum Field: String, CodingKey { case kind = "_tag", requestId, values, exit, defect, error, requestIds }
    private enum Tag: String, Codable {
        case request = "Request", interrupt = "Interrupt", ack = "Ack", eof = "Eof"
        case ping = "Ping", pong = "Pong", chunk = "Chunk", exit = "Exit"
        case defect = "Defect", clientProtocolError = "ClientProtocolError"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Field.self)
        switch try fields.decode(Tag.self, forKey: .kind) {
        case .request:
            let request = try RpcRequest(from: decoder)
            guard request.headers.allSatisfy({ $0.count == 2 }) else {
                throw RpcDefectError.protocolViolation("Expected header name/value pairs")
            }
            self = .request(request)
        case .interrupt: self = .interrupt(try fields.decode(RpcRequestID.self, forKey: .requestId))
        case .ack: self = .ack(try fields.decode(RpcRequestID.self, forKey: .requestId))
        case .eof: self = .eof
        case .ping: self = .ping
        case .pong: self = .pong
        case .chunk:
            let values = try fields.decode([RpcJSON].self, forKey: .values)
            guard !values.isEmpty else { throw RpcDefectError.protocolViolation("Empty RPC chunk") }
            self = .chunk(try fields.decode(RpcRequestID.self, forKey: .requestId), values)
        case .exit:
            self = .exit(
                try fields.decode(RpcRequestID.self, forKey: .requestId),
                try fields.decode(RpcExit.self, forKey: .exit)
            )
        case .defect: self = .defect(try fields.decode(RpcJSON.self, forKey: .defect))
        case .clientProtocolError:
            self = .clientProtocolError(
                try fields.decode(RpcClientError.self, forKey: .error),
                try fields.decodeIfPresent([RpcRequestID].self, forKey: .requestIds)
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Field.self)
        let tag: Tag
        switch self {
        case .request(let request):
            tag = .request
            try request.encode(to: encoder)
        case .interrupt(let id):
            tag = .interrupt
            try fields.encode(id, forKey: .requestId)
        case .ack(let id):
            tag = .ack
            try fields.encode(id, forKey: .requestId)
        case .eof: tag = .eof
        case .ping: tag = .ping
        case .pong: tag = .pong
        case .chunk(let id, let values):
            tag = .chunk
            try fields.encode(id, forKey: .requestId)
            try fields.encode(values, forKey: .values)
        case .exit(let id, let exit):
            tag = .exit
            try fields.encode(id, forKey: .requestId)
            try fields.encode(exit, forKey: .exit)
        case .defect(let defect):
            tag = .defect
            try fields.encode(defect, forKey: .defect)
        case .clientProtocolError(let error, let ids):
            tag = .clientProtocolError
            try fields.encode(error, forKey: .error)
            try fields.encodeIfPresent(ids, forKey: .requestIds)
        }
        try fields.encode(tag, forKey: .kind)
    }
}

enum RpcChannel: Int, Codable, Sendable { case core = 0, host = 1 }

struct RpcFrame: Encodable, Sendable {
    let c: RpcChannel
    let m: RpcMessage

    func encode() throws -> String {
        String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
    }

    static func decode(_ frame: String, on channel: RpcChannel) throws -> RpcMessage? {
        let decoder = JSONDecoder()
        decoder.userInfo[Incoming.channelKey] = channel
        return try decoder.decode(Incoming.self, from: Data(frame.utf8)).message
    }

    private struct Incoming: Decodable {
        static let channelKey = CodingUserInfoKey(rawValue: "AonsokuRpcChannel")!
        private enum Field: String, CodingKey { case c, m }

        let message: RpcMessage?

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Field.self)
            let channel = try fields.decode(RpcChannel.self, forKey: .c)
            message = channel == decoder.userInfo[Self.channelKey] as? RpcChannel
                ? try fields.decode(RpcMessage.self, forKey: .m)
                : nil
        }
    }
}
