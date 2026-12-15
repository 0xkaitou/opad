import SwiftUI
import Network
import UIKit
import UIKit.UIGestureRecognizerSubclass
import UniformTypeIdentifiers

struct SetupActionStyle: ButtonStyle {
    let theme: Theme
    var primary = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(StockAppearance.font(size: 12, weight: primary ? .semibold : .regular))
            .foregroundStyle(Color(theme.fg))
            .padding(.horizontal, 12).frame(minHeight: 36)
            .background(Color(configuration.isPressed ? theme.surface : theme.bg))
            .overlay { Rectangle().strokeBorder(Color(primary ? theme.fg : theme.borderInactive), lineWidth: ShellGeometry.borderWidth) }
            .frame(minHeight: 44).contentShape(Rectangle()).hoverEffectDisabled(true)
    }
}

@MainActor private final class SetupPath: ObservableObject {
    @Published private(set) var reachable = false
    @Published private(set) var observed = false
    private let monitor = NWPathMonitor()
    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in self?.reachable = path.status == .satisfied; self?.observed = true }
        }
        monitor.start(queue: DispatchQueue(label: "setup.network-path"))
    }
    deinit { monitor.cancel() }
}

private struct DetectSetupPencil: UIGestureRecognizerRepresentable {
    var detected: () -> Void
    final class Detector: UIGestureRecognizer {
        var detected: (() -> Void)?
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if touches.contains(where: { $0.type == .pencil }) { detected?() }
            state = .failed
        }
    }
    func makeUIGestureRecognizer(context: Context) -> Detector {
        let recognizer = Detector()
        recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.detected = detected
        return recognizer
    }
    func updateUIGestureRecognizer(_ recognizer: Detector, context: Context) { recognizer.detected = detected }
    func handleUIGestureRecognizerAction(_ recognizer: Detector, context: Context) {}
}

struct SetupForm: View {
    @ObservedObject var flow: SetupFlow
    @ObservedObject private var keyboard = KeyboardPresence.shared
    @StateObject private var path = SetupPath()
    @State private var guided = UIAccessibility.isGuidedAccessEnabled
    @State private var selected = 0
    @State private var changingLeader = false
    @State private var liveAdvance: Task<Void, Never>?
    @State private var bodyHeight: CGFloat = 200
    @State private var choosingTheme = false
    @State private var importError = ""
    @State private var ssid = ""
    @State private var passphrase = ""
    private var theme: Theme { flow.theme }
    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    private var themes: [Theme] { Theme.all.filter { $0.hostStorageID == nil } }
    private var shownSteps: [Int] {
        (1...7).filter { step in
            if step == flow.step { return true }
            if flow.statuses[step - 1] == "auto" { return false }
            if step < flow.step { return true }
            switch step {
            case 2: return !keyboard.attached
            case 3: return !path.reachable
            case 4: return !flow.canAutoHost
            case 5: return keyboard.attached
            case 6: return !guided && !isPhone
            default: return true
            }
        }
    }
    private func canReview(_ step: Int) -> Bool { flow.statuses[step - 1] != "ok" }
    private var fixes: [Int] { (1...6).filter(canReview) }

    var body: some View {
        GeometryReader { area in
            ZStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("[ \(shownSteps.filter { $0 <= flow.step }.count)/\(shownSteps.count) ] " + SetupFlow.names[flow.step - 1])
                        .font(StockAppearance.font(size: 12)).foregroundStyle(Color(theme.fgMuted))
                        .accessibilityValue(String(flow.step)).accessibilityIdentifier("setup-step")
                    ScrollViewReader { proxy in
                        ScrollView {
                            stepContent
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bodyHeight = $0 }
                        }
                        .frame(height: min(bodyHeight, max(60, area.size.height * 0.8 - 150)))
                        .scrollClipDisabled(false)
                        .clipped()
                        .onChange(of: selected) { proxy.scrollTo(selected, anchor: .center) }
                        .onChange(of: flow.step) { proxy.scrollTo(0, anchor: .top) }
                    }
                    HStack(spacing: 8) {
                        if flow.step > 1 || flow.replay {
                            Button("Back", action: back).accessibilityIdentifier("setup-back")
                        }
                        if flow.step < 7 {
                            Button(flow.waitsForSSH ? "Skip SSH" : "Skip", action: skipStep).accessibilityIdentifier("setup-skip")
                        }
                        if flow.step < 7 && !flow.replay {
                            Button("Start now", action: startNow).accessibilityIdentifier("setup-start-now")
                        }
                        Spacer(minLength: 0)
                        Button(primaryText, action: advance)
                            .buttonStyle(SetupActionStyle(theme: theme, primary: flow.step != 4))
                            .disabled(flow.waitsForSSH)
                            .accessibilityIdentifier(flow.step == 7 ? "setup-finish" : "setup-next")
                    }
                    Text(flow.step < 7 && !flow.replay ? "⏎ continue   esc back   s skip   ⇧S start now" : "⏎ continue   esc back   s skip")
                        .font(StockAppearance.font(size: 11)).foregroundStyle(Color(theme.fgMuted))
                }
                .font(StockAppearance.font(size: 13)).foregroundStyle(Color(theme.fg))
                .buttonStyle(SetupActionStyle(theme: theme))
                .padding(24).frame(width: min(560, area.size.width * 0.9))
                .background(Color(theme.bg))
                .clipped()
                .overlay { Rectangle().strokeBorder(Color(theme.fg), lineWidth: ShellGeometry.borderWidth).allowsHitTesting(false) }
                .gesture(DetectSetupPencil {
                    if flow.flags["pencil"] != true { flow.flags["pencil"] = true }
                    if flow.step == 2 { advance() }
                })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if !keyboard.attached { quickKeys }
            }
        }
        .overlay {
            if flow.step == 6 && !guided && !isPhone {
                GuidedPowerPointer(theme: theme).ignoresSafeArea().allowsHitTesting(false)
            }
        }
        .fileImporter(isPresented: $choosingTheme, allowedContentTypes: [.folder, UTType(filenameExtension: "toml") ?? .data]) { result in
            do {
                let imported = try Theme.importFile(result.get())
                flow.themeID = imported.id
                selected = themes.firstIndex { $0.id == imported.id } ?? 0
                importError = ""
            } catch {
                if (error as NSError).code != NSUserCancelledError { importError = error.localizedDescription }
            }
        }
        .opacity(flow.step == 3 && !path.observed && flow.flags["manualReview"] != true ? 0 : 1)
        .onAppear { completeDetectedSteps(); resetSelection() }
        .onDisappear { liveAdvance?.cancel() }
        .onChange(of: flow.step) { liveAdvance?.cancel(); completeDetectedSteps(); resetSelection() }
        .onChange(of: flow.sshNeedsDecision) { scheduleLiveAdvance() }
        .onChange(of: keyboard.attached) { scheduleLiveAdvance() }
        .onChange(of: flow.keyEvent?.0) { if let key = flow.keyEvent?.1 { handle(key) } }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.guidedAccessStatusDidChangeNotification)) { _ in
            guided = UIAccessibility.isGuidedAccessEnabled
            if flow.step == 6 { scheduleLiveAdvance() }
        }
        .onChange(of: path.observed) { if flow.step == 3 { completeDetectedSteps() } }
        .onChange(of: path.reachable) {
            if flow.step == 3 { scheduleLiveAdvance() }
        }
    }

    @ViewBuilder private var stepContent: some View {
        switch flow.step {
        case 1:
            VStack(alignment: .leading, spacing: 8) {
                Text("Welcome to OPad").font(StockAppearance.font(size: 23, weight: .semibold))
                Text("An Omarchy tiling shell for \(isPhone ? "iPhone" : "iPad"). Pick a theme, or choose Start now to go straight to the desktop and connect an SSH host later.")
                VStack(spacing: 0) {
                    ForEach(Array(themes.enumerated()), id: \.element.id) { index, item in
                        option(item.name, index: index) {
                            HStack(spacing: 2) {
                                ForEach(Array([item.bg, item.surface, item.accent, item.ok, item.err].enumerated()), id: \.offset) { _, color in
                                    Rectangle().fill(Color(color)).frame(width: 16, height: 12)
                                }
                            }.accessibilityHidden(true)
                        } action: {
                            flow.themeID = item.id
                        }.accessibilityIdentifier("setup-theme-" + String(item.id.split(separator: ":").last ?? "theme"))
                    }
                    option("Import theme…", index: themes.count) { EmptyView() } action: { choosingTheme = true }
                }
                if !importError.isEmpty { Text(importError).foregroundStyle(Color(theme.err)) }
            }
        case 2:
            VStack(alignment: .leading, spacing: 12) {
                if !keyboard.attached { statusRow("Magic Keyboard", ok: false, detail: "No hardware keyboard detected") }
                statusRow("Apple Pencil", ok: flow.flags["pencil"] == true, detail: flow.flags["pencil"] == true ? "Pencil detected" : "Touch the screen with your Pencil")
            }
        case 3:
            SetupNetworkRows(network: flow.wireless, theme: theme, reachable: path.reachable, selected: $selected, ssid: $ssid, passphrase: $passphrase)
        case 4:
            SetupHostCard(flow: flow, connected: flow.verifiedManualHost, skip: skipStep)
        case 5:
            VStack(alignment: .leading, spacing: 8) {
                if flow.waitsForSSH {
                    Text("Checking the SSH connection. Respond to any Local Network prompt, or choose Skip SSH.")
                }
                statusRow("Press " + flow.leader.glyph + "+Space", ok: flow.flags["leaderTest"] == true)
                option("Change Super key", index: 0) { EmptyView() } action: { changingLeader.toggle() }
                if changingLeader {
                    ForEach(Array(WMLeader.allCases.enumerated()), id: \.offset) { index, leader in
                        option(["Option", "Right Option", "Cmd + Option"][index], index: index + 1) {
                            if flow.leader == leader { SetupGlyph(BarGlyph.check, color: theme.accent).accessibilityLabel("Selected") }
                        } action: { choose(leader) }
                    }
                }
                Text("No Esc key? Caps Lock → Escape: Settings → General → Keyboard → Hardware Keyboard → Modifier Keys. Ctrl+[ and Cmd+. also work as Escape.").foregroundStyle(Color(theme.fgMuted))
            }
        case 6:
            VStack(alignment: .leading, spacing: 10) {
                Text("Guided Access locks the iPad to OPad so system gestures reach the shell.")
                Text("Before you lock: answer the Local Network prompt (needed for SSH and LAN hosts) and the Microphone and Speech Recognition prompts (dictation). iOS cannot show them while Guided Access is on.")
                    .foregroundStyle(Color(theme.warn))
                Text("1. Settings → Accessibility → Guided Access → On.\n2. Set a passcode, then triple-click the top (power) button while OPad is open to start.\n3. Triple-click again and enter the passcode to exit.")
                statusRow("Guided Access", ok: guided, detail: guided ? "Running" : "Not running")
                option("Open Settings", index: 0) { EmptyView() } action: { openSettings() }
            }
        default:
            VStack(alignment: .leading, spacing: 5) {
                ForEach(1...6, id: \.self) { step in
                    HStack {
                        let status = flow.statuses[step - 1]
                        Text(status).font(StockAppearance.font(size: 11, weight: .semibold))
                            .foregroundStyle(Color(["ok","auto"].contains(status) ? theme.ok : theme.warn)).frame(width: 58, alignment: .leading)
                        Text(SetupFlow.names[step - 1]); Spacer(minLength: 0)
                        if canReview(step) {
                            Button("Fix") { fix(step) }
                                .buttonStyle(SetupActionStyle(theme: theme, primary: fixes.firstIndex(of: step) == selected))
                                .accessibilityLabel("Fix " + SetupFlow.names[step - 1])
                        }
                    }.frame(minHeight: 36)
                }
            }
        }
    }

    private func option<Accessory: View>(_ name: String, index: Int, @ViewBuilder accessory: () -> Accessory,
                                         action: @escaping () -> Void) -> some View {
        Button { selected = index; action() } label: {
            HStack(spacing: 8) {
                Rectangle().fill(selected == index ? Color(theme.accent) : .clear).frame(width: 2)
                Text(name).lineLimit(1); Spacer(minLength: 0); accessory()
            }.foregroundStyle(Color(selected == index ? theme.accent : theme.fg))
                .padding(.trailing, 6).frame(minHeight: 32).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected == index ? .isSelected : []).id(index)
    }

    private func statusRow(_ text: String, ok: Bool, detail: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            SetupGlyph(ok ? BarGlyph.checkCircle : BarGlyph.alertCircle, color: ok ? theme.ok : theme.warn)
            Text(text)
            Spacer(minLength: 4)
            if let detail { Text(detail).multilineTextAlignment(.trailing).foregroundStyle(Color(theme.fgMuted)) }
        }.accessibilityElement(children: .combine).accessibilityValue(ok ? "ok" : "warn")
    }

    private var primaryText: String {
        if flow.step == 7 { return "Enter OPad" }
        if flow.step == 2 && !keyboard.attached { return "Continue in touch mode" }
        return "Continue"
    }
    private func advance() {
        guard !flow.waitsForSSH else { return }
        switch flow.step {
        case 1: flow.setStatus("ok")
        case 2:
            flow.flags["autoKeyboard"] = false
            flow.flags["touchMode"] = !keyboard.attached; flow.setStatus("ok")
        case 3: flow.flags["autoNetwork"] = false; flow.setStatus(path.reachable ? "ok" : "warn")
        case 4: flow.setStatus(flow.host != nil && flow.statuses[3] == "ok" ? "ok" : "warn")
        case 5: flow.setStatus(flow.flags["leaderTest"] == true ? "ok" : "warn")
        case 6: flow.setStatus(guided ? "ok" : "warn")
        case 7: flow.finish(); return
        default: return
        }
        if flow.flags["returnToChecklist"] == true { returnToChecklist() }
        else { flow.next(); completeDetectedSteps() }
    }

    private func choose(_ leader: WMLeader) {
        flow.leader = leader
        flow.flags["leaderTest"] = false
        changingLeader = false; selected = 0
    }

    private var autoFlag: String? {
        switch flow.step {
        case 2 where keyboard.attached: return "autoKeyboard"
        case 3 where path.reachable: return "autoNetwork"
        case 5 where !keyboard.attached && !flow.waitsForSSH: return "autoLeader"
        case 6 where guided || isPhone: return "autoGuided"
        default: return nil
        }
    }
    private func completeDetectedSteps() {
        guard flow.flags["manualReview"] != true, flow.flags["returnToChecklist"] != true else { return }
        while let key = autoFlag {
            flow.flags[key] = true
            if flow.step == 2 { flow.flags["touchMode"] = false }
            flow.setStatus("auto")
            flow.next()
        }
    }
    private func scheduleLiveAdvance() {
        liveAdvance?.cancel()
        guard autoFlag != nil, flow.flags["manualReview"] != true else { return }
        let step = flow.step
        liveAdvance = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            if flow.step == step { completeDetectedSteps() }
        }
    }
    private func fix(_ step: Int) {
        flow.flags["returnToChecklist"] = true
        flow.go(step)
    }
    private func returnToChecklist() {
        flow.flags["returnToChecklist"] = false
        flow.go(7)
    }
    private func skipStep() {
        let fixing = flow.flags["returnToChecklist"] == true
        if flow.step == 5 && flow.waitsForSSH {
            flow.skipSeedHost()
        } else { flow.skip() }
        if fixing { returnToChecklist() }
        else { completeDetectedSteps() }
    }
    private func startNow() {
        liveAdvance?.cancel()
        flow.skipAll()
    }
    private func back() {
        if flow.flags["returnToChecklist"] == true { returnToChecklist() }
        else if let previous = shownSteps.last(where: { $0 < flow.step }) { flow.go(previous) }
        else { flow.back() }
    }
    private func resetSelection() {
        importError = ""
        switch flow.step {
        case 1: selected = themes.firstIndex { $0.id == flow.theme.id } ?? 0
        case 5: changingLeader = false; selected = 0
        default: selected = 0
        }
    }
    private var optionCount: Int {
        switch flow.step {
        case 1: return themes.count + 1
        case 3:
            #if OPAD_MANAGED_WIFI
            return 4
            #else
            return 1
            #endif
        case 5: return changingLeader ? 4 : 1
        case 6: return 1
        case 7: return fixes.count
        default: return 0
        }
    }
    private func handle(_ key: String) {
        switch key {
        case "return": advance()
        case "skip": if flow.step < 7 { skipStep() }
        case "start-now": if flow.step < 7 && !flow.replay { startNow() }
        case "soft-back", "back": back()
        case "leader":
            if flow.step == 5 { flow.flags["leaderTest"] = true; advance() }
        case "up", "down", "tab":
            guard optionCount > 0 else { return }
            selected = (selected + optionCount + (key == "up" ? -1 : 1)) % optionCount
            if flow.step == 1 && themes.indices.contains(selected) { flow.themeID = themes[selected].id }
        case "space":
            switch flow.step {
            case 1:
                if themes.indices.contains(selected) { flow.themeID = themes[selected].id }
                else { choosingTheme = true }
            case 3:
                if selected == 0 { openSettings() }
                #if OPAD_MANAGED_WIFI
                activateNetworkOption()
                #endif
            case 5:
                if selected == 0 { changingLeader.toggle() }
                else if WMLeader.allCases.indices.contains(selected - 1) { choose(WMLeader.allCases[selected - 1]) }
            case 6: openSettings()
            case 7: if fixes.indices.contains(selected) { fix(fixes[selected]) }
            default: break
            }
        default: break
        }
    }
    #if OPAD_MANAGED_WIFI
    private func activateNetworkOption() {
        if selected == 3, !ssid.isEmpty { flow.wireless.join(ssid,passphrase); passphrase = "" }
        if (1...2).contains(selected) { NotificationCenter.default.post(name: Notification.Name("opad.setupFieldFocus"), object: selected == 1 ? "SSID" : "Passphrase") }
    }
    #endif
    private func openSettings() { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
    private var quickKeys: some View {
        HStack(spacing: 4) {
            ForEach([("Esc","soft-back"),("↑","up"),("↓","down"),("Tab","tab"),("Space","space"),("S","skip"),("⏎","return")], id: \.0) { label, command in
                Button(label) { flow.keyEvent = (UUID(), command) }.accessibilityLabel("Setup key " + label)
            }
        }.buttonStyle(SetupActionStyle(theme:theme)).background(Color(theme.bg)).padding(.bottom, 2)
    }
}

/// One Nerd Font Material glyph at the setup text size, so setup icons match the bar's icon family.
struct SetupGlyph: View {
    let glyph: String
    let color: UIColor
    var size: CGFloat = 14
    init(_ glyph: String, color: UIColor, size: CGFloat = 14) { self.glyph = glyph; self.color = color; self.size = size }
    var body: some View {
        NerdIcon(glyph, size: size).foregroundStyle(Color(color))
    }
}

private struct SetupNetworkRows: View {
    @ObservedObject var network: Wireless
    var theme: Theme
    var reachable: Bool
    @Binding var selected: Int
    @Binding var ssid: String
    @Binding var passphrase: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SetupGlyph(network.linkState == .offline ? BarGlyph.wifiOff : BarGlyph.wifi, color: network.linkState == .online ? theme.ok : theme.warn)
                Text(network.ssid ?? network.status)
            }
                .foregroundStyle(Color(network.linkState == .online ? theme.ok : theme.warn))
            Text(reachable ? "Internet route available" : "No internet route available")
                .foregroundStyle(Color(reachable ? theme.ok : theme.warn))
            Button("Open Wi-Fi settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }.buttonStyle(SetupActionStyle(theme: theme, primary: selected == 0))
            #if OPAD_MANAGED_WIFI
            SetupField("SSID",text:$ssid,theme:theme)
            SetupField("Passphrase",text:$passphrase,theme:theme,secure:true)
            Button("Join") { network.join(ssid,passphrase); passphrase = "" }
                .buttonStyle(SetupActionStyle(theme:theme, primary:selected == 3)).disabled(ssid.isEmpty || network.joining)
            if !network.message.isEmpty { Text(network.message) }
            #endif
        }.onAppear { network.refresh() }
    }
}
