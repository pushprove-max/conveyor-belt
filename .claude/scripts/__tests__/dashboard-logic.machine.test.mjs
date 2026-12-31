// SPDX-License-Identifier: Apache-2.0
// The Projects and Foremen panel's rules that use no page (panels/machine.js, window.DASH_MACHINE_RULES), called with
// plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/panels/machine.js', import.meta.url), 'utf8');
const appSrc = readFileSync(new URL('../../dashboard/app.js', import.meta.url), 'utf8');
const headSrc = readFileSync(new URL('../../dashboard/head.js', import.meta.url), 'utf8');
const LIMIT = 'paused by all-projects daily limit';

const headWin = { document: {} };
headWin.window = headWin;
vm.runInNewContext(readFileSync(new URL('../../dashboard/app-shared.js', import.meta.url), 'utf8'), headWin);
vm.runInNewContext(appSrc, headWin);
headWin.DASH_APP.panel = () => {}; // The rules need the app's state labels but no page layout.
vm.runInNewContext(src, { window: headWin });
const R = () => headWin.DASH_MACHINE_RULES;
vm.runInNewContext(headSrc, { window: headWin });
const TP = () => headWin.DASH_APP.timedPause;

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

// Bug it catches (#3877 E1/E2/E3): timedPause rejected real .000000+00:00 reset timestamps, formatted durations
// with its own helper instead of app.js ago(), and prefixed "Resumes in " before "resuming…".
test('timedPause.resumeText: uses app.js ago(), handles +00:00 fractional UTC, and says Resuming… once past', () => {
  const nowMs = Date.parse('2026-12-21T02:00:00Z');
  assert.equal(TP().resumeText('2026-12-21T04:15:00Z', nowMs), 'Resumes in 2 h 15 min');
  assert.equal(TP().resumeText('2026-12-21T04:15:00.000000+00:00', nowMs), 'Resumes in 2 h 15 min');
  assert.equal(TP().resumeText('2026-12-21T02:14:08Z', nowMs), 'Resumes in 14 min');
  assert.equal(TP().resumeText('2026-12-21T02:00:42Z', nowMs), 'Resumes in under a minute');
  assert.equal(TP().resumeText('2026-12-22T03:00:00Z', nowMs), 'Resumes in 1 d 1 h');
  assert.equal(TP().resumeText('2026-12-21T02:00:00Z', nowMs), 'Resuming…');
  assert.equal(TP().resumeText('2026-12-21T01:59:59Z', nowMs), 'Resuming…');
  assert.equal(TP().resumeText('2026-02-30T00:00:00Z', nowMs), null);
  assert.equal(TP().resumeText('2026-12-21T05:00:00+02:00', nowMs), null);
  assert.equal(TP().resumeText('bad', nowMs), null);
});

// Bug it catches (#3877 E1): "Until next 5h reset" disappeared for real .000000+00:00 reset strings or sent a
// non-canonical --until timestamp that the server and control writer refuse.
test('timedPause.options: accepts real +00:00 fractional UTC resets and normalizes --until to Z', () => {
  const nowMs = Date.parse('2026-12-21T02:00:00Z');
  const labels = (r) => Array.from(TP().options(r, nowMs), (o) => o.label);
  assert.deepEqual(labels(null), ['1 hour', '2 hours', '4 hours']);
  assert.deepEqual(labels('2026-12-21T01:00:00.000000+00:00'), ['1 hour', '2 hours', '4 hours']);
  assert.deepEqual(labels('2026-12-21T05:00:00+02:00'), ['1 hour', '2 hours', '4 hours']);
  assert.deepEqual(labels('2026-12-21T05:00:00Z'), ['1 hour', '2 hours', '4 hours', 'Until next 5h reset']);

  const pick = (r) => { const o = TP().options(r, nowMs)[3]; return { label: o.label, args: [...o.args] }; };
  assert.deepEqual(pick('2026-12-21T05:00:00.000000+00:00'), { label: 'Until next 5h reset', args: ['--until', '2026-12-21T05:00:00Z'] });
  assert.deepEqual(pick('2026-12-21T05:00:00.000001+00:00'), { label: 'Until next 5h reset', args: ['--until', '2026-12-21T05:00:01Z'] });
});
