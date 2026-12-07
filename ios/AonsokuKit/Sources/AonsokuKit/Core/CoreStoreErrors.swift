import AonsokuCoreGenerated
import Foundation

/// Generated RPC errors share a tagged wire shape across methods.
private struct CoreStoreFailure: Decodable {
    let kind: String
    let code: Int?
    let tag: String

    private enum CodingKeys: String, CodingKey {
        case kind, code
        case tag = "_tag"
    }

    var nativeError: any Error {
        switch (tag, kind) {
        case ("SessionError", "decisionPending"): AccountSwitchError.decisionPending
        case ("SessionError", "libraryBelongsToAnotherAccount"): AccountSwitchError.libraryBelongsToAnotherAccount
        case ("SessionError", "invalidAccount"): SubsonicAPIError.invalidResponse("Invalid username")
        case ("SessionError", "invalidServerUrl"): SubsonicAPIError.invalidResponse("Invalid server URL")
        case ("SessionError", "accountDataEraseFailed"): SubsonicAPIError.invalidResponse("Unable to erase account data")
        case (_, "notSignedIn"): SubsonicAPIError.notSignedIn
        case (_, "readOnlyPlaylist"): SubsonicAPIError.unsupported
        case (_, "storage"): SubsonicAPIError.invalidResponse("Unable to access library or account storage")
        case (_, "authentication"): SubsonicAPIError.authenticationFailed(message: "Authentication failed")
        case (_, "timeout"): SubsonicAPIError.timedOut
        case (_, "network"), (_, "connection"), (_, "transport"): SubsonicAPIError.offline
        case (_, "http"): SubsonicAPIError.http(status: code ?? 0)
        case (_, "loginRequired"): SubsonicAPIError.invalidResponse("Tailscale login required")
        case (_, "approvalRequired"): SubsonicAPIError.invalidResponse("Tailscale device approval required")
        case (_, "server"):
            switch code {
            case 40, 41: SubsonicAPIError.authenticationFailed(message: "Authentication failed")
            case 50: SubsonicAPIError.notAuthorized(message: "Not authorized")
            case 70: SubsonicAPIError.notFound(message: "Media not found")
            default: SubsonicAPIError.server(code: code ?? 0, message: "Subsonic request failed")
            }
        default: SubsonicAPIError.invalidResponse("Invalid Subsonic request or response")
        }
    }
}

func coreStoreError(_ error: any Error) -> any Error {
    if Task.isCancelled { return CancellationError() }
    guard let value = error as? any Encodable,
          let data = try? JSONEncoder().encode(value),
          let failure = try? JSONDecoder().decode(CoreStoreFailure.self, from: data),
          ["SessionError", "SubsonicError", "LibraryError"].contains(failure.tag) else { return error }
    return failure.nativeError
}

func coreRequest<Value>(_ action: () async throws -> Value) async throws -> Value {
    do { return try await action() }
    catch { throw coreStoreError(error) }
}
