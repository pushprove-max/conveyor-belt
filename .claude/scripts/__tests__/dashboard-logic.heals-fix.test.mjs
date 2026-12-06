// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's Fix comments with Haiku as data, with no page (parts/heals-fix.js): which entries a run takes,
// its estimate, an entry's chips, the result tiles and the cost lines. That the page draws them:
// dashboard-view.ct2-heals-fix.test.mjs.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { test } from 'node:test';

const SRC = fs.readFileSync(new URL('../../dashboard/parts/heals-fix.js', import.meta.url), 'utf8');
const { fixable, short, estimate, chipsOf, tilesOf, costsOf } = (() => {
  let make = null;
  new Function('window', SRC)({ DASH_APP: { part: (name, f) => { make = f; } } });
  return make();
})();
const MODELS = { fixer: 'claude-haiku-5-5', judge: 'claude-haiku-5-5', second: 'claude-opus-5-5' };
const row = (id, finding = '[P3] a.js:4 The comment says 5') => ({ e: { id, effect: 'cleanup', finding }, place: 'a.js:4' });

// Bug it catches: the armed button counted entries the command does not take, as a cleanup whose file is not on main
// that the page's own reading of the finding took; or counted one the snapshot's part names but the page has hidden.
test('fixable: the rows whose id the fixable part names alone; null when it gives no ids', () => {
  const rows = [row('h1'), row('h2'), row('h3'), null, { e: null }];
  assert.deepEqual(fixable(rows, { ids: ['h3', 'h1', 'h9'] }).map((r) => r.e.id), ['h1', 'h3']);
  assert.deepEqual(fixable(rows, { ids: [] }), []);
  assert.deepEqual(fixable([], { ids: ['h1'] }), []);
  assert.equal(fixable(rows, { ids: null }), null, 'git could not list main');
  assert.equal(fixable(rows, null), null, 'a snapshot with no part');
});

// Bug it catches: the ask priced a run at $0.10 an entry (or from the last run) when the pack's heals.fix.estimate,
// which `heals fix` prices by, says another price; or priced it at 0 when the part gives none.
test('estimate: the count times the part\'s estimate; null with no number', () => {
  assert.equal(estimate({ estimate: 0.25 }, 2), 0.5);
  assert.equal(estimate({ estimate: 0.1 }, 0), 0);
  assert.equal(estimate({ estimate: null }, 2), null);
  assert.equal(estimate({ estimate: '0.25' }, 2), null);
  assert.equal(estimate(null, 2), null);
});

// Bug it catches: a step or tile named the whole id ("1. claude-haiku-5-5 fixes"), or a model of another name nothing.
test('short: a Claude model id is named by its family, another id as it is', () => {
  assert.equal(short('claude-haiku-5-5'), 'Haiku');
  assert.equal(short('claude-opus-5-5'), 'Opus');
  assert.equal(short('gpt-9'), 'gpt-9');
  assert.equal(short(undefined), 'the model');
});

// Bug it catches: an entry the second model fixed showed as passed by the judge (or the other way), an already fixed
// entry did not say who agreed, a NOTCOMMENT entry did not say why it stays, or the judge's grade that sent an entry on
// was not shown; a mark of a result the page does not know drew a chip.
test('chipsOf: the result of each mark, the second model\'s yes and a grade other than correct', () => {
  const fixer = { model: MODELS.fixer, verdict: 'FIXED' };
  assert.deepEqual(chipsOf({ result: 'fixed' }, { fixer, judge: { model: MODELS.judge, grade: 'correct' }, second: null }), [['Landed · Haiku, judged', 'ok']]);
  assert.deepEqual(chipsOf({ result: 'fixed' }, { fixer, judge: { model: MODELS.judge, grade: 'false' }, second: { model: MODELS.second, verdict: 'FIXED', proof: { pass: true } } }),
    [['Landed · fixed by Opus', 'info'], ['Judge: not true', 'warn']]);
  assert.deepEqual(chipsOf({ result: 'stale' }, { second: { model: MODELS.second, verdict: 'STALE' } }), [['Already fixed · dropped', 'ok'], ['Opus agreed', 'quiet']]);
  assert.deepEqual(chipsOf({ result: 'open' }, { judge: { grade: 'partial' }, second: { model: MODELS.second, verdict: 'NOTCOMMENT' } }),
    [['Still open · not a comment job', 'warn'], ['Judge: partly right', 'warn']]);
  assert.deepEqual(chipsOf({ result: 'open' }, null), [['Still open', 'warn']], 'a mark of an older run, with no line');
  // A newer run replaced the line of the run that landed it: the judge must not be credited for a second model's change.
  assert.deepEqual(chipsOf({ result: 'fixed' }, null), [['Landed', 'ok']]);
  assert.deepEqual(chipsOf({ result: 'fixed' }, { fixer, judge: null, second: null }), [['Landed', 'ok']], 'a line that names no step that landed it');
  assert.deepEqual(chipsOf({ result: 'landed' }, null), []);
  assert.deepEqual(chipsOf(null, null), []);
});

// Bug it catches: a tile read another count of the record, or a record with no counts (a stopped run before its
// marks) drew no number.
test('tilesOf: the four tiles from the record\'s counts, 0 for a count it lacks', () => {
  const t = tilesOf({ models: MODELS, counts: { judgeLanded: 262, secondLanded: 118, staleDropped: 21, open: 14 } });
  assert.deepEqual(t.map(([k, label, , n]) => [k, label, n]), [['judge', 'Landed after the Haiku judge', 262], ['second', 'Landed, fixed by Opus', 118], ['stale', 'Already fixed, dropped', 21], ['open', 'Still open', 14]]);
  assert.deepEqual(tilesOf({ models: MODELS, counts: null }).map((x) => x[3]), [0, 0, 0, 0]);
});

// Bug it catches: the Still open tile said "not a comment job, or a check failed" of a run that stopped before the
// second model took its entries, or whose landing failed; it must name the causes its lines and landing hold.
test('tilesOf: the Still open tile names why the run\'s entries stay open', () => {
  const sub = (rec) => tilesOf({ models: MODELS, ...rec })[3][4];
  const notcomment = { id: 'h1', result: 'open', second: { verdict: 'NOTCOMMENT' } };
  const failed = { id: 'h2', result: 'open', second: { verdict: 'FIXED', proof: { pass: false } } };
  const untaken = { id: 'h3', result: 'open', fixer: { verdict: 'STALE' }, second: null };
  assert.equal(sub({ state: 'stopped', entries: [untaken] }), 'stopped before the second model took it');
  assert.equal(sub({ state: 'done', entries: [{ ...untaken, judge: { grade: 'correct' } }], landing: [{ step: 'judge', landed: false, reason: 'lint' }] }), 'a landing failed');
  assert.equal(sub({ state: 'done', entries: [notcomment, failed, { id: 'h4', result: 'open', second: { verdict: null } }, { id: 'h5', result: 'fixed', second: { verdict: 'NOTCOMMENT' } }] }),
    'not a comment job, a check failed, the second model gave no verdict');
  assert.equal(sub({ state: 'done', entries: [{ id: 'h1', result: 'fixed' }] }), 'none');
  assert.equal(sub({ state: 'done', entries: [untaken] }), 'each entry says why');
});

// Bug it catches (review follow-ups of #2973): a FIXED answer that changed nothing runs no check (healsfixsecond(),
// lib/healsfix.sh, gives its line no proof), yet the Still open tile said "a check failed" of it.
test('tilesOf: the Still open tile says the second model changed nothing of a FIXED line with no proof', () => {
  const sub = (rec) => tilesOf({ models: MODELS, state: 'done', ...rec })[3][4];
  const same = { id: 'h1', result: 'open', second: { verdict: 'FIXED', proof: null } };
  const failed = { id: 'h2', result: 'open', second: { verdict: 'FIXED', proof: { pass: false } } };
  assert.equal(sub({ entries: [same] }), 'the second model changed nothing');
  assert.equal(sub({ entries: [same, failed] }), 'a check failed, the second model changed nothing');
});

// Bug it catches: the fixer's usd was summed from its lines, which each name the whole session's usd (up to 10
// entries a session), so it counted a session once for each entry; or an unknown usd showed as 0.
test('costsOf: the fixer\'s usd is the run\'s less the judge\'s and the second\'s, which are one entry a session', () => {
  const lines = [{ id: 'h1', fixer: { verdict: 'FIXED', usd: 0.2 }, judge: { grade: 'correct', usd: 0.01 }, second: null },
    { id: 'h2', fixer: { verdict: 'FIXED', usd: 0.2 }, judge: { grade: 'partial', usd: 0.02 }, second: { verdict: 'FIXED', usd: 0.3 } },
    { id: 'h3', fixer: { verdict: 'STALE', usd: 0.2 }, judge: null, second: { verdict: 'STALE', usd: 0.25 } }];
  const c = costsOf({ models: MODELS, usd: 0.8, entries: lines });
  assert.deepEqual([c.fixer.fixed, c.judge.judged, c.second.entries], [2, 2, 2]);
  assert.equal(c.judge.usd.toFixed(2), '0.03');
  assert.equal(c.second.usd.toFixed(2), '0.55');
  assert.equal(c.fixer.usd.toFixed(2), '0.22', 'one fixer session of $0.20 and its share of the rest, not 3 x $0.20');
  assert.equal(c.perEntry.toFixed(4), '0.2667');
  const unknown = costsOf({ models: MODELS, usd: 0.8, entries: [{ id: 'h1', judge: { usd: null } }] });
  assert.equal(unknown.judge.usd, null);
  assert.equal(unknown.fixer.usd, null, 'not the whole run');
  assert.equal(costsOf({ models: MODELS, usd: null, entries: [] }).perEntry, null);
});
