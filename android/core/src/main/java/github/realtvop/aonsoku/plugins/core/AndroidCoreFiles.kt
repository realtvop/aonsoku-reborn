package github.realtvop.aonsoku.plugins.core

import android.os.ParcelFileDescriptor
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.system.StructStat
import java.io.File
import java.io.FileDescriptor
import java.io.FileNotFoundException

/** API 24 has no public openat binding. procfs resolves a live descriptor before the leaf. */
internal object AndroidCoreFiles : CoreFiles {
    // Linux O_PATH is stable on the Android ABIs. It can anchor search-only
    // ancestors such as /data. fstat rejects a symlink opened with O_NOFOLLOW.
    private const val O_PATH = 0x200000
    private val directoryFlags = O_PATH or OsConstants.O_CLOEXEC or OsConstants.O_NOFOLLOW

    override fun openRoot(file: File): CoreDirectory {
        var current = openDirectory(File("/"))
        try {
            for (name in file.path.split('/').filter { it.isNotEmpty() }) {
                val child = openDirectory(File(current.path, name))
                current.close()
                current = child
            }
            return current
        } catch (error: Throwable) {
            current.close()
            throw error
        }
    }

    override fun openDirectory(file: File): CoreDirectory {
        val descriptor = open(file, directoryFlags)
        val identity = try {
            with(Os.fstat(descriptor.fileDescriptor)) {
                require(OsConstants.S_ISDIR(st_mode))
                st_dev to st_ino
            }
        } catch (error: Throwable) {
            descriptor.close()
            throw error
        }
        return object : CoreDirectory {
            override val path get() = File("/proc/self/fd/${descriptor.fd}")
            override val identity = identity
            override fun close() = descriptor.close()
        }
    }

    override fun attributes(file: File): CoreFileAttributes? = try {
        Os.lstat(file.path).toAttributes()
    } catch (error: ErrnoException) {
        if (error.errno != OsConstants.ENOENT) throw error
        null
    }

    override fun mkdir(file: File) {
        try {
            Os.mkdir(file.path, 448) // 0700
        } catch (error: ErrnoException) {
            if (error.errno != OsConstants.EEXIST) throw error
        }
    }

    override fun read(file: File): ParcelFileDescriptor.AutoCloseInputStream {
        val fd = open(file, OsConstants.O_RDONLY or OsConstants.O_CLOEXEC or
            OsConstants.O_NOFOLLOW or OsConstants.O_NONBLOCK)
        try {
            check(OsConstants.S_ISREG(Os.fstat(fd.fileDescriptor).st_mode))
            return ParcelFileDescriptor.AutoCloseInputStream(fd)
        } catch (error: Throwable) {
            fd.close()
            throw error
        }
    }

    override fun create(file: File) = ParcelFileDescriptor.AutoCloseOutputStream(open(
        file, OsConstants.O_WRONLY or OsConstants.O_CREAT or OsConstants.O_EXCL or
            OsConstants.O_CLOEXEC or OsConstants.O_NOFOLLOW, 384, // 0600
    ))

    override fun atomicReplace(from: File, to: File): Boolean = try {
        Os.rename(from.path, to.path)
        true
    } catch (error: ErrnoException) {
        if (error.errno != OsConstants.EXDEV) throw error
        false
    }

    override fun publishNew(from: File, to: File) = Os.link(from.path, to.path)

    override fun unlink(file: File, directory: Boolean) {
        try {
            Os.remove(file.path)
        } catch (error: ErrnoException) {
            if (error.errno != OsConstants.ENOENT) throw error
        }
    }

    private fun open(file: File, flags: Int, mode: Int = 0): ParcelFileDescriptor {
        val descriptor: FileDescriptor = try {
            Os.open(file.path, flags, mode)
        } catch (error: ErrnoException) {
            if (error.errno == OsConstants.ENOENT) throw FileNotFoundException()
            throw error
        }
        return try {
            ParcelFileDescriptor.dup(descriptor)
        } finally {
            Os.close(descriptor)
        }
    }

    private fun StructStat.toAttributes() = CoreFileAttributes(
        OsConstants.S_ISDIR(st_mode), OsConstants.S_ISREG(st_mode),
        OsConstants.S_ISLNK(st_mode), st_mtime * 1_000, st_size.coerceAtLeast(0), st_dev to st_ino,
    )
}
