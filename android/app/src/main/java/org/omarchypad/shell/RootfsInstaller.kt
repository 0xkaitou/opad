package org.omarchypad.shell

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext
import org.apache.commons.compress.archivers.tar.TarArchiveEntry
import org.apache.commons.compress.archivers.tar.TarArchiveInputStream
import org.apache.commons.compress.compressors.gzip.GzipCompressorInputStream
import java.io.BufferedInputStream
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.nio.file.Files
import java.nio.file.Paths

sealed interface RootfsInstallState {
    data object Idle : RootfsInstallState
    data class Downloading(val bytesRead: Long, val totalBytes: Long) : RootfsInstallState {
        val percent: Int get() = if (totalBytes > 0) ((bytesRead * 100) / totalBytes).toInt().coerceIn(0, 100) else -1
    }
    data class Extracting(val filesExtracted: Int) : RootfsInstallState
    data object Ready : RootfsInstallState
    data object Cancelled : RootfsInstallState
    data class Failed(val reason: String) : RootfsInstallState
}

/**
 * Clean on-device Arch Linux ARM (aarch64) rootfs downloader and streaming tar.gz extractor.
 * Rejects path traversal entries, preserves symlinks and POSIX executable bits, and supports cancel.
 */
object RootfsInstaller {
    const val DEFAULT_ARCH_ARM64_URL = "http://os.archlinuxarm.org/os/ArchLinuxARM-aarch64-latest.tar.gz"

    fun isSafeArchiveEntryPath(name: String): Boolean {
        val normalized = name.removePrefix("./").trimStart('/')
        if (normalized.isEmpty()) return true
        return normalized.split('/').none { it == ".." }
    }

    suspend fun install(
        rootfsDir: File,
        cacheDir: File,
        sourceUrl: String = DEFAULT_ARCH_ARM64_URL,
        onState: (RootfsInstallState) -> Unit,
    ) = withContext(Dispatchers.IO) {
        val tempTar = File(cacheDir, "arch-arm64-rootfs.tar.gz.part")
        val stagingDir = File(rootfsDir.parentFile, "${rootfsDir.name}.staging")
        try {
            cacheDir.mkdirs()
            stagingDir.deleteRecursively()
            stagingDir.mkdirs()

            onState(RootfsInstallState.Downloading(0L, -1L))
            val conn = (URL(sourceUrl).openConnection() as HttpURLConnection).apply {
                connectTimeout = 15_000
                readTimeout = 30_000
                instanceFollowRedirects = true
            }
            val code = conn.responseCode
            if (code !in 200..299) {
                throw IllegalStateException("Mirror returned HTTP $code")
            }
            val total = conn.contentLengthLong
            var readTotal = 0L
            conn.inputStream.use { input ->
                FileOutputStream(tempTar).use { out ->
                    val buf = ByteArray(64 * 1024)
                    var lastEmit = 0L
                    while (true) {
                        if (!isActive) throw CancellationException("User cancelled download")
                        val n = input.read(buf)
                        if (n <= 0) break
                        out.write(buf, 0, n)
                        readTotal += n
                        if (readTotal - lastEmit >= 256 * 1024) {
                            lastEmit = readTotal
                            onState(RootfsInstallState.Downloading(readTotal, total))
                        }
                    }
                }
            }
            onState(RootfsInstallState.Downloading(readTotal, total))

            // Streaming tar.gz extraction with tar-slip protection
            var extracted = 0
            val canonicalStage = stagingDir.canonicalFile
            tempTar.inputStream().use { fis ->
                GzipCompressorInputStream(BufferedInputStream(fis, 64 * 1024)).use { gzis ->
                    TarArchiveInputStream(gzis).use { tar ->
                        var entry: TarArchiveEntry? = tar.nextEntry
                        val buf = ByteArray(32 * 1024)
                        while (entry != null) {
                            if (!isActive) throw CancellationException("User cancelled extraction")
                            val rel = entry.name.removePrefix("./").trimStart('/')
                            if (rel.isNotEmpty() && isSafeArchiveEntryPath(rel)) {
                                val target = File(canonicalStage, rel)
                                val resolved = target.canonicalFile
                                if (resolved.path.startsWith(canonicalStage.path + File.separator)) {
                                    when {
                                        entry.isDirectory -> resolved.mkdirs()
                                        entry.isSymbolicLink -> {
                                            resolved.parentFile?.mkdirs()
                                            resolved.delete()
                                            runCatching {
                                                Files.createSymbolicLink(resolved.toPath(), Paths.get(entry.linkName))
                                            }
                                        }
                                        entry.isFile -> {
                                            resolved.parentFile?.mkdirs()
                                            FileOutputStream(resolved).use { fos ->
                                                while (true) {
                                                    val r = tar.read(buf)
                                                    if (r <= 0) break
                                                    fos.write(buf, 0, r)
                                                }
                                            }
                                            if ((entry.mode and 0b001_001_001) != 0) {
                                                resolved.setExecutable(true, false)
                                            }
                                        }
                                    }
                                    extracted += 1
                                    if (extracted % 250 == 0) {
                                        onState(RootfsInstallState.Extracting(extracted))
                                    }
                                }
                            }
                            entry = tar.nextEntry
                        }
                    }
                }
            }

            // Atomic swap into final rootfsDir
            rootfsDir.deleteRecursively()
            if (!stagingDir.renameTo(rootfsDir)) {
                throw IllegalStateException("Failed to move extracted rootfs into place")
            }
            File(rootfsDir, "etc").mkdirs()
            File(rootfsDir, "root").mkdirs()
            onState(RootfsInstallState.Ready)
        } catch (ce: CancellationException) {
            stagingDir.deleteRecursively()
            onState(RootfsInstallState.Cancelled)
        } catch (t: Throwable) {
            stagingDir.deleteRecursively()
            onState(RootfsInstallState.Failed(t.message ?: "Arch rootfs install failed"))
        } finally {
            tempTar.delete()
        }
    }
}
