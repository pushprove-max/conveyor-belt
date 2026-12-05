// SPDX-License-Identifier: Apache-2.0
// The Card Inspector's summary on Control Tower v2 (parts/belt-inspect.js summary, panels/belt.js inspectLines) in
// jsdom: a belt card's full live line (the time in the step, "now: ...", its model replies and the time since its last
// output, counting on), its wait, hold and blocked lines, "Review N passed" and "Back to Build" with its reason, while
// its Reviews tab keeps the review list with the judge chips, "Fix loop ended" and the judge's sentence. The main
// screen's rows show none of these (dashboard-view.ct2-belt-row.test.mjs). Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { T0, iso, deliver, next, full, panel, trackOf, counts, tick, cases } from './dashboard-view.helpers.mjs';
import { v2, $, flat, key } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const BACK = 'main changed lib/a.sh under it';
// Three cards on the belt: c3-63 runs a step with its live fields, has two reviews the judge read (the second ended the
// fix loop), is back in Build after a landing conflict and waits behind #41; c4-5 waits on #12 and took a slot beyond
// the cap (a hold); c5-7 passed review 3 and its push failed (blocked). action: c3-63's live command.
function snap(action = 'Bash: npm test') {
  const d = full(), [a, b] = d.panels.belt.data.cards;
  Object.assign(a, {
    live: { action, turns: 3, lastOutputAt: iso(T0 - 8000) }, gaveWay: 41,
    reviews: [
      { round: 1, verdict: 'NO-GO', counts: counts(0, 1, 2, 0), judge: { ran: true, accepted: 2, declined: 1, outside: 0, selfheals: 0 } },
      { round: 2, verdict: 'NO-GO', counts: counts(0, 0, 1, 1), judge: { ran: true, accepted: 1, declined: 1, outside: 0, selfheals: 0 }, loopEnd: { stop: 'repeat', own: 2 } }],
    track: trackOf('>+-+..', 'rebuilding after a conflict', { back: { reason: BACK }, since: iso(T0 - 180000) }),
  });
  Object.assign(b, { step: 'waiting', waitsOn: { issue: 12, state: 'landing' }, beyond: 'control now', track: trackOf('++++>.', 'waiting', {}) });
  d.panels.belt.data.cards.push({ ...b, card: 'c5-7', issue: 7, title: 'Push it', step: 'push', waitsOn: null, beyond: null,
    track: trackOf('+++++>', 'pushing', { reason: 'the remote refused the push', lastReview: { round: 3, verdict: 'GO' } }) });
  return d;
}
function page() {
  const w = v2({ tab: 'overview' });
  deliver(w, snap());
  return w;
}
const insp = (w) => $(w, '#card-inspect');
const row = (w, key) => panel(w, 'belt').querySelector(`li[data-key="${key}"]`);
const open = (w, key) => { row(w, key).querySelector('[data-act="inspect"]').click(); return insp(w).querySelector('.insp-card'); };
const chips = (el) => Array.from(el.querySelectorAll('.chip'), (c) => [flat(c), c.className]);

// Bug it catches: the Inspector shows no live line, or a cut one (no "now: ...", no model replies, no "since its last
// output"), so a card's live state is lost once the row no longer shows it; or its "since its last output" stands
// still while the Inspector is open (the panel's tick counts on the rows only).
test('the summary has the full live line, and its time since the last output counts on', () => {
  const w = page(), sum = open(w, 'sample:c3-63'), line = sum.querySelector('.insp-live');
  assert.ok(line, 'a live line in the summary');
  assert.deepEqual(Array.from(line.children, flat), ['3 min in this step', 'now: running a command', '3 model replies', '8 s since its last output']);
  assert.equal(line.querySelector('button.live-action').dataset.act, 'live-activity');
  tick(w, 5000);
  assert.equal(flat(line.querySelector('time.live-quiet')), '13 s since its last output');
});

// Bug it catches: a card back in Build after a landing conflict whose Inspector says only its stage, with no "Back to
// Build" and no reason why (#2958).
test('a card back in Build: the summary has Back to Build and its reason, in the warning colour', () => {
  const w = page(), sum = open(w, 'sample:c3-63');
  assert.deepEqual(chips(sum.querySelector('.insp-now')), [['Back to Build', 'chip chip-warn'], [BACK, 'chip chip-warn']]);
});

// Bug it catches: a waiting or held card whose Inspector does not say what it waits on or why it holds a slot (#2956);
// or a card with no live fields that shows a stale or empty "now:" in its live line.
test('a waiting card: the summary says what it waits on, and its slot beyond the cap', () => {
  const w = page(), sum = open(w, 'widgetshop:c4-5');
  assert.deepEqual(Array.from(sum.querySelector('.insp-live').children, flat), ['5 min in this step']);
  assert.deepEqual(chips(sum.querySelector('.insp-now')), [['Waiting on #12 (landing)', 'chip chip-info']]);
  assert.ok(chips(sum.querySelector('.insp-top')).some(([t]) => t === 'beyond the cap: control now'), flat(sum.querySelector('.insp-top')));
});

// Bug it catches: a blocked card whose Inspector does not say why (its push failed), or one that drops the chip of
// its last review's result (#2958).
test('a blocked push: the summary has Review 3 passed, the step in the bad colour and Push failed with its reason', () => {
  const w = page(), sum = open(w, 'widgetshop:c5-7');
  assert.deepEqual(chips(sum.querySelector('.insp-now')), [['Review 3 passed', 'chip chip-ok'], ['Pushing', 'chip chip-bad']]);
  assert.equal(flat(sum.querySelector('.insp-live .failed')), 'Push failed: the remote refused the push');
});

// Bug it catches: one card's Inspector that drops one of its parts: the Reviews tab losing the review list, the judge
// chips or "Fix loop ended" once the summary holds the live line, or the summary losing the live line or the wait line
// while the Reviews tab shows; or the Reviews tab losing the judge's sentence once the row no longer draws reviews.
test('one card\'s Inspector has its reviews with judge chips and Fix loop ended, the judge\'s sentence, its full live line and its wait line', () => {
  const w = page(), sum = open(w, 'sample:c3-63');
  insp(w).querySelector('.insp-tabs [data-tab="reviews"]').click();
  assert.deepEqual(Array.from(sum.querySelector('.insp-live').children, flat), ['3 min in this step', 'now: running a command', '3 model replies', '8 s since its last output']);
  assert.deepEqual(chips(sum.querySelector('.insp-top')).filter(([t]) => t.startsWith('Waiting')), [['Waiting behind #41', 'chip chip-warn']]);
  const reviews = insp(w).querySelectorAll('.insp-review');
  assert.equal(reviews.length, 2);
  assert.deepEqual(Array.from(reviews[0].querySelectorAll('.insp-judge [data-sort]'), (b) => b.dataset.sort), ['accepted', 'declined']);
  assert.equal(flat(reviews[1].lastElementChild), 'Fix loop ended: a fixed finding came back, all findings P2 or P3 (2 reviews)');
  // Once, above the reviews, and still once after another tab and back.
  const said = () => Array.from(insp(w).querySelectorAll('.insp-judge-help'), flat);
  assert.deepEqual(said(), ['The judge decides which review findings the builder must fix.']);
  assert.equal(reviews[0].previousElementSibling.classList.contains('insp-judge-help'), true);
  insp(w).querySelector('.insp-tabs [data-tab="steps"]').click();
  insp(w).querySelector('.insp-tabs [data-tab="reviews"]').click();
  assert.deepEqual(said(), ['The judge decides which review findings the builder must fix.']);
  assert.equal(insp(w).querySelector('.insp-review').previousElementSibling.classList.contains('insp-judge-help'), true);
});

// Bug it catches: Esc after Live Activity, opened from the Inspector's "now:", gives the focus to that "now:" (hidden
// with the Inspector, or replaced when Open Card Inspector draws it again), so the keyboard is lost; it must go back
// to the row's Inspect that opened the Inspector.
test('Esc after Live Activity from the Inspector\'s now:, and after Open Card Inspector, gives the focus back to the row\'s Inspect', () => {
  const w = page(), go = row(w, 'sample:c3-63').querySelector('[data-act="inspect"]');
  const now = () => open(w, 'sample:c3-63').querySelector('.insp-live [data-act="live-activity"]');
  const b = now();
  b.focus();
  b.click();
  assert.equal(w.CT_OVERLAYS.shows($(w, '#live-activity')), true, 'Live Activity opened');
  key(w, 'Escape', w.document.activeElement);
  assert.equal(w.document.activeElement, go, `the focus after Esc: ${w.document.activeElement.outerHTML.slice(0, 80)}`);
  now().click();
  $(w, '#live-activity [data-act="open-inspector"]').click();
  assert.equal(w.CT_OVERLAYS.shows(insp(w)), true, 'Open Card Inspector opened the Inspector');
  key(w, 'Escape', w.document.activeElement);
  assert.equal(w.document.activeElement, go, `the focus after Esc: ${w.document.activeElement.outerHTML.slice(0, 80)}`);
});

// Bug it catches: a live update draws the Inspector's summary again and drops the keyboard focus from its `now:`
// (the new `now:` is not focused), so a keyboard user loses their place on each new command.
test('a live update keeps the keyboard focus on the Inspector\'s now:', () => {
  const w = page(), inspNow = () => insp(w).querySelector('.insp-live [data-act="live-activity"]');
  open(w, 'sample:c3-63');
  const old = inspNow();
  old.focus();
  next(w, snap('Read: lib/a.sh'));
  assert.equal(old.isConnected, false, 'the live update drew a new now:');
  assert.equal(w.document.activeElement, inspNow(), `the focus after the update: ${w.document.activeElement.outerHTML.slice(0, 80)}`);
  // Bug it catches (E1): an update with no command (live: null) removes the focused now:, and the focus falls to the
  // page body; it goes to the Inspector's selected tab, where the Inspector puts it when it opens.
  next(w, snap(null));
  assert.equal(inspNow(), null, 'no now: once no command is reported');
  assert.equal(w.document.activeElement, insp(w).querySelector('.insp-tabs [aria-selected="true"]'), `the focus after the now: went: ${w.document.activeElement.outerHTML.slice(0, 80)}`);
});

// Bug it catches: the Inspector's `now:` opens Live Activity, then Open Card Inspector; the card's next command draws a
// new `now:` in the Inspector, so an opener the overlays keep as that detached node leaves the keyboard focus nowhere
// after Esc. The row has no `now:` any more (it is only in the Inspector), so Esc goes to the row's Inspect.
test('Esc after a live update replaced the Inspector\'s now: gives the focus back to the row\'s Inspect', () => {
  const w = page(), go = row(w, 'sample:c3-63').querySelector('[data-act="inspect"]');
  const inspNow = () => insp(w).querySelector('.insp-live [data-act="live-activity"]');
  assert.equal(row(w, 'sample:c3-63').querySelector('[data-act="live-activity"]'), null, 'the row has no now:');
  go.focus();
  go.click();
  inspNow().click();
  $(w, '#live-activity [data-act="open-inspector"]').click();
  // Taken after Open Card Inspector, which draws the summary again: only the live update below can detach it.
  const old = inspNow();
  assert.equal(old.isConnected, true, 'the Inspector shows its now: before the live update');
  next(w, snap('Read: lib/a.sh'));
  assert.equal(old.isConnected, false, 'the live update drew a new now: in the Inspector');
  assert.equal(go.isConnected, true, 'the row keeps its Inspect through a live update');
  inspNow().click();
  assert.equal(w.CT_OVERLAYS.shows($(w, '#live-activity')), true, 'Live Activity opened from the Inspector');
  key(w, 'Escape', w.document.activeElement);
  assert.equal(w.document.activeElement, go, `the focus after Esc from Live Activity: ${w.document.activeElement.outerHTML.slice(0, 80)}`);
  go.click();
  inspNow().click();
  $(w, '#live-activity [data-act="open-inspector"]').click();
  next(w, snap(null));
  assert.equal(inspNow(), null, 'the Inspector has no now: once no command is reported');
  assert.equal(w.CT_OVERLAYS.shows(insp(w)), true, 'Open Card Inspector opened the Inspector');
  key(w, 'Escape', w.document.activeElement);
  assert.equal(w.document.activeElement, go, `the focus after Esc from the Inspector: ${w.document.activeElement.outerHTML.slice(0, 80)}`);
});
