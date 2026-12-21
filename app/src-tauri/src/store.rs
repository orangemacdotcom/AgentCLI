//! Settings and app state, kept as JSON in the app's data folder.

use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use std::collections::HashMap;
use std::fs;
use std::path::PathBuf;

pub struct Theme {
    pub name: &'static str,
    pub foreground: &'static str,
    pub background: &'static str,
    pub cursor: &'static str,
    pub selection: &'static str,
    pub dark: bool,
}

pub const THEMES: [Theme; 6] = [
    Theme { name: "Claude Dark", foreground: "#E6E6E6", background: "#1C1C1F", cursor: "#D97857", selection: "#3A5A7A", dark: true },
    Theme { name: "Claude Light", foreground: "#1F1E1D", background: "#FAF9F5", cursor: "#C96442", selection: "#B4D5FE", dark: false },
    Theme { name: "Solarized Dark", foreground: "#839496", background: "#002B36", cursor: "#93A1A1", selection: "#073642", dark: true },
    Theme { name: "Solarized Light", foreground: "#657B83", background: "#FDF6E3", cursor: "#586E75", selection: "#EEE8D5", dark: false },
    Theme { name: "Midnight", foreground: "#C8D3F5", background: "#13182E", cursor: "#82AAFF", selection: "#2F334D", dark: true },
    Theme { name: "Terminal Basic", foreground: "#000000", background: "#FFFFFF", cursor: "#7F7F7F", selection: "#A5CDFF", dark: false },
];

pub fn themes_json() -> Value {
    let mut m = Map::new();
    for t in &THEMES {
        m.insert(t.name.into(), json!({ "foreground": t.foreground, "background": t.background, "cursor": t.cursor, "selection": t.selection, "dark": t.dark }));
    }
    Value::Object(m)
}

pub fn theme(name: &str) -> &'static Theme {
    THEMES.iter().find(|t| t.name == name).unwrap_or(&THEMES[4])
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Settings {
    pub theme: String,
    pub font_family: String,
    pub font_size: u32,
    pub cursor_style: String,
    pub cursor_blink: bool,
    #[serde(rename = "showCLITitle")]
    pub show_cli_title: bool,
    pub option_as_meta: bool,
    pub scrollback: u32,
    pub copy_on_select: bool,
    pub use_last_folder: bool,
    pub default_folder: String,
    pub extra_arguments: String,
    pub confirm_close: bool,
    pub close_tab_on_exit: bool,
    pub notify_when_needed: bool,
    pub reopen_tabs: bool,
    pub confirm_quit: bool,
    pub use_claude_for_run_options: bool,
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            theme: "Midnight".into(),
            font_family: "Courier Prime Code".into(),
            font_size: 14,
            cursor_style: "block".into(),
            cursor_blink: false,
            show_cli_title: true,
            option_as_meta: true,
            scrollback: 10_000,
            copy_on_select: false,
            use_last_folder: true,
            default_folder: String::new(),
            extra_arguments: String::new(),
            confirm_close: true,
            close_tab_on_exit: true,
            notify_when_needed: true,
            reopen_tabs: true,
            confirm_quit: true,
            use_claude_for_run_options: true,
        }
    }
}

impl Settings {
    fn valid(&self) -> bool {
        THEMES.iter().any(|t| t.name == self.theme)
            && (1..=100).contains(&self.font_family.len())
            && (8..=36).contains(&self.font_size)
            && ["block", "underline", "bar"].contains(&self.cursor_style.as_str())
            && (1000..=100_000).contains(&self.scrollback)
            && self.default_folder.len() <= 4096
            && self.extra_arguments.len() <= 2000
    }
}

/// One tab saved so it can come back next time.
#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SavedTab {
    pub dir: String,
    pub agent: Value,
    #[serde(default)]
    pub session_id: Option<String>,
    #[serde(default)]
    pub run_label: Option<String>,
    #[serde(default)]
    pub prompt: Option<String>,
}

#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct State {
    pub recent_dirs: Vec<String>,
    pub last_dir: Option<String>,
    pub last_agent: Option<String>,
    pub uses: HashMap<String, i64>,
    /// The last run option chosen for each agent.
    pub last_run_option: HashMap<String, String>,
    /// Running sessions, one list per window, front window first.
    pub windows: Vec<Vec<SavedTab>>,
}

impl State {
    fn valid(&self) -> bool {
        let s = |v: &str| v.len() <= 4096;
        self.recent_dirs.len() <= 10
            && self.recent_dirs.iter().all(|d| s(d))
            && self.last_dir.as_deref().map_or(true, s)
            && self.last_agent.as_deref().map_or(true, |a| a.len() <= 300)
            && self.uses.len() <= 500
            && self.last_run_option.len() <= 500
            && self.windows.len() <= 32
            && self.windows.iter().all(|w| w.len() <= 64 && w.iter().all(|t| s(&t.dir) && t.session_id.as_deref().map_or(true, crate::command::is_uuid)))
    }
}

pub struct Store {
    file: PathBuf,
    pub settings: Settings,
    pub state: State,
}

/// Applies each key of `patch` that keeps the value valid; anything else is ignored.
fn merge<T: Serialize + for<'de> Deserialize<'de>>(current: &T, patch: &Value, valid: impl Fn(&T) -> bool) -> Option<T> {
    let Value::Object(patch) = patch else { return None };
    let mut obj = serde_json::to_value(current).ok()?;
    let mut changed = false;
    for (k, v) in patch {
        if obj.get(k).is_none() {
            continue;
        }
        let mut candidate = obj.clone();
        candidate[k] = v.clone();
        if let Ok(t) = serde_json::from_value::<T>(candidate.clone()) {
            if valid(&t) {
                obj = candidate;
                changed = true;
            }
        }
    }
    if changed { serde_json::from_value(obj).ok() } else { None }
}

impl Store {
    pub fn open(dir: PathBuf) -> Store {
        let file = dir.join("agent-cli.json");
        let data: Value = fs::read_to_string(&file).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or(Value::Null);
        let mut settings = Settings::default();
        if let Some(s) = merge(&settings, data.get("settings").unwrap_or(&Value::Null), Settings::valid) {
            settings = s;
        }
        let mut state = State::default();
        if let Some(s) = merge(&state, data.get("state").unwrap_or(&Value::Null), State::valid) {
            state = s;
        }
        Store { file, settings, state }
    }

    pub fn set_settings(&mut self, patch: &Value) -> &Settings {
        if let Some(s) = merge(&self.settings, patch, Settings::valid) {
            self.settings = s;
            self.save();
        }
        &self.settings
    }

    pub fn set_state(&mut self, patch: &Value) {
        if let Some(s) = merge(&self.state, patch, State::valid) {
            self.state = s;
            self.save();
        }
    }

    pub fn save(&self) {
        let data = json!({ "settings": self.settings, "state": self.state });
        let tmp = self.file.with_extension("json.tmp");
        let result = fs::create_dir_all(self.file.parent().unwrap())
            .and_then(|_| fs::write(&tmp, serde_json::to_vec_pretty(&data).unwrap()))
            .and_then(|_| fs::rename(&tmp, &self.file));
        if let Err(e) = result {
            eprintln!("Could not save settings: {e}");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bad_values_are_ignored() {
        let dir = std::env::temp_dir().join(format!("agentcli-store-{}", uuid::Uuid::new_v4()));
        let mut s = Store::open(dir.clone());
        s.set_settings(&json!({ "fontSize": 99, "theme": "Nope", "cursorBlink": true, "unknown": 1 }));
        assert_eq!(s.settings.font_size, 14);
        assert_eq!(s.settings.theme, "Midnight");
        assert!(s.settings.cursor_blink);
        s.set_state(&json!({ "lastDir": "/tmp", "windows": [[{ "dir": "/x", "agent": {}, "sessionId": "bad" }]] }));
        assert_eq!(s.state.last_dir.as_deref(), Some("/tmp"));
        assert!(s.state.windows.is_empty());
        let again = Store::open(dir.clone());
        assert!(again.settings.cursor_blink);
        fs::remove_dir_all(dir).ok();
    }
}
