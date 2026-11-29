// SPDX-License-Identifier: Apache-2.0
// A card's own lines on the rows of Overview's On the belt, Needs you and Landed today (foot(), parts/board-cards.js):
// Held and queued issues has no Building, Review, Needs you or Landed today column, so these rows carry the card's
// Done-when check and its stalls. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, clone, boot, deliver, next, settle, full, panel, act, board, pickProject, cases, css } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
// A card's row in Needs you: a blocked row by its data-card ("<repo>\n<card>"), a waiting one by its key.
const needsRow = (w, card) => Array.from(panel(w, 'needs').querySelectorAll('li[data-key]'))
  .find((li) => li.dataset.card === `sample\n${card}` || li.dataset.key === `waiting:${card}`) || null;
async function settled() { for (let i = 0; i < 6; i += 1) await settle(); }

// Bug it catches: with the Building and Review columns gone, On the belt showed only the ordinary step of a card that
// let another land first or took a slot beyond the cap, so staff could not see why it waits or why it runs over the cap.
test('On the belt says "Waiting behind #N" with what the card does meanwhile, and "beyond the cap" with why', () => {
  const w = boot({ tab: 'control' });
  const data = full(), b = data.panels.board.data;
  Object.assign(b.review[0], { gaveWay: 41, gaveWayFixing: true });
  b.building[0].beyond = 'main is red';
  deliver(w, data);
  const row = (key) => panel(w, 'belt').querySelector(`li[data-key="${key}"]`);
  const gave = row('sample:c3-63').querySelector('.board-gaveway');
  assert.equal(gave && gave.textContent, 'Waiting behind #41', 'sample:c3-63 with gaveWay 41');
  assert.equal(gave.firstChild.dataset.tip, 'It let #41 land first. While it waits, it fixes its failed tests.', 'sample:c3-63 with gaveWayFixing true');
  assert.equal(row('widgetshop:c4-5').querySelector('.board-gaveway'), null, 'widgetshop:c4-5 with no gaveWay shows none');
  assert.ok(row('widgetshop:c4-5').textContent.includes('beyond the cap: main is red'), 'widgetshop:c4-5 with beyond "main is red"');
  assert.ok(!row('sample:c3-63').textContent.includes('beyond the cap'), 'sample:c3-63 with no beyond shows none');
});

// Bug it catches: a card that gave way to a card with no issue (issue 0, such as a main-red fix) showed "Waiting
// behind #0"; the snapshot's gaveWay is then that card's name, and the row shows it, a code span for its backticks.
test('On the belt says "Waiting behind <name>" for a card that gave way to a card with no issue, not "#0"', () => {
  const w = boot({ tab: 'control' });
  const data = full();
  Object.assign(data.panels.board.data.review[0], { gaveWay: 'Split part of `a.sh`', gaveWayFixing: false });
  deliver(w, data);
  const gave = panel(w, 'belt').querySelector('li[data-key="sample:c3-63"] .board-gaveway');
  assert.equal(gave && gave.textContent, 'Waiting behind Split part of a.sh', 'sample:c3-63 with gaveWay "Split part of `a.sh`"');
  assert.equal(gave.querySelector('code') && gave.querySelector('code').textContent, 'a.sh', 'sample:c3-63: the name\'s backticked text as a code span');
  assert.equal(gave.firstChild.dataset.tip, 'It let Split part of a.sh land first. While it waits, it fits its change onto main.', 'sample:c3-63 with gaveWay "Split part of `a.sh`"');
  // The name stays on the line of "Waiting behind": app.css draws each sentence of a finding (.declined-line) as a block.
  const style = w.document.createElement('style'); style.textContent = css; w.document.head.append(style);
  assert.equal(w.getComputedStyle(gave.querySelector('.declined-line')).display, 'inline', 'sample:c3-63 with gaveWay "Split part of `a.sh`": the name on a line of its own');
});

// Bug it catches: Needs you gave Settings and Pick for me back to a row that has no buttons (a card already retried, a
// push that fails), and a landed card's Landed today row got them when it was in the Needs you list too.
test('a retried card, a failing push and a landed card show their seats with no Settings or Pick for me', () => {
  const w = boot({ tab: 'control' });
  const data = full(), b = data.panels.board.data, n = data.panels.needs.data;
  const seats = { builder: { model: 'claude-opus-5-5', by: 'judge' } };
  const push = { repo: 'sample', card: 'c5-7', issue: 7, title: 'Landed one', reason: 'the push of main keeps failing', since: iso(T0 - 600000), push: true, url: 'https://example.com/7' };
  n.cards.blocked.push(push);
  n.retried = [{ repo: 'sample', card: 'c2-13' }];
  b.blocked.push({ ...push, push: undefined, seats });
  b.landed[0].seats = seats;
  deliver(w, data);
  const landedRow = panel(w, 'landed').querySelector('li[data-key="sample/c5-7"]');
  for (const [what, li] of [['retried c2-13 in Needs you', needsRow(w, 'c2-13')], ['push c5-7 in Needs you', needsRow(w, 'c5-7')], ['landed c5-7 in Landed today', landedRow]]) {
    assert.ok(li, `${what}: the row is drawn`);
    assert.equal(act(li, 'seats'), null, `${what}: no Settings`);
    assert.equal(act(li, 'seats-pick'), null, `${what}: no Pick for me`);
  }
  assert.ok(landedRow.querySelector('.board-seats-line'), 'landed c5-7 with seats: its seats show, with no buttons');
  assert.ok(act(needsRow(w, 'c1-12'), 'seats'), 'waiting c1-12 keeps its Settings');
});

// Bug it catches: after a switch to All projects, the Board still held the last project picked, so its cards kept
// Settings and Pick for me that a fresh All projects page does not show.
test('with All projects chosen no row shows Settings, and picking the project again gives them back', () => {
  const w = boot({ tab: 'control' });
  const d = full(), b = d.panels.board.data;
  Object.assign(b, { repos: ['sample', 'widgetshop'], others: { widgetshop: { ...clone(b), repo: 'widgetshop' } } });
  Object.assign(d.panels.rules.data, { repos: ['sample', 'widgetshop'], others: { widgetshop: { ...clone(d.panels.rules.data), repo: 'widgetshop' } } });
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  deliver(w, d);
  pickProject(w, 'sample');
  assert.ok(act(needsRow(w, 'c2-13'), 'seats'), 'sample picked: blocked c2-13 has Settings');
  pickProject(w, '');
  assert.equal(act(needsRow(w, 'c2-13'), 'seats'), null, 'All projects picked after sample: blocked c2-13 has no Settings');
  assert.equal(panel(w, 'needs').querySelector('.board-foot'), null, 'All projects picked after sample: no row has the card lines');
  pickProject(w, 'sample');
  assert.ok(act(needsRow(w, 'c2-13'), 'seats'), 'sample picked again: blocked c2-13 has Settings again');
});

// Bug it catches: with All projects chosen, foot() returned before it drew anything, so On the belt showed neither
// "Waiting behind #N" nor "beyond the cap", on a page opened at All projects (the Board never drawn) and after a switch.
test('with All projects chosen On the belt still says "Waiting behind #N" and "beyond the cap", from the belt row', () => {
  const w = boot({ tab: 'control' });
  const d = full(), b = d.panels.board.data, cards = d.panels.belt.data.cards;
  Object.assign(b, { repos: ['sample', 'widgetshop'], others: { widgetshop: { ...clone(b), repo: 'widgetshop' } } });
  Object.assign(d.panels.rules.data, { repos: ['sample', 'widgetshop'], others: { widgetshop: { ...clone(d.panels.rules.data), repo: 'widgetshop' } } });
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  Object.assign(cards.find((c) => c.card === 'c3-63'), { gaveWay: 41, gaveWayFixing: false });
  cards.find((c) => c.card === 'c4-5').beyond = 'main is red';
  deliver(w, d);
  const row = (key) => panel(w, 'belt').querySelector(`li[data-key="${key}"]`);
  const check = (when) => {
    const gave = row('sample:c3-63').querySelector('.board-gaveway');
    assert.equal(gave && gave.textContent, 'Waiting behind #41', `${when}: sample:c3-63 with gaveWay 41`);
    assert.equal(gave.firstChild.dataset.tip, 'It let #41 land first. While it waits, it fits its change onto main.', `${when}: sample:c3-63 with gaveWayFixing false`);
    assert.ok(row('widgetshop:c4-5').textContent.includes('beyond the cap: main is red'), `${when}: widgetshop:c4-5 with beyond "main is red"`);
    assert.equal(row('widgetshop:c4-5').querySelector('.board-gaveway'), null, `${when}: widgetshop:c4-5 with no gaveWay shows none`);
    assert.ok(!row('sample:c3-63').textContent.includes('beyond the cap'), `${when}: sample:c3-63 with no beyond shows none`);
    assert.equal(panel(w, 'belt').querySelector('.board-donewhen, .board-seats-line, [data-act="seats"]'), null, `${when}: no other card line shows`);
  };
  check('page opened at All projects');
  pickProject(w, 'sample');
  pickProject(w, '');
  check('All projects picked after sample');
});

// Bug it catches: a Save from a card's Settings in Needs you said "Done" in Held and queued issues (the Board panel
// used last), not on the card it was made on.
test('Save from a blocked card\'s Settings in Needs you says what it did under that card', async () => {
  const w = boot({ tab: 'control' });
  deliver(w, full());
  act(needsRow(w, 'c2-13'), 'seats').click();
  const form = () => needsRow(w, 'c2-13').querySelector('.board-seats-form');
  const sel = act(form(), 'seat-model-builder');
  sel.value = 'claude-fable-5-2'; sel.dispatchEvent(new w.Event('change'));
  act(form(), 'seats-save').click();
  await settled();
  assert.deepEqual(w.posts.map((p) => p.body), [{ action: 'card', args: ['13', 'builder', 'claude-fable-5-2'], repo: 'sample' }], 'Save on c2-13 sends its builder');
  const said = needsRow(w, 'c2-13').querySelector('.board-foot .board-note');
  assert.equal(said && said.textContent, 'Done. The Board shows it in about a minute.', 'Save on c2-13: the line under c2-13');
  assert.equal(board(w).querySelector('.board-note').textContent, '', 'Save on c2-13: Held and queued issues says nothing');
  assert.equal(act(needsRow(w, 'c2-13'), 'seats').getAttribute('aria-expanded'), 'false', 'Save on c2-13 closes its form');
});

// Bug it catches: opening a card's Settings or its Done-when line drew the card's lines again, and the control that was
// pressed left the page, so the keyboard focus went to the page's top.
test('Settings and the Done-when line keep the keyboard focus when they open on a card row', async () => {
  const w = boot({ tab: 'control' });
  const data = full();
  data.panels.board.data.landed[0].doneWhen = { items: 2, met: 1, failed: ['D2'] };
  deliver(w, data);
  const settings = () => act(needsRow(w, 'c2-13'), 'seats');
  settings().focus();
  settings().click();
  assert.equal(settings().getAttribute('aria-expanded'), 'true', 'Settings on c2-13 in Needs you opens its form');
  assert.equal(w.document.activeElement, settings(), 'Settings on c2-13 in Needs you keeps the focus');
  panel(w, 'landed').querySelector('.tool.collapse').click();  // Landed today starts closed on Overview
  const sum = () => panel(w, 'landed').querySelector('li[data-key="sample/c5-7"] summary[data-act="donewhen"]');
  sum().focus();
  assert.equal(w.document.activeElement, sum(), 'the Done-when line of c5-7 in Landed today takes the focus');
  sum().parentNode.open = true; sum().parentNode.dispatchEvent(new w.Event('toggle'));
  await settled();
  assert.ok(sum().parentNode.querySelector('.board-donewhen-items, .board-from'), 'the Done-when line of c5-7 in Landed today shows its items or why not');
  assert.equal(w.document.activeElement, sum(), 'the Done-when line of c5-7 in Landed today keeps the focus');
});

// A card whose step the engine ended for making no progress must say so, or the owner cannot tell a card that ran
// twice from one that ran once. Bug it catches: the stall line left with the Board's Building and Needs you columns.
test('a stalled card says how many times the engine ended its step on its On the belt and Needs you rows, and nothing when none did', () => {
  const w = boot({ tab: 'control' });
  const data = full(), b = data.panels.board.data;
  b.review[0].stalls = 1;
  b.blocked[0].stalls = 2;
  deliver(w, data);
  const stall = (el) => { const s = el.querySelector('.board-stalls'); return s ? s.textContent : null; };
  assert.equal(stall(panel(w, 'belt').querySelector('li[data-key="sample:c3-63"]')), 'Stalled once: ended for no progress', 'sample:c3-63 on the belt, stalls 1');
  assert.equal(stall(panel(w, 'needs').querySelector('li[data-key^="blocked:c2-13"]')), 'Stalled 2 times: ended for no progress', 'blocked c2-13, stalls 2');
  assert.equal(stall(panel(w, 'needs').querySelector('li[data-key^="waiting:c1-12"]')), null, 'waiting c1-12, no stall: shows none');
});

// #305. A fully met check showed only "Done when: 2 of 2 met", so the owner could not read what each item's evidence
// was or whether the reviewer checked it. Bugs: the Landed today row has no Done-when line (it left with the Board's
// Landed today column); the line does not open to each item with its text, the builder's evidence and the reviewer's
// answer; the items are read before the line is opened instead of on demand; a redraw closes the open line or reads
// the items again.
test("a landed card's Done-when line on its Landed today row opens to each item, its evidence and who gave it, read when opened", async () => {
  const w = boot({ tab: 'control' });
  const data = full();
  data.panels.board.data.landed[0].doneWhen = { items: 2, met: 2, failed: [] };
  w.donewhenReply = { ok: true, status: 200, json: () => Promise.resolve({ card: 'c5-7', items: [
    { n: 1, text: 'the first thing', builder: 'D1 met: lib/t.test.sh case one succeeds', reviewer: 'holds' },
    { n: 2, text: 'the second thing', builder: 'D2 met: a.txt:2 holds it', reviewer: null }] }) };
  deliver(w, data);
  const det = () => panel(w, 'landed').querySelector('li[data-key="sample/c5-7"] details.board-donewhen');
  assert.ok(det(), 'the Landed today row of sample/c5-7 has its Done-when line');
  assert.equal(det().querySelector('summary').textContent, 'Done when: 2 of 2 met');
  assert.equal(w.donewhenAsks, undefined, 'nothing is read before the line is opened');
  det().open = true; det().dispatchEvent(new w.Event('toggle'));
  assert.equal(det().querySelector('.board-from').textContent, 'Reading the items…');
  for (let i = 0; i < 5; i += 1) await settle();
  assert.deepEqual(w.donewhenAsks, ['donewhen?repo=sample&card=c5-7'], "the card's own items are asked for, once");
  const items = () => Array.from(det().querySelectorAll('.board-donewhen-items > li'), (li) =>
    [li.querySelector('.board-donewhen-item').textContent, ...Array.from(li.querySelectorAll('.board-donewhen-said > li'), (x) => x.textContent)]);
  const want = [['D1: the first thing', 'Builder: D1 met: lib/t.test.sh case one succeeds', 'Reviewer: the evidence holds'],
    ['D2: the second thing', 'Builder: D2 met: a.txt:2 holds it']];
  assert.deepEqual(items(), want, 'each item: its text, the builder line, and the reviewer line where there is one');
  next(w, data);
  for (let i = 0; i < 5; i += 1) await settle();
  assert.ok(det().open, 'a redraw keeps the line open');
  assert.deepEqual(items(), want, 'and its items');
  assert.equal(w.donewhenAsks.length, 1, 'a redraw of the same check reads nothing again');
  // While it is open, a move of the card with the same count reads it again: its time. Only the Board's part changes
  // (a new snapshot, as the feed sends one): the Landed today part stays as it was, so its row is drawn again by the
  // Board (footChanged) or not at all.
  const moved = clone(data);
  moved.panels.board.data.landed[0].time = iso(T0 + 60000);
  next(w, moved);
  for (let i = 0; i < 5; i += 1) await settle();
  assert.equal(w.donewhenAsks.length, 2, 'an open line of a card whose time moved is read again');
});
