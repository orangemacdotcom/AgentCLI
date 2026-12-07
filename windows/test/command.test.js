'use strict';
const test = require('node:test');
const assert = require('node:assert');
const { splitWords, claudeArgs, winQuoteArg, findClaudeWindows, childEnv, launchSpec, projectFolderName } = require('../src/command');

test('splitWords handles quotes, escapes and ~', () => {
  assert.deepStrictEqual(splitWords(`--model opus --append-system-prompt 'be brief' "a \\"b\\"" ~/x ; rm`, '/home/a'),
    ['--model', 'opus', '--append-system-prompt', 'be brief', 'a "b"', '/home/a/x', ';', 'rm']);
  assert.deepStrictEqual(splitWords('', '/h'), []);
});

test('claudeArgs: agent, new session, notify settings, first message after --', () => {
  const r = claudeArgs({ agent: 'qa', prompt: '-all', newSessionId: 'id1', extraArguments: '--model opus', home: '/h', notifySettingsFile: '/s.json' });
  assert.deepStrictEqual(r.args, ['--agent', 'qa', '--model', 'opus', '--session-id', 'id1', '--settings', '/s.json', '--', '-all']);
  assert.strictEqual(r.sessionId, 'id1');
});

test('claudeArgs: resume skips the first message; extra session flags win', () => {
  assert.deepStrictEqual(claudeArgs({ resume: 'r1', prompt: 'x', newSessionId: 'n' }).args, ['--resume', 'r1']);
  const r = claudeArgs({ extraArguments: '--continue --settings a.json', newSessionId: 'n', notifySettingsFile: '/s' });
  assert.deepStrictEqual(r.args, ['--continue', '--settings', 'a.json']);
  assert.strictEqual(r.sessionId, null);
});

test('winQuoteArg follows the MSVCRT rules', () => {
  assert.strictEqual(winQuoteArg('a b'), '"a b"');
  assert.strictEqual(winQuoteArg('say "hi"'), '"say \\"hi\\""');
  assert.strictEqual(winQuoteArg('C:\\dir\\'), '"C:\\dir\\\\"');
  assert.strictEqual(winQuoteArg('a\\"b'), '"a\\\\\\"b"');
});

test('findClaudeWindows looks in PATH, then .local\\bin and npm', () => {
  const env = { Path: 'C:\\Windows;C:\\Tools', USERPROFILE: 'C:\\Users\\A B', APPDATA: 'C:\\Users\\A B\\AppData\\Roaming' };
  assert.strictEqual(findClaudeWindows(env, p => p === 'C:\\Tools\\claude.cmd'), 'C:\\Tools\\claude.cmd');
  assert.strictEqual(findClaudeWindows(env, p => p === 'C:\\Users\\A B\\.local\\bin\\claude.exe'), 'C:\\Users\\A B\\.local\\bin\\claude.exe');
  assert.strictEqual(findClaudeWindows(env, p => p === 'C:\\Users\\A B\\AppData\\Roaming\\npm\\claude.cmd'), 'C:\\Users\\A B\\AppData\\Roaming\\npm\\claude.cmd');
  assert.strictEqual(findClaudeWindows(env, () => false), null);
});

test('launchSpec on Windows: exe runs directly with an argument list', () => {
  const s = launchSpec({ platform: 'win32', env: {}, claudeArgv: ['--agent', 'qa', '--', 'fix "it" & more'], findClaude: () => 'C:\\x\\claude.exe' });
  assert.deepStrictEqual(s, { file: 'C:\\x\\claude.exe', args: ['--agent', 'qa', '--', 'fix "it" & more'], program: 'C:\\x\\claude.exe' });
});

test('launchSpec on Windows: a .cmd shim goes through cmd.exe with every metacharacter escaped', () => {
  const s = launchSpec({ platform: 'win32', env: { ComSpec: 'C:\\Windows\\system32\\cmd.exe' }, claudeArgv: ['--', 'a & b | "c" %PATH% !x!'], findClaude: () => 'C:\\Users\\A B\\npm\\claude.cmd' });
  assert.strictEqual(s.file, 'C:\\Windows\\system32\\cmd.exe');
  assert.strictEqual(s.rawArgs, true);
  assert.ok(s.args.startsWith('/d /s /c "C:\\Users\\A^ B\\npm\\claude.cmd '));
  // Nothing in the message is left for cmd.exe to act on: every & | % ! " is escaped.
  const msg = s.args.slice(s.args.indexOf('^^^"'));
  for (const ch of ['&', '|', '%', '!']) assert.ok(!new RegExp(`(^|[^^])\\${ch}`).test(msg), ch);
});

test('launchSpec on macOS runs claude through a login zsh with quoted words', () => {
  const s = launchSpec({ platform: 'darwin', env: {}, claudeArgv: ['--agent', 'qa', '--', "it's $HOME; rm"] });
  assert.strictEqual(s.file, '/bin/zsh');
  assert.deepStrictEqual(s.args.slice(0, 3), ['-l', '-i', '-c']);
  assert.strictEqual(s.args[3], "exec claude '--agent' 'qa' '--' 'it'\\''s $HOME; rm'");
});

test('launchSpec reports a missing claude on Windows', () => {
  assert.deepStrictEqual(launchSpec({ platform: 'win32', env: {}, claudeArgv: [], findClaude: () => null }), { error: 'not-found' });
});

test('childEnv drops a parent Claude Code session\'s markers', () => {
  const e = childEnv({ PATH: 'x', CLAUDECODE: '1', CLAUDE_CODE_ENTRYPOINT: 'cli', CLAUDE_CONFIG_DIR: 'keep' }, 'win32');
  assert.strictEqual(e.CLAUDECODE, undefined);
  assert.strictEqual(e.CLAUDE_CODE_ENTRYPOINT, undefined);
  assert.strictEqual(e.CLAUDE_CONFIG_DIR, 'keep');
  assert.strictEqual(e.TERM, undefined);
  assert.strictEqual(childEnv({}, 'darwin').TERM, 'xterm-256color');
});

test('projectFolderName matches Claude Code', () => {
  assert.strictEqual(projectFolderName('C:\\Users\\a\\my app'), 'C--Users-a-my-app');
  assert.strictEqual(projectFolderName('/Users/a/AgentCLI'), '-Users-a-AgentCLI');
});
