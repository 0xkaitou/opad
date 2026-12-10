import SwiftUI

/// Omarchy 4.6 lock (`shell/plugins/lock/LockView.qml`): blurred wallpaper, one centred 381x67 field with a 3 pt
/// border (active / error), "Enter password" style placeholder, masked dots, 250 ms shake on a wrong answer.
/// Covers the whole shell and swallows touches; hardware keys reach `LockController.handleKey` through
/// `ShellWindow.intercept`. Nothing here takes text focus, so the iOS keyboard never appears: a PIN lock draws a sharp
/// Omarchy keypad for touch (when no hardware keyboard is attached) and submits on its own at the PIN's length.
struct LockScreenView: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var lock: LockController
    @ObservedObject private var keyboard = KeyboardPresence.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var theme: Theme { wm.theme }
    private var state: LockScreenState { lock.state }

    var body: some View {
        ZStack {
            Color(theme.bg).ignoresSafeArea()
            // Scaled past the edges so the blur never samples transparent pixels; opaque, nothing shows through.
            StockWallpaper(theme: theme, documents: wm.documents)
                .scaleEffect(1.12).blur(radius: 48).overlay(Color(theme.bg).opacity(0.35)).clipped().ignoresSafeArea()
            VStack(spacing: 24) {
                field
                    .keyframeAnimator(initialValue: 0.0, trigger: lock.shakeToken) { view, x in view.offset(x: x) } keyframes: { _ in
                        KeyframeTrack {
                            let k = LockScreenState.shake, m = reduceMotion ? 0.0 : 1.0
                            LinearKeyframe(k[0].x * m, duration: Double(k[0].ms) / 1000)
                            LinearKeyframe(k[1].x * m, duration: Double(k[1].ms) / 1000)
                            LinearKeyframe(k[2].x * m, duration: Double(k[2].ms) / 1000)
                            LinearKeyframe(k[3].x * m, duration: Double(k[3].ms) / 1000)
                            LinearKeyframe(k[4].x * m, duration: Double(k[4].ms) / 1000)
                        }
                    }
                if state.showsKeypad && !keyboard.attached { keypad }
            }
            clock
        }
        .contentShape(Rectangle())
        // Quick mode: one tap unlocks (no field to focus first). With a PIN, a tap off the keypad starts Face ID if offered.
        .onTapGesture { lock.activate() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lock-screen")
        .onAppear { if state.methods.contains(.biometric), !state.pinRequired { lock.activate() } }
    }

    /// Hyprlock's clock: the time large over the date, in the theme's foreground, high above the field. It ticks
    /// once a minute; nothing moves.
    private var clock: some View {
        let m = LockClock.metrics(keypad: state.showsKeypad && !keyboard.attached)
        return TimelineView(.everyMinute) { context in
            VStack(spacing: 6) {
                Text(LockClock.time(context.date))
                    .font(StockAppearance.font(size: m.timeSize, weight: .bold))
                    .foregroundStyle(Color(theme.fg))
                Text(LockClock.date(context.date))
                    .font(StockAppearance.font(size: m.dateSize))
                    .foregroundStyle(Color(theme.fg).opacity(0.8))
            }
            .monospacedDigit()
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("lock-clock")
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, m.topInset)
        .allowsHitTesting(false)
    }

    /// Sharp 0 px PIN pad: 72 pt square keys on theme bg with a 1 px border, mono digits, Nerd backspace / enter.
    private var keypad: some View {
        VStack(spacing: LockKeypad.spacing) {
            ForEach(LockKeypad.rows.indices, id: \.self) { r in
                HStack(spacing: LockKeypad.spacing) {
                    ForEach(LockKeypad.rows[r], id: \.self) { key in
                        Button { lock.press(key) } label: { keyLabel(key) }
                            .buttonStyle(LockKeyStyle(theme: theme))
                            .accessibilityLabel(keyName(key))
                            .accessibilityIdentifier("lock-key-\(keyName(key).lowercased())")
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lock-keypad")
    }
    @ViewBuilder private func keyLabel(_ key: LockKeypad.Key) -> some View {
        switch key {
        case .digit(let c): Text(String(c)).font(StockAppearance.font(size: 24))
        case .backspace: NerdIcon(LockKeypad.backspaceGlyph, size: 22)
        case .enter: NerdIcon(LockKeypad.enterGlyph, size: 22)
        }
    }
    private func keyName(_ key: LockKeypad.Key) -> String {
        switch key {
        case .digit(let c): String(c)
        case .backspace: "Delete"
        case .enter: "Enter"
        }
    }

    private var field: some View {
        let border = Color(state.phase == .failed ? theme.err : theme.borderActive)
        return ZStack {
            Color(theme.bg)
            if state.text.isEmpty {
                Text(state.placeholder)
                    .font(StockAppearance.font(size: 18))
                    .italic(state.phase == .failed)
                    .foregroundStyle(state.phase == .failed ? Color(theme.err) : Color(theme.fg).opacity(0.66))
            } else {
                Text(String(repeating: "●", count: state.text.count))
                    .font(StockAppearance.font(size: 21)).tracking(3).foregroundStyle(Color(theme.fg)).lineLimit(1).minimumScaleFactor(0.4)
            }
        }
        .font(StockAppearance.font(size: 18, weight: .regular))
        .frame(width: 381, height: 67)
        .overlay { Rectangle().strokeBorder(border, lineWidth: 3) }
        .accessibilityLabel(state.placeholder)
    }
}

private struct LockKeyStyle: ButtonStyle {
    let theme: Theme
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color(theme.fg))
            .frame(width: LockKeypad.keySize, height: LockKeypad.keySize)
            .background(Color(configuration.isPressed ? theme.surface : theme.bg))
            .overlay { Rectangle().strokeBorder(Color(theme.fg).opacity(configuration.isPressed ? 0.6 : 0.25), lineWidth: 1) }
            .contentShape(Rectangle())
    }
}
