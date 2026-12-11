import SwiftUI
import UIKit

/// Sharp 0px Omarchy overlay card for "1-Tap Localhost" Local Linux on iPad
/// (Kernarium Linux 6.18 UML / UTM / iSH / Andarium over `127.0.0.1` SSH).
struct LocalLinuxSheet: View {
    @ObservedObject var wm: WindowManager
    @StateObject private var prober = LocalLinuxProber()

    @State private var selectedCompanion: LocalLinuxCompanion = .kernarium
    @State private var pairingServer: AgentPairingServer?
    @State private var pairingCode: String = "000000"
    @State private var pairingPort: UInt16 = AgentPairing.defaultPort
    @State private var incomingHost: AgentPairing.ResolvedHost?
    @State private var copiedCommand = false
    @State private var directUsername = "root"
    @State private var statusBanner: String?

    private var theme: Theme { wm.theme }

    private var savedLocalHost: Host? {
        (wm.config.hosts ?? []).first { LocalLinuxCompanion.isLocalhostAddress($0.hostname) }
    }

    private var primaryLive: LocalLinuxProbeResult? {
        prober.liveResults.first
    }

    private var activeSSHPort: UInt16 {
        selectedCompanion.defaultPort
    }

    private var bootstrapCommand: String {
        LocalLinuxCompanion.buildBootstrapCommand(
            companion: selectedCompanion,
            pairingCode: pairingCode,
            pairingPort: pairingPort,
            sshPort: activeSSHPort
        )
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.50)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { dismissSheet() }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 14) {
                header
                liveProbeBar
                companionTabs
                pairingCard
                if let live = primaryLive {
                    directConnectRow(live: live)
                }
                if let statusBanner {
                    Text(statusBanner)
                        .font(StockAppearance.font(size: 11, weight: .medium))
                        .foregroundStyle(Color(theme.accent))
                }
                footerButtons
            }
            .padding(20)
            .frame(maxWidth: 600, alignment: .leading)
            .background(Color(theme.bg))
            .overlay {
                Rectangle().strokeBorder(Color(theme.borderActive), lineWidth: ShellGeometry.borderWidth)
            }
            .padding(.horizontal, 24)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("local-linux-sheet")
        }
        .onAppear {
            if let existing = savedLocalHost {
                directUsername = existing.username
            } else {
                directUsername = selectedCompanion.defaultUser
            }
            prober.scan()
            startPairingServer()
        }
        .onChange(of: selectedCompanion) { _, next in
            if savedLocalHost == nil {
                directUsername = next.defaultUser
            }
            copiedCommand = false
        }
        .onChange(of: prober.results) { _, results in
            if let first = results.first(where: \.reachable) {
                selectedCompanion = first.suggestedCompanion
                if savedLocalHost == nil {
                    directUsername = first.suggestedCompanion.defaultUser
                }
            }
        }
        .onDisappear {
            prober.stop()
            stopPairingServer()
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    NerdIcon(BarGlyph.g(0xF0EC0), size: 13)
                        .foregroundStyle(Color(theme.accent))
                    Text("LOCAL LINUX · 127.0.0.1")
                        .font(StockAppearance.font(size: 10, weight: .bold))
                        .foregroundStyle(Color(theme.accent))
                    if let saved = savedLocalHost {
                        Text("PAIRED · :\(saved.port ?? 22)")
                            .font(StockAppearance.font(size: 10, weight: .bold))
                            .foregroundStyle(Color(theme.bg))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(theme.ok))
                    }
                }
                Text("On-Device Linux Companion")
                    .font(StockAppearance.font(size: 17, weight: .bold))
                    .foregroundStyle(Color(theme.fg))
                Text("Pair OPad with Kernarium, UTM, iSH, or Andarium over localhost SSH to run always-on coding agents directly on iPad.")
                    .font(StockAppearance.font(size: 11, weight: .regular))
                    .foregroundStyle(Color(theme.fgMuted))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button {
                dismissSheet()
            } label: {
                Text("Esc")
                    .font(StockAppearance.font(size: 11, weight: .semibold))
                    .foregroundStyle(Color(theme.fgMuted))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(theme.surface))
                    .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Local Linux sheet")
        }
    }

    // MARK: - Top Live Loopback Probe Status Bar

    private var liveProbeBar: some View {
        HStack(spacing: 10) {
            if let live = primaryLive {
                Circle()
                    .fill(Color(theme.ok))
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text("LIVE on 127.0.0.1:\(String(live.port)) (\(live.bannerSummary))")
                        .font(StockAppearance.font(size: 12, weight: .bold))
                        .foregroundStyle(Color(theme.fg))
                    if prober.liveResults.count > 1 {
                        Text("Also listening: \(prober.liveResults.dropFirst().map { ":\(String($0.port))" }.joined(separator: ", "))")
                            .font(StockAppearance.font(size: 10, weight: .regular))
                            .foregroundStyle(Color(theme.fgMuted))
                    }
                }
                Spacer(minLength: 6)
                Button {
                    if let saved = savedLocalHost, (saved.port ?? 22) == Int(live.port) {
                        connectAndDismiss(saved)
                    } else {
                        connectDirect(port: live.port)
                    }
                } label: {
                    Text("Connect Local Linux")
                        .font(StockAppearance.font(size: 11, weight: .bold))
                        .foregroundStyle(Color(theme.bg))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(theme.ok))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("local-linux-connect-live")
            } else {
                Circle()
                    .fill(prober.scanning ? Color(theme.accent) : Color(theme.fgMuted).opacity(0.6))
                    .frame(width: 8, height: 8)
                Text(prober.scanning
                     ? "Scanning 127.0.0.1 ports 2222, 8022, 2200, 22…"
                     : "No local sshd detected yet on 127.0.0.1")
                    .font(StockAppearance.font(size: 12, weight: .medium))
                    .foregroundStyle(Color(theme.fgMuted))
                Spacer(minLength: 6)
                Button {
                    prober.scan()
                } label: {
                    Text(prober.scanning ? "Scanning…" : "Rescan")
                        .font(StockAppearance.font(size: 11, weight: .semibold))
                        .foregroundStyle(Color(theme.fg))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(theme.bg))
                        .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(prober.scanning)
                .accessibilityIdentifier("local-linux-rescan")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(theme.surface))
        .overlay(Rectangle().strokeBorder(Color(primaryLive != nil ? theme.ok : theme.borderInactive), lineWidth: 1))
    }

    // MARK: - Sharp Omarchy Companion Switcher Tabs

    private var companionTabs: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                ForEach(LocalLinuxCompanion.allCases) { companion in
                    let active = companion == selectedCompanion
                    Button {
                        withAnimation(StockMotion.fadeIn) {
                            selectedCompanion = companion
                        }
                    } label: {
                        VStack(spacing: 2) {
                            Text(companion.title)
                                .font(StockAppearance.font(size: 12, weight: active ? .bold : .medium))
                                .foregroundStyle(active ? Color(theme.bg) : Color(theme.fg))
                            Text(companion.subtitle)
                                .font(StockAppearance.font(size: 9, weight: .regular))
                                .foregroundStyle(active ? Color(theme.bg).opacity(0.85) : Color(theme.fgMuted))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(active ? Color(theme.accent) : Color(theme.surface))
                        .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("local-linux-tab-\(companion.rawValue)")
                }
            }
            .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))

            Text(selectedCompanion.tip)
                .font(StockAppearance.font(size: 11, weight: .regular))
                .foregroundStyle(Color(theme.fgMuted))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Zero-Form Local Pairing Section

    private var pairingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("ZERO-FORM 1-LINE BOOTSTRAP")
                    .font(StockAppearance.font(size: 10, weight: .bold))
                    .foregroundStyle(Color(theme.fgMuted))
                Spacer()
                Text("CODE \(pairingCode) · :\(String(pairingPort))")
                    .font(StockAppearance.font(size: 10, weight: .bold))
                    .foregroundStyle(Color(theme.accent))
            }

            Text("Paste once inside \(selectedCompanion.title) — installs & starts sshd on :\(String(activeSSHPort)), installs OPad's Ed25519 key, and pairs automatically:")
                .font(StockAppearance.font(size: 11, weight: .regular))
                .foregroundStyle(Color(theme.fgMuted))
                .fixedSize(horizontal: false, vertical: true)

            Text(bootstrapCommand)
                .font(StockAppearance.font(size: 11, weight: .medium))
                .foregroundStyle(Color(theme.accent))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color(theme.bg))
                .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))

            if let incoming = incomingHost {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Accept \(incoming.username)@\(incoming.name)?")
                            .font(StockAppearance.font(size: 12, weight: .bold))
                            .foregroundStyle(Color(theme.fg))
                        Text("\(incoming.hostname):\(String(incoming.port)) · Ed25519 key ready")
                            .font(StockAppearance.font(size: 10, weight: .regular))
                            .foregroundStyle(Color(theme.fgMuted))
                    }
                    Spacer()
                    Button {
                        acceptIncomingPairing(incoming)
                    } label: {
                        Text("Accept & Connect")
                            .font(StockAppearance.font(size: 11, weight: .bold))
                            .foregroundStyle(Color(theme.bg))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color(theme.ok))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("local-linux-accept-pairing")

                    Button {
                        incomingHost = nil
                        statusBanner = "Pairing request rejected — still listening on :\(String(pairingPort))."
                    } label: {
                        Text("Reject")
                            .font(StockAppearance.font(size: 11, weight: .semibold))
                            .foregroundStyle(Color(theme.fg))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color(theme.bg))
                            .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                .padding(10)
                .background(Color(theme.bg))
                .overlay(Rectangle().strokeBorder(Color(theme.ok), lineWidth: 1))
            } else {
                HStack(spacing: 10) {
                    Button {
                        UIPasteboard.general.string = bootstrapCommand
                        copiedCommand = true
                        statusBanner = "Copied bootstrap command — paste inside \(selectedCompanion.title)!"
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: copiedCommand ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 11, weight: .semibold))
                            Text(copiedCommand ? "Copied Command" : "Copy Command")
                                .font(StockAppearance.font(size: 11, weight: .bold))
                        }
                        .foregroundStyle(Color(theme.bg))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color(theme.accent))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("local-linux-copy-command")

                    Text("Waiting for \(selectedCompanion.title) on \(selectedCompanion.pairingHostFromGuest):\(String(pairingPort))…")
                        .font(StockAppearance.font(size: 11, weight: .regular))
                        .foregroundStyle(Color(theme.fgMuted))
                        .lineLimit(1)
                }
            }
        }
        .padding(12)
        .background(Color(theme.surface))
        .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))
    }

    // MARK: - Direct 1-Tap Connect Fallback (When Local sshd Already Running)

    private func directConnectRow(live: LocalLinuxProbeResult) -> some View {
        HStack(spacing: 8) {
            Text("DIRECT CONNECT")
                .font(StockAppearance.font(size: 10, weight: .bold))
                .foregroundStyle(Color(theme.fgMuted))
            TextField("username", text: $directUsername)
                .font(StockAppearance.font(size: 12, weight: .regular))
                .foregroundStyle(Color(theme.fg))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .frame(width: 110)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color(theme.surface))
                .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))
            Text("@127.0.0.1:\(String(live.port))")
                .font(StockAppearance.font(size: 11, weight: .medium))
                .foregroundStyle(Color(theme.fgMuted))
            Spacer()
            Button {
                connectDirect(port: live.port)
            } label: {
                Text("Connect 127.0.0.1:\(String(live.port))")
                    .font(StockAppearance.font(size: 11, weight: .semibold))
                    .foregroundStyle(Color(theme.fg))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(theme.surface))
                    .overlay(Rectangle().strokeBorder(Color(theme.borderActive), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("local-linux-direct-connect")
        }
    }

    // MARK: - Footer

    private var footerButtons: some View {
        HStack(spacing: 10) {
            if let saved = savedLocalHost {
                Button {
                    connectAndDismiss(saved)
                } label: {
                    Text("Open \(saved.name) (:\(saved.port ?? 22))")
                        .font(StockAppearance.font(size: 11, weight: .bold))
                        .foregroundStyle(Color(theme.bg))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color(theme.accent))
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Button {
                dismissSheet()
            } label: {
                Text("Done")
                    .font(StockAppearance.font(size: 11, weight: .semibold))
                    .foregroundStyle(Color(theme.fg))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color(theme.surface))
                    .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("local-linux-done")
        }
    }

    // MARK: - Actions & Pairing Server Lifecycle

    private func startPairingServer() {
        stopPairingServer()
        let server = AgentPairingServer()
        pairingCode = server.session.code
        pairingPort = server.session.listenPort
        server.onPortReady = { port in
            pairingPort = port
        }
        server.onRequest = { resolved in
            incomingHost = resolved
            statusBanner = nil
        }
        server.onTimeout = {
            statusBanner = "Pairing window timed out — reopen or tap Rescan to start a fresh code."
        }
        server.start()
        pairingServer = server
    }

    private func stopPairingServer() {
        pairingServer?.stop()
        pairingServer = nil
    }

    private func acceptIncomingPairing(_ resolved: AgentPairing.ResolvedHost) {
        let host = LocalLinuxCompanion.makeLocalHost(
            username: resolved.username,
            port: UInt16(max(1, min(65535, resolved.port))),
            name: resolved.name
        )
        do {
            if let server = pairingServer {
                try server.storeKey(for: host)
            }
            saveHost(host)
            stopPairingServer()
            connectAndDismiss(host)
        } catch {
            statusBanner = "Could not save Local Linux key: \(error.localizedDescription)"
        }
    }

    private func connectDirect(port: UInt16) {
        let host = LocalLinuxCompanion.makeLocalHost(
            username: directUsername,
            port: port,
            name: primaryLive?.suggestedName ?? "Local Linux"
        )
        saveHost(host)
        connectAndDismiss(host)
    }

    private func saveHost(_ host: Host) {
        var hosts = wm.config.hosts ?? []
        hosts.removeAll { $0.id == host.id }
        hosts.insert(host, at: 0)
        wm.config.hosts = hosts
        try? wm.saveConfig()
    }

    private func connectAndDismiss(_ host: Host) {
        wm.dismiss()
        wm.open(.terminal, host.id)
    }

    private func dismissSheet() {
        stopPairingServer()
        wm.dismiss()
    }
}
