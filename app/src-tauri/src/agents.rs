//! Reads the agents `claude --agent` can run: your own in ~/.claude/agents, the project's in
//! <folder>/.claude/agents, and those installed plugins provide (named "plugin:agent").

use serde::Serialize;
use serde_json::Value;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Clone, Debug, Serialize)]
pub struct Agent {
    pub id: String,
    /// Name passed to `claude --agent`; None for a plain session.
    pub cli: Option<String>,
    pub name: String,
    pub role: Option<String>,
    pub summary: String,
    /// "project", a plugin's name, or None for your own agents.
    pub src: Option<String>,
    /// The definition file, and for an alias the base agent's file.
    #[serde(skip)]
    pub file: Option<PathBuf>,
    #[serde(skip)]
    pub base_file: Option<PathBuf>,
}

pub const PLAIN_ID: &str = "__plain__";

pub fn plain() -> Agent {
    Agent {
        id: PLAIN_ID.into(),
        cli: None,
        name: "Claude".into(),
        role: None,
        summary: "A plain Claude Code session with your default settings, no agent.".into(),
        src: None,
        file: None,
        base_file: None,
    }
}

fn md_files(dir: &Path) -> Vec<PathBuf> {
    let mut v: Vec<PathBuf> = fs::read_dir(dir)
        .map(|rd| {
            rd.flatten()
                .filter(|e| e.file_type().map(|t| t.is_file()).unwrap_or(false))
                .map(|e| e.path())
                .filter(|p| {
                    let n = p.file_name().and_then(|n| n.to_str()).unwrap_or("");
                    n.to_lowercase().ends_with(".md") && n != "README.md"
                })
                .collect()
        })
        .unwrap_or_default();
    v.sort();
    v
}

fn subdirs(dir: &Path) -> Vec<String> {
    fs::read_dir(dir)
        .map(|rd| rd.flatten().filter(|e| e.path().is_dir()).filter_map(|e| e.file_name().into_string().ok()).collect())
        .unwrap_or_default()
}

fn read_json(p: &Path) -> Option<Value> {
    serde_json::from_str(&fs::read_to_string(p).ok()?).ok()
}

fn cap(s: &str) -> String {
    let mut c = s.chars();
    c.next().map(|f| f.to_uppercase().collect::<String>() + c.as_str()).unwrap_or_default()
}

/// Minimal YAML front matter reader: top-level `key: value` pairs, block values (`|` keeps
/// lines, `>` folds them) and plain values continued on indented lines.
pub fn front_matter(text: &str) -> Option<HashMap<String, String>> {
    let lines: Vec<&str> = text.lines().collect();
    if lines.first()?.trim() != "---" {
        return None;
    }
    let body: Vec<&str> = lines[1..].iter().take_while(|l| l.trim() != "---").copied().collect();
    let indented = |l: &str| l.starts_with(' ') || l.starts_with('\t');
    let mut r = HashMap::new();
    let mut i = 0;
    while i < body.len() {
        let line = body[i];
        i += 1;
        let Some(c) = line.find(':') else { continue };
        if indented(line) {
            continue;
        }
        let k = line[..c].trim().to_string();
        let mut v = line[c + 1..].trim().to_string();
        let mut cont = Vec::new();
        while i < body.len() && (indented(body[i]) || body[i].trim().is_empty()) {
            cont.push(body[i].trim());
            i += 1;
        }
        while cont.last().is_some_and(|s| s.is_empty()) {
            cont.pop();
        }
        if (v.starts_with('|') || v.starts_with('>')) && v.len() <= 2 {
            v = if v.starts_with('|') {
                cont.join("\n")
            } else {
                cont.join("\n").split("\n\n").map(|p| p.split('\n').collect::<Vec<_>>().join(" ")).collect::<Vec<_>>().join("\n")
            };
        } else {
            if !cont.is_empty() {
                v = std::iter::once(v.as_str()).chain(cont.iter().copied().filter(|s| !s.is_empty())).collect::<Vec<_>>().join(" ");
            }
            let b = v.as_bytes();
            if b.len() >= 2 && ((b[0] == b'"' && b[b.len() - 1] == b'"') || (b[0] == b'\'' && b[b.len() - 1] == b'\'')) {
                v = v[1..v.len() - 1].to_string();
            }
        }
        r.insert(k, v);
    }
    Some(r)
}

/// The agent files a plugin lists in .claude-plugin/plugin.json ("agents"), or its agents/ folder.
fn plugin_agent_files(dir: &Path) -> Vec<PathBuf> {
    let listed: Vec<String> = match read_json(&dir.join(".claude-plugin").join("plugin.json")).and_then(|j| j.get("agents").cloned()) {
        Some(Value::String(s)) => vec![s],
        Some(Value::Array(a)) => a.into_iter().filter_map(|x| x.as_str().map(String::from)).collect(),
        _ => vec![],
    };
    let root = fs::canonicalize(dir).unwrap_or_else(|_| dir.to_path_buf());
    let mut files = Vec::new();
    for p in listed {
        let Ok(full) = fs::canonicalize(root.join(&p)) else { continue };
        if !full.starts_with(&root) || full == root {
            continue; // stay inside the plugin's folder
        }
        if full.is_dir() {
            files.extend(md_files(&full));
        } else if full.is_file() {
            files.push(full);
        }
    }
    if files.is_empty() { md_files(&dir.join("agents")) } else { files }
}

/// A marketplace plugin's installed copy (newest first), or its folder in the marketplace checkout.
fn market_dir(home: &Path, name: &str, market: &str) -> Option<PathBuf> {
    let pl = home.join(".claude").join("plugins");
    let cache = pl.join("cache").join(market).join(name);
    let newest = subdirs(&cache)
        .into_iter()
        .map(|v| {
            let t = fs::metadata(cache.join(&v)).and_then(|m| m.modified()).ok();
            (t, v)
        })
        .max_by(|a, b| a.0.cmp(&b.0));
    if let Some((_, v)) = newest {
        return Some(cache.join(v));
    }
    for sub in ["plugins", "external_plugins", ""] {
        let d = pl.join("marketplaces").join(market).join(sub).join(name);
        if d.is_dir() {
            return Some(d);
        }
    }
    None
}

struct Source {
    files: Vec<PathBuf>,
    ns: Option<String>,
    label: Option<String>,
}

/// Plugins your organization syncs to you, and plugins you turned on in ~/.claude/settings.json.
fn plugin_sources(home: &Path) -> Vec<Source> {
    let pl = home.join(".claude").join("plugins");
    let mut roots: Vec<(String, PathBuf)> = Vec::new();
    let synced = pl.join("synced");
    let mut orgs = subdirs(&synced);
    orgs.sort();
    for org in orgs {
        let Some(m) = read_json(&synced.join(&org).join("manifest.json")) else { continue };
        for p in m.get("plugins").and_then(|p| p.as_array()).cloned().unwrap_or_default() {
            let Some(name) = p.get("name").and_then(|n| n.as_str()) else { continue };
            if name.contains('/') || name.contains('\\') || name.contains("..") {
                continue;
            }
            let g = p.get("generation").and_then(|g| g.as_i64()).unwrap_or(0);
            let folder = if g > 0 { format!("{name}~g{g}") } else { name.to_string() };
            roots.push((name.to_string(), synced.join(&org).join(folder)));
        }
    }
    if let Some(Value::Object(enabled)) = read_json(&home.join(".claude").join("settings.json")).and_then(|s| s.get("enabledPlugins").cloned()) {
        for (k, v) in enabled {
            let Some(at) = k.find('@') else { continue };
            if v != Value::Bool(true) || at < 1 {
                continue;
            }
            let (name, market) = (&k[..at], &k[at + 1..]);
            if market.contains('/') || market.contains('\\') || name.contains('/') || name.contains('\\') {
                continue;
            }
            if let Some(d) = market_dir(home, name, market) {
                roots.push((name.to_string(), d));
            }
        }
    }
    let mut seen = HashSet::new();
    let mut out = Vec::new();
    for (n, d) in roots {
        if seen.contains(&n) {
            continue;
        }
        let files = plugin_agent_files(&d);
        if files.is_empty() {
            continue;
        }
        seen.insert(n.clone());
        out.push(Source { files, ns: Some(n.clone()), label: Some(n) });
    }
    out
}

struct Entry {
    name: String,
    desc: String,
    base: String,
    src: Option<String>,
    file: PathBuf,
}

/// Every agent, most-used first, then by name. The plain "Claude" session is always first.
pub fn load_agents(home: &Path, project: Option<&Path>, uses: &HashMap<String, i64>) -> Vec<Agent> {
    let alias = regex::Regex::new(r"^Alias for the ([\w:-]+) agent \(display name ([^)]+)\)\.?\s*([\s\S]*)$").unwrap();
    let mine = home.join(".claude").join("agents");
    let mut sources = plugin_sources(home);
    sources.push(Source { files: md_files(&mine), ns: None, label: None });
    if let Some(p) = project {
        let pa = p.join(".claude").join("agents");
        let same = fs::canonicalize(&pa).ok().is_some_and(|a| Some(a) == fs::canonicalize(&mine).ok());
        if !same {
            sources.push(Source { files: md_files(&pa), ns: None, label: Some("project".into()) });
        }
    }
    // Later sources win a name clash, as in Claude Code: plugins, then yours, then the project's.
    // Within a folder, prefer the file whose name matches the agent name.
    let mut by: BTreeMap<String, Entry> = BTreeMap::new();
    for src in &sources {
        let mut here = HashSet::new();
        for file in &src.files {
            let Some(f) = fs::read_to_string(file).ok().and_then(|t| front_matter(&t)) else { continue };
            let Some(short) = f.get("name").filter(|s| !s.is_empty()).cloned() else { continue };
            let name = match &src.ns { Some(ns) => format!("{ns}:{short}"), None => short.clone() };
            let base = file.file_stem().and_then(|s| s.to_str()).unwrap_or("").to_string();
            if here.contains(&name) && by.get(&name).is_some_and(|e| e.base.eq_ignore_ascii_case(&short)) {
                continue;
            }
            here.insert(name.clone());
            by.insert(name.clone(), Entry { name, desc: f.get("description").cloned().unwrap_or_default(), base, src: src.label.clone(), file: file.clone() });
        }
    }
    let mut targets = HashSet::new();
    let mut list: Vec<Agent> = by
        .values()
        .map(|e| {
            if let Some(m) = alias.captures(&e.desc) {
                let target = m[1].to_string();
                targets.insert(target.clone());
                Agent {
                    id: e.name.clone(),
                    cli: Some(e.name.clone()),
                    name: cap(&m[2]),
                    role: Some(target.rsplit(':').next().unwrap_or(&target).to_string()),
                    summary: m[3].to_string(),
                    src: e.src.clone(),
                    file: Some(e.file.clone()),
                    base_file: by.get(&target).map(|b| b.file.clone()),
                }
            } else {
                Agent {
                    id: e.name.clone(),
                    cli: Some(e.name.clone()),
                    name: cap(e.name.rsplit(':').next().unwrap_or(&e.name)),
                    role: None,
                    summary: e.desc.clone(),
                    src: e.src.clone(),
                    file: Some(e.file.clone()),
                    base_file: None,
                }
            }
        })
        .collect();
    // Base agents that have a named alias (qa → Moriarty) are shown once, by name.
    list.retain(|a| !(a.role.is_none() && targets.contains(&a.id)));
    // The same agent from several places is shown once, preferring your own copy. Project agents
    // never hide another agent: a folder you open could otherwise slip one in under a familiar name.
    let rank = |a: &Agent| if a.src.is_none() { 1 } else { 0 };
    let mut best: HashMap<String, Agent> = HashMap::new();
    for a in &list {
        if a.src.as_deref() == Some("project") {
            continue;
        }
        let k = a.name.to_lowercase();
        if let Some(kept) = best.get(&k) {
            if rank(kept) > rank(a) || (rank(kept) == rank(a) && kept.id < a.id) {
                continue;
            }
        }
        best.insert(k, a.clone());
    }
    list.retain(|a| a.src.as_deref() == Some("project") || best.get(&a.name.to_lowercase()).is_some_and(|b| b.id == a.id));
    list.sort_by(|a, b| {
        let (ua, ub) = (uses.get(&a.id).copied().unwrap_or(0), uses.get(&b.id).copied().unwrap_or(0));
        ub.cmp(&ua).then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
    });
    let mut all = vec![plain()];
    all.extend(list);
    all
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn front_matter_reads_values() {
        let f = front_matter("---\nname: qa\ndescription: >\n  one\n  two\n\n  three\nmodel: \"opus\"\n---\nbody").unwrap();
        assert_eq!(f["name"], "qa");
        assert_eq!(f["description"], "one two\nthree");
        assert_eq!(f["model"], "opus");
        assert!(front_matter("no").is_none());
    }

    #[test]
    fn load_agents_aliases_and_projects() {
        let home = std::env::temp_dir().join(format!("agentcli-test-{}", uuid::Uuid::new_v4()));
        let mine = home.join(".claude/agents");
        fs::create_dir_all(&mine).unwrap();
        fs::write(mine.join("qa.md"), "---\nname: qa\ndescription: Tests issues.\n---\n").unwrap();
        fs::write(mine.join("moriarty.md"), "---\nname: moriarty\ndescription: Alias for the qa agent (display name moriarty). Tests.\n---\n").unwrap();
        let proj = home.join("proj");
        fs::create_dir_all(proj.join(".claude/agents")).unwrap();
        fs::write(proj.join(".claude/agents/helper.md"), "---\nname: helper\ndescription: Helps.\n---\n").unwrap();
        let list = load_agents(&home, Some(&proj), &HashMap::from([("helper".to_string(), 3)]));
        let names: Vec<_> = list.iter().map(|a| (a.name.as_str(), a.role.as_deref(), a.src.as_deref())).collect();
        assert_eq!(names, vec![("Claude", None, None), ("Helper", None, Some("project")), ("Moriarty", Some("qa"), None)]);
        assert_eq!(list[2].base_file.as_deref(), Some(mine.join("qa.md").as_path()));
        fs::remove_dir_all(&home).ok();
    }
}
