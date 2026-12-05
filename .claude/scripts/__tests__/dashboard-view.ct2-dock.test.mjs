// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Needs you Action Dock (parts/ct-shell.js, ct-shell.css) on index.html's page, in jsdom: the panel in
// the dock on every view, its head (count, Expand, Close), its filters and their counts, and n, the pill, the tile
// and a jump that show and hide it. The filters' rules are checked with no page in dashboard-logic.ct2-shell.test.mjs;
// the panel's own rows and answers in the Needs you files (dashboard-view.needs*.test.mjs), but for the Foreman's
// note on a blocked card, which is checked here at the end. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { read, deliver, next, full, cases, STORE, clone, iso, T0, P, VIEW, trackOf, settle } from './dashboard-view.helpers.mjs';
import { v2, $, key, live, two } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const dock = (w) => $(w, '#action-dock');
const filters = (w) => Array.from(dock(w).querySelectorAll('.dock-filters [data-dock-filter]'), (b) => [b.dataset.dockFilter, b.textContent, b.getAttribute('aria-pressed')]);
// The panel's groups the dock shows: each one the panel shows that no filter hides.
const groups = (w) => Array.from(dock(w).querySelectorAll('#panel-needs section.group[data-group]')).filter((g) => !g.hidden && !g.hasAttribute('data-dock-off')).map((g) => g.dataset.group);
const ALL3 = [['all', 'All3', 'true'], ['asks', 'Asks & Decisions1', 'false'], ['approvals', 'Approvals1', 'false'], ['blocked', 'Blocked1', 'false']];

// Bugs it catches: Needs you left in the grid of Live Floor (the dock empty), the dock closed or expanded at the start,
// a count or a filter that counts otherwise than the panel's groups, and the panel's head (with its collapse) drawn
// over the dock's own.
test('v2 page: Needs you is in the Action Dock, open and compact, with its count and the filters that count something', () => {
  const w = v2({ tab: 'overview' });
  deliver(w, full());
  const p = $(w, '#panel-needs');
  assert.ok(dock(w).querySelector('.dock-body').contains(p), 'the panel is in the dock');
  assert.ok(!$(w, '#grid').contains(p), 'and not in the grid');
  assert.deepEqual([dock(w).hidden, dock(w).classList.contains('expanded'), p.dataset.state], [false, false, 'ready']);
  assert.equal(dock(w).querySelector('.dock-count').textContent, '3', 'one blocked card, one waiting for a yes, one open decision');
  assert.deepEqual(filters(w), ALL3);
  assert.deepEqual(groups(w), ['decisions', 'waiting', 'blocked'], 'in the order of the mockup\'s sections');
  assert.equal(p.getAttribute('aria-hidden'), null, 'no view hides it');
  assert.equal(p.querySelector('.panel-head').hidden, true, 'the dock\'s head is its head');
});

// Bugs it catches (issue 2962): ?dock=closed ignored, so a phone picture of the page (taken by the pictures command) shows only
// the dock over it; or a page started closed whose Needs you pill no longer opens the dock. With no dock part the page
// starts open: the case above.
test('v2 page: ?dock=closed starts the dock closed, and the Needs you pill still opens it', () => {
  const w = v2({ query: '?tab=overview&dock=closed' });
  deliver(w, full());
  assert.deepEqual([dock(w).hidden, $(w, '#pill-needs').getAttribute('aria-expanded')], [true, 'false'], 'closed at the start');
  $(w, '#pill-needs').click();
  assert.deepEqual([dock(w).hidden, $(w, '#pill-needs').getAttribute('aria-expanded')], [false, 'true'], 'the pill opens it');
  assert.match(w.location.search, /[?&]dock=closed(&|$)/, 'the part is not written back as the dock opens');
});

// Bug it catches (issue 2962): a dock part other than closed (the one shots' callers give to picture the list) that
// closes the dock.
test('v2 page: ?dock=open starts the dock open', () => {
  const w = v2({ query: '?tab=overview&dock=open' });
  deliver(w, full());
  assert.deepEqual([dock(w).hidden, $(w, '#pill-needs').getAttribute('aria-expanded')], [false, 'true']);
});

// Bugs it catches: the Expand toggle that does not widen the dock or say the way back, and the widths, the phone rule
// or the 3D full-screen guard not as the mockup draws them (M311, M353).
test('v2 page: Expand widens the dock and Compact makes it narrow again; the stylesheet has the mockup\'s widths', () => {
  const w = v2({ tab: 'overview' });
  deliver(w, full());
  const b = $(w, '#dock-expand-btn');
  assert.deepEqual([b.getAttribute('aria-label'), b.textContent.trim()], ['Expand dock', 'Expand']);
  b.click();
  assert.deepEqual([dock(w).classList.contains('expanded'), b.getAttribute('aria-label'), b.textContent.trim()], [true, 'Compact dock', 'Compact']);
  b.click();
  assert.equal(dock(w).classList.contains('expanded'), false);
  // jsdom lays nothing out: the widths and the stacking are stylesheet rules, so the rules are what can be checked.
  const css = read('ct-shell.css');
  assert.match(css, /\.action-dock \{ width: 420px;[^}]*z-index: 38;/, 'compact, and under the 3D full screen (z-index 40 and over)');
  assert.match(css, /\.action-dock\.expanded \{ width: min\(760px, 68vw\); \}/);
  assert.match(css, /@media \(max-width: 860px\) \{\n {2}\.action-dock, \.action-dock\.expanded \{ position: fixed;[^}]*width: min\(440px, 95vw\);/);
  assert.doesNotMatch(css, /#dock-expand-btn[^{]*\{[^}]*display: none/, 'the Expand button stays at every width');
});

// Bug it catches: the dock on a view of another tab showing the part of the snapshot before (app.js draws the panels of
// the tab in view alone), so a card blocked while Tests was in view never showed in it.
test('v2 page: on Tests the dock draws each new snapshot\'s Needs you', () => {
  const w = v2({ tab: 'tests' });
  deliver(w, full());
  assert.equal(w.DASH_APP.tab, 'tests');
  assert.deepEqual(groups(w), ['decisions', 'waiting', 'blocked']);
  const d = full();
  d.panels.needs.data.cards.blocked.push({ repo: 'sample', card: 'c9-14', issue: 14, title: 'Second break', reason: 'tests failed twice', since: '2026-11-09T16:50:00Z' });
  next(w, d);
  assert.ok(dock(w).querySelector('#panel-needs [data-group="blocked"] li[data-key="blocked:c9-14"]'), 'the new blocked card');
  assert.equal(dock(w).querySelector('.dock-count').textContent, '4');
});

// Bugs it catches: n, the pill, the tile or Close that do not hide and show the dock, a jump to Needs you (app.goTo)
// that moves the view in place of showing the dock, n typed in a field, and the focus left in a hidden dock.
test('v2 page: n, the pill, the Needs you tile and Close hide and show the dock; a jump shows it and keeps the view', () => {
  const w = v2({ query: '?tab=tests' });
  deliver(w, full());
  const shown = () => !dock(w).hidden;
  key(w, 'n');
  assert.equal(shown(), false, 'n hides it');
  key(w, 'n');
  assert.deepEqual([shown(), w.document.activeElement], [true, $(w, '#panel-needs')], 'n shows it, with the focus on the panel');
  $(w, '#dock-close-btn').click();
  assert.deepEqual([shown(), w.document.activeElement], [false, $(w, '#pill-needs')], 'Close: the focus goes to the pill');
  assert.equal($(w, '#pill-needs').getAttribute('aria-expanded'), 'false', 'the pill says the dock is hidden');
  $(w, '#pill-needs').click();
  assert.deepEqual([shown(), $(w, '#pill-needs').getAttribute('aria-expanded')], [true, 'true'], 'the pill shows it');
  $(w, '#stats a[data-stat="needs"]').click();
  assert.equal(shown(), false, 'the tile hides it');
  const field = w.document.createElement('input');
  w.document.body.append(field);
  key(w, 'n', field);
  assert.equal(shown(), false, 'n typed in a field');
  w.DASH_APP.core((app) => { app.goTo('needs'); return {}; });
  assert.deepEqual([shown(), w.DASH_APP.tab, new URL(w.location.href).searchParams.get('tab')], [true, 'tests', 'tests'], 'a jump shows it on the view in place');
});

// Bug it catches: on a phone with Needs you at 0 the dock's Close that sends the focus elsewhere than the pill, which
// now stays in the row at 0 (issue 2959), so the keyboard user loses the control that opened the dock.
test('v2 page: on a phone with Needs you at 0 the dock\'s Close gives the focus back to the pill', () => {
  const none = full();
  Object.assign(none.panels.needs.data.cards, { waiting: [], blocked: [], opened: [], asks: [] });
  const w = v2({ tab: 'overview', width: 700 });
  deliver(w, none);
  assert.ok($(w, '#pill-needs').classList.contains('zero'), 'the pill is at 0');
  $(w, '#dock-close-btn').focus();
  $(w, '#dock-close-btn').click();
  assert.deepEqual([dock(w).contains(w.document.activeElement), w.document.activeElement.id], [false, 'pill-needs']);
});

// Bugs it catches: a filter that hides no group, or hides the groups of its own kind; the focus lost from the filter
// clicked (its button drawn anew); a filter left on once its last item is answered, which shows no group at all; and
// the focus dropped to the page when that filter's button goes (review E5), in place of on All.
test('v2 page: a filter shows its groups alone, keeps the focus, and goes back to All when its kind is empty', () => {
  const w = v2({ tab: 'overview' });
  deliver(w, full());
  dock(w).querySelector('[data-dock-filter="blocked"]').focus();
  dock(w).querySelector('[data-dock-filter="blocked"]').click();
  assert.deepEqual(groups(w), ['blocked']);
  assert.equal(w.document.activeElement.dataset.dockFilter, 'blocked', 'the focus stays on the filter');
  assert.deepEqual(filters(w).map((f) => f[2]), ['false', 'false', 'false', 'true']);
  const d = full();
  d.panels.needs.data.cards.blocked = [];
  next(w, d);
  assert.deepEqual(filters(w), [['all', 'All2', 'true'], ['asks', 'Asks & Decisions1', 'false'], ['approvals', 'Approvals1', 'false']]);
  assert.deepEqual(groups(w), ['decisions', 'waiting']);
  assert.equal(w.document.activeElement, dock(w).querySelector('[data-dock-filter="all"]'), 'the focus goes to All');
});

// Bug it catches: a layout index.html keeps with Needs you collapsed folding the panel in the dock, which has no
// collapse to open it.
test('v2 page: Needs you collapsed on index.html is open in the dock', () => {
  const tabs = { overview: { collapsed: ['needs'] } };
  const w = v2({ tab: 'overview', store: { [STORE]: JSON.stringify({ tabs }) } });
  deliver(w, full());
  const p = $(w, '#panel-needs');
  assert.deepEqual([p.querySelector('.panel-body').hidden, p.dataset.state], [false, 'ready']);
  assert.ok(p.querySelector('[data-group="blocked"] li[data-key="blocked:c2-13"]'), 'its rows are drawn');
});

// Bugs it catches: the blocked and waiting rows in the dock without their Settings and Pick for me (cardFoot), their
// Done when, or the blocked card's six steps; or the blocked row without its Retry and Close, as on index.html (review
// E6: a foot with its seats alone passed when Done when was not drawn).
test('v2 page: the dock\'s blocked and waiting rows keep their buttons, seats, steps and Done when', () => {
  const w = v2({ tab: 'tests' }), d = full(), b = d.panels.board.data;
  b.waiting[0].doneWhen = { items: 3, met: 3, failed: [] };
  b.blocked[0].doneWhen = { items: 4, met: 1, failed: [] };
  d.panels.needs.data.cards.blocked[0].track = trackOf('++!...', 'review 1 failed');
  deliver(w, d);
  const row = (g) => dock(w).querySelector(`[data-group="${g}"] li[data-key]`), blocked = row('blocked'), waiting = row('waiting');
  const foot = (li) => [!!li.querySelector('.board-foot [data-act="seats"]'), !!li.querySelector('.board-foot [data-act="seats-pick"]'),
    (li.querySelector('.board-foot .board-donewhen') || { textContent: '' }).textContent.trim()];
  assert.ok(blocked.querySelector('[data-act="retry"]') && blocked.querySelector('[data-act="close"]'), 'Retry and Close');
  assert.deepEqual(foot(blocked), [true, true, 'Done when: 1 of 4 met'], 'the blocked card\'s Settings, Pick for me and Done when');
  assert.deepEqual(foot(waiting), [true, true, 'Done when: 3 of 3 met'], 'the waiting card\'s Settings, Pick for me and Done when');
  assert.equal(blocked.querySelectorAll('ol.track6 > li.step6').length, 6, 'the blocked card\'s six steps');
});

// Bugs it catches (review E1): the dock with the panel's own group titles ("Cards that ask you", "Waiting for your
// yes") in the panel's order, not the mockup's sections (M7401-7408) and their counts; and each alert kind as a section
// of its own, not the one counted System & Queue Alerts with its kinds under it.
test('v2 page: the dock draws the mockup\'s sections, in order, each with its count; the alerts are one section', () => {
  const w = v2({ tab: 'overview' }), d = full(), n = d.panels.needs.data;
  n.cards.asks = [{ repo: 'sample', card: 'c7-14', issue: 14, name: null, title: 'Export page', question: 'Which format?', options: ['CSV', 'JSON'], since: iso(T0 - 300000) }];
  n.entries = { shutDeps: [{ repo: 'sample', issue: 4, title: 'Waits on a shut issue', reason: '#3 is closed' }],
    pick: [{ repo: 'sample', issue: 5, title: 'No pick', reason: 'no judge' }, { repo: 'sample', issue: 6, title: 'No pick too', reason: 'no judge' }] };
  deliver(w, d);
  const body = dock(w).querySelector('#panel-needs .panel-body');
  const shown = Array.from(body.children).filter((x) => !x.hidden && (x.matches('.dock-sec') || x.matches('section.group')));
  assert.deepEqual(shown.map((x) => (x.matches('.dock-sec') ? x.textContent : x.dataset.group)), ['Active Asks1', 'asks', 'Open Decisions1', 'decisions',
    'Approve visible change1', 'waiting', 'Blocked cards1', 'blocked', 'System & Queue Alerts3', 'shutDeps', 'pick']);
  const titled = shown.filter((x) => x.matches('section.group[data-dock-alert]')).map((x) => x.dataset.group);
  assert.deepEqual(titled, ['shutDeps', 'pick'], 'only the alert kinds keep their own titles (ct-shell.css)');
  dock(w).querySelector('[data-dock-filter="alerts"]').click();
  const heads = Array.from(body.querySelectorAll('.dock-sec')).filter((x) => !x.hidden && !x.hasAttribute('data-dock-off')).map((x) => x.dataset.dockSec);
  assert.deepEqual(heads, ['alerts'], 'a filter hides the heads of the other sections');
});

// Bug it catches (review F1): with an active ask, a waiting card and two alert kinds, the dock drew each section's head
// as a loose line beside its groups, not each section as one bordered deck (M6850-6862), with one deck for both alert
// kinds; and a deck left open, or closed early, once its last group was gone.
test('v2 page: each dock section is one deck from its head to its last group shown, the alerts in one', () => {
  const w = v2({ tab: 'overview' }), d = full(), n = d.panels.needs.data;
  n.cards.asks = [{ repo: 'sample', card: 'c7-14', issue: 14, name: null, title: 'Export page', question: 'Which format?', options: ['CSV', 'JSON'], since: iso(T0 - 300000) }];
  n.cards.blocked = []; n.decisions = [];
  n.entries = { shutDeps: [{ repo: 'sample', issue: 4, title: 'Waits on a shut issue', reason: '#3 is closed' }],
    pick: [{ repo: 'sample', issue: 5, title: 'No pick', reason: 'no judge' }] };
  deliver(w, d);
  const body = dock(w).querySelector('#panel-needs .panel-body');
  // Each shown deck as [its section, the groups in it, the group that closes it].
  const decks = () => Array.from(body.querySelectorAll(':scope > .dock-sec')).filter((x) => !x.hidden).map((x) => {
    const gs = Array.from(body.querySelectorAll(`:scope > section.group[data-dock-in="${x.dataset.dockSec}"]`)).filter((g) => !g.hidden);
    return [x.dataset.dockSec, gs.map((g) => g.dataset.group), gs.filter((g) => g.hasAttribute('data-dock-end')).map((g) => g.dataset.group)];
  });
  assert.deepEqual(decks(), [['asks', ['asks'], ['asks']], ['waiting', ['waiting'], ['waiting']], ['alerts', ['shutDeps', 'pick'], ['pick']]]);
  d.panels.needs.data.entries = { shutDeps: n.entries.shutDeps };
  next(w, d);
  assert.deepEqual(decks().at(-1), ['alerts', ['shutDeps'], ['shutDeps']], 'the last alert kind gone: the deck closes on the one left');
  // jsdom lays nothing out: the deck's borders are stylesheet rules, so the rules are what can be checked.
  const css = read('ct-shell.css');
  assert.match(css, /\.action-dock \.dock-sec \{[^}]*border: 1px solid var\(--border\); border-bottom: 0;/, 'the head opens the deck');
  assert.match(css, /\.action-dock \.group\[data-dock-in\] \{[^}]*border-width: 0 1px;/, 'its groups are its sides');
  assert.match(css, /\.action-dock \.group\[data-dock-in\]\[data-dock-end\] \{ border-bottom-width: 1px;/, 'its last group closes it');
});

// Bug it catches: the dock's first draw put its sections after the line that says the snapshot is behind (.behind),
// and the next draw moved that line to the end: it jumped from the top of the dock to the bottom on a refresh.
test('v2 page: the dock keeps the snapshot-behind line under its sections on the first draw and the next', () => {
  const w = v2({ tab: 'overview' }), d = full();
  d.panels.needs.data.behind = [{ repo: 'sample', at: iso(T0 - 120000) }];
  deliver(w, d);
  const body = dock(w).querySelector('#panel-needs .panel-body');
  const order = () => Array.from(body.children).filter((x) => x.matches('.behind, .dock-sec, section.group')).map((x) => (x.matches('.behind') ? 'behind' : 'section'));
  const last = (when) => {
    const o = order();
    assert.deepEqual([o.includes('section'), o.at(-1)], [true, 'behind'], `${when}: ${o.join(' ')}`);
  };
  last('first draw');
  d.panels.needs.data.cards.blocked[0].title = 'A changed title';
  next(w, d);
  last('a changed snapshot, still behind');
});

// Bug it catches (review E4): Later draws the Issues from others group alone, so the External filter still counted
// the project put off and stayed on over an empty dock body until the next snapshot.
test('v2 page: Later counts External again at once, and the filter goes back to All', () => {
  const w = v2({ tab: 'overview' }), d = full();
  d.panels.needs.data.cards.opened = [{ repo: 'sample', issue: 31, title: 'An idea', url: `${P}/31`, by: { login: 'someone', role: 'outside' } }];
  deliver(w, d);
  assert.equal(dock(w).querySelector('.dock-count').textContent, '4');
  dock(w).querySelector('[data-dock-filter="external"]').click();
  assert.deepEqual(groups(w), ['opened']);
  dock(w).querySelector('[data-group="opened"] [data-act="walk-later"]').click();
  assert.deepEqual(filters(w), ALL3, 'no External filter, and All is on');
  assert.equal(dock(w).querySelector('.dock-count').textContent, '3');
  assert.deepEqual(groups(w), ['decisions', 'waiting', 'blocked']);
});

// The live feed's snapshot holds the parts of the project it was opened for alone; the server answers GET part from d.
function feedOf(d, repos) {
  const c = clone(d), others = (k) => Object.fromEntries(repos.slice(1).map((r) => [r, JSON.parse(JSON.stringify(c.panels[k].data).replaceAll('"sample"', `"${r}"`))]));
  const held = Object.fromEntries(['board', 'rules', 'tests'].map((k) => [k, others(k)]));
  for (const k of ['board', 'rules', 'tests']) Object.assign(c.panels[k].data, { repos, others: {} });
  c.revs = Object.fromEntries(Object.keys(c.panels).map((k) => [k, 1]));
  c.revsRun = 'run-1';
  const body = (url) => {
    const q = new URLSearchParams(url.slice(url.indexOf('?') + 1)), ids = { overview: ['board', 'rules'], tests: ['tests'] }[q.get('tab')];
    return ids ? { panels: Object.fromEntries(ids.map((k) => [k, { error: null, data: { ...held[k][q.get('repo')], repos, others: {} } }])) } : null;
  };
  return [c, body];
}

// Bugs it catches: on Tests, Scope at another project asked for the Tests part alone (review E2), so the dock's
// waiting and blocked rows of that project had no Settings, Pick for me or Done when (cardFoot found no record of them
// in the Board's part); and the dock's head without the project Scope shows (review E3, the mockup's M7374).
test('v2 page: on Tests, Scope at another project asks for its Board part; the dock\'s rows get their seats, and its head names the project', async () => {
  const d = two(), n = d.panels.needs.data;
  d.panels.board.data.blocked[0].doneWhen = { items: 2, met: 1, failed: [] };
  n.cards.waiting = [{ ...n.cards.waiting[0], repo: 'widgetshop' }];
  n.cards.blocked = [{ ...n.cards.blocked[0], repo: 'widgetshop' }];
  const [snapshot, body] = feedOf(d, ['sample', 'widgetshop']);
  const w = live({ tab: 'tests' }, snapshot);
  w.partBody = body;
  assert.equal(dock(w).querySelector('.dock-scope').textContent, '', 'every project: no project in the head');
  $(w, '#pill-scope').click();
  $(w, '#scope-pop [data-project="widgetshop"]').click();
  assert.ok((w.partAsks || []).includes('part?repo=widgetshop&tab=overview'), `the Board part is asked for: ${(w.partAsks || []).join(', ')}`);
  await settle(); await settle();
  assert.equal(w.DASH_APP.tab, 'tests');
  assert.equal(dock(w).querySelector('.dock-scope').textContent, 'widgetshop');
  const blocked = dock(w).querySelector('[data-group="blocked"] li[data-key]');
  assert.ok(blocked.querySelector('.board-foot [data-act="seats"]') && blocked.querySelector('.board-foot [data-act="seats-pick"]'), 'Settings and Pick for me');
  assert.equal(blocked.querySelector('.board-foot .board-donewhen').textContent.trim(), 'Done when: 1 of 2 met');
  assert.ok(dock(w).querySelector('[data-group="waiting"] li .board-foot [data-act="seats"]'), 'the waiting card\'s Settings');
});

// Issue 1685: a blocked card the Foreman has (the snapshot's foreman note: conveyor.sh foreman note) in the dock's
// Needs you panel. The blocked cards of one record's snapshot: #13 the Foreman has (a live note), #14 waits for the
// owner's answer to the Foreman's picker, #15 has no note.
const SNAP_BLOCKED = [
  { card: 'c2-13', issue: 13, title: 'Broken build', reason: 'tests failed twice', since: iso(T0 - 900000),
    foreman: { note: 'traced run in progress, then hand land and retry', ask: false, since: iso(T0 - 300000) } },
  { card: 'c7-14', issue: 14, title: 'Second break', reason: 'tests failed twice', since: iso(T0 - 60000),
    foreman: { note: 'which of two fixes to land', ask: true, since: iso(T0 - 120000) } },
  { card: 'c8-15', issue: 15, title: 'Third break', reason: 'tests failed twice', since: iso(T0 - 60000) },
];
// #16, blocked after the snapshot's build, with the Foreman's note: its records hold it (recordsNow), and the print of
// the snapshot adds it to needsYou.blocked with fromRecords (conveyor.sh snapshot), as it does every noted card.
const FRESH = { card: 'c9-16', issue: 16, title: 'Fourth break', reason: 'tests failed twice', since: iso(T0 - 40000),
  foreman: { note: 'fix card filed', ask: false, since: iso(T0 - 35000) } };
// #17, with a note in the snapshot, retried since: the live feed's retried line names it, and its records no longer
// hold it blocked, but the next snapshot has not come.
const RETRIED = { card: 'c10-17', issue: 17, title: 'Fifth break', reason: 'tests failed twice', since: iso(T0 - 60000),
  foreman: { note: 'hand run in progress', ask: false, since: iso(T0 - 50000) } };

// The Needs you part of those cards, as the collector cuts them from the snapshot: one `dashboard.sh --publish` (its
// panels, PANELS_JQ in dashboard_panels.sh) on a live feed of that snapshot, with no host to read. Run here rather
// than written by hand: a note the collector drops (a part that leaves out foreman) must fail these cases, and only
// the collector's own run shows that. One run a worker, made when a case first asks for it, so the dock's other cases
// do not pay for it.
function collected() {
  const t = fs.mkdtempSync(path.join(os.tmpdir(), 'foreman-note-'));
  try {
    const out = path.join(t, 'out'), cache = path.join(out, 'cache'), main = path.join(t, 'main');
    for (const d of [cache, path.join(main, 'conveyor'), path.join(t, 'home'), path.join(t, 'ws'), path.join(t, 'scratch')]) fs.mkdirSync(d, { recursive: true });
    fs.writeFileSync(path.join(main, 'conveyor', 'host.json'), JSON.stringify({ host: 'devbox', ssh: 'devbox', main: '/srv/main', records: [{ repo: 'sample', main: '/srv/main' }] }));
    const now = iso(T0 - 30000);
    // Its records are newer than its build: they hold the three blocked still, and #16, blocked since, with its note.
    const recordsNow = { waiting: [], blocked: [...SNAP_BLOCKED.map(({ card, issue, title, reason, since, foreman }) => ({ card, issue, title, reason, since, ...(foreman ? { foreman } : {}) })), FRESH] };
    const snap = { time: now, day: now.slice(0, 10), needsYou: { waiting: [], blocked: [...SNAP_BLOCKED, RETRIED, { ...FRESH, fromRecords: true }], before: [] }, recordsNewer: true, recordsNow, belt: [], queue: { next: [] }, landed: [], landedCount: 0,
      health: { time: now, loop: true, newest: now, blocked: [], waiting: [], stuck: [], unpushed: [], pushError: null, pushFailingSince: null, gh: true, ghReached: false, diskFreeKb: 500000000, builderCap: 3, models: { claude: 'claude-x', codex: 'gpt-x' } },
      cost: { today: 0, week: 0, perLanded: null, landedAfter: { 1: 0, 2: 0, 3: 0, more: 0 }, unpricedSteps: 0, cards: [] } };
    fs.writeFileSync(path.join(out, 'stream.json'), JSON.stringify({ host: 'devbox', reachable: true, error: null, records: [{ repo: 'sample', snap, retried: [{ card: RETRIED.card, issue: 17, at: now }] }], stream: { live: true, heardAt: now, since: null, error: null } }));
    const parts = { foremen: { foremen: [], error: null }, limit: { limit: { limit: null }, error: null }, decisions: { decisions: [], unsent: [], error: null }, lanes: { records: [], error: null } };
    for (const [k, v] of Object.entries(parts)) fs.writeFileSync(path.join(cache, `part-${k}.json`), JSON.stringify(v));
    const env = { ...process.env, HOME: path.join(t, 'home'), CONVEYOR_HOST_OS: 'Linux', CONVEYOR_MAIN: main, CONVEYOR_WORKSPACES: path.join(t, 'ws'), CONVEYOR_SCRATCH: path.join(t, 'scratch'), CONVEYOR_DASHBOARD_DIR: out };
    delete env.XDG_CONFIG_HOME; delete env.CONVEYOR_HOOK_FIRE_LOG;
    execFileSync('bash', [path.join(VIEW, '..', 'scripts', 'dashboard.sh'), '--publish'], { env, timeout: 30000, stdio: ['ignore', 'ignore', 'pipe'] });
    const data = JSON.parse(fs.readFileSync(path.join(out, 'data.js'), 'utf8').replace(/^window\.DASH = /, '').replace(/;\s*$/, ''));
    // The page's links come from the record's remote, which this record has none of.
    const linked = (xs) => xs.map((x) => ({ ...x, url: `${P}/${x.issue}` }));
    return { needs: linked(data.panels.needs.data.cards.blocked) };
  } finally {
    fs.rmSync(t, { recursive: true, force: true });
  }
}
let COLLECTED = null;

// The page's data with the collected blocked cards in place of the fixture's; retried: the cards the host already
// gave back (the Needs you part's retried).
function withNotes(retried = []) {
  COLLECTED ??= collected();
  const d = full();
  d.panels.needs.data.cards.blocked = COLLECTED.needs.map((x) => ({ ...x }));
  d.panels.needs.data.retried = retried;
  return d;
}
const blockedRows = (w) => Array.from(dock(w).querySelectorAll('#panel-needs [data-group="blocked"] .rows > li'));
const blockedRow = (w, card) => blockedRows(w).find((li) => li.dataset.card.split('\n')[1] === card);

test("the dock's Needs you shows a blocked card's live Foreman note with its age, after the cards that wait for the owner", () => {
  const w = v2();
  deliver(w, withNotes());
  const rows = blockedRows(w);
  assert.deepEqual(rows.map((li) => li.dataset.card.split('\n')[1]), ['c7-14', 'c8-15', 'c9-16', 'c2-13'], 'the Foreman\'s c9-16 and c2-13 come after the cards that wait for the owner');
  const [asks, none, fresh, mine] = rows;
  assert.ok(mine.classList.contains('is-foreman') && !asks.classList.contains('is-foreman') && !none.classList.contains('is-foreman'));
  assert.equal(mine.querySelector('.row-main .chip').textContent, 'Foreman has it');
  assert.equal(mine.querySelector('.foreman-note').textContent, 'Foreman: traced run in progress, then hand land and retry · 5 min ago', 'the note and its age');
  // A card blocked after the build, which the records alone hold, carries its note too.
  assert.ok(fresh.classList.contains('is-foreman'), 'c9-16, from the records, is marked the Foreman\'s');
  assert.match(fresh.querySelector('.foreman-note').textContent, /^Foreman: fix card filed · /);
  assert.equal(asks.querySelector('.row-main .chip').textContent, 'Blocked');
  assert.equal(asks.querySelector('.foreman-note.is-ask').textContent, 'Waits for your answer: which of two fixes to land · 2 min ago');
  // With no note, the row is as before: Blocked, its reason, no note.
  assert.equal(none.querySelector('.row-main .chip').textContent, 'Blocked');
  assert.equal(none.querySelector('.foreman-note'), null);
  assert.match(none.textContent, /tests failed twice/);
});

// Bug it catches: a card retried (its host gave it back, before the snapshot that drops it) still drawn with the
// Foreman's note, though the retry ended the note.
test("the dock's Needs you shows no Foreman note on a card its host already retried", () => {
  const w = v2();
  deliver(w, withNotes([{ repo: 'sample', card: 'c2-13' }]));
  const again = blockedRow(w, 'c2-13');
  assert.equal(again.querySelector('.row-main .chip').textContent, 'Retried, waiting for its turn');
  assert.equal(again.querySelector('.foreman-note'), null, 'the retried card shows no note');
  assert.ok(!again.classList.contains('is-foreman'));
});

// Bug it catches: a new Foreman note drew the row anew, so a Retry clicked once was cancelled and the focus was lost
// when the note changed. The row is kept, with its new note set in it (#1935).
test("the dock's Needs you keeps a Retry clicked once, and the focus on it, when the card's Foreman note changes", async () => {
  const w = v2();
  deliver(w, withNotes());
  const row = () => blockedRow(w, 'c2-13');
  const retry = () => row().querySelector('button[data-act="retry"]');
  const was = row();
  retry().focus();
  retry().click();
  await settle();
  assert.deepEqual(w.posts, [], 'the first click only asks');
  const d = withNotes();
  d.panels.needs.data.cards.blocked.find((x) => x.card === 'c2-13').foreman = { note: 'fix card filed', ask: false, since: iso(T0 - 10000) };
  next(w, d);
  assert.equal(row(), was, 'the row is kept through the new note');
  assert.match(row().querySelector('.foreman-note').textContent, /^Foreman: fix card filed · /);
  assert.equal(w.document.activeElement, retry(), 'the focus is on the row\'s Retry');
  retry().click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'retry', args: ['13'], repo: 'sample' } }], 'the second click retries');
});

// Bugs it catches: a card the owner held (Hold gives it back as retry does, its issue held: the retried line's held)
// kept the Foreman's note, which the Hold ended, until the next snapshot; and a held row drawn anew, which loses the
// Undo of the Hold.
test("the dock's Needs you takes the Foreman note off a card its host gave back held, in the same row", () => {
  const w = v2();
  deliver(w, withNotes());
  const row = () => blockedRow(w, 'c2-13');
  const was = row();
  // The page's next refresh asks for data.js again; next() answers that request.
  next(w, withNotes([{ repo: 'sample', card: 'c2-13', issue: 13, held: true }]));
  assert.equal(row(), was, 'the held row is the same node, so the Undo of its Hold stays');
  assert.equal(row().querySelector('.foreman-note'), null, 'the held card shows no note');
  assert.ok(!row().classList.contains('is-foreman'));
  assert.equal(row().querySelector('.row-main .chip').textContent, 'Blocked', 'held is not "Retried, waiting for its turn" nor the Foreman\'s');
});
