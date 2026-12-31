// SPDX-License-Identifier: Apache-2.0
// One measure round a frame (issue 498) on Control Tower v2's page (index.html): a read of the layout after a write lays
// the page out again, so each read the page makes is a layout the owner waits for while they scroll. A refresh
// measures each cut panel once, in arrange(); the feed's events of one version draw the tabs and the KPI tiles once,
// at the next frame; the tiles are measured only when what they show changed; a feed that opens or closes draws Health
// alone. v2 hides each panel's length grip (parts/ct-shell.js fixLayout), so a panel is cut at its default length,
// and the Board panel, whose length is all its rows, is never cut.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { cssAt, deliver, next, settle, full, iso, clone, tick, advance, seen, cases, pending, refresh, STUB_RO, T0 } from './dashboard-view.helpers.mjs';
import { v2, $, shown, live, aliveBeat, coreOf, resizeTo } from './dashboard-view.ct2-helpers.mjs';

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
const body = (w, id) => shown(w, id).querySelector(':scope > .panel-body');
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
  // The loop controls now sit inside the belt header, outside the card body that arrange() measures.
  const cards = body(w, 'belt');
  const item = Array.from(w.document.querySelectorAll('[data-tip]')).find((el) => !el.closest('[hidden]') && !cards.contains(el));
  item.click();
  assert.equal(item.getAttribute('aria-describedby'), 'tip', 'the tip is open on its item');
  const asked = counted(w), d = longBelt();
  d.panels.belt.data.cards[0].title = 'A new title';
  next(w, d);
  assert.equal(asked.includes(item), false, 'the round reads no box of the tip\'s item');
  frame(w);
  assert.equal(asked.includes(item), true, 'the next frame places the tip under its item');
});

function waitingBoard() {
  const w = v2({ width: 1440, reducedMotion: true, extra: `
    window.termsReply = new Promise((resolve) => { window.resolveTerms = resolve; });
    DASH_APP.core((app) => {
      app.headMod.tiles.unshift({ key: 'extra', label: 'Extra', panel: 'board', read: () => ({ value: 1 }) });
      return {};
    });
  ` });
  const strip = $(w, '#kpi-strip'), { box, tiles } = coreOf(w).headView;
  assert.equal(tiles.length, 8);
  // The box shrinks to 900 px after six figures fit, leaving 50 px beside the time.
  Object.defineProperty(box, 'clientWidth', { get: () => strip.hidden ? 0 : Math.min(950, 150 * box.querySelectorAll('.stat:not([hidden])').length) });
  let reads = 0;
  for (const { a } of tiles) a.getBoundingClientRect = () => { reads += 1; return { width: 150 }; };
  const hidden = () => Array.from(box.querySelectorAll('.stat[hidden]'), (a) => a.dataset.stat);
  async function reply(mode) {
    w.resolveTerms({ ok: true, status: 200, json: async () => ({ mode, unlocked: true, sessions: [] }) });
    await settle();
    await settle();
  }
  return { w, strip, hidden, reply, reads: () => reads };
}

test('a snapshot before Terminal replies off still fits the figures when Live Floor appears', async () => {
  const { w, strip, hidden, reply } = waitingBoard();
  deliver(w, full());
  frame(w);
  assert.equal(strip.hidden, true);
  assert.deepEqual(hidden(), []);
  await reply('off');
  assert.equal(strip.hidden, false);
  assert.deepEqual(hidden(), ['week', 'per']);
});

test('leaving Terminal fits the figures before they overlap the update time and the same room needs no second fit', async () => {
  const { w, strip, hidden, reply, reads } = waitingBoard();
  await reply('local');
  assert.equal(w.document.documentElement.dataset.ctDest, 'terminal');
  $(w, '#nav-live').click();
  assert.equal(strip.hidden, false);
  assert.deepEqual(hidden(), ['week', 'per']);
  const first = reads();
  $(w, '#nav-queue').click();
  assert.equal(w.document.documentElement.dataset.ctDest, 'queue');
  assert.deepEqual(hidden(), ['week', 'per']);
  assert.equal(reads(), first, 'the next page leaves the fitted figures alone');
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
  w.dispatchEvent(new w.Event('scroll'));
  assert.equal(asked.filter((el) => el.id === 'kpi-strip').length, 0, 'the full-screen dock ignores scroll');
  w.document.getElementById('new-view').hidden = false;
  tick(w, 1000);
  assert.equal(w.document.getElementById('alert-strip').hidden, false, 'the new-view notice shows the strip');
  assert.equal(asked.filter((el) => el.id === 'kpi-strip').length, 0, 'alert changes do not reposition the dock');
});

test('at phone width Restart feed shows progress in its button without measuring behind the full-screen dock', async () => {
  const w = v2({ feed: true, reducedMotion: true, width: 390, query: '?dock=open' });
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', full());
  frame(w);
  assert.equal(w.document.getElementById('action-dock').hidden, false, 'Needs you dock starts open');
  $(w, '#pill-pulse').click();
  const btn = w.document.querySelector('#pulse-more [data-act="pulse-restart"]');
  assert.ok(btn, 'Machine Pulse has Restart feed');
  let finish;
  w.reply = new Promise((r) => { finish = r; });
  btn.click(); // arm
  const asked = counted(w);
  btn.click(); // confirm
  assert.equal(btn.classList.contains('is-run'), true, 'confirming Restart feed shows progress on the button');
  assert.equal(btn.textContent, 'Restarting');
  assert.equal(asked.filter((el) => el.id === 'kpi-strip').length, 0, 'confirm skips KPI measurement');
  finish({ ok: true, status: 200, text: () => Promise.resolve('restarted') });
  await settle(); await settle();
  assert.equal(asked.filter((el) => el.id === 'kpi-strip').length, 0, 'reply skips KPI measurement');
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

test('a fresh file and a failed refresh hid five-minute-old cards until a confirming beat', () => {
  const data = full(), at = iso(T0 - 300000);
  data.panels.belt.data.snapshots = [{ repo: 'current', at: iso(T0) }, { repo: 'quiet', at }];
  const w = live({}, data);
  const word = () => $(w, '#status').dataset.word;
  // The snapshot arrives before alive.js. A quiet project can still be confirmed by that first read.
  assert.equal(word(), 'Loading');
  assert.equal($(w, '#restart').hidden, true);
  aliveBeat(w, null);
  assert.equal(word(), 'Stale');
  assert.equal($(w, '#updated').textContent, '5 min ago');
  assert.match($(w, '#banner').textContent, /quiet.*5 min/);
  w.sources[0].emit('panel', { id: 'belt', updatedAt: iso(T0), part: { error: 'ssh timed out', data: null } });
  assert.equal(word(), 'Stale');
  assert.equal($(w, '#updated').textContent, '5 min ago');
  w.sources[0].emit('snapshot', data);
  refresh(w);
  w.DASH_ALIVE = { at: iso(T0), stream: { beats: { quiet: { readAt: at, at: iso(T0) } } } };
  pending(w, 'alive.js').dispatchEvent(new w.Event('load'));
  tick(w, 1000);
  assert.equal(word(), 'Live');
  assert.equal($(w, '#updated').textContent, 'under a minute ago');
});

// Bug it catches: during a build of the card summaries the notice told the owner to restart the feed, which does not help.
test('a summary build explains old data with no restart button; after a failed build the restart is back', () => {
  const data = full(), read = { repo: 'sample', at: iso(T0 - 300000), building: true };
  data.panels.belt.data.snapshots = [read];
  const w = live({}, data);
  aliveBeat(w, null);
  assert.equal($(w, '#banner').textContent,
    'Conveyor is building the card summaries again after an update. The data is 5 min old and updates by itself.');
  assert.equal($(w, '#restart').hidden, true);
  read.building = false;
  w.sources[0].emit('snapshot', data);
  tick(w, 1000);
  assert.match($(w, '#banner').textContent, /^Stale: .* 5 min old.*press Restart the Board's feed/);
  assert.equal($(w, '#restart').hidden, false);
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

// Bug it catches: incoming snapshots and panel events redrew panels hidden behind data-ct-off (wasting DOM work), or
// once skipped, left reopened panels stale, broke Health telemetry badges / tickHealth(), or left Needs / Action Dock
// and Board cardFoot stale.
test('refreshes skip data-ct-off panel redraws, draw immediately on reopen, and keep Health badge, Needs and Action Dock current', async () => {
  const w = v2({ feed: true, reducedMotion: true });
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  const el = (id) => w.document.getElementById(`panel-${id}`);
  const renders = (id) => Number(el(id).dataset.renders || 0);
  const d0 = full();
  es.emit('snapshot', d0);
  frame(w);
  // Active view (Live Floor › On the Belt) draws visible panels, Action Dock (needs) and Health (keepHealth), while
  // data-ct-off panels skip DOM rendering yet still expose sub-view counts.
  assert.equal(renders('belt'), 1, 'visible belt panel draws');
  assert.equal(renders('board-loop'), 1, 'visible board-loop panel draws');
  assert.equal(renders('needs'), 1, 'Action Dock Needs panel draws');
  assert.equal(renders('health'), 1, 'hidden Health still draws via keepHealth for Telemetry badge');
  for (const id of ['landed', 'declined', 'board', 'cost', 'metrics']) {
    assert.equal(el(id).hasAttribute('data-ct-off'), true, `${id} is hidden behind data-ct-off`);
    assert.equal(renders(id), 0, `${id} skips DOM draw while data-ct-off`);
  }
  assert.equal($(w, '#sub-landed .sub-count').textContent, '2', 'deferred landed panel still updates sub-view count');
  assert.equal($(w, '#nav-telemetry .nav-badge').hidden, true, 'healthy snapshot has no Telemetry fault badge');
  assert.match($(w, '#pill-needs').textContent, /2/, 'Needs pill starts at 2 stopped cards');
  assert.match($(w, '#action-dock .dock-count').textContent, /3 open/, 'Action Dock count starts at 3 open');

  // Incoming updates while hidden still skip data-ct-off DOM redraws, while updating Health badge, Needs and Action Dock.
  const d1 = full(w.clock + 1000);
  d1.panels.landed.data.cards[0].title = 'Updated while hidden';
  d1.panels.landed.data.cards.push({ ...clone(d1.panels.landed.data.cards[0]), card: 'c9-99', issue: 99, title: 'Third landed card' });
  d1.panels.landed.data.count = 3;
  d1.panels.board.data.queue[0].title = 'Updated queue card';
  d1.panels.health.data.host.reachable = false;
  d1.panels.health.data.host.error = 'host offline';
  d1.panels.needs.data.cards.blocked.push({ repo: 'sample', card: 'c9-44', issue: 44, title: 'New blocked card', reason: 'build failed', since: iso(w.clock), url: 'https://example.com/44' });
  for (const id of ['landed', 'board', 'health', 'needs']) es.emit('panel', { id, part: clone(d1.panels[id]), updatedAt: iso(w.clock + 1000) });
  frame(w);
  assert.equal(renders('landed'), 0, 'landed panel skips incremental redraw while data-ct-off');
  assert.equal(renders('board'), 0, 'board panel skips incremental redraw while data-ct-off');
  assert.equal($(w, '#sub-landed .sub-count').textContent, '3', 'deferred landed count updates to 3');
  assert.equal($(w, '#nav-telemetry .nav-badge').hidden, false, 'keepHealth updates Telemetry badge when Health fails');
  assert.equal($(w, '#nav-telemetry .nav-badge').textContent, '1', 'Telemetry badge shows 1 Health fault');
  assert.match($(w, '#pill-needs').textContent, /3/, 'Needs pill count updates from 2 to 3');
  assert.match($(w, '#action-dock .dock-count').textContent, /4 open/, 'Action Dock count updates from 3 to 4');
  assert.match($(w, '#action-dock').textContent, /New blocked card/, 'Action Dock redraws with new Needs item');

  // Changing Density (applyLayout) does not force-render dirty data-ct-off panels.
  $(w, '#customize-open').click();
  const compact = $(w, '#customize input[name="choice-density"][value="compact"]');
  compact.checked = true;
  compact.dispatchEvent(new w.Event('change', { bubbles: true }));
  frame(w);
  assert.equal(renders('landed'), 0, 'applyLayout leaves dirty data-ct-off panel unrendered');

  // tickHealth() still ticks hidden Health when its Data row ages past 90 s without a new snapshot.
  aliveBeat(w, iso(w.clock));
  const dOk = full(w.clock + 2000);
  dOk.panels.health.data.stream = { live: true, heardAt: iso(w.clock), since: null, error: null };
  es.emit('panel', { id: 'health', part: clone(dOk.panels.health), updatedAt: iso(w.clock + 2000) });
  frame(w);
  assert.equal($(w, '#nav-telemetry .nav-badge').hidden, true, 'Health fault clears on clean part with live heartbeat');
  const healthBefore = renders('health');
  tick(w, 95000);
  assert.ok(renders('health') > healthBefore, 'tickHealth redraws hidden Health when Data row ages past live window');
  assert.equal($(w, '#nav-telemetry .nav-badge').hidden, false, 'tickHealth updates Telemetry badge on aged Data row');

  // Reopening Landed Today immediately draws the deferred panel with the latest data.
  $(w, '#sub-landed').click();
  assert.equal(el('landed').hasAttribute('data-ct-off'), false, 'landed is visible after reopen');
  assert.equal(renders('landed'), 1, 'reopening draws deferred landed panel immediately');
  assert.match(el('landed').textContent, /Updated while hidden/, 'reopened landed panel shows latest data');
  assert.match(el('landed').textContent, /Third landed card/, 'reopened landed panel includes added card');

  // While on Landed Today, every Board panel (board-loop, board-push, board) is data-ct-off; a Board update skips
  // their DOM redraws yet folded() still feeds board data for Action Dock / cardFoot, and reopening Queue draws board.
  const loopBefore = renders('board-loop');
  const d2 = clone(d1);
  d2.panels.board.data.queue[0].title = 'Fresh queue after landed';
  d2.panels.board.data.blocked[0].doneWhen = { items: 2, met: 1, failed: ['D2 failed'] };
  es.emit('panel', { id: 'board', part: clone(d2.panels.board), updatedAt: iso(w.clock + 3000) });
  frame(w);
  await settle();
  assert.equal(renders('board-loop'), loopBefore, 'hidden board-loop skips redraw');
  assert.equal(renders('board'), 0, 'hidden board still skips redraw');
  assert.match($(w, '#action-dock').textContent, /Done when: 1 of 2 met/, 'Action Dock cardFoot updates even when every Board panel is data-ct-off');
  $(w, '#nav-queue').click();
  assert.equal(el('board').hasAttribute('data-ct-off'), false, 'board is visible after opening Queue');
  assert.equal(renders('board'), 1, 'reopening Queue draws deferred board panel immediately');
  assert.match(el('board').textContent, /Fresh queue after landed/, 'reopened board panel shows latest queue item');
});

// Bug it catches: app-feed.js / app-tabs.js and ct-shell.js both ran drawHead() on every refresh (two head/machine/
// overlay passes per update) or ran shell draw() before machine head and overlays updated.
test('each refresh runs drawHead once, with machine head and overlays updated before ct-shell draw', () => {
  const w = v2({ feed: true, reducedMotion: true });
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', full());
  frame(w);

  const headCalls = [];
  w.DASH_APP.overlay({
    part: 'machine',
    draw(d) {
      headCalls.push({
        dataState: d && d.state,
        machineHeadState: w.document.getElementById('machine-head').dataset.state,
        pulseWordDuringHead: $(w, '#pill-pulse .pulse-word').textContent,
      });
    },
  });

  // 1) Full snapshot refresh (apply): exactly one drawHead(), machine head updated before Machine Pulse pill.
  const dPaused = full(w.clock + 1000);
  dPaused.panels.machine.data.state = 'paused';
  es.emit('snapshot', dPaused);
  frame(w);
  assert.equal(headCalls.length, 1, 'snapshot refresh calls drawHead() once');
  assert.equal(headCalls[0].machineHeadState, 'paused', 'machine head updates during drawHead() before overlays');
  assert.equal(headCalls[0].pulseWordDuringHead, 'Running', 'ct-shell draw() runs after drawHead(), not before');
  assert.equal($(w, '#pill-pulse .pulse-word').textContent, 'Paused', 'ct-shell Machine Pulse reflects new state after drawHead()');

  // 2) Incremental SSE panel update (headSoon): exactly one drawHead(), same shell order.
  headCalls.length = 0;
  const dRun = full(w.clock + 2000);
  dRun.panels.machine.data.state = 'running';
  es.emit('panel', { id: 'machine', part: clone(dRun.panels.machine), updatedAt: iso(w.clock + 2000) });
  assert.equal(headCalls.length, 0, 'headSoon defers drawHead() to the frame');
  frame(w);
  assert.equal(headCalls.length, 1, 'incremental panel update calls drawHead() once');
  assert.equal(headCalls[0].machineHeadState, 'running', 'machine head updates during incremental drawHead()');
  assert.equal(headCalls[0].pulseWordDuringHead, 'Paused', 'ct-shell draw() still runs after drawHead()');
  assert.equal($(w, '#pill-pulse .pulse-word').textContent, 'Running', 'ct-shell Machine Pulse updates after drawHead()');

  // 3) redrawAll (sorting toggle) also calls drawHead() once.
  headCalls.length = 0;
  const dTwo = full(w.clock + 3000);
  dTwo.panels.machine.data.repos = ['sample', 'widgetshop'];
  dTwo.panels.machine.data.projects.push({ ...clone(dTwo.panels.machine.data.projects[0]), repo: 'widgetshop' });
  es.emit('snapshot', dTwo);
  frame(w);
  headCalls.length = 0;
  $(w, '#pill-scope').click();
  const psort = $(w, '#scope-pop [data-act="psort"]');
  psort.checked = true;
  psort.dispatchEvent(new w.Event('change', { bubbles: true }));
  frame(w);
  assert.equal(headCalls.length, 1, 'redrawAll calls drawHead() once');
});

test('the phone dock covers the header and left gutter without measuring the KPI row on reopen', () => {
  const w = v2({ feed: true, reducedMotion: true, width: 390, query: '?dock=open' });
  const style = w.document.createElement('style');
  style.textContent = cssAt(390);
  w.document.head.append(style);
  w.sources[0].emit('snapshot', full());
  frame(w);
  const dock = w.document.getElementById('action-dock');
  assert.equal(dock.hidden, false);
  const asked = counted(w);
  $(w, '#dock-close-btn').click();
  assert.ok(dock.hidden);
  w.dispatchEvent(new w.Event('scroll'));
  $(w, '#pill-needs').click();
  assert.equal(dock.hidden, false);
  const css = w.getComputedStyle(dock);
  // jsdom resolves viewport units against its own viewport even with phone media rules.
  const viewport = w.document.createElement('div');
  viewport.style.width = '100vw';
  w.document.body.append(viewport);
  assert.equal(css.width, w.getComputedStyle(viewport).width);
  assert.equal(css.inset, '0px');
  assert.equal(css.maxHeight, 'none');
  $(w, '#nav-plan').click();
  assert.ok(dock.hidden);
  $(w, '#nav-live').click();
  assert.ok(dock.hidden, 'leaving Plan must not cover Live Floor with the full-screen dock');
  $(w, '#pill-needs').click();
  assert.equal(dock.hidden, false);
  assert.equal(asked.filter((el) => el.id === 'kpi-strip').length, 0);
});

// Bug it catches: reopening a hidden Board panel after a real update followed by a readAt-only update took
// board-loop's S.idle shortcut and left the reopened Board panel showing old rows.
test('reopening a hidden Board panel draws immediately even after a readAt-only follow-up snapshot', () => {
  const w = v2({ feed: true, reducedMotion: true, query: '?tab=overview&view=board' });
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  const el = (id) => w.document.getElementById(`panel-${id}`);
  const d0 = full();
  es.emit('snapshot', d0);
  frame(w);
  assert.equal(el('board').hasAttribute('data-ct-off'), false, 'board starts visible on Queue');
  assert.match(el('board').textContent, /Next up/, 'board shows initial queue card');

  $(w, '#nav-live').click();
  assert.equal(el('board').hasAttribute('data-ct-off'), true, 'board is hidden behind data-ct-off');

  const d1 = full(w.clock + 1000);
  d1.panels.board.data.queue[0].title = 'New queue card d1';
  d1.panels.board.data.readAt = iso(w.clock + 1000);
  es.emit('panel', { id: 'board', part: clone(d1.panels.board), updatedAt: iso(w.clock + 1000) });
  frame(w);

  const d2 = clone(d1);
  d2.panels.board.data.readAt = iso(w.clock + 2000);
  es.emit('panel', { id: 'board', part: clone(d2.panels.board), updatedAt: iso(w.clock + 2000) });
  frame(w);

  $(w, '#nav-queue').click();
  assert.equal(el('board').hasAttribute('data-ct-off'), false, 'board is visible again');
  assert.match(el('board').textContent, /New queue card d1/, 'reopened board shows updated queue card immediately');
});

// Bug it catches: once board-loop drew at a server rev and was hidden under data-ct-off, folded() still passed that
// stale ctx.rev() to bareOf(), hitting the old rev cache and skipping S.d and cardFoot updates on a newer rev.
test('hidden board-loop folded() does not reuse its stale rev cache and drop a newer Board rev', async () => {
  const w = v2({ feed: true, reducedMotion: true });
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  const d0 = full();
  es.emit('snapshot', { ...d0, revsRun: 'run-a', revs: Object.fromEntries(Object.keys(d0.panels).map((k) => [k, 1])) });
  frame(w);

  // Second rev while board-loop is visible caches S.bareFor under "run run-a:2" and sets board-loop's p.rev.
  const d1 = full(w.clock + 1000);
  d1.panels.board.data.queue[0].title = 'Queue at rev 2';
  es.emit('panel', { id: 'board', rev: 2, part: clone(d1.panels.board), updatedAt: iso(w.clock + 1000) });
  frame(w);

  // Switch to Landed Today so every Board panel is hidden behind data-ct-off while board-loop still holds rev 2.
  $(w, '#sub-landed').click();
  const d2 = clone(d1);
  d2.panels.board.data.queue[0].title = 'Queue at rev 3';
  d2.panels.board.data.blocked[0].doneWhen = { items: 2, met: 1, failed: ['D2 failed'] };
  es.emit('panel', { id: 'board', rev: 3, part: clone(d2.panels.board), updatedAt: iso(w.clock + 2000) });
  frame(w);
  await settle();
  assert.match($(w, '#action-dock').textContent, /Done when: 1 of 2 met/, 'Action Dock cardFoot updates on rev 3 while Board panels are hidden');

  $(w, '#nav-queue').click();
  assert.match(w.document.getElementById('panel-board').textContent, /Queue at rev 3/, 'reopened Queue shows rev 3 instead of stale rev 2');
});

// Bug it catches: leaving Telemetry Performance for another view on the same overview tab deferred Health under
// data-ct-off without calling away() or treating data-ct-off as hidden in shown(), so Performance's live reads kept
// polling (and an in-flight read was not aborted) when Health was empty or in error.
test('leaving Telemetry Performance for another view on the same tab stops live reads and aborts in-flight fetch', async () => {
  const w = v2({ feed: true, reducedMotion: true, query: '?tab=overview&view=perf' });
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  const dEmpty = full();
  dEmpty.panels.health = { data: { host: { name: '', reachable: false }, records: null, limit: null } };
  es.emit('snapshot', dEmpty);
  frame(w);
  await settle();
  assert.equal((w.perfAsks || []).length, 1, 'Performance starts its initial live read even when Health is empty');

  $(w, '#nav-live').click();
  assert.equal(w.document.getElementById('panel-health').hasAttribute('data-ct-off'), true, 'Health is hidden behind data-ct-off');
  advance(w, 10000);
  tick(w, 1000);
  seen(w, false);
  seen(w, true);
  advance(w, 5000);
  await settle();
  assert.equal(w.perfAsks.length, 1, 'no further perf reads fire while Health is hidden behind data-ct-off');

  $(w, '#nav-telemetry').click();
  $(w, '#sub-health').click();
  advance(w, 5000);
  tick(w, 1000);
  await settle();
  assert.equal(w.perfAsks.length, 1, 'Health Status does not resume Performance reads');

  const real = w.fetch, signals = [];
  w.fetch = (url, opt) => (/^perf(\?|$)/.test(url) ? (signals.push(opt.signal), new Promise(() => {})) : real(url, opt));
  $(w, '#sub-perf').click();
  advance(w, 3000);
  assert.equal(signals.length, 1, 'returning to Performance starts a live read');
  assert.equal(signals[0].aborted, false, 'read is in flight while on Performance');
  $(w, '#nav-live').click();
  assert.equal(signals[0].aborted, true, 'leaving Performance for Live Floor aborts the in-flight perf read immediately');
});

// Bug it catches: arrange() only filtered data-view-off and omitted data-ct-off, so hidden shell panels still ran
// clipPlan() row scans and clipMeasure() (whose zero rect on display:none overwrote maxHeight with the 48px floor).
test('arrange() skips data-ct-off panels without scanning rows or writing zero-rect heights, and re-measures on reopen', () => {
  const w = v2({ feed: true, reducedMotion: true, query: '?tab=overview&view=active' });
  let rowH = 40;
  const rectCalls = [];
  w.Element.prototype.getBoundingClientRect = function () {
    rectCalls.push(this);
    if (this.closest && this.closest('[data-ct-off]')) return { left: 0, top: 0, right: 0, bottom: 0, width: 0, height: 0 };
    const beltBody = this.closest && this.closest('#panel-belt .panel-body');
    if (beltBody && this.matches('.rows > li')) {
      const i = Array.from(beltBody.querySelectorAll('.rows > li')).indexOf(this);
      return { left: 0, right: 300, width: 300, top: i * rowH, bottom: (i + 1) * rowH, height: rowH };
    }
    return { left: 0, top: 0, right: 300, bottom: 90, width: 300, height: 90 };
  };
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', longBelt());
  frame(w);

  const beltPanel = w.document.getElementById('panel-belt');
  const beltBody = beltPanel.querySelector(':scope > .panel-body');
  const healthBody = w.document.getElementById('panel-health').querySelector('.panel-body');
  assert.equal(beltBody.classList.contains('scrolls'), true, 'visible On the Belt is cut at its default length');
  assert.equal(beltBody.style.maxHeight, `${5 * 40 + 16}px`, 'cut height reflects visible row geometry');

  // Switching to Queue hides On the Belt behind data-ct-off: arrange() must not overwrite maxHeight with 48px.
  $(w, '#nav-queue').click();
  frame(w);
  assert.equal(beltPanel.hasAttribute('data-ct-off'), true, 'On the Belt is hidden behind data-ct-off');
  assert.equal(beltBody.style.maxHeight, `${5 * 40 + 16}px`, 'hidden panel keeps its prior height instead of a 48px zero-rect floor');

  // While hidden under data-ct-off, arrange() runs zero row scans and zero rect reads on belt or hidden health.
  let beltScans = 0, healthScans = 0;
  const origBeltQsa = beltBody.querySelectorAll.bind(beltBody);
  beltBody.querySelectorAll = (sel) => { beltScans += 1; return origBeltQsa(sel); };
  const origHealthQsa = healthBody.querySelectorAll.bind(healthBody);
  healthBody.querySelectorAll = (sel) => { healthScans += 1; return origHealthQsa(sel); };
  rectCalls.length = 0;
  coreOf(w).arrange();
  assert.equal(beltScans, 0, 'arrange() skips row scans on hidden data-ct-off belt panel');
  assert.equal(healthScans, 0, 'arrange() skips row scans on hidden data-ct-off health panel');
  assert.equal(rectCalls.filter((el) => beltPanel.contains(el)).length, 0, 'arrange() skips getBoundingClientRect on hidden data-ct-off panel');
  assert.equal(beltBody.style.maxHeight, `${5 * 40 + 16}px`, 'hidden panel height remains untouched');

  // Reopening Live Floor removes data-ct-off and re-measures On the Belt cleanly at its new visible height.
  rowH = 50;
  $(w, '#nav-live').click();
  frame(w);
  assert.equal(beltPanel.hasAttribute('data-ct-off'), false, 'On the Belt is visible again');
  assert.equal(beltBody.style.maxHeight, `${5 * 50 + 16}px`, 'reopened panel re-measures to updated visible row height');
});

// Bug it catches: findingTitle() called el.cloneNode(true) on every title even when !plain (already formatted), and a
// naive text-only guard would break fill()-drawn titles whose [P1] was already turned into a .chip[data-tag="P1"] chip.
test('findingTitle() skips cloneNode(true) on non-plain titles while preserving preformatted priority chips', () => {
  const w = v2({ list: [] }), core = coreOf(w);
  let deepClones = 0;
  const origClone = w.Node.prototype.cloneNode;
  w.Node.prototype.cloneNode = function (deep) {
    if (deep) deepClones += 1;
    return origClone.call(this, deep);
  };

  // Preformatted priority + ID chips produced by fill() have no literal "[P" text but still format identically.
  const title = core.h('span', 'title');
  core.fill(title, '[P1] [E2] src/app.js:42 fix `code` bug', 'https://github.com/example/sample', new Set(['src/app.js']), 'title');
  assert.equal(title.textContent.includes('[P'), false, 'fill() replaces [P1] with a chip carrying no literal brackets');
  assert.ok(title.querySelector('.chip[data-tag="P1"]'), 'preformatted title carries data-tag chip');
  core.findingTitle(title);
  assert.deepEqual(Array.from(title.querySelectorAll('.chip'), (c) => c.textContent), ['P1', 'E2'], 'preformatted chips format into level and ID chips');
  assert.equal(title.querySelector('.chip').classList.contains('chip-warn'), true, 'P1 chip keeps warn style');
  assert.equal(title.querySelector('.title-said').textContent, 'fix code bug', 'sentence text is preserved');
  assert.ok(title.querySelector('.title-said code'), 'inline code span is preserved');
  assert.equal(title.querySelector('a > code.title-at').textContent, 'src/app.js:42', 'file link keeps linked code.title-at');

  // Re-running textParts() on already-formatted non-plain titles and custom titles performs zero deep clones.
  const box = core.h('div'), head = core.h('div', 'row-main');
  head.append(title);
  const custom = core.h('span', 'board-title');
  custom.append(core.h('em', null, 'Custom'), ' title');
  box.append(head, custom);
  const beforeHtml = title.innerHTML;
  deepClones = 0;
  core.textParts(box);
  assert.equal(deepClones, 0, 'already-formatted and non-plain titles skip cloneNode(true)');
  assert.equal(title.innerHTML, beforeHtml, 'already-formatted finding title stays unchanged');

  // Plain text titles (non-finding and finding) without tag chips also skip cloneNode(true).
  const plainNormal = core.h('span', 'title', 'Add dark mode');
  const plainFinding = core.h('span', 'title', '[P2] src/a.js:7 plain finding');
  deepClones = 0;
  core.findingTitle(plainNormal);
  core.findingTitle(plainFinding);
  assert.equal(deepClones, 0, 'plain text titles without tag chips skip cloneNode(true)');
  assert.equal(plainNormal.textContent, 'Add dark mode', 'non-finding plain title stays unchanged');
  assert.equal(plainFinding.querySelector('.chip.chip-quiet').textContent, 'P2', 'plain finding formats P2 chip');
  assert.equal(plainFinding.querySelector('code.title-at').textContent, 'src/a.js:7', 'plain finding formats place');
});

// Bug it catches: mark(n) deep-cloned every row part with n.cloneNode(true) even when neither n nor any descendant was
// a <time> or <details> element; a broken fast path would keep cloning or mutate live <time>/<details> nodes in place.
test('mark() skips cloneNode(true) on time/details-free nodes while normalizing time and details without mutating live DOM', () => {
  const w = v2({ list: [] }), core = coreOf(w);
  let deepClones = 0;
  const origClone = w.Node.prototype.cloneNode;
  w.Node.prototype.cloneNode = function (deep) {
    if (deep) deepClones += 1;
    return origClone.call(this, deep);
  };

  const box = core.h('div');
  const title = core.h('span', 'title', 'Card title');
  const tags = core.h('div', 'board-tags');
  tags.append(core.h('span', 'chip', 'P2'), core.h('span', 'chip', 'UI'));
  box.append(title, tags);
  deepClones = 0;
  core.marked(box);
  assert.equal(deepClones, 0, 'mark() skips cloneNode(true) for nodes with no time or details');
  assert.equal(title.made, '<span class="title">Card title</span>', 'leaf made matches outerHTML');
  assert.equal(title.shell, '<span class="title"></span>', 'leaf shell excludes children');
  assert.equal(tags.made, tags.outerHTML, 'nested time/details-free made matches outerHTML');

  // Direct <time>, direct <details>, and containers with <time>/<details> normalize on a clone without mutating live DOM.
  const box2 = core.h('div');
  const tEl = core.h('time', 'ago', '5m ago');
  tEl.setAttribute('datetime', '2026-12-17T00:00:00Z');
  tEl.setAttribute('title', '12:00 AM');
  const dEl = core.h('details', 'fold');
  dEl.open = true;
  const innerTime = core.h('time', null, '1m ago');
  innerTime.setAttribute('title', '11:59 PM');
  dEl.append(core.h('summary', null, 'More'), innerTime);
  const meta = core.h('div', 'meta');
  const metaTime = core.h('time', null, '2m ago');
  metaTime.setAttribute('title', '11:58 PM');
  const metaDet = core.h('details', null);
  metaDet.open = true;
  metaDet.append(core.h('summary', null, 'Details'));
  meta.append(metaTime, metaDet);
  box2.append(tEl, dEl, meta);
  core.marked(box2);

  assert.equal(tEl.made, '<time class="ago" datetime="2026-12-17T00:00:00Z"></time>', 'direct <time> strips text and title in made');
  assert.equal(tEl.shell, '<time class="ago" datetime="2026-12-17T00:00:00Z"></time>', 'direct <time> strips title in shell');
  assert.equal(dEl.made, '<details class="fold"><summary>More</summary><time></time></details>', 'direct <details> strips open and nested <time>');
  assert.equal(dEl.shell, '<details class="fold"></details>', 'direct <details> strips open in shell');
  assert.equal(meta.made, '<div class="meta"><time></time><details><summary>Details</summary></details></div>', 'container strips descendant <time> and <details> open');
  assert.equal(tEl.textContent, '5m ago', 'live <time> keeps its text');
  assert.equal(tEl.getAttribute('title'), '12:00 AM', 'live <time> keeps its title');
  assert.equal(dEl.open, true, 'live <details> stays open');
  assert.equal(innerTime.textContent, '1m ago', 'live nested <time> keeps its text');
  assert.equal(innerTime.getAttribute('title'), '11:59 PM', 'live nested <time> keeps its title');
  assert.equal(metaTime.textContent, '2m ago', 'live container <time> keeps its text');
  assert.equal(metaDet.open, true, 'live container <details> stays open');

  // renew() keeps all three nodes in place when only <time> text/title or <details open> differ.
  const fresh = core.h('div');
  const tFresh = core.h('time', 'ago', '6m ago');
  tFresh.setAttribute('datetime', '2026-12-17T00:00:00Z');
  tFresh.setAttribute('title', '12:01 AM');
  const dFresh = core.h('details', 'fold');
  dFresh.append(core.h('summary', null, 'More'), core.h('time', null, '2m ago'));
  const metaFresh = core.h('div', 'meta');
  const mfDet = core.h('details', null);
  mfDet.append(core.h('summary', null, 'Details'));
  metaFresh.append(core.h('time', null, '3m ago'), mfDet);
  fresh.append(tFresh, dFresh, metaFresh);
  core.renew(box2, fresh);
  assert.equal(box2.children[0], tEl, 'renew keeps <time> node when only text/title changed');
  assert.equal(box2.children[1], dEl, 'renew keeps <details> node when only open and nested <time> changed');
  assert.equal(box2.children[2], meta, 'renew keeps container when only descendant <time>/<details> changed');
  assert.equal(dEl.open, true, 'open <details> stays open across renew');
});

// Bug it catches: place() called heldFocus(n) twice for a focused replaced node (once in old.find() and once to capture
// held), doubling DOM walks (querySelectorAll('*') and contains()) on every focused control replacement.
test('place() calls heldFocus() once per focused replacement and preserves focus and caret', () => {
  const w = v2({ list: [] }), core = coreOf(w), d = w.document;
  const box = core.h('div');
  d.body.append(box);
  const makeBtn = (label) => {
    const b = core.h('button', 'btn', label);
    b.dataset.key = 'act';
    return b;
  };
  core.patch(box, [makeBtn('Run One')]);
  const oldBtn = box.firstElementChild;
  oldBtn.focus();
  assert.equal(d.activeElement, oldBtn);
  let qsaStar = 0, containsCalls = 0;
  const origQsa = oldBtn.querySelectorAll.bind(oldBtn);
  oldBtn.querySelectorAll = (sel) => { if (sel === '*') qsaStar += 1; return origQsa(sel); };
  const origContains = oldBtn.contains.bind(oldBtn);
  oldBtn.contains = (x) => { containsCalls += 1; return origContains(x); };

  core.patch(box, [makeBtn('Run Two')]);
  const newBtn = box.firstElementChild;
  assert.notEqual(newBtn, oldBtn, 'changed button is replaced');
  assert.equal(newBtn.textContent, 'Run Two');
  assert.equal(d.activeElement, newBtn, 'focus moves to replacement button');
  assert.equal(qsaStar, 1, 'heldFocus/focusAt scans the replaced focused node once, not twice');
  assert.equal(containsCalls, 1, 'heldFocus checks contains() on the replaced focused node once, not twice');

  // Focused input inside a replaced container keeps both focus and caret range while scanning once.
  const wrap1 = core.h('div', 'wrap');
  wrap1.dataset.key = 'field-wrap';
  const inp1 = core.h('input', 'field');
  inp1.type = 'text'; inp1.setAttribute('value', 'hello'); inp1.value = 'hello';
  wrap1.append(inp1);
  core.patch(box, [wrap1]);
  inp1.focus();
  inp1.setSelectionRange(2, 4);
  let wrapQsaStar = 0;
  const origWrapQsa = wrap1.querySelectorAll.bind(wrap1);
  wrap1.querySelectorAll = (sel) => { if (sel === '*') wrapQsaStar += 1; return origWrapQsa(sel); };
  const wrap2 = core.h('section', 'wrap');
  wrap2.dataset.key = 'field-wrap';
  const inp2 = core.h('input', 'field');
  inp2.type = 'text'; inp2.setAttribute('value', 'hello'); inp2.value = 'hello';
  wrap2.append(inp2);
  core.patch(box, [wrap2]);
  assert.equal(box.firstElementChild, wrap2, 'wrapper with different tag is replaced');
  assert.equal(d.activeElement, inp2, 'focus moves to replacement input');
  assert.deepEqual([inp2.selectionStart, inp2.selectionEnd], [2, 4], 'caret range is preserved on replacement input');
  assert.equal(wrapQsaStar, 1, 'heldFocus/focusAt runs once on replaced focused wrapper');
});

test('a new landing does not pull the phone tabs back from Lanes to Landed Today', () => {
  const w = v2({ width: 390, query: '?tab=live&view=landed', feed: true });
  const es = w.sources[0];
  es.readyState = 1;
  es.emit('open');
  es.emit('snapshot', full());
  frame(w);
  const row = () => $(w, '#subribbon .sub-tabs');
  assert.equal($(w, '#sub-landed .sub-count').textContent, '2');
  row().scrollLeft = 410;
  const part = full(w.clock + 1000).panels.landed, landed = part.data;
  landed.cards.push({ ...landed.cards[0], card: 'c9-99', issue: 99 });
  landed.count = landed.cards.length;
  es.emit('panel', { id: 'landed', part, updatedAt: iso(w.clock + 1000) });
  frame(w);
  assert.equal($(w, '#sub-landed .sub-count').textContent, '3');
  assert.equal(row().scrollLeft, 410, 'the replacement row keeps the swipe');
  $(w, '#sub-active').click();
  assert.equal(row().scrollLeft, 0, 'a page change releases the old scroll position');
});

// A wrapped header left sticky panels at the old height. On a phone the active page stayed
// outside the ribbon and the tile fitter dropped figures even though the row can scroll.
test('the measured header follows its rows and a phone reveals the active page and keeps every figure', () => {
  const w = v2({ width: 1440, query: '?tab=telemetry&view=tuning', extra: STUB_RO });
  deliver(w, full());
  const bar = $(w, '.topbar'), style = w.document.createElement('style');
  w.document.head.append(style);
  style.textContent = cssAt(1440);
  assert.equal(w.getComputedStyle(bar).flexWrap, 'wrap');
  assert.equal(w.getComputedStyle($(w, '#top-nav')).flexBasis, '100%');
  bar.getBoundingClientRect = () => ({ height: 98.5 });
  w.observers.find((o) => o.on.includes(bar)).fn([]);
  assert.equal(w.document.documentElement.style.getPropertyValue('--ct-top-h'), '98.5px');

  const tabs = $(w, '#subribbon .sub-tabs'), active = $(w, '#sub-tuning');
  Object.defineProperties(tabs, { clientWidth: { value: 340 }, scrollWidth: { value: 920 } });
  tabs.getBoundingClientRect = () => ({ left: 10, width: 340 });
  active.getBoundingClientRect = () => ({ left: 510 - tabs.scrollLeft, width: 100 });
  const stats = $(w, '#stats'), tiles = coreOf(w).headView.tiles;
  Object.defineProperty(stats, 'clientWidth', { value: 340 });
  for (const { a } of tiles) a.getBoundingClientRect = () => ({ width: 120 });
  style.textContent = cssAt(390);
  resizeTo(w, 390, 844);
  assert.equal(tabs.scrollLeft, 380, 'Machine Tuning is centered');
  assert.equal(tabs.dataset.fade, 'both');
  tabs.scrollLeft = 0;
  tabs.dispatchEvent(new w.Event('scroll'));
  assert.equal(tabs.dataset.fade, 'right');
  assert.equal(w.getComputedStyle(tabs).flexWrap, 'nowrap');
  assert.ok(tiles.every(({ a }) => stats.contains(a) && !a.hidden), 'all figures stay in the strip');
  resizeTo(w, 660, 844);
  assert.ok($(w, '#kpi-strip').contains($(w, '#status')), 'feed status stays with the figures');
  assert.ok(stats.contains($(w, '[data-stat="today"]')), 'Cost today stays in the strip');
});

// Bug it catches (#3633 D1): idle 1 s ticks on desktop serialized #alert-strip.innerHTML in dockStateKey() and read
// #top-nav geometry on every tick even when destination, badges, density and viewport were unchanged; and a #top-nav
// ResizeObserver only refreshed fades instead of re-centering the active button while the strip stayed at navSet.
test('desktop idle 1 s ticks skip dock innerHTML serialization and redundant nav geometry reads while preserving fades and ResizeObserver centering', () => {
  const w = v2({ feed: true, reducedMotion: true, width: 1280, extra: STUB_RO });
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', full());
  frame(w);

  const alerts = w.document.getElementById('alert-strip');
  const htmlDesc = Object.getOwnPropertyDescriptor(w.Element.prototype, 'innerHTML');
  let alertHtmlReads = 0;
  Object.defineProperty(alerts, 'innerHTML', {
    configurable: true,
    get() { alertHtmlReads += 1; return htmlDesc.get.call(this); },
    set(v) { return htmlDesc.set.call(this, v); },
  });

  const nav = w.document.getElementById('top-nav');
  const liveBtn = w.document.getElementById('nav-live');
  const testsBtn = w.document.getElementById('nav-tests');
  let scrollLeft = 0, clientWidth = 340, scrollWidth = 720, navGeoReads = 0;
  Object.defineProperty(nav, 'scrollLeft', { configurable: true, get() { navGeoReads += 1; return scrollLeft; }, set(v) { scrollLeft = v; } });
  Object.defineProperty(nav, 'clientWidth', { configurable: true, get() { navGeoReads += 1; return clientWidth; } });
  Object.defineProperty(nav, 'scrollWidth', { configurable: true, get() { navGeoReads += 1; return scrollWidth; } });
  const asked = [];
  w.Element.prototype.getBoundingClientRect = function () {
    asked.push(this);
    if (this === nav) return { left: 0, top: 0, right: clientWidth, bottom: 40, width: clientWidth, height: 40 };
    if (this === liveBtn) return { left: 10 - scrollLeft, top: 0, right: 90 - scrollLeft, bottom: 40, width: 80, height: 40 };
    if (this === testsBtn) return { left: 400 - scrollLeft, top: 0, right: 480 - scrollLeft, bottom: 40, width: 80, height: 40 };
    return { left: 0, top: 0, right: 300, bottom: 90, width: 300, height: 90 };
  };
  const navRectReads = () => asked.filter((el) => el === nav || nav.contains(el)).length;

  // Establish initial overflow layout via ResizeObserver (as a browser does on observe), then reset counters before idle 1 s ticks.
  const navObs = w.observers.find((o) => o.on.includes(nav));
  assert.ok(navObs, '#top-nav is observed by ResizeObserver');
  navObs.fn([]);
  assert.equal(nav.getAttribute('data-fade'), 'right', 'initial overflow layout sets right fade');
  alertHtmlReads = 0; navGeoReads = 0; asked.length = 0;

  tick(w, 1000);
  tick(w, 1000);
  tick(w, 1000);
  assert.equal(alertHtmlReads, 0, 'desktop idle ticks never read #alert-strip.innerHTML');
  assert.equal(navGeoReads, 0, 'desktop idle ticks skip #top-nav scroll/width geometry reads');
  assert.equal(navRectReads(), 0, 'desktop idle ticks skip #top-nav getBoundingClientRect reads');
  assert.equal(nav.getAttribute('data-fade'), 'right', 'idle ticks preserve existing overflow fade');

  // User scroll updates edge fades immediately and badge changes preserve that scroll position.
  scrollLeft = 120;
  nav.dispatchEvent(new w.Event('scroll'));
  assert.equal(nav.getAttribute('data-fade'), 'both', 'scroll updates fade to both');
  advance(w, 400);  // let the capture-phase scroll hold expire before emitting the panel update
  navGeoReads = 0; asked.length = 0;
  const dFault = full(w.clock + 1000);
  dFault.panels.health.data.host.reachable = false;
  dFault.panels.health.data.host.error = 'host offline';
  es.emit('panel', { id: 'health', part: clone(dFault.panels.health), updatedAt: iso(w.clock + 1000) });
  frame(w);
  assert.ok(navGeoReads > 0, 'badge change re-checks nav overflow fade');
  assert.equal(scrollLeft, 120, 'badge change preserves user-controlled scroll position');
  assert.equal(nav.getAttribute('data-fade'), 'both', 'badge change refreshes overflow fade');

  // Destination switch centers the active button and sets navSet.
  navGeoReads = 0; asked.length = 0;
  $(w, '#nav-tests').click();
  assert.ok(navGeoReads > 0 && navRectReads() > 0, 'destination change centers active button and updates fade');
  assert.equal(scrollLeft, 270, 'destination change centers #nav-tests in the 340px strip');

  // ResizeObserver on #top-nav re-centers the active button when the strip narrows at navSet, keeps user scroll otherwise, and clears fade when it fits.
  clientWidth = 280;
  navObs.fn([]);
  assert.equal(scrollLeft, 300, 'ResizeObserver re-centers active button when #top-nav narrows while at navSet');
  assert.equal(nav.getAttribute('data-fade'), 'both', 'ResizeObserver keeps overflow fade accurate after re-centering');
  scrollLeft = 120;
  clientWidth = 260;
  navObs.fn([]);
  assert.equal(scrollLeft, 120, 'ResizeObserver preserves user-controlled scroll position');
  assert.equal(nav.getAttribute('data-fade'), 'both', 'ResizeObserver still refreshes fade on user-scrolled strip');
  scrollWidth = 260; scrollLeft = 0;
  navObs.fn([]);
  assert.equal(nav.getAttribute('data-fade'), null, 'ResizeObserver clears fade when nav fits');

  navGeoReads = 0;
  $(w, '#customize-open').click();
  const compact = $(w, '#customize input[name="choice-density"][value="compact"]');
  compact.checked = true;
  compact.dispatchEvent(new w.Event('change', { bubbles: true }));
  assert.ok(navGeoReads > 0, 'density change re-checks nav geometry');
  assert.equal(alertHtmlReads, 0, 'desktop updates never read #alert-strip.innerHTML');
});

test('phone idle ticks and alert updates skip alert serialization and KPI measurements', () => {
  const w = v2({ feed: true, reducedMotion: true, width: 390 });
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', full());
  frame(w);
  tick(w, 1000); // settle initial Loading -> Live status text before testing idle ticks
  const alerts = w.document.getElementById('alert-strip');
  const htmlDesc = Object.getOwnPropertyDescriptor(w.Element.prototype, 'innerHTML');
  let htmlReads = 0;
  Object.defineProperty(alerts, 'innerHTML', {
    configurable: true,
    get() { htmlReads += 1; return htmlDesc.get.call(this); },
    set(v) { return htmlDesc.set.call(this, v); },
  });
  const asked = counted(w);
  const kpiReads = () => asked.filter((el) => el.id === 'kpi-strip').length;
  tick(w, 1000);
  tick(w, 1000);
  assert.equal(htmlReads, 0, 'phone idle ticks never read #alert-strip.innerHTML');
  assert.equal(kpiReads(), 0, 'phone idle ticks skip #kpi-strip measurement');
  w.document.getElementById('new-view').hidden = false;
  tick(w, 1000);
  assert.equal(htmlReads, 0, 'phone visibility change inside visible alert strip never reads innerHTML');
  assert.equal(kpiReads(), 0, 'alert visibility skips measurement');
  w.dispatchEvent(new w.Event('scroll'));
  assert.equal(kpiReads(), 0, 'scroll skips measurement');
});

// Bug it catches (#3633 D2): tick() called Date.parse(el.dataset.since) on every time[data-since] element every second
// instead of caching parsed ms against el.dataset.since, or a stale cache ignored mutated data-since / data-offset / minutes.
test('time[data-since] caches parsed timestamps per data-since value and updates promptly on minutes, data-offset, and data-since changes', () => {
  const w = v2({ feed: true, reducedMotion: true });
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', full());
  frame(w);

  const el = shown(w, 'belt').querySelector('time[data-since]');
  assert.ok(el, 'On the Belt renders at least one time[data-since] element');
  const origParse = w.Date.parse;
  let parseCalls = 0;
  w.Date.parse = (...args) => { parseCalls += 1; return origParse(...args); };

  const clock0 = w.document.getElementById('clock').textContent;
  tick(w, 1000);
  const clock1 = w.document.getElementById('clock').textContent;
  assert.notEqual(clock1, clock0, '1 s tick still updates #clock');
  tick(w, 1000);
  tick(w, 1000);
  assert.equal(parseCalls, 0, 'idle 1 s ticks perform zero Date.parse calls for rendered time[data-since] elements');

  // Crossing a minute boundary updates text promptly without re-parsing data-since.
  const beforeMin = el.textContent;
  tick(w, 60000);
  assert.equal(parseCalls, 0, 'elapsed minute update reuses cached timestamp');
  assert.notEqual(el.textContent, beforeMin, 'time[data-since] text advances when elapsed minutes change');

  // Changing data-offset updates text immediately without re-parsing data-since.
  const beforeOff = el.textContent;
  el.dataset.offset = String((Number(el.dataset.offset) || 0) + 120);
  tick(w, 1000);
  assert.equal(parseCalls, 0, 'data-offset change reuses cached timestamp');
  assert.notEqual(el.textContent, beforeOff, 'time[data-since] reflects updated data-offset immediately');

  // Mutating data-since re-parses exactly once and caches the new timestamp for subsequent ticks.
  const shifted = iso(origParse(el.dataset.since) - 10 * 60000);
  const beforeMut = el.textContent;
  el.dataset.since = shifted;
  tick(w, 1000);
  assert.equal(parseCalls, 1, 'mutated data-since re-parses exactly once');
  assert.notEqual(el.textContent, beforeMut, 'mutated data-since updates rendered text promptly');
  tick(w, 1000);
  assert.equal(parseCalls, 1, 'subsequent tick hits cache for mutated data-since');

  // A standalone time[data-since] element not created via since() parses once on first tick and caches thereafter.
  const manual = w.document.createElement('time');
  manual.dataset.since = iso(w.clock - 125000);
  manual.dataset.suffix = ' elapsed';
  w.document.body.append(manual);
  tick(w, 1000);
  assert.equal(parseCalls, 2, 'unseeded time[data-since] parses once on first tick');
  assert.equal(manual.textContent, '2 min elapsed', 'unseeded time[data-since] preserves data-suffix');
  tick(w, 1000);
  assert.equal(parseCalls, 2, 'unseeded time[data-since] reuses cached timestamp on next tick');
});
