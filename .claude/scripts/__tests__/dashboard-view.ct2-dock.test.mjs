// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Needs you Action Dock (parts/ct-shell.js, ct-shell.css) on v2.html's page, in jsdom: the panel in
// the dock on every view, its head (count, Expand, Close), its filters and their counts, and n, the pill, the tile
// and a jump that show and hide it. The filters' rules are checked with no page in dashboard-logic.ct2-shell.test.mjs;
// the panel's own rows and answers in the Needs you files (dashboard-view.needs*.test.mjs). Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (v2.html's page).
import assert from 'node:assert/strict';
import { read, deliver, next, full, cases, STORE, clone, iso, T0, P, trackOf, settle } from './dashboard-view.helpers.mjs';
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
