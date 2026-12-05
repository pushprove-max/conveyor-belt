// SPDX-License-Identifier: Apache-2.0
// A card's row in On the belt on Control Tower v2 (panels/belt.js) in jsdom: only its head, one meta line (its times,
// step chip, the time in the step while a step runs, project, model and cost), its track and its buttons. Its reviews,
// its live line ("now:", "since its last output"), its notes, "Back to Build" and every recorded step are in its Card
// Inspector (the rebuild's Inspector and warning Build step: dashboard-view.ct2-track-ready.test.mjs). Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, deliver, full, panel, trackOf, counts, cases } from './dashboard-view.helpers.mjs';
import { v2, flat, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const BACK = 'main changed lib/a.sh under it';
// Three cards on the belt: c3-63 is back in Build after a landing conflict (its Build step in work, rebuilding), with
// two reviews the judge read (the second ended the fix loop), live fields and a card it waits behind; c4-5 builds;
// c5-7 is between steps (no step in work) after review 3 passed.
function page() {
  const d = full(), [a, b] = d.panels.belt.data.cards;
  const back = trackOf('>+-+..', 'rebuilding after a conflict', { back: { reason: BACK }, since: iso(T0 - 180000) });
  back.steps[0].back = true;
  Object.assign(a, {
    acts: ['shut'], live: { action: 'Bash: npm test', turns: 3, lastOutputAt: iso(T0 - 8000) }, gaveWay: 41, stalls: 1,
    reviews: [
      { round: 1, verdict: 'NO-GO', counts: counts(0, 1, 2, 0), judge: { ran: true, accepted: 2, declined: 1, outside: 0, selfheals: 0 } },
      { round: 2, verdict: 'NO-GO', counts: counts(0, 0, 1, 1), judge: { ran: true, accepted: 1, declined: 1, outside: 0, selfheals: 0 }, loopEnd: { stop: 'repeat', own: 2 } }],
    track: back,
  });
  Object.assign(b, { acts: ['shut'] });
  d.panels.belt.data.cards.push({ ...b, card: 'c5-7', issue: 7, title: 'Between steps', step: 'landing', stepAt: iso(T0 - 400000),
    track: trackOf('++-+..', 'between steps', { at: null, since: null, lastReview: { round: 3, verdict: 'GO' } }) },
  // A card read from the card records (no track yet) that began its step, and a landed card whose Push runs.
  { repo: 'sample', card: 'c9-70', issue: 70, title: 'Picked since the snapshot', step: 'build', stepAt: iso(T0 - 5000), landed: false, fromRecords: true },
  { ...b, card: 'c6-8', issue: 8, title: 'Pushing', step: 'push', landed: true, track: trackOf('++-++>', 'pushing', { since: iso(T0 - 120000) }) });
  const w = v2({ tab: 'overview' });
  deliver(w, d);
  return w;
}
const row = (w, key) => panel(w, 'belt').querySelector(`li[data-key="${key}"]`);
const meta = (r) => Array.from(r.querySelector(':scope > .row-meta').children, flat);

// Bug it catches: the row drawing again what belongs in the Card Inspector (the review list with its judge chips and
// "Fix loop ended", the live line's "now:" and "since its last output", the note chips, "Back to Build" and its
// reason, "Show the time of every step"), so one card with a few reviews fills a phone's screen; or the row losing its
// head, meta line, track or buttons. c3-63 has recorded steps, so a row that kept the timeline fold fails here.
test('a row has only its head, one meta line, its track and its three buttons: no review, judge chip, Fix loop ended or now:', () => {
  const w = page(), r = row(w, 'sample:c3-63');
  assert.deepEqual(Array.from(r.children, (x) => x.className), ['row-main', 'row-meta', 'track-line']);
  assert.deepEqual(Array.from(r.querySelector('.track-line').children, (x) => x.className), ['track6', 'answer card-acts']);
  assert.equal(r.querySelector('details.track-detail, .more'), null, 'no "Show the time of every step" on the row');
  assert.deepEqual(Array.from(r.querySelector('.row-main').children, flat), ['#63', 'Rebuild the dashboard', '↳ #58']);
  assert.equal(r.querySelectorAll('.track6 > li').length, 6, 'the six steps');
  assert.deepEqual(Array.from(r.querySelectorAll('.card-acts > button'), flat).sort(), ['Inspect', 'Start over', 'Stop, keep work']);
  const text = flat(r);
  for (const gone of ['now:', 'since its last output', 'Fix loop ended', 'Review 1', 'Accepted', 'Declined', 'Waiting behind', 'Stalled', 'Back to Build', BACK, 'time of every step'])
    assert.ok(!text.includes(gone), `the row shows "${gone}": ${text}`);
  assert.equal(r.querySelector('.reviews, .review, [data-sort], .live-action, time.live-quiet'), null, r.outerHTML.slice(0, 300));
});

// Bug it catches: a meta line that drops the time in this step from a card whose step runs, or one that shows a
// stale or empty time for a card with no step in work (between steps).
test('the meta line has the time in this step for a card whose step runs, and none for a card with no running step', () => {
  const w = page();
  const run = meta(row(w, 'widgetshop:c4-5'));
  assert.deepEqual(run.filter((x) => x.endsWith('in this step')), ['1 min in this step'], JSON.stringify(run));
  assert.match(run[0], /^Started\S.*Overall\S/, 'the Started and Overall measures first');
  assert.equal(run[1], 'Building');
  assert.equal(run[2], '1 min in this step', 'the time follows the step chip');
  const idle = meta(row(w, 'widgetshop:c5-7'));
  assert.ok(!idle.some((x) => x.includes('in this step')), JSON.stringify(idle));
  assert.equal(idle[1], 'Between steps', 'the step chip stays');
  // No track yet: the step's start from the card records; a landed card's Push in work counts too.
  assert.ok(meta(row(w, 'sample:c9-70')).includes('under a minute in this step'), JSON.stringify(meta(row(w, 'sample:c9-70'))));
  assert.ok(meta(row(w, 'widgetshop:c6-8')).includes('2 min in this step'), JSON.stringify(meta(row(w, 'widgetshop:c6-8'))));
});

// Bug it catches: the buttons on a line of their own under the track, or in another order (Inspect last), with other
// words or actions, or Inspect no longer opening the card's Inspector. The two-press sends of Stop, keep work and
// Start over from the row are the case "each of a card's buttons sends its action…" in dashboard-view.ct2-belt.test.mjs.
test('the three buttons follow the track on its line in the order Inspect, Stop keep work, Start over, and Inspect opens the card', () => {
  const w = page(), r = row(w, 'sample:c3-63'), line = r.querySelector(':scope > .track-line');
  assert.ok(line.firstElementChild.classList.contains('track6'), 'the track starts the line');
  const buttons = Array.from(line.querySelectorAll(':scope > .card-acts > button'));
  assert.deepEqual(buttons.map((b) => b.textContent), ['Inspect', 'Stop, keep work', 'Start over']);
  assert.deepEqual(buttons.map((b) => b.dataset.act), ['inspect', 'stop-card', 'start-over']);
  buttons[0].click();
  const insp = $(w, '#card-inspect');
  assert.ok(insp && insp.textContent.includes('Rebuild the dashboard'), 'Inspect opens the card\'s Card Inspector');
});
