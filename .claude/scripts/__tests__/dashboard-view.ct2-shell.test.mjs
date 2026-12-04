// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's shell (issue 2775: .claude/dashboard/v2.html, parts/ct-shell.js, parts/ct-shell-rules.js,
// ct-shell.css) on its page, in jsdom: the 8 destinations on ?tab= and ?view=, the 3D View's host, the strip's
// badges, pills and popovers, the alert strip, the KPI ribbon, the view ribbon, the steering bar, /?ui=v2 and the
// page's CSP. The rules it draws from are checked with no page in dashboard-logic.ct2-shell.test.mjs. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (v2.html's page).
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { VIEW, read, boot, deliver, next, full, tick, settle, cases, saved, STORE, iso, P, T0 } from './dashboard-view.helpers.mjs';
import { V2, CT, v2, snap, live, $, key, two } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const TABS = { live: 'overview', queue: 'overview', belt3d: 'belt3d', tests: 'tests', selfheals: 'selfheals', benchmarks: 'bench', telemetry: 'overview', rules: 'rules' };

// v2.html's page: dashboard-view.ct2-helpers.mjs. The loader case starts the page through v2.html's own scripts.
const query = (w) => new URL(w.location.href).searchParams;
const current = (w) => Array.from(w.document.querySelectorAll('#top-nav [aria-current="page"]'), (b) => b.dataset.nav);
const shown = (w) => Array.from(w.document.querySelectorAll('#grid > .panel'), (p) => p).filter((p) => !p.hasAttribute('data-ct-off')).map((p) => p.dataset.panel);
const nav = (w, k) => $(w, `#nav-${k}`).click();
const badge = (w, k) => { const b = $(w, `#nav-${k} .nav-badge`); return b.hidden ? null : [b.textContent, b.classList.contains('warn') ? 'warn' : b.className]; };
const machine = (over) => { const d = full(); Object.assign(d.panels.machine.data, over); return d; };

// Bug it catches: /?ui=v2 opening the old Board, or v2.html with the tab, the view or #release-notes lost; and v2.html
// or account.html with ?ui=v2 moving again.
test('/?ui=v2: the Board\'s address opens v2.html with the rest of the address; v2.html and account.html stay', () => {
  const w = boot({ query: '?ui=v2&tab=tests' });
  assert.equal(w.navigations, 1, 'index.html?ui=v2 moves');
  assert.equal(boot({ query: '?tab=tests' }).navigations, 0, 'index.html with no ?ui= stays');
  const to = w.DASH_APP.v2Address;
  assert.equal(to('https://dash.test/?ui=v2&tab=overview&view=board&project=sample#release-notes'), 'https://dash.test/v2.html?tab=overview&view=board&project=sample#release-notes');
  assert.equal(to('https://dash.test/board/index.html?ui=v2'), 'https://dash.test/board/v2.html');
  assert.equal(to('https://dash.test/v2.html?ui=v2'), null, 'v2.html stays');
  assert.equal(to('https://dash.test/account.html?ui=v2'), null, 'account.html stays');
  assert.equal(to('https://dash.test/?ui=v1'), null, 'another ui');
  assert.equal(to('https://dash.test/?tab=rules'), null, 'no ui');
  assert.equal(to('not an address'), null, 'not an address');
});

// Bugs it catches: the shell loaded after boot.js (or boot.js not starting the page), so v2.html started with no
// strip; and a file of v2.html's that throws as it loads.
test('v2.html: its own scripts, in its order, start the page with the shell round it', () => {
  const w = boot({ loader: true, page: 'v2.html', tab: 'overview' });
  assert.deepEqual(w.scriptErrors, []);
  deliver(w, full());
  assert.deepEqual(Array.from(w.document.querySelectorAll('#top-nav [data-nav]'), (b) => b.dataset.nav), CT.DESTS.map((d) => d[0]));
  assert.deepEqual([current(w), shown(w)], [['live'], ['board-loop', 'belt']]);
  // The stylesheets' order is not run in jsdom (it lays nothing out): the page's links are what can be checked.
  assert.deepEqual(Array.from(V2.matchAll(/<link rel="stylesheet" href="([^"]+)"/g), (m) => m[1]), ['app.css', 'ct-shell.css']);
});

// Bugs it catches: a destination button that opens the wrong app.js tab (the server then sends that tab's parts), Queue
// or Telemetry showing Live Floor's panels, and Back that left the panels of the destination before it in view.
test('v2 page: each of the 8 buttons opens its destination on ?tab= and ?view= with only its panels, and Back returns', async () => {
  const w = v2({ tab: 'overview' });
  deliver(w, full());
  assert.deepEqual(current(w), ['live']);
  assert.deepEqual(shown(w), ['board-loop', 'belt'], 'Live Floor: On the Belt');
  const want = { live: ['board-loop', 'belt'], queue: ['board'], telemetry: ['health'] };
  for (const [k] of CT.DESTS) {
    nav(w, k);
    assert.deepEqual([current(w), w.DASH_APP.tab, query(w).get('tab')], [[k], TABS[k], TABS[k]], `${k}: ${w.location.href}`);
    if (want[k]) assert.deepEqual(shown(w), want[k], `${k}'s panels`);
    assert.equal($(w, '#subribbon').hidden, !CT.SUBS[k], `${k}: the view ribbon`);
  }
  const back = new Promise((ok) => w.addEventListener('popstate', ok, { once: true }));
  w.history.back();
  await back;
  assert.deepEqual([current(w), w.DASH_APP.tab, shown(w)], [['telemetry'], 'overview', ['health']], `Back from Rules: ${w.location.href}`);
});

// Bugs it catches: app.js's start took ?view= out of every address but Rules', so a reload of Queue opened Live Floor;
// and a view tab of the ribbon that did not change the panels or the address.
test('v2 page: an address of Queue opens Queue at start, and a view of the ribbon shows its panels and goes in the address', () => {
  const w = v2({ query: '?tab=overview&view=board' });
  deliver(w, full());
  assert.equal(query(w).get('view'), 'board', `start kept ?view=: ${w.location.href}`);
  assert.deepEqual([current(w), shown(w)], [['queue'], ['board']]);
  $(w, '#subribbon [data-sub="forecast"]').click();
  assert.deepEqual([query(w).get('view'), shown(w)], ['forecast', ['rules-produce']]);
  assert.equal($(w, '#subribbon [data-sub="forecast"]').getAttribute('aria-selected'), 'true');
  assert.match($(w, '#subribbon .sub-fleet').textContent, /^Fleet: sample\s*\|\s*buildhost$/, 'the fleet and the host');
});

// Bug it catches: #release-notes at start opened Live Floor's first view, where the Release panel it names is hidden.
test('v2 page: #release-notes at start opens Live Floor\'s Release with the Release panel shown', () => {
  const w = v2({ query: '?tab=overview#release-notes' });
  deliver(w, full());
  assert.deepEqual([current(w), shown(w), query(w).get('view'), w.location.hash], [['live'], ['release'], 'release', '#release-notes']);
});

// Bugs it catches: a jump to a panel of another destination (a KPI tile) that focused a panel the
// destination in view hid, so nothing moved; one that took no place in Back; and a tile's first tap, which only says
// why its figure is a dash, moving the destination. The Needs you pill: dashboard-view.ct2-dock.test.mjs.
test('v2 page: a KPI tile opens the destination of its panel, with the panel shown and focused', async () => {
  const w = v2({ tab: 'overview' });
  deliver(w, full());
  const tile = $(w, '#stats a[data-stat="queued"]');
  assert.equal(tile.dataset.known, 'false', 'the fixture\'s Waiting to build is a dash');
  tile.click();
  assert.deepEqual([current(w), tile.querySelector('.stat-gap').hidden], [['live'], false], 'the first tap says why, on Live Floor');
  tile.click();
  assert.deepEqual([current(w), query(w).get('view'), shown(w)], [['queue'], 'board', ['board']]);
  assert.equal(w.document.activeElement, $(w, '#panel-board'), 'the Board panel has the focus');
  const back = new Promise((ok) => w.addEventListener('popstate', ok, { once: true }));
  w.history.back();
  await back;
  assert.deepEqual([current(w), shown(w)], [['live'], ['board-loop', 'belt']], 'Back returns to Live Floor');
});

// Bug it catches: a KPI tile opened with a key held (a new tab) going to index.html's address, the old Board, in place
// of v2's view of its panel; and that click moving the page in view.
test('v2 page: a KPI tile\'s link is v2\'s address of its panel\'s view, and a click with Ctrl held leaves the page as it was', () => {
  const w = v2({ query: '?tab=tests&project=sample' });
  deliver(w, full());
  const tile = $(w, '#stats a[data-stat="today"]'), u = new URL(tile.href);
  assert.deepEqual([u.pathname, u.searchParams.get('tab'), u.searchParams.get('view'), u.searchParams.get('project'), u.hash],
    [new URL(w.location.href).pathname, 'overview', 'cost', 'sample', '#panel-cost'], tile.href);
  const before = w.location.href;
  tile.dispatchEvent(new w.MouseEvent('click', { bubbles: true, cancelable: true, ctrlKey: true }));
  assert.deepEqual([current(w), w.location.href], [['tests'], before]);
});

// Bug it catches: app.js's own keys (1 to 6: Overview, 3D View, Rules, ...) running beside the shell's, so 3 opened Rules.
test('v2 page: keys 1 to 8 open the 8 destinations in order, and none while you type in a field', () => {
  const w = v2({ tab: 'overview' });
  deliver(w, full());
  CT.DESTS.forEach(([k], i) => {
    key(w, String(i + 1));
    assert.deepEqual([current(w), w.DASH_APP.tab], [[k], TABS[k]], `key ${i + 1}`);
  });
  const field = w.document.createElement('input');
  w.document.body.append(field);
  key(w, '1', field);
  assert.deepEqual(current(w), ['rules'], 'a key typed in a field');
});

// Bugs it catches: badges that count what the panels say needs you in place of the mockup's states: Tests with none
// for a flaky file, and Live Floor with none for a paused project.
test('v2 page: Live Floor\'s badge counts the paused project and Tests\' the flaky or slower file; Queue has none', () => {
  const w = v2({ tab: 'overview' });
  deliver(w, two());
  assert.deepEqual([badge(w, 'live'), badge(w, 'tests'), badge(w, 'queue')], [['1', 'warn'], ['1', 'warn'], null]);
  assert.equal($(w, '#nav-live').getAttribute('aria-label'), 'Live Floor: 1 paused');
});

// Bugs it catches: view tabs with no figure (On the Belt's count, Live Run's state), and Rules with no ribbon, so its
// views and the fleet were not shown, and a Rules tab that did not show its view's panel.
test('v2 page: the ribbon\'s figures, and Rules\' views in the ribbon showing Rules\' own panels', () => {
  const w = v2({ tab: 'overview' });
  deliver(w, full());
  assert.equal($(w, '#sub-active .sub-count').textContent, '2 of 3', 'the belt panel\'s own count');
  nav(w, 'benchmarks');
  assert.equal($(w, '#sub-run .sub-count').textContent, 'Idle');
  nav(w, 'rules');
  assert.equal($(w, '#subribbon').hidden, false);
  assert.deepEqual(Array.from(w.document.querySelectorAll('#subribbon [data-sub]'), (b) => b.dataset.sub), ['projects', 'rules', 'lanes', 'presets', 'setup', 'prices']);
  assert.match($(w, '#subribbon .sub-fleet').textContent, /^Fleet: sample/);
  $(w, '#sub-prices').click();
  assert.deepEqual([query(w).get('view'), $(w, '#panel-rules-prices').hasAttribute('data-view-off'), $(w, '#panel-rules').dataset.viewOff], ['prices', false, 'true']);
  assert.equal($(w, '#sub-prices').getAttribute('aria-selected'), 'true');
});

// Bug it catches: Projects & Foremen opening Rules (a jump) in place of Telemetry's own view on ?tab=overview&view=projects.
test('v2 page: Telemetry\'s Projects & Foremen is its view, with the projects panel shown and opened', () => {
  const w = v2({ tab: 'overview' });
  deliver(w, full());
  nav(w, 'telemetry');
  $(w, '#sub-projects').click();
  assert.deepEqual([current(w), query(w).get('tab'), query(w).get('view'), shown(w)], [['telemetry'], 'overview', 'projects', ['machine']]);
  assert.notEqual($(w, '#panel-machine').dataset.collapsed, 'true', 'opened');
  assert.equal($(w, '#sub-projects .sub-count').textContent, '1');
});

// Bug it catches: the address of Projects & Foremen, loaded or reloaded, showing its panel collapsed (it starts so), as
// only a click of its view tab opened it.
test('v2 page: the address of Projects & Foremen opens its panel at start', () => {
  const w = v2({ query: '?tab=overview&view=projects' });
  deliver(w, full());
  assert.deepEqual([current(w), shown(w)], [['telemetry'], ['machine']]);
  assert.notEqual($(w, '#panel-machine').dataset.collapsed, 'true', 'opened');
});

// Bug it catches: Push & Checks and Lanes with no figure on the ribbon, where the mockup counts the commits landed and
// not pushed and the lanes set up.
test('v2 page: Live Floor\'s Push & Checks counts the commits not pushed, and Lanes the lanes set up', () => {
  const d = full();
  d.panels.board.data.unpushed = [{ card: 'c1-7', issue: 7 }];
  const w = v2({ tab: 'overview' });
  deliver(w, d);
  const fig = (k) => { const c = $(w, `#sub-${k} .sub-count`); return c && c.textContent; };
  assert.deepEqual([fig('push'), fig('lanes')], ['1', '2'], 'one commit; the Fast and Research lanes');
});

// Bug it catches: a view picked by Rules' own controls (a summary tile, its search) going in the address while the
// ribbon and the shell's panels stayed on the view before.
test('v2 page: Rules\' Active preset tile on Model Prices shows Presets in the ribbon, with its panel', () => {
  const w = v2({ query: '?tab=rules&view=prices' });
  deliver(w, full());
  $(w, '[data-act="rules-tile-preset"]').click();
  assert.equal(query(w).get('view'), 'presets');
  assert.deepEqual([$(w, '#sub-presets').getAttribute('aria-selected'), $(w, '#sub-prices').getAttribute('aria-selected')], ['true', 'false']);
  assert.deepEqual([$(w, '#panel-rules-presets').hasAttribute('data-ct-off'), $(w, '#panel-rules-prices').hasAttribute('data-ct-off')], [false, true]);
});

// Bug it catches: a view tab picked with Enter (a click of the focused tab) leaving the focus on the page, as the
// ribbon is drawn anew; only the arrow keys put it back.
test('v2 page: a view tab picked from the keyboard keeps the focus on its tab', () => {
  const w = v2({ tab: 'overview' });
  deliver(w, full());
  const b = $(w, '#sub-push');
  b.focus();
  b.click();  // Enter on a focused button: its click
  assert.equal(b.isConnected, false, 'the ribbon was drawn anew');
  assert.equal(w.document.activeElement, $(w, '#sub-push'));
});

// Bug it catches: Scope shown on a host with one project (it filters nothing), and a pick or the sort that did not
// reach the address the panels read.
test('v2 page: Scope is hidden with one project; with two, its popover filters and sorts the whole Board', () => {
  const w = v2({ tab: 'overview' });
  deliver(w, full());
  assert.equal($(w, '#pill-scope').hidden, true, 'one project');
  next(w, two());
  assert.equal($(w, '#pill-scope').hidden, false, 'two projects');
  assert.equal($(w, '#pill-scope').textContent, 'Show:All projects (2)');
  $(w, '#pill-scope').click();
  assert.equal($(w, '#scope-pop').hidden, false);
  $(w, '#scope-pop [data-project="sample"]').click();
  assert.deepEqual([query(w).get('project'), $(w, '#scope-pop').hidden, $(w, '#pill-scope').textContent], ['sample', true, 'Show:sample']);
  $(w, '#pill-scope').click();
  const sort = $(w, '#scope-pop [data-act="psort"]');
  sort.checked = true;
  sort.dispatchEvent(new w.Event('change'));
  assert.equal(query(w).get('psort'), '1');
});

// Issue 2631: the page's address keeps only what the view in it shows. Two projects on the host, so Show offers a
// choice of one, and one Self-heals entry, so the Self-heals page draws.
function healsTwo() {
  const d = two(), entry = { repo: 'sample', id: 'h00000000001', card: 'c3-1', issue: 63, url: `${P}/63`, from: 'review', seen: null,
    sightings: null, area: 'area:board', time: iso(T0 - 86400000), effect: 'self-heals', why: 'a slower redraw', heal: 'wait', finding: '[P2] a.js:1 the badge is late' };
  d.panels.declined.data.heals = [{ repo: 'sample', sorted: null, days: 30, areas: [], entries: [entry], dropped: [] }];
  return d;
}
// Show (the strip's Scope popover) at repo; '' is All projects.
const showAt = (w, repo) => { $(w, '#pill-scope').click(); $(w, `#scope-pop [data-act="scope"][data-project="${repo}"]`).click(); };

// Bug it catches: Show at a project wrote ?project= and ?repo=, and Show at All projects took out ?project= only, so
// the address kept a stale ?repo=<name> that named a project no longer in view.
test('v2 page: Show at a project and back at All projects leaves neither ?project= nor ?repo= in the address', () => {
  const w = v2({ tab: 'overview' });
  deliver(w, healsTwo());
  showAt(w, 'sample');
  assert.equal(`${query(w).get('project')} ${query(w).get('repo')}`, 'sample sample', `Show at sample names it (${w.location.href})`);
  showAt(w, '');
  assert.deepEqual([query(w).has('project'), query(w).has('repo')], [false, false], `Show at All projects: ${w.location.href}`);
});

// Bug it catches: the Rules view (Onboarding & Setup: ?view=setup) stayed in the address after a switch to another
// destination, which shows no such view. 3D View has no views of its own (CT.SUBS), so its address has no ?view=.
test('v2 page: a switch from ?tab=rules&view=setup to 3D View takes ?view= out of the address', () => {
  const w = v2({ query: '?tab=rules&view=setup' });
  deliver(w, healsTwo());
  assert.equal(query(w).get('view'), 'setup', `Rules keeps its view (${w.location.href})`);
  assert.equal(CT.SUBS.belt3d, undefined, '3D View has no views');
  nav(w, 'belt3d');
  assert.equal(query(w).get('tab'), 'belt3d', w.location.href);
  assert.equal(query(w).has('view'), false, `3D View keeps no Rules view: ${w.location.href}`);
});

// Bugs it catches: the link was index.html?tab=rules&view=rules, so opened in a new tab it named no project (at All
// projects in that tab, Rules showed the project choice) and no group (Rules opened on its first group, Models, with
// the expiry setting hidden); it was view=rules&rule=healsdays, not the Automation jump the issue asks for
// (view=settings&group=automation), so ?view=settings was not read as the Rules view, nor ?group= as a group.
test('v2 page: Rules › Self-heals links to the Automation group, which holds the Self-heals expiry setting, and keeps the project Show picked', () => {
  const w = v2({ tab: 'selfheals' });
  deliver(w, healsTwo());
  const href = () => new URL(w.document.querySelector('.sh-rules').href);
  const at = (u) => Object.fromEntries(['tab', 'view', 'group', 'rule', 'project', 'repo'].map((k) => [k, u.searchParams.get(k)]));
  assert.deepEqual(at(href()), { tab: 'rules', view: 'settings', group: 'automation', rule: null, project: null, repo: null }, `All projects: ${href()}`);
  showAt(w, 'sample');
  const u = href();
  assert.deepEqual(at(u), { tab: 'rules', view: 'settings', group: 'automation', rule: null, project: 'sample', repo: 'sample' }, `Show at sample: ${u}`);
  assert.equal(u.hash, '#panel-rules', String(u));
  // The link opened as a new page: its Rules panel shows the group that holds the expiry setting.
  const fresh = v2({ query: u.search });
  deliver(fresh, healsTwo());
  const row = fresh.document.querySelector('.rules-row[data-rule="healsdays"]');
  assert.ok(row && !row.hidden && !row.closest('.rules-set').hidden, `the page at ${u.search} shows the Self-heals expiry setting`);
  assert.equal(fresh.document.getElementById('grid').dataset.rulesView, 'rules', `${u.search}: settings shows the Rules view`);
  assert.equal(query(fresh).get('group'), null, `the group is read once: ${fresh.location.href}`);
  // A key that is not a group's leaves the address and picks no group: Rules opens on its first group.
  const odd = v2({ query: '?tab=rules&view=settings&group=nope&project=sample&repo=sample' });
  deliver(odd, healsTwo());
  assert.equal(query(odd).get('group'), null, `group=nope leaves the address: ${odd.location.href}`);
  assert.equal(odd.document.querySelector('.rules-row[data-rule="healsdays"]').closest('.rules-set').hidden, true, 'group=nope does not open Automation');
});

// Bugs it catches: a steering pick that filtered the whole Board (?project=, the bar gone, Live Floor cut to one
// project); steering shown where every panel lists each project; and the one-project panels left on the project choice.
test('v2 page: steering picks Queue\'s project apart from Scope, and Filter whole Board is the filter', () => {
  const w = v2({ query: '?tab=overview&view=lanes' });
  deliver(w, two());
  assert.equal($(w, '#steer').hidden, true, 'Lanes lists every project');
  nav(w, 'queue');
  assert.equal($(w, '#steer').hidden, false, 'the Board holds one project');
  assert.match($(w, '#steer').textContent, /Single-project steering.*Queue steers one project at a time/);
  assert.equal($(w, '#steer [aria-pressed="true"]').dataset.project, 'sample', 'the project the part holds');
  assert.equal($(w, '#panel-board [data-act="pick-project"]'), null, 'the Board shows a project, not the choice');
  $(w, '#steer [data-project="widgetshop"]').click();
  assert.deepEqual([query(w).get('repo'), query(w).get('project'), $(w, '#steer').hidden], ['widgetshop', null, false]);
  assert.equal($(w, '#steer [aria-pressed="true"]').dataset.project, 'widgetshop');
  assert.equal($(w, '#pill-scope').textContent, 'Show:All projects (2)', 'Scope is as it was');
  assert.equal($(w, '#steer [data-act="steer-filter"]').textContent, 'Filter whole Board to widgetshop');
  $(w, '#steer [data-act="steer-filter"]').click();
  assert.deepEqual([query(w).get('project'), $(w, '#steer').hidden], ['widgetshop', true]);
});

// Bugs it catches: the pill saying cards building where it counts machine slots, Pause all projects sent for one
// project, a quick pause sent for the machine, a feed restart on one click, and its answer hidden with the strip while
// the feed is Live.
test('v2 page: Machine Pulse holds the machine head, a project\'s quick pause, the weekly meter and a two-click Restart feed', async () => {
  const w = live({ tab: 'overview' }, two());
  assert.match($(w, '#pill-pulse').textContent, /^Running·2 slots·\$4\.25$/);
  // The fixture's host runs the loop on a build machine: the machine head and the pill name it so.
  assert.match($(w, '#machine-head .machine-name').textContent, /^Build machine /);
  assert.equal($(w, '#pill-pulse').title, 'Build machine · 2 machine slots in use, no limit for the machine');
  $(w, '#pill-pulse').click();
  const pop = $(w, '#pulse-pop');
  assert.equal(pop.hidden, false);
  assert.ok(pop.contains($(w, '#machine-head')) && !$(w, '#machine-head').hidden, 'the machine head is in Machine Pulse');
  assert.doesNotMatch(pop.textContent, /cards building/i);
  $(w, '#machine-head [data-act="machine-pause"]').click();
  assert.deepEqual(w.posts.at(-1), { url: 'machine', body: { action: 'pause' } }, 'Pause all projects names no project');
  $(w, '#pulse-more [data-act="project-resume"][data-project="widgetshop"]').click();
  assert.deepEqual(w.posts.at(-1), { url: 'control', body: { action: 'resume', args: [], repo: 'widgetshop' } });
  await settle();
  assert.match($(w, '#pulse-more .pulse-note').textContent, /^Resumed widgetshop\./);
  assert.match(pop.textContent, /Weekly Claude limit used \(primary\)/);
  assert.equal($(w, '#alert-strip').hidden, true, 'Live: no alert');
  const restart = $(w, '#pulse-more [data-act="pulse-restart"]'), was = w.posts.length;
  restart.click();
  assert.equal(w.posts.length, was, 'one click restarts nothing');
  restart.click();
  assert.equal(w.posts.at(-1).url, 'restart', 'the second click restarts the feed');
  assert.deepEqual([$(w, '#alert-strip').hidden, $(w, '#restart-note').textContent], [false, 'Asking the build machine to restart the Board\'s feed…'], 'its answer shows');
  w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
  assert.equal(pop.hidden, true, 'Escape closes it');
});

// Bug it catches: Manage limit opening Rules on the view it was left on (Model prices), where the limit's panel is hidden.
test('v2 page: Manage limit in Machine Pulse opens Rules\' All projects view, with the limit\'s panel shown and focused', () => {
  const w = v2({ query: '?tab=rules&view=prices' });
  deliver(w, full());
  assert.equal($(w, '#panel-machine-all').dataset.viewOff, 'true', 'Model prices hides it');
  $(w, '#pill-pulse').click();
  $(w, '#pulse-more [data-act="pulse-limit"]').click();
  assert.deepEqual([query(w).get('view'), $(w, '#panel-machine-all').hasAttribute('data-view-off'), w.document.activeElement], ['projects', false, $(w, '#panel-machine-all')]);
});

// Bugs it catches: no alert while the machine is paused, the all-projects limit's line naming a spend that holds an
// estimated step (the limit counts none), or not saying how many cards finish; and no alert while the page polls.
test('v2 page: the alert strip says Machine paused, the all-projects limit\'s line, and Polling with its Restart', () => {
  const w = live({ tab: 'overview' }, full());
  assert.equal($(w, '#alert-strip').hidden, true, 'running, Live: no alert');
  snap(w, machine({ state: 'paused' }));
  assert.equal($(w, '#alert-strip').hidden, false);
  assert.match($(w, '#ct-alerts').textContent, /^Machine paused.*Pause all projects.*Resume all projects$/);
  const limit = { state: 'paused by all-projects daily limit', dayUsd: 4, todayUsd: 3.9, todayEstimate: 0, used: 2 };
  snap(w, machine(limit));
  assert.match($(w, '#ct-alerts').textContent, /Paused by the all-projects daily limit.*today's spend of every project, \$3\.90, reached 90% of the \$4\.00 all-projects daily limit\. The 2 cards running finish\./);
  assert.match($(w, '#pill-pulse').textContent, /^Limit paused/);
  snap(w, machine(Object.assign({}, limit, { todayEstimate: 1 })));
  assert.doesNotMatch($(w, '#ct-alerts').textContent, /\$3\.90/, 'a spend with an estimated step is not named');
  assert.equal($(w, '#stats a[data-stat="today"]').dataset.tone, 'warn', 'Cost today of $4.00 in the warning tone');
  snap(w, full());
  w.sources[0].emit('error');
  tick(w, 1000);
  assert.equal($(w, '#alert-strip').hidden, false, 'Polling');
  assert.match($(w, '#ct-alerts').textContent, /^Polling.*Restart the Board's feed$/);
  const b = $(w, '#ct-alerts button'), was = w.posts.length;
  b.click();
  assert.equal(w.posts.length, was, 'one click restarts nothing');
  b.click();
  assert.equal(w.posts.at(-1).url, 'restart');
});

// Bug it catches: v2.html writing its fixed layout (every panel shown, the default order, no lengths) over the layout
// index.html keeps in the same store, so a change of Theme on v2 undid the owner's hidden panels and order there.
test('v2 page: a Preferences change saves the preference and leaves index.html\'s layout as it was kept', () => {
  const tabs = { overview: { order: ['belt', 'board-loop'], hidden: ['landed'], lengths: { belt: 5 }, collapsed: ['needs'] } };
  const w = v2({ tab: 'overview', store: { [STORE]: JSON.stringify({ tabs, theme: 'light' }) } });
  deliver(w, full());
  assert.equal($(w, '#panel-landed').hidden, false, 'the layout is fixed on v2: a panel hidden on index.html shows');
  $(w, '#customize-open').click();
  const dark = $(w, '#customize-body input[name="choice-theme"][value="dark"]');
  dark.checked = true;
  dark.dispatchEvent(new w.Event('change'));
  assert.deepEqual([saved(w).tabs, saved(w).theme], [tabs, 'dark']);
});

// Bug it catches: the KPI ribbon not drawn on v2.html, or drawn with tiles of its own that count otherwise than head.js.
test('v2 page: the KPI ribbon is head.js\'s 7 tiles, with the feed mark, the time it was updated and the clock', () => {
  const w = v2({ tab: 'overview' });
  deliver(w, full());
  assert.deepEqual(Array.from(w.document.querySelectorAll('#kpi-strip #stats a.stat'), (a) => a.dataset.stat), ['today', 'week', 'per', 'belt', 'queued', 'landed', 'needs']);
  assert.ok($(w, '#kpi-strip .kpi-strip-meta #status .chip'), 'the feed mark');
  assert.match($(w, '#kpi-strip #updated').textContent, /ago$/);
});

// Bugs it catches: the 3D panel mounted outside the grid wrapper its room is measured from, its Full screen tool lost
// with the per-panel tools v2 hides, and its 1 s tick not reached through the shell's wrap of app.js's tick.
test('v2 page: 3D View mounts #panel-belt3d in the grid with its .panel-tools, and the 1 s tick measures --b3-room again', () => {
  const stub = `Element.prototype.getClientRects = function () { return [{}]; };
    Element.prototype.getBoundingClientRect = function () { return { top: 120, left: 0, right: 0, bottom: 0, width: 0, height: 0 }; };
    window.roomH = 900; Object.defineProperty(document.documentElement, 'clientHeight', { configurable: true, get: () => window.roomH });`;
  const w = v2({ tab: 'belt3d', before: stub });
  deliver(w, full());
  const p = $(w, '#panel-belt3d');
  assert.equal(p.parentElement, $(w, '#main-col > #grid'), 'in the grid wrapper');
  assert.ok(p.matches('section.panel') && p.querySelector(':scope > .panel-head > .panel-tools') && p.querySelector(':scope > .panel-body'), 'the .panel host');
  assert.ok(p.querySelector('.panel-tools .full'), 'the 3D Full screen tool');
  $(w, '#grid').style.paddingBottom = '20px';
  const stage = p.querySelector('[style*="--b3-room"]');
  assert.ok(stage, 'the stage has its room');
  stage.style.removeProperty('--b3-room');
  w.roomH = 1000;
  tick(w, 1000);
  assert.equal(stage.style.getPropertyValue('--b3-room'), '860px', '1000 - 120 above - 20 of the grid\'s bottom padding');
  const css = read('ct-shell.css');
  // The stacking is a stylesheet rule and jsdom lays nothing out: the rule itself is what can be checked.
  assert.match(css, /\.ct \.panel\.b3-fill \{ z-index: 65; \}/, '3D full screen is over the 56px strip (z-index 40)');
  assert.match(css, /html\.b3-filling \.action-dock \{ display: none; \}/, 'the Action Dock is hidden under it');
});

// ---- the CSP: no <style> element and no style= in markup; CSSOM writes (el.style) are allowed ----
// Each string the page parses as markup (innerHTML, outerHTML, insertAdjacentHTML) and each setAttribute('style') is
// kept in window.cspSeen when it holds a style; a <style> element in the page is found at the end.
const RECORD = `window.cspSeen = []; (() => {
  const P = Element.prototype, look = (s) => { if (/<style\\b|\\sstyle\\s*=/i.test(String(s))) window.cspSeen.push(String(s).slice(0, 160)); };
  for (const k of ['innerHTML', 'outerHTML']) { const d = Object.getOwnPropertyDescriptor(P, k); Object.defineProperty(P, k, { configurable: true, get: d.get, set(v) { look(v); d.set.call(this, v); } }); }
  const adj = P.insertAdjacentHTML, set = P.setAttribute;
  P.insertAdjacentHTML = function (at, s) { look(s); return adj.call(this, at, s); };
  P.setAttribute = function (k, v) { if (String(k).toLowerCase() === 'style') window.cspSeen.push('setAttribute(style)'); return set.call(this, k, v); };
})();`;
const cspFaults = (w) => [...w.cspSeen, ...Array.from(w.document.querySelectorAll('style'), () => '<style> element')];

// Bug it catches: a check that finds nothing whatever the page holds. A style= in markup and a <style> element are
// found; a CSSOM write is not.
test('CSP check: it finds style= in markup and a <style> element, and allows a CSSOM write', () => {
  const w = v2({ tab: 'overview', before: RECORD });
  assert.deepEqual(cspFaults(w), [], 'the page as it starts');
  $(w, '#grid').style.width = '10px';
  assert.deepEqual(cspFaults(w), [], 'a CSSOM write');
  $(w, '#steer').insertAdjacentHTML('beforeend', '<p style="color:red">x</p>');
  w.document.head.append(w.document.createElement('style'));
  assert.deepEqual(cspFaults(w), ['<p style="color:red">x</p>', '<style> element']);
});

// Bug it catches: a part of v2 (its HTML, the shell or a panel it shows) building markup with style= or a <style>
// element, which the page's CSP (style-src 'self') refuses.
test('CSP: v2.html and every view, popover, modal, toast and alert it draws hold no style= in markup and no <style> element', () => {
  assert.doesNotMatch(V2, /<style\b|\sstyle\s*=/i, 'v2.html itself');
  assert.match(V2, /Content-Security-Policy" content="[^"]*script-src 'self'; style-src 'self'; img-src 'self'; font-src 'none'/);
  const w = v2({ tab: 'overview', before: RECORD });
  deliver(w, two());
  for (const [k] of CT.DESTS) nav(w, k);
  for (const id of ['pill-scope', 'pill-pulse', 'btn-mobile-menu', 'customize-open', 'btn-keys', 'btn-cmdk']) $(w, `#${id}`).click();
  w.CT_OVERLAYS.toast('Done', 'ok', () => {});
  next(w, machine({ state: 'paused' }));
  assert.equal($(w, '#alert-strip').hidden, false, 'the alert strip drawn');
  assert.deepEqual(cspFaults(w), []);
});

// Bug it catches: the v2 cases' page built from the old Board's index.html (v2.html's head, with ct-shell.css, lost).
test('v2(): the page\'s document is v2.html\'s, not the old Board\'s index.html', () => {
  const w = v2({ tab: 'overview' });
  assert.ok($(w, 'head link[href="ct-shell.css"]'), `v2.html's head: ${w.document.head.innerHTML.slice(0, 300)}`);
});

// Bug it catches: the shared helpers reading the old Board's index.html and app.css when imported, so a source with
// neither (the swap to v2.html) failed every v2 case before its first assertion. A child process, as a module reads
// its files once when it is first imported: here the two helpers in a copy of the tree with the two files gone.
test('v2(): a source with no index.html and no app.css still loads the helpers and draws v2.html\'s page', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'ct2-no-old-board-'));
  try {
    const tests = path.join(root, '.claude', 'scripts', '__tests__'), view = path.join(root, '.claude', 'dashboard');
    fs.mkdirSync(tests, { recursive: true }); fs.mkdirSync(view);
    for (const f of ['dashboard-view.helpers.mjs', 'dashboard-view.ct2-helpers.mjs']) fs.copyFileSync(path.join(VIEW, '..', 'scripts', '__tests__', f), path.join(tests, f));
    fs.symlinkSync(path.join(VIEW, '..', 'scripts', 'dashboard_needs.json'), path.join(root, '.claude', 'scripts', 'dashboard_needs.json'));
    fs.symlinkSync(path.join(VIEW, '..', '..', 'node_modules'), path.join(root, 'node_modules'));
    for (const f of fs.readdirSync(VIEW)) if (f !== 'index.html' && f !== 'app.css') fs.symlinkSync(path.join(VIEW, f), path.join(view, f));
    const run = `const { v2, $ } = await import(${JSON.stringify(path.join(tests, 'dashboard-view.ct2-helpers.mjs'))});
      const w = v2({ tab: 'overview' }); process.stdout.write(String(Boolean($(w, 'head link[href="ct-shell.css"]') && $(w, '#top-nav'))));`;
    const out = execFileSync(process.execPath, ['--input-type=module', '-e', run], { encoding: 'utf8', timeout: 60000, stdio: ['ignore', 'pipe', 'pipe'] });
    assert.equal(out, 'true', 'v2.html\'s page, with its strip, drawn with no index.html and no app.css');
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});
