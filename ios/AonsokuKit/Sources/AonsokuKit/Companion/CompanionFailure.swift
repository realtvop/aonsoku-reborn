import AonsokuCoreGenerated
import Foundation

/// A failed Companion call, read from whichever `Companion*Error` the core
/// returned (they all carry the same `CompanionError`), or made up for a
/// failure that never reached the server.
public struct CompanionFailure: Error, Equatable, Sendable, LocalizedError {
    /// The server's code (`NOT_FOUND`, `PLUGIN_BUSY`…) or a client one
    /// (`NETWORK`, `TIMEOUT`, `UNSUPPORTED`, `CLIENT`).
    public let code: String
    /// The server's own message, in English.
    public let message: String
    /// The HTTP status; 0 when no answer arrived.
    public let status: Int
    /// The server's `details`, as JSON.
    public let detailsJson: String?

    public init(code: String, message: String, status: Int = 0, detailsJson: String? = nil) {
        self.code = code
        self.message = message
        self.status = status
        self.detailsJson = detailsJson
    }

    private struct Wire: Decodable {
        let tag: String
        let code: String
        let message: String
        let status: Int
        let detailsJson: String?

        private enum CodingKeys: String, CodingKey {
            case tag = "_tag", code, message, status, detailsJson
        }
    }

    /// The failure an error stands for. Every generated Companion error is
    /// Codable with the same fields, so one decoder reads them all.
    public init(_ error: Error) {
        if let failure = error as? CompanionFailure {
            self = failure
        } else if let encodable = error as? any Encodable,
                  let data = try? JSONEncoder().encode(encodable),
                  let wire = try? JSONDecoder().decode(Wire.self, from: data),
                  wire.tag == "CompanionError" {
            self.init(code: wire.code, message: wire.message, status: wire.status, detailsJson: wire.detailsJson)
        } else if error is CancellationError {
            self.init(code: "CANCELLED", message: "Cancelled")
        } else {
            self.init(code: "CLIENT", message: error.localizedDescription)
        }
    }

    public var errorDescription: String? { message }
    public var isCancellation: Bool { code == "CANCELLED" }

    private var details: [String: Any] {
        guard let detailsJson, let data = detailsJson.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }

    /// The runs a plugin change would stop, from a `PLUGIN_BUSY` answer.
    public var busyRuns: [CompanionPluginBusyRunsItem] {
        guard code == "PLUGIN_BUSY", let runs = details["runs"] as? [[String: Any]] else { return [] }
        return runs.compactMap { run in
            guard let id = run["id"] as? String, let name = run["workflowName"] as? String else { return nil }
            return CompanionPluginBusyRunsItem(id: id, workflowName: name)
        }
    }

    /// The installed plugin an install would replace, from a 409 answer.
    public var conflictingPluginId: String? {
        guard status == 409, code != "PLUGIN_BUSY" else { return nil }
        return details["id"] as? String
    }

    /// How many waiting or running runs a workflow change would affect, from
    /// a `WORKFLOW_BUSY` answer; nil for any other failure.
    public var workflowBusyRuns: Int? {
        guard code == "WORKFLOW_BUSY" else { return nil }
        return (details["runs"] as? [Any])?.count ?? 0
    }

    /// Where the YAML a save sent does not validate, from an
    /// `INVALID_WORKFLOW` answer: its message, line and column.
    public var workflowProblem: CompanionWorkflowProblem? {
        guard code == "INVALID_WORKFLOW" else { return nil }
        return CompanionWorkflowProblem(
            column: (details["column"] as? NSNumber)?.int64Value,
            line: (details["line"] as? NSNumber)?.int64Value,
            message: message
        )
    }

    /// A message a person can act on: translated for the codes they can do
    /// something about, otherwise the server's own.
    @MainActor
    public func message(_ t: Localizer) -> String {
        if status == 401 { return t.t("companion.unauthorized") }
        let keys = [
            "NETWORK": "companion.unreachable",
            "UNAUTHORIZED": "companion.unauthorized",
            "MODULE_DISABLED": "companion.moduleDisabled",
            "TIMEOUT": "companion.error.timeout",
            "INVALID_RESPONSE": "companion.error.invalidResponse",
            "SHUTTING_DOWN": "companion.error.restarting",
            "READ_ONLY": "companion.error.readOnly",
            "LIBRARY_READ_ONLY": "companion.error.readOnly",
            "PAYLOAD_TOO_LARGE": "companion.error.tooLarge",
            "INSTALL_DISABLED": "companion.plugins.installOff",
            "INTEGRITY_MISMATCH": "companion.error.integrity",
            "SHELL_STEPS_DISABLED": "companion.error.shellSteps",
            "TAGS_UNAVAILABLE": "companion.error.tagsUnavailable",
            "WORKFLOW_ID_TAKEN": "companion.error.workflowIdTaken",
            "UNSUPPORTED": "native.companion.unsupported",
        ]
        if let key = keys[code] { return t.t(key) }
        switch code {
        case "RATE_LIMITED":
            if let reset = (details["resetAt"] as? String).flatMap(CompanionDates.parse) {
                let time = reset.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(t.locale))
                return t.t("companion.error.rateLimitedUntil", ["time": time])
            }
            return t.t("companion.error.rateLimited")
        case "PLUGIN_BUSY":
            let count = busyRuns.count
            return count > 0 ? t.t("companion.error.pluginBusyRuns", count: count) : t.t("companion.error.pluginBusy")
        case "INCOMPATIBLE_PLUGIN":
            return t.t("companion.error.incompatible", ["reason": message])
        case "INVALID_WORKFLOW":
            let text = t.t("companion.error.invalidWorkflow", ["message": message])
            return workflowProblem?.position(t).map { "\(text) (\($0))" } ?? text
        case "WORKFLOW_BUSY":
            let count = workflowBusyRuns ?? 0
            return count > 0 ? t.t("companion.workflows.inUse", count: count) : t.t("companion.error.workflowBusy")
        case "CONFLICT" where details["reason"] as? String == "RUNS_ACTIVE":
            let count = (details["activeRuns"] as? NSNumber)?.intValue ?? 1
            return t.t("companion.error.runsActive", count: max(count, 1))
        default:
            return message
        }
    }
}

/// The server's ISO 8601 timestamps.
public enum CompanionDates {
    public static func parse(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}

/// JSON text for the core's `*Json` payload fields, and back.
public enum CompanionJSON {
    /// An object; nil values become `null`.
    public static func object(_ values: [String: Any?]) -> String {
        let object = values.mapValues { $0 ?? NSNull() }
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Any JSON value (`"text"`, `3`, `true`, `null`…).
    public static func value(_ json: String?) -> Any? {
        guard let json, let data = json.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        return value is NSNull ? nil : value
    }

    public static func string(_ json: String?) -> String? {
        switch value(json) {
        case let text as String: text
        case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID(): number.stringValue
        default: nil
        }
    }

    public static func bool(_ json: String?) -> Bool? {
        guard let number = value(json) as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    public static func number(_ json: String?) -> Double? {
        guard let number = value(json) as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }
}

public extension CompanionRunStatus {
    /// Still working: watching it is worthwhile.
    var isActive: Bool {
        switch self {
        case .queued, .waitingService, .running, .importing: true
        case .awaitingReview, .completed, .failed, .cancelled, .expired: false
        }
    }

    var canCancel: Bool { isActive && self != .importing }
    var canRetry: Bool { self == .failed || self == .cancelled }
}

public extension CompanionRun {
    /// Overall progress from 0 to 1, or nil before any step started.
    var progress: Double? {
        if status == .completed || status == .awaitingReview { return 1 }
        let counted = steps.filter { $0.status != .skipped }
        guard !counted.isEmpty, !counted.allSatisfy({ $0.status == .pending }) else { return nil }
        let done = counted.reduce(0.0) { sum, step in
            switch step.status {
            case .succeeded: sum + 1
            case .running: sum + min(max(step.progress ?? 0, 0), 100) / 100
            default: sum
            }
        }
        return done / Double(counted.count)
    }

    /// Staged tracks wait for the user to import them.
    var canCommit: Bool {
        status == .awaitingReview && artifacts.contains { $0.committedPath == nil }
    }

    /// A line to show for the run: its first track, the link it was given,
    /// or the workflow.
    var displayTitle: String {
        if let title = artifacts.first?.metadata.title, !title.isEmpty { return title }
        if let url = inputs.first(where: { $0.key == "url" }).flatMap({ CompanionJSON.string($0.valueJson) }) {
            return url
        }
        return workflowName
    }
}

public extension CompanionWorkflowFile {
    /// Unique in the list: a custom file may share a preset's name.
    var key: String { "\(source.rawValue)/\(file)" }
    var displayName: String { rpcName?.isEmpty == false ? rpcName ?? file : file }
}

public extension CompanionWorkflowProblem {
    /// "Line 4" or "Line 4, column 2"; nil without a line.
    @MainActor
    func position(_ t: Localizer) -> String? {
        guard let line else { return nil }
        guard let column else { return t.t("companion.workflows.line", ["line": String(line)]) }
        return t.t("companion.workflows.lineColumn", ["line": String(line), "column": String(column)])
    }
}

public extension CompanionWorkflowText {
    /// The file as the list shows it, without its text.
    var fileView: CompanionWorkflowFile {
        CompanionWorkflowFile(
            active: active, rpcDescription: rpcDescription, error: error, file: file, id: id, rpcName: rpcName,
            replacesPreset: replacesPreset, source: source, warnings: warnings
        )
    }
}

public extension CompanionPlugin {
    var canUpdate: Bool { update != nil && repository != nil }
    var canPin: Bool { repository != nil }
    var canRollback: Bool { location == .installed && !previousVersions.isEmpty }
    var busyRunCount: Int { busy.runs.count }
}
