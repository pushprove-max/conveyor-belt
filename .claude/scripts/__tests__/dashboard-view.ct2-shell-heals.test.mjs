// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's shell (parts/ct-shell.js) through a project that loads, a feed fault that clears, a read that
// fails and a draw that changes nothing: what the sub-view ribbon, Menu, the Action Dock and the Tests panel show.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { JSDOM } from 'jsdom';
import { cssAt, read, full, EMPTY, withOpen, next, tick, cases, panel, iso, settle, deliver, advance, lostBody, makeFakeRaf, makeFakeVisualViewport, TA } from './dashboard-view.helpers.mjs';
import { v2, live, two, showAt, coreOf, key, $, V2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

function checkPulse(w, link) {
  const board = w.location.href;
  assert.equal(link.rel, 'noopener');
  let opened;
  w.addEventListener('click', e => {
    if (!e.defaultPrevented) opened = [link.getAttribute('href'), link.target];
    e.preventDefault();
  }, { once: true });
  link.click();
  assert.deepEqual(opened, ['/pulse', '_blank']);
  assert.equal(w.location.href, board);
}

test('Open Pulse on desktop opens /pulse without replacing the full Board', () => {
  const w = v2({ width: 1381 });
  w.document.head.appendChild(w.document.createElement('style')).textContent = cssAt(1381);
  const link = $(w, '#customize-open + a[aria-label="Open Pulse"]');
  assert.equal(link.nextElementSibling.id, 'btn-keys');
  assert.equal($(w, '#btn-terminal'), null, 'unlabeled #btn-terminal icon is removed');
  assert.notEqual(w.getComputedStyle(link).display, 'none');
  checkPulse(w, link);
});

// Bug it catches (#3735): Terminal tab was missing from #top-nav, not placed before Live Floor, shown while mode was
// explicitly off, failed to open by default when enabled without ?tab=, or recreated its iframe across tab switches.
test('Terminal tab is first before Live Floor, opens by default when enabled, and keeps its iframe mounted', async () => {
  const wOn = v2({ width: 1381, before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "local", enrolled: true, unlocked: true, sessions: [{ id: "ct-1" }, { id: "ct-2" }] }) };' });
  await settle();
  await settle();
  const navBtns = Array.from(wOn.document.querySelectorAll('#top-nav > .nav-btn'), (b) => b.id);
  assert.deepEqual(navBtns.slice(0, 2), ['nav-terminal', 'nav-live']);
  assert.equal($(wOn, '#nav-terminal').hidden, false);
  assert.equal($(wOn, '#nav-terminal').classList.contains('active'), true);
  assert.equal($(wOn, '#nav-terminal .nav-badge').hidden, false);
  assert.equal($(wOn, '#nav-terminal .nav-badge').textContent, '2');
  assert.equal($(wOn, '#nav-terminal').getAttribute('aria-label'), 'Terminal: 2 running');
  assert.equal(wOn.document.documentElement.dataset.ctDest, 'terminal');
  assert.equal($(wOn, '#term-view').hidden, false);
  assert.equal($(wOn, '#kpi-strip').hidden, true);
  assert.equal($(wOn, '#workspace').hidden, false);
  assert.equal($(wOn, '#main-col').hidden, true);
  assert.equal($(wOn, '#action-dock').hidden, true);

  const frame = $(wOn, '#term-frame');
  assert.ok(frame, 'terminal iframe created on default open');
  assert.equal(frame.getAttribute('src'), '/terminal');
  assert.equal(frame.getAttribute('title'), 'Conveyor Terminal');
  assert.equal(frame.getAttribute('allow'), 'clipboard-read; clipboard-write', 'embedded terminal needs clipboard access');

  // Switching to Live Floor, Queue, and 3D View and back keeps the exact same iframe node mounted.
  for (const id of ['nav-live', 'nav-queue', 'nav-belt3d']) {
    $(wOn, `#${id}`).click();
    assert.equal($(wOn, '#term-view').hidden, true, `${id} hides #term-view`);
    assert.equal($(wOn, '#workspace').hidden, false, `${id} shows #workspace`);
    assert.equal($(wOn, '#main-col').hidden, false, `${id} shows #main-col`);
    assert.equal($(wOn, '#term-frame'), frame, `${id} keeps #term-frame mounted`);
  }
  $(wOn, '#nav-terminal').click();
  assert.equal($(wOn, '#term-view').hidden, false);
  assert.equal($(wOn, '#term-frame'), frame, 'returning to Terminal reuses the same iframe');
  assert.equal(wOn.document.activeElement, frame, 'user tab switch to Terminal focuses #term-frame');

  // Focus escape postMessage from the embedded iframe returns focus to #nav-terminal.
  wOn.dispatchEvent(new wOn.MessageEvent('message', {
    origin: wOn.location.origin,
    source: frame.contentWindow,
    data: { type: 'conveyor-term-focus-escape' },
  }));
  assert.equal(wOn.document.activeElement, $(wOn, '#nav-terminal'), 'focus-escape message focuses #nav-terminal');

  // Bug it catches (E5): returning to the Board tab never re-read /api/terms, so the badge stayed at 2.
  assert.equal($(wOn, '#btn-mobile-menu').hidden, false);
  $(wOn, '#btn-mobile-menu').click();
  assert.equal($(wOn, '#menu-pop [data-act="menu-terminal"]').hidden, false);
  assert.equal($(wOn, '#menu-pop [data-act="menu-terminal"]').textContent, 'Terminal (2)');
  wOn.termsReply = { ok: true, status: 200, json: async () => ({ mode: 'local', enrolled: true, unlocked: true, sessions: [{ id: 'ct-1' }] }) };
  wOn.dispatchEvent(new wOn.Event('focus'));
  await settle();
  await settle();
  assert.equal($(wOn, '#nav-terminal .nav-badge').textContent, '1');
  assert.equal($(wOn, '#nav-terminal').getAttribute('aria-label'), 'Terminal: 1 running');
  assert.equal($(wOn, '#menu-pop [data-act="menu-terminal"]').textContent, 'Terminal (1)');
});

// Bug it catches (#3735): explicit mode=off failed to hide Terminal or left ?tab=terminal active instead of Live Floor,
// or an explicit ?tab=overview was overridden to Terminal when /api/terms resolved.
test('Terminal hides and falls back to Live Floor when mode is off, and explicit ?tab= is preserved', async () => {
  const wOff = v2({ width: 1381, query: '?tab=terminal', before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "off", enrolled: false, unlocked: false }) };' });
  await settle();
  await settle();
  assert.equal($(wOff, '#nav-terminal').hidden, true);
  assert.equal(wOff.document.documentElement.dataset.ctDest, 'live');
  assert.equal($(wOff, '#term-view').hidden, true);
  assert.equal($(wOff, '#term-frame'), null, 'iframe removed when mode is explicitly off');
  assert.equal($(wOff, '#workspace').hidden, false);

  const wExplicit = v2({ width: 1381, query: '?tab=overview', before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "local", enrolled: true, unlocked: false }) };' });
  await settle();
  await settle();
  assert.equal($(wExplicit, '#nav-terminal').hidden, false);
  assert.equal($(wExplicit, '#nav-terminal .nav-badge').hidden, true);
  assert.equal(wExplicit.document.documentElement.dataset.ctDest, 'live');
  assert.equal($(wExplicit, '#term-frame'), null, 'iframe is lazy-created only on first visit');
  $(wExplicit, '#nav-terminal').click();
  assert.ok($(wExplicit, '#term-frame'), 'iframe created on first click');
});

// Bug it catches (#3766): narrow Menu linked target="_blank" to /terminal instead of switching to the in-Board
// Terminal tab via go('terminal'), or showed the entry when mode was off.
test('Terminal button in narrow Menu switches to in-Board Terminal tab and hides when mode is off', async () => {
  const wOff = v2({ width: 1380, before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "off", enrolled: false, unlocked: false }) };' });
  await settle();
  await settle();
  $(wOff, '#btn-mobile-menu').click();
  assert.equal($(wOff, '#menu-pop [data-act="menu-terminal"]').hidden, true);

  const wOn = v2({ width: 1380, query: '?tab=overview', before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "local", enrolled: true, unlocked: true, sessions: [{ id: "ct-1" }, { id: "ct-2" }] }) };' });
  wOn.document.head.appendChild(wOn.document.createElement('style')).textContent = cssAt(1380);
  await settle();
  await settle();
  assert.equal($(wOn, '#nav-terminal').hidden, false);
  assert.equal(wOn.document.documentElement.dataset.ctDest, 'live');
  $(wOn, '#btn-mobile-menu').click();
  const btn = $(wOn, '#menu-pop [data-act="menu-terminal"]');
  assert.equal(btn.tagName, 'BUTTON');
  assert.equal(btn.hidden, false);
  assert.equal(btn.textContent, 'Terminal (2)');
  assert.equal($(wOn, '#menu-pop a[href="/terminal"]'), null);
  btn.click();
  assert.equal($(wOn, '#menu-pop').hidden, true);
  assert.equal(wOn.document.documentElement.dataset.ctDest, 'terminal');
  assert.equal($(wOn, '#term-view').hidden, false);
  assert.ok($(wOn, '#term-frame'));
});

// Bug it catches (#3711, #3712): Lanes panel showed Open in Terminal while terminals were off, on absent Fast or
// Research lanes, or on No-lanes cards; or failed to redraw when /api/terms toggled terminals on/off.
test('Lanes panel shows Open in Terminal link only for present Fast and Research lanes when terminals are enabled', async () => {
  const data = full();
  data.panels.lanes.data = {
    cardsError: null,
    records: [
      {
        repo: 'api',
        fast: { present: true, branch: 'fast-lane', ahead: 1, dirty: 0, landing: { state: 'none' } },
        research: { present: true, branch: 'research', ahead: 0, dirty: 0, run: null },
      },
      {
        repo: 'web',
        fast: { present: false, branch: null, ahead: null, dirty: null, landing: null },
        research: { present: false, branch: null, ahead: null, dirty: null, run: null },
      },
      { repo: 'docs', fast: null, research: null },
    ],
  };
  const w = v2({
    query: '?tab=overview&view=lanes',
    open: ['lanes'],
    before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "off", enrolled: false, unlocked: false }) };',
  });
  deliver(w, data);
  await settle();
  await settle();
  const lanes = () => panel(w, 'lanes');
  assert.equal(lanes().querySelectorAll('a[data-act="open-fast-lane"]').length, 0);
  assert.equal(lanes().querySelectorAll('a[data-act="open-research-lane"]').length, 0);

  w.termsReply = { ok: true, status: 200, json: async () => ({ mode: 'local', enrolled: true, unlocked: false }) };
  w.dispatchEvent(new w.Event('focus'));
  await settle();
  await settle();
  const fastLinks = lanes().querySelectorAll('a[data-act="open-fast-lane"]');
  assert.equal(fastLinks.length, 1);
  assert.equal(fastLinks[0].textContent, 'Open in Terminal');
  assert.equal(fastLinks[0].getAttribute('href'), '/terminal?open=lane-fast&repo=api');
  assert.equal(fastLinks[0].target, '_blank');
  assert.equal(fastLinks[0].rel, 'noopener');
  const researchLinks = lanes().querySelectorAll('a[data-act="open-research-lane"]');
  assert.equal(researchLinks.length, 1);
  assert.equal(researchLinks[0].textContent, 'Open in Terminal');
  assert.equal(researchLinks[0].getAttribute('href'), '/terminal?open=lane-research&repo=api');
  assert.equal(researchLinks[0].target, '_blank');
  assert.equal(researchLinks[0].rel, 'noopener');
  assert.equal(lanes().querySelector('[data-key="web:Fast lane"] a[data-act="open-fast-lane"]'), null);
  assert.equal(lanes().querySelector('[data-key="web:Research lane"] a[data-act="open-research-lane"]'), null);
  assert.equal(lanes().querySelector('[data-key="docs:none"] a[data-act="open-fast-lane"]'), null);
  assert.equal(lanes().querySelector('[data-key="docs:none"] a[data-act="open-research-lane"]'), null);

  w.termsReply = { ok: true, status: 200, json: async () => ({ mode: 'off', enrolled: false, unlocked: false }) };
  w.dispatchEvent(new w.Event('focus'));
  await settle();
  await settle();
  assert.equal(lanes().querySelectorAll('a[data-act="open-fast-lane"]').length, 0);
  assert.equal(lanes().querySelectorAll('a[data-act="open-research-lane"]').length, 0);
});

test('Open Pulse in the narrow Menu opens /pulse without a duplicate shortcut or replacing the Board', () => {
  const w = v2({ width: 1380 });
  const style = w.document.head.appendChild(w.document.createElement('style'));
  for (const width of [1380, 1100]) {
    style.textContent = cssAt(width);
    assert.equal(w.getComputedStyle($(w, '.top-right a[href="/pulse"]')).display, 'none', `direct Open Pulse hides at ${width}px`);
    assert.notEqual(w.getComputedStyle($(w, '#btn-mobile-menu')).display, 'none', `Menu shows at ${width}px`);
  }
  $(w, '#btn-mobile-menu').click();
  const link = $(w, '#menu-pop a[href="/pulse"]');
  assert.equal(link.textContent, 'Open Pulse');
  checkPulse(w, link);
});

// Bug it catches: the ribbon read the Board's part with app.project(), which gives the host's own part while the
// project picked is not in the snapshot yet, so Push & Checks counted sample's unpushed landing on widgetshop.
test('Push & Checks counts no other project\'s landings while the project shown loads', () => {
  const d = two(), b = d.panels.board.data;
  b.repos = ['sample', 'widgetshop'];
  b.unpushed = [{ card: 'c5-7', issue: 7, name: '#7', since: iso(Date.parse(d.updatedAt) - 600000) }];
  const w = live({ query: '?tab=overview&view=push&project=sample' }, d);
  const count = () => { const c = $(w, '#sub-push .sub-count'); return c ? c.textContent : null; };
  assert.equal(count(), '1', 'sample shows its one unpushed landing');
  showAt(w, 'widgetshop');
  assert.equal(count(), null, 'widgetshop, not loaded yet, shows sample\'s count');
});

// Bug it catches: Menu's Restart feed followed #restart only at the 1 s tick, so for up to a second after fresh data
// cleared Stale an open Menu still offered Restart feed and took its clicks.
test('an open Menu hides Restart feed as soon as fresh data clears the fault', async () => {
  const w = v2({ feed: true, reducedMotion: true }), es = w.sources[0];
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', full());
  tick(w, 400000);
  assert.equal($(w, '#restart').hidden, false, 'Stale shows Restart');
  $(w, '#btn-mobile-menu').click();
  const r = $(w, '#menu-pop [data-act="menu-restart"]');
  assert.equal(r.hidden, false, 'Menu offers Restart feed while Stale');
  es.emit('snapshot', full(w.clock));
  assert.equal($(w, '#restart').hidden, true, 'the fresh snapshot clears Stale');
  await settle();
  assert.equal(r.hidden, true, 'Menu still offers Restart feed after the fault cleared, before any tick');
});

// Bug it catches: with the Needs you part not read, dockSections gave each section 0, so the dock wrote "0" over the
// rows the panel kept from its last read.
test('a failed Needs you read leaves the dock\'s sections without a count of 0', () => {
  const w = v2({ query: '?tab=overview' }), d = full();
  next(w, d);
  const counts = () => Array.from(w.document.querySelectorAll('#action-dock .dock-sec'), (x) => x.lastElementChild.textContent);
  assert.ok(counts().some((c) => /^[1-9]\d*$/.test(c)), `the sections count their items: ${counts()}`);
  const bad = full();
  bad.panels.needs = { error: 'collector could not read cards and decisions', data: null };
  next(w, bad);
  assert.ok(panel(w, 'needs').querySelector('.panel-note'), 'the panel keeps its rows under a note');
  assert.deepEqual(counts().filter((c) => c === '0'), [], `a section says 0 over the kept rows: ${counts()}`);
});

// Bug it catches: on a failed Tests read the panel kept File Explorer's body, and a switch to another Tests view
// drew it again from that part, so keptThrough() left File Explorer's table under the new view.
test('a switch of Tests view after a failed read does not keep the last view\'s body', () => {
  const w = v2({ query: '?tab=tests&view=explorer' });
  next(w, TA.snap());
  const p = panel(w, 'tests');
  assert.equal(p.dataset.state, 'ready', 'File Explorer draws');
  const bad = TA.snap();
  bad.panels.tests = { error: 'snapshot read failed', data: null };
  next(w, bad);
  assert.ok(p.querySelector('.panel-note'), 'File Explorer is kept under a note on its own view');
  $(w, '#sub-history').click();
  assert.equal(p.dataset.state, 'error', 'Edits, Removed & Actions shows File Explorer\'s kept body');
  assert.equal(p.querySelector('.panel-note'), null, 'the note of a kept body stays on another view');
});

// Bug it catches: Diff Scan (a view with no Tests panel) forgot the view the kept body was drawn for, so the return to
// File Explorer before the next read drew its own last good table over as an error.
test('a return to File Explorer through Diff Scan after a failed read keeps its own table', () => {
  const w = v2({ query: '?tab=tests&view=explorer' });
  next(w, TA.snap());
  const p = panel(w, 'tests');
  const bad = TA.snap();
  bad.panels.tests = { error: 'snapshot read failed', data: null };
  next(w, bad);
  $(w, '#sub-diffscan').click();
  $(w, '#sub-explorer').click();
  assert.equal(p.dataset.state, 'ready', 'File Explorer\'s own kept table is drawn over as an error');
  assert.ok(p.querySelector('.panel-note'), 'File Explorer\'s table is kept under its note');
});

test('Code Audits keeps the full width while Needs you loads and when only another project has items', () => {
  const w = v2({ width: 1280, query: '?tab=selfheals&view=audits&project=widgetshop' });
  const dock = $(w, '#action-dock'), pill = $(w, '#pill-needs');
  assert.ok(dock.hidden, 'no dock before the first snapshot');
  const waiting = two();
  waiting.panels.needs = { error: 'read failed', data: null };
  deliver(w, waiting);
  assert.ok(dock.hidden);
  next(w, two());
  assert.equal(pill.getAttribute('aria-label'), 'Needs you: 0');
  assert.ok(dock.hidden);
  const later = two();
  later.panels.needs.data.cards.waiting[0].repo = 'widgetshop';
  next(w, later);
  assert.equal(pill.getAttribute('aria-label'), 'Needs you: 1');
  assert.ok(dock.hidden, 'live updates cannot reopen the dock');
  next(w, two());
  pill.click();
  assert.equal(dock.hidden, false);
  key(w, 'n');
  assert.ok(dock.hidden);
});

for (const width of [1280, 660, 390]) {
  test(`a delayed positive Needs you count opens only on wide screens at ${width}px`, () => {
    const w = v2({ width, query: '?tab=overview' }), dock = $(w, '#action-dock');
    assert.ok(dock.hidden);
    deliver(w, full());
    assert.equal(dock.hidden, width !== 1280);
    const empty = full();
    empty.panels.needs.data = EMPTY.needs;
    next(w, empty);
    assert.equal(dock.hidden, width !== 1280, 'zero after startup leaves the dock alone');
  });
}

test('a manual close while Needs you loads wins over a positive count', () => {
  const w = v2({ width: 1280, query: '?tab=overview' }), dock = $(w, '#action-dock');
  key(w, 'n');
  assert.equal(dock.hidden, false);
  $(w, '#dock-close-btn').click();
  deliver(w, full());
  assert.ok(dock.hidden);
});

test('dock=open shows Needs you before the count arrives and stays open at zero', () => {
  const w = v2({ width: 390, query: '?tab=plan&dock=open' }), dock = $(w, '#action-dock');
  assert.equal(dock.hidden, false);
  const empty = full();
  empty.panels.needs.data = EMPTY.needs;
  deliver(w, empty);
  assert.equal(dock.hidden, false);
});

test('the phone dock does not hide Tests on load or Model prices after a dock link', () => {
  const d = full();
  d.panels.needs.data.prices = [{ repo: 'sample', models: ['example-model'] }];
  const w = live({ width: 390, query: '?tab=tests' }, d);
  const dock = $(w, '#action-dock');
  assert.equal(dock.hidden, true);
  $(w, '#pill-needs').click();
  assert.equal(dock.hidden, false);
  const link = dock.querySelector('a[data-act="prices-see"]');
  assert.equal(link.textContent, 'View in Model prices');
  link.click();
  const params = new URL(w.location.href).searchParams;
  assert.deepEqual([params.get('tab'), params.get('view')], ['rules', 'prices']);
  assert.equal(dock.hidden, true);
});

// Bug it catches: drawDock wrote the closed dock's hidden, and drawFilters the empty filter bar's, at every draw, a
// style change for nothing at each snapshot.
test('a draw with the dock closed and nothing to answer writes no hidden attribute again', () => {
  const quiet = (d) => { Object.assign(d.panels.needs.data, { cards: { waiting: [], blocked: [] }, decisions: [] }); return d; };
  const w = v2({ query: '?tab=overview&dock=closed' });
  next(w, quiet(full()));
  const dock = $(w, '#action-dock'), bar = dock.querySelector('.dock-filters');
  assert.equal(dock.hidden, true, 'the dock starts closed');
  assert.equal(bar.hidden, false, 'an empty snapshot must keep the five filter counts');
  assert.deepEqual(Array.from(bar.children, (b) => b.textContent),
    ['All (0)', 'Questions (0)', 'Blocked (0)','Ops & Deps (0)', 'Held Intake (0)']);
  const seen = new w.MutationObserver(() => {});
  seen.observe(dock, { attributes: true, attributeFilter: ['hidden'] });
  seen.observe(bar, { attributes: true, attributeFilter: ['hidden'] });
  next(w, quiet(full(w.clock)));
  const wrote = seen.takeRecords().map((r) => r.target.className || r.target.id);
  seen.disconnect();
  assert.deepEqual(wrote, [], 'a new snapshot wrote the hidden attribute of the closed dock or the empty filter bar again');
});

// Bug it catches (hcb36da54ad49): changing Date in Preferences on Diff Scan runs redrawAll() with the same Tests part
// object, drawing every Tests section into the hidden panel; returning to File Explorer compared p.part !== testsPart,
// skipped the redraw, and left Commit patterns and Suite speed visible in File Explorer.
test('returning from Diff Scan to File Explorer after a Date preference change hides Commit patterns and Suite speed', () => {
  const w = v2({ query: '?tab=tests&view=explorer' });
  next(w, TA.snap());
  const p = panel(w, 'tests');
  assert.ok(p.querySelector('.tests-table'), 'File Explorer shows the table');
  assert.equal(p.querySelector('.tests-patterns'), null, 'File Explorer does not show Commit patterns');
  $(w, '#sub-diffscan').click();
  const otherDate = Array.from(w.document.querySelectorAll('#customize-body input[name="choice-date"]')).find((i) => !i.checked);
  assert.ok(otherDate, 'Preferences has another Date option');
  otherDate.checked = true;
  otherDate.dispatchEvent(new w.Event('change', { bubbles: true }));
  $(w, '#sub-explorer').click();
  assert.equal(p.querySelector('.tests-patterns'), null, 'File Explorer shows Commit patterns after Date change on Diff Scan');
  assert.equal(p.querySelector('.tests-suite'), null, 'File Explorer shows Suite speed after Date change on Diff Scan');
  assert.ok(p.querySelector('.tests-table'), 'File Explorer still shows the table');
});

// Bug it catches (#3766): ?tab=terminal mounted #term-frame when /api/terms failed, and go('terminal') did not guard termState.on.
test('?tab=terminal and go(terminal) do not mount #term-frame when /api/terms fails', async () => {
  const w = v2({ width: 1381, query: '?tab=terminal', before: 'window.termsReply = { ok: false, status: 500, json: async () => null };' });
  assert.equal($(w, '#term-frame'), null, 'iframe not mounted while /api/terms is pending');
  assert.equal($(w, '#kpi-strip').hidden, true, 'no Live Floor flash while waiting for /api/terms');
  assert.equal($(w, '#workspace').hidden, true);
  await settle();
  await settle();
  assert.equal($(w, '#term-frame'), null, 'iframe not mounted after /api/terms fails');
  assert.equal(w.document.documentElement.dataset.ctDest, 'live', 'falls back to Live Floor on failure');
  assert.equal($(w, '#workspace').hidden, false);
  assert.equal($(w, '#nav-terminal').hidden, true);
  $(w, '#nav-terminal').click();
  assert.equal(w.document.documentElement.dataset.ctDest, 'live', 'clicking disabled Terminal stays on Live Floor');
  assert.equal($(w, '#term-frame'), null);
});

// Bug it catches (#3766): ?rule=, ?group=, and ?list= URLs jumped to Terminal when /api/terms resolved.
// dashboard-logic.ct2-shell.test.mjs tests all excluded queries; this case checks the shell wiring once.
const ON_REPLY = 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "local", enrolled: true, unlocked: false }) };';
test('?rule=dayusd stays on Live Floor without mounting Terminal', async () => {
  const w = v2({ width: 1381, query: '?rule=dayusd', before: ON_REPLY });
  await settle();
  await settle();
  assert.equal(w.document.documentElement.dataset.ctDest, 'live', '?rule=dayusd stays on Live Floor');
  assert.equal($(w, '#term-frame'), null, '?rule=dayusd does not mount Terminal iframe');
});

// Bug it catches (#3766): bare URL flashed Live Floor or let /api/terms hijack navigation done via setTab/params before resolve.
for (const [label, move] of [['setTab', (c) => c.setTab('rules')], ['params', (c) => c.params({ view: 'push' })]]) {
  test(`${label} before /api/terms resolves clears autoOpenTerm without a Live Floor flash`, async () => {
    const w = v2({ width: 1381, before: 'window.termsReply = new Promise((r) => { window.resolveTerms = r; });' });
    assert.equal($(w, '#kpi-strip').hidden, true, 'bare URL hides #kpi-strip before /api/terms resolves');
    assert.equal($(w, '#workspace').hidden, true, 'bare URL hides #workspace before /api/terms resolves');
    move(coreOf(w));
    assert.equal($(w, '#workspace').hidden, false, 'navigation reveals chosen view immediately');
    const expectedDest = w.document.documentElement.dataset.ctDest;
    w.resolveTerms({ ok: true, status: 200, json: async () => ({ mode: 'local', enrolled: true, unlocked: false }) });
    await settle();
    await settle();
    assert.equal(w.document.documentElement.dataset.ctDest, expectedDest, 'late /api/terms does not hijack navigation');
    assert.equal($(w, '#term-frame'), null);
  });
}

// Bug it catches (#3766): command palette listed Terminal when termState.on was false.
test('command palette hides Terminal when terminals are off', async () => {
  const wOff = v2({ width: 1381, query: '?tab=overview', before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "off", enrolled: false, unlocked: false }) };' });
  await settle();
  await settle();
  key(wOff, 'k', wOff.document.body, { ctrlKey: true });
  const inOff = $(wOff, '#cmdk-in');
  inOff.value = 'Terminal';
  inOff.dispatchEvent(new wOff.Event('input', { bubbles: true }));
  assert.equal(wOff.document.querySelectorAll('#cmdk-list .cmdk-item').length, 0, 'Terminal hidden in palette when off');
});

// Bug it catches (#3766): hiding Terminal in the palette when off must still show it when terminals are enabled.
test('command palette shows Terminal when terminals are enabled', async () => {
  const wOn = v2({ width: 1381, query: '?tab=overview', before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "local", enrolled: true, unlocked: false }) };' });
  await settle();
  await settle();
  key(wOn, 'k', wOn.document.body, { ctrlKey: true });
  const inOn = $(wOn, '#cmdk-in');
  inOn.value = 'Terminal';
  inOn.dispatchEvent(new wOn.Event('input', { bubbles: true }));
  const labels = Array.from(wOn.document.querySelectorAll('#cmdk-list .cmdk-item'), (b) => b.textContent);
  assert.ok(labels.some((t) => t.startsWith('Terminal')), `Terminal shown in palette when on: ${labels}`);
});

// Bug it catches (#3766): capture-phase onKey intercepted 1-9 and n while #term-frame held focus.
test('onKey ignores shortcuts while #term-frame holds focus on Terminal and works after focus escapes', async () => {
  const w = v2({ width: 1381, before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "local", enrolled: true, unlocked: false }) };' });
  await settle();
  await settle();
  const frame = $(w, '#term-frame');
  assert.ok(frame);
  frame.focus();
  assert.equal(w.document.activeElement, frame);
  key(w, '2', frame);
  key(w, 'n', w.document.body);
  assert.equal(w.document.documentElement.dataset.ctDest, 'terminal', '1-9 ignored while iframe focused');
  assert.equal($(w, '#action-dock').hidden, true, 'n ignored while iframe focused');

  w.dispatchEvent(new w.MessageEvent('message', {
    origin: w.location.origin,
    source: frame.contentWindow,
    data: { type: 'conveyor-term-focus-escape' },
  }));
  assert.equal(w.document.activeElement, $(w, '#nav-terminal'));
  key(w, '2', $(w, '#nav-terminal'));
  assert.equal(w.document.documentElement.dataset.ctDest, 'queue', 'shortcuts work after focus leaves iframe');
});

// Bug it catches (#3766): drawTerminal(null) left stale badge and termState.on on /api/terms failure, and
// badge count never refreshed periodically while visible on the Board (or spammed before 5 s / while hidden).
test('drawTerminal(null) clears stale badge and live /api/terms refresh runs at most every 5 s while visible', async () => {
  const w = v2({ width: 1381, query: '?tab=overview', before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "local", enrolled: true, unlocked: true, sessions: [{ id: "ct-1" }, { id: "ct-2" }] }) };' });
  await settle();
  await settle();
  let calls = 0;
  const realFetch = w.fetch;
  w.fetch = (url, opt) => { if (url === '/api/terms?state=1') calls += 1; return realFetch(url, opt); };
  assert.equal($(w, '#nav-terminal .nav-badge').textContent, '2');

  tick(w, 4000);
  await settle();
  assert.equal(calls, 0, 'no refresh before 5 s');

  Object.defineProperty(w.document, 'hidden', { configurable: true, get: () => true });
  tick(w, 1000);
  await settle();
  assert.equal(calls, 0, 'no refresh while document is hidden');

  Object.defineProperty(w.document, 'hidden', { configurable: true, get: () => false });
  w.termsReply = { ok: true, status: 200, json: async () => ({ mode: 'local', enrolled: true, unlocked: true, sessions: [{ id: 'ct-1' }] }) };
  tick(w, 1000);
  await settle();
  await settle();
  assert.equal(calls, 1, 'refreshes once at >= 5 s while visible');
  assert.equal($(w, '#nav-terminal .nav-badge').textContent, '1');

  tick(w, 1000);
  assert.equal(calls, 1, 'does not refresh again within 5 s');

  w.termsReply = { ok: false, status: 500, json: async () => null };
  tick(w, 4000);
  await settle();
  await settle();
  assert.equal(calls, 2);
  assert.equal($(w, '#nav-terminal .nav-badge').hidden, true, 'stale badge cleared on /api/terms failure');
  assert.equal($(w, '#nav-terminal').hidden, true, 'Terminal tab hidden when /api/terms fails');
});

// Bug it catches (#3766 E1/E5): a single failed /api/terms refresh (e.g. 502 tmux-failed) after opening Terminal
// moved the user off Terminal or hid the tab after switching to another tab with #term-frame still mounted.
test('failed /api/terms refresh after opening Terminal clears the stale badge and keeps Terminal accessible', async () => {
  const w = v2({ width: 1381, before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "local", enrolled: true, unlocked: true, sessions: [{ id: "ct-1" }, { id: "ct-2" }] }) };' });
  await settle();
  await settle();
  assert.equal(w.document.documentElement.dataset.ctDest, 'terminal');
  const frame = $(w, '#term-frame');
  assert.ok(frame);
  assert.equal($(w, '#nav-terminal .nav-badge').textContent, '2');

  w.termsReply = { ok: false, status: 502, json: async () => null };
  tick(w, 30000);
  await settle();
  await settle();
  assert.equal(w.document.documentElement.dataset.ctDest, 'terminal', 'stays in Terminal on transient failure');
  assert.equal($(w, '#term-view').hidden, false, 'Terminal view stays visible');
  assert.equal($(w, '#term-frame'), frame, 'existing Terminal iframe stays mounted');
  assert.equal($(w, '#nav-terminal').hidden, false, 'Terminal tab stays visible while working in it');
  assert.equal($(w, '#nav-terminal .nav-badge').hidden, true, 'stale badge cleared on failed refresh');

  $(w, '#nav-queue').click();
  assert.equal(w.document.documentElement.dataset.ctDest, 'queue');
  tick(w, 30000);
  await settle();
  await settle();
  assert.equal($(w, '#nav-terminal').hidden, false, 'Terminal tab stays visible on another tab while frame is mounted');
  assert.equal($(w, '#term-frame'), frame, 'existing Terminal iframe stays mounted on transient failure');
  assert.equal($(w, '#nav-terminal .nav-badge').hidden, true, 'stale badge stays cleared');
  $(w, '#nav-terminal').click();
  assert.equal(w.document.documentElement.dataset.ctDest, 'terminal', 'user can return to mounted Terminal after transient failure');
  assert.equal($(w, '#term-frame'), frame);

  w.termsReply = { ok: true, status: 200, json: async () => ({ mode: 'off', enrolled: false, unlocked: false }) };
  tick(w, 30000);
  await settle();
  await settle();
  assert.equal(w.document.documentElement.dataset.ctDest, 'live', 'explicit mode=off still moves to Live Floor');
  assert.equal($(w, '#term-frame'), null, 'explicit mode=off removes Terminal iframe');
  assert.equal($(w, '#nav-terminal').hidden, true, 'explicit mode=off hides Terminal tab');
});

// Bug it catches (#3766, #4621): ensureTermFrame hardcoded /terminal without forwarding allowlisted queries,
// left consumed session/open on the top URL, posted conveyor-term-open before iframe load, and Open in Terminal
// always opened a new browser tab instead of routing plain clicks into #term-frame via src/postMessage.
test('ensureTermFrame forwards allowlisted queries and Open in Terminal routes plain clicks in-Board', async () => {
  const wUrl = v2({
    width: 1381,
    query: '?tab=terminal&open=foreman&repo=api&session=s-2&extra=drop',
    before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "local", enrolled: true, unlocked: true, sessions: [] }) };',
  });
  await settle();
  await settle();
  const initialFrame = $(wUrl, '#term-frame');
  assert.ok(initialFrame);
  assert.equal(initialFrame.getAttribute('src'), '/terminal?open=foreman&repo=api&session=s-2');
  const urlParams = new URLSearchParams(wUrl.location.search);
  assert.equal(urlParams.get('session'), null, 'consumed session removed from top URL');
  assert.equal(urlParams.get('open'), null, 'consumed open removed from top URL');
  assert.equal(urlParams.get('tab'), 'terminal', 'tab preserved on top URL');
  assert.equal(urlParams.get('repo'), 'api', 'repo preserved on top URL');
  assert.equal(urlParams.get('extra'), 'drop', 'unrelated query param preserved on top URL');

  const data = full();
  data.panels.lanes = {
    rev: 'l1',
    data: {
      records: [{
        repo: 'api',
        fast: { present: true, branch: 'fast-lane', ahead: 1, dirty: 0, landing: { state: 'none' } },
        research: { present: true, branch: 'research', ahead: 0, dirty: 0, run: null },
      }],
    },
  };
  const w = v2({
    query: '?tab=overview&view=lanes',
    open: ['lanes'],
    before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "local", enrolled: true, unlocked: true, sessions: [] }) };',
  });
  deliver(w, data);
  await settle();
  await settle();
  const fastLink = panel(w, 'lanes').querySelector('a[data-act="open-fast-lane"]');
  const researchLink = panel(w, 'lanes').querySelector('a[data-act="open-research-lane"]');
  assert.ok(fastLink && researchLink);

  const shiftEv = new w.MouseEvent('click', { bubbles: true, cancelable: true, shiftKey: true });
  fastLink.dispatchEvent(shiftEv);
  assert.equal(shiftEv.defaultPrevented, false, 'Shift-click keeps native new-tab navigation');
  assert.equal($(w, '#term-frame'), null);

  const midEv = new w.MouseEvent('click', { bubbles: true, cancelable: true, button: 1 });
  fastLink.dispatchEvent(midEv);
  assert.equal(midEv.defaultPrevented, false, 'middle-click keeps native new-tab navigation');
  assert.equal($(w, '#term-frame'), null);

  // First plain click mounts #term-frame with allowlisted src.
  const firstClick = new w.MouseEvent('click', { bubbles: true, cancelable: true });
  fastLink.dispatchEvent(firstClick);
  assert.equal(firstClick.defaultPrevented, true);
  assert.equal(w.document.documentElement.dataset.ctDest, 'terminal');
  const frame = $(w, '#term-frame');
  assert.ok(frame);
  assert.equal(frame.getAttribute('src'), '/terminal?open=lane-fast&repo=api');

  // Second plain click while #term-frame is still loading queues conveyor-term-open until load fires.
  const posted = [];
  Object.defineProperty(frame, 'contentWindow', {
    configurable: true,
    value: { postMessage: (msg, origin) => posted.push({ msg, origin }) },
  });
  $(w, '#nav-live').click();
  const secondClick = new w.MouseEvent('click', { bubbles: true, cancelable: true });
  researchLink.dispatchEvent(secondClick);
  assert.equal(secondClick.defaultPrevented, true);
  assert.equal(w.document.documentElement.dataset.ctDest, 'terminal');
  assert.equal($(w, '#term-frame'), frame, 'reuses mounted iframe without replacing it');
  assert.equal(frame.getAttribute('src'), '/terminal?open=lane-fast&repo=api', 'does not reload iframe src');
  assert.equal(posted.length, 0, 'open request waits until iframe load fires');
  frame.dispatchEvent(new w.Event('load'));
  assert.deepEqual(JSON.parse(JSON.stringify(posted)), [{
    msg: { type: 'conveyor-term-open', open: 'lane-research', repo: 'api' },
    origin: w.location.origin,
  }]);

  // Third plain click after load posts immediately without reloading src.
  $(w, '#nav-live').click();
  fastLink.dispatchEvent(new w.MouseEvent('click', { bubbles: true, cancelable: true }));
  assert.equal(posted.length, 2);
  assert.deepEqual(JSON.parse(JSON.stringify(posted[1])), {
    msg: { type: 'conveyor-term-open', open: 'lane-fast', repo: 'api' },
    origin: w.location.origin,
  });
});

function pickCmdk(w, q, text) {
  key(w, 'k', w.document.body, { ctrlKey: true });
  const input = $(w, '#cmdk-in');
  input.value = q;
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  const items = Array.from(w.document.querySelectorAll('#cmdk-list .cmdk-item'));
  const hit = items.find((b) => b.textContent.includes(text));
  assert.ok(hit, `palette entry "${text}" found for "${q}" in [${items.map((b) => b.textContent).join(' | ')}]`);
  hit.click();
}

// Bug it catches (#3876): selecting Queued, Held, Blocked (Needs you), or Landed items in Cmd+K did not navigate to
// their view, open the Action Dock, or open the Card Inspector.
test('command palette navigates for Queued, Held, Blocked (Needs you), and Landed items', async () => {
  const w = v2({ width: 1381, query: '?tab=overview&dock=closed' });
  const data = full();
  deliver(w, data);
  await settle();

  pickCmdk(w, '#13', 'Broken build');
  assert.equal($(w, '#action-dock').hidden, false, 'Needs you dock opens for blocked card');
  assert.equal(w.document.activeElement?.dataset.card, 'sample\nc2-13', 'blocked card row focused in dock');

  pickCmdk(w, '#20', 'Next up');
  assert.equal(w.document.documentElement.dataset.ctDest, 'queue');
  assert.equal(w.document.documentElement.dataset.ctSub, 'board');
  assert.equal(w.document.activeElement?.dataset.issue, '20', 'queued card focused');

  pickCmdk(w, '#76', 'Split the PROD stack');
  assert.equal(w.document.documentElement.dataset.ctDest, 'queue');
  assert.equal(w.document.activeElement?.dataset.issue, '76', 'held card focused');

  pickCmdk(w, '#7', 'Landed one');
  assert.equal(w.document.documentElement.dataset.ctDest, 'live');
  assert.equal(w.document.documentElement.dataset.ctSub, 'landed');
  assert.equal($(w, '#card-inspect')?.hidden, false, 'Card Inspector opens for landed card');
});

test('command palette finds an open.held-only issue and reveals it behind a filter and closed group', async () => {
  const w = v2({ width: 1381, query: '?tab=overview&view=board&dock=closed' });
  deliver(w, withOpen());
  await settle();
  const row = () => $(w, '.board-col[data-col="held"] .bcard[data-issue="40"]');
  const group = row().closest('details');
  group.open = false;
  group.dispatchEvent(new w.Event('toggle'));
  const priority = $(w, 'select[data-act="bprio"]');
  priority.value = 'P1';
  priority.dispatchEvent(new w.Event('change'));
  assert.equal(row(), null, 'the priority filter hides the P3 issue');

  pickCmdk(w, '#40', 'Backlog thing');
  assert.equal(w.document.documentElement.dataset.ctDest, 'queue');
  assert.equal($(w, '.board-inspector-pane .board-inspector').dataset.issue, '40');
  assert.equal(row().closest('details').open, true);
  assert.equal(w.document.activeElement, row());
});

test('Pause all keeps the head and toast Undo when the 200 body is lost', async () => {
  const w = v2({ width: 1381, query: '?tab=overview' });
  deliver(w, two());
  await settle();
  w.replies = { machine: lostBody() };
  pickCmdk(w, 'Pause all', 'Pause all projects');
  await settle();
  assert.equal($(w, '#machine-head .machine-note'), null, 'legacy .machine-note is removed');
  assert.ok([...w.document.querySelectorAll('#toast-stack .toast')].some((el) =>
    el.textContent.includes('Started') && el.textContent.includes('Paused every project') && el.querySelector('button')));
});

test('Pause all projects with no answer releases the machine controls at the machine deadline', async () => {
  const w = v2({ width: 1381, query: '?tab=overview' });
  w.DASH_LIMITS.machine = 7;
  w.replies = { machine: new Promise(() => {}) };
  deliver(w, two());
  await settle();
  pickCmdk(w, 'Pause all', 'Pause all projects');
  const why = () => ([...w.document.querySelectorAll('#toast-stack .toast')].map((el) => el.textContent).join(' '));
  advance(w, 16999);
  await settle();
  assert.doesNotMatch(why(), /No answer/);
  advance(w, 1);
  await settle();
  assert.match(why(), /No answer from the Board\./);
  assert.equal($(w, '#machine-head [data-act="machine-pause"]').disabled, false);
  assert.equal($(w, '#machine-head [data-act="machine-pause"]').textContent, 'Try again');
});

// Bug it catches (#3876): Pause/Resume from Cmd+K bypassed /control or /machine with Undo toast, Switch scope did not
// call setProject, or Push landed fired an unconfirmed push on a single press instead of focusing the confirm button.
test('command palette runs Pause/Resume with Undo toast, switches scope, and focuses Push landed without pushing', async () => {
  const w = v2({ width: 1381, query: '?tab=overview' });
  const data = two();
  data.panels.board.data.unpushed = [{ card: 'c5-7', issue: 7, name: '#7', since: iso(Date.parse(data.updatedAt) - 600000) }];
  data.panels.board.data.fullTest = { command: true, running: null, last: null };
  const posts = [];
  const origFetch = w.fetch;
  w.fetch = async (url, init = {}) => {
    const method = String(init.method || 'GET').toUpperCase();
    if (method === 'POST') {
      const body = typeof init.body === 'string' ? JSON.parse(init.body) : null;
      posts.push({ url: String(url), body });
      return { ok: true, status: 200, headers: { get: () => null }, text: async () => JSON.stringify({ mode: body?.action === 'pause' ? 'pause' : 'run' }) };
    }
    return origFetch.call(w, url, init);
  };
  try {
    deliver(w, data);
    await settle();

    // Push landed focuses confirm button and sends NO POST request.
    pickCmdk(w, 'Push landed', 'Push landed (sample)');
    assert.equal(w.document.documentElement.dataset.ctDest, 'live');
    assert.equal(w.document.documentElement.dataset.ctSub, 'push');
    assert.equal(w.document.activeElement?.dataset.act, 'push-landed', 'Push landed button focused');
    assert.equal(posts.length, 0, 'single press never triggers an unconfirmed push');

    // Pause project posts to control and shows Undo toast whose click posts resume.
    pickCmdk(w, 'Pause sample', 'Pause sample');
    await settle();
    assert.deepEqual(posts[0], { url: 'control', body: { action: 'pause', args: [], repo: 'sample' } });
    const undoBtn = Array.from(w.document.querySelectorAll('#toast-stack .toast button')).find((b) => b.textContent === 'Undo');
    assert.ok(undoBtn, 'Undo toast shown for Pause sample');
    undoBtn.click();
    await settle();
    assert.deepEqual(posts[1], { url: 'control', body: { action: 'resume', args: [], repo: 'sample' } });

    // Pause all projects goes through head.js send, updates #machine-head and Cmd+K state before the next snapshot,
    // and shows an Undo toast whose click posts resume and restores Pause all projects.
    pickCmdk(w, 'Pause all', 'Pause all projects');
    await settle();
    assert.deepEqual(posts[2], { url: 'machine', body: { action: 'pause' } });
    assert.equal($(w, '#machine-head [data-act="machine-pause"]'), null, 'head bar hides Pause all projects while pending');
    assert.equal($(w, '#machine-head .machine-note'), null, 'legacy .machine-note is removed');
    const undoAll = Array.from(w.document.querySelectorAll('#toast-stack .toast')).find((el) => el.textContent.includes('Paused every project'))?.querySelector('button');
    assert.ok(undoAll, 'Undo toast shown for Pause all projects');
    key(w, 'k', w.document.body, { ctrlKey: true });
    const inAfter = $(w, '#cmdk-in');
    inAfter.value = 'all projects';
    inAfter.dispatchEvent(new w.Event('input', { bubbles: true }));
    const labelsAfter = Array.from(w.document.querySelectorAll('#cmdk-list .cmdk-item'), (b) => b.textContent);
    assert.ok(labelsAfter.some((t) => t.startsWith('Resume all projects')), `Cmd+K offers Resume all projects after pausing: ${labelsAfter}`);
    assert.ok(!labelsAfter.some((t) => t.startsWith('Pause all projects')), `Cmd+K no longer offers Pause all projects: ${labelsAfter}`);
    key(w, 'Escape', inAfter);
    undoAll.click();
    await settle();
    assert.deepEqual(posts[3], { url: 'machine', body: { action: 'resume' } });
    assert.ok($(w, '#machine-head [data-act="machine-pause"]'), 'head bar restores Pause all projects after Undo');

    // Switch scope updates URL ?project= via setProject.
    pickCmdk(w, 'Switch scope: widgetshop', 'Switch scope: widgetshop');
    assert.equal(new w.URL(w.location.href).searchParams.get('project'), 'widgetshop');
  } finally {
    w.fetch = origFetch;
  }
});

// Bug it catches (#4644 slice 3): Machine Pulse buttons showed legacy note lines or generic/duplicate progress
// instead of action-specific ACT_FEEDBACK progress, host facts, refusal reasons, and Undo.
test('head Pause all, Pulse project Pause, and Pulse Restart feed show ACT_FEEDBACK progress without legacy notes', async () => {
  const w = v2({ width: 1381, query: '?tab=overview' });
  const data = full();
  data.panels.board.data.state = 'running';
  data.panels.board.data.control.mode = 'run';
  data.panels.machine.data.state = 'running';
  let finish;
  const origFetch = w.fetch;
  w.fetch = async (url, init = {}) => {
    if (String(init.method || 'GET').toUpperCase() === 'POST') return new Promise((r) => { finish = r; });
    return origFetch.call(w, url, init);
  };
  try {
    deliver(w, data);
    await settle();
    $(w, '#pill-pulse').click();
    assert.equal($(w, '#machine-head .machine-note'), null, 'no empty .machine-note');
    assert.equal($(w, '#pulse-more .pulse-note'), null, 'no empty .pulse-note');

    // Project Pause shows Pausing + ring in button, then Started + host fact + Undo in toast.
    const projBtn = $(w, '#pulse-more [data-act="project-pause"][data-project="sample"]');
    projBtn.click();
    assert.equal(projBtn.classList.contains('is-run'), true);
    assert.equal(projBtn.textContent, 'Pausing');
    assert.ok(projBtn.querySelector('.af-ring'));
    assert.equal($(w, '#pulse-more .pulse-note'), null, 'no .pulse-note while running');
    finish({ ok: true, status: 200, headers: { get: () => null }, text: async () => JSON.stringify({ mode: 'pause' }) });
    await settle();
    assert.ok([...w.document.querySelectorAll('#toast-stack .toast')].some((el) =>
      el.textContent.includes('Started') && el.textContent.includes('Paused sample after current') && el.querySelector('button')?.textContent === 'Undo'));

    // Restart feed shows Restarting + ring in button, then Try again + reason on refusal.
    const rsBtn = $(w, '#pulse-more [data-act="pulse-restart"]');
    rsBtn.click(); // arm
    rsBtn.click(); // confirm
    assert.equal(rsBtn.classList.contains('is-run'), true);
    assert.equal(rsBtn.textContent, 'Restarting');
    assert.equal($(w, '#restart-note'), null, 'legacy #restart-note removed');
    finish({ ok: false, status: 500, headers: { get: () => null }, text: async () => 'collector busy' });
    await settle();
    assert.equal(rsBtn.textContent, 'Try again');
    assert.match(rsBtn.nextElementSibling?.textContent || '', /collector busy/);

    // Clicking Try again retries directly without re-arming.
    rsBtn.click();
    assert.equal(rsBtn.classList.contains('is-run'), true);
    assert.equal(rsBtn.textContent, 'Restarting');
    finish({ ok: true, status: 200, headers: { get: () => null }, text: async () => 'ok' });
    await settle();
    assert.equal(rsBtn.classList.contains('is-ok'), true);
    assert.match(rsBtn.textContent, /Started/);
    assert.ok([...w.document.querySelectorAll('#toast-stack .toast')].some((el) =>
      el.textContent.includes('Restarting. The page catches up in about a minute.')));

    // Pause all projects from head button shows Pausing + ring, then Started + host fact + Undo.
    const pauseAll = $(w, '#machine-head [data-act="machine-pause"]');
    pauseAll.click();
    assert.equal(pauseAll.classList.contains('is-run'), true);
    assert.equal(pauseAll.textContent, 'Pausing');
    finish({ ok: true, status: 200, headers: { get: () => null }, text: async () => 'paused' });
    await settle();
    assert.equal($(w, '#machine-head [data-act="machine-pause"]'), null);
    assert.ok([...w.document.querySelectorAll('#toast-stack .toast')].some((el) =>
      el.textContent.includes('Started') && el.textContent.includes('Paused every project') && el.querySelector('button')?.textContent === 'Undo'));
  } finally {
    w.fetch = origFetch;
  }
});

// Bug it catches (#3877 E1/E2/E3): timed-pause menu missing beside Pause or in Machine Pulse header, omitted
// "Until next 5h reset" with real .000000+00:00 reset timestamps, sent non-canonical --until args, skipped stamp()
// on the chip title or machine reply line, or showed "Resumes in resuming…" after the end time passed.
test('timed-pause menu offers durations, gates 5h reset, and ticks countdown chip', async () => {
  const nowMs = Date.parse('2026-12-21T02:00:00Z');
  const futureReset = '2026-12-21T05:00:00.000000+00:00';
  const w = v2({ width: 1381, query: '?tab=overview', now: nowMs });
  const tp = w.DASH_APP.timedPause;

  const data = full();
  data.panels.board.data.state = 'running';
  data.panels.board.data.control.mode = 'run';
  data.panels.board.data.guard = { fiveHourResetsAt: futureReset };
  data.panels.machine.data.state = 'running';
  const posts = [];
  const origFetch = w.fetch;
  w.fetch = async (url, init = {}) => {
    if (String(init.method || 'GET').toUpperCase() === 'POST') {
      const body = JSON.parse(init.body);
      posts.push({ url: String(url), body });
      const text = url === 'machine'
        ? 'conveyor: the machine\'s Conveyor is paused until 2026-12-21T04:00:00Z: no project starts a new card'
        : JSON.stringify({ mode: 'pause', pauseUntil: '2026-12-21T03:00:00Z' });
      return { ok: true, status: 200, headers: { get: () => null }, text: async () => text };
    }
    return origFetch.call(w, url, init);
  };
  try {
    deliver(w, data);
    await settle();

    const projSel = $(w, '[data-act="pause-timed"]');
    assert.ok(projSel, 'project timed-pause menu renders beside Pause');
    assert.deepEqual(Array.from(projSel.options, (o) => o.textContent), ['Timed pause…', '1 hour', '2 hours', '4 hours', 'Until next 5h reset']);
    const machSel = $(w, '#machine-head [data-act="machine-pause-timed"]');
    assert.ok(machSel, 'Machine Pulse timed-pause menu renders beside Pause all projects');
    assert.deepEqual(Array.from(machSel.options, (o) => o.textContent), ['For…', '1 hour', '2 hours', '4 hours', 'Until next 5h reset']);

    projSel.value = '3';
    projSel.dispatchEvent(new w.Event('change', { bubbles: true }));
    await settle();
    assert.deepEqual(posts[0], { url: 'control', body: { action: 'pause', args: ['--until', '2026-12-21T05:00:00Z'], repo: 'sample' } });
    const projChip = $(w, '.board-state [data-pause-until="2026-12-21T03:00:00Z"]');
    assert.ok(projChip, 'project countdown chip shows after timed pause');
    assert.match(projChip.textContent, /^Resumes in /);
    assert.equal(projChip.title, `Paused until ${w.DASH_APP.stamp(Date.parse('2026-12-21T03:00:00Z'), { date: true })}`);

    machSel.value = '1';
    machSel.dispatchEvent(new w.Event('change', { bubbles: true }));
    await settle();
    assert.deepEqual(posts[1], { url: 'machine', body: { action: 'pause', args: ['--for', '2h'] } });
    const machChip = $(w, '#machine-head [data-pause-until="2026-12-21T04:00:00Z"]');
    assert.ok(machChip, 'Machine Pulse countdown chip shows after timed machine pause');
    assert.equal(machChip.title, `Paused until ${w.DASH_APP.stamp(Date.parse('2026-12-21T04:00:00Z'), { date: true })}`);
    assert.ok([...w.document.querySelectorAll('#toast-stack .toast')].some((el) => el.textContent.includes(w.DASH_APP.stamp(Date.parse('2026-12-21T04:00:00Z'), { date: true }))), 'machine reply toast formats time with stamp()');

    tp.tick(w.document, Date.parse('2026-12-21T02:59:18Z'));
    assert.equal(projChip.textContent, 'Resumes in under a minute', 'tick updates project countdown chip with ago()');
    assert.equal(machChip.textContent, 'Resumes in 1 h 00 min', 'tick updates Machine Pulse countdown chip with ago()');

    tp.tick(w.document, Date.parse('2026-12-21T03:00:01Z'));
    assert.equal(projChip.textContent, 'Resuming…', 'expired pause shows Resuming… without duplicate prefix');
  } finally {
    w.fetch = origFetch;
  }
});

// Splits a CSS shorthand value on whitespace outside parentheses so calc(10px + env(...)) stays one token.
function splitCssValues(val) {
  const out = [];
  let cur = '', depth = 0;
  for (const ch of val.trim()) {
    if (ch === '(') depth++;
    else if (ch === ')') depth--;
    if (/\s/.test(ch) && depth === 0) {
      if (cur) { out.push(cur); cur = ''; }
    } else {
      cur += ch;
    }
  }
  if (cur) out.push(cur);
  return out;
}

// Applies matching stylesheet rules in cascade order via CSSOM (jsdom drops env() from getComputedStyle).
function effectiveProps(sheet, selector) {
  const props = {};
  for (const rule of sheet.cssRules) {
    if (rule.type !== 1 || !rule.selectorText?.split(',').some((s) => s.trim() === selector)) continue;
    const st = rule.style;
    if (st.padding) {
      const p = splitCssValues(st.padding);
      const [t, r = t, b = t, l = r] = p;
      props.paddingTop = t; props.paddingRight = r; props.paddingBottom = b; props.paddingLeft = l;
    }
    for (const k of ['paddingTop', 'paddingRight', 'paddingBottom', 'paddingLeft', 'right', 'width', 'inset']) {
      if (st[k]) props[k] = st[k];
    }
  }
  return props;
}

// Stylesheet and HTML head check: jsdom performs no layout, viewport-meta handling, or env() in getComputedStyle.
// Bug it catches (#3930 D1/D5 and follow-up F1): index.html lacked viewport-fit=cover / interactive-widget=resizes-content,
// ct-shell.css kept fixed 100dvh without --ct-term-vvh and .term-vv-pin positioning for the embedded Terminal tab,
// @media (max-width: 1400px) reset .topbar horizontal padding to 10px without side safe-area insets on 701px-1400px
// landscape phones (e.g. 844px), and right-edge .ct-pop, .drawer, and .toast-stack lacked env(safe-area-inset-right).
test('index.html viewport meta, Terminal pin rules, and landscape safe-area cascade hold across breakpoints', () => {
  assert.match(V2, /<meta\s+name="viewport"\s+content="[^"]*viewport-fit=cover[^"]*interactive-widget=resizes-content[^"]*">/);
  const sheet = read('ct-shell.css');
  assert.match(sheet, /\.ct\[data-ct-dest="terminal"\]\s+body\s*\{[^}]*height:\s*var\(--ct-term-vvh,\s*100dvh\);/);
  // Bug it catches: the 100vh minimum height of ct-base.css overrode the smaller height, so the keys bar stayed behind the soft keyboard.
  assert.match(sheet, /\.ct\[data-ct-dest="terminal"\]\s+body\s*\{[^}]*min-height:\s*0;/);
  const pinBlock = sheet.match(/\.ct\[data-ct-dest="terminal"\]\.term-vv-pin\s+body\s*\{([^}]*)\}/)?.[1] || '';
  assert.match(pinBlock, /position:\s*fixed;/);
  assert.match(pinBlock, /top:\s*var\(--ct-term-vv-top,\s*0px\);/);
  assert.match(pinBlock, /left:\s*0;/);
  assert.match(pinBlock, /right:\s*0;/);
  assert.match(pinBlock, /width:\s*100%;/);
  assert.match(pinBlock, /height:\s*var\(--ct-term-vvh,\s*100dvh\);/);
  // Safe-area check: jsdom performs no layout or env() resolution, so verify .term-view bottom inset rule directly.
  // Bug it catches (#4627): embedded Terminal omitted bottom safe area when unpinned or padded above the keyboard.
  assert.match(sheet, /\.ct\[data-ct-dest="terminal"\]:not\(\.term-kbd-open\):not\(\.term-vv-pin\)\s+\.term-view\s*\{\s*padding-bottom:\s*env\(safe-area-inset-bottom\);\s*\}/);
  const dom = new JSDOM('<!doctype html><html><head><style></style></head><body></body></html>');
  try {
    const st = dom.window.document.querySelector('style');
    for (const width of [390, 700, 844, 1100, 1280, 1400, 1440]) {
      st.textContent = cssAt(width);
      const topbar = effectiveProps(st.sheet, '.topbar');
      assert.match(topbar.paddingLeft || '', /env\(safe-area-inset-left\)/, `.topbar padding-left at ${width}px`);
      assert.match(topbar.paddingRight || '', /env\(safe-area-inset-right\)/, `.topbar padding-right at ${width}px`);
      if (width <= 1100) {
        assert.match(topbar.paddingTop || '', /env\(safe-area-inset-top\)/, `.topbar padding-top at ${width}px`);
      }
    }
    // At 844px (notched phone in landscape: matches <=1400 and <=1100, not <=700), every edge-to-edge bar and
    // right-edge fixed shell part must keep its safe-area insets after the full cascade.
    st.textContent = cssAt(844);
    for (const sel of ['.topbar', '.alert-strip', '.kpi-strip', '.subribbon', '.term-view', '.main-col']) {
      const p = effectiveProps(st.sheet, sel);
      assert.match(p.paddingLeft || '', /env\(safe-area-inset-left\)/, `${sel} padding-left at 844px`);
      assert.match(p.paddingRight || '', /env\(safe-area-inset-right\)/, `${sel} padding-right at 844px`);
    }
    // Bug it catches (h5cf8befc76e2): .plan-review.drawer's padding: 22px shorthand overrode .drawer's right safe-area inset.
    for (const sel of ['.action-dock', '.drawer', '.plan-review.drawer']) {
      assert.match(effectiveProps(st.sheet, sel).paddingRight || '', /env\(safe-area-inset-right\)/, `${sel} padding-right at 844px`);
    }
    for (const sel of ['.ct-pop', '.toast-stack']) {
      assert.match(effectiveProps(st.sheet, sel).right || '', /env\(safe-area-inset-right\)/, `${sel} right at 844px`);
    }
    // Phone (<=700px) keeps horizontal safe-area insets on .main-col as well.
    st.textContent = cssAt(390);
    const mainPhone = effectiveProps(st.sheet, '.main-col');
    assert.match(mainPhone.paddingLeft || '', /env\(safe-area-inset-left\)/, '.main-col padding-left at 390px');
    assert.match(mainPhone.paddingRight || '', /env\(safe-area-inset-right\)/, '.main-col padding-right at 390px');
  } finally {
    dom.window.close();
  }
});

test('at 390px the open Needs You dock leaves no side gutter or header gap', () => {
  const w = v2({ width: 390, query: '?dock=open' });
  const style = w.document.createElement('style');
  style.textContent = cssAt(390);
  w.document.head.append(style);
  deliver(w, full());
  const dock = $(w, '#action-dock');
  assert.equal(dock.hidden, false);
  assert.equal(w.getComputedStyle(dock).position, 'fixed');
  // jsdom resolves vw against its own viewport even with the phone rules applied.
  const css = effectiveProps(style.sheet, '.action-dock');
  assert.equal(css.width, '100vw');
  assert.match(css.inset, /^0(px)?$/);
});

async function bootTermVv() {
  const w = v2({ width: 390, before: ON_REPLY });
  Object.defineProperty(w, 'innerHeight', { configurable: true, writable: true, value: 844 });
  const scrollCalls = [];
  w.scrollTo = (x, y) => { scrollCalls.push([x, y]); };
  Object.defineProperty(w, 'scrollY', { configurable: true, writable: true, value: 0 });
  const vv = makeFakeVisualViewport(w, { height: 844 });
  await settle();
  await settle();
  const frame = $(w, '#term-frame');
  const posted = [];
  Object.defineProperty(frame, 'contentWindow', {
    configurable: true,
    value: { postMessage: (msg, origin) => posted.push({ msg, origin }) },
  });
  return { w, vv, root: w.document.documentElement, frame, posted, scrollCalls };
}

// Bug it catches (#3930 D1): embedded Board Terminal tab ignored visualViewport resize/offsetTop, reacted to pinch-zoom
// or zero height, leaked listeners or pin styles across tab switches, or missed posting conveyor-term-keyboard-closed.
test('embedded Terminal visualViewport pins, ignores pinch-zoom/zero height, restores with postMessage, and cleans up on tab switch', async () => {
  const { w, vv, root, posted, scrollCalls } = await bootTermVv();
  assert.equal(root.dataset.ctDest, 'terminal');
  assert.equal(vv.counts.resize, 1);
  assert.equal(vv.counts.scroll, 1);

  // Shrink >= 100px with offsetTop -> pins and sets custom properties on documentElement.
  vv.height = 480;
  vv.offsetTop = 24;
  vv.emit('resize');
  assert.equal(root.classList.contains('term-vv-pin'), true);
  assert.equal(root.style.getPropertyValue('--ct-term-vvh'), '480px');
  assert.equal(root.style.getPropertyValue('--ct-term-vv-top'), '24px');

  // Scroll event updates --ct-term-vv-top.
  vv.offsetTop = 40;
  vv.emit('scroll');
  assert.equal(root.style.getPropertyValue('--ct-term-vv-top'), '40px');

  // Pinch-zoom (scale > 1.01) and zero height are ignored.
  vv.scale = 1.5;
  vv.height = 300;
  vv.offsetTop = 100;
  vv.emit('resize');
  assert.equal(root.style.getPropertyValue('--ct-term-vvh'), '480px');
  assert.equal(root.style.getPropertyValue('--ct-term-vv-top'), '40px');

  vv.scale = 1;
  vv.height = 0;
  vv.emit('resize');
  assert.equal(root.classList.contains('term-vv-pin'), true);
  assert.equal(root.style.getPropertyValue('--ct-term-vvh'), '480px');

  // Returning to full height clears pin/vars, scrolls to (0, 0), and posts conveyor-term-keyboard-closed same-origin.
  Object.defineProperty(w, 'scrollY', { configurable: true, writable: true, value: 40 });
  vv.height = 844;
  vv.offsetTop = 0;
  vv.emit('resize');
  assert.equal(root.classList.contains('term-vv-pin'), false);
  assert.equal(root.style.getPropertyValue('--ct-term-vvh'), '');
  assert.equal(root.style.getPropertyValue('--ct-term-vv-top'), '');
  assert.deepEqual(scrollCalls, [[0, 0]]);
  assert.deepEqual(JSON.parse(JSON.stringify(posted)), [
    { msg: { type: 'conveyor-term-keyboard-closed' }, origin: w.location.origin },
  ]);

  // Sub-100px shrink pins and restores without posting keyboard-closed.
  posted.length = 0;
  vv.height = 745;
  vv.emit('resize');
  assert.equal(root.classList.contains('term-vv-pin'), true);
  vv.height = 844;
  vv.emit('resize');
  assert.equal(root.classList.contains('term-vv-pin'), false);
  assert.deepEqual(posted, []);

  // Android resizes-content (innerHeight shrinks with vv.height) still posts keyboard-closed on >= 100px recovery.
  Object.defineProperty(w, 'innerHeight', { configurable: true, writable: true, value: 480 });
  vv.height = 480;
  vv.emit('resize');
  assert.equal(root.classList.contains('term-vv-pin'), false);
  Object.defineProperty(w, 'innerHeight', { configurable: true, writable: true, value: 844 });
  vv.height = 844;
  vv.emit('resize');
  assert.deepEqual(JSON.parse(JSON.stringify(posted)), [
    { msg: { type: 'conveyor-term-keyboard-closed' }, origin: w.location.origin },
  ]);

  // Switching away from Terminal while pinned clears pin/vars, scrolls to (0, 0), removes listeners, and does not post.
  posted.length = 0;
  scrollCalls.length = 0;
  vv.height = 500;
  vv.offsetTop = 18;
  vv.emit('resize');
  assert.equal(root.classList.contains('term-vv-pin'), true);
  Object.defineProperty(w, 'scrollY', { configurable: true, writable: true, value: 18 });
  $(w, '#nav-live').click();
  assert.equal(root.dataset.ctDest, 'live');
  assert.equal(vv.counts.resize, 0);
  assert.equal(vv.counts.scroll, 0);
  assert.equal(root.classList.contains('term-vv-pin'), false);
  assert.equal(root.style.getPropertyValue('--ct-term-vvh'), '');
  assert.equal(root.style.getPropertyValue('--ct-term-vv-top'), '');
  assert.deepEqual(scrollCalls, [[0, 0]]);
  assert.deepEqual(posted, []);

  // Events while on another tab do not re-pin or mutate CSS vars.
  vv.height = 420;
  vv.offsetTop = 10;
  vv.emit('resize');
  vv.emit('scroll');
  assert.equal(root.classList.contains('term-vv-pin'), false);
  assert.equal(root.style.getPropertyValue('--ct-term-vvh'), '');

  // Returning to Terminal re-attaches listeners and pins immediately to the already-shrunk viewport.
  $(w, '#nav-terminal').click();
  assert.equal(root.dataset.ctDest, 'terminal');
  assert.equal(vv.counts.resize, 1);
  assert.equal(vv.counts.scroll, 1);
  assert.equal(root.classList.contains('term-vv-pin'), true);
  assert.equal(root.style.getPropertyValue('--ct-term-vvh'), '420px');
  assert.equal(root.style.getPropertyValue('--ct-term-vv-top'), '10px');
});

// Bug it catches (#4546 D5): the Board's page-tab row (.top-nav) stayed visible while the phone terminal
// keyboard was open, or kept term-kbd-open stuck after untrusted messages, keyboard dismiss, or tab switch.
test('embedded Terminal toggles term-kbd-open on trusted keyboard-state messages and clears it on close or tab switch', async () => {
  const sheet = read('ct-shell.css');
  assert.match(sheet, /@media\s*\(pointer:\s*coarse\),\s*\(max-width:\s*700px\)\s*\{(?:[^{}]|\{[^}]*\})*\.ct\[data-ct-dest="terminal"\]\.term-kbd-open\s+\.top-nav\s*\{\s*display:\s*none;\s*\}/);

  const { w, vv, root, frame } = await bootTermVv();
  const send = (data, origin = w.location.origin, source = frame.contentWindow) => {
    w.dispatchEvent(new w.MessageEvent('message', { data, origin, source }));
  };

  send({ type: 'conveyor-term-keyboard-state', open: true }, 'https://evil.example', frame.contentWindow);
  send({ type: 'conveyor-term-keyboard-state', open: true }, w.location.origin, {});
  assert.equal(root.classList.contains('term-kbd-open'), false);

  send({ type: 'conveyor-term-keyboard-state', open: true });
  assert.equal(root.classList.contains('term-kbd-open'), true);

  // Keyboard dismiss via visualViewport recovery clears term-kbd-open.
  vv.height = 480;
  vv.emit('resize');
  vv.height = 844;
  vv.emit('resize');
  assert.equal(root.classList.contains('term-kbd-open'), false);

  // Leaving Terminal clears term-kbd-open, and messages while away do not re-apply it.
  send({ type: 'conveyor-term-keyboard-state', open: true });
  assert.equal(root.classList.contains('term-kbd-open'), true);
  $(w, '#nav-live').click();
  assert.equal(root.classList.contains('term-kbd-open'), false);
  send({ type: 'conveyor-term-keyboard-state', open: true });
  assert.equal(root.classList.contains('term-kbd-open'), false);
});

// Bug it catches (#4627 D3): the embedded Board Terminal tab kept a stale offset/old height after a turn with no
// event, failed to re-measure on pageshow/visibilitychange, or lost the keyboard offset during a turn.
test('embedded Terminal settles turns to top 0 without keyboard and keeps offset above keyboard until close', async () => {
  const { w, vv, root, frame, posted, scrollCalls } = await bootTermVv();
  const raf = makeFakeRaf(w);
  const send = (data) => {
    w.dispatchEvent(new w.MessageEvent('message', { data, origin: w.location.origin, source: frame.contentWindow }));
  };

  // Turn with no keyboard open: stale offset (24) and old height (390) settle to full height (844) with no event.
  Object.defineProperty(w, 'innerHeight', { configurable: true, writable: true, value: 844 });
  Object.defineProperty(w, 'scrollY', { configurable: true, writable: true, value: 24 });
  vv.height = 390;
  vv.offsetTop = 24;
  w.dispatchEvent(new w.Event('orientationchange'));
  raf.step(16);
  vv.height = 844;
  vv.offsetTop = 24;
  raf.advance(350);
  assert.equal(raf.pending, 0);
  assert.equal(root.classList.contains('term-vv-pin'), false);
  assert.equal(root.style.getPropertyValue('--ct-term-vvh'), '');
  assert.equal(root.style.getPropertyValue('--ct-term-vv-top'), '');
  assert.deepEqual(scrollCalls, [[0, 0]]);

  // Non-turn visualViewport events with no keyboard and stale offsetTop must stay unpinned.
  vv.emit('scroll');
  vv.emit('resize');
  assert.equal(root.classList.contains('term-vv-pin'), false);
  assert.equal(root.style.getPropertyValue('--ct-term-vvh'), '');
  assert.equal(root.style.getPropertyValue('--ct-term-vv-top'), '');

  // pageshow clears stale offset when unpinned and keyboard is closed.
  scrollCalls.length = 0;
  vv.height = 800;
  vv.offsetTop = 18;
  w.dispatchEvent(new w.Event('pageshow'));
  assert.equal(root.classList.contains('term-vv-pin'), true);
  assert.equal(root.style.getPropertyValue('--ct-term-vvh'), '800px');
  assert.equal(root.style.getPropertyValue('--ct-term-vv-top'), '0px');
  assert.deepEqual(scrollCalls, [[0, 0]]);

  // Turn with keyboard open keeps offset and height above the keyboard, then restores and notifies on close.
  posted.length = 0;
  scrollCalls.length = 0;
  send({ type: 'conveyor-term-keyboard-state', open: true });
  assert.equal(root.classList.contains('term-kbd-open'), true);
  Object.defineProperty(w, 'innerWidth', { configurable: true, writable: true, value: 390 });
  Object.defineProperty(w, 'innerHeight', { configurable: true, writable: true, value: 844 });
  vv.height = 150;
  vv.offsetTop = 10;
  w.dispatchEvent(new w.Event('orientationchange'));
  raf.step(16);
  vv.height = 480;
  vv.offsetTop = 24;
  raf.advance(350);
  assert.equal(raf.pending, 0);
  assert.equal(root.classList.contains('term-vv-pin'), true);
  assert.equal(root.style.getPropertyValue('--ct-term-vvh'), '480px');
  assert.equal(root.style.getPropertyValue('--ct-term-vv-top'), '24px');

  // Keyboard closes while hidden with stale offsetTop=24: returning via pageshow clears pin,
  // dismisses term-kbd-open, scrolls to 0, and posts conveyor-term-keyboard-closed.
  Object.defineProperty(w, 'scrollY', { configurable: true, writable: true, value: 24 });
  vv.height = 844;
  vv.offsetTop = 24;
  w.dispatchEvent(new w.Event('pageshow'));
  assert.equal(root.classList.contains('term-vv-pin'), false);
  assert.equal(root.classList.contains('term-kbd-open'), false);
  assert.equal(root.style.getPropertyValue('--ct-term-vvh'), '');
  assert.equal(root.style.getPropertyValue('--ct-term-vv-top'), '');
  assert.deepEqual(scrollCalls, [[0, 0]]);
  assert.deepEqual(JSON.parse(JSON.stringify(posted)), [
    { msg: { type: 'conveyor-term-keyboard-closed' }, origin: w.location.origin },
  ]);

  // Turn with keyboard open followed by keyboard close (offsetTop=0) on vv resize also restores and notifies.
  posted.length = 0;
  scrollCalls.length = 0;
  send({ type: 'conveyor-term-keyboard-state', open: true });
  vv.height = 480;
  vv.offsetTop = 24;
  vv.emit('resize');
  assert.equal(root.classList.contains('term-vv-pin'), true);
  Object.defineProperty(w, 'scrollY', { configurable: true, writable: true, value: 24 });
  vv.height = 844;
  vv.offsetTop = 0;
  vv.emit('resize');
  assert.equal(root.classList.contains('term-vv-pin'), false);
  assert.equal(root.classList.contains('term-kbd-open'), false);
  assert.equal(root.style.getPropertyValue('--ct-term-vvh'), '');
  assert.equal(root.style.getPropertyValue('--ct-term-vv-top'), '');
  assert.deepEqual(scrollCalls, [[0, 0]]);
  assert.deepEqual(JSON.parse(JSON.stringify(posted)), [
    { msg: { type: 'conveyor-term-keyboard-closed' }, origin: w.location.origin },
  ]);
});

// Bug it catches (#4644 slice 3 E4/E6): retrying Restart feed after reopening Machine Pulse painted the detached
// button instead of the live button, and starting alert-restart reused feed-restart without dropping pulse-restart's focus map.
test('Restart feed retries on live redrawn button and keeps distinct focuses isolated', async () => {
  const w = v2({ width: 1381, query: '?tab=overview' });
  const data = full();
  data.panels.board.data.state = 'running';
  data.panels.board.data.control.mode = 'run';
  data.panels.machine.data.state = 'running';
  let finish;
  const origFetch = w.fetch;
  w.fetch = async (url, init = {}) => {
    if (String(init.method || 'GET').toUpperCase() === 'POST') return new Promise((r) => { finish = r; });
    return origFetch.call(w, url, init);
  };
  try {
    deliver(w, data);
    await settle();
    $(w, '#pill-pulse').click();
    const b1 = $(w, '#pulse-more [data-act="pulse-restart"]');
    b1.click(); // arm
    b1.click(); // confirm
    finish({ ok: false, status: 500, headers: { get: () => null }, text: async () => 'busy' });
    await settle();
    assert.equal(b1.textContent, 'Try again');

    // E4: close and reopen Machine Pulse so drawPulseMore creates live b2, then click Try again on b2.
    $(w, '#pill-pulse').click();
    $(w, '#pill-pulse').click();
    const b2 = $(w, '#pulse-more [data-act="pulse-restart"]');
    assert.notEqual(b2, b1);
    assert.equal(b2.textContent, 'Try again');
    b2.click();
    assert.equal(b2.disabled, true, 'live b2 transitions to Restarting on retry');
    assert.equal(b2.classList.contains('is-run'), true);
    assert.equal(b2.textContent, 'Restarting');
    assert.equal(w.document.querySelectorAll('#toast-stack .toast.run').length, 0, 'no running toast while live b2 is visible');
    finish({ ok: false, status: 500, headers: { get: () => null }, text: async () => 'still busy' });
    await settle();

    // E6: close Machine Pulse, start alert-restart (same key feed-restart), reopen Machine Pulse.
    $(w, '#pill-pulse').click();
    coreOf(w).restart({ btn: null, focus: 'alert-restart', page: 'Alerts' });
    $(w, '#pill-pulse').click();
    const b3 = $(w, '#pulse-more [data-act="pulse-restart"]');
    assert.equal(b3.dataset.focus, 'pulse-restart', 'pulse-restart keeps its own data-focus');
    assert.equal(b3.classList.contains('is-run'), false, 'pulse-restart does not show alert-restart progress');
    finish({ ok: true, status: 200, headers: { get: () => null }, text: async () => 'ok' });
    await settle();
  } finally {
    w.fetch = origFetch;
  }
});

// Bug it catches (#4644 slice 3 E5): refreshToasts() overwrote IntersectionObserver's inView=false, removing
// the scroll-away running toast whenever an overlay closed.
test('refreshToasts preserves IntersectionObserver inView=false when an overlay closes', async () => {
  const w = v2({ width: 1381, query: '?tab=overview' });
  const observers = [];
  w.IntersectionObserver = class {
    constructor(cb) { this.cb = cb; this.targets = []; observers.push(this); }
    observe(el) { this.targets.push(el); }
    disconnect() {}
  };
  try {
    deliver(w, full());
    await settle();
    const btn = w.document.createElement('button');
    btn.dataset.focus = 'io-test-btn';
    w.document.body.append(btn);
    const h = w.ACT_FEEDBACK.start({ key: 'io-test-key', focus: 'io-test-btn', btn, page: 'Tests', running: 'Filing', done: 'Filed' });
    assert.ok(h);
    const obs = observers.find((o) => o.targets.includes(btn));
    assert.ok(obs, 'IntersectionObserver watches the button');
    obs.cb([{ isIntersecting: false }]);
    assert.equal(w.document.querySelectorAll('#toast-stack .toast.run').length, 1, 'toast shows when scrolled out of view');
    w.ACT_FEEDBACK.refreshToasts();
    assert.equal(w.document.querySelectorAll('#toast-stack .toast.run').length, 1, 'toast stays after refreshToasts');
    h.ok();
    w.ACT_FEEDBACK.clear('io-test-key');
    btn.remove();
  } finally {
    delete w.IntersectionObserver;
  }
});

// Bug it catches (#4644 slice 3 E7): restartHere() used a fixed data-focus="panel-restart", so pressing the
// second inline restart button painted and cleared the first button instead.
test('restartHere gives each panel its own data-focus so the second button tracks its own state', async () => {
  const w = v2({ width: 1381, query: '?tab=overview' });
  let finish;
  const origFetch = w.fetch;
  w.fetch = async (url, init = {}) => {
    if (String(init.method || 'GET').toUpperCase() === 'POST') return new Promise((r) => { finish = r; });
    return origFetch.call(w, url, init);
  };
  try {
    deliver(w, full());
    await settle();
    const core = coreOf(w);
    const box1 = core.restartHere('cost:err');
    const box2 = core.restartHere('needs');
    w.document.body.append(box1, box2);
    const b1 = box1.querySelector('button'), b2 = box2.querySelector('button');
    assert.notEqual(b1.dataset.focus, b2.dataset.focus);
    b2.click(); // arm
    b2.click(); // confirm
    assert.equal(b2.disabled, true);
    assert.equal(b2.textContent, 'Restarting');
    assert.equal(b1.disabled, false);
    finish({ ok: false, status: 500, headers: { get: () => null }, text: async () => 'fail-2' });
    await settle();
    assert.equal(b2.disabled, false);
    assert.equal(b2.textContent, 'Try again');
    assert.match(b2.nextElementSibling?.textContent || '', /fail-2/);
    assert.equal(b1.textContent, 'Restart the Board\'s feed');
    w.ACT_FEEDBACK.clear('feed-restart');
    box1.remove();
    box2.remove();
  } finally {
    w.fetch = origFetch;
  }
});

// Bug it catches (#4644 slice 3 E7): app.js scoped restartButton only by panel ID, so two projects' Fast lanes
// in the Lanes panel shared data-focus="panel-restart:lanes" and left the second button stuck on Restarting.
test('Lanes panel gives each project Fast lane restart button its own data-focus', async () => {
  const data = full();
  data.panels.lanes = {
    data: {
      cardsError: 'read failed',
      records: [
        { repo: 'alpha', fast: { present: true, branch: 'fast-a', ahead: 1, dirty: 0, tracked: 0, subject: 'a', landing: null, run: null }, research: null },
        { repo: 'beta', fast: { present: true, branch: 'fast-b', ahead: 2, dirty: 0, tracked: 0, subject: 'b', landing: null, run: null }, research: null },
      ],
    },
  };
  const w = v2({ width: 1381, query: '?tab=overview&view=lanes', open: ['lanes'] });
  let finish;
  const origFetch = w.fetch;
  w.fetch = async (url, init = {}) => {
    if (String(init.method || 'GET').toUpperCase() === 'POST') return new Promise((r) => { finish = r; });
    return origFetch.call(w, url, init);
  };
  try {
    deliver(w, data);
    await settle();
    const btns = [...panel(w, 'lanes').querySelectorAll('button[data-act="restart"]')];
    assert.equal(btns.length, 2, 'both Fast lanes render an inline restart button');
    const [b1, b2] = btns;
    assert.notEqual(b1.dataset.focus, b2.dataset.focus);
    assert.equal(b1.dataset.focus, 'panel-restart:lanes:fast:alpha');
    assert.equal(b2.dataset.focus, 'panel-restart:lanes:fast:beta');
    b2.click(); // arm
    b2.click(); // confirm
    assert.equal(b2.disabled, true);
    assert.equal(b2.textContent, 'Restarting');
    assert.equal(b1.disabled, false);
    assert.equal(b1.textContent, 'Restart the Board\'s feed');
    finish({ ok: false, status: 500, headers: { get: () => null }, text: async () => 'lanes-fail-2' });
    await settle();
    assert.equal(b2.disabled, false);
    assert.equal(b2.textContent, 'Try again');
    assert.match(b2.nextElementSibling?.textContent || '', /lanes-fail-2/);
    assert.equal(b1.textContent, 'Restart the Board\'s feed');
    w.ACT_FEEDBACK.clear('feed-restart');
  } finally {
    w.fetch = origFetch;
  }
});

// Bug it catches (#4644 follow-up F1): Machine Pulse and Menu action toasts omitted onShow, so clicking Show
// after running from Cmd+K or closing the popover never reopened the popover or focused the control.
test('Show on Machine Pulse and Menu action toasts opens the popover and focuses the control', async () => {
  const w = v2({ width: 1381, query: '?tab=overview' });
  const data = full();
  data.panels.board.data.state = 'running';
  data.panels.board.data.control.mode = 'run';
  data.panels.machine.data.state = 'running';
  let finish;
  const origFetch = w.fetch;
  w.fetch = async (url, init = {}) => {
    if (String(init.method || 'GET').toUpperCase() === 'POST') return new Promise((r) => { finish = r; });
    return origFetch.call(w, url, init);
  };
  const showBtn = () => [...w.document.querySelectorAll('#toast-stack .toast button')].find((b) => b.textContent === 'Show');
  try {
    deliver(w, data);
    await settle();

    // 1. Cmd+K Pause all projects while #pulse-pop is hidden (running toast opens popover; failed toast focuses Try again).
    pickCmdk(w, 'Pause all', 'Pause all projects');
    assert.equal($(w, '#pulse-pop').hidden, true);
    assert.ok(showBtn(), 'Cmd+K Pause all shows a toast with Show');
    showBtn().click();
    assert.equal($(w, '#pulse-pop').hidden, false, 'Show opens #pulse-pop and keeps it open across double onShow');
    assert.equal($(w, '#machine-head [data-act="machine-pause"]').textContent, 'Pausing');
    finish({ ok: false, status: 500, headers: { get: () => null }, text: async () => 'busy' });
    await settle();
    $(w, '#pill-pulse').click(); // close while failed
    assert.ok(showBtn(), 'closed failed Pause all toast has Show');
    showBtn().click();
    assert.equal($(w, '#pulse-pop').hidden, false);
    assert.equal(w.document.activeElement, $(w, '#machine-head [data-act="machine-pause"]'));
    w.ACT_FEEDBACK.clear('machine-toggle');
    $(w, '#pill-pulse').click(); // close

    // 2. Project Pause started in Machine Pulse, then popover closed.
    $(w, '#pill-pulse').click();
    $(w, '#pulse-more [data-act="project-pause"][data-project="sample"]').click();
    $(w, '#pill-pulse').click();
    assert.equal($(w, '#pulse-pop').hidden, true);
    assert.ok(showBtn(), 'closed project Pause toast has Show');
    showBtn().click();
    assert.equal($(w, '#pulse-pop').hidden, false);
    assert.equal($(w, '#pulse-more [data-act="project-pause"][data-project="sample"]').textContent, 'Pausing');
    finish({ ok: false, status: 500, headers: { get: () => null }, text: async () => 'busy' });
    await settle();
    $(w, '#pill-pulse').click(); // close while failed
    assert.ok(showBtn(), 'closed failed project Pause toast has Show');
    showBtn().click();
    assert.equal($(w, '#pulse-pop').hidden, false);
    assert.equal(w.document.activeElement, $(w, '#pulse-more [data-act="project-pause"][data-project="sample"]'));
    w.ACT_FEEDBACK.clear('pulse:proj:sample');
    $(w, '#pill-pulse').click(); // close

    // 3. Pulse Restart feed started in Machine Pulse, then popover closed.
    $(w, '#pill-pulse').click();
    const pr = $(w, '#pulse-more [data-act="pulse-restart"]');
    pr.click(); pr.click();
    $(w, '#pill-pulse').click();
    assert.equal($(w, '#pulse-pop').hidden, true);
    assert.ok(showBtn(), 'closed Pulse Restart feed toast has Show');
    showBtn().click();
    assert.equal($(w, '#pulse-pop').hidden, false);
    assert.equal($(w, '#pulse-more [data-act="pulse-restart"]').textContent, 'Restarting');
    finish({ ok: false, status: 500, headers: { get: () => null }, text: async () => 'busy' });
    await settle();
    $(w, '#pill-pulse').click(); // close while failed
    assert.ok(showBtn(), 'closed failed Pulse Restart feed toast has Show');
    showBtn().click();
    assert.equal($(w, '#pulse-pop').hidden, false);
    assert.equal(w.document.activeElement, $(w, '#pulse-more [data-act="pulse-restart"]'));
    w.ACT_FEEDBACK.clear('feed-restart');
    $(w, '#pill-pulse').click(); // close

    // 4. Menu Restart feed started in Menu during a feed fault, then popover closed.
    $(w, '#restart').hidden = false;
    $(w, '#btn-mobile-menu').click();
    const mr = $(w, '#menu-pop [data-act="menu-restart"]');
    mr.click(); mr.click();
    $(w, '#btn-mobile-menu').click();
    assert.equal($(w, '#menu-pop').hidden, true);
    assert.ok(showBtn(), 'closed Menu Restart feed toast has Show');
    showBtn().click();
    assert.equal($(w, '#menu-pop').hidden, false);
    assert.equal($(w, '#menu-pop [data-act="menu-restart"]').textContent, 'Restarting');
    finish({ ok: false, status: 500, headers: { get: () => null }, text: async () => 'busy' });
    await settle();
    $(w, '#btn-mobile-menu').click(); // close while failed
    assert.ok(showBtn(), 'closed failed Menu Restart feed toast has Show');
    showBtn().click();
    assert.equal($(w, '#menu-pop').hidden, false);
    assert.equal(w.document.activeElement, $(w, '#menu-pop [data-act="menu-restart"]'));
    w.ACT_FEEDBACK.clear('feed-restart');
  } finally {
    w.fetch = origFetch;
  }
});

// Bug it catches (#4644 follow-up F2): pauseMachine() treated sendMachine()'s false return while already running
// as missing machine state and emitted a false "state is not ready" error toast.
test('duplicate Cmd+K Pause all while running shows no state-is-not-ready error toast', async () => {
  const w = v2({ width: 1381, query: '?tab=overview' });
  const data = full();
  data.panels.machine.data.state = 'running';
  const posts = [];
  let finish;
  const origFetch = w.fetch;
  w.fetch = async (url, init = {}) => {
    if (String(init.method || 'GET').toUpperCase() === 'POST') {
      posts.push(String(url));
      return new Promise((r) => { finish = r; });
    }
    return origFetch.call(w, url, init);
  };
  try {
    deliver(w, data);
    await settle();
    pickCmdk(w, 'Pause all', 'Pause all projects');
    assert.equal(posts.length, 1);
    assert.equal(w.ACT_FEEDBACK.isRunning('machine-toggle'), true);

    pickCmdk(w, 'Pause all', 'Pause all projects');
    await settle();
    assert.equal(posts.length, 1, 'duplicate Cmd+K toggle sends no second POST');
    const toasts = [...w.document.querySelectorAll('#toast-stack .toast')].map((el) => el.textContent).join(' ');
    assert.doesNotMatch(toasts, /state is not ready/);
    finish({ ok: true, status: 200, headers: { get: () => null }, text: async () => 'ok' });
    await settle();
  } finally {
    w.fetch = origFetch;
  }
});

// Bug it catches (#4644 follow-up F3): after POST /machine failed (setting sent = null), a later snapshot changing
// d.state did not clear MACHINE_KEY, so a subsequent onSnapshot() showed a stale "Pausing failed" toast.
test('machine state change clears a prior refusal even when sent is null', async () => {
  const w = v2({ width: 1381, query: '?tab=overview' });
  const data = full();
  data.panels.machine.data.state = 'running';
  let finish;
  const origFetch = w.fetch;
  w.fetch = async (url, init = {}) => {
    if (String(init.method || 'GET').toUpperCase() === 'POST') return new Promise((r) => { finish = r; });
    return origFetch.call(w, url, init);
  };
  try {
    deliver(w, data);
    await settle();
    $(w, '#pill-pulse').click();
    $(w, '#machine-head [data-act="machine-pause"]').click();
    finish({ ok: false, status: 500, headers: { get: () => null }, text: async () => 'busy' });
    await settle();
    assert.equal(w.ACT_FEEDBACK.stateOf('machine-toggle')?.phase, 'bad');
    $(w, '#pill-pulse').click(); // close popover

    const nextData = JSON.parse(JSON.stringify(data));
    nextData.panels.machine.data.state = 'paused';
    next(w, nextData);
    await settle();
    assert.equal(w.ACT_FEEDBACK.stateOf('machine-toggle'), null, 'state change clears bad machine-toggle state');
    w.ACT_FEEDBACK.onSnapshot();
    const toasts = [...w.document.querySelectorAll('#toast-stack .toast')].map((el) => el.textContent).join(' ');
    assert.doesNotMatch(toasts, /Pausing failed|busy/);
  } finally {
    w.fetch = origFetch;
  }
});
