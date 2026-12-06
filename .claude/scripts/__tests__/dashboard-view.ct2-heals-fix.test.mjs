// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Self-heals page (index.html) in jsdom: Fix comments with Haiku (parts/heals-fix.js), its button's
// three states, its run box with four steps while a run is on, and after a run its four tiles, its cost lines and an
// entry's chip with the comment before and after. Its rules as data: dashboard-logic.heals-fix.test.mjs. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { T0, iso, panel, deliver, next, settle, full, P, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const REPO = 'https://github.com/example/sample-project';
const DAY = 86400000;
const SHA = 'abcdef0123456789abcdef0123456789abcdef01', RUN = 'a1b2c3d4e5f6', AT = iso(T0 - DAY);
const MODELS = { fixer: 'claude-haiku-5-5', judge: 'claude-haiku-5-5', second: 'claude-opus-5-5' };
const entry = (id, finding, over) => ({ repo: 'sample', repoUrl: REPO, id, card: `c3-${id.slice(-2)}`, issue: 63, url: `${P}/63`, from: 'review', seen: null, sightings: null,
  area: 'area:board', time: iso(T0 - 5 * DAY), effect: 'cleanup', why: 'the text is wrong until the next turn', finding, ...over });
// Two entries a run takes (c1, c2), one cleanup about code and one harm entry that names a comment: neither is taken;
// and m1, a comment cleanup whose file main lacks: the snapshot's fixable part (FIX) leaves it out, so the page must too.
const ENTRIES = [entry('h00000000000c1', '[P3] a.js:4 The comment says the cap is 5.'), entry('h00000000000c2', '[P3] b.sh:9 The header says it reads c.sh.'),
  entry('h00000000000k1', '[P3] k.js:2 A dead branch.'), entry('h00000000000r1', '[P2] r.js:3 The comment hides a race.', { effect: 'harm' }),
  entry('h00000000000m1', '[P3] gone.js:3 The comment says 5.')];
const FIX = { ids: ['h00000000000c1', 'h00000000000c2'], estimate: 0.25 };  // the pack's heals.fix.estimate is $0.25
// After a run: d1 landed after the judge and left the list; o1 stays open, its fix needs code.
const D1 = entry('h00000000000d1', '[P3] d.js:4 The comment says the cap is 5.', { dropped: { time: AT, why: 'fixed' }, fix: { run: RUN, result: 'fixed', why: 'the judge graded the change correct' } });
const O1 = entry('h00000000000o1', '[P3] o.js:7 The comment names `run()`.', { fix: { run: RUN, result: 'open', why: 'its fix needs a change of `run()` itself' } });
const LINES = [{ id: D1.id, file: 'd.js', fixer: { model: MODELS.fixer, verdict: 'FIXED', usd: 0.02 }, proof: { pass: true }, judge: { model: MODELS.judge, grade: 'correct', usd: 0.01 }, second: null,
  result: 'fixed', old: ['// the cap is 5'], new: ['// the cap is 10 (CAP in d.js)'] },
{ id: O1.id, file: 'o.js', fixer: { model: MODELS.fixer, verdict: 'NOTCOMMENT', usd: 0.02 }, proof: null, judge: null, second: { model: MODELS.second, verdict: 'NOTCOMMENT', usd: 0.3, proof: { pass: false } },
  result: 'open', old: [], new: [] }];
const RUNNING = { id: RUN, repo: 'sample', sha: SHA, started: iso(T0 - 5 * 60000), ended: null, state: 'running', pid: 4242, models: MODELS, usd: 0.4, landing: [], counts: { judgeLanded: 0, secondLanded: 0, staleDropped: 0, open: 0 },
  steps: [{ name: 'fixer', done: 2, of: 2 }, { name: 'checks', done: 1, of: 2 }, { name: 'judge', done: 0, of: 1 }, { name: 'second', done: 0, of: 0 }], entries: [] };
const DONE = { ...RUNNING, ended: AT, started: iso(T0 - DAY - 3600000), state: 'done', usd: 0.35, landing: [{ step: 'judge', branch: `heals-fix/${RUN}/judge`, landed: true, sha: '0b28667' }],
  counts: { judgeLanded: 1, secondLanded: 0, staleDropped: 0, open: 1 }, steps: RUNNING.steps.map((s) => ({ ...s, done: s.of })), entries: LINES };
const listOf = (fix, entries = ENTRIES, dropped = [], fixable = FIX) => ({ repo: 'sample', repoUrl: REPO, sorted: null, days: 30, areas: [], entries, dropped, check: null, fix, fixable });
const lists = (...ls) => { const d = full(); d.panels.declined.data.heals = ls; return d; };
const open = (...ls) => { const w = v2({ tab: 'selfheals' }); deliver(w, lists(...ls)); return w; };
const q = (w, sel) => panel(w, 'selfheals').querySelector(sel);
const qa = (w, sel) => Array.from(panel(w, 'selfheals').querySelectorAll(sel));
const words = (el) => el.textContent.replace(/\s+/g, ' ').trim();
const btn = (w) => q(w, '.sh-fixrun-btn');

// Bugs it guards: the first click started a run (it costs model time) or named no count or cost; the count took a
// harm entry or a cleanup about code; the second click posted no heals-fix, or the stop of a running run named no run
// (it stopped a run started since from the CLI); with no entry to take the button stayed active and sent a start the
// command refuses.
test('v2 Fix comments with Haiku: the armed ask, Stop the fix run of the run shown, and off with no entry to take', async () => {
  const w = open(listOf(null));
  assert.equal(words(btn(w)), 'Fix comments with Haiku');
  assert.equal(words(q(w, '.sh-fixrun-read')), '2 open comment and doc entries');
  btn(w).click();
  assert.equal(w.posts.length, 0, 'the first click sends nothing');
  assert.equal(words(btn(w)), 'Click again to fix 2 comment entries (about $0.50)', 'the part\'s ids alone, at the pack\'s $0.25 an entry');
  btn(w).click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'heals-fix', args: [], repo: 'sample' }]);
  assert.equal(btn(w).disabled, true, 'off until the answer comes: a second start is not sent');
  await settle(); await settle();
  next(w, lists(listOf(RUNNING)));
  assert.equal(words(btn(w)), 'Stop the fix run');
  btn(w).click();
  assert.equal(w.posts.length, 0, 'the first click of Stop sends nothing');
  btn(w).click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'heals-fix-stop', args: [RUN], repo: 'sample' }]);
  next(w, lists(listOf(null, ENTRIES.slice(2), [], { ids: [], estimate: 0.25 })));
  assert.equal(words(btn(w)), 'No comment or doc entry is open');
  assert.equal(btn(w).disabled, true);
  btn(w).click();
  assert.equal(w.posts.length, 0, 'an inactive button sends nothing');
  assert.equal(q(w, '.sh-fixrun-read').hidden, true);
});

// Bugs it guards: a running run showed no step cards, three (the check's), the wrong counts, or no time, commit or cost
// so far; the box showed result tiles before the run ended; the check's box took the fix's record.
test('v2 Fix comments with Haiku: a running run shows the box with four steps, the time, main\'s commit and the cost so far', () => {
  const w = open(listOf(RUNNING));
  const box = q(w, '.sh-fixrun');
  assert.equal(box.hidden, false);
  assert.equal(q(w, '.sh-chk:not(.sh-fixrun)').hidden, true, 'no check box with no check');
  assert.deepEqual(Array.from(box.querySelectorAll('.sh-chk-step'), (s) => [s.dataset.step, words(s.querySelector('.sh-chk-step-name strong')), words(s.querySelector('.sh-chk-step-name .chip'))]),
    [['fixer', '1. Haiku fixes', '2 / 2'], ['checks', '2. No code changed?', '1 / 2 files'], ['judge', '3. Haiku judges', '0 / 1'], ['second', '4. Opus takes the rest', '0 / 0 so far']]);
  assert.equal(box.querySelector('[data-step="checks"] .meter-fill').style.transform, 'scaleX(0.5)');
  assert.deepEqual(Array.from(box.querySelectorAll('.sh-chk-head .chip'), words), ['Running · 5 min', 'main abcdef0', '$0.40 so far']);
  assert.equal(box.querySelectorAll('.sh-tile').length, 0, 'no result tiles while it runs');
});

// Bugs it guards: a done run showed no tiles or the wrong counts, no cost lines (or the fixer's usd counted once for
// each entry of its session); the entry it landed did not say how, or showed no comment before and after; the entry it
// left open had no chip saying why it stays.
test('v2 Fix comments with Haiku: after a run, the four tiles, the cost lines, and an entry\'s chip with the comment before and after', () => {
  const w = open(listOf(DONE, [...ENTRIES, O1], [D1]));
  const box = q(w, '.sh-fixrun');
  assert.deepEqual(Array.from(box.querySelectorAll('.sh-tile'), (t) => [t.dataset.result, words(t.querySelector('.sh-tile-label')), words(t.querySelector('.sh-tile-n'))]),
    [['judge', 'Landed after the Haiku judge', '1'], ['second', 'Landed, fixed by Opus', '0'], ['stale', 'Already fixed, dropped', '0'], ['open', 'Still open', '1']]);
  assert.equal(box.querySelectorAll('.sh-chk-step').length, 0, 'no step cards once done');
  const costs = Array.from(box.querySelectorAll('.sh-fixrun-costs dt'), (dt) => [words(dt), words(dt.nextElementSibling)]);
  assert.deepEqual(costs, [['Haiku', '1 fixed · 1 judged · $0.05'], ['Opus', '1 entry · $0.30'], ['Per entry', '$0.17'], ['Landed as', '1 commit on main, comment and doc text only']]);
  assert.match(words(q(w, '.sh-fixrun-read')), /^last fix run .*: 1 landed of 2$/);
  const row = qa(w, '.sh-row').find((r) => r.textContent.includes('o.js:7'));
  assert.ok(row, 'the open entry is listed');
  assert.ok(Array.from(row.querySelectorAll('.chip'), words).includes('Still open · not a comment job'));
  // The landed entry shows in the run's box at once, as the mockup draws it, not only behind Dropped entries.
  assert.equal(q(w, '.sh-dropped-link').getAttribute('aria-expanded'), 'false');
  const gone = Array.from(box.querySelectorAll('.sh-fixrun-rows > li')).find((li) => li.textContent.includes('d.js:4'));
  assert.ok(gone, 'the landed entry is in the run\'s rows');
  assert.ok(Array.from(gone.querySelectorAll('.chip'), words).includes('Landed · Haiku, judged'));
  const cmp = Array.from(gone.querySelectorAll('.sh-fixrun-cmp dt'), (dt) => [words(dt), Array.from(dt.nextElementSibling.querySelectorAll('code'), words)]);
  assert.deepEqual(cmp, [['Was', ['// the cap is 5']], ['Now', ['// the cap is 10 (CAP in d.js)']]]);
  assert.ok(gone.querySelector('.sh-fixrun-was'), 'the comment before is the struck one');
});
