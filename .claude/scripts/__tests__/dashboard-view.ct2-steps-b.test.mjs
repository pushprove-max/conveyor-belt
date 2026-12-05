// SPDX-License-Identifier: Apache-2.0
// "Show the time of every step" on Control Tower v2's page (index.html) as one row a step: its name, a chip of its state,
// its time in its own column and an 8px bar on the card's one time axis. A time drawn on a bar or beside it in the lane
// was cut or sat on the next bar, and a step that has no time showed a "0 s" bar. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { css, T0, iso, panel, deliver, tick, trackOf, counts, full, cases, openEvery } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// A card picked up 1000 s ago: set up, built, its lint skipped, its first review broke, and its fix running for the
// last 5 s, its tests to come.
const P0 = T0 - 1000000, at = (s) => iso(P0 + s * 1000);
const RECORDS = [
  { name: 'picked', state: 'done', sec: null, at: at(0) }, { name: 'worktree ready', state: 'done', sec: 10, at: at(10) },
  { name: 'building', state: 'done', sec: 600, at: at(610) }, { name: 'lint', state: 'skipped', sec: null, at: at(610) },
  { name: 'review 1', state: 'failed', sec: 385, at: at(995), counts: counts(0, 0, 0, 0), why: 'review failed (exit 3)' },
  { name: 'fix 1', state: 'now', sec: null }, { name: 'tests', state: 'todo', sec: null },
];
const CHIP = { done: 'Done', now: 'Running', failed: 'Failed', todo: 'To come', skipped: 'Skipped' };
const TONE = { done: 'chip-ok', now: 'chip-info', failed: 'chip-bad', todo: 'chip-quiet', skipped: 'chip-quiet' };

function drawn() {
  const w = v2(), data = full();
  data.panels.belt.data.cards[0].track = trackOf('++.>..', 'fix 1', { since: at(995), records: RECORDS });
  deliver(w, data);
  openEvery(w, panel(w, 'belt').querySelector('li[data-key="sample:c3-63"] details.track-detail'));
  return { w, items: Array.from(panel(w, 'belt').querySelectorAll('li[data-key="sample:c3-63"] details.track-detail .timeline > li.tl-item')) };
}

test('a card with Setup, Build, Lint, Review 1 and Fix 1 draws one row a step, each with the chip of its state, its time in its own column and no time on a bar', () => {
  const { w, items } = drawn();
  const name = (li) => li.querySelector(':scope > .tl-label').firstChild.textContent;
  assert.deepEqual(items.map(name).slice(0, 5).map((n) => n.split(':')[0]), ['Setup', 'Build', 'Lint', 'Review 1', 'Fix 1'], `the rows: ${items.map(name)}`);
  assert.deepEqual(items.map((li) => li.dataset.state), ['done', 'done', 'skipped', 'failed', 'now', 'todo']);
  // Catches a row with no chip, or one whose word or tone is not its state's: the chip is the row's second part.
  items.forEach((li) => {
    const chip = li.querySelector(':scope > .tl-state');
    assert.ok(chip && chip.previousElementSibling === li.querySelector(':scope > .tl-label'), `${name(li)} has its chip after its name`);
    assert.equal(chip.textContent, CHIP[li.dataset.state], `the chip word of ${name(li)} (${li.dataset.state})`);
    assert.ok(chip.classList.contains(TONE[li.dataset.state]), `the chip tone of ${name(li)}: ${chip.className}`);
  });
  // Catches a time drawn on a bar or in its lane, which a short bar cut and a long one covered.
  items.forEach((li) => {
    assert.equal(li.querySelector('.tl-lane').textContent, '', `the bar of ${name(li)} holds no text`);
    assert.equal(li.querySelector('.tl-dur').parentNode, li, `the time of ${name(li)} is in its own column`);
  });
  assert.deepEqual(items.map((li) => li.querySelector('.tl-dur').textContent), ['10 s', '10 min', '', '6 min', '5 s', '']);
  // Catches a step with no time drawn as a "0 s" bar: the skipped lint and the tests to come have no time and no bar.
  assert.deepEqual(items.map((li) => li.querySelector('.tl-bar').hidden), [false, false, true, false, false, true]);
  assert.equal(items[2].querySelector('.tl-tip').textContent.startsWith('Lint: skipped, '), true, `the skipped lint's words name no time: ${items[2].querySelector('.tl-tip').textContent}`);
  // Catches a running step whose time stops at the draw: it counts on from its start, in place.
  tick(w, 10000);
  assert.equal(items[4].querySelector('.tl-dur').textContent, '15 s', "the running fix's time counts on");
  assert.equal(items[4].querySelector('.tl-dur').parentNode, items[4], 'and stays in its column');
});

test('the row is four columns on a desktop and a tablet, and on a phone its name, chip and time are one line over an 8px bar', () => {
  // jsdom lays nothing out (no browser tests, by the owner's order), so the layout can only be read from its rules.
  const rule = (sel) => (css.match(new RegExp(`(?:^|\\n)\\s*${sel.replace(/[.>[\]="+]/g, (m) => `\\${m}`)} \\{([^}]*)\\}`)) || [])[1] || '';
  const item = rule('.tl-item');
  assert.match(item, /grid-template-columns: minmax\(10ch, 16ch\) 11ch minmax\(0, 1fr\) 9ch;/, `four columns, the lane the only one that grows: ${item}`);
  assert.match(item, /grid-template-areas: "name state lane time";/);
  assert.match(rule('.tl-item + .tl-item'), /border-top: 1px solid var\(--border\);/, 'a 1px line between rows');
  assert.match(rule('.tl-lane'), /height: 8px;/, 'an 8px bar');
  assert.match(rule('.tl-lane'), /min-width: 0;/, 'the lane shrinks, so the page never scrolls sideways');
  assert.match(rule('.tl-item > .tl-dur'), /justify-self: end;/, 'the time sits at the right');
  assert.match(css, /\.tl-dur \{[^}]*text-align: right;[^}]*font-variant-numeric: tabular-nums;/, 'in tabular figures');
  const phone = /@media \(max-width: 700px\) \{\n {2}\.tl-item \{ ([^}]*)\}/.exec(css);
  assert.ok(phone, 'the phone rule for the row');
  assert.match(phone[1], /grid-template-areas: "name state time" "lane lane lane";/, `name, chip and time on one line, the bar under them: ${phone[1]}`);
  assert.match(phone[1], /grid-template-columns: minmax\(0, 1fr\) max-content 9ch;/);
});
