//! Builds the process that runs `claude` for a session, on macOS, Windows and Linux.

use std::collections::HashMap;
use std::path::Path;

/// Splits a command-line string into words the way a shell would, without running anything.
/// Quotes group words, a backslash escapes the next character (outside single quotes), and a
/// leading "~" or "~/" means the home folder. Operators such as ; | & stay plain text.
pub fn split_words(text: &str, home: &str) -> Vec<String> {
    let mut words = Vec::new();
    let (mut cur, mut in_word, mut quote, mut escaped, mut tilde) = (String::new(), false, None::<char>, false, false);
    let finish = |cur: &mut String, in_word: &mut bool, tilde: &mut bool, words: &mut Vec<String>| {
        if !*in_word {
            return;
        }
        if *tilde && (cur == "~" || cur.starts_with("~/")) {
            *cur = format!("{home}{}", &cur[1..]);
        }
        words.push(std::mem::take(cur));
        *in_word = false;
        *tilde = false;
    };
    for ch in text.chars() {
        if escaped {
            cur.push(ch);
            escaped = false;
            in_word = true;
            continue;
        }
        if let Some(q) = quote {
            if ch == q {
                quote = None;
            } else if ch == '\\' && q == '"' {
                escaped = true;
            } else {
                cur.push(ch);
            }
            continue;
        }
        if ch == '\\' {
            escaped = true;
            in_word = true;
        } else if ch == '"' || ch == '\'' {
            quote = Some(ch);
            in_word = true;
        } else if ch.is_whitespace() {
            finish(&mut cur, &mut in_word, &mut tilde, &mut words);
        } else {
            if !in_word && ch == '~' {
                tilde = true;
            }
            cur.push(ch);
            in_word = true;
        }
    }
    finish(&mut cur, &mut in_word, &mut tilde, &mut words);
    words
}

const SESSION_FLAGS: [&str; 6] = ["-c", "--continue", "-r", "--resume", "--session-id", "--fork-session"];

fn chooses_session(extra: &[String]) -> bool {
    extra.iter().any(|w| SESSION_FLAGS.contains(&w.as_str()) || w.starts_with("--session-id=") || w.starts_with("--resume="))
}

fn chooses_settings(extra: &[String]) -> bool {
    extra.iter().any(|w| w == "--settings" || w.starts_with("--settings="))
}

#[derive(Default)]
pub struct ArgsInput<'a> {
    pub agent: Option<&'a str>,
    pub prompt: &'a str,
    pub resume: Option<&'a str>,
    pub new_session_id: &'a str,
    pub extra_arguments: &'a str,
    pub home: &'a str,
    pub notify_settings_file: Option<&'a str>,
}

/// The arguments after `claude`, and the session id the tab can resume later (None when the
/// extra arguments pick a session themselves).
pub fn claude_args(i: ArgsInput) -> (Vec<String>, Option<String>) {
    let mut args = Vec::new();
    if let Some(a) = i.agent {
        args.extend(["--agent".to_string(), a.to_string()]);
    }
    let extra = split_words(i.extra_arguments, i.home);
    args.extend(extra.iter().cloned());
    let mut session = None;
    if !chooses_session(&extra) {
        if let Some(r) = i.resume {
            session = Some(r.to_string());
            args.extend(["--resume".to_string(), r.to_string()]);
        } else {
            session = Some(i.new_session_id.to_string());
            args.extend(["--session-id".to_string(), i.new_session_id.to_string()]);
        }
    }
    if let Some(f) = i.notify_settings_file {
        if !chooses_settings(&extra) {
            args.extend(["--settings".to_string(), f.to_string()]);
        }
    }
    // "--" ends the options, so a first message that starts with "-" is never read as a flag.
    if i.resume.is_none() && !i.prompt.is_empty() {
        args.extend(["--".to_string(), i.prompt.to_string()]);
    }
    (args, session)
}

/// POSIX single-quoting for sh/zsh/bash.
pub fn sh_quote(s: &str) -> String {
    format!("'{}'", s.replace('\'', "'\\''"))
}

/// Windows quoting, as cross-spawn does it: MSVCRT rules for the program's own parser.
pub fn win_quote_arg(arg: &str) -> String {
    let mut out = String::from("\"");
    let mut backslashes = 0usize;
    for ch in arg.chars() {
        match ch {
            '\\' => backslashes += 1,
            '"' => {
                // Backslashes before a quote are doubled, and the quote escaped.
                out.push_str(&"\\".repeat(backslashes * 2 + 1));
                out.push('"');
                backslashes = 0;
            }
            _ => {
                out.push_str(&"\\".repeat(backslashes));
                backslashes = 0;
                out.push(ch);
            }
        }
    }
    // Trailing backslashes are doubled: they come before the closing quote.
    out.push_str(&"\\".repeat(backslashes * 2));
    out.push('"');
    out
}

const CMD_META: &str = "()][%!^\"`<>&|;, *?";

/// cmd.exe metacharacters escaped with ^ (twice for a .cmd shim, which cmd parses again).
pub fn cmd_escape(s: &str, double: bool) -> String {
    let once = |s: &str| s.chars().fold(String::new(), |mut o, c| {
        if CMD_META.contains(c) {
            o.push('^');
        }
        o.push(c);
        o
    });
    let r = once(s);
    if double { once(&r) } else { r }
}

/// Finds claude on Windows: PATH (with its usual extensions), then the native installer's and
/// npm's folders.
pub fn find_claude_windows(env: &HashMap<String, String>, exists: &dyn Fn(&str) -> bool) -> Option<String> {
    let get = |k: &str| env.iter().find(|(key, _)| key.eq_ignore_ascii_case(k)).map(|(_, v)| v.clone());
    let home = get("USERPROFILE").or_else(|| get("HOME")).unwrap_or_default();
    let mut dirs: Vec<String> = get("PATH").unwrap_or_default().split(';').filter(|d| !d.is_empty()).map(String::from).collect();
    if !home.is_empty() {
        dirs.push(format!("{home}\\.local\\bin"));
    }
    if let Some(appdata) = get("APPDATA") {
        dirs.push(format!("{appdata}\\npm"));
    }
    for d in &dirs {
        let d = d.trim_matches('"').trim_end_matches('\\');
        for ext in [".exe", ".cmd", ".bat"] {
            let p = format!("{d}\\claude{ext}");
            if exists(&p) {
                return Some(p);
            }
        }
    }
    None
}

/// Environment for the child: the app's own, without a parent Claude Code session's markers.
pub fn child_env(base: impl Iterator<Item = (String, String)>, windows: bool) -> HashMap<String, String> {
    let mut env: HashMap<String, String> =
        base.filter(|(k, _)| k != "CLAUDECODE" && !k.starts_with("CLAUDE_CODE_")).collect();
    env.insert("COLORTERM".into(), "truecolor".into());
    env.insert("TERM_PROGRAM".into(), "AgentCLI".into());
    if !windows {
        env.insert("TERM".into(), "xterm-256color".into());
        env.entry("LANG".into()).or_insert_with(|| "en_US.UTF-8".into());
    }
    env
}

#[derive(Debug, PartialEq)]
pub enum Launch {
    /// Run `file` with `args`.
    Spawn { file: String, args: Vec<String>, program: String },
    /// Windows only: run `file` with this exact command line after its name (cmd.exe /s /c).
    Raw { file: String, command_line: String, program: String },
    NotFound,
}

#[derive(Clone, Copy, PartialEq)]
pub enum Os {
    Mac,
    Windows,
    Linux,
}

impl Os {
    pub fn current() -> Os {
        if cfg!(target_os = "macos") {
            Os::Mac
        } else if cfg!(windows) {
            Os::Windows
        } else {
            Os::Linux
        }
    }
}

/// The program and arguments to start in a terminal. On macOS and Linux claude runs through an
/// interactive login shell, so PATH matches the person's Terminal. On Windows claude.exe runs
/// directly; an npm-installed claude.cmd runs through cmd.exe.
pub fn launch_spec(os: Os, env: &HashMap<String, String>, claude_argv: &[String], find: &dyn Fn(&HashMap<String, String>) -> Option<String>) -> Launch {
    match os {
        Os::Windows => {
            let Some(claude) = find(env) else { return Launch::NotFound };
            let lower = claude.to_ascii_lowercase();
            if lower.ends_with(".cmd") || lower.ends_with(".bat") {
                let mut parts = vec![cmd_escape(&claude, false)];
                parts.extend(claude_argv.iter().map(|a| cmd_escape(&win_quote_arg(a), true)));
                let comspec = env.iter().find(|(k, _)| k.eq_ignore_ascii_case("ComSpec")).map(|(_, v)| v.clone()).unwrap_or_else(|| "cmd.exe".into());
                Launch::Raw { file: comspec, command_line: format!("/d /s /c \"{}\"", parts.join(" ")), program: claude }
            } else {
                Launch::Spawn { file: claude.clone(), args: claude_argv.to_vec(), program: claude }
            }
        }
        _ => {
            let shell = if os == Os::Mac { "/bin/zsh".to_string() } else { env.get("SHELL").cloned().unwrap_or_else(|| "/bin/bash".into()) };
            let cmd = format!("exec claude {}", claude_argv.iter().map(|a| sh_quote(a)).collect::<Vec<_>>().join(" "));
            Launch::Spawn { file: shell.clone(), args: vec!["-l".into(), "-i".into(), "-c".into(), cmd], program: shell }
        }
    }
}

/// Claude Code's project folder name for a working folder: every character that isn't an ASCII
/// letter or digit becomes "-" (C:\Users\a\app → C--Users-a-app).
pub fn project_folder_name(dir: &str) -> String {
    dir.chars().map(|c| if c.is_ascii_alphanumeric() { c } else { '-' }).collect()
}

/// True if Claude Code kept a conversation with this id (so `claude --resume` will work).
pub fn conversation_exists(home: &Path, id: &str, dir: &str) -> bool {
    if !is_uuid(id) {
        return false;
    }
    let root = home.join(".claude").join("projects");
    let file = format!("{id}.jsonl");
    if root.join(project_folder_name(dir)).join(&file).is_file() {
        return true;
    }
    std::fs::read_dir(&root).map(|rd| rd.flatten().any(|e| e.path().join(&file).is_file())).unwrap_or(false)
}

pub fn is_uuid(s: &str) -> bool {
    s.len() == 36 && s.chars().all(|c| c.is_ascii_hexdigit() || c == '-')
}

#[cfg(test)]
mod tests {
    use super::*;

    fn v(a: &[&str]) -> Vec<String> {
        a.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn split_words_handles_quotes_escapes_and_tilde() {
        assert_eq!(
            split_words(r#"--model opus --append-system-prompt 'be brief' "a \"b\"" ~/x ; rm"#, "/home/a"),
            v(&["--model", "opus", "--append-system-prompt", "be brief", "a \"b\"", "/home/a/x", ";", "rm"])
        );
        assert!(split_words("", "/h").is_empty());
    }

    #[test]
    fn claude_args_new_session() {
        let (args, id) = claude_args(ArgsInput { agent: Some("qa"), prompt: "-all", new_session_id: "id1", extra_arguments: "--model opus", home: "/h", notify_settings_file: Some("/s.json"), ..Default::default() });
        assert_eq!(args, v(&["--agent", "qa", "--model", "opus", "--session-id", "id1", "--settings", "/s.json", "--", "-all"]));
        assert_eq!(id.as_deref(), Some("id1"));
    }

    #[test]
    fn claude_args_resume_and_extra_session_flags() {
        let (args, _) = claude_args(ArgsInput { resume: Some("r1"), prompt: "x", new_session_id: "n", ..Default::default() });
        assert_eq!(args, v(&["--resume", "r1"]));
        let (args, id) = claude_args(ArgsInput { extra_arguments: "--continue --settings a.json", new_session_id: "n", notify_settings_file: Some("/s"), ..Default::default() });
        assert_eq!(args, v(&["--continue", "--settings", "a.json"]));
        assert_eq!(id, None);
    }

    #[test]
    fn win_quote_arg_follows_msvcrt() {
        assert_eq!(win_quote_arg("a b"), r#""a b""#);
        assert_eq!(win_quote_arg(r#"say "hi""#), r#""say \"hi\"""#);
        assert_eq!(win_quote_arg(r"C:\dir\"), r#""C:\dir\\""#);
        assert_eq!(win_quote_arg(r#"a\"b"#), r#""a\\\"b""#);
    }

    #[test]
    fn find_claude_windows_order() {
        let env: HashMap<String, String> = [("Path", r"C:\Windows;C:\Tools"), ("USERPROFILE", r"C:\Users\A B"), ("APPDATA", r"C:\Users\A B\AppData\Roaming")]
            .iter().map(|(k, v)| (k.to_string(), v.to_string())).collect();
        assert_eq!(find_claude_windows(&env, &|p| p == r"C:\Tools\claude.cmd").as_deref(), Some(r"C:\Tools\claude.cmd"));
        assert_eq!(find_claude_windows(&env, &|p| p == r"C:\Users\A B\.local\bin\claude.exe").as_deref(), Some(r"C:\Users\A B\.local\bin\claude.exe"));
        assert_eq!(find_claude_windows(&env, &|p| p == r"C:\Users\A B\AppData\Roaming\npm\claude.cmd").as_deref(), Some(r"C:\Users\A B\AppData\Roaming\npm\claude.cmd"));
        assert_eq!(find_claude_windows(&env, &|_| false), None);
    }

    #[test]
    fn launch_spec_windows_exe() {
        let s = launch_spec(Os::Windows, &HashMap::new(), &v(&["--agent", "qa", "--", "fix \"it\" & more"]), &|_| Some(r"C:\x\claude.exe".into()));
        assert_eq!(s, Launch::Spawn { file: r"C:\x\claude.exe".into(), args: v(&["--agent", "qa", "--", "fix \"it\" & more"]), program: r"C:\x\claude.exe".into() });
    }

    #[test]
    fn launch_spec_windows_cmd_shim_escapes_everything() {
        let env: HashMap<String, String> = [("ComSpec".to_string(), r"C:\Windows\system32\cmd.exe".to_string())].into();
        let Launch::Raw { file, command_line, .. } = launch_spec(Os::Windows, &env, &v(&["--", r#"a & b | "c" %PATH% !x!"#]), &|_| Some(r"C:\Users\A B\npm\claude.cmd".into())) else { panic!() };
        assert_eq!(file, r"C:\Windows\system32\cmd.exe");
        assert!(command_line.starts_with(r#"/d /s /c "C:\Users\A^ B\npm\claude.cmd "#));
        let msg = &command_line[command_line.find("^^^\"").unwrap()..];
        let chars: Vec<char> = msg.chars().collect();
        for (i, c) in chars.iter().enumerate() {
            if "&|%!".contains(*c) {
                assert!(i > 0 && chars[i - 1] == '^', "{c} unescaped");
            }
        }
    }

    #[test]
    fn launch_spec_mac_uses_login_zsh() {
        let Launch::Spawn { file, args, .. } = launch_spec(Os::Mac, &HashMap::new(), &v(&["--agent", "qa", "--", "it's $HOME; rm"]), &|_| None) else { panic!() };
        assert_eq!(file, "/bin/zsh");
        assert_eq!(&args[..3], &v(&["-l", "-i", "-c"])[..]);
        assert_eq!(args[3], r#"exec claude '--agent' 'qa' '--' 'it'\''s $HOME; rm'"#);
    }

    #[test]
    fn launch_spec_missing_claude() {
        assert_eq!(launch_spec(Os::Windows, &HashMap::new(), &[], &|_| None), Launch::NotFound);
    }

    #[test]
    fn child_env_drops_parent_markers() {
        let base = [("PATH", "x"), ("CLAUDECODE", "1"), ("CLAUDE_CODE_ENTRYPOINT", "cli"), ("CLAUDE_CONFIG_DIR", "keep")].map(|(k, v)| (k.to_string(), v.to_string()));
        let e = child_env(base.into_iter(), true);
        assert!(!e.contains_key("CLAUDECODE"));
        assert!(!e.contains_key("CLAUDE_CODE_ENTRYPOINT"));
        assert_eq!(e["CLAUDE_CONFIG_DIR"], "keep");
        assert!(!e.contains_key("TERM"));
        assert_eq!(child_env(std::iter::empty(), false)["TERM"], "xterm-256color");
    }

    #[test]
    fn project_folder_name_matches_claude_code() {
        assert_eq!(project_folder_name(r"C:\Users\a\my app"), "C--Users-a-my-app");
        assert_eq!(project_folder_name("/Users/a/AgentCLI"), "-Users-a-AgentCLI");
    }
}
