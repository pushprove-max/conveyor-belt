// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's shell (parts/ct-shell.js) through a project that loads, a feed fault that clears, a read that
// fails and a draw that changes nothing: what the sub-view ribbon, Menu, the Action Dock and the Tests panel show.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { cssAt, full, next, tick, cases, panel, iso, settle, deliver, TA } from './dashboard-view.helpers.mjs';
import { v2, live, two, showAt, $ } from './dashboard-view.ct2-helpers.mjs';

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
  assert.equal($(wOn, '#workspace').hidden, true);

  const frame = $(wOn, '#term-frame');
  assert.ok(frame, 'terminal iframe created on default open');
  assert.equal(frame.getAttribute('src'), '/terminal');
  assert.equal(frame.getAttribute('title'), 'Conveyor Terminal');

  // Switching to Live Floor, Queue, and 3D View and back keeps the exact same iframe node mounted.
  for (const id of ['nav-live', 'nav-queue', 'nav-belt3d']) {
    $(wOn, `#${id}`).click();
    assert.equal($(wOn, '#term-view').hidden, true, `${id} hides #term-view`);
    assert.equal($(wOn, '#workspace').hidden, false, `${id} shows #workspace`);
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
  $(wOn, '#btn-mobile-menu').click();
  assert.equal($(wOn, '#menu-pop a[href="/terminal"]').hidden, false);
  assert.equal($(wOn, '#menu-pop a[href="/terminal"]').textContent, 'Terminal (2)');
  wOn.termsReply = { ok: true, status: 200, json: async () => ({ mode: 'local', enrolled: true, unlocked: true, sessions: [{ id: 'ct-1' }] }) };
  wOn.dispatchEvent(new wOn.Event('focus'));
  await settle();
  await settle();
  assert.equal($(wOn, '#nav-terminal .nav-badge').textContent, '1');
  assert.equal($(wOn, '#nav-terminal').getAttribute('aria-label'), 'Terminal: 1 running');
  assert.equal($(wOn, '#menu-pop a[href="/terminal"]').textContent, 'Terminal (1)');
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

// Bug it catches (E6): Menu lacked a Terminal entry or showed it while mode was off.
test('Terminal link appears in narrow Menu when enabled and stays hidden when mode is off', async () => {
  const wOff = v2({ width: 1380, before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "off", enrolled: false, unlocked: false }) };' });
  await settle();
  await settle();
  $(wOff, '#btn-mobile-menu').click();
  assert.equal($(wOff, '#menu-pop a[href="/terminal"]').hidden, true);

  const wOn = v2({ width: 1380, before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "local", enrolled: true, unlocked: true, sessions: [{ id: "ct-1" }, { id: "ct-2" }] }) };' });
  wOn.document.head.appendChild(wOn.document.createElement('style')).textContent = cssAt(1380);
  await settle();
  await settle();
  assert.equal($(wOn, '#nav-terminal').hidden, false);
  $(wOn, '#btn-mobile-menu').click();
  const link = $(wOn, '#menu-pop a[href="/terminal"]');
  assert.equal(link.hidden, false);
  assert.equal(link.textContent, 'Terminal (2)');
  assert.equal(link.target, '_blank');
  assert.equal(link.rel, 'noopener');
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

// Bug it catches: drawDock wrote the closed dock's hidden, and drawFilters the empty filter bar's, at every draw, a
// style change for nothing at each snapshot.
test('a draw with the dock closed and nothing to answer writes no hidden attribute again', () => {
  const quiet = (d) => { Object.assign(d.panels.needs.data, { cards: { waiting: [], blocked: [] }, decisions: [] }); return d; };
  const w = v2({ query: '?tab=overview&dock=closed' });
  next(w, quiet(full()));
  const dock = $(w, '#action-dock'), bar = dock.querySelector('.dock-filters');
  assert.equal(dock.hidden, true, 'the dock starts closed');
  assert.equal(bar.hidden, true, 'the filter bar starts hidden: nothing needs an answer');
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
