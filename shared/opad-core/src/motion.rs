//! Shared Omarchy 4.6 motion contract, matching `App/StockMotion.swift` verbatim.
//!
//! Every curve, duration, travel distance, and scale is single-sourced here and
//! exported to both Swift and Kotlin via UniFFI. When `reduce_motion` is true
//! (or animations are disabled), every duration and travel distance cuts to 0.

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MotionCurve {
    pub x1: f64,
    pub y1: f64,
    pub x2: f64,
    pub y2: f64,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MotionLeaf {
    pub duration_ms: u32,
    pub curve: MotionCurve,
    pub travel_dp: f64,
    pub scale_from: f64,
    pub scale_to: f64,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct LockShakeKeyframe {
    pub offset_dp: f64,
    pub duration_ms: u32,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct UiMotionSpec {
    pub reduce_motion: bool,
    pub windows_in: MotionLeaf,
    pub windows_out: MotionLeaf,
    pub fade_in: MotionLeaf,
    pub fade_out: MotionLeaf,
    pub workspace_slide: MotionLeaf,
    pub bar_press: MotionLeaf,
    pub dock_hover: MotionLeaf,
    pub cover_out: MotionLeaf,
    pub dock_tuck_out: MotionLeaf,
    pub dock_tuck_in: MotionLeaf,
    pub dock_shift: MotionLeaf,
    pub notification_in: MotionLeaf,
    pub notification_out: MotionLeaf,
    pub welcome_toast_stagger_ms: u32,
    pub arrow_in: MotionLeaf,
    pub onboarding_bob: MotionLeaf,
    pub splash_reveal: MotionLeaf,
    pub splash_quick_fade: MotionLeaf,
    pub bar_panel_in: MotionLeaf,
    pub bar_panel_out: MotionLeaf,
    pub power_bar_fill: MotionLeaf,
    pub wallpaper_cut: MotionLeaf,
    pub wallpaper_slant_slope: f64,
    pub windows: MotionLeaf,
    pub border: MotionLeaf,
    pub layers_in: MotionLeaf,
    pub layers_out: MotionLeaf,
    pub fade_layers_in: MotionLeaf,
    pub fade_layers_out: MotionLeaf,
    pub lock_shake: Vec<LockShakeKeyframe>,
}

const QUINT: MotionCurve = MotionCurve { x1: 0.23, y1: 1.0, x2: 0.32, y2: 1.0 };
const ALMOST_LINEAR: MotionCurve = MotionCurve { x1: 0.5, y1: 0.5, x2: 0.75, y2: 1.0 };
const LINEAR: MotionCurve = MotionCurve { x1: 0.0, y1: 0.0, x2: 1.0, y2: 1.0 };
const OUT_CUBIC: MotionCurve = MotionCurve { x1: 0.33, y1: 1.0, x2: 0.68, y2: 1.0 };
const EASE_OUT: MotionCurve = MotionCurve { x1: 0.22, y1: 1.0, x2: 0.36, y2: 1.0 };
const EASE_IN_OUT: MotionCurve = MotionCurve { x1: 0.42, y1: 0.0, x2: 0.58, y2: 1.0 };

fn leaf(
    reduce_motion: bool,
    duration_ms: u32,
    curve: MotionCurve,
    travel_dp: f64,
    scale_from: f64,
    scale_to: f64,
) -> MotionLeaf {
    if reduce_motion {
        MotionLeaf {
            duration_ms: 0,
            curve,
            travel_dp: 0.0,
            scale_from: scale_to,
            scale_to,
        }
    } else {
        MotionLeaf {
            duration_ms,
            curve,
            travel_dp,
            scale_from,
            scale_to,
        }
    }
}

/// Returns the complete Omarchy 4.6 motion table matching `App/StockMotion.swift`.
/// When `reduce_motion` is true, every duration and travel distance cuts to 0.
#[uniffi::export]
pub fn ui_motion_spec(reduce_motion: bool) -> UiMotionSpec {
    let lock_shake = if reduce_motion {
        vec![
            LockShakeKeyframe { offset_dp: 0.0, duration_ms: 0 },
            LockShakeKeyframe { offset_dp: 0.0, duration_ms: 0 },
            LockShakeKeyframe { offset_dp: 0.0, duration_ms: 0 },
            LockShakeKeyframe { offset_dp: 0.0, duration_ms: 0 },
            LockShakeKeyframe { offset_dp: 0.0, duration_ms: 0 },
        ]
    } else {
        vec![
            LockShakeKeyframe { offset_dp: -14.0, duration_ms: 45 },
            LockShakeKeyframe { offset_dp: 12.0, duration_ms: 65 },
            LockShakeKeyframe { offset_dp: -8.0, duration_ms: 55 },
            LockShakeKeyframe { offset_dp: 4.0, duration_ms: 45 },
            LockShakeKeyframe { offset_dp: 0.0, duration_ms: 40 },
        ]
    };

    UiMotionSpec {
        reduce_motion,
        windows_in: leaf(reduce_motion, 328, QUINT, 0.0, 0.87, 1.0),
        windows_out: leaf(reduce_motion, 119, LINEAR, 0.0, 1.0, 0.87),
        fade_in: leaf(reduce_motion, 138, ALMOST_LINEAR, 0.0, 1.0, 1.0),
        fade_out: leaf(reduce_motion, 117, ALMOST_LINEAR, 0.0, 1.0, 1.0),
        workspace_slide: leaf(reduce_motion, 240, QUINT, 0.0, 1.0, 1.0),
        bar_press: leaf(reduce_motion, 160, QUINT, 0.0, 1.0, 0.90),
        dock_hover: leaf(reduce_motion, 120, OUT_CUBIC, 0.0, 1.0, 1.15),
        cover_out: leaf(reduce_motion, 420, OUT_CUBIC, 0.0, 1.0, 1.0),
        dock_tuck_out: leaf(reduce_motion, 156, OUT_CUBIC, 51.0, 1.0, 1.0),
        dock_tuck_in: leaf(reduce_motion, 180, OUT_CUBIC, 51.0, 1.0, 1.0),
        dock_shift: leaf(reduce_motion, 150, QUINT, 0.0, 1.0, 1.0),
        notification_in: leaf(reduce_motion, 250, EASE_OUT, 24.0, 1.0, 1.0),
        notification_out: leaf(reduce_motion, 200, EASE_OUT, 24.0, 1.0, 1.0),
        welcome_toast_stagger_ms: if reduce_motion { 0 } else { 140 },
        arrow_in: leaf(reduce_motion, 420, EASE_OUT, 14.0, 1.0, 1.0),
        onboarding_bob: leaf(reduce_motion, 900, EASE_IN_OUT, 4.0, 1.0, 1.0),
        splash_reveal: leaf(reduce_motion, 1100, EASE_OUT, 0.0, 0.98, 1.0),
        splash_quick_fade: leaf(reduce_motion, 220, OUT_CUBIC, 0.0, 1.0, 1.0),
        bar_panel_in: leaf(reduce_motion, 180, QUINT, 0.0, 0.97, 1.0),
        bar_panel_out: leaf(reduce_motion, 120, QUINT, 0.0, 1.0, 0.97),
        power_bar_fill: leaf(reduce_motion, 320, OUT_CUBIC, 0.0, 1.0, 1.0),
        wallpaper_cut: leaf(reduce_motion, 840, OUT_CUBIC, 0.0, 1.0, 1.0),
        wallpaper_slant_slope: -0.18,
        windows: leaf(reduce_motion, 303, QUINT, 0.0, 1.0, 1.0),
        border: leaf(reduce_motion, 431, QUINT, 0.0, 1.0, 1.0),
        layers_in: leaf(reduce_motion, 320, QUINT, 0.0, 1.0, 1.0),
        layers_out: leaf(reduce_motion, 120, LINEAR, 0.0, 1.0, 1.0),
        fade_layers_in: leaf(reduce_motion, 143, ALMOST_LINEAR, 0.0, 1.0, 1.0),
        fade_layers_out: leaf(reduce_motion, 111, ALMOST_LINEAR, 0.0, 1.0, 1.0),
        lock_shake,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    #[test]
    fn reduce_motion_cuts_all_durations_and_travels_to_zero() {
        let m = ui_motion_spec(true);
        assert!(m.reduce_motion);
        for leaf in [
            &m.windows_in,
            &m.windows_out,
            &m.fade_in,
            &m.fade_out,
            &m.workspace_slide,
            &m.bar_press,
            &m.dock_hover,
            &m.cover_out,
            &m.dock_tuck_out,
            &m.dock_tuck_in,
            &m.dock_shift,
            &m.notification_in,
            &m.notification_out,
            &m.arrow_in,
            &m.onboarding_bob,
            &m.splash_reveal,
            &m.splash_quick_fade,
            &m.bar_panel_in,
            &m.bar_panel_out,
            &m.power_bar_fill,
            &m.wallpaper_cut,
            &m.windows,
            &m.border,
            &m.layers_in,
            &m.layers_out,
            &m.fade_layers_in,
            &m.fade_layers_out,
        ] {
            assert_eq!(leaf.duration_ms, 0);
            assert_eq!(leaf.travel_dp, 0.0);
        }
        assert_eq!(m.welcome_toast_stagger_ms, 0);
        for kf in &m.lock_shake {
            assert_eq!(kf.duration_ms, 0);
            assert_eq!(kf.offset_dp, 0.0);
        }
    }

    #[test]
    fn matches_stock_motion_swift_verbatim() {
        let root = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../..");
        let stock_path = root.join("App/StockMotion.swift");
        if !stock_path.is_file() {
            return;
        }
        let stock = std::fs::read_to_string(&stock_path).expect("read App/StockMotion.swift");
        let notif = std::fs::read_to_string(root.join("Core/NotificationDelivery.swift")).expect("read NotificationDelivery.swift");
        let onb = std::fs::read_to_string(root.join("Core/TerminalOnboarding.swift")).expect("read TerminalOnboarding.swift");
        let splash = std::fs::read_to_string(root.join("Core/SplashModel.swift")).expect("read SplashModel.swift");
        let wp = std::fs::read_to_string(root.join("Core/WallpaperTransition.swift")).expect("read WallpaperTransition.swift");
        let bar = std::fs::read_to_string(root.join("Core/BarModel.swift")).expect("read BarModel.swift");
        let lock = std::fs::read_to_string(root.join("Core/LockScreenModel.swift")).expect("read LockScreenModel.swift");

        let m = ui_motion_spec(false);
        assert!(stock.contains("timingCurve(0.23, 1, 0.32, 1"));
        assert!(stock.contains("timingCurve(0.5, 0.5, 0.75, 1"));
        assert!(stock.contains("timingCurve(0.33, 1, 0.68, 1"));
        assert!(stock.contains("timingCurve(0.22, 1, 0.36, 1"));

        assert!(stock.contains("windowsIn: Animation? { quint(328) }"));
        assert_eq!(m.windows_in.duration_ms, 328);
        assert!(stock.contains("windowsOut: Animation? { linear(119) }"));
        assert_eq!(m.windows_out.duration_ms, 119);
        assert!(stock.contains("fadeIn: Animation? { almostLinear(138) }"));
        assert_eq!(m.fade_in.duration_ms, 138);
        assert!(stock.contains("fadeOut: Animation? { almostLinear(117) }"));
        assert_eq!(m.fade_out.duration_ms, 117);
        assert!(stock.contains("workspaceSlide: Animation? { quint(240) }"));
        assert_eq!(m.workspace_slide.duration_ms, 240);
        assert!(stock.contains("barPress: Animation? { quint(160) }"));
        assert_eq!(m.bar_press.duration_ms, 160);
        assert!(stock.contains("dockHover: Animation? { enabled ? .timingCurve(0.33, 1, 0.68, 1, duration: 0.12)"));
        assert_eq!(m.dock_hover.duration_ms, 120);
        assert!(stock.contains("dockTuckOut: Animation? { enabled ? .timingCurve(0.33, 1, 0.68, 1, duration: 0.156)"));
        assert_eq!(m.dock_tuck_out.duration_ms, 156);
        assert!(stock.contains("dockTuckIn: Animation? { enabled ? .timingCurve(0.33, 1, 0.68, 1, duration: 0.18)"));
        assert_eq!(m.dock_tuck_in.duration_ms, 180);
        assert!(stock.contains("dockShift: Animation? { quint(150) }"));
        assert_eq!(m.dock_shift.duration_ms, 150);
        assert!(stock.contains("windows: Animation? { quint(303) }"));
        assert_eq!(m.windows.duration_ms, 303);
        assert!(stock.contains("border: Animation? { quint(431) }"));
        assert_eq!(m.border.duration_ms, 431);
        assert!(stock.contains("layersIn: Animation? { quint(320) }"));
        assert_eq!(m.layers_in.duration_ms, 320);
        assert!(stock.contains("layersOut: Animation? { linear(120) }"));
        assert_eq!(m.layers_out.duration_ms, 120);
        assert!(stock.contains("fadeLayersIn: Animation? { almostLinear(143) }"));
        assert_eq!(m.fade_layers_in.duration_ms, 143);
        assert!(stock.contains("fadeLayersOut: Animation? { almostLinear(111) }"));
        assert_eq!(m.fade_layers_out.duration_ms, 111);

        assert!(notif.contains("arriveMilliseconds = 250"));
        assert_eq!(m.notification_in.duration_ms, 250);
        assert_eq!(m.notification_in.travel_dp, 24.0);
        assert!(notif.contains("leaveMilliseconds = 200"));
        assert_eq!(m.notification_out.duration_ms, 200);
        assert!(onb.contains("arrowRise: CGFloat = 14"));
        assert_eq!(m.arrow_in.travel_dp, 14.0);
        assert!(onb.contains("arrowInMilliseconds = 420"));
        assert_eq!(m.arrow_in.duration_ms, 420);
        assert!(splash.contains("fadeMilliseconds = 420"));
        assert_eq!(m.cover_out.duration_ms, 420);
        assert!(splash.contains("revealMilliseconds = 1100"));
        assert_eq!(m.splash_reveal.duration_ms, 1100);
        assert!(splash.contains("snappyRevealMilliseconds = 220"));
        assert_eq!(m.splash_quick_fade.duration_ms, 220);
        assert!(splash.contains("welcomeToastStaggerMilliseconds = 140"));
        assert_eq!(m.welcome_toast_stagger_ms, 140);
        assert!(wp.contains("durationMilliseconds = 840"));
        assert_eq!(m.wallpaper_cut.duration_ms, 840);
        assert!(bar.contains("inMilliseconds: Double = 180"));
        assert_eq!(m.bar_panel_in.duration_ms, 180);
        assert!(bar.contains("outMilliseconds: Double = 120"));
        assert_eq!(m.bar_panel_out.duration_ms, 120);
        assert!(bar.contains("fillMilliseconds: Double = 320"));
        assert_eq!(m.power_bar_fill.duration_ms, 320);
        assert!(lock.contains("[(-14, 45), (12, 65), (-8, 55), (4, 45), (0, 40)]"));
        assert_eq!(m.lock_shake.iter().map(|k| k.duration_ms).sum::<u32>(), 250);
    }
}
