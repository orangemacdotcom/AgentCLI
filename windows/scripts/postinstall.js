'use strict';
// npm 11 doesn't run dependencies' install scripts unless they're approved, so do the two
// steps this app needs: download Electron's binary, and make node-pty's macOS helper executable.
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

const root = path.join(__dirname, '..');
const electron = path.join(root, 'node_modules', 'electron');
if (fs.existsSync(electron) && !fs.existsSync(path.join(electron, 'path.txt'))) {
  execFileSync(process.execPath, [path.join(electron, 'install.js')], { stdio: 'inherit' });
}
for (const arch of ['darwin-arm64', 'darwin-x64']) {
  const helper = path.join(root, 'node_modules', 'node-pty', 'prebuilds', arch, 'spawn-helper');
  try { fs.chmodSync(helper, 0o755); } catch {}
}
