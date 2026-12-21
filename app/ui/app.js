'use strict';
{
// ---------- Bridge to the Rust side ----------
const T = window.__TAURI__;
const invoke = T.core.invoke;
const me = T.webviewWindow.getCurrentWebviewWindow();
const on = (event, fn) => me.listen(event, e => fn(e.payload));
const api = {
  info: () => invoke('app_info'),
  boot: () => invoke('boot'),
  setSettings: patch => invoke('set_settings', { patch }),
  setState: patch => invoke('set_state', { patch }),
  loadAgents: project => invoke('load_agents', { project }),
  isDir: path => invoke('is_dir', { path }),
  sessionExists: (id, dir) => invoke('session_exists', { id, dir }),
  chooseFolder: start => invoke('choose_folder', { start }),
  confirm: (title, message, ok) => invoke('confirm', { title, message, ok }),
  readClipboard: () => invoke('read_clipboard'),
  writeClipboard: text => invoke('write_clipboard', { text }),
  openUrl: url => invoke('open_url', { url }),
  contextMenu: hasSelection => invoke('context_menu', { hasSelection }),
  notify: (title, body) => invoke('notify', { title, body }),
  setAttention: count => invoke('set_attention', { count }),
  saveTabs: tabs => invoke('save_tabs', { tabs }),
  closeWindow: () => invoke('close_window'),
  runOptions: (agent, project, force) => invoke('run_options', { agent, project, force }),
  optionsStatus: project => invoke('options_status', { project }),
  prefetchOptions: project => invoke('options_prefetch', { project }),
  pty: {
    start: o => invoke('pty_start', { o }),
    write: (id, data) => invoke('pty_write', { id, data }),
    resize: (id, cols, rows) => invoke('pty_resize', { id, cols, rows }),
    kill: id => invoke('pty_kill', { id }),
  },
};

const log = message => invoke('page_log', { message: String(message) }).catch(() => {});
window.addEventListener('error', e => log(`error: ${e.message} at ${e.filename}:${e.lineno}`));
window.addEventListener('unhandledrejection', e => log(`unhandled: ${e.reason?.stack || e.reason}`));

const $ = s => document.querySelector(s);
const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const plain = s => String(s ?? '').replace(/[\u0000-\u001f\u007f-\u009f]/g, ' ').trim().slice(0, 200);

let INFO, S, HOME, IS_WIN, IS_MAC;
let tabs = [], active = null, seq = 0, agents = [];
const byPty = new Map();
const early = new Map();   // events for a session whose start call hasn't returned yet, by its id
let starting = 0;
const pick = { agent: '__plain__', dir: '', query: '', loadedFor: null, status: {}, options: null, optionsFor: null, optionsError: '', choice: null };
const CUSTOM = '__custom__', JUST_OPEN = '__open__';

const DEFAULT_FONT_SIZE = 14;
const baseName = p => p.replace(/[\\/]+$/, '').split(/[\\/]/).pop() || p;
const tidy = p => (HOME && p.startsWith(HOME) ? '~' + p.slice(HOME.length) : p);
const expand = p => p.replace(/^~(?=[\\/]|$)/, HOME);

// ---------- Theme ----------
function applyTheme() {
  const t = INFO.themes[S.theme] || INFO.themes.Midnight;
  const r = document.documentElement.style;
  r.setProperty('--bg', t.background); r.setProperty('--ink', t.foreground); r.setProperty('--acc', t.cursor);
  document.documentElement.classList.toggle('light', !t.dark);
}
function termOptions() {
  const t = INFO.themes[S.theme] || INFO.themes.Midnight;
  return {
    fontFamily: `"${S.fontFamily}", "Courier Prime Code", "SF Mono", Menlo, "Cascadia Mono", Consolas, monospace`,
    fontSize: S.fontSize, cursorStyle: S.cursorStyle, cursorBlink: S.cursorBlink, scrollback: S.scrollback,
    macOptionIsMeta: S.optionAsMeta,
    theme: { background: t.background, foreground: t.foreground, cursor: t.cursor, cursorAccent: t.background, selectionBackground: t.selection },
  };
}

// ---------- Tabs ----------
const agentLabel = a => (a.role ? `${a.name} (${a.role})` : a.name);
const sessionLabel = t => (t.runLabel ? `${agentLabel(t.agent)} · ${t.runLabel}` : agentLabel(t.agent));
function label(t) {
  if (t.view === 'picker') return 'New Tab';
  const base = S.showCLITitle && t.cliTitle ? t.cliTitle : `${sessionLabel(t)} — ${baseName(t.dir)}`;
  return t.running || t.starting ? base : `${base} (ended)`;
}

function renderTabs() {
  $('#tabs').innerHTML = tabs.map(t => `<div class="tab${t === active ? ' on' : ''}" role="tab" data-id="${t.id}" aria-selected="${t === active}" title="${esc(t.view === 'term' ? `${sessionLabel(t)} — ${t.dir}` : 'New Tab')}">
    ${t.attention ? '<i class="dot" aria-label="Needs attention"></i>' : ''}<span class="label">${esc(label(t))}</span>
    <button class="x" data-close="${t.id}" aria-label="Close tab">×</button></div>`).join('');
  api.setAttention(tabs.filter(t => t.attention).length);
  const app = /-alpha/.test(INFO.version) ? 'Agent CLI (Alpha)' : 'Agent CLI';
  document.title = active?.view === 'term' ? `${label(active)} — ${app}` : app;
  me.setTitle(document.title).catch(() => {});
}

function closePanels() { $('#help').hidden = true; $('#settings').hidden = true; }

function show(t) {
  closePanels();
  active = t; t.attention = false;
  $('#picker').hidden = t.view !== 'picker';
  for (const x of tabs) if (x.el) x.el.hidden = x !== t;
  if (t.view === 'picker') openPicker();
  else requestAnimationFrame(() => { fit(t); t.term.focus(); });
  renderTabs();
}

function newTab() { const t = { id: ++seq, view: 'picker' }; tabs.push(t); show(t); return t; }

/** Closes a tab, asking first while Claude runs in it. The last tab takes its window with it. */
async function closeTab(t, { ask = true } = {}) {
  if (!t || t.closing) return;
  if (ask && t.running && S.confirmClose) {
    t.closing = true;
    const ok = await api.confirm(`End the ${sessionLabel(t)} session?`, 'Claude is still running in this tab. Closing it ends the session.', 'Close Tab');
    t.closing = false;
    if (!ok) { t.term?.focus(); return; }
  }
  if (t.ptyId) { t.endedByApp = true; api.pty.kill(t.ptyId); byPty.delete(t.ptyId); }
  t.term?.dispose(); t.el?.remove(); t.ro?.disconnect();
  const i = tabs.indexOf(t);
  if (i < 0) return;
  tabs.splice(i, 1);
  saveTabs();
  if (!tabs.length) { api.setAttention(0); api.closeWindow(); return; }
  if (active === t) show(tabs[Math.min(i, tabs.length - 1)]);
  else renderTabs();
}

function cycle(step) { if (tabs.length > 1) show(tabs[(tabs.indexOf(active) + step + tabs.length) % tabs.length]); }

function saveTabs() {
  api.saveTabs(tabs.filter(t => t.view === 'term' && (t.running || t.starting)).map(t => ({
    dir: t.dir, agent: { id: t.agent.id, cli: t.agent.cli, name: t.agent.name, role: t.agent.role },
    sessionId: t.sessionId || null, runLabel: t.runLabel || null, prompt: t.prompt || null,
  })));
}

// ---------- Picker ----------
function startFolder() {
  if (S.useLastFolder && INFO.state.lastDir) return INFO.state.lastDir;
  return S.defaultFolder ? expand(S.defaultFolder) : HOME;
}

async function openPicker() {
  $('#perr').textContent = '';
  if (!pick.dir) pick.dir = startFolder();
  if (!agents.length || pick.agent === '__plain__') pick.agent = INFO.state.lastAgent || '__plain__';
  $('#dir').value = tidy(pick.dir); $('#q').value = pick.query;
  renderRecent();
  await refreshAgents();
  $('#q').focus();
}

async function refreshAgents() {
  const dir = pick.dir;
  if (pick.loadedFor !== dir) {
    agents = await api.loadAgents(dir); pick.loadedFor = dir;
    if (S.useClaudeForRunOptions) api.prefetchOptions(dir);
  }
  await refreshStatus();
  renderAgents();
  loadOptions();
}

async function refreshStatus() {
  pick.status = S.useClaudeForRunOptions ? await api.optionsStatus(pick.dir) : {};
}

function renderAgents() {
  const q = pick.query.toLowerCase();
  const shown = agents.filter(a => !q || [a.name, a.role, a.id, a.summary, a.src].join(' ').toLowerCase().includes(q));
  if (!shown.some(a => a.id === pick.agent)) pick.agent = shown[0]?.id ?? '__plain__';
  const mark = a => ({ ready: '<span class="mark" title="Run options ready">✓</span>', reading: '<span class="spin" title="Reading run options…"></span>' }[pick.status[a.id]] || '');
  $('#agents').innerHTML = shown.map(a => `<button class="agent${a.id === pick.agent ? ' on' : ''}" role="option" aria-selected="${a.id === pick.agent}" data-agent="${esc(a.id)}">
    <span><b>${esc(a.name)}</b>${a.role ? ` <i>(${esc(a.role)})</i>` : ''}</span><span class="tail">${mark(a)}${a.src ? `<span class="badge">${esc(a.src)}</span>` : ''}</span>
    <small>${esc(a.summary)}</small></button>`).join('') || '<p class="note">No agents match.</p>';
  $('#agents .on')?.scrollIntoView({ block: 'nearest' });
}

function selectAgent(id) {
  if (pick.agent === id) return;
  pick.agent = id; renderAgents(); loadOptions();
}

/** The run options for the chosen agent: from Claude's reading of its definition, plus the two
 *  that are always there. */
async function loadOptions(force = false) {
  const agent = agents.find(a => a.id === pick.agent);
  const key = `${pick.agent}\u0001${pick.dir}`;
  if (!force && pick.optionsFor === key) return renderOptions();
  pick.optionsFor = key; pick.options = null; pick.optionsError = ''; pick.userPicked = false;
  const last = INFO.state.lastRunOption?.[pick.agent];
  pick.choice = last || null;
  if (!agent?.cli || !S.useClaudeForRunOptions) { renderOptions(); return; }
  pick.loading = true; renderOptions();
  try { const o = await api.runOptions(agent.id, pick.dir, force); if (pick.optionsFor === key) pick.options = o; }
  catch (e) { if (pick.optionsFor === key) pick.optionsError = String(e); }
  if (pick.optionsFor !== key) return;
  pick.loading = false;
  // The default is settled only now that the agent's own options are here (unless you picked one).
  if (!pick.userPicked) pick.choice = INFO.state.lastRunOption?.[pick.agent] || null;
  await refreshStatus(); renderAgents(); renderOptions();
}

const optionId = o => `${o.label}\u001f${o.prompt}`;

function renderOptions() {
  const agent = agents.find(a => a.id === pick.agent);
  const list = (pick.options || []).map(o => ({ id: optionId(o), label: o.label, detail: o.detail, o }));
  list.push({ id: CUSTOM, label: 'Custom instructions…', detail: 'Type the first message yourself.' });
  list.push({ id: JUST_OPEN, label: 'Just open', detail: agent?.cli ? 'Start the agent and wait for you.' : 'Start Claude and wait for you.' });
  if (!list.some(x => x.id === pick.choice)) pick.choice = list[0].id;
  $('#opts').innerHTML = list.map(x => `<button class="opt${x.id === pick.choice ? ' on' : ''}" role="option" aria-selected="${x.id === pick.choice}" data-opt="${esc(x.id)}"><b>${esc(x.label)}</b><small>${esc(x.detail)}</small></button>`).join('');
  const st = $('#optstatus');
  if (agent?.cli && S.useClaudeForRunOptions && (pick.loading || pick.optionsError || pick.options)) {
    st.hidden = false;
    $('#optmsg').innerHTML = pick.loading ? '<span class="spin"></span> Reading this agent\'s run options…'
      : pick.optionsError ? esc(`Couldn't read run options: ${pick.optionsError}`) : 'Read from the agent\'s definition.';
    $('#optrefresh').hidden = pick.loading;
  } else st.hidden = true;
  const chosen = list.find(x => x.id === pick.choice);
  const needs = chosen?.o?.prompt.includes('{input}');
  $('#inputbox').hidden = !needs;
  if (needs) $('#optinputlabel').textContent = chosen.o.input || 'Details';
  $('#promptbox').hidden = pick.choice !== CUSTOM;
}

function renderRecent() {
  const r = INFO.state.recentDirs || [];
  $('#recent').innerHTML = [HOME, ...r.filter(d => d !== HOME)].slice(0, 5)
    .map(d => `<button class="chip" data-dir="${esc(d)}" title="${esc(d)}">${esc(d === HOME ? 'Home' : tidy(d))}</button>`).join('');
}

function setDir(d) { pick.dir = d; $('#dir').value = tidy(d); $('#perr').textContent = ''; pick.optionsFor = null; refreshAgents(); }

async function startFromPicker() {
  const dir = expand($('#dir').value.trim()) || HOME;
  if (!await api.isDir(dir)) { $('#perr').textContent = `There's no folder at ${dir}.`; return; }
  pick.dir = dir;
  const agent = agents.find(a => a.id === pick.agent) || agents[0];
  let prompt = '', runLabel = null;
  if (pick.choice === CUSTOM) { prompt = $('#prompt').value.trim(); runLabel = prompt ? 'Custom' : null; }
  else if (pick.choice !== JUST_OPEN) {
    const o = (pick.options || []).find(x => optionId(x) === pick.choice);
    if (o) {
      const text = $('#optinput').value.trim();
      if (o.prompt.includes('{input}') && !text) { $('#perr').textContent = `Type the ${(o.input || 'details').toLowerCase()} first.`; $('#optinput').focus(); return; }
      prompt = o.prompt.replaceAll('{input}', text); runLabel = o.label;
    }
  }
  const uses = { ...(INFO.state.uses || {}) }; uses[agent.id] = (uses[agent.id] || 0) + 1;
  const recentDirs = [dir, ...(INFO.state.recentDirs || []).filter(d => d !== dir)].slice(0, 4);
  const lastRunOption = { ...(INFO.state.lastRunOption || {}), [agent.id]: pick.choice };
  Object.assign(INFO.state, { uses, recentDirs, lastDir: dir, lastAgent: agent.id, lastRunOption });
  api.setState({ uses, recentDirs, lastDir: dir, lastAgent: agent.id, lastRunOption });
  $('#prompt').value = ''; $('#optinput').value = '';
  start(active, { agent, dir, prompt, runLabel });
}

// ---------- Sessions ----------
function fit(t) {
  if (!t.term || t.el.hidden) return;
  try { t.fitter.fit(); } catch {}
  if (t.ptyId) api.pty.resize(t.ptyId, t.term.cols, t.term.rows);
}

function quotePath(p) {
  if (IS_WIN) return /[\s&()^%!"'`;,=]/.test(p) ? `"${p}"` : p;
  return /[^\w@%+=:,./-]/.test(p) ? "'" + p.replace(/'/g, "'\\''") + "'" : p;
}

/** Marks a tab that needs you. Notifications for Claude's alerts come from the Rust side,
 *  which sees them even while this page is paused; `notify` is for the page's own news. */
function attention(t, text, notify = false) {
  if (t === active && document.hasFocus()) return;
  t.attention = true; renderTabs();
  if (notify && text) api.notify(sessionLabel(t), text);
}

function copySelection(t) {
  const s = t.term.getSelection();
  if (s) api.writeClipboard(s);
  return !!s;
}
async function paste(t) { const text = await api.readClipboard(); if (text) t.term.paste(text); }

function buildTerminal(t) {
  t.el = document.createElement('div'); t.el.className = 'view term'; $('#main').append(t.el);
  const term = new Terminal({ ...termOptions(), allowProposedApi: true, rightClickSelectsWord: false });
  const fitter = new FitAddon.FitAddon();
  term.loadAddon(fitter);
  term.loadAddon(new WebLinksAddon.WebLinksAddon((_e, uri) => api.openUrl(uri)));
  term.open(t.el);
  Object.assign(t, { term, fitter });

  term.onData(d => { if (t.running && t.ptyId) api.pty.write(t.ptyId, d); });
  term.onKey(({ domEvent }) => { if (!t.running && !t.starting && domEvent.key === 'Enter') restart(t, { resume: true }); });
  term.onTitleChange(s => { t.cliTitle = plain(s); renderTabs(); });
  term.onSelectionChange(() => { if (S.copyOnSelect && term.hasSelection()) api.writeClipboard(term.getSelection()); });
  // OSC 9 alerts are handled by the Rust side ("pty:alert"); this keeps xterm from acting on them.
  term.parser.registerOscHandler(9, () => true);

  // On Windows and Linux, Ctrl+C copies when text is selected (and interrupts otherwise), and
  // Ctrl+V pastes, as in Windows Terminal. On macOS the Edit menu's ⌘C and ⌘V do this.
  term.attachCustomKeyEventHandler(e => {
    if (IS_MAC || e.type !== 'keydown') return true;
    const k = e.key.toLowerCase();
    if (e.ctrlKey && !e.altKey && k === 'c' && (e.shiftKey || term.hasSelection())) { copySelection(t); term.clearSelection(); e.preventDefault(); return false; }
    if (e.ctrlKey && !e.altKey && !e.shiftKey && k === 'v') return false;   // the browser's own paste event does it
    return true;
  });
  t.el.addEventListener('contextmenu', e => { e.preventDefault(); api.contextMenu(term.hasSelection()); });
  t.ro = new ResizeObserver(() => fit(t));
  t.ro.observe(t.el);
}

function runEdit(action, t = active) {
  if (!t?.term) return;
  if (action === 'copy') copySelection(t);
  else if (action === 'paste') paste(t);
  else if (action === 'selectAll') t.term.selectAll();
  else if (action === 'clear') t.term.clear();
  t.term.focus();
}

async function start(t, { agent, dir, prompt, runLabel, resume }) {
  Object.assign(t, { view: 'term', agent, dir, prompt: prompt || '', runLabel: runLabel || null, running: false, starting: true, endedByApp: false, cliTitle: '' });
  $('#picker').hidden = true;
  if (!t.term) buildTerminal(t);
  if (t === active) show(t); else renderTabs();
  await document.fonts.load(`${S.fontSize}px "${S.fontFamily}"`).catch(() => {});
  fit(t);
  starting++;
  const r = await api.pty.start({ agent: agent.cli, dir, prompt: prompt || '', resume: resume || null, cols: t.term.cols, rows: t.term.rows })
    .catch(e => ({ error: 'spawn', message: plain(e) }));
  const replay = r.id && tabs.includes(t) ? register(r.id, t) : null;
  if (!--starting) early.clear();
  t.starting = false;
  if (!tabs.includes(t)) { if (r.id) api.pty.kill(r.id); return; }   // closed while starting
  if (r.error) {
    const msg = {
      'not-found': "Agent CLI couldn't find claude. Install Claude Code and check that `claude` runs in " + (IS_WIN ? 'PowerShell' : 'Terminal') + '.',
      'no-folder': `The folder ${dir} isn't there any more.`,
      spawn: `Couldn't start claude: ${r.message || 'unknown error'}`,
    }[r.error] || `Couldn't start the session (${r.error}).`;
    t.term.write(`\r\n\x1b[31m${msg}\x1b[0m\r\n\x1b[2m[Press Enter to try again.]\x1b[0m\r\n`);
    renderTabs();
    return;
  }
  Object.assign(t, { ptyId: r.id, sessionId: r.sessionId, running: true });
  saveTabs();
  renderTabs();
  replay();
}

/** Enter after a session ended picks up the same conversation; ⌘R starts the same run afresh. */
async function restart(t, { resume = false } = {}) {
  if (!t || t.view !== 'term' || t.starting) return;
  if (!await api.isDir(t.dir)) { t.term.write(`\r\n\x1b[31mThe folder ${t.dir} isn't there any more.\x1b[0m\r\n`); return; }
  if (t.running && t.ptyId) { t.endedByApp = true; api.pty.kill(t.ptyId); byPty.delete(t.ptyId); t.running = false; t.ptyId = null; }
  const id = resume && t.sessionId && await api.sessionExists(t.sessionId, t.dir) ? t.sessionId : null;
  t.term.reset();
  start(t, { agent: t.agent, dir: t.dir, prompt: t.prompt, runLabel: t.runLabel, resume: id });
}

/** Runs `fn` for a session's events. Rust can send output, or even the exit, before the page has
 *  the session's id; those wait until `register`. */
const onSession = (event, fn) => on(event, p => {
  if (byPty.has(p.id)) fn(p);
  else if (starting) early.set(p.id, [...(early.get(p.id) || []), () => fn(p)]);
});
function register(id, t) {
  byPty.set(id, t);
  const waiting = early.get(id) || []; early.delete(id);
  return () => waiting.forEach(run => run());
}
onSession('pty:data', ({ id, data }) => byPty.get(id)?.term.write(data));
onSession('pty:alert', ({ id, text }) => { const t = byPty.get(id); if (t) attention(t, text); });
onSession('pty:exit', ({ id, code }) => {
  const t = byPty.get(id); if (!t) return;
  byPty.delete(id);
  const byApp = t.endedByApp;
  Object.assign(t, { running: false, ptyId: null });
  saveTabs();
  // Claude ended on its own (exit, /exit) with a clean exit: close the tab, if that's the setting.
  if (!byApp && code === 0 && S.closeTabOnExit) { closeTab(t, { ask: false }); return; }
  if (!byApp) attention(t, code ? `The session ended with code ${code}.` : 'The session ended.', true);
  t.term?.write(`\r\n\x1b[2m[Session ended${code ? ` with code ${code}` : ''}. Press Enter to start it again, or close the tab.]\x1b[0m\r\n`);
  renderTabs();
});

// Reopens the sessions this window had when the app last quit, resuming each conversation.
async function restore(saved) {
  for (const s of saved) {
    if (!await api.isDir(s.dir)) continue;
    const agent = s.agent && typeof s.agent.name === 'string' ? s.agent : { id: '__plain__', cli: null, name: 'Claude', role: null };
    const t = { id: ++seq, view: 'picker' }; tabs.push(t);
    const resume = s.sessionId && await api.sessionExists(s.sessionId, s.dir) ? s.sessionId : null;
    active = active || t;
    await start(t, { agent, dir: s.dir, prompt: s.prompt, runLabel: s.runLabel, resume });
  }
  if (tabs.length) show(tabs[0]); else newTab();
}

// ---------- Settings ----------
function fillSettings() {
  const f = $('#sform');
  f.theme.innerHTML = Object.keys(INFO.themes).map(n => `<option>${esc(n)}</option>`).join('');
  for (const el of f.elements) if (el.name in S) { if (el.type === 'checkbox') el.checked = S[el.name]; else el.value = S[el.name]; }
}
$('#sform').addEventListener('change', async e => {
  const el = e.target; if (!el.name) return;
  const v = el.type === 'checkbox' ? el.checked : el.type === 'number' ? parseInt(el.value, 10) : el.value;
  await api.setSettings({ [el.name]: v });
});
$('#sform').addEventListener('submit', e => e.preventDefault());
on('settings:changed', s => {
  const optionsTurnedOn = s.useClaudeForRunOptions && !S.useClaudeForRunOptions;
  S = s; applyTheme(); fillSettings();
  for (const t of tabs) if (t.term) { Object.assign(t.term.options, termOptions()); fit(t); }
  if (optionsTurnedOn) { pick.loadedFor = null; pick.optionsFor = null; }
  renderTabs();
});
on('options:changed', async () => { if (active?.view === 'picker') { await refreshStatus(); renderAgents(); } });
const bumpFont = d => api.setSettings({ fontSize: d ? Math.max(8, Math.min(36, S.fontSize + d)) : DEFAULT_FONT_SIZE });

function openPanel(id) {
  const p = $(id), open = p.hidden;
  closePanels();
  p.hidden = !open;
  if (!p.hidden) { p.scrollTop = 0; p.querySelector('[data-close]').focus(); } else active?.term?.focus();
}

// ---------- Events ----------
$('#add').onclick = newTab;
$('#helpbtn').onclick = () => openPanel('#help');
$('#settingsbtn').onclick = () => openPanel('#settings');
for (const b of document.querySelectorAll('.panel [data-close]')) b.onclick = () => { closePanels(); if (active?.view === 'term') active.term.focus(); };
$('#help').addEventListener('click', e => {
  const a = e.target.closest('a'); if (!a) return;
  e.preventDefault();
  const href = a.getAttribute('href');
  if (href.startsWith('#')) $(href)?.scrollIntoView({ behavior: 'smooth' }); else api.openUrl(href);
});
$('#tabs').addEventListener('click', e => {
  const c = e.target.closest('[data-close]'); if (c) { closeTab(tabs.find(t => t.id == c.dataset.close)); return; }
  const t = tabs.find(x => x.id == e.target.closest('.tab')?.dataset.id); if (t) show(t);
});
$('#tabs').addEventListener('auxclick', e => { if (e.button === 1) closeTab(tabs.find(x => x.id == e.target.closest('.tab')?.dataset.id)); });
$('#q').addEventListener('input', e => { pick.query = e.target.value; renderAgents(); loadOptions(); });
$('#q').addEventListener('keydown', e => {
  if (e.key !== 'ArrowDown' && e.key !== 'ArrowUp') return;
  e.preventDefault();
  const ids = [...document.querySelectorAll('#agents .agent')].map(b => b.dataset.agent), i = ids.indexOf(pick.agent);
  selectAgent(ids[Math.max(0, Math.min(ids.length - 1, i + (e.key === 'ArrowDown' ? 1 : -1)))] ?? pick.agent);
});
$('#agents').addEventListener('click', e => { const b = e.target.closest('[data-agent]'); if (b) selectAgent(b.dataset.agent); });
$('#agents').addEventListener('dblclick', e => { if (e.target.closest('[data-agent]')) startFromPicker(); });
$('#opts').addEventListener('click', e => {
  const b = e.target.closest('[data-opt]'); if (!b) return;
  pick.choice = b.dataset.opt; pick.userPicked = true; renderOptions();
  if (!$('#inputbox').hidden) $('#optinput').focus(); else if (!$('#promptbox').hidden) $('#prompt').focus();
});
$('#opts').addEventListener('dblclick', e => { if (e.target.closest('[data-opt]') && $('#inputbox').hidden) startFromPicker(); });
$('#optrefresh').onclick = () => loadOptions(true);
$('#dir').addEventListener('change', e => setDir(expand(e.target.value.trim()) || HOME));
$('#browse').onclick = async () => { const d = await api.chooseFolder(pick.dir); if (d) setDir(d); };
$('#recent').addEventListener('click', e => { const b = e.target.closest('[data-dir]'); if (b) setDir(b.dataset.dir); });
$('#start').onclick = startFromPicker;
$('#picker').addEventListener('keydown', e => {
  if (e.key === 'Enter' && ((IS_MAC ? e.metaKey : e.ctrlKey) || e.target.id === 'q' || e.target.id === 'optinput')) { e.preventDefault(); startFromPicker(); }
});
document.addEventListener('keydown', e => { if (e.key === 'Escape' && (!$('#help').hidden || !$('#settings').hidden)) { closePanels(); active?.term?.focus(); } });

// Files dropped on a session type their paths, as in Terminal.
T.webview.getCurrentWebview().onDragDropEvent(e => {
  const t = active, p = e.payload;
  if (!t?.el || t.view !== 'term') return;
  if (p.type === 'over' || p.type === 'enter') t.el.classList.add('drop');
  else t.el.classList.remove('drop');
  if (p.type === 'drop') {
    if (p.paths?.length && t.running) api.pty.write(t.ptyId, p.paths.map(quotePath).join(' ') + ' ');
    t.term.focus();
  }
});

on('window:focus', () => { if (active?.attention) { active.attention = false; renderTabs(); } });
on('menu', action => ({
  newTab, closeTab: () => closeTab(active), restart: () => restart(active), nextTab: () => cycle(1), prevTab: () => cycle(-1),
  settings: () => openPanel('#settings'), help: () => openPanel('#help'),
  fontBigger: () => bumpFont(1), fontSmaller: () => bumpFont(-1), fontReset: () => bumpFont(0),
  copy: () => runEdit('copy'), paste: () => runEdit('paste'), selectAll: () => runEdit('selectAll'), clear: () => runEdit('clear'),
}[action]?.()));

function fillHelp() {
  const os = IS_WIN ? 'win' : IS_MAC ? 'mac' : 'linux';
  const mod = IS_MAC ? '⌘' : 'Ctrl';
  for (const el of document.querySelectorAll('[data-os]')) el.hidden = !(el.dataset.os === os || (el.dataset.os === 'other' && !IS_WIN));
  for (const el of document.querySelectorAll('[data-key=mod]')) el.textContent = mod;
  for (const el of document.querySelectorAll('code[data-home]')) el.textContent = IS_WIN ? el.textContent.replace('~', '%USERPROFILE%').replace(/\//g, '\\') : el.textContent;
  const keys = IS_MAC
    ? [['⌘T / ⌘W', 'New tab / close tab (closing the last tab closes the window)'], ['⌘N', 'New window'], ['⌘R', 'Restart the session'], ['⌘⇧W', 'Hide Agent CLI; sessions keep running'],
       ['⌘⇧] / ⌘⇧[', 'Next tab / previous tab'], ['⌘C / ⌘V', 'Copy / paste'], ['⌘K', 'Clear the screen'], ['⌘= / ⌘- / ⌘0', 'Bigger / smaller / default text size'], ['⌘,', 'Settings'], ['⌘?', 'This help']]
    : [['Ctrl+Shift+T / Ctrl+Shift+W', 'New tab / close tab (closing the last tab closes the window)'], ['Ctrl+Shift+N', 'New window'], ['Ctrl+Shift+R', 'Restart the session'], ['Ctrl+Tab / Ctrl+Shift+Tab', 'Next tab / previous tab'],
       ['Ctrl+C', 'Copy the selected text; with nothing selected it interrupts, as usual'], ['Ctrl+V or Ctrl+Shift+V', 'Paste'], ['Right-click', 'Copy, paste, select all, clear'],
       ['Ctrl+= / Ctrl+- / Ctrl+0', 'Bigger / smaller / default text size'], ['Ctrl+,', 'Settings'], ['F1', 'This help']];
  $('#keys').innerHTML = keys.map(([k, d]) => `<dt>${k.split(' / ').map(x => `<kbd>${esc(x)}</kbd>`).join(' / ')}</dt><dd>${esc(d)}</dd>`).join('');
  $('#starthint').innerHTML = `or press <kbd>${mod}</kbd>+<kbd>Enter</kbd>`;
}

// ---------- Start ----------
(async () => {
  INFO = await api.info();
  S = INFO.settings; HOME = INFO.home; IS_WIN = INFO.platform === 'windows'; IS_MAC = INFO.platform === 'macos';
  applyTheme(); fillSettings(); fillHelp();
  const alpha = /-(alpha|beta)/.test(INFO.version);
  $('#stage').hidden = !alpha; $('#alphanote').hidden = !alpha;
  await restore(await api.boot());
  if (await invoke('self_test')) selfTest();
})();

// Debug builds only (AGENTCLI_SELFTEST=1): start a plain session, check its output, close the tab.
async function selfTest() {
  const wait = ms => new Promise(r => setTimeout(r, ms));
  log(`selftest: ${agents.length} agents, picker ${$('#picker').hidden ? 'hidden' : 'shown'}`);
  pick.agent = '__plain__'; pick.choice = JUST_OPEN; $('#dir').value = HOME;
  await startFromPicker();
  const t = active;
  await wait(8000);
  const text = [...Array(t.term.buffer.active.length).keys()].map(i => t.term.buffer.active.getLine(i)?.translateToString(true) || '').join('\n').trim();
  log(`selftest: running=${t.running} pty=${t.ptyId} session=${t.sessionId} label="${label(t)}"`);
  log(`selftest: screen starts: ${JSON.stringify(text.slice(0, 300))}`);
  api.pty.write(t.ptyId, '/exit\r');
  await wait(4000);
  log(`selftest: after /exit tabs=${tabs.length} running=${t.running}`);
  newTab();
  log(`selftest: tabs=${tabs.length}; closing the new tab`);
  await closeTab(active);
  log(`selftest: tabs=${tabs.length}; closing the last tab, which closes the window`);
  await closeTab(active);
}
}
