// SPDX-License-Identifier: Apache-2.0
// On the Belt on Control Tower v2's page (index.html): a card between a passed review and its Test or Land step (its
// track's Land step ready, track.jq) draws its Land pill as "Land: getting ready", Build done, and its Card Inspector
// names the review that passed before the step's pill (the row's meta line has the step's pill alone). Bug it catches (#2958): such a card was drawn on Build, "Writing the
// brief", as if its review had sent it back to its build. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { panel, deliver, trackOf, full, cases, cssAt } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

test('a card checking that its change still fits main: Land: getting ready, Build done, and Review 2 passed before the step', () => {
  const w = v2(), data = full(), t = trackOf('+++.>.', 'checking that the change still fits main', { lastReview: { round: 2, verdict: 'GO' } });
  t.steps[4].ready = true;
  data.panels.belt.data.cards[0].track = t;
  deliver(w, data);
  const li = panel(w, 'belt').querySelector('li[data-key="sample:c3-63"]');
  const names = Array.from(li.querySelectorAll('ol.track6 .step-name'), (n) => n.textContent);
  assert.equal(names[4], 'Land: getting ready', `the steps: ${names}`);
  assert.equal(li.querySelector('ol.track6').children[0].dataset.state, 'done', 'Build is done, not running');
  // The row's meta line has the step's chip alone; "Review 2 passed" is in the card's Card Inspector.
  assert.deepEqual(Array.from(li.querySelectorAll('.row-meta > .chip'), (c) => c.textContent), ['Checking that the change still fits main']);
  assert.ok(!li.textContent.includes('Review 2 passed'), 'no review result on the row');
  li.querySelector('[data-act="inspect"]').click();
  const chips = Array.from(w.document.querySelectorAll('#card-inspect .insp-now .chip'), (c) => c.textContent);
  const at = chips.indexOf('Review 2 passed');
  assert.ok(at >= 0, `the Inspector's chips: ${chips}`);
  assert.equal(chips[at + 1], 'Checking that the change still fits main', `the step's pill comes right after the review's: ${chips}`);
  assert.ok(!li.textContent.includes('Writing the brief'), 'never named as writing the brief');
});

// Bug it catches (#2958): a card that rebuilt after a GO because its change no longer fit main was drawn on Land,
// "rebuilding after a conflict", with no word on why: no "Back to Build" chip, no reason, no warning colour on Build and
// no timeline row for the return. The reason is the one the snapshot reads from the rebuild's start line (track.jq).
// Since the row keeps only its head, meta line, track and buttons, it also catches "Back to Build" drawn on the row.
test('a card back in Build after a landing conflict: the Back to Build and reason chips, Build in the warning colour, and its timeline row', () => {
  const w = v2(), data = full(), reason = 'Conflict in a.txt with #5';
  const t = trackOf('>+-+..', 'rebuilding after a conflict', { back: { reason } });
  t.steps[0].back = true;
  t.records = [{ name: 'review 2 (GO)', state: 'done', sec: 100, at: t.since },
    { name: 'landing (met a conflict)', state: 'done', sec: 4, at: t.since },
    { name: 'back to Build', state: 'done', sec: null, at: t.since, chip: [reason, 'warn'] },
    { name: 'rebuilding after a conflict', state: 'now', sec: null }];
  data.panels.belt.data.cards[0].track = t;
  deliver(w, data);
  const li = panel(w, 'belt').querySelector('li[data-key="sample:c3-63"]');
  // "Back to Build" and its reason are in the card's Card Inspector; the row's meta line names the rebuild alone.
  assert.ok(!li.textContent.includes('Back to Build') && !li.textContent.includes(reason), 'no Back to Build or reason on the row');
  assert.equal(li.querySelector('.row-meta > .chip').textContent, 'Rebuilding after a conflict');
  li.querySelector('[data-act="inspect"]').click();
  const chips = Array.from(w.document.querySelectorAll('#card-inspect .insp-now .chip'), (c) => [c.textContent, c.className]);
  const at = chips.findIndex((c) => c[0] === 'Back to Build');
  assert.ok(at >= 0, `the Inspector's chips: ${JSON.stringify(chips)}`);
  assert.deepEqual(chips.slice(at, at + 2), [['Back to Build', 'chip chip-warn'], [reason, 'chip chip-warn']], 'the reason chip comes right after it');
  assert.ok(!chips.some((c) => c[0] === 'Rebuilding after a conflict'), `the step's own pill is left out: the Build pill names it: ${JSON.stringify(chips)}`);
  const build = li.querySelector('ol.track6').children[0];
  assert.deepEqual([build.querySelector('.step-name').textContent, build.querySelector('.step-mark').textContent, build.dataset.state, build.dataset.back],
    ['Build: rebuilding after a conflict', '↩', 'now', 'true'], 'Build running, back in Build');
  // A stylesheet check: jsdom lays nothing out but applies ct-shell.css's rules, so the Build chip's colours are read from
  // the page. Bug it catches: a back Build drawn in the running step's colour (accent), not the warning colour.
  const st = w.document.createElement('style'); st.textContent = cssAt(1280); w.document.head.append(st);
  // The probe: an element painted with the theme's warning and accent colours, as the page resolves them.
  const probe = w.document.createElement('span'); probe.style.cssText = 'color: var(--warn); background-color: var(--warn-bg); border-top-color: var(--accent)';
  w.document.body.append(probe);
  const look = w.getComputedStyle(build.querySelector('.step-chip')), want = w.getComputedStyle(probe);
  assert.deepEqual([look.backgroundColor, look.color, look.borderTopColor], [want.backgroundColor, want.color, want.color], 'Build in the warning colour');
  assert.notEqual(look.backgroundColor, want.borderTopColor, 'not the running step\'s accent');
  probe.remove();
  // The timeline is in the Inspector's Steps tab, open (the row has none: dashboard-view.ct2-belt-row.test.mjs).
  const tl = w.document.querySelector('#card-inspect .insp-body > details.track-detail[open]');
  const row = Array.from(tl.querySelectorAll('.tl-item')).find((x) => x.querySelector('.tl-label').textContent === 'Back to Build');
  assert.ok(row, `the timeline's rows: ${Array.from(tl.querySelectorAll('.tl-label'), (x) => x.textContent)}`);
  assert.deepEqual(Array.from(row.querySelectorAll('.tl-review .chip'), (c) => [c.textContent, c.className]), [[reason, 'chip chip-warn']], 'its row says the same reason');
});
