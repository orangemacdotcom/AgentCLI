'use strict';
// Reads the agents `claude --agent` can run: your own in ~/.claude/agents, the project's in
// <folder>/.claude/agents, and those installed plugins provide (named "plugin:agent").
// Same rules as the Mac app's AgentCatalog.swift.
const fsp = require('fs/promises');
const path = require('path');

const PLAIN = { id: '__plain__', cli: null, name: 'Claude', role: null, summary: 'A plain Claude Code session with your default settings, no agent.', src: null };

const readText = async p => { try { return await fsp.readFile(p, 'utf8'); } catch { return null; } };
const readJSON = async p => { try { return JSON.parse(await fsp.readFile(p, 'utf8')); } catch { return null; } };
const entries = async p => { try { return await fsp.readdir(p, { withFileTypes: true }); } catch { return []; } };
const subdirs = async p => (await entries(p)).filter(e => e.isDirectory()).map(e => e.name);
const isDir = async p => { try { return (await fsp.stat(p)).isDirectory(); } catch { return false; } };
const mdFiles = async dir => (await entries(dir))
  .filter(e => e.isFile() && /\.md$/i.test(e.name) && e.name !== 'README.md')
  .map(e => path.join(dir, e.name)).sort();
const cap = s => s ? s[0].toUpperCase() + s.slice(1) : s;

/** Minimal YAML front matter reader: top-level `key: value` pairs, block values (`|` keeps lines,
 *  `>` folds them) and plain values continued on indented lines. */
function frontMatter(text) {
  const L = text.split(/\r?\n/);
  if (L[0]?.trim() !== '---') return null;
  const B = [];
  for (let i = 1; i < L.length && L[i].trim() !== '---'; i++) B.push(L[i]);
  const r = {};
  let i = 0;
  while (i < B.length) {
    const line = B[i++], c = line.indexOf(':');
    if (c < 0 || /^[ \t]/.test(line)) continue;
    const k = line.slice(0, c).trim();
    let v = line.slice(c + 1).trim();
    const cont = [];
    while (i < B.length && (/^[ \t]/.test(B[i]) || !B[i].trim())) cont.push(B[i++].trim());
    while (cont.length && !cont[cont.length - 1]) cont.pop();
    if ((v[0] === '|' || v[0] === '>') && v.length <= 2) {
      v = v[0] === '|' ? cont.join('\n') : cont.join('\n').split(/\n{2,}/).map(p => p.split('\n').join(' ')).join('\n');
    } else {
      if (cont.length) v = [v, ...cont.filter(Boolean)].join(' ');
      if (v.length >= 2 && ((v[0] === '"' && v.endsWith('"')) || (v[0] === "'" && v.endsWith("'")))) v = v.slice(1, -1);
    }
    r[k] = v;
  }
  return r;
}

/** The agent files a plugin lists in .claude-plugin/plugin.json ("agents"), or its agents/ folder. */
async function pluginAgentFiles(dir) {
  const j = await readJSON(path.join(dir, '.claude-plugin', 'plugin.json'));
  const listed = typeof j?.agents === 'string' ? [j.agents] : Array.isArray(j?.agents) ? j.agents.filter(x => typeof x === 'string') : [];
  const root = path.resolve(dir), files = [];
  for (const p of listed) {
    const full = path.resolve(root, p);
    if (!full.startsWith(root + path.sep)) continue;   // stay inside the plugin's folder
    try { const s = await fsp.stat(full); files.push(...(s.isDirectory() ? await mdFiles(full) : [full])); } catch {}
  }
  return files.length ? files : mdFiles(path.join(dir, 'agents'));
}

/** A marketplace plugin's installed copy (newest version first), or its folder in the marketplace checkout. */
async function marketDir(home, name, market) {
  const PL = path.join(home, '.claude', 'plugins'), cache = path.join(PL, 'cache', market, name);
  const vs = await Promise.all((await subdirs(cache)).map(async v => ({ v, t: (await fsp.stat(path.join(cache, v)).catch(() => ({ mtimeMs: 0 }))).mtimeMs })));
  if (vs.length) return path.join(cache, vs.sort((a, b) => b.t - a.t)[0].v);
  for (const sub of ['plugins', 'external_plugins', '']) {
    const d = path.join(PL, 'marketplaces', market, sub, name);
    if (await isDir(d)) return d;
  }
  return null;
}

/** Plugins your organization syncs to you, and plugins you turned on in ~/.claude/settings.json. */
async function pluginSources(home) {
  const PL = path.join(home, '.claude', 'plugins'), roots = [];
  for (const org of await subdirs(path.join(PL, 'synced'))) {
    const m = await readJSON(path.join(PL, 'synced', org, 'manifest.json'));
    for (const p of Array.isArray(m?.plugins) ? m.plugins : []) {
      if (typeof p?.name !== 'string' || p.name.includes('/') || p.name.includes('\\')) continue;
      const g = p.generation | 0;
      roots.push([p.name, path.join(PL, 'synced', org, g > 0 ? `${p.name}~g${g}` : p.name)]);
    }
  }
  const s = await readJSON(path.join(home, '.claude', 'settings.json'));
  for (const [k, v] of Object.entries(s?.enabledPlugins || {})) {
    const at = k.indexOf('@');
    if (v !== true || at < 1) continue;
    const d = await marketDir(home, k.slice(0, at), k.slice(at + 1));
    if (d) roots.push([k.slice(0, at), d]);
  }
  const seen = new Set(), out = [];
  for (const [n, d] of roots) {
    if (seen.has(n)) continue;
    const files = await pluginAgentFiles(d);
    if (!files.length) continue;
    seen.add(n);
    out.push({ files, ns: n, label: n });
  }
  return out;
}

const ALIAS = /^Alias for the ([\w:-]+) agent \(display name ([^)]+)\)\.?\s*([\s\S]*)$/;

async function loadAgents({ home, project, uses = {} }) {
  const mine = path.join(home, '.claude', 'agents');
  const sources = await pluginSources(home);
  sources.push({ files: await mdFiles(mine), ns: null, label: null });
  if (project && path.resolve(project, '.claude', 'agents') !== path.resolve(mine)) {
    sources.push({ files: await mdFiles(path.join(project, '.claude', 'agents')), ns: null, label: 'project' });
  }
  // Later sources win a name clash, as in Claude Code: plugins, then yours, then the project's.
  // Within a folder, prefer the file whose name matches the agent name.
  const by = new Map();
  for (const src of sources) {
    const here = new Set(), texts = await Promise.all(src.files.map(readText));
    src.files.forEach((file, i) => {
      const f = texts[i] && frontMatter(texts[i]), short = f?.name;
      if (!short) return;
      const name = src.ns ? `${src.ns}:${short}` : short;
      const base = path.basename(file).replace(/\.md$/i, '');
      if (here.has(name) && by.get(name)?.base.toLowerCase() === short.toLowerCase()) return;
      here.add(name);
      by.set(name, { name, desc: f.description || '', base, src: src.label });
    });
  }
  const targets = new Set();
  let list = [...by.keys()].sort().map(k => {
    const e = by.get(k), m = e.desc.match(ALIAS);
    if (m) {
      targets.add(m[1]);
      return { id: e.name, cli: e.name, name: cap(m[2]), role: m[1].split(':').pop(), summary: m[3], src: e.src };
    }
    return { id: e.name, cli: e.name, name: cap(e.name.split(':').pop()), role: null, summary: e.desc, src: e.src };
  });
  // Base agents that have a named alias (qa → Moriarty) are shown once, by name.
  list = list.filter(a => !(a.role === null && targets.has(a.id)));
  // The same agent from several places is shown once, preferring your own copy. Project agents
  // never hide another agent: a folder you open could otherwise slip one in under a familiar name.
  const rank = a => (a.src == null ? 1 : 0), best = new Map();
  for (const a of list) {
    if (a.src === 'project') continue;
    const k = a.name.toLowerCase(), kept = best.get(k);
    if (kept && (rank(kept) > rank(a) || (rank(kept) === rank(a) && kept.id < a.id))) continue;
    best.set(k, a);
  }
  list = list.filter(a => a.src === 'project' || best.get(a.name.toLowerCase())?.id === a.id);
  list.sort((a, b) => (uses[b.id] || 0) - (uses[a.id] || 0) || a.name.localeCompare(b.name, undefined, { sensitivity: 'base' }));
  return [PLAIN, ...list];
}

module.exports = { loadAgents, frontMatter, PLAIN };
