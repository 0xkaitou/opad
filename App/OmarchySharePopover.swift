import SwiftUI
import UIKit

/// Astra 6.3 Option A — pure Omarchy-native anchored Share popover for Files & Viewer.
/// Square 0 px corners, 1 px accent border, 4 pt inset, 8% fg hover, WCAG-legible highlight across all 24 themes.
/// Zero Apple UIActivityViewController / zero iPadOS sheets.
struct OmarchySharePopoverLayer: View {
    @ObservedObject var share: OmarchyShareController
    let theme: Theme
    let stage: CGRect
    let localAnchor: CGPoint?
    @State private var cardSize: CGSize = .zero

    private var cardWidth: CGFloat { SharePopoverLayout.width(in: stage.width) }

    private var hotColor: Color {
        var ar: CGFloat = 0, ag: CGFloat = 0, ab: CGFloat = 0, aa: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        theme.accent.getRed(&ar, green: &ag, blue: &ab, alpha: &aa)
        theme.bg.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        let useFg = ShareLegibility.prefersForegroundOverAccent(
            accent: (Double(ar), Double(ag), Double(ab)),
            background: (Double(br), Double(bg), Double(bb))
        )
        return Color(useFg ? theme.fg : theme.accent)
    }

    private var lineColor: Color { Color(theme.fg).opacity(0.24) }
    private var hoverColor: Color { Color(theme.fg).opacity(StockPopupMenu.hoverAlpha) }

    var body: some View {
        let origin = SharePopoverLayout.origin(anchor: localAnchor, cardSize: cardSize, stage: stage)
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { dismiss() }
                .onSecondaryClick { _ in dismiss() }

            card
                .frame(width: cardWidth)
                .onGeometryChange(for: CGSize.self, of: { $0.size }) { cardSize = $0 }
                .offset(x: origin.x - stage.minX, y: origin.y - stage.minY)
                .opacity(cardSize == .zero ? 0 : 1)
        }
        .frame(width: stage.width, height: stage.height, alignment: .topLeading)
        .position(x: stage.midX, y: stage.midY)
        .transition(.opacity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("omarchy-share-popover")
    }

    private func dismiss() {
        withAnimation(StockMotion.fadeLayersOut) { share.dismiss() }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(lineColor).frame(height: 1)
            Group {
                switch share.screen {
                case .main: mainBody
                case .guestDrop: guestDropBody
                case .save: saveBody
                case .copy: copyBody
                case .transferring: transferBody
                case .done(let msg): receiptBody(message: msg, isError: false)
                case .failed(let msg): receiptBody(message: msg, isError: true)
                }
            }
            .padding(.top, 4)
        }
        .font(StockAppearance.font(size: 12))
        .foregroundStyle(Color(theme.fg))
        .padding(4)
        .background(Color(theme.bg))
        .overlay { Rectangle().strokeBorder(Color(theme.accent), lineWidth: 1).allowsHitTesting(false) }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            NerdIcon(headerGlyph, size: 16)
                .foregroundStyle(hotColor)
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(share.headerTitle)
                    .font(StockAppearance.font(size: 12, weight: .semibold))
                    .foregroundStyle(hotColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(share.headerSubtitle)
                    .font(StockAppearance.font(size: 10))
                    .foregroundStyle(Color(theme.fgMuted))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button { dismiss() } label: {
                NerdIcon(BarGlyph.close, size: 12)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ShareHoverButtonStyle(hover: hoverColor))
            .hoverEffectDisabled(true)
            .focusEffectDisabled(true)
            .accessibilityLabel("Close Share")
            .accessibilityIdentifier("share-close")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
    }

    private var headerGlyph: String {
        if share.items.count > 1 { return BarGlyph.g(0xF024B) }
        guard let first = share.items.first else { return BarGlyph.g(0xF0496) }
        if first.isDirectory { return BarGlyph.g(0xF024B) }
        if first.isImage { return BarGlyph.fileImage }
        return BarGlyph.file
    }

    // MARK: - Main (Device list + Guest Drop + bottom action bar)

    private var mainBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            if share.devices.isEmpty {
                HStack(spacing: 8) {
                    NerdIcon(BarGlyph.server, size: 13).foregroundStyle(Color(theme.fgMuted)).frame(width: 16)
                    Text(share.loadingDevices ? "Finding devices…" : "No paired devices yet")
                        .foregroundStyle(Color(theme.fgMuted))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
            } else {
                ForEach(share.devices) { device in
                    shareRow(
                        glyph: deviceGlyph(for: device),
                        title: device.name,
                        detail: device.detailLabel,
                        id: "share-device-\(device.name)"
                    ) {
                        share.send(to: device)
                    }
                }
            }

            shareRow(
                glyph: BarGlyph.g(0xF0432),
                title: "Guest Drop",
                detail: "Show QR",
                id: "share-guest-drop"
            ) {
                share.startGuestDrop()
            }

            Rectangle().fill(lineColor).frame(height: 1).padding(.vertical, 4)

            HStack(spacing: 2) {
                if share.pocketConfigured {
                    footerButton("Pocket", id: "share-pocket") { share.sendToPocket() }
                }
                footerButton("Save…", id: "share-save") { share.screen = .save }
                footerButton("Copy…", id: "share-copy") { share.screen = .copy }
            }
        }
    }

    private func deviceGlyph(for device: ShareDeviceDestination) -> String {
        let lowerOS = device.os.lowercased()
        let lowerName = device.name.lowercased()
        if lowerOS.contains("android") || lowerOS.contains("ios") || lowerName.contains("fold") || lowerName.contains("phone") {
            return BarGlyph.g(0xF011C) // md-cellphone
        }
        if lowerName.contains("macbook") || lowerName.contains("laptop") {
            return BarGlyph.g(0xF0322) // md-laptop
        }
        if lowerOS.contains("mac") {
            return BarGlyph.g(0xF0379) // md-monitor
        }
        return BarGlyph.server
    }

    // MARK: - Guest Drop (QR + countdown + honest status)

    private var guestDropBody: some View {
        VStack(spacing: 8) {
            switch share.guestStatus {
            case .starting:
                Text("Starting local Guest Drop…")
                    .foregroundStyle(Color(theme.fgMuted))
                    .padding(.vertical, 20)
            case .needsWiFi(let reason):
                Text(reason)
                    .foregroundStyle(Color(theme.fg))
                    .multilineTextAlignment(.center)
                    .padding(.top, 12)
                HStack(spacing: 8) {
                    outlineButton("Retry", id: "share-guest-retry") { share.startGuestDrop() }
                    outlineButton("Back", id: "share-back") { share.backToMain() }
                }
                .padding(.bottom, 8)
            default:
                Text("Scan on the same Wi-Fi")
                    .font(StockAppearance.font(size: 11))
                    .foregroundStyle(Color(theme.fgMuted))
                if let qr = share.guestQR {
                    Image(uiImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 156, height: 156)
                        .padding(8)
                        .background(Color.white)
                        .accessibilityIdentifier("share-guest-qr")
                }
                Text(guestStatusLabel)
                    .font(StockAppearance.font(size: 12, weight: .semibold))
                    .foregroundStyle(hotColor)
                Text("Download only · \(countdownText)")
                    .font(StockAppearance.font(size: 11))
                    .foregroundStyle(Color(theme.fgMuted))
                if let url = share.guestURL {
                    Text(url)
                        .font(StockAppearance.font(size: 10))
                        .foregroundStyle(Color(theme.fgMuted))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 8)
                }
                outlineButton("Stop sharing", id: "share-guest-stop") {
                    share.stopGuestDropAndShowReceipt()
                }
                .padding(.top, 2)
                .padding(.bottom, 6)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private var guestStatusLabel: String {
        switch share.guestStatus {
        case .waiting: return "Waiting for guest"
        case .linkOpened: return "Link opened"
        case .downloaded(let count): return count == 1 ? "✓ Downloaded" : "✓ Downloaded (\(count))"
        case .expired: return "Link expired"
        case .starting: return "Starting…"
        case .needsWiFi(let msg): return msg
        }
    }

    private var countdownText: String {
        let mins = share.guestSecondsRemaining / 60
        let secs = share.guestSecondsRemaining % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    // MARK: - Save…

    private var saveBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            shareRow(glyph: BarGlyph.folderOutline, title: "Shared", detail: "This iPad", id: "share-save-shared") {
                share.saveToSharedFolder()
            }
            ForEach(share.sftpHosts) { host in
                shareRow(glyph: BarGlyph.server, title: "\(host.name) / Downloads", detail: "SFTP", id: "share-save-\(host.name)") {
                    share.saveToSFTPHost(host)
                }
            }
            HStack {
                Spacer()
                outlineButton("Back", id: "share-back") { share.backToMain() }
                Spacer()
            }
            .padding(.vertical, 6)
        }
    }

    // MARK: - Copy…

    private var copyBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            if share.supportsCopyImage {
                shareRow(glyph: BarGlyph.fileImage, title: "Copy Image", detail: "", id: "share-copy-image") {
                    share.copyImage()
                }
            }
            shareRow(glyph: BarGlyph.copy, title: share.items.count > 1 ? "Copy Files" : "Copy File", detail: "", id: "share-copy-file") {
                share.copyFile()
            }
            shareRow(glyph: BarGlyph.copy, title: share.items.count > 1 ? "Copy Paths" : "Copy Path", detail: "", id: "share-copy-path") {
                share.copyPath()
            }
            HStack {
                Spacer()
                outlineButton("Back", id: "share-back") { share.backToMain() }
                Spacer()
            }
            .padding(.vertical, 6)
        }
    }

    // MARK: - Transferring / Honest Receipt

    private var transferBody: some View {
        VStack(spacing: 10) {
            let countNote = share.totalFileCount > 1 ? " (\(share.currentFileIndex)/\(share.totalFileCount))" : ""
            Text("Sending to \(share.targetLabel)\(countNote)")
                .font(StockAppearance.font(size: 12, weight: .semibold))
                .foregroundStyle(hotColor)
            GeometryReader { bar in
                ZStack(alignment: .leading) {
                    Rectangle().fill(lineColor).frame(height: 4)
                    Rectangle().fill(Color(theme.accent))
                        .frame(width: max(6, bar.size.width * share.progressFraction), height: 4)
                }
            }
            .frame(height: 4)
            .padding(.horizontal, 12)
            Text("\(FileSizeText.text(share.bytesSent)) / \(FileSizeText.text(share.bytesTotal))")
                .font(StockAppearance.font(size: 11))
                .foregroundStyle(Color(theme.fgMuted))
            outlineButton("Cancel", id: "share-cancel") { share.backToMain() }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    }

    private func receiptBody(message: String, isError: Bool) -> some View {
        VStack(spacing: 10) {
            Text(isError ? message : "✓ \(message)")
                .font(StockAppearance.font(size: 12, weight: .semibold))
                .foregroundStyle(isError ? Color(theme.err) : hotColor)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 10)
            HStack(spacing: 8) {
                if isError {
                    outlineButton("Retry", id: "share-retry") { share.retryLast() }
                    outlineButton("Back", id: "share-back") { share.backToMain() }
                } else {
                    outlineButton("Done", id: "share-done") { dismiss() }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
    }

    // MARK: - Shared Row & Button primitives

    private func shareRow(glyph: String, title: String, detail: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                NerdIcon(glyph, size: 13)
                    .foregroundStyle(hotColor)
                    .frame(width: 16)
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(Color(theme.fg))
                Spacer(minLength: 6)
                if !detail.isEmpty {
                    Text(detail)
                        .font(StockAppearance.font(size: 10))
                        .foregroundStyle(Color(theme.fgMuted))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: StockPopupMenu.rowHeight, maxHeight: StockPopupMenu.rowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(ShareHoverButtonStyle(hover: hoverColor))
        .hoverEffectDisabled(true)
        .focusEffectDisabled(true)
        .accessibilityIdentifier(id)
    }

    private func footerButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(StockAppearance.font(size: 11))
                .foregroundStyle(Color(theme.fg))
                .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(ShareHoverButtonStyle(hover: hoverColor))
        .hoverEffectDisabled(true)
        .focusEffectDisabled(true)
        .accessibilityIdentifier(id)
    }

    private func outlineButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(StockAppearance.font(size: 11, weight: .medium))
                .foregroundStyle(Color(theme.fg))
                .padding(.horizontal, 14)
                .frame(height: 28)
                .overlay { Rectangle().strokeBorder(Color(theme.accent), lineWidth: 1).allowsHitTesting(false) }
                .contentShape(Rectangle())
        }
        .buttonStyle(ShareHoverButtonStyle(hover: hoverColor))
        .hoverEffectDisabled(true)
        .focusEffectDisabled(true)
        .accessibilityIdentifier(id)
    }
}

private struct ShareHoverButtonStyle: ButtonStyle {
    let hover: Color
    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration, hover: hover)
    }
    private struct Surface: View {
        let configuration: Configuration
        let hover: Color
        @State private var inside = false
        var body: some View {
            configuration.label
                .background(inside || configuration.isPressed ? hover : .clear)
                .clipped()
                .contentShape(Rectangle())
                .hoverEffectDisabled(true)
                .focusEffectDisabled(true)
                .onHover { value in
                    var t = Transaction()
                    t.disablesAnimations = true
                    withTransaction(t) { inside = value }
                }
        }
    }
}
