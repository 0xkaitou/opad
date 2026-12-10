import SwiftUI
import UIKit

/// Hyprland animation leaves from the stock Omarchy looknfeel.lua.
enum StockMotion {
    static let preference = "animations.enabled"

    static var enabled: Bool {
        !UIAccessibility.isReduceMotionEnabled &&
        (UserDefaults.standard.object(forKey: preference) as? Bool ?? true)
    }

    private static func quint(_ milliseconds: Double) -> Animation? {
        enabled ? .timingCurve(0.23, 1, 0.32, 1, duration: milliseconds / 1000) : nil
    }
    private static func almostLinear(_ milliseconds: Double) -> Animation? {
        enabled ? .timingCurve(0.5, 0.5, 0.75, 1, duration: milliseconds / 1000) : nil
    }
    private static func linear(_ milliseconds: Double) -> Animation? {
        enabled ? .linear(duration: milliseconds / 1000) : nil
    }

    static var windowsIn: Animation? { quint(328) }
    static var windowsOut: Animation? { linear(119) }
    static var fadeIn: Animation? { almostLinear(138) }
    static var fadeOut: Animation? { almostLinear(117) }
    /// Owner-approved exception to the stock fade-only table: the classic workspace slide (quint ease-out, 240 ms).
    static var workspaceSlide: Animation? { quint(240) }
    /// Upstream `WidgetButton.qml` pressScale: 160 ms, `Style.easeOut` (0.23, 1, 0.32, 1).
    static var barPress: Animation? { quint(160) }
    /// Approved leaf: dock icon pointer-hover grow (`DockWindow.qml` scale 1.15, 120 ms Easing.OutCubic).
    static var dockHover: Animation? { enabled ? .timingCurve(0.33, 1, 0.68, 1, duration: 0.12) : nil }
    /// Approved leaf: upstream startup cover fade-out (`startup-cover.qml` coverOpacity: 420 ms OutCubic) and its progress bar.
    static var coverOut: Animation? { enabled ? .timingCurve(0.33, 1, 0.68, 1, duration: Double(SplashModel.fadeMilliseconds) / 1000) : nil }
    /// Approved leaves: upstream dock auto-hide slide (`DockWindow.qml` tuckMotion: 156 ms out, 180 ms in, OutCubic) and
    /// neighbour shift while an icon is dragged (150 ms, Style.easeOut). Offsets only, on the dock body.
    static var dockTuckOut: Animation? { enabled ? .timingCurve(0.33, 1, 0.68, 1, duration: 0.156) : nil }
    static var dockTuckIn: Animation? { enabled ? .timingCurve(0.33, 1, 0.68, 1, duration: 0.18) : nil }
    static var dockShift: Animation? { quint(150) }
    /// Approved leaves: Omarchy 4.6 notification cards (`notifications/Service.qml:469-474`): drop 24 pt in over 250 ms
    /// (`arriveDuration`, Style.easeOut) and rise 24 pt out over 200 ms (`leaveDuration`). Offset and opacity only.
    static var notificationIn: Animation? {
        enabled ? .timingCurve(0.22, 1, 0.36, 1, duration: Double(NotificationDeckLayout.arriveMilliseconds) / 1000) : nil
    }
    static var notificationOut: Animation? {
        enabled ? .timingCurve(0.22, 1, 0.36, 1, duration: Double(NotificationDeckLayout.leaveMilliseconds) / 1000) : nil
    }
    /// Approved leaf (OPad first run): the Dock Terminal arrow rises 14 pt out of the Dock's edge and fades in, 420 ms.
    static var arrowIn: Animation? {
        enabled ? .timingCurve(0.22, 1, 0.36, 1, duration: Double(TerminalOnboarding.arrowInMilliseconds) / 1000) : nil
    }
    /// Approved leaf (OPad first run): the Dock Terminal arrow's 4 pt bob, 900 ms each way. Off with reduced motion.
    /// The startup cover's progress sweep, one leg of `SplashModel.sweep` (ease in-out, so the two legs read as one fill).
    static func splashSweep(_ milliseconds: Int) -> Animation? {
        enabled && milliseconds > 0 ? .timingCurve(0.45, 0, 0.55, 1, duration: Double(milliseconds) / 1000) : nil
    }
    /// Approved leaf: the splash-to-desktop lens-focus reveal (`SplashModel.revealMilliseconds`), an Apple-style
    /// exponential ease-out with no bounce, 1.1 s. Cover dissolve and desktop focus share it so they move in lockstep.
    static var splashReveal: Animation? {
        enabled ? .timingCurve(0.22, 1, 0.36, 1, duration: Double(SplashModel.revealMilliseconds) / 1000) : nil
    }
    /// Approved leaf: later launches lift the boot cover with a quick plain fade (`SplashModel.snappyRevealMilliseconds`).
    static var splashQuickFade: Animation? {
        enabled ? .timingCurve(0.33, 1, 0.68, 1, duration: Double(SplashModel.snappyRevealMilliseconds) / 1000) : nil
    }
    static var onboardingBob: Animation? { enabled ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true) : nil }
    /// Approved leaf: upstream bar panel morph (`PopupCard` opacity + scale 0.97 -> 1, 180 ms in / 120 ms out, Style.easeOut).
    static var barPanelIn: Animation? { quint(BarPanelLayout.inMilliseconds) }
    static var barPanelOut: Animation? { quint(BarPanelLayout.outMilliseconds) }
    /// Approved leaf: upstream power panel battery bar fill (`barFill` Behavior on width, 320 ms Easing.OutCubic).
    static var powerBarFill: Animation? {
        enabled ? .timingCurve(0.33, 1, 0.68, 1, duration: PowerPanelModel.fillMilliseconds / 1000) : nil
    }
    /// Approved leaf: Omarchy 4.6 slanted diagonal wallpaper curtain-cut (`Background.qml:595-612`,
    /// `BackgroundIntro.qml:248-255`: 840 ms Easing.OutCubic, bezier 0.33, 1, 0.68, 1). Reduce Motion cuts.
    static var wallpaperCut: Animation? {
        enabled ? .timingCurve(0.33, 1, 0.68, 1, duration: Double(WallpaperTransition.durationMilliseconds) / 1000) : nil
    }
    static var windows: Animation? { quint(303) }
    static var border: Animation? { quint(431) }
    static var layersIn: Animation? { quint(320) }
    static var layersOut: Animation? { linear(120) }
    static var fadeLayersIn: Animation? { almostLinear(143) }
    static var fadeLayersOut: Animation? { almostLinear(111) }
}

extension View {
    /// Scope each animation to one render effect. Keyboard input, titles and web content
    /// inside the window must never inherit a frame, scale or layer-fade animation.
    func stockWindow(visible: Bool, anchor: UnitPoint = .center) -> some View {
        self
            .animation(visible ? StockMotion.windowsIn : StockMotion.windowsOut) { view in
                view.scaleEffect(visible ? 1 : 0.87, anchor: anchor)
            }
            .animation(visible ? StockMotion.fadeIn : StockMotion.fadeOut) { view in
                view.opacity(visible ? 1 : 0)
            }
    }

    func stockLayer(visible: Bool) -> some View {
        self
            .animation(visible ? StockMotion.layersIn : StockMotion.layersOut) { view in
                view.opacity(visible ? 1 : 0)
            }
            .animation(visible ? StockMotion.fadeLayersIn : StockMotion.fadeLayersOut) { view in
                view.opacity(visible ? 1 : 0)
            }
    }
}

/// SwiftUI retains a removed view through its animated transition while releasing
/// its native surface on completion. Hidden workspaces never use this transition.
struct StockWindowTransition: Transition {
    /// Where the scale is centred; a page-sized window container passes its window's centre (R22f w-NEW-E1).
    var anchor: UnitPoint = .center
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.stockWindow(visible: phase.isIdentity, anchor: anchor)
    }
}

struct StockLayerTransition: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.stockLayer(visible: phase.isIdentity)
    }
}

/// Bar dropdown morph: opacity and a 0.97 scale anchored on the bar icon (`anchor` is a unit point inside the card).
struct BarPanelTransition: Transition {
    var anchor: UnitPoint = .top
    func body(content: Content, phase: TransitionPhase) -> some View {
        let visible = phase.isIdentity
        content.animation(visible ? StockMotion.barPanelIn : StockMotion.barPanelOut) { view in
            view.opacity(visible ? 1 : 0).scaleEffect(visible ? 1 : BarPanelLayout.morphScale, anchor: anchor)
        }
    }
}
