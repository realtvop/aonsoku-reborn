import AonsokuCoreGenerated
import Darwin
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
    private let downloads = CoreDownloads()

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

    func downloadToFile(
        _ payload: HostDownloadRequest, fileSystem: HostFileSystemAdapter,
        emit: @escaping @Sendable ([HostDownloadEvent]) async throws -> Void
    ) async throws {
        do {
            let key = try fileSystem.downloadKey(payload.destPath)
            let request = try Self.request(payload.request)
            let (events, continuation) = AsyncThrowingStream<HostDownloadEvent, Error>
                .makeStream(bufferingPolicy: .bufferingNewest(1))
            let delegate = try downloads.start(key) {
                CoreDownloadDelegate(
                    path: payload.destPath, destination: try fileSystem.downloadDestination(key, createParents: true),
                    fileSystem: fileSystem, events: continuation, allowsRedirects: Self.isIdempotent(payload.request)
                )
            }
            defer { downloads.remove(key) }
            do {
                try await Self.withDeadline(payload.request.timeoutMs) {
                    try await download(request, delegate: delegate, events: events, emit: emit)
                }
            } catch {
                delegate.cancel()
                await delegate.waitUntilFinished()
                throw error
            }
        } catch {
            throw HostDownloadToFileError.hostError(kind: CoreHostFailure.kind(for: NetworkService.coreRouteError(error)))
        }
    }

    func cancelDownload(_ payload: HostCancelDownloadPayload, fileSystem: HostFileSystemAdapter) async throws {
        do {
            let key = try fileSystem.downloadKey(payload.destPath)
            if let transfer = downloads.transfer(key) {
                transfer.cancel()
                await transfer.waitUntilFinished()
            }
        } catch {
            throw HostCancelDownloadError.hostError(kind: CoreHostFailure.kind(for: error))
        }
    }

    func shutdown() async {
        let transfers = downloads.close()
        for transfer in transfers { transfer.cancel() }
        for transfer in transfers { await transfer.waitUntilFinished() }
    }

    private func download(
        _ request: URLRequest, delegate: CoreDownloadDelegate, events: AsyncThrowingStream<HostDownloadEvent, Error>,
        emit: @escaping @Sendable ([HostDownloadEvent]) async throws -> Void
    ) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = request.timeoutInterval
        configuration.timeoutIntervalForResource = request.timeoutInterval
        guard let url = request.url else { throw CoreHostFailure(.other) }
        let session = try await network.makeStreamingSession(url, delegate, configuration)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        let task = session.downloadTask(with: request)
        try await withTaskCancellationHandler {
            try delegate.start(task)
            for try await event in events { try await emit([event]) }
            await delegate.waitUntilFinished()
            try Task.checkCancellation()
        } onCancel: {
            delegate.cancel()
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

private final class CoreDownloads: @unchecked Sendable {
    private let lock = NSLock()
    private var active: [String: CoreDownloadDelegate] = [:]
    private var closed = false

    func start(_ key: String, create: () throws -> CoreDownloadDelegate) throws -> CoreDownloadDelegate {
        try lock.withLock {
            try Task.checkCancellation()
            guard !closed, active[key] == nil else { throw CoreHostFailure(.cancelled) }
            let transfer = try create()
            active[key] = transfer
            return transfer
        }
    }

    func transfer(_ key: String) -> CoreDownloadDelegate? { lock.withLock { active[key] } }
    func remove(_ key: String) { lock.withLock { _ = active.removeValue(forKey: key) } }

    func close() -> [CoreDownloadDelegate] {
        lock.withLock {
            closed = true
            return Array(active.values)
        }
    }
}

private final class CoreDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let path: String
    private let destination: CoreFileEntry
    private let fileSystem: HostFileSystemAdapter
    private let events: AsyncThrowingStream<HostDownloadEvent, Error>.Continuation
    private let allowsRedirects: Bool
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var cancelled = false
    private var finished = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(
        path: String, destination: CoreFileEntry, fileSystem: HostFileSystemAdapter,
        events: AsyncThrowingStream<HostDownloadEvent, Error>.Continuation, allowsRedirects: Bool
    ) {
        self.path = path
        self.destination = destination
        self.fileSystem = fileSystem
        self.events = events
        self.allowsRedirects = allowsRedirects
    }

    func start(_ task: URLSessionDownloadTask) throws {
        try lock.withLock {
            guard !cancelled else { throw CancellationError() }
            self.task = task
            task.resume()
        }
    }

    func cancel() {
        let active = lock.withLock {
            cancelled = true
            return task
        }
        active?.cancel()
        events.finish(throwing: CancellationError())
        if active == nil { finish() }
    }

    func waitUntilFinished() async {
        await withCheckedContinuation { waiter in
            let alreadyFinished = lock.withLock {
                if !finished { waiters.append(waiter) }
                return finished
            }
            if alreadyFinished { waiter.resume() }
        }
    }

    private func finish() {
        let waiting = lock.withLock {
            task = nil
            finished = true
            let waiting = waiters
            waiters.removeAll()
            return waiting
        }
        for waiter in waiting { waiter.resume() }
    }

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
            let source = try CoreFileDescriptor(open(location.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW))
            let mime = try Self.mediaType(response.mimeType, file: source)
            if lock.withLock({ cancelled }) { throw CancellationError() }
            try destination.copy(from: source, replacing: true) { publish in
                try lock.withLock {
                    guard !cancelled else { throw CancellationError() }
                    let current = try fileSystem.downloadDestination(path)
                    let expected = try destination.parent.attributes()
                    let actual = try current.parent.attributes()
                    guard expected.st_dev == actual.st_dev, expected.st_ino == actual.st_ino else {
                        throw CoreHostFailure(.other)
                    }
                    try publish()
                }
            }
            events.yield(.completed(mimeType: mime, path: path))
            events.finish()
        } catch {
            events.finish(throwing: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        events.finish(throwing: error ?? CoreHostFailure(.network))
        finish()
    }

    private static func mediaType(_ contentType: String?, file: CoreFileDescriptor) throws -> String {
        var bytes = [UInt8](repeating: 0, count: 512)
        let count = bytes.withUnsafeMutableBytes { pread(file.fd, $0.baseAddress, $0.count, 0) }
        guard count > 0 else { throw CoreHostFailure(.network) }
        let prefix = bytes.prefix(count)
        let mime = contentType?.lowercased()
        let declared = mime?.range(of: "^(audio/[a-z0-9.+-]+|application/ogg)$", options: .regularExpression) != nil
        guard declared || mime == nil || mime == "application/octet-stream" else { throw CoreHostFailure(.network) }
        if let detected = sniffMedia(prefix) { return mime.flatMap { declared ? $0 : nil } ?? detected }

        let text = String(bytes: prefix, encoding: .utf8)
        let isText = text?.unicodeScalars.allSatisfy {
            !CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0)
        } ?? false
        let leading = String(decoding: prefix, as: UTF8.self)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: "\u{feff}")))
        guard !isText, !["<", "{", "["].contains(where: { leading.hasPrefix($0) }),
              !prefix.starts(with: [0xff, 0xfe]), !prefix.starts(with: [0xfe, 0xff]),
              let mime, declared else { throw CoreHostFailure(.network) }
        return mime
    }

    private static func sniffMedia(_ prefix: ArraySlice<UInt8>) -> String? {
        if prefix.starts(with: "fLaC".utf8) { return "audio/flac" }
        if prefix.starts(with: "OggS".utf8) { return "application/ogg" }
        if prefix.starts(with: "ID3".utf8) { return "audio/mpeg" }
        if prefix.starts(with: "RIFF".utf8), prefix.dropFirst(8).starts(with: "WAVE".utf8) { return "audio/wav" }
        if prefix.dropFirst(4).starts(with: "ftyp".utf8) { return "audio/mp4" }
        if prefix.count >= 2, prefix[0] == 0xff, prefix[1] & 0xe0 == 0xe0, prefix[1] & 0x18 != 0x08,
           !prefix.starts(with: [0xff, 0xfe]) {
            return prefix[1] & 0x06 == 0 ? "audio/aac" : "audio/mpeg"
        }
        return nil
    }
}
