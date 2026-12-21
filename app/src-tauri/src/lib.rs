//! Agent CLI: Claude Code agents in tabs, one agent per tab.
//!
//! Rust owns the terminals (one pseudo-terminal per tab), the agent list, settings, run options,
//! windows, menus and the menu bar icon. Each window's page (ui/) draws its tabs with xterm.js.

mod agents;
mod command;
mod options;
mod pty;
mod store;

use command::{ArgsInput, Launch, Os};
use options::OptionsStore;
use pty::{sessions, Sessions, StartError};
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::Mutex;
use store::{SavedTab, Store};
use tauri::menu::{Menu, MenuBuilder, MenuItem, MenuItemBuilder, PredefinedMenuItem, SubmenuBuilder};
use tauri::{AppHandle, Emitter, Manager, RunEvent, WebviewUrl, WebviewWindow, WebviewWindowBuilder, WindowEvent};
use tauri_plugin_clipboard_manager::ClipboardExt;
use tauri_plugin_dialog::{DialogExt, MessageDialogButtons, MessageDialogKind};
use tauri_plugin_notification::NotificationExt;
use tauri_plugin_opener::OpenerExt;

const SUPPORT_URL: &str = "https://orangemac.com/AgentCLI-Support.html";
const IS_MAC: bool = cfg!(target_os = "macos");

struct AppState {
    store: Mutex<Store>,
    home: PathBuf,
    data_dir: PathBuf,
    /// Each window's running sessions, as its page last reported them.
    window_tabs: Mutex<HashMap<String, Vec<SavedTab>>>,
    /// Windows in the order they opened, for saving.
    window_order: Mutex<Vec<String>>,
    /// Sessions a new window should reopen, handed over when its page starts.
    pending_restore: Mutex<HashMap<String, Vec<SavedTab>>>,
    /// How many tabs need you, per window.
    attention: Mutex<HashMap<String, u32>>,
    next_window: AtomicU32,
    quitting: AtomicBool,
    tray_status: Mutex<Option<MenuItem<tauri::Wry>>>,
}

fn state(app: &AppHandle) -> tauri::State<'_, AppState> {
    app.state::<AppState>()
}

fn plain(s: &str) -> String {
    s.chars().map(|c| if c.is_control() { ' ' } else { c }).collect::<String>().trim().chars().take(200).collect()
}

// ---------- Windows ----------

fn open_window(app: &AppHandle, restore: Vec<SavedTab>) -> tauri::Result<WebviewWindow> {
    let s = state(app);
    let n = s.next_window.fetch_add(1, Ordering::Relaxed) + 1;
    let label = format!("w{n}");
    s.pending_restore.lock().unwrap().insert(label.clone(), restore);
    s.window_order.lock().unwrap().push(label.clone());
    let bg = store::theme(&s.store.lock().unwrap().settings.theme).background;
    let rgb = u32::from_str_radix(bg.trim_start_matches('#'), 16).unwrap_or(0x13182E);
    // Tauri's own drop handler stays on: it gives the page the dropped files' paths.
    let mut b = WebviewWindowBuilder::new(app, &label, WebviewUrl::App("index.html".into()))
        .title("Agent CLI")
        .inner_size(1100.0, 720.0)
        .min_inner_size(560.0, 440.0)
        .background_color(tauri::window::Color((rgb >> 16) as u8, (rgb >> 8) as u8, rgb as u8, 255))
        // Keep the page running while the window is hidden, so sessions' screens stay current.
        .background_throttling(tauri::utils::config::BackgroundThrottlingPolicy::Disabled);
    if n > 1 {
        if let Some(front) = focused_window(app) {
            if let Ok(p) = front.outer_position() {
                b = b.position(p.x as f64 / front.scale_factor().unwrap_or(1.0) + 28.0, p.y as f64 / front.scale_factor().unwrap_or(1.0) + 28.0);
            }
        }
    }
    let w = b.build()?;
    show_in_dock(app);
    Ok(w)
}

fn windows(app: &AppHandle) -> Vec<WebviewWindow> {
    let order = state(app).window_order.lock().unwrap().clone();
    let all = app.webview_windows();
    order.iter().filter_map(|l| all.get(l).cloned()).collect()
}

fn focused_window(app: &AppHandle) -> Option<WebviewWindow> {
    let ws = windows(app);
    ws.iter().find(|w| w.is_focused().unwrap_or(false)).cloned().or_else(|| ws.into_iter().rev().find(|w| w.is_visible().unwrap_or(false)))
}

/// The window in front when it isn't one of ours, such as the About panel. `focused_window` can't
/// see it and would answer with the session window behind it.
#[cfg(target_os = "macos")]
fn panel_in_front(app: &AppHandle) -> Option<objc2::rc::Retained<objc2_app_kit::NSWindow>> {
    if windows(app).iter().any(|w| w.is_focused().unwrap_or(false)) {
        return None;
    }
    let main_thread = objc2::MainThreadMarker::new()?;
    objc2_app_kit::NSApplication::sharedApplication(main_thread).keyWindow()
}

/// ⌘W, ⌘R and ⌘K act on the window in front, never on a session behind a panel: ⌘W closes the
/// panel, the others do nothing there. Returns whether a panel took the action.
fn panel_takes(app: &AppHandle, action: &str) -> bool {
    #[cfg(target_os = "macos")]
    if matches!(action, "closeTab" | "restart" | "clear") {
        if let Some(panel) = panel_in_front(app) {
            if action == "closeTab" {
                panel.performClose(None);
            }
            return true;
        }
    }
    let _ = (app, action);
    false
}

/// Sends a menu action ("newTab", "closeTab"…) to the window in front, opening one if needed.
fn send_action(app: &AppHandle, action: &str) {
    match focused_window(app) {
        Some(w) => {
            let _ = w.emit_to(w.label(), "menu", action);
        }
        None if action == "newTab" => {
            let _ = open_window(app, vec![]);
        }
        None => {}
    }
}

/// The close button / ⌘⇧W on the Mac: hide every window and the Dock icon; sessions keep running.
fn hide_all(app: &AppHandle) {
    #[cfg(target_os = "macos")]
    {
        let _ = app.hide();
        let _ = app.set_activation_policy(tauri::ActivationPolicy::Accessory);
    }
    #[cfg(not(target_os = "macos"))]
    for w in windows(app) {
        let _ = w.minimize();
    }
}

fn show_in_dock(app: &AppHandle) {
    #[cfg(target_os = "macos")]
    let _ = app.set_activation_policy(tauri::ActivationPolicy::Regular);
    let _ = app;
}

/// Menu bar "Open Current Session": bring the windows back, or open one if there are none.
fn show_all(app: &AppHandle) {
    show_in_dock(app);
    #[cfg(target_os = "macos")]
    let _ = app.show();
    let ws = windows(app);
    if ws.is_empty() {
        let _ = open_window(app, vec![]);
        return;
    }
    for w in &ws {
        let _ = w.unminimize();
        let _ = w.show();
    }
    let _ = ws.last().unwrap().set_focus();
}

/// A window went away: end its sessions and forget it.
fn window_gone(app: &AppHandle, label: &str) {
    if cfg!(debug_assertions) {
        eprintln!("[{label}] window closed");
    }
    sessions(app).kill_all(Some(label));
    let s = state(app);
    s.window_tabs.lock().unwrap().remove(label);
    s.window_order.lock().unwrap().retain(|l| l != label);
    s.attention.lock().unwrap().remove(label);
    s.pending_restore.lock().unwrap().remove(label);
    persist_tabs(app);
    refresh_status(app);
    if s.window_order.lock().unwrap().is_empty() {
        if IS_MAC {
            // Nothing to show: leave only the menu bar icon.
            #[cfg(target_os = "macos")]
            let _ = app.set_activation_policy(tauri::ActivationPolicy::Accessory);
        } else {
            app.exit(0);
        }
    }
}

/// Saves the running sessions, window by window, so the next launch can reopen them.
fn persist_tabs(app: &AppHandle) {
    let s = state(app);
    if s.quitting.load(Ordering::SeqCst) {
        return;
    }
    let order = s.window_order.lock().unwrap().clone();
    let tabs = s.window_tabs.lock().unwrap();
    let mut store = s.store.lock().unwrap();
    let windows: Vec<Vec<SavedTab>> =
        if store.settings.reopen_tabs { order.iter().filter_map(|l| tabs.get(l)).filter(|t| !t.is_empty()).cloned().collect() } else { vec![] };
    store.state.windows = windows;
    store.save();
}

/// Updates the menu bar icon, its menu and the Dock badge with how many sessions run and need you.
pub fn refresh_status(app: &AppHandle) {
    let running = sessions(app).count();
    let waiting: u32 = state(app).attention.lock().unwrap().values().sum();
    let plural = |n: usize, one: &str, many: &str| if n == 1 { one.to_string() } else { many.to_string() };
    let text = match (running, waiting) {
        (0, _) => "No sessions running".to_string(),
        (r, 0) => format!("{r} {} running", plural(r, "session", "sessions")),
        (r, w) => format!("{r} {} running · {w} {} you", plural(r, "session", "sessions"), plural(w as usize, "needs", "need")),
    };
    let app2 = app.clone();
    let _ = app.run_on_main_thread(move || {
        if let Some(item) = state(&app2).tray_status.lock().unwrap().as_ref() {
            let _ = item.set_text(&text);
        }
        if let Some(tray) = app2.tray_by_id("main") {
            #[cfg(target_os = "macos")]
            let _ = tray.set_title(if waiting > 0 { Some(format!(" {waiting}")) } else { None::<String> });
            let _ = tray.set_tooltip(Some(if waiting > 0 { format!("Agent CLI: {waiting} need you") } else { "Agent CLI".into() }));
        }
        #[cfg(not(windows))]
        if let Some(w) = windows(&app2).first() {
            let _ = w.set_badge_count(if waiting > 0 { Some(waiting as i64) } else { None });
        }
    });
}

/// Quit: ask first while sessions run, then end them all. They reopen next time.
fn request_quit(app: &AppHandle) {
    let running = sessions(app).count();
    let (confirm, reopen) = {
        let st = state(app);
        let s = &st.store.lock().unwrap().settings;
        (s.confirm_quit, s.reopen_tabs)
    };
    let quit = |app: &AppHandle| {
        persist_tabs(app);
        state(app).quitting.store(true, Ordering::SeqCst);
        sessions(app).kill_all(None);
        app.exit(0);
    };
    if running == 0 || !confirm {
        return quit(app);
    }
    show_all(app);
    let detail = format!(
        "{running} {} running.{}",
        if running == 1 { "session is" } else { "sessions are" },
        if reopen { if running == 1 { " It'll reopen and pick up where it left off next time Agent CLI opens." } else { " They'll reopen and pick up where they left off next time Agent CLI opens." } } else { "" }
    );
    let app2 = app.clone();
    app.dialog()
        .message(detail)
        .title(if running == 1 { "End the running Claude session?" } else { "End the running Claude sessions?" })
        .kind(MessageDialogKind::Warning)
        .buttons(MessageDialogButtons::OkCancelCustom("Quit".into(), "Cancel".into()))
        .show(move |ok| if ok { quit(&app2) });
}

/// Claude asked for something (or rang the bell) in a session: notify, unless you're looking at
/// that window. The page marks the tab when it gets the matching "pty:alert".
pub fn session_alert(app: &AppHandle, label: &str, _id: u32, text: &str) {
    let Some(w) = app.get_webview_window(label) else { return };
    let looking = w.is_focused().unwrap_or(false) && w.is_visible().unwrap_or(false);
    if looking {
        return;
    }
    let _ = w.request_user_attention(Some(tauri::UserAttentionType::Informational));
    if text.is_empty() || !state(app).store.lock().unwrap().settings.notify_when_needed {
        return;
    }
    let title = w.title().unwrap_or_default();
    let title = title.strip_suffix(" — Agent CLI").unwrap_or(&title).to_string();
    let _ = app.notification().builder().title(if title.is_empty() { "Agent CLI".into() } else { plain(&title) }).body(plain(text)).show();
}

// ---------- Claude ----------

/// True unless ~/.claude.json or ~/.claude/settings.json picks a notification channel other than "auto".
fn uses_default_notification_channel(home: &Path) -> bool {
    [home.join(".claude.json"), home.join(".claude").join("settings.json")].iter().all(|f| {
        std::fs::read_to_string(f)
            .ok()
            .and_then(|t| serde_json::from_str::<Value>(&t).ok())
            .and_then(|j| j.get("preferredNotifChannel").and_then(|c| c.as_str()).map(String::from))
            .map_or(true, |c| c == "auto")
    })
}

/// A settings file asking Claude Code for OSC 9 alerts, which the page turns into notifications.
fn notify_settings_file(data_dir: &Path) -> Option<String> {
    let f = data_dir.join("claude-notify-settings.json");
    if !f.exists() {
        std::fs::create_dir_all(data_dir).ok()?;
        std::fs::write(&f, r#"{"preferredNotifChannel":"iterm2"}"#).ok()?;
    }
    Some(f.to_string_lossy().into_owned())
}

fn find_agent(app: &AppHandle, id: &str, project: Option<&str>) -> Option<agents::Agent> {
    let s = state(app);
    let uses = s.store.lock().unwrap().state.uses.clone();
    let project = project.map(Path::new).filter(|p| p.is_dir());
    agents::load_agents(&s.home, project, &uses).into_iter().find(|a| a.id == id)
}

// ---------- Commands the page calls ----------

#[tauri::command]
fn app_info(app: AppHandle) -> Value {
    let s = state(&app);
    let store = s.store.lock().unwrap();
    json!({
        "home": s.home, "platform": std::env::consts::OS, "version": app.package_info().version.to_string(),
        "settings": store.settings, "state": store.state, "themes": store::themes_json(),
    })
}

/// Errors and notes from the page, written to the app's log (stderr).
#[tauri::command]
fn page_log(window: WebviewWindow, message: String) {
    eprintln!("[{}] {}", window.label(), message.chars().take(2000).collect::<String>());
}

/// Debug builds only: AGENTCLI_SELFTEST=1 makes the first window run a short session and close it.
#[tauri::command]
fn self_test(window: WebviewWindow) -> bool {
    let on = cfg!(debug_assertions) && std::env::var("AGENTCLI_SELFTEST").is_ok_and(|v| v == "1");
    if on {
        let _ = window.set_focus();
    }
    on
}

#[tauri::command]
fn boot(window: WebviewWindow) -> Vec<SavedTab> {
    state(window.app_handle()).pending_restore.lock().unwrap().remove(window.label()).unwrap_or_default()
}

#[tauri::command]
fn set_settings(app: AppHandle, patch: Value) -> Value {
    let settings = serde_json::to_value(state(&app).store.lock().unwrap().set_settings(&patch)).unwrap();
    let _ = app.emit("settings:changed", &settings);
    settings
}

#[tauri::command]
fn set_state(app: AppHandle, patch: Value) {
    state(&app).store.lock().unwrap().set_state(&patch);
}

#[tauri::command]
fn load_agents(app: AppHandle, project: Option<String>) -> Vec<agents::Agent> {
    let s = state(&app);
    let uses = s.store.lock().unwrap().state.uses.clone();
    agents::load_agents(&s.home, project.as_deref().map(Path::new).filter(|p| p.is_dir()), &uses)
}

#[tauri::command]
fn is_dir(path: String) -> bool {
    Path::new(&path).is_dir()
}

#[tauri::command]
fn session_exists(app: AppHandle, id: String, dir: String) -> bool {
    command::conversation_exists(&state(&app).home, &id, &dir)
}

#[derive(Deserialize)]
struct StartOptions {
    agent: Option<String>,
    dir: String,
    prompt: Option<String>,
    resume: Option<String>,
    cols: u16,
    rows: u16,
}

#[tauri::command]
fn pty_start(window: WebviewWindow, o: StartOptions) -> Value {
    let app = window.app_handle();
    if !Path::new(&o.dir).is_dir() {
        return json!({ "error": "no-folder" });
    }
    let agent = o.agent.filter(|a| (1..=200).contains(&a.len()) && a.chars().all(|c| c.is_alphanumeric() || "_.:@-".contains(c)));
    let resume = o.resume.filter(|r| command::is_uuid(r));
    let prompt: String = o.prompt.unwrap_or_default().chars().take(20_000).collect();
    let s = state(app);
    let (extra, notify) = {
        let st = s.store.lock().unwrap();
        (st.settings.extra_arguments.clone(), st.settings.notify_when_needed)
    };
    let notify_file = if notify && uses_default_notification_channel(&s.home) { notify_settings_file(&s.data_dir) } else { None };
    let new_id = uuid::Uuid::new_v4().to_string();
    let home = s.home.to_string_lossy();
    let (args, session_id) = command::claude_args(ArgsInput {
        agent: agent.as_deref(), prompt: &prompt, resume: resume.as_deref(), new_session_id: &new_id,
        extra_arguments: &extra, home: &home, notify_settings_file: notify_file.as_deref(),
    });
    let env = command::child_env(std::env::vars(), cfg!(windows));
    let launch = command::launch_spec(Os::current(), &env, &args, &|e| command::find_claude_windows(e, &|p| Path::new(p).is_file()));
    if launch == Launch::NotFound {
        return json!({ "error": "not-found" });
    }
    match sessions(app).start(app, window.label(), launch, &args, &o.dir, env, o.cols.clamp(2, 500), o.rows.clamp(1, 300)) {
        Ok((id, program)) => json!({ "id": id, "sessionId": session_id, "program": program }),
        Err(StartError::NotFound) => json!({ "error": "not-found" }),
        Err(StartError::Spawn(m)) => json!({ "error": "spawn", "message": plain(&m) }),
    }
}

#[tauri::command]
fn pty_write(window: WebviewWindow, id: u32, data: String) {
    sessions(window.app_handle()).write(window.label(), id, &data);
}

#[tauri::command]
fn pty_resize(window: WebviewWindow, id: u32, cols: u16, rows: u16) {
    sessions(window.app_handle()).resize(window.label(), id, cols, rows);
}

#[tauri::command]
fn pty_kill(window: WebviewWindow, id: u32) {
    sessions(window.app_handle()).kill(window.label(), id);
}

#[tauri::command]
fn save_tabs(window: WebviewWindow, tabs: Vec<SavedTab>) {
    let app = window.app_handle();
    let tabs: Vec<SavedTab> = tabs.into_iter().filter(|t| t.session_id.as_deref().map_or(true, command::is_uuid)).take(64).collect();
    state(app).window_tabs.lock().unwrap().insert(window.label().to_string(), tabs);
    persist_tabs(app);
}

#[tauri::command]
fn notify(app: AppHandle, title: String, body: String) {
    if !state(&app).store.lock().unwrap().settings.notify_when_needed {
        return;
    }
    let title = plain(&title);
    let _ = app.notification().builder().title(if title.is_empty() { "Agent CLI".into() } else { title }).body(plain(&body)).show();
}

#[tauri::command]
fn set_attention(window: WebviewWindow, count: u32) {
    let app = window.app_handle();
    state(app).attention.lock().unwrap().insert(window.label().to_string(), count.min(64));
    if count > 0 && !window.is_focused().unwrap_or(false) {
        let _ = window.request_user_attention(Some(tauri::UserAttentionType::Informational));
    }
    refresh_status(app);
}

/// ⌘W on the last tab: the window closes with it. Its sessions were already ended.
#[tauri::command]
fn close_window(window: WebviewWindow) {
    let _ = window.destroy();
}

#[tauri::command]
fn new_window(app: AppHandle) {
    let _ = open_window(&app, vec![]);
}

#[tauri::command]
fn hide_windows(app: AppHandle) {
    hide_all(&app);
}

#[tauri::command]
fn read_clipboard(app: AppHandle) -> String {
    app.clipboard().read_text().unwrap_or_default()
}

#[tauri::command]
fn write_clipboard(app: AppHandle, text: String) {
    if text.len() < 10_000_000 {
        let _ = app.clipboard().write_text(text);
    }
}

#[tauri::command]
fn open_url(app: AppHandle, url: String) {
    let lower = url.to_lowercase();
    if lower.starts_with("https://") || lower.starts_with("http://") || lower.starts_with("mailto:") {
        let _ = app.opener().open_url(url, None::<&str>);
    }
}

#[tauri::command]
async fn choose_folder(window: WebviewWindow, start: Option<String>) -> Option<String> {
    let mut d = window.dialog().file().set_parent(&window).set_title("Choose a folder");
    if let Some(s) = start.filter(|s| Path::new(s).is_dir()) {
        d = d.set_directory(s);
    }
    d.blocking_pick_folder().and_then(|p| p.into_path().ok()).map(|p| p.to_string_lossy().into_owned())
}

/// A yes/no question shown on the window (a sheet on the Mac).
#[tauri::command]
async fn confirm(window: WebviewWindow, title: String, message: String, ok: String) -> bool {
    window
        .dialog()
        .message(message)
        .title(title)
        .parent(&window)
        .kind(MessageDialogKind::Warning)
        .buttons(MessageDialogButtons::OkCancelCustom(ok, "Cancel".into()))
        .blocking_show()
}

#[tauri::command]
fn context_menu(window: WebviewWindow, has_selection: bool) {
    let app = window.app_handle();
    let build = || -> tauri::Result<Menu<tauri::Wry>> {
        MenuBuilder::new(app)
            .item(&MenuItemBuilder::with_id("ctx:copy", "Copy").enabled(has_selection).build(app)?)
            .item(&MenuItemBuilder::with_id("ctx:paste", "Paste").build(app)?)
            .separator()
            .item(&MenuItemBuilder::with_id("ctx:selectAll", "Select All").build(app)?)
            .item(&MenuItemBuilder::with_id("ctx:clear", "Clear Screen").build(app)?)
            .build()
    };
    if let Ok(menu) = build() {
        let _ = window.popup_menu(&menu);
    }
}

#[tauri::command]
async fn run_options(app: AppHandle, agent: String, project: Option<String>, force: bool) -> Result<Vec<options::RunOption>, String> {
    let a = find_agent(&app, &agent, project.as_deref()).ok_or("The agent isn't there any more.")?;
    let store = app.state::<OptionsStore>().inner().clone();
    let result = tauri::async_runtime::spawn_blocking(move || store.options(&a, force)).await.map_err(|e| e.to_string())?;
    let _ = app.emit("options:changed", ());
    result
}

#[tauri::command]
fn options_status(app: AppHandle, project: Option<String>) -> HashMap<String, &'static str> {
    let s = state(&app);
    let uses = s.store.lock().unwrap().state.uses.clone();
    let store = app.state::<OptionsStore>();
    agents::load_agents(&s.home, project.as_deref().map(Path::new).filter(|p| p.is_dir()), &uses)
        .iter()
        .filter(|a| a.cli.is_some())
        .map(|a| (a.id.clone(), store.status(a)))
        .collect()
}

#[tauri::command]
fn options_prefetch(app: AppHandle, project: Option<String>) {
    let s = state(&app);
    if !s.store.lock().unwrap().settings.use_claude_for_run_options {
        return;
    }
    let uses = s.store.lock().unwrap().state.uses.clone();
    let list = agents::load_agents(&s.home, project.as_deref().map(Path::new).filter(|p| p.is_dir()), &uses);
    let app2 = app.clone();
    app.state::<OptionsStore>().prefetch(list, move || {
        let _ = app2.emit("options:changed", ());
    });
}

#[tauri::command]
fn options_clear(app: AppHandle) {
    app.state::<OptionsStore>().clear();
    let _ = app.emit("options:changed", ());
}

// ---------- Menus ----------

fn build_menu(app: &AppHandle) -> tauri::Result<Menu<tauri::Wry>> {
    let item = |id: &str, text: &str, accel: Option<&str>| {
        let mut b = MenuItemBuilder::with_id(id, text);
        if let Some(a) = accel {
            b = b.accelerator(a);
        }
        b.build(app)
    };
    // On Windows and Linux, Ctrl+T, Ctrl+W, Ctrl+C and Ctrl+V belong to the terminal, so tab and
    // clipboard shortcuts add Shift, as Windows Terminal does.
    let k = |mac: &'static str, other: &'static str| if IS_MAC { mac } else { other };
    let mut menu = MenuBuilder::new(app);
    if IS_MAC {
        let about = PredefinedMenuItem::about(
            app,
            Some("About Agent CLI"),
            Some(tauri::menu::AboutMetadata {
                name: Some("Agent CLI".into()),
                version: Some(app.package_info().version.to_string()),
                copyright: Some("© OrangeMac LLC".into()),
                credits: Some(format!("An app by OrangeMac. Help and support: {SUPPORT_URL}\n\nTerminal by xterm.js (MIT License). Built with Tauri and portable-pty (MIT License).\nCourier Prime Code © 2015 Quote-Unquote Apps, SIL Open Font License 1.1.")),
                ..Default::default()
            }),
        )?;
        menu = menu.item(
            &SubmenuBuilder::new(app, "Agent CLI")
                .item(&about)
                .separator()
                .item(&item("settings", "Settings…", Some("Cmd+,"))?)
                .item(&item("rereadOptions", "Re-read All Agents' Run Options", None)?)
                .separator()
                .item(&PredefinedMenuItem::services(app, None)?)
                .separator()
                .item(&PredefinedMenuItem::hide(app, None)?)
                .item(&PredefinedMenuItem::hide_others(app, None)?)
                .item(&PredefinedMenuItem::show_all(app, None)?)
                .separator()
                .item(&item("quit", "Quit Agent CLI", Some("Cmd+Q"))?)
                .build()?,
        );
    }
    let mut file = SubmenuBuilder::new(app, if IS_MAC { "File" } else { "File" })
        .item(&item("newWindow", "New Window…", Some(k("Cmd+N", "Ctrl+Shift+N")))?)
        .item(&item("newTab", "New Tab…", Some(k("Cmd+T", "Ctrl+Shift+T")))?)
        .item(&item("restart", "Restart Session", Some(k("Cmd+R", "Ctrl+Shift+R")))?)
        .separator()
        .item(&item("closeTab", "Close Tab", Some(k("Cmd+W", "Ctrl+Shift+W")))?);
    if IS_MAC {
        file = file.item(&item("hideAll", "Close Window (Keep Sessions Running)", Some("Cmd+Shift+W"))?);
    } else {
        file = file
            .separator()
            .item(&item("settings", "Settings…", Some("Ctrl+,"))?)
            .item(&item("rereadOptions", "Re-read All Agents' Run Options", None)?)
            .separator()
            .item(&item("quit", "Exit", None)?);
    }
    menu = menu.item(&file.build()?);
    let edit = if IS_MAC {
        SubmenuBuilder::new(app, "Edit")
            .item(&PredefinedMenuItem::undo(app, None)?)
            .item(&PredefinedMenuItem::redo(app, None)?)
            .separator()
            .item(&PredefinedMenuItem::cut(app, None)?)
            .item(&PredefinedMenuItem::copy(app, None)?)
            .item(&PredefinedMenuItem::paste(app, None)?)
            .item(&PredefinedMenuItem::select_all(app, None)?)
            .separator()
            .item(&item("clear", "Clear Screen", Some("Cmd+K"))?)
    } else {
        SubmenuBuilder::new(app, "Edit")
            .item(&item("copy", "Copy", Some("Ctrl+Shift+C"))?)
            .item(&item("paste", "Paste", Some("Ctrl+Shift+V"))?)
            .item(&item("selectAll", "Select All", Some("Ctrl+Shift+A"))?)
            .separator()
            .item(&item("clear", "Clear Screen", None)?)
    };
    menu = menu.item(&edit.build()?);
    menu = menu.item(
        &SubmenuBuilder::new(app, "View")
            .item(&item("fontBigger", "Bigger Text", Some("CmdOrCtrl+="))?)
            .item(&item("fontSmaller", "Smaller Text", Some("CmdOrCtrl+-"))?)
            .item(&item("fontReset", "Default Text Size", Some("CmdOrCtrl+0"))?)
            .separator()
            .item(&PredefinedMenuItem::fullscreen(app, None)?)
            .build()?,
    );
    let mut window_menu = SubmenuBuilder::new(app, "Window").item(&PredefinedMenuItem::minimize(app, None)?);
    if IS_MAC {
        window_menu = window_menu.item(&PredefinedMenuItem::maximize(app, Some("Zoom"))?);
    }
    window_menu = window_menu
        .separator()
        .item(&item("nextTab", "Show Next Tab", Some(k("Cmd+Shift+]", "Ctrl+Tab")))?)
        .item(&item("prevTab", "Show Previous Tab", Some(k("Cmd+Shift+[", "Ctrl+Shift+Tab")))?);
    menu = menu.item(&window_menu.build()?);
    let mut help = SubmenuBuilder::new(app, "Help")
        .item(&item("help", "Agent CLI Help", Some(k("Cmd+?", "F1")))?)
        .item(&item("support", "Support Website", None)?);
    if !IS_MAC {
        help = help.separator().item(&PredefinedMenuItem::about(app, Some("About Agent CLI"), Some(tauri::menu::AboutMetadata {
            name: Some("Agent CLI".into()),
            version: Some(app.package_info().version.to_string()),
            copyright: Some("© OrangeMac LLC".into()),
            comments: Some(format!("An app by OrangeMac. Help and support: {SUPPORT_URL}")),
            ..Default::default()
        }))?);
    }
    menu.item(&help.build()?).build()
}

fn on_menu(app: &AppHandle, id: &str) {
    match id {
        "newWindow" => {
            let _ = open_window(app, vec![]);
        }
        "hideAll" => hide_all(app),
        "quit" => request_quit(app),
        "support" => open_url(app.clone(), SUPPORT_URL.into()),
        "rereadOptions" => options_clear(app.clone()),
        "tray:open" => show_all(app),
        "tray:new" => {
            let had = !windows(app).is_empty();
            show_all(app);
            if had {
                send_action(app, "newTab");
            }
        }
        id if id.starts_with("ctx:") => send_action(app, &id[4..]),
        other if panel_takes(app, other) => {}
        other => send_action(app, other),
    }
}

fn setup_tray(app: &AppHandle) -> tauri::Result<()> {
    let status = MenuItemBuilder::with_id("tray:status", "No sessions running").enabled(false).build(app)?;
    let menu = MenuBuilder::new(app)
        .item(&MenuItemBuilder::with_id("tray:open", "Open Current Session").build(app)?)
        .item(&MenuItemBuilder::with_id("tray:new", "New Agent Session").build(app)?)
        .separator()
        .item(&status)
        .separator()
        .item(&MenuItemBuilder::with_id("quit", "Exit Agent CLI").build(app)?)
        .build()?;
    *state(app).tray_status.lock().unwrap() = Some(status);
    let icon = tauri::image::Image::from_bytes(include_bytes!("../icons/MenuIcon@2x.png"))?;
    tauri::tray::TrayIconBuilder::with_id("main")
        .icon_templated(icon)
        .tooltip("Agent CLI")
        .menu(&menu)
        .show_menu_on_left_click(true)
        .build(app)?;
    Ok(())
}

// ---------- App ----------

pub fn run() {
    let app = tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, _args, _cwd| {
            show_all(app);
            send_action(app, "newTab");
        }))
        .plugin(tauri_plugin_window_state::Builder::new().with_denylist(&[]).build())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_notification::init())
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_clipboard_manager::init())
        .manage(Sessions::default())
        .setup(|app| {
            let handle = app.handle().clone();
            let data_dir = app.path().app_data_dir()?;
            let home = dirs::home_dir().unwrap_or_else(|| PathBuf::from("."));
            let store = Store::open(data_dir.clone());
            let restore = if store.settings.reopen_tabs { store.state.windows.clone() } else { vec![] };
            app.manage(OptionsStore::new(data_dir.clone(), home.clone()));
            app.manage(AppState {
                store: Mutex::new(store),
                home,
                data_dir,
                window_tabs: Mutex::default(),
                window_order: Mutex::default(),
                pending_restore: Mutex::default(),
                attention: Mutex::default(),
                next_window: AtomicU32::new(0),
                quitting: AtomicBool::new(false),
                tray_status: Mutex::new(None),
            });
            app.set_menu(build_menu(&handle)?)?;
            app.on_menu_event(|app, e| on_menu(app, e.id().as_ref()));
            if IS_MAC {
                setup_tray(&handle)?;
            }
            if restore.is_empty() {
                open_window(&handle, vec![])?;
            } else {
                for group in restore {
                    open_window(&handle, group)?;
                }
            }
            Ok(())
        })
        .on_window_event(|window, event| {
            let app = window.app_handle();
            match event {
                WindowEvent::CloseRequested { api, .. } => {
                    if IS_MAC {
                        // The red button hides the app; sessions keep running.
                        api.prevent_close();
                        hide_all(app);
                    } else if windows(app).len() <= 1 {
                        // Closing the only window quits, after asking if sessions run.
                        api.prevent_close();
                        request_quit(app);
                    } else if sessions(app).count_for(window.label()) > 0 {
                        api.prevent_close();
                        let w = window.clone();
                        let n = sessions(app).count_for(window.label());
                        app.dialog()
                            .message(format!("Closing this window ends its {n} running {}.", if n == 1 { "session" } else { "sessions" }))
                            .title("Close this window?")
                            .kind(MessageDialogKind::Warning)
                            .buttons(MessageDialogButtons::OkCancelCustom("Close Window".into(), "Cancel".into()))
                            .show(move |ok| if ok { let _ = w.destroy(); });
                    }
                }
                WindowEvent::Destroyed => window_gone(app, window.label()),
                WindowEvent::Focused(true) => {
                    let _ = window.emit_to(window.label(), "window:focus", ());
                }
                _ => {}
            }
        })
        .invoke_handler(tauri::generate_handler![
            app_info, page_log, self_test, boot, set_settings, set_state, load_agents, is_dir, session_exists,
            pty_start, pty_write, pty_resize, pty_kill, save_tabs, notify, set_attention,
            close_window, new_window, hide_windows, read_clipboard, write_clipboard, open_url,
            choose_folder, confirm, context_menu, run_options, options_status, options_prefetch, options_clear,
        ])
        .build(tauri::generate_context!())
        .expect("error while building Agent CLI");

    app.run(|app, event| match event {
        // The last window closed: on the Mac the app stays in the menu bar.
        RunEvent::ExitRequested { api, code: None, .. } if IS_MAC && !state(app).quitting.load(Ordering::SeqCst) => api.prevent_exit(),
        #[cfg(target_os = "macos")]
        RunEvent::Reopen { .. } => show_all(app),
        RunEvent::Exit => {
            state(app).quitting.store(true, Ordering::SeqCst);
            sessions(app).kill_all(None);
        }
        _ => {}
    });
}
