import Foundation
import NIOCore
import NIOPosix
import NIOSSH
import Citadel

struct TerminalDestination {
    let url: URL
    let remotePort: Int?
    init?(_ raw: String) {
        let bare = raw.hasPrefix("localhost:") || raw.hasPrefix("127.0.0.1:")
        guard let parts = URLComponents(string: bare ? "http://" + raw : raw),
              ["http","https"].contains(parts.scheme?.lowercased() ?? ""), let host = parts.host,
              !host.isEmpty, parts.user == nil, parts.password == nil, let url = parts.url else { return nil }
        let local = ["localhost","127.0.0.1","[::1]","::1","0.0.0.0"].contains(host.lowercased())
        if let port = parts.port, !(1...65535).contains(port) { return nil }
        self.url = url
        remotePort = local ? parts.port ?? (parts.scheme == "https" ? 443 : 80) : nil
    }
    func forwarded(to port: Int) -> URL? {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.host = "127.0.0.1"; parts?.port = port
        return parts?.url
    }
}

private final class Relay: ChannelInboundHandler, Sendable {
    typealias InboundIn = ByteBuffer
    let peer: Channel
    init(to peer: Channel) { self.peer = peer }
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        peer.writeAndFlush(unwrapInboundIn(data)).whenFailure { _ in self.peer.close(promise: nil) }
    }
    func channelWritabilityChanged(context: ChannelHandlerContext) {
        peer.setOption(ChannelOptions.autoRead, value: context.channel.isWritable).whenFailure { _ in self.peer.close(promise: nil) }
        context.fireChannelWritabilityChanged()
    }
    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event as? ChannelEvent == .inputClosed { peer.close(mode: .output, promise: nil) }
        else { context.fireUserInboundEventTriggered(event) }
    }
    func channelInactive(context: ChannelHandlerContext) { peer.close(promise: nil); context.fireChannelInactive() }
    func errorCaught(context: ChannelHandlerContext, error: Error) { context.close(promise: nil) }
}

// The event loop owns both ends of every connection and the child socket collection.
final class LoopbackForward: @unchecked Sendable {
    private var children: [ObjectIdentifier: Channel] = [:]
    private var listener: Channel?
    private var closed = false
    private let ssh: SSHClient
    let remotePort: Int
    private(set) var localPort = 0
    init(ssh: SSHClient, port: Int) { self.ssh = ssh; remotePort = port }
    func start() async throws {
        guard (1...65535).contains(remotePort) else { throw RemoteFiles.Failure("Invalid port") }
        let loop = ssh.eventLoop
        let server = ServerBootstrap(group: loop)
            .childChannelOption(ChannelOptions.autoRead, value: false)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { [self] local in
                guard !closed, let address = local.remoteAddress else { return local.close() }
                children[ObjectIdentifier(local)] = local
                local.closeFuture.whenComplete { _ in self.children.removeValue(forKey: ObjectIdentifier(local)) }
                Task {
                    do {
                        let remote = try await self.ssh.createDirectTCPIPChannel(using: .init(targetHost: "127.0.0.1", targetPort: self.remotePort, originatorAddress: address)) { remote in
                            remote.pipeline.addHandler(Relay(to: local))
                        }
                        try await loop.flatSubmit {
                            guard local.isActive, !self.closed else { return remote.close() }
                            return local.pipeline.addHandler(Relay(to: remote)).flatMap { local.setOption(ChannelOptions.autoRead, value: true) }
                        }.get()
                    } catch { try? await local.close() }
                }
                return loop.makeSucceededVoidFuture()
            }
        let socket: Channel
        do { socket = try await server.bind(host: "127.0.0.1", port: remotePort).get() }
        catch { socket = try await server.bind(host: "127.0.0.1", port: 0).get() }
        try await loop.submit {
            guard !self.closed, let port = socket.localAddress?.port else { socket.close(promise: nil); throw CancellationError() }
            self.listener = socket; self.localPort = port
        }.get()
    }
    func close() {
        ssh.eventLoop.execute {
            self.closed = true
            self.listener?.close(promise: nil); self.listener = nil
            for socket in self.children.values { socket.close(promise: nil) }
        }
    }
}
