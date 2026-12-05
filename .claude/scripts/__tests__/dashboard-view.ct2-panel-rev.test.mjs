// SPDX-License-Identifier: Apache-2.0
// A panel's part from the live feed is known by its rev (issue 1974), on v2's page: the server raises a panel's rev at
// each change of that panel, so the page compares revs, not the part turned into text each time a panel event came. A
// part with no rev (data.js, a server that sends none) is still compared by its text.
// Shared setup: dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, clone, panel, deliver, next, tick, full, settle, record, act, cases } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const PROBE = 'panel-rev-probe';
const renders = (w) => Number(panel(w, 'belt').dataset.renders);
// The loop bar in the view that shows it (Live Floor's On the Belt), so a check never clicks a hidden panel.
const loopP = (w) => shown(w, 'board-loop');
// The page's own JSON.stringify, watched: each text it made that holds the probe put in the Belt part's data.
function watch(w) {
  const made = [], real = w.JSON.stringify;
  w.JSON.stringify = function stringify(...args) {
    const out = real.apply(this, args);
    if (typeof out === 'string' && out.includes(PROBE)) made.push(out.slice(0, 80));
    return out;
  };
  return made;
}
const beltPart = (data, n) => { const part = clone(data.panels.belt); part.data.probe = PROBE; part.data.cards[0].title = `Title ${n}`; return part; };
function live() {
  const w = v2({ feed: true }), es = w.sources[0], data = full();
  es.readyState = 1; es.emit('open');
  return { w, es, data };
}

// Bug it catches: each panel event turned the whole part into text (JSON.stringify) to find whether it changed, and
// an equal part was drawn or not by that text, not by the rev the server gives each change of a panel.
// The model names' key (namesKey) made the Rules part's prices into text at each draw too: the probe in its names
// finds that.
test('10 panel events draw the Belt only at a new rev, and never turn its part into text', () => {
  const { w, es, data } = live();
  const prices = data.panels.rules.data.prices || {};
  data.panels.rules.data.prices = Object.assign(prices, { names: Object.assign({}, prices.names, { 'probe-model': PROBE }) });
  es.emit('snapshot', Object.assign(data, { revs: { belt: 1 } }));
  const made = watch(w), at = renders(w);
  // Revs 1 (the snapshot's), 2, 2, 3, 3, 3, 4, 5, 5, 6: each part's text differs, so only the rev tells a new one.
  const revs = [1, 2, 2, 3, 3, 3, 4, 5, 5, 6];
  const drawn = revs.map((rev, i) => {
    es.emit('panel', { id: 'belt', part: beltPart(data, i), rev, updatedAt: iso(T0 + i * 1000) });
    tick(w, 1000);
    return renders(w) - at;
  });
  assert.deepEqual(drawn, [0, 1, 1, 2, 2, 2, 3, 4, 4, 5], `drawn once for each new rev of ${JSON.stringify(revs)}`);
  assert.match(panel(w, 'belt').textContent, /Title 9/, 'the part of the last new rev is drawn');
  assert.deepEqual(made, [], 'no text was made of the Belt part, or of the model names');
});

// Bug it catches: a server started again counts its revs from 1, so a rev seen before, in an older snapshot, named
// another part: the page kept the old part shown.
test('a new snapshot with a rev the page drew before draws the part again', () => {
  const { w, es, data } = live();
  es.emit('snapshot', Object.assign(clone(data), { revs: { belt: 1 } }));
  const at = renders(w), again = clone(data);
  again.panels.belt.data.cards[0].title = 'After the restart';
  es.emit('snapshot', Object.assign(again, { revs: { belt: 1 } }));
  assert.equal(renders(w), at + 1, 'the snapshot after the restart is drawn');
  assert.match(panel(w, 'belt').textContent, /After the restart/, 'with its own part');
});

// Bug it catches: a part with no rev (data.js, or a panel event without one, or a bad rev) is never drawn again,
// or is drawn again at every equal copy, when only the rev is compared.
test('a part with no rev, or a rev that is not a whole number from 1, is compared by its text', () => {
  const { w, es, data } = live();
  es.emit('snapshot', Object.assign(clone(data), { revs: { belt: 'x' } }));
  const at = renders(w);
  es.emit('panel', { id: 'belt', part: clone(data.panels.belt), updatedAt: iso(T0) });
  assert.equal(renders(w), at, 'an equal part with no rev is not drawn again');
  for (const rev of [0, -1, 1.5, '2', null]) {
    es.emit('panel', { id: 'belt', part: clone(data.panels.belt), rev, updatedAt: iso(T0) });
    assert.equal(renders(w), at, `an equal part with rev ${JSON.stringify(rev)} is not drawn again`);
  }
  const part = beltPart(data, 'no rev');
  es.emit('panel', { id: 'belt', part, updatedAt: iso(T0) });
  assert.equal(renders(w), at + 1, 'a part with no rev that differs is drawn');
});

// Bug it catches: the page served from a static data.js has no feed and no revs: an equal data.js must draw nothing,
// a changed one must draw again.
test('a page with no event stream draws data.js again only when the part changed', () => {
  const w = v2(), data = full();
  deliver(w, clone(data));
  const at = renders(w);
  next(w, clone(data));
  assert.equal(renders(w), at, 'an equal data.js is not drawn again');
  const changed = clone(data);
  changed.panels.belt.data.cards[0].title = 'Changed in data.js';
  next(w, changed);
  assert.equal(renders(w), at + 1, 'a changed data.js is drawn again');
});

// Bug it catches: the Board weighs a part again while an answer is shown (same()), and made the whole part into text
// (bareOf) for each new copy of it, though its rev said it was the part it had.
test('the Board weighs a copy of its part with the same rev without making its text again', async () => {
  const w = v2({ tab: 'control', feed: true }), es = w.sources[0], data = full();
  es.readyState = 1; es.emit('open');
  data.panels.board.data.probe = PROBE;
  es.emit('snapshot', Object.assign(data, { revs: { board: 4 } }));
  w.reply = record({ mode: 'pause' }, T0);
  act(loopP(w), 'pause').click();
  await settle();
  w.reply = undefined;
  const made = watch(w);
  // Dated later than the pause, so the Board weighs it (its read time is the event's).
  es.emit('panel', { id: 'board', part: clone(data.panels.board), rev: 4, updatedAt: iso(T0 + 60000) });
  assert.deepEqual(made, [], 'no text was made of the Board part');
  assert.ok(loopP(w).querySelector('.board-state').textContent.includes('Paused'), 'the pause is still shown');
});

// Bug it catches: each panel event counted the Self-heals entries again for the Self-heals mark, though the Declined
// part had not changed.
test('the Self-heals count is read again only for a new Declined part', () => {
  const { w, es, data } = live();
  let reads = 0;
  const counted = (x) => new Proxy(x, { get(t, k, r) { if (k === 'entries') reads += 1; return Reflect.get(t, k, r); } });
  const real = w.JSON.parse;
  // The page's own parse of the feed's text: each list of the Declined part's heals is watched as it is read.
  w.JSON.parse = (text) => {
    const m = real(text);
    const d = m && (m.panels ? m.panels.declined : m.id === 'declined' ? m.part : null);
    if (d && d.data && Array.isArray(d.data.heals)) d.data.heals = d.data.heals.map(counted);
    return m;
  };
  data.panels.declined.data.heals = [{ repo: 'sample', days: 30, entries: [{ repo: 'sample', id: 'h1', time: iso(T0) }] }];
  // The marks are drawn in the frame after a panel event (headSoon): a few rounds, as a frame can ask for another.
  const frames = () => { for (let i = 0; i < 5 && w.frames.length; i += 1) w.frames.splice(0).forEach((f) => f()); };
  es.emit('snapshot', data);
  frames();
  const once = reads;
  for (let i = 0; i < 3; i += 1) { es.emit('panel', { id: 'belt', part: clone(data.panels.belt), updatedAt: iso(T0 + i) }); frames(); }
  assert.equal(reads, once, `no entry list read again for three Belt events: ${once} reads, then ${reads}`);
  es.emit('panel', { id: 'declined', part: clone(data.panels.declined), updatedAt: iso(T0 + 9) });
  frames();
  assert.ok(reads > once, `a new Declined part is counted again: ${once} reads, then ${reads}`);
});
