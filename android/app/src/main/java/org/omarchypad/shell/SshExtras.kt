package org.omarchypad.shell

import com.jcraft.jsch.ChannelSftp
import com.jcraft.jsch.JSch
import com.jcraft.jsch.Session
import java.io.ByteArrayOutputStream
import java.util.Properties

data class RemoteFileEntry(
    val name: String,
    val path: String,
    val isDirectory: Boolean,
    val sizeBytes: Long,
)

data class PortForwardSpec(
    val localPort: Int,
    val remoteHost: String = "127.0.0.1",
    val remotePort: Int,
)

data class OmarchySyncResult(
    val colorsToml: String?,
    val shellJson: String?,
)

object SftpPathHelper {
    fun join(base: String, child: String): String {
        val cleanBase = if (base == "/") "" else base.trimEnd('/')
        val cleanChild = child.trimStart('/')
        return "$cleanBase/$cleanChild".ifEmpty { "/" }
    }

    fun parent(path: String): String {
        val trimmed = path.trimEnd('/')
        val slash = trimmed.lastIndexOf('/')
        return if (slash <= 0) "/" else trimmed.substring(0, slash)
    }
}

private fun openJschSession(
    target: SshTarget,
    password: String?,
    privateKeyPem: String?,
): Session {
    val jsch = JSch()
    if (!privateKeyPem.isNullOrBlank()) {
        jsch.addIdentity(target.id, privateKeyPem.toByteArray(Charsets.UTF_8), null, null)
    }
    val session = jsch.getSession(target.username, target.hostname, target.port)
    if (!password.isNullOrEmpty()) {
        session.setPassword(password)
    }
    val cfg = Properties().apply {
        put("StrictHostKeyChecking", "no")
        put("PreferredAuthentications", "publickey,keyboard-interactive,password")
    }
    session.setConfig(cfg)
    session.connect(10_000)
    return session
}

/**
 * 1:1 Android counterpart to `App/FilesSFTP.swift` + `App/RemoteFiles.swift`:
 * JSch `ChannelSftp` remote directory browsing and snippet preview.
 */
class FilesSftpClient(
    private val target: SshTarget,
    private val password: String?,
    private val privateKeyPem: String?,
) {
    fun listDirectory(path: String): Pair<String, List<RemoteFileEntry>> {
        val session = openJschSession(target, password, privateKeyPem)
        try {
            val sftp = session.openChannel("sftp") as ChannelSftp
            sftp.connect(10_000)
            try {
                val resolved = if (path == "~" || path.isBlank()) sftp.home else path
                @Suppress("UNCHECKED_CAST")
                val entries = sftp.ls(resolved) as? java.util.Vector<ChannelSftp.LsEntry> ?: return resolved to emptyList()
                val items = entries
                    .filter { it.filename != "." && it.filename != ".." }
                    .map { e ->
                        RemoteFileEntry(
                            name = e.filename,
                            path = SftpPathHelper.join(resolved, e.filename),
                            isDirectory = e.attrs.isDir,
                            sizeBytes = e.attrs.size,
                        )
                    }
                    .sortedWith(compareByDescending<RemoteFileEntry> { it.isDirectory }.thenBy { it.name.lowercase() })
                return resolved to items
            } finally {
                sftp.disconnect()
            }
        } finally {
            session.disconnect()
        }
    }

    fun readPreview(path: String, maxBytes: Int = 8192): String {
        val session = openJschSession(target, password, privateKeyPem)
        try {
            val sftp = session.openChannel("sftp") as ChannelSftp
            sftp.connect(10_000)
            try {
                sftp.get(path).use { stream ->
                    val buf = ByteArray(maxBytes)
                    val n = stream.read(buf)
                    return if (n <= 0) "" else String(buf, 0, n, Charsets.UTF_8)
                }
            } finally {
                sftp.disconnect()
            }
        } finally {
            session.disconnect()
        }
    }
}

/**
 * 1:1 Android counterpart to `App/LoopbackForward.swift`:
 * SSH local port forwarding (`-L localPort:remoteHost:remotePort`).
 */
class LoopbackForwarder(
    private val target: SshTarget,
    private val password: String?,
    private val privateKeyPem: String?,
) : AutoCloseable {
    @Volatile private var session: Session? = null
    private val activeForwards = mutableListOf<PortForwardSpec>()

    fun startForward(spec: PortForwardSpec): Int {
        val sess = session?.takeIf { it.isConnected } ?: openJschSession(target, password, privateKeyPem).also {
            session = it
        }
        val assignedPort = sess.setPortForwardingL(spec.localPort, spec.remoteHost, spec.remotePort)
        activeForwards += spec.copy(localPort = assignedPort)
        return assignedPort
    }

    fun listForwards(): List<PortForwardSpec> = activeForwards.toList()

    override fun close() {
        runCatching { session?.disconnect() }
        session = null
        activeForwards.clear()
    }
}

/**
 * 1:1 Android counterpart to `App/OmarchySync.swift`:
 * Pulls active Omarchy `colors.toml` and `shell.json` from a paired Linux host over SFTP.
 */
object OmarchySyncClient {
    fun pull(target: SshTarget, password: String?, privateKeyPem: String?): OmarchySyncResult {
        val session = openJschSession(target, password, privateKeyPem)
        try {
            val sftp = session.openChannel("sftp") as ChannelSftp
            sftp.connect(10_000)
            try {
                val home = sftp.home
                val colors = runCatching {
                    val out = ByteArrayOutputStream()
                    sftp.get("$home/.config/omarchy/current/theme/colors.toml", out)
                    out.toString(Charsets.UTF_8.name())
                }.getOrNull()
                val shellJson = runCatching {
                    val out = ByteArrayOutputStream()
                    sftp.get("$home/.config/omarchy/shell.json", out)
                    out.toString(Charsets.UTF_8.name())
                }.getOrNull()
                return OmarchySyncResult(colorsToml = colors, shellJson = shellJson)
            } finally {
                sftp.disconnect()
            }
        } finally {
            session.disconnect()
        }
    }
}

/**
 * 1:1 Android counterpart to `App/ProxyJumpTransport.swift`:
 * Opens a multi-hop SSH session through a bastion jump host via JSch local port forwarding.
 */
class ProxyJumpTransport(
    private val jumpTarget: SshTarget,
    private val jumpPassword: String?,
    private val jumpKeyPem: String?,
) : AutoCloseable {
    @Volatile private var jumpSession: Session? = null

    fun connectThroughJump(
        destTarget: SshTarget,
        destPassword: String?,
        destKeyPem: String?,
    ): Session {
        val bastion = openJschSession(jumpTarget, jumpPassword, jumpKeyPem)
        jumpSession = bastion
        val assignedPort = bastion.setPortForwardingL(0, destTarget.hostname, destTarget.port)
        val tunneledTarget = destTarget.copy(hostname = "127.0.0.1", port = assignedPort)
        return openJschSession(tunneledTarget, destPassword, destKeyPem)
    }

    override fun close() {
        runCatching { jumpSession?.disconnect() }
        jumpSession = null
    }
}
