import Foundation
import NIOCore
import NIOPosix
import NIOSSH
import Citadel

/// Establishes one or more SSH `ProxyJump` hops via Citadel `directTCPIP` channels,
/// exposing an ephemeral single-use `127.0.0.1` loopback endpoint for the target SSH session.
/// Every hop validates and pins its SSH host key via `TrustCheck` and reports the failing hop on error.
final class ProxyJumpChain: @unchecked Sendable {
    struct HopError: LocalizedError {
        let hopLabel: String
        let underlying: Error
        var errorDescription: String? {
            "ProxyJump hop \(hopLabel): \(underlying.localizedDescription)"
        }
    }

    private var clients: [SSHClient] = []
    private var listeners: [Channel] = []
    private var relays: [Channel] = []
    private let lock = NSLock()

    let localHost = "127.0.0.1"
    private(set) var localPort: Int = 0

    static func open(
        hops: [SSHProxyJumpHop],
        targetHost: String,
        targetPort: Int,
        authenticate: @MainActor (Host) throws -> SSHAuthenticationMethod,
        trustCheck: @MainActor (Host) -> TrustCheck,
        preflight: @MainActor (String, Int) async throws -> Void
    ) async throws -> ProxyJumpChain {
        guard !hops.isEmpty else {
            throw RemoteFiles.Failure("ProxyJump specification is empty")
        }
        let chain = ProxyJumpChain()
        do {
            var previousClient: SSHClient?
            for (index, hop) in hops.enumerated() {
                let hopHost = hop.matchedHost ?? Host(
                    name: hop.label,
                    hostname: hop.hostname,
                    username: hop.username,
                    port: hop.port
                )
                let auth: SSHAuthenticationMethod
                let validator: TrustCheck
                do {
                    auth = try await MainActor.run { try authenticate(hopHost) }
                    validator = await MainActor.run { trustCheck(hopHost) }
                } catch {
                    throw HopError(hopLabel: hop.label, underlying: error)
                }

                let client: SSHClient
                do {
                    if let bastion = previousClient {
                        let port = try await chain.bindSingleUseForward(
                            through: bastion,
                            toHost: hop.hostname,
                            toPort: hop.port
                        )
                        client = try await SSHClient.connect(
                            host: chain.localHost,
                            port: port,
                            authenticationMethod: auth,
                            hostKeyValidator: .custom(validator),
                            reconnect: .never,
                            group: .singleton,
                            connectTimeout: .seconds(20)
                        )
                    } else {
                        try await preflight(hop.hostname, hop.port)
                        client = try await SSHClient.connect(
                            host: hop.hostname,
                            port: hop.port,
                            authenticationMethod: auth,
                            hostKeyValidator: .custom(validator),
                            reconnect: .never,
                            group: .singleton,
                            connectTimeout: .seconds(20)
                        )
                    }
                } catch {
                    throw HopError(hopLabel: hop.label, underlying: error)
                }

                chain.appendClient(client)
                previousClient = client

                if index == hops.count - 1 {
                    chain.localPort = try await chain.bindSingleUseForward(
                        through: client,
                        toHost: targetHost,
                        toPort: targetPort
                    )
                }
            }
            return chain
        } catch {
            await chain.close()
            throw error
        }
    }

    private func appendClient(_ client: SSHClient) {
        lock.withLock { clients.append(client) }
    }

    private func recordListener(_ channel: Channel) {
        lock.withLock { listeners.append(channel) }
    }

    private func recordRelay(_ channel: Channel) {
        lock.withLock { relays.append(channel) }
    }

    private func bindSingleUseForward(
        through bastion: SSHClient,
        toHost targetHost: String,
        toPort targetPort: Int
    ) async throws -> Int {
        guard (1...65535).contains(targetPort) else {
            throw RemoteFiles.Failure("Invalid target port")
        }
        let loop = bastion.eventLoop
        var accepted = false
        var listenerRef: Channel?

        let server = ServerBootstrap(group: loop)
            .childChannelOption(ChannelOptions.autoRead, value: false)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { [weak self] local in
                guard let self, !accepted, let originator = local.remoteAddress else {
                    return local.close()
                }
                accepted = true
                listenerRef?.close(promise: nil)
                self.recordRelay(local)
                Task {
                    do {
                        let remote = try await bastion.createDirectTCPIPChannel(
                            using: .init(
                                targetHost: targetHost,
                                targetPort: targetPort,
                                originatorAddress: originator
                            )
                        ) { remote in
                            remote.pipeline.addHandler(JumpRelayHandler(to: local))
                        }
                        self.recordRelay(remote)
                        try await loop.flatSubmit {
                            guard local.isActive else { return remote.close() }
                            return local.pipeline.addHandler(JumpRelayHandler(to: remote)).flatMap {
                                local.setOption(ChannelOptions.autoRead, value: true)
                            }
                        }.get()
                    } catch {
                        try? await local.close()
                    }
                }
                return loop.makeSucceededVoidFuture()
            }

        let socket = try await server.bind(host: localHost, port: 0).get()
        listenerRef = socket
        recordListener(socket)
        guard let boundPort = socket.localAddress?.port else {
            try? await socket.close()
            throw RemoteFiles.Failure("Could not bind ProxyJump loopback port")
        }
        return boundPort
    }

    func close() async {
        let (listenersCopy, relaysCopy, clientsCopy) = lock.withLock { () -> ([Channel], [Channel], [SSHClient]) in
            let snap = (listeners, relays, clients)
            listeners.removeAll()
            relays.removeAll()
            clients.removeAll()
            return snap
        }
        for listener in listenersCopy { try? await listener.close() }
        for relay in relaysCopy { try? await relay.close() }
        for client in clientsCopy.reversed() { try? await client.close() }
    }
}

private final class JumpRelayHandler: ChannelInboundHandler, Sendable {
    typealias InboundIn = ByteBuffer
    let peer: Channel
    init(to peer: Channel) { self.peer = peer }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        peer.writeAndFlush(unwrapInboundIn(data)).whenFailure { _ in self.peer.close(promise: nil) }
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        peer.setOption(ChannelOptions.autoRead, value: context.channel.isWritable)
            .whenFailure { _ in self.peer.close(promise: nil) }
        context.fireChannelWritabilityChanged()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event as? ChannelEvent == .inputClosed {
            peer.close(mode: .output, promise: nil)
        } else {
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        peer.close(promise: nil)
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        context.close(promise: nil)
    }
}
