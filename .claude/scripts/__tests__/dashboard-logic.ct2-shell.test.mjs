// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's rules (parts/ct-shell-rules.js, window.CT_SHELL), with no page: the destination an address
// opens, a destination's address, the panels each view shows, the badges, the views' figures, the weekly meter, the
// project steered and the KPI tiles' links. What v2.html does with them: dashboard-view.ct2-shell.test.mjs.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { test } from 'node:test';

const SRC = fs.readFileSync(new URL('../../dashboard/parts/ct-shell-rules.js', import.meta.url), 'utf8');
const CT = (() => { const win = {}; new Function('window', SRC)(win); return win.CT_SHELL; })();
const TABS = { live: 'overview', queue: 'overview', belt3d: 'belt3d', tests: 'tests', selfheals: 'selfheals', benchmarks: 'bench', telemetry: 'overview', rules: 'rules' };
// The Overview tab's panels on v2.html, in their order: the machine's projects panel is among them there.
const OVERVIEW = ['machine', 'board-loop', 'board', 'board-push', 'rules-issues', 'rules-produce', 'needs', 'belt', 'landed', 'release', 'declined', 'health', 'lanes', 'cost', 'metrics'];

// ---- the routes ----

// Bug it catches: a destination whose address opens another destination (Queue and Telemetry share Overview's tab),
// so a reload or a link of Queue lands on Live Floor.
test('routes: the address of each of the 8 destinations, at each of its views, opens that destination and view again', () => {
  assert.deepEqual(CT.DESTS.map((d) => d[1]), ['Live Floor', 'Queue', '3D View', 'Tests', 'Self-heals', 'Benchmarks', 'Telemetry', 'Rules']);
  for (const [dest, , tab] of CT.DESTS) {
    assert.equal(tab, TABS[dest], `${dest} shows app.js's ${TABS[dest]} tab, which the server's PART_TABS names`);
    const views = (CT.SUBS[dest] || []).map((s) => s[0]);
    for (const sub of views.length ? views : [null]) {
      const u = new URL(CT.addressOf('https://dash.test/v2.html', dest, sub));
      assert.equal(u.searchParams.get('tab'), tab, `${dest}/${sub}: ${u}`);
      assert.deepEqual(CT.route(tab, u.searchParams.get('view'), u.hash.slice(1), {}), { dest, sub }, `${dest}/${sub}: ${u}`);
    }
  }
});

// Bugs it catches: #release-notes (the /units link), ?notesOf= and ?declined= opening Live Floor's first view, where
// Release and Declined findings are not shown; Projects & Foremen opening Rules in place of Telemetry's view; and an
// address of Rules with no view given a view Rules' own part did not pick.
test('routes: old addresses and odd views open the view that shows what they name', () => {
  const r = (tab, view, hash = '', has = {}) => CT.route(tab, view, hash, has);
  assert.deepEqual(r('overview', null), { dest: 'live', sub: 'active' }, 'no view');
  assert.deepEqual(r('overview', null, 'release-notes'), { dest: 'live', sub: 'release' }, '#release-notes');
  assert.deepEqual(r('overview', null, '', { notesOf: true, notes: true }), { dest: 'live', sub: 'release' }, '?notesOf=&notes=');
  assert.deepEqual(r('overview', null, '', { declined: true }), { dest: 'live', sub: 'declined' }, '?declined=');
  assert.deepEqual(r('overview', 'board', 'release-notes'), { dest: 'queue', sub: 'board' }, 'a view named wins over the hash');
  assert.deepEqual(r('overview', 'projects'), { dest: 'telemetry', sub: 'projects' }, 'Projects & Foremen is a Telemetry view');
  assert.deepEqual(r('overview', 'score'), { dest: 'live', sub: 'active' }, 'another tab\'s view');
  assert.deepEqual(r('overview', ''), { dest: 'live', sub: 'active' }, 'an empty view');
  assert.deepEqual(r('rules', null), { dest: 'rules', sub: null }, 'Rules with no view: its own part picks it');
  assert.deepEqual(r('rules', 'board'), { dest: 'rules', sub: null }, 'another destination\'s view on Rules');
  assert.deepEqual(r('rules', 'prices'), { dest: 'rules', sub: 'prices' });
  assert.deepEqual(r('bench', null), { dest: 'benchmarks', sub: 'score' }, 'tab=bench');
  assert.deepEqual(r('nonsense', 'board'), { dest: 'live', sub: 'active' }, 'a tab app.js does not have');
});

// Bugs it catches: Queue and Telemetry kept Release's #release-notes when you left Live Floor (a reload then opened
// Release again); a view kept on a tab with no such view; and the filter, the sort or a walk dropped on a move.
test('routes: a destination\'s address keeps every other parameter, drops a stale hash, and keeps Rules\' view only on Rules', () => {
  const from = 'https://dash.test/v2.html?tab=overview&view=release&project=sample&psort=1&walk=c1&declined=c2&notesOf=sample&repo=sample#release-notes';
  const q = new URL(CT.addressOf(from, 'queue', 'board'));
  assert.deepEqual([q.searchParams.get('tab'), q.searchParams.get('view'), q.hash], ['overview', 'board', ''], String(q));
  for (const k of ['project', 'psort', 'walk', 'declined', 'notesOf', 'repo']) assert.ok(q.searchParams.has(k), `${k} kept: ${q}`);
  assert.equal(new URL(CT.addressOf(from, 'live', 'release')).hash, '#release-notes', 'Release keeps its anchor');
  assert.equal(new URL(CT.addressOf(from, 'telemetry', 'cost')).hash, '', 'Telemetry drops it');
  const b3 = new URL(CT.addressOf(from, 'belt3d', null));
  assert.deepEqual([b3.searchParams.get('tab'), b3.searchParams.has('view')], ['belt3d', false], String(b3));
  const rules = 'https://dash.test/v2.html?tab=rules&view=prices';
  assert.equal(new URL(CT.addressOf(rules, 'rules', null)).searchParams.get('view'), 'prices', 'staying on Rules keeps its view');
  assert.equal(new URL(CT.addressOf('https://dash.test/v2.html?tab=tests&view=explorer', 'rules', null)).searchParams.has('view'), false, 'a Tests view is no Rules view');
  assert.equal(CT.addressOf(rules, 'nowhere', 'x'), rules, 'not a destination: the address as it was');
});

// Bugs it catches: a panel that no view names (one a later version adds to Overview) shown in no view at all, and a
// jump (Manage limit, a KPI tile) that lands on a view whose panels leave the panel out.
test('panels: each view shows its own panels, a jump lands on the view that shows the panel, and a new panel shows on Live Floor', () => {
  const ids = OVERVIEW.concat('new-one');
  assert.deepEqual(CT.shownPanels('live', 'active', ids), ['board-loop', 'needs', 'belt', 'new-one']);
  assert.deepEqual(CT.shownPanels('live', 'push', ids), ['board-push']);
  assert.deepEqual(CT.shownPanels('queue', 'forecast', ids), ['rules-produce']);
  assert.deepEqual(CT.shownPanels('telemetry', 'projects', ids), ['machine']);
  assert.deepEqual(CT.shownPanels('live', 'active', []), [], 'no panels');
  assert.deepEqual(CT.shownPanels('benchmarks', 'score', ['bench']), ['bench'], 'a view with no list shows its tab\'s panels');
  assert.deepEqual(CT.shownPanels('rules', null, ['machine-all', 'rules']), ['machine-all', 'rules'], 'Rules with no view: its own part shows them');
  const all = new Set(['live', 'queue', 'telemetry'].flatMap((d) => (CT.SUBS[d]).flatMap((s) => CT.shownPanels(d, s[0], ids))));
  assert.deepEqual(ids.filter((id) => !all.has(id)), [], 'every Overview panel is in a view');
  assert.deepEqual(CT.landing('board', 'overview', ids), { dest: 'queue', sub: 'board' });
  assert.deepEqual(CT.landing('machine', 'overview', ids), { dest: 'telemetry', sub: 'projects' });
  assert.deepEqual(CT.landing('new-one', 'overview', ids), { dest: 'live', sub: 'active' });
  assert.deepEqual(CT.landing('machine-all', 'rules', ['machine-all', 'rules', 'rules-prices']), { dest: 'rules', sub: 'projects' }, 'the limit is on All projects');
  assert.deepEqual(CT.landing('x', 'selfheals', ['x']), { dest: 'selfheals', sub: null }, 'a destination with no views');
  assert.equal(CT.landing('x', 'nope', []), null, 'a tab with no destination');
});

// Bug it catches: a KPI tile opened with a key held (a new tab) going to index.html, the old Board, in place of v2's
// view that shows its panel.
test('tile links: v2\'s address of the view that shows the panel, with the page\'s other parameters and the panel\'s anchor', () => {
  const href = 'https://dash.test/board/v2.html?tab=tests&view=explorer&project=sample#release-notes';
  const at = CT.landing('cost', 'overview', OVERVIEW);
  assert.equal(CT.tileHref(href, 'cost', 'overview', at), 'https://dash.test/board/v2.html?tab=overview&view=cost&project=sample#panel-cost');
  assert.equal(CT.tileHref(href, 'x', 'selfheals', null), 'https://dash.test/board/v2.html?tab=selfheals&project=sample#panel-x', 'no view: the tab alone');
});

// ---- the badges, the figures, the weekly meter and the project steered ----

// Bugs it catches: Tests with no badge for a flaky or slower file (its panel says nothing needs you), and Live Floor
// with a badge for a Needs you item while no loop is paused (the mockup counts paused loops there).
test('badges: Live Floor counts the loops paused, Tests its flaky or slower files, and the others their own counts', () => {
  const run = { repo: 'a', state: 'running' }, files = [{ flaky: 1 }, { slower: true }, { flaky: 0, slower: false }, { flaky: 2, slower: true }];
  assert.deepEqual(CT.badges({ projects: [run, run], files: [{ flaky: 1 }] }), { tests: [1, 'warn'] }, 'one flaky file alone');
  assert.deepEqual(CT.badges({ projects: [run, { repo: 'b', state: 'paused' }], paused: true, files }),
    { live: [2, 'warn'], tests: [3, 'warn'] }, 'a project paused and the machine paused; three files');
  assert.deepEqual(CT.badges({ heals: 4, faults: 2, rules: 1 }), { selfheals: [4, 'info'], telemetry: [2, 'bad'], rules: [1, 'warn'] });
  assert.deepEqual(CT.badges({}), {}, 'nothing read');
  assert.deepEqual(CT.badges({ projects: 'x', files: { flaky: 1 }, heals: NaN, faults: -1, rules: '3' }), {}, 'odd data counts nothing');
  assert.deepEqual(CT.badges({ projects: [null, run], files: [null, 'x'] }), {}, 'odd items are left out');
});

// Bugs it catches: a view tab with no figure where the mockup draws one (On the Belt's count, Live Run's LIVE or Idle,
// All projects' limit), and a reader that throws taking the whole ribbon down.
test('figures: each view\'s figure from its panel\'s count, its part\'s data or Rules\' own bar, and none when not read', () => {
  const parts = { board: { queue: [1, 2], held: [3] }, rules: { open: { count: 9 } }, tests: { tests: { files: [1, 2, 3], edits: [] } },
    bench: { bench: { live: { state: 'running' } } }, machine: { dayUsd: 25 } };
  const x = (over = {}) => ({ count: (id) => ({ belt: '2 of 3', landed: '6', machine: '3' }[id] ?? null), read: (id) => parts[id] || null,
    rules: (k) => (k === 'prices' ? '2' : null), faults: 0, money: (v) => `$${v.toFixed(2)}`, ...over });
  assert.deepEqual(CT.subFigures('live', x()), { active: '2 of 3', landed: '6' });
  assert.deepEqual(CT.subFigures('queue', x()), { board: '3', issues: '9' });
  assert.deepEqual(CT.subFigures('tests', x()), { explorer: '3', history: '0' });
  assert.deepEqual(CT.subFigures('benchmarks', x()), { run: 'LIVE' });
  assert.deepEqual(CT.subFigures('benchmarks', x({ read: (id) => (id === 'bench' ? { bench: { live: null } } : null) })), { run: 'Idle' }, 'no run');
  assert.deepEqual(CT.subFigures('benchmarks', x({ read: () => null })), {}, 'the part not read: no word');
  assert.deepEqual(CT.subFigures('telemetry', x({ faults: 2 })), { health: '2', projects: '3' });
  assert.deepEqual(CT.subFigures('rules', x()), { projects: '$25.00', prices: '2' });
  assert.equal(CT.subFigures('rules', x({ read: () => ({ dayUsd: 0 }) })).projects, 'Off', 'no limit');
  assert.deepEqual(CT.subFigures('live', x({ count: () => { throw new Error('x'); } })), {}, 'a reader that throws');
  assert.deepEqual(CT.subFigures('belt3d', x()), {}, 'a destination with no views');
});

// Bug it catches: Push & Checks and Lanes with no figure, where the mockup counts the commits not pushed and the lanes
// set up (of the project the page is filtered to only); and odd data counted or throwing.
test('figures: Push & Checks counts the commits not pushed, Lanes the lanes set up in scope', () => {
  const lanes = { records: [{ repo: 'a', fast: {}, research: {} }, { repo: 'b', fast: {} }, { repo: 'c' }, null, 'x'] };
  const x = (parts, one = null) => ({ count: () => null, read: (id) => parts[id] ?? null, one });
  assert.deepEqual(CT.subFigures('live', x({ board: { unpushed: [{ card: 'c1' }, { card: 'c2' }] }, lanes })), { push: '2', lanes: '3' });
  assert.deepEqual(CT.subFigures('live', x({ board: { unpushed: [] }, lanes }, 'b')), { push: '0', lanes: '1' }, 'filtered to b');
  assert.deepEqual(CT.subFigures('live', x({ lanes }, 'z')), { lanes: '0' }, 'filtered to a project with no record');
  assert.deepEqual(CT.subFigures('live', x({ board: { unpushed: 'x' }, lanes: { records: null } })), {}, 'odd data: no figure');
  assert.deepEqual(CT.subFigures('live', x({ board: { repo: 'a' }, lanes: { records: [] } })), { lanes: '0' }, 'none read, none set up');
});

// Bug it catches: Machine Pulse's weekly meter showing one project's reading against another project's guard.
test('weekly: the first reading, against the guard of that reading\'s own project only', () => {
  const projects = [{ repo: 'b', guard: 90 }, { repo: 'a', guard: null }];
  assert.deepEqual(CT.weekly([{ repo: 'a', pct: 44.4 }], projects), { pct: 44, guard: null, repo: 'a' }, 'a has no guard: b\'s is not used');
  assert.deepEqual(CT.weekly([{ repo: 'x', pct: null }, { repo: 'b', pct: 91 }], projects), { pct: 91, guard: 90, repo: 'b' }, 'the first read');
  assert.deepEqual(CT.weekly([{ repo: null, pct: 10 }], projects), { pct: 10, guard: null, repo: null }, 'a reading of no project');
  assert.equal(CT.weekly([], projects), null);
  assert.equal(CT.weekly(null, null), null);
  assert.deepEqual(CT.weekly([{ repo: 'b', pct: 5 }], 'x'), { pct: 5, guard: null, repo: 'b' }, 'no projects read');
});

// Bug it catches: the steering bar marking a project the panels do not show (a ?repo= kept from another host, or none).
test('steered: the address\'s ?repo= when it is a project, else the one the part holds, else the first', () => {
  const repos = ['a', 'b', 'c'];
  assert.equal(CT.steered('b', repos, 'c'), 'b');
  assert.equal(CT.steered('gone', repos, 'c'), 'c', 'a ?repo= of no project');
  assert.equal(CT.steered(null, repos, 'gone'), 'a', 'the part holds no project of the host');
  assert.equal(CT.steered('a', [], 'a'), null, 'no projects');
  assert.equal(CT.steered('a', null, null), null, 'not read');
});
