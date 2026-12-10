use crate::workspace_preview::{PreviewTileInput, WorkspacePreviewInput};
use std::collections::{HashMap, HashSet};
use std::sync::Mutex;

pub const MAX_WORKSPACES: usize = 9;
pub const MAX_TILES_PER_WORKSPACE: usize = 8;
pub const TILE_GAP_PT: f64 = 4.0;

pub const FLOATING_TITLEBAR_HEIGHT: f64 = 30.0;
pub const FLOATING_CASCADE_STEP: f64 = 36.0;
pub const FLOATING_CASCADE_SLOTS: usize = 4;
pub const FLOATING_IN_PLACE_INSET: f64 = 10.0;
pub const FLOATING_LONE_SHARE: f64 = 0.8;
pub const FLOATING_MIN_WIDTH: f64 = 160.0;
pub const FLOATING_MIN_HEIGHT: f64 = 100.0;
pub const SCROLLING_COLUMN_WIDTH_RATIO: f64 = 0.49;

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq)]
pub enum WmLayoutMode {
    Dwindle,
    Floating,
    Scrolling,
}

impl WmLayoutMode {
    pub fn as_str(&self) -> &'static str {
        match self {
            WmLayoutMode::Dwindle => "tiling",
            WmLayoutMode::Floating => "floating",
            WmLayoutMode::Scrolling => "scrolling",
        }
    }

    pub fn cycled(self, backwards: bool) -> Self {
        match (self, backwards) {
            (WmLayoutMode::Dwindle, false) => WmLayoutMode::Floating,
            (WmLayoutMode::Floating, false) => WmLayoutMode::Scrolling,
            (WmLayoutMode::Scrolling, false) => WmLayoutMode::Dwindle,
            (WmLayoutMode::Dwindle, true) => WmLayoutMode::Scrolling,
            (WmLayoutMode::Scrolling, true) => WmLayoutMode::Floating,
            (WmLayoutMode::Floating, true) => WmLayoutMode::Dwindle,
        }
    }
}

#[derive(uniffi::Enum, Debug, Clone, Copy, PartialEq, Eq)]
pub enum WmDirection {
    Left,
    Down,
    Up,
    Right,
}

#[derive(uniffi::Record, Debug, Clone, Copy, PartialEq)]
pub struct WmRect {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

impl WmRect {
    pub fn new(x: f64, y: f64, w: f64, h: f64) -> Self {
        Self { x, y, w, h }
    }
    pub fn max_x(&self) -> f64 {
        self.x + self.w
    }
    pub fn max_y(&self) -> f64 {
        self.y + self.h
    }
    pub fn mid_x(&self) -> f64 {
        self.x + self.w / 2.0
    }
    pub fn mid_y(&self) -> f64 {
        self.y + self.h / 2.0
    }
    pub fn contains_rect(&self, inner: WmRect) -> bool {
        inner.x >= self.x - 0.5
            && inner.y >= self.y - 0.5
            && inner.max_x() <= self.max_x() + 0.5
            && inner.max_y() <= self.max_y() + 0.5
    }
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct WmTileState {
    pub id: String,
    pub kind: String,
    pub title: String,
    pub address: Option<String>,
    pub minimized: bool,
    pub popped_out: bool,
    pub pinned: bool,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq)]
pub struct WmTilePlacement {
    pub id: String,
    pub kind: String,
    pub title: String,
    pub address: Option<String>,
    pub workspace_index: u32,
    pub rect: WmRect,
    pub focused: bool,
    pub floating_chrome: bool,
    pub pinned: bool,
    pub minimized: bool,
    pub hidden: bool,
    pub z_index: u32,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct WmWorkspaceSnapshot {
    pub index: u32,
    pub layout_mode: WmLayoutMode,
    pub focused_tile_id: Option<String>,
    pub monocle: bool,
    pub fullscreen: bool,
    pub tile_count: u32,
    pub tiles: Vec<WmTileState>,
}

#[derive(uniffi::Record, Debug, Clone, PartialEq, Eq)]
pub struct WmDesktopSnapshot {
    pub active_workspace: u32,
    pub workspaces: Vec<WmWorkspaceSnapshot>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum SplitAxis {
    Columns,
    Rows,
}

impl SplitAxis {
    fn toggled(self) -> Self {
        match self {
            SplitAxis::Columns => SplitAxis::Rows,
            SplitAxis::Rows => SplitAxis::Columns,
        }
    }
}

#[derive(Debug, Clone)]
struct TileRecord {
    id: String,
    kind: String,
    title: String,
    address: Option<String>,
}

#[derive(Debug, Clone)]
enum BspNode {
    Leaf(TileRecord),
    Split {
        axis: SplitAxis,
        ratio: f64,
        first: Box<BspNode>,
        second: Box<BspNode>,
    },
}

impl BspNode {
    fn tiles(&self, out: &mut Vec<TileRecord>) {
        match self {
            BspNode::Leaf(t) => out.push(t.clone()),
            BspNode::Split { first, second, .. } => {
                first.tiles(out);
                second.tiles(out);
            }
        }
    }

    fn count(&self) -> usize {
        match self {
            BspNode::Leaf(_) => 1,
            BspNode::Split { first, second, .. } => first.count() + second.count(),
        }
    }

    fn contains(&self, id: &str) -> bool {
        match self {
            BspNode::Leaf(t) => t.id == id,
            BspNode::Split { first, second, .. } => first.contains(id) || second.contains(id),
        }
    }

    fn filtered(&self, skip: &HashSet<String>) -> Option<BspNode> {
        match self {
            BspNode::Leaf(t) => {
                if skip.contains(&t.id) {
                    None
                } else {
                    Some(BspNode::Leaf(t.clone()))
                }
            }
            BspNode::Split {
                axis,
                ratio,
                first,
                second,
            } => match (first.filtered(skip), second.filtered(skip)) {
                (Some(a), Some(b)) => Some(BspNode::Split {
                    axis: *axis,
                    ratio: *ratio,
                    first: Box::new(a),
                    second: Box::new(b),
                }),
                (Some(a), None) => Some(a),
                (None, Some(b)) => Some(b),
                (None, None) => None,
            },
        }
    }

    fn layout(&self, rect: WmRect, gap: f64, out: &mut Vec<(TileRecord, WmRect)>) {
        match self {
            BspNode::Leaf(t) => out.push((t.clone(), rect)),
            BspNode::Split {
                axis,
                ratio,
                first,
                second,
            } => {
                let r = ratio.clamp(0.15, 0.85);
                match axis {
                    SplitAxis::Columns => {
                        let usable = (rect.w - gap).max(2.0);
                        let w1 = (usable * r).floor();
                        let w2 = (usable - w1).max(1.0);
                        first.layout(WmRect::new(rect.x, rect.y, w1, rect.h), gap, out);
                        second.layout(
                            WmRect::new(rect.x + w1 + gap, rect.y, w2, rect.h),
                            gap,
                            out,
                        );
                    }
                    SplitAxis::Rows => {
                        let usable = (rect.h - gap).max(2.0);
                        let h1 = (usable * r).floor();
                        let h2 = (usable - h1).max(1.0);
                        first.layout(WmRect::new(rect.x, rect.y, rect.w, h1), gap, out);
                        second.layout(
                            WmRect::new(rect.x, rect.y + h1 + gap, rect.w, h2),
                            gap,
                            out,
                        );
                    }
                }
            }
        }
    }

    fn insert_at(self, target_id: &str, new_tile: TileRecord, axis: SplitAxis) -> (BspNode, bool) {
        match self {
            BspNode::Leaf(existing) => {
                if existing.id == target_id {
                    (
                        BspNode::Split {
                            axis,
                            ratio: 0.5,
                            first: Box::new(BspNode::Leaf(existing)),
                            second: Box::new(BspNode::Leaf(new_tile)),
                        },
                        true,
                    )
                } else {
                    (BspNode::Leaf(existing), false)
                }
            }
            BspNode::Split {
                axis: cur_axis,
                ratio,
                first,
                second,
            } => {
                let (new_first, inserted) = first.insert_at(target_id, new_tile.clone(), axis);
                if inserted {
                    return (
                        BspNode::Split {
                            axis: cur_axis,
                            ratio,
                            first: Box::new(new_first),
                            second,
                        },
                        true,
                    );
                }
                let (new_second, inserted2) = second.insert_at(target_id, new_tile, axis);
                (
                    BspNode::Split {
                        axis: cur_axis,
                        ratio,
                        first: Box::new(new_first),
                        second: Box::new(new_second),
                    },
                    inserted2,
                )
            }
        }
    }

    fn remove(self, id: &str) -> Option<BspNode> {
        match self {
            BspNode::Leaf(t) => {
                if t.id == id {
                    None
                } else {
                    Some(BspNode::Leaf(t))
                }
            }
            BspNode::Split {
                axis,
                ratio,
                first,
                second,
            } => match (first.remove(id), second.remove(id)) {
                (Some(a), Some(b)) => Some(BspNode::Split {
                    axis,
                    ratio,
                    first: Box::new(a),
                    second: Box::new(b),
                }),
                (Some(a), None) => Some(a),
                (None, Some(b)) => Some(b),
                (None, None) => None,
            },
        }
    }

    fn swap_tiles(&mut self, a_id: &str, b_id: &str) -> bool {
        let Some(tile_a) = self.find_tile(a_id) else {
            return false;
        };
        let Some(tile_b) = self.find_tile(b_id) else {
            return false;
        };
        self.replace_tile_pair(a_id, &tile_b, b_id, &tile_a);
        true
    }

    fn find_tile(&self, id: &str) -> Option<TileRecord> {
        match self {
            BspNode::Leaf(t) => (t.id == id).then(|| t.clone()),
            BspNode::Split { first, second, .. } => {
                first.find_tile(id).or_else(|| second.find_tile(id))
            }
        }
    }

    fn replace_tile_pair(&mut self, id_a: &str, new_a: &TileRecord, id_b: &str, new_b: &TileRecord) {
        match self {
            BspNode::Leaf(t) => {
                if t.id == id_a {
                    *t = new_a.clone();
                } else if t.id == id_b {
                    *t = new_b.clone();
                }
            }
            BspNode::Split { first, second, .. } => {
                first.replace_tile_pair(id_a, new_a, id_b, new_b);
                second.replace_tile_pair(id_a, new_a, id_b, new_b);
            }
        }
    }

    fn toggle_parent_split(&mut self, target_id: &str) -> bool {
        match self {
            BspNode::Leaf(_) => false,
            BspNode::Split {
                axis,
                first,
                second,
                ..
            } => {
                let direct_child = matches!(&**first, BspNode::Leaf(t) if t.id == target_id)
                    || matches!(&**second, BspNode::Leaf(t) if t.id == target_id);
                if direct_child {
                    *axis = axis.toggled();
                    return true;
                }
                first.toggle_parent_split(target_id) || second.toggle_parent_split(target_id)
            }
        }
    }

    fn adjust_split_ratio(&mut self, target_id: &str, wanted_axis: SplitAxis, delta: f64) -> bool {
        match self {
            BspNode::Leaf(_) => false,
            BspNode::Split {
                axis,
                ratio,
                first,
                second,
            } => {
                let in_first = first.contains(target_id);
                let in_second = second.contains(target_id);
                if !in_first && !in_second {
                    return false;
                }
                // Try deepest matching ancestor first.
                let adjusted_child = if in_first {
                    first.adjust_split_ratio(target_id, wanted_axis, delta)
                } else {
                    second.adjust_split_ratio(target_id, wanted_axis, delta)
                };
                if adjusted_child {
                    return true;
                }
                if *axis == wanted_axis {
                    let sign = if in_first { 1.0 } else { -1.0 };
                    *ratio = (*ratio + sign * delta).clamp(0.15, 0.85);
                    return true;
                }
                false
            }
        }
    }
}

#[derive(Debug, Clone, Default)]
struct FloatingState {
    frames: HashMap<String, WmRect>,
    order: Vec<String>,
    minimized: Vec<String>,
    opened: usize,
}

#[derive(Debug, Clone, Default)]
struct PopoutState {
    frames: HashMap<String, WmRect>,
    order: Vec<String>,
    pinned: HashSet<String>,
    opened: usize,
}

#[derive(Debug, Clone)]
struct WorkspaceState {
    root: Option<BspNode>,
    focus: Option<String>,
    mode: WmLayoutMode,
    monocle: bool,
    fullscreen: bool,
    floating: FloatingState,
    popouts: PopoutState,
}

impl Default for WorkspaceState {
    fn default() -> Self {
        Self {
            root: None,
            focus: None,
            mode: WmLayoutMode::Dwindle,
            monocle: false,
            fullscreen: false,
            floating: FloatingState::default(),
            popouts: PopoutState::default(),
        }
    }
}

pub fn floating_clamp(frame: WmRect, area: WmRect) -> WmRect {
    let min_w = FLOATING_MIN_WIDTH.min(area.w.max(1.0));
    let max_h = (area.h - FLOATING_TITLEBAR_HEIGHT).max(1.0);
    let min_h = FLOATING_MIN_HEIGHT.min(max_h);
    let w = frame.w.clamp(min_w, area.w.max(min_w)).floor();
    let h = frame.h.clamp(min_h, max_h).floor();
    let min_y = area.y + FLOATING_TITLEBAR_HEIGHT;
    let max_x = (area.max_x() - w).max(area.x);
    let max_y = (area.max_y() - h).max(min_y);
    let x = frame.x.clamp(area.x, max_x).floor();
    let y = frame.y.clamp(min_y, max_y).floor();
    WmRect::new(x, y, w, h)
}

pub fn floating_open_frame(area: WmRect, cascade_index: usize) -> WmRect {
    let w = (area.w * 0.64).min(1100.0).floor();
    let h = (area.h * 0.68).min(760.0).floor();
    let step = (cascade_index % FLOATING_CASCADE_SLOTS) as f64 * FLOATING_CASCADE_STEP;
    let base_x = area.x + (area.w - w) / 2.0 + step;
    let base_y = area.y + FLOATING_TITLEBAR_HEIGHT + (area.h - FLOATING_TITLEBAR_HEIGHT - h) / 2.0 + step;
    floating_clamp(WmRect::new(base_x, base_y, w, h), area)
}

pub fn floating_from_tiled_spot(spot: WmRect, area: WmRect, cascade_index: usize) -> WmRect {
    let fills_both = spot.w > area.w * FLOATING_LONE_SHARE && spot.h > area.h * FLOATING_LONE_SHARE;
    if area.contains_rect(spot) && !fills_both {
        let inset = FLOATING_IN_PLACE_INSET;
        let candidate = WmRect::new(
            spot.x + inset,
            spot.y + inset + FLOATING_TITLEBAR_HEIGHT,
            spot.w - inset * 2.0,
            spot.h - inset * 2.0 - FLOATING_TITLEBAR_HEIGHT,
        );
        floating_clamp(candidate, area)
    } else {
        floating_open_frame(area, cascade_index)
    }
}

impl WorkspaceState {
    fn all_tiles(&self) -> Vec<TileRecord> {
        let mut out = Vec::new();
        if let Some(ref root) = self.root {
            root.tiles(&mut out);
        }
        out
    }

    fn tile_count(&self) -> usize {
        self.root.as_ref().map(|r| r.count()).unwrap_or(0)
    }

    fn tiled_layout(&self, area: WmRect) -> Vec<(TileRecord, WmRect)> {
        let popped: HashSet<String> = self.popouts.frames.keys().cloned().collect();
        let Some(ref root) = self.root else {
            return Vec::new();
        };
        let Some(filtered) = root.filtered(&popped) else {
            return Vec::new();
        };
        let mut out = Vec::new();
        filtered.layout(area, TILE_GAP_PT, &mut out);
        out
    }

    fn ensure_floating_frames(&mut self, area: WmRect) {
        let tiles = self.all_tiles();
        let tiled_spots: HashMap<String, WmRect> = self
            .tiled_layout(area)
            .into_iter()
            .map(|(t, r)| (t.id, r))
            .collect();
        for tile in &tiles {
            if !self.floating.frames.contains_key(&tile.id) {
                let frame = if let Some(pop) = self.popouts.frames.get(&tile.id) {
                    floating_clamp(*pop, area)
                } else if let Some(spot) = tiled_spots.get(&tile.id) {
                    floating_from_tiled_spot(*spot, area, self.floating.opened)
                } else {
                    floating_open_frame(area, self.floating.opened)
                };
                self.floating.frames.insert(tile.id.clone(), frame);
                self.floating.opened += 1;
            }
            if !self.floating.order.contains(&tile.id) {
                self.floating.order.push(tile.id.clone());
            }
        }
        self.prune_auxiliary_state();
    }

    fn prune_auxiliary_state(&mut self) {
        let valid: HashSet<String> = self.all_tiles().into_iter().map(|t| t.id).collect();
        self.floating.frames.retain(|id, _| valid.contains(id));
        self.floating.order.retain(|id| valid.contains(id));
        self.floating.minimized.retain(|id| valid.contains(id));
        self.popouts.frames.retain(|id, _| valid.contains(id));
        self.popouts.order.retain(|id| valid.contains(id));
        self.popouts.pinned.retain(|id| valid.contains(id));
    }

    fn raise_floating(&mut self, id: &str) {
        if let Some(pos) = self.floating.order.iter().position(|x| x == id) {
            let item = self.floating.order.remove(pos);
            self.floating.order.push(item);
        }
    }

    fn raise_popout(&mut self, id: &str) {
        if let Some(pos) = self.popouts.order.iter().position(|x| x == id) {
            let item = self.popouts.order.remove(pos);
            self.popouts.order.push(item);
        }
    }

    fn is_minimized(&self, id: &str) -> bool {
        self.floating.minimized.iter().any(|x| x == id)
    }

    fn set_mode(&mut self, next: WmLayoutMode, area: WmRect) {
        if self.mode == next {
            return;
        }
        match next {
            WmLayoutMode::Floating => {
                self.monocle = false;
                self.fullscreen = false;
                self.ensure_floating_frames(area);
                // Absorb popout frames and clear popout table.
                self.popouts.frames.clear();
                self.popouts.order.clear();
                self.popouts.pinned.clear();
            }
            WmLayoutMode::Scrolling => {
                self.monocle = false;
                self.fullscreen = false;
                self.popouts.frames.clear();
                self.popouts.order.clear();
                self.popouts.pinned.clear();
                self.floating.minimized.clear();
            }
            WmLayoutMode::Dwindle => {
                self.floating.minimized.clear();
            }
        }
        self.mode = next;
    }

    fn pick_visible_focus(&self) -> Option<String> {
        let tiles = self.all_tiles();
        if self.mode == WmLayoutMode::Floating {
            for id in self.floating.order.iter().rev() {
                if !self.is_minimized(id) {
                    return Some(id.clone());
                }
            }
            return None;
        }
        tiles.last().map(|t| t.id.clone())
    }
}

struct DesktopState {
    workspaces: [WorkspaceState; MAX_WORKSPACES],
    active: usize,
    next_id: u64,
}

impl Default for DesktopState {
    fn default() -> Self {
        Self {
            workspaces: std::array::from_fn(|_| WorkspaceState::default()),
            active: 0,
            next_id: 1,
        }
    }
}

impl DesktopState {
    fn alloc_tile_id(&mut self) -> String {
        let id = format!("tile-{}", self.next_id);
        self.next_id += 1;
        id
    }

    fn scrolling_placements(&self, ws_index: usize, area: WmRect) -> Vec<WmTilePlacement> {
        let ws = &self.workspaces[ws_index];
        let tiles = ws.all_tiles();
        if tiles.is_empty() {
            return Vec::new();
        }
        if tiles.len() == 1 || ws.fullscreen {
            let focus_id = ws.focus.as_deref().unwrap_or(&tiles[0].id);
            return tiles
                .iter()
                .enumerate()
                .map(|(i, tile)| {
                    let focused = tile.id == focus_id;
                    let visible = tiles.len() == 1 || focused;
                    WmTilePlacement {
                        id: tile.id.clone(),
                        kind: tile.kind.clone(),
                        title: tile.title.clone(),
                        address: tile.address.clone(),
                        workspace_index: ws_index as u32,
                        rect: area,
                        focused,
                        floating_chrome: false,
                        pinned: false,
                        minimized: false,
                        hidden: !visible,
                        z_index: i as u32,
                    }
                })
                .collect();
        }

        let col_w = (area.w * SCROLLING_COLUMN_WIDTH_RATIO).floor().max(120.0);
        let step = col_w + TILE_GAP_PT;
        let total_w = col_w * tiles.len() as f64 + TILE_GAP_PT * (tiles.len() - 1) as f64;
        let focused_idx = ws
            .focus
            .as_ref()
            .and_then(|fid| tiles.iter().position(|t| &t.id == fid))
            .unwrap_or(0);

        let focused_center = focused_idx as f64 * step + col_w / 2.0;
        let max_scroll = (total_w - area.w).max(0.0);
        let scroll_x = (focused_center - area.w / 2.0).clamp(0.0, max_scroll);

        tiles
            .iter()
            .enumerate()
            .map(|(i, tile)| {
                let x = area.x + i as f64 * step - scroll_x;
                let rect = WmRect::new(x, area.y, col_w, area.h);
                let visible = rect.max_x() > area.x + 1.0 && rect.x < area.max_x() - 1.0;
                WmTilePlacement {
                    id: tile.id.clone(),
                    kind: tile.kind.clone(),
                    title: tile.title.clone(),
                    address: tile.address.clone(),
                    workspace_index: ws_index as u32,
                    rect,
                    focused: ws.focus.as_deref() == Some(tile.id.as_str()),
                    floating_chrome: false,
                    pinned: false,
                    minimized: false,
                    hidden: !visible,
                    z_index: i as u32,
                }
            })
            .collect()
    }

    fn placements_for_active(&self, area: WmRect) -> Vec<WmTilePlacement> {
        let active_idx = self.active;
        let ws = &self.workspaces[active_idx];
        let mut result = Vec::new();

        match ws.mode {
            WmLayoutMode::Dwindle => {
                let tiled = ws.tiled_layout(area);
                if ws.fullscreen || ws.monocle {
                    let focus_id = ws
                        .focus
                        .as_deref()
                        .or_else(|| tiled.first().map(|(t, _)| t.id.as_str()));
                    for (i, (tile, _)) in tiled.iter().enumerate() {
                        let focused = Some(tile.id.as_str()) == focus_id;
                        result.push(WmTilePlacement {
                            id: tile.id.clone(),
                            kind: tile.kind.clone(),
                            title: tile.title.clone(),
                            address: tile.address.clone(),
                            workspace_index: active_idx as u32,
                            rect: area,
                            focused,
                            floating_chrome: false,
                            pinned: false,
                            minimized: false,
                            hidden: !focused,
                            z_index: i as u32,
                        });
                    }
                } else {
                    for (i, (tile, rect)) in tiled.into_iter().enumerate() {
                        let focused = ws.focus.as_deref() == Some(tile.id.as_str());
                        result.push(WmTilePlacement {
                            id: tile.id,
                            kind: tile.kind,
                            title: tile.title,
                            address: tile.address,
                            workspace_index: active_idx as u32,
                            rect,
                            focused,
                            floating_chrome: false,
                            pinned: false,
                            minimized: false,
                            hidden: false,
                            z_index: i as u32,
                        });
                    }
                }
            }
            WmLayoutMode::Floating => {
                let tiles: HashMap<String, TileRecord> = ws
                    .all_tiles()
                    .into_iter()
                    .map(|t| (t.id.clone(), t))
                    .collect();
                for (z, id) in ws.floating.order.iter().enumerate() {
                    let Some(tile) = tiles.get(id) else { continue };
                    let minimized = ws.is_minimized(id);
                    let raw = ws
                        .floating
                        .frames
                        .get(id)
                        .copied()
                        .unwrap_or_else(|| floating_open_frame(area, z));
                    let rect = if ws.fullscreen && ws.focus.as_deref() == Some(id.as_str()) {
                        area
                    } else {
                        floating_clamp(raw, area)
                    };
                    result.push(WmTilePlacement {
                        id: tile.id.clone(),
                        kind: tile.kind.clone(),
                        title: tile.title.clone(),
                        address: tile.address.clone(),
                        workspace_index: active_idx as u32,
                        rect,
                        focused: !minimized && ws.focus.as_deref() == Some(id.as_str()),
                        floating_chrome: !ws.fullscreen,
                        pinned: false,
                        minimized,
                        hidden: minimized,
                        z_index: 10 + z as u32,
                    });
                }
            }
            WmLayoutMode::Scrolling => {
                result.extend(self.scrolling_placements(active_idx, area));
            }
        }

        // Pop-outs: fullscreen hides all; monocle keeps pinned only (SHARED-WM-CONTRACT §10).
        if !ws.fullscreen {
            let mut z = 100u32;
            // 1. Pinned pop-outs from other workspaces draw first.
            for (ws_idx, other) in self.workspaces.iter().enumerate() {
                if ws_idx == active_idx || other.mode != WmLayoutMode::Dwindle {
                    continue;
                }
                let lookup: HashMap<String, TileRecord> = other
                    .all_tiles()
                    .into_iter()
                    .map(|t| (t.id.clone(), t))
                    .collect();
                for id in &other.popouts.order {
                    if !other.popouts.pinned.contains(id) {
                        continue;
                    }
                    let Some(tile) = lookup.get(id) else { continue };
                    let Some(&frame) = other.popouts.frames.get(id) else {
                        continue;
                    };
                    result.push(WmTilePlacement {
                        id: tile.id.clone(),
                        kind: tile.kind.clone(),
                        title: tile.title.clone(),
                        address: tile.address.clone(),
                        workspace_index: ws_idx as u32,
                        rect: floating_clamp(frame, area),
                        focused: false,
                        floating_chrome: true,
                        pinned: true,
                        minimized: false,
                        hidden: false,
                        z_index: z,
                    });
                    z += 1;
                }
            }

            // 2. Active workspace's own pop-outs draw on top.
            if ws.mode == WmLayoutMode::Dwindle {
                let lookup: HashMap<String, TileRecord> = ws
                    .all_tiles()
                    .into_iter()
                    .map(|t| (t.id.clone(), t))
                    .collect();
                for id in &ws.popouts.order {
                    let is_pinned = ws.popouts.pinned.contains(id);
                    if ws.monocle && !is_pinned {
                        continue;
                    }
                    let Some(tile) = lookup.get(id) else { continue };
                    let Some(&frame) = ws.popouts.frames.get(id) else {
                        continue;
                    };
                    result.push(WmTilePlacement {
                        id: tile.id.clone(),
                        kind: tile.kind.clone(),
                        title: tile.title.clone(),
                        address: tile.address.clone(),
                        workspace_index: active_idx as u32,
                        rect: floating_clamp(frame, area),
                        focused: ws.focus.as_deref() == Some(id.as_str()),
                        floating_chrome: true,
                        pinned: is_pinned,
                        minimized: false,
                        hidden: false,
                        z_index: z,
                    });
                    z += 1;
                }
            }
        }

        result
    }
}

fn find_directional_neighbor(
    rects: &[(TileRecord, WmRect)],
    origin_id: &str,
    direction: WmDirection,
) -> Option<String> {
    let (_, origin) = rects.iter().find(|(t, _)| t.id == origin_id)?;
    let mut best: Option<(f64, String)> = None;
    for (tile, rect) in rects {
        if tile.id == origin_id {
            continue;
        }
        let (primary, secondary) = match direction {
            WmDirection::Left => {
                if rect.mid_x() >= origin.mid_x() - 0.5 {
                    continue;
                }
                ((origin.x - rect.max_x()).max(0.0) + (origin.mid_x() - rect.mid_x()) * 0.25,
                 (origin.mid_y() - rect.mid_y()).abs())
            }
            WmDirection::Right => {
                if rect.mid_x() <= origin.mid_x() + 0.5 {
                    continue;
                }
                ((rect.x - origin.max_x()).max(0.0) + (rect.mid_x() - origin.mid_x()) * 0.25,
                 (origin.mid_y() - rect.mid_y()).abs())
            }
            WmDirection::Up => {
                if rect.mid_y() >= origin.mid_y() - 0.5 {
                    continue;
                }
                ((origin.y - rect.max_y()).max(0.0) + (origin.mid_y() - rect.mid_y()) * 0.25,
                 (origin.mid_x() - rect.mid_x()).abs())
            }
            WmDirection::Down => {
                if rect.mid_y() <= origin.mid_y() + 0.5 {
                    continue;
                }
                ((rect.y - origin.max_y()).max(0.0) + (rect.mid_y() - origin.mid_y()) * 0.25,
                 (origin.mid_x() - rect.mid_x()).abs())
            }
        };
        let score = primary * 4.0 + secondary;
        if best.as_ref().map(|(s, _)| score < *s).unwrap_or(true) {
            best = Some((score, tile.id.clone()));
        }
    }
    best.map(|(_, id)| id)
}

/// Stateful Omarchy 4.6 window manager exposed to Swift and Kotlin over UniFFI.
#[derive(uniffi::Object)]
pub struct WmEngine {
    state: Mutex<DesktopState>,
}

#[uniffi::export]
impl WmEngine {
    #[uniffi::constructor]
    pub fn new() -> Self {
        Self {
            state: Mutex::new(DesktopState::default()),
        }
    }

    pub fn active_workspace(&self) -> u32 {
        self.state.lock().unwrap().active as u32
    }

    pub fn switch_workspace(&self, index: u32) -> bool {
        let idx = index as usize;
        if idx >= MAX_WORKSPACES {
            return false;
        }
        let mut st = self.state.lock().unwrap();
        st.active = idx;
        true
    }

    pub fn snapshot(&self) -> WmDesktopSnapshot {
        let st = self.state.lock().unwrap();
        let workspaces = st
            .workspaces
            .iter()
            .enumerate()
            .map(|(idx, ws)| {
                let tiles: Vec<WmTileState> = ws
                    .all_tiles()
                    .into_iter()
                    .map(|t| {
                        let popped = ws.popouts.frames.contains_key(&t.id);
                        let pinned = ws.popouts.pinned.contains(&t.id);
                        let minimized = ws.is_minimized(&t.id);
                        WmTileState {
                            id: t.id,
                            kind: t.kind,
                            title: t.title,
                            address: t.address,
                            minimized,
                            popped_out: popped,
                            pinned,
                        }
                    })
                    .collect();
                WmWorkspaceSnapshot {
                    index: idx as u32,
                    layout_mode: ws.mode,
                    focused_tile_id: ws.focus.clone(),
                    monocle: ws.monocle,
                    fullscreen: ws.fullscreen,
                    tile_count: tiles.len() as u32,
                    tiles,
                }
            })
            .collect();
        WmDesktopSnapshot {
            active_workspace: st.active as u32,
            workspaces,
        }
    }

    pub fn open_tile(
        &self,
        kind: String,
        title: String,
        address: Option<String>,
        area: WmRect,
    ) -> Option<String> {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        if st.workspaces[active].tile_count() >= MAX_TILES_PER_WORKSPACE {
            return None;
        }
        let id = st.alloc_tile_id();
        let tile = TileRecord {
            id: id.clone(),
            kind,
            title,
            address,
        };
        let ws = &mut st.workspaces[active];
        if ws.root.is_none() {
            ws.root = Some(BspNode::Leaf(tile));
        } else {
            let target_id = ws
                .focus
                .clone()
                .filter(|fid| !ws.popouts.frames.contains_key(fid))
                .or_else(|| ws.tiled_layout(area).last().map(|(t, _)| t.id.clone()))
                .or_else(|| ws.all_tiles().last().map(|t| t.id.clone()))
                .unwrap();

            let axis = ws
                .tiled_layout(area)
                .into_iter()
                .find(|(t, _)| t.id == target_id)
                .map(|(_, r)| {
                    if r.w >= r.h {
                        SplitAxis::Columns
                    } else {
                        SplitAxis::Rows
                    }
                })
                .unwrap_or(SplitAxis::Columns);

            let root = ws.root.take().unwrap();
            let (new_root, _) = root.insert_at(&target_id, tile, axis);
            ws.root = Some(new_root);
        }

        if ws.mode == WmLayoutMode::Floating {
            let frame = floating_open_frame(area, ws.floating.opened);
            ws.floating.frames.insert(id.clone(), frame);
            ws.floating.order.push(id.clone());
            ws.floating.opened += 1;
        }
        ws.focus = Some(id.clone());
        Some(id)
    }

    pub fn close_focused(&self, area: WmRect) -> Option<String> {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let focus = st.workspaces[active].focus.clone()?;
        if Self::remove_tile_from_workspace(&mut st.workspaces[active], &focus, area) {
            Some(focus)
        } else {
            None
        }
    }

    pub fn close_tile(&self, tile_id: String, _area: WmRect) -> bool {
        let mut st = self.state.lock().unwrap();
        for ws in &mut st.workspaces {
            if Self::remove_tile_from_workspace(ws, &tile_id, _area) {
                return true;
            }
        }
        false
    }

    pub fn focus_tile(&self, tile_id: String) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        if !ws.root.as_ref().map(|r| r.contains(&tile_id)).unwrap_or(false) {
            return false;
        }
        ws.floating.minimized.retain(|x| x != &tile_id);
        if ws.mode == WmLayoutMode::Floating {
            ws.raise_floating(&tile_id);
        } else if ws.popouts.frames.contains_key(&tile_id) {
            ws.raise_popout(&tile_id);
        }
        ws.focus = Some(tile_id);
        true
    }

    pub fn focus_direction(&self, direction: WmDirection, area: WmRect) -> Option<String> {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        let origin = ws.focus.clone()?;

        match ws.mode {
            WmLayoutMode::Dwindle => {
                let rects = ws.tiled_layout(area);
                let next = find_directional_neighbor(&rects, &origin, direction)?;
                ws.focus = Some(next.clone());
                Some(next)
            }
            WmLayoutMode::Floating => {
                let visible: Vec<String> = ws
                    .floating
                    .order
                    .iter()
                    .filter(|id| !ws.is_minimized(id))
                    .cloned()
                    .collect();
                if visible.len() <= 1 {
                    return visible.first().cloned();
                }
                let pos = visible.iter().position(|id| id == &origin).unwrap_or(0);
                let backwards = matches!(direction, WmDirection::Left | WmDirection::Up);
                let next_idx = if backwards {
                    (pos + visible.len() - 1) % visible.len()
                } else {
                    (pos + 1) % visible.len()
                };
                let next = visible[next_idx].clone();
                ws.raise_floating(&next);
                ws.focus = Some(next.clone());
                Some(next)
            }
            WmLayoutMode::Scrolling => {
                let tiles = ws.all_tiles();
                let pos = tiles.iter().position(|t| t.id == origin)?;
                let next_idx = match direction {
                    WmDirection::Left if pos > 0 => pos - 1,
                    WmDirection::Right if pos + 1 < tiles.len() => pos + 1,
                    _ => return None,
                };
                let next = tiles[next_idx].id.clone();
                ws.focus = Some(next.clone());
                Some(next)
            }
        }
    }

    pub fn swap_direction(&self, direction: WmDirection, area: WmRect) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        let Some(origin) = ws.focus.clone() else {
            return false;
        };
        match ws.mode {
            WmLayoutMode::Dwindle => {
                let rects = ws.tiled_layout(area);
                let Some(target) = find_directional_neighbor(&rects, &origin, direction) else {
                    return false;
                };
                if let Some(ref mut root) = ws.root {
                    return root.swap_tiles(&origin, &target);
                }
                false
            }
            WmLayoutMode::Scrolling => {
                let tiles = ws.all_tiles();
                let Some(pos) = tiles.iter().position(|t| t.id == origin) else {
                    return false;
                };
                let neighbor_idx = match direction {
                    WmDirection::Left if pos > 0 => pos - 1,
                    WmDirection::Right if pos + 1 < tiles.len() => pos + 1,
                    _ => return false,
                };
                let target = tiles[neighbor_idx].id.clone();
                if let Some(ref mut root) = ws.root {
                    return root.swap_tiles(&origin, &target);
                }
                false
            }
            WmLayoutMode::Floating => false,
        }
    }

    pub fn resize_focused(&self, direction: WmDirection, delta: f64, area: WmRect) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        let Some(focus) = ws.focus.clone() else {
            return false;
        };
        if ws.mode == WmLayoutMode::Floating || ws.popouts.frames.contains_key(&focus) {
            let step = if delta.abs() <= 1.0 { 100.0 } else { delta.abs() };
            let (dw, dh) = match direction {
                WmDirection::Right => (step, 0.0),
                WmDirection::Left => (-step, 0.0),
                WmDirection::Down => (0.0, step),
                WmDirection::Up => (0.0, -step),
            };
            let table = if ws.mode == WmLayoutMode::Floating {
                &mut ws.floating.frames
            } else {
                &mut ws.popouts.frames
            };
            if let Some(frame) = table.get(&focus).copied() {
                let resized = WmRect::new(frame.x, frame.y, frame.w + dw, frame.h + dh);
                table.insert(focus, floating_clamp(resized, area));
                return true;
            }
            return false;
        }
        if ws.mode == WmLayoutMode::Dwindle {
            let (axis, signed_delta) = match direction {
                WmDirection::Right => (SplitAxis::Columns, delta.abs().min(0.25)),
                WmDirection::Left => (SplitAxis::Columns, -delta.abs().min(0.25)),
                WmDirection::Down => (SplitAxis::Rows, delta.abs().min(0.25)),
                WmDirection::Up => (SplitAxis::Rows, -delta.abs().min(0.25)),
            };
            if let Some(ref mut root) = ws.root {
                return root.adjust_split_ratio(&focus, axis, signed_delta);
            }
        }
        false
    }

    pub fn toggle_split(&self) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        if ws.mode != WmLayoutMode::Dwindle {
            return false;
        }
        let Some(focus) = ws.focus.clone() else {
            return false;
        };
        if let Some(ref mut root) = ws.root {
            return root.toggle_parent_split(&focus);
        }
        false
    }

    pub fn cycle_layout(&self, backwards: bool, area: WmRect) -> WmLayoutMode {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let next = st.workspaces[active].mode.cycled(backwards);
        st.workspaces[active].set_mode(next, area);
        next
    }

    pub fn set_layout(&self, mode: WmLayoutMode, area: WmRect) -> WmLayoutMode {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        st.workspaces[active].set_mode(mode, area);
        mode
    }

    pub fn toggle_popout(&self, area: WmRect) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        if ws.mode != WmLayoutMode::Dwindle {
            return false;
        }
        let Some(focus) = ws.focus.clone() else {
            return false;
        };
        if ws.popouts.frames.contains_key(&focus) {
            ws.popouts.frames.remove(&focus);
            ws.popouts.order.retain(|id| id != &focus);
            ws.popouts.pinned.remove(&focus);
            return false;
        }
        let spot = ws
            .tiled_layout(area)
            .into_iter()
            .find(|(t, _)| t.id == focus)
            .map(|(_, r)| r)
            .unwrap_or(area);
        let frame = floating_from_tiled_spot(spot, area, ws.popouts.opened);
        ws.popouts.opened += 1;
        ws.popouts.frames.insert(focus.clone(), frame);
        ws.popouts.order.push(focus);
        true
    }

    pub fn toggle_pin(&self, area: WmRect) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        if ws.mode != WmLayoutMode::Dwindle {
            return false;
        }
        let Some(focus) = ws.focus.clone() else {
            return false;
        };
        if ws.popouts.pinned.contains(&focus) {
            ws.popouts.pinned.remove(&focus);
            ws.popouts.frames.remove(&focus);
            ws.popouts.order.retain(|id| id != &focus);
            return false;
        }
        if !ws.popouts.frames.contains_key(&focus) {
            let spot = ws
                .tiled_layout(area)
                .into_iter()
                .find(|(t, _)| t.id == focus)
                .map(|(_, r)| r)
                .unwrap_or(area);
            let frame = floating_from_tiled_spot(spot, area, ws.popouts.opened);
            ws.popouts.opened += 1;
            ws.popouts.frames.insert(focus.clone(), frame);
            ws.popouts.order.push(focus.clone());
        }
        ws.popouts.pinned.insert(focus);
        true
    }

    pub fn toggle_minimize(&self) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        if ws.mode != WmLayoutMode::Floating {
            return false;
        }
        let Some(focus) = ws.focus.clone() else {
            return false;
        };
        if ws.is_minimized(&focus) {
            return false;
        }
        ws.floating.minimized.push(focus);
        ws.focus = ws.pick_visible_focus();
        true
    }

    pub fn unminimize_last(&self) -> Option<String> {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        let id = ws.floating.minimized.pop()?;
        ws.raise_floating(&id);
        ws.focus = Some(id.clone());
        Some(id)
    }

    pub fn restore_minimized(&self, tile_id: String) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        if !ws.is_minimized(&tile_id) {
            return false;
        }
        ws.floating.minimized.retain(|x| x != &tile_id);
        ws.raise_floating(&tile_id);
        ws.focus = Some(tile_id);
        true
    }

    pub fn toggle_monocle(&self) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        ws.monocle = !ws.monocle;
        ws.monocle
    }

    pub fn toggle_fullscreen(&self) -> bool {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        ws.fullscreen = !ws.fullscreen;
        ws.fullscreen
    }

    pub fn move_floating(&self, tile_id: String, dx: f64, dy: f64, area: WmRect) -> Option<WmRect> {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        if ws.mode == WmLayoutMode::Floating {
            let cur = ws.floating.frames.get(&tile_id).copied()?;
            let next = floating_clamp(WmRect::new(cur.x + dx, cur.y + dy, cur.w, cur.h), area);
            ws.floating.frames.insert(tile_id.clone(), next);
            ws.raise_floating(&tile_id);
            ws.focus = Some(tile_id);
            return Some(next);
        }
        if let Some(cur) = ws.popouts.frames.get(&tile_id).copied() {
            let next = floating_clamp(WmRect::new(cur.x + dx, cur.y + dy, cur.w, cur.h), area);
            ws.popouts.frames.insert(tile_id.clone(), next);
            ws.raise_popout(&tile_id);
            ws.focus = Some(tile_id);
            return Some(next);
        }
        None
    }

    pub fn resize_floating(
        &self,
        tile_id: String,
        dw: f64,
        dh: f64,
        area: WmRect,
    ) -> Option<WmRect> {
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        let ws = &mut st.workspaces[active];
        if ws.mode == WmLayoutMode::Floating {
            let cur = ws.floating.frames.get(&tile_id).copied()?;
            let next = floating_clamp(WmRect::new(cur.x, cur.y, cur.w + dw, cur.h + dh), area);
            ws.floating.frames.insert(tile_id.clone(), next);
            return Some(next);
        }
        if let Some(cur) = ws.popouts.frames.get(&tile_id).copied() {
            let next = floating_clamp(WmRect::new(cur.x, cur.y, cur.w + dw, cur.h + dh), area);
            ws.popouts.frames.insert(tile_id.clone(), next);
            return Some(next);
        }
        None
    }

    pub fn move_focused_to_workspace(&self, target_index: u32, area: WmRect) -> bool {
        let target = target_index as usize;
        let mut st = self.state.lock().unwrap();
        let active = st.active;
        if target >= MAX_WORKSPACES || target == active {
            return false;
        }
        if st.workspaces[target].tile_count() >= MAX_TILES_PER_WORKSPACE {
            return false;
        }
        let Some(focus_id) = st.workspaces[active].focus.clone() else {
            return false;
        };
        let Some(tile) = st.workspaces[active]
            .root
            .as_ref()
            .and_then(|r| r.find_tile(&focus_id))
        else {
            return false;
        };
        Self::remove_tile_from_workspace(&mut st.workspaces[active], &focus_id, area);
        let dst = &mut st.workspaces[target];
        if dst.root.is_none() {
            dst.root = Some(BspNode::Leaf(tile.clone()));
        } else {
            let anchor = dst
                .focus
                .clone()
                .or_else(|| dst.all_tiles().last().map(|t| t.id.clone()))
                .unwrap();
            let root = dst.root.take().unwrap();
            let (new_root, _) = root.insert_at(&anchor, tile.clone(), SplitAxis::Columns);
            dst.root = Some(new_root);
        }
        if dst.mode == WmLayoutMode::Floating {
            let frame = floating_open_frame(area, dst.floating.opened);
            dst.floating.frames.insert(tile.id.clone(), frame);
            dst.floating.order.push(tile.id.clone());
            dst.floating.opened += 1;
        }
        dst.focus = Some(tile.id);
        true
    }

    pub fn layout_placements(&self, area: WmRect) -> Vec<WmTilePlacement> {
        let st = self.state.lock().unwrap();
        st.placements_for_active(area)
    }

    pub fn workspace_preview_input(
        &self,
        workspace_index: u32,
        area: WmRect,
    ) -> WorkspacePreviewInput {
        let st = self.state.lock().unwrap();
        let idx = (workspace_index as usize).min(MAX_WORKSPACES - 1);
        let ws = &st.workspaces[idx];
        let safe_w = area.w.max(320.0);
        let safe_h = area.h.max(200.0);
        let unit_area = WmRect::new(0.0, 0.0, safe_w, safe_h);

        let rects: HashMap<String, WmRect> = match ws.mode {
            WmLayoutMode::Dwindle => ws
                .tiled_layout(unit_area)
                .into_iter()
                .map(|(t, r)| (t.id, r))
                .collect(),
            WmLayoutMode::Floating => ws.floating.frames.clone(),
            WmLayoutMode::Scrolling => {
                let all = ws.all_tiles();
                let n = all.len().max(1) as f64;
                let col = safe_w / n;
                all.into_iter()
                    .enumerate()
                    .map(|(i, t)| (t.id, WmRect::new(i as f64 * col, 0.0, col, safe_h)))
                    .collect()
            }
        };

        let tiles = ws
            .all_tiles()
            .into_iter()
            .map(|t| {
                let r = rects.get(&t.id).copied().unwrap_or(unit_area);
                PreviewTileInput {
                    id: t.id.clone(),
                    x: (r.x / safe_w).clamp(0.0, 1.0),
                    y: (r.y / safe_h).clamp(0.0, 1.0),
                    w: (r.w / safe_w).clamp(0.05, 1.0),
                    h: (r.h / safe_h).clamp(0.05, 1.0),
                    kind: t.kind.clone(),
                    title: t.title,
                    icon_key: t.kind,
                    focused: ws.focus.as_deref() == Some(t.id.as_str()),
                    minimized: ws.is_minimized(&t.id),
                }
            })
            .collect();

        WorkspacePreviewInput {
            workspace_id: workspace_index + 1,
            layout_mode: ws.mode.as_str().to_string(),
            stage_width: safe_w,
            stage_height: safe_h,
            tiles,
        }
    }
}

impl WmEngine {
    fn remove_tile_from_workspace(ws: &mut WorkspaceState, id: &str, _area: WmRect) -> bool {
        let Some(root) = ws.root.take() else {
            return false;
        };
        if !root.contains(id) {
            ws.root = Some(root);
            return false;
        }
        ws.root = root.remove(id);
        ws.prune_auxiliary_state();
        if ws.focus.as_deref() == Some(id) {
            ws.focus = ws.pick_visible_focus();
        }
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn area() -> WmRect {
        WmRect::new(0.0, 26.0, 1194.0, 808.0)
    }

    #[test]
    fn opens_dwindle_bsp_tiles_with_4pt_gaps_and_caps_at_8() {
        let wm = WmEngine::new();
        let a = area();
        let t1 = wm.open_tile("terminal".into(), "Terminal".into(), None, a).unwrap();
        let t2 = wm.open_tile("web".into(), "Browser".into(), None, a).unwrap();
        let t3 = wm.open_tile("notes".into(), "Notes".into(), None, a).unwrap();

        let p = wm.layout_placements(a);
        assert_eq!(p.len(), 3);
        let r1 = p.iter().find(|x| x.id == t1).unwrap().rect;
        let r2 = p.iter().find(|x| x.id == t2).unwrap().rect;
        let r3 = p.iter().find(|x| x.id == t3).unwrap().rect;
        // 4 pt horizontal gap between left (t1) and right column (t2/t3)
        assert!((r2.x - r1.max_x() - TILE_GAP_PT).abs() < 0.01);
        // 4 pt vertical gap between t2 and t3
        assert!((r3.y - r2.max_y() - TILE_GAP_PT).abs() < 0.01);

        // Fill up to 8, 9th rejected
        for i in 4..=8 {
            assert!(wm.open_tile("terminal".into(), format!("T{i}"), None, a).is_some());
        }
        assert!(wm.open_tile("terminal".into(), "T9".into(), None, a).is_none());
    }

    #[test]
    fn focus_swap_toggle_split_and_resize_in_dwindle() {
        let wm = WmEngine::new();
        let a = area();
        let t1 = wm.open_tile("terminal".into(), "Left".into(), None, a).unwrap();
        let t2 = wm.open_tile("web".into(), "Right".into(), None, a).unwrap();
        assert_eq!(wm.snapshot().workspaces[0].focused_tile_id.as_deref(), Some(t2.as_str()));

        // Focus left -> t1
        assert_eq!(wm.focus_direction(WmDirection::Left, a).as_deref(), Some(t1.as_str()));

        // Resize t1 wider to the right
        let before_w = wm.layout_placements(a).iter().find(|x| x.id == t1).unwrap().rect.w;
        assert!(wm.resize_focused(WmDirection::Right, 0.1, a));
        let after_w = wm.layout_placements(a).iter().find(|x| x.id == t1).unwrap().rect.w;
        assert!(after_w > before_w + 50.0);

        // Swap t1 right -> t1 moves to right side
        let before_x = wm.layout_placements(a).iter().find(|x| x.id == t1).unwrap().rect.x;
        assert!(wm.swap_direction(WmDirection::Right, a));
        let after_x = wm.layout_placements(a).iter().find(|x| x.id == t1).unwrap().rect.x;
        assert!(after_x > before_x);

        // Toggle split flips Columns -> Rows
        assert!(wm.toggle_split());
        let p = wm.layout_placements(a);
        assert!((p[0].rect.x - p[1].rect.x).abs() < 0.01);
        assert!(p[1].rect.y > p[0].rect.y);
    }

    #[test]
    fn layout_cycle_preserves_bsp_and_handles_floating_minimize_restore() {
        let wm = WmEngine::new();
        let a = area();
        let t1 = wm.open_tile("terminal".into(), "One".into(), None, a).unwrap();
        let t2 = wm.open_tile("notes".into(), "Two".into(), None, a).unwrap();
        let tiled_before = wm.layout_placements(a);

        // Dwindle -> Floating
        assert_eq!(wm.cycle_layout(false, a), WmLayoutMode::Floating);
        let float_p = wm.layout_placements(a);
        assert!(float_p.iter().all(|x| x.floating_chrome));
        assert!(float_p.iter().all(|x| x.rect.y >= a.y + FLOATING_TITLEBAR_HEIGHT));

        // Minimize focused (t2) -> focus shifts to visible t1
        assert!(wm.toggle_minimize());
        assert_eq!(wm.snapshot().workspaces[0].focused_tile_id.as_deref(), Some(t1.as_str()));
        let p_min = wm.layout_placements(a);
        assert!(p_min.iter().find(|x| x.id == t2).unwrap().minimized);

        // Unminimize last restores t2 and focuses it
        assert_eq!(wm.unminimize_last().as_deref(), Some(t2.as_str()));
        assert_eq!(wm.snapshot().workspaces[0].focused_tile_id.as_deref(), Some(t2.as_str()));

        // Floating -> Scrolling -> Dwindle restores original BSP layout
        assert_eq!(wm.cycle_layout(false, a), WmLayoutMode::Scrolling);
        assert_eq!(wm.cycle_layout(false, a), WmLayoutMode::Dwindle);
        let tiled_after = wm.layout_placements(a);
        assert_eq!(tiled_before.len(), tiled_after.len());
        for (b, af) in tiled_before.iter().zip(tiled_after.iter()) {
            assert_eq!(b.id, af.id);
            assert!((b.rect.w - af.rect.w).abs() < 1.0);
        }
    }

    #[test]
    fn popout_reflows_bsp_and_pinned_popout_follows_across_workspaces() {
        let wm = WmEngine::new();
        let a = area();
        let t1 = wm.open_tile("terminal".into(), "Term".into(), None, a).unwrap();
        let t2 = wm.open_tile("web".into(), "Web".into(), None, a).unwrap();

        // Pin t2 -> t1 reflows to full width, t2 floats pinned
        assert!(wm.toggle_pin(a));
        let p1 = wm.layout_placements(a);
        let r1 = p1.iter().find(|x| x.id == t1).unwrap().rect;
        assert!((r1.w - a.w).abs() < 1.0, "remaining tiled window must reflow without a hole");
        assert!(p1.iter().find(|x| x.id == t2).unwrap().pinned);

        // Switch to workspace 2: pinned t2 follows!
        assert!(wm.switch_workspace(1));
        let p2 = wm.layout_placements(a);
        assert_eq!(p2.len(), 1);
        assert_eq!(p2[0].id, t2);
        assert!(p2[0].pinned);
    }

    #[test]
    fn scrolling_layout_gives_lone_tile_full_width_and_multi_tiles_49_percent() {
        let wm = WmEngine::new();
        let a = area();
        let t1 = wm.open_tile("terminal".into(), "One".into(), None, a).unwrap();
        wm.set_layout(WmLayoutMode::Scrolling, a);
        let lone = wm.layout_placements(a);
        assert_eq!(lone.len(), 1);
        assert!((lone[0].rect.w - a.w).abs() < 1.0);

        let t2 = wm.open_tile("notes".into(), "Two".into(), None, a).unwrap();
        let multi = wm.layout_placements(a);
        assert_eq!(multi.len(), 2);
        let expected_col = (a.w * SCROLLING_COLUMN_WIDTH_RATIO).floor();
        assert!((multi[0].rect.w - expected_col).abs() < 1.0);
        assert!((multi[1].rect.w - expected_col).abs() < 1.0);
        assert_eq!(multi[1].id, t2);
        assert_eq!(wm.focus_direction(WmDirection::Left, a).as_deref(), Some(t1.as_str()));
    }

    #[test]
    fn floating_move_and_resize_clamp_to_area_and_min_size() {
        let wm = WmEngine::new();
        let a = area();
        let t1 = wm.open_tile("terminal".into(), "Term".into(), None, a).unwrap();
        wm.set_layout(WmLayoutMode::Floating, a);

        let moved = wm.move_floating(t1.clone(), -9999.0, -9999.0, a).unwrap();
        assert_eq!(moved.x, a.x);
        assert_eq!(moved.y, a.y + FLOATING_TITLEBAR_HEIGHT);

        let shrunk = wm.resize_floating(t1.clone(), -9999.0, -9999.0, a).unwrap();
        assert_eq!(shrunk.w, FLOATING_MIN_WIDTH);
        assert_eq!(shrunk.h, FLOATING_MIN_HEIGHT);
    }

    #[test]
    fn moves_focused_tile_across_workspaces_and_builds_preview_input() {
        let wm = WmEngine::new();
        let a = area();
        let t1 = wm.open_tile("terminal".into(), "Term".into(), None, a).unwrap();
        let _t2 = wm.open_tile("notes".into(), "Notes".into(), None, a).unwrap();
        assert!(wm.focus_tile(t1.clone()));
        assert!(wm.move_focused_to_workspace(2, a));

        let snap = wm.snapshot();
        assert_eq!(snap.workspaces[0].tile_count, 1);
        assert_eq!(snap.workspaces[2].tile_count, 1);
        assert_eq!(snap.workspaces[2].tiles[0].id, t1);

        let preview_in = wm.workspace_preview_input(2, a);
        assert_eq!(preview_in.workspace_id, 3);
        assert_eq!(preview_in.tiles.len(), 1);
        assert!(preview_in.tiles[0].focused);
    }
}
