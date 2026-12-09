// SPDX-License-Identifier: Apache-2.0
// The Self-heals selection bar's harm button label (parts/heals-cards.js upLabel) and the project, area and keys the
// Self-heals and Docs bars open their sheet with (sheetOf), and an area card's age parts (ageParts), called with plain data. The drawn bars are in
// dashboard-view.ct2-heals-queue.test.mjs and dashboard-view.ct2-heals-docs-pick.test.mjs.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/heals-cards.js', import.meta.url), 'utf8');
const parts = {};
vm.runInNewContext(src, { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } }, WeakMap });
const { upLabel, sheetOf } = parts['heals-cards']();

// Bug it catches: the bar keeps Move up to harm with only Real bug rows checked, says Queue harm cards for mixed rows,
// or miscounts (1 harm cards).
test('upLabel: Queue N harm cards for Real bugs only, Move up to harm for mixed kinds', () => {
  assert.equal(upLabel(['harm', 'harm']), 'Queue 2 harm cards');
  assert.equal(upLabel(['harm']), 'Queue 1 harm card');
  assert.equal(upLabel(['harm', 'cleanup']), 'Move up to harm');
  assert.equal(upLabel(['cleanup']), 'Move up to harm');
});

const row = (key, repo, area) => ({ key, e: { repo, area } });
// Bug it catches: a selection bar's sheet named after the first checked area instead of the one with the most entries,
// or dropping the checked entries of the other areas.
test('sheetOf: the area of the most entries checked, with every checked key', () => {
  const s = sheetOf([row('a', 'r', 'one'), row('b', 'r', 'two'), row('c', 'r', 'two')]);
  assert.deepEqual({ ...s }, { repos: 1, repo: 'r', area: 'two', keys: ['a', 'b', 'c'] });
});
// Bug it catches: rows of two projects not counted as two (the bar files a card across projects), an entry with no
// area named '' instead of null, or a bar with nothing checked opening a sheet.
test('sheetOf: counts the projects, gives null for no area and for no row', () => {
  assert.equal(sheetOf([row('a', 'r1', 'x'), row('b', 'r2', 'x')]).repos, 2);
  assert.equal(sheetOf([row('a', 'r', '')]).area, null);
  assert.equal(sheetOf([]), null);
});

const { MOST, overBy } = parts['heals-cards']();
// Bug it catches: a sheet that keeps more entries than the host takes in one filing (dashboard_server_control.py
// refuses over 400 ids) still files, or one at the cap is refused.
test('overBy: 0 up to the host\'s 400 entries, the count past it above', () => {
  assert.equal(MOST, 400);
  assert.equal(overBy(400), 0);
  assert.equal(overBy(1), 0);
  assert.equal(overBy(412), 12);
});

const { ageParts } = parts['heals-cards']();
const HOURS = (n) => n / 24;
// Bug it catches: with entries staying 1 day the parts ended at 1 and 2 days, so every live entry (healsexpiry() takes
// it off at 1 day) fell in the first part, and "leaving soon" stayed empty even for an entry 20 hours old.
test('ageParts: under 3 days the parts end at thirds of the days, in hours', () => {
  const p = ageParts([{ age: HOURS(2) }, { age: HOURS(10) }, { age: HOURS(20) }, { age: null }, { age: 0, stays: true }], 1);
  assert.deepEqual({ ...p, parts: [...p.parts], ends: [...p.ends] }, { parts: [1, 1, 1], unread: 1, stay: 1, unit: 'hour', ends: [8, 16] });
});
