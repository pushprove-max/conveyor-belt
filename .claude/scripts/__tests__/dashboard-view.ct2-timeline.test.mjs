// SPDX-License-Identifier: Apache-2.0
// Control Tower v2 (index.html): "Every step", a card's timeline, while the owner reads it. The owner opened it on a card
// whose step was running and the page jumped about once a second, so they could neither scroll nor read: the
// one-second tick put the axis again, every bar's place and length with it, and each bar's time back in its place (a
// node taken out and put in again), and a redraw gave the focus back to the timeline in a way that scrolls it into
// view. The tick now changes the running bar's width and the time texts only; a redraw keeps the timeline open and the
// reader's place. A belt card's timeline is in its Card Inspector. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { T0, iso, clone, panel, deliver, next, tick, trackOf, counts, full, openEvery } from './dashboard-view.helpers.mjs';
import { v2, inspectSteps } from './dashboard-view.ct2-helpers.mjs';

// Live Floor › On the Belt (the belt panel; Needs you is in the Action Dock on every view), or o.query's view.
const show = (o = {}) => v2({ query: '?tab=overview&view=active', ...o });
// A card picked up 1000 s ago: built, reviewed, and its tests running for the last 5 s.
const P0 = T0 - 1000000;
const at = (s) => iso(P0 + s * 1000);
const DONE = [
  { name: 'queued', state: 'done', sec: 60, at: at(0) }, { name: 'picked', state: 'done', sec: null, at: at(0) },
  { name: 'building', state: 'done', sec: 600, at: at(600) }, { name: 'review 1 (GO)', state: 'done', sec: 395, at: at(995), counts: counts(0, 0, 0, 0) },
];
const running = () => trackOf('++++>.', 'tests', { since: at(995), records: [...clone(DONE), { name: 'tests', state: 'now', sec: null }] });
// The belt with three cards, each with its tests running.
function belt3() {
  const data = full();
  const cards = data.panels.belt.data.cards;
  cards.push({ ...clone(cards[0]), card: 'c8-64', issue: 64, title: 'Third card' });
  cards.forEach((c) => { c.track = running(); });
  return data;
}
const body = (w, id) => panel(w, id).querySelector('.panel-body');
const timelines = (w, id) => Array.from(panel(w, id).querySelectorAll('details.track-detail'));
// What a panel's height is made of: its body's cut and its rows.
const box = (w, id) => { const p = panel(w, id); return [body(w, id).style.maxHeight, p.dataset.rows]; };
// The reader's place: the page scrolled down 300 px and the panel's body 120 px. jsdom lays nothing out, so a focus
// moves the page and the body as a browser does: unless asked not to, it scrolls its element into view (here, to 0).
function reading(w, id) {
  Object.defineProperty(w, 'scrollY', { value: 300, writable: true, configurable: true });
  body(w, id).scrollTop = 120;
  const focus = w.HTMLElement.prototype.focus;
  w.HTMLElement.prototype.focus = function (opt) {
    if (!(opt && opt.preventScroll)) { w.scrollY = 0; body(w, id).scrollTop = 0; }
    return focus.call(this, opt);
  };
}
const place = (w, id) => [w.scrollY, body(w, id).scrollTop];
// A belt card's timeline is in its Card Inspector (its row has none): the Inspector opened on the card of key, and
// its tab body, which holds the timeline, open.
const insp = (w, key) => { inspectSteps(w, panel(w, 'belt').querySelector(`li[data-key="${key}"]`)); return w.document.querySelector('#card-inspect .insp-body'); };
const keyOf = (c) => `${c.repo}:${c.card}`;
const timeline = (w) => w.document.querySelector('#card-inspect .insp-body > details.track-detail');
// Each finished bar's place and length, and where each bar's time sits (its row's time column), in a panel.
const bars = (p) => Array.from(p.querySelectorAll('.tl-item')).map((li) => {
  const bar = li.querySelector('.tl-bar'), dur = li.querySelector('.tl-dur');
  return [li.dataset.state === 'now' ? 'now' : `${bar.style.left} ${bar.style.width}`, dur.parentNode.className];
});

test('a tick moves no finished bar, and a running bar that grows past a quarter of the axis leaves its time where it was', () => {
  const w = show();
  const data = full();
  // Its tests have run 300 s of a 1300 s card: under a quarter of the axis at the draw, its time in its row's column.
  const p0 = T0 - 1300000, ago = (s) => iso(p0 + s * 1000);
  data.panels.belt.data.cards[0].track = trackOf('++++>.', 'tests', { since: ago(1000), records: [
    { name: 'picked', state: 'done', sec: null, at: ago(0) }, { name: 'building', state: 'done', sec: 600, at: ago(600) },
    { name: 'review 1 (GO)', state: 'done', sec: 400, at: ago(1000) }, { name: 'tests', state: 'now', sec: null }] });
  deliver(w, data);
  const p = insp(w, 'sample:c3-63');
  const now = p.querySelector('.tl-item[data-state="now"]');
  assert.equal(now.querySelector('.tl-dur').parentNode, now, 'the time is in its own column, never on the bar');
  const before = bars(p);
  const seen = new w.MutationObserver(() => {});
  seen.observe(p, { childList: true, subtree: true });
  // Two minutes on: past a quarter of the axis drawn (1300 s and a tenth), then on to its end.
  for (let i = 0; i < 120; i += 1) tick(w, 1000);
  assert.ok(parseFloat(now.querySelector('.tl-bar').style.width) > 25, `it grew past a quarter: ${now.querySelector('.tl-bar').style.width}`);
  assert.deepEqual(bars(p), before, 'the finished bars kept their places and lengths, and every time where it was');
  assert.equal(seen.takeRecords().filter((r) => [...r.addedNodes, ...r.removedNodes].some((n) => n.nodeType === 1)).length, 0, 'no node moved');
  assert.equal(now.querySelector('.tl-dur').textContent, '7 min');
  // Past the axis's end it grows no further, to the next draw.
  for (let i = 0; i < 120; i += 1) tick(w, 1000);
  const bar = now.querySelector('.tl-bar').style;
  assert.equal((parseFloat(bar.left) + parseFloat(bar.width)).toFixed(2), '100.00', 'it stops at the axis end');
  assert.deepEqual(bars(p), before);
});

test('the one-second tick moves the running bar and its time texts only: no node added, removed or moved, no height changed, no arrange', () => {
  // With motion on, the Board's default: the tick's beat asks for frames (belt.js, #1975), so each frame the tick asks
  // for is run as a browser would, and an arrange in one is still counted. Under reduced motion the tick returns before
  // the beat, so that path would go unchecked.
  const w = show();
  const frames = () => { for (let i = 0; i < 5 && w.frames.length; i += 1) w.frames.splice(0).forEach((f) => f()); };
  deliver(w, belt3());
  const t = insp(w, 'sample:c3-63');
  frames();
  reading(w, 'belt');
  const p = panel(w, 'belt');
  const nodes = [p, t].map((x) => x.querySelectorAll('*').length), was = box(w, 'belt'), where = place(w, 'belt'), drawn = bars(t);
  const now = t.querySelector('.tl-item[data-state="now"]');
  assert.equal(now.querySelector('.tl-dur').textContent, '5 s');
  const width = now.querySelector('.tl-bar').style.width;
  // Every node added to or taken from the panel or the Inspector's timeline (a text replaced in place is not one), and
  // every arrange: each one measures every panel, at once or in the frame arrangeSoon asks for.
  const seen = new w.MutationObserver(() => {});
  [p, t].forEach((x) => seen.observe(x, { childList: true, subtree: true }));
  const gbcr = w.Element.prototype.getBoundingClientRect;
  let measured = 0;
  w.Element.prototype.getBoundingClientRect = function () { if (this.classList.contains('panel')) measured += 1; return gbcr.call(this); };
  // The beat is on each row's running step (its track's chip) and on the Inspector's running bar, counted apart: a
  // tick that beats the rows alone leaves the timeline's bar still.
  let beat = 0, barBeat = 0;
  for (let i = 0; i < 10; i += 1) {
    tick(w, 1000);
    frames();
    beat += p.querySelectorAll('.step6[data-state="now"] .step-chip.beat').length;
    barBeat += t.querySelectorAll('.tl-item[data-state="now"] .tl-bar.beat').length;
  }
  const moved = seen.takeRecords().filter((r) => [...r.addedNodes, ...r.removedNodes].some((n) => n.nodeType === 1));
  assert.deepEqual(moved.map((r) => r.target.className), [], 'no element is added, removed or put back by the tick');
  assert.deepEqual([p, t].map((x) => x.querySelectorAll('*').length), nodes, 'the count of nodes in the panel and the timeline');
  assert.deepEqual(box(w, 'belt'), was, "the panel's height and place");
  assert.deepEqual(bars(t), drawn, 'every finished bar keeps its place and length');
  assert.deepEqual(place(w, 'belt'), where, "the page's and the body's scroll");
  assert.ok(beat > 0, 'the tick ran its beat, with motion on');
  assert.ok(barBeat > 0, "the Inspector's running bar pulses");
  assert.equal(measured, 0, 'the tick never calls the panel arrange, nor does a frame it asks for');
  assert.equal(timeline(w).open, true, 'the timeline stays open');
  // What does move: the running bar and its time.
  assert.equal(now.querySelector('.tl-dur').textContent, '15 s', "the running bar's time counts on");
  assert.notEqual(now.querySelector('.tl-bar').style.width, width, 'and its bar grows');
});

// Bug it catches: under reduced motion the tick returns before its beat; an arrange (ctx.relength()) or a frame asked
// on that path went unchecked, as the case above runs with motion on.
test('under reduced motion the one-second tick asks for no frame and no arrange', () => {
  const w = show({ reducedMotion: true });
  deliver(w, belt3());
  const t = insp(w, 'sample:c3-63');
  w.frames.splice(0).forEach((f) => f());
  const p = panel(w, 'belt');
  assert.ok(t.querySelector('.tl-item[data-state="now"] .tl-bar'), 'the Inspector draws the running bar the beat would mark');
  const frames = w.frames.length;
  const gbcr = w.Element.prototype.getBoundingClientRect;
  let measured = 0;
  w.Element.prototype.getBoundingClientRect = function () { if (this.classList.contains('panel')) measured += 1; return gbcr.call(this); };
  try {
    for (let i = 0; i < 10; i += 1) tick(w, 1000);
  } finally { w.Element.prototype.getBoundingClientRect = gbcr; }
  assert.equal(w.frames.length, frames, 'the tick asks for no frame');
  assert.equal(measured, 0, 'the tick never calls the panel arrange');
  assert.equal([p, t].reduce((n, x) => n + x.querySelectorAll('.step-chip.beat, .tl-bar.beat').length, 0), 0, 'no beat on a row or the timeline under reduced motion');
});

test('with a timeline open, a refresh with the same cards and steps keeps it open, the focus and both scroll positions', () => {
  const w = show();
  const data = belt3();
  deliver(w, data);
  assert.equal(timelines(w, 'belt').length, 0, 'no row holds a timeline');
  // The owner opened the second card's Inspector and is on its timeline's summary.
  insp(w, keyOf(data.panels.belt.data.cards[1]));
  timeline(w).querySelector('summary').focus();
  reading(w, 'belt');
  const was = box(w, 'belt'), where = place(w, 'belt');
  // The same cards and steps, the tokens counted on: the belt is drawn again.
  data.panels.belt.data.cards.forEach((c) => { c.tokens = { claude: c.tokens.claude + 1000, codex: c.tokens.codex }; });
  const renders = panel(w, 'belt').dataset.renders;
  next(w, data);
  assert.notEqual(panel(w, 'belt').dataset.renders, renders, 'the belt was drawn again');
  assert.equal(timeline(w).open, true, 'it stays open');
  assert.equal(w.document.activeElement, timeline(w).querySelector('summary'), 'the focus stays where it was');
  assert.deepEqual(place(w, 'belt'), where, "the page's and the body's scroll are where they were");
  assert.deepEqual(box(w, 'belt'), was, 'no height changed: no row did');
});

test('a refresh that adds a step to an open timeline keeps it open and the reader in place; the timeline grows by the step', () => {
  const w = show();
  const data = belt3();
  deliver(w, data);
  insp(w, keyOf(data.panels.belt.data.cards[2]));
  timeline(w).querySelector('summary').focus();
  reading(w, 'belt');
  const bars = () => timeline(w).querySelectorAll('.tl-item').length;
  const before = bars(), where = place(w, 'belt');
  // The third card's tests passed and it is landing.
  data.panels.belt.data.cards[2].track = trackOf('+++++.', 'landing', { since: iso(T0), records: [...clone(DONE),
    { name: 'tests passed', state: 'done', sec: 5, at: iso(T0) }, { name: 'landing', state: 'now', sec: null }] });
  next(w, data);
  assert.equal(bars(), before + 1, "the card's timeline grows, by the new step");
  assert.equal(timeline(w).open, true, 'it stays open');
  assert.deepEqual(place(w, 'belt'), where, "the page's and the body's scroll are where they were");
});

// Landed today draws its rows anew from each new part: an open "Every step" there was closed by each refresh that
// changed the panel. Needs you keeps its rows.
test('"Every step" on Landed Today and Needs you stays open through a refresh', () => {
  const w = show({ query: '?tab=overview&view=landed' });  // Live Floor › Landed Today; Needs you in the Action Dock
  const data = full();
  const done = trackOf('++++++', '', { at: null, since: null, records: [...clone(DONE), { name: 'tests passed', state: 'done', sec: 5, at: at(1000) }] });
  data.panels.landed.data.cards.forEach((c) => { c.track = clone(done); });
  data.panels.needs.data.cards.blocked[0].track = trackOf('+++!..', '', { records: [...clone(DONE), { name: 'tests failed', state: 'failed', sec: 5, at: at(1000), why: 'exit 1' }] });
  deliver(w, data);
  const [, second] = timelines(w, 'landed');
  second.open = true;
  timelines(w, 'needs')[0].open = true;
  data.panels.landed.data.cards[0].usd = 3;
  data.panels.needs.data.cards.blocked[0].reason = 'tests failed three times';
  next(w, data);
  assert.deepEqual(timelines(w, 'landed').map((d) => d.open), [false, true], "Landed: that card's timeline stays open, the other closed");
  assert.equal(timelines(w, 'needs')[0].open, true, 'Needs you: it stays open');
});

// Bug it catches: the timeline drew the time between a passed review and the landing as nothing, or the rows
// "Fits main", "Lint" and "Between steps" without their result chip (track.py records' chip), their seconds or each
// wait's name and time.
test('"Every step" draws Fits main, Lint and Between steps with their result, their seconds and each wait', () => {
  const w = show({ query: '?tab=overview&view=landed' });
  const data = full();
  data.panels.landed.data.cards[0].track = trackOf('++++++', '', { at: null, since: null, records: [...clone(DONE),
    { name: 'fits main', state: 'done', sec: 3, at: at(998), chip: ['fits', 'ok'] },
    { name: 'lint', state: 'done', sec: 4, at: at(1002), chip: ['pass', 'ok'] },
    { name: 'between steps', state: 'done', sec: 47, at: at(1049), chip: ['waiting', 'warn'],
      waits: [{ name: 'turn', sec: 40 }, { name: 'main', sec: 5 }] },
    { name: 'tests passed', state: 'done', sec: 20, at: at(1069) }] });
  // A fix that runs after the waits before a Land step: its cause is read past the "between steps" row (fixOf), so
  // it is still named for the tests that passed before main moved, not left as "Fix 1".
  data.panels.landed.data.cards[1].track = trackOf('++++>.', '', { records: [...clone(DONE),
    { name: 'tests passed', state: 'done', sec: 20, at: at(1020) },
    { name: 'between steps', state: 'done', sec: 9, at: at(1029), chip: ['waiting', 'warn'], waits: [{ name: 'turn', sec: 9 }] },
    { name: 'fix', state: 'now', sec: null }] });
  deliver(w, data);
  const fixed = openEvery(w, timelines(w, 'landed')[1]);
  const names = Array.from(fixed.querySelectorAll('.tl-label')).map((l) => l.textContent);
  assert.ok(names.includes('Fix 1: main changed under it'), `the running fix's name: ${JSON.stringify(names)}`);
  const tl = openEvery(w, timelines(w, 'landed')[0]);
  const rows = Array.from(tl.querySelectorAll('.tl-item')).map((li) => [li.querySelector('.tl-label').textContent,
    li.querySelector('.tl-dur').textContent, (li.querySelector('.tl-review') || { textContent: '' }).textContent]);
  const row = (name) => rows.find((r) => r[0] === name) || null;
  assert.deepEqual(row('Fits main'), ['Fits main', '3 s', 'fits'], `the rows drawn: ${JSON.stringify(rows)}`);
  assert.deepEqual(row('Lint'), ['Lint', '4 s', 'pass']);
  assert.deepEqual(row('Between steps'), ['Between steps', '47 s', 'waitingturn: 40 s · main: 5 s']);
  const kinds = Array.from(tl.querySelectorAll('.tl-review .chip')).map((c) => c.className);
  assert.ok(kinds.includes('chip chip-warn'), `the waiting chip is a warning chip: ${kinds}`);
});
