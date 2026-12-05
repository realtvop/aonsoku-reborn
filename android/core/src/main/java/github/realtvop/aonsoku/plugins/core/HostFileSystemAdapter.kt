package github.realtvop.aonsoku.plugins.core

import android.content.Context
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import github.realtvop.aonsoku.sdk.generated.HostErrorKind
import github.realtvop.aonsoku.sdk.generated.HostFileDeleteRequest
import github.realtvop.aonsoku.sdk.generated.HostFilePath
import github.realtvop.aonsoku.sdk.generated.HostFileStat
import github.realtvop.aonsoku.sdk.generated.HostFileSystemAtomicMoveError
import github.realtvop.aonsoku.sdk.generated.HostFileSystemAtomicMoveErrorException
import github.realtvop.aonsoku.sdk.generated.HostFileSystemCopyFileError
import github.realtvop.aonsoku.sdk.generated.HostFileSystemCopyFileErrorException
import github.realtvop.aonsoku.sdk.generated.HostFileSystemDeleteError
import github.realtvop.aonsoku.sdk.generated.HostFileSystemDeleteErrorException
import github.realtvop.aonsoku.sdk.generated.HostFileSystemExistsError
import github.realtvop.aonsoku.sdk.generated.HostFileSystemExistsErrorException
import github.realtvop.aonsoku.sdk.generated.HostFileSystemFreeBytesError
import github.realtvop.aonsoku.sdk.generated.HostFileSystemFreeBytesErrorException
import github.realtvop.aonsoku.sdk.generated.HostFileSystemService
import github.realtvop.aonsoku.sdk.generated.HostFileSystemStatError
import github.realtvop.aonsoku.sdk.generated.HostFileSystemStatErrorException
import github.realtvop.aonsoku.sdk.generated.HostFileTransferRequest
import github.realtvop.aonsoku.sdk.generated.HostStoragePaths
import java.io.File
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

internal class HostFileSystemAdapter(
    cacheDir: File,
    downloadsDir: File,
    tempDir: File,
    databaseDir: File,
    private val files: CoreFiles = JvmCoreFiles,
) : HostFileSystemService {
    private val lock = Any()
    private val roots = listOf(cacheDir, downloadsDir, tempDir, databaseDir).map { directory ->
        check(directory.isDirectory || directory.mkdirs() || directory.isDirectory)
        directory.canonicalFile.also { require(it.parentFile != null) }
    }
    private val paths = HostStoragePaths(roots[0].path, roots[3].path, roots[1].path, roots[2].path)

    override suspend fun storagePaths() = paths

    override suspend fun stat(payload: HostFilePath): HostFileStat = operate(
        { HostFileSystemStatErrorException(HostFileSystemStatError.HostError(HostErrorKind.Other)) },
    ) {
        val file = checkedFile(payload.path)
        if (!file.exists()) HostFileStat(false, false, null, "0")
        else HostFileStat(true, file.isDirectory, file.lastModified().toString(), file.length().toString())
    }

    override suspend fun exists(payload: HostFilePath): Boolean = operate(
        { HostFileSystemExistsErrorException(HostFileSystemExistsError.HostError(HostErrorKind.Other)) },
    ) { checkedFile(payload.path).exists() }

    override suspend fun delete(payload: HostFileDeleteRequest) = operate(
        { HostFileSystemDeleteErrorException(HostFileSystemDeleteError.HostError(HostErrorKind.Other)) },
    ) { deleteEntry(checkedFile(payload.path, mutating = true), payload.recursive == true) }

    override suspend fun atomicMove(payload: HostFileTransferRequest) = operate(
        { HostFileSystemAtomicMoveErrorException(HostFileSystemAtomicMoveError.HostError(HostErrorKind.Other)) },
    ) {
        val from = checkedFile(payload.fromPath, mutating = true)
        val to = checkedFile(payload.toPath, mutating = true)
        if (!files.atomicReplace(from, to)) {
            // The destination appears only once a complete file is on its filesystem.
            stageCopy(from, to) { staged -> check(files.atomicReplace(staged, to)) }
            check(from.delete())
        }
    }

    override suspend fun copyFile(payload: HostFileTransferRequest) = operate(
        { HostFileSystemCopyFileErrorException(HostFileSystemCopyFileError.HostError(HostErrorKind.Other)) },
    ) {
        val from = checkedFile(payload.fromPath)
        val to = checkedFile(payload.toPath, mutating = true)
        stageCopy(from, to) { staged -> files.publishNew(staged, to) }
    }

    override suspend fun freeBytes(payload: HostFilePath): String = operate(
        { HostFileSystemFreeBytesErrorException(HostFileSystemFreeBytesError.HostError(HostErrorKind.Other)) },
    ) {
        val file = checkedFile(payload.path)
        check(file.exists())
        file.usableSpace.toString()
    }

    suspend fun downloadDestination(path: String): String = withContext(Dispatchers.IO) {
        synchronized(lock) { checkedFile(path, mutating = true).path }
    }

    fun drain() = synchronized(lock) {}

    private suspend fun <T> operate(failure: () -> Exception, operation: () -> T): T =
        withContext(Dispatchers.IO) {
            val context = currentCoroutineContext()
            synchronized(lock) {
                context.ensureActive()
                try {
                    operation()
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    throw failure()
                }
            }
        }

    private fun checkedFile(path: String, mutating: Boolean = false): File {
        val components = path.split('/')
        require(path.startsWith('/') && '\u0000' !in path && ".." !in components)
        val input = File(components.filter { it.isNotEmpty() && it != "." }.joinToString("/", prefix = "/"))
        val resolved = resolve(input)
        require(roots.any { contains(it, resolved) })
        require(!mutating || roots.none { contains(resolved, it) })
        return resolved
    }

    private fun resolve(file: File): File {
        if (file.exists()) return file.canonicalFile
        val parent = requireNotNull(file.parentFile)
        val candidate = File(resolve(parent), file.name)
        // An unresolved symlink is never a destination for a new file.
        require(!files.isSymbolicLink(candidate))
        return candidate
    }

    private fun contains(root: File, file: File) = root == file || file.path.startsWith(root.path + "/")

    private fun deleteEntry(file: File, recursive: Boolean) {
        val symlink = files.isSymbolicLink(file)
        if (!symlink && !file.exists()) return
        if (recursive && !symlink && file.isDirectory) {
            checkNotNull(file.listFiles()).forEach { child -> deleteEntry(child, recursive = true) }
        }
        check(file.delete())
    }

    private fun stageCopy(from: File, to: File, publish: (File) -> Unit) {
        require(from.isFile)
        val staged = File.createTempFile("aonsoku-", ".partial", requireNotNull(to.parentFile))
        try {
            from.copyTo(staged, overwrite = true)
            publish(staged)
        } finally {
            staged.delete()
        }
    }

    companion object {
        fun production(context: Context): HostFileSystemAdapter {
            val media = File(context.noBackupFilesDir, "unified-core")
            val cache = File(context.cacheDir, "unified-core")
            return HostFileSystemAdapter(
                File(cache, "audio"), File(media, "downloads"), File(cache, "staging"),
                File(media, "database"), AndroidCoreFiles,
            )
        }
    }
}

internal interface CoreFiles {
    fun isSymbolicLink(file: File): Boolean
    fun atomicReplace(from: File, to: File): Boolean
    fun publishNew(from: File, to: File)
}

private object JvmCoreFiles : CoreFiles {
    override fun isSymbolicLink(file: File) = Files.isSymbolicLink(file.toPath())

    override fun atomicReplace(from: File, to: File): Boolean = try {
        Files.move(from.toPath(), to.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        true
    } catch (_: AtomicMoveNotSupportedException) {
        false
    }

    override fun publishNew(from: File, to: File) {
        Files.createLink(to.toPath(), from.toPath())
    }
}

// android.system.Os provides the same operations on API 24 and 25.
private object AndroidCoreFiles : CoreFiles {
    override fun isSymbolicLink(file: File): Boolean = try {
        OsConstants.S_ISLNK(Os.lstat(file.path).st_mode)
    } catch (error: ErrnoException) {
        if (error.errno != OsConstants.ENOENT) throw error
        false
    }

    override fun atomicReplace(from: File, to: File): Boolean = try {
        Os.rename(from.path, to.path)
        true
    } catch (error: ErrnoException) {
        if (error.errno != OsConstants.EXDEV) throw error
        false
    }

    override fun publishNew(from: File, to: File) = Os.link(from.path, to.path)
}
