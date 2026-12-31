// SPDX-License-Identifier: Apache-2.0
// The rule of the history read (parts/app-tabs.js) that uses no page, run as plain data: patched(), which lays a patch
// of GET /history (dashboard_server_history.py) into the copy the page holds.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const read = (f) => readFileSync(new URL(`../../dashboard/${f}`, import.meta.url), 'utf8');
const app = { bind: (f) => f() };
vm.runInNewContext(read('app-shared.js') + read('parts/app-tabs.js'), { window: { DASH_APP: { core: (fn) => Object.assign(app, fn(app)) } } });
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

// Bug it catches (#4733): app-tabs.js had its own copy of app-shared.js's object check, so a change to one missed the other.
test('app-tabs.js reads the object check of app-shared.js, not a copy of it', () => {
  const part = { bind: (f) => f() }, seen = [];
  vm.runInNewContext(`${read('app-shared.js')}
    { const { isObj } = window.DASH_SHARED; window.DASH_SHARED = { ...window.DASH_SHARED, isObj: (v) => { seen.push(v); return isObj(v); } }; }
    ${read('parts/app-tabs.js')}`, { seen, window: { DASH_APP: { core: (fn) => Object.assign(part, fn(part)) } } });
  const node = { v: 'new' };
  assert.equal(part.patched('old', node), 'new');
  assert.equal(part.patched('old', [node]), undefined);
  assert.deepEqual(seen, [node, [node]]);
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

// Helper: fresh in-process parts/app-tabs.js instance with a controllable fetch stub, URL, tab, and parts.
function tabsHarness({ query = '?tab=selfheals&project=sample&repo=sample', tab = 'selfheals', fetchImpl } = {}) {
  const asks = [], url = { href: `http://localhost/${query}` };
  const fetch = (u) => {
    asks.push(u);
    return fetchImpl(u);
  };
  const win = {
    location: { protocol: 'http:', get href() { return url.href; } },
    history: { state: null, replaceState(_s, _t, u) { url.href = String(u); }, pushState(_s, _t, u) { url.href = String(u); } },
    localStorage: { setItem() {}, getItem() { return null; } },
    fetch,
    DASH_APP: { core(fn) { Object.assign(core, fn(core)); } },
  };
  const core = {
    tab,
    last: null,
    feed: null,
    steers: false,
    alsoAsks: [],
    TABS: [['overview', 'Overview'], ['rules', 'Rules'], ['tests', 'Tests'], ['bench', 'Benchmarks'], ['selfheals', 'Self-heals'], ['plan', 'Plan']],
    TAB_KEY: 't',
    panels: new Map(),
    modules: new Map(),
    headMod: { machine: { part: 'board' } },
    layouts: { overview: { collapsed: [], hidden: [] }, rules: { collapsed: [], hidden: [] }, selfheals: { collapsed: [], hidden: [] }, plan: { collapsed: [], hidden: [] } },
    grid: { classList: { remove() {} } },
    bind: (f) => f(),
    hold: (_k, fn) => fn(),
    holdInner: () => null,
    putInner() {},
    putCutSoon() {},
    idsOf: (t) => t === 'rules' ? ['rules'] : [],
    readsOf: () => [],
    drawsFrom: () => false,
    partOf: (id) => (id === 'selfheals' ? 'declined' : id),
    tabOf: (id) => (['selfheals', 'rules', 'tests'].includes(id) ? id : 'overview'),
    draw() {},
    drawHead() {},
    drawTabs() {},
    applyLayout() {},
    arrange() {},
    arrangeSoon() {},
    follow() {},
    say() {},
  };
  vm.runInNewContext(read('app-shared.js') + read('parts/app-tabs.js'), { window: win, URL, Map, Set, Array, Object, Number, Boolean, String, JSON, encodeURIComponent, decodeURIComponent });
  return { core, asks, win, url };
}
const okJson = (body) => Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve(body), text: () => Promise.resolve(JSON.stringify(body)) });
const errResp = (code, msg) => Promise.resolve({ ok: false, status: code, text: () => Promise.resolve(msg) });
const tick = () => new Promise((r) => setImmediate(r));

test('a quiet revision after a cold read retries only when Tests is visible and the cooldown ends', async () => {
  const data = { repo: 'sample', repos: ['sample'] };
  const { core, asks } = tabsHarness({ tab: 'tests', fetchImpl: async () => ({
    ...await okJson({ panels: { tests: { data: asks.length === 1 ? { ...data, testsRev: 'a', tests: null }
      : { ...data, tests: { files: ['fresh'] } } } } }),
    status: asks.length === 1 ? 202 : 200,
    headers: { get: (n) => (n === 'Retry-After' && asks.length === 1 ? '60' : null) },
  }) });
  core.now = () => 100;
  core.last = { cut: true, panels: { tests: { data: { ...data, testsRev: 'a', tests: null } } } };
  core.askParts();
  await tick();
  assert.ok(core.waiting({ id: 'tests' }));
  core.retryParts(60099);
  core.tab = 'overview';
  core.retryParts(60100);
  assert.equal(asks.length, 1);
  core.tab = 'tests';
  core.retryParts(60101);
  await tick();
  assert.equal(core.last.panels.tests.data.tests.files[0], 'fresh');
});

// Bug it catches (#4586): X-Built-At was ignored and builds waited 60s before retrying, so stale Tests and
// Self-heals replies had no built time and did not clear on fresh or 202 replies.
test('X-Built-At is stored in ms, retried after 5s, and cleared on 0, missing, or 202 replies', async () => {
  const data = { repo: 'sample', repos: ['sample'] };
  const builtSec = 1767051420;
  const replies = [
    { status: 200, headers: { 'Retry-After': '5', 'X-Built-At': String(builtSec) }, body: { panels: { tests: { data: { ...data, testsSource: 'a', tests: { files: ['old'] } } } } } },
    { status: 202, headers: { 'Retry-After': '5' }, body: { panels: { tests: { data: { ...data, testsRev: 'b', tests: null } } } } },
    { status: 200, headers: { 'Retry-After': '0', 'X-Built-At': '0' }, body: { panels: { tests: { data: { ...data, testsSource: 'b', tests: { files: ['fresh'] } } } } } },
  ];
  let idx = 0;
  const { core, asks } = tabsHarness({ tab: 'tests', fetchImpl: async () => {
    const r = replies[idx++];
    return { ...await okJson(r.body), status: r.status, headers: { get: (n) => r.headers[n] ?? null } };
  } });
  core.now = () => 1000;
  core.last = { cut: true, panels: { tests: { data: { ...data, testsRev: 'b', tests: null } } } };
  core.askParts();
  await tick();
  assert.equal(core.last.panels.tests.data.testsStale, true);
  assert.equal(core.last.panels.tests.data.testsBuiltAt, builtSec * 1000);
  core.retryParts(5999);
  assert.equal(asks.length, 1);
  core.retryParts(6000);
  await tick();
  assert.equal(asks.length, 2);
  core.retryParts(11000);
  await tick();
  assert.equal(core.last.panels.tests.data.testsStale, false);
  assert.equal(core.last.panels.tests.data.testsBuiltAt, null);
  assert.equal(core.last.panels.tests.data.tests.files[0], 'fresh');
});

test('a failed Tests read retries without another feed event and reports the error beside kept rows', async () => {
  const data = { repo: 'sample', repos: ['sample'] };
  const { core, asks } = tabsHarness({ tab: 'tests', fetchImpl: async () => ({
    ...await (asks.length === 1 ? errResp(502, 'timeout') : okJson({ refreshError: 'refresh timed out',
      panels: { tests: { data: { ...data, testsSource: 'a', tests: { files: ['old'] } } } } })),
    headers: { get: (n) => (n === 'Retry-After' ? '60' : null) },
  }) });
  core.now = () => 0;
  core.last = { cut: true, panels: { tests: { data: { ...data, testsRev: 'b', tests: null } } } };
  core.askParts();
  await tick();
  assert.equal(core.waiting({ id: 'tests' }).failed, 'timeout');
  core.retryParts(60000);
  await tick();
  assert.equal(core.last.panels.tests.data.tests.files[0], 'old');
  assert.equal(core.last.panels.tests.data.refreshError, 'refresh timed out');
});

test('overlapping Tests updates keep selected rows visible and ignore the superseded reply', async () => {
  const pending = [];
  const { core, asks } = tabsHarness({ tab: 'tests', fetchImpl: () => new Promise((resolve) => pending.push(resolve)) });
  const data = { repo: 'sample', repos: ['sample'] };
  const loaded = (file) => ({ data: { ...data, tests: { files: [file] } } });
  core.last = { cut: true, run: 'r', revs: new Map([['tests', 1]]), panels: { tests: loaded('old') } };
  for (const rev of [2, 2, 3]) {
    const was = core.last;
    const tests = { data: { ...data, tests: null, testsRev: 'r' + rev } };
    core.last = { ...was, revs: new Map([['tests', rev]]), panels: { tests } };
    if (was.revs.get('tests') === rev) {
      core.keepAsked(was);
      core.askParts();
    } else core.panelUpdated('tests', was.panels.tests, was.revs.get('tests'));
    assert.equal(core.last.panels.tests.data.tests.files[0], 'old');
    assert.equal(core.waiting({ id: 'tests' }), null);
  }
  assert.deepEqual(asks, ['part?repo=sample&tab=tests', 'part?repo=sample&tab=tests']);
  pending[0](okJson({ panels: { tests: loaded('superseded') } }));
  await tick();
  assert.equal(core.last.panels.tests.data.tests.files[0], 'old');
  pending[1](okJson({ panels: { tests: loaded('new') } }));
  await tick();
  assert.equal(core.last.panels.tests.data.tests.files[0], 'new');
});

test('data.js polls keep both open lists and do not restart pending reads at the same revision', async () => {
  const repo = 'sample', repos = [repo];
  const { core, asks } = tabsHarness({ tab: 'tests', fetchImpl: () => okJson({ panels: {
    tests: { data: { repo, tests: { files: ['file'] } } },
    declined: { data: { heals: [{ repo, entries: ['entry'] }] } },
  } }) });
  core.alsoAsks = ['selfheals'];
  function poll(rev, readAt) {
    const was = core.last;
    core.last = { cut: false, revs: new Map(), panels: {
      board: { data: { repo, repos } },
      tests: { data: { repo, repos, testsRev: rev, tests: null } },
      declined: { data: { healParts: [{ repo, rev, readAt }] } },
    } };
    core.keepAsked(was);
    core.askParts();
  }
  poll('r1');
  await tick();
  const confirmed = '2026-12-17T00:00:02Z';
  for (const rev of ['r1', 'r2', 'r2']) {
    poll(rev, rev === 'r1' ? confirmed : '2026-12-17T00:00:03Z');
    assert.equal(core.last.panels.declined.data.heals[0].readAt, confirmed, 'a pending revision must not freshen the old list');
    assert.equal(core.last.panels.tests.data.tests.files[0], 'file');
    assert.equal(core.last.panels.declined.data.heals[0].entries[0], 'entry');
    assert.equal(core.waiting({ id: 'tests' }), null);
    assert.equal(core.waiting({ id: 'selfheals' }), null);
    assert.equal(asks.length, rev === 'r1' ? 2 : 4);
  }
  await tick();
});

test('a selected project summary must fetch Tests once for the Rules Spine picker', async () => {
  const { core, asks } = tabsHarness({ tab: 'rules', fetchImpl: () => okJson({ panels: {
    tests: { data: { repo: 'sample', tests: { files: [{ file: 'a.test.sh' }] } } },
  } }) });
  core.readsOf = () => ['tests'];
  core.last = { cut: true, panels: {
    tests: { data: { repo: 'sample', repos: ['sample'], testsRev: 'r1', tests: null } },
    rules: { data: { repo: 'sample', repos: ['sample'] } },
  } };
  core.askParts();
  await tick(); await tick();
  assert.deepEqual(asks, ['part?repo=sample&tab=tests']);
  core.tab = 'tests';
  core.askParts();
  await tick(); await tick();
  assert.deepEqual(asks, ['part?repo=sample&tab=tests']);
  assert.equal(core.last.panels.tests.data.tests.files[0].file, 'a.test.sh');
});

// Bug it catches (#3550 E1): real incremental panel events always carry a bumped panel rev, so panelUpdated() dropped
// loaded Self-heals, Rules others, and Card Inspector project data on every live change, flashing skeletons or errors.
test('incremental panel events with bumped rev keep unchanged scopes without re-fetch and keep active changed scopes across refresh or failure', async () => {
  let healsResp = () => okJson({ panels: { declined: { error: null, data: { heals: [{ repo: 'sample', entries: [{ id: 'h1' }] }] } } } });
  let rulesResp = () => okJson({ panels: { rules: { error: null, data: { repo: 'widgetshop', tag: 'w1' } } } });
  let overviewResp = () => okJson({ panels: { board: { error: null, data: { repo: 'widgetshop', q: 'w1' } }, rules: { error: null, data: { repo: 'widgetshop', tag: 'w1' } } } });
  const { core, asks } = tabsHarness({
    fetchImpl: (u) => (u.includes('tab=heals') ? healsResp() : u.includes('tab=rules') ? rulesResp() : overviewResp()),
  });

  // Seed initial cut snapshot with per-scope partRevs and load Self-heals.
  core.last = {
    cut: true,
    run: 'run-a',
    revs: new Map([['declined', 1], ['rules', 1], ['board', 1]]),
    partRevs: new Map([['declined', new Map([['heals', 1]])], ['rules', new Map([['sample', 1], ['widgetshop', 1]])], ['board', new Map([['sample', 1], ['widgetshop', 1]])]]),
    panels: {
      board: { error: null, data: { repo: 'sample', repos: ['sample', 'widgetshop'], others: {}, q: 's1' } },
      rules: { error: null, data: { repo: 'sample', repos: ['sample', 'widgetshop'], others: {}, tag: 's1' } },
      declined: { error: null, data: { lines: [{ id: 'l1' }], healsSummary: { active: 1, byRepo: { sample: 1 } } } },
    },
  };
  core.askParts();
  await tick(); await tick();
  assert.deepEqual(asks, ['part?repo=sample&tab=heals']);
  assert.equal(core.last.panels.declined.data.heals[0].entries[0].id, 'h1');
  assert.equal(core.waiting({ id: 'selfheals' }), null);

  // 1) Real bumped-rev declined event where only lines changed (partRevs.heals stays 1): keeps heals with zero fetch.
  asks.length = 0;
  let wasPart = core.last.panels.declined, wasRev = 1, wasPartRevs = core.last.partRevs.get('declined');
  core.last.panels.declined = { error: null, data: { lines: [{ id: 'l2' }], healsSummary: { active: 1, byRepo: { sample: 1 } } } };
  core.last.revs.set('declined', 2);
  core.last.partRevs.set('declined', new Map([['heals', 1]]));
  core.panelUpdated('declined', wasPart, wasRev, wasPartRevs);
  assert.deepEqual(asks, [], 'unchanged heals partRev must not re-fetch heals');
  assert.equal(core.last.panels.declined.data.heals[0].entries[0].id, 'h1', 'loaded heals kept on bumped declined rev');
  assert.equal(core.waiting({ id: 'selfheals' }), null, 'no loading state when heals kept');

  // 2) Real bumped-rev declined event where heals changed (partRevs.heals 1 -> 2) and GET /part fails: keeps loaded
  // heals (no loading skeleton, no error state discarding the list), then updates in place when a later fetch succeeds.
  let releaseFail;
  const failGate = new Promise((r) => { releaseFail = r; });
  healsResp = () => failGate.then(() => errResp(502, 'offline'));
  wasPart = core.last.panels.declined; wasRev = 2; wasPartRevs = core.last.partRevs.get('declined');
  core.last.panels.declined = { error: null, data: { lines: [{ id: 'l2' }], healsSummary: { active: 2, byRepo: { sample: 2 } } } };
  core.last.revs.set('declined', 3);
  core.last.partRevs.set('declined', new Map([['heals', 2]]));
  core.panelUpdated('declined', wasPart, wasRev, wasPartRevs);
  assert.deepEqual(asks, ['part?repo=sample&tab=heals'], 'changed heals partRev triggers background refresh');
  assert.equal(core.waiting({ id: 'selfheals' }), null, 'no skeleton while heals refresh is in flight');
  assert.equal(core.last.panels.declined.data.heals[0].entries[0].id, 'h1', 'previous heals stays visible while refreshing');
  releaseFail();
  await tick(); await tick();
  assert.equal(core.waiting({ id: 'selfheals' }), null, 'failed heals refresh does not discard open list to error state');
  assert.equal(core.last.panels.declined.data.heals[0].entries[0].id, 'h1');

  // Next declined event (even with same heals partRev 2) retries because heals is still stale, and updates in place.
  asks.length = 0;
  healsResp = () => okJson({ panels: { declined: { error: null, data: { heals: [{ repo: 'sample', entries: [{ id: 'h2' }] }] } } } });
  wasPart = core.last.panels.declined; wasRev = 3; wasPartRevs = core.last.partRevs.get('declined');
  core.last.panels.declined = { error: null, data: { lines: [{ id: 'l3' }], healsSummary: { active: 2, byRepo: { sample: 2 } } } };
  core.last.revs.set('declined', 4);
  core.last.partRevs.set('declined', new Map([['heals', 2]]));
  core.panelUpdated('declined', wasPart, wasRev, wasPartRevs);
  await tick(); await tick();
  assert.deepEqual(asks, ['part?repo=sample&tab=heals']);
  assert.equal(core.last.panels.declined.data.heals[0].entries[0].id, 'h2', 'heals updates in place on recovery');

  // 3) Rules tab: sample-only rules event keeps others.widgetshop with zero fetch; widgetshop change keeps it visible
  // while refreshing in background and updates in place.
  core.setTab('rules', false);
  await tick(); await tick();
  assert.equal(core.last.panels.rules.data.others.widgetshop.tag, 'w1');
  asks.length = 0;
  wasPart = core.last.panels.rules; wasRev = 1; wasPartRevs = core.last.partRevs.get('rules');
  core.last.panels.rules = { error: null, data: { repo: 'sample', repos: ['sample', 'widgetshop'], others: {}, tag: 's2' } };
  core.last.revs.set('rules', 2);
  core.last.partRevs.set('rules', new Map([['sample', 2], ['widgetshop', 1]]));
  core.panelUpdated('rules', wasPart, wasRev, wasPartRevs);
  assert.deepEqual(asks, [], 'sample-only rules change does not re-fetch widgetshop');
  assert.equal(core.last.panels.rules.data.others.widgetshop.tag, 'w1');
  assert.equal(core.waiting({ id: 'rules' }), null);

  let releaseRules;
  const rulesGate = new Promise((r) => { releaseRules = r; });
  rulesResp = () => rulesGate.then(() => okJson({ panels: { rules: { error: null, data: { repo: 'widgetshop', tag: 'w2' } } } }));
  wasPart = core.last.panels.rules; wasRev = 2; wasPartRevs = core.last.partRevs.get('rules');
  core.last.panels.rules = { error: null, data: { repo: 'sample', repos: ['sample', 'widgetshop'], others: {}, tag: 's2' } };
  core.last.revs.set('rules', 3);
  core.last.partRevs.set('rules', new Map([['sample', 2], ['widgetshop', 2]]));
  core.panelUpdated('rules', wasPart, wasRev, wasPartRevs);
  assert.deepEqual(asks, ['part?repo=widgetshop&tab=rules']);
  assert.equal(core.waiting({ id: 'rules' }), null, 'Rules tab never flashes loading skeleton while widgetshop refreshes');
  assert.equal(core.last.panels.rules.data.others.widgetshop.tag, 'w1', 'loaded widgetshop Rules kept while refreshing');
  releaseRules();
  await tick(); await tick();
  assert.equal(core.last.panels.rules.data.others.widgetshop.tag, 'w2', 'widgetshop Rules updates in place');

  // 4) Card Inspector (askProject('widgetshop')) on Overview: sample-only board event keeps widgetshop with zero fetch;
  // once loaded, projectWanted shrinks so later widgetshop board updates on another tab (or after Inspector closes)
  // drop stale widgetshop with zero background GET /part?tab=overview fetch (#3550 E2), and re-opening fetches fresh data.
  core.setTab('overview', false);
  asks.length = 0;
  assert.equal(core.askProject('widgetshop'), '');
  await tick(); await tick();
  assert.deepEqual(asks, ['part?repo=widgetshop&tab=overview']);
  assert.equal(core.last.panels.board.data.others.widgetshop.q, 'w1');

  asks.length = 0;
  wasPart = core.last.panels.board; wasRev = 1; wasPartRevs = core.last.partRevs.get('board');
  core.last.panels.board = { error: null, data: { repo: 'sample', repos: ['sample', 'widgetshop'], others: {}, q: 's2' } };
  core.last.revs.set('board', 2);
  core.last.partRevs.set('board', new Map([['sample', 2], ['widgetshop', 1]]));
  core.panelUpdated('board', wasPart, wasRev, wasPartRevs);
  assert.deepEqual(asks, [], 'sample-only board event does not re-fetch askProject(widgetshop)');
  assert.equal(core.last.panels.board.data.others.widgetshop.q, 'w1');

  // Close Inspector and move to Rules tab: a widgetshop board update drops stale widgetshop without sending tab=overview.
  core.setTab('rules', false);
  asks.length = 0;
  overviewResp = () => okJson({ panels: { board: { error: null, data: { repo: 'widgetshop', q: 'w2' } }, rules: { error: null, data: { repo: 'widgetshop', tag: 'w2' } } } });
  wasPart = core.last.panels.board; wasRev = 2; wasPartRevs = core.last.partRevs.get('board');
  core.last.panels.board = { error: null, data: { repo: 'sample', repos: ['sample', 'widgetshop'], others: {}, q: 's2' } };
  core.last.revs.set('board', 3);
  core.last.partRevs.set('board', new Map([['sample', 2], ['widgetshop', 2]]));
  core.panelUpdated('board', wasPart, wasRev, wasPartRevs);
  assert.deepEqual(asks, [], 'projectWanted shrank after load: later board event sends no background tab=overview fetch');
  assert.equal('widgetshop' in core.last.panels.board.data.others, false, 'stale widgetshop board copy is dropped');

  // If Inspector opens on widgetshop again, askProject fetches the fresh rev-2 overview data and shrinks again.
  core.setTab('overview', false);
  asks.length = 0;
  assert.equal(core.askProject('widgetshop'), '');
  await tick(); await tick();
  assert.deepEqual(asks, ['part?repo=widgetshop&tab=overview']);
  assert.equal(core.last.panels.board.data.others.widgetshop.q, 'w2');

  // Same check for Plan tab's askRules('widgetshop'): once loaded, a widgetshop rules update does not trigger an
  // unsolicited background fetch when Plan is no longer viewing widgetshop.
  core.setTab('plan', false);
  delete core.last.panels.rules.data.others.widgetshop;
  asks.length = 0;
  rulesResp = () => okJson({ panels: { rules: { error: null, data: { repo: 'widgetshop', tag: 'p1' } } } });
  assert.equal(core.askRules('widgetshop', true), '');
  await tick(); await tick();
  assert.deepEqual(asks, ['part?repo=widgetshop&tab=rules']);
  assert.equal(core.last.panels.rules.data.others.widgetshop.tag, 'p1');
  asks.length = 0;
  wasPart = core.last.panels.rules; wasRev = 3; wasPartRevs = core.last.partRevs.get('rules');
  core.last.panels.rules = { error: null, data: { repo: 'sample', repos: ['sample', 'widgetshop'], others: {}, tag: 's3' } };
  core.last.revs.set('rules', 4);
  core.last.partRevs.set('rules', new Map([['sample', 2], ['widgetshop', 3]]));
  core.panelUpdated('rules', wasPart, wasRev, wasPartRevs);
  assert.deepEqual(asks, [], 'Plan tab askRules does not keep fetching changed rules in background');
  assert.equal('widgetshop' in core.last.panels.rules.data.others, false, 'stale widgetshop rules copy is dropped on Plan');
});

// Bug it catches (#3550 E1): stale carried-forward details must be pruned when leaving a tab or switching to that
// project (never showing stale data as the active project or stale heals count on Overview), while server restarts keep
// open Self-heals visible and cancel stale old-run fetches.
test('pruneStale drops unused or newly-active stale details and server restart refreshes without discarding open Self-heals', async () => {
  let healsResp = () => errResp(502, 'offline');
  let rulesResp = () => errResp(502, 'offline');
  const { core, asks } = tabsHarness({
    fetchImpl: (u) => (u.includes('tab=heals') ? healsResp() : rulesResp()),
  });
  core.last = {
    cut: true,
    run: 'run-a',
    revs: new Map([['declined', 1], ['rules', 1], ['board', 1]]),
    partRevs: new Map([['declined', new Map([['heals', 1]])], ['rules', new Map([['sample', 1], ['widgetshop', 1]])], ['board', new Map([['sample', 1], ['widgetshop', 1]])]]),
    panels: {
      board: { error: null, data: { repo: 'sample', repos: ['sample', 'widgetshop'], others: {} } },
      rules: { error: null, data: { repo: 'sample', repos: ['sample', 'widgetshop'], others: { widgetshop: { repo: 'widgetshop', tag: 'stale-w1' } } } },
      declined: { error: null, data: { lines: [], heals: [{ repo: 'sample', entries: [{ id: 'old-h1' }] }], healsSummary: { active: 1, byRepo: { sample: 1 } } } },
    },
  };

  // On Self-heals, heals rev bumps 1 -> 2 and fetch fails: heals stays visible as stale while on Self-heals.
  let wasPart = core.last.panels.declined, wasPartRevs = core.last.partRevs.get('declined');
  core.last.panels.declined = { error: null, data: { lines: [], healsSummary: { active: 4, byRepo: { sample: 4 } } } };
  core.last.revs.set('declined', 2);
  core.last.partRevs.set('declined', new Map([['heals', 2]]));
  core.panelUpdated('declined', wasPart, 1, wasPartRevs);
  await tick(); await tick();
  assert.equal(core.waiting({ id: 'selfheals' }), null);
  assert.equal(core.last.panels.declined.data.heals[0].entries[0].id, 'old-h1');

  // Switching to Overview prunes stale heals so Overview immediately reads fresh healsSummary (4).
  core.setTab('overview', false);
  assert.equal('heals' in core.last.panels.declined.data, false, 'leaving Self-heals prunes stale heals');
  assert.equal(core.healsSummaryCount(core.last.panels.declined.data), 4);

  // On Rules, widgetshop rev bumps 1 -> 2 and fetch fails: stale widgetshop stays visible on Rules...
  core.setTab('rules', false);
  wasPart = core.last.panels.rules; wasPartRevs = core.last.partRevs.get('rules');
  core.last.panels.rules = { error: null, data: { repo: 'sample', repos: ['sample', 'widgetshop'], others: {} } };
  core.last.revs.set('rules', 2);
  core.last.partRevs.set('rules', new Map([['sample', 1], ['widgetshop', 2]]));
  core.panelUpdated('rules', wasPart, 1, wasPartRevs);
  await tick(); await tick();
  assert.equal(core.last.panels.rules.data.others.widgetshop.tag, 'stale-w1');

  // ...but switching the active project to widgetshop prunes stale widgetshop so it is never rendered as active.
  core.feedAsk();
  core.setProject('widgetshop');
  assert.equal('widgetshop' in core.last.panels.rules.data.others, false, 'switching to widgetshop prunes stale widgetshop');

  // Server restart (run-a -> run-b, same numeric rev 1) on Self-heals cancels an in-flight run-a fetch, keeps open
  // heals visible, and refreshes cleanly from run-b.
  core.setTab('selfheals', false);
  core.last.panels.declined = { error: null, data: { lines: [], heals: [{ repo: 'sample', entries: [{ id: 'run-a-h1' }] }], healsSummary: { active: 1, byRepo: { sample: 1 } } } };
  let releaseOld;
  const oldGate = new Promise((r) => { releaseOld = r; });
  let calls = 0;
  healsResp = () => {
    calls += 1;
    return calls === 1
      ? oldGate.then(() => okJson({ panels: { declined: { error: null, data: { heals: [{ repo: 'sample', entries: [{ id: 'late-run-a' }] }] } } } }))
      : okJson({ panels: { declined: { error: null, data: { heals: [{ repo: 'sample', entries: [{ id: 'run-b-h1' }] }] } } } });
  };
  wasPart = core.last.panels.declined; wasPartRevs = core.last.partRevs.get('declined');
  core.last.panels.declined = { error: null, data: { lines: [], healsSummary: { active: 1, byRepo: { sample: 1 } } } };
  core.last.revs.set('declined', 3);
  core.last.partRevs.set('declined', new Map([['heals', 3]]));
  core.panelUpdated('declined', wasPart, 2, wasPartRevs);  // starts slow run-a fetch (call 1)

  asks.length = 0;
  const was = core.last;
  core.last = {
    cut: true,
    run: 'run-b',
    revs: new Map([['declined', 1], ['rules', 1], ['board', 1]]),
    partRevs: new Map([['declined', new Map([['heals', 1]])]]),
    panels: {
      board: { error: null, data: { repo: 'sample', repos: ['sample', 'widgetshop'], others: {} } },
      rules: { error: null, data: { repo: 'sample', repos: ['sample', 'widgetshop'], others: {} } },
      declined: { error: null, data: { lines: [], healsSummary: { active: 1, byRepo: { sample: 1 } } } },
    },
  };
  core.keepAsked(was);
  core.askParts();
  assert.equal(core.waiting({ id: 'selfheals' }), null, 'server restart keeps open Self-heals visible while re-fetching');
  assert.equal(core.last.panels.declined.data.heals[0].entries[0].id, 'run-a-h1');
  await tick(); await tick();
  assert.equal(core.last.panels.declined.data.heals[0].entries[0].id, 'run-b-h1', 'restart loads run-b heals');
  releaseOld();
  await tick(); await tick();
  assert.equal(core.last.panels.declined.data.heals[0].entries[0].id, 'run-b-h1', 'late run-a reply ignored after restart');
});
