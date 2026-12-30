// SPDX-License-Identifier: Apache-2.0
// The live feed's draws (parts/app-feed.js) on Control Tower v2's page: a panel is drawn again only when what it
// shows changed, a read error keeps what a panel read last, and a typed draft holds a newer copy of the page.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { $, panel, expand, full, clone, cases, seen, newCopy, settle, frames, advance, tick, T0 } from './dashboard-view.helpers.mjs';
import { v2, live, snap, two, showAt, shown, coreOf, resizeTo } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// The page with the feed open and its first snapshot drawn; es sends the test's events.
function fed(o = {}, first = full()) {
  const w = live({ query: '?tab=overview', ...o }, first);
  frames(w);
  return { w, es: w.sources[0] };
}
const renders = (w, id) => Number(panel(w, id).dataset.renders || 0);
const failedPart = { error: 'read failed: boom', data: null };
const panelEvent = (id, part) => ({ id, part, updatedAt: full().updatedAt });

// Bug it catches: the reload guard trimmed every field, so a new password of 8 spaces (one the server takes) was never
// marked typed, and a newer copy of the page reloaded it away.
test('a password field of only spaces holds the reload to a newer copy of the page', async () => {
  const { w } = fed();
  await settle();  // the snapshot's GET part reads end: a request in flight holds the reload too (busy())
  const pw = w.document.createElement('input');
  pw.type = 'password'; pw.setAttribute('aria-label', 'New password');
  w.document.body.append(pw);
  pw.value = '        ';
  pw.dispatchEvent(new w.Event('input', { bubbles: true }));
  newCopy(w);
  assert.equal(w.navigations, 0, 'input "8 spaces" in a password field, then a new copy: the page does not reload');
  assert.equal($(w, '#new-view').hidden, false, 'the head says a new version waits');
});

// Bug it catches: busy() counted each [data-armed], so an armed Undo left in a collapsed panel (the Rules note's, which
// its fold keeps: panels/rules.js) held a newer copy of the page for a button that no click can reach.
test('an armed button in a collapsed panel does not hold the reload to a newer copy of the page', async () => {
  const { w } = fed();
  await settle();  // the snapshot's GET part reads end: a request in flight holds the reload too (busy())
  const p = panel(w, 'belt'), b = w.document.createElement('button');
  b.dataset.armed = 'undo:[]';
  p.querySelector('.panel-body').append(b);
  p.querySelector('.tool.collapse').click();
  assert.equal(p.dataset.collapsed, 'true', 'the panel is collapsed');
  newCopy(w);
  assert.equal(w.navigations, 1, 'an armed button only in a collapsed panel, then a new copy: the page reloads');
});

// Bug it catches: a panel kept through a read error returned before retitle(), so a new Time left its rows' tooltips
// in the old clock form.
test('a panel kept through a read error takes a new Time into its time tooltips', () => {
  const { w, es } = fed();
  const times = () => Array.from(panel(w, 'belt').querySelectorAll('time[data-since]'));
  assert.ok(times().length > 0, 'Belt draws a time with a tooltip');
  es.emit('panel', panelEvent('belt', failedPart));
  frames(w);
  assert.ok(panel(w, 'belt').querySelector('.panel-note'), 'Belt keeps its rows under a note');
  const before = times().map((t) => t.dataset.form);
  $(w, '#customize-open').click();
  $(w, '#customize input[name="choice-time"][value="24-hour"]').click();
  assert.equal(w.document.getElementById('clock').textContent, '12:00:00 EST', 'the page is in 24-hour Time');
  const after = times().map((t) => t.dataset.form);
  assert.ok(after.every((f, i) => f !== before[i]), `Time 12-hour -> 24-hour: each kept tooltip is in the new form (${before} -> ${after})`);
});

// Bug it catches: only a panel in state ready kept its view through a read error, so an empty panel (Self-heals' sort
// line over empty lists) lost what it showed until the next good read.
test('an empty panel keeps what it shows through a read error, under a note', () => {
  const d = full(), id = 'landed';
  d.panels.landed.data.cards = [];
  const { w, es } = fed({ query: '?tab=overview&view=landed' }, d);
  expand(w, id);
  assert.equal(panel(w, id).dataset.state, 'empty', 'Landed with no card is in state empty');
  const shown = panel(w, id).querySelector('.panel-body').textContent;
  es.emit('panel', panelEvent(id, failedPart));
  frames(w);
  assert.equal(panel(w, id).dataset.state, 'empty', `${id} after a read error: it stays in state empty`);
  assert.ok(panel(w, id).querySelector('.panel-note'), `${id} after a read error: a note says it shows what it read last`);
  assert.ok(panel(w, id).querySelector('.panel-body').textContent.includes(shown), `${id} after a read error: what it showed stays`);
});

// Bug it catches: each snapshot and each return of the page wrote aria-busy="false" again, a style pass for nothing.
test('a snapshot equal to the last, or the page shown again, writes no aria-busy', () => {
  const { w, es } = fed();
  const grid = w.document.getElementById('grid'), own = grid.setAttribute.bind(grid), wrote = [];
  grid.setAttribute = (k, v) => { wrote.push(k); own(k, v); };
  es.emit('snapshot', full());
  frames(w);
  seen(w, false); seen(w, true);
  frames(w);
  assert.equal(grid.getAttribute('aria-busy'), 'false');
  assert.deepEqual(wrote.filter((k) => k === 'aria-busy'), [], 'the same snapshot again, then hidden and shown: aria-busy is not written');
});

// Bug it catches: opening a collapsed panel that holds a read error cleared its fault before its new state was set,
// so Health drew once without its restart row and once more to put it back.
test('opening a collapsed panel with a read error draws Health no more times', () => {
  // Reduced motion: collapsing Landed hides its body at once before the first snapshot, keeping it collapsed on its view.
  const w = v2({ pair: ['landed', 'belt'], open: ['landed'], query: '?tab=overview&view=landed', feed: true, reducedMotion: true }), es = w.sources[0];
  panel(w, 'landed').querySelector('.tool.collapse').click();
  es.readyState = 1; es.emit('open'); snap(w, full()); frames(w);
  assert.equal(panel(w, 'landed').dataset.collapsed, 'true', 'Landed is collapsed on its view');
  es.emit('panel', panelEvent('landed', failedPart));
  frames(w);
  const h0 = renders(w, 'health');
  expand(w, 'landed');
  frames(w);
  assert.equal(panel(w, 'landed').dataset.state, 'error');
  assert.equal(renders(w, 'health'), h0, 'Landed opened with the same error: Health is not drawn again');
  assert.equal(coreOf(w).panels.get('health').dirty, false, 'Landed opened with the same error: Health is not marked dirty');
});

// Bug it catches: the draw key held the count of snapshots, so the feed reconnected to the same server (same run, same
// revs) drew every panel again, and a focused Restart in a panel's error note lost its focus. A server started again
// (another run) counts its revs from 1, so its equal revs still draw the panels.
test('a reconnect to the same server run draws no panel again; another run does', () => {
  const snap = (run) => { const d = full(); return { ...d, revs: Object.fromEntries(Object.keys(d.panels).map((k) => [k, 3])), revsRun: run }; };
  const { w, es } = fed({}, snap('run-a'));
  const b0 = renders(w, 'belt');
  es.emit('snapshot', snap('run-a'));
  frames(w);
  assert.equal(renders(w, 'belt'), b0, 'snapshot of run-a again, revs 3: Belt is not drawn again');
  es.emit('snapshot', snap('run-b'));
  frames(w);
  assert.equal(renders(w, 'belt'), b0 + 1, 'snapshot of run-b, revs 3: Belt is drawn again');
});

// Bug it catches: a feed that closed drew Health again from the same failed read (feedChanged), which put in a new
// Restart button, so the one the keyboard was on lost its focus before the same server's snapshot came.
test('a lost feed leaves Health\'s Restart in its read error, with its focus', () => {
  const { w, es } = fed();
  es.emit('panel', panelEvent('health', failedPart));
  frames(w);
  const restart = panel(w, 'health').querySelector('[data-act="restart"]');
  assert.ok(restart, `Health with a failed read shows Restart: ${panel(w, 'health').textContent.slice(0, 300)}`);
  restart.focus();
  const h0 = renders(w, 'health');
  es.readyState = 0; es.emit('error');
  frames(w);
  assert.equal(renders(w, 'health'), h0, 'feed error, Health part failed: Health is not drawn again');
  assert.equal(w.document.activeElement, restart, 'feed error, Health part failed: the focused Restart keeps the focus');
});

// Bug it catches: a Rules part that renamed a model drew only the panels drawn from Rules, so Belt kept the old name.
test('a Rules event that renames a model draws Belt with the new name', () => {
  const { w, es } = fed();
  const belt = () => panel(w, 'belt').textContent;
  assert.ok(belt().includes('gpt-x'), 'Belt names the model gpt-x');
  const rules = clone(full().panels.rules);
  rules.data.prices = { ...(rules.data.prices || {}), overrides: { 'gpt-x': { name: 'Renamed GPT' } }, names: {} };
  es.emit('panel', panelEvent('rules', rules));
  frames(w);
  assert.ok(belt().includes('Renamed GPT'), 'a Rules event names gpt-x "Renamed GPT": Belt shows the new name');
});

// Helpers for scoped incremental SSE panel tests (#3550).
const HOUR = 3600000;
const healEntry = (repo, id, finding) => ({ repo, id, area: 'area:board', effect: 'self-heals', heal: 'wait', why: 'w', time: new Date(T0 - HOUR).toISOString(), finding });
const healList = (repo, entries) => ({ repo, repoUrl: `https://github.com/example/${repo}`, sorted: null, days: 30, areas: [], dropped: [], entries, docs: { areas: [], entries: [] } });
const scopedSnap = (repo, run, revs, opts = {}) => {
  const d = two();
  const qSample = opts.qSample || [{ issue: 101, title: 'Sample queued item', labels: [] }];
  const qWidget = opts.qWidget || [{ issue: 202, title: 'Widgetshop queued item', labels: [] }];
  const pSample = { overrides: { 'gpt-x': { name: opts.sampleModel || 'Sample GPT' } }, names: {} };
  const pWidget = { overrides: { 'gpt-x': { name: opts.widgetModel || 'Widget GPT' } }, names: {} };
  d.panels.board.data = { ...d.panels.board.data, repo, repos: ['sample', 'widgetshop'], others: {}, queue: repo === 'widgetshop' ? qWidget : qSample };
  d.panels.rules.data = { ...d.panels.rules.data, repo, repos: ['sample', 'widgetshop'], others: {}, prices: repo === 'widgetshop' ? pWidget : pSample, modelNames: { sample: pSample, widgetshop: pWidget } };
  delete d.panels.declined.data.heals;
  d.panels.declined.data.healsSummary = opts.healsSummary || { active: 2, byRepo: { sample: 1, widgetshop: 1 } };
  const basePartRevs = {
    declined: { heals: 1 },
    board: { sample: 1, widgetshop: 1 },
    rules: { sample: 1, widgetshop: 1 },
    tests: { sample: 1, widgetshop: 1 },
    bench: { sample: 1, widgetshop: 1 },
  };
  const partRevs = Object.fromEntries(Object.entries(basePartRevs).map(([k, v]) => [k, { ...v, ...(opts.partRevs && opts.partRevs[k]) }]));
  return { ...d, revsRun: run, revs: { ...Object.fromEntries(Object.keys(d.panels).map((k) => [k, 1])), ...revs }, partRevs };
};

// Bug it catches (#3550): refollow() only reopened disconnected feeds (readyState 0), so a healthy project switch kept
// receiving the old project's scoped panel events, and drawnFrom() could leave a switched panel stuck on a skeleton
// when the new subscription's snapshot carried the same rev and run; background updates also risked leaving stale cache.
test('healthy project switch resubscribes the WebSocket, avoids showing old project data, and invalidates stale background cache', async () => {
  const first = scopedSnap('sample', 'run-a', { board: 1, rules: 1 });
  const w = live({ query: '?tab=overview&view=board&project=sample&repo=sample' }, first);
  let resolvePart;
  const partWait = new Promise((r) => { resolvePart = r; });
  const fetch0 = w.fetch;
  w.fetch = (url, opt) => (/^part\?/.test(url) ? partWait.then(() => fetch0(url, opt)) : fetch0(url, opt));
  w.partBody = (url) => (url === 'part?repo=sample&tab=overview'
    ? { panels: { board: { error: null, data: scopedSnap('sample', 'run-a', {}, { qSample: [{ issue: 109, title: 'Fresh rev-2 sample', labels: [] }] }).panels.board.data },
      rules: { error: null, data: scopedSnap('sample', 'run-a', {}).panels.rules.data } } }
    : null);
  frames(w);
  assert.ok(panel(w, 'board').textContent.includes('Sample queued item'), 'starts on sample');
  const es0 = w.sources[0];
  assert.equal(es0.url, 'wss://dash.test/ws/feed?repo=sample');

  // Switch project while feed is healthy (readyState 1): old feed closes, new feed subscribes to widgetshop.
  showAt(w, 'widgetshop');
  assert.equal(es0.readyState, 2, 'healthy old feed closed on project switch');
  assert.equal(w.sources.length, 2, 'one new feed opened for widgetshop');
  assert.equal(w.sources[1].url, 'wss://dash.test/ws/feed?repo=widgetshop');
  assert.ok(!panel(w, 'board').textContent.includes('Sample queued item'), 'never renders sample data under widgetshop');
  assert.equal(panel(w, 'board').dataset.state, 'loading', 'shows loading while widgetshop data has not arrived');

  // A late event on the closed old feed is ignored.
  es0.emit('panel', { id: 'board', rev: 9, partRevs: { sample: 2, widgetshop: 1 }, part: first.panels.board, updatedAt: first.updatedAt });
  frames(w);
  assert.equal(panel(w, 'board').dataset.state, 'loading', 'closed feed event does not overwrite switched project');

  // New feed snapshot at the SAME rev and run delivers widgetshop and leaves loading cleanly (and keeps sample cached).
  const es1 = w.sources[1];
  es1.readyState = 1; es1.emit('open');
  es1.emit('snapshot', scopedSnap('widgetshop', 'run-a', { board: 1, rules: 1 }));
  frames(w);
  assert.equal(panel(w, 'board').dataset.state, 'ready', 'same-rev snapshot on new project exits loading');
  assert.ok(panel(w, 'board').textContent.includes('Widgetshop queued item'), 'renders widgetshop data');

  // Background update bumps board rev 1 -> 2 and both repos' partRevs (scoped to widgetshop): widgetshop updates, stale rev-1 sample cache drops.
  const b2 = scopedSnap('widgetshop', 'run-a', { board: 2 }, { qWidget: [{ issue: 205, title: 'Widgetshop rev-2 item', labels: [] }] }).panels.board;
  es1.emit('panel', { id: 'board', rev: 2, partRevs: { sample: 2, widgetshop: 2 }, part: b2, updatedAt: first.updatedAt });
  frames(w);
  assert.ok(panel(w, 'board').textContent.includes('Widgetshop rev-2 item'), 'scoped panel event updates active project');
  assert.ok(!panel(w, 'board').textContent.includes('Sample queued item'), 'never renders sample data');

  // Switching back to sample must not render stale rev-1 sample data; it fetches fresh rev-2 sample.
  resolvePart();
  showAt(w, 'sample');
  assert.equal(w.sources[2].url, 'wss://dash.test/ws/feed?repo=sample');
  assert.ok(!panel(w, 'board').textContent.includes('Sample queued item'), 'stale rev-1 sample cache was invalidated');
  await settle(); await settle();
  frames(w);
  assert.ok(panel(w, 'board').textContent.includes('Fresh rev-2 sample'), 'switching back renders fresh rev-2 sample');
});

// Bug it catches (#3550): a project switch while disconnected could keep the old feed address or show the old project's data.
test('disconnected project switch resubscribes the WebSocket to the new project and never renders the old project', async () => {
  const first = scopedSnap('sample', 'run-a', { board: 1, rules: 1 });
  const w = live({ query: '?tab=overview&view=board&project=sample&repo=sample' }, first);
  frames(w);
  const es0 = w.sources[0];
  es0.readyState = 0; es0.emit('error');
  showAt(w, 'widgetshop');
  assert.equal(es0.readyState, 2, 'disconnected old feed closed on switch');
  assert.equal(w.sources[1].url, 'wss://dash.test/ws/feed?repo=widgetshop');
  await settle(); await settle();  // GET /part fails (502, offline)
  assert.ok(!panel(w, 'board').textContent.includes('Sample queued item'), 'never renders sample data while disconnected');
  assert.equal(panel(w, 'board').dataset.state, 'error', 'shows error state when offline /part fails');

  // Feed reconnects for widgetshop and clears the offline error cleanly.
  const es1 = w.sources[1];
  es1.readyState = 1; es1.emit('open');
  es1.emit('snapshot', scopedSnap('widgetshop', 'run-a', { board: 1, rules: 1 }));
  frames(w);
  assert.equal(panel(w, 'board').dataset.state, 'ready');
  assert.ok(panel(w, 'board').textContent.includes('Widgetshop queued item'));
});

test('Self-heals explains a cold read and replaces dated rows on the completion event', async () => {
  const w = v2({ query: '?tab=selfheals&view=entries&project=sample&repo=sample', feed: true });
  const first = scopedSnap('sample', 'run-a', { declined: 1 });
  const base = w.fetch;
  let rev = 1;
  w.fetch = (url, opt) => {
    if (url !== 'part?repo=sample&tab=heals') return base(url, opt);
    const row = healList('sample', [healEntry('sample', 's1', `[P2] src/a.js:10 finding v${rev}`)]);
    row.readAt = new Date(T0 - HOUR).toISOString();
    const data = rev < 4 ? { heals: [healList('widgetshop', [])], healsMissing: [
      { repo: 'sample', error: rev === 3 ? 'sample offline' : null },
    ] } : { heals: [row] };
    return Promise.resolve({ ok: true, status: rev === 1 ? 202 : 200, headers: { get: (n) => (n === 'Retry-After' && rev < 5 ? '60' : null) },
      json: async () => ({ panels: { declined: { data } } }) });
  };
  const feed = w.sources[0];
  feed.readyState = 1;
  feed.emit('open');
  snap(w, first);
  await settle();
  frames(w);
  const page = panel(w, 'selfheals');
  assert.match(page.textContent, /Reading the self-heals list/);
  for (rev of [2, 3, 4, 5]) {
    feed.emit('panel', { id: 'declined', rev, partRevs: { heals: rev }, part: first.panels.declined, updatedAt: first.updatedAt });
    await settle(); await settle();
    frames(w);
    if (rev === 2) {
      assert.match(page.textContent, /Reading the self-heals list/);
      continue;
    }
    if (rev === 3) {
      assert.match(page.textContent, /could not read the self-heals list/i);
      assert.doesNotMatch(page.textContent, /Self-heals list is empty/);
      continue;
    }
    assert.ok(page.textContent.includes(`finding v${rev}`), page.textContent.slice(0, 250));
    assert.equal(page.textContent.includes('read ' + w.DASH_APP.stamp(T0 - HOUR)), rev === 4);
    assert.doesNotMatch(page.textContent, /Reading the self-heals list/);
  }
});

// Bug it catches (#4586): Self-heals uses the same answer code and must show the stale-data line and retry in 5s.
test('Self-heals shows built time for a kept older answer, retries in 5s, and clears the line with new data', async () => {
  const w = v2({ query: '?tab=selfheals&view=entries&project=sample&repo=sample', feed: true });
  const first = scopedSnap('sample', 'run-a', { declined: 1 });
  const base = w.fetch;
  const builtMs = T0 - 2 * HOUR;
  let stale = true, asks = 0;
  w.fetch = (url, opt) => {
    if (url !== 'part?repo=sample&tab=heals') return base(url, opt);
    asks += 1;
    const row = healList('sample', [healEntry('sample', 's1', stale ? '[P2] src/a.js:10 stale row' : '[P2] src/a.js:10 fresh row')]);
    const hdrs = stale ? { 'Retry-After': '5', 'X-Built-At': String(Math.floor(builtMs / 1000)) } : {};
    return Promise.resolve({ ok: true, status: 200, headers: { get: (n) => hdrs[n] ?? null },
      json: async () => ({ panels: { declined: { data: { heals: [row] } } } }) });
  };
  const feed = w.sources[0];
  feed.readyState = 1;
  feed.emit('open');
  snap(w, first);
  await settle();
  frames(w);
  const page = panel(w, 'selfheals');
  const want = `Data from ${w.DASH_APP.stamp(builtMs)}. The Board reads the new data now.`;
  assert.ok(page.textContent.includes(want), page.textContent.slice(0, 250));
  assert.equal(asks, 1);
  stale = false;
  tick(w, 5000);
  await settle(); await settle();
  frames(w);
  assert.equal(asks, 2);
  assert.ok(page.textContent.includes('fresh row'));
  assert.ok(!page.textContent.includes('The Board reads the new data now.'));
});

// Bug it catches (#3550): applyPanel() replaced declined wholesale without preserving loaded heals on matching heals
// partRev (even when declined's own panel rev bumped) or re-fetching on changed heals partRev, so trimmed declined
// events wiped open Self-heals details or hung on a skeleton.
test('open Self-heals details survive bumped-rev declined events with unchanged heals partRev and re-fetch on heals partRev change', async () => {
  const first = scopedSnap('sample', 'run-a', { declined: 2 }, { partRevs: { declined: { heals: 2 } } });
  const healsV2 = [
    healList('sample', [healEntry('sample', 's1', '[P2] src/a.js:10 alpha detail v2')]),
    healList('widgetshop', [healEntry('widgetshop', 'w1', '[P2] src/b.js:20 beta detail v2')]),
  ];
  const healsV3 = [
    healList('sample', [healEntry('sample', 's1', '[P2] src/a.js:10 alpha detail v3')]),
    healList('widgetshop', [healEntry('widgetshop', 'w1', '[P2] src/b.js:20 beta detail v3')]),
  ];
  let currentHeals = healsV2;
  const w = v2({ query: '?tab=selfheals&view=entries&project=sample&repo=sample', feed: true });
  w.partBody = (url) => (url.includes('tab=heals') ? { panels: { declined: { error: null, data: { heals: currentHeals } } } } : null);
  w.sources[0].readyState = 1; w.sources[0].emit('open'); snap(w, first);
  await settle(); await settle();
  frames(w);
  assert.deepEqual((w.partAsks || []).filter((u) => u.includes('tab=heals')), ['part?repo=sample&tab=heals']);
  w.document.querySelector('.sh-entries .sh-row .sh-open').click();
  assert.ok(w.document.querySelector('.sh-detail').textContent.includes('alpha detail v2'), 'Self-heals detail is open');

  // Real bumped-rev trimmed declined event (rev 2 -> 3, e.g. lines changed) with UNCHANGED partRevs.heals (2) preserves
  // loaded heals and open detail with zero re-fetch.
  w.partAsks = [];
  const trimmedV3SameHeals = scopedSnap('sample', 'run-a', { declined: 3 }).panels.declined;
  const confirmed = new Date(T0 - HOUR).toISOString();
  trimmedV3SameHeals.data.healParts = [
    { repo: 'widgetshop', rev: 'w2', readAt: first.updatedAt },
    { repo: 'sample', rev: 's2', readAt: confirmed },
  ];
  w.sources[0].emit('panel', { id: 'declined', rev: 3, partRevs: { heals: 2 }, part: trimmedV3SameHeals, updatedAt: first.updatedAt });
  await settle();
  frames(w);
  assert.deepEqual((w.partAsks || []).filter((u) => u.includes('tab=heals')), [], 'bumped declined rev with unchanged heals partRev does not re-fetch heals');
  assert.equal(w.document.querySelector('.sh-read time').dateTime, confirmed, 'an unchanged list must not keep aging after confirmation');
  assert.ok(w.document.querySelector('.sh-detail').textContent.includes('alpha detail v2'), 'open detail stays intact');

  // Real bumped-rev trimmed declined event (rev 3 -> 4) with BUMPED partRevs.heals (2 -> 3) invalidates and cleanly
  // re-fetches heals, keeping and updating the open detail.
  currentHeals = healsV3;
  const trimmedV4 = scopedSnap('sample', 'run-a', { declined: 4 }, { healsSummary: { active: 2, byRepo: { sample: 1, widgetshop: 1 } } }).panels.declined;
  w.sources[0].emit('panel', { id: 'declined', rev: 4, partRevs: { heals: 3 }, part: trimmedV4, updatedAt: first.updatedAt });
  await settle(); await settle();
  frames(w);
  assert.deepEqual((w.partAsks || []).filter((u) => u.includes('tab=heals')), ['part?repo=sample&tab=heals'], 'bumped heals partRev re-fetches heals');
  assert.ok(w.document.querySelector('.sh-detail').textContent.includes('alpha detail v3'), 'open detail updates to heals rev 3');

  // On Overview, a trimmed declined rev-5 event updates the Self-heals nav badge from healsSummary with zero heals fetch.
  // #nav-live keeps project=sample via addressOf(), so the badge counts byRepo.sample (3) rather than all projects (5).
  w.document.getElementById('nav-live').click();
  w.partAsks = [];
  const trimmedV5 = scopedSnap('sample', 'run-a', { declined: 5 }, { healsSummary: { active: 5, byRepo: { sample: 3, widgetshop: 2 } } }).panels.declined;
  w.sources[0].emit('panel', { id: 'declined', rev: 5, partRevs: { heals: 4 }, part: trimmedV5, updatedAt: first.updatedAt });
  await settle();
  frames(w);
  assert.deepEqual((w.partAsks || []).filter((u) => u.includes('tab=heals')), [], 'Overview updates badge without fetching heals');
  assert.equal(w.document.querySelector('#nav-selfheals .nav-badge').textContent, '3', 'Overview badge counts sample while Show is sample');
});

// Bug it catches (#3550): scoped incremental Rules events lost cross-project model names on Belt, or dropped loaded
// multi-project Rules details when another project bumped Rules rev, or failed to invalidate/re-fetch when that project's partRev changed.
test('scoped Rules panel events update cross-project Belt model names and keep or re-fetch Rules details by partRevs', async () => {
  const first = scopedSnap('sample', 'run-a', { rules: 1 });
  first.panels.belt.data.cards[0].repo = 'widgetshop';
  const w = live({ query: '?tab=overview' }, first);
  let widgetRules = { ...scopedSnap('widgetshop', 'run-a', {}).panels.rules.data, repo: 'widgetshop', customTag: 'v2' };
  w.partBody = (url) => (url === 'part?repo=widgetshop&tab=rules' ? { panels: { rules: { error: null, data: widgetRules } } } : null);
  frames(w);
  assert.ok(panel(w, 'belt').textContent.includes('Widget GPT'), 'Belt uses widgetshop modelNames from initial snapshot');

  // Scoped Rules panel event (others: {}) renames widgetshop's model via modelNames: Belt redraws with zero Rules fetch.
  w.partAsks = [];
  const r2 = scopedSnap('sample', 'run-a', { rules: 2 }, { widgetModel: 'Widget Pro' }).panels.rules;
  w.sources[0].emit('panel', { id: 'rules', rev: 2, partRevs: { sample: 1, widgetshop: 2 }, part: r2, updatedAt: first.updatedAt });
  await settle();
  frames(w);
  assert.ok(panel(w, 'belt').textContent.includes('Widget Pro'), 'Belt updates widgetshop model name from scoped Rules event');
  assert.deepEqual((w.partAsks || []).filter((u) => u.includes('tab=rules')), [], 'Overview needs no tab=rules fetch');

  // Open Rules tab to load widgetshop multi-project Rules details into rules.data.others.widgetshop.
  shown(w, 'rules');
  await settle(); await settle();
  assert.deepEqual((w.partAsks || []).filter((u) => u.includes('tab=rules')), ['part?repo=widgetshop&tab=rules']);
  assert.equal(coreOf(w).last.panels.rules.data.others.widgetshop.customTag, 'v2');

  // Real bumped-rev scoped Rules event (rev 2 -> 3) where only sample changed (partRevs.widgetshop stays 2) preserves
  // loaded others.widgetshop with zero re-fetch.
  w.partAsks = [];
  const r3 = scopedSnap('sample', 'run-a', { rules: 3 }, { sampleModel: 'Sample Pro', widgetModel: 'Widget Pro' }).panels.rules;
  w.sources[0].emit('panel', { id: 'rules', rev: 3, partRevs: { sample: 2, widgetshop: 2 }, part: r3, updatedAt: first.updatedAt });
  await settle();
  assert.deepEqual((w.partAsks || []).filter((u) => u.includes('tab=rules')), [], 'sample-only Rules event preserves loaded others.widgetshop');
  assert.equal(coreOf(w).last.panels.rules.data.others.widgetshop.customTag, 'v2');

  // Bumped widgetshop partRev invalidates any in-flight older Rules fetch and re-fetches others.widgetshop cleanly.
  let releaseStale;
  const staleGate = new Promise((r) => { releaseStale = r; });
  const baseFetch = w.fetch;
  let rulesCalls = 0;
  w.fetch = (url, opt) => {
    if (url === 'part?repo=widgetshop&tab=rules') {
      rulesCalls += 1;
      if (rulesCalls === 1) return staleGate.then(() => ({ ok: true, status: 200, json: () => Promise.resolve({ panels: { rules: { error: null, data: { ...widgetRules, customTag: 'stale-v3' } } } }) }));
    }
    return baseFetch(url, opt);
  };
  const r4 = scopedSnap('sample', 'run-a', { rules: 4 }, { sampleModel: 'Sample Pro', widgetModel: 'Widget Max' }).panels.rules;
  w.sources[0].emit('panel', { id: 'rules', rev: 4, partRevs: { sample: 2, widgetshop: 3 }, part: r4, updatedAt: first.updatedAt });
  // While rev 4's fetch is still in flight, rev 5 arrives: rev 5's fetch supersedes rev 4's late response.
  widgetRules = { ...widgetRules, customTag: 'v4' };
  const r5 = scopedSnap('sample', 'run-a', { rules: 5 }, { sampleModel: 'Sample Pro', widgetModel: 'Widget Ultra' }).panels.rules;
  w.sources[0].emit('panel', { id: 'rules', rev: 5, partRevs: { sample: 2, widgetshop: 4 }, part: r5, updatedAt: first.updatedAt });
  await settle(); await settle();
  assert.equal(coreOf(w).last.panels.rules.data.others.widgetshop.customTag, 'v4');
  releaseStale();
  await settle(); await settle();
  assert.equal(coreOf(w).last.panels.rules.data.others.widgetshop.customTag, 'v4', 'late superseded /part reply never overwrites newer rev');
  assert.deepEqual((w.partAsks || []).filter((u) => u.includes('tab=rules')), ['part?repo=widgetshop&tab=rules'], 'rev 5 re-fetches Rules');
});

// Bug it catches (#3550): reconnect to the same server run must preserve loaded details when partRevs match (even if
// the panel rev bumped), while a server restart (new revsRun, even with the same numeric rev 1) must invalidate cached
// details and re-fetch cleanly.
test('reconnect preserves loaded Self-heals details on matching run and partRevs; server restart invalidates and re-fetches', async () => {
  const healsRunA = [healList('sample', [healEntry('sample', 's1', '[P2] src/a.js:10 from run-a')])];
  const healsRunB = [healList('sample', [healEntry('sample', 's1', '[P2] src/a.js:10 from run-b')])];
  let currentHeals = healsRunA;
  const first = scopedSnap('sample', 'run-a', { declined: 1 });
  const w = v2({ query: '?tab=selfheals&view=entries&project=sample&repo=sample', feed: true });
  w.partBody = (url) => (url.includes('tab=heals') ? { panels: { declined: { error: null, data: { heals: currentHeals } } } } : null);
  w.sources[0].readyState = 1; w.sources[0].emit('open'); snap(w, first);
  await settle(); await settle();
  frames(w);
  w.document.querySelector('.sh-entries .sh-row .sh-open').click();
  assert.ok(w.document.querySelector('.sh-detail').textContent.includes('from run-a'));

  // Reconnect to same server run where declined rev bumped (1 -> 2) but partRevs.declined.heals stays 1: keeps loaded
  // heals and open detail, zero re-fetch.
  w.partAsks = [];
  // Waiting the refusal delay after a brief drop makes the Polling alert flash at four seconds.
  w.sources[0].onclose();
  advance(w, 3000);
  assert.equal(w.sources.length, 2);
  w.sources[1].onclose();
  advance(w, 3000);
  assert.equal(w.sources.length, 3, 'a failed reconnect must not delay recovery by 15 seconds');
  const es = w.sources[2];
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', scopedSnap('sample', 'run-a', { declined: 2 }, { partRevs: { declined: { heals: 1 } } }));
  await settle();
  frames(w);
  assert.deepEqual((w.partAsks || []).filter((u) => u.includes('tab=heals')), [], 'same-run reconnect with matching heals partRev keeps heals');
  assert.ok(w.document.querySelector('.sh-detail').textContent.includes('from run-a'));

  // Server restart: new revsRun 'run-b' resets rev and partRevs to 1, so stale run-a heals must be invalidated and re-fetched.
  currentHeals = healsRunB;
  es.emit('snapshot', scopedSnap('sample', 'run-b', { declined: 1 }, { partRevs: { declined: { heals: 1 } } }));
  await settle(); await settle();
  frames(w);
  assert.deepEqual((w.partAsks || []).filter((u) => u.includes('tab=heals')), ['part?repo=sample&tab=heals'], 'server restart re-fetches heals');
  assert.ok(w.document.querySelector('.sh-detail').textContent.includes('from run-b'), 'open detail updates from restarted server');
});

// Bug it catches (#3550): scoped Board SSE events emptied board.others without carrying cross-project openSplits,
// leaving the Waiting to build KPI tile stuck on a dash on multi-project hosts whenever Push & Checks was not open.
test('Waiting to build KPI tile sums all projects from scoped Board SSE openSplits and shows dash when a split is missing', () => {
  const first = scopedSnap('sample', 'run-a', { board: 1 });
  first.panels.board.data.open = { split: { queued: 3, you: 1, labelOrRule: 2 } };
  first.panels.board.data.openSplits = {
    sample: { queued: 3, you: 1, labelOrRule: 2 },
    widgetshop: { queued: 4, you: 0, labelOrRule: 1 },
  };
  const w = live({ query: '?tab=overview&view=active&project=sample&repo=sample' }, first);
  frames(w);
  const queuedTile = () => w.document.querySelector('#stats [data-stat="queued"]');
  assert.equal(queuedTile().querySelector('.stat-value').textContent.trim(), '7', 'initial scoped snapshot sums queued across projects');
  assert.ok(queuedTile().querySelector('.stat-sub').textContent.includes('4 held'), 'initial scoped snapshot sums held across projects');

  // Incremental scoped Board panel event updates widgetshop openSplits without populating others.
  const b2 = scopedSnap('sample', 'run-a', { board: 2 }).panels.board;
  b2.data.open = { split: { queued: 5, you: 2, labelOrRule: 1 } };
  b2.data.openSplits = {
    sample: { queued: 5, you: 2, labelOrRule: 1 },
    widgetshop: { queued: 6, you: 1, labelOrRule: 2 },
  };
  w.sources[0].emit('panel', { id: 'board', rev: 2, partRevs: { sample: 2, widgetshop: 2 }, part: b2, updatedAt: first.updatedAt });
  frames(w);
  advance(w, 1000);
  frames(w);
  assert.equal(queuedTile().querySelector('.stat-value').textContent.trim(), '11', 'incremental scoped Board event updates total queued');
  assert.ok(queuedTile().querySelector('.stat-sub').textContent.includes('6 held'), 'incremental scoped Board event updates total held');

  // When a project's split is missing (GitHub list failed), the tile falls back to a dash instead of a partial count.
  const b3 = scopedSnap('sample', 'run-a', { board: 3 }).panels.board;
  b3.data.open = { split: { queued: 5, you: 2, labelOrRule: 1 } };
  b3.data.openSplits = { sample: { queued: 5, you: 2, labelOrRule: 1 }, widgetshop: {} };
  w.sources[0].emit('panel', { id: 'board', rev: 3, partRevs: { sample: 2, widgetshop: 3 }, part: b3, updatedAt: first.updatedAt });
  frames(w);
  advance(w, 1000);
  frames(w);
  assert.equal(queuedTile().querySelector('.stat-value').textContent.trim(), '—', 'missing project split shows a dash');
});

// Bug it catches (#3905 D3): app-hold.js only held for 200 ms on window scroll, missed touch gestures and
// non-bubbling capture-phase container scrolls, and could re-arm its hold from scroll events fired during release().
test('app-hold.js holds for active touches, 400 ms tail, and capture-phase inner scrolls while ignoring scrolls during release', () => {
  const { w } = fed();
  const app = coreOf(w);
  assert.equal(app.scrolling(), false, 'idle page reports scrolling() === false');

  // Touch gesture keeps scrolling() true beyond 400 ms while held, then holds for the 400 ms tail after touchend.
  const inner = w.document.createElement('div');
  inner.className = 'needs-deck-canvas';
  w.document.body.append(inner);
  inner.dispatchEvent(new w.Event('touchstart', { bubbles: true }));
  assert.equal(app.scrolling(), true, 'touchstart marks app.scrolling() true');
  let touchRan = 0;
  app.hold('test:touch', () => { touchRan += 1; });
  advance(w, 500);
  assert.equal(touchRan, 0, 'finger still held past 400 ms: queued draw stays held without spinning');
  assert.equal(app.scrolling(), true, 'finger still held past 400 ms: scrolling() remains true');
  const end = new w.Event('touchend', { bubbles: true });
  end.touches = [];
  inner.dispatchEvent(end);
  advance(w, 300);
  assert.equal(touchRan, 0, '300 ms after touchend: 400 ms SCROLL_MS tail still holds the draw');
  assert.equal(app.scrolling(), true, '300 ms after touchend: scrolling() remains true');
  advance(w, 100);
  assert.equal(touchRan, 1, '400 ms after touchend: queued draw runs');
  assert.equal(app.scrolling(), false, '400 ms after touchend: scrolling() clears');

  // touchcancel clears active touch and starts the 400 ms tail.
  inner.dispatchEvent(new w.Event('touchstart', { bubbles: true }));
  let cancelRan = 0;
  app.hold('test:cancel', () => { cancelRan += 1; });
  inner.dispatchEvent(new w.Event('touchcancel', { bubbles: true }));
  advance(w, 300);
  assert.equal(cancelRan, 0, '300 ms after touchcancel: draw stays held');
  advance(w, 100);
  assert.equal(cancelRan, 1, '400 ms after touchcancel: draw runs');

  // Non-bubbling scroll inside an inner container holds via capture phase; scroll fired while releasing is ignored.
  inner.dispatchEvent(new w.Event('scroll', { bubbles: false }));
  assert.equal(app.scrolling(), true, 'capture-phase inner scroll marks app.scrolling() true');
  let capRan = 0;
  app.hold('test:cap', () => {
    capRan += 1;
    inner.dispatchEvent(new w.Event('scroll', { bubbles: false }));
  });
  advance(w, 300);
  assert.equal(capRan, 0, '300 ms after inner scroll: draw stays held');
  advance(w, 100);
  assert.equal(capRan, 1, '400 ms after inner scroll: draw runs');
  assert.equal(app.scrolling(), false, 'scroll fired during release() does not restart the hold');
});

// Bug it catches (#3905 D3): redrawParts() in app-tabs.js bypassed app.hold() and forced p.drawn = undefined, so
// background GET /part replies redrew panels mid-scroll/touch gesture.
test('redrawParts() defers background GET /part redraws until active scroll/touch hold ends', async () => {
  const first = scopedSnap('sample', 'run-a', { declined: 2 }, { partRevs: { declined: { heals: 2 } } });
  const healsV2 = [healList('sample', [healEntry('sample', 's1', '[P2] src/a.js:10 detail v2')])];
  const healsV3 = [healList('sample', [healEntry('sample', 's1', '[P2] src/a.js:10 detail v3')])];
  const w = v2({ query: '?tab=selfheals&view=entries&project=sample&repo=sample', feed: true });
  let releaseV3;
  const gateV3 = new Promise((r) => { releaseV3 = r; });
  let call = 0;
  const baseFetch = w.fetch;
  w.fetch = (url, opt) => {
    if (url === 'part?repo=sample&tab=heals') {
      call += 1;
      if (call === 2) {
        return gateV3.then(() => ({ ok: true, status: 200, json: () => Promise.resolve({ panels: { declined: { error: null, data: { heals: healsV3 } } } }) }));
      }
    }
    return baseFetch(url, opt);
  };
  w.partBody = (url) => (url.includes('tab=heals') ? { panels: { declined: { error: null, data: { heals: healsV2 } } } } : null);
  w.sources[0].readyState = 1; w.sources[0].emit('open'); snap(w, first);
  await settle(); await settle();
  frames(w);
  w.document.querySelector('.sh-entries .sh-row .sh-open').click();
  assert.ok(w.document.querySelector('.sh-detail').textContent.includes('detail v2'), 'initial detail loaded');

  // Trigger a heals partRev bump while idle so GET /part is in flight before the touch starts.
  const v3 = scopedSnap('sample', 'run-a', { declined: 3 }, { healsSummary: { active: 1, byRepo: { sample: 1 } } }).panels.declined;
  w.sources[0].emit('panel', { id: 'declined', rev: 3, partRevs: { heals: 3 }, part: v3, updatedAt: first.updatedAt });
  await settle();
  assert.equal(call, 2, 'second GET /part is in flight');

  // Start a touch gesture and let the GET /part response arrive: redrawParts() must hold it.
  w.document.body.dispatchEvent(new w.Event('touchstart', { bubbles: true }));
  releaseV3();
  await settle(); await settle();
  frames(w);
  assert.ok(w.document.querySelector('.sh-detail').textContent.includes('detail v2'), 'held GET /part reply does not redraw during active touch');

  // Release touch: still held at +300 ms, redrawn at +400 ms.
  const end = new w.Event('touchend', { bubbles: true });
  end.touches = [];
  w.document.body.dispatchEvent(end);
  advance(w, 300);
  frames(w);
  assert.ok(w.document.querySelector('.sh-detail').textContent.includes('detail v2'), '300 ms after touchend: GET /part redraw still held');
  advance(w, 100);
  frames(w);
  assert.ok(w.document.querySelector('.sh-detail').textContent.includes('detail v3'), '400 ms after touchend: GET /part redraw runs');
});

// Bug it catches (#3905 D3): ct-shell.js and heals-detail.js did not guard their window resize listeners with
// DASH_APP.heightOnlyWatch(), so mobile address-bar height-only resizes re-ran resize work mid-scroll.
test('ct-shell.js and heals-detail.js ignore height-only window resizes and run on width changes', async () => {
  const w = live({ query: '?tab=overview&view=active', width: 800, height: 600 }, two());
  frames(w);
  resizeTo(w, 800, 600);
  let mediaCalls = 0;
  const resizeSpy = (width, height) => {
    Object.defineProperty(w, 'innerWidth', { configurable: true, value: width });
    Object.defineProperty(w, 'innerHeight', { configurable: true, value: height });
    const origMatch = w.matchMedia;
    w.matchMedia = (q) => { mediaCalls += 1; return origMatch(q); };
    w.dispatchEvent(new w.Event('resize'));
    w.matchMedia = origMatch;
  };
  resizeSpy(800, 540);
  assert.equal(mediaCalls, 0, 'height-only resize does not re-run ct-shell drawScope/drawNav');
  resizeSpy(600, 540);
  assert.ok(mediaCalls > 0, 'width resize re-runs ct-shell drawScope/drawNav');
  // Re-run with a real matchMedia at 600px so Scope switches to phone layout.
  resizeTo(w, 600, 540);
  assert.ok($(w, '#pill-scope .scope-arrow'), 'width resize into phone width switches Scope pill layout');

  // heals-detail.js: wide viewport ignores height-only window resize and redraws on width change.
  const first = scopedSnap('sample', 'run-a', { declined: 1 });
  const heals = [healList('sample', [healEntry('sample', 's1', '[P2] src/a.js:10 resize detail')])];
  const hw = v2({ query: '?tab=selfheals&view=entries&project=sample&repo=sample', feed: true, width: 1200, height: 700 });
  hw.partBody = (url) => (url.includes('tab=heals') ? { panels: { declined: { error: null, data: { heals } } } } : null);
  hw.sources[0].readyState = 1; hw.sources[0].emit('open'); snap(hw, first);
  await settle(); await settle();
  frames(hw);
  hw.document.querySelector('.sh-entries .sh-row .sh-open').click();
  const detail = hw.document.querySelector('.sh-detail');
  const sig = detail.dataset.sig;
  assert.ok(sig, 'inline detail has a selection signature');
  resizeTo(hw, 1200, 700);
  detail.dataset.sig = 'stale';
  resizeTo(hw, 1200, 620);
  assert.equal(detail.dataset.sig, 'stale', 'height-only window resize does not re-run heals-detail onResize');
  resizeTo(hw, 1100, 620);
  assert.equal(detail.dataset.sig, sig, 'width window resize re-runs heals-detail onResize and restores detail');
});

// Bug it catches (#3905 D3): drawAlerts() in ct-shell.js inserted and removed the Polling alert row immediately,
// bouncing #alert-strip on brief mobile SSE reconnects.
test('drawAlerts() debounces Polling alert row by 4 seconds and clears the timer on reconnect', () => {
  const { w, es } = fed();
  const strip = () => $(w, '#alert-strip');
  const pollingRow = () => $(w, '#ct-alerts').textContent.includes('Polling');
  assert.equal(strip().hidden, true, 'Live feed starts with #alert-strip hidden');

  // Brief flicker under 4 s never inserts #alert-strip.
  es.readyState = 0; es.emit('error');
  tick(w, 1000);  // tick calls drawAlerts() and starts the 4 s timer
  assert.equal(strip().hidden, true, 'entering Polling keeps #alert-strip hidden initially');
  advance(w, 3000);
  assert.equal(strip().hidden, true, 'Polling for 3 s does not show #alert-strip');
  es.readyState = 1; es.emit('open');
  tick(w, 1000);  // clears the timer
  advance(w, 2000);
  assert.equal(strip().hidden, true, 'reconnecting to Live before 4 s cancels timer and keeps #alert-strip hidden');
  assert.equal(pollingRow(), false, 'no Polling row inserted after brief flicker');

  // Sustained Polling shows #alert-strip at 4 s and reconnect clears it immediately.
  es.readyState = 0; es.emit('error');
  tick(w, 1000);  // starts the 4 s timer
  advance(w, 3000);
  assert.equal(strip().hidden, true, 'sustained Polling still hidden before 4 s');
  advance(w, 1000);
  assert.equal(strip().hidden, false, 'sustained Polling shows #alert-strip at 4 s');
  assert.equal(strip().dataset.tone, 'warn', 'Polling alert strip uses warn tone');
  assert.equal(pollingRow(), true, 'Polling alert row is inserted at 4 s');
  es.readyState = 1; es.emit('open');
  tick(w, 1000);
  assert.equal(strip().hidden, true, 'reconnecting to Live removes #alert-strip immediately');
  assert.equal(pollingRow(), false, 'Polling alert row is removed on reconnect');
});

// Bug it catches (#3905 D3): allProjects() in panels/machine.js included todayUsd/todayEstimate in allProjectsKey(),
// replacing the whole .allp DOM (and input/focus/scroll) on every cent change, and retained a stale `again` closure
// so clicking Off/On after an in-place spend tick redrew the older spend figures.
test('allProjects() updates todayUsd, meter, estimate mark, and per-project spend in place without replacing .allp', () => {
  const makeSnap = (m, pSample, pWidget) => {
    const d = two();
    d.panels.machine.data = {
      ...d.panels.machine.data,
      state: 'running',
      dayUsd: 500,
      todayUsd: 100,
      todayEstimate: 0,
      todayExact: 100,
      repos: ['sample', 'widgetshop'],
      projects: [
        { ...d.panels.machine.data.projects[0], repo: 'sample', todayUsd: 60, todayEstimate: 0, rules: { dayusd: 900 }, ...pSample },
        { ...d.panels.machine.data.projects[0], repo: 'widgetshop', todayUsd: 40, todayEstimate: 0, rules: { dayusd: 300 }, ...pWidget },
      ],
      ...m,
    };
    return d;
  };
  const w = live({ query: '?tab=rules&repo=sample' }, makeSnap());
  frames(w);
  const p = panel(w, 'machine-all');
  const allp0 = p.querySelector('.allp');
  const input0 = p.querySelector('#allp-usd');
  input0.focus();
  input0.value = '550';
  input0.dispatchEvent(new w.Event('input', { bubbles: true }));

  w.sources[0].emit('snapshot', makeSnap(
    { todayUsd: 460, todayEstimate: 1, todayExact: 455 },
    { todayUsd: 360, todayEstimate: 0, todayParts: [{ name: 'Cards', usd: 300, leftOut: 0 }, { name: 'Lanes', usd: 60, leftOut: 0 }] },
    { todayUsd: 100, todayEstimate: 1 },
  ));
  frames(w);
  assert.equal(p.querySelector('.allp'), allp0, 'todayUsd update keeps the same .allp DOM node');
  assert.equal(p.querySelector('#allp-usd'), input0, 'todayUsd update keeps the same #allp-usd input node');
  assert.equal(w.document.activeElement, input0, 'todayUsd update preserves focus on #allp-usd');
  assert.equal(input0.value, '550', 'todayUsd update preserves unsaved input value');
  assert.equal(p.querySelector('.allp-meter .meter-fill').style.transform, 'scaleX(0.92)', 'meter fill updates in place');
  assert.match(p.querySelector('.allp-meter').getAttribute('aria-label'), /~\$460\.00 of \$500\.00/, 'meter aria-label updates in place');
  assert.equal(p.querySelector('[data-spend="today"] .fact-value').textContent, '~$460.00 of $500.00', 'Today measure updates in place');
  assert.equal(p.querySelector('[data-spend="pct"] .fact-value').textContent, '92%', 'Of the limit measure updates in place');
  assert.equal(p.querySelector('td[data-spend-repo="sample"]').textContent, '$360.00', 'sample spend cell updates in place');
  // Bug it catches (E9): patchAllProjectsSpend() updated cell text without updating its hover title split.
  assert.equal(p.querySelector('td[data-spend-repo="sample"]').title, 'Cards $300.00 · Lanes $60.00', 'sample spend title updates in place');
  assert.equal(p.querySelector('td[data-spend-repo="widgetshop"]').textContent, '~$100.00', 'widgetshop spend cell updates in place');

  // Off limit (dayUsd: 0) also patches [data-spend="off"] in place without replacing .allp.
  w.sources[0].emit('snapshot', makeSnap({ dayUsd: 0, todayUsd: 120, todayEstimate: 0 }, { todayUsd: 70 }, { todayUsd: 50 }));
  frames(w);
  const offAllp = p.querySelector('.allp');
  assert.notEqual(offAllp, allp0, 'switching limit on -> off rebuilds .allp');
  w.sources[0].emit('snapshot', makeSnap({ dayUsd: 0, todayUsd: 145, todayEstimate: 1 }, { todayUsd: 95 }, { todayUsd: 50 }));
  frames(w);
  assert.equal(p.querySelector('.allp'), offAllp, 'todayUsd update with limit off keeps the same .allp DOM node');
  assert.match(p.querySelector('[data-spend="off"]').textContent, /Today ~\$145\.00, every project\./, 'limit-off spend line updates in place');

  // After an in-place spend tick, Off/On (which call again()) must redraw using the latest spend figures, not the old draw's data.
  w.sources[0].emit('snapshot', makeSnap({ dayUsd: 500, todayUsd: 100, todayEstimate: 0, todayExact: 100 }, { todayUsd: 60 }, { todayUsd: 40 }));
  frames(w);
  w.sources[0].emit('snapshot', makeSnap(
    { dayUsd: 500, todayUsd: 460, todayEstimate: 1, todayExact: 455 },
    { todayUsd: 360, todayEstimate: 0 },
    { todayUsd: 100, todayEstimate: 1 },
  ));
  frames(w);
  assert.equal(p.querySelector('[data-spend="today"] .fact-value').textContent, '~$460.00 of $500.00', 'in-place tick updates Today before Off/On');
  p.querySelector('[data-act="allp-off"]').click();
  assert.equal(p.querySelector('[data-spend="today"] .fact-value').textContent, '~$460.00 of $500.00', 'clicking Off keeps latest Today figure');
  p.querySelector('[data-act="allp-on"]').click();
  assert.equal(p.querySelector('[data-spend="today"] .fact-value').textContent, '~$460.00 of $500.00', 'clicking On keeps latest Today figure');
  assert.equal(p.querySelector('[data-spend="pct"] .fact-value').textContent, '92%', 'clicking On keeps latest Of the limit figure');
  assert.equal(p.querySelector('.allp-meter .meter-fill').style.transform, 'scaleX(0.92)', 'clicking On keeps latest meter fill');
  assert.equal(p.querySelector('td[data-spend-repo="sample"]').textContent, '$360.00', 'clicking On keeps latest sample spend');
  assert.equal(p.querySelector('td[data-spend-repo="widgetshop"]').textContent, '~$100.00', 'clicking On keeps latest widgetshop spend');
});

// Bug it catches (#3905 D1): holdInner()/putInner() only saved panel body scrollTop, and redrawParts() did not preserve
// scroll at all, so window.scrollY and .needs-deck-canvas.scrollTop were clamped to 0 across apply(), applyPanel(), and
// GET /part redraws.
test('apply(), applyPanel(), and redrawParts() preserve window.scrollX/Y and .needs-deck-canvas.scrollTop', async () => {
  const first = scopedSnap('sample', 'run-a', { declined: 2 }, { partRevs: { declined: { heals: 2 } } });
  const makeHeals = (text) => [healList('sample', [healEntry('sample', 's1', `[P2] src/a.js:10 ${text}`)])];
  const w = v2({ query: '?tab=selfheals&view=entries&project=sample&repo=sample', feed: true });
  let releaseV4;
  const gateV4 = new Promise((r) => { releaseV4 = r; });
  let fetchCount = 0;
  const baseFetch = w.fetch;
  w.fetch = (url, opt) => {
    if (url === 'part?repo=sample&tab=heals') {
      fetchCount += 1;
      if (fetchCount === 2) {
        return gateV4.then(() => ({ ok: true, status: 200, json: () => Promise.resolve({ panels: { declined: { error: null, data: { heals: makeHeals('detail v4') } } } }) }));
      }
    }
    return baseFetch(url, opt);
  };
  w.partBody = (url) => (url.includes('tab=heals') ? { panels: { declined: { error: null, data: { heals: makeHeals('detail v2') } } } } : null);

  let sx = 0, sy = 0, clampOnReplace = false, clamped = 0;
  const calls = [];
  Object.defineProperty(w, 'scrollX', { configurable: true, get: () => sx });
  Object.defineProperty(w, 'scrollY', { configurable: true, get: () => sy });
  w.scrollTo = (x, y) => { calls.push([x, y]); sx = x; sy = y; };
  let deck = w.document.querySelector('.needs-deck-canvas');
  if (!deck) {
    deck = w.document.createElement('div');
    deck.className = 'needs-deck-canvas';
    w.document.body.append(deck);
  }
  const origReplace = w.Element.prototype.replaceChildren;
  const origReplaceWith = w.Element.prototype.replaceWith;
  const maybeClamp = (el) => {
    if (clampOnReplace && el.closest?.('#panel-selfheals')) {
      sx = 0; sy = 0; deck.scrollTop = 0; clamped += 1;
    }
  };
  w.Element.prototype.replaceChildren = function (...args) {
    maybeClamp(this);
    return origReplace.apply(this, args);
  };
  w.Element.prototype.replaceWith = function (...args) {
    maybeClamp(this);
    return origReplaceWith.apply(this, args);
  };

  try {
    // At (0, 0), apply() never calls window.scrollTo.
    w.sources[0].readyState = 1; w.sources[0].emit('open'); snap(w, first);
    await settle(); await settle();
    frames(w);
    w.document.querySelector('.sh-entries .sh-row .sh-open').click();
    assert.deepEqual(calls, [], 'at scroll (0, 0), initial apply() never calls window.scrollTo');

    // apply(): when redraw clamps window and deck scroll, both are restored.
    sx = 12; sy = 420; deck.scrollTop = 180; calls.length = 0; clamped = 0; clampOnReplace = true;
    const snapV3 = scopedSnap('sample', 'run-a', { declined: 3 }, { partRevs: { declined: { heals: 2 } }, healsSummary: { active: 1, byRepo: { sample: 1 } } });
    snapV3.panels.declined.data.heals = makeHeals('detail v3a');
    snap(w, snapV3);
    frames(w);
    assert.ok(clamped > 0, 'apply() triggered a DOM replacement that clamped scroll');
    assert.equal(sx, 12, 'apply() restores window.scrollX');
    assert.equal(sy, 420, 'apply() restores window.scrollY');
    assert.equal(deck.scrollTop, 180, 'apply() restores .needs-deck-canvas.scrollTop');
    assert.deepEqual(calls.at(-1), [12, 420], 'apply() calls window.scrollTo with saved coordinates');

    // When redraw does not move scroll, window.scrollTo is not called.
    clampOnReplace = false; calls.length = 0;
    const snapNoClamp = scopedSnap('sample', 'run-a', { declined: 4 }, { partRevs: { declined: { heals: 2 } }, healsSummary: { active: 1, byRepo: { sample: 1 } } });
    snapNoClamp.panels.declined.data.heals = makeHeals('detail v3b');
    snap(w, snapNoClamp);
    frames(w);
    assert.deepEqual(calls, [], 'apply() does not call window.scrollTo when scroll did not move');

    // applyPanel(): clamps during panel update and restores both window and deck scroll.
    sx = 12; sy = 420; deck.scrollTop = 180; calls.length = 0; clamped = 0; clampOnReplace = true;
    const partV3c = scopedSnap('sample', 'run-a', { declined: 5 }, { partRevs: { declined: { heals: 2 } }, healsSummary: { active: 1, byRepo: { sample: 1 } } }).panels.declined;
    partV3c.data.heals = makeHeals('detail v3c');
    w.sources[0].emit('panel', { id: 'declined', rev: 5, partRevs: { heals: 2 }, part: partV3c, updatedAt: first.updatedAt });
    frames(w);
    assert.ok(clamped > 0, 'applyPanel() triggered a DOM replacement that clamped scroll');
    assert.equal(sx, 12, 'applyPanel() restores window.scrollX');
    assert.equal(sy, 420, 'applyPanel() restores window.scrollY');
    assert.equal(deck.scrollTop, 180, 'applyPanel() restores .needs-deck-canvas.scrollTop');
    assert.deepEqual(calls.at(-1), [12, 420], 'applyPanel() calls window.scrollTo with saved coordinates');

    // redrawParts(): trigger a gated GET /part, then enable clamping only when the part reply runs redrawParts().
    clampOnReplace = false;
    const partV4 = scopedSnap('sample', 'run-a', { declined: 6 }, { partRevs: { declined: { heals: 4 } }, healsSummary: { active: 1, byRepo: { sample: 1 } } }).panels.declined;
    w.sources[0].emit('panel', { id: 'declined', rev: 6, partRevs: { heals: 4 }, part: partV4, updatedAt: first.updatedAt });
    await settle();
    assert.equal(fetchCount, 2, 'second GET /part is in flight for redrawParts()');
    sx = 12; sy = 420; deck.scrollTop = 180; calls.length = 0; clamped = 0; clampOnReplace = true;
    releaseV4();
    await settle(); await settle();
    frames(w);
    assert.ok(clamped > 0, 'redrawParts() triggered a DOM replacement that clamped scroll');
    assert.equal(sx, 12, 'redrawParts() restores window.scrollX');
    assert.equal(sy, 420, 'redrawParts() restores window.scrollY');
    assert.equal(deck.scrollTop, 180, 'redrawParts() restores .needs-deck-canvas.scrollTop');
    assert.deepEqual(calls.at(-1), [12, 420], 'redrawParts() calls window.scrollTo with saved coordinates');
  } finally {
    w.Element.prototype.replaceChildren = origReplace;
    w.Element.prototype.replaceWith = origReplaceWith;
  }
});

// Bug it catches (#3905 D2): newView() only checked busy(), so a newer Board deploy reloaded the page mid-scroll,
// mid-touch, or while an overlay or dialog was open.
test('newView() defers auto-reload for scrollY, deck scrollTop, active touch, #overlay-bg, and dialog[open], then reloads when idle', async () => {
  const { w } = fed();
  await settle();
  let sy = 120;
  Object.defineProperty(w, 'scrollY', { configurable: true, get: () => sy });
  let deck = w.document.querySelector('.needs-deck-canvas');
  if (!deck) {
    deck = w.document.createElement('div');
    deck.className = 'needs-deck-canvas';
    w.document.body.append(deck);
  }
  const bg = $(w, '#overlay-bg');

  // window.scrollY > 0 defers auto-reload and reveals #new-view.
  newCopy(w);
  assert.equal(w.navigations, 0, 'window.scrollY > 0 defers auto-reload');
  assert.equal($(w, '#new-view').hidden, false, '#new-view is revealed while scrolled down');

  // .needs-deck-canvas.scrollTop > 0 defers auto-reload.
  sy = 0;
  deck.scrollTop = 50;
  tick(w, 1000);
  assert.equal(w.navigations, 0, '.needs-deck-canvas.scrollTop > 0 defers auto-reload');

  // Active touch/scroll gesture (app.scrolling()) defers auto-reload.
  deck.scrollTop = 0;
  w.document.body.dispatchEvent(new w.Event('touchstart', { bubbles: true }));
  assert.equal(coreOf(w).scrolling(), true, 'touchstart sets app.scrolling() true');
  tick(w, 1000);
  assert.equal(w.navigations, 0, 'active touch gesture defers auto-reload');

  // Clear touch hold, then open #overlay-bg: still deferred.
  const end = new w.Event('touchend', { bubbles: true });
  end.touches = [];
  w.document.body.dispatchEvent(end);
  advance(w, 400);
  assert.equal(coreOf(w).scrolling(), false, 'app.scrolling() clears 400 ms after touchend');
  bg.hidden = false;
  tick(w, 1000);
  assert.equal(w.navigations, 0, 'open #overlay-bg defers auto-reload');

  // Hide #overlay-bg, then open <dialog open>: still deferred.
  bg.hidden = true;
  const dlg = w.document.createElement('dialog');
  dlg.setAttribute('open', '');
  w.document.body.append(dlg);
  tick(w, 1000);
  assert.equal(w.navigations, 0, 'open <dialog open> defers auto-reload');

  // Returning to idle at scrollY === 0 with no overlay/dialog lets tick() auto-reload.
  dlg.remove();
  tick(w, 1000);
  assert.equal(w.navigations, 1, 'idle page at scrollY === 0 auto-reloads on tick');
});

// Bug it catches (#3905 D2): readingBusy() must not block background-tab auto-reloads when doc.hidden is true.
test('newView() still auto-reloads when the page is hidden even while scrolled down with an overlay open', async () => {
  const { w } = fed();
  await settle();
  Object.defineProperty(w, 'scrollY', { configurable: true, get: () => 200 });
  $(w, '#overlay-bg').hidden = false;
  newCopy(w);
  assert.equal(w.navigations, 0, 'visible scrolled page with open overlay defers auto-reload');
  assert.equal($(w, '#new-view').hidden, false, '#new-view is revealed while deferred');
  seen(w, false);
  assert.equal(w.navigations, 1, 'hiding the tab auto-reloads despite readingBusy()');
});

// Bug it catches (#3905 D2): adding readingBusy() to busy() or the #reload handler would block explicit Reload clicks
// while scrolled down or viewing an overlay; Reload must check only busy() and holds.
test('manual #reload click ignores readingBusy() but still waits on busy()', async () => {
  const { w } = fed();
  await settle();
  Object.defineProperty(w, 'scrollY', { configurable: true, get: () => 200 });
  $(w, '#overlay-bg').hidden = false;
  const input = w.document.createElement('input');
  input.type = 'text';
  input.setAttribute('aria-label', 'Draft note');
  w.document.body.append(input);
  input.value = 'unsaved text';
  input.dispatchEvent(new w.Event('input', { bubbles: true }));

  newCopy(w);
  assert.equal(w.navigations, 0, 'typed draft and readingBusy() defer auto-reload');
  assert.equal($(w, '#new-view').hidden, false, '#new-view is revealed');

  // While busy() is true, manual #reload still blocks and explains why.
  $(w, '#reload').click();
  assert.equal(w.navigations, 0, 'manual #reload still waits while busy() is true');
  assert.match($(w, '#new-view').textContent, /loads once you finish/, 'notice explains busy() blocked manual #reload');

  // Clearing busy() while keeping scrollY > 0 and #overlay-bg open lets manual #reload reload immediately.
  input.value = '';
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  input.blur();
  assert.equal(w.navigations, 0, 'clearing busy() still defers auto-reload while scrolled with open overlay');
  $(w, '#reload').click();
  assert.equal(w.navigations, 1, 'manual #reload reloads immediately while only readingBusy() is true');
});
