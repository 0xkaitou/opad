import SwiftUI
import UIKit
import AVKit

/// Native 120 Hz direct-UDP game/desktop streaming tile (`opad-stream` / OPS1).
/// Sharp 0px Omarchy geometry, full-bleed `AVSampleBufferDisplayLayer`, toggleable telemetry HUD,
/// clean missing-host-binary install prompt, and direct UDP connect / benchmark panel.
struct GameStreamTile: View {
    @ObservedObject var wm: WindowManager
    let tile: Tile
    let focused: Bool
    @ObservedObject var session: GameStreamSession

    @State private var lastBounds: CGSize = CGSize(width: 1280, height: 800)
    @State private var directAddress: String = ""
    @State private var directPortText: String = "\(OPS1.defaultPort)"
    @State private var selectedHostID: String = ""
    @State private var directFPS: Int = 120
    @State private var directBitrate: Int = GameStreamBitrate.stored()
    @State private var directResolution: GameStreamResolution = GameStreamResolution.stored()
    @State private var directTestPattern: Bool = false
    @State private var copiedInstall: Bool = false
    @State private var didAutoStart: Bool = false

    init(wm: WindowManager, tile: Tile, focused: Bool) {
        self.wm = wm
        self.tile = tile
        self.focused = focused
        self._session = ObservedObject(wrappedValue: wm.gameStream.session(for: tile))
    }

    private var theme: Theme { wm.theme }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topTrailing) {
                Color.black

                switch session.phase {
                case .streaming:
                    GameStreamVideoView(
                        displayLayer: session.displayLayer,
                        onFocus: { wm.focusTile(tile.id) },
                        onMouseAbs: { x, y, buttons in
                            session.sendMouseAbs(xNorm: x, yNorm: y, buttons: buttons)
                        },
                        onMouseRel: { dx, dy, wheel, buttons in
                            session.sendMouseRel(dx: dx, dy: dy, wheel: wheel, buttons: buttons)
                        }
                    )
                    .accessibilityIdentifier("game-stream-surface")

                    if !session.stats.hasVideoFrame {
                        waitingForKeyframesOverlay
                    }

                    hudOverlay(size: geo.size)

                case .connecting(let detail):
                    statusCard(
                        title: session.request.name,
                        subtitle: detail,
                        accent: theme.accent,
                        showProgress: true,
                        actions: [
                            ("Cancel", { session.stop() })
                        ]
                    )

                case .hostBinaryMissing(let hostName):
                    missingBinaryCard(hostName: hostName, size: geo.size)

                case .error(let message):
                    statusCard(
                        title: "Stream disconnected",
                        subtitle: message,
                        accent: theme.err,
                        showProgress: false,
                        actions: [
                            ("Retry", { session.start(using: wm, viewportSize: lastBounds) }),
                            ("Direct UDP", { session.stop() })
                        ]
                    )

                case .idle:
                    launcherCard(size: geo.size)
                }
            }
            .onAppear {
                lastBounds = geo.size
                seedDirectFields()
                if !didAutoStart {
                    didAutoStart = true
                    if session.request.directHost != nil || session.request.preset != .custom || session.request.testPattern {
                        session.start(using: wm, viewportSize: geo.size)
                    }
                }
                publishContext()
            }
            .onChange(of: geo.size) { _, newSize in
                lastBounds = newSize
            }
            .onChange(of: session.phase) { _, _ in
                publishContext()
            }
        }
    }

    // MARK: - HUD Pill (Top-Right)

    @ViewBuilder
    private func hudOverlay(size: CGSize) -> some View {
        if session.showHUD {
            HStack(spacing: 8) {
                Circle()
                    .fill(session.stats.hasVideoFrame ? Color(theme.ok) : Color(theme.accent))
                    .frame(width: 6, height: 6)

                Text(session.stats.hudSummary)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color(theme.fg))
                    .lineLimit(1)

                if session.connectedGamepads > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "gamecontroller.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text("\(session.connectedGamepads)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                    }
                    .foregroundStyle(Color(theme.accent))
                }

                Rectangle()
                    .fill(Color(theme.borderInactive).opacity(0.6))
                    .frame(width: 1, height: 12)

                Button {
                    session.cycleBitrate(using: wm, viewportSize: size)
                } label: {
                    Text(GameStreamBitrate.label(for: session.request.bitrateMbps))
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color(theme.accent))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color(theme.surface))
                        .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cycle stream bitrate")
                .accessibilityIdentifier("game-stream-bitrate-toggle")

                Button {
                    session.toggleResolution(using: wm, viewportSize: size)
                } label: {
                    Text((session.request.resolution ?? GameStreamResolution.stored()).label)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color(theme.fg))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color(theme.surface))
                        .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Toggle stream resolution")
                .accessibilityIdentifier("game-stream-resolution-toggle")

                hudIconButton(
                    systemName: session.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    label: session.isMuted ? "Unmute" : "Mute",
                    active: !session.isMuted && session.stats.audioPacketsReceived > 0,
                    tint: session.isMuted ? Color(theme.fgMuted) : (session.stats.audioPacketsReceived > 0 ? Color(theme.ok) : Color(theme.fg))
                ) {
                    session.toggleMute()
                }

                GameStreamAudioRoutePicker(tint: theme.fg, activeTint: theme.accent)
                    .frame(width: 18, height: 18)
                    .accessibilityLabel("Audio Output")
                    .accessibilityIdentifier("game-stream-audio-route-picker")

                hudIconButton(
                    systemName: wm.desk.spaces[wm.desk.active].fullscreen == true
                        ? "arrow.down.right.and.arrow.up.left"
                        : "arrow.up.left.and.arrow.down.right",
                    label: "Fullscreen"
                ) {
                    wm.focusTile(tile.id)
                    wm.run("fullscreen")
                }

                hudIconButton(systemName: "arrow.clockwise", label: "Reconnect") {
                    session.start(using: wm, viewportSize: size)
                }

                hudIconButton(systemName: "stop.fill", label: "Stop", tint: Color(theme.err)) {
                    session.stop()
                }

                hudIconButton(systemName: "eye.slash", label: "Hide HUD") {
                    withAnimation(StockMotion.fadeOut) {
                        session.showHUD = false
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(theme.bg).opacity(0.86))
            .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))
            .padding(10)
            .accessibilityIdentifier("game-stream-hud")
        } else {
            Button {
                withAnimation(StockMotion.fadeIn) {
                    session.showHUD = true
                }
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(session.stats.hasVideoFrame ? Color(theme.ok) : Color(theme.accent))
                        .frame(width: 6, height: 6)
                    Image(systemName: "eye")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(theme.fgMuted))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .background(Color(theme.bg).opacity(0.65))
                .overlay(Rectangle().strokeBorder(Color(theme.borderInactive).opacity(0.7), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .padding(10)
            .accessibilityIdentifier("game-stream-hud-restore")
        }
    }

    private func hudIconButton(
        systemName: String,
        label: String,
        active: Bool = false,
        tint: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint ?? (active ? Color(theme.accent) : Color(theme.fg)))
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var waitingForKeyframesOverlay: some View {
        VStack(spacing: 8) {
            Text("Waiting for video keyframes from \(session.hostName)…")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color(theme.fg))
            Text("OPS1 UDP · \(session.request.codec.badge) · \(session.request.fps) Hz")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color(theme.fgMuted))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(theme.bg).opacity(0.85))
        .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }

    // MARK: - Missing `opad-stream` Binary Card

    private func missingBinaryCard(hostName: String, size: CGSize) -> some View {
        ZStack {
            Color(theme.bg)
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    NerdIcon(BarGlyph.g(0xF0EB5), size: 16)
                        .foregroundStyle(Color(theme.accent))
                    Text("opad-stream-host not installed on \(hostName)")
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color(theme.fg))
                }

                Text("Install the MIT-licensed Linux host encoder on \(hostName) to stream Steam, Heroic, or your desktop at 120 Hz over direct UDP:")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Color(theme.fgMuted))
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 6) {
                    Text(GameStreamLaunch.installCommand)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color(theme.accent))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10)
                .background(Color(theme.surface))
                .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))

                HStack(spacing: 10) {
                    actionButton(copiedInstall ? "Copied!" : "Copy Install Command", primary: true) {
                        UIPasteboard.general.string = GameStreamLaunch.installCommand
                        copiedInstall = true
                    }
                    actionButton("Retry Launch", primary: false) {
                        session.start(using: wm, viewportSize: size)
                    }
                    actionButton("Direct UDP", primary: false) {
                        session.stop()
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: min(560, max(300, size.width - 32)), alignment: .leading)
            .background(Color(theme.bg))
            .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Launcher & Direct UDP Connect Card

    private func launcherCard(size: CGSize) -> some View {
        let hosts = wm.config.hosts ?? []
        return ZStack {
            Color(theme.bg)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 8) {
                        NerdIcon(BarGlyph.g(0xF0EB5), size: 16)
                            .foregroundStyle(Color(theme.accent))
                        Text("OPad Game Stream · 120 Hz Direct UDP")
                            .font(.system(size: 14, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color(theme.fg))
                    }

                    if !hosts.isEmpty {
                        let chosenHost = hosts.first(where: { $0.id == selectedHostID }) ?? hosts.first!
                        VStack(alignment: .leading, spacing: 8) {
                            if hosts.count > 1 {
                                Text("SELECT HOST")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(Color(theme.fgMuted))
                                HStack(spacing: 8) {
                                    ForEach(hosts) { h in
                                        actionButton(h.name, primary: h.id == chosenHost.id) {
                                            selectedHostID = h.id
                                            directAddress = h.hostname
                                        }
                                    }
                                }
                            }

                            Text("LAUNCH ON \(chosenHost.name.uppercased())")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(Color(theme.fgMuted))

                            HStack(spacing: 8) {
                                presetButton("Steam", glyph: 0xF04D3) {
                                    session.launchPreset(.steam, onHost: chosenHost.id, using: wm, viewportSize: size)
                                }
                                presetButton("Heroic", glyph: 0xF04E5) {
                                    session.launchPreset(.heroic, onHost: chosenHost.id, using: wm, viewportSize: size)
                                }
                                presetButton("Desktop", glyph: 0xF0379) {
                                    session.launchPreset(.desktop, onHost: chosenHost.id, using: wm, viewportSize: size)
                                }
                                presetButton("Test Pattern", glyph: 0xF0EB5) {
                                    session.launchPreset(.testPattern, onHost: chosenHost.id, using: wm, viewportSize: size)
                                }
                            }
                        }
                    } else {
                        Text("No SSH host paired yet — pair a Linux host in /setup or connect directly to a running opad-stream UDP endpoint below.")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Color(theme.fgMuted))
                    }

                    Rectangle()
                        .fill(Color(theme.borderInactive).opacity(0.6))
                        .frame(height: 1)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("DIRECT UDP CONNECT (OPS1)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color(theme.fgMuted))

                        HStack(spacing: 8) {
                            TextField("Host IP (e.g. 192.168.1.25)", text: $directAddress)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(Color(theme.fg))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(Color(theme.surface))
                                .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))

                            TextField("Port", text: $directPortText)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(Color(theme.fg))
                                .keyboardType(.numberPad)
                                .frame(width: 82)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(Color(theme.surface))
                                .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))
                        }

                        HStack(spacing: 8) {
                            actionButton("120 fps", primary: directFPS == 120) { directFPS = 120 }
                            actionButton("60 fps", primary: directFPS == 60) { directFPS = 60 }
                            ForEach(GameStreamBitrate.tiers, id: \.self) { tier in
                                actionButton(GameStreamBitrate.label(for: tier), primary: directBitrate == tier) {
                                    directBitrate = tier
                                    GameStreamBitrate.save(tier)
                                    session.request.bitrateMbps = tier
                                }
                            }
                            ForEach(GameStreamResolution.allCases, id: \.self) { res in
                                actionButton(res.label, primary: directResolution == res) {
                                    directResolution = res
                                    GameStreamResolution.save(res)
                                    session.request.resolution = res
                                }
                            }
                            actionButton(directTestPattern ? "Test: ON" : "Test: OFF", primary: directTestPattern) {
                                directTestPattern.toggle()
                            }
                            Spacer(minLength: 0)
                            actionButton("Connect", primary: true) {
                                submitDirectConnect()
                            }
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: min(580, max(320, size.width - 32)), alignment: .leading)
                .background(Color(theme.bg))
                .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))
                .frame(maxWidth: .infinity, minHeight: size.height, alignment: .center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Generic Status Card

    private func statusCard(
        title: String,
        subtitle: String,
        accent: UIColor,
        showProgress: Bool,
        actions: [(String, () -> Void)]
    ) -> some View {
        ZStack {
            Color(theme.bg)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    if showProgress {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Color(accent))
                    } else {
                        NerdIcon(BarGlyph.g(0xF0EB5), size: 15)
                            .foregroundStyle(Color(accent))
                    }
                    Text(title)
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundStyle(Color(theme.fg))
                }

                Text(subtitle)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Color(theme.fgMuted))
                    .fixedSize(horizontal: false, vertical: true)

                if !actions.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(Array(actions.enumerated()), id: \.offset) { idx, item in
                            actionButton(item.0, primary: idx == 0, action: item.1)
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 460, alignment: .leading)
            .background(Color(theme.bg))
            .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func presetButton(_ label: String, glyph: UInt32, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                NerdIcon(BarGlyph.g(glyph), size: 12)
                Text(label)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
            }
            .foregroundStyle(Color(theme.fg))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(theme.surface))
            .overlay(Rectangle().strokeBorder(Color(theme.borderInactive), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func actionButton(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(primary ? Color(theme.bg) : Color(theme.fg))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(primary ? Color(theme.accent) : Color(theme.surface))
                .overlay(Rectangle().strokeBorder(primary ? Color(theme.accent) : Color(theme.borderInactive), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func seedDirectFields() {
        if selectedHostID.isEmpty {
            selectedHostID = session.request.host ?? wm.config.hosts?.first?.id ?? ""
        }
        if directAddress.isEmpty {
            if let existing = session.request.directHost, !existing.isEmpty {
                directAddress = existing
            } else if let firstHost = wm.config.hosts?.first?.hostname {
                directAddress = firstHost
            }
        }
        if let port = session.request.directPort {
            directPortText = "\(port)"
        }
        directFPS = session.request.fps
        directBitrate = GameStreamBitrate.normalize(session.request.bitrateMbps)
        directResolution = session.request.resolution ?? GameStreamResolution.stored()
        directTestPattern = session.request.testPattern
    }

    private func submitDirectConnect() {
        let raw = directAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        // Support both `host:port` in the address field or separate host + port fields.
        let host: String
        let port: UInt16
        if let colon = raw.lastIndex(of: ":"),
           let parsedPort = UInt16(raw[raw.index(after: colon)...]),
           !raw.contains("]") {
            host = String(raw[..<colon])
            port = parsedPort
        } else {
            host = raw
            port = UInt16(directPortText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? OPS1.defaultPort
        }
        session.request.bitrateMbps = directBitrate
        session.request.resolution = directResolution
        GameStreamBitrate.save(directBitrate)
        GameStreamResolution.save(directResolution)
        session.connectDirect(host: host, port: port, testPattern: directTestPattern, fps: directFPS)
    }

    private func publishContext() {
        wm.objectWillChange.send()
    }
}

/// Compact 1-tap iPadOS audio output route switcher (iPad Speakers / AirPods / USB-C DualSense) on the HUD pill.
private struct GameStreamAudioRoutePicker: UIViewRepresentable {
    let tint: UIColor
    let activeTint: UIColor

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = tint
        picker.activeTintColor = activeTint
        picker.backgroundColor = .clear
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = tint
        uiView.activeTintColor = activeTint
    }
}
