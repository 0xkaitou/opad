use std::collections::HashMap;

pub const MAX_THEME_TOML_BYTES: usize = 256 * 1024;

#[derive(uniffi::Error, thiserror::Error, Debug, Clone, PartialEq, Eq)]
pub enum ThemeError {
    #[error("Theme file exceeds maximum allowed size of {max_bytes} bytes")]
    TooLarge { max_bytes: u64 },
    #[error("Invalid colors.toml: {detail}")]
    InvalidToml { detail: String },
    #[error("Missing required theme color: {key}")]
    MissingColor { key: String },
    #[error("Invalid hex color for '{key}': '{value}' (expected #RRGGBB)")]
    InvalidColor { key: String, value: String },
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct ThemePalette {
    pub bg: u32,
    pub surface: u32,
    pub fg: u32,
    pub fg_muted: u32,
    pub accent: u32,
    pub muted: u32,
    pub selection_bg: u32,
    pub selection_fg: u32,
    pub cursor: u32,
    pub ansi: Vec<u32>,
    pub is_dark: bool,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct ThemeSummary {
    pub slug: String,
    pub name: String,
    pub is_dark: bool,
    pub bg: u32,
    pub surface: u32,
    pub fg: u32,
    pub accent: u32,
    pub ansi: Vec<u32>,
}

fn parse_hex_rgb(value: &str) -> Option<u32> {
    let bytes = value.as_bytes();
    if bytes.len() != 7 || bytes[0] != b'#' || !bytes[1..].iter().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    u32::from_str_radix(&value[1..], 16).ok()
}

/// WCAG 2.1 relative luminance for a 0xRRGGBB color.
#[uniffi::export]
pub fn theme_relative_luminance(rgb: u32) -> f64 {
    let channel = |shift: u32| -> f64 {
        let c = ((rgb >> shift) & 0xFF) as f64 / 255.0;
        if c <= 0.03928 {
            c / 12.92
        } else {
            ((c + 0.055) / 1.055).powf(2.4)
        }
    };
    0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
}

/// WCAG 2.1 contrast ratio between two 0xRRGGBB colors (1.0 ..= 21.0).
#[uniffi::export]
pub fn theme_contrast_ratio(a: u32, b: u32) -> f64 {
    let la = theme_relative_luminance(a);
    let lb = theme_relative_luminance(b);
    let hi = la.max(lb);
    let lo = la.min(lb);
    (hi + 0.05) / (lo + 0.05)
}

/// Linear RGB channel blend between `a` (t=0) and `b` (t=1).
#[uniffi::export]
pub fn theme_mix_rgb(a: u32, b: u32, t: f64) -> u32 {
    let factor = if t.is_finite() { t.clamp(0.0, 1.0) } else { 0.0 };
    let ch = |shift: u32| -> u32 {
        let x = ((a >> shift) & 0xFF) as f64;
        let y = ((b >> shift) & 0xFF) as f64;
        (x + (y - x) * factor).round().clamp(0.0, 255.0) as u32
    };
    (ch(16) << 16) | (ch(8) << 8) | ch(0)
}

/// Nudges `color` toward `anchor` in 5% steps until WCAG contrast >= `min_ratio` on all `backgrounds`.
/// Matches `Core/ThemeContrast.swift`.
#[uniffi::export]
pub fn theme_legible_rgb(color: u32, anchor: u32, backgrounds: Vec<u32>, min_ratio: f64) -> u32 {
    let ok = |c: u32| -> bool {
        backgrounds
            .iter()
            .all(|&bg| theme_contrast_ratio(c, bg) >= min_ratio)
    };
    if ok(color) {
        return color;
    }
    for step in 1..=20 {
        let candidate = theme_mix_rgb(color, anchor, step as f64 / 20.0);
        if ok(candidate) {
            return candidate;
        }
    }
    anchor
}

/// Formats a theme slug (`tokyo-night`) into a display title (`Tokyo Night`).
#[uniffi::export]
pub fn theme_display_name(slug: String) -> String {
    slug.split('-')
        .filter(|part| !part.is_empty())
        .map(|part| {
            let mut chars = part.chars();
            match chars.next() {
                None => String::new(),
                Some(first) => first.to_uppercase().collect::<String>() + chars.as_str(),
            }
        })
        .collect::<Vec<_>>()
        .join(" ")
}

/// Parses an Omarchy `colors.toml` (supports both named Omarchy 4.6 palettes and `color0..color15` palettes).
/// Matches `Core/OmarchyPalette.swift` + `App/Theme.swift`.
#[uniffi::export]
pub fn parse_theme_palette(colors_toml: String) -> Result<ThemePalette, ThemeError> {
    if colors_toml.len() > MAX_THEME_TOML_BYTES {
        return Err(ThemeError::TooLarge {
            max_bytes: MAX_THEME_TOML_BYTES as u64,
        });
    }
    let table: toml::Table =
        toml::from_str(&colors_toml).map_err(|e| ThemeError::InvalidToml {
            detail: e.to_string(),
        })?;

    let ansi_names = [
        "background",
        "red",
        "green",
        "yellow",
        "blue",
        "magenta",
        "cyan",
        "foreground",
        "muted",
        "bright_red",
        "bright_green",
        "bright_yellow",
        "bright_blue",
        "bright_magenta",
        "bright_cyan",
        "bright_foreground",
    ];

    let mut colors: HashMap<String, u32> = HashMap::new();
    let mode = table
        .get("mode")
        .and_then(|v| v.as_str())
        .map(|s| s.to_ascii_lowercase());

    for (key, val) in &table {
        if key == "mode" {
            continue;
        }
        let Some(s) = val.as_str() else {
            continue;
        };
        if s.starts_with('#') {
            let rgb = parse_hex_rgb(s).ok_or_else(|| ThemeError::InvalidColor {
                key: key.clone(),
                value: s.to_string(),
            })?;
            colors.insert(key.clone(), rgb);
        }
    }

    let req = |map: &HashMap<String, u32>, key: &str| -> Result<u32, ThemeError> {
        map.get(key)
            .copied()
            .ok_or_else(|| ThemeError::MissingColor {
                key: key.to_string(),
            })
    };

    let bg = req(&colors, "background")?;
    let fg = req(&colors, "foreground")?;
    let raw_accent = req(&colors, "accent")?;

    // If numbered color0..color15 are present, populate missing named slots identically to OmarchyPalette.swift.
    if colors.keys().any(|k| k.starts_with("color")) {
        let mut numbered = Vec::with_capacity(16);
        for i in 0..16 {
            let key = format!("color{i}");
            numbered.push(req(&colors, &key)?);
        }
        for (name, val) in ansi_names.iter().zip(numbered.iter()) {
            colors.entry((*name).to_string()).or_insert(*val);
        }
        colors.entry("dark_foreground".to_string()).or_insert(numbered[8]);
        colors
            .entry("lighter_background".to_string())
            .or_insert_with(|| theme_mix_rgb(bg, fg, 0.06));
    }

    for field in [
        "lighter_background",
        "muted",
        "dark_foreground",
        "red",
        "green",
        "yellow",
        "blue",
        "magenta",
        "cyan",
    ] {
        req(&colors, field)?;
    }

    for field in [
        "red",
        "green",
        "yellow",
        "blue",
        "magenta",
        "cyan",
        "foreground",
    ] {
        let bright_key = format!("bright_{field}");
        if !colors.contains_key(&bright_key) {
            let base = colors[field];
            colors.insert(bright_key, base);
        }
    }

    let surface = theme_mix_rgb(bg, fg, 0.07);
    let muted = colors["muted"];
    let raw_dark_fg = colors["dark_foreground"];
    let selection_bg = colors
        .get("selection")
        .or_else(|| colors.get("selection_background"))
        .copied()
        .unwrap_or(muted);
    let selection_fg = colors
        .get("selection_foreground")
        .copied()
        .unwrap_or(fg);
    let cursor = colors
        .get("cursor")
        .copied()
        .unwrap_or(colors["bright_foreground"]);

    let mut ansi = Vec::with_capacity(16);
    for name in ansi_names {
        ansi.push(req(&colors, name)?);
    }

    let fg_muted = theme_legible_rgb(raw_dark_fg, fg, vec![bg, surface], 4.5);
    let accent = theme_legible_rgb(raw_accent, fg, vec![bg], 3.0);

    let bg_luma = ((bg >> 16) & 0xFF) as f64 * 0.2126
        + ((bg >> 8) & 0xFF) as f64 * 0.7152
        + (bg & 0xFF) as f64 * 0.0722;
    let is_light = mode.as_deref() == Some("light")
        || (mode.as_deref() != Some("dark") && bg_luma >= 128.0);

    Ok(ThemePalette {
        bg,
        surface,
        fg,
        fg_muted,
        accent,
        muted,
        selection_bg,
        selection_fg,
        cursor,
        ansi,
        is_dark: !is_light,
    })
}

/// Parses a `colors.toml` into a lightweight catalog `ThemeSummary`.
#[uniffi::export]
pub fn parse_theme_summary(slug: String, colors_toml: String) -> Result<ThemeSummary, ThemeError> {
    let palette = parse_theme_palette(colors_toml)?;
    Ok(ThemeSummary {
        name: theme_display_name(slug.clone()),
        slug,
        is_dark: palette.is_dark,
        bg: palette.bg,
        surface: palette.surface,
        fg: palette.fg,
        accent: palette.accent,
        ansi: palette.ansi,
    })
}

/// Sorts themes alphabetically by display name (case-insensitive), matching OPad's Theme catalog.
#[uniffi::export]
pub fn sort_theme_catalog(mut themes: Vec<ThemeSummary>) -> Vec<ThemeSummary> {
    themes.sort_by(|a, b| a.name.to_ascii_lowercase().cmp(&b.name.to_ascii_lowercase()));
    themes
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn contrast_helpers_match_wcag_boundaries() {
        let bw = theme_contrast_ratio(0xFFFFFF, 0x000000);
        assert!((bw - 21.0).abs() < 0.01);
        assert!((theme_contrast_ratio(0x1A1B26, 0x1A1B26) - 1.0).abs() < 0.001);
        assert_eq!(theme_mix_rgb(0x000000, 0xFFFFFF, 0.5), 0x808080);

        let nudged = theme_legible_rgb(0x2A2B36, 0xC0CAF5, vec![0x1A1B26], 4.5);
        assert!(theme_contrast_ratio(nudged, 0x1A1B26) >= 4.5);
    }

    #[test]
    fn parses_all_24_stock_omarchy_themes() {
        let themes_dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../Resources/Themes");
        assert!(themes_dir.is_dir(), "Resources/Themes directory must exist");
        let mut count = 0;
        let mut summaries = Vec::new();
        for entry in std::fs::read_dir(&themes_dir).unwrap() {
            let entry = entry.unwrap();
            if !entry.file_type().unwrap().is_dir() {
                continue;
            }
            let slug = entry.file_name().to_string_lossy().to_string();
            let toml_path = entry.path().join("colors.toml");
            if !toml_path.exists() {
                continue;
            }
            let raw = std::fs::read_to_string(&toml_path).unwrap();
            let palette = parse_theme_palette(raw.clone())
                .unwrap_or_else(|e| panic!("stock theme {slug} failed to parse: {e}"));
            assert_eq!(palette.ansi.len(), 16);
            assert!(theme_contrast_ratio(palette.accent, palette.bg) >= 3.0);
            summaries.push(parse_theme_summary(slug, raw).unwrap());
            count += 1;
        }
        assert_eq!(count, 24, "expected all 24 stock Omarchy themes");
        let sorted = sort_theme_catalog(summaries);
        assert_eq!(sorted.first().unwrap().slug, "anduril-bluechip");
        assert_eq!(sorted.last().unwrap().slug, "white");
        assert!(!sorted.last().unwrap().is_dark);
    }

    #[test]
    fn parses_numbered_ansi_colors_toml_and_rejects_bad_hex() {
        let numbered = r##"
mode = "dark"
background = "#282a36"
foreground = "#f8f8f2"
accent = "#bd93f9"
color0 = "#21222c"
color1 = "#ff5555"
color2 = "#50fa7b"
color3 = "#f1fa8c"
color4 = "#bd93f9"
color5 = "#ff79c6"
color6 = "#8be9fd"
color7 = "#f8f8f2"
color8 = "#6272a4"
color9 = "#ff6e6e"
color10 = "#69ff94"
color11 = "#ffffa5"
color12 = "#d6acff"
color13 = "#ff92df"
color14 = "#a4ffff"
color15 = "#ffffff"
"##;
        let palette = parse_theme_palette(numbered.into()).unwrap();
        assert!(palette.is_dark);
        assert_eq!(palette.bg, 0x282a36);
        assert_eq!(palette.ansi.len(), 16);

        let bad = numbered.replace("#bd93f9", "#nope");
        assert!(matches!(
            parse_theme_palette(bad),
            Err(ThemeError::InvalidColor { .. })
        ));
    }

    #[test]
    fn display_name_capitalizes_hyphenated_slugs() {
        assert_eq!(theme_display_name("tokyo-night".into()), "Tokyo Night");
        assert_eq!(theme_display_name("catppuccin-latte".into()), "Catppuccin Latte");
    }
}
