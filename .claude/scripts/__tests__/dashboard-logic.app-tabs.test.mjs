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

// Bug it catches (#3549): cut declined snapshots with healsSummary still triggered eager tab=heals fetches, or malformed
// / absent summaries failed to trigger the old-server fallback, or byProject kept whole-host counts for a single repo.
test('healsSummary: validates shape, decides old-server fallback, and projects per-repo counts in byProject', () => {
  const raw = { lines: [], rest: [], healsSummary: { active: 4, byRepo: { sample: 3, widgetshop: 1 } } };
  assert.equal(app.healsBadgeNeedsFetch(raw), false, 'valid healsSummary needs no eager heals fetch');
  assert.equal(app.healsBadgeNeedsFetch({ lines: [], healsSummary: { active: 0, byRepo: {} } }), false, 'zero summary needs no fetch');
  assert.equal(app.healsBadgeNeedsFetch({ lines: [], heals: [] }), false, 'loaded heals list needs no fetch');
  for (const bad of [
    { lines: [] },
    { healsSummary: null },
    { healsSummary: { active: 4 } },
    { healsSummary: { active: -1, byRepo: {} } },
    { healsSummary: { active: 1.5, byRepo: {} } },
    { healsSummary: { active: '4', byRepo: {} } },
    { healsSummary: { active: 4, byRepo: { sample: -1 } } },
  ]) {
    assert.equal(app.healsSummary(bad), null, `malformed or absent summary rejected: ${JSON.stringify(bad)}`);
    assert.equal(app.healsSummaryCount(bad), null);
    assert.equal(app.healsBadgeNeedsFetch(bad), true, `old-server fallback fetches heals for: ${JSON.stringify(bad)}`);
  }
  assert.equal(app.healsSummaryCount(raw), 4);
  assert.equal(app.healsSummaryCount(raw, 'sample'), 3);
  assert.equal(app.healsSummaryCount(raw, 'widgetshop'), 1);
  assert.equal(app.healsSummaryCount(raw, 'other'), 0);
  assert.equal(app.healsSummaryCount(raw, '__proto__'), 0);
  const forWidget = app.byProject(raw, 'widgetshop', false);
  const forMissing = app.byProject(raw, 'other', false);
  const sortedAll = app.byProject(raw, null, true);
  assert.equal(app.healsSummaryCount(forWidget), 1, 'project-filtered copy reads widgetshop active count');
  assert.equal(app.healsSummaryCount(forMissing), 0, 'project missing from byRepo counts as 0, not whole-host');
  assert.equal(app.healsSummaryCount(sortedAll), 4, 'sort without project filter keeps whole-host count');
  assert.equal(app.healsSummaryCount(raw), 4, 'byProject does not mutate the whole-host summary');
});

// Bug it catches: app-pins.js required typeof m.holds === 'boolean', dropping control broadcasts from tabs opened before
// the update (whose messages omit holds) so a refreshed tab kept stale pins until the next snapshot.
test('app-pins: broadcasts omitting holds are delivered as holds false; non-boolean holds are dropped', () => {
  const heard = [];
  let chan = null;
  class FakeChan {
    constructor(name) { this.name = name; chan = this; }
    postMessage() {}
  }
  const win = {
    BroadcastChannel: FakeChan,
    DASH_FOLLOWUPS: { place: () => 0 },
    DASH_APP: { control: { answered: (...a) => heard.push(a) } },
  };
  vm.runInNewContext(read('parts/app-pins.js'), { window: win });
  const rec = { mode: 'run', order: [9, 3] };
  chan.onmessage({ data: { repo: 'sample', rec, at: 1234 } });
  chan.onmessage({ data: { repo: 'sample', rec, at: 1235, holds: true } });
  chan.onmessage({ data: { repo: 'sample', rec, at: 1236, holds: false } });
  for (const bad of ['yes', 1, null, {}]) chan.onmessage({ data: { repo: 'sample', rec, at: 1237, holds: bad } });
  assert.equal(JSON.stringify(heard), JSON.stringify([
    [null, 'sample', rec, 1234, false],
    [null, 'sample', rec, 1235, true],
    [null, 'sample', rec, 1236, false],
  ]));
});
