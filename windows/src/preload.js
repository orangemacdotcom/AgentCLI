'use strict';
// The only bridge between the page and the rest of the app.
const { contextBridge, ipcRenderer, webUtils } = require('electron');

const on = (channel, fn) => ipcRenderer.on(channel, (_e, ...args) => fn(...args));

contextBridge.exposeInMainWorld('agentcli', {
  info: () => ipcRenderer.invoke('app:info'),
  setSettings: patch => ipcRenderer.invoke('settings:set', patch),
  setState: patch => ipcRenderer.send('state:set', patch),
  loadAgents: project => ipcRenderer.invoke('agents:load', project),
  isDir: p => ipcRenderer.invoke('fs:isDir', p),
  sessionExists: (id, dir) => ipcRenderer.invoke('session:exists', id, dir),
  chooseFolder: start => ipcRenderer.invoke('dialog:folder', start),
  readClipboard: () => ipcRenderer.invoke('clipboard:read'),
  writeClipboard: text => ipcRenderer.send('clipboard:write', text),
  openUrl: url => ipcRenderer.send('open-url', url),
  closeWindow: () => ipcRenderer.send('window:close'),
  contextMenu: hasSelection => ipcRenderer.invoke('context-menu', hasSelection),
  notify: (tabId, title, body) => ipcRenderer.send('notify', tabId, title, body),
  setAttention: count => ipcRenderer.send('attention', count),
  pathForFile: file => webUtils.getPathForFile(file),
  pty: {
    start: opts => ipcRenderer.invoke('pty:start', opts),
    write: (id, data) => ipcRenderer.send('pty:write', id, data),
    resize: (id, cols, rows) => ipcRenderer.send('pty:resize', id, cols, rows),
    kill: id => ipcRenderer.send('pty:kill', id),
    onData: fn => on('pty:data', fn),
    onExit: fn => on('pty:exit', fn),
  },
  onMenu: fn => on('menu', fn),
  onSettings: fn => on('settings:changed', fn),
  onFocusTab: fn => on('tab:focus', fn),
  onWindowFocus: fn => on('window:focus', fn),
});
