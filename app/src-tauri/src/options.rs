//! Run options: the ways an agent can be started ("One issue", "All", "Loop"…), worked out by
//! asking Claude to read the agent's definition, so new agents need no app changes. Answers are
//! cached per agent until its definition files (or the roster README) change.

use crate::agents::Agent;
use crate::command::{self, Os};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

#[derive(Clone, Serialize, Deserialize)]
pub struct RunOption {
    pub label: String,
    pub detail: String,
    /// First message sent to the agent. `{input}` is replaced with what the user types.
    pub prompt: String,
    /// Label for the text the user must type; empty when nothing is needed.
    pub input: String,
}

#[derive(Clone, Serialize, Deserialize)]
struct CacheEntry {
    fingerprint: String,
    options: Vec<RunOption>,
}

/// Bump when the lookup prompt or schema changes so old answers are read again.
const PROMPT_VERSION: &str = "3";
/// How long a failed lookup is remembered, unless the agent's files change or you press ↻.
const FAILURE_MEMORY: Duration = Duration::from_secs(60 * 60);
const TIMEOUT: Duration = Duration::from_secs(90);

#[derive(Default)]
struct Inner {
    cache: HashMap<String, CacheEntry>,
    failures: HashMap<String, (String, String, Instant)>,
    reading: HashSet<String>,
    /// One lock per agent, so the same agent is never read twice at once.
    locks: HashMap<String, Arc<Mutex<()>>>,
    generation: u64,
}

#[derive(Clone)]
pub struct OptionsStore {
    inner: Arc<Mutex<Inner>>,
    dir: PathBuf,
    home: PathBuf,
    slots: Arc<(Mutex<usize>, Condvar)>,
}

impl OptionsStore {
    pub fn new(dir: PathBuf, home: PathBuf) -> OptionsStore {
        let cache = fs::read_to_string(dir.join("agent-options.json")).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
        OptionsStore { inner: Arc::new(Mutex::new(Inner { cache, ..Default::default() })), dir, home, slots: Arc::new((Mutex::new(0), Condvar::new())) }
    }

    /// Your own agents keep their name; project and plugin agents use their file, so a project's
    /// copy of "qa" and yours don't replace each other.
    fn key(agent: &Agent) -> String {
        match (&agent.src, &agent.file) {
            (Some(_), Some(f)) => f.to_string_lossy().into_owned(),
            _ => agent.id.clone(),
        }
    }

    fn roster(&self) -> PathBuf {
        self.home.join(".claude").join("agents").join("README.txt")
    }

    fn sources(&self, agent: &Agent) -> Option<Vec<(String, Vec<u8>)>> {
        let file = agent.file.as_ref()?;
        let mut parts = vec![(file.file_name()?.to_string_lossy().into_owned(), fs::read(file).ok()?)];
        if let Some(b) = &agent.base_file {
            if let Ok(d) = fs::read(b) {
                parts.push((b.file_name().unwrap_or_default().to_string_lossy().into_owned(), d));
            }
        }
        if let Ok(d) = fs::read(self.roster()) {
            parts.push(("README.txt".into(), d));
        }
        Some(parts)
    }

    /// Only the roster paragraphs that mention this agent count, so editing notes about one agent
    /// doesn't read (and pay for) every agent's options again.
    fn roster_notes(text: &[u8], agent: &Agent) -> Vec<u8> {
        let Ok(text) = std::str::from_utf8(text) else { return text.to_vec() };
        let mut names: HashSet<String> = HashSet::new();
        for n in [Some(&agent.id), agent.cli.as_ref(), Some(&agent.name)].into_iter().flatten() {
            let l = n.to_lowercase();
            names.insert(l.rsplit(':').next().unwrap_or(&l).to_string());
            names.insert(l);
        }
        names.retain(|n| n.chars().count() > 1);
        text.split("\n\n").filter(|p| { let l = p.to_lowercase(); names.iter().any(|n| l.contains(n.as_str())) }).collect::<Vec<_>>().join("\n\n").into_bytes()
    }

    fn fingerprint(parts: &[(String, Vec<u8>)], agent: &Agent) -> String {
        let mut h = Sha256::new();
        h.update(PROMPT_VERSION);
        for (name, data) in parts {
            h.update(name.as_bytes());
            if name == "README.txt" { h.update(Self::roster_notes(data, agent)) } else { h.update(data) }
        }
        h.finalize().iter().map(|b| format!("{b:02x}")).collect()
    }

    /// "ready", "reading", "failed" or "unknown", for the marker in the agent list.
    pub fn status(&self, agent: &Agent) -> &'static str {
        let k = Self::key(agent);
        let fp = self.sources(agent).map(|p| Self::fingerprint(&p, agent));
        let inner = self.inner.lock().unwrap();
        if fp.is_some() && inner.cache.get(&k).map(|e| &e.fingerprint) == fp.as_ref() {
            "ready"
        } else if inner.reading.contains(&k) {
            "reading"
        } else if fp.as_ref().is_some_and(|fp| inner.failures.get(&k).is_some_and(|(f, _, at)| f == fp && at.elapsed() < FAILURE_MEMORY)) {
            "failed"
        } else {
            "unknown"
        }
    }

    /// Cached options, a recent failure, or a new answer from Claude. Blocks: run it off the main thread.
    pub fn options(&self, agent: &Agent, force: bool) -> Result<Vec<RunOption>, String> {
        let k = Self::key(agent);
        let lock = self.inner.lock().unwrap().locks.entry(k.clone()).or_default().clone();
        let _one_at_a_time = lock.lock().unwrap();
        let parts = self.sources(agent).ok_or("The agent's definition file couldn't be read.")?;
        let fp = Self::fingerprint(&parts, agent);
        let generation = {
            let mut inner = self.inner.lock().unwrap();
            if !force {
                if let Some(e) = inner.cache.get(&k).filter(|e| e.fingerprint == fp) {
                    return Ok(e.options.clone());
                }
                if let Some((_, err, _)) = inner.failures.get(&k).filter(|(f, _, at)| *f == fp && at.elapsed() < FAILURE_MEMORY) {
                    return Err(err.clone());
                }
            }
            inner.reading.insert(k.clone());
            inner.generation
        };
        let result = self.ask(&parts);
        let mut inner = self.inner.lock().unwrap();
        inner.reading.remove(&k);
        if inner.generation == generation {
            match &result {
                Ok(opts) => {
                    inner.cache.insert(k.clone(), CacheEntry { fingerprint: fp, options: opts.clone() });
                    inner.failures.remove(&k);
                    let _ = fs::create_dir_all(&self.dir);
                    let _ = fs::write(self.dir.join("agent-options.json"), serde_json::to_vec(&inner.cache).unwrap_or_default());
                }
                Err(e) => {
                    inner.failures.insert(k, (fp, e.clone(), Instant::now()));
                }
            }
        }
        result
    }

    /// Reads options for agents that have none, at most three at a time. Project agents are
    /// skipped: they come from whatever folder you open, so they go to Claude only when chosen.
    pub fn prefetch(&self, agents: Vec<Agent>, done: impl Fn() + Send + Sync + 'static) {
        let done = Arc::new(done);
        for agent in agents.into_iter().filter(|a| a.cli.is_some() && a.src.as_deref() != Some("project")) {
            if self.status(&agent) != "unknown" {
                continue;
            }
            let (me, done) = (self.clone(), done.clone());
            std::thread::spawn(move || {
                let (count, cv) = &*me.slots;
                {
                    let mut n = cv.wait_while(count.lock().unwrap(), |n| *n >= 3).unwrap();
                    *n += 1;
                }
                if me.status(&agent) == "unknown" {
                    let _ = me.options(&agent, false);
                }
                *count.lock().unwrap() -= 1;
                cv.notify_one();
                done();
            });
        }
    }

    /// Forgets every answer, so they're all read again.
    pub fn clear(&self) {
        let mut inner = self.inner.lock().unwrap();
        inner.cache.clear();
        inner.failures.clear();
        inner.generation += 1;
        let _ = fs::write(self.dir.join("agent-options.json"), b"{}");
    }

    fn ask(&self, parts: &[(String, Vec<u8>)]) -> Result<Vec<RunOption>, String> {
        let mut input = format!("{INSTRUCTIONS}\n");
        for (name, data) in parts {
            let label = if name == "README.txt" { "roster notes: README.txt".to_string() } else { format!("file: {name}") };
            input += &format!("\n=== {label} ===\n{}\n", String::from_utf8_lossy(data));
        }
        // Runs in the app's own folder: no project settings, no git repo to scan.
        fs::create_dir_all(&self.dir).map_err(|e| format!("Couldn't start the Claude CLI ({e})."))?;
        let input_file = self.dir.join(format!("lookup-{}.txt", uuid::Uuid::new_v4()));
        fs::write(&input_file, input).map_err(|e| format!("Couldn't start the Claude CLI ({e})."))?;
        let result = self.run_claude(&input_file);
        let _ = fs::remove_file(&input_file);
        let out = result?;
        // The JSON result is the last line that starts with "{" (shell startup may print first).
        let line = out.lines().rev().find(|l| l.starts_with('{')).ok_or("Claude's answer couldn't be read (no JSON).")?;
        let json: Value = serde_json::from_str(line).map_err(|_| "Claude's answer couldn't be read (no JSON).")?;
        if json.get("is_error").and_then(|v| v.as_bool()) == Some(true) {
            return Err(format!("Claude's answer couldn't be read ({}).", json.get("result").and_then(|r| r.as_str()).unwrap_or("error")));
        }
        let options: Vec<RunOption> = json
            .get("structured_output")
            .and_then(|s| s.get("options"))
            .and_then(|o| serde_json::from_value(o.clone()).ok())
            .ok_or("Claude's answer couldn't be read (unexpected shape).")?;
        let options: Vec<RunOption> = options.into_iter().filter(|o| !o.label.is_empty() && !o.prompt.is_empty()).take(6).collect();
        if options.is_empty() { Err("Claude's answer couldn't be read (no options).".into()) } else { Ok(options) }
    }

    fn run_claude(&self, input: &Path) -> Result<String, String> {
        let args = [
            "-p", "--model", "haiku",
            "--tools", "",                     // read-only: Claude gets no tools at all
            "--strict-mcp-config",             // and no MCP servers
            "--setting-sources", "project",    // skip user hooks such as SessionStart
            "--no-session-persistence",
            "--output-format", "json",
            "--json-schema", SCHEMA,
        ];
        let env = command::child_env(std::env::vars(), cfg!(windows));
        let mut cmd = match Os::current() {
            Os::Windows => {
                let claude = command::find_claude_windows(&env, &|p| Path::new(p).is_file()).ok_or("Couldn't start the Claude CLI (claude wasn't found).")?;
                if !claude.to_lowercase().ends_with(".exe") {
                    return Err("Run options need Claude Code's native installer on Windows.".into());
                }
                let mut c = Command::new(claude);
                c.args(args);
                c.stdin(fs::File::open(input).map_err(|e| e.to_string())?);
                c
            }
            os => {
                let shell = if os == Os::Mac { "/bin/zsh".to_string() } else { env.get("SHELL").cloned().unwrap_or_else(|| "/bin/bash".into()) };
                let line = format!("exec claude {} < {}", args.iter().map(|a| command::sh_quote(a)).collect::<Vec<_>>().join(" "), command::sh_quote(&input.to_string_lossy()));
                let mut c = Command::new(shell);
                c.args(["-l", "-i", "-c", &line]);   // login shell so PATH finds claude
                c.stdin(Stdio::null());
                c
            }
        };
        cmd.current_dir(&self.dir).env_clear().envs(env).stdout(Stdio::piped()).stderr(Stdio::null());
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            cmd.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
        }
        let mut child = cmd.spawn().map_err(|e| format!("Couldn't start the Claude CLI ({e})."))?;
        let mut stdout = child.stdout.take().unwrap();
        let reader = std::thread::spawn(move || {
            let mut s = String::new();
            let _ = stdout.read_to_string(&mut s);
            s
        });
        let start = Instant::now();
        loop {
            if child.try_wait().map_err(|e| e.to_string())?.is_some() {
                break;
            }
            if start.elapsed() > TIMEOUT {
                let _ = child.kill();
                let _ = child.wait();
                return Err("Claude took too long to answer.".into());
            }
            std::thread::sleep(Duration::from_millis(200));
        }
        Ok(reader.join().unwrap_or_default())
    }
}

const SCHEMA: &str = r#"{"type":"object","additionalProperties":false,"required":["options"],"properties":{"options":{"type":"array","maxItems":6,"items":{"type":"object","additionalProperties":false,"required":["label","detail","prompt","input"],"properties":{"label":{"type":"string"},"detail":{"type":"string"},"prompt":{"type":"string"},"input":{"type":"string"}}}}}}"#;

const INSTRUCTIONS: &str = r#"You are helping a launcher app start a Claude Code agent. Below is the agent's definition (for an alias, also the base definition it points to) and possibly the user's agent roster notes. List the distinct ways a person can start a run of this agent by hand, exactly as these files describe them: for example one item, all items, a loop, a dry run, a demo.

For each option return:
- label: 1-3 words, e.g. "One issue", "All", "Loop", "Demo".
- detail: one short sentence saying what it does.
- prompt: the exact first message that starts it, using the wording the files say triggers it (a slash command such as "/loop deploycheck loop" is fine if the files say so). Put the literal text {input} where the person must supply something.
- input: if the prompt contains {input}, a short label for what to type (e.g. "Issue number or URL", "Bug description"); otherwise "".

Rules:
- Only include options the files actually describe; never invent one.
- The prompt is a message typed to the agent in chat. Never a shell command, script path or program name (for example never "~/bin/run.sh dry"). A "MODE=..." line is fine only if the agent's definition says it reads that line from its prompt.
- Leave out modes meant only for scripts or schedulers (e.g. MODE=scheduled, MODE=daily, MODE=reply, batch child runs, single loop passes) unless the files say a person starts them by hand.
- The roster notes describe how this person starts their agents. If the notes give a start phrase for this agent (for example "hourly \"qa loop\"") and the agent's definition supports that mode, include it, and use "/loop <phrase>" when the definition or notes say loops run through /loop (for example another agent's "/loop deploycheck loop"). Ignore notes about other agents otherwise.
- Phrases that only make sense after another mode has run (for example "run it for real" after a demo, or "yes" to apply a plan) are not start options. For a normal interactive run, use a short prompt that starts the agent's usual job.
- The {input} text is always required. If something is optional, make one option without {input} and, if useful, a second option with it.
- If no distinct options are described, return one option labelled "Run" whose prompt starts the agent's normal job.
- At most 6 options, most common first, demo last."#;
