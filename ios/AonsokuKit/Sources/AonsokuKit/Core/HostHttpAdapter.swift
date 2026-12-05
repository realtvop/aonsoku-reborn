import AonsokuCoreGenerated
import Foundation

struct CoreHostFailure: Error {
    let kind: HostErrorKind

    init(_ kind: HostErrorKind) { self.kind = kind }

    static func kind(for error: Error) -> HostErrorKind {
        if let failure = error as? Self { return failure.kind }
        if error is CancellationError { return .cancelled }
        guard let error = error as? URLError else { return .other }
        switch error.code {
        case .cancelled: return .cancelled
        case .timedOut: return .timeout
        case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost: return .connection
        case .badURL, .unsupportedURL: return .other
        default: return .network
        }
    }

    static func request(url string: String, schemes: Set<String>, headers: [String: String]) throws -> URLRequest {
        guard let url = URL(string: string), let scheme = url.scheme?.lowercased(),
              schemes.contains(scheme), url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { throw Self(.other) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        return request
    }
}

public struct HostHttpAdapter: Sendable {
    private let network: NetworkService

    public init(network: NetworkService = .shared) {
        self.network = network
    }

    public func httpRequest(_ payload: HostHttpRequest) async throws -> HostHttpResponse {
        do {
            let idempotent = Self.isIdempotent(payload)
            let request = try Self.request(payload)
            let (data, response) = try await Self.withDeadline(payload.timeoutMs) {
                try await NetworkService.$coreRequestIdempotent.withValue(idempotent) {
                    try await network.client(for: .core).data(for: request)
                }
            }
            guard data.count <= NetworkService.coreBodyLimit else { throw CoreHostFailure(.other) }
            guard let response = response as? HTTPURLResponse else { throw CoreHostFailure(.network) }
            var headers = response.allHeaderFields.reduce(into: [String: String]()) {
                if let key = $1.key as? String { $0[key.lowercased()] = String(describing: $1.value) }
            }
            guard headers.reduce(0, { $0 + $1.key.utf8.count + $1.value.utf8.count }) <= 64 * 1024 else {
                throw CoreHostFailure(.other)
            }
            let body: String
            if let text = String(data: data, encoding: .utf8) {
                body = text
            } else {
                body = data.base64EncodedString()
                headers["content-transfer-encoding"] = "base64"
            }
            return HostHttpResponse(body: body, headers: headers, status: Int64(response.statusCode))
        } catch {
            throw HostHttpRequestError.hostError(kind: CoreHostFailure.kind(for: error))
        }
    }

    public func downloadToFile(
        _ payload: HostDownloadRequest,
        emit: @escaping @Sendable ([HostDownloadEvent]) async throws -> Void
    ) async throws {
        do {
            let request = try Self.request(payload.request)
            try await Self.withDeadline(payload.request.timeoutMs) {
                try await download(request, to: payload.destPath, idempotent: Self.isIdempotent(payload.request), emit: emit)
            }
        } catch {
            throw HostDownloadToFileError.hostError(kind: CoreHostFailure.kind(for: NetworkService.coreRouteError(error)))
        }
    }

    private func download(
        _ request: URLRequest, to path: String, idempotent: Bool, emit: @escaping @Sendable ([HostDownloadEvent]) async throws -> Void
    ) async throws {
        guard path.hasPrefix("/") else { throw CoreHostFailure(.other) }
        let destination = URL(fileURLWithPath: path)
        let (events, continuation) = AsyncThrowingStream<HostDownloadEvent, Error>
            .makeStream(bufferingPolicy: .bufferingNewest(1))
        let delegate = CoreDownloadDelegate(destination: destination, events: continuation, allowsRedirects: idempotent)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = request.timeoutInterval
        configuration.timeoutIntervalForResource = request.timeoutInterval
        guard let url = request.url else { throw CoreHostFailure(.other) }
        let session = try await network.makeStreamingSession(
            url, delegate, configuration
        )
        defer {
            delegate.cancel()
            session.invalidateAndCancel()
        }
        try Task.checkCancellation()
        let task = session.downloadTask(with: request)
        try await withTaskCancellationHandler {
            task.resume()
            for try await event in events { try await emit([event]) }
            try Task.checkCancellation()
        } onCancel: {
            delegate.cancel()
            task.cancel()
            continuation.finish()
        }
    }

    private static func withDeadline<T: Sendable>(
        _ timeoutMs: Int64, operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask(operation: operation)
            group.addTask {
                try await Task.sleep(for: .milliseconds(timeoutMs))
                throw CoreHostFailure(.timeout)
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }

    private static func isIdempotent(_ payload: HostHttpRequest) -> Bool {
        payload.idempotent == true && ["GET", "HEAD"].contains(payload.method)
    }

    private static func request(_ payload: HostHttpRequest) throws -> URLRequest {
        guard payload.timeoutMs > 0, !payload.method.isEmpty else { throw CoreHostFailure(.other) }
        var request = try CoreHostFailure.request(url: payload.url, schemes: ["http", "https"], headers: payload.headers)
        request.httpMethod = payload.method
        if !isIdempotent(payload) { request.setValue("close", forHTTPHeaderField: "Connection") }
        request.timeoutInterval = Double(payload.timeoutMs) / 1_000
        if let body = payload.body {
            if request.value(forHTTPHeaderField: "Content-Transfer-Encoding")?.lowercased() == "base64" {
                guard let bytes = Data(base64Encoded: body) else { throw CoreHostFailure(.other) }
                request.httpBody = bytes
                request.setValue(nil, forHTTPHeaderField: "Content-Transfer-Encoding")
            } else {
                request.httpBody = Data(body.utf8)
            }
        }
        return request
    }
}

private final class CoreDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let destination: URL
    let events: AsyncThrowingStream<HostDownloadEvent, Error>.Continuation
    private let allowsRedirects: Bool
    private let publicationLock = NSLock()
    private var cancelled = false

    init(destination: URL, events: AsyncThrowingStream<HostDownloadEvent, Error>.Continuation, allowsRedirects: Bool) {
        self.destination = destination
        self.events = events
        self.allowsRedirects = allowsRedirects
    }

    func cancel() { publicationLock.withLock { cancelled = true } }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(allowsRedirects ? request : nil)
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        guard let response = downloadTask.response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode) else { return }
        events.yield(.progress(bytesReceived: totalBytesWritten,
                               totalBytes: totalBytesExpectedToWrite >= 0 ? totalBytesExpectedToWrite : nil))
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL
    ) {
        guard let response = downloadTask.response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode) else {
            events.finish(throwing: CoreHostFailure(.network))
            return
        }
        do {
            let files = FileManager.default
            let directory = destination.deletingLastPathComponent()
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            let staging = directory.appendingPathComponent(".\(UUID().uuidString).partial")
            defer { try? files.removeItem(at: staging) }
            try files.copyItem(at: location, to: staging)
            try publicationLock.withLock {
                guard !cancelled else { throw CancellationError() }
                if files.fileExists(atPath: destination.path) {
                    _ = try files.replaceItemAt(destination, withItemAt: staging)
                } else {
                    try files.moveItem(at: staging, to: destination)
                }
            }
            events.yield(.completed(path: destination.path))
            events.finish()
        } catch {
            events.finish(throwing: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { events.finish(throwing: error) }
    }
}
