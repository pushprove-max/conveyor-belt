// SPDX-License-Identifier: Apache-2.0
// The Tests page's rules that use no page (parts/tests-runs.js, window.DASH_TESTS_RULES), called with plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/tests-runs.js', import.meta.url), 'utf8');
const ctx = { window: {} };
vm.runInNewContext(src, ctx);
// Its result copied into this realm: an object of the vm's realm has another Object.prototype, so deepEqual refuses it.
const releaseLine = (r, at) => { const o = ctx.window.DASH_TESTS_RULES.releaseLine(r, at, NOW); return o && { ...o }; };
const NOW = Date.parse('2026-12-06T12:00:00Z'), DAY = 86400000;
const RT = { files: 5, lastWhole: '(the caller parses it)', staleDays: 14 };

// Bug it catches: the Release Tier's line not a warning when the last whole run is over staleDays old or missing, a
// warning for a recent run, or a line drawn for a snapshot with no releaseTier (a project with no Card Spine).
test('releaseLine: warns past staleDays and with no whole run, not for a recent run, none with no releaseTier', () => {
  assert.deepEqual(releaseLine(RT, NOW - 20 * DAY), { files: 5, at: NOW - 20 * DAY, warn: true });
  assert.deepEqual(releaseLine(RT, NOW - 2 * DAY), { files: 5, at: NOW - 2 * DAY, warn: false });
  assert.deepEqual(releaseLine(RT, null), { files: 5, at: null, warn: true });
  assert.equal(releaseLine(undefined, null), null);
});

// Bug it catches: the Card Spine warning missing while the Spine is set and Skip the Test step is on (runs false), or
// drawn when cards do run it, when the Spine is not set (no file to skip), or for an older engine's part with no spine.
test('spineOff: the warning only for a Spine with a file and runs false', () => {
  const S = ctx.window.DASH_TESTS_RULES.spineOff, one = [{ file: 'a.test.sh', sec: 3 }];
  assert.equal(S({ files: one, runs: false }), 'The Spine is set, but cards do not run it: Skip the Test step is on');
  assert.equal(S({ files: one, runs: true }), null);
  assert.equal(S({ files: [], runs: false }), null);
  assert.equal(S(undefined), null);
});

// Bug it catches: a snapshot from an engine before `own` gave a map the project keeps itself as made with no made time,
// no tool and a toolWhy, and the Board showed "Made" beside "No test map can be made". A map Conveyor made has its
// made time, so it stays Made, and own, once given, decides.
test('mapOwn: own decides; an older snapshot\'s made map with no made time and no tool is the project\'s', () => {
  const M = ctx.window.DASH_TESTS_RULES.mapOwn, why = "the pack's test.map names a map the project keeps itself (test/map.json): Conveyor does not make it";
  const old = { state: 'made', sources: 12, tests: 5, made: null, seconds: null, updated: null, notMapped: [], tool: null, toolWhy: why, suiteSec: null, build: null };
  assert.equal(M(old), true);
  assert.equal(M({ ...old, made: '2026-11-20T10:00:00Z', toolWhy: 'no coverage tool for bash' }), false);
  assert.equal(M({ ...old, made: '2026-11-20T10:00:00Z', tool: 'kcov', toolWhy: null }), false);
  assert.equal(M({ ...old, own: false }), false);
  assert.equal(M({ ...old, made: '2026-11-20T10:00:00Z', own: true }), true);
  assert.equal(M(null), false);
});

// Bug it catches: Put back of one case of a flaky issue bundled by area closed the shared issue, and so put back its
// other cases, but its visible words named only the one case (the others were in its aria-label alone). The button's
// own words name every case of the issue, each once; a case alone on its issue, or with no issue, keeps the one-case words.
test('putBack: the button names every case its issue puts back', () => {
  const P = (f, c) => ({ ...ctx.window.DASH_TESTS_RULES.putBack(f, c) });
  const a = { case: 'a.test.sh: one', issue: 9 }, flaky = [a, { case: 'b.test.sh: two', issue: 9 }, { case: 'b.test.sh: two', issue: 9 },
    { case: 'c.test.sh: three', issue: 12 }, { case: 'd.test.sh: four', issue: null }];
  assert.deepEqual(P(flaky, a), { text: 'Put back the 2 flaky cases of #9: one, b.test.sh: two',
    label: 'Put back the flaky case a.test.sh: one, with the other cases of #9: b.test.sh: two', more: ', with the other cases of #9: b.test.sh: two' });
  assert.equal(P(flaky, flaky[3]).text, 'Put back a flaky case: three');
  assert.equal(P(flaky, flaky[4]).text, 'Put back a flaky case: four', 'no issue: no bundle');
  assert.deepEqual(P(undefined, a), { text: 'Put back a flaky case: one', label: 'Put back the flaky case a.test.sh: one', more: '' });
});

// Bug it catches: Optimize leaving out a file that is no runner (wholeOnly missing, false or a string), and so filing
// no issue for it, or filing one for a runner, whose time is its files' time.
test('runner: only a file whose wholeOnly is true', () => {
  const R = ctx.window.DASH_TESTS_RULES.runner, f = { file: 'conveyor/conveyor.test.sh' };
  assert.equal(R({ ...f, wholeOnly: true }), true);
  for (const x of [f, { ...f, wholeOnly: false }, { ...f, wholeOnly: 'true' }, null, undefined]) assert.equal(R(x), false, JSON.stringify(x));
});

// Bug it catches: autoRule() decided budget-ignored, count (flaky/failed) and clock (minClock) inside the DOM renderer
// with no data-only rule or unit test.
test('autoRuleFields: budget is ignored, flaky/failed are count rules, clock adds minClock, others are ratio rules', () => {
  const F = (m) => ({ ...ctx.window.DASH_TESTS_RULES.autoRuleFields(m) });
  const bud = F('budget');
  assert.equal(bud.ignored, true);
  assert.equal(bud.count, false);
  assert.equal(bud.minClock, false);
  assert.match(bud.note, /^Ignored: no test file has a CPU budget/);
  for (const m of ['flaky', 'failed']) {
    const r = F(m);
    assert.deepEqual([r.ignored, r.count, r.minClock], [false, true, false], m);
    assert.match(r.limitHelp, /count in those days/);
    assert.equal(r.runsHelp, 'This rule does not use this setting.');
  }
  const clk = F('clock');
  assert.deepEqual([clk.ignored, clk.count, clk.minClock], [false, false, true]);
  assert.match(clk.limitHelp, /over this limit/);
  assert.match(clk.runsHelp, /last runs/);
  for (const m of ['slower', '', null, undefined]) {
    const r = F(m);
    assert.deepEqual([r.ignored, r.count, r.minClock], [false, false, false], String(m));
  }
});

// Bug it catches: spineSet() failed to index valid string paths from spine.files or threw on missing/malformed spine data.
test('spineSet: indexes valid string file paths and ignores malformed or missing spine data', () => {
  const S = ctx.window.DASH_TESTS_RULES.spineSet;
  const set = S({ files: [{ file: 'a.test.sh', sec: 2 }, { file: 'b.test.sh', sec: null }, { file: 42 }, null, []] });
  assert.deepEqual(Array.from(set).sort(), ['a.test.sh', 'b.test.sh']);
  for (const bad of [null, undefined, {}, { files: null }, { files: 'not-array' }, []]) {
    assert.equal(S(bad).size, 0, JSON.stringify(bad));
  }
});

// Bug it catches: hollowIndex() overwrote a newer completed Judge action's empty hollow array [] with an older Judge's
// non-empty hollow list, or indexed non-done / non-judge / non-array-hollow / id-less actions.
test('hollowIndex: maps each file to its first done judge with array hollow, preserving empty-array precedence', () => {
  const H = ctx.window.DASH_TESTS_RULES.hollowIndex;
  const cleared = { id: 'j-clear', action: 'judge', file: 'a.test.sh', state: 'done', hollow: [] };
  const older = { id: 'j-old', action: 'judge', file: 'a.test.sh', state: 'done', hollow: [{ case: 'c1', kind: 'no-assert' }] };
  const found = { id: 'j-found', action: 'judge', file: 'b.test.sh', state: 'done', hollow: [{ case: 'c2', kind: 'no-assert' }] };
  const acts = [
    null,
    [],
    { id: 'r1', action: 'judge', file: 'a.test.sh', state: 'running', hollow: [{ case: 'run', kind: 'no-assert' }] },
    { id: 'e1', action: 'explain', file: 'a.test.sh', state: 'done', hollow: [{ case: 'exp', kind: 'no-assert' }] },
    { id: 'n1', action: 'judge', file: 'a.test.sh', state: 'done', hollow: null },
    { action: 'judge', file: 'a.test.sh', state: 'done', hollow: [{ case: 'noid', kind: 'no-assert' }] },
    { id: 'nf', action: 'judge', file: 123, state: 'done', hollow: [] },
    cleared,
    older,
    found,
  ];
  const idx = H(acts);
  assert.equal(idx.size, 2);
  assert.equal(idx.get('a.test.sh'), cleared, 'first done judge with hollow: [] takes precedence over older judge');
  assert.deepEqual(Array.from(idx.get('a.test.sh').hollow), []);
  assert.equal(idx.get('b.test.sh'), found);
  assert.equal(idx.has('c.test.sh'), false);
  for (const bad of [null, undefined, {}, []]) assert.equal(H(bad).size, 0, JSON.stringify(bad));
});

// Bug it catches (#4518): Suite plan compared before/after CPU totals without comparing the saving against SAVES on
// the filed cards, or summed unfiled cards / treated missing CPU totals as 0.
test('suitePlanSaving: compares recorded CPU saving against sum of SAVES on filed cards only', () => {
  const S = (p) => { const o = ctx.window.DASH_TESTS_RULES.suitePlanSaving(p); return o && { ...o }; };
  const base = {
    before: { cpu: 100 },
    after: { cpu: 95 },
    filed: { 1: '#42', 2: '#43' },
    cards: [
      { n: 1, saves: 6 },
      { n: 2, saves: 4 },
      { n: 3, saves: 50 }, // unfiled: must not be summed
    ],
  };
  assert.deepEqual(S(base), { beforeCpu: 100, afterCpu: 95, saved: 5, expected: 10, delta: -5, counted: 2, total: 2 });
  assert.deepEqual(S({ ...base, after: { cpu: 85 } }), { beforeCpu: 100, afterCpu: 85, saved: 15, expected: 10, delta: 5, counted: 2, total: 2 });
  assert.deepEqual(S({ ...base, after: { cpu: 104 } }), { beforeCpu: 100, afterCpu: 104, saved: -4, expected: 10, delta: -14, counted: 2, total: 2 });
  assert.deepEqual(S({ ...base, cards: [{ n: 1, saves: 10 }, { n: 2, saves: null }] }),
    { beforeCpu: 100, afterCpu: 95, saved: 5, expected: 10, delta: -5, counted: 1, total: 2 });
  assert.deepEqual(S({ ...base, cards: [{ n: 1, saves: null }, { n: 2 }] }),
    { beforeCpu: 100, afterCpu: 95, saved: 5, expected: null, delta: null, counted: 0, total: 2 });
  assert.equal(S({ ...base, before: { cpu: null } }), null);
  assert.equal(S({ ...base, after: { cpu: null } }), null);
  assert.equal(S(null), null);
});
