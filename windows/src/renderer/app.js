'use strict';
{
const api = window.agentcli;
const $ = s => document.querySelector(s);
const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const plain = s => String(s ?? '').replace(/[\u0000-\u001f\u007f-\u009f]/g, ' ').trim().slice(0, 200);

let INFO, S, HOME, IS_WIN, IS_MAC, SEP;
let tabs = [], active = null, seq = 0, agents = [];
const byPty = new Map();
const pick = { agent: '__plain__', dir: '', query: '', loadedFor: null };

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
    fontFamily: `"${S.fontFamily}", "Courier Prime Code", "Cascadia Mono", Consolas, Menlo, monospace`,
    fontSize: S.fontSize, cursorStyle: S.cursorStyle, cursorBlink: S.cursorBlink, scrollback: S.scrollback,
    theme: { background: t.background, foreground: t.foreground, cursor: t.cursor, cursorAccent: t.background, selectionBackground: t.selection },
  };
}

// ---------- Tabs ----------
const agentLabel = a => (a.role ? `${a.name} (${a.role})` : a.name);
function label(t) {
  if (t.view === 'picker') return 'New Tab';
  const base = S.showCLITitle && t.cliTitle ? t.cliTitle : `${agentLabel(t.agent)} — ${baseName(t.dir)}`;
  return t.running ? base : `${base} (ended)`;
}

function renderTabs() {
  $('#tabs').innerHTML = tabs.map(t => `<div class="tab${t === active ? ' on' : ''}" role="tab" data-id="${t.id}" aria-selected="${t === active}" title="${esc(t.view === 'term' ? `${agentLabel(t.agent)} — ${t.dir}` : 'New Tab')}">
    ${t.attention ? '<i class="dot" aria-label="Needs attention"></i>' : ''}<span class="label">${esc(label(t))}</span>
    <button class="x${t.ask ? ' ask' : ''}" data-close="${t.id}" aria-label="Close tab">${t.ask ? 'End session?' : '×'}</button></div>`).join('');
  api.setAttention(tabs.filter(t => t.attention).length);
  const app = /-alpha/.test(INFO.version) ? 'Agent CLI (Alpha)' : 'Agent CLI';
  document.title = active?.view === 'term' ? `${label(active)} — ${app}` : app;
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

function closeTab(t) {
  if (!t) return;
  if (t.running && !t.ask) {
    t.ask = true; renderTabs();
    setTimeout(() => { t.ask = false; renderTabs(); }, 3000);
    return;
  }
  if (t.ptyId) api.pty.kill(t.ptyId);
  t.term?.dispose(); t.el?.remove(); t.ro?.disconnect();
  const i = tabs.indexOf(t);
  tabs.splice(i, 1);
  saveTabs();
  if (!tabs.length) { api.closeWindow(); return; }   // last tab: close the window, as on the Mac
  if (active === t) show(tabs[Math.min(i, tabs.length - 1)]);
  else renderTabs();
}

function cycle(step) { if (tabs.length > 1) show(tabs[(tabs.indexOf(active) + step + tabs.length) % tabs.length]); }

function saveTabs() {
  api.setState({ tabs: tabs.filter(t => t.view === 'term').map(t => ({ dir: t.dir, agentId: t.agent.id, agent: { id: t.agent.id, cli: t.agent.cli, name: t.agent.name, role: t.agent.role }, sessionId: t.sessionId || null })) });
}

// ---------- Picker ----------
async function openPicker() {
  $('#perr').textContent = '';
  if (!pick.dir) pick.dir = INFO.state.lastDir || HOME;
  if (!agents.length || pick.agent === '__plain__') pick.agent = INFO.state.lastAgent || '__plain__';
  $('#dir').value = tidy(pick.dir); $('#q').value = pick.query;
  renderRecent();
  await refreshAgents();
  $('#q').focus();
}

async function refreshAgents() {
  const dir = pick.dir;
  if (pick.loadedFor !== dir) { agents = await api.loadAgents(dir); pick.loadedFor = dir; }
  renderAgents();
}

function renderAgents() {
  const q = pick.query.toLowerCase();
  const shown = agents.filter(a => !q || [a.name, a.role, a.id, a.summary, a.src].join(' ').toLowerCase().includes(q));
  if (!shown.some(a => a.id === pick.agent)) pick.agent = shown[0]?.id ?? '__plain__';
  $('#agents').innerHTML = shown.map(a => `<button class="agent${a.id === pick.agent ? ' on' : ''}" role="option" aria-selected="${a.id === pick.agent}" data-agent="${esc(a.id)}">
    <span><b>${esc(a.name)}</b>${a.role ? ` <i>(${esc(a.role)})</i>` : ''}</span>${a.src ? `<span class="badge">${esc(a.src)}</span>` : '<span></span>'}
    <small>${esc(a.summary)}</small></button>`).join('') || '<p class="note">No agents match.</p>';
  $('#agents .on')?.scrollIntoView({ block: 'nearest' });
}

function renderRecent() {
  const r = INFO.state.recentDirs || [];
  $('#recent').innerHTML = [HOME, ...r.filter(d => d !== HOME)].slice(0, 5)
    .map(d => `<button class="chip" data-dir="${esc(d)}" title="${esc(d)}">${esc(d === HOME ? 'Home' : tidy(d))}</button>`).join('');
}

function setDir(d) { pick.dir = d; $('#dir').value = tidy(d); $('#perr').textContent = ''; refreshAgents(); }

async function startFromPicker() {
  const dir = expand($('#dir').value.trim()) || HOME;
  if (!await api.isDir(dir)) { $('#perr').textContent = `There's no folder at ${dir}.`; return; }
  pick.dir = dir;
  const agent = agents.find(a => a.id === pick.agent) || agents[0];
  const uses = { ...(INFO.state.uses || {}) }; uses[agent.id] = (uses[agent.id] || 0) + 1;
  const recentDirs = [dir, ...(INFO.state.recentDirs || []).filter(d => d !== dir)].slice(0, 4);
  Object.assign(INFO.state, { uses, recentDirs, lastDir: dir, lastAgent: agent.id });
  api.setState({ uses, recentDirs, lastDir: dir, lastAgent: agent.id });
  const prompt = $('#prompt').value.trim(); $('#prompt').value = '';
  start(active, { agent, dir, prompt });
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

function attention(t, text) {
  if (t === active && document.hasFocus()) return;
  t.attention = true; renderTabs();
  if (text) api.notify(t.id, label(t), text);
}

async function copySelection(t) {
  const s = t.term.getSelection();
  if (s) api.writeClipboard(s);
  return !!s;
}
async function paste(t) { const text = await api.readClipboard(); if (text) t.term.paste(text); }

function buildTerminal(t) {
  t.el = document.createElement('div'); t.el.className = 'view term'; $('#main').append(t.el);
  const term = new Terminal({ ...termOptions(), allowProposedApi: true, macOptionIsMeta: true, rightClickSelectsWord: false });
  const fitter = new FitAddon.FitAddon();
  term.loadAddon(fitter);
  term.loadAddon(new WebLinksAddon.WebLinksAddon((_e, uri) => api.openUrl(uri)));
  term.open(t.el);
  Object.assign(t, { term, fitter });

  term.onData(d => { if (t.running && t.ptyId) api.pty.write(t.ptyId, d); });
  term.onKey(({ domEvent }) => { if (!t.running && !t.starting && domEvent.key === 'Enter') restart(t); });
  term.onTitleChange(s => { t.cliTitle = plain(s); renderTabs(); });
  term.onBell(() => attention(t, ''));
  term.onSelectionChange(() => { if (S.copyOnSelect && term.hasSelection()) api.writeClipboard(term.getSelection()); });
  // OSC 9 is the "needs your input" alert Claude Code sends when asked for iTerm2-style notifications.
  term.parser.registerOscHandler(9, data => { if (!/^\d;/.test(data)) attention(t, plain(data)); return true; });

  // On Windows and Linux, Ctrl+C copies when text is selected (and interrupts otherwise), and
  // Ctrl+V pastes, as in Windows Terminal. On macOS the Edit menu's Cmd+C and Cmd+V do this.
  term.attachCustomKeyEventHandler(e => {
    if (IS_MAC || e.type !== 'keydown') return true;
    const k = e.key.toLowerCase();
    if (e.ctrlKey && !e.altKey && k === 'c' && (e.shiftKey || term.hasSelection())) { copySelection(t); term.clearSelection(); e.preventDefault(); return false; }
    if (e.ctrlKey && !e.altKey && !e.shiftKey && k === 'v') return false;   // the browser's own paste event does it
    return true;
  });
  t.el.addEventListener('contextmenu', async e => {
    e.preventDefault();
    const action = await api.contextMenu(term.hasSelection());
    if (action) runEdit(action, t);
  });
  t.el.addEventListener('dragover', e => { e.preventDefault(); t.el.classList.add('drop'); });
  t.el.addEventListener('dragleave', () => t.el.classList.remove('drop'));
  t.el.addEventListener('drop', e => {
    e.preventDefault(); t.el.classList.remove('drop');
    const paths = [...e.dataTransfer.files].map(f => api.pathForFile(f)).filter(Boolean);
    if (paths.length && t.running) api.pty.write(t.ptyId, paths.map(quotePath).join(' ') + ' ');
    term.focus();
  });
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

async function start(t, { agent, dir, prompt, resume }) {
  Object.assign(t, { view: 'term', agent, dir, started: true, running: false, starting: true, cliTitle: '' });
  $('#picker').hidden = true;
  if (!t.term) buildTerminal(t);
  if (t === active) show(t); else renderTabs();
  await document.fonts.load(`${S.fontSize}px "${S.fontFamily}"`).catch(() => {});
  fit(t);
  const r = await api.pty.start({ agent: agent.cli, dir, prompt, resume, cols: t.term.cols, rows: t.term.rows });
  t.starting = false;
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
  byPty.set(r.id, t);
  saveTabs();
  renderTabs();
}

async function restart(t) {
  if (!await api.isDir(t.dir)) { t.term.write(`\r\n\x1b[31mThe folder ${t.dir} isn't there any more.\x1b[0m\r\n`); return; }
  const resume = t.sessionId && await api.sessionExists(t.sessionId, t.dir) ? t.sessionId : null;
  t.term.reset();
  start(t, { agent: t.agent, dir: t.dir, resume });
}

api.pty.onData((id, data) => byPty.get(id)?.term.write(data));
api.pty.onExit((id, code) => {
  const t = byPty.get(id); if (!t) return;
  byPty.delete(id);
  Object.assign(t, { running: false, ask: false, ptyId: null });
  t.term?.write(`\r\n\x1b[2m[Session ended${code ? ` with code ${code}` : ''}. Press Enter to start it again, or close the tab.]\x1b[0m\r\n`);
  renderTabs();
});

// Reopens the sessions that were open when the app last quit, resuming each conversation.
async function restore() {
  const saved = INFO.state.tabs || [];
  for (const s of saved) {
    if (!await api.isDir(s.dir)) continue;
    const agent = s.agent && typeof s.agent.name === 'string' ? s.agent : { id: '__plain__', cli: null, name: 'Claude', role: null };
    const t = { id: ++seq, view: 'picker' }; tabs.push(t);
    const resume = s.sessionId && await api.sessionExists(s.sessionId, s.dir) ? s.sessionId : null;
    active = active || t;
    await start(t, { agent, dir: s.dir, resume });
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
api.onSettings(s => {
  S = s; applyTheme(); fillSettings();
  for (const t of tabs) if (t.term) { Object.assign(t.term.options, termOptions()); fit(t); }
  renderTabs();
});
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
for (const b of document.querySelectorAll('[data-close]')) b.onclick = () => { closePanels(); if (active?.view === 'term') active.term.focus(); };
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
$('#q').addEventListener('input', e => { pick.query = e.target.value; renderAgents(); });
$('#q').addEventListener('keydown', e => {
  if (e.key !== 'ArrowDown' && e.key !== 'ArrowUp') return;
  e.preventDefault();
  const ids = [...document.querySelectorAll('#agents .agent')].map(b => b.dataset.agent), i = ids.indexOf(pick.agent);
  pick.agent = ids[Math.max(0, Math.min(ids.length - 1, i + (e.key === 'ArrowDown' ? 1 : -1)))] ?? pick.agent;
  renderAgents();
});
$('#agents').addEventListener('click', e => { const b = e.target.closest('[data-agent]'); if (b) { pick.agent = b.dataset.agent; renderAgents(); } });
$('#agents').addEventListener('dblclick', e => { if (e.target.closest('[data-agent]')) startFromPicker(); });
$('#dir').addEventListener('change', e => setDir(expand(e.target.value.trim()) || HOME));
$('#browse').onclick = async () => { const d = await api.chooseFolder(pick.dir); if (d) setDir(d); };
$('#recent').addEventListener('click', e => { const b = e.target.closest('[data-dir]'); if (b) setDir(b.dataset.dir); });
$('#start').onclick = startFromPicker;
$('#picker').addEventListener('keydown', e => {
  if (e.key === 'Enter' && ((IS_MAC ? e.metaKey : e.ctrlKey) || e.target.id === 'q')) { e.preventDefault(); startFromPicker(); }
});
document.addEventListener('keydown', e => { if (e.key === 'Escape' && (!$('#help').hidden || !$('#settings').hidden)) { closePanels(); active?.term?.focus(); } });
api.onWindowFocus(() => { if (active?.attention) { active.attention = false; renderTabs(); } });
api.onFocusTab(id => { const t = tabs.find(x => x.id === id); if (t) show(t); });
api.onMenu(action => ({
  newTab, closeTab: () => closeTab(active), nextTab: () => cycle(1), prevTab: () => cycle(-1),
  settings: () => openPanel('#settings'), help: () => openPanel('#help'),
  fontBigger: () => bumpFont(1), fontSmaller: () => bumpFont(-1), fontReset: () => bumpFont(0),
  copy: () => runEdit('copy'), paste: () => runEdit('paste'), selectAll: () => runEdit('selectAll'), clear: () => runEdit('clear'),
}[action]?.()));

function fillHelp() {
  const mod = IS_MAC ? '⌘' : 'Ctrl';
  for (const el of document.querySelectorAll('[data-os]')) el.hidden = (el.dataset.os === 'win') !== IS_WIN;
  for (const el of document.querySelectorAll('[data-key=mod]')) el.textContent = mod;
  for (const el of document.querySelectorAll('code[data-home]')) el.textContent = IS_WIN ? el.textContent.replace('~', '%USERPROFILE%').replace(/\//g, '\\') : el.textContent;
  const keys = IS_MAC
    ? [['⌘T / ⌘W', 'New tab / close tab (closing the last tab closes the window)'], ['Ctrl+Tab / Ctrl+Shift+Tab', 'Next tab / previous tab'], ['⌘C / ⌘V', 'Copy / paste'], ['⌘= / ⌘- / ⌘0', 'Bigger / smaller / default text size'], ['⌘,', 'Settings'], ['⌘?', 'This help']]
    : [['Ctrl+Shift+T / Ctrl+Shift+W', 'New tab / close tab (closing the last tab closes the window)'], ['Ctrl+Tab / Ctrl+Shift+Tab', 'Next tab / previous tab'],
       ['Ctrl+C', 'Copy the selected text; with nothing selected it interrupts, as usual'], ['Ctrl+V or Ctrl+Shift+V', 'Paste'], ['Right-click', 'Copy, paste, select all, clear'],
       ['Ctrl+= / Ctrl+- / Ctrl+0', 'Bigger / smaller / default text size'], ['Ctrl+,', 'Settings'], ['F1', 'This help']];
  $('#keys').innerHTML = keys.map(([k, d]) => `<dt>${k.split(' / ').map(x => `<kbd>${esc(x)}</kbd>`).join(' / ')}</dt><dd>${esc(d)}</dd>`).join('');
  $('#starthint').innerHTML = `or press <kbd>${mod}</kbd>+<kbd>Enter</kbd>`;
}

// ---------- Start ----------
(async () => {
  INFO = await api.info();
  S = INFO.settings; HOME = INFO.home; IS_WIN = INFO.platform === 'win32'; IS_MAC = INFO.platform === 'darwin';
  applyTheme(); fillSettings(); fillHelp();
  const alpha = /-alpha/.test(INFO.version);
  $('#stage').hidden = !alpha; $('#alphanote').hidden = !alpha;
  await restore();
})();
}
