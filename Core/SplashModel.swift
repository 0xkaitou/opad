import CoreGraphics
import Foundation

/// Startup cover geometry and colour, ported from Omarchy 4.6 `shell/startup-cover.qml` and `default/splash/ui/Logo.qml`.
enum SplashModel {
    /// Wordmark `logo.svg` is 81 x 19 of 15-unit pixels.
    static let wordmarkAspect: CGFloat = 19.0 / 81.0
    static let barWidth: CGFloat = 300, barHeight: CGFloat = 10
    /// Cover fade-out (`coverOpacity`, 420 ms OutCubic).
    static let fadeMilliseconds = 420

    /// How long the cover stays up before it lifts. Only the very first launch lingers, so the boot reads as a boot;
    /// every later launch (and every test) lifts the cover the moment the desktop mounts.
    static let firstBootDwellMilliseconds = 2800
    static let coldBootDwellMilliseconds = 0
    static func minimumDwellMilliseconds(firstBoot: Bool, testLaunch: Bool) -> Int {
        testLaunch || !firstBoot ? 0 : firstBootDwellMilliseconds
    }

    /// The cinematic lens-focus reveal is the first boot's alone (with motion on, outside tests); later launches lift
    /// the cover with a quick plain fade of `snappyRevealMilliseconds`, with no blur, scale or desktop defocus.
    static let snappyRevealMilliseconds = 220
    static func usesCinematicReveal(firstBoot: Bool, motionEnabled: Bool, testLaunch: Bool) -> Bool {
        firstBoot && motionEnabled && !testLaunch
    }

    /// The lens-focus reveal: the cover dissolves (fades, blurs to `splashExitBlur`, lifts to `splashExitScale`) while
    /// the desktop beneath racks from a soft defocus (`desktopDefocusScale`, blurred) into sharp focus, both over
    /// `revealMilliseconds`. Reduce Motion and tests cut instead.
    static let revealMilliseconds = 1100
    static let splashExitBlur: Double = 20, splashExitScale: Double = 1.04
    static let desktopDefocusBlur: Double = 22, desktopDefocusScale: Double = 0.98

    /// First boot breathes before it teaches: once the reveal has settled the desktop stays clean (wallpaper, Waybar,
    /// Dock) for `firstRunCleanPauseMilliseconds`, then the welcome toasts glide in, and the Dock's Terminal arrow
    /// follows a beat later. Both are immediate under tests and Reduce Motion (`choreographed` false).
    static let firstRunCleanPauseMilliseconds = 1500
    /// 1500 ms clean pause + 140 ms toast stagger + 250 ms toast arrive (~1890 ms) + ~2.2 s calm breathing pause.
    static let firstRunArrowDelayMilliseconds = 4100
    static func firstRunToastDelayMilliseconds(choreographed: Bool) -> Int { choreographed ? firstRunCleanPauseMilliseconds : 0 }
    static func firstRunArrowDelayMilliseconds(choreographed: Bool) -> Int { choreographed ? firstRunArrowDelayMilliseconds : 0 }
    /// The two welcome toasts glide down one after the other, 140 ms apart, like real Omarchy notifications.
    static let welcomeToastStaggerMilliseconds = 140
    static func welcomeToastStaggerMilliseconds(choreographed: Bool) -> Int { choreographed ? welcomeToastStaggerMilliseconds : 0 }

    /// The progress bar across the dwell, like a real OS boot that never stalls: a confident surge from 0.15 to 0.72
    /// over 55 % of the dwell, a steady load to 0.94 over the next 33 %, and a crisp finish to 1 in the last 12 %,
    /// right into the reveal.
    static let progressStart = 0.15, progressMounted = 0.72, progressLoaded = 0.94, progressDone = 1.0
    struct SweepLeg: Equatable { var progress: Double; var startMilliseconds: Int; var durationMilliseconds: Int }
    static func sweep(dwellMilliseconds dwell: Int) -> [SweepLeg] {
        guard dwell > 0 else { return [SweepLeg(progress: progressDone, startMilliseconds: 0, durationMilliseconds: 0)] }
        let first = dwell * 55 / 100, second = dwell * 33 / 100
        return [SweepLeg(progress: progressMounted, startMilliseconds: 0, durationMilliseconds: first),
                SweepLeg(progress: progressLoaded, startMilliseconds: first, durationMilliseconds: second),
                SweepLeg(progress: progressDone, startMilliseconds: first + second, durationMilliseconds: dwell - first - second)]
    }

    /// `width: Math.min(810, Math.max(0, parent.width - 80))`, `height: width * 19 / 81`.
    static func wordmarkSize(containerWidth: CGFloat) -> CGSize {
        let w = min(810, max(0, containerWidth - 80))
        return CGSize(width: w, height: w * wordmarkAspect)
    }

    /// The bar sits `40 + (48 - 10) / 2` = 59 below the wordmark; the pair is centred as one `anchors.centerIn` logo plus
    /// the bar hanging below it, so the wordmark's centre is the screen's centre.
    static let barGap: CGFloat = 40 + (48 - 10) / 2

    /// Five hue bands from the accent, rows 0..4, 5..6, 7..10, 11..13, 14..18 of the 19-row grid
    /// (`omarchy-theme-set-splash-icon`). Colours are RGB 0...1.
    struct Band: Equatable { var start: Int; var end: Int; var rgb: [Double] }
    static func bands(accent r: Double, _ g: Double, _ b: Double) -> [Band] {
        let (h, s, l) = hsl(r, g, b)
        let mid = max(0.45, min(0.72, l))
        func c(_ sat: Double, _ light: Double) -> [Double] { rgb(h, sat, light) }
        return [
            Band(start: 0, end: 5, rgb: c(s, min(0.92, mid + (1 - mid) * 0.62))),
            Band(start: 5, end: 7, rgb: c(s, min(0.84, mid + (1 - mid) * 0.30))),
            Band(start: 7, end: 11, rgb: c(s, mid)),
            Band(start: 11, end: 14, rgb: c(s * 0.65, max(0.28, mid * 0.66))),
            Band(start: 14, end: 19, rgb: c(s * 0.50, max(0.18, mid * 0.38)))
        ]
    }

    static func hsl(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let mx = max(r, g, b), mn = min(r, g, b), l = (mx + mn) / 2, d = mx - mn
        guard d > 0 else { return (0, 0, l) }
        let s = d / (1 - abs(2 * l - 1))
        var h: Double
        if mx == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6) }
        else if mx == g { h = (b - r) / d + 2 }
        else { h = (r - g) / d + 4 }
        h /= 6; if h < 0 { h += 1 }
        return (h, s, l)
    }
    static func rgb(_ h: Double, _ s: Double, _ l: Double) -> [Double] {
        let c = (1 - abs(2 * l - 1)) * s, x = c * (1 - abs((h * 6).truncatingRemainder(dividingBy: 2) - 1)), m = l - c / 2
        let (r, g, b): (Double, Double, Double)
        switch Int(h * 6) % 6 {
        case 0: (r, g, b) = (c, x, 0)
        case 1: (r, g, b) = (x, c, 0)
        case 2: (r, g, b) = (0, c, x)
        case 3: (r, g, b) = (0, x, c)
        case 4: (r, g, b) = (x, 0, c)
        default: (r, g, b) = (c, 0, x)
        }
        return [r + m, g + m, b + m]
    }
}

/// Omarchy's two stock first-run toasts (`install/user/first-run/welcome.sh`, i18n `firstRun.*`), worded as upstream
/// does ("Super"), with OPad's default Super key (⌥) named. Upstream posts them `-u critical` (sticky until clicked) with `--exec`: the theme toast opens
/// the theme picker and the keybindings toast the cheat sheet, so here they are persistent and carry a palette action.
enum FirstRunToasts {
    struct Toast: Equatable { var key: String; var title: String; var body: String; var glyph: String; var action: String }
    static let all: [Toast] = [
        Toast(key: "first-run-theme", title: "Try a different theme", body: "Change it any time with Super (⌥) + Ctrl + T",
              glyph: "\u{F0E0C}", action: "Themes"),
        // md-keyboard, the glyph the palette's Keybindings row uses (PaletteIcons).
        Toast(key: "first-run-keybindings", title: "Learn Keybindings", body: "Super (⌥) + K for cheatsheet.\nSuper (⌥) + Space for Omarchy Menu.",
              glyph: "\u{F030C}", action: "Keybindings")
    ]
    static let keys: Set<String> = Set(all.map(\.key))

    /// R24i n P1-2: the tips sat over the top-right of the first window (a note's text) until tapped. The first key
    /// typed into a window means they were seen: they go.
    static func dismissedByTyping(_ visible: [ToastNotification]) -> [UUID] {
        visible.filter { $0.replaceKey.map(keys.contains) == true }.map(\.id)
    }
}
