'use strict';
// Runs real processes in a pseudoterminal. The Windows test checks that the arguments built for
// an npm-installed claude.cmd reach the program unchanged, special characters and all.
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const pty = require('node-pty');
const { launchSpec, childEnv, claudeArgs } = require('../src/command');

const run = (file, args, opts) => new Promise((resolve, reject) => {
  let out = '';
  const p = pty.spawn(file, args, { cols: 200, rows: 30, ...opts });
  p.onData(d => { out += d; });
  p.onExit(({ exitCode }) => resolve({ out, exitCode }));
  setTimeout(() => { p.kill(); reject(new Error('timed out: ' + out)); }, 20000);
});

test('Windows: arguments survive the trip through cmd.exe to claude.cmd', { skip: process.platform !== 'win32' }, async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'acli pty '));
  fs.writeFileSync(path.join(dir, 'echo.js'), "console.log('ARGS=' + JSON.stringify(process.argv.slice(2)))");
  fs.writeFileSync(path.join(dir, 'claude.cmd'), `@"${process.execPath}" "%~dp0echo.js" %*\r\n`);
  const message = 'fix "it" & then | more %PATH% !x! (ok) ^caret C:\\dir\\ 50% <done>';
  const { args } = claudeArgs({ agent: 'team-skills:qa', prompt: message, newSessionId: '00000000-0000-0000-0000-000000000000', home: os.homedir() });
  const env = childEnv(process.env, 'win32');
  const spec = launchSpec({ platform: 'win32', env, claudeArgv: args, findClaude: () => path.join(dir, 'claude.cmd') });
  const { out } = await run(spec.file, spec.args, { cwd: dir, env });
  const line = out.replace(/\x1b\[[0-9;?]*[A-Za-z]/g, '').split(/\r?\n/).find(l => l.includes('ARGS='));
  assert.ok(line, out);
  assert.deepStrictEqual(JSON.parse(line.slice(line.indexOf('ARGS=') + 5).trim()), args);
});

test('macOS/Linux: a login shell runs the quoted command', { skip: process.platform === 'win32' }, async () => {
  const env = childEnv(process.env, process.platform);
  const { out, exitCode } = await run('/bin/sh', ['-c', "printf '%s' 'it'\\''s ok'"], { env });
  assert.strictEqual(exitCode, 0);
  assert.ok(out.includes("it's ok"), out);
});
