// SPDX-License-Identifier: Apache-2.0
// One measure round a frame (issue 498) on Control Tower v2's page (index.html): a read of the layout after a write lays
// the page out again, so each read the page makes is a layout the owner waits for while they scroll. A refresh
// measures each cut panel once, in arrange(); the feed's events of one version draw the tabs and the KPI tiles once,
// at the next frame; the tiles are measured only when what they show changed; a feed that opens or closes draws Health
// alone. v2 hides each panel's length grip (parts/ct-shell.js fixLayout), so a panel is cut at its default length,
// and the Board panel, whose length is all its rows, is never cut.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, next, settle, full, iso, clone, tick, cases, pending, T0 } from './dashboard-view.helpers.mjs';
import { v2, $, shown, live } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// Every getBoundingClientRect the page makes, by the element it was asked of.
function counted(w) {
  const asked = [];
  w.Element.prototype.getBoundingClientRect = function () {
    asked.push(this);
    return { left: 0, top: 0, right: 300, bottom: 90, width: 300, height: 90 };
  };
  return asked;
}
const frame = (w) => { for (const f of w.frames.splice(0)) f(); };
const body = (w, id) => shown(w, id).querySelector('.panel-body');
// n copies of the list's first item, each its own card and issue.
const many = (list, n) => Array.from({ length: n }, (_, i) => ({ ...clone(list[0]), card: `c9-${100 + i}`, issue: 100 + i, title: `Issue ${i}` }));
// Live Floor's On the Belt with 23 cards on the belt: longer than the panel's length, so the panel is cut.
function longBelt() {
  const d = full();
  d.panels.belt.data.cards = many(d.panels.belt.data.cards, 23);
  d.panels.belt.data.cap = 23;
  return d;
}

// Bug it guards: a clip() in draw() measured a cut panel's rows when the panel was drawn, and arrange() measured them
// again: two layouts for each refresh. On the Belt is the panel v2 cuts with no grip: a panel with a list of its own
// (Needs you, Landed, Cost) shows Show more past its step instead, and is not cut.
test('a refresh measures the rows of a cut panel once, in arrange(), not also when the panel is drawn', () => {
  const w = v2({ query: '?tab=overview&view=active', reducedMotion: true });
  deliver(w, longBelt());
  frame(w);
  assert.equal(body(w, 'belt').classList.contains('scrolls'), true, 'On the Belt is cut at its length');
  const asked = counted(w);
  const renders = () => Number(shown(w, 'belt').dataset.renders);
  const before = renders();
  // At each read of a row, how many times the panel had been drawn again.
  const seen = [];
  const plain = w.Element.prototype.getBoundingClientRect;
  w.Element.prototype.getBoundingClientRect = function () { if (body(w, 'belt') !== this && body(w, 'belt').contains(this)) seen.push(renders() - before); return plain.call(this); };
  const d = longBelt();
  d.panels.belt.data.cards[0].title = 'A new title';
  next(w, d);
  assert.equal(renders() - before, 1, 'the panel was drawn again');
  // A clip() in draw() measured the panel's rows once more, between the panel's writes (a layout each).
  const rows = asked.filter((el) => el !== body(w, 'belt') && body(w, 'belt').contains(el)).length;
  assert.equal(rows, 1, `the rows are measured once: ${rows}`);
  assert.deepEqual(seen, [1], 'the read comes after the panel was drawn: the arrange() round');
});

// Bug it catches: with a tip open, arrange() placed the tip right after its write pass: placeTip read the tip's item
// box after the cuts were written, a second layout in the same round.
test('a refresh with a tip open reads the tip\'s item at the next frame, not after the round\'s writes', () => {
  const w = v2({ query: '?tab=overview&view=active', reducedMotion: true });
  deliver(w, longBelt());
  frame(w);
  const item = Array.from(w.document.querySelectorAll('[data-tip]')).find((el) => !el.closest('[hidden]') && !shown(w, 'belt').contains(el));
  item.click();
  assert.equal(item.getAttribute('aria-describedby'), 'tip', 'the tip is open on its item');
  const asked = counted(w), d = longBelt();
  d.panels.belt.data.cards[0].title = 'A new title';
  next(w, d);
  assert.equal(asked.includes(item), false, 'the round reads no box of the tip\'s item');
  frame(w);
  assert.equal(asked.includes(item), true, 'the next frame places the tip under its item');
});

test('the feed\'s events of one version draw the tiles once, at the next frame; an event for another tab measures nothing; a new Density fits them again', () => {
  const w = v2({ feed: true, reducedMotion: true });
  // jsdom lays nothing out: the tiles' line is given a width, so the tiles are fitted (and measured) as in a browser.
  Object.defineProperty(w.document.getElementById('stats'), 'clientWidth', { configurable: true, get: () => 2000 });
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', full());
  frame(w);
  // The data grows old: the mark says Stale and the Restart button shows.
  tick(w, 400000);
  const restart = w.document.getElementById('restart');
  assert.equal(restart.hidden, false, 'Stale shows Restart');
  const asked = counted(w);
  const stats = w.document.getElementById('stats');
  const inHead = () => asked.filter((el) => stats.contains(el));
  const version = iso(w.clock), d = full();
  d.panels.belt.data.cards = d.panels.belt.data.cards.slice(0, 1);
  d.panels.belt.data.cards[0].title = 'A new title';
  d.panels.landed.data.cards[0].title = 'A new title';
  // Today and 7 days both rise: with no motion a count lands at once, and a fit there comes before 7 days is written.
  d.panels.cost.data.cards.todayUsd = 6.25;
  d.panels.cost.data.cards.weekUsd = 16;
  for (const id of ['belt', 'landed', 'cost']) es.emit('panel', { id, part: clone(d.panels[id]), updatedAt: version });
  // An event that clears Stale hides Restart: a fit at once measures the tiles before the queued draw.
  assert.equal(restart.hidden, true, 'the new data clears Stale');
  // The round changes the panels in place and reads nothing of the tiles: no tile is read, and the tiles are not
  // fitted, before the frame.
  assert.deepEqual(inHead(), [], 'no tile is measured before the frame');
  // One frame for the panels' arrange() and one for the tabs and the tiles, not one for each event.
  assert.equal(w.frames.length, 2, `the three events ask for two frames: ${w.frames.length}`);
  assert.equal($(w, '#stats > .stat[data-stat="belt"]').textContent.startsWith('2'), true, 'nor drawn');
  asked.length = 0;
  frame(w);
  assert.match($(w, '#stats > .stat[data-stat="belt"]').textContent, /^1/, 'the frame draws the tiles');
  const tiles = w.document.querySelectorAll('#stats > .stat');
  assert.equal(tiles.length, 7, 'v2 draws its 7 KPI tiles');
  for (const t of tiles) assert.equal(inHead().filter((el) => el === t).length, 1, `${t.dataset.stat} is measured once`);
  assert.equal(w.frames.length, 0, 'and the frame asks for no other');
  // A part of the Tests destination changes nothing on Live Floor and nothing in the tiles: no read of the layout at all.
  asked.length = 0;
  const tests = clone(d.panels.tests);
  tests.data.readAt = iso(w.clock);
  es.emit('panel', { id: 'tests', part: tests, updatedAt: iso(w.clock) });
  frame(w);
  assert.equal(w.frames.length, 0, 'the frame ran');
  assert.deepEqual(asked.map((el) => el.className), [], 'nothing was measured');
  // Compact changes the tiles' padding and figures: the tiles are fitted again at the same window width.
  $(w, '#customize-open').click();
  const compact = $(w, '#customize input[name="choice-density"][value="compact"]');
  compact.checked = true;
  compact.dispatchEvent(new w.Event('change', { bubbles: true }));
  frame(w);
  for (const t of tiles) assert.equal(inHead().filter((el) => el === t).length, 1, `a new Density fits ${t.dataset.stat} again`);
});

// Bug it catches: under 560px each shell draw placed the top figures (TOP.place) and read the KPI row's box for the
// dock's top (--ct-kpi-end), so a Tests event on Live Floor made a layout read though nothing in the top row moved.
test('at phone width an event for another tab reads no KPI box', () => {
  const w = v2({ feed: true, reducedMotion: true, width: 390 });
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  const d = full(), testsAt = (ms) => {
    const tests = clone(d.panels.tests);
    tests.data.readAt = iso(ms);
    es.emit('panel', { id: 'tests', part: tests, updatedAt: iso(ms) });
    frame(w);
  };
  es.emit('snapshot', d);
  frame(w);
  // The first event turns the feed's word from Loading to Live, a change of the top row that is measured.
  testsAt(w.clock);
  const asked = counted(w);
  testsAt(w.clock + 1000);
  assert.equal(asked.filter((el) => el.id === 'kpi-strip').length, 0, 'the KPI row is not measured');
  // A scroll still moves the dock's top with the row.
  w.dispatchEvent(new w.Event('scroll'));
  assert.equal(asked.filter((el) => el.id === 'kpi-strip').length, 1, 'a scroll measures it');
  // Bug it catches: a restart's note shows the alert strip over the KPI row and pushes the row down, but the dock's
  // key held only the row's own texts, so the dock kept the row's old bottom and covered it. The host's answer sets
  // the note (app-feed.js restart()); the next second's tick shows the strip and places the top row.
  w.document.getElementById('restart-note').textContent = 'Restarting. The page catches up in about a minute.';
  tick(w, 1000);
  assert.equal(w.document.getElementById('alert-strip').hidden, false, 'the note shows the strip');
  assert.equal(asked.filter((el) => el.id === 'kpi-strip').length, 2, 'a restart note over the row measures it again');
});

// Bug it catches (self-heals entry h00d506b5daf7): confirming Restart feed in Machine Pulse at phone width showed the
// restart note above the KPI row without calling TOP.place(), leaving the Needs you dock over the KPI row until tick.
test('at phone width confirming Restart feed measures the KPI row immediately without waiting for a tick', async () => {
  const w = v2({ feed: true, reducedMotion: true, width: 390 });
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', full());
  frame(w);
  $(w, '#pill-needs').click();
  $(w, '#pill-pulse').click();
  const btn = w.document.querySelector('#pulse-more [data-act="pulse-restart"]');
  assert.ok(btn, 'Machine Pulse has Restart feed');
  let finish;
  w.reply = new Promise((r) => { finish = r; });
  btn.click(); // arm
  const asked = counted(w);
  btn.click(); // confirm
  assert.equal(w.document.getElementById('alert-strip').hidden, false, 'confirming Restart feed shows the alert strip');
  assert.equal(asked.filter((el) => el.id === 'kpi-strip').length, 1, 'confirming Restart feed measures the KPI row immediately before any tick');
  finish({ ok: true, status: 200, text: () => Promise.resolve('restarted') });
  await settle(); await settle();
  assert.equal(asked.filter((el) => el.id === 'kpi-strip').length, 2, 'the restart reply updates the note and measures the KPI row again');
});

// Bug it guards: every resize fitted the head again, so a change of the window's height alone (a phone's address bar
// shown or hidden) measured every tile though nothing in the tiles changed.
test('a resize of the window\'s height alone measures no tile; a new width fits them again', () => {
  const w = v2({ feed: true, reducedMotion: true });
  Object.defineProperty(w.document.getElementById('stats'), 'clientWidth', { configurable: true, get: () => 2000 });
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', full());
  frame(w);
  const asked = counted(w);
  const stats = w.document.getElementById('stats');
  Object.defineProperty(w, 'innerHeight', { configurable: true, value: w.innerHeight - 120 });
  w.dispatchEvent(new w.Event('resize'));
  assert.deepEqual(asked.filter((el) => stats.contains(el)).map((el) => el.className), [], 'a height-only resize measures no tile');
  Object.defineProperty(w, 'innerWidth', { configurable: true, value: w.innerWidth - 200 });
  w.dispatchEvent(new w.Event('resize'));
  assert.ok(asked.some((el) => el.matches('#stats > .stat')), 'a new width fits the tiles again');
});

test('a feed that closes and opens again draws Health again; every other panel keeps its nodes', () => {
  const w = v2({ feed: true });
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', full());
  frame(w);
  // Each panel v2's page holds on the Overview tab (Live Floor, Queue and Telemetry), shown or not.
  const ids = Array.from(w.document.querySelectorAll('#grid > .panel'), (p) => p.dataset.panel);
  assert.ok(ids.includes('health') && ids.includes('belt') && ids.includes('board'), `the page holds Health and the panels beside it: ${ids}`);
  const others = ids.filter((id) => id !== 'health');
  const el = (id) => w.document.getElementById(`panel-${id}`);
  const nodes = Object.fromEntries(others.map((id) => [id, Array.from(el(id).querySelectorAll('.panel-body *'))]));
  const renders = Object.fromEntries(ids.map((id) => [id, Number(el(id).dataset.renders)]));
  es.readyState = 0; es.emit('error');
  assert.equal(Number(el('health').dataset.renders), renders.health + 1, 'a close draws Health again');
  es.readyState = 1; es.emit('open');
  assert.equal(Number(el('health').dataset.renders), renders.health + 2, 'an open draws Health again');
  frame(w);
  for (const id of others) {
    assert.equal(Number(el(id).dataset.renders), renders[id], `${id} is not drawn again`);
    const now = Array.from(el(id).querySelectorAll('.panel-body *'));
    assert.ok(now.length === nodes[id].length && now.every((n, i) => n === nodes[id][i]), `${id} keeps the same nodes`);
  }
});

// Bug it catches: on opening, the feed's snapshot came before the page's first alive.js, so the mark judged data older
// than STALE_MS with no idle wait (idleSec unread) and said Stale, and told the owner to restart a healthy idle feed.
test('a snapshot 400 s old before the first heartbeat is not Stale; the heartbeat of an idle Board says Live', () => {
  const w = live({}, full(T0 - 380000));
  const word = () => $(w, '#status').dataset.word;
  assert.notEqual(word(), 'Stale', 'the idle wait is not known yet');
  assert.equal($(w, '#restart').hidden, true, 'no Restart before the heartbeat is read');
  w.DASH_ALIVE = { at: iso(w.clock), snapshotAgeSec: 400, idleSec: 600 };
  pending(w, 'alive.js').dispatchEvent(new w.Event('load'));
  assert.equal(word(), 'Live', 'the heartbeat says the Board is in its idle wait');
});

// Bug it catches: hard-coding IDLE_MS in app.js ignored a shorter IDLE_CYCLE sent by the collector in idleCycleSec.
test('before the first heartbeat a snapshot respects idleCycleSec: within limit is not Stale, past limit is Stale', () => {
  const wOk = live({}, { ...full(T0 - 380000), idleCycleSec: 600 });
  assert.notEqual($(wOk, '#status').dataset.word, 'Stale', 'within STALE_MS + idleCycleSec waits for the heartbeat');
  const w = live({}, { ...full(T0 - 500000), idleCycleSec: 120 });
  assert.equal($(w, '#status').dataset.word, 'Stale', 'past STALE_MS + collector idleCycleSec is Stale');
  assert.equal($(w, '#restart').hidden, false, 'Stale shows Restart');
});
