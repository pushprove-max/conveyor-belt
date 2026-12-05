// SPDX-License-Identifier: Apache-2.0
// The hold while the owner scrolls (issue 1976, parts/app-hold.js) on Control Tower v2's page in jsdom: a live panel
// event, a feed snapshot and arrangeSoon() wait until 200 ms go by with no scroll, then the newest of each is drawn and
// arrange() runs once; a click draws at once; each panel and row is contained for layout. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (v2.html's page).
import assert from 'node:assert/strict';
import { T0, iso, clone, panel, expand, deliver, settle, full, css, cssRule, cases } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const SCROLL_MS = 200;
// A panel's draws so far. Read with panel(), not shown(): a view switch is the owner's action and draws at once.
const renders = (w, id = 'belt') => Number(panel(w, id).dataset.renders);
const beltPart = (data, title) => { const part = clone(data.panels.belt); part.data.cards[0].title = title; return part; };
const frame = (w) => { for (const f of w.frames.splice(0)) f(); };
// Each timer set from here on keeps the clock time it is due at; advance() moves the clock and runs each timer due by
// then, also one a timer sets, in the order they fall due. A timer set before timed() is left as it is.
function timed(w) {
  w.setTimeout = (fn, ms) => { w.timeouts.push({ fn, ms, at: w.clock + (Number(ms) || 0) }); return w.timeouts.length; };
  return w;
}
function advance(w, ms) {
  w.clock += ms;
  for (;;) {
    const due = w.timeouts.filter((t) => t.at !== undefined && t.at <= w.clock).sort((a, b) => a.at - b.at)[0];
    if (!due) return;
    w.timeouts = w.timeouts.filter((t) => t !== due);
    due.fn();
  }
}
const scroll = (w) => w.dispatchEvent(new w.Event('scroll'));
// Each arrange() round reads the window's width once (columns(), at 1440 px wide: both of its queries); no other
// code of the page asks for this query.
function arranges(w) {
  const seen = { n: 0 }, real = w.matchMedia;
  w.matchMedia = (q) => { if (q === '(max-width: 1080px)') seen.n += 1; return real(q); };
  return seen;
}
// v2's page at Live Floor › On the Belt, its first view, on the live feed.
function live() {
  const w = timed(v2({ feed: true, query: '?tab=overview&view=active' })), es = w.sources[0], data = full();
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', Object.assign(clone(data), { revs: { belt: 1 } }));
  frame(w);
  return { w, es, data };
}
const beltText = (w) => shown(w, 'belt').querySelector('.panel-body').textContent;

// Bug it catches: each live panel event drew its panel and queued arrange() while the owner scrolled, so the page
// jumped under the reader; a hold that drew each held event, or ran arrange() for each, cost the same again; and a
// hold that ended a fixed 200 ms after it began, not 200 ms after the last scroll, drew while the owner still scrolled;
// and a hold that kept one event for the whole Board, not one for each panel, lost the Health event under the Belt's.
test('3 panel events during a scroll draw nothing; 200 ms after the last scroll the newest is drawn once, arrange() once', () => {
  const { w, es, data } = live();
  const at = renders(w), healthAt = renders(w, 'health'), seen = arranges(w);
  scroll(w);
  ['Title 2', 'Title 3', 'Title 4'].forEach((title, i) => {
    es.emit('panel', { id: 'belt', part: beltPart(data, title), rev: i + 2, updatedAt: iso(T0 + i) });
    if (i === 0) es.emit('panel', { id: 'health', part: clone(data.panels.health), rev: 2, updatedAt: iso(T0 + i) });
  });
  frame(w);
  assert.equal(renders(w), at, 'no event is drawn while the page scrolls');
  assert.equal(renders(w, 'health'), healthAt, 'nor the Health event');
  assert.equal(seen.n, 0, 'arrange() waits too');
  // A second scroll 100 ms on moves the end of the hold: 150 ms after it (250 ms after the first), still nothing.
  w.clock += 100; scroll(w);
  advance(w, 150);
  assert.equal(renders(w), at, '150 ms after the last scroll nothing is drawn');
  assert.equal(seen.n, 0, '150 ms after the last scroll arrange() has not run');
  advance(w, 50);
  // A frame the release asked for runs too, so an arrange() it queued is counted.
  frame(w);
  assert.equal(renders(w), at + 1, 'the held events are drawn once, 200 ms after the last scroll');
  assert.match(beltText(w), /Title 4/, 'the newest event is the one drawn');
  assert.equal(renders(w, 'health'), healthAt + 1, 'the Health event, held with the Belt\'s, is drawn once too');
  assert.equal(seen.n, 1, 'arrange() runs once');
});

// Bug it catches: each key press ended the hold, so Page Down held down drew the held events at its next repeat while
// the page still moved. A key that does not scroll the page, the same key in a field, or one a control takes (the
// length grip calls preventDefault) is the owner's own action and still draws at once.
test('a key that scrolls the page keeps the hold; another key, a key in a field, or one a control takes ends it', () => {
  const { w, es, data } = live();
  const doc = w.document, at = renders(w);
  const key = (el, k) => el.dispatchEvent(new w.KeyboardEvent('keydown', { key: k, bubbles: true, cancelable: true }));
  const held = (title, rev) => { scroll(w); es.emit('panel', { id: 'belt', part: beltPart(data, title), rev, updatedAt: iso(T0 + rev) }); };
  held('Title 2', 2);
  ['PageDown', ' ', 'ArrowDown', 'End', 'Home', 'PageUp'].forEach((k) => key(doc.body, k));
  assert.equal(renders(w), at, 'a key that scrolls the page is part of the scroll: nothing is drawn');
  key(doc.body, 'Escape');
  assert.match(beltText(w), /Title 2/, 'Escape is the owner\'s action: drawn at once');
  held('Title 3', 3);
  const field = doc.createElement('input');
  doc.body.append(field);
  key(field, 'ArrowDown');
  assert.match(beltText(w), /Title 3/, 'Arrow Down in a field moves its caret, not the page: drawn at once');
  held('Title 4', 4);
  const grip = shown(w, 'belt').querySelector('.panel-length');
  assert.ok(grip, 'the Belt has a length grip');
  const taken = !key(grip, 'PageDown');
  assert.ok(taken, 'the grip takes Page Down');
  assert.match(beltText(w), /Title 4/, 'Page Down that the grip takes is the owner\'s action: drawn at once');
});

// Bug it catches: the owner's own action waited for the scroll to end: an expand during a scroll drew the panel with
// the part it had before the held event, not the newest one.
test('a click on a panel\'s expand control during a scroll draws that panel at once, with the newest part', () => {
  const { w, es, data } = live();
  const collapse = shown(w, 'belt').querySelector('.tool.collapse');
  collapse.click();
  assert.equal(shown(w, 'belt').dataset.collapsed, 'true', 'the Belt is collapsed');
  scroll(w);
  es.emit('panel', { id: 'belt', part: beltPart(data, 'Newest title'), rev: 2, updatedAt: iso(T0) });
  const at = renders(w);
  collapse.click();
  assert.equal(shown(w, 'belt').dataset.collapsed, 'false', 'the click opened the Belt');
  assert.equal(renders(w), at + 1, 'the Belt is drawn at the click, not 200 ms later');
  assert.match(beltText(w), /Newest title/, 'drawn with the event the scroll held');
});

// Bug it catches: a feed snapshot (a reconnect, or a data.js read: both go through apply()) was drawn and laid out at
// once during a scroll; and the older panel event the scroll held was drawn over it when the hold ended.
test('a snapshot during a scroll waits for the scroll to end and drops the older panel events the scroll held', () => {
  const { w, es, data } = live();
  const seen = arranges(w);
  scroll(w);
  es.emit('panel', { id: 'belt', part: beltPart(data, 'Older title'), rev: 2, updatedAt: iso(T0) });
  const snap = clone(data);
  snap.panels.belt = beltPart(data, 'Snapshot title');
  es.emit('snapshot', Object.assign(snap, { revs: { belt: 3 } }));
  frame(w);
  assert.doesNotMatch(beltText(w), /Snapshot title/, 'the snapshot waits while the page scrolls');
  assert.equal(seen.n, 0, 'the snapshot\'s arrange() waits too');
  advance(w, SCROLL_MS); frame(w);
  assert.match(beltText(w), /Snapshot title/, 'the snapshot is drawn when the scroll ends');
  assert.doesNotMatch(beltText(w), /Older title/, 'the held older event is not drawn over it');
  assert.equal(seen.n, 1, 'arrange() runs once');
});

// Bug it catches: the feed opening again during a scroll drew the Health panel (how live the feed is) at once.
test('the feed opening again during a scroll draws Health only when the scroll ends', () => {
  const { w, es } = live();
  es.emit('error');
  const at = renders(w, 'health');
  scroll(w);
  es.emit('open');
  assert.equal(renders(w, 'health'), at, 'Health waits while the page scrolls');
  advance(w, SCROLL_MS);
  assert.equal(renders(w, 'health'), at + 1, 'Health is drawn when the scroll ends');
});

// Bug it catches: a layout frame asked for before a scroll began ran arrange() during the scroll.
test('a layout frame asked for before a scroll, run during it, waits for the scroll to end', () => {
  const { w, es, data } = live();
  const seen = arranges(w);
  es.emit('panel', { id: 'belt', part: beltPart(data, 'Title 2'), rev: 2, updatedAt: iso(T0) });
  assert.ok(w.frames.length > 0, 'the event asked for a layout frame');
  scroll(w);
  frame(w);
  assert.equal(seen.n, 0, 'the frame runs during the scroll and lays nothing out');
  advance(w, SCROLL_MS); frame(w);
  assert.equal(seen.n, 1, 'arrange() runs once when the scroll ends');
});

// Bug it catches: an event that came after the scroll ended, before the hold's timer ran, was drawn at once; the timer
// then drew the older held event of the same panel over it.
test('an event after the scroll ends, before the hold\'s timer runs, is not drawn over by the older held one', () => {
  const { w, es, data } = live();
  const at = renders(w);
  scroll(w);
  es.emit('panel', { id: 'belt', part: beltPart(data, 'Older title'), rev: 2, updatedAt: iso(T0) });
  w.clock += SCROLL_MS;
  es.emit('panel', { id: 'belt', part: beltPart(data, 'Newer title'), rev: 3, updatedAt: iso(T0 + 1) });
  assert.match(beltText(w), /Newer title/, 'the newer event is drawn at once');
  advance(w, 0);
  assert.match(beltText(w), /Newer title/, 'the hold\'s timer does not draw the older event over it');
  assert.equal(renders(w), at + 1, 'the Belt is drawn once');
});

// Bug it catches: a /work reply that came while the owner scrolled grew the Health panel under the reader at once.
test('a /work reply during a scroll grows the Health panel only when the scroll ends', async () => {
  const w = timed(v2({ query: '?tab=overview&view=health' }));
  let give;
  w.workReply = { ok: true, status: 200, json: () => new Promise((r) => { give = r; }) };
  deliver(w, full());
  const work = () => shown(w, 'health').querySelector('details.work-now');
  work().open = true; work().dispatchEvent(new w.Event('toggle'));
  await settle();
  scroll(w);
  give({ host: 'devbox', groups: [], other: [{ pid: 500, cpu: 60, command: 'firefox' }, { pid: 501, cpu: 20, command: 'node stray.js' }] });
  await settle(); await settle();
  assert.match(work().textContent, /Reading what keeps the machine busy/, 'the reply waits while the page scrolls');
  advance(w, SCROLL_MS);
  assert.match(work().textContent, /firefox/, 'drawn when the scroll ends');
});

// Bug it catches: a /history reply that came while the owner scrolled grew Landed under the reader at once.
test('a /history reply during a scroll lays the older entries in only when the scroll ends', async () => {
  const w = timed(v2({ query: '?tab=overview&view=landed' }));
  expand(w, 'landed');
  const h = clone(full().panels);
  h.landed.data.cards.push({ ...h.landed.data.cards[0], card: 'c1-2', title: 'Older card', time: iso(T0 - 9000000) });
  w.historyBody = { updatedAt: iso(T0), panels: h };
  deliver(w, full());
  scroll(w);
  await settle(); await settle();
  assert.equal(w.historyAsks, 1, 'the history was asked for');
  const titles = () => Array.from(shown(w, 'landed').querySelectorAll('.rows > .row .title'), (t) => t.textContent);
  assert.ok(!titles().includes('Older card'), `the reply waits while the page scrolls: ${titles()}`);
  advance(w, SCROLL_MS);
  assert.ok(titles().includes('Older card'), `drawn when the scroll ends: ${titles()}`);
});

// A stylesheet test: jsdom lays nothing out, so the rule values are what can be checked. v2.html loads app.css too.
// Bug it catches: with no containment, a change inside one panel laid out and painted the whole page again; and a
// contained Tests panel held its fixed selection bar in place of the screen, so the bar scrolled away with the panel.
test('app.css contains each panel for layout and paint, and each row for layout, but not the panel with the fixed bar', () => {
  assert.equal(cssRule('.panel').contain, 'layout paint', '.panel is contained for layout and paint');
  assert.equal(cssRule('.row').contain, 'layout', '.row is contained for layout');
  assert.equal(cssRule('.tests-selbar').position, 'fixed', 'the selection bar is fixed to the screen');
  assert.equal(cssRule('.panel:has(.tests-selbar)').contain, 'none', 'the panel with the fixed bar is not contained');
  assert.doesNotMatch(css.replace(/\/\*[\s\S]*?\*\//g, ''), /content-visibility/, 'no content-visibility: it changes what find-in-page sees');
});
