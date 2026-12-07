'use strict';
// Builds the process that runs `claude` for a session, on Windows, macOS and Linux.
const fs = require('fs');
const path = require('path');

/** Splits a command-line string into words the way a shell would, without running anything.
 *  Quotes group words, a backslash escapes the next character (outside single quotes), and a
 *  leading "~" or "~/" means the home folder. Operators such as ; | & stay plain text. */
function splitWords(text, home) {
  const words = [];
  let cur = '', inWord = false, quote = null, escaped = false, tilde = false;
  const finish = () => {
    if (!inWord) return;
    if (tilde && (cur === '~' || cur.startsWith('~/'))) cur = home + cur.slice(1);
    words.push(cur); cur = ''; inWord = false; tilde = false;
  };
  for (const ch of String(text || '')) {
    if (escaped) { cur += ch; escaped = false; inWord = true; continue; }
    if (quote) {
      if (ch === quote) quote = null;
      else if (ch === '\\' && quote === '"') escaped = true;
      else cur += ch;
      continue;
    }
    if (ch === '\\') { escaped = true; inWord = true; }
    else if (ch === '"' || ch === "'") { quote = ch; inWord = true; }
    else if (/\s/.test(ch)) finish();
    else { if (!inWord && ch === '~') tilde = true; cur += ch; inWord = true; }
  }
  finish();
  return words;
}

const SESSION_FLAGS = new Set(['-c', '--continue', '-r', '--resume', '--session-id', '--fork-session']);
const choosesSession = extra => extra.some(w => SESSION_FLAGS.has(w) || w.startsWith('--session-id=') || w.startsWith('--resume='));
const choosesSettings = extra => extra.some(w => w === '--settings' || w.startsWith('--settings='));

/** The arguments after `claude`. Returns the session id the tab can resume later (null when the
 *  extra arguments pick a session themselves). */
function claudeArgs({ agent, prompt, resume, newSessionId, extraArguments, home, notifySettingsFile }) {
  const args = [];
  if (agent) args.push('--agent', agent);
  const extra = splitWords(extraArguments, home);
  args.push(...extra);
  let sessionId = null;
  if (!choosesSession(extra)) {
    if (resume) { sessionId = resume; args.push('--resume', resume); }
    else { sessionId = newSessionId; args.push('--session-id', newSessionId); }
  }
  if (notifySettingsFile && !choosesSettings(extra)) args.push('--settings', notifySettingsFile);
  // "--" ends the options, so a first message that starts with "-" is never read as a flag.
  if (!resume && prompt) args.push('--', prompt);
  return { args, sessionId };
}

/** POSIX single-quoting for sh/zsh/bash. */
const shQuote = s => "'" + String(s).replace(/'/g, "'\\''") + "'";

// Windows quoting, as cross-spawn does it: MSVCRT rules for the program's own parser, then
// cmd.exe metacharacters escaped with ^ (twice for a .cmd shim, which cmd parses again).
const CMD_META = /([()\][%!^"`<>&|;, *?])/g;
function winQuoteArg(arg) {
  let s = String(arg);
  s = s.replace(/(\\*)"/g, '$1$1\\"');      // backslashes before a quote are doubled, the quote escaped
  s = s.replace(/(\\*)$/, '$1$1');           // trailing backslashes doubled (they precede the closing quote)
  return `"${s}"`;
}
const cmdEscape = (s, double) => { let r = s.replace(CMD_META, '^$1'); if (double) r = r.replace(CMD_META, '^$1'); return r; };

/** Finds claude on Windows: PATH (with PATHEXT), then the native installer's and npm's folders. */
function findClaudeWindows(env, exists = p => { try { return fs.statSync(p).isFile(); } catch { return false; } }) {
  const home = env.USERPROFILE || env.HOME || '';
  const dirs = (env.Path || env.PATH || '').split(';').filter(Boolean);
  if (home) dirs.push(path.win32.join(home, '.local', 'bin'));
  if (env.APPDATA) dirs.push(path.win32.join(env.APPDATA, 'npm'));
  const exts = ['.exe', '.cmd', '.bat'];
  for (const d of dirs) for (const e of exts) {
    const p = path.win32.join(d.replace(/^"|"$/g, ''), 'claude' + e);
    if (exists(p)) return p;
  }
  return null;
}

/** Environment for the child: the app's own, without a parent Claude Code session's markers. */
function childEnv(base, platform) {
  const env = {};
  for (const [k, v] of Object.entries(base)) {
    if (k === 'CLAUDECODE' || k.startsWith('CLAUDE_CODE_')) continue;
    if (v !== undefined) env[k] = v;
  }
  env.COLORTERM = 'truecolor';
  env.TERM_PROGRAM = 'AgentCLI';
  if (platform !== 'win32') { env.TERM = 'xterm-256color'; if (!env.LANG) env.LANG = 'en_US.UTF-8'; }
  return env;
}

/** The program and arguments to spawn in a terminal. On macOS and Linux claude runs through an
 *  interactive login shell, so PATH matches the person's Terminal. On Windows claude.exe runs
 *  directly; an npm-installed claude.cmd runs through cmd.exe. */
function launchSpec({ platform, env, claudeArgv, findClaude = findClaudeWindows }) {
  if (platform === 'win32') {
    const claude = findClaude(env);
    if (!claude) return { error: 'not-found' };
    if (/\.(cmd|bat)$/i.test(claude)) {
      const line = [cmdEscape(path.win32.normalize(claude), false), ...claudeArgv.map(a => cmdEscape(winQuoteArg(a), true))].join(' ');
      return { file: env.ComSpec || 'cmd.exe', args: `/d /s /c "${line}"`, rawArgs: true, program: claude };
    }
    return { file: claude, args: claudeArgv, program: claude };
  }
  const shell = platform === 'darwin' ? '/bin/zsh' : (env.SHELL || '/bin/bash');
  const cmd = 'exec claude ' + claudeArgv.map(shQuote).join(' ');
  return { file: shell, args: ['-l', '-i', '-c', cmd], program: shell };
}

/** Claude Code's project folder name for a working folder: every character that isn't a letter or
 *  digit becomes "-" (C:\Users\a\app → C--Users-a-app). */
const projectFolderName = dir => String(dir).replace(/[^A-Za-z0-9]/g, '-');

module.exports = { splitWords, claudeArgs, shQuote, winQuoteArg, cmdEscape, findClaudeWindows, childEnv, launchSpec, projectFolderName };
