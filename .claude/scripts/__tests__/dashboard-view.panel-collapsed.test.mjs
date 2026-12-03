// SPDX-License-Identifier: Apache-2.0
// Board speed (#1973): a collapsed panel was drawn in full at each `panel` message of the live feed, though its body
// is hidden. It is now drawn only when it opens, with its latest part; its header count and its tab's count still
// follow each part. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { clone, boot, panel, expand, state, deliver, next, settle, tick, full, cases, iso, T0 } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);

// The page drawn from the feed's first snapshot: its event source and the snapshot.
function fed(opts = {}) {
  const w = boot({ feed: true, ...opts });
  const es = w.sources[0], data = full();
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', data);
  return { w, es, data };
}

// Bug it catches: each `panel` message for Landed, collapsed by default, drew its hidden body again (a new row for each
// new card), and opening it showed nothing newer than what it already held.
test('a collapsed panel: 5 panel messages add nothing to its body, its count changes, and opening it draws the latest', () => {
  const { w, es, data } = fed();
  const p = panel(w, 'landed'), body = p.querySelector('.panel-body'), count = p.querySelector('.panel-count');
  assert.equal(p.dataset.collapsed, 'true', 'Landed starts collapsed');
  // Its first draw waits too: the first snapshot left its body as the page built it.
  assert.equal(p.dataset.renders, undefined, 'the first snapshot does not draw collapsed Landed');
  assert.equal(p.dataset.state, 'loading', 'its body still holds what the page built');
  const before = body.querySelectorAll('*').length, cards = data.panels.landed.data.cards;
  assert.equal(count.textContent, String(cards.length), 'its head counts the first snapshot');
  const part = clone(data.panels.landed);
  for (let i = 1; i <= 5; i += 1) {
    part.data.cards = cards.concat(Array.from({ length: i }, (_, k) => ({ ...clone(cards[0]), card: `c-new-${k}` })));
    part.data.count = part.data.cards.length;  // the day's count comes with its cards, as the snapshot's landedCount does
    es.emit('panel', { id: 'landed', part: clone(part), updatedAt: iso(T0) });
    tick(w, 1000);
    assert.equal(body.querySelectorAll('*').length, before, `panel message ${i}: no element is added inside the hidden body`);
    assert.equal(count.textContent, String(cards.length + i), `panel message ${i}: the header count is that of the part`);
  }
  assert.equal(p.dataset.renders, undefined, 'Landed is not drawn while it is collapsed');
  expand(w, 'landed');
  assert.equal(body.hidden, false, 'the body shows once opened');
  assert.equal(p.dataset.renders, '1', 'opened, it is drawn once');
  // The totals line counts the cards of the part drawn: the latest one has 5 more than the snapshot.
  assert.match(body.textContent, new RegExp(`\\b${cards.length + 5} cards\\b`), 'opened, it draws the latest part');
});

// Bug it catches: a panel the owner collapsed, not drawn, kept the count of its last draw in its head and its tab.
test('a panel the owner collapsed still counts each new part in its head and in its tab', () => {
  const { w, es, data } = fed({ reducedMotion: true });
  const p = panel(w, 'needs'), body = p.querySelector('.panel-body'), tab = w.document.querySelector('#tab-overview .tab-count');
  p.querySelector('.tool.collapse').click();
  assert.equal(body.hidden, true, 'Needs you is collapsed');
  const count = Number(p.querySelector('.panel-count').textContent), was = tab.textContent, before = body.innerHTML;
  const part = clone(data.panels.needs);
  part.data.cards.blocked.push({ ...clone(part.data.cards.blocked[0]), card: 'c-new-0', issue: 991 });
  es.emit('panel', { id: 'needs', part, updatedAt: iso(T0) });
  tick(w, 1000);
  for (const f of w.frames.splice(0)) f();  // the tabs are drawn in the next frame (headSoon)
  assert.equal(p.querySelector('.panel-count').textContent, String(count + 1), 'the head counts the new blocked card');
  assert.notEqual(tab.textContent, was, `the tab's count follows the part (was "${was}")`);
  assert.equal(body.innerHTML, before, 'the hidden body is not drawn');
});

// Bugs it catches: a part of a collapsed panel that could not be read wrote its error into the hidden body; not drawn,
// it left Health's Data row folded as if every panel read its data, or kept it out of the fold once the part was read.
test('a collapsed panel that cannot be read: its body is not touched, Health names the fault, and opening it shows it', () => {
  const w = boot();
  const data = full();
  deliver(w, data);
  const p = panel(w, 'landed'), body = p.querySelector('.panel-body'), before = body.innerHTML;
  const dataRow = () => panel(w, 'health').querySelector('dt[data-check="Board\'s feed"]');
  assert.ok(dataRow().closest('details.checks-fine'), 'all fine: the Data row is folded');
  data.panels.landed = { error: 'buildhost did not answer: timed out', data: null };
  next(w, data);
  assert.equal(body.innerHTML, before, 'the error is not written into the hidden body');
  assert.equal(p.querySelector('.panel-count').hidden, true, 'a part that cannot be read has no count');
  assert.equal(dataRow().closest('details.checks-fine'), null, 'Health keeps its restart out of the fold');
  data.panels.landed = full().panels.landed;
  next(w, data);
  assert.ok(dataRow().closest('details.checks-fine'), 'the part reads again: the Data row folds again');
  data.panels.landed = { error: 'buildhost did not answer: timed out', data: null };
  next(w, data);
  expand(w, 'landed');
  assert.equal(state(w, 'landed'), 'error', 'opened, it shows that it cannot read its part');
});

// Bug it catches: a collapsed Declined kept "Dismiss all shown (n)" in its head, drawn from an older part: armed, its
// next click dismissed the lines of that part, though a new line had come and the count no longer named them.
test('a collapsed panel shows no head actions drawn from an older part; opened, they name the latest part', async () => {
  const w = boot({ reducedMotion: true });
  expand(w, 'declined');
  const data = full();
  deliver(w, data);
  const p = panel(w, 'declined'), all = () => p.querySelector('.panel-head button[data-act="dismiss-all"]');
  all().click();
  await settle();
  assert.equal(all().getAttribute('aria-pressed'), 'true', 'armed by its first click');
  p.querySelector('.tool.collapse').click();
  data.panels.declined.data.lines.unshift({ ...clone(data.panels.declined.data.lines[0]), id: 'd00000000002a' });
  next(w, data);
  assert.equal(all(), null, 'collapsed, the head has no button drawn from the older part');
  assert.equal(p.querySelector('.panel-count').textContent, '2', 'its head counts the new line');
  expand(w, 'declined');
  assert.equal(all().textContent, 'Dismiss all shown (2)', 'opened, the button names the latest part, not armed');
  all().click();
  await settle();
  assert.equal(w.posts.length, 0, 'its first click after opening only asks');
});

// Bug it catches: a part equal to the one drawn last, given to a collapsed Declined, took its dismissal buttons out of
// its head; opened, it was not drawn (the part was the same), so the buttons stayed gone.
test('a collapsed panel given the same part again has its head actions back once opened', () => {
  const w = boot({ reducedMotion: true, open: ['declined'] });
  const data = full();
  deliver(w, data);
  const p = panel(w, 'declined'), acts = () => Array.from(p.querySelectorAll('.panel-head button[data-act^="dismiss"]'), (b) => b.dataset.act);
  const drawn = acts();
  assert.ok(drawn.includes('dismiss-all'), `open, Declined has its dismissal buttons (${drawn})`);
  p.querySelector('.tool.collapse').click();
  next(w, data);  // a poll that reads the same Declined part
  assert.deepEqual(acts(), [], 'collapsed, its head has no dismissal button');
  expand(w, 'declined');
  assert.deepEqual(acts(), drawn, 'opened after the same part, its dismissal buttons are back');
});

// Bug it catches: a changed Rules part, taken by the open All open issues, drew every Rules panel: the collapsed Queue
// forecast's hidden body too.
test('a changed Rules part draws no collapsed Rules panel; opened, it shows that part', () => {
  const { w, es, data } = fed({ reducedMotion: true, open: ['rules-issues', 'rules-produce'] });
  const p = panel(w, 'rules-produce'), body = p.querySelector('.panel-body'), issues = panel(w, 'rules-issues');
  const ready = () => body.querySelector('[data-figure="ready"] .rules-big').textContent, was = ready();
  p.querySelector('.tool.collapse').click();
  const before = body.innerHTML, renders = issues.dataset.renders, part = clone(data.panels.rules);
  part.data.queue = part.data.queue.slice(1);
  es.emit('panel', { id: 'rules', part, updatedAt: iso(T0) });
  tick(w, 1000);
  assert.notEqual(issues.dataset.renders, renders, 'All open issues is drawn from the changed part');
  assert.equal(body.innerHTML, before, 'the hidden Queue forecast is not drawn');
  expand(w, 'rules-produce');
  assert.equal(ready(), String(Number(was) - 1), 'opened, Queue forecast counts the changed queue');
});

// Bug it catches: a new Tests part, taken by the open Tests panel, drew Test settings too, though it was collapsed.
test('a new Tests part draws no collapsed Test settings; opened, it shows that part', () => {
  const w = boot({ tab: 'tests', reducedMotion: true });
  const data = full();
  deliver(w, data);
  const p = panel(w, 'tests-settings'), body = p.querySelector('.panel-body');
  const field = () => body.querySelector('[data-act="history-start-field"]').value;
  assert.equal(field(), '', 'Test history starts at is empty in the first part');
  p.querySelector('.tool.collapse').click();
  const changed = clone(data);  // a new part, as the feed sends: the Tests panel takes it and draws both panels
  changed.panels.tests.data.tests.settings.historyStart = '2026-11-21T00:00:00Z';
  next(w, changed);
  assert.equal(field(), '', 'the hidden Test settings is not drawn: its field keeps the first part');
  expand(w, 'tests-settings');
  assert.equal(field(), '2026-11-21T00:00:00Z', 'opened, Test settings shows the new part');
});
