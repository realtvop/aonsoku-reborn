import AonsokuCoreGenerated
import Foundation

/// Files owned by the opt-in core. Canonical roots are fixed for the adapter's lifetime.
public actor HostFileSystemAdapter: HostFileSystemService {
    private let paths: HostStoragePaths
    private let roots: [String]
    private let files = FileManager.default

    public init(cacheDir: URL, downloadsDir: URL, tempDir: URL, databaseDir: URL) throws {
        let directories = try [cacheDir, downloadsDir, tempDir, databaseDir].map { directory in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return try Self.resolve(directory.resolvingSymlinksInPath().path)
        }
        guard !directories.contains("/") else { throw CoreHostFailure(.other) }
        roots = directories
        paths = HostStoragePaths(
            cacheDir: directories[0], databaseDir: directories[3],
            downloadsDir: directories[1], tempDir: directories[2]
        )
    }

    public init(layout: StorageLayout = .current) throws {
        let media = layout.audioCacheDirectory.appendingPathComponent("UnifiedCore", isDirectory: true)
        try self.init(
            cacheDir: media.appendingPathComponent("cache", isDirectory: true),
            downloadsDir: media.appendingPathComponent("downloads", isDirectory: true),
            tempDir: media.appendingPathComponent("staging", isDirectory: true),
            databaseDir: layout.databaseDirectory.appendingPathComponent("UnifiedCore", isDirectory: true)
        )
    }

    public func storagePaths() -> HostStoragePaths { paths }

    public func stat(_ payload: HostFilePath) throws -> HostFileStat {
        do {
            let path = try checkedPath(payload.path)
            let attributes: [FileAttributeKey: Any]
            do {
                attributes = try files.attributesOfItem(atPath: path)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                return .init(exists: false, isDirectory: false, modifiedAtMs: nil, sizeBytes: "0")
            }
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            let modified = (attributes[.modificationDate] as? Date)
                .flatMap { Int64(exactly: ($0.timeIntervalSince1970 * 1_000).rounded(.down)) }
            return .init(
                exists: true, isDirectory: attributes[.type] as? FileAttributeType == .typeDirectory,
                modifiedAtMs: modified.map(String.init), sizeBytes: String(max(0, size))
            )
        } catch { throw HostFileSystemStatError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func exists(_ payload: HostFilePath) throws -> Bool {
        do {
            return files.fileExists(atPath: try checkedPath(payload.path))
        } catch { throw HostFileSystemExistsError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func delete(_ payload: HostFileDeleteRequest) throws {
        do {
            let path = try checkedPath(payload.path, mutating: true)
            var directory: ObjCBool = false
            guard files.fileExists(atPath: path, isDirectory: &directory) else { return }
            if directory.boolValue && payload.recursive != true {
                guard rmdir(path) == 0 else { throw Self.posixFailure() }
            } else {
                try files.removeItem(atPath: path)
            }
        } catch { throw HostFileSystemDeleteError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func atomicMove(_ payload: HostFileTransferRequest) throws {
        do {
            let from = try checkedPath(payload.fromPath, mutating: true)
            let to = try checkedPath(payload.toPath, mutating: true)
            guard rename(from, to) != 0 else { return }
            guard errno == EXDEV else { throw Self.posixFailure() }

            // Stage on the destination volume before atomically replacing its entry.
            try stageCopy(from: from, to: to) { staged in
                guard rename(staged, to) == 0 else { throw Self.posixFailure() }
            }
            try files.removeItem(atPath: from)
        } catch { throw HostFileSystemAtomicMoveError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func copyFile(_ payload: HostFileTransferRequest) throws {
        do {
            let from = try checkedPath(payload.fromPath)
            let to = try checkedPath(payload.toPath, mutating: true)
            try stageCopy(from: from, to: to) { staged in
                guard renamex_np(staged, to, UInt32(RENAME_EXCL)) == 0 else { throw Self.posixFailure() }
            }
        } catch { throw HostFileSystemCopyFileError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func freeBytes(_ payload: HostFilePath) throws -> String {
        do {
            let path = try checkedPath(payload.path)
            let values = try URL(fileURLWithPath: path).resourceValues(
                forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
            )
            guard let capacity = values.volumeAvailableCapacityForImportantUsage
                ?? values.volumeAvailableCapacity.map(Int64.init), capacity >= 0 else {
                throw CoreHostFailure(.other)
            }
            return String(capacity)
        } catch { throw HostFileSystemFreeBytesError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    func checkedPath(_ path: String, mutating: Bool = false) throws -> String {
        guard path.hasPrefix("/"), !path.utf8.contains(0), !path.split(separator: "/").contains("..") else {
            throw CoreHostFailure(.other)
        }
        let resolved = try Self.resolve(URL(fileURLWithPath: path).standardizedFileURL.path)
        guard roots.contains(where: { resolved == $0 || resolved.hasPrefix($0 + "/") }),
              !mutating || !roots.contains(where: { $0 == resolved || $0.hasPrefix(resolved + "/") }) else {
            throw CoreHostFailure(.other)
        }
        return resolved
    }

    // realpath catches symlink chains even when Foundation cannot resolve the leaf.
    // A missing leaf inherits its nearest existing parent's canonical location.
    private static func resolve(_ path: String) throws -> String {
        if let canonical = realpath(path, nil) {
            defer { free(canonical) }
            return String(cString: canonical)
        }
        guard errno == ENOENT else { throw posixFailure() }
        var info = Darwin.stat()
        guard lstat(path, &info) != 0, errno == ENOENT else { throw CoreHostFailure(.other) }
        let url = URL(fileURLWithPath: path)
        let parent = url.deletingLastPathComponent().path
        guard parent != path, !parent.isEmpty else { throw CoreHostFailure(.other) }
        let prefix = try resolve(parent)
        return (prefix == "/" ? "" : prefix) + "/" + url.lastPathComponent
    }

    private func stageCopy(from: String, to: String, publish: (String) throws -> Void) throws {
        let attributes = try files.attributesOfItem(atPath: from)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw CoreHostFailure(.other) }
        let staged = URL(fileURLWithPath: to).deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).partial").path
        defer { try? files.removeItem(atPath: staged) }
        try files.copyItem(atPath: from, toPath: staged)
        try publish(staged)
    }

    private static func posixFailure() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
