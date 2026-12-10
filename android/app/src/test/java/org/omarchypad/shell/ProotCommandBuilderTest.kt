package org.omarchypad.shell

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class ProotCommandBuilderTest {
    @Test
    fun buildsExactProotArgsBindsAndEnvironment() {
        val base = File("/data/user/0/org.omarchypad.shell")
        val nativeDir = File("/data/app/org.omarchypad.shell/lib/arm64")
        val rootfs = File(base, "files/arch-rootfs")
        val tmpDir = File(base, "files/proot-tmp")
        val resolv = File(base, "files/resolv.conf")
        val notes = File(base, "files/Notes")

        val spec = ProotCommandBuilder.build(
            nativeLibraryDir = nativeDir,
            rootfsDir = rootfs,
            tmpDir = tmpDir,
            resolvConfFile = resolv,
            extraBinds = listOf(notes to "/root/Notes"),
            guestCommand = listOf("/bin/bash", "-i"),
            cols = 120,
            rows = 40,
        )

        assertEquals(File(nativeDir, "libproot.so").absolutePath, spec.command[0])
        assertTrue(spec.command.contains("-0"))
        assertTrue(spec.command.contains("--link2symlink"))
        assertTrue(spec.command.contains("--kill-on-exit"))
        assertTrue(spec.command.contains(rootfs.absolutePath))
        assertTrue(spec.command.contains("/dev"))
        assertTrue(spec.command.contains("/proc"))
        assertTrue(spec.command.contains("/sys"))
        assertTrue(spec.command.contains("${tmpDir.absolutePath}:/tmp"))
        assertTrue(spec.command.contains("${resolv.absolutePath}:/etc/resolv.conf"))
        assertTrue(spec.command.contains("${notes.absolutePath}:/root/Notes"))
        assertEquals(listOf("/bin/bash", "-i"), spec.command.takeLast(2))

        assertEquals(File(nativeDir, "libproot-loader.so").absolutePath, spec.environment["PROOT_LOADER"])
        assertEquals(tmpDir.absolutePath, spec.environment["PROOT_TMP_DIR"])
        assertEquals(nativeDir.absolutePath, spec.environment["LD_LIBRARY_PATH"])
        assertEquals("xterm-256color", spec.environment["TERM"])
        assertEquals("truecolor", spec.environment["COLORTERM"])
        assertEquals("120", spec.environment["COLUMNS"])
        assertEquals("40", spec.environment["LINES"])
    }

    @Test
    fun validatesRootfsPathAndRejectsTraversal() {
        val base = File("/tmp/opad-test-base")
        assertTrue(ProotCommandBuilder.validateRootfsPath(File(base, "arch-rootfs"), base))
        assertFalse(ProotCommandBuilder.validateRootfsPath(File("/tmp/opad-test-base/../etc"), base))
        assertFalse(ProotCommandBuilder.validateRootfsPath(File("/etc/passwd"), base))
        assertFalse(ProotCommandBuilder.validateRootfsPath(File(""), base))

        assertTrue(RootfsInstaller.isSafeArchiveEntryPath("./usr/bin/bash"))
        assertFalse(RootfsInstaller.isSafeArchiveEntryPath("../etc/shadow"))
        assertFalse(RootfsInstaller.isSafeArchiveEntryPath("usr/../../outside"))
    }
}
