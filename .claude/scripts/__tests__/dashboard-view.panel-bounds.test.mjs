// SPDX-License-Identifier: Apache-2.0
// A panel's content stays inside its own panel: a panel's grid rows cover what it draws. Shared setup:
// dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, deliver, full, panel, cases, STUB_RO, STORE } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);

// Bug (issue 496): the Release body was drawn lower than its panel's grid rows, over the heads of Health and Lanes
// under it: arrange() gave a panel the rows of its own box only, never of a body drawn past that box.
// The Release body grows as a browser sees it: the stub ResizeObserver on that body fires (STUB_RO), so arrange()
// measures it again.
test('arrange() gives a panel whose body reaches past its box grid rows to its body\'s end, and the next panel in its column starts below', () => {
  const w = boot({ extra: STUB_RO });
  let end = 150;  // where the Release body ends, from the panel's top: inside its 200 px box first, then far past it
  const real = w.Element.prototype.getBoundingClientRect;
  // Every other panel is 300 px tall, so that the columns fill and a panel is placed under Release.
  w.Element.prototype.getBoundingClientRect = function () {
    const rel = w.document.getElementById('panel-release');
    if (this === rel) return { left: 0, right: 300, width: 300, top: 0, bottom: 200, height: 200 };
    if (rel && this === rel.querySelector('.panel-body')) return { left: 0, right: 300, width: 300, top: 60, bottom: end, height: end - 60 };
    if (this.matches('.panel')) return { left: 0, right: 300, width: 300, top: 0, bottom: 300, height: 300 };
    return real.call(this);
  };
  deliver(w, full());
  panel(w, 'release').querySelector('.tool.collapse').click();  // Release starts closed on Overview
  while (w.frames.length) w.frames.shift()();
  const rel = panel(w, 'release'), span = () => Number(rel.dataset.span);
  assert.equal(span(), Math.ceil((200 + 16) / 8), 'first: the rows of its box');
  end = 900;
  const body = rel.querySelector('.panel-body'), seen = w.observers.filter((o) => o.on.includes(body));
  assert.equal(seen.length, 1, 'one observer watches the Release body');
  seen[0].fn([{ target: body }]);
  while (w.frames.length) w.frames.shift()();
  assert.ok(span() * 8 - 16 >= 900, `its rows (${span()}) cover the body's 900 px`);
  assert.match(rel.style.gridRow, new RegExp(`^${Number(rel.dataset.row) + 1} / span ${span()}$`));
  const col = rel.dataset.col, row = Number(rel.dataset.row);
  const under = Array.from(w.document.querySelectorAll('.panel[data-col]')).filter((p) => p !== rel && !p.hidden && p.dataset.col === col && Number(p.dataset.row) > row);
  assert.ok(under.length, 'a panel is under Release in its column');
  for (const p of under) assert.ok(Number(p.dataset.row) >= row + span(), `${p.id} starts below Release's rows`);
});

// Bug it catches: arrange() measures every panel before it writes any cut, so a panel whose cut changes in that round
// is read as it was drawn before: cut anew, it was given the rows of all its content (a block of empty rows under it),
// shown whole again, only the rows of its old cut (its body drawn over the panels under it). A cut shorter than the
// body's min-height (app.css: 96 px) was taken at the cut, and the foot the round showed was not counted (a hidden
// part has no height): both gave the panel too few rows, its body and foot drawn over the panel under it.
// Health is drawn as a browser draws it: its body 900 px of content from 40 px down, shown up to its maxHeight and at
// least its min-height, and its foot 30 px under the body while shown. No ResizeObserver here: only arrange() itself
// queues the round that measures the shown foot.
test('a panel cut or shown whole gets the rows of its body, at least its min-height, and of the foot the round showed', () => {
  const w = boot({ store: { [STORE]: JSON.stringify({ tabs: { overview: { lengths: { health: 1 } } } }) } });
  const real = w.Element.prototype.getBoundingClientRect, scroll = Object.getOwnPropertyDescriptor(w.Element.prototype, 'scrollHeight');
  const health = () => w.document.getElementById('panel-health'), body = () => health().querySelector('.panel-body');
  const foot = () => health().querySelector('.panel-foot'), footH = () => (foot().hidden ? 0 : 30);
  const drawn = () => Math.max(96, Math.min(900, parseFloat(body().style.maxHeight) || 900));
  w.Element.prototype.getBoundingClientRect = function () {
    const box = (top, bottom) => ({ left: 0, right: 300, width: 300, top, bottom, height: bottom - top });
    if (this === health()) return box(0, 40 + drawn() + footH());
    if (this === body()) return box(40, 40 + drawn());
    if (this === foot()) return box(40 + drawn(), 40 + drawn() + footH());
    if (body() && body() !== this && body().contains(this)) return box(40, 60);  // each check row: 20 px under the head
    return real.call(this);
  };
  Object.defineProperty(w.Element.prototype, 'scrollHeight', { ...scroll, get() { return this === body() ? 900 : scroll.get.call(this); } });
  const style = w.getComputedStyle;
  w.getComputedStyle = (el) => (el === body() ? { paddingBottom: '16px', minHeight: '96px' } : style(el));
  deliver(w, full());
  const span = () => Number(health().dataset.span);
  assert.equal(body().style.maxHeight, '48px', 'lengths {health: 1}: the body is cut after its first row');
  assert.ok(span() * 8 >= 40 + 96 + 16, `lengths {health: 1}: the rows of its body at its min-height, in the round that cut it (span ${span()})`);
  while (w.frames.length) w.frames.shift()();
  assert.equal(footH(), 30, 'lengths {health: 1}: the cut panel shows its foot');
  assert.equal(span(), Math.ceil((40 + 96 + 30 + 16) / 8), 'lengths {health: 1}: the rows of its body and of the foot the cut showed');
  health().querySelector('.panel-foot .show-all').click();
  assert.equal(body().style.maxHeight, '', 'Show all on Health: the body is not cut');
  assert.ok(span() * 8 >= 40 + 900 + 16, `Show all on Health: the rows of all its content, in the round that showed it (span ${span()})`);
  while (w.frames.length) w.frames.shift()();
  assert.equal(span(), Math.ceil((40 + 900 + footH() + 16) / 8), `Show all on Health: the rows of all its content and its foot (${footH()} px)`);
});
