// SPDX-License-Identifier: Apache-2.0
// The reader's place on a phone (issue 1929): a resize of the window's height alone, as the address bar shows or
// hides on a scroll, laid the page out again mid-scroll. The cases of the place through a refresh round are the panel
// identity cases of dashboard-inplace.test.mjs. On Control Tower v2's page (v2.html).
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (v2.html's page).
import assert from 'node:assert/strict';
import { clone, full, cases, STUB_RO } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const ROW_PX = 8;  // app.js: the fine row grid arrange() packs the panels on

// jsdom lays nothing out. Here a panel is where arrange() put it (its grid row, data-row), 200 px down the page, and
// 100 px high. The page scroll is w.y (scrollY), moved by scrollBy. w.measures counts the reads of any box: a layout of
// the panels measures them.
function laidOut(w) {
  w.y = 0;
  w.scrolls = [];
  w.measures = 0;
  Object.defineProperty(w, 'scrollY', { configurable: true, get: () => w.y });
  w.scrollBy = (o) => { w.scrolls.push(clone(o)); w.y += o.top; };
  const own = w.Element.prototype.getBoundingClientRect;
  w.Element.prototype.getBoundingClientRect = function () {
    w.measures += 1;
    const p = this.closest('#grid > .panel');
    if (!p) return own.call(this);
    const top = 200 + Number(p.dataset.row || 0) * ROW_PX - w.y, height = this === p ? 100 : 0;
    return { left: 0, right: 300, width: 300, top, bottom: top + height, height };
  };
}
// The frames asked for so far, and those they ask for, up to 5 rounds.
const frames = (w) => { for (let i = 0; i < 5 && w.frames.length; i += 1) w.frames.splice(0).forEach((f) => f()); };

// The phone's events: the finger's touches and the page's scroll, and a window `resize` of the height alone as the
// address bar shows or hides. A phone-sized page (390 px wide, one column) laid out as above.
function phoneLaidOut() {
  const w = v2({ feed: true, width: 390, extra: STUB_RO });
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
// The window's size now (jsdom's own innerWidth and innerHeight replaced), and its resize event. A max-width media
// query follows the new width, as in a browser (boot() fixes it at the width the page opened at); each query asked is
// kept in w.mediaAsks once a case sets it.
const resizeTo = (w, width, height) => {
  Object.defineProperty(w, 'innerWidth', { configurable: true, value: width });
  Object.defineProperty(w, 'innerHeight', { configurable: true, value: height });
  w.matchMedia = (q) => {
    if (w.mediaAsks) w.mediaAsks.push(q);
    const max = /max-width: (\d+)px/.exec(q);
    return { matches: max !== null && width <= Number(max[1]), addEventListener() {} };
  };
  w.dispatchEvent(new w.Event('resize'));
};

// Bug: each resize of the height alone (the address bar shown again on a scroll up) laid every panel out again and
// fitted the head and the tab list, mid-scroll: the page jumped. A height-only resize now changes nothing; a new width
// still lays the page out (which shows the count below would see a layout). The count is of the panels' measures, not
// of writes: a layout that finds every panel where it was writes nothing (#1972).
test('on a phone, a scroll down then up keeps the place the reader scrolled to; a height-only resize between moves and lays out nothing', () => {
  const w = phoneLaidOut();
  const W0 = w.innerWidth, H0 = w.innerHeight;
  swipe(w, 900);
  frames(w);
  swipe(w, 500);
  w.measures = 0;
  resizeTo(w, W0, H0 - 60);  // during the scroll up: the address bar shows
  frames(w);
  const input = `scroll to 900, then to 500, resize ${W0}x${H0} -> ${W0}x${H0 - 60}`;
  assert.equal(w.y, 500, `${input}: the page stays where the finger left it (scrolls: ${JSON.stringify(w.scrolls)})`);
  assert.deepEqual(w.scrolls, [], `${input}: the page is not scrolled`);
  assert.equal(w.measures, 0, `${input}: no panel is laid out again`);
  w.clock += 1000;  // after the scroll ended: the address bar hides again
  resizeTo(w, W0, H0);
  frames(w);
  assert.equal(w.y, 500, `then resize ${W0}x${H0 - 60} -> ${W0}x${H0}: the page stays`);
  assert.equal(w.measures, 0, `then resize ${W0}x${H0 - 60} -> ${W0}x${H0}: no panel is laid out again`);
  // A new width in the same one column. No panel's observer is fired, so only the window's resize handler can queue a
  // layout: the frame it asks for runs arrange(), which reads the column count (columns(), a max-width media query).
  // A layout that finds every panel where it was measures nothing, so the count of measures cannot show it here.
  const W1 = W0 - 20, wide = `then resize ${W0}x${H0} -> ${W1}x${H0}`;
  resizeTo(w, W1, H0);
  assert.ok(w.frames.length > 0, `${wide}: a new width queues a frame to lay the panels out`);
  w.mediaAsks = [];
  frames(w);
  assert.ok(w.mediaAsks.includes('(max-width: 700px)'), `${wide}: the queued frame lays the panels out (media asked: ${JSON.stringify(w.mediaAsks)})`);
  assert.equal(w.document.getElementById('grid').dataset.cols, '1', `${wide}: the grid stays one column`);
});
