// SPDX-License-Identifier: Apache-2.0
// The Self-heals check's record as the Board reads and draws it (parts/heals-check.js recOf, fixedOf, docsOf, stepOf, splitOf,
// readBy), called with plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/heals-check.js', import.meta.url), 'utf8');
const parts = {};
vm.runInNewContext(src, { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } } });
// The Board's own num, as parts/heals-page.js gives it to heals-check: its part is built with a use() that keeps the
// helpers given to heals-check and returns an empty part for each other.
let num = null;
const pageSrc = readFileSync(new URL('../../dashboard/parts/heals-page.js', import.meta.url), 'utf8');
vm.runInNewContext(pageSrc, { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; },
  use: (name, deps) => { if (name === 'heals-check') ({ num } = deps); return {}; } } } });
parts['heals-page']();
const { recOf, fixedOf, docsOf, stepOf, splitOf, readBy } = parts['heals-check']({ num });

// Bug it catches: a Board that serves its last good data.js from before the steps were named first and second reads
// models.first and finds none, so it shows "2 fixed of 0", progress at zero, no open split, and credits the first
// reader alone for a second reader's verdict.
test('recOf: a project check with haiku and sonnet names draws the same counts, progress, split and readers', () => {
  const old = {
    state: 'done', usd: 0.18, counts: { fixedDropped: 2, open: 7 },
    steps: [{ name: 'haiku', done: 9, of: 9 }, { name: 'sonnet', done: 2, of: 2 }, { name: 'files', done: 2, of: 2 }],
    models: { haiku: { entries: 9, open: 7, usd: 0.03 }, sonnet: { entries: 2, open: 0, usd: 0.15 } },
  };
  const rec = recOf({ repo: 'r', check: old });
  assert.equal(fixedOf(rec), '2 fixed of 9');
  assert.deepEqual({ ...stepOf(rec, 'first') }, { done: 9, of: 9 });
  assert.deepEqual({ ...stepOf(rec, 'second') }, { done: 2, of: 2 });
  const n = { first: 'Haiku', second: 'Sonnet' };
  assert.equal(splitOf(rec, n), '7 Haiku · 0 Sonnet');
  assert.equal(readBy({ by: 'sonnet' }, n), 'Haiku, then Sonnet');
  assert.equal(readBy({ by: 'haiku' }, n), 'Haiku');
  assert.equal(readBy({ by: 'second' }, n), 'Haiku, then Sonnet');
  // A record with both names keeps the new one's counts.
  assert.equal(fixedOf(recOf({ check: { state: 'done', models: { haiku: { entries: 1 }, first: { entries: 3 } } } })), '0 fixed of 3');
});

// Bug it catches: a last check line that counts the two lists together but never says how many of the fixed entries
// were on the Docs list, or one that names a Docs part ("0 of them docs") for a check that kept none.
test('docsOf: the last check line names the Docs part from counts.docs, and none for a record without it', () => {
  const rec = { state: 'done', counts: { fixedDropped: 3, fixedUnchanged: 2, open: 4, unsure: 0, docs: { fixedDropped: 1, fixedUnchanged: 1, open: 2, unsure: 0 } }, models: { first: { entries: 9 } } };
  assert.equal(`${fixedOf(rec)}${docsOf(rec)}`, '5 fixed of 9, 2 of them docs');
  assert.equal(docsOf({ ...rec, counts: { fixedDropped: 3 } }), '');
  assert.equal(docsOf({ ...rec, counts: { ...rec.counts, docs: [1] } }), '');
});

// The Self-heals steps of the control record and the two runs' estimates, of parts/board-seats.js's seat-menus part
// and parts/heals-fix.js, with plain data.
const seatSrc = readFileSync(new URL('../../dashboard/parts/board-seats.js', import.meta.url), 'utf8');
const fixSrc = readFileSync(new URL('../../dashboard/parts/heals-fix.js', import.meta.url), 'utf8');
vm.runInNewContext(seatSrc + fixSrc, { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } } });
const seats = parts['seat-menus']();
const { estimate, ESTIMATE } = parts['heals-check']({ num, seats });
const fix = parts['heals-fix']({ num, chk: parts['heals-check']({ num, seats }) });
const DEFAULTS = { 'check.first': 'claude-haiku-5-5', 'check.second': 'claude-sonnet-5-5', 'fix.fixer': 'claude-haiku-5-5', 'fix.judge': 'claude-haiku-5-5', 'fix.second': 'claude-opus-5-5' };

test('last run tiles exclude unsure checks, stale drops and ungraded entries from the totals', () => {
  const check = parts['heals-check']({ num, seats });
  const values = (tiles) => Object.fromEntries(tiles);
  assert.deepEqual(values(check.summary({ state: 'done', counts: { fixedDropped: 3, open: 2, fixedUnchanged: 0, unsure: 1 } })),
    { 'Dropped fixed': 3, 'Still present': 2, 'Fixed-unchanged': 0 });
  assert.deepEqual(values(fix.summary({ state: 'done', counts: { judgeLanded: 2, secondLanded: 1, staleDropped: 1 },
    entries: [{ judge: { grade: 'correct' } }, { judge: { grade: 'partial' }, second: {} }, { second: {} }] })),
    { 'Comments fixed': 3, 'Escalated larger': 2, 'Judge rejected': 1 });
  assert.equal(values(fix.summary({ state: 'done', counts: { judgeLanded: 1 } }))['Comments fixed'], null);
});

test('last run tiles hide initial zeros but keep results a stopped fix already landed', () => {
  const check = parts['heals-check']({ num, seats });
  const totals = (tiles) => Object.values(Object.fromEntries(tiles));
  const counts = { fixedDropped: 0, open: 0, fixedUnchanged: 0, judgeLanded: 0, secondLanded: 0 };
  for (const state of ['running', 'failed', 'stopped']) {
    assert.deepEqual(totals(check.summary({ state, counts })), [null, null, null], state);
  }
  for (const state of ['running', 'failed']) {
    assert.deepEqual(totals(fix.summary({ state, counts, entries: [] })), [null, null, null], state);
  }
  assert.deepEqual(totals(fix.summary({ state: 'stopped', counts: { ...counts, judgeLanded: 1 },
    entries: [{ judge: { grade: 'correct' } }] })), [1, 0, 0]);
});

test('saved work excludes mixed legacy grades and files omitted from the kept branch', () => {
  const row = { file: 'a.sh', result: 'open', judge: { grade: 'correct' }, proof: { pass: true } };
  const rec = { landing: [{ step: 'judge', kept: true }], entries: [
    row, { ...row, judge: { grade: 'partial' } }, { ...row, file: 'b.sh', changed: true, step: 'judge' },
    { ...row, file: 'c.sh', changed: true }, { ...row, file: 'd.sh', step: null }] };
  assert.equal(fix.savedCount(rec), 1);
});

test('Not landed omits git ids and Still open counts changed files once and other entries separately', () => {
  const rec = { landing: [{ step: 'judge', landed: true, total: 3, changed: ['a.sh', 'b.sh'], sha: 'abcdef123456' }],
    entries: [...['a.sh', 'a.sh', 'b.sh'].map((file) => ({ file, result: 'open', changed: true })),
      { result: 'open', second: { verdict: 'NOTCOMMENT' } }] };
  assert.equal(fix.notLanded(rec).join(), '2 of 3 files changed on main during the run: a.sh, b.sh');
  assert.equal(fix.tilesOf(rec).find(([key]) => key === 'open')[4], '2 files changed on main, 1 not a comment job');
});

// Bug it catches: the control record's heals is read in the wrong place (heals.check.first is one step, not a flat
// key), a setting with no model counts as set, or a step with none loses the pack's or the engine's default.
test('healsOf: a step set in the control record runs on its cli, model and effort; another on its default', () => {
  const heals = { check: { first: { model: 'gpt-5.5-mini', effort: null } }, fix: { fixer: { model: 'opencode:p/m', effort: 'high' }, judge: { effort: 'low' } } };
  assert.deepEqual({ ...seats.healsOf(heals, DEFAULTS, 'check.first') }, { cli: null, model: 'gpt-5.5-mini', effort: null, set: true });
  assert.deepEqual({ ...seats.healsOf(heals, DEFAULTS, 'fix.fixer') }, { cli: null, model: 'opencode:p/m', effort: 'high', set: true });
  assert.deepEqual({ ...seats.healsOf(heals, DEFAULTS, 'fix.judge') }, { cli: null, model: 'claude-haiku-5-5', effort: null, set: false });
  assert.deepEqual({ ...seats.healsOf(null, null, 'check.second') }, { cli: null, model: null, effort: null, set: false });
  assert.equal(seats.healsAtDefault(heals, DEFAULTS, 'check'), false);
  assert.equal(seats.healsAtDefault({ fix: heals.fix }, DEFAULTS, 'check'), true);
});

// Bug it catches (#3087 review): a step set to its own default model, at no effort or medium, read as off the
// default, so the Board said "no estimate for this model" for a check that runs on the default readers.
test('healsAtDefault: a step set to its default model at the default effort is at the default; another effort is not', () => {
  const at = (o) => seats.healsAtDefault({ check: { second: { model: 'claude-sonnet-5-5', ...o } } }, DEFAULTS, 'check');
  assert.equal(at({}), true);
  assert.equal(at({ effort: 'medium' }), true);
  assert.equal(at({ effort: 'high' }), false);
});

test('healsOf keeps any saved Antigravity fixer and cli instead of dropping to default', () => {
  const heals = { fix: { fixer: { cli: 'antigravity', model: 'gem-1' } } };
  assert.deepEqual({ ...seats.healsOf(heals, DEFAULTS, 'fix.fixer') }, { cli: 'antigravity', model: 'gem-1', effort: null, set: true });
});

// Bug it catches: healsOf returned bare model names when cli was explicitly 'opencode', mismatching ocmark() and
// opencode:-prefixed defaults/estimates (or double-prefixed already-prefixed models).
test('healsOf normalizes explicit opencode cli models with opencode: without double-prefixing', () => {
  const bare = { check: { second: { cli: 'opencode', model: 'openrouter/deepseek/deepseek-v4.1-flash-1017', effort: 'high' } } };
  assert.deepEqual({ ...seats.healsOf(bare, DEFAULTS, 'check.second') },
    { cli: 'opencode', model: 'opencode:openrouter/deepseek/deepseek-v4.1-flash-1017', effort: 'high', set: true });
  assert.equal(seats.healsAtDefault(bare, DEFAULTS, 'check'), false);
  const prefixed = { fix: { fixer: { cli: 'opencode', model: 'opencode:openrouter/vendor/m', effort: null } } };
  assert.deepEqual({ ...seats.healsOf(prefixed, { ...DEFAULTS, 'fix.fixer': 'opencode:openrouter/vendor/m' }, 'fix.fixer') },
    { cli: 'opencode', model: 'opencode:openrouter/vendor/m', effort: null, set: true });
  assert.equal(seats.healsAtDefault(prefixed, { ...DEFAULTS, 'fix.fixer': 'opencode:openrouter/vendor/m' }, 'fix'), true);
});

// Bug it catches (#3917): healsOf dropped a saved fixer not in a legacy list instead of keeping it.
test('healsOf: a saved model not in a legacy list is kept and never dropped to the default', () => {
  const ms = { builder: { choices: ['claude-haiku-5-5'], models: { claude: ['claude-haiku-5-5'] } }, reviewer: { choices: [], models: {} } };
  const heals = { fix: { fixer: { model: 'claude-fable-5-2' } } };
  assert.deepEqual({ ...seats.healsOf(heals, DEFAULTS, 'fix.fixer', ms) }, { cli: null, model: 'claude-fable-5-2', effort: null, set: true });
  assert.equal(seats.healsAtDefault(heals, DEFAULTS, 'fix', ms), false);
});

// Bug it catches (#3087): with a reader set to another model, the check's ask prices it at ESTIMATE, the price of the
// default readers, before any check with it is done; and Fix comments prices a run on another fixer at the pack's
// heals.fix.estimate. Each is null ("no estimate for this model") until a run on those models is done, whose usd an
// entry counts then; a done run on other models (the defaults, before the change) gives no price for the new ones.
test('estimate: the default price only with every step at its default; with another model none until a run on it is done', () => {
  const now = { first: 'gpt-5.5-mini', second: 'claude-sonnet-5-5' }, models = { first: { model: 'gpt-5.5-mini', effort: 'medium', entries: 4 }, second: { model: 'claude-sonnet-5-5', effort: 'medium' } };
  assert.equal(estimate(null, 10, true, now), ESTIMATE * 10);
  assert.equal(estimate(null, 10, false, now), null);
  assert.equal(estimate({ state: 'running', usd: 1, models }, 10, false, now), null);
  assert.equal(estimate({ state: 'done', usd: 0.4, models }, 10, false, now), 1);
  const old = { state: 'done', usd: 0.4, models: { first: { model: 'claude-haiku-5-5', effort: 'medium', entries: 4 }, second: { model: 'claude-sonnet-5-5', effort: 'medium' } } };
  assert.equal(estimate(old, 10, false, now), null);
  // Back at the default after a run on another model: the default price, not that run's.
  assert.equal(estimate({ state: 'done', usd: 0.4, models }, 10, true, { first: 'claude-haiku-5-5', second: 'claude-sonnet-5-5' }), ESTIMATE * 10);
  const part = { estimate: 0.1 }, fnow = { fixer: 'opencode:p/m', judge: 'claude-haiku-5-5', second: 'claude-opus-5-5' };
  assert.equal(fix.estimate(part, 3, true, null), 0.1 * 3);
  assert.equal(fix.estimate(part, 3, false, null, fnow), null);
  const run = { state: 'done', usd: 0.5, models: fnow, efforts: { fixer: '', judge: 'medium', second: 'medium' }, entries: [{ id: 'a' }, { id: 'b' }] };
  assert.equal(fix.estimate(part, 3, false, run, fnow), 0.75);
  assert.equal(fix.estimate(part, 3, false, { ...run, state: 'stopped' }, fnow), null);
  assert.equal(fix.estimate(part, 3, false, { ...run, models: { ...fnow, fixer: 'claude-haiku-5-5' } }, fnow), null);
});

// Bug it catches (hc1ae1ef24bda): effortOf mapped missing effort to null (same as medium), so pre-upgrade check and
// fix records that did not record effort (and could have run at high) matched a medium/default reader and reused the
// old price instead of falling back to the default estimate or no estimate.
test('estimate: a done run gives no price for another effort or when the record did not record effort', () => {
  const models = { first: { model: 'claude-haiku-5-5', entries: 4 }, second: { model: 'claude-sonnet-5-5' } };
  const med = { first: 'claude-haiku-5-5', second: 'claude-sonnet-5-5', efforts: { first: null, second: 'medium' } };
  const high = { first: 'claude-haiku-5-5', second: 'claude-sonnet-5-5', efforts: { first: null, second: 'high' } };
  assert.equal(estimate({ state: 'done', usd: 0.4, models }, 10, true, med), ESTIMATE * 10, 'pre-upgrade check with no recorded effort falls back to default estimate');
  assert.equal(estimate({ state: 'done', usd: 0.4, models }, 10, false, high), null, 'pre-upgrade check with no recorded effort gives no price for high');
  const ranHigh = { first: { ...models.first, effort: 'medium' }, second: { ...models.second, effort: 'high' } };
  assert.equal(estimate({ state: 'done', usd: 0.4, models: ranHigh }, 10, false, high), 1, 'a run at high prices the next one at high');
  assert.equal(estimate({ state: 'done', usd: 0.4, models: ranHigh }, 10, true, med), ESTIMATE * 10, 'a run at high does not price a run at medium');
  const fnow = { fixer: 'claude-haiku-5-5', judge: 'claude-haiku-5-5', second: 'claude-opus-5-5' }, part = { estimate: 0.1 };
  const legacyFix = { state: 'done', usd: 0.5, models: fnow, entries: [{ id: 'a' }, { id: 'b' }] };
  assert.equal(fix.estimate(part, 3, false, legacyFix, { ...fnow, efforts: { fixer: null, judge: null, second: 'medium' } }), null, 'pre-upgrade fix with no recorded efforts gives no price');
  const run = { state: 'done', usd: 0.5, models: fnow, efforts: { fixer: 'medium', judge: 'medium', second: 'medium' }, entries: [{ id: 'a' }, { id: 'b' }] };
  assert.equal(fix.estimate(part, 3, false, run, { ...fnow, efforts: { second: 'high' } }), null);
  assert.equal(fix.estimate(part, 3, false, { ...run, efforts: { ...run.efforts, second: 'high' } }, { ...fnow, efforts: { second: 'high' } }), 0.75);
});

// Bug it catches: a check done before the record kept each reader's open count showed no split under Still open,
// though every entry it marked open was still on the list with its reader; one that left the list gives no split.
test('splitOf: a record with no split counts it from its open entries while they are all on the list', () => {
  const rec = recOf({ repo: 'r', check: { id: 'k1', state: 'done', counts: { open: 2 }, models: { first: { model: 'claude-haiku-5-5' }, second: { model: 'claude-sonnet-5-5' } } } });
  const mark = (by, run = 'k1') => ({ check: { run, verdict: 'open', by } });
  const n = { first: 'Haiku', second: 'Sonnet' };
  assert.equal(splitOf(rec, n, [mark('first'), mark('second'), mark('first', 'k0')]), '1 Haiku · 1 Sonnet');
  assert.equal(splitOf(rec, n, [mark('first')]), '', 'one open entry left the list');
});

// Bug it catches (#3087 review): the check's results named the readers chosen since, not the ones that did the work.
test('namesOf: a check names the models its record ran on, and a reader it keeps none of as the first or second reader', () => {
  const { namesOf } = parts['heals-check']({ num, seats });
  assert.deepEqual({ ...namesOf({ models: { first: { model: 'claude-haiku-5-5' }, second: { model: 'gpt-6-astra' } } }) }, { first: 'Haiku', second: 'gpt-6-astra' });
  assert.deepEqual({ ...namesOf({ models: { first: { entries: 3 } } }) }, { first: 'the first reader', second: 'the second reader' });
});

// Bug it catches: a check dropped an entry as fixed, then a second check started and wrote over the project's record; the
// dropped entry's run id no longer matched it, so its Dropped entries line and Last check said "the second reader".
test('checkNamesOf: an entry checked by an earlier run keeps its readers\' names once another check is the record', () => {
  const { checkNamesOf } = parts['heals-check']({ num, seats });
  const c = { run: 'r1', why: 'gone', models: { first: { model: 'claude-haiku-5-5' }, second: { model: 'claude-sonnet-5-5' } } };
  const later = { id: 'r2', state: 'running', models: { first: { model: 'gpt-6-astra' }, second: { model: 'gpt-6-astra' } } };
  assert.deepEqual({ ...checkNamesOf(c, later) }, { first: 'Haiku', second: 'Sonnet' });
  // An entry checked before entries kept the models: its own run's record while it is still the record, else no names.
  const old = { run: 'r1', why: 'gone' };
  assert.deepEqual({ ...checkNamesOf(old, { ...later, id: 'r1' }) }, { first: 'gpt-6-astra', second: 'gpt-6-astra' });
  assert.deepEqual({ ...checkNamesOf(old, later) }, { first: 'the first reader', second: 'the second reader' });
});

// Bug it catches: a fix run step whose landing had nothing to land (main held its change) counted as a commit on main,
// so the run's Landed as said "1 commit on main" for a run that landed none. Bug it also catches (self-heals entry
// h06ec9af65e04): a pre-update no-op record kept main's starting sha with no nothing flag and counted as 1 commit.
test('commitsOf: a fix run counts the commits it landed, not a step with nothing to land or a failed one', () => {
  const landing = [{ step: 'judge', landed: true, sha: 'abc1234' }, { step: 'second', landed: true, nothing: true }];
  assert.equal(fix.commitsOf({ landing }), 1);
  assert.equal(fix.commitsOf({ landing: [landing[1], { step: 'judge', landed: false, reason: 'lint' }] }), 0);
  assert.equal(fix.commitsOf({ sha: 'abc1234567890', landing: [{ step: 'judge', landed: true, sha: 'abc1234' }] }), 0, 'a landing sha that matches the run start sha made no new commit');
  assert.equal(fix.commitsOf({ sha: 'def9999999999', landing: [{ step: 'judge', landed: true, sha: 'abc1234' }] }), 1, 'a distinct landing sha counts');
});

// Bug it catches: an entry whose step had nothing to land (main held its change) showed the chip Landed, for a run
// that landed no commit; its mark keeps nothing: true after a later run replaces the line.
test('chipsOf: a fixed entry with nothing to land says Already on main, not Landed', () => {
  const line = { judge: { grade: 'correct', model: 'claude-haiku-5-5' }, nothing: true };
  assert.equal(JSON.stringify(fix.chipsOf({ result: 'fixed' }, line)), '[["Already on main","ok"]]');
  assert.equal(JSON.stringify(fix.chipsOf({ result: 'fixed', nothing: true }, null)), '[["Already on main","ok"]]');
  assert.equal(fix.chipsOf({ result: 'fixed' }, { judge: line.judge })[0][0].startsWith('Landed'), true);
});
