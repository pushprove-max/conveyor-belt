// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's shell (issue 2775: .claude/dashboard/v2.html, parts/ct-shell.js, parts/ct-shell-rules.js,
// ct-shell.css) on its page, in jsdom: the 8 destinations on ?tab= and ?view=, the 3D View's host, the strip's
// badges, pills and popovers, the alert strip, the KPI ribbon, the view ribbon, the steering bar, /?ui=v2 and the
// page's CSP. The rules it draws from are checked with no page in dashboard-logic.ct2-shell.test.mjs. Shared setup:
// dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { read, boot, deliver, next, full, tick, settle, cases, saved, STORE } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const V2 = read('v2.html');
const RULES = read('parts/ct-shell-rules.js');
const SHELL = read('parts/ct-shell.js');
// window.CT_SHELL, for the destinations' list and views.
const CT = (() => { const win = {}; new Function('window', RULES)(win); return win.CT_SHELL; })();
const TABS = { live: 'overview', queue: 'overview', belt3d: 'belt3d', tests: 'tests', selfheals: 'selfheals', benchmarks: 'bench', telemetry: 'overview', rules: 'rules' };

// v2.html's body, its scripts left out (boot() runs app.js, head.js and the panel files as the page loads them), then
// ct-shell-rules.js and ct-shell.js, which v2.html loads after panels/index.js and before boot.js starts the page.
// jsdom here runs no canvas. The loader case starts the page through v2.html's own scripts.
const BODY = /<body>([\s\S]*)<\/body>/.exec(V2)[1].replace(/<script\b[\s\S]*?<\/script>/g, '');
const PAGE = `HTMLCanvasElement.prototype.getContext = () => null;
document.documentElement.className = 'ct'; document.body.innerHTML = ${JSON.stringify(BODY)};
${RULES}
${SHELL}`;
const v2 = (o = {}) => boot({ ...o, extra: `${o.before || ''}\n${PAGE}\n${o.extra || ''}` });
// The page with its live feed open and data from it, so the feed's mark is Live (with none, it is Polling, which the
// strip says); snap() sends the feed's next snapshot.
const snap = (w, data) => w.sources[0].emit('snapshot', data);
function live(o, data) {
  const w = v2({ ...o, feed: true });
  w.sources[0].readyState = 1; w.sources[0].emit('open');
  snap(w, data);
  return w;
}
const $ = (w, sel) => w.document.querySelector(sel);
const query = (w) => new URL(w.location.href).searchParams;
const current = (w) => Array.from(w.document.querySelectorAll('#top-nav [aria-current="page"]'), (b) => b.dataset.nav);
const shown = (w) => Array.from(w.document.querySelectorAll('#grid > .panel'), (p) => p).filter((p) => !p.hasAttribute('data-ct-off')).map((p) => p.dataset.panel);
const nav = (w, k) => $(w, `#nav-${k}`).click();
const key = (w, k, target = w.document.body) => target.dispatchEvent(new w.KeyboardEvent('keydown', { key: k, bubbles: true, cancelable: true }));
const badge = (w, k) => { const b = $(w, `#nav-${k} .nav-badge`); return b.hidden ? null : [b.textContent, b.classList.contains('warn') ? 'warn' : b.className]; };
// Two projects on the host, so Scope shows and the one-project views steer; widgetshop is paused.
function two() {
  const d = full();
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  d.panels.machine.data.projects.push(Object.assign({}, d.panels.machine.data.projects[0], { repo: 'widgetshop', state: 'paused', mode: 'pause', used: 0 }));
  return d;
}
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
  assert.deepEqual([current(w), shown(w)], [['live'], ['board-loop', 'needs', 'belt']]);
  // The stylesheets' order is not run in jsdom (it lays nothing out): the page's links are what can be checked.
  assert.deepEqual(Array.from(V2.matchAll(/<link rel="stylesheet" href="([^"]+)"/g), (m) => m[1]), ['app.css', 'ct-shell.css']);
});

// Bugs it catches: a destination button that opens the wrong app.js tab (the server then sends that tab's parts), Queue
// or Telemetry showing Live Floor's panels, and Back that left the panels of the destination before it in view.
test('v2 page: each of the 8 buttons opens its destination on ?tab= and ?view= with only its panels, and Back returns', async () => {
  const w = v2({ tab: 'overview' });
  deliver(w, full());
  assert.deepEqual(current(w), ['live']);
  assert.deepEqual(shown(w), ['board-loop', 'needs', 'belt'], 'Live Floor: On the Belt');
  const want = { live: ['board-loop', 'needs', 'belt'], queue: ['board'], telemetry: ['health'] };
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

// Bugs it catches: a jump to a panel of another destination (a KPI tile, Needs you) that focused a panel the
// destination in view hid, so nothing moved; one that took no place in Back; and a tile's first tap, which only says
// why its figure is a dash, moving the destination.
test('v2 page: a KPI tile and the Needs you pill open the destination of their panel, with the panel shown and focused', async () => {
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
  assert.deepEqual([current(w), shown(w)], [['live'], ['board-loop', 'needs', 'belt']], 'Back returns to Live Floor');
  nav(w, 'tests');
  $(w, '#pill-needs').click();
  assert.deepEqual([current(w), w.DASH_APP.tab, w.document.activeElement], [['live'], 'overview', $(w, '#panel-needs')]);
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
  assert.deepEqual(Array.from(w.document.querySelectorAll('#subribbon [data-sub]'), (b) => b.dataset.sub), ['projects', 'rules', 'presets', 'setup', 'prices']);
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
test('CSP: v2.html and every view, popover and alert it draws hold no style= in markup and no <style> element', () => {
  assert.doesNotMatch(V2, /<style\b|\sstyle\s*=/i, 'v2.html itself');
  assert.match(V2, /Content-Security-Policy" content="[^"]*script-src 'self'; style-src 'self'; img-src 'self'; font-src 'none'/);
  const w = v2({ tab: 'overview', before: RECORD });
  deliver(w, two());
  for (const [k] of CT.DESTS) nav(w, k);
  for (const id of ['pill-scope', 'pill-pulse', 'btn-mobile-menu', 'customize-open', 'btn-keys']) $(w, `#${id}`).click();
  next(w, machine({ state: 'paused' }));
  assert.equal($(w, '#alert-strip').hidden, false, 'the alert strip drawn');
  assert.deepEqual(cspFaults(w), []);
});
