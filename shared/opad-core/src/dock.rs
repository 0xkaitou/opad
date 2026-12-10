use crate::wm::{WmRect, WmTileState};
use std::collections::HashMap;

/// Omarchy 4.6 DockWindow.qml constants (SHARED-WM-CONTRACT §4).
pub const DOCK_ICON_SIZE: f64 = 36.0;
pub const DOCK_ICON_INSET: f64 = 6.0;
pub const DOCK_SLOT_SIZE: f64 = DOCK_ICON_SIZE + DOCK_ICON_INSET * 2.0; // 48.0
pub const DOCK_SHELF_HEIGHT: f64 = 44.0;
pub const DOCK_EDGE_GAP: f64 = 3.0;
pub const DOCK_RESERVED_THICKNESS: f64 = DOCK_EDGE_GAP + DOCK_SLOT_SIZE; // 51.0

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq)]
pub enum DockPositionMode {
    Bottom,
    Left,
    Right,
    Top,
}

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq)]
pub enum DockVisibilityMode {
    Always,
    FirstApp,
    Hidden,
    Off,
}

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq)]
pub enum DockBackgroundMode {
    Auto,
    Glassy,
    None,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct DockGeometry {
    pub icon_size: f64,
    pub icon_inset: f64,
    pub slot_size: f64,
    pub shelf_height: f64,
    pub edge_gap: f64,
    pub reserved_thickness: f64,
    pub strip_width: f64,
    pub strip_height: f64,
    pub origin_x: f64,
    pub origin_y: f64,
    pub shows_shelf: bool,
    pub tucked: bool,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct DockEntry {
    pub id: String,
    pub kind: String,
    pub title: String,
    pub pinned: bool,
    pub running_count: u32,
    pub minimized: bool,
    pub is_apps_slot: bool,
}

#[uniffi::export]
pub fn dock_default_pinned() -> Vec<String> {
    vec![
        "terminal".to_string(),
        "web".to_string(),
        "notes".to_string(),
        "files".to_string(),
        "pencil".to_string(),
        "settings".to_string(),
    ]
}

#[uniffi::export]
pub fn dock_parse_position(raw: Option<String>) -> DockPositionMode {
    match raw.as_deref().map(|s| s.trim().to_ascii_lowercase()).as_deref() {
        Some("left") => DockPositionMode::Left,
        Some("right") => DockPositionMode::Right,
        Some("top") => DockPositionMode::Top,
        _ => DockPositionMode::Bottom,
    }
}

#[uniffi::export]
pub fn dock_parse_visibility(raw: Option<String>, autohide: Option<bool>) -> DockVisibilityMode {
    match raw.as_deref().map(|s| s.trim().to_ascii_lowercase()).as_deref() {
        Some("always") => DockVisibilityMode::Always,
        Some("first-app") => DockVisibilityMode::FirstApp,
        Some("hidden") => DockVisibilityMode::Hidden,
        Some("off") => DockVisibilityMode::Off,
        _ => {
            if autohide == Some(true) {
                DockVisibilityMode::Hidden
            } else {
                DockVisibilityMode::FirstApp
            }
        }
    }
}

#[uniffi::export]
pub fn dock_parse_background(raw: Option<String>, backdrop: Option<bool>) -> DockBackgroundMode {
    match raw.as_deref().map(|s| s.trim().to_ascii_lowercase()).as_deref() {
        Some("auto") => DockBackgroundMode::Auto,
        Some("glassy") => DockBackgroundMode::Glassy,
        Some("none") => DockBackgroundMode::None,
        _ => match backdrop {
            Some(false) => DockBackgroundMode::None,
            Some(true) => DockBackgroundMode::Glassy,
            None => DockBackgroundMode::Auto,
        },
    }
}

/// True when the dock is tucked off-edge (SHARED-WM-CONTRACT §4).
#[uniffi::export]
pub fn dock_is_tucked(
    visibility: DockVisibilityMode,
    occupied: bool,
    fullscreen: bool,
    revealed: bool,
) -> bool {
    match visibility {
        DockVisibilityMode::Off => true,
        DockVisibilityMode::Always => fullscreen && !revealed,
        DockVisibilityMode::FirstApp => (occupied || fullscreen) && !revealed,
        DockVisibilityMode::Hidden => !revealed,
    }
}

/// True when the 44 pt translucent glassy shelf draws behind the dock icons.
#[uniffi::export]
pub fn dock_shows_shelf(background: DockBackgroundMode, occupied: bool) -> bool {
    match background {
        DockBackgroundMode::Glassy => true,
        DockBackgroundMode::None => false,
        DockBackgroundMode::Auto => occupied,
    }
}

/// Computes exact Omarchy 4.6 Dock geometry centered on its edge inside `bounds`.
/// `item_count` is the total slot count (including slot 0 = Apps 3x3 grid).
#[uniffi::export]
pub fn dock_compute_geometry(
    position: DockPositionMode,
    visibility: DockVisibilityMode,
    background: DockBackgroundMode,
    item_count: u32,
    occupied: bool,
    fullscreen: bool,
    revealed: bool,
    bounds: WmRect,
) -> DockGeometry {
    let slots = item_count.max(1) as f64;
    let horizontal = matches!(position, DockPositionMode::Bottom | DockPositionMode::Top);
    let strip_width = if horizontal {
        slots * DOCK_SLOT_SIZE
    } else {
        DOCK_SLOT_SIZE
    };
    let strip_height = if horizontal {
        DOCK_SLOT_SIZE
    } else {
        slots * DOCK_SLOT_SIZE
    };

    let (origin_x, origin_y) = match position {
        DockPositionMode::Bottom => (
            bounds.x + (bounds.w - strip_width) / 2.0,
            bounds.max_y() - DOCK_EDGE_GAP - strip_height,
        ),
        DockPositionMode::Top => (
            bounds.x + (bounds.w - strip_width) / 2.0,
            bounds.y + DOCK_EDGE_GAP,
        ),
        DockPositionMode::Left => (
            bounds.x + DOCK_EDGE_GAP,
            bounds.y + (bounds.h - strip_height) / 2.0,
        ),
        DockPositionMode::Right => (
            bounds.max_x() - DOCK_EDGE_GAP - strip_width,
            bounds.y + (bounds.h - strip_height) / 2.0,
        ),
    };

    DockGeometry {
        icon_size: DOCK_ICON_SIZE,
        icon_inset: DOCK_ICON_INSET,
        slot_size: DOCK_SLOT_SIZE,
        shelf_height: DOCK_SHELF_HEIGHT,
        edge_gap: DOCK_EDGE_GAP,
        reserved_thickness: DOCK_RESERVED_THICKNESS,
        strip_width,
        strip_height,
        origin_x: origin_x.max(bounds.x),
        origin_y: origin_y.max(bounds.y),
        shows_shelf: dock_shows_shelf(background, occupied),
        tucked: dock_is_tucked(visibility, occupied, fullscreen, revealed),
    }
}

fn title_for_kind(kind: &str) -> String {
    match kind {
        "terminal" => "Terminal".to_string(),
        "web" => "Browser".to_string(),
        "notes" => "Notes".to_string(),
        "files" => "Files".to_string(),
        "games" => "Game Vibes".to_string(),
        "pencil" => "Sketch".to_string(),
        "calculator" => "Calculator".to_string(),
        "settings" => "Settings".to_string(),
        other => other.to_string(),
    }
}

/// Builds the ordered Dock entries: Slot 0 = Apps (3x3 grid), then pinned apps with live running counts,
/// then unpinned running or minimized tiles.
#[uniffi::export]
pub fn dock_build_entries(pinned: Vec<String>, open_tiles: Vec<WmTileState>) -> Vec<DockEntry> {
    let mut entries = Vec::new();
    entries.push(DockEntry {
        id: "apps".to_string(),
        kind: "apps".to_string(),
        title: "Apps".to_string(),
        pinned: true,
        running_count: 0,
        minimized: false,
        is_apps_slot: true,
    });

    let mut running_by_kind: HashMap<String, u32> = HashMap::new();
    let mut minimized_by_kind: HashMap<String, bool> = HashMap::new();
    for tile in &open_tiles {
        *running_by_kind.entry(tile.kind.clone()).or_insert(0) += 1;
        if tile.minimized {
            minimized_by_kind.insert(tile.kind.clone(), true);
        }
    }

    let mut seen_pinned = Vec::new();
    for kind in pinned {
        if seen_pinned.contains(&kind) {
            continue;
        }
        seen_pinned.push(kind.clone());
        entries.push(DockEntry {
            id: format!("pin:{kind}"),
            title: title_for_kind(&kind),
            running_count: running_by_kind.get(&kind).copied().unwrap_or(0),
            minimized: minimized_by_kind.get(&kind).copied().unwrap_or(false),
            kind,
            pinned: true,
            is_apps_slot: false,
        });
    }

    for tile in open_tiles {
        if seen_pinned.contains(&tile.kind) && !tile.minimized {
            continue;
        }
        if tile.minimized || !seen_pinned.contains(&tile.kind) {
            entries.push(DockEntry {
                id: format!("win:{}", tile.id),
                kind: tile.kind,
                title: tile.title,
                pinned: false,
                running_count: 1,
                minimized: tile.minimized,
                is_apps_slot: false,
            });
        }
    }

    entries
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dock_geometry_matches_omarchy_46_constants() {
        let bounds = WmRect::new(0.0, 26.0, 1080.0, 900.0);
        let g = dock_compute_geometry(
            DockPositionMode::Bottom,
            DockVisibilityMode::Always,
            DockBackgroundMode::Auto,
            7,
            true,
            false,
            false,
            bounds,
        );
        assert_eq!(g.icon_size, 36.0);
        assert_eq!(g.icon_inset, 6.0);
        assert_eq!(g.slot_size, 48.0);
        assert_eq!(g.shelf_height, 44.0);
        assert_eq!(g.reserved_thickness, 51.0);
        assert_eq!(g.strip_width, 7.0 * 48.0);
        assert_eq!(g.strip_height, 48.0);
        assert!(g.shows_shelf);
        assert!(!g.tucked);
    }

    #[test]
    fn dock_tucking_and_shelf_rules() {
        assert!(!dock_is_tucked(DockVisibilityMode::FirstApp, false, false, false));
        assert!(dock_is_tucked(DockVisibilityMode::FirstApp, true, false, false));
        assert!(!dock_is_tucked(DockVisibilityMode::FirstApp, true, false, true));
        assert!(dock_is_tucked(DockVisibilityMode::Always, true, true, false));
        assert!(dock_is_tucked(DockVisibilityMode::Off, false, false, true));

        assert!(!dock_shows_shelf(DockBackgroundMode::Auto, false));
        assert!(dock_shows_shelf(DockBackgroundMode::Auto, true));
        assert!(dock_shows_shelf(DockBackgroundMode::Glassy, false));
        assert!(!dock_shows_shelf(DockBackgroundMode::None, true));
    }

    #[test]
    fn dock_entries_place_apps_first_then_pinned_then_running_and_minimized() {
        let tiles = vec![
            WmTileState {
                id: "t1".into(),
                kind: "terminal".into(),
                title: "Terminal".into(),
                address: None,
                minimized: false,
                popped_out: false,
                pinned: false,
            },
            WmTileState {
                id: "t2".into(),
                kind: "calculator".into(),
                title: "Calculator".into(),
                address: None,
                minimized: false,
                popped_out: false,
                pinned: false,
            },
            WmTileState {
                id: "t3".into(),
                kind: "notes".into(),
                title: "Draft".into(),
                address: None,
                minimized: true,
                popped_out: false,
                pinned: false,
            },
        ];
        let entries = dock_build_entries(vec!["terminal".into(), "notes".into()], tiles);
        assert!(entries[0].is_apps_slot);
        assert_eq!(entries[1].kind, "terminal");
        assert_eq!(entries[1].running_count, 1);
        assert_eq!(entries[2].kind, "notes");
        assert!(entries[2].minimized);
        assert!(entries.iter().any(|e| e.id == "win:t2" && e.kind == "calculator"));
        assert!(entries.iter().any(|e| e.id == "win:t3" && e.minimized));
    }

    #[test]
    fn dock_parsers_handle_legacy_fields_and_invalid_values() {
        assert_eq!(dock_parse_position(Some("LEFT".into())), DockPositionMode::Left);
        assert_eq!(dock_parse_position(Some("bogus".into())), DockPositionMode::Bottom);
        assert_eq!(dock_parse_visibility(None, Some(true)), DockVisibilityMode::Hidden);
        assert_eq!(dock_parse_visibility(None, None), DockVisibilityMode::FirstApp);
        assert_eq!(dock_parse_background(None, Some(false)), DockBackgroundMode::None);
        assert_eq!(dock_parse_background(None, Some(true)), DockBackgroundMode::Glassy);
    }
}
