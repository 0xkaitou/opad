use serde_json::{Map, Value};

#[derive(uniffi::Error, thiserror::Error, Debug, Clone, PartialEq, Eq)]
pub enum ShellJsonError {
    #[error("Invalid shell.json: {detail}")]
    InvalidJson { detail: String },
}

#[derive(uniffi::Record, Debug, Clone, Default, PartialEq, Eq)]
pub struct ShellJsonSettings {
    pub bar_position: Option<String>,
    pub bar_background: Option<String>,
    pub bar_hidden: Option<bool>,
    pub dock_position: Option<String>,
    pub dock_visibility: Option<String>,
    pub dock_background: Option<String>,
    pub dock_pinned: Option<Vec<String>>,
    pub theme: Option<String>,
    pub workspace_layout: Option<String>,
    pub window_opacity: Option<String>,
    pub animations_enabled: Option<bool>,
}

fn str_field(obj: &Map<String, Value>, key: &str) -> Option<String> {
    obj.get(key)
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
}

fn bool_field(obj: &Map<String, Value>, key: &str) -> Option<bool> {
    obj.get(key).and_then(|v| v.as_bool())
}

/// Parses an upstream Omarchy 4.6 `shell.json` leniently, ignoring unknown keys.
#[uniffi::export]
pub fn parse_shell_json(raw_json: String) -> Result<ShellJsonSettings, ShellJsonError> {
    if raw_json.trim().is_empty() {
        return Ok(ShellJsonSettings::default());
    }
    let val: Value = serde_json::from_str(&raw_json).map_err(|e| ShellJsonError::InvalidJson {
        detail: e.to_string(),
    })?;
    let Some(root) = val.as_object() else {
        return Err(ShellJsonError::InvalidJson {
            detail: "shell.json root must be a JSON object".to_string(),
        });
    };

    let mut out = ShellJsonSettings::default();
    if let Some(bar) = root.get("bar").and_then(|v| v.as_object()) {
        out.bar_position = str_field(bar, "position").map(|s| s.to_ascii_lowercase());
        out.bar_background = str_field(bar, "background").map(|s| s.to_ascii_lowercase());
        out.bar_hidden = bool_field(bar, "hidden");
    }
    if let Some(dock) = root.get("dock").and_then(|v| v.as_object()) {
        out.dock_position = str_field(dock, "position").map(|s| s.to_ascii_lowercase());
        out.dock_visibility = str_field(dock, "visibility").map(|s| s.to_ascii_lowercase());
        out.dock_background = str_field(dock, "background").map(|s| s.to_ascii_lowercase());
        if let Some(arr) = dock.get("pinned").and_then(|v| v.as_array()) {
            out.dock_pinned = Some(
                arr.iter()
                    .filter_map(|v| v.as_str().map(|s| s.to_string()))
                    .collect(),
            );
        }
    }
    if let Some(wm) = root.get("wm").and_then(|v| v.as_object()) {
        out.workspace_layout = str_field(wm, "workspaceLayout").map(|s| s.to_ascii_lowercase());
        out.window_opacity = str_field(wm, "windowOpacity").map(|s| s.to_ascii_lowercase());
    }
    out.theme = str_field(root, "theme");
    out.animations_enabled = bool_field(root, "animations");
    Ok(out)
}

fn ensure_object<'a>(root: &'a mut Map<String, Value>, key: &str) -> &'a mut Map<String, Value> {
    let entry = root
        .entry(key.to_string())
        .or_insert_with(|| Value::Object(Map::new()));
    if !entry.is_object() {
        *entry = Value::Object(Map::new());
    }
    entry.as_object_mut().unwrap()
}

/// Lossless merge into an existing `shell.json`, preserving all unknown top-level and nested
/// Omarchy 4.6 keys (`plugins`, `bar.layout`, `idle`, etc.). Starts a `version: 1` object if empty.
#[uniffi::export]
pub fn merge_shell_json(
    existing_json: String,
    updates: ShellJsonSettings,
) -> Result<String, ShellJsonError> {
    let mut root: Map<String, Value> = if existing_json.trim().is_empty() {
        let mut m = Map::new();
        m.insert("version".to_string(), Value::Number(1.into()));
        m
    } else {
        let val: Value =
            serde_json::from_str(&existing_json).map_err(|e| ShellJsonError::InvalidJson {
                detail: e.to_string(),
            })?;
        match val {
            Value::Object(m) => m,
            _ => {
                return Err(ShellJsonError::InvalidJson {
                    detail: "shell.json root must be a JSON object".to_string(),
                });
            }
        }
    };

    if updates.bar_position.is_some()
        || updates.bar_background.is_some()
        || updates.bar_hidden.is_some()
    {
        let bar = ensure_object(&mut root, "bar");
        if let Some(pos) = updates.bar_position {
            bar.insert("position".to_string(), Value::String(pos));
        }
        if let Some(bg) = updates.bar_background {
            bar.insert("background".to_string(), Value::String(bg));
        }
        if let Some(hidden) = updates.bar_hidden {
            bar.insert("hidden".to_string(), Value::Bool(hidden));
        }
    }

    if updates.dock_position.is_some()
        || updates.dock_visibility.is_some()
        || updates.dock_background.is_some()
        || updates.dock_pinned.is_some()
    {
        let dock = ensure_object(&mut root, "dock");
        if let Some(pos) = updates.dock_position {
            dock.insert("position".to_string(), Value::String(pos));
        }
        if let Some(vis) = updates.dock_visibility {
            dock.insert("visibility".to_string(), Value::String(vis));
        }
        if let Some(bg) = updates.dock_background {
            dock.insert("background".to_string(), Value::String(bg));
        }
        if let Some(pinned) = updates.dock_pinned {
            dock.insert(
                "pinned".to_string(),
                Value::Array(pinned.into_iter().map(Value::String).collect()),
            );
        }
    }

    if updates.workspace_layout.is_some() || updates.window_opacity.is_some() {
        let wm = ensure_object(&mut root, "wm");
        if let Some(layout) = updates.workspace_layout {
            wm.insert("workspaceLayout".to_string(), Value::String(layout));
        }
        if let Some(opacity) = updates.window_opacity {
            wm.insert("windowOpacity".to_string(), Value::String(opacity));
        }
    }

    if let Some(theme) = updates.theme {
        root.insert("theme".to_string(), Value::String(theme));
    }
    if let Some(anim) = updates.animations_enabled {
        root.insert("animations".to_string(), Value::Bool(anim));
    }

    serde_json::to_string_pretty(&Value::Object(root)).map_err(|e| ShellJsonError::InvalidJson {
        detail: e.to_string(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lossless_merge_preserves_unknown_omarchy_keys() {
        let existing = serde_json::json!({
            "version": 1,
            "bar": {
                "position": "top",
                "background": "none",
                "layout": { "left": ["omarchy.menu"], "tray": { "spacing": 4 } }
            },
            "dock": {
                "position": "bottom",
                "customFutureFlag": true
            },
            "plugins": {
                "installed": ["dracula"],
                "workspacePreviewEnabled": true
            },
            "idle": { "screensaver": 150 }
        })
        .to_string();

        let updates = ShellJsonSettings {
            bar_background: Some("glassy".into()),
            dock_visibility: Some("always".into()),
            theme: Some("tokyo-night".into()),
            ..Default::default()
        };

        let merged = merge_shell_json(existing, updates).unwrap();
        let val: Value = serde_json::from_str(&merged).unwrap();
        assert_eq!(val["version"], 1);
        assert_eq!(val["bar"]["position"], "top");
        assert_eq!(val["bar"]["background"], "glassy");
        assert_eq!(val["bar"]["layout"]["tray"]["spacing"], 4);
        assert_eq!(val["dock"]["customFutureFlag"], true);
        assert_eq!(val["dock"]["visibility"], "always");
        assert_eq!(val["plugins"]["installed"][0], "dracula");
        assert_eq!(val["idle"]["screensaver"], 150);
        assert_eq!(val["theme"], "tokyo-night");

        let parsed = parse_shell_json(merged).unwrap();
        assert_eq!(parsed.bar_background.as_deref(), Some("glassy"));
        assert_eq!(parsed.dock_visibility.as_deref(), Some("always"));
        assert_eq!(parsed.theme.as_deref(), Some("tokyo-night"));
    }

    #[test]
    fn empty_shell_json_initializes_version_1() {
        let merged = merge_shell_json(
            "".into(),
            ShellJsonSettings {
                bar_position: Some("bottom".into()),
                ..Default::default()
            },
        )
        .unwrap();
        let val: Value = serde_json::from_str(&merged).unwrap();
        assert_eq!(val["version"], 1);
        assert_eq!(val["bar"]["position"], "bottom");
    }

    #[test]
    fn rejects_invalid_json_and_non_object_root() {
        assert!(parse_shell_json("not json".into()).is_err());
        assert!(parse_shell_json("[1, 2, 3]".into()).is_err());
        assert!(merge_shell_json("42".into(), ShellJsonSettings::default()).is_err());
    }
}
