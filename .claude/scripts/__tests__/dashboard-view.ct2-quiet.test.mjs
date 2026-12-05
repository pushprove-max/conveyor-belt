// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's page writes nothing while idle (issue 1972), on index.html's page in jsdom: each draw set its
// attributes, texts and styles again whether or not the value changed, and each write, of the same value too, made the
// browser work out the style of that part of the page again, so the page stuttered with no input. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { T0, iso, clone, panel, tick, full, act, cases } from './dashboard-view.helpers.mjs';
import { v2, $, pulse } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// The Rules part read again at time t: the same rules, a new readAt (the feed sends this as a panel message).
const fresh = (data, t) => { const part = clone(data.panels.rules); part.data.readAt = iso(t); return part; };
// A Declined line more, the n-th: another card's finding.
const line = (data, n) => ({ ...data.panels.declined.data.lines[0], id: `d0000000000${n}f`, card: `c5-${n}`, issue: 100 + n, finding: `[P2] c.txt:${n} another` });
// The page at query drawn from the feed's first snapshot (with more Declined lines, changed by fix), every frame it
// asked for run, and an observer on the whole page. Each panel has a box (rects): with none, jsdom packs every panel at
// no height, so no panel had a packed height (minHeight) for an update of another panel to take off and put back.
function drawn(more = 0, query = '?tab=overview&view=board', fix = () => {}) {
  const w = v2({ feed: true, rects: true, query });
  const es = w.sources[0], data = full();
  for (let n = 1; n <= more; n += 1) data.panels.declined.data.lines.push(line(data, n));
  fix(data);
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', data);
  frames(w);
  tick(w, 0);
  frames(w);
  // An update laid out after that first tick, as the next one is in a browser: the tick wrote the times (Belt's), and
  // the layout measures a panel again after its words change.
  es.emit('panel', { id: 'rules', part: fresh(data, T0 - 10000), updatedAt: iso(T0 - 10000) });
  frames(w);
  const seen = new w.MutationObserver(() => {});
  seen.observe(w.document.documentElement, { subtree: true, attributes: true, attributeOldValue: true, characterData: true, childList: true });
  return { w, es, data, seen };
}
// Runs the frames the page asked for, and those they ask for, as the browser does before it paints.
function frames(w) {
  for (let i = 0; i < 10 && w.frames.length; i += 1) for (const fn of w.frames.splice(0)) fn(performance.now());
}
// Each change the observer has, as one line: where, what and the old value.
const said = (m) => {
  const el = m.target.nodeType === 1 ? m.target : m.target.parentElement;
  const at = el ? `${el.tagName.toLowerCase()}${el.id ? `#${el.id}` : ''}.${String(el.className).split(' ')[0]}` : '?';
  return m.type === 'attributes' ? `${at} [${m.attributeName}] was ${JSON.stringify(m.oldValue)} now ${JSON.stringify(m.target.getAttribute(m.attributeName))}` : `${at} ${m.type} +${Array.from(m.addedNodes, (n) => n.nodeName + ':' + String(n.textContent).slice(0, 40)).join('|')} -${Array.from(m.removedNodes, (n) => n.nodeName + ':' + String(n.textContent).slice(0, 40)).join('|')}`;
};

// The panel's count of its draws (data-renders), which a page test reads: a part that differs is drawn, and counted.
const counted = (m) => m.type === 'attributes' && m.attributeName === 'data-renders';

// Bug it catches: a live panel message whose drawn values are the ones on the page (the feed sends one when only the
// Rules part's read time, readAt, moved), and the 1 s tick with the clock still, rewrote attributes, texts and styles
// of every panel (hidden, aria-label, data-lists, style, Queue forecast's hidden count) with the values they had.
test('v2 quiet: a panel message that changes nothing drawn and five ticks write nothing to the page', () => {
  const { w, es, data, seen } = drawn();
  es.emit('panel', { id: 'rules', part: fresh(data, T0 - 5000), updatedAt: iso(T0 - 5000) });
  frames(w);
  for (let i = 0; i < 5; i += 1) { tick(w, 0); frames(w); }
  const got = seen.takeRecords().filter((m) => !counted(m)).map(said);
  assert.deepEqual(got, [], `a Rules part with only a new readAt, then 5 ticks, changed:\n${got.join('\n')}`);
});

// Bug it catches: a Belt redraw whose steps are as drawn wrote each step's aria-label, aria-current, title and
// data-state (and the track's aria-label) again with the same value: track() runs for each card at every Belt part,
// and the Rules part and the tick above never call it.
test('v2 quiet: a Belt redraw with the same steps writes nothing to its step tracks', () => {
  const { w, es, data, seen } = drawn(0, '?tab=overview&view=active');
  const belt = panel(w, 'belt'), tracks = Array.from(belt.querySelectorAll('ol.track6'));
  assert.equal(tracks.filter((ol) => ol.children.length).length, 2, 'both Belt cards draw their steps');
  const renders = belt.dataset.renders;
  const part = clone(data.panels.belt);
  part.data.cards[0].tokens.claude += 1000;
  es.emit('panel', { id: 'belt', part, updatedAt: iso(T0 - 5000) });
  frames(w);
  assert.notEqual(belt.dataset.renders, renders, 'the Belt part with more tokens is drawn');
  const got = seen.takeRecords().filter((m) => tracks.some((ol) => ol.contains(m.target))).map(said);
  assert.deepEqual(got, [], `a Belt part with only card c3-63's tokens changed, its steps as drawn, changed in the tracks:\n${got.join('\n')}`);
});

// Bug it catches: a panel message that changed one panel's count rewrote the frame of every panel (its rows, length
// and grip, its Show all, its place in the page), and took every other panel's packed height (minHeight) off and put
// it back, so one change cost a style recalculation of the whole page. On v2 the view ribbon (#subribbon) shows
// Declined's count, as the old Board's tab did, so changes there are allowed.
test('v2 quiet: a panel message that changes one panel\'s count changes only that panel and the view ribbon that counts it', () => {
  const { w, es, data, seen } = drawn(0, '?tab=overview&view=declined');
  const part = clone(data.panels.declined);
  part.data.lines.push(line(data, 1));
  es.emit('panel', { id: 'declined', part, updatedAt: iso(T0 - 20000) });
  frames(w);
  tick(w, 0); frames(w);
  const got = seen.takeRecords();
  const inside = (m) => panel(w, 'declined').contains(m.target) || $(w, '#subribbon').contains(m.target);
  assert.match(panel(w, 'declined').querySelector('.panel-count').textContent, /2/, 'the count drawn is the new one');
  assert.ok(got.length > 0, 'the change is drawn');
  const out = got.filter((m) => !inside(m)).map(said);
  assert.deepEqual(out, [], `a Declined part with one more line changed, outside its panel and what counts it:\n${out.join('\n')}`);
});

// Bug it catches: with a list shown past its first page, the foot's Show fewer needs data-lists="1", and each draw
// took it off and set it again (two writes of the same value) at every update of any panel.
test('v2 quiet: a foot that says Show fewer keeps its data-lists through an update of another panel', () => {
  const { w, es, data, seen } = drawn(7, '?tab=overview&view=declined');
  const p = panel(w, 'declined'), foot = p.querySelector('.panel-foot .show-all');
  act(p, 'list-all').click();
  frames(w);
  assert.deepEqual([foot.textContent, foot.dataset.lists], ['Show fewer', '1'], 'Declined shows all 8 of its lines');
  seen.takeRecords();
  es.emit('panel', { id: 'rules', part: fresh(data, T0 - 5000), updatedAt: iso(T0 - 5000) });
  frames(w);
  const got = seen.takeRecords().filter((m) => p.contains(m.target) && !counted(m)).map(said);
  assert.deepEqual(got, [], `a Rules part with only a new readAt, Declined at Show fewer, changed in Declined:\n${got.join('\n')}`);
});

// Bug it catches: each head draw opened an open tip again (its text, its place and aria-describedby written), hid the
// machine head again with no machine part, and wrote the setup line's words, its button and that it is shown. On v2
// the machine head is in Machine Pulse; the Cost today tip (.stat-mark) and the setup line are drawn as on the old Board.
test('v2 quiet: a head draw keeps an open tip, a machine head with no part and the setup line as they are', () => {
  const { w, es, data, seen } = drawn(0, '?tab=rules&view=rules', (d) => {
    delete d.panels.machine;
    d.panels.cost.data.cards.todayLeftOut = 2;
    d.panels.rules.data.control = { ...d.panels.rules.data.control, onboarded: null };
  });
  // Machine Pulse opened first: the click on its pill would close the tip.
  const head = pulse(w), doc = w.document, mark = Array.from(doc.querySelectorAll('.stat-mark')).find((el) => !el.hidden);
  assert.ok(mark, 'the Cost today tile has its mark: it leaves something out');
  mark.click();
  const parts = [mark, doc.getElementById('tip'), head, doc.getElementById('onboard-line')];
  assert.deepEqual(parts.map((el) => Boolean(el)), [true, true, true, true], 'the tip, the machine head and the setup line are drawn');
  assert.deepEqual(parts.slice(1).map((el) => el.hidden), [false, true, false], 'the tip open, the machine head hidden, the setup line shown');
  seen.takeRecords();
  es.emit('panel', { id: 'rules', part: fresh(data, T0 - 5000), updatedAt: iso(T0 - 5000) });
  frames(w);
  const got = seen.takeRecords().filter((m) => parts.some((el) => el.contains(m.target))).map(said);
  assert.deepEqual(got, [], `a Rules part with only a new readAt, on Rules with the Cost today tip open, changed:\n${got.join('\n')}`);
});
