import AonsokuCoreGenerated
import Darwin
import Foundation

/// Files owned by the opt-in core. Each canonical root stays open for the adapter's lifetime.
public actor HostFileSystemAdapter: HostFileSystemService {
    private let paths: HostStoragePaths
    private let roots: [Root]

    private struct Root: Sendable {
        let path: String
        let directory: CoreFileDescriptor
    }

    public init(cacheDir: URL, downloadsDir: URL, tempDir: URL, databaseDir: URL) throws {
        let directories = try [cacheDir, downloadsDir, tempDir, databaseDir].map { directory in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard let canonical = realpath(directory.path, nil) else { throw CoreFileDescriptor.failure() }
            defer { free(canonical) }
            let path = String(cString: canonical)
            guard path != "/" else { throw CoreHostFailure(.other) }
            // The app sandbox permits opening its root directly, but can deny opening its ancestors.
            let descriptor = try CoreFileDescriptor(open(path, CoreFileDescriptor.directoryFlags))
            // Check the opened path in case an ancestor changed after realpath resolved it.
            var openedPath = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            let result = openedPath.withUnsafeMutableBufferPointer { buffer in
                fcntl(descriptor.fd, F_GETPATH, buffer.baseAddress!)
            }
            guard result == 0 else { throw CoreFileDescriptor.failure() }
            guard openedPath.withUnsafeBufferPointer({ strcmp($0.baseAddress!, canonical) == 0 }) else {
                throw CoreHostFailure(.other)
            }
            return Root(path: path, directory: descriptor)
        }
        roots = directories.sorted { $0.path.count > $1.path.count }
        paths = HostStoragePaths(
            cacheDir: directories[0].path, databaseDir: directories[3].path,
            downloadsDir: directories[1].path, tempDir: directories[2].path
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
            guard let info = try attributes(payload.path) else {
                return .init(exists: false, isDirectory: false, modifiedAtMs: nil, sizeBytes: "0")
            }
            let time = info.st_mtimespec
            let modified = Int64(exactly: Double(time.tv_sec) * 1_000 + Double(time.tv_nsec / 1_000_000))
            return .init(
                exists: true, isDirectory: info.st_mode & S_IFMT == S_IFDIR,
                modifiedAtMs: modified.map(String.init), sizeBytes: String(max(0, info.st_size))
            )
        } catch { throw HostFileSystemStatError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func exists(_ payload: HostFilePath) throws -> Bool {
        do { return try attributes(payload.path) != nil }
        catch { throw HostFileSystemExistsError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func delete(_ payload: HostFileDeleteRequest) throws {
        do {
            let entry = try entry(payload.path, mutating: true)
            try entry.remove(recursive: payload.recursive == true)
        } catch let error as POSIXError where error.code == .ENOENT {
            return
        } catch { throw HostFileSystemDeleteError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func atomicMove(_ payload: HostFileTransferRequest) throws {
        do {
            let from = try entry(payload.fromPath, mutating: true)
            let to = try entry(payload.toPath, mutating: true)
            guard renameat(from.parent.fd, from.name, to.parent.fd, to.name) != 0 else { return }
            guard errno == EXDEV else { throw CoreFileDescriptor.failure() }

            try to.copy(from: from.openFile(), replacing: true)
            try from.remove()
        } catch { throw HostFileSystemAtomicMoveError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func copyFile(_ payload: HostFileTransferRequest) throws {
        do {
            let from = try entry(payload.fromPath)
            let to = try entry(payload.toPath, mutating: true)
            try to.copy(from: from.openFile(), replacing: false)
        } catch { throw HostFileSystemCopyFileError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func freeBytes(_ payload: HostFilePath) throws -> String {
        do {
            _ = try entry(payload.path)
            var volume = statvfs()
            guard statvfs(payload.path, &volume) == 0 else { throw CoreFileDescriptor.failure() }
            let (bytes, overflow) = UInt64(volume.f_bavail).multipliedReportingOverflow(by: UInt64(volume.f_frsize))
            return String(overflow ? Int64.max : Int64(clamping: bytes))
        } catch {
            throw HostFileSystemFreeBytesError.hostError(kind: CoreHostFailure.kind(for: error))
        }
    }

    nonisolated func downloadDestination(_ path: String, createParents: Bool = false) throws -> CoreFileEntry {
        try entry(path, mutating: true, createParents: createParents)
    }

    nonisolated func downloadKey(_ path: String) throws -> String {
        try confinedPath(path, mutating: true).path
    }

    private func attributes(_ path: String) throws -> Darwin.stat? {
        do { return try entry(path).attributes() }
        catch let error as POSIXError where error.code == .ENOENT { return nil }
    }

    private nonisolated func confinedPath(_ path: String, mutating: Bool) throws -> (root: Root, path: String) {
        let components = path.split(separator: "/")
        guard path.hasPrefix("/"), !path.utf8.contains(0), !components.contains("..") else {
            throw CoreHostFailure(.other)
        }
        var normalized = "/" + components.filter { $0 != "." }.joined(separator: "/")
        if !roots.contains(where: { normalized == $0.path || normalized.hasPrefix($0.path + "/") }),
           let incomingRelative = Self.appRelativePath(normalized) {
            for root in roots {
                guard let rootRelative = Self.appRelativePath(root.path),
                      incomingRelative == rootRelative
                        || incomingRelative.hasPrefix(rootRelative + "/") else { continue }
                normalized = root.path + String(incomingRelative.dropFirst(rootRelative.count))
                break
            }
        }
        guard let root = roots.first(where: { normalized == $0.path || normalized.hasPrefix($0.path + "/") }),
              !mutating || !roots.contains(where: { $0.path == normalized || $0.path.hasPrefix(normalized + "/") }) else {
            throw CoreHostFailure(.other)
        }
        return (root, normalized)
    }

    private nonisolated static func appRelativePath(_ path: String) -> String? {
        if let range = path.range(of: "/Documents/") {
            return String(path[range.upperBound...])
        }
        if let range = path.range(of: "/Library/") {
            return String(path[range.upperBound...])
        }
        return nil
    }

    private nonisolated func entry(
        _ path: String, mutating: Bool = false, createParents: Bool = false
    ) throws -> CoreFileEntry {
        let (root, path) = try confinedPath(path, mutating: mutating)
        var components = path.dropFirst(root.path.count).split(separator: "/").map(String.init)
        let name = components.popLast() ?? "."
        var directory = root.directory
        for component in components {
            directory = try directory.openDirectory(component, create: createParents)
        }
        let entry = CoreFileEntry(parent: directory, name: name)
        _ = try entry.attributes()
        return entry
    }
}

final class CoreFileDescriptor: Sendable {
    static let directoryFlags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
    let fd: Int32

    init(_ fd: Int32) throws {
        guard fd >= 0 else { throw Self.failure() }
        self.fd = fd
    }

    deinit { close(fd) }

    func openDirectory(_ name: String, create: Bool = false) throws -> CoreFileDescriptor {
        let child = openat(fd, name, Self.directoryFlags)
        guard create, child < 0, errno == ENOENT else { return try CoreFileDescriptor(child) }
        guard mkdirat(fd, name, S_IRWXU) == 0 || errno == EEXIST else { throw Self.failure() }
        return try CoreFileDescriptor(openat(fd, name, Self.directoryFlags))
    }

    func attributes() throws -> Darwin.stat {
        var info = Darwin.stat()
        guard fstat(fd, &info) == 0 else { throw Self.failure() }
        return info
    }

    static func failure() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

struct CoreFileEntry: Sendable {
    let parent: CoreFileDescriptor
    let name: String

    func attributes(rejectSymlink: Bool = true) throws -> Darwin.stat? {
        var info = Darwin.stat()
        guard fstatat(parent.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return nil }
            throw CoreFileDescriptor.failure()
        }
        guard !rejectSymlink || info.st_mode & S_IFMT != S_IFLNK else { throw CoreHostFailure(.other) }
        return info
    }

    func openFile() throws -> CoreFileDescriptor {
        try CoreFileDescriptor(openat(parent.fd, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK))
    }

    func copy(
        from source: CoreFileDescriptor, replacing: Bool,
        publish: (() throws -> Void) throws -> Void = { try $0() }
    ) throws {
        guard try source.attributes().st_mode & S_IFMT == S_IFREG else { throw CoreHostFailure(.other) }
        let staging = ".\(UUID().uuidString).partial"
        let output = try CoreFileDescriptor(openat(parent.fd, staging, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, S_IRUSR | S_IWUSR))
        defer { _ = unlinkat(parent.fd, staging, 0) }
        guard fcopyfile(source.fd, output.fd, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else {
            throw CoreFileDescriptor.failure()
        }
        try publish {
            _ = try attributes()
            let result = replacing ? renameat(parent.fd, staging, parent.fd, name)
                : renameatx_np(parent.fd, staging, parent.fd, name, UInt32(RENAME_EXCL))
            guard result == 0 else { throw CoreFileDescriptor.failure() }
        }
    }

    func remove(recursive: Bool = false, rejectSymlink: Bool = true) throws {
        guard let attributes = try attributes(rejectSymlink: rejectSymlink) else { return }
        let isDirectory = attributes.st_mode & S_IFMT == S_IFDIR
        if recursive, isDirectory {
            let directory = try parent.openDirectory(name)
            let iteratorFd = dup(directory.fd)
            guard iteratorFd >= 0 else { throw CoreFileDescriptor.failure() }
            guard let iterator = fdopendir(iteratorFd) else {
                let error = CoreFileDescriptor.failure()
                close(iteratorFd)
                throw error
            }
            defer { closedir(iterator) }
            while true {
                errno = 0
                guard let child = readdir(iterator) else {
                    if errno != 0 { throw CoreFileDescriptor.failure() }
                    break
                }
                let childName = withUnsafeBytes(of: child.pointee.d_name) {
                    String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self))
                }
                if childName == "." || childName == ".." { continue }
                try CoreFileEntry(parent: directory, name: childName).remove(recursive: true, rejectSymlink: false)
            }
        }
        guard unlinkat(parent.fd, name, isDirectory ? AT_REMOVEDIR : 0) == 0 || errno == ENOENT else {
            throw CoreFileDescriptor.failure()
        }
    }
}
