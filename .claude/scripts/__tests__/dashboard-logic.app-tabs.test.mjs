// SPDX-License-Identifier: Apache-2.0
// The rule of the history read (parts/app-tabs.js) that uses no page, run as plain data: patched(), which lays a patch
// of GET /history (dashboard_server_history.py) into the copy the page holds.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const read = (f) => readFileSync(new URL(`../../dashboard/${f}`, import.meta.url), 'utf8');
const app = { bind: (f) => f() };
vm.runInNewContext(read('parts/app-tabs.js'), { window: { DASH_APP: { core: (fn) => Object.assign(app, fn(app)) } } });
const rows = (...ns) => ns.map((n) => ({ card: `card-${n}`, wait: 0 }));

// Bug it catches: a list patch was one head/tail splice, so a row added at the front and a row changed at the end
// resent every row between them. The server now sends runs of the old list ([i, n]) and only the new rows ({v}); the
// page must build the same list from them, keep the old rows it reuses, and refuse a run outside the old list.
test('patched: runs of the old list and new rows make the new list', () => {
  const old = { metrics: { cards: rows(3, 2, 1) } };
  const last = { card: 'card-1', wait: 60 };
  const got = app.patched(old, { o: { metrics: { o: { cards: { r: [{ v: rows(4) }, [0, 2], { v: [last] }] } }, x: [] } }, x: [] });
  // As JSON text: the part's objects and arrays are of its own context, whose prototypes deepEqual does not match.
  assert.equal(JSON.stringify(got), JSON.stringify({ metrics: { cards: [...rows(4, 3, 2), last] } }));
  assert.equal(got.metrics.cards[1], old.metrics.cards[0], 'a run reuses the old row');
  assert.deepEqual(old.metrics.cards, rows(3, 2, 1), 'the old copy is not changed');
  assert.equal(app.patched(old.metrics.cards, { r: [[2, 2]] }), undefined, 'a run past the end of the old list');
  assert.equal(app.patched(old.metrics.cards, { a: [0, 0, []] }), undefined, 'the old splice form');
});
