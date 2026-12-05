package github.realtvop.aonsoku.plugins.core

import java.io.File
import java.io.FileNotFoundException
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.FileAlreadyExistsException
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.NoSuchFileException
import java.nio.file.StandardCopyOption
import java.nio.file.StandardOpenOption
import java.nio.file.attribute.BasicFileAttributes

/** Host-test fallback for JDKs without an Android descriptor API. */
internal object JvmCoreFiles : CoreFiles {
    override fun attributes(file: File): CoreFileAttributes? = try {
        val info = Files.readAttributes(file.toPath(), BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
        CoreFileAttributes(
            info.isDirectory, info.isRegularFile, info.isSymbolicLink, info.lastModifiedTime().toMillis(),
            info.size(), checkNotNull(info.fileKey()),
        )
    } catch (_: NoSuchFileException) {
        null
    }

    override fun openRoot(file: File): CoreDirectory = openDirectory(file)

    override fun openDirectory(file: File): CoreDirectory {
        val normalized = file.toPath().normalize().toFile()
        val info = attributes(normalized) ?: throw FileNotFoundException()
        require(info.directory && !Files.isSymbolicLink(normalized.toPath()))
        return object : CoreDirectory {
            override val identity = info.identity
            override val path: File get() {
                check(normalized.toPath().toRealPath().toFile() == normalized)
                check(attributes(normalized)?.identity == identity)
                return normalized
            }
            override fun close() {}
        }
    }

    override fun mkdir(file: File) {
        try {
            Files.createDirectory(file.toPath())
        } catch (_: FileAlreadyExistsException) {
            // openDirectory verifies the existing entry.
        }
    }

    override fun read(file: File) = Files.newInputStream(file.toPath(), LinkOption.NOFOLLOW_LINKS)

    override fun create(file: File) =
        Files.newOutputStream(file.toPath(), StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE)

    override fun atomicReplace(from: File, to: File): Boolean = try {
        Files.move(from.toPath(), to.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        true
    } catch (_: AtomicMoveNotSupportedException) {
        false
    }

    override fun publishNew(from: File, to: File) {
        Files.createLink(to.toPath(), from.toPath())
    }

    override fun unlink(file: File, directory: Boolean) { Files.deleteIfExists(file.toPath()) }
}
