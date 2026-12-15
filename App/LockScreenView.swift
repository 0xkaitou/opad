import SwiftUI
import UIKit

/// Omarchy 4.6 lock (`shell/plugins/lock/LockView.qml`): blurred wallpaper, one centred 381x67 field with a 3 pt
/// border (active / error), "Enter password" placeholder, right-edge biometric button, masked dots, 250 ms shake
/// on a wrong answer.
/// Covers the whole shell and swallows touches; hardware keys reach `LockController.handleKey` through
/// `ShellWindow.intercept`. For touch-only use: PIN mode draws a sharp Omarchy keypad; Password mode focuses an
/// invisible zero-chrome secure input on tap so the iPad keyboard types directly into the Omarchy field.
struct LockScreenView: View {
    @ObservedObject var wm: WindowManager
    @ObservedObject var lock: LockController
    @ObservedObject private var keyboard = KeyboardPresence.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var touchPasswordFocusToken = 0
    private var theme: Theme { wm.theme }
    private var state: LockScreenState { lock.state }

    private var showsBiometricGlyph: Bool {
        state.methods.contains(.biometric)
    }

    var body: some View {
        ZStack {
            Color(theme.bg).ignoresSafeArea()
            // Scaled past the edges so the blur never samples transparent pixels; opaque, nothing shows through.
            StockWallpaper(theme: theme, documents: wm.documents)
                .scaleEffect(1.12).blur(radius: 48).overlay(Color(theme.bg).opacity(0.35)).clipped().ignoresSafeArea()
            // Backdrop tap target sits behind the field/keypad so it never steals taps from the Face ID button or keypad.
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture {
                    if showsBiometricGlyph {
                        lock.retryBiometric()
                    } else if state.passwordRequired && !keyboard.attached {
                        touchPasswordFocusToken += 1
                    } else {
                        lock.activate()
                    }
                }
            VStack(spacing: 16) {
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
                if !lock.biometricHint.isEmpty {
                    Text(lock.biometricHint)
                        .font(StockAppearance.font(size: 13))
                        .foregroundStyle(state.biometricFailed ? Color(theme.err) : Color(theme.fg).opacity(0.75))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 381)
                        .accessibilityIdentifier("lock-biometric-hint")
                }
                if state.showsKeypad && !keyboard.attached { keypad.padding(.top, 8) }
            }
            clock
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lock-screen")
        .onAppear { lock.triggerAutoBiometricIfActive(delayMs: 250) }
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
        let bioWidth: CGFloat = showsBiometricGlyph ? 54 : 0
        return HStack(spacing: 0) {
            // Left/main text zone: centered dots + optional zero-chrome touch input. Never overlaps the Face ID button.
            ZStack {
                if state.passwordRequired && !keyboard.attached {
                    LockPasswordTouchInput(
                        text: Binding(get: { state.text }, set: { lock.edit($0) }),
                        focusToken: touchPasswordFocusToken,
                        onSubmit: { lock.submit() }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("lock-password-touch-input")
                }
                Group {
                    if state.text.isEmpty {
                        Text(state.placeholder)
                            .font(StockAppearance.font(size: 18))
                            .italic(state.phase == .failed)
                            .foregroundStyle(state.phase == .failed ? Color(theme.err) : Color(theme.fg).opacity(0.66))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    } else {
                        Text(String(repeating: "●", count: state.text.count))
                            .font(StockAppearance.font(size: 21)).tracking(3).foregroundStyle(Color(theme.fg)).lineLimit(1).minimumScaleFactor(0.4)
                    }
                }
                .padding(.leading, showsBiometricGlyph ? bioWidth : 16)
                .padding(.trailing, showsBiometricGlyph ? 0 : 16)
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                if state.passwordRequired && !keyboard.attached {
                    touchPasswordFocusToken += 1
                } else if showsBiometricGlyph {
                    lock.retryBiometric()
                } else {
                    lock.activate()
                }
            }

            if showsBiometricGlyph {
                Button { lock.retryBiometric() } label: {
                    Image(systemName: lock.biometricSymbol)
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(biometricGlyphColor)
                        .frame(width: bioWidth, height: 67)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Unlock with \(lock.biometricLabel)")
                .accessibilityIdentifier("lock-biometric-button")
            }
        }
        .background(Color(theme.bg))
        .font(StockAppearance.font(size: 18, weight: .regular))
        .frame(width: 381, height: 67)
        .overlay { Rectangle().strokeBorder(border, lineWidth: 3) }
        .accessibilityLabel(state.placeholder)
    }

    private var biometricGlyphColor: Color {
        if state.biometricScanning { return Color(theme.accent) }
        if state.biometricFailed { return Color(theme.err).opacity(0.85) }
        return Color(theme.fg).opacity(0.78)
    }
}

/// Invisible zero-chrome secure UITextField for touch-only password entry on iPad (when no hardware keyboard is attached).
/// Keeps the visual lock box 100% Omarchy while letting the iPad software keyboard feed characters and Return.
private struct LockPasswordTouchInput: UIViewRepresentable {
    @Binding var text: String
    let focusToken: Int
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> UITextField {
        let tf = UITextField()
        tf.isSecureTextEntry = true
        tf.autocorrectionType = .no
        tf.autocapitalizationType = .none
        tf.spellCheckingType = .no
        tf.smartQuotesType = .no
        tf.smartDashesType = .no
        tf.smartInsertDeleteType = .no
        tf.keyboardType = .default
        tf.returnKeyType = .go
        tf.textContentType = .oneTimeCode
        tf.textColor = .clear
        tf.tintColor = .clear
        tf.backgroundColor = .clear
        tf.borderStyle = .none
        if #available(iOS 18.0, *) { tf.writingToolsBehavior = .none }
        tf.delegate = context.coordinator
        tf.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        return tf
    }

    func updateUIView(_ tf: UITextField, context: Context) {
        context.coordinator.parent = self
        if tf.text != text { tf.text = text }
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            if focusToken > 0 && !tf.isFirstResponder {
                DispatchQueue.main.async { tf.becomeFirstResponder() }
            }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: LockPasswordTouchInput
        var lastFocusToken = 0
        init(parent: LockPasswordTouchInput) { self.parent = parent }

        @objc func changed(_ tf: UITextField) {
            parent.text = tf.text ?? ""
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.onSubmit()
            return false
        }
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
