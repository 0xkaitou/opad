import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Upstream `WidgetButton.qml`: held down, the glyph gives to 0.9 over 160 ms on the stock ease-out. No hover fill.
struct BarPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(StockMotion.barPress, value: configuration.isPressed)
    }
}

/// Fires on primary press-down (trackpad/mouse click or single-finger tap) rather than waiting for release, so
/// clicking a workspace number feels as instant as pressing its hotkey. Keeps normal `.isButton` accessibility.
struct BarInstantPressStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration)
    }

    private struct BodyView: View {
        let configuration: Configuration
        @State private var isPressed = false
        @State private var releaseTask: Task<Void, Never>?
        @State private var lastPressDownAt: TimeInterval = 0

        private func triggerImmediate() {
            lastPressDownAt = ProcessInfo.processInfo.systemUptime
            isPressed = true
            releaseTask?.cancel()
            releaseTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(140))
                if !Task.isCancelled { isPressed = false }
            }
            configuration.trigger()
        }

        var body: some View {
            configuration.label
                .scaleEffect(isPressed ? 0.9 : 1)
                .animation(StockMotion.barPress, value: isPressed)
                .gesture(
                    BarPressDownRecognizer(
                        onDown: triggerImmediate,
                        onUp: {
                            releaseTask?.cancel()
                            isPressed = false
                        }
                    )
                )
                // Safety net: if SwiftUI's GestureGraph ever drops UIGestureRecognizerRepresentable on a
                // dynamically inserted pill (e.g. workspaces 6–9), native TapGesture still delivers the click.
                .simultaneousGesture(
                    TapGesture().onEnded {
                        if ProcessInfo.processInfo.systemUptime - lastPressDownAt > 0.35 {
                            triggerImmediate()
                        }
                    }
                )
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { configuration.trigger() }
        }
    }
}

/// Recognizes single-touch / primary-button press-down immediately without delaying or blocking sibling gestures.
/// Discrete recognition (`state = .recognized` in `touchesBegan`) guarantees UIKit resets `state = .possible` on the
/// next runloop turn even if the triggered action mutates SwiftUI layout mid-press (e.g. adding/removing pills 6–9).
struct BarPressDownRecognizer: UIGestureRecognizerRepresentable {
    let onDown: () -> Void
    let onUp: () -> Void

    final class Recognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
        override init(target: Any?, action: Selector?) {
            super.init(target: target, action: action)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
            delegate = self
        }

        static func acceptsPrimaryPress(touchCount: Int, totalTouches: Int, buttonMask: UIEvent.ButtonMask) -> Bool {
            guard touchCount == 1, totalTouches == 1 else { return false }
            return buttonMask.isEmpty || buttonMask.contains(.primary)
        }

        /// Counts only live touches (excluding `.ended` / `.cancelled` touches that can linger in `event.allTouches`
        /// during rapid iPadOS trackpad clicks).
        static func activeTouchCount(phases: [UITouch.Phase]) -> Int {
            phases.filter { $0 != .ended && $0 != .cancelled }.count
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            guard state == .possible else { return }
            let liveAll = event.allTouches.map { Self.activeTouchCount(phases: $0.map(\.phase)) } ?? touches.count
            let total = max(touches.count, liveAll)
            if Self.acceptsPrimaryPress(touchCount: touches.count, totalTouches: total, buttonMask: event.buttonMask) {
                // Discrete immediate recognition: fires on press-down AND auto-resets to `.possible` without waiting
                // for a `touchesEnded` that SwiftUI view updates might drop.
                state = .recognized
            } else {
                state = .failed
            }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            if state == .possible { state = .cancelled }
        }

        override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }

    func makeUIGestureRecognizer(context: Context) -> Recognizer { Recognizer() }

    func handleUIGestureRecognizerAction(_ recognizer: Recognizer, context: Context) {
        switch recognizer.state {
        case .recognized: onDown()
        case .cancelled, .failed: onUp()
        default: break
        }
    }
}

final class BarGestureSimultaneousDelegate: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// A secondary click (trackpad / mouse right button) or a two-finger tap.
struct BarSecondaryClick: UIGestureRecognizerRepresentable {
    var twoFingerTap = false
    let action: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> BarGestureSimultaneousDelegate {
        BarGestureSimultaneousDelegate()
    }

    final class NonBlockingTap: UITapGestureRecognizer {
        override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    }

    func makeUIGestureRecognizer(context: Context) -> NonBlockingTap {
        let tap = NonBlockingTap()
        if twoFingerTap {
            tap.numberOfTouchesRequired = 2
            tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        } else {
            tap.buttonMaskRequired = .secondary
        }
        tap.cancelsTouchesInView = true
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        tap.delegate = context.coordinator
        return tap
    }
    func handleUIGestureRecognizerAction(_ recognizer: NonBlockingTap, context: Context) {
        if recognizer.state == .ended { action() }
    }
}

/// Trackpad / wheel scrolling over a bar widget. Reports vertical deltas (points); fingers moving up are positive next.
struct BarScrollWheel: UIGestureRecognizerRepresentable {
    let onDelta: (Double) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> BarGestureSimultaneousDelegate {
        BarGestureSimultaneousDelegate()
    }

    final class NonBlockingPan: UIPanGestureRecognizer {
        override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    }

    func makeUIGestureRecognizer(context: Context) -> NonBlockingPan {
        let pan = NonBlockingPan()
        pan.allowedScrollTypesMask = [.continuous, .discrete]
        pan.allowedTouchTypes = []
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.delegate = context.coordinator
        return pan
    }
    func handleUIGestureRecognizerAction(_ recognizer: NonBlockingPan, context: Context) {
        guard recognizer.state == .changed || recognizer.state == .ended else { return }
        let t = recognizer.translation(in: recognizer.view)
        recognizer.setTranslation(.zero, in: recognizer.view)
        if t.y != 0 { onDelta(Double(-t.y)) }
    }
}

extension View {
    /// Captures pointer right-click (via `SecondaryClickCatcher` hit-testing so the underlying primary button/tap
    /// never sees secondary-button clicks) as well as a two-finger direct touch tap on touchscreen iPads.
    func barSecondaryClick(_ action: @escaping () -> Void) -> some View {
        onSecondaryClick { _ in action() }
            .gesture(BarSecondaryClick(twoFingerTap: true, action: action))
    }
}
