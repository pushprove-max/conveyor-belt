// SPDX-License-Identifier: Apache-2.0
// The reader's place on a phone (issue 1929): a resize of the window's height alone, as the address bar shows or
// hides on a scroll, laid the page out again mid-scroll. The case of the place through a refresh round is Belt's inner
// scroll in dashboard-inplace.test.mjs. Also the hold while the page scrolls (parts/app-hold.js) against a scroll key.
// On Control Tower v2's page (index.html).
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { clone, full, cases, advance, STUB_RO } from './dashboard-view.helpers.mjs';
import { v2, resizeTo, key } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// jsdom lays nothing out. Here the panels are one under the other from 200 px down the page, each 100 px high, in the
// grid's order. The page scroll is w.y (scrollY), moved by scrollBy. w.measures counts the reads of any box. w.rounds
// counts the arrange() rounds: each asks each panel it may cut whether the view leaves it out (data-view-off), and no
// other code asks an element for that attribute.
function laidOut(w) {
  w.y = 0;
  w.scrolls = [];
  w.measures = 0;
  w.rounds = 0;
  Object.defineProperty(w, 'scrollY', { configurable: true, get: () => w.y });
  w.scrollBy = (o) => { w.scrolls.push(clone(o)); w.y += o.top; };
  const own = w.Element.prototype.getBoundingClientRect, has = w.Element.prototype.hasAttribute;
  w.Element.prototype.getBoundingClientRect = function () {
    w.measures += 1;
    const p = this.closest('#grid > .panel');
    if (!p) return own.call(this);
    const top = 200 + Array.prototype.indexOf.call(p.parentNode.children, p) * 100 - w.y, height = this === p ? 100 : 0;
    return { left: 0, right: 300, width: 300, top, bottom: top + height, height };
  };
  w.Element.prototype.hasAttribute = function (k) { if (k === 'data-view-off') w.rounds += 1; return has.call(this, k); };
}
// The frames asked for so far, and those they ask for, up to 5 rounds.
const frames = (w) => { for (let i = 0; i < 5 && w.frames.length; i += 1) w.frames.splice(0).forEach((f) => f()); };

// The phone's events: the finger's touches and the page's scroll, and a window `resize` of the height alone as the
// address bar shows or hides. A phone-sized page (390 px wide, one column) laid out as above, at the address query.
function phoneLaidOut(query) {
  const w = v2({ feed: true, width: 390, extra: STUB_RO, ...(query ? { query } : {}) });
  const es = w.sources[0];
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', full());
  resizeTo(w, 390, 700);
  frames(w);
  laidOut(w);
  es.emit('snapshot', full());
  frames(w);
  return w;
}
// The reader's finger moves the page to y: the browser's touch and scroll events, each named.
const swipe = (w, y, events = ['touchmove', 'scroll']) => { w.y = y; events.forEach((t) => w.dispatchEvent(new w.Event(t))); };

// Bug: each resize of the height alone (the address bar shown again on a scroll up) laid every panel out again and
// fitted the head and the tab list, mid-scroll: the page jumped. A height-only resize now changes nothing; a new width
// still lays the page out (which shows the count below would see a layout). The count is of the arrange() rounds and
// the boxes read, not of writes: a layout that finds every panel cut as it was writes nothing (#1972).
test('on a phone, a scroll down then up keeps the place the reader scrolled to; a height-only resize between moves and lays out nothing', () => {
  const w = phoneLaidOut();
  const W0 = w.innerWidth, H0 = w.innerHeight;
  swipe(w, 900);
  frames(w);
  swipe(w, 500);
  w.measures = 0; w.rounds = 0;
  resizeTo(w, W0, H0 - 60);  // during the scroll up: the address bar shows
  frames(w);
  const input = `scroll to 900, then to 500, resize ${W0}x${H0} -> ${W0}x${H0 - 60}`;
  assert.equal(w.y, 500, `${input}: the page stays where the finger left it (scrolls: ${JSON.stringify(w.scrolls)})`);
  assert.deepEqual(w.scrolls, [], `${input}: the page is not scrolled`);
  assert.deepEqual([w.rounds, w.measures], [0, 0], `${input}: no panel is laid out again (arrange() asks, boxes read)`);
  w.clock += 1000;  // after the scroll ended: the address bar hides again
  resizeTo(w, W0, H0);
  frames(w);
  assert.equal(w.y, 500, `then resize ${W0}x${H0 - 60} -> ${W0}x${H0}: the page stays`);
  assert.deepEqual([w.rounds, w.measures], [0, 0], `then resize ${W0}x${H0 - 60} -> ${W0}x${H0}: no panel is laid out again`);
  // A new width. No panel's observer is fired, so only the window's resize handler can queue a layout: the frame it
  // asks for runs arrange(), which the count of its rounds shows.
  const W1 = W0 - 20, wide = `then resize ${W0}x${H0} -> ${W1}x${H0}`;
  resizeTo(w, W1, H0);
  assert.ok(w.frames.length > 0, `${wide}: a new width queues a frame to lay the panels out`);
  frames(w);
  assert.ok(w.rounds > 0, `${wide}: the queued frame lays the panels out (arrange() asks: ${w.rounds})`);
});

// Bug it catches (E7): scrollsPage counted a focused checkbox as a text field, so Page Down there ended the hold: each
// repeat of the held key drew the snapshot that waited, mid-scroll. A checkbox takes no scroll key; the page scrolls.
test('a Page Down on a focused file checkbox keeps a snapshot held while the page scrolls', () => {
  const w = phoneLaidOut('?tab=tests&view=explorer'), es = w.sources[0], d = full(), t = d.panels.tests.data.tests, gone = t.files[0].file;
  const row = () => w.document.querySelector(`#grid .tests-row[data-file="${gone}"]`), box = row() && row().querySelector('[data-act="select"]');
  assert.equal(box && box.type, 'checkbox', `the file row of ${gone} has its selection checkbox`);
  t.files = t.files.slice(1);
  swipe(w, 300, ['scroll']);
  es.emit('snapshot', d);  // while the page scrolls: held
  w.rounds = 0;
  key(w, 'PageDown', box);
  frames(w);
  const input = `scroll, a snapshot without ${gone}, then PageDown on its checkbox`;
  assert.ok(row(), `${input}: the held snapshot is not drawn`);
  assert.equal(w.rounds, 0, `${input}: no panel is laid out again`);
  advance(w, 1000);
  frames(w);
  assert.equal(row(), null, `${input}, then the scroll ends: the held snapshot is drawn`);
});
