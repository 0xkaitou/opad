//! Single source of truth for OPad / Omarchy 4.6 UI glyphs, Dock icon specs,
//! Omarchy Menu tree, and Settings schema shared across iPad and Android Fold.

fn glyph(code: u32) -> String {
    char::from_u32(code).unwrap_or('?').to_string()
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BarGlyphs {
    pub arch_launcher: String,
    pub layout_tiling: String,
    pub layout_scrolling: String,
    pub layout_floating: String,
    pub wifi: String,
    pub wifi_limited: String,
    pub wifi_off: String,
    pub volume_high: String,
    pub volume_mid: String,
    pub volume_low: String,
    pub volume_muted: String,
    pub lock: String,
    pub dnd: String,
    pub notification: String,
    pub hover_preview: String,
    pub palette: String,
    pub cog: String,
    pub keyboard: String,
    pub server: String,
    pub pin: String,
    pub close: String,
    pub minus: String,
    pub plus: String,
    pub magnify: String,
    pub chevron_left: String,
    pub chevron_right: String,
    pub check: String,
    pub delete: String,
    pub plugin: String,
    pub linux_tux: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DockGlyphEntry {
    pub kind: String,
    pub glyph: String,
    pub ansi_index: u8,
    pub bundled_image: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OmarchyMenuEntry {
    pub id: String,
    pub icon: String,
    pub label: String,
    pub description: String,
    pub action_key: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OmarchyMenuSection {
    pub id: String,
    pub icon: String,
    pub label: String,
    pub description: String,
    pub items: Vec<OmarchyMenuEntry>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SettingsOptionSpec {
    pub key: String,
    pub label: String,
    pub choices: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SettingsTabSpec {
    pub id: String,
    pub icon: String,
    pub label: String,
    pub options: Vec<SettingsOptionSpec>,
}

/// Exact iPad `Core/BarGlyph.swift` Nerd Font codepoints.
#[uniffi::export]
pub fn ui_bar_glyphs() -> BarGlyphs {
    BarGlyphs {
        arch_launcher: glyph(0xF08C7),
        layout_tiling: glyph(0xF14FB),
        layout_scrolling: glyph(0xF0765),
        layout_floating: glyph(0xF0536),
        wifi: glyph(0xF0928),
        wifi_limited: glyph(0xF0929),
        wifi_off: glyph(0xF092E),
        volume_high: glyph(0xF028),
        volume_mid: glyph(0xF027),
        volume_low: glyph(0xF026),
        volume_muted: glyph(0xEEE8),
        lock: glyph(0xF033E),
        dnd: glyph(0xF009B),
        notification: glyph(0xF0361),
        hover_preview: glyph(0xF0208),
        palette: glyph(0xF03D8),
        cog: glyph(0xF0493),
        keyboard: glyph(0xF030C),
        server: glyph(0xF048B),
        pin: glyph(0xF0403),
        close: glyph(0xF0156),
        minus: glyph(0xF0374),
        plus: glyph(0xF0415),
        magnify: glyph(0xF0349),
        chevron_left: glyph(0xF0141),
        chevron_right: glyph(0xF0142),
        check: glyph(0xF012C),
        delete: glyph(0xF01B4),
        plugin: glyph(0xF03D7),
        linux_tux: glyph(0xF31A),
    }
}

/// Upstream 10-step battery Nerd Font glyph matching `Core/BarGlyph.swift`.
#[uniffi::export]
pub fn ui_battery_glyph(percent: u8, charging: bool) -> String {
    const DEFAULT_STEPS: [u32; 10] = [
        0xF007A, 0xF007B, 0xF007C, 0xF007D, 0xF007E,
        0xF007F, 0xF0080, 0xF0081, 0xF0082, 0xF0079,
    ];
    const CHARGING_STEPS: [u32; 10] = [
        0xF089C, 0xF0086, 0xF0087, 0xF0088, 0xF089D,
        0xF0089, 0xF089E, 0xF008A, 0xF008B, 0xF0085,
    ];
    let clamped = percent.min(100);
    if charging && clamped >= 99 {
        return glyph(0xF0085);
    }
    let idx = (((clamped as f64) / 100.0) * 10.0).floor().clamp(0.0, 9.0) as usize;
    let code = if charging {
        CHARGING_STEPS[idx]
    } else {
        DEFAULT_STEPS[idx]
    };
    glyph(code)
}

/// Canonical Dock icon specs matching `Core/BarGlyph.swift` (`DockGlyph`) & `Core/AppIconResolver.swift`.
#[uniffi::export]
pub fn ui_dock_glyphs() -> Vec<DockGlyphEntry> {
    vec![
        DockGlyphEntry {
            kind: "terminal".into(),
            glyph: glyph(0xF018D),
            ansi_index: 2,
            bundled_image: None,
        },
        DockGlyphEntry {
            kind: "web".into(),
            glyph: glyph(0xF059F),
            ansi_index: 4,
            bundled_image: None,
        },
        DockGlyphEntry {
            kind: "notes".into(),
            glyph: glyph(0xF082E),
            ansi_index: 3,
            bundled_image: None,
        },
        DockGlyphEntry {
            kind: "files".into(),
            glyph: glyph(0xF0256),
            ansi_index: 14,
            bundled_image: None,
        },
        DockGlyphEntry {
            kind: "games".into(),
            glyph: glyph(0xF02B4),
            ansi_index: 5,
            bundled_image: None,
        },
        DockGlyphEntry {
            kind: "pencil".into(),
            glyph: glyph(0xF0F49),
            ansi_index: 5,
            bundled_image: None,
        },
        DockGlyphEntry {
            kind: "calculator".into(),
            glyph: glyph(0xF00EC),
            ansi_index: 11,
            bundled_image: None,
        },
        DockGlyphEntry {
            kind: "settings".into(),
            glyph: glyph(0xF0493),
            ansi_index: 7,
            bundled_image: None,
        },
    ]
}

/// Resolves a Dock glyph + ANSI badge color for any tile kind.
#[uniffi::export]
pub fn ui_dock_glyph_for_kind(kind: String) -> DockGlyphEntry {
    let lower = kind.trim().to_ascii_lowercase();
    ui_dock_glyphs()
        .into_iter()
        .find(|e| e.kind == lower)
        .unwrap_or_else(|| DockGlyphEntry {
            kind: lower,
            glyph: glyph(0xF05AF),
            ansi_index: 4,
            bundled_image: None,
        })
}

/// Canonical Omarchy Menu sections & entries matching `Core/OmarchyMenuCatalog.swift` (exact 9 root sections).
#[uniffi::export]
pub fn ui_omarchy_menu_tree(leader_glyph: String) -> Vec<OmarchyMenuSection> {
    let g = if leader_glyph.trim().is_empty() {
        "⌥".to_string()
    } else {
        leader_glyph
    };
    let bg = ui_bar_glyphs();
    vec![
        OmarchyMenuSection {
            id: "apps".into(),
            icon: glyph(0xF003B),
            label: "Apps".into(),
            description: "Terminal, Browser, Files, Notes, Sketch, Game Vibes".into(),
            items: vec![
                OmarchyMenuEntry { id: "apps.terminal".into(), icon: glyph(0xF018D), label: "Terminal".into(), description: format!("{g} Return"), action_key: "apps.terminal".into() },
                OmarchyMenuEntry { id: "apps.browser".into(), icon: glyph(0xF059F), label: "Browser".into(), description: format!("{g} Shift + B"), action_key: "apps.browser".into() },
                OmarchyMenuEntry { id: "apps.files".into(), icon: glyph(0xF0256), label: "Files".into(), description: format!("{g} Shift + F"), action_key: "apps.files".into() },
                OmarchyMenuEntry { id: "apps.notes".into(), icon: glyph(0xF082E), label: "Notes".into(), description: format!("{g} Shift + W"), action_key: "apps.notes".into() },
                OmarchyMenuEntry { id: "apps.pencil".into(), icon: glyph(0xF0F49), label: "Sketch".into(), description: "Drawing canvas".into(), action_key: "apps.pencil".into() },
                OmarchyMenuEntry { id: "apps.games".into(), icon: glyph(0xF02B4), label: "Game Vibes".into(), description: format!("{g} Shift + G"), action_key: "apps.games".into() },
            ],
        },
        OmarchyMenuSection {
            id: "appearance".into(),
            icon: bg.palette.clone(),
            label: "Appearance".into(),
            description: "Themes, Waybar & Dock".into(),
            items: vec![
                OmarchyMenuEntry { id: "style.theme".into(), icon: bg.palette.clone(), label: "Themes".into(), description: format!("{g} Ctrl + T"), action_key: "style.theme".into() },
                OmarchyMenuEntry { id: "style.barbg".into(), icon: bg.cog.clone(), label: "Waybar Background".into(), description: "Cycle none / glassy / opaque".into(), action_key: "style.barbg".into() },
                OmarchyMenuEntry { id: "style.dockbg".into(), icon: glyph(0xF003B), label: "Dock Background".into(), description: "Cycle auto / glassy / none".into(), action_key: "style.dockbg".into() },
                OmarchyMenuEntry { id: "style.dockvis".into(), icon: glyph(0xF003B), label: "Dock Visibility".into(), description: "Cycle first-app / always / hidden / off".into(), action_key: "style.dockvis".into() },
                OmarchyMenuEntry { id: "style.appearance".into(), icon: bg.palette.clone(), label: "Appearance Settings".into(), description: "Bar, Dock & Theme options".into(), action_key: "style.appearance".into() },
            ],
        },
        OmarchyMenuSection {
            id: "trigger".into(),
            icon: glyph(0xF14DE),
            label: "Trigger".into(),
            description: "Quick workspace & window actions".into(),
            items: vec![
                OmarchyMenuEntry { id: "sys.layout".into(), icon: bg.layout_tiling.clone(), label: "Cycle Layout".into(), description: format!("{g} L"), action_key: "sys.layout".into() },
                OmarchyMenuEntry { id: "sys.float".into(), icon: bg.layout_floating.clone(), label: "Toggle Float".into(), description: format!("{g} T"), action_key: "sys.float".into() },
                OmarchyMenuEntry { id: "sys.pin".into(), icon: bg.pin.clone(), label: "Toggle Pin".into(), description: format!("{g} O"), action_key: "sys.pin".into() },
                OmarchyMenuEntry { id: "sys.fullscreen".into(), icon: bg.layout_scrolling.clone(), label: "Toggle Fullscreen".into(), description: format!("{g} F"), action_key: "sys.fullscreen".into() },
                OmarchyMenuEntry { id: "trigger.screensaver".into(), icon: bg.hover_preview.clone(), label: "Screensaver".into(), description: "Omarchy ASCII screensaver".into(), action_key: "trigger.screensaver".into() },
            ],
        },
        OmarchyMenuSection {
            id: "setup".into(),
            icon: glyph(0xE615),
            label: "Setup".into(),
            description: "Hosts, Input, Plugins & Local Arch Linux".into(),
            items: vec![
                OmarchyMenuEntry { id: "setup.settings".into(), icon: bg.cog.clone(), label: "Settings".into(), description: format!("{g} ,"), action_key: "setup.settings".into() },
                OmarchyMenuEntry { id: "setup.hosts".into(), icon: bg.server.clone(), label: "Hosts & Agent Pairing".into(), description: "Pair SSH host".into(), action_key: "setup.hosts".into() },
                OmarchyMenuEntry { id: "setup.input".into(), icon: bg.keyboard.clone(), label: "Keyboard & Super Key".into(), description: "Option / Alt default".into(), action_key: "setup.input".into() },
                OmarchyMenuEntry { id: "setup.linux".into(), icon: bg.linux_tux.clone(), label: "Local Arch Linux".into(), description: "proot Arch ARM64".into(), action_key: "setup.linux".into() },
                OmarchyMenuEntry { id: "setup.plugins".into(), icon: bg.plugin.clone(), label: "Plugins".into(), description: "Browse Store".into(), action_key: "setup.plugins".into() },
                OmarchyMenuEntry { id: "setup.preview".into(), icon: bg.hover_preview.clone(), label: "Workspace Hover Preview".into(), description: "Toggle Waybar previews".into(), action_key: "setup.preview".into() },
            ],
        },
        OmarchyMenuSection {
            id: "install".into(),
            icon: glyph(0xF0249),
            label: "Install".into(),
            description: "Plugin Store, Web Apps & Themes".into(),
            items: vec![
                OmarchyMenuEntry { id: "install.store".into(), icon: bg.plugin.clone(), label: "Plugin Store".into(), description: "Themes, widgets & web apps".into(), action_key: "install.store".into() },
            ],
        },
        OmarchyMenuSection {
            id: "remove".into(),
            icon: glyph(0xF0B4C),
            label: "Remove".into(),
            description: "Manage installed plugins & themes".into(),
            items: vec![
                OmarchyMenuEntry { id: "remove.plugins".into(), icon: bg.delete.clone(), label: "Installed Plugins".into(), description: "Open Plugin Store".into(), action_key: "install.store".into() },
            ],
        },
        OmarchyMenuSection {
            id: "update".into(),
            icon: glyph(0xF021),
            label: "Update".into(),
            description: "Refresh plugin catalog & themes".into(),
            items: vec![
                OmarchyMenuEntry { id: "update.catalog".into(), icon: glyph(0xF021), label: "Refresh Catalog".into(), description: "Fetch latest plugins.json".into(), action_key: "install.store".into() },
            ],
        },
        OmarchyMenuSection {
            id: "learn".into(),
            icon: glyph(0xF09D1),
            label: "Learn".into(),
            description: format!("Keybindings ({g} K)"),
            items: vec![
                OmarchyMenuEntry { id: "learn.keys".into(), icon: bg.keyboard.clone(), label: "Keybindings".into(), description: format!("{g} K"), action_key: "learn.keys".into() },
            ],
        },
        OmarchyMenuSection {
            id: "system".into(),
            icon: glyph(0xF011),
            label: "System".into(),
            description: "Layout, Lock & Session".into(),
            items: vec![
                OmarchyMenuEntry { id: "sys.lock".into(), icon: bg.lock.clone(), label: "Lock Screen".into(), description: format!("{g} Ctrl + L"), action_key: "setup.settings".into() },
                OmarchyMenuEntry { id: "sys.layout2".into(), icon: bg.layout_tiling.clone(), label: "Cycle Layout".into(), description: format!("{g} L"), action_key: "sys.layout".into() },
            ],
        },
    ]
}

/// Canonical Settings tabs & option schemas matching `App/Panels.swift`.
#[uniffi::export]
pub fn ui_settings_schema() -> Vec<SettingsTabSpec> {
    let bg = ui_bar_glyphs();
    vec![
        SettingsTabSpec {
            id: "hosts".into(),
            icon: bg.server,
            label: "Hosts".into(),
            options: vec![SettingsOptionSpec {
                key: "ssh.hosts".into(),
                label: "Saved SSH Hosts".into(),
                choices: vec!["Add Host".into(), "Connect".into()],
            }],
        },
        SettingsTabSpec {
            id: "appearance".into(),
            icon: bg.palette,
            label: "Appearance".into(),
            options: vec![
                SettingsOptionSpec {
                    key: "bar.background".into(),
                    label: "Waybar Background".into(),
                    choices: vec!["None".into(), "Glassy".into(), "Opaque".into()],
                },
                SettingsOptionSpec {
                    key: "bar.position".into(),
                    label: "Waybar Position".into(),
                    choices: vec!["Top".into(), "Bottom".into()],
                },
                SettingsOptionSpec {
                    key: "dock.position".into(),
                    label: "Dock Position".into(),
                    choices: vec!["Bottom".into(), "Left".into(), "Right".into()],
                },
                SettingsOptionSpec {
                    key: "dock.visibility".into(),
                    label: "Dock Visibility".into(),
                    choices: vec!["First App".into(), "Always".into(), "Hidden".into(), "Off".into()],
                },
                SettingsOptionSpec {
                    key: "dock.background".into(),
                    label: "Dock Background".into(),
                    choices: vec!["Auto".into(), "Glassy".into(), "None".into()],
                },
            ],
        },
        SettingsTabSpec {
            id: "input".into(),
            icon: bg.keyboard,
            label: "Input".into(),
            options: vec![
                SettingsOptionSpec {
                    key: "input.leader".into(),
                    label: "Super Key".into(),
                    choices: vec!["Option / Alt".into(), "Right Alt".into(), "Meta / Cmd".into()],
                },
                SettingsOptionSpec {
                    key: "input.grave_escape".into(),
                    label: "Backtick ` -> Esc".into(),
                    choices: vec!["Off".into(), "On".into()],
                },
                SettingsOptionSpec {
                    key: "input.notes_autocorrect".into(),
                    label: "Notes Autocorrect".into(),
                    choices: vec!["Off".into(), "On".into()],
                },
            ],
        },
        SettingsTabSpec {
            id: "lock".into(),
            icon: bg.lock,
            label: "Lock".into(),
            options: vec![SettingsOptionSpec {
                key: "lock.biometric".into(),
                label: "Biometric Lock".into(),
                choices: vec!["Off".into(), "On".into()],
            }],
        },
        SettingsTabSpec {
            id: "local_linux".into(),
            icon: bg.linux_tux,
            label: "Local Linux".into(),
            options: vec![SettingsOptionSpec {
                key: "linux.proot".into(),
                label: "Local Arch Linux ARM64 (proot)".into(),
                choices: vec!["Install".into(), "Open Terminal".into()],
            }],
        },
    ]
}


/// Exact 5-subpath Omarchy brand mark vector from `Resources/Stock.xcassets/OmarchyMark.imageset/mark.svg`
/// (`viewBox="0 -1024 1024 1024"`, `transform="scale(1,-1)"`).
#[uniffi::export]
pub fn ui_omarchy_mark_svg_path() -> String {
    "M70 70H549V0H0V1024H1024V0H626V70H954V954H70ZM884 140H140V884H551V814H210V210H814V814H736V884H884ZM471 140H549V70H471ZM473 954H551V884H473ZM0 551H210V473H0Z".to_string()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    #[test]
    fn all_bar_and_dock_glyphs_are_non_empty_single_scalars() {
        let g = ui_bar_glyphs();
        for s in [
            &g.arch_launcher, &g.layout_tiling, &g.layout_scrolling, &g.layout_floating,
            &g.wifi, &g.wifi_limited, &g.wifi_off, &g.volume_high, &g.volume_mid,
            &g.volume_low, &g.volume_muted, &g.lock, &g.dnd, &g.notification,
            &g.hover_preview, &g.palette, &g.cog, &g.keyboard, &g.server, &g.pin,
            &g.close, &g.minus, &g.plus, &g.magnify, &g.chevron_left, &g.chevron_right,
            &g.check, &g.delete, &g.plugin, &g.linux_tux,
        ] {
            assert_eq!(s.chars().count(), 1, "glyph must be a single scalar: {s:?}");
            assert_ne!(s, "?", "invalid fallback glyph");
        }

        let dock = ui_dock_glyphs();
        assert_eq!(dock.len(), 8);
        for d in &dock {
            assert!(!d.kind.is_empty());
            assert_eq!(d.glyph.chars().count(), 1);
            assert!(d.ansi_index <= 15);
        }

        for pct in (0u8..=100).step_by(10) {
            assert_eq!(ui_battery_glyph(pct, false).chars().count(), 1);
            assert_eq!(ui_battery_glyph(pct, true).chars().count(), 1);
        }
    }

    #[test]
    fn menu_tree_and_settings_schema_have_canonical_sections() {
        let sections = ui_omarchy_menu_tree("⌥".into());
        let ids: Vec<&str> = sections.iter().map(|s| s.id.as_str()).collect();
        assert_eq!(ids, vec!["apps", "appearance", "trigger", "setup", "install", "remove", "update", "learn", "system"]);
        for sec in &sections {
            assert_eq!(sec.icon.chars().count(), 1);
            assert!(!sec.items.is_empty());
            for item in &sec.items {
                assert_eq!(item.icon.chars().count(), 1);
                assert!(!item.label.is_empty());
                assert!(!item.action_key.is_empty());
            }
        }

        let tabs = ui_settings_schema();
        let tab_ids: Vec<&str> = tabs.iter().map(|t| t.id.as_str()).collect();
        assert_eq!(tab_ids, vec!["hosts", "appearance", "input", "lock", "local_linux"]);
        for t in &tabs {
            assert_eq!(t.icon.chars().count(), 1);
            assert!(!t.options.is_empty());
        }
    }

    #[test]
    fn matches_ipad_bar_glyph_swift_codepoints_verbatim() {
        let swift_path = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../Core/BarGlyph.swift");
        if !swift_path.is_file() {
            return;
        }
        let src = std::fs::read_to_string(&swift_path).expect("read Core/BarGlyph.swift");
        let bg = ui_bar_glyphs();

        let checks: &[(&str, &str)] = &[
            ("layoutTiling: String { g(0xF14FB)", &bg.layout_tiling),
            ("layoutScrolling: String { g(0xF0765)", &bg.layout_scrolling),
            ("layoutFloating: String { g(0xF0536)", &bg.layout_floating),
            ("wifi: String { g(0xF0928)", &bg.wifi),
            ("wifiOff: String { g(0xF092E)", &bg.wifi_off),
            ("palette: String { g(0xF03D8)", &bg.palette),
            ("cog: String { g(0xF0493)", &bg.cog),
            ("keyboard: String { g(0xF030C)", &bg.keyboard),
            ("server: String { g(0xF048B)", &bg.server),
            ("pin: String { g(0xF0403)", &bg.pin),
            ("close: String { g(0xF0156)", &bg.close),
            ("minus: String { g(0xF0374)", &bg.minus),
            ("plus: String { g(0xF0415)", &bg.plus),
            ("magnify: String { g(0xF0349)", &bg.magnify),
        ];
        for (needle, actual) in checks {
            assert!(src.contains(needle), "Core/BarGlyph.swift missing expected definition: {needle}");
            let hex_start = needle.find("0x").unwrap() + 2;
            let hex_end = needle[hex_start..].find(')').unwrap() + hex_start;
            let code = u32::from_str_radix(&needle[hex_start..hex_end], 16).unwrap();
            assert_eq!(actual, &glyph(code), "mismatch for {needle}");
        }
    }

    #[test]
    fn matches_omarchy_mark_svg_verbatim() {
        let svg_path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("../../Resources/Stock.xcassets/OmarchyMark.imageset/mark.svg");
        if !svg_path.is_file() {
            return;
        }
        let svg = std::fs::read_to_string(&svg_path).expect("read mark.svg");
        let expected = ui_omarchy_mark_svg_path();
        assert!(svg.contains(&expected), "mark.svg path diverged from ui_omarchy_mark_svg_path");
    }
}
