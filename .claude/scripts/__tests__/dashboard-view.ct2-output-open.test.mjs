// SPDX-License-Identifier: Apache-2.0
// "Show output" stays open through a refresh, on Control Tower v2's page (index.html). The owner opened a step's output on
// a card's timeline and it closed again each time the step's output grew: the redraw made every output toggle new and
// closed. Needs you kept its row but never drew a longer output into it, and Lanes drew its rows anew, its output
// closed. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, deliver, next, trackOf, full, cases, outText } from './dashboard-view.helpers.mjs';
import { v2, shown, inspectSteps } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const at = (s) => iso(T0 - 1000000 + s * 1000);
// The text inside an output toggle, as shown: its rows, one a line.
const text = outText;

test('v2 On the Belt: a step\'s "Show output" on the timeline stays open, with the longer output, when the timeline is redrawn', () => {
  const w = v2({ query: '?tab=overview&view=active' });
  const data = full();
  const card = data.panels.belt.data.cards[0];
  const track = (tail) => trackOf('++!>..', 'fix', { since: at(700), records: [
    { name: 'picked', state: 'done', sec: null, at: at(0) }, { name: 'building', state: 'done', sec: 600, at: at(600) },
    { name: 'tests failed', state: 'failed', sec: 100, at: at(700), why: 'exit 1', output: tail }, { name: 'fix 1', state: 'now', sec: null }] });
  card.track = track('not ok 1 - pays once');
  deliver(w, data);
  // The card's timeline is in its Card Inspector, drawn again there on a refresh.
  inspectSteps(w, shown(w, 'belt').querySelector(`li[data-key="sample:${card.card}"]`));
  const row = () => w.document.querySelector('#card-inspect .insp-body');
  row().querySelector('details.output').open = true;
  card.track = track('not ok 1 - pays once\nnot ok 2 - refunds');
  next(w, data);
  const out = row().querySelector('details.output');
  assert.equal(out.querySelector('summary').textContent, 'Show full output');
  assert.equal(out.open, true, 'the output the owner opened is still open');
  assert.equal(text(out), 'not ok 1 - pays once\nnot ok 2 - refunds', 'with the new output inside');
});

test('v2 Action Dock: a blocked card\'s "Show output" in Needs you stays open, with the longer output, through a refresh', () => {
  const w = v2();
  const data = full();
  const blocked = data.panels.needs.data.cards.blocked[0];
  blocked.tail = 'not ok 1 - pays once';
  deliver(w, data);
  const out = () => shown(w, 'needs').querySelector(`li[data-key="blocked:${blocked.card}"] details.output`);
  out().open = true;
  blocked.tail = 'not ok 1 - pays once\nnot ok 2 - refunds';
  next(w, data);
  assert.equal(out().open, true, 'the output the owner opened is still open');
  assert.equal(text(out()), 'not ok 1 - pays once\nnot ok 2 - refunds', 'with the new output inside');
});

// Bug (#557): the box was built new at each refresh, so a reader who scrolled up in a card's output went back to the
// top about every second. The same output keeps the same box; more output puts the new box where the old one was.
test('v2 Action Dock: an open "Show output" keeps its scroll through a refresh: the same box with the same output, its place with more', async () => {
  const w = v2();
  const data = full();
  const blocked = data.panels.needs.data.cards.blocked[0];
  blocked.tail = 'not ok 1 - pays once';
  deliver(w, data);
  const out = () => shown(w, 'needs').querySelector(`li[data-key="blocked:${blocked.card}"] details.output`);
  const was = out();
  was.open = true;
  was.querySelector('ol.output-rows').scrollTop = 120;
  // The reader selected "pays" to copy it: the box is taken out and put back by the redraw, which ended the selection.
  const words = was.querySelector('ol.output-rows .output-line .output-rows-line').firstChild;
  w.getSelection().setBaseAndExtent(words, 11, words, 15);
  blocked.reason = 'tests failed three times';  // the panel is drawn again only when its data changed
  next(w, data);
  await Promise.resolve();
  assert.equal(out(), was, 'the same output keeps the same box');
  assert.equal(out().querySelector('ol.output-rows').scrollTop, 120);
  assert.equal(String(w.getSelection()), 'pays', 'the text selected in it stays selected');
  blocked.tail = 'not ok 1 - pays once\nnot ok 2 - refunds';
  next(w, data);
  await Promise.resolve();
  assert.notEqual(out(), was, 'more output is a new box');
  assert.equal(text(out()), 'not ok 1 - pays once\nnot ok 2 - refunds');
  assert.equal(out().querySelector('ol.output-rows').scrollTop, 120, 'scrolled where the old box was');
});

test('v2 Lanes: a blocked landing\'s "Show output" stays open through a refresh, and a new card\'s output starts closed', () => {
  const w = v2({ query: '?tab=overview&view=lanes' });
  const data = full();
  const fast = data.panels.lanes.data.records[0].fast;
  fast.landing = { state: 'blocked', card: 'c9-123', reason: 'tests failed', tail: 'not ok 1 - pays once' };
  deliver(w, data);
  const out = () => shown(w, 'lanes').querySelector('li[data-lane="Fast lane"] > details.output');
  out().open = true;
  fast.landing.tail = 'not ok 1 - pays once\nnot ok 2 - refunds';
  next(w, data);
  assert.equal(out().open, true, 'the output the owner opened is still open');
  assert.equal(text(out()), 'not ok 1 - pays once\nnot ok 2 - refunds', 'with the new output inside');
  // Another card blocked in the lane: its output is not the one the owner opened.
  fast.landing = { ...fast.landing, card: 'c9-124', tail: 'not ok 3 - ships' };
  next(w, data);
  assert.equal(out().open, false, "another card's output starts closed");
});
