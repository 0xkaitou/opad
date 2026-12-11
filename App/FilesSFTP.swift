import Foundation
import Citadel
import NIOCore

/// A configured host's files over SFTP. It reuses a terminal's live connection to the host when there is one, so a
/// host the user already signed in to opens at once. Nothing runs in the background: each call is one request.
@MainActor final class SFTPFilesBackend: FilesBackend {
    nonisolated let backendID: String
    let host: Host
    private weak var wm: WindowManager?
    private var ownedSSH: SSHClient?
    private var sftp: SFTPClient?
    /// The login folder, where the host opens.
    private(set) var home: String?

    /// True when this SFTP backend (or a live Terminal session on the same host) is actively connected.
    var isConnected: Bool {
        if let sftp, sftp.isActive { return true }
        if let ownedSSH, ownedSSH.isConnected { return true }
        if let wm {
            for space in [wm.remote, wm.displays?.peer(of: wm)?.remote].compactMap({ $0 }) {
                if space.sessions.values.contains(where: { $0.host?.id == host.id && $0.connected }) {
                    return true
                }
            }
        }
        return false
    }

    init(host: Host, wm: WindowManager) {
        self.host = host
        self.wm = wm
        backendID = "sftp:" + host.id
    }

    private func client() async throws -> SFTPClient {
        if let sftp, sftp.isActive { return sftp }
        sftp = nil
        let ssh = try await sshClient()
        let opened = try await ssh.openSFTP()
        sftp = opened
        return opened
    }

    func sshClient() async throws -> SSHClient {
        if let wm {
            for space in [wm.remote, wm.displays?.peer(of: wm)?.remote].compactMap({ $0 }) {
                if let live = space.sessions.values.first(where: { $0.host?.id == host.id && $0.connected }), let ssh = live.sshClient {
                    return ssh
                }
            }
        }
        if let ownedSSH, ownedSSH.isConnected { return ownedSSH }
        let auth = try RemoteDisplaySession.authentication(for: host)
        var untrusted = false
        let validator = TrustCheck(host: host) { _, _ in untrusted = true }
        try await SSHPreflight.connect(host: host.hostname, port: host.port ?? 22)
        do {
            let ssh = try await SSHClient.connect(host: host.hostname, port: host.port ?? 22, authenticationMethod: auth,
                                                  hostKeyValidator: .custom(validator), reconnect: .never, group: .singleton,
                                                  connectTimeout: .seconds(20))
            ownedSSH = ssh
            return ssh
        } catch {
            if untrusted { throw FilesError.unsupported("Verify the SSH host key for \(host.name) in a terminal tile first") }
            throw error
        }
    }

    /// The folder the host opens in (the login's home).
    func connect() async throws -> String {
        if let home { return home }
        let resolved = FilePath.normalized(try await client().getRealPath(atPath: "."))
        home = resolved
        return resolved
    }

    func close() {
        let sftp = sftp, owned = ownedSSH
        self.sftp = nil; ownedSSH = nil
        Task { try? await sftp?.close(); try? await owned?.close() }
    }

    private static func isDirectory(_ a: SFTPFileAttributes) -> Bool { (a.permissions ?? 0) & 0o170000 == 0o040000 }
    private static func isLink(_ a: SFTPFileAttributes) -> Bool { (a.permissions ?? 0) & 0o170000 == 0o120000 }

    private func attributes(_ path: String) async throws -> SFTPFileAttributes? {
        try? await client().getAttributes(at: path)
    }

    func list(_ path: String, hidden: Bool) async throws -> [FileItem] {
        let sftp = try await client()
        var out: [FileItem] = []
        for name in try await sftp.listDirectory(atPath: path) {
            for c in name.components where c.filename != "." && c.filename != ".." {
                if !hidden, c.filename.hasPrefix(".") { continue }
                let full = FilePath.join(path, c.filename)
                var attrs = c.attributes
                // A link to a folder browses like a folder.
                if Self.isLink(attrs), let target = try? await sftp.getAttributes(at: full) { attrs = target }
                let dir = Self.isDirectory(attrs)
                out.append(FileItem(path: full, name: c.filename, isDirectory: dir, size: dir ? nil : attrs.size.map { Int64($0) },
                                    modified: attrs.accessModificationTime?.modificationTime))
            }
        }
        return FileItem.sorted(out)
    }

    func exists(_ path: String) async -> Bool { (try? await attributes(path)).flatMap { $0 } != nil }

    func makeFolder(_ path: String) async throws {
        guard await !exists(path) else { throw FilesError.exists(FilePath.name(path)) }
        try await client().createDirectory(atPath: path)
    }

    func moveItem(_ path: String, to: String) async throws {
        if path.lowercased() != to.lowercased(), await exists(to) { throw FilesError.exists(FilePath.name(to)) }
        try await client().rename(at: path, to: to)
    }

    /// SFTP has no server-side copy: the item comes down and goes back up.
    func copyItem(_ path: String, to: String) async throws {
        guard await !exists(to) else { throw FilesError.exists(FilePath.name(to)) }
        let local = try await exportItem(path)
        defer { if local.temporary { try? FileManager.default.removeItem(at: local.url) } }
        try await importItem(local.url, to: to)
    }

    func removeItem(_ path: String) async throws {
        let sftp = try await client()
        guard let attrs = try? await sftp.getAttributes(at: path) else { throw FilesError.notFound(FilePath.name(path)) }
        if Self.isDirectory(attrs) {
            for item in try await list(path, hidden: true) { try await removeItem(item.path) }
            try await sftp.rmdir(at: path)
        } else {
            try await sftp.remove(at: path)
        }
    }

    func exportItem(_ path: String) async throws -> (url: URL, temporary: Bool) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("files-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(FilePath.name(path))
        do { try await download(path, to: url) } catch { try? FileManager.default.removeItem(at: folder); throw error }
        return (url, true)
    }

    private func download(_ path: String, to url: URL) async throws {
        let sftp = try await client()
        let attrs = try await sftp.getAttributes(at: path)
        if Self.isDirectory(attrs) {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            for item in try await list(path, hidden: true) { try await download(item.path, to: url.appendingPathComponent(item.name)) }
            return
        }
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let out = try FileHandle(forWritingTo: url)
        defer { try? out.close() }
        try await sftp.withFile(filePath: path, flags: .read) { file in
            var offset: UInt64 = 0
            while true {
                try Task.checkCancellation()
                let chunk = try await file.read(from: offset, length: 64 * 1024)
                guard chunk.readableBytes > 0 else { break }
                try out.write(contentsOf: Data(chunk.readableBytesView))
                offset += UInt64(chunk.readableBytes)
            }
        }
    }

    func importItem(_ url: URL, to path: String) async throws {
        guard await !exists(path) else { throw FilesError.exists(FilePath.name(path)) }
        try await upload(url, to: path)
    }

    private func upload(_ url: URL, to path: String) async throws {
        let sftp = try await client()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { throw FilesError.notFound(url.lastPathComponent) }
        if isDir.boolValue {
            try await sftp.createDirectory(atPath: path)
            for name in try FileManager.default.contentsOfDirectory(atPath: url.path) {
                try await upload(url.appendingPathComponent(name), to: FilePath.join(path, name))
            }
            return
        }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        // Exclusive creation: an item that appeared since the check is never overwritten.
        let file = try await sftp.openFile(filePath: path, flags: [.write, .create, .forceCreate])
        do {
            var offset: UInt64 = 0
            while let data = try input.read(upToCount: 64 * 1024), !data.isEmpty {
                try Task.checkCancellation()
                try await file.write(ByteBuffer(bytes: data), at: offset)
                offset += UInt64(data.count)
            }
            try await file.close()
        } catch {
            try? await file.close()
            try? await sftp.remove(at: path)
            throw error
        }
    }

    func read(_ path: String, limit: Int) async throws -> Data {
        try await client().withFile(filePath: path, flags: .read) { file in
            var result = Data()
            while result.count < limit {
                try Task.checkCancellation()
                let chunk = try await file.read(from: UInt64(result.count), length: UInt32(min(64 * 1024, limit - result.count)))
                guard chunk.readableBytes > 0 else { break }
                result.append(contentsOf: chunk.readableBytesView)
            }
            return result
        }
    }
}
