import Foundation

/// An unexpected RPC failure, including JavaScript defects, schema mismatches and transport faults.
public struct RpcDefectError: Error, LocalizedError, Sendable {
    public let code: String
    public let message: String
    public let jsStack: String?

    public init(code: String, message: String, jsStack: String? = nil) {
        self.code = code
        self.message = message
        self.jsStack = jsStack
    }

    public var errorDescription: String? { message }

    static func protocolViolation(_ message: String) -> Self {
        Self(code: "protocolError", message: message)
    }

    init(remote defect: RpcJSON, code: String = "remoteDefect") {
        let message = defect["message"]?.string ?? defect.string
            ?? defect.text ?? "Remote RPC defect"
        self.init(code: defect["code"]?.string ?? code, message: message, jsStack: defect["stack"]?.string)
    }

    var encodedDefect: RpcJSON {
        var fields: [String: RpcJSON] = ["code": .string(code), "message": .string(message)]
        if let jsStack { fields["stack"] = .string(jsStack) }
        return .object(fields)
    }
}

extension RpcExit {
    func value(decodeFailure: (RpcJSON) throws -> any Error) throws -> RpcJSON {
        switch self {
        case .success(let value):
            return value
        case .failure(let causes):
            var firstFailure: RpcJSON?
            for cause in causes {
                switch cause {
                case .die(let defect): throw RpcDefectError(remote: defect)
                case .fail(let error): if firstFailure == nil { firstFailure = error }
                case .interrupt: break
                }
            }
            if let firstFailure { throw try decodeFailure(firstFailure) }
            if !causes.isEmpty { throw CancellationError() }
            throw RpcDefectError.protocolViolation("RPC failure has no cause")
        }
    }
}
