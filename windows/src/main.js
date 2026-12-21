'use strict';
const { app, BrowserWindow, ipcMain, Menu, dialog, Notification, shell, clipboard, nativeTheme, screen } = require('electron');
const fs = require('fs');
const fsp = require('fs/promises');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const pty = require('node-pty');
const { Store, THEMES } = require('./store');
const { loadAgents } = require('./agents');
const { claudeArgs, launchSpec, childEnv, projectFolderName } = require('./command');

const isMac = process.platform === 'darwin';
const isWin = process.platform === 'win32';
const HOME = os.homedir();
const SUPPORT_URL = 'https://orangemac.com/AgentCLI-Support.html';
const isPrerelease = () => /-(alpha|beta)/.test(app.getVersion());

// For testing: a separate settings folder.
if (process.env.AGENTCLI_USER_DATA) app.setPath('userData', process.env.AGENTCLI_USER_DATA);
if (!app.requestSingleInstanceLock()) { app.quit(); }
if (isWin) app.setAppUserModelId('com.orangemac.agentcli');   // needed for Windows notifications

let win = null;
let store = null;
let quitConfirmed = false;
const ptys = new Map();
let nextPtyId = 1;
const notifications = new Set();   // kept so Windows doesn't drop them before they're clicked

const send = (...a) => { if (win && !win.isDestroyed()) win.webContents.send(...a); };
const plain = s => String(s ?? '').replace(/[\u0000-\u001f\u007f-\u009f]/g, ' ').trim().slice(0, 200);
const isDir = async p => { try { return (await fsp.stat(p)).isDirectory(); } catch { return false; } };
const fromSender = e => win && e.sender === win.webContents;

// ---------- Window ----------
function applyTheme() {
  const t = THEMES[store.settings.theme] || THEMES.Midnight;
  nativeTheme.themeSource = t.dark ? 'dark' : 'light';
  if (win) win.setBackgroundColor(t.background);
}

function visibleBounds(b) {
  if (!b) return null;
  const area = screen.getDisplayMatching(b).workArea;
  const overlaps = b.x < area.x + area.width && b.x + b.width > area.x && b.y < area.y + area.height && b.y + b.height > area.y;
  return overlaps ? b : null;
}

function createWindow() {
  const b = visibleBounds(store.state.bounds) || { width: 1100, height: 720 };
  win = new BrowserWindow({
    ...b, minWidth: 640, minHeight: 420, show: false, title: 'Agent CLI',
    backgroundColor: (THEMES[store.settings.theme] || THEMES.Midnight).background,
    icon: isMac ? undefined : path.join(__dirname, '..', 'resources', 'icon.png'),
    webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: true, nodeIntegration: false, sandbox: true, spellcheck: false },
  });
  if (store.state.maximized) win.maximize();
  applyTheme();
  win.loadFile(path.join(__dirname, 'renderer', 'index.html'));
  win.once('ready-to-show', () => win.show());

  // The page never navigates or opens windows; links open in the browser.
  win.webContents.setWindowOpenHandler(({ url }) => { openExternal(url); return { action: 'deny' }; });
  win.webContents.on('will-navigate', e => e.preventDefault());

  win.on('focus', () => { win.flashFrame(false); send('window:focus'); });
  win.on('close', e => {
    const running = ptys.size;
    if (running && store.settings.confirmQuit && !quitConfirmed) {
      const choice = dialog.showMessageBoxSync(win, {
        type: 'question', buttons: ['Quit', 'Cancel'], defaultId: 0, cancelId: 1,
        message: 'Quit Agent CLI?',
        detail: `${running} session${running === 1 ? ' is' : 's are'} running. ${running === 1 ? 'It stops' : 'They stop'} now and ${running === 1 ? 'reopens' : 'reopen'} the next time you start Agent CLI. You can turn this question off in Settings.`,
      });
      if (choice === 1) { e.preventDefault(); return; }
    }
    quitConfirmed = true;
    store.setState({ maximized: win.isMaximized(), bounds: win.getNormalBounds() });
  });
  win.on('closed', () => {
    for (const p of ptys.values()) { try { p.kill(); } catch {} }
    ptys.clear();
    win = null;
  });
}

function openExternal(url) {
  if (/^(https?:\/\/|mailto:)/i.test(String(url))) shell.openExternal(url).catch(() => {});
}

// ---------- Menu ----------
function buildMenu() {
  const cmd = action => () => send('menu', action);
  // On Windows and Linux, Ctrl+T, Ctrl+W, Ctrl+C and Ctrl+V belong to the terminal, so tab and
  // clipboard shortcuts add Shift, as Windows Terminal does.
  const k = (mac, other) => (isMac ? mac : other);
  const template = [
    ...(isMac ? [{ label: 'Agent CLI', submenu: [
      { role: 'about' }, { type: 'separator' },
      { label: 'Settings…', accelerator: 'Cmd+,', click: cmd('settings') },
      { type: 'separator' }, { role: 'hide' }, { role: 'hideOthers' }, { role: 'unhide' }, { type: 'separator' }, { role: 'quit' },
    ] }] : []),
    { label: isMac ? 'Shell' : 'File', submenu: [
      { label: 'New Tab', accelerator: k('Cmd+T', 'Ctrl+Shift+T'), click: cmd('newTab') },
      { label: 'Close Tab', accelerator: k('Cmd+W', 'Ctrl+Shift+W'), click: cmd('closeTab') },
      ...(isMac ? [] : [{ type: 'separator' }, { label: 'Settings…', accelerator: 'Ctrl+,', click: cmd('settings') }, { type: 'separator' }, { role: 'quit', label: 'Exit' }]),
    ] },
    { label: 'Edit', submenu: isMac
      ? [{ role: 'undo' }, { role: 'redo' }, { type: 'separator' }, { role: 'cut' }, { role: 'copy' }, { role: 'paste' }, { role: 'selectAll' }]
      : [{ label: 'Copy', accelerator: 'Ctrl+Shift+C', click: cmd('copy') }, { label: 'Paste', accelerator: 'Ctrl+Shift+V', click: cmd('paste') },
         { label: 'Select All', accelerator: 'Ctrl+Shift+A', click: cmd('selectAll') }, { type: 'separator' }, { label: 'Clear Screen', click: cmd('clear') }] },
    { label: 'View', submenu: [
      { label: 'Bigger Text', accelerator: 'CmdOrCtrl+=', click: cmd('fontBigger') },
      { label: 'Smaller Text', accelerator: 'CmdOrCtrl+-', click: cmd('fontSmaller') },
      { label: 'Default Text Size', accelerator: 'CmdOrCtrl+0', click: cmd('fontReset') },
      { type: 'separator' }, { role: 'togglefullscreen' },
      ...(app.isPackaged ? [] : [{ role: 'toggleDevTools' }]),
    ] },
    { label: 'Window', submenu: [
      { label: 'Next Tab', accelerator: 'Ctrl+Tab', click: cmd('nextTab') },
      { label: 'Previous Tab', accelerator: 'Ctrl+Shift+Tab', click: cmd('prevTab') },
      { type: 'separator' }, { role: 'minimize' }, ...(isMac ? [{ role: 'zoom' }] : []),
    ] },
    { role: 'help', submenu: [
      { label: 'Agent CLI Help', accelerator: isMac ? 'Cmd+?' : 'F1', click: cmd('help') },
      { label: 'Support Website', click: () => openExternal(SUPPORT_URL) },
      ...(isMac ? [] : [{ type: 'separator' }, { label: 'About Agent CLI', click: showAbout }]),
    ] },
  ];
  Menu.setApplicationMenu(Menu.buildFromTemplate(template));
}

function showAbout() {
  dialog.showMessageBox(win, {
    type: 'info', title: 'About Agent CLI', message: `Agent CLI ${app.getVersion()}`,
    detail: (isPrerelease() ? 'This is an alpha version: an early test release that may have bugs. Please report problems to support@orangemac.com.\n\n' : '') +
      `An app by OrangeMac. Help and support: ${SUPPORT_URL}\n\n` +
      'Terminal by xterm.js (MIT License) and node-pty (MIT License). Built with Electron (MIT License).\n' +
      'Courier Prime Code © 2015 Quote-Unquote Apps, licensed under the SIL Open Font License 1.1.',
  });
}

// ---------- Claude ----------
let channelCache = null;
/** True unless ~/.claude.json or ~/.claude/settings.json picks a notification channel other than "auto". */
async function usesDefaultNotificationChannel() {
  const files = [path.join(HOME, '.claude.json'), path.join(HOME, '.claude', 'settings.json')];
  const stamps = await Promise.all(files.map(f => fsp.stat(f).then(s => `${s.mtimeMs}:${s.size}`, () => '-')));
  const stamp = stamps.join('|');
  if (channelCache?.stamp === stamp) return channelCache.value;
  let value = true;
  for (const f of files) {
    try { const c = JSON.parse(await fsp.readFile(f, 'utf8')).preferredNotifChannel; if (c && c !== 'auto') value = false; } catch {}
  }
  channelCache = { stamp, value };
  return value;
}

/** A settings file asking Claude Code for OSC 9 alerts, which this app turns into notifications.
 *  A file path, rather than JSON text, so the argument needs no quotes on any platform. */
function notifySettingsFile() {
  const f = path.join(app.getPath('userData'), 'claude-notify-settings.json');
  try { if (!fs.existsSync(f)) fs.writeFileSync(f, JSON.stringify({ preferredNotifChannel: 'iterm2' })); return f; } catch { return null; }
}

async function conversationExists(id, dir) {
  if (!/^[0-9a-f-]{36}$/i.test(id)) return false;
  const root = path.join(HOME, '.claude', 'projects');
  const has = async d => { try { return (await fsp.stat(path.join(root, d, id + '.jsonl'))).isFile(); } catch { return false; } };
  if (await has(projectFolderName(dir))) return true;
  try { for (const d of await fsp.readdir(root)) if (await has(d)) return true; } catch {}
  return false;
}

// ---------- IPC ----------
function registerIpc() {
  ipcMain.handle('app:info', e => fromSender(e) && ({
    home: HOME, platform: process.platform, version: app.getVersion(),
    settings: store.settings, state: store.state, themes: THEMES,
  }));
  ipcMain.handle('settings:set', (e, patch) => {
    if (!fromSender(e)) return null;
    const s = store.setSettings(patch);
    applyTheme();
    send('settings:changed', s);
    return s;
  });
  ipcMain.on('state:set', (e, patch) => { if (fromSender(e)) store.setState(patch); });
  ipcMain.handle('agents:load', async (e, project) => {
    if (!fromSender(e)) return [];
    const p = typeof project === 'string' && await isDir(project) ? project : null;
    return loadAgents({ home: HOME, project: p, uses: store.state.uses || {} });
  });
  ipcMain.handle('fs:isDir', (e, p) => fromSender(e) && typeof p === 'string' && isDir(p));
  ipcMain.handle('session:exists', (e, id, dir) => fromSender(e) && typeof id === 'string' && typeof dir === 'string' && conversationExists(id, dir));
  ipcMain.handle('dialog:folder', async (e, start) => {
    if (!fromSender(e)) return null;
    const r = await dialog.showOpenDialog(win, { title: 'Choose a folder', properties: ['openDirectory', 'createDirectory'], defaultPath: typeof start === 'string' ? start : HOME });
    return r.canceled ? null : r.filePaths[0];
  });
  ipcMain.handle('clipboard:read', e => (fromSender(e) ? clipboard.readText() : ''));
  ipcMain.on('clipboard:write', (e, text) => { if (fromSender(e) && typeof text === 'string' && text.length < 10_000_000) clipboard.writeText(text); });
  ipcMain.on('open-url', (e, url) => { if (fromSender(e)) openExternal(url); });
  // The last tab was closed (its session, if any, was already confirmed and ended).
  ipcMain.on('window:close', e => { if (fromSender(e)) { quitConfirmed = true; win.close(); } });
  ipcMain.handle('context-menu', (e, hasSelection) => new Promise(resolve => {
    if (!fromSender(e)) return resolve(null);
    const pick = a => () => resolve(a);
    Menu.buildFromTemplate([
      { label: 'Copy', enabled: !!hasSelection, click: pick('copy') },
      { label: 'Paste', click: pick('paste') },
      { type: 'separator' },
      { label: 'Select All', click: pick('selectAll') },
      { label: 'Clear Screen', click: pick('clear') },
    ]).popup({ window: win, callback: () => setTimeout(() => resolve(null), 0) });
  }));

  ipcMain.on('notify', (e, tabId, title, body) => {
    if (!fromSender(e)) return;
    if (!win.isFocused()) win.flashFrame(true);
    if (!store.settings.notifyWhenNeeded || !Notification.isSupported()) return;
    const n = new Notification({ title: plain(title) || 'Agent CLI', body: plain(body) });
    notifications.add(n);
    const done = () => notifications.delete(n);
    n.on('click', () => { done(); if (!win) return; if (win.isMinimized()) win.restore(); win.show(); win.focus(); send('tab:focus', tabId); });
    n.on('close', done);
    n.show();
  });
  ipcMain.on('attention', (e, count) => {
    if (!fromSender(e) || !Number.isInteger(count)) return;
    if (isMac) app.dock.setBadge(count ? String(count) : '');
    else if (!isWin) app.setBadgeCount(count);
    if (!count) win.flashFrame(false);
  });

  // Terminals
  ipcMain.handle('pty:start', async (e, o) => {
    if (!fromSender(e) || !o || typeof o.dir !== 'string') return { error: 'bad-request' };
    if (!await isDir(o.dir)) return { error: 'no-folder' };
    const agent = typeof o.agent === 'string' && /^[\w.:@-]{1,200}$/.test(o.agent) ? o.agent : null;
    const resume = typeof o.resume === 'string' && /^[0-9a-f-]{36}$/i.test(o.resume) ? o.resume : null;
    const prompt = typeof o.prompt === 'string' ? o.prompt.slice(0, 20000) : '';
    const cols = Math.max(2, Math.min(500, o.cols | 0 || 80)), rows = Math.max(1, Math.min(300, o.rows | 0 || 24));
    const s = store.settings;
    const notify = s.notifyWhenNeeded && await usesDefaultNotificationChannel() ? notifySettingsFile() : null;
    const { args, sessionId } = claudeArgs({ agent, prompt, resume, newSessionId: crypto.randomUUID(), extraArguments: s.extraArguments, home: HOME, notifySettingsFile: notify });
    const env = childEnv(process.env, process.platform);
    const spec = launchSpec({ platform: process.platform, env, claudeArgv: args });
    if (spec.error) return { error: spec.error };
    let p;
    try {
      p = pty.spawn(spec.file, spec.args, { name: 'xterm-256color', cols, rows, cwd: o.dir, env });
    } catch (err) { return { error: 'spawn', message: plain(err.message) }; }
    const id = nextPtyId++;
    ptys.set(id, p);
    p.onData(d => send('pty:data', id, d));
    p.onExit(({ exitCode }) => { ptys.delete(id); send('pty:exit', id, exitCode); });
    return { id, sessionId, program: spec.program };
  });
  ipcMain.on('pty:write', (e, id, data) => { if (fromSender(e) && typeof data === 'string') ptys.get(id)?.write(data); });
  ipcMain.on('pty:resize', (e, id, cols, rows) => {
    const p = fromSender(e) && ptys.get(id);
    if (p && Number.isInteger(cols) && Number.isInteger(rows)) { try { p.resize(Math.max(2, Math.min(500, cols)), Math.max(1, Math.min(300, rows))); } catch {} }
  });
  ipcMain.on('pty:kill', (e, id) => { const p = fromSender(e) && ptys.get(id); if (p) { try { p.kill(); } catch {} } });
  ipcMain.handle('pty:running', e => (fromSender(e) ? ptys.size : 0));
}

// ---------- App ----------
app.on('second-instance', () => {
  if (!win) return;
  if (win.isMinimized()) win.restore();
  win.focus();
  send('menu', 'newTab');
});

app.whenReady().then(() => {
  store = new Store(app.getPath('userData'));
  registerIpc();
  buildMenu();
  createWindow();
  app.on('activate', () => { if (!win) { quitConfirmed = false; createWindow(); } });
});

app.on('window-all-closed', () => app.quit());
app.on('before-quit', () => store?.flush());
