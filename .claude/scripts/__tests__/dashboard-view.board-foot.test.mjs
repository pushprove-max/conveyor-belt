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
  // The Inspector includes form() in its tab signature. Time and date preferences stay fixed here.
  w.DASH_APP = { part: (name, fn) => { parts[name] = fn; }, form: () => '24-hour dd/mm/yyyy UTC' };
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

// Bug it catches: footItem() called unshaped() -> lanes() for steered-project lookups and scanned all four columns
// linearly per row instead of reading ownCols(P.d) through a per-P.d WeakMap card index.
test('footItem() uses a cached ownCols(P.d) WeakMap index without calling unshaped() and preserves matching rules', () => {
  const { li, ctx, S, parts } = part();
  let unshapedCalls = 0, ownColsCalls = 0, seatsCalls = 0;
  const dupBuild = { card: 'c-dup', issue: 11, step: 'build', gaveWay: 12 };
  const dupLanded = { card: 'c-dup', issue: 11, step: 'landed', doneWhen: { items: 2, met: 2, failed: [] } };
  const pushCard = { card: 'c-push', issue: 12, step: 'push' };
  const issueCard = { card: 'c-issue', issue: 13, step: 'issue', repo: 'other/r' };
  const waitCard = { card: 'c-wait', issue: 14 };
  const d1 = {
    repo: 'o/r',
    building: [null, { issue: 99 }, dupBuild, pushCard],
    review: [issueCard],
    waiting: [waitCard],
    blocked: [{ card: 'c-block', issue: 15 }],
    landed: [dupLanded, { card: 'c-land', issue: 16, step: 'landed' }],
  };
  S.d = d1;
  Object.assign(ctx, { picking: () => false });
  const P = { repo: 'o/r', d: d1, ctl: null };
  const board = parts['board-cards']({
    S,
    num: (x) => (typeof x === 'number' && Number.isFinite(x) ? x : null),
    issues: (x) => (Array.isArray(x) ? x : []),
    draw: () => {},
    relength: () => {},
    seats: () => { seatsCalls += 1; },
    seatsNote: () => {},
    projectOf: (repo) => (repo === 'o/r' ? P : null),
    unshaped: () => { unshapedCalls += 1; throw new Error('footItem must not call unshaped()'); },
    ownCols: (d) => {
      ownColsCalls += 1;
      return {
        building: Array.isArray(d.building) ? d.building : [],
        review: Array.isArray(d.review) ? d.review : [],
        needs: (Array.isArray(d.waiting) ? d.waiting : []).map((x) => Object.assign({ waiting: true }, x))
          .concat(Array.isArray(d.blocked) ? d.blocked : []),
        landed: Array.isArray(d.landed) ? d.landed : [],
      };
    },
  });

  // Panel-preferred column matching, duplicate-card landed detection, and repository fallback.
  const beltDup = board.footItem('belt', { card: 'c-dup' }, P);
  assert.deepEqual({ ...beltDup }, { k: 'building', item: dupBuild, repo: 'o/r', landed: true }, 'belt prefers building yet detects landed duplicate');
  const landedDup = board.footItem('landed', { card: 'c-dup', repo: 'o/r' }, P);
  assert.deepEqual({ ...landedDup }, { k: 'landed', item: dupLanded, repo: 'o/r', landed: true }, 'landed prefers landed column');
  const inspectDup = board.footItem('inspect', { card: 'c-dup' }, P);
  assert.deepEqual({ ...inspectDup }, { k: 'building', item: dupBuild, repo: 'o/r', landed: true }, 'inspect falls back to first column in FOOT_COLS order');
  assert.equal(board.footItem('belt', { card: 'c-push' }, P).landed, true, 'step push marks card landed');
  assert.deepEqual({ ...board.footItem('belt', { card: 'c-issue', repo: 'other/r' }, P) }, { k: 'review', item: issueCard, repo: 'other/r', landed: true }, 'explicit repo matches and step issue marks card landed');
  assert.equal(board.footItem('belt', { card: 'c-issue' }, P), null, 'missing row repo falls back to P.repo and does not match another repo');
  const waitHit = board.footItem('needs', { card: 'c-wait' }, P);
  assert.equal(waitHit.k, 'needs');
  assert.equal(waitHit.item.waiting, true, 'waiting items retain waiting: true from ownCols');
  assert.equal(waitHit.landed, false);
  assert.equal(board.footItem('belt', { card: 'c-missing' }, P), null, 'absent card returns null');
  assert.equal(board.footItem('belt', { card: '' }, P), null, 'empty card id returns null');

  // Rendering through foot() reuses the cached WeakMap index, renders beltNote for building, and hides seat actions for landed duplicates.
  board.foot(li, 'belt', { card: 'c-dup' }, null, true, ctx);
  assert.match(li.textContent, /Waiting behind #12/, 'belt foot renders beltNote from building entry');
  assert.equal(seatsCalls, 0, 'landed duplicate does not render editable seats');
  assert.equal(unshapedCalls, 0, 'footItem() and foot() never invoke unshaped() or lanes()');
  assert.equal(ownColsCalls, 1, 'ownCols(P.d) runs once per P.d across repeated lookups');

  // A new P.d object with missing columns misses the WeakMap cleanly and handles empty data without throwing.
  const d2 = { repo: 'o/r' };
  assert.equal(board.footItem('landed', { card: 'c-land' }, { repo: 'o/r', d: d2 }), null);
  assert.equal(ownColsCalls, 2, 'a new P.d builds its own cache entry');
  assert.equal(unshapedCalls, 0);
});

// Bug it catches: footChanged() called unshaped() -> lanes() and tracked one global signature containing stepAt,
// causing any building/review stepAt update to force landed and needs to redraw whole.
test('footChanged() reads ownCols(P.d) without unshaped() and scopes invalidation per consumer panel', async () => {
  const { li, ctx, S, parts } = part();
  let unshapedCalls = 0, ownColsCalls = 0;
  let ctlCards = { 11: { builder: 'm1' } };
  const makeD = (over = {}) => ({
    repo: 'o/r',
    modelSettings: { builder: { model: 'm0' } },
    building: [{ card: 'c-b', issue: 11, step: 'build', stepAt: '2026-12-01T00:00:00Z' }],
    review: [{ card: 'c-r', issue: 12, step: 'review', stepAt: '2026-12-01T00:01:00Z' }],
    waiting: [{ card: 'c-w', issue: 13 }],
    blocked: [{ card: 'c-k', issue: 14, doneWhen: { items: 2, met: 1, failed: [] } }],
    landed: [{ card: 'c-l', issue: 15, step: 'landed', time: '2026-12-01T00:02:00Z' }],
    others: { 'other/r': { repo: 'other/r', building: [{ card: 'c-o', issue: 21, step: 'build', stepAt: '2026-12-01T00:00:00Z' }], review: [], waiting: [], blocked: [], landed: [] } },
    ...over,
  });
  let d = makeD();
  S.d = d;
  S.raw = [d];
  Object.assign(ctx, { picking: () => false, askProject: () => '' });
  const projectOf = (repo) => {
    if (repo === S.d.repo) return { repo, d: S.d, ctl: { cards: ctlCards } };
    const o = S.raw[0].others && S.raw[0].others[repo];
    return o ? { repo, d: o, ctl: null } : null;
  };
  const board = parts['board-cards']({
    S,
    num: (x) => (typeof x === 'number' && Number.isFinite(x) ? x : null),
    issues: (x) => (Array.isArray(x) ? x : []),
    draw: () => {},
    relength: () => {},
    seats: () => {},
    seatsNote: () => {},
    projectOf,
    unshaped: () => { unshapedCalls += 1; throw new Error('footChanged must not call unshaped()'); },
    ownCols: (x) => {
      ownColsCalls += 1;
      return {
        building: Array.isArray(x.building) ? x.building : [],
        review: Array.isArray(x.review) ? x.review : [],
        needs: (Array.isArray(x.waiting) ? x.waiting : []).map((y) => Object.assign({ waiting: true }, y))
          .concat(Array.isArray(x.blocked) ? x.blocked : []),
        landed: Array.isArray(x.landed) ? x.landed : [],
      };
    },
  });

  // Initial Board draw seeds built-in scopes before panels mount.
  board.footChanged();
  await settle();
  const fired = [];
  for (const [panel, card] of [['belt', 'c-b'], ['needs', 'c-k'], ['landed', 'c-l'], ['inspect', 'c-b']]) {
    board.foot(li, panel, { card }, () => fired.push(panel), true, ctx);
  }
  assert.deepEqual(fired, [], 'mounting panels after initial Board draw queues no redraw');
  assert.equal(ownColsCalls, 2, 'ownCols ran once per project (steered + other) and foot() hit the WeakMap cache');

  const step = async (nextD, expect, msg) => {
    fired.length = 0;
    S.d = nextD;
    S.raw = [nextD];
    board.footChanged();
    await settle();
    assert.deepEqual([...fired].sort(), [...expect].sort(), msg);
  };

  await step(makeD({ building: [{ card: 'c-b', issue: 11, step: 'build', stepAt: '2026-12-01T00:05:00Z' }] }),
    ['belt', 'inspect'], 'building stepAt update only invalidates belt and inspect, not needs or landed');

  await step(makeD({
    building: [{ card: 'c-b', issue: 11, step: 'build', stepAt: '2026-12-01T00:05:00Z' }],
    review: [{ card: 'c-r', issue: 12, step: 'review', stepAt: '2026-12-01T00:06:00Z' }],
  }), ['belt', 'inspect'], 'review stepAt update only invalidates belt and inspect, not needs or landed');

  const dNeeds = makeD({
    building: [{ card: 'c-b', issue: 11, step: 'build', stepAt: '2026-12-01T00:05:00Z' }],
    review: [{ card: 'c-r', issue: 12, step: 'review', stepAt: '2026-12-01T00:06:00Z' }],
    blocked: [{ card: 'c-k', issue: 14, doneWhen: { items: 2, met: 2, failed: [] } }],
  });
  await step(dNeeds, ['inspect', 'needs'], 'needs change invalidates needs and inspect, not landed or belt');

  const dLanded = { ...dNeeds, landed: [{ card: 'c-l', issue: 15, step: 'landed', time: '2026-12-01T00:02:00Z', doneWhen: { items: 1, met: 1, failed: [] } }] };
  await step(dLanded, ['belt', 'inspect', 'landed'], 'landed change invalidates landed, belt, and inspect, not needs');

  const dOther = { ...dLanded, others: { 'other/r': { repo: 'other/r', building: [{ card: 'c-o', issue: 21, step: 'build', stepAt: '2026-12-01T00:09:00Z' }], review: [], waiting: [], blocked: [], landed: [] } } };
  await step(dOther, ['inspect'], 'another project update invalidates only inspect');

  // Control-record seat update on the same S.d object still invalidates all scopes despite WeakMap cache hit.
  ctlCards = { 11: { builder: 'm2' } };
  await step(dOther, ['belt', 'inspect', 'landed', 'needs'], 'steered ctl.cards change invalidates all consumer scopes');

  // A late panel (inspect waiting on an unloaded repo) only invalidates itself on the next footChanged().
  board.foot(li, 'inspect', { card: 'c-x', repo: 'third/r' }, () => fired.push('inspect'), true, ctx);
  await step(dOther, ['inspect'], 'late inspect panel only invalidates inspect, not needs or landed');

  assert.equal(unshapedCalls, 0, 'footChanged() never invokes unshaped() or lanes()');
});
