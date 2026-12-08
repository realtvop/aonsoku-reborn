import AonsokuCoreGenerated
import Foundation

/// `HostUpload.uploadFile`: a multipart upload of one file the app placed in
/// its temporary folder (the Companion plugin archive the user picked). The
/// body goes to a second temporary file and streams from there, so a large
/// archive never sits in memory, over the same Tailscale-aware route as the
/// core's other HTTP. Redirects are not followed, so the token is sent to
/// the configured server only.
public struct HostUploadAdapter: HostUploadService {
    /// Larger files are refused before anything is sent; the server's own
    /// limit (100 MiB) is lower and answers with its own error.
    static let fileLimit: Int64 = 512 * 1024 * 1024

    private let temporaryDirectory: URL

    public init(temporaryDirectory: URL = FileManager.default.temporaryDirectory) {
        self.temporaryDirectory = temporaryDirectory
    }

    public func uploadFile(_ payload: HostUploadRequest) async throws -> HostUploadResponse {
        do {
            guard payload.timeoutMs > 0, !payload.method.isEmpty, !payload.fieldName.isEmpty,
                  !payload.fileName.isEmpty else { throw CoreHostFailure(.other) }
            let source = try allowedFile(payload.filePath)
            var request = try CoreHostFailure.request(
                url: payload.url, schemes: ["http", "https"], headers: payload.headers
            )
            guard let url = request.url else { throw CoreHostFailure(.other) }
            request.httpMethod = payload.method
            request.timeoutInterval = Double(payload.timeoutMs) / 1_000
            let boundary = "aonsoku-\(UUID().uuidString)"
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            let body = try Self.writeBody(
                from: source, boundary: boundary, field: payload.fieldName, fileName: payload.fileName,
                mimeType: payload.mimeType ?? "application/octet-stream", in: temporaryDirectory
            )
            defer { try? FileManager.default.removeItem(at: body) }

            let policy = CoreHTTPRedirectPolicy()
            let session: URLSession
            do {
                session = try await NetworkService.streamingSession(
                    for: url, delegate: policy, configuration: NetworkService.configuration(for: .core)
                )
            } catch {
                throw NetworkService.coreRouteError(error)
            }
            defer { session.finishTasksAndInvalidate() }
            let prepared = request
            let (data, response) = try await Self.withDeadline(payload.timeoutMs) {
                try await session.upload(for: prepared, fromFile: body)
            }
            guard data.count <= NetworkService.coreBodyLimit,
                  let response = response as? HTTPURLResponse else { throw CoreHostFailure(.network) }
            let headers = response.allHeaderFields.reduce(into: [String: String]()) {
                if let key = $1.key as? String { $0[key.lowercased()] = String(describing: $1.value) }
            }
            if response.statusCode >= 400 {
                NativeLogger.shared.warn("Upload status=\(response.statusCode)", source: "CoreHTTP")
            }
            return HostUploadResponse(
                body: String(decoding: data, as: UTF8.self), headers: headers, status: Int64(response.statusCode)
            )
        } catch {
            let kind = CoreHostFailure.kind(for: error)
            if kind != .cancelled {
                NativeLogger.shared.warn("Upload failed kind=\(kind.rawValue)", source: "CoreHTTP")
            }
            throw HostUploadUploadFileError.hostError(kind: kind)
        }
    }

    /// The core may only send a regular file inside the app's temporary
    /// folder: never the library, the keychain's neighbours or other files.
    func allowedFile(_ path: String) throws -> URL {
        let root = temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        guard file.path.hasPrefix(root.hasSuffix("/") ? root : root + "/") else { throw CoreHostFailure(.other) }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, Int64(values.fileSize ?? 0) <= Self.fileLimit else {
            throw CoreHostFailure(.other)
        }
        return file
    }

    static func writeBody(
        from source: URL, boundary: String, field: String, fileName: String, mimeType: String, in directory: URL
    ) throws -> URL {
        let body = directory.appendingPathComponent("upload-\(UUID().uuidString).multipart")
        guard FileManager.default.createFile(atPath: body.path, contents: nil) else { throw CoreHostFailure(.other) }
        do {
            let output = try FileHandle(forWritingTo: body)
            defer { try? output.close() }
            let head = "--\(boundary)\r\n"
                + "Content-Disposition: form-data; name=\"\(quoted(field))\"; filename=\"\(quoted(fileName))\"\r\n"
                + "Content-Type: \(quoted(mimeType))\r\n\r\n"
            try output.write(contentsOf: Data(head.utf8))
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                try output.write(contentsOf: chunk)
            }
            try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
            return body
        } catch {
            try? FileManager.default.removeItem(at: body)
            throw error
        }
    }

    /// A header parameter value without quotes or line breaks.
    private static func quoted(_ value: String) -> String {
        value.replacingOccurrences(of: "\"", with: "%22")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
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
}
