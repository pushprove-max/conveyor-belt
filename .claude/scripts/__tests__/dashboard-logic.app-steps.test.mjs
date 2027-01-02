// SPDX-License-Identifier: Apache-2.0
// The pills of a step in the Card Inspector's step rows (parts/app-steps.js stepPills, issue 3053): the model's label
// and colour by CLI, the effort's colour by level and the cost's dollars, and the Test step's Hidden tests pill
// (hiddenPill), run as plain data: no page is needed.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const app = { bind: (f) => f(), num: (v) => typeof v === 'number' && Number.isFinite(v), findingText: {} };
const win = { DASH_APP: { core: (fn) => Object.assign(app, fn(app)) }, sessionStorage: { getItem: () => null, setItem() {} } };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/app-text.js', import.meta.url), 'utf8'), { window: win });
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/app-steps.js', import.meta.url), 'utf8'), { window: win });
const plain = (x) => JSON.parse(JSON.stringify(x));
const card = { usd: 3.1, done: 2.6, tokens: { claude: 412000, codex: 10000 }, doneTokens: { claude: 400000, codex: 10000 } };

test('lint rows lost the correction count on pass and the fix failure beside remaining findings', () => {
  assert.deepEqual(plain(app.lintChips({ result: 'pass', corrected: 1 })), [['Pass', 'ok'], ['Corrected 1', 'quiet']]);
  const finding = { file: 'a.py', line: 3, text: 'I001 imports' };
  assert.deepEqual(plain(app.lintOutput({ result: 'findings', reported: [finding], why: 'fix exited 3' })),
    [finding, { text: 'fix exited 3' }]);
});

// Bug it catches: the model pill kept the claude- prefix, took one colour for every CLI, named no CLI in its tip, or
// coloured an unknown CLI as one it is not.
test('stepPills: the model pill is the id without claude-, coloured and named by its CLI, chip-quiet for an unknown one', () => {
  assert.deepEqual(plain(app.stepPills({ state: 'done', model: 'claude-opus-5-5', cli: 'claude' }, card)[0]),
    { cls: 'tl-model cli-claude', said: 'Model: claude-opus-5-5 (Claude Code)', code: 'opus-5-5' });
  assert.equal(app.stepPills({ state: 'done', model: 'gpt-5.5', cli: 'codex' }, card)[0].cls, 'tl-model cli-codex');
  assert.equal(app.stepPills({ state: 'done', model: 'gemini-3', cli: 'gemini' }, card)[0].cls, 'tl-model cli-gemini');
  for (const cli of ['opencode', 'antigravity']) {
    assert.equal(app.stepPills({ model: 'custom', cli })[0].cls, `tl-model cli-${cli}`);
  }
  assert.deepEqual(plain(app.stepPills({ state: 'done', model: 'm-1', cli: 'other' }, card)[0]), { cls: 'tl-model chip-quiet', said: 'Model: m-1', code: 'm-1' });
});

// Bug it catches: an effort level took the wrong colour (xhigh not drawn as max), an unknown one drew an eff- class
// that has no rule, or a step with no effort drew an empty pill.
test('stepPills: the effort pill is coloured by its level, none with no effort', () => {
  const eff = (effort) => app.stepPills({ state: 'done', model: 'm', effort }, card).find((p) => p.cls.startsWith('tl-effort'));
  assert.deepEqual([eff('low'), eff('medium'), eff('high'), eff('xhigh'), eff('max'), eff('odd')].map((p) => p.cls),
    ['tl-effort eff-low', 'tl-effort eff-medium', 'tl-effort eff-high', 'tl-effort eff-max', 'tl-effort eff-max', 'tl-effort chip-quiet']);
  assert.deepEqual(plain(eff('medium')), { cls: 'tl-effort eff-medium', said: 'Effort: medium', text: 'medium' });
  assert.equal(eff(undefined), undefined);
});

// Bug it catches: a finished step drew the card's dollars or "so far", a step with no known dollars drew $0.00, or a
// step with no model (or an older snapshot's) drew pills.
test('stepPills: a finished step\'s cost is its own dollars, none when it has none; no model, no pill', () => {
  assert.deepEqual(plain(app.stepPills({ state: 'done', model: 'm', usd: 1.92 }, card).at(-1)), { cls: 'tl-cost', said: 'Cost of this step', usd: 1.92, soFar: false });
  assert.deepEqual(plain(app.stepPills({ state: 'done', model: 'm' }, card).map((p) => p.cls)), ['tl-model chip-quiet']);
  assert.deepEqual(plain(app.stepPills({ state: 'done', usd: 1 }, card)), []);
  assert.deepEqual(plain(app.stepPills(undefined, card)), []);
});

// Bug it catches (E9, E10): the running step's cost was its live record's dollars, or the card's dollars less a sum of
// steps the card's dollars do not all count (an earlier attempt's), not the card's dollars less its finished dollars
// (done); or it went below $0.00, or drew a pill when either was no number.
test('stepPills: the running step\'s cost is the card\'s dollars less its finished dollars, never below 0', () => {
  const run = (c) => app.stepPills({ state: 'now', model: 'm', usd: 0.03 }, c).find((p) => p.cls === 'tl-cost');
  const got = run(card);
  assert.equal(got.soFar, true);
  assert.equal(got.usd.toFixed(2), '0.50');
  assert.equal(run({ usd: 1, done: 2.6 }).usd, 0);
  assert.equal(run({ usd: null, done: 2.6 }), undefined);
  assert.equal(run({ usd: 3.1 }), undefined);
  assert.equal(run(undefined), undefined);
});

// Bug it catches (#4985): finished/running step token pills used the wrong sum, showed 0 for missing/unread tokens,
// hid 0 when read as 0, dropped tokens when unpriced, went negative while running, or showed on belt stepBadges.
test('stepPills: token pills use claude+codex, keep 0, hide missing, show unpriced, clamp running, and honor noTokens', () => {
  assert.equal(app.tokCount(0), '0');
  assert.equal(app.tokCount(950), '950');
  assert.equal(app.tokCount(412000), '412k');
  assert.equal(app.tokCount(1200000), '1.2M');
  assert.equal(app.tokenSum({ claude: 100, codex: 25 }), 125);
  assert.equal(app.tokenSum({ claude: 0, codex: 0 }), 0);
  assert.equal(app.tokenSum({ claude: 100, codex: null }), null);
  assert.equal(app.tokenSum(null), null);
  const tokOf = (s, c) => app.stepPills(s, c).find((p) => p.cls === 'tl-tokens');
  assert.deepEqual(plain(tokOf({ state: 'done', model: 'm', usd: 1, tokens: 412000 }, card)),
    { cls: 'tl-tokens', said: 'Tokens of this step', tokens: 412000, soFar: false });
  assert.deepEqual(plain(tokOf({ state: 'done', model: 'm', usd: null, tokens: 0 }, card)),
    { cls: 'tl-tokens', said: 'Tokens of this step', tokens: 0, soFar: false });
  assert.equal(tokOf({ state: 'done', model: 'm', usd: 1, tokens: null }, card), undefined);
  assert.equal(tokOf({ state: 'done', model: 'm', usd: 1, tokens: 412000 }, { ...card, noTokens: true }), undefined);
  assert.deepEqual(plain(tokOf({ state: 'now', model: 'm' }, card)),
    { cls: 'tl-tokens', said: 'Tokens of this step', tokens: 12000, soFar: true });
  assert.equal(tokOf({ state: 'now', model: 'm' }, { tokens: { claude: 100, codex: 0 }, doneTokens: { claude: 200, codex: 0 } }), undefined);
  assert.equal(tokOf({ state: 'now', model: 'm' }, { tokens: { claude: 0, codex: 0 }, doneTokens: { claude: 0, codex: 0 }, reading: false }), undefined);
  assert.equal(tokOf({ state: 'now', model: 'm' }, { tokens: { claude: 100, codex: 50 }, doneTokens: { claude: 100, codex: 50 }, reading: true }), undefined);
  assert.equal(tokOf({ state: 'now', model: 'm' }, { tokens: { claude: 100, codex: 0 } }), undefined);
  assert.equal(tokOf({ state: 'now', model: 'm' }, { doneTokens: { claude: 100, codex: 0 } }), undefined);
  assert.equal(tokOf({ state: 'now', model: 'm' }, { ...card, noTokens: true }), undefined);
});

// The Test step's hidden run (lib/hidden.sh hiddentest(), as track.py lmore gives it): 2 files, 1 passed.
const hrun = (seen) => ({ name: 'tests failed', hidden: { commit: 'a', patchId: 'b', pass: false, seen,
  files: [{ path: 't/a.test.sh', says: 'A cut line keeps its last word.', rc: 0, seconds: 1 }, { path: 't/b.test.sh', says: 'An empty list draws no row.', rc: 1, seconds: 2 }] } });

// Bug it catches (#3102): the Test step row counted the hidden files wrong (a failed file as passed), left out a file's
// says or result, or dropped a note: seen on the run itself, the builder's read marked by a later blocked line, or a
// landed change that is not the checked one.
test('hiddenPill: "Hidden tests 1 of 2", each says with its result, and each note that applies', () => {
  const t = hrun(true), all = [{ name: 'building' }, t, { name: 'landing', landedDiffers: true }];
  const got = app.hiddenPill([t], all);
  assert.equal(got.text, 'Hidden tests 1 of 2');
  assert.equal(got.cls, 'tl-hidden chip-bad');
  assert.deepEqual(got.said, ['Passed: A cut line keeps its last word.', 'Failed: An empty list draws no row.', 'the builder read the hidden files',
    'the landed change differs from the checked one']);
  const blocked = hrun(false), late = app.hiddenPill([blocked], [blocked, { name: 'blocked', hiddenSeen: true }]);
  assert.equal(late.said.at(-1), 'the builder read the hidden files');
  assert.equal(app.hiddenPill([hrun(false)], []).said.length, 2, 'no note');
});

// Bug it catches: an earlier run's row took the notes of a later run (its seen, or the landing after the later run),
// a step with no hidden run drew a pill, or a record from before says was kept named nothing.
test('hiddenPill: the notes stop at the next hidden run; no pill with no run; the path when says is missing', () => {
  const one = hrun(false), two = hrun(false), all = [one, { name: 'blocked', hiddenSeen: true }, two, { name: 'landing', landedDiffers: true }];
  assert.deepEqual(app.hiddenPill([one], all).said, ['Passed: A cut line keeps its last word.', 'Failed: An empty list draws no row.', 'the builder read the hidden files']);
  assert.equal(app.hiddenPill([{ name: 'tests passed' }], all), null);
  const old = { hidden: { files: [{ path: 't/a.test.sh', rc: 0, seconds: 1 }], pass: true } };
  assert.deepEqual(plain(app.hiddenPill([old], [old])), { cls: 'tl-hidden chip-ok', said: ['Passed: t/a.test.sh'], text: 'Hidden tests 1 of 1' });
});
