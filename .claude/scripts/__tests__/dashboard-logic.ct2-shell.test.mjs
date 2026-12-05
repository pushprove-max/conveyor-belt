// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's rules (parts/ct-shell-rules.js, window.CT_SHELL), with no page: the destination an address
// opens, a destination's address, the panels each view shows, the badges, the views' figures, the weekly meter, the
// project steered, the KPI tiles' links, the Needs you count in Scope, the command palette and the Action Dock's
// filters. What index.html does with
// them: dashboard-view.ct2-shell.test.mjs and dashboard-view.ct2-overlays.test.mjs.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { test } from 'node:test';

const SRC = fs.readFileSync(new URL('../../dashboard/parts/ct-shell-rules.js', import.meta.url), 'utf8');
// panels/index.js first, as the page loads it: the Benchmarks views are its list (DASH_BENCH_PAGES).
const LISTS = fs.readFileSync(new URL('../../dashboard/panels/index.js', import.meta.url), 'utf8');
const CT = (() => { const win = {}; new Function('window', LISTS)(win); new Function('window', SRC)(win); return win.CT_SHELL; })();
const TABS = { live: 'overview', queue: 'overview', belt3d: 'belt3d', tests: 'tests', selfheals: 'selfheals', benchmarks: 'bench', telemetry: 'overview', rules: 'rules' };
// The Overview tab's panels on index.html, in their order: the machine's projects panel is among them there.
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
      const u = new URL(CT.addressOf('https://dash.test/index.html', dest, sub));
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
  // #2786: with sub score the shell wrote ?view=score, so the panel never opened on the Live Run of a run going.
  assert.deepEqual(r('bench', null), { dest: 'benchmarks', sub: null }, 'tab=bench with no view: panels/bench.js picks it');
  assert.deepEqual(r('bench', 'compare'), { dest: 'benchmarks', sub: 'compare' }, 'tab=bench&view=compare');
  assert.deepEqual(r('nonsense', 'board'), { dest: 'live', sub: 'active' }, 'a tab app.js does not have');
});

// Bugs it catches: Queue and Telemetry kept Release's #release-notes when you left Live Floor (a reload then opened
// Release again); a view kept on a tab with no such view; and the filter, the sort or a walk dropped on a move.
test('routes: a destination\'s address keeps every other parameter, drops a stale hash, and keeps Rules\' view only on Rules', () => {
  const from = 'https://dash.test/index.html?tab=overview&view=release&project=sample&psort=1&walk=c1&declined=c2&notesOf=sample&repo=sample#release-notes';
  const q = new URL(CT.addressOf(from, 'queue', 'board'));
  assert.deepEqual([q.searchParams.get('tab'), q.searchParams.get('view'), q.hash], ['overview', 'board', ''], String(q));
  for (const k of ['project', 'psort', 'walk', 'declined', 'notesOf', 'repo']) assert.ok(q.searchParams.has(k), `${k} kept: ${q}`);
  assert.equal(new URL(CT.addressOf(from, 'live', 'release')).hash, '#release-notes', 'Release keeps its anchor');
  assert.equal(new URL(CT.addressOf(from, 'telemetry', 'cost')).hash, '', 'Telemetry drops it');
  const b3 = new URL(CT.addressOf(from, 'belt3d', null));
  assert.deepEqual([b3.searchParams.get('tab'), b3.searchParams.has('view')], ['belt3d', false], String(b3));
  const rules = 'https://dash.test/index.html?tab=rules&view=prices';
  assert.equal(new URL(CT.addressOf(rules, 'rules', null)).searchParams.get('view'), 'prices', 'staying on Rules keeps its view');
  assert.equal(new URL(CT.addressOf('https://dash.test/index.html?tab=tests&view=explorer', 'rules', null)).searchParams.has('view'), false, 'a Tests view is no Rules view');
  assert.equal(CT.addressOf(rules, 'nowhere', 'x'), rules, 'not a destination: the address as it was');
});

// Bug it catches: a link with a destination's key for its tab (?tab=benchmarks, ?tab=queue) opened Live Floor, as
// app.js has no tab of that name; and such a link with a view the destination has not kept it, or lost the other
// parameters.
test('routes: a destination\'s key in ?tab= gives that destination\'s own address, which opens it; any other tab gives none', () => {
  const at = (q) => CT.destAddress(`https://dash.test/index.html${q}`);
  const opens = (href) => { const u = new URL(href); return CT.route(u.searchParams.get('tab'), u.searchParams.get('view'), '', {}); };
  const cmp = new URL(at('?tab=benchmarks&view=compare&repo=sample'));
  assert.deepEqual([cmp.searchParams.get('tab'), cmp.searchParams.get('view'), cmp.searchParams.get('repo')], ['bench', 'compare', 'sample'], String(cmp));
  assert.deepEqual(opens(cmp), { dest: 'benchmarks', sub: 'compare' });
  assert.equal(new URL(at('?tab=benchmarks&view=prices')).searchParams.has('view'), false, 'a view of another destination: none, the panel picks');
  assert.deepEqual(opens(at('?tab=queue')), { dest: 'queue', sub: CT.firstSub('queue') }, 'Queue, not Live Floor');
  assert.deepEqual(opens(at('?tab=telemetry&view=cost')), { dest: 'telemetry', sub: 'cost' });
  for (const q of ['', '?tab=', '?tab=bench&view=compare', '?tab=rules', '?tab=nowhere', '?tab=__proto__']) assert.equal(at(q), null, q);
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
  // Bug: a jump that asked for Rules › Lanes (Needs you's View in Lanes) landed on the first view of the Rules panel,
  // Rules, which hides the lane planner. A view asked for that does not show the panel, is not one, or is none, lands
  // as before.
  const rp = ['machine-all', 'rules', 'rules-prices'];
  assert.deepEqual(CT.landing('rules', 'rules', rp, 'lanes'), { dest: 'rules', sub: 'lanes' }, 'the view asked for');
  assert.deepEqual(CT.landing('rules-prices', 'rules', rp, 'prices'), { dest: 'rules', sub: 'prices' });
  for (const v of ['prices', 'nope', '', null, undefined, ['lanes']]) assert.deepEqual(CT.landing('rules', 'rules', rp, v), { dest: 'rules', sub: 'rules' }, `asked ${JSON.stringify(v)}`);
  assert.deepEqual(CT.landing('lanes', 'overview', ids, 'lanes'), { dest: 'live', sub: 'lanes' }, 'Live Floor\'s Lanes, on its own tab');
  assert.deepEqual(CT.landing('rules', 'rules', rp, 'active'), { dest: 'rules', sub: 'rules' }, 'a view of another tab\'s destination');
});

// Bugs it catches: Telemetry's Performance and Machine Tuning views showing the Health panel's Status tab, and a view
// where the panel is hidden keeping Performance open, so its live reads ran on with no one to see them.
test('healthTab: Performance and Machine Tuning show their tabs of Health; every other view shows Status', () => {
  assert.deepEqual(['health', 'perf', 'tuning', 'projects'].map((s) => CT.healthTab('telemetry', s)), ['status', 'perf', 'tuning', 'status']);
  assert.equal(CT.healthTab('live', 'perf'), 'status', 'a view of the same key on another destination');
  assert.equal(CT.healthTab('telemetry', null), 'status', 'no view');
  assert.equal(CT.healthTab(undefined, undefined), 'status', 'nothing read');
});

// Bugs it catches: Test Map & Suite Speed and Edits, Removed & Actions drawing the whole Tests panel, the same as File
// Explorer; Commit Patterns drawing more than its box, or another Tests view drawing the box; and a view or
// destination it does not know taking a part list (the Tests panel then drew less than all).
test('testsParts: each Tests view of the Tests panel has its own parts; any other view has none (every part)', () => {
  assert.deepEqual(['explorer', 'patterns', 'map', 'history'].map((s) => CT.testsParts('tests', s)), [['table'], ['patterns'], ['map'], ['history']]);
  assert.deepEqual(['diffscan', 'settings', null, '', 'toString'].map((s) => CT.testsParts('tests', s)), [null, null, null, null, null], 'a view without the panel, or none');
  assert.equal(CT.testsParts('benchmarks', 'map'), null, 'a view of the same key on another destination');
  assert.equal(CT.testsParts(undefined, undefined), null, 'nothing read');
});

// Bug it catches: a KPI tile opened with a key held (a new tab) going to its tab with no view, in place of v2's
// view that shows its panel.
test('tile links: v2\'s address of the view that shows the panel, with the page\'s other parameters and the panel\'s anchor', () => {
  const href = 'https://dash.test/board/index.html?tab=tests&view=explorer&project=sample#release-notes';
  const at = CT.landing('cost', 'overview', OVERVIEW);
  assert.equal(CT.tileHref(href, 'cost', 'overview', at), 'https://dash.test/board/index.html?tab=overview&view=cost&project=sample#panel-cost');
  assert.equal(CT.tileHref(href, 'x', 'selfheals', null), 'https://dash.test/board/index.html?tab=selfheals&project=sample#panel-x', 'no view: the tab alone');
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
  // Rules › Lanes says the cards at once its bar counts (issue 2789), one card as one.
  assert.deepEqual(['3', '1'].map((n) => CT.subFigures('rules', x({ rules: (k) => (k === 'lanes' ? n : null) })).lanes), ['3 cards', '1 card']);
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

// ---- the Needs you count in Scope and the command palette (issue 2776) ----

// Bug it catches: the Needs you count taking a card of a project Scope leaves out (the read given the uncut part).
test('needsCount: the tile read over each part as its panel shows it; null when the tile reads no count', () => {
  const parts = { needs: { cards: [{ repo: 'a' }, { repo: 'b' }, { repo: 'a' }] }, board: null };
  const read = (part) => ({ value: part('needs') ? part('needs').cards.length : null });
  const only = (repo) => (id, d) => ({ ...d, cards: d.cards.filter((c) => c.repo === repo) });
  const part = (id) => parts[id];
  assert.equal(CT.needsCount(read, part, only('a')), 2);
  assert.equal(CT.needsCount(read, part, only('gone')), 0, 'a project with none');
  assert.equal(CT.needsCount(read, part, (id, d) => d), 3, 'every project: the part as it is');
  assert.equal(CT.needsCount(read, () => null, only('a')), null, 'not read: no part is cut');
  assert.equal(CT.needsCount(() => { throw new Error('x'); }, part, only('a')), null, 'a read that throws');
  assert.equal(CT.needsCount(() => ({ value: Number.NaN }), part, only('a')), null);
});

// Bugs it catches: a strip scrolled to put the active button at its left edge or past it (cut under the name), a
// negative scroll for a button near the start, and a box that was not read (no layout) moving the strip.
test('navLeft: the scroll that puts the button in the strip\'s middle, 0 at least; unchanged for a box not read', () => {
  const nav = { left: 100, width: 300 };
  assert.equal(CT.navLeft(nav, { left: 500, width: 100 }, 0), 300, 'centre 550 to the strip\'s 250');
  assert.equal(CT.navLeft(nav, { left: 200, width: 100 }, 300), 300, 'in the middle already');
  assert.equal(CT.navLeft(nav, { left: 100, width: 80 }, 40), 0, 'near the start: 0, not -70');
  assert.equal(CT.navLeft(nav, null, 40), 40, 'no button');
  assert.equal(CT.navLeft({ left: 100 }, { left: 500, width: 100 }, 40), 40, 'a strip with no width');
});

// Bug it catches: a palette with no entry for a view the issue names, an entry that opens no view of the shell, or
// matches that leave out a group's word or show more than the list holds.
test('palette: an entry for each view of each destination and the named ones; matches by label or group, 16 at most', () => {
  for (const e of CT.PALETTE.filter((x) => x.dest)) assert.ok(CT.destOf(e.dest) && (e.sub === null ? !CT.subsOf(e.dest).length : CT.subOf(e.dest, e.sub)), e.label);
  const labels = CT.PALETTE.map((e) => e.label);
  for (const l of ['Tests › Commit Patterns', 'Tests › Diff Scan', 'Rules › All projects', 'Rules › Lanes', '3D View', 'Self-heals']) assert.ok(labels.includes(l), l);
  assert.equal(new Set(labels).size, labels.length, 'no label twice');
  assert.ok(!labels.some((l) => /Login Preview/.test(l)), 'the Account entry leaves out the demo that is not built');
  assert.deepEqual(CT.paletteHits(CT.PALETTE, '  DIFF ').map((e) => e.label), ['Tests › Diff Scan'], 'any case, spaces cut');
  assert.deepEqual(CT.paletteHits(CT.PALETTE, 'prefs').map((e) => e.act), ['theme', 'density'], 'by group');
  assert.equal(CT.paletteHits(CT.PALETTE, '').length, 16);
  assert.equal(CT.paletteHits(CT.PALETTE, null, 3).length, 3);
  assert.deepEqual(CT.paletteHits(null, 'x'), []);
  assert.deepEqual(CT.paletteHits([null, { label: 'Two' }, { group: 'x' }], 't').map((e) => e.label), ['Two'], 'an entry with no label is left out');
});

// Bug it catches: a card whose title has a `code` span not found by the words the palette shows for it (no
// backticks: ct-overlays.js draws the span as code), as the search read the backtick between "⌘K" and "palette".
test('paletteHits: a label is matched as the palette shows it, with no backticks', () => {
  const card = { label: '#2776 Overlay manager and `⌘K` palette', group: 'On the belt · sample' };
  assert.deepEqual(CT.paletteHits([card, { label: 'Other' }], '⌘K palette'), [card], 'query "⌘K palette"');
  assert.deepEqual(CT.paletteHits([card], 'and ⌘K'), [card], 'query "and ⌘K"');
});

// Bug it catches: a palette with no card on the belt or Rules group (the mockup has both), an entry that opens neither,
// or one drawn from a card or a group with a field missing ("#undefined"); a card labelled "#<issue>" in place of the
// Board's label of it (ref: app-text.js issueLabel, which names a card of issue 0 by its snapshot name, not "#0").
test('paletteEntries: the entries, then each card on the belt, then each Rules group; odd ones left out', () => {
  const cards = [{ repo: 'sample', card: 'c1-57', issue: 57, title: 'Rebuild' }, { repo: 'shop', card: 'c4-5', issue: 5, title: 'Plugin' },
    null, { repo: 'sample', card: 'c2-9', issue: '9', title: 'Text issue' }, { repo: 'sample', card: '', issue: 3, title: 'No card' }, { repo: 'sample', card: 'c3-3', issue: 3 },
    { repo: 'sample', card: 'c5-0', issue: 0, name: 'Main is red (abc1234)', title: 'Fix main' }, { repo: 'sample', card: 'c6-x', issue: -1, title: 'Below zero' }];
  const groups = [{ key: 'belt', name: 'Belt & lanes' }, { key: 'testing', name: 'Testing & checks' }, { key: 'x' }, 'belt'];
  const ref = (c) => c.name || `#${c.issue}`;
  const out = CT.paletteEntries(CT.PALETTE, cards, groups, ref), added = out.slice(CT.PALETTE.length);
  assert.deepEqual(out.slice(0, CT.PALETTE.length), CT.PALETTE, 'the views and actions first');
  assert.deepEqual(added, [
    { label: '#57 Rebuild', ref: '#57', title: 'Rebuild', group: 'On the belt · sample', dest: 'live', sub: 'active', card: 'sample:c1-57' },
    { label: '#5 Plugin', ref: '#5', title: 'Plugin', group: 'On the belt · shop', dest: 'live', sub: 'active', card: 'shop:c4-5' },
    { label: 'Main is red (abc1234) Fix main', ref: 'Main is red (abc1234)', title: 'Fix main', group: 'On the belt · sample', dest: 'live', sub: 'active', card: 'sample:c5-0' },
    { label: 'Rule Group: Belt & lanes', group: 'Rules', dest: 'rules', sub: 'rules', set: 'belt' },
    { label: 'Rule Group: Testing & checks', group: 'Rules', dest: 'rules', sub: 'rules', set: 'testing' },
  ]);
  for (const e of added) assert.ok(CT.subOf(e.dest, e.sub), `${e.label} opens a view of the shell`);
  assert.deepEqual(CT.paletteEntries(CT.PALETTE, undefined, null, ref), CT.PALETTE, 'no Belt part read, no Rules panel');
  assert.deepEqual(CT.paletteEntries(null, [], {}, ref), [], 'empty');
  assert.deepEqual(CT.paletteHits(out, '#5 ').map((e) => e.card), ['sample:c1-57', 'shop:c4-5'], 'found by its # number');
  assert.deepEqual(CT.paletteHits(out, 'main is red').map((e) => e.card), ['sample:c5-0'], 'found by its snapshot name');
});

// ---- the Action Dock's filters ----

// Bugs it catches: a group of Needs you counted under no filter (a kind added to dashboard_needs.json later, so All
// is more than the filters' sum), decisions or before counted under the wrong filter, and an odd count (a string, a
// negative, a fraction) added in.
test('dockCounts: each group under one filter, a new kind under Alerts, All the sum; odd counts count nothing', () => {
  const c = CT.dockCounts({ asks: 2, decisions: 1, waiting: 1, before: 1, pipeline: 3, blocked: 4, opened: 2, tests: 1, unserved: 1, someNewKind: 2 });
  assert.deepEqual(c, { all: 18, asks: 3, approvals: 5, blocked: 4, external: 2, alerts: 4 });
  assert.deepEqual(CT.dockCounts({ blocked: '3', waiting: -1, asks: 1.5, opened: null, decisions: 0 }), { all: 0, asks: 0, approvals: 0, blocked: 0, external: 0, alerts: 0 });
  assert.deepEqual(CT.dockCounts({}), { all: 0, asks: 0, approvals: 0, blocked: 0, external: 0, alerts: 0 }, 'empty');
  assert.equal(CT.dockCounts(null), null, 'not read');
  assert.deepEqual(CT.DOCK_FILTERS.map(([k]) => k), Object.keys(c), 'one count for each filter the dock draws');
});

// Bugs it catches: a filter whose last item was answered left on (the dock then shows no group at all), a filter that
// is not one kept, and a filter that hides a group of its own kind or shows another's.
test('dockFilter and dockShows: a filter stays while it counts something, else All; it shows its own groups alone', () => {
  const c = CT.dockCounts({ blocked: 1, decisions: 1 });
  assert.deepEqual(['blocked', 'asks', 'approvals', 'all', 'toString', undefined].map((f) => CT.dockFilter(f, c)), ['blocked', 'asks', 'all', 'all', 'all', 'all']);
  assert.equal(CT.dockFilter('blocked', null), 'all', 'counts not read');
  assert.deepEqual(['blocked', 'waiting', 'decisions', 'opened', 'stopped'].map((g) => CT.dockShows('blocked', g)), [true, false, false, false, false]);
  assert.deepEqual(['blocked', 'decisions', 'stopped'].map((g) => CT.dockShows('all', g)), [true, true, true]);
  assert.deepEqual(['stopped', 'farDeps', 'asks'].map((g) => CT.dockShows('alerts', g)), [true, true, false]);
});

// Bugs it catches (review E1): the dock's sections not in the mockup's order (M7401-7408) or with their own titles
// left out; each alert kind as a section of its own, or a new kind in none; and a count that sums odd counts.
test('dockSections: the mockup\'s sections in its order, each with its groups and count; every other kind under the alerts', () => {
  const s = CT.dockSections(['stopped', 'blocked', 'waiting', 'someNewKind', 'asks', 'decisions', 'opened', 'tests'],
    { stopped: 1, blocked: 2, waiting: '1', someNewKind: 3, asks: 1.5, decisions: 1, opened: 1, tests: -1 });
  assert.deepEqual(s.map((x) => [x.key, x.title, x.n, x.groups]), [['opened', 'Issues from others', 1, ['opened']], ['asks', 'Active Asks', 0, ['asks']],
    ['decisions', 'Open Decisions', 1, ['decisions']], ['waiting', 'Approve visible change', 0, ['waiting']], ['blocked', 'Blocked cards', 2, ['blocked']],
    ['alerts', 'System & Queue Alerts', 4, ['stopped', 'someNewKind', 'tests']]]);
  assert.deepEqual(CT.dockSections(['blocked', 'blocked'], null).map((x) => [x.key, x.n, x.groups]), [['blocked', 0, ['blocked', 'blocked']]], 'counts not read: 0');
  assert.deepEqual(CT.dockSections([], { blocked: 1 }), [], 'no group, no section');
  assert.deepEqual(CT.dockSections(null, null), [], 'no groups read');
  assert.deepEqual(CT.dockSections([null, '', 7, 'pipeline'], {}).map((x) => x.key), ['pipeline'], 'a group with no key is left out');
});

// Bug it catches: t on the System theme (the first start) doing nothing, and d or t that change to a value Preferences
// does not have.
test('toggled: Theme dark and light in turn (System to Dark), Density Comfortable and Compact in turn', () => {
  assert.deepEqual(['system', 'dark', 'light', undefined].map((t) => CT.toggled('theme', t)), ['dark', 'light', 'dark', 'dark']);
  assert.deepEqual(['comfortable', 'compact'].map((t) => CT.toggled('density', t)), ['compact', 'comfortable']);
});
