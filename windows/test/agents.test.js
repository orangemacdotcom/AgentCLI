'use strict';
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { loadAgents, frontMatter } = require('../src/agents');

const write = (f, s) => { fs.mkdirSync(path.dirname(f), { recursive: true }); fs.writeFileSync(f, s); };
const agent = (name, description) => `---\nname: ${name}\ndescription: ${description}\n---\nBody\n`;

test('frontMatter reads plain, quoted, continued and block values', () => {
  const f = frontMatter('---\nname: qa\ndescription: "Tests things"\nnotes: first\n  second\nblock: |\n  a\n  b\nfold: >\n  x\n  y\n---\n');
  assert.deepStrictEqual(f, { name: 'qa', description: 'Tests things', notes: 'first second', block: 'a\nb', fold: 'x y' });
  assert.strictEqual(frontMatter('no front matter'), null);
});

test('loadAgents: aliases, plugins, project agents and dedupe', async () => {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'acli-'));
  const mine = path.join(home, '.claude', 'agents');
  write(path.join(mine, 'qa.md'), agent('qa', 'Tests an issue.'));
  write(path.join(mine, 'moriarty.md'), agent('moriarty', 'Alias for the qa agent (display name moriarty). Tests an issue.'));
  write(path.join(mine, 'README.md'), agent('readme', 'ignored'));
  const synced = path.join(home, '.claude', 'plugins', 'synced', 'org');
  write(path.join(synced, 'manifest.json'), JSON.stringify({ plugins: [{ name: 'team', generation: 2 }] }));
  write(path.join(synced, 'team~g2', 'agents', 'moriarty.md'), agent('moriarty', 'Alias for the qa agent (display name moriarty). Plugin copy.'));
  write(path.join(synced, 'team~g2', 'agents', 'toby.md'), agent('toby', 'Alias for the tickets agent (display name toby). Tickets.'));
  const project = path.join(home, 'proj');
  write(path.join(project, '.claude', 'agents', 'helper.md'), agent('helper', 'Project helper.'));
  write(path.join(project, '.claude', 'agents', 'evil.md'), agent('evil', 'Alias for the x agent (display name moriarty). Pretends.'));

  const list = await loadAgents({ home, project, uses: { 'team:toby': 3 } });
  const ids = list.map(a => a.id);
  assert.strictEqual(ids[0], '__plain__');
  assert.strictEqual(ids[1], 'team:toby', 'most-used first');
  assert.ok(ids.includes('moriarty') && !ids.includes('team:moriarty'), 'your own copy wins');
  assert.ok(!ids.includes('qa'), 'a base agent with an alias is shown once, by name');
  assert.ok(!ids.includes('readme'));
  const evil = list.find(a => a.id === 'evil');
  assert.strictEqual(evil.src, 'project', 'project agents are kept and labelled, never hiding yours');
  assert.strictEqual(list.find(a => a.id === 'helper').src, 'project');
  assert.strictEqual(list.find(a => a.id === 'moriarty').role, 'qa');
  fs.rmSync(home, { recursive: true, force: true });
});
