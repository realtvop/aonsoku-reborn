package github.realtvop.aonsoku.plugins.core

import android.content.Context
import android.os.Build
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
import java.io.Closeable
import java.io.FileNotFoundException
import java.io.InputStream
import java.io.OutputStream
import java.util.UUID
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
) : HostFileSystemService, Closeable {
    private val lock = Any()
    private val roots = mutableMapOf<File, CoreDirectory>()
    private val paths: HostStoragePaths
    private var closed = false

    init {
        try {
            val directories = listOf(cacheDir, downloadsDir, tempDir, databaseDir).map { directory ->
                check(directory.isDirectory || directory.mkdirs() || directory.isDirectory)
                val canonical = directory.canonicalFile
                require(canonical.parentFile != null)
                roots.getOrPut(canonical) { files.openRoot(canonical) }
                canonical.path
            }
            paths = HostStoragePaths(directories[0], directories[3], directories[1], directories[2])
        } catch (error: Throwable) {
            close()
            throw error
        }
    }

    override suspend fun storagePaths() = paths

    override suspend fun stat(payload: HostFilePath): HostFileStat = operate(
        { HostFileSystemStatErrorException(HostFileSystemStatError.HostError(HostErrorKind.Other)) },
    ) {
        val stat = attributes(payload.path)
        if (stat == null) HostFileStat(false, false, null, "0")
        else HostFileStat(true, stat.directory, stat.modifiedAtMs.toString(), stat.size.toString())
    }

    override suspend fun exists(payload: HostFilePath): Boolean = operate(
        { HostFileSystemExistsErrorException(HostFileSystemExistsError.HostError(HostErrorKind.Other)) },
    ) { attributes(payload.path) != null }

    override suspend fun delete(payload: HostFileDeleteRequest) = operate(
        { HostFileSystemDeleteErrorException(HostFileSystemDeleteError.HostError(HostErrorKind.Other)) },
    ) {
        try {
            entry(payload.path, mutating = true).use { it.remove(payload.recursive == true) }
        } catch (_: FileNotFoundException) {
            // An already missing entry needs no deletion.
        }
    }

    override suspend fun atomicMove(payload: HostFileTransferRequest) = operate(
        { HostFileSystemAtomicMoveErrorException(HostFileSystemAtomicMoveError.HostError(HostErrorKind.Other)) },
    ) {
        entry(payload.fromPath, mutating = true).use { from ->
            entry(payload.toPath, mutating = true).use { to ->
                if (!files.atomicReplace(from.file, to.file)) {
                    from.copyTo(to, replacing = true)
                    from.remove()
                }
            }
        }
    }

    override suspend fun copyFile(payload: HostFileTransferRequest) = operate(
        { HostFileSystemCopyFileErrorException(HostFileSystemCopyFileError.HostError(HostErrorKind.Other)) },
    ) {
        entry(payload.fromPath).use { from ->
            entry(payload.toPath, mutating = true).use { to -> from.copyTo(to, replacing = false) }
        }
    }

    override suspend fun freeBytes(payload: HostFilePath): String = operate(
        { HostFileSystemFreeBytesErrorException(HostFileSystemFreeBytesError.HostError(HostErrorKind.Other)) },
    ) {
        entry(payload.path).use { entry ->
            checkNotNull(entry.attributes())
            entry.file.usableSpace.toString()
        }
    }

    fun downloadKey(path: String): String = synchronized(lock) { confinedPath(path, mutating = true).second.path }

    fun downloadDestination(path: String, createParents: Boolean = false): CoreFileEntry =
        synchronized(lock) { entry(path, mutating = true, createParents = createParents) }

    fun drain() = synchronized(lock) {}

    override fun close() = synchronized(lock) {
        closed = true
        for (directory in roots.values) directory.close()
        roots.clear()
    }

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

    private fun attributes(path: String): CoreFileAttributes? = try {
        entry(path).use { it.attributes() }
    } catch (_: FileNotFoundException) {
        null
    }

    private fun confinedPath(path: String, mutating: Boolean): Pair<File, File> {
        check(!closed)
        val components = path.split('/')
        require(path.startsWith('/') && '\u0000' !in path && ".." !in components)
        val input = File(components.filter { it.isNotEmpty() && it != "." }.joinToString("/", prefix = "/"))
        val root = requireNotNull(roots.keys.filter { contains(it, input) }.maxByOrNull { it.path.length })
        require(!mutating || roots.keys.none { contains(input, it) })
        return root to input
    }

    private fun entry(path: String, mutating: Boolean = false, createParents: Boolean = false): CoreFileEntry {
        val (root, input) = confinedPath(path, mutating)
        val relative = input.path.removePrefix(root.path).split('/').filter { it.isNotEmpty() }
        var directory = files.openDirectory(File(roots.getValue(root).path, "."))
        try {
            for (name in relative.dropLast(1)) {
                val child = File(directory.path, name)
                if (createParents && files.attributes(child) == null) files.mkdir(child)
                val opened = files.openDirectory(child)
                directory.close()
                directory = opened
            }
            val entry = CoreFileEntry(directory, relative.lastOrNull() ?: ".", files)
            entry.attributes()
            return entry
        } catch (error: Throwable) {
            directory.close()
            throw error
        }
    }

    private fun contains(root: File, file: File) = root == file || file.path.startsWith(root.path + "/")

    companion object {
        fun roots(context: Context) = Pair(
            File(context.noBackupFilesDir, "unified-core"), File(context.cacheDir, "unified-core"),
        )

        fun production(context: Context): HostFileSystemAdapter {
            val (media, cache) = roots(context)
            return HostFileSystemAdapter(
                File(cache, "audio"), File(media, "downloads"), File(cache, "staging"),
                File(media, "database"),
                if (Build.FINGERPRINT.equals("robolectric", ignoreCase = true)) JvmCoreFiles else AndroidCoreFiles,
            )
        }
    }
}

internal data class CoreFileAttributes(
    val directory: Boolean,
    val regular: Boolean,
    val symlink: Boolean,
    val modifiedAtMs: Long,
    val size: Long,
    val identity: Any,
)

internal interface CoreDirectory : Closeable {
    val path: File
    val identity: Any
}

internal interface CoreFiles {
    fun attributes(file: File): CoreFileAttributes?
    fun openRoot(file: File): CoreDirectory
    fun openDirectory(file: File): CoreDirectory
    fun mkdir(file: File)
    fun read(file: File): InputStream
    fun create(file: File): OutputStream
    fun atomicReplace(from: File, to: File): Boolean
    fun publishNew(from: File, to: File)
    fun unlink(file: File, directory: Boolean)
}

internal class CoreFileEntry(
    private val parent: CoreDirectory, private val name: String, private val files: CoreFiles,
) : Closeable by parent {
    val file: File get() = File(parent.path, name)
    val directoryIdentity: Any get() = parent.identity

    fun attributes(rejectSymlink: Boolean = true): CoreFileAttributes? =
        files.attributes(file).also { require(!rejectSymlink || it?.symlink != true) }

    fun stageAndPublish(
        replacing: Boolean,
        write: (OutputStream) -> Unit,
        publish: (() -> Unit) -> Unit = { it() },
    ) {
        val name = ".${UUID.randomUUID()}.partial"
        val output = files.create(File(parent.path, name))
        try {
            output.use(write)
            publish {
                attributes()
                val staging = File(parent.path, name)
                if (replacing) check(files.atomicReplace(staging, file))
                else files.publishNew(staging, file)
            }
        } finally {
            files.unlink(File(parent.path, name), directory = false)
        }
    }

    fun copyTo(to: CoreFileEntry, replacing: Boolean) {
        require(attributes()?.regular == true)
        files.read(file).use { input -> to.stageAndPublish(replacing, { input.copyTo(it) }) }
    }

    fun remove(recursive: Boolean = false, rejectSymlink: Boolean = true) {
        val attributes = attributes(rejectSymlink) ?: return
        if (recursive && attributes.directory) {
            files.openDirectory(file).use { directory ->
                // Children borrow the open handle. Symlinks are unlinked without following them.
                for (child in checkNotNull(directory.path.list())) {
                    CoreFileEntry(directory, child, files).remove(recursive = true, rejectSymlink = false)
                }
            }
        }
        files.unlink(file, attributes.directory)
    }
}
