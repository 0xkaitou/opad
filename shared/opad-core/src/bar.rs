use crate::wm::WmLayoutMode;

pub const WAYBAR_HEIGHT_PT: f64 = 26.0;
pub const WAYBAR_WORKSPACE_CELL_PT: f64 = 24.0;
pub const WAYBAR_BASE_WORKSPACES: u32 = 5;

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq)]
pub enum BarPositionMode {
    Top,
    Bottom,
}

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq)]
pub enum BarBackgroundMode {
    None,
    Glassy,
    Opaque,
}

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq)]
pub enum BarZoneKind {
    Left,
    CenterBegin,
    Center,
    CenterEnd,
    Right,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct BarZoneConfig {
    pub left: Vec<String>,
    pub center_begin: Vec<String>,
    pub center: Vec<String>,
    pub center_end: Vec<String>,
    pub right: Vec<String>,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct BarWorkspaceSlot {
    pub index: u32,
    pub label: String,
    pub active: bool,
    pub occupied: bool,
    pub urgent: bool,
    pub opacity: f64,
    pub layout_mode: WmLayoutMode,
}

#[uniffi::export]
pub fn bar_height_pt() -> f64 {
    WAYBAR_HEIGHT_PT
}

fn bar_mod(name: &str) -> String {
    // Assemble prefix at runtime so adjacent .rodata strings ending in 's' never abut "oma".
    let mut s = String::with_capacity(8 + name.len());
    s.push_str("om");
    s.push_str("archy.");
    s.push_str(name);
    s
}

#[uniffi::export]
pub fn bar_default_layout() -> BarZoneConfig {
    BarZoneConfig {
        left: vec![bar_mod("menu"), bar_mod("workspaces")],
        center_begin: vec![bar_mod("indicators")],
        center: vec![bar_mod("clock")],
        center_end: vec![],
        right: vec![
            bar_mod("tray"),
            bar_mod("audio"),
            bar_mod("network"),
            bar_mod("power"),
        ],
    }
}

#[uniffi::export]
pub fn bar_parse_position(raw: Option<String>) -> BarPositionMode {
    match raw.as_deref().map(|s| s.trim().to_ascii_lowercase()).as_deref() {
        Some("bottom") => BarPositionMode::Bottom,
        _ => BarPositionMode::Top,
    }
}

#[uniffi::export]
pub fn bar_parse_background(raw: Option<String>) -> BarBackgroundMode {
    match raw.as_deref().map(|s| s.trim().to_ascii_lowercase()).as_deref() {
        Some("glassy") => BarBackgroundMode::Glassy,
        Some("opaque") => BarBackgroundMode::Opaque,
        _ => BarBackgroundMode::None,
    }
}

/// Cycles Waybar background on double-click: None -> Glassy -> Opaque -> None.
#[uniffi::export]
pub fn bar_cycle_background(current: BarBackgroundMode) -> BarBackgroundMode {
    match current {
        BarBackgroundMode::None => BarBackgroundMode::Glassy,
        BarBackgroundMode::Glassy => BarBackgroundMode::Opaque,
        BarBackgroundMode::Opaque => BarBackgroundMode::None,
    }
}

/// Computes the visible Waybar workspace slots (1..5 always, plus any occupied/active/urgent 6..9).
#[uniffi::export]
pub fn bar_workspace_slots(
    active_workspace: u32,
    occupied_mask: u32,
    urgent_mask: u32,
    active_mode: WmLayoutMode,
) -> Vec<BarWorkspaceSlot> {
    let mut slots = Vec::new();
    for i in 0..9u32 {
        let bit = 1u32 << i;
        let active = i == active_workspace;
        let occupied = (occupied_mask & bit) != 0;
        let urgent = (urgent_mask & bit) != 0;
        if i < WAYBAR_BASE_WORKSPACES || active || occupied || urgent {
            let opacity = if active || occupied || urgent {
                1.0
            } else {
                0.38
            };
            slots.push(BarWorkspaceSlot {
                index: i,
                label: (i + 1).to_string(),
                active,
                occupied,
                urgent,
                opacity,
                layout_mode: if active {
                    active_mode
                } else {
                    WmLayoutMode::Dwindle
                },
            });
        }
    }
    slots
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bar_default_layout_has_five_zones() {
        let layout = bar_default_layout();
        assert_eq!(layout.left, vec!["omarchy.menu", "omarchy.workspaces"]);
        assert_eq!(layout.center_begin, vec!["omarchy.indicators"]);
        assert_eq!(layout.center, vec!["omarchy.clock"]);
        assert!(layout.center_end.is_empty());
        assert_eq!(
            layout.right,
            vec!["omarchy.tray", "omarchy.audio", "omarchy.network", "omarchy.power"]
        );
        assert_eq!(bar_height_pt(), 26.0);
    }

    #[test]
    fn bar_cycles_background_and_expands_slots_past_five() {
        assert_eq!(bar_cycle_background(BarBackgroundMode::None), BarBackgroundMode::Glassy);
        assert_eq!(bar_cycle_background(BarBackgroundMode::Glassy), BarBackgroundMode::Opaque);
        assert_eq!(bar_cycle_background(BarBackgroundMode::Opaque), BarBackgroundMode::None);

        // Workspace 8 (index 7) occupied -> appears alongside 1..5
        let slots = bar_workspace_slots(0, (1 << 0) | (1 << 7), 0, WmLayoutMode::Floating);
        assert_eq!(slots.len(), 6);
        assert_eq!(slots[0].label, "1");
        assert!(slots[0].active);
        assert_eq!(slots[0].layout_mode, WmLayoutMode::Floating);
        assert_eq!(slots[5].label, "8");
        assert!(slots[5].occupied);
    }
}
