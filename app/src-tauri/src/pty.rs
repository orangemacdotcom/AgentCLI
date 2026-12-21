//! Terminal sessions: each runs `claude` in a pseudo-terminal owned by one window.

use crate::command::Launch;
use portable_pty::{native_pty_system, ChildKiller, CommandBuilder, MasterPty, PtySize};
use serde::Serialize;
use std::collections::HashMap;
use std::io::{Read, Write};
use std::path::Path;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use tauri::{AppHandle, Emitter, Manager};

struct Session {
    owner: String,
    writer: Box<dyn Write + Send>,
    master: Box<dyn MasterPty + Send>,
    killer: Box<dyn ChildKiller + Send + Sync>,
}

#[derive(Default, Clone)]
pub struct Sessions {
    inner: Arc<Mutex<HashMap<u32, Session>>>,
    next: Arc<AtomicU32>,
}

#[derive(Clone, Serialize)]
struct Data<'a> {
    id: u32,
    data: &'a str,
}

#[derive(Clone, Serialize)]
struct Alert {
    id: u32,
    text: String,
}

/// Finds Claude Code's "needs your input" alerts (OSC 9, as iTerm2 shows them) and the bell in
/// a session's output, even when a sequence is split across reads. Done here rather than in the
/// page, because macOS may pause a hidden window's page and the alert would wait with it.
#[derive(Default)]
pub struct AlertScanner {
    /// The text of an OSC sequence still being read, if one started.
    osc: Option<Vec<u8>>,
    esc: bool,
}

impl AlertScanner {
    /// Alerts in this chunk: Some(text) for OSC 9, Some("") for a bell.
    pub fn scan(&mut self, bytes: &[u8]) -> Vec<String> {
        let mut out = Vec::new();
        for &b in bytes {
            if let Some(buf) = self.osc.as_mut() {
                let end = b == 0x07 || (self.esc && b == b'\\');
                if end {
                    let body = String::from_utf8_lossy(buf).into_owned();
                    self.osc = None;
                    self.esc = false;
                    if let Some(text) = body.strip_prefix("9;") {
                        // "9;4;…" is a progress report, not an alert.
                        let progress = text.split_once(';').is_some_and(|(n, _)| !n.is_empty() && n.chars().all(|c| c.is_ascii_digit()));
                        if !progress {
                            out.push(text.to_string());
                        }
                    }
                    continue;
                }
                self.esc = b == 0x1b;
                if !self.esc {
                    buf.push(b);
                }
                if buf.len() > 4096 {
                    self.osc = None;
                }
                continue;
            }
            if self.esc && b == b']' {
                self.osc = Some(Vec::new());
                self.esc = false;
                continue;
            }
            self.esc = b == 0x1b;
            if b == 0x07 {
                out.push(String::new());
            }
        }
        out
    }
}

#[derive(Clone, Serialize)]
struct Exit {
    id: u32,
    code: u32,
}

/// An npm-installed claude.cmd only starts node with Claude Code's cli.js. Running node directly
/// avoids cmd.exe, so nothing in a message is ever read as a command.
fn npm_node_target(shim: &str) -> Option<(String, String)> {
    let dir = Path::new(shim).parent()?;
    let cli = dir.join("node_modules").join("@anthropic-ai").join("claude-code").join("cli.js");
    if !cli.is_file() {
        return None;
    }
    let local = dir.join("node.exe");
    let node = if local.is_file() {
        local.to_string_lossy().into_owned()
    } else {
        std::env::var("PATH").ok()?.split(';').map(|d| Path::new(d.trim_matches('"')).join("node.exe")).find(|p| p.is_file())?.to_string_lossy().into_owned()
    };
    Some((node, cli.to_string_lossy().into_owned()))
}

pub enum StartError {
    NotFound,
    Spawn(String),
}

impl Sessions {
    pub fn count(&self) -> usize {
        self.inner.lock().unwrap().len()
    }

    pub fn count_for(&self, owner: &str) -> usize {
        self.inner.lock().unwrap().values().filter(|s| s.owner == owner).count()
    }

    #[allow(clippy::too_many_arguments)]
    pub fn start(&self, app: &AppHandle, owner: &str, launch: Launch, claude_argv: &[String], dir: &str, env: HashMap<String, String>, cols: u16, rows: u16) -> Result<(u32, String), StartError> {
        let (file, args, program) = match launch {
            Launch::NotFound => return Err(StartError::NotFound),
            Launch::Spawn { file, args, program } => (file, args, program),
            Launch::Raw { program, .. } => match npm_node_target(&program) {
                Some((node, cli)) => (node, std::iter::once(cli).chain(claude_argv.iter().cloned()).collect(), program),
                None => return Err(StartError::Spawn("this copy of claude can't be started directly. Install Claude Code with its native installer.".into())),
            },
        };
        let pair = native_pty_system()
            .openpty(PtySize { rows, cols, pixel_width: 0, pixel_height: 0 })
            .map_err(|e| StartError::Spawn(e.to_string()))?;
        let mut cmd = CommandBuilder::new(&file);
        cmd.args(&args);
        cmd.cwd(dir);
        cmd.env_clear();
        for (k, v) in env {
            cmd.env(k, v);
        }
        let mut child = pair.slave.spawn_command(cmd).map_err(|e| StartError::Spawn(e.to_string()))?;
        drop(pair.slave);
        let reader = pair.master.try_clone_reader().map_err(|e| StartError::Spawn(e.to_string()))?;
        let writer = pair.master.take_writer().map_err(|e| StartError::Spawn(e.to_string()))?;
        let id = self.next.fetch_add(1, Ordering::Relaxed) + 1;
        self.inner.lock().unwrap().insert(id, Session { owner: owner.to_string(), writer, master: pair.master, killer: child.clone_killer() });

        // Output: read in chunks and send whole UTF-8 characters to the window.
        let (app2, label) = (app.clone(), owner.to_string());
        std::thread::spawn(move || {
            let mut reader = reader;
            let mut buf = [0u8; 65536];
            let mut pending: Vec<u8> = Vec::new();
            let mut alerts = AlertScanner::default();
            loop {
                let n = match reader.read(&mut buf) {
                    Ok(0) | Err(_) => break,
                    Ok(n) => n,
                };
                for text in alerts.scan(&buf[..n]) {
                    crate::session_alert(&app2, &label, id, &text);
                    let _ = app2.emit_to(&label, "pty:alert", Alert { id, text });
                }
                pending.extend_from_slice(&buf[..n]);
                let valid = match std::str::from_utf8(&pending) {
                    Ok(_) => pending.len(),
                    Err(e) if e.error_len().is_none() => e.valid_up_to(),   // a character cut in half: wait for the rest
                    Err(_) => pending.len(),
                };
                let text = String::from_utf8_lossy(&pending[..valid]).into_owned();
                pending.drain(..valid);
                if !text.is_empty() {
                    let _ = app2.emit_to(&label, "pty:data", Data { id, data: &text });
                }
            }
        });
        // Exit: forget the session and tell the window.
        let (app3, label, sessions) = (app.clone(), owner.to_string(), self.clone());
        std::thread::spawn(move || {
            let code = child.wait().map(|s| s.exit_code()).unwrap_or(1);
            sessions.inner.lock().unwrap().remove(&id);
            let _ = app3.emit_to(&label, "pty:exit", Exit { id, code });
            crate::refresh_status(&app3);
        });
        crate::refresh_status(app);
        Ok((id, program))
    }

    pub fn write(&self, owner: &str, id: u32, data: &str) {
        if let Some(s) = self.inner.lock().unwrap().get_mut(&id).filter(|s| s.owner == owner) {
            let _ = s.writer.write_all(data.as_bytes());
            let _ = s.writer.flush();
        }
    }

    pub fn resize(&self, owner: &str, id: u32, cols: u16, rows: u16) {
        if let Some(s) = self.inner.lock().unwrap().get(&id).filter(|s| s.owner == owner) {
            let _ = s.master.resize(PtySize { rows: rows.clamp(1, 300), cols: cols.clamp(2, 500), pixel_width: 0, pixel_height: 0 });
        }
    }

    pub fn kill(&self, owner: &str, id: u32) {
        if let Some(s) = self.inner.lock().unwrap().get_mut(&id).filter(|s| s.owner == owner) {
            let _ = s.killer.kill();
        }
    }

    /// Ends every session a window owns (it closed), or every session (quit) when `owner` is None.
    pub fn kill_all(&self, owner: Option<&str>) {
        let mut all = self.inner.lock().unwrap();
        for s in all.values_mut().filter(|s| owner.map_or(true, |o| s.owner == o)) {
            let _ = s.killer.kill();
        }
        if owner.is_none() {
            all.clear();
        }
    }
}

/// The Sessions kept in the app's state.
pub fn sessions(app: &AppHandle) -> Sessions {
    app.state::<Sessions>().inner().clone()
}

#[cfg(test)]
mod tests {
    use super::AlertScanner;

    #[test]
    fn finds_osc9_alerts_and_bells_across_chunks() {
        let mut s = AlertScanner::default();
        assert_eq!(s.scan(b"hello \x1b]9;Claude needs"), Vec::<String>::new());
        assert_eq!(s.scan(b" your permission\x07 done"), vec!["Claude needs your permission".to_string()]);
        assert_eq!(s.scan(b"\x1b]9;4;1;50\x07"), Vec::<String>::new());
        assert_eq!(s.scan(b"\x1b]0;title\x07\x07"), vec![String::new()]);
        assert_eq!(s.scan(b"\x1b]9;hi\x1b\\"), vec!["hi".to_string()]);
    }
}
