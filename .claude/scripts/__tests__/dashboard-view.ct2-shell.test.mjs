// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's shell (issue 2775: .claude/dashboard/index.html, parts/ct-shell.js, parts/ct-shell-rules.js,
// ct-shell.css) on its page, in jsdom: the 8 destinations on ?tab= and ?view=, the 3D View's host, the strip's
// badges, pills and popovers, the alert strip, the KPI ribbon, the view ribbon, the steering bar, /?ui=v2 and the
// page's CSP, and the page's head: the feed's restart, the KPI tiles' colour, gaps and counts, and one project select.
// The rules it draws from are checked with no page in dashboard-logic.ct2-shell.test.mjs. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { VIEW, read, boot, deliver, next, full, tick, settle, cases, saved, STORE, iso, P, T0, pending, refresh, clone, fig, tile, act, heading, css, cssAt } from './dashboard-view.helpers.mjs';
import { V2, CT, v2, snap, live, $, key, two, showAt, shown as inView } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const TABS = { live: 'overview', queue: 'overview', belt3d: 'belt3d', tests: 'tests', selfheals: 'selfheals', benchmarks: 'bench', telemetry: 'overview', rules: 'rules' };

// index.html's page: dashboard-view.ct2-helpers.mjs. The loader case starts the page through index.html's own scripts.
const query = (w) => new URL(w.location.href).searchParams;
const current = (w) => Array.from(w.document.querySelectorAll('#top-nav [aria-current="page"]'), (b) => b.dataset.nav);
const shown = (w) => Array.from(w.document.querySelectorAll('#grid > .panel'), (p) => p).filter((p) => !p.hasAttribute('data-ct-off')).map((p) => p.dataset.panel);
const nav = (w, k) => $(w, `#nav-${k}`).click();
const badge = (w, k) => { const b = $(w, `#nav-${k} .nav-badge`); return b.hidden ? null : [b.textContent, b.classList.contains('warn') ? 'warn' : b.className]; };
const machine = (over) => { const d = full(); Object.assign(d.panels.machine.data, over); return d; };

// Bug it catches: an old bookmark with ?ui=v2 still sent to the deleted temporary page (a missing file) and not kept
// on the Board's root address, which serves index.html (Control Tower v2) now; or kept there but opening Live Floor
// and not the bookmark's tab.
test('/?ui=v2: an old bookmark stays on the Board\'s root address and opens its tab', () => {
  const w = boot({ at: '', query: '?ui=v2&tab=tests' });
  assert.equal(w.navigations, 0, '/?ui=v2 stays');
  assert.deepEqual([w.location.pathname, query(w).get('tab'), current(w)], ['/', 'tests', ['tests']], w.location.href);
});

// Bugs it catches: the shell loaded after boot.js (or boot.js not starting the page), so index.html started with no
// strip; and a file of index.html's that throws as it loads.
test('index.html: its own scripts, in its order, start the page with the shell round it', () => {
  const w = boot({ loader: true, page: 'index.html', tab: 'overview' });
  assert.deepEqual(w.scriptErrors, []);
  deliver(w, full());
  assert.deepEqual(Array.from(w.document.querySelectorAll('#top-nav [data-nav]'), (b) => b.dataset.nav), CT.DESTS.map((d) => d[0]));
  assert.deepEqual([current(w), shown(w)], [['live'], ['board-loop', 'belt']]);
  // The page's one stylesheet, ct-shell.css, and no link to the old Board's app.css, which is gone (a link to it would
  // ask the server for a missing file on each load). jsdom lays nothing out: the page's links are what can be checked.
  assert.deepEqual(Array.from(V2.matchAll(/<link rel="stylesheet" href="([^"]+)"/g), (m) => m[1]), ['ct-shell.css']);
});

// Bug it catches: a stylesheet still styling the old Board's head and menus (.top and its meta, actions and menu, the
// tab row .tabs, .brand-sub, the Rules menu and its notes, the Customize box .sheet that is now a popover, the retired
// account page's setup-link box and its forms, form.row-meta), which no page draws now: dead rules that the next change
// to a live class of the same name would collide with. Each stylesheet of the Board's folder is read, comments left out.
test('the Board\'s stylesheets: no rule for a class only the old Board drew', () => {
  const OLD = ['top', 'top-meta', 'top-actions', 'top-menu', 'top-menu-list', 'tabs', 'brand-sub', 'meta', 'rules-menu', 'rules-link', 'info-note', 'rules-by', 'rules-groups', 'rules-group-mark', 'rules-ask',
    'setup-link', 'setup-link-say', 'sheet'];
  const sheets = fs.readdirSync(VIEW, { recursive: true }).filter((f) => String(f).endsWith('.css'));
  assert.ok(sheets.includes('ct-shell.css'), `the Board's stylesheets: ${sheets}`);
  const left = sheets.flatMap((f) => {
    const text = read(f).replace(/\/\*[\s\S]*?\*\//g, '');
    const named = OLD.filter((c) => new RegExp(`\\.${c}(?![\\w-])`).test(text)).map((c) => `${f}: .${c}`);
    return /form\.row-meta(?![\w-])/.test(text) ? [...named, `${f}: form.row-meta`] : named;
  });
  assert.deepEqual(left, []);
});

// Bug it catches: ct-shell.css still styling the old masonry grid (its 3 and 2 columns, a panel's wide or full span,
// a dragged panel) or showing a panel's drag, width, move or length control or Customize's Restore default layout row
// (.sheet-restore), which v2's one fixed column has no use for. app.js and app-feed.js still draw those, so the one rule
// that may name them is the one that hides them. A rule test: jsdom has no layout, so the stylesheet's rules are read.
test('ct-shell.css: no masonry grid rule, and a panel\'s layout controls are only ever hidden', () => {
  const text = css.replace(/\/\*[\s\S]*?\*\//g, '').replace(/@media[^{]*\{/g, '');
  const rules = Array.from(text.matchAll(/([^{}]+)\{([^}]*)\}/g), (m) => [m[1].trim(), m[2].trim()]);
  const CONTROL = /\.drag(?![\w-])|\.move(?![\w-])|\.panel-length(?![\w-])|\.tool\.size(?![\w-])|\.panel\.dragging|\[data-size="(?:wide|full)"\]|\.sheet-restore(?![\w-])/;
  const shown = rules.filter(([sel, body]) => CONTROL.test(sel) && body !== 'display: none;').map(([sel]) => sel);
  assert.deepEqual(shown, [], 'a rule that styles a panel layout control of the old Board');
  const grid = rules.filter(([sel, body]) => /(?:^|[\s,])\.grid(?![\w-])/.test(sel) && !sel.includes('.chart-svg')
    && /grid-template-columns: (?!minmax\(0, 1fr\);)/.test(body)).map(([sel, body]) => `${sel} { ${body} }`);
  assert.deepEqual(grid, [], 'a .grid rule with more than one column');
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

// Bug it catches: Back to an address ending #release-notes (after a reload on Tests) changed the tab, but left the
// Release panel collapsed: the history handler did not apply the anchor, as the start does (app-tabs.js anchored()).
test('v2 page: Back to an address ending #release-notes opens the Release panel, collapsed by default', async () => {
  const w = v2({ query: '?tab=tests' });
  deliver(w, full());
  w.history.replaceState(null, '', '?tab=overview&view=release#release-notes');
  w.history.pushState(null, '', '?tab=tests');
  const back = new Promise((ok) => w.addEventListener('popstate', ok, { once: true }));
  w.history.back();
  await back;
  const rel = $(w, '#grid > .panel[data-panel="release"]');
  assert.deepEqual([current(w), shown(w), rel.dataset.collapsed], [['live'], ['release'], 'false'], `Back to ${w.location.href}`);
});

// Bug it catches: Back or Forward to another tab's entry that kept #release-notes (?tab=tests#release-notes) expanded
// Release, so the owner's collapse was undone and Release was open again on the way back to its tab.
test('v2 page: Back to another tab\'s address ending #release-notes leaves the Release panel collapsed', async () => {
  const w = v2({ query: '?tab=overview' });
  deliver(w, full());
  const rel = () => $(w, '#grid > .panel[data-panel="release"]').dataset.collapsed;
  assert.equal(rel(), 'true', 'Release starts collapsed');
  w.history.pushState(null, '', '?tab=tests#release-notes');
  w.history.pushState(null, '', '?tab=overview');
  const pop = () => new Promise((ok) => w.addEventListener('popstate', ok, { once: true }));
  let moved = pop();
  w.history.back();
  await moved;
  moved = pop();
  w.history.forward();
  await moved;
  assert.equal(rel(), 'true', `after Back to ?tab=tests#release-notes, then Forward to ${w.location.href}`);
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

// jsdom lays nothing out: the strip's boxes are stubbed, the strip 300px wide and each button window.W px wide (100 at
// the start; a test widens them as the badges a snapshot adds do), in the strip's order.
const STRIP = `window.W = 100; const was = Element.prototype.getBoundingClientRect, KEYS = ${JSON.stringify(CT.DESTS.map(([k]) => k))};
Element.prototype.getBoundingClientRect = function () {
  const nav = document.getElementById('top-nav'), i = nav && nav.contains(this) && this.id.startsWith('nav-') ? KEYS.indexOf(this.id.slice(4)) : -1;
  return this === nav ? { left: 0, width: 300 } : i >= 0 ? { left: i * window.W - nav.scrollLeft, width: window.W } : was.call(this);
};`;
// Bugs it catches: on a tablet (820px) the strip shows a few buttons, and the active destination stayed out of view at
// start and after a new destination; a snapshot's badges that widen the buttons before it left it off the middle; and a
// strip that scrolls back at each draw takes the user's own scroll.
test('v2 page: on a tablet the strip scrolls the active destination to its middle when built, after the badges move it, and at a new destination, not after the user\'s scroll', () => {
  const w = v2({ width: 820, query: '?tab=selfheals', before: STRIP }), strip = $(w, '#top-nav');
  assert.deepEqual([current(w), strip.scrollLeft], [['selfheals'], 300], 'built on Self-heals (the 5th button, 400-500px): 450 - 150');
  w.W = 120;
  next(w, full());
  assert.equal(strip.scrollLeft, 390, 'buttons widened to 120px: Self-heals (480-600px) back in the middle');
  nav(w, 'rules');
  assert.equal(strip.scrollLeft, 750, 'Rules (840-960px) in the middle');
  strip.scrollLeft = 0;
  next(w, full());
  assert.equal(strip.scrollLeft, 0, 'a draw with the same destination keeps the user\'s scroll');
  nav(w, 'tests');
  assert.equal(strip.scrollLeft, 270, 'Tests (the 4th button, 360-480px) in the middle');
});

// Bug it catches: the strip's scroll moving on a wide window (over 1100px, where the issue changes nothing), where a
// destination key once left the strip's scroll alone.
test('v2 page: over 1100px the strip keeps its scroll at the start and at a new destination', () => {
  const w = v2({ width: 1280, query: '?tab=selfheals', before: STRIP }), strip = $(w, '#top-nav');
  nav(w, 'rules');
  assert.deepEqual([current(w), strip.scrollLeft], [['rules'], 0]);
});

// Bugs it catches: on a small phone (320px) the name and the pills taking a row each, so the header is three rows in a
// 101px box; a jump to a panel that stops under the taller header (ct-shell.css scroll-padding-top reads --head-h, which no
// v2 part measures: its 64px default); and the last destination held in the strip's 28px fade. These are stylesheet
// rules and jsdom lays nothing out, so the rules of each width are read from the sheet (cssAt()).
test('v2 stylesheet: a phone\'s row 1 cannot wrap, a jump stops under the real header, the strip ends past its fade; none over 1100px', () => {
  const sheet = read('ct-shell.css'), rules = (width) => [
    /\.top-right \{ flex: 1 1 0; min-width: 0; justify-content: flex-end; \}/.test(cssAt(width, sheet)),
    /--head-h: var\(--ct-top-h\)/.test(cssAt(width, sheet)),
    /\.top-nav::after \{ content: ''; flex: 0 0 25px; \}/.test(cssAt(width, sheet))];
  assert.deepEqual([rules(320), rules(820), rules(1280)], [[true, true, true], [false, true, true], [false, false, false]]);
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

// Bug it catches: a live count of the view ribbon that changed (On the Belt's, as a card leaves) drew the ribbon's
// buttons again, and the focused view tab left the page, so the keyboard focus went to the page's top.
test('v2 page: a view tab keeps the keyboard focus when its count changes', () => {
  const w = v2({ tab: 'overview' }), d = full();
  deliver(w, d);
  $(w, '#sub-active').focus();
  const was = $(w, '#sub-active .sub-count').textContent;
  d.panels.belt.data.cards.pop();
  next(w, d);
  assert.notEqual($(w, '#sub-active .sub-count').textContent, was, 'the count changed, so the ribbon was drawn again');
  assert.equal(w.document.activeElement && w.document.activeElement.id, 'sub-active', 'the focus after the count changed');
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
  assert.equal($(w, '#machine-head .machine-name .fact-label').textContent, 'Build machine');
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

// Bug it catches: the v2 page writing its fixed layout (every panel shown, the default order, no lengths) over the
// layout the old Board kept in the same store, so a change of Theme on v2 undid the owner's hidden panels and order.
test('v2 page: a Preferences change saves the preference and leaves the old Board\'s layout as it was kept', () => {
  const tabs = { overview: { order: ['belt', 'board-loop'], hidden: ['landed'], lengths: { belt: 5 }, collapsed: ['needs'] } };
  const w = v2({ tab: 'overview', store: { [STORE]: JSON.stringify({ tabs, theme: 'light' }) } });
  deliver(w, full());
  assert.equal($(w, '#panel-landed').hidden, false, 'the layout is fixed on v2: a panel hidden on the old Board shows');
  $(w, '#customize-open').click();
  const dark = $(w, '#customize-body input[name="choice-theme"][value="dark"]');
  dark.checked = true;
  dark.dispatchEvent(new w.Event('change'));
  assert.deepEqual([saved(w).tabs, saved(w).theme], [tabs, 'dark']);
});

// Bug it catches: the KPI ribbon not drawn on index.html, or drawn with tiles of its own that count otherwise than head.js.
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
test('CSP: index.html and every view, popover, modal, toast and alert it draws hold no style= in markup and no <style> element', () => {
  assert.doesNotMatch(V2, /<style\b|\sstyle\s*=/i, 'index.html itself');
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

// Bug it catches: the v2 cases' page built from a page that is not the Board's index.html (its head, with
// ct-shell.css, lost).
test('v2(): the page\'s document is index.html\'s, Control Tower v2', () => {
  const w = v2({ tab: 'overview' });
  assert.ok($(w, 'head link[href="ct-shell.css"]'), `index.html's head: ${w.document.head.innerHTML.slice(0, 300)}`);
});

// Bug it catches: boot() given no page building a page that is not index.html with its shell's nav (the 3D tests' page).
test('boot(): with no page given it draws index.html\'s page', () => {
  const b = boot({ tab: 'belt3d' });
  assert.ok($(b, 'head link[href="ct-shell.css"]') && $(b, '#nav-belt3d[aria-current="page"]'), `the page's head: ${b.document.head.innerHTML.slice(0, 300)}`);
});

// ---- The page's head (issue 408): the restart only where the fault is, the KPI tiles' one colour and their words for
// a gap or a dash, one project select, and what the On the belt, Landed today and Cards building figures count. ----

// UX12: "Restart collector" sat in the head on every tab all day, unexplained, while the mark said Live. It is in the
// Health panel, beside the data's age; the head shows it, as "Restart the Board's feed", only while the mark says
// Stale, No data or Feed stopped. One page a case: the live feed, the polled page that goes stale, the page with no data.
test('v2 head: the Board\'s feed is restarted from the Health panel, and from the head only while the mark says it is at fault', async () => {
  const w = live({}, full());
  const head = w.document.getElementById('restart');
  const word = () => w.document.getElementById('status').textContent;
  // The collector's heartbeat (alive.js), read at each 15 s refresh: a new at is a beat.
  refresh(w);
  w.DASH_ALIVE = { at: iso(T0), view: 'v1', snapshotAgeSec: 5, cycleStartedAt: iso(T0), lastCycleSec: 3 };
  pending(w, 'alive.js').dispatchEvent(new w.Event('load'));
  tick(w, 1000);
  assert.equal(head.textContent, 'Restart the Board\'s feed');
  assert.deepEqual([word(), head.hidden], ['Live', true], 'live: not in the head');
  const inHealth = () => inView(w, 'health').querySelector('[data-act="restart"]');
  assert.equal(inHealth().textContent, 'Restart the Board\'s feed');
  w.reply = { ok: true, status: 202, text: () => Promise.resolve('restarting') };
  // A restart costs the collector's time (issue 407): here too the first click only asks.
  assert.equal(inHealth().dataset.guard, 'spend');
  inHealth().click();
  await settle();
  assert.deepEqual(w.posts, [], 'the first click only asks');
  assert.equal(inHealth().textContent, 'Click again to restart the Board\'s feed');
  inHealth().click();
  await settle(); await settle();
  assert.deepEqual(w.posts, [{ url: 'restart', body: {} }]);
  assert.match(w.document.getElementById('restart-note').textContent, /Restarting/);
  assert.match(inHealth().closest('dd').textContent, /Restarting\. The page catches up/, 'the answer shows beside the button');
  // No new heartbeat for over 45 s (app.js ALIVE_MS): the mark says Feed stopped at the next 1 s tick.
  tick(w, 46000);
  assert.deepEqual([word(), head.hidden], ['Feed stopped', false], 'feed stopped: in the head');
  w.reply = { ok: false, status: 429, text: () => Promise.resolve('restarted under a minute ago') };
  head.click(); head.click();
  await settle();
  assert.equal(w.document.getElementById('restart-note').textContent, 'Not restarted: restarted under a minute ago');
});

test('v2 head: a polled page shows the feed\'s restart in the head only once its data is Stale', () => {
  const w = v2();
  const head = w.document.getElementById('restart');
  assert.equal(head.hidden, true, 'loading: not in the head');
  deliver(w, full());
  assert.equal(head.hidden, true, 'fresh data: not in the head');
  tick(w, 400000);
  assert.deepEqual([w.document.getElementById('status').textContent, head.hidden], ['Stale', false], 'stale: in the head');
});

test('v2 head: a page whose data cannot be read shows the feed\'s restart in the head', () => {
  const none = v2();
  pending(none, 'data.js').dispatchEvent(new none.Event('error'));
  assert.equal(none.document.getElementById('status').textContent, 'No data');
  assert.equal(none.document.getElementById('restart').hidden, false, 'no data: in the head');
});

// UX13: Today was violet and Landed today green, so colour said nothing in particular; a cost with a gap said why only
// on hover, which a phone has not. Only Needs you has a colour (red above zero); a tap on a figure that leaves
// something out, or on a dash, says why under it, and the next tap opens its panel.
test('v2 head: only Needs you has a colour, and a tap says in words what a figure leaves out or why it is a dash', () => {
  const w = v2();
  const data = full();
  data.panels.cost.data.cards.todayLeftOut = 2;
  // A cost part that was read: no card landed in the 7 days (snapshot.sh's perLanded is null then), and the 7 days not
  // priced (the price table could not be run). Issue 445: both dashes said "Not read yet".
  Object.assign(data.panels.cost.data.cards, { perLandedUsd: null, weekUsd: null, landedAfter: { 1: 0, 2: 0, 3: 0, more: 0 } });
  delete data.panels.landed;
  deliver(w, data);
  const tones = Object.fromEntries(Array.from(w.document.querySelectorAll('#stats > .stat'), (t) => [t.dataset.stat, t.dataset.tone || null]));
  assert.deepEqual(tones, { today: null, week: null, per: null, belt: null, queued: null, landed: null, needs: 'bad' }, 'red is Needs you above zero alone');
  const gap = (k) => tile(w, k).querySelector('.stat-gap');
  assert.equal(gap('today').hidden, true, 'the words show only once asked for');
  tile(w, 'today').click();
  assert.equal(gap('today').hidden, false);
  assert.equal(gap('today').textContent, '2 steps have no price');
  assert.notEqual(w.document.activeElement, w.document.getElementById('panel-cost'), 'the first tap does not open the panel');
  tile(w, 'today').click();
  assert.equal(w.document.activeElement, w.document.getElementById('panel-cost'), 'the next tap opens its panel');
  assert.equal(fig(w, 'landed'), '—');
  tile(w, 'landed').click();
  assert.equal(gap('landed').textContent, 'Not read yet', 'a dash says it was not read');
  assert.equal(fig(w, 'per'), '—');
  tile(w, 'per').click();
  assert.equal(gap('per').textContent, 'No card landed in 7 days', 'a dash that was read says why, not "not read"');
  assert.match(tile(w, 'per').title, /\(no card landed in 7 days\)/);
  tile(w, 'week').click();
  assert.equal(gap('week').textContent, 'Not priced', 'a cost read without its prices says so');
  tile(w, 'belt').click();
  assert.equal(gap('belt').hidden, true, 'a whole figure has nothing to explain: its tap opens its panel');
  assert.equal(w.document.activeElement, w.document.getElementById('panel-belt'));
});

// UX34: the bar said "All projects" while the Board and the Rules each showed one project from a select of their own,
// so a figure could not be told apart from another. Scope picks the one project, and the machine head's Show follows
// it; the Board and the Rules show the project it picks, with no select of their own. Redesign B: a heading is the
// panel's short name; Scope names the project, not the heading.
test('v2 head: one project select: the Board and the Rules have no select of their own, follow Scope, and keep their headings', () => {
  const d = full();
  const repos = ['sample', 'widgetshop'];
  d.panels.machine.data.repos = repos;
  // Bug it catches: a panel that stays on sample's data after Scope picks widgetshop. Every issue title in widgetshop's
  // part starts "Widget ", so the panel's text says which project it draws; sample's held issue is in both parts.
  const widget = (part) => ({ ...JSON.parse(JSON.stringify(part).replaceAll('"title":"', '"title":"Widget ')), repo: 'widgetshop' });
  const b = d.panels.board.data, r = d.panels.rules.data;
  Object.assign(b, { repos, others: { widgetshop: widget(b) } });
  Object.assign(r, { repos, others: { widgetshop: widget(r) } });
  // [the queued issue "Next up" drawn, drawn with widgetshop's titles]
  const draws = (id) => { const t = inView(w, id).textContent; return [t.includes('Next up'), t.includes('Widget ')]; };
  const w = v2();
  deliver(w, d);
  // The machine head is drawn again when Scope changes: its select is found again each time.
  const show = () => w.document.querySelector('#machine-head [data-act="project"]').value;
  assert.equal(show(), '', 'Show says every project');
  assert.equal(w.document.querySelectorAll('#grid select[data-act="repo"]').length, 0, 'no select of its own in a panel');
  showAt(w, 'sample');
  assert.equal(heading(inView(w, 'board')), 'Held and queued issues', 'the heading does not name the project');
  assert.equal(show(), 'sample', 'Show names the one project shown');
  assert.deepEqual(draws('board'), [true, false], 'Scope at sample: the Board draws sample\'s issues');
  showAt(w, 'widgetshop');
  assert.equal(heading(inView(w, 'board')), 'Held and queued issues');
  assert.deepEqual(draws('board'), [true, true],'Scope at widgetshop: the Board draws widgetshop\'s issues');
  nav(w, 'rules');
  assert.equal(act(inView(w, 'rules'), 'repo'), null);
  assert.equal(heading(inView(w, 'rules')), 'Rules');
  assert.deepEqual(draws('rules'), [true, true],'Scope at widgetshop: the Rules draw widgetshop\'s issues');
  assert.equal(show(), 'widgetshop');
  showAt(w, 'sample');
  assert.deepEqual(draws('rules'), [true, false], 'Scope back at sample: the Rules draw sample\'s issues');
});

// Issue 1538: the cap counts every card on the belt but a landed one, a card that waits on another card too. Bug it
// catches: the tile took the part's waiting count off its figure and named those cards as not counted, so the owner
// saw fewer cards against the cap than the belt held. The part still carries waiting here, as an older Board's does.
test('v2 head: the On the belt tile counts every card on the belt, a waiting one too, and names none as left out', () => {
  const w = v2();
  const data = full();
  data.panels.belt.data.waiting = 1;
  deliver(w, data);
  assert.equal(fig(w, 'belt'), '2 of 3', 'two cards on the belt, one waiting: both count');
  tile(w, 'belt').click();
  assert.equal(tile(w, 'belt').querySelector('.stat-gap').hidden, true, 'no card is named as left out: the tap opens the panel');
});

// Issue 1538: a card that lands (offCap, as the loop marks it) is left out of the cap's count before it has landed
// (landed true). Bug it catches: the tile counted it, so the owner saw a full cap while the loop picked a new card.
// A card in the step landing that the loop counts (rebuilt after a landing conflict, or waiting for a release run:
// offCap false) stays in the count: filtering on the step left it out, so the tile showed a free slot the loop did not have.
test('v2 head: the On the belt tile leaves out a card that lands, and counts one in the step landing that is not landing', () => {
  const w = v2();
  const data = full();
  const base = data.panels.belt.data.cards[0];
  data.panels.belt.data.cards.push({ ...base, card: 'c1-99', issue: 99, step: 'landing', landed: false, offCap: true });
  data.panels.belt.data.cards.push({ ...base, card: 'c1-98', issue: 98, step: 'landing', landed: false, offCap: false });
  deliver(w, data);
  assert.equal(fig(w, 'belt'), '3 of 3', 'four cards on the belt, one of them landing (offCap): three count');
});

// Bug it catches: the Landed today tile counted the part's cards, which hold only the newest cards each snapshot keeps
// (SNAPKEEP), so on a day with 21 landings it showed 20. It shows the part's count, the whole day; a part with no
// count (a record that gave none) is a dash, never the short list's length.
test('v2 head: the Landed today tile shows the whole day\'s count, not the kept cards', () => {
  const w = v2();
  const data = full();
  data.panels.landed.data.count = 21;
  deliver(w, data);
  assert.equal(fig(w, 'landed'), '21', `count 21 with ${data.panels.landed.data.cards.length} kept cards`);
  const none = full();
  none.panels.landed.data.count = null;
  next(w, none);
  assert.equal(fig(w, 'landed'), '—', 'a part with no count shows a dash');
});

// Issue 2633: the Cards building tile counts cards against the card cap, a landing card (offCap) not among them; the
// machine head counts the machine's slots in use, a landing card among them. Bug it catches: both said "cards
// building" over "of N", so "2 of 3 Cards building" and "3 of 3 cards building now" read as two counts of one thing.
test('v2 head: the Cards building tile and the machine head never give two figures for cards building', () => {
  const w = v2();
  const data = full();
  Object.assign(data.panels.machine.data, { cap: 3, used: 3 });
  data.panels.belt.data.cards.push({ ...data.panels.belt.data.cards[0], card: 'c1-99', issue: 99, step: 'landing', landed: false, offCap: true });
  deliver(w, data);
  const head = w.document.getElementById('machine-head').textContent.replace(/\s+/g, ' ');
  assert.equal(fig(w, 'belt'), '2 of 3', 'the tile: two cards of the card cap, the landing card not counted');
  assert.match(head, /Slots ?3 of 3/, `the machine head names its figure as slots: ${head}`);
  assert.doesNotMatch(head, /cards building/i, `only the tile says cards building: ${head}`);
  // The phone's folded line names its figure as slots too: "3 of 3 cards" there read as a second count of cards.
  const folded = w.document.querySelector('#machine-head .machine-fold > .fact-row').textContent;
  assert.match(folded, /Slots3 of 3/, `the folded machine line says slots: ${folded}`);
});

// Issue 2633: the Landed today tile shows the snapshot's landedCount, which counts landings: the card that split its
// issue keeps its row in Landed today but landed nothing. Bug it catches: the panel counted its rows, the split's card
// too, so for the same data the tile said 398 and the panel 442. The sum is of the same cards: the split card's own
// cost ($9 here) put under "2 cards" read as the cost of those landings.
test('v2 head: the Landed today tile and its panel give one count for the same data, a split card in neither', () => {
  const w = v2();
  const data = full();
  const cards = data.panels.landed.data.cards;
  cards.unshift({ ...cards[1], card: 'c9-91', issue: 91, title: 'Split one', usd: 9, split: { result: 'split', slices: 2, filed: [101, 102], cards: null } });
  data.panels.landed.data.count = 2;  // landedCount of these rows: the landed card and the already-fixed one
  deliver(w, data);
  const p = inView(w, 'landed');
  assert.ok(p.querySelector('li[data-key="sample/c9-91"]'), 'the split card keeps its row');
  assert.deepEqual([fig(w, 'landed'), p.querySelector('.panel-count').textContent, p.querySelector('p.foot').textContent],
    ['2', '2', '2 cards, $3.00 at list prices'], 'the tile, the panel count and the panel sum ($2.50 + $0.50), for three rows of which one is a split card');
  // A part with no count (a record that gave none): the tile is a dash, and the panel counts its landing rows.
  const none = clone(data);
  none.panels.landed.data.count = null;
  next(w, none);
  assert.deepEqual([fig(w, 'landed'), p.querySelector('.panel-count').textContent, p.querySelector('p.foot').textContent],
    ['—', '2', '2 cards, $3.00 at list prices'], 'no count: the panel counts the 2 landing rows, the split card not among them');
});

// Issue 2633: the snapshot keeps the newest rows of the day and sends the day's count beside them; the older rows come
// later from the history. Bug it catches: the panel counted the rows it had read, so before the history came the tile
// said 21 and the panel 20 (here 9 and 2), and the sum of the newest rows read as the day's. With Scope at one project,
// the panel counts that project's landings (the part's byRepo), not the rows nor every project's.
test('v2 head: the Landed today panel gives the day\'s count before the history comes, and a project\'s own under Scope', () => {
  const repos = ['sample', 'widgetshop'];
  const data = full();
  data.panels.machine.data.repos = repos;
  Object.assign(data.panels.board.data, { repos, others: { widgetshop: { ...data.panels.board.data, repo: 'widgetshop' } } });
  Object.assign(data.panels.landed.data, { count: 9, byRepo: { sample: { count: 4 }, widgetshop: { count: 5 } } });
  data.panels.landed.data.cards.push({ ...data.panels.landed.data.cards[0], repo: 'widgetshop', card: 'c8-3', issue: 3, title: 'Widget landed' });
  const w = v2();
  deliver(w, data);
  const p = inView(w, 'landed');
  assert.deepEqual([fig(w, 'landed'), p.querySelector('.panel-count').textContent, p.querySelector('p.foot').textContent],
    ['9', '9', '9 cards, cost not read for every card yet'], 'every project: 3 rows read of the day\'s 9 landings');
  showAt(w, 'widgetshop');
  assert.deepEqual([p.querySelector('.panel-count').textContent, p.querySelector('p.foot').textContent],
    ['5', '5 cards, cost not read for every card yet'], 'Scope at widgetshop: its 5 landings, 1 row read');
});
