// SPDX-License-Identifier: Apache-2.0
// The Board's pack() keeps, for each column, its first free row, and starts the search for a panel's place there, never
// at row 0 (a scan from row 0 visits every taken row again for each panel, a cost that grows with the page's height).
// Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);

const { pack } = (() => { const w = boot({ list: [] }); return w.DASH_APP; })();

// pack()'s placement before this change, the oracle of the places: each panel at the first place it fits, row by row
// from row 0 and left to right. Only the row and the column are compared; the growing after it is not changed.
function before(items, cols, at = new Map()) {
  const c = Math.max(1, cols), cells = [];
  const free = (r, x, w, hh) => { for (let i = r; i < r + hh; i++) for (let j = x; j < x + w; j++) if (cells[i] && cells[i][j]) return false; return true; };
  const take = (r, x, w, hh, id) => { for (let i = r; i < r + hh; i++) { cells[i] = cells[i] || []; for (let j = x; j < x + w; j++) cells[i][j] = id; } };
  return items.map((it) => {
    const w = Math.min(c, Math.max(1, it.w)), hh = Math.max(1, Math.ceil(it.h));
    const x0 = at.get(it.id), fixed = Number.isInteger(x0) && x0 >= 0 && x0 + w <= c;
    for (let r = 0; ; r++) for (let x = fixed ? x0 : 0; x + w <= (fixed ? x0 + w : c); x++) if (free(r, x, w, hh)) { take(r, x, w, hh, it.id); return { id: it.id, col: x, row: r, w, h: hh }; }
  });
}

// Fourteen panels of mixed spans and heights: wide and full ones over short ones leave holes that a later short panel
// fills, a fractional and a zero height, a span wider than the grid, and one kept in a column (`at`).
const ITEMS = [[1, 20], [3, 6], [1, 40], [2, 12], [1, 5], [1, 7.5], [2, 30], [1, 0], [3, 9], [1, 14], [2, 4], [1, 22], [4, 3], [1, 11]]
  .map(([w, h], i) => ({ id: `p${i}`, w, h }));

for (const cols of [3, 2, 1]) {
  test(`pack() at ${cols} column(s) puts 14 mixed panels where the scan from row 0 did, and visits no row above a column's free row`, () => {
    const at = new Map([['p9', cols - 1]]);
    const seen = [];
    const placed = pack(ITEMS, cols, at, (id, row, col) => seen.push({ id, row, col }));
    const want = before(ITEMS, cols, at);
    // Catches a skyline that skips a hole a later short panel fits, or a tie broken to the right.
    assert.deepEqual(placed.map((p) => [p.id, p.row, p.col]), want.map((p) => [p.id, p.row, p.col]), `pack(14 panels, ${cols}) places each as before`);
    // Each column's first free row while a panel is placed, from the panels placed before it at their own heights.
    const cells = [];
    want.forEach((p) => {
      const top = [];
      for (let j = 0; j < cols; j++) { let r = 0; while (cells[r] && cells[r][j]) r++; top.push(r); }
      const mine = seen.filter((v) => v.id === p.id);
      assert.ok(mine.length > 0, `pack(14 panels, ${cols}): ${p.id} reports the places it tried`);
      // Catches a search that starts at row 0: the first panel in a column after a tall one visits its taken rows.
      for (const v of mine) for (let j = v.col; j < v.col + p.w; j++) {
        assert.ok(v.row >= top[j], `pack(14 panels, ${cols}): ${p.id} visited row ${v.row} of column ${j}, above its free row ${top[j]}`);
      }
      for (let i = p.row; i < p.row + p.h; i++) { cells[i] = cells[i] || []; for (let j = p.col; j < p.col + p.w; j++) cells[i][j] = p.id; }
    });
  });
}
