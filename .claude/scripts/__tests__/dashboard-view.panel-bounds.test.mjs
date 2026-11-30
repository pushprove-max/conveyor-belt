// SPDX-License-Identifier: Apache-2.0
// A panel's content stays inside its own panel: a panel's grid rows cover what it draws. Shared setup:
// dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, deliver, full, panel, cases, STUB_RO } from './dashboard-view.helpers.mjs';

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
