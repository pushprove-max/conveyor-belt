// SPDX-License-Identifier: Apache-2.0
// A card's own lines under its row (parts/board-cards.js foot): an open tip through a redraw, the Done-when line's
// close that comes after a redraw, and the Card Inspector's first read of items whose read failed. board-cards.js runs
// in a page with the real belt rules (parts/belt-rules.js) and stand-ins for the other parts it is given: no Board
// need boot for one row.
import assert from 'node:assert/strict';
import { JSDOM } from 'jsdom';
import { cases, read, settle } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);

// The part in a page of its own: its foot, the page's window, its state (S) and each donewhen fetch it made.
function part() {
  const w = new JSDOM('<ul><li id="row"></li></ul>', { runScripts: 'outside-only' }).window;
  const parts = {}, fetched = [];
  w.DASH_APP = { part: (name, fn) => { parts[name] = fn; } };
  // The real rules (parts/belt-rules.js), not stand-ins: a stand-in that lacks a rule board-cards.js calls later
  // (gaveWayTip) breaks each row's draw here though the Board draws it.
  w.eval(read('parts/belt-rules.js'));
  w.fetch = (url) => { fetched.push(url); return new Promise(() => {}); };
  w.eval(read('parts/board-cards.js'));
  const h = (tag, cls, text) => { const e = w.document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
  // The page's tip (ctx.tip, parts/app-tabs.js) as the item has it: its title and data-tip.
  const ctx = { h, tip: (el, text) => { el.title = text; el.dataset.tip = text; return el; }, chip: (t) => h('span', 'chip', t), focusQuiet: () => {} };
  // No project data (d null): the lines come from the row's own snapshot (rowFoot), as with every project shown.
  const S = { d: null, ctx, dw: new Map(), dwOpen: new Set() };
  const noop = () => {};
  const { foot } = parts['board-cards']({ S, num: (x) => (typeof x === 'number' && Number.isFinite(x) ? x : null),
    issues: (x) => (Array.isArray(x) ? x : []), draw: noop, relength: noop, seatsNote: noop });
  return { w, S, ctx, fetched, parts, li: w.document.getElementById('row'), foot };
}
const LANDED = { card: 'c20261201T000000-r-7', landed: true, doneWhen: { items: 2, met: 1, failed: [] } };

// Bug it catches: each live update of a belt row (its token count) drew the row's lines anew, so the "Waiting behind
// #N" item whose tip the owner opened left the page and tick() (parts/app-feed.js) closed the tip. The item drawn the
// same stays the node the tip is open on; one with other words is drawn anew.
test('a redraw of a belt row keeps the item whose tip is open when it is drawn the same', () => {
  const { li, foot, ctx } = part();
  const c = { card: 'c1', gaveWay: 12, gaveWayFixing: true, tokens: 100 };
  foot(li, 'belt', c, null, true, ctx);
  const a = li.querySelector('[data-tip]');
  a.setAttribute('aria-describedby', 'tip');  // the tip is open on it (openTip, parts/app-tabs.js)
  foot(li, 'belt', { ...c, tokens: 200 }, null, true, ctx);
  assert.equal(li.querySelector('[data-tip]'), a, 'the open tip keeps its item');
  assert.ok(a.isConnected, 'and the item is on the page');
  foot(li, 'belt', { ...c, gaveWay: 13 }, null, true, ctx);
  assert.notEqual(li.querySelector('[data-tip]'), a, 'an item with other words is drawn anew');
});

// Bug it catches: the Inspector drew its Done-when line again (a read's answer) before the owner's close of it came as
// a toggle: the close set the Inspector's state from the line taken off the page, and the line drawn in its place
// stayed open until some other draw.
test('a close that comes after a redraw closes the Done-when line drawn in its place', () => {
  const { li, foot, ctx } = part();
  let shut = false;
  const fold = { open: () => !shut, set: (o) => { shut = !o; } };
  const redraw = () => foot(li, 'inspect', LANDED, redraw, true, ctx, fold);
  redraw();
  const was = li.querySelector('.board-donewhen');
  assert.equal(was.open, true, 'the Inspector draws the line open');
  redraw();
  const next = li.querySelector('.board-donewhen');
  assert.equal(was.isConnected, false, 'the redraw put another line in its place');
  was.open = false;
  was.dispatchEvent(new li.ownerDocument.defaultView.Event('toggle'));
  assert.equal(shut, true, 'the close is kept');
  assert.equal(li.querySelector('.board-donewhen').open, false, 'the line on the page is closed');
  // The toggle the browser queued for the open the second draw gave its line comes after the close: it is that
  // draw's own open, so it must not open the Inspector's line again.
  next.dispatchEvent(new li.ownerDocument.defaultView.Event('toggle'));
  assert.equal(shut, true, "the draw's own toggle keeps the close");
  assert.equal(li.querySelector('.board-donewhen').open, false, 'the line on the page stays closed');
});

// Bug it catches: the Inspector opens its Done-when line on its own, and read the items only when no read was kept, so
// a read of the Board's row that failed (the network was down) showed its error and nothing was read again. The real
// Inspector (parts/belt-inspect.js) draws the tab, so its own fold (dwFold) must say the draw is its first.
test("the Inspector's first draw of the Done when tab reads again items whose read failed", async () => {
  const { w, foot, ctx, S, fetched, parts } = part();
  const c = { ...LANDED, repo: 'o/r' }, stamp = JSON.stringify([c.doneWhen, c.step, c.stepAt, c.time]);
  S.dw.set(JSON.stringify([c.card, stamp]), { busy: false, data: null, error: 'no answer' });
  // Stand-ins for what the Inspector's draw asks of the page: the Board's foot, the overlay slot and the belt's rules.
  Object.assign(w.DASH_APP, { cardFoot: foot, use: () => ({ place: () => () => {} }) });
  Object.assign(w.BELT_RULES, { tabs: () => [['steps', 'Steps & Timeline'], ['donewhen', 'Done when']], stageOf: () => 'Landed', doneCount: () => null });
  w.CT_OVERLAYS = { dialog: (el) => { el.hidden = false; }, shows: () => true };
  w.eval(read('parts/belt-inspect.js'));
  const ictx = { ...ctx, tag: (t) => ctx.h('span', 'tag', t), issueLink: () => ctx.h('a'), modelName: () => '',
    text: { fill: (el, t) => { el.textContent = t; return el; }, repoOf: () => null } };
  parts['belt-inspect']().open(ictx, c, { tab: 'donewhen', belt: false });
  await settle();
  assert.deepEqual(fetched, [`donewhen?repo=o%2Fr&card=${c.card}`]);
});

// Bug it catches (h9120bd142d5f): dwFold() set S.dwFresh = false even while the card's project part was absent
// (footLines() only called reading() and drew no fold), so when the part arrived the cached error was not retried.
test("the Inspector keeps dwFresh until the card's project part arrives and draws its Done-when fold", async () => {
  const { w, foot, ctx, S, fetched, parts } = part();
  const c = { ...LANDED, repo: 'o/r' }, stamp = JSON.stringify([c.doneWhen, c.step, c.stepAt, c.time]);
  S.dw.set(JSON.stringify([c.card, stamp]), { busy: false, data: null, error: 'no answer' });
  let ready = null, arrived = null;
  S.d = { repo: 'other/r', landed: [] };
  Object.assign(ctx, { picking: () => false, askProject: (_repo, cb) => { ready = cb; return ''; } });
  const board = parts['board-cards']({ S, num: (x) => (typeof x === 'number' && Number.isFinite(x) ? x : null),
    issues: (x) => (Array.isArray(x) ? x : []), draw: () => {}, relength: () => {}, seatsNote: () => {},
    projectOf: (repo) => (repo === 'o/r' ? arrived : null), ownCols: (d) => d });
  Object.assign(w.DASH_APP, { cardFoot: board.foot, use: () => ({ place: () => () => {} }) });
  Object.assign(w.BELT_RULES, { tabs: () => [['steps', 'Steps & Timeline'], ['donewhen', 'Done when']], stageOf: () => 'Landed', doneCount: () => null });
  w.CT_OVERLAYS = { dialog: (el) => { el.hidden = false; }, shows: () => true };
  w.eval(read('parts/belt-inspect.js'));
  const ictx = { ...ctx, tag: (t) => ctx.h('span', 'tag', t), issueLink: () => ctx.h('a'), modelName: () => '',
    text: { fill: (el, t) => { el.textContent = t; return el; }, repoOf: () => null } };
  parts['belt-inspect']().open(ictx, c, { tab: 'donewhen', belt: false });
  await settle();
  assert.deepEqual(fetched, [], 'no donewhen fetch before the project part arrives');
  assert.equal(typeof ready, 'function', 'reading() asked for the project part');
  arrived = { repo: 'o/r', d: { repo: 'o/r', building: [], review: [], needs: [], landed: [c] } };
  ready();
  await settle();
  assert.deepEqual(fetched, [`donewhen?repo=o%2Fr&card=${c.card}`], 'retried donewhen fetch once the project part arrived');
});

// Bug it catches: a refresh that drew a card's tags anew with its priority label taken off (no chip before the wait
// list, cardTags) gave the focus to the node at the focused name's old place, one node past it, so the name the "N
// more" press had focused lost it. The focus goes to the same name (renew and focusAt, parts/app-parts.js).
test('tags drawn anew with no priority chip keep the focus on the same name of an opened list', () => {
  const w = new JSDOM('<div></div>', { runScripts: 'outside-only' }).window;
  const app = { h: (tag, cls, text) => { const e = w.document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; },
    bind: (f) => f(), findingText: {} };
  w.DASH_APP = { core: (fn) => Object.assign(app, fn(app)) };
  ['focus.js', 'parts/app-facts.js', 'parts/app-parts.js'].forEach((f) => w.eval(read(f)));
  const tags = (p) => {
    const card = app.h('div', 'board-card'), t = app.h('div', 'board-tags');
    if (p) t.append(app.h('span', 'chip', p));
    t.append(app.findingText.names('issue', ['#1', '#2', '#3', '#4', '#5'], (i) => `#i${i}`, '#30 split'));
    card.append(t);
    return card;
  };
  const row = app.marked(tags('P2'));
  w.document.body.append(row);
  row.querySelector('.fact-more').click();
  assert.equal(w.document.activeElement.textContent, '#4', 'the press focused the first name it opened');
  app.renew(row, tags(null));
  assert.equal(row.querySelector('.chip'), null, 'the tags were drawn anew with no chip');
  assert.equal(w.document.activeElement, row.querySelectorAll('.fact-names a')[3], 'the focus is on #4 of the new tags');
});
