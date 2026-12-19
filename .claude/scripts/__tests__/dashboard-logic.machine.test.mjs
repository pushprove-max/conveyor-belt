// SPDX-License-Identifier: Apache-2.0
// The Projects and Foremen panel's rules that use no page (panels/machine.js, window.DASH_MACHINE_RULES), called with
// plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/panels/machine.js', import.meta.url), 'utf8');
const ctx = { window: { DASH_APP: { panel() {} } } };
vm.runInNewContext(src, ctx);
const R = () => ctx.window.DASH_MACHINE_RULES;
const LIMIT = 'paused by all-projects daily limit';

// Bug it catches: with the machine state at the all-projects pause and one project's snapshot still saying running,
// that project's Foreman had no limit chip until its own snapshot caught up.
test('limitedRepos: the machine-wide pause marks a project whose snapshot still says running', () => {
  const d = { state: LIMIT, projects: [{ repo: 'a', state: LIMIT }, { repo: 'b', state: 'running' }, { repo: 'c', state: 'paused' }] };
  assert.deepEqual([...R().limitedRepos(d)].sort(), ['a', 'b'], 'a project paused by hand is not the limit\'s');
  assert.deepEqual([...R().limitedRepos({ ...d, state: 'running' })], ['a'], 'with no machine-wide pause, its own state alone');
});

// Bug it catches: after a Save raised the limit from $500 to $800 with $500 spent, the bar kept the pause colour of the
// snapshot read before the Save, against the new limit.
test('meterOver: a saved limit above the pause mark drops the pause colour of the old snapshot', () => {
  assert.equal(R().meterOver(LIMIT, null, 500, 500), true, 'no Save out: the snapshot\'s state');
  assert.equal(R().meterOver(LIMIT, { usd: 800, was: 500 }, 500, 800), false, '$500 is under the pause at $720');
  assert.equal(R().meterOver(LIMIT, { usd: 520, was: 500 }, 500, 520), true, '$500 is over the pause at $468');
  assert.equal(R().meterOver('running', null, 500, 500), false);
});

// Self-heals entry h1e701f512853. Bug it catches: meterOver() compared exact >= set * 0.9, where 13 * 0.9 is
// 11.700000000000001 in IEEE 754 float, clearing the pause colour at $11.70 exact spend on a $13 limit while the
// engine (records.sh daywhy() / healthin.py machinedaywhy(), exact * 100 >= set * 90 - 1e-6) stays paused.
test('meterOver: exact pause marks like $11.70 on a $13 limit keep the warning colour after Save', () => {
  assert.equal(R().meterOver(LIMIT, { usd: 13, was: 12 }, 11.7, 13), true, '$11.70 is at the 90% pause mark of $13');
  assert.equal(R().meterOver(LIMIT, { usd: 13, was: 12 }, 11.69, 13), false, '$11.69 is under the 90% pause mark of $13');
});

// Bug it catches (#3766): Foreman rows showed links while terminals were off, or dropped non-first projects
// on a group Foreman, or expanded non-group rows beyond the first project.
test('foremanLinks: gates links on terminalsOn and preserves all projects only for groups of two or more', () => {
  assert.deepEqual([...R().foremanLinks(['api', 'web'], true, false)], [], 'hidden when terminals are off');
  assert.deepEqual([...R().foremanLinks(['api'], false, undefined)], [], 'hidden when terminalsOn is not true');
  assert.deepEqual([...R().foremanLinks([], true, true)], [], 'empty project list produces no links');
  assert.deepEqual([...R().foremanLinks(null, true, true)], [], 'missing project list produces no links');
  assert.deepEqual([...R().foremanLinks(['api', 'web'], true, true)], ['api', 'web'], 'group of two or more keeps all projects');
  assert.deepEqual([...R().foremanLinks(['api'], true, true)], ['api'], 'group of one returns its project');
  assert.deepEqual([...R().foremanLinks(['api', 'web'], false, true)], ['api'], 'non-group keeps only the first project');
  assert.deepEqual([...R().foremanLinks(['api'], false, true)], ['api'], 'single project returns itself');
});
