use serde::{Deserialize, Serialize};

pub const MAX_PREVIEW_TILES: usize = 8;
pub const INNER_GAP_PT: f64 = 3.0;
pub const BASE_CARD_WIDTH: f64 = 260.0;
pub const BASE_CARD_HEIGHT: f64 = 180.0;
pub const MIN_CARD_HEIGHT: f64 = 128.0;
pub const MAX_CARD_HEIGHT: f64 = 220.0;
pub const CANVAS_PADDING: f64 = 6.0;
pub const MIN_TILE_BOX_PT: f64 = 16.0;

#[derive(uniffi::Record, Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PreviewTileInput {
    pub id: String,
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
    pub kind: String,
    pub title: String,
    pub icon_key: String,
    pub focused: bool,
    pub minimized: bool,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WorkspacePreviewInput {
    pub workspace_id: u32,
    pub layout_mode: String,
    pub stage_width: f64,
    pub stage_height: f64,
    pub tiles: Vec<PreviewTileInput>,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PreviewTileBox {
    pub id: String,
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub kind: String,
    pub title: String,
    pub icon_key: String,
    pub focused: bool,
    pub minimized: bool,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WorkspacePreviewLayout {
    pub workspace_id: u32,
    pub layout_mode: String,
    pub card_width: f64,
    pub card_height: f64,
    pub canvas_x: f64,
    pub canvas_y: f64,
    pub canvas_width: f64,
    pub canvas_height: f64,
    pub tiles: Vec<PreviewTileBox>,
    pub total_tile_count: u32,
    pub overflow_count: u32,
}

fn sanitize_unit(v: f64, fallback: f64) -> f64 {
    if v.is_finite() {
        v.clamp(0.0, 1.0)
    } else {
        fallback
    }
}

fn truncate_label(raw: &str, box_width: f64) -> String {
    let cleaned = raw.trim();
    if cleaned.is_empty() {
        return String::new();
    }
    // Approximate 6.5 pt per monospace character minus icon/padding budget (~26 pt).
    let usable = (box_width - 26.0).max(24.0);
    let max_chars = ((usable / 6.2).floor() as usize).clamp(4, 28);
    let chars: Vec<char> = cleaned.chars().collect();
    if chars.len() <= max_chars {
        cleaned.to_string()
    } else {
        let mut out: String = chars[..max_chars.saturating_sub(1)].iter().collect();
        out.push('…');
        out
    }
}

/// Computes a proportional, clamped workspace preview card layout (inspired by omarchy-spaces)
/// with 3 pt inner gaps, focused-tile priority, >8 tile overflow accounting, and truncated labels.
#[uniffi::export]
pub fn compute_workspace_preview_layout(input: WorkspacePreviewInput) -> WorkspacePreviewLayout {
    let valid_stage = input.stage_width.is_finite()
        && input.stage_height.is_finite()
        && input.stage_width > 1.0
        && input.stage_height > 1.0;

    let aspect = if valid_stage {
        (input.stage_width / input.stage_height).clamp(0.75, 2.4)
    } else {
        BASE_CARD_WIDTH / BASE_CARD_HEIGHT
    };

    let card_width = BASE_CARD_WIDTH;
    let card_height = (card_width / aspect).clamp(MIN_CARD_HEIGHT, MAX_CARD_HEIGHT);

    let canvas_x = CANVAS_PADDING;
    let canvas_y = CANVAS_PADDING;
    let canvas_width = (card_width - CANVAS_PADDING * 2.0).max(40.0);
    let canvas_height = (card_height - CANVAS_PADDING * 2.0).max(40.0);

    let total_tile_count = input.tiles.len() as u32;
    let overflow_count = input.tiles.len().saturating_sub(MAX_PREVIEW_TILES) as u32;

    // Select up to MAX_PREVIEW_TILES tiles, ensuring the focused tile is never dropped on overflow.
    let mut selected: Vec<PreviewTileInput> = if input.tiles.len() <= MAX_PREVIEW_TILES {
        input.tiles
    } else {
        let mut visible: Vec<PreviewTileInput> = input
            .tiles
            .iter()
            .take(MAX_PREVIEW_TILES)
            .cloned()
            .collect();
        if !visible.iter().any(|t| t.focused) {
            if let Some(focused_tile) = input.tiles.iter().skip(MAX_PREVIEW_TILES).find(|t| t.focused)
            {
                if let Some(last) = visible.last_mut() {
                    *last = focused_tile.clone();
                }
            }
        }
        visible
    };

    let is_floating = input.layout_mode.eq_ignore_ascii_case("floating");
    if is_floating {
        // Draw unfocused tiles first so the focused floating window paints cleanly on top.
        selected.sort_by_key(|t| t.focused);
    }

    let half_gap = INNER_GAP_PT / 2.0;
    let boxes: Vec<PreviewTileBox> = selected
        .into_iter()
        .map(|tile| {
            let nx = sanitize_unit(tile.x, 0.0);
            let ny = sanitize_unit(tile.y, 0.0);
            let max_w = (1.0 - nx).max(0.0);
            let max_h = (1.0 - ny).max(0.0);
            let nw = if tile.w.is_finite() && tile.w > 0.0 {
                tile.w.clamp(0.05, max_w.max(0.05))
            } else {
                max_w.max(0.2)
            };
            let nh = if tile.h.is_finite() && tile.h > 0.0 {
                tile.h.clamp(0.05, max_h.max(0.05))
            } else {
                max_h.max(0.2)
            };

            let raw_x = canvas_x + nx * canvas_width;
            let raw_y = canvas_y + ny * canvas_height;
            let raw_w = (nw * canvas_width).min(canvas_x + canvas_width - raw_x);
            let raw_h = (nh * canvas_height).min(canvas_y + canvas_height - raw_y);

            // Apply 3 pt inner gap inset on interior edges (1.5 pt per side -> 3 pt between neighbours).
            let inset_left = if nx > 0.001 { half_gap } else { 0.0 };
            let inset_top = if ny > 0.001 { half_gap } else { 0.0 };
            let inset_right = if (nx + nw) < 0.999 { half_gap } else { 0.0 };
            let inset_bottom = if (ny + nh) < 0.999 { half_gap } else { 0.0 };

            let mut px = raw_x + inset_left;
            let mut py = raw_y + inset_top;
            let mut pw = (raw_w - inset_left - inset_right).max(MIN_TILE_BOX_PT);
            let mut ph = (raw_h - inset_top - inset_bottom).max(MIN_TILE_BOX_PT);

            // Clamp strictly inside the preview canvas.
            let max_x = canvas_x + canvas_width;
            let max_y = canvas_y + canvas_height;
            if px + pw > max_x {
                px = (max_x - pw).max(canvas_x);
                pw = (max_x - px).max(1.0);
            }
            if py + ph > max_y {
                py = (max_y - ph).max(canvas_y);
                ph = (max_y - py).max(1.0);
            }

            let title = {
                let label_source = if tile.title.trim().is_empty() {
                    tile.kind.as_str()
                } else {
                    tile.title.as_str()
                };
                truncate_label(label_source, pw)
            };

            PreviewTileBox {
                id: tile.id,
                x: (px * 10.0).round() / 10.0,
                y: (py * 10.0).round() / 10.0,
                width: (pw * 10.0).round() / 10.0,
                height: (ph * 10.0).round() / 10.0,
                kind: tile.kind,
                title,
                icon_key: tile.icon_key,
                focused: tile.focused,
                minimized: tile.minimized,
            }
        })
        .collect();

    WorkspacePreviewLayout {
        workspace_id: input.workspace_id,
        layout_mode: input.layout_mode,
        card_width: (card_width * 10.0).round() / 10.0,
        card_height: (card_height * 10.0).round() / 10.0,
        canvas_x,
        canvas_y,
        canvas_width: (canvas_width * 10.0).round() / 10.0,
        canvas_height: (canvas_height * 10.0).round() / 10.0,
        tiles: boxes,
        total_tile_count,
        overflow_count,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tile(id: &str, x: f64, y: f64, w: f64, h: f64, focused: bool) -> PreviewTileInput {
        PreviewTileInput {
            id: id.to_string(),
            x,
            y,
            w,
            h,
            kind: "terminal".to_string(),
            title: format!("Tile {id}"),
            icon_key: "terminal".to_string(),
            focused,
            minimized: false,
        }
    }

    #[test]
    fn empty_workspace_produces_valid_empty_card() {
        let out = compute_workspace_preview_layout(WorkspacePreviewInput {
            workspace_id: 2,
            layout_mode: "tiling".into(),
            stage_width: 1194.0,
            stage_height: 834.0,
            tiles: vec![],
        });
        assert_eq!(out.workspace_id, 2);
        assert!(out.tiles.is_empty());
        assert_eq!(out.total_tile_count, 0);
        assert_eq!(out.overflow_count, 0);
        assert_eq!(out.card_width, BASE_CARD_WIDTH);
        assert!(out.card_height >= MIN_CARD_HEIGHT && out.card_height <= MAX_CARD_HEIGHT);
    }

    #[test]
    fn single_tile_fills_canvas_with_no_inner_gap() {
        let out = compute_workspace_preview_layout(WorkspacePreviewInput {
            workspace_id: 1,
            layout_mode: "tiling".into(),
            stage_width: 1366.0,
            stage_height: 1024.0,
            tiles: vec![tile("t1", 0.0, 0.0, 1.0, 1.0, true)],
        });
        assert_eq!(out.tiles.len(), 1);
        let b = &out.tiles[0];
        assert_eq!(b.x, out.canvas_x);
        assert_eq!(b.y, out.canvas_y);
        assert!((b.width - out.canvas_width).abs() < 0.2);
        assert!((b.height - out.canvas_height).abs() < 0.2);
        assert!(b.focused);
    }

    #[test]
    fn three_tile_bsp_maintains_3pt_inner_gaps() {
        let out = compute_workspace_preview_layout(WorkspacePreviewInput {
            workspace_id: 3,
            layout_mode: "tiling".into(),
            stage_width: 1200.0,
            stage_height: 800.0,
            tiles: vec![
                tile("left", 0.0, 0.0, 0.5, 1.0, true),
                tile("top-right", 0.5, 0.0, 0.5, 0.5, false),
                tile("bot-right", 0.5, 0.5, 0.5, 0.5, false),
            ],
        });
        assert_eq!(out.tiles.len(), 3);
        let left = &out.tiles[0];
        let tr = &out.tiles[1];
        let br = &out.tiles[2];
        // Horizontal gap between left and top-right must be ~3.0 pt
        let h_gap = tr.x - (left.x + left.width);
        assert!((h_gap - INNER_GAP_PT).abs() < 0.25, "h_gap was {h_gap}");
        // Vertical gap between top-right and bottom-right must be ~3.0 pt
        let v_gap = br.y - (tr.y + tr.height);
        assert!((v_gap - INNER_GAP_PT).abs() < 0.25, "v_gap was {v_gap}");
    }

    #[test]
    fn floating_overlap_keeps_focused_tile_on_top_and_clamped() {
        let out = compute_workspace_preview_layout(WorkspacePreviewInput {
            workspace_id: 4,
            layout_mode: "floating".into(),
            stage_width: 1194.0,
            stage_height: 834.0,
            tiles: vec![
                tile("front", 0.2, 0.2, 0.6, 0.6, true),
                tile("back", 0.1, 0.1, 0.5, 0.5, false),
            ],
        });
        assert_eq!(out.tiles.len(), 2);
        // Focused floating tile sorted last so it paints on top
        assert_eq!(out.tiles[1].id, "front");
        assert!(out.tiles[1].focused);
        for b in &out.tiles {
            assert!(b.x >= out.canvas_x);
            assert!(b.y >= out.canvas_y);
            assert!(b.x + b.width <= out.canvas_x + out.canvas_width + 0.2);
            assert!(b.y + b.height <= out.canvas_y + out.canvas_height + 0.2);
        }
    }

    #[test]
    fn overflow_caps_at_eight_and_preserves_focused_tile() {
        let mut tiles = Vec::new();
        for i in 0..11 {
            tiles.push(tile(
                &format!("t{i}"),
                (i % 4) as f64 * 0.25,
                (i / 4) as f64 * 0.33,
                0.25,
                0.33,
                i == 10,
            ));
        }
        let out = compute_workspace_preview_layout(WorkspacePreviewInput {
            workspace_id: 5,
            layout_mode: "tiling".into(),
            stage_width: 1194.0,
            stage_height: 834.0,
            tiles,
        });
        assert_eq!(out.total_tile_count, 11);
        assert_eq!(out.tiles.len(), 8);
        assert_eq!(out.overflow_count, 3);
        assert!(out.tiles.iter().any(|t| t.id == "t10" && t.focused));
    }

    #[test]
    fn degenerate_bounds_and_long_titles_do_not_panic_or_nan() {
        let mut weird = tile("bad", f64::NAN, f64::INFINITY, -5.0, 99.0, false);
        weird.title = "VeryLongWindowTitleThatDefinitelyExceedsTheMiniaturePreviewBoxWidth".into();
        let out = compute_workspace_preview_layout(WorkspacePreviewInput {
            workspace_id: 9,
            layout_mode: "scrolling".into(),
            stage_width: 0.0,
            stage_height: -100.0,
            tiles: vec![weird],
        });
        assert!(out.card_width.is_finite() && out.card_width > 0.0);
        assert!(out.card_height.is_finite() && out.card_height > 0.0);
        let b = &out.tiles[0];
        assert!(b.x.is_finite() && b.y.is_finite() && b.width.is_finite() && b.height.is_finite());
        assert!(b.title.ends_with('…'));
        assert!(b.x >= out.canvas_x);
        assert!(b.x + b.width <= out.canvas_x + out.canvas_width + 0.2);
    }
}
