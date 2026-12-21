// Copies the xterm.js files the page loads into ui/vendor (the page can only load files in ui/).
import { cpSync, mkdirSync, existsSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const out = join(root, 'ui', 'vendor');
const files = [
  ['@xterm/xterm/lib/xterm.js', 'xterm.js'],
  ['@xterm/xterm/css/xterm.css', 'xterm.css'],
  ['@xterm/addon-fit/lib/addon-fit.js', 'addon-fit.js'],
  ['@xterm/addon-web-links/lib/addon-web-links.js', 'addon-web-links.js'],
];
mkdirSync(out, { recursive: true });
for (const [from, to] of files) {
  const src = join(root, 'node_modules', from);
  if (!existsSync(src)) { console.error(`Missing ${from}: run npm install in app/ first.`); process.exit(1); }
  cpSync(src, join(out, to));
}
