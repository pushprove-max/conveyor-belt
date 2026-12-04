// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's Check which are fixed (#2741, parts/heals-check.js): the button and its estimate, the check box
// of a running and of a done check, the Fixed, file unchanged tile, the row chips, the detail panel's Last check with
// its two buttons, the chip of an entry the check dropped, and the step cards at phone and tablet width. Shared setup:
// dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, boot, panel, deliver, next, settle, full, cssAt, P, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const REPO = 'https://github.com/example/sample-project';
const DAY = 86400000, SHA = 'abcdef0123456789abcdef0123456789abcdef01';
const H = (x) => `h0000000000${x}`;
const entry = (x, over) => ({ repo: 'sample', repoUrl: REPO, id: H(x), card: `c3-${x}`, issue: 63, url: `${P}/63`, from: 'review', seen: null, sightings: null, area: 'area:board',
  time: iso(T0 - 20 * DAY), effect: 'self-heals', why: 'a slower redraw', heal: 'wait', finding: `[P2] ${x}.js:1 a finding`, ...over });
const RUN = 'a1b2c3d4e5f6', AT = iso(T0 - DAY);
const mark = (verdict, by, more) => ({ check: { run: RUN, time: AT, sha: SHA, verdict, why: `see \`${verdict}.js:4\` on main`, by, ...more } });
// Of a done check: u1 fixed with its file unchanged, o1 open by Haiku, o2 open by Sonnet, n1 unsure; x1 was not checked.
const ENTRIES = [entry('u1', mark('fixed-unchanged', 'sonnet', { file: 'u1.js' })), entry('o1', mark('open', 'haiku')), entry('o2', mark('open', 'sonnet')),
  entry('n1', mark('unsure', 'sonnet')), entry('x1')];
// The entry it dropped: fixed on main, its file changed.
const DROPPED = [entry('d1', { dropped: { time: AT, why: 'fixed' }, check: { run: RUN, time: AT, why: 'the guard at `d1.js:9` stops it' } })];
const DONE = { id: RUN, repo: 'sample', sha: SHA, started: iso(T0 - DAY - 3600000), ended: AT, state: 'done', usd: 3, steps: [{ name: 'haiku', done: 100, of: 100 }, { name: 'sonnet', done: 4, of: 4 }, { name: 'files', done: 2, of: 2 }],
  counts: { fixedDropped: 1, fixedUnchanged: 1, open: 2, unsure: 1 }, models: { haiku: { entries: 100, usd: 1 }, sonnet: { entries: 4, usd: 2 } } };
const RUNNING = { ...DONE, ended: null, state: 'running', started: iso(T0 - 5 * 60000), usd: 0.4, counts: null, steps: [{ name: 'haiku', done: 30, of: 100 }, { name: 'sonnet', done: 0, of: 0 }, { name: 'files', done: 0, of: 0 }] };
const heals = (repo, check, entries = ENTRIES) => ({ repo, repoUrl: REPO, sorted: null, days: 30, areas: [], entries: entries.map((e) => ({ ...e, repo })), dropped: DROPPED, check });
const data = (...lists) => { const d = full(); d.panels.declined.data.heals = lists; return d; };
const page = (w) => panel(w, 'selfheals');
const q = (w, sel) => page(w).querySelector(sel);
const qa = (w, sel) => Array.from(page(w).querySelectorAll(sel));
const btn = (w) => q(w, '.sh-check-btn');
const words = (el) => el.textContent.replace(/\s+/g, ' ').trim();
const open = (...lists) => { const w = boot({ tab: 'selfheals' }); deliver(w, data(...lists)); return w; };

// Bugs it guards: the first click started a check (it costs model time) or said no cost; the estimate ignored the
// last check (or divided by the wrong count); the ask kept the count and cost of the first draw after a refresh; the
// second click posted no heals-check or posted it for no project.
test('Check which are fixed: the first click names the entries and the cost from the last check, the second posts heals-check', async () => {
  const w = open(heals('sample', null));
  assert.equal(words(btn(w)), 'Check which are fixed');
  btn(w).click();
  assert.equal(w.posts.length, 0, 'the first click sends nothing');
  assert.equal(words(btn(w)), 'Click again to check 5 entries (about $0.10)', 'with no check yet: $0.02 an entry');
  btn(w).click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'heals-check', args: [], repo: 'sample' }]);
  assert.equal(btn(w).disabled, true, 'off until the answer comes: a second start is not sent');
  await settle(); await settle();
  assert.equal(q(w, '.sh-note').textContent, 'sent to main', 'the answer shows in the note');
  // A done check of 100 entries for $3.00 makes $0.03 an entry: 5 entries, about $0.15.
  next(w, data(heals('sample', DONE)));
  btn(w).click();
  assert.equal(words(btn(w)), 'Click again to check 5 entries (about $0.15)', 'the estimate of the last check, after a refresh');
  btn(w).click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'heals-check', args: [], repo: 'sample' }]);
});

// Bugs it guards: with two projects shown the button checked one the owner did not pick (Audit's rule); a button armed
// on one project stayed armed after Show changed to another, so its second click started a check of a project the
// first click did not confirm; a refusal of the build machine (a check already running) was not said.
test('Check which are fixed: disabled with two projects shown, disarmed when the project changes, and a refusal shows in the note', async () => {
  const w = open(heals('sample', null), heals('other', null));
  assert.equal(btn(w).disabled, true);
  assert.equal(btn(w).title, 'Show one project (Show, above the tabs) to audit its self-heals.');
  assert.equal(q(w, '.sh-chk').hidden, true, 'no check box with no check');
  next(w, data(heals('sample', null)));
  btn(w).click();
  next(w, data(heals('other', null, ENTRIES.slice(0, 2))));
  assert.equal(words(btn(w)), 'Check which are fixed', 'the arm of the first project is gone');
  btn(w).click();
  assert.equal(w.posts.length, 0, 'the first click after the change only arms the button');
  assert.equal(words(btn(w)), 'Click again to check 2 entries (about $0.04)', 'the ask of the project shown now');
  next(w, data(heals('sample', null)));
  w.reply = { ok: false, status: 400, text: () => Promise.resolve('conveyor: a self-heals check is running, started 2026-11-09T16:00:00Z; no check started') };
  btn(w).click(); btn(w).click();
  await settle(); await settle();
  assert.match(q(w, '.sh-note').textContent, /^Not started: /);
});

// Bugs it guards: a running check showed no steps or the wrong counts, its button still started a check (a second
// one is refused) instead of stopping it, and the box drew no state, commit or cost so far; an armed Stop check stayed
// armed when another check took the place of the one the first click confirmed.
test('Check which are fixed: a running check shows the three step cards with their counts and Stop check', () => {
  const w = open(heals('sample', RUNNING));
  const steps = qa(w, '.sh-chk-step');
  assert.deepEqual(steps.map((s) => [s.dataset.step, words(s.querySelector('.sh-chk-step-name strong')), words(s.querySelector('.sh-chk-step-name .chip'))]),
    [['haiku', '1. Haiku reads each entry', '30 / 100'], ['sonnet', '2. Sonnet reads again', '0 / 0'], ['files', '3. Did the file change?', '0 / 0']]);
  assert.equal(steps[0].querySelector('.meter-fill').style.transform, 'scaleX(0.3)', 'the bar shows 30 of 100');
  assert.deepEqual(qa(w, '.sh-chk-head .chip').map(words), ['Running · 5 min', 'abcdef0', '$0.40 so far']);
  assert.equal(qa(w, '.sh-chk-tiles').length, 0, 'no result tiles while it runs');
  assert.equal(words(btn(w)), 'Stop check');
  btn(w).click();
  next(w, data(heals('sample', { ...RUNNING, id: 'f0f0f0f0f0f0' })));
  assert.equal(words(btn(w)), 'Stop check', 'not armed for the new check');
  btn(w).click();
  assert.equal(w.posts.length, 0, 'the first click of Stop check sends nothing');
  btn(w).click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'heals-check-stop', args: [], repo: 'sample' }]);
});

// A check whose runner ended with no record of how (the snapshot says failed), and a record of a state the Board does
// not know. Bugs it guards: the button stayed Stop check for a check that no longer runs; the reason was not said, or
// was drawn as plain text with its backticks shown; a record of an unknown state drew a box with no state.
test('Check which are fixed: a failed check says why and offers a new check; an unknown state draws no box', () => {
  const w = open(heals('sample', { ...RUNNING, state: 'failed', reason: 'its runner ended: `claude` exited 1' }));
  assert.deepEqual(qa(w, '.sh-chk-head .chip').map(words), ['Failed', 'abcdef0', '$0.40']);
  const why = q(w, '.sh-chk .sh-hint');
  assert.equal(words(why), 'Why it failed: its runner ended: claude exited 1', 'no backtick shown');
  assert.equal(why.querySelector('code') && why.querySelector('code').textContent, 'claude', 'the text in backticks is a code span');
  assert.equal(qa(w, '.sh-chk-step').length, 3, 'the steps show how far it got');
  assert.equal(words(btn(w)), 'Check which are fixed');
  next(w, data(heals('sample', { ...DONE, state: 'paused' })));
  assert.equal(q(w, '.sh-chk').hidden, true);
  assert.equal(q(w, '.sh-check-read').hidden, true, 'no last check line');
});

// Bugs it guards: a done check showed no result tiles or wrong counts; Still open did not split Haiku's from Sonnet's;
// the Fixed, file unchanged tile counted or showed other entries; a row had no check chip, or one with no check got
// one; the Last check missed its verdict, reader, reason or file, or its buttons; the buttons posted another command;
// the dropped entry did not say the check dropped it.
test('Check which are fixed: a done check shows its tiles, the Fixed, file unchanged tile, the row chips and the Last check', async () => {
  const w = open(heals('sample', DONE));
  assert.deepEqual(qa(w, '.sh-chk-tiles .sh-tile').map((t) => [t.dataset.result, t.querySelector('.sh-tile-n').textContent, t.querySelector('.sh-tile-sub').textContent]),
    [['dropped', '1', 'left the list as fixed'], ['unchanged', '1', 'on the list, marked for you'], ['open', '2', '1 Haiku · 1 Sonnet'], ['unsure', '1', 'Sonnet could not tell']]);
  assert.deepEqual(qa(w, '.sh-chk-models dd').map(words), ['100 entries · $1.00', '4 entries · $2.00', '$0.03']);
  assert.match(words(q(w, '.sh-chk-head .chip')), /^Done · .+ · 1 h 00 min$/);
  assert.match(q(w, '.sh-check-read').textContent, /^last check .+, 2 fixed of 100$/);
  const tile = q(w, 'button.sh-tile[data-tile="unchanged"]');
  assert.deepEqual([tile.querySelector('.sh-tile-n').textContent, tile.querySelector('.sh-tile-sub').textContent], ['1', 'the check says fixed; read these']);
  const chips = () => Object.fromEntries(qa(w, '.sh-entries .sh-row').map((r) => [r.dataset.key.slice(-2), Array.from(r.querySelectorAll('.sh-row-meta .chip'), words)]));
  const all = chips();
  assert.deepEqual(all.u1, ['Check: fixed, file unchanged']);
  assert.match(all.o1[0], /^Check: open · .+/);
  assert.match(all.n1[0], /^Check: unsure · .+/);
  assert.deepEqual(all.x1, [], 'no chip for an entry with no check');
  tile.click();
  assert.deepEqual(Object.keys(chips()), ['u1'], 'the tile shows only the entries it counts');
  q(w, '.sh-entries .sh-row').click();
  const last = q(w, '.sh-last-check');
  assert.deepEqual(Array.from(last.querySelectorAll('dt'), words), ['Verdict', 'Read by', 'Why', 'File']);
  const dd = Array.from(last.querySelectorAll('dd'));
  assert.equal(words(dd[0]), 'Fixed, file unchanged');
  assert.match(words(dd[1]), /^Haiku, then Sonnet · .+ · abcdef0$/);
  assert.equal(dd[2].querySelector('code') && dd[2].querySelector('code').textContent, 'fixed-unchanged.js:4', 'the file:line of the reason is a code span');
  assert.ok(!dd[2].textContent.includes('`'), 'no backtick shown');
  assert.equal(words(dd[3]), 'u1.js · no change since the entry');
  const keep = last.querySelector('[data-act="heals-keep"]');
  assert.deepEqual([words(last.querySelector('[data-act="heals-fixed"]')), words(keep)], ['Drop as fixed', 'Keep (clear the mark)']);
  keep.click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'heals', args: ['keep', H('u1')], repo: 'sample' }]);
  assert.equal(q(w, '[data-act="heals-fixed"]').disabled, true, 'Drop as fixed is off until the answer of Keep comes');
  await settle(); await settle();
  const drop = q(w, '[data-act="heals-fixed"]');
  drop.click();
  assert.equal(w.posts.length, 0, 'the first click of Drop as fixed sends nothing');
  drop.click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'heals', args: ['fixed', H('u1')], repo: 'sample' }]);
  q(w, '.sh-dropped-link').click();
  const gone = q(w, '.sh-dropped li');
  assert.deepEqual(Array.from(gone.querySelectorAll('.chip'), words).map((s) => s.replace(/of .+$/, 'of')), ['Fixed on main · check of']);
  assert.equal(words(gone.querySelector('.sh-check-why')), 'Sonnet: the guard at d1.js:9 stops it');
});

// An entry marked open has a Last check with no buttons: bug it guards, Drop as fixed offered for an entry the check
// did not call fixed. With o2 gone from the list since the check (its record still counts 2 open), Still open counts
// what its split counts: bug it guards, the tile said 2 over "1 Haiku · 0 Sonnet".
test('Check which are fixed: the Last check of an open entry has no Drop as fixed or Keep', () => {
  const w = open(heals('sample', DONE, [ENTRIES[1]]));
  const still = q(w, '.sh-chk-tiles [data-result="open"]');
  assert.deepEqual([still.querySelector('.sh-tile-n').textContent, still.querySelector('.sh-tile-sub').textContent], ['1', '1 Haiku · 0 Sonnet']);
  q(w, '.sh-entries .sh-row').click();
  assert.equal(words(q(w, '.sh-last-check dd')), 'Open');
  assert.equal(q(w, '.sh-last-check [data-act="heals-fixed"]'), null);
  assert.equal(q(w, '.sh-last-check [data-act="heals-keep"]'), null);
});

// A stylesheet test: jsdom lays nothing out, so the width is set by the CSS the page gets (cssAt) and the computed
// grid is read. Bug it guards: the three step cards stayed side by side at phone (390 px) and tablet (768 px) width.
// One Board for all three widths: only the stylesheet changes.
test('Check which are fixed: the step cards and the entries stack, and the tiles wrap, at 390 px and 768 px', () => {
  const w = open(heals('sample', RUNNING)), st = w.document.createElement('style');
  w.document.head.append(st);
  const stepColumns = (at) => {
    st.textContent = cssAt(at);
    return [w.getComputedStyle(q(w, '.sh-chk-steps')).gridTemplateColumns, w.getComputedStyle(q(w, '.sh-split')).gridTemplateColumns, w.getComputedStyle(q(w, '.sh-tiles')).gridTemplateColumns];
  };
  for (const at of [390, 768]) assert.deepEqual(stepColumns(at), ['minmax(0px, 1fr)', 'minmax(0px, 1fr)', 'repeat(auto-fit, minmax(170px, 1fr))'], `${at}px window`);
  assert.equal(stepColumns(1200)[0], 'repeat(3, minmax(0px, 1fr))', 'side by side on a wide window');
});
