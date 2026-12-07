'use strict';
// Settings and app state, kept as JSON in the app's user-data folder.
const fs = require('fs');
const path = require('path');

const THEMES = {
  'Claude Dark':    { foreground: '#E6E6E6', background: '#1C1C1F', cursor: '#D97857', selection: '#3A5A7A', dark: true },
  'Claude Light':   { foreground: '#1F1E1D', background: '#FAF9F5', cursor: '#C96442', selection: '#B4D5FE', dark: false },
  'Solarized Dark': { foreground: '#839496', background: '#002B36', cursor: '#93A1A1', selection: '#073642', dark: true },
  'Solarized Light':{ foreground: '#657B83', background: '#FDF6E3', cursor: '#586E75', selection: '#EEE8D5', dark: false },
  'Midnight':       { foreground: '#C8D3F5', background: '#13182E', cursor: '#82AAFF', selection: '#2F334D', dark: true },
  'Terminal Basic': { foreground: '#000000', background: '#FFFFFF', cursor: '#7F7F7F', selection: '#A5CDFF', dark: false },
};

const DEFAULT_SETTINGS = {
  theme: 'Midnight',
  fontFamily: 'Courier Prime Code',
  fontSize: 14,
  cursorStyle: 'block',
  cursorBlink: false,
  scrollback: 10000,
  extraArguments: '',
  notifyWhenNeeded: true,
  showCLITitle: true,
  copyOnSelect: false,
  confirmQuit: true,
};

// Each setting's check; anything else is ignored.
const SETTING_CHECKS = {
  theme: v => typeof v === 'string' && v in THEMES,
  fontFamily: v => typeof v === 'string' && v.length > 0 && v.length <= 100,
  fontSize: v => Number.isInteger(v) && v >= 8 && v <= 36,
  cursorStyle: v => ['block', 'underline', 'bar'].includes(v),
  cursorBlink: v => typeof v === 'boolean',
  scrollback: v => Number.isInteger(v) && v >= 1000 && v <= 100000,
  extraArguments: v => typeof v === 'string' && v.length <= 2000,
  notifyWhenNeeded: v => typeof v === 'boolean',
  showCLITitle: v => typeof v === 'boolean',
  copyOnSelect: v => typeof v === 'boolean',
  confirmQuit: v => typeof v === 'boolean',
};

const isStr = (v, max = 4096) => typeof v === 'string' && v.length <= max;
const STATE_CHECKS = {
  recentDirs: v => Array.isArray(v) && v.length <= 10 && v.every(d => isStr(d)),
  lastDir: v => isStr(v),
  lastAgent: v => isStr(v, 300),
  uses: v => v && typeof v === 'object' && !Array.isArray(v) && Object.keys(v).length <= 500 && Object.values(v).every(Number.isInteger),
  tabs: v => Array.isArray(v) && v.length <= 64 && v.every(t => t && isStr(t.dir) && (t.agentId == null || isStr(t.agentId, 300)) &&
    (t.sessionId == null || /^[0-9a-f-]{36}$/i.test(t.sessionId)) && (t.agent == null || typeof t.agent === 'object')),
  bounds: v => v && ['x', 'y', 'width', 'height'].every(k => Number.isFinite(v[k])),
  maximized: v => typeof v === 'boolean',
};

class Store {
  constructor(dir) {
    this.file = path.join(dir, 'agent-cli.json');
    let data = {};
    try { data = JSON.parse(fs.readFileSync(this.file, 'utf8')); } catch {}
    this.settings = { ...DEFAULT_SETTINGS };
    for (const [k, v] of Object.entries(data.settings || {})) if (SETTING_CHECKS[k]?.(v)) this.settings[k] = v;
    this.state = {};
    for (const [k, v] of Object.entries(data.state || {})) if (STATE_CHECKS[k]?.(v)) this.state[k] = v;
    this.timer = null;
  }
  setSettings(patch) {
    for (const [k, v] of Object.entries(patch || {})) if (SETTING_CHECKS[k]?.(v)) this.settings[k] = v;
    this.save();
    return this.settings;
  }
  setState(patch) {
    for (const [k, v] of Object.entries(patch || {})) if (STATE_CHECKS[k]?.(v)) this.state[k] = v;
    this.save();
  }
  save() { clearTimeout(this.timer); this.timer = setTimeout(() => this.flush(), 300); }
  flush() {
    clearTimeout(this.timer);
    const tmp = this.file + '.tmp';
    try {
      fs.mkdirSync(path.dirname(this.file), { recursive: true });
      fs.writeFileSync(tmp, JSON.stringify({ settings: this.settings, state: this.state }, null, 2));
      fs.renameSync(tmp, this.file);
    } catch (e) { console.error('Could not save settings:', e.message); }
  }
}

module.exports = { Store, THEMES, DEFAULT_SETTINGS };
