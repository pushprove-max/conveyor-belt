// SPDX-License-Identifier: Apache-2.0
// The page's layout on Control Tower v2's page (index.html): motion and reduced motion, the choices kept in Preferences
// (density, theme, time, date, Restore) and Open at start, kept on the server, a panel's length, the five-row long
// lists, the steps of a closed "Show the time of every step" drawn on its first open (issue 1973, D2), long paths and
// tables that stay inside their panel,
// a phone's 44px controls and Queue's one list there, and what the layout reader drops. v2's layout is fixed
// (parts/ct-shell.js fixLayout): no move, width, length grip or kept order, so the old Board's checks of those went
// with it. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { css, lookCss, cssAt, T0, STORE, iso, clone, panel, saved, settle, deliver, next, later, P, CARD_METRICS, full, act, moreText, cases,
  trackOf, openEvery, TA } from './dashboard-view.helpers.mjs';
import { v2, $, shown, coreOf, two, live, snap, resizeTo, key } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// Preferences (#customize, drawn by app.js's drawCustomize), opened from the top bar. Bug it catches: Preferences never
// opened, yet the controls drawn in the hidden sheet were read and changed, so each case that opens it here passed.
const prefs = (w) => {
  $(w, '#customize-open').click();
  const sheet = $(w, '#customize');
  assert.equal(sheet.hidden, false, 'Preferences is open, so its controls show');
  return sheet;
};
// The ids of the panels v2's grid shows (not hidden by the reader; a panel of another view is still in the list).
const listed = (w) => Array.from(w.document.getElementById('grid').children).filter((p) => !p.hidden).map((p) => p.dataset.panel);

test('Cost keeps the replay project beside the title and styles both native selects like Rules', () => {
  const w = v2({ query: '?tab=telemetry&view=cost' }), d = full();
  d.panels.cost.data.cards.replays = [{ repo: 'sample', judge: { choices: ['model'], models: { claude: ['model'] }, clis: { claude: { efforts: ['low'] } } } }];
  deliver(w, d);
  const box = shown(w, 'cost').querySelector('.replay');
  assert.equal(box.querySelector('.group-title > :first-child').textContent, 'Judge replay sample');
  for (const name of ['replay-model', 'replay-effort']) {
    assert.ok(act(box, name).matches('select.field.board-select'), name);
  }
  // The wider gap between controls also pushed the next row down on phones.
  const style = w.document.createElement('style');
  w.document.head.append(style);
  for (const width of [1440, 390]) {
    style.textContent = cssAt(width);
    const row = w.getComputedStyle(box.querySelector('.replay-controls .board-acts'));
    assert.deepEqual([row.gap, row.flexWrap], ['8px', 'wrap'], `replay controls at ${width}px`);
  }
});

test('Cost: a member can estimate a replay but only an admin can run it', async () => {
  const w = v2({ query: '?tab=telemetry&view=cost' }), d = full();
  d.panels.cost.data.cards.replays = [{ repo: 'sample', judge: { choices: ['model'] } }];
  deliver(w, d);
  await settle();
  w.DASH_APP.update.setMe({ role: 'member' });
  w.replies = { control: TA.reply(JSON.stringify({ model: 'model', reviews: 1, findings: 1, usd: 1 })) };
  act(shown(w, 'cost'), 'replay-estimate').click();
  await settle();
  const run = () => act(panel(w, 'cost'), 'replay-run');
  assert.equal(run().disabled, true);
  assert.equal(run().title, 'Only an admin can do this');
  w.DASH_APP.update.setMe({ role: 'admin' });
  assert.equal(run().disabled, false);
});

// Bug it catches (#4644 slice 4): Cost replay actions showed "Asking the build machine…" in .answer-note instead of
// Estimating/Starting in the pressed button and Started in the shared feedback toast.
test('Cost: replay Estimate and Run show button feedback with no Asking the build machine… line', async () => {
  const w = v2({ query: '?tab=telemetry&view=cost' }), d = full();
  d.panels.cost.data.cards.replays = [{ repo: 'sample', judge: { choices: ['model'] } }];
  deliver(w, d);
  await settle();
  w.DASH_APP.update.setMe({ role: 'admin' });
  let resEst, resRun;
  w.replies = { control: { ok: true, status: 200, text: () => new Promise((r) => { resEst = r; }) } };
  const est = () => act(panel(w, 'cost'), 'replay-estimate');
  est().click();
  await settle();
  assert.match(est().textContent, /Estimating/, 'Estimate shows Estimating');
  assert.equal(panel(w, 'cost').querySelector('.answer-note'), null, 'no legacy Asking the build machine… line');
  resEst(JSON.stringify({ model: 'model', reviews: 1, findings: 1, usd: 1 }));
  await settle(); await settle();
  assert.match(est().textContent, /✓ Estimated/, 'Estimate shows Estimated');

  w.replies = { control: { ok: true, status: 200, text: () => new Promise((r) => { resRun = r; }) } };
  const run = () => act(panel(w, 'cost'), 'replay-run');
  run().click(); run().click();
  await settle();
  assert.match(run().textContent, /Starting/, 'Run shows Starting');
  resRun('ok');
  await settle(); await settle();
  assert.match(w.document.getElementById('toast-stack').textContent, /Started/, 'toast reports Started after Run button leaves');
});

// Bug it catches (E1): clicking Try again on Estimate the cost after a refusal fired both addEventListener and
// ACT_FEEDBACK's onRetry, sending two POST control replay --estimate requests.
test('Cost: clicking Try again on Estimate the cost sends one request', async () => {
  const w = v2({ query: '?tab=telemetry&view=cost' }), d = full();
  d.panels.cost.data.cards.replays = [{ repo: 'sample', judge: { choices: ['model'] } }];
  deliver(w, d);
  await settle();
  w.replies = { control: { ok: false, status: 502, text: () => Promise.resolve('upstream down') } };
  const est = () => act(panel(w, 'cost'), 'replay-estimate');
  est().click();
  await settle(); await settle();
  assert.equal(est().textContent, 'Try again');
  w.posts.length = 0;
  w.replies = { control: new Promise(() => {}) };
  est().click();
  await settle();
  assert.equal(w.posts.length, 1, 'Try again sends exactly one replay --estimate POST');
});

// Bug it catches (E5): Cost replay ask() omitted multiRepo: true, so estimating for beta while currentRepo()
// returned sample dropped button state and popped a toast on screen.
test('Cost: replay Estimate sets multiRepo so beta keeps Estimating with no spurious toast', async () => {
  const w = v2({ query: '?tab=telemetry&view=cost&repo=sample' }), d = full();
  d.panels.cost.data.cards.replays = [{ repo: 'beta', judge: { choices: ['model'] } }];
  deliver(w, d);
  await settle();
  assert.equal(w.CT_OVERLAYS.currentRepo(), 'sample');
  w.replies = { control: new Promise(() => {}) };
  const est = () => act(panel(w, 'cost'), 'replay-estimate');
  est().click();
  await settle();
  const st = w.ACT_FEEDBACK.stateOf('cost:replay-estimate:beta');
  assert.equal(st.multiRepo, true, 'Cost ask() sets multiRepo: true');
  assert.match(est().textContent, /Estimating/, 'beta Estimate keeps Estimating on button');
  assert.equal(w.document.getElementById('toast-stack')?.textContent || '', '', 'no spurious toast while button is visible');
});

// ---- motion ----
test('under reduced motion nothing animates', () => {
  const w = v2({ pair: ['cost', 'belt'], open: ['cost'], reducedMotion: true, rects: true });
  assert.equal(w.document.documentElement.dataset.motion, 'off');
  deliver(w, full());
  shown(w, 'cost');
  // The round the first draw queued (each panel measured again at its new width): no motion.
  while (w.frames.length) w.frames.shift()();
  const data = full();
  data.panels.cost.data.cards.todayUsd = 9;
  next(w, data);
  assert.equal(panel(w, 'cost').querySelector('[data-figure="today"] .num').textContent, '$9.00', 'a number shows its new value at once');
  assert.equal(w.frames.length, 0, 'no frame was asked for');
  // The first draw also set the history's minute timer (app.js, HISTORY_MS): only the timers the collapse sets count.
  const before = w.timeouts.length;
  panel(w, 'cost').querySelector('.tool.collapse').click();
  assert.equal(panel(w, 'cost').querySelector('.panel-body').hidden, true, 'a collapsed body is gone at once');
  assert.equal(panel(w, 'cost').querySelector('.panel-body').classList.contains('folding'), false);
  assert.equal(w.timeouts.length, before, 'and no timer was set');
  // The stylesheet turns off what it animates itself, by the system setting and by the page's own switch.
  assert.match(css, /@media \(prefers-reduced-motion: reduce\) \{\s*\*, \*::before, \*::after \{ animation: none !important; transition: none !important; \}\s*\}/);
  assert.match(css, /:root\[data-motion="off"\] \*[^{]*\{ animation: none !important; transition: none !important; \}/);
});

// A stylesheet test: jsdom runs no animation, so the rules of the Board's look (ct-base.css through ct-floor.css, which
// index.html loads) are read as text.
test('the stylesheet animates transform and opacity only; outside the name\'s belt, each under 300 ms and none loops', () => {
  const css = lookCss;
  for (const [, list] of css.matchAll(/transition:\s*([^;]+);/g)) {
    for (const part of list.split(',')) assert.match(part.trim(), /^(transform|opacity|none)\b/, `a transition of something else: ${part}`);
  }
  for (const [, name, body] of css.matchAll(/@keyframes (\w+) \{((?:[^{}]*\{[^{}]*\})+)\s*\}/g)) {
    for (const [, prop] of body.matchAll(/([a-z-]+)\s*:/g)) assert.ok(['opacity', 'transform'].includes(prop), `@keyframes ${name} animates ${prop}`);
  }
  assert.ok(css.includes('@keyframes rise') && css.includes('@keyframes ring'));
  // The name's belt in the head (issue 343) is the one loop the owner approved.
  const start = css.indexOf('/* ---- the name\'s belt ---- */'), end = css.indexOf('/* ---- end of the name\'s belt ---- */');
  assert.ok(start > 0 && end > start, 'the name\'s belt is one marked section');
  // Belt 3D's floor keeps the mockup's motion, which the owner approved (issue 345): longer fades, the details' slide
  // and the live status dot's pulse, its one loop. It is one marked section too, holding nothing else that moves.
  const f0 = css.indexOf('/* ---- the floor\'s motion ---- */'), f1 = css.indexOf('/* ---- end of the floor\'s motion ---- */');
  assert.ok(f0 > end && f1 > f0, 'the floor\'s motion is one marked section');
  const floor = css.slice(f0, f1);
  assert.ok(floor.split('\n').filter((l) => /\b(transition|animation):/.test(l)).every((l) => /^\.b3-/.test(l)), 'it moves only the floor\'s own elements');
  assert.deepEqual(Array.from(floor.matchAll(/animation: (\S+)[^;]*infinite/g), (m) => m[1]), ['b3-live'], 'its one loop is the live status dot\'s');
  // The deck behind the floor keeps its mockup's loops, which the owner approved (issue 393): the grid's roll (3 s),
  // and the rings' turns (40 s, and 26 s the other way). The host readout has no animated meter.
  // One marked section too, moving only the deck's own elements.
  const d0 = css.indexOf('/* ---- the deck\'s motion ---- */'), d1 = css.indexOf('/* ---- end of the deck\'s motion ---- */');
  assert.ok(d0 > f1 && d1 > d0, 'the deck\'s motion is one marked section');
  const deck = css.slice(d0, d1);
  assert.ok(deck.split('\n').filter((l) => /\b(transition|animation):/.test(l)).every((l) => /^\.b3-(grid|ring)\b/.test(l)), 'only the grid and rings move');
  assert.deepEqual(Array.from(deck.matchAll(/animation: (\S+) (\S+) [^;]*infinite/g), (m) => `${m[1]} ${m[2]}`), ['b3-roll 3s', 'b3-spin 40s', 'b3-spin 26s'],
    'its loops are the approved ones, at their pace');
  const rest = css.slice(0, start) + css.slice(end, f0) + css.slice(f1, d0) + css.slice(d1);
  const times = Array.from(rest.matchAll(/\b(\d+)ms\b/g), (m) => Number(m[1]));
  assert.ok(times.length > 0 && times.every((t) => t < 300), `every duration is under 300 ms: ${times}`);
  assert.doesNotMatch(rest, /\b\d*\.?\d+s\b/, 'no duration is given in seconds');
  assert.doesNotMatch(rest, /infinite/, 'nothing loops');
});

test('a collapsing panel fades its body out, then the panels below slide up; opened again, the body is back', () => {
  // Open live feed so #status stays Live and fold.click()'s drawAlerts() does not arm the 4 s Polling debounce timer
  // (parts/ct-shell-alerts.js); only the timers the collapse sets count.
  const w = live({ rects: true }, full());
  const fold = panel(w, 'board-loop').querySelector('.tool.collapse'), body = panel(w, 'board-loop').querySelector('.panel-body');
  const before = w.timeouts.length;
  fold.click();
  assert.equal(fold.getAttribute('aria-expanded'), 'false', 'the control says collapsed at once');
  assert.equal(body.hidden, false, 'the body is still there while it fades');
  assert.ok(body.classList.contains('folding'));
  assert.deepEqual(w.timeouts.slice(before).map((t) => t.ms), [140], 'the fade is timed, under 300 ms');
  assert.match(css, /\.panel-body\.folding \{ opacity: 0; transform: translateY\(-6px\);[^}]*transition: transform 140ms var\(--ease\), opacity 140ms var\(--ease\); \}/);
  // A refresh in the middle of the fade does not cut it short.
  snap(w, full());
  assert.equal(body.hidden, false);
  // jsdom lays nothing out, so the body's going moves no box here: the panel below (On the Belt) is given its new
  // place by hand.
  const below = panel(w, 'belt');
  below.getBoundingClientRect = () => { const top = body.hidden ? 120 : 200; return { left: 0, top, right: 300, bottom: top + 90, width: 300, height: 90 }; };
  later(w);
  assert.equal(body.hidden, true);
  assert.equal(body.classList.contains('folding'), false);
  assert.match(below.style.transition, /^transform 260ms/, 'the panel below slides up to close the gap');
  later(w);
  // Collapsed and opened again before the fade ends: the body stays.
  fold.click();
  assert.equal(body.hidden, false);
  fold.click();
  assert.ok(body.classList.contains('folding'));
  fold.click();
  assert.equal(body.classList.contains('folding'), false);
  later(w);
  assert.equal(body.hidden, false, 'a panel opened again during the fade stays open');
  assert.equal(fold.getAttribute('aria-expanded'), 'true');
});

test('a collapse control keeps the keyboard focus after it is used, and moves no panel in the page', () => {
  const w = v2({ query: '?tab=overview' });
  deliver(w, full());
  for (const id of ['board-loop', 'belt']) {
    const fold = panel(w, id).querySelector('.tool.collapse');
    fold.focus(); fold.click();
    assert.equal(w.document.activeElement, fold, `${id}: collapse keeps the focus`);
    later(w);
    assert.equal(w.document.activeElement, fold, `${id}: and still has it once the body is gone`);
    fold.click();
    assert.equal(w.document.activeElement, fold, `${id}: expand keeps the focus`);
    assert.equal(panel(w, id).isConnected, true);
  }
  // No panel left its place, so none was taken out of the page and put back.
  let moved = 0;
  new w.MutationObserver((list) => { moved += list.length; }).observe(w.document.getElementById('grid'), { childList: true });
  panel(w, 'belt').querySelector('.tool.collapse').click();
  return settle().then(() => assert.equal(moved, 0, 'a collapse moves no panel in the page'));
});

// ---- the choices kept in Preferences ----
test('by default the page is comfortable, with the system theme, and keeps nothing', () => {
  const w = v2();
  const root = w.document.documentElement;
  assert.equal(root.dataset.density, 'comfortable');
  assert.equal(root.dataset.theme, undefined, 'no theme chosen follows the system');
  assert.equal(w.localStorage.getItem(STORE), null, 'nothing is kept until the owner changes something');
  assert.equal(w.posts.length, 0);
});

test('a kept layout the page cannot use is ignored piece by piece, never a broken page', () => {
  const all = listed(v2()).length;
  for (const bad of ['{not json', 'null', '"text"', JSON.stringify({ order: ['ghost', 'belt', 'belt', 7], sizes: { belt: 'huge', health: 4 }, lengths: { belt: -1, health: 'many' }, collapsed: 'all', hidden: ['ghost'], density: 'tiny', theme: 'neon' }),
    JSON.stringify({ tabs: { overview: { order: 'x', lengths: null }, control: 7, ghost: {} }, density: 3 })]) {
    const w = v2({ store: { [STORE]: bad } });
    assert.equal(listed(w).length, all, `every panel shows for ${bad}`);
    assert.equal(panel(w, 'belt').dataset.length, '5', 'a length the page cannot use is the default');
    assert.equal(panel(w, 'belt').dataset.size, 'wide');
    assert.equal(w.document.documentElement.dataset.density, 'comfortable');
    assert.equal(w.document.documentElement.dataset.theme, undefined);
  }
});

// Bug it catches: Live Floor was an empty page on a phone whose earlier layout kept its two panels folded, as the page
// heading replaced their titles.
test('panels that an earlier layout kept folded are drawn open', () => {
  const w = v2({ store: { [STORE]: JSON.stringify({ tabs: { overview: { collapsed: ['belt', 'board-loop'] } } }) }, query: '?tab=overview&view=active' });
  for (const id of ['belt', 'board-loop']) assert.equal(panel(w, id).querySelector('.panel-body').hidden, false, `${id} shows its body`);
});

// v2 then puts its fixed order, hidden and lengths over what the reader gave (ct-shell.js fixLayout), so the page above
// cannot show whether the reader dropped them: the reader (app-layout.js readLayout) is run again on the page and its
// layout read before that. Bug it catches: a reader that keeps a length of -1 or 'many', an unknown or repeated panel in
// the order, or hides an unknown panel or one that is always shown (Needs you).
test('the layout reader keeps only the lengths, order and hidden panels the page can use', () => {
  const w = v2(), core = coreOf(w);
  w.localStorage.setItem(STORE, JSON.stringify({ order: ['ghost', 'cost', 'cost', 7, 'belt'], sizes: { belt: 'huge' },
    lengths: { belt: -1, health: 'many', cost: 8, landed: 0 }, hidden: ['ghost', 'needs', 'cost'] }));
  core.readLayout();
  // A copy in this file's realm: deepEqual takes an object of the page's window for another kind of object.
  const l = JSON.parse(JSON.stringify(core.layouts.overview));
  assert.deepEqual(l.lengths, { cost: 8 }, 'only the length the page can use is kept');
  assert.deepEqual(l.order.slice(l.order.indexOf('cost'), l.order.indexOf('cost') + 2), ['cost', 'belt'], `the kept order, once each: ${l.order}`);
  assert.equal(l.order.filter((id) => id === 'cost').length, 1, 'a repeated panel is listed once');
  assert.ok(!l.order.includes('ghost') && !l.order.includes(7), `no unknown panel: ${l.order}`);
  assert.deepEqual(l.hidden, ['cost'], 'an unknown panel and Needs you are not hidden');
  assert.equal(l.sizes.belt, 'wide', 'a width the panel cannot take is its default');
});

test('density and theme are chosen in Preferences and kept', () => {
  const w = v2();
  const root = w.document.documentElement;
  prefs(w);
  const pick = (name, value) => { const r = $(w, `#customize input[name="choice-${name}"][value="${value}"]`); r.checked = true; r.dispatchEvent(new w.Event('change', { bubbles: true })); };
  assert.deepEqual(Array.from(w.document.querySelectorAll('#customize input[name="choice-theme"]')).map((r) => r.value), ['system', 'light', 'dark']);
  assert.deepEqual(Array.from(w.document.querySelectorAll('#customize input[name="choice-density"]')).map((r) => r.value), ['comfortable', 'compact']);
  pick('density', 'compact');
  assert.equal(root.dataset.density, 'compact');
  pick('theme', 'dark');
  assert.equal(root.dataset.theme, 'dark');
  assert.equal($(w, '#customize input[name="choice-theme"][value="dark"]').checked, true);
  pick('theme', 'light');
  assert.equal(root.dataset.theme, 'light');
  assert.deepEqual([saved(w).density, saved(w).theme], ['compact', 'light']);
  pick('theme', 'system');
  assert.equal(root.dataset.theme, undefined, 'system is no theme of the page\'s own');
});

// Preferences' Open at start choice (issue 1787): whether a Claude Code session's start opens the Board. It is kept on
// the server (open.json, POST /open-at-start: dashboard-server-time.test.sh), so the page shows the server's value
// when it loads and posts a change there.
// sheet: Preferences, from prefs(), which checks that it is open.
const openRadios = (sheet) => Array.from(sheet.querySelectorAll('input[name="choice-open at start"]'), (r) => [r.value, r.checked]);

// Bugs it catches: a page that shows On whatever the server keeps (another browser's Off not shown), and a pick that
// stays in this browser, so board_open, which reads open.json, still opens the Board.
test('Open at start in Preferences shows the value the server keeps and posts a pick to open-at-start', async () => {
  const w = v2({ serverOpen: { openAtStart: false } });
  await settle();
  const sheet = prefs(w);
  assert.deepEqual(openRadios(sheet), [['on', false], ['off', true]], 'the kept Off is shown after the page reads open.json');
  const on = sheet.querySelector('input[name="choice-open at start"][value="on"]');
  // Disabling the whole fieldset on save dropped keyboard focus from Preferences.
  on.focus();
  on.click();
  const picked = () => sheet.querySelector('input[name="choice-open at start"]:checked');
  assert.ok(!picked().matches(':disabled'), 'the pending pick can take focus');
  assert.equal(w.document.activeElement, picked());
  assert.deepEqual(w.posts, [{ url: 'open-at-start', body: { openAtStart: true } }], 'a pick of On is sent to the server');
  assert.deepEqual(w.openJson, { openAtStart: true });
  await settle();
  assert.equal(w.document.activeElement, picked(), 'focus stays on the saved choice');
});

// Bug it catches: a failed Open at start save showing a custom chip instead of shared inline feedback or losing focus.
test('Open at start shows shared inline feedback on save failure and keeps the previous choice', async () => {
  const w = v2({ serverOpen: { openAtStart: true } }), real = w.fetch;
  w.fetch = (url, opt) => (url === 'open-at-start'
    ? Promise.resolve({ ok: false, status: 500, text: () => Promise.resolve('disk full') })
    : real(url, opt));
  await settle();
  const sheet = prefs(w);
  const off = sheet.querySelector('input[name="choice-open at start"][value="off"]');
  off.focus();
  off.click();
  await settle();
  assert.deepEqual(openRadios(sheet), [['on', true], ['off', false]], 'reverts to previous choice on failure');
  assert.equal(sheet.querySelector('.chip.chip-bad'), null, 'legacy custom error chip removed');
  assert.match(sheet.querySelector('.af-why[data-for-focus="prefs:open-at-start"]').textContent, /Open at start was not saved: disk full/);
  assert.equal(w.document.activeElement, sheet.querySelector('input[name="choice-open at start"][value="off"]'), 'focus stays on the clicked choice after failure');
});

// Bug it catches: clicking Show on a floating Preferences toast after closing Preferences did nothing because dest is empty.
test('Show on a Preferences failure toast reopens Preferences', async () => {
  const w = v2(), real = w.fetch;
  w.fetch = (url, opt) => (url === 'time'
    ? Promise.resolve({ ok: false, status: 500, text: () => Promise.resolve('disk full') })
    : real(url, opt));
  const sheet = prefs(w);
  const t = sheet.querySelector('input[name="choice-time"][value="24-hour"]');
  t.checked = true; t.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  w.document.getElementById('customize-close').click();
  assert.equal(sheet.hidden, true);
  w.ACT_FEEDBACK.onSnapshot();
  const toast = w.document.querySelector('#toast-stack .toast.bad');
  assert.ok(toast, 'closing Preferences after failed Time save shows a bad toast');
  const showBtn = Array.from(toast.querySelectorAll('button')).find((b) => b.textContent === 'Show');
  assert.ok(showBtn, 'toast has a Show button');
  showBtn.click();
  assert.equal(sheet.hidden, false, 'clicking Show reopens Preferences');
  assert.equal(w.document.querySelector('#toast-stack .toast.bad'), null, 'toast dismisses once Preferences is open');
});

// Bug it catches (#4645 F3): clicking Show on a running Preferences toast after IntersectionObserver set inView=false
// opened #customize and immediately closed it on the same click because the run toast kept Show connected and the click
// bubbled to CT_OVERLAYS's document outside-click listener.
test('Show on a running Preferences toast keeps Preferences open when IntersectionObserver marked it out of view', async () => {
  const w = v2(), real = w.fetch;
  const observers = [];
  w.IntersectionObserver = class {
    constructor(cb) { this.cb = cb; this.targets = []; observers.push(this); }
    observe(el) { this.targets.push(el); }
    disconnect() {}
  };
  let resolveTime;
  w.fetch = (url, opt) => (url === 'time'
    ? new Promise((r) => { resolveTime = () => r({ ok: true, status: 200, text: () => Promise.resolve('') }); })
    : real(url, opt));
  let bubbled = 0;
  let showBtn = null;
  const onDocClick = (e) => { if (e.target === showBtn) bubbled += 1; };
  w.document.addEventListener('click', onDocClick);
  try {
    const sheet = prefs(w);
    const t = sheet.querySelector('input[name="choice-time"][value="24-hour"]');
    t.checked = true; t.dispatchEvent(new w.Event('change', { bubbles: true }));
    w.document.getElementById('customize-close').click();
    assert.equal(sheet.hidden, true);
    const obs = observers.at(-1);
    assert.ok(obs, 'IntersectionObserver watches the Preferences anchor');
    obs.cb([{ isIntersecting: false }]);
    const toast = w.document.querySelector('#toast-stack .toast.run');
    assert.ok(toast, 'closing Preferences while saving shows a running toast');
    showBtn = Array.from(toast.querySelectorAll('button')).find((b) => b.textContent === 'Show');
    assert.ok(showBtn, 'running toast has a Show button');
    showBtn.click();
    assert.equal(sheet.hidden, false, 'Preferences stays open after clicking Show on the running toast');
    assert.equal(w.document.querySelector('#toast-stack .toast.run'), null, 'running toast dismisses once Preferences is open');
    assert.equal(bubbled, 0, 'Show click does not bubble to document outside-click handler');
    resolveTime();
    await settle();
  } finally {
    w.document.removeEventListener('click', onDocClick);
    delete w.IntersectionObserver;
    w.close();
  }
});

// Bug it catches: a server with no open.json (none set yet) read as Off, so the default would stop the Board opening.
test('Open at start in Preferences is On when the server keeps no choice', async () => {
  const w = v2();
  await settle();
  assert.deepEqual(openRadios(prefs(w)), [['on', true], ['off', false]]);
  assert.deepEqual(w.posts, [], 'nothing is posted with no pick');
});

// Bug it catches: a Time change kept "this browser has sent its Time" before the POST answered, so a change made
// while the server was out of reach was never sent again: the next visit skipped the send (app.js sendKeptTime).
test('a Time change whose send fails is sent again on the next visit', async () => {
  const w = v2(), real = w.fetch, sent = [];
  w.fetch = (url, opt) => (url === 'time' ? (sent.push(JSON.parse(opt.body)), Promise.reject(new TypeError('offline'))) : real(url, opt));
  const sheet = prefs(w);
  const t = sheet.querySelector('input[name="choice-time"][value="24-hour"]');
  t.checked = true; t.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  assert.deepEqual(sent, [{ time: '24-hour' }], 'the change is sent once, and the send fails');
  assert.match(sheet.querySelector('.af-why[data-for-focus="prefs:time"]').textContent, /Time was not saved: offline/, 'failed Time save shows the reason in shared feedback');
  assert.equal(w.localStorage.getItem('conveyor-board-time-sent'), 'change', 'failed Time save remains eligible for next-visit retry');
  const kept = Object.fromEntries(Array.from({ length: w.localStorage.length }, (_, i) => w.localStorage.key(i)).map((k) => [k, w.localStorage.getItem(k)]));
  // Sent as a change (no first): the server keeps it over a Time it holds, as it would have kept the failed send.
  const again = v2({ store: kept, serverTime: { time: '12-hour' } });
  assert.deepEqual(again.posts, [{ url: 'time', body: { time: '24-hour' } }], 'the next visit sends the kept Time as a change');
  await settle();
  assert.deepEqual(again.timeJson, { time: '24-hour' }, 'the server now keeps the changed Time');
});

// Bug it catches: the OK to this tab's older Time send marked the Time sent although another tab had since changed the
// Time and its send had failed (both tabs share the browser's store): the next visit then skipped that newer change.
test('an older Time answer in one tab does not mark another tab\'s newer failed change as sent', async () => {
  const w = v2(), real = w.fetch;
  let answer;
  w.fetch = (url, opt) => (url === 'time' ? new Promise((ok) => { answer = ok; }) : real(url, opt));
  const t = prefs(w).querySelector('input[name="choice-time"][value="24-hour"]');
  t.checked = true; t.dispatchEvent(new w.Event('change', { bubbles: true }));
  // The other tab, while this send is out: it keeps 12-hour, and its send of it fails.
  w.localStorage.setItem(STORE, JSON.stringify({ ...JSON.parse(w.localStorage.getItem(STORE)), time: '12-hour' }));
  w.localStorage.setItem('conveyor-board-time-sent', 'change');
  answer({ ok: true, status: 200, text: () => Promise.resolve('ok') });
  await settle();
  assert.equal(w.localStorage.getItem('conveyor-board-time-sent'), 'change', 'the other tab\'s change stays not sent');
});

// Bug it catches: a Date saved in a second tab wrote that tab's old 12-hour Time over the 24-hour Time the first tab had
// just set (save()), so the first tab's OK left its change not sent, and the next visit sent 12-hour over the server's
// 24-hour. Each jsdom page has its own store: the copies (share) stand in for the one store both tabs read.
test('a Date saved in another tab does not undo a Time change that the server saved', async () => {
  const one = v2(), two = v2(), real = one.fetch;
  const share = (from, to) => [STORE, 'conveyor-board-time-sent'].forEach((k) => { const v = from.localStorage.getItem(k); if (v !== null) to.localStorage.setItem(k, v); });
  let answer;
  one.fetch = (url, opt) => (url === 'time' ? new Promise((ok) => { answer = ok; }) : real(url, opt));
  const pick = (w, name, value) => { const r = prefs(w).querySelector(`input[name="choice-${name}"][value="${value}"]`); r.checked = true; r.dispatchEvent(new w.Event('change', { bubbles: true })); };
  pick(one, 'time', '24-hour');
  share(one, two);
  pick(two, 'date', 'dd/mm/yyyy');
  share(two, one);
  assert.deepEqual([saved(one).time, saved(one).date], ['24-hour', 'dd/mm/yyyy'], 'each tab\'s own change is kept');
  answer({ ok: true, status: 200, text: () => Promise.resolve('ok') });
  await settle();
  assert.equal(one.localStorage.getItem('conveyor-board-time-sent'), '1', 'the saved Time is marked sent');
  const kept = Object.fromEntries([STORE, 'conveyor-board-time-sent'].map((k) => [k, one.localStorage.getItem(k)]));
  const again = v2({ store: kept, serverTime: { time: '24-hour' } });
  await settle();
  assert.deepEqual(again.posts, [], 'the next visit sends no Time');
});

// Bug it catches: the startup send's answer (sendKeptTime, first: true) marked the Time sent although a newer change,
// made while that send was out, had failed: the next visit then skipped the newer change.
test('a startup Time answer does not mark a newer failed change as sent', async () => {
  const w = v2({ store: { [STORE]: JSON.stringify({ time: '24-hour' }) } });
  assert.deepEqual(w.posts, [{ url: 'time', body: { time: '24-hour', first: true } }], 'the startup send is out, its answer not read yet');
  const real = w.fetch;
  w.fetch = (url, opt) => (url === 'time' ? Promise.reject(new TypeError('offline')) : real(url, opt));
  const t = prefs(w).querySelector('input[name="choice-time"][value="12-hour"]');
  t.checked = true; t.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  const kept = Object.fromEntries(Array.from({ length: w.localStorage.length }, (_, i) => w.localStorage.key(i)).map((k) => [k, w.localStorage.getItem(k)]));
  const again = v2({ store: kept, serverTime: { time: '24-hour' } });
  assert.deepEqual(again.posts, [{ url: 'time', body: { time: '12-hour' } }], 'the next visit sends the newer change');
});

// Bug it catches: a collapse of Health (or a tab change that takes it out of the page) left its Performance read
// (GET perf) running: applyLayout stopped nothing, so the read went on with no tab to show it.
test('a Performance read in flight is cancelled when Health is collapsed', () => {
  const w = v2({ pair: ['health', 'belt'], list: ['health', 'belt'], query: '?tab=overview&view=perf' }), real = w.fetch, asks = [];
  w.fetch = (url, opt) => (/^perf\?/.test(url) ? (asks.push(opt.signal), new Promise(() => {})) : real(url, opt));
  deliver(w, full());
  assert.equal(asks.length, 1, 'Performance reads once');
  assert.equal(asks[0].aborted, false);
  panel(w, 'health').querySelector('.tool.collapse').click();
  assert.equal(asks[0].aborted, true, 'the read is cancelled once Health is collapsed');
});

// ---- a panel's length ----
// On the belt with n cards: a list cut at its length (5 cards), with no Show more of its own.
const beltOf = (n) => { const d = full(); const c = d.panels.belt.data.cards[0]; d.panels.belt.data.cards = Array.from({ length: n }, (_, i) => ({ ...clone(c), card: `c9-${100 + i}`, issue: 100 + i, title: `Issue ${i}` })); d.panels.belt.data.cap = n; return d; };
const foot = (w, id) => panel(w, id).querySelector(':scope > .panel-foot');
test('a long list scrolls inside its panel, says how many rows there are, and shows all with one control', () => {
  const w = v2({ query: '?tab=overview' });
  deliver(w, beltOf(23));
  const body = panel(w, 'belt').querySelector(':scope > .panel-body');
  assert.ok(body.classList.contains('scrolls'), 'the body scrolls; the head stays');
  assert.match(body.style.maxHeight, /^\d+px$/, 'cut at its length');
  assert.equal(foot(w, 'belt').hidden, false);
  assert.equal(foot(w, 'belt').querySelector('.panel-rows').textContent, '5 of 23', 'the default length of On the belt is 5 rows');
  assert.equal(panel(w, 'belt').querySelector('.panel-head').parentNode, panel(w, 'belt'), 'the head is outside the scrolling body');
  const all = foot(w, 'belt').querySelector('.show-all');
  assert.equal(all.textContent, 'Show all');
  all.click();
  assert.equal(body.classList.contains('scrolls'), false);
  assert.equal(body.style.maxHeight, '');
  assert.equal(foot(w, 'belt').querySelector('.panel-rows').textContent, 'All 23');
  assert.equal(all.textContent, 'Show fewer');
  all.click();
  assert.equal(foot(w, 'belt').querySelector('.panel-rows').textContent, '5 of 23', 'back to the default length');
  // A list that fits says nothing and has nothing to show.
  next(w, beltOf(3));
  assert.equal(foot(w, 'belt').hidden, true);
  assert.equal(body.classList.contains('scrolls'), false);
});

test('a resize of the window cuts a panel to its length again at the height its rows wrap to', () => {
  const w = v2({ query: '?tab=overview' });
  // Each card on the belt is rowH tall from the top of its body; a narrower window wraps them taller.
  w.rowH = 20;
  const real = w.Element.prototype.getBoundingClientRect;
  w.Element.prototype.getBoundingClientRect = function () {
    const body = this.closest && this.closest('#panel-belt .panel-body');
    if (body && this.matches('.rows > li')) {
      const i = Array.from(body.querySelectorAll('.rows > li')).indexOf(this);
      return { left: 0, right: 300, width: 300, top: i * w.rowH, bottom: (i + 1) * w.rowH, height: w.rowH };
    }
    return real.call(this);
  };
  deliver(w, beltOf(23));
  const body = panel(w, 'belt').querySelector(':scope > .panel-body');
  const at = (h) => `${Math.max(48, Math.ceil(5 * h + 16))}px`;
  assert.equal(body.style.maxHeight, at(20), 'cut after its fifth row');
  w.rowH = 45;
  w.dispatchEvent(new w.Event('resize'));
  while (w.frames.length) w.frames.shift()();
  assert.equal(body.style.maxHeight, at(45), 'cut again after its fifth row, now taller');
  assert.equal(foot(w, 'belt').querySelector('.panel-rows').textContent, '5 of 23');
});

// ---- a long list: the first five, then "Show 5 more" and "Show all (N)" (the owner, on the live Board) ----
// A list of hundreds drowns the page: each long list shows the most relevant five first, and the owner asks for more.
// Each list with k items, given in the order a host could send them (oldest or cheapest first where the page sorts);
// rows(w) is that list's rows on the page, by issue number; top is the issue the page must show first. Each panel is
// shown as a reader shows it (shown(): its view, or the Action Dock for Needs you).
const LONG_LISTS = {
  cost: {
    fill: (d, k) => { d.panels.cost.data.cards.perCard = Array.from({ length: k }, (_, i) => ({ repo: 'example', card: `c${i}-${300 + i}`, issue: 300 + i, title: `Card ${i}`, url: `${P}/${300 + i}`, todayUsd: 0, weekUsd: i + 0.5, state: 'landed' })); },
    rows: (w) => panel(w, 'cost').querySelectorAll('.row'), box: (w) => panel(w, 'cost'), top: (k) => 300 + k - 1, why: 'the costliest first',
  },
  metrics: {
    fill: (d, k) => { d.panels.metrics.data.cards = Array.from({ length: k }, (_, i) => ({ repo: 'example', card: `c${i}-${300 + i}`, issue: 300 + i, title: `Card ${i}`, url: `${P}/${300 + i}`, state: 'landed', at: iso(T0 - (k - i) * 60000), metrics: CARD_METRICS })); },
    rows: (w) => panel(w, 'metrics').querySelectorAll('.recent-cards > tbody > .row'), box: (w) => panel(w, 'metrics'), top: (k) => 300 + k - 1, why: 'the newest first',
  },
  landed: {
    fill: (d, k) => { const c = d.panels.landed.data.cards[0]; d.panels.landed.data.cards = Array.from({ length: k }, (_, i) => ({ ...clone(c), card: `c${i}-${300 + i}`, issue: 300 + i, url: `${P}/${300 + i}`, time: iso(T0 - (i + 1) * 60000) })); },
    rows: (w) => panel(w, 'landed').querySelectorAll('.rows > .row'), box: (w) => panel(w, 'landed'), top: () => 300, why: 'the newest first, as the collector gives them',
  },
  needs: {
    fill: (d, k) => { d.panels.needs.data.cards.blocked = Array.from({ length: k }, (_, i) => ({ repo: 'example', card: `c${i}-${300 + i}`, issue: 300 + i, title: `Card ${i}`, reason: 'tests failed', since: iso(T0 - (k - i) * 60000), url: `${P}/${300 + i}` })); },
    rows: (w) => panel(w, 'needs').querySelectorAll('[data-group="blocked"] .rows > .row'), box: (w) => panel(w, 'needs').querySelector('[data-group="blocked"]'), top: (k) => 300 + k - 1, why: 'the newest first',
  },
};
const issueOf = (row) => Number(row.querySelector('.issue').textContent.slice(1));

for (const [id, L] of Object.entries(LONG_LISTS)) {
  test(`${id}: a long list shows five, then five more, then all; a list of four has no control`, () => {
    const w = v2({ open: [id] });  // a collapsed panel is not drawn until it opens
    // One page for both lists: the list of four first, before any paging click, then the list of twelve.
    const s = full();
    L.fill(s, 4);
    deliver(w, s);
    shown(w, id);
    assert.equal(L.rows(w).length, 4, `${id}: a list of four shows four`);
    assert.deepEqual(moreText(L.box(w)), [], `${id}: and no control`);
    const d = full();
    L.fill(d, 12);
    next(w, d);
    assert.equal(L.rows(w).length, 5, `${id}: five of twelve before a click`);
    assert.equal(issueOf(L.rows(w)[0]), L.top(12), `${id}: ${L.why}`);
    assert.deepEqual(moreText(L.box(w)), ['Show 5 more', 'Show all (12)'], id);
    act(L.box(w), 'list-more').click();
    assert.equal(L.rows(w).length, 10, `${id}: ten after Show 5 more`);
    assert.deepEqual(moreText(L.box(w)), ['Show 5 more', 'Show all (12)'], `${id}: the wording stays on the last page`);
    // The choice is kept for the page's life: a new snapshot of the same list still shows ten.
    const again = clone(d);
    again.updatedAt = iso(T0);
    L.fill(again, 12);
    again.panels.cost.data.cards.todayUsd = 4.5;
    again.panels.landed.data.day = '2026-11-10';
    again.panels.metrics.data.records[0].repo = 'example-2';
    again.panels.needs.data.decisions = [];
    next(w, again);
    assert.equal(L.rows(w).length, 10, `${id}: the choice survives a redraw`);
    act(L.box(w), 'list-all').click();
    assert.equal(L.rows(w).length, 12, `${id}: all twelve`);
    assert.deepEqual(moreText(L.box(w)), [], `${id}: all shown, no control`);
  });
}

// Fails if a panel draws a long list whole: every list above shows at most five before a click.
test('every long list goes through the shared helper: no panel shows more than five of a longer list before a click', () => {
  const w = v2({ open: Object.keys(LONG_LISTS) });  // a collapsed panel is not drawn until it opens
  const d = full();
  for (const L of Object.values(LONG_LISTS)) L.fill(d, 40);
  deliver(w, d);
  for (const [id, L] of Object.entries(LONG_LISTS)) {
    shown(w, id);
    assert.equal(L.rows(w).length, 5, `${id} shows five of 40`);
    assert.deepEqual(moreText(L.box(w)), ['Show 5 more', 'Show all (40)'], id);
  }
});

// ---- a closed "Show the time of every step" holds no steps until it opens (issue 1973, D2) ----
// Bug it catches: each closed row built every step bar, its tips and its output boxes at each draw though the reader
// opened none, and a row that drew them on open drew them again at each open, or lost them at the next redraw of the
// open row, or drew the card as it was before the last snapshot.
const recs = (names) => names.map((name, i) => ({ name, state: 'done', sec: 60, at: iso(T0 - 1800000 + i * 60000) }));
const labels = (det) => Array.from(det.querySelectorAll(':scope > ol.timeline > li.tl-item .tl-label'), (l) => l.firstChild.textContent);
// Each snapshot is new data, as the feed gives it: the card with these recorded steps.
const landedSnap = (names) => {
  const data = full();
  data.panels.landed.data.cards[0].track = trackOf('++++++', '', { at: null, since: null, records: recs(names) });
  return data;
};
// waitingTitle: the other card of Needs you (a waiting one) changes, so the panel draws again with this card the same.
const blockedSnap = (names, waitingTitle) => {
  const data = full();
  data.panels.needs.data.cards.blocked[0].track = { ...trackOf('++!...', ''), at: null, records: recs(names) };
  if (waitingTitle) data.panels.needs.data.cards.waiting[0].title = waitingTitle;
  return data;
};

test('Landed Today: a closed row holds no steps; its first open draws them, a later open reuses them, a redraw keeps them', () => {
  const w = v2({ query: '?tab=overview&view=landed', open: ['landed'] }), first = landedSnap(['building', 'landing']), card = first.panels.landed.data.cards[0].card;
  deliver(w, first);
  const det = () => shown(w, 'landed').querySelector(`details.track-detail[data-card="${card}"]`);
  assert.equal(det().open, false);
  assert.deepEqual(Array.from(det().children, (n) => n.tagName), ['SUMMARY'], `a closed row is its summary alone: ${det().outerHTML}`);
  // A new snapshot before it is ever opened: the kept shell opens to the card as the last snapshot has it.
  next(w, landedSnap(['building', 'review 1 (GO)', 'landing']));
  const shell = det();
  assert.equal(openEvery(w, shell), shell, 'the shell is filled in place');
  assert.deepEqual(labels(shell), ['Build', 'Review 1', 'Land'], 'its steps, from the newest snapshot');
  const ol = shell.querySelector(':scope > ol.timeline');
  shell.open = false;
  shell.dispatchEvent(new w.Event('toggle'));
  openEvery(w, shell);
  assert.equal(shell.querySelector(':scope > ol.timeline'), ol, 'opened again, it shows the steps it drew, not new ones');
  assert.equal(shell.querySelectorAll(':scope > ol.timeline').length, 1, 'its steps are drawn once');
  // A redraw of the open row (the card changed) keeps it open and filled, with the card's new steps.
  next(w, landedSnap(['building', 'review 1 (GO)', 'review 2 (GO)', 'landing']));
  assert.equal(det().open, true, 'it stays open');
  assert.deepEqual(labels(det()), ['Build', 'Review 1', 'Review 2', 'Land'], 'a redraw of an open row keeps it filled');
  // Bug it catches: a row opened once and closed drew every step again at each redraw (its push result), closed.
  det().open = false;
  det().dispatchEvent(new w.Event('toggle'));
  next(w, landedSnap(['building', 'review 1 (GO)', 'review 2 (GO)', 'landing', 'push']));
  assert.deepEqual(Array.from(det().children, (n) => n.tagName), ['SUMMARY'], `a redraw of a closed row draws no steps: ${det().outerHTML}`);
  assert.deepEqual(labels(openEvery(w, det())), ['Build', 'Review 1', 'Review 2', 'Land', 'Push'], 'opened again, it draws the newest steps');
});

test('Needs you: a blocked card\'s closed steps are drawn on open, and a redraw of the open row keeps them', () => {
  const w = v2({ query: '?tab=overview' });
  deliver(w, blockedSnap(['building']));
  const det = () => shown(w, 'needs').querySelector('li[data-key="blocked:c2-13"] details.track-detail');
  assert.deepEqual(Array.from(det().children, (n) => n.tagName), ['SUMMARY'], `a closed row is its summary alone: ${det().outerHTML}`);
  // The row is kept through a new snapshot (ctx.renew); its shell opens to the card as the last snapshot has it.
  next(w, blockedSnap(['building', 'review 1 (NO-GO)']));
  assert.deepEqual(labels(openEvery(w, det())), ['Build', 'Review 1'], 'its steps, from the newest snapshot');
  // Bug it catches: the row's record of how it was drawn still held the shell, so the first redraw for another card's
  // change drew the fold anew and took the keyboard off the step it was on.
  const opened = det(), step = opened.querySelector(':scope > ol.timeline > li.tl-item');
  step.focus();
  next(w, blockedSnap(['building', 'review 1 (NO-GO)'], 'Button copy, again'));
  assert.equal(det(), opened, 'a redraw for another card keeps the open fold');
  assert.equal(w.document.activeElement, step, 'and the step that has the keyboard');
  next(w, blockedSnap(['building', 'review 1 (NO-GO)', 'fix 1']));
  assert.equal(det().open, true, 'it stays open');
  assert.equal(labels(det()).length, 3, `a redraw of an open row keeps it filled: ${labels(det())}`);
  // Bug it catches: a fold opened once and closed drew every step again at each redraw of its row, closed.
  det().open = false;
  det().dispatchEvent(new w.Event('toggle'));
  next(w, blockedSnap(['building', 'review 1 (NO-GO)', 'fix 1', 'review 2 (NO-GO)']));
  assert.deepEqual(Array.from(det().children, (n) => n.tagName), ['SUMMARY'], `a redraw of a closed row draws no steps: ${det().outerHTML}`);
  assert.equal(labels(openEvery(w, det())).length, 4, 'opened again, it draws the newest steps');
});

// Bug it catches: a redraw of a closed timeline (Landed: its card's push result; Needs you: another card's change)
// emptied it, so opening it again built a new timeline with the folds in it (Setup's steps) closed again.
const SETUP_RECS = ['picked', 'worktree ready', 'building'];
const setupFold = (det) => det.querySelector(':scope > ol.timeline .tl-parts');
test('Landed Today: a timeline closed before its push result opens again with the folds the owner opened in it', () => {
  const w = v2({ query: '?tab=overview&view=landed', open: ['landed'] }), first = landedSnap([...SETUP_RECS, 'landing']), card = first.panels.landed.data.cards[0].card;
  deliver(w, first);
  const det = () => shown(w, 'landed').querySelector(`details.track-detail[data-card="${card}"]`);
  const fold = setupFold(openEvery(w, det()));
  fold.open = true;
  det().open = false;
  det().dispatchEvent(new w.Event('toggle'));
  next(w, landedSnap([...SETUP_RECS, 'landing', 'push']));
  const again = openEvery(w, det());
  assert.deepEqual(labels(again), ['Setup', 'Build', 'Land', 'Push'], 'opened again, it shows the newest steps');
  assert.equal(setupFold(again).open, true, `the Setup fold the owner opened stays open: ${again.outerHTML.slice(0, 600)}`);
});

// Bug it catches (h38c88bf69990): Landed today morphed an open timeline in place on a Time change (12h -> 24h), so
// trackShell's close handler saved the 24-hour steps under its stale 12-hour filled key; switching back to 12h and
// reopening matched that key and showed 24-hour step times.
test('Landed Today: a timeline switched to 24-hour while open, closed, and reopened in 12-hour shows 12-hour times', () => {
  const w = v2({ query: '?tab=overview&view=landed', open: ['landed'] }), first = landedSnap([...SETUP_RECS, 'landing']), card = first.panels.landed.data.cards[0].card;
  deliver(w, first);
  const det = () => shown(w, 'landed').querySelector(`details.track-detail[data-card="${card}"]`);
  const steps = (d) => d.querySelector(':scope > ol.timeline').textContent;
  const pickTime = (v) => {
    const t = $(w, `#customize input[name="choice-time"][value="${v}"]`);
    t.checked = true;
    t.dispatchEvent(new w.Event('change', { bubbles: true }));
  };
  assert.match(steps(openEvery(w, det())), / [AP]M\b/, 'drawn first in 12-hour Time');
  $(w, '#customize-open').click();
  pickTime('24-hour');
  assert.doesNotMatch(steps(det()), / [AP]M\b/, 'morphed in place to 24-hour Time while open');
  det().open = false;
  det().dispatchEvent(new w.Event('toggle'));
  pickTime('12-hour');
  const again = openEvery(w, det());
  assert.match(steps(again), / [AP]M\b/, `reopened in 12-hour Time, its step times must be 12-hour: ${steps(again).slice(0, 300)}`);
});

test('Needs you: a closed timeline that another card\'s change redraws opens again with the folds the owner opened in it', () => {
  const w = v2();
  deliver(w, blockedSnap(SETUP_RECS));
  const det = () => shown(w, 'needs').querySelector('li[data-key="blocked:c2-13"] details.track-detail');
  const fold = setupFold(openEvery(w, det()));
  fold.open = true;
  det().open = false;
  det().dispatchEvent(new w.Event('toggle'));
  next(w, blockedSnap(SETUP_RECS, 'Button copy, again'));
  const again = openEvery(w, det());
  assert.deepEqual(labels(again), ['Setup', 'Build'], 'opened again, it shows its steps');
  assert.equal(setupFold(again), fold, 'the fold it drew, not a new one');
  assert.equal(fold.open, true, 'the Setup fold the owner opened stays open');
});

// ---- long paths and wide tables stay inside their panel ----
// jsdom lays nothing out and applies no @media rule, so page() adds the rules of index.html's stylesheets that match a window of the
// given width (cssAt) and each case reads the computed styles of the drawn panel. edit(d) changes the snapshot before
// it is sent; open names the closed panels to draw.
function page(width, id, edit = () => {}, open = []) {
  const w = v2({ query: '?tab=overview', width, open }), d = full();
  edit(d);
  deliver(w, d);
  const st = w.document.createElement('style'); st.textContent = cssAt(width); w.document.head.append(st);
  shown(w, id);
  return w;
}
const LONG = '.claude/scripts/__tests__/dashboard-view.rules-followupdepth.test.mjs';
const LONG_SH = 'conveyor/lib/a-very-long-file-name-with-no-space-in-it.sh';
// Each long-path part is set to break anywhere, to shrink in a flex or grid row and never be wider than its row.
function breaks(w, el, what) {
  assert.ok(el, `${what} is drawn`);
  const s = w.getComputedStyle(el);
  assert.deepEqual([s.overflowWrap, s.minWidth, s.maxWidth], ['anywhere', '0px', '100%'], `${what} breaks inside its panel`);
}

// Bug it catches: a Health row's file path (.finding-file, .why-code) ran past its panel, and its head's text
// (.finding-text) was held to one cut line by white-space: nowrap, so overflow-wrap could not break it.
test('at 1440px a long path in a Health row breaks onto more lines inside the panel', () => {
  const w = page(1440, 'health', (d) => {
    // Its repository on GitHub, so the file is drawn as a link (.finding-file).
    Object.assign(d.panels.health.data.records[0], { repoUrl: 'https://github.com/example/sample',
      flaky: [{ case: `${LONG}: one`, count: 2, cards: 0, issue: null, files: [LONG] }] });
  });
  // Show output builds its lines only once opened (#2628): opened as a reader does.
  openEvery(w, w.document.querySelector('#panel-health details.output:has(> ul.flaky-list)'));
  const text = Array.from(w.document.querySelectorAll('#panel-health .finding-text')).find((el) => el.textContent === LONG);
  assert.ok(text, `the Health row names ${LONG}`);
  assert.deepEqual([w.getComputedStyle(text).whiteSpace, w.getComputedStyle(text).overflowWrap], ['normal', 'anywhere'], `the row of ${LONG} wraps`);
  breaks(w, text.querySelector('.finding-file'), `the file link of ${LONG}`);
  breaks(w, text.querySelector('.finding-file .why-code'), `the code span of ${LONG}`);
});

// Bug it catches: a Self-heals row's title (.sh-row-title) was one line cut by white-space: nowrap, and its finding
// line (.declined-line), code span and place (.sh-at) ran past the panel.
test('at 1440px a long path in a Self-heals row breaks onto more lines inside the panel', () => {
  const finding = `[P2] ${LONG_SH}:170 \`${LONG_SH}\` misses a card. Proof: ${LONG_SH}:170 reads the list first`;
  const w = v2({ width: 1440, query: '?tab=selfheals&view=entries' }), d = full();
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
    entries: [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', id: 'h0000000000a1', card: 'c3-a1', issue: 63, url: null,
      from: 'review', seen: null, sightings: null, time: null, area: 'area:board', effect: 'self-heals', why: 'w', heal: 'again', finding }],
    docs: { areas: [], entries: [] }, dropped: [] }];
  deliver(w, d);
  const st = w.document.createElement('style'); st.textContent = cssAt(1440); w.document.head.append(st);
  const title = w.document.querySelector('#panel-selfheals .sh-entries .sh-row .sh-row-title');
  assert.ok(title, 'the Self-heals row is drawn');
  assert.deepEqual([w.getComputedStyle(title).whiteSpace, w.getComputedStyle(title).overflowWrap], ['normal', 'anywhere'], `the title of ${finding} wraps`);
  breaks(w, title.querySelector('.declined-line'), `the finding line of ${finding}`);
  breaks(w, title.querySelector('.why-code'), `the code span of ${finding}`);
  const at = title.closest('.sh-row').querySelector('.sh-at'), s = w.getComputedStyle(at);
  assert.deepEqual([s.overflowWrap, s.minWidth], ['anywhere', '0px'], `the place of ${finding} breaks inside its flex row`);
});

// Bug it catches: Cost's table of 8 columns (.tests-table.picks) was wider than its panel, as its cells did not break.
// The check of its scroll box (.tests-scroll, which it already had) keeps a change from taking that box away.
test('at 1440px the Cost picks table breaks its cells and scrolls inside its panel', () => {
  const w = page(1440, 'cost', (d) => {
    d.panels.cost.data.cards.picks = [{ repo: 'sample', group: LONG_SH, model: 'claude-sonnet-5-5', effort: 'medium', cards: 2, landed: 1, usd: null, firstTry: 1, reviews: 1, open: 1 }];
  }, ['cost']);
  const table = w.document.querySelector('#panel-cost table.tests-table.picks');
  assert.ok(table, 'the Cost panel draws its picks table');
  assert.ok(table.parentElement.classList.contains('tests-scroll'), 'the panel draws the table in its scroll box');
  assert.equal(w.getComputedStyle(table.parentElement).overflowX, 'auto', 'the picks table scrolls in its panel, not the page');
  for (const cell of [table.querySelector('th'), table.querySelector(`tr[data-group="${LONG_SH}"] td:nth-child(2)`)]) {
    assert.ok(cell, 'the picks table has a head and a row');
    assert.equal(w.getComputedStyle(cell).overflowWrap, 'anywhere', `the cell "${cell.textContent}" breaks inside the panel`);
  }
});

// On phones Needs You starts closed. Open it to include its summaries and filter buttons in the height checks.
function phoneOverviewWithDock() {
  const w = page(390, 'belt');
  $(w, '#pill-needs').click();
  return w;
}

// The controls the owner listed for a phone, and each summary in a panel; the mockup adds a Rules group's toggle and
// each button in a panel. Each tab's list: the controls the snapshot draws there, so the check is never of an empty page.
const CONTROLS = ['.btn', '.tool', '.field', '.rules-tog', '.metrics-tab', '.board-fold', '.rules-index-item',
  '.rules-group-toggle', '.stat', '.panel summary', '.panel button'];
const DRAWN = { overview: ['.btn', '.tool', '.stat', '.panel summary', '.panel button'], rules: ['.btn', '.field', '.rules-tog', '.rules-index-item'] };
const tall = (w, el) => { const s = w.getComputedStyle(el); return Math.max(parseFloat(s.minHeight) || 0, parseFloat(s.height) || 0); };
// Bug it catches: at 390px a control under 44px, too small for a finger: a .btn at 36px, a .tool at 40px, or a part's
// own smaller height (.machine .btn at 32px) over the phone's rule. A control v2 hides (ct-shell.js fixLayout) is not
// one a finger can reach. The top row (.topbar) has its own control sizes in the approved mockup.
// Live Floor's small buttons are 36px on a phone. The Card Inspector keeps 44px.
const LIVE_SMALL = '#panel-belt .panel-head .btn, #panel-belt .pause-timed, .belt-usage-head .btn, .belt-card .live-action';
const CARD_ROW = '.belt-card > .card-acts .btn';
for (const tab of ['overview', 'rules']) {
  test(`at 390px each listed control on ${tab} is 44px high or more, with small Live Floor buttons at 36px`, () => {
    const w = tab === 'rules' ? page(390, 'rules') : phoneOverviewWithDock();
    const short = [], seen = new Set(), row = [];
    for (const sel of CONTROLS) for (const el of w.document.querySelectorAll(sel)) {
      if (el.closest('[hidden], [data-ct-off], .topbar')) continue;
      seen.add(sel);
      if (el.matches(CARD_ROW)) row.push(tall(w, el));
      else if (el.matches(LIVE_SMALL)) assert.ok(tall(w, el) >= 36, `${el.textContent} is ${tall(w, el)}px`);
      else if (tall(w, el) < 44) short.push(`${sel} "${el.textContent.trim().slice(0, 30)}" ${tall(w, el)}px`);
    }
    for (const sel of DRAWN[tab]) assert.ok(seen.has(sel), `${tab} draws a ${sel} to check`);
    assert.deepEqual(short, [], `${tab} at 390px: each full-size control is 44px high or more`);
    assert.deepEqual(row.filter((px) => px !== 36), [], `${tab} at 390px: each button on a card's row is 36px high: ${row.join(', ')}`);
    if (tab === 'overview') assert.ok(row.length > 0, 'overview draws a card\'s row buttons to check');
  });
}

// Bug it catches: Queue still reserved a second column for the inspector at desktop width,
// or hid the Hold, Release, Move up and Move down buttons on its cards that take the place of dragging
// there; or showed them at desktop width; or index.html lost the viewport line, so a phone drew the page at desktop
// width and applied no phone rule. The viewport check reads the parsed head, not index.html's text, so a
// commented-out tag fails it.
test('at 390px Queue is one list and its cards show their move buttons, which are off at 1440px', () => {
  const w = page(390, 'board');
  const viewport = w.document.head.querySelectorAll('meta[name="viewport"]');
  assert.equal(viewport.length, 1, 'the page head has one viewport tag');
  assert.equal(viewport[0].getAttribute('content'), 'width=device-width, initial-scale=1, viewport-fit=cover, interactive-widget=resizes-content');
  const style = w.document.head.lastElementChild, board = w.document.querySelector('#panel-board .board');
  const moves = board.querySelector('.board-moves');
  assert.ok(moves, 'a card on Queue has its move buttons');
  assert.equal(w.getComputedStyle(board).gridTemplateColumns, 'minmax(0px, 1fr)', 'one column at 390px');
  assert.equal(w.getComputedStyle(moves).display, 'flex', 'the move buttons show at 390px');
  style.textContent = cssAt(1440);
  assert.equal(w.getComputedStyle(board).gridTemplateColumns, 'minmax(0px, 1fr)', 'one list at 1440px');
  assert.equal(w.getComputedStyle(moves).display, 'none', 'the move buttons are off at 1440px');
});

test('All Open Issues keeps wide rows from scrolling the page or trapping the sticky action bar', () => {
  const w = page(390, 'rules-issues', (d) => {
    const r = d.panels.rules.data;
    r.open.issues = [...r.queue, ...r.open.held];
  });
  const body = w.document.querySelector('#panel-rules-issues .panel-body');
  const bar = body.querySelector('.queue-actions');
  for (const width of [390, 1440]) {
    if (width === 1440) w.document.head.lastElementChild.textContent = cssAt(width);
    assert.equal(w.getComputedStyle(body.querySelector('.rules-issue-list')).overflowX, 'auto');
    assert.equal(w.getComputedStyle(bar).position, 'sticky', `action bar at ${width}px`);
    for (let el = bar.parentElement; el && body.contains(el); el = el.parentElement) {
      const style = w.getComputedStyle(el);
      for (const value of [style.overflow, style.overflowX, style.overflowY]) {
        assert.doesNotMatch(value, /auto|scroll|hidden/, `${el.className} traps the bar at ${width}px`);
      }
    }
  }
});

// Bug it catches (#3606 D4): at ~1280px desktop width, .ct-brand lacked right padding for its belt roller so .top-nav
// visually clipped into it, and .top-nav gave no left/right fade when overflowing horizontally.
test('at 1280px .ct-brand keeps roller padding separate from .top-nav and #top-nav sets overflow fade edges on scroll', () => {
  const w = page(1280, 'belt');
  const brand = w.document.querySelector('.ct-brand');
  const nav = w.document.getElementById('top-nav');
  const brandStyle = w.getComputedStyle(brand);
  const navStyle = w.getComputedStyle(nav);
  assert.equal(brandStyle.flexShrink, '0');
  assert.ok(parseFloat(brandStyle.paddingRight) >= 6, `brand right padding (${brandStyle.paddingRight}) clears roller`);
  assert.equal(navStyle.overflowX, 'auto');
  assert.equal(navStyle.minWidth, '0px');
  // Simulate horizontal overflow on #top-nav and verify right -> both -> left -> none fade transitions.
  let scrollLeft = 0, clientWidth = 340, scrollWidth = 720;
  Object.defineProperty(nav, 'scrollLeft', { configurable: true, get: () => scrollLeft, set: (v) => { scrollLeft = v; } });
  Object.defineProperty(nav, 'clientWidth', { configurable: true, get: () => clientWidth });
  Object.defineProperty(nav, 'scrollWidth', { configurable: true, get: () => scrollWidth });
  nav.dispatchEvent(new w.Event('scroll'));
  assert.equal(nav.getAttribute('data-fade'), 'right', 'overflow at start fades right edge only');
  scrollLeft = 120;
  nav.dispatchEvent(new w.Event('scroll'));
  assert.equal(nav.getAttribute('data-fade'), 'both', 'scrolled middle fades both edges');
  scrollLeft = 380;
  nav.dispatchEvent(new w.Event('scroll'));
  assert.equal(nav.getAttribute('data-fade'), 'left', 'scrolled end fades left edge only');
  scrollWidth = 340;
  scrollLeft = 0;
  nav.dispatchEvent(new w.Event('scroll'));
  assert.equal(nav.getAttribute('data-fade'), null, 'no overflow clears data-fade');
});

// Bug it catches (#3606 F2): at tablet widths (<= 1100px), the old unconditional mask-image on .top-nav kept fading
// the right 28px even when destinations fit and navFade() removed data-fade.
test('at 1100px #top-nav applies no edge fade mask when destinations fit and fades only edges with hidden items', () => {
  const w = page(1100, 'belt');
  const nav = w.document.getElementById('top-nav');
  let scrollLeft = 0, clientWidth = 500, scrollWidth = 500;
  Object.defineProperty(nav, 'scrollLeft', { configurable: true, get: () => scrollLeft, set: (v) => { scrollLeft = v; } });
  Object.defineProperty(nav, 'clientWidth', { configurable: true, get: () => clientWidth });
  Object.defineProperty(nav, 'scrollWidth', { configurable: true, get: () => scrollWidth });
  const maskOf = () => {
    const s = w.getComputedStyle(nav);
    return [s.getPropertyValue('mask-image'), s.getPropertyValue('-webkit-mask-image')];
  };
  nav.dispatchEvent(new w.Event('scroll'));
  assert.equal(nav.getAttribute('data-fade'), null, 'fitting destinations clear data-fade');
  assert.deepEqual(maskOf(), ['none', 'none'], 'tablet #top-nav has no mask when destinations fit');
  scrollWidth = 720;
  nav.dispatchEvent(new w.Event('scroll'));
  assert.equal(nav.getAttribute('data-fade'), 'right');
  assert.match(maskOf()[0], /linear-gradient/, 'overflowing right edge applies mask-image');
  scrollLeft = 100;
  nav.dispatchEvent(new w.Event('scroll'));
  assert.equal(nav.getAttribute('data-fade'), 'both');
  assert.match(maskOf()[0], /linear-gradient/, 'overflowing both edges applies mask-image');
  scrollLeft = 220;
  nav.dispatchEvent(new w.Event('scroll'));
  assert.equal(nav.getAttribute('data-fade'), 'left');
  assert.match(maskOf()[0], /linear-gradient/, 'overflowing left edge applies mask-image');
  scrollWidth = 500;
  scrollLeft = 0;
  nav.dispatchEvent(new w.Event('scroll'));
  assert.equal(nav.getAttribute('data-fade'), null);
  assert.deepEqual(maskOf(), ['none', 'none'], 'clearing overflow removes mask again');
});

// Bug it catches (#3632): from 1101px to 1380px (including 1280px screens), all 6 .util-collapse controls and full
// #pill-pulse / #pill-scope labels stayed expanded in .top-right, squeezing .top-nav into a narrow strip; and compact
// desktop #btn-mobile-menu sizing must not leak into tablet widths (701px-1100px) and shrink its .btn text or padding.
test('at <=1380px .util-collapse moves into Menu and #pill-scope/#pill-pulse compact while >=1381px stays expanded', () => {
  const w = v2({ width: 1280 });
  deliver(w, two());
  const style = w.document.createElement('style');
  w.document.head.append(style);
  const utils = Array.from(w.document.querySelectorAll('.top-right .util-collapse'));
  assert.equal(utils.length, 6, 'topbar has all 6 collapsible utility controls');
  const menu = $(w, '#btn-mobile-menu');
  const scopeMuted = $(w, '#pill-scope > .ct-muted');
  const scopeName = $(w, '#pill-scope > span:not(.ct-muted)');
  const pulseDot = $(w, '#pill-pulse .pulse-dot');
  const pulseWord = $(w, '#pill-pulse .pulse-word');
  const pulseExtra = Array.from(w.document.querySelectorAll('#pill-pulse .ct-mono:not(.pulse-word), #pill-pulse .ct-dim'));
  assert.ok(scopeMuted && scopeName && pulseDot && pulseWord && pulseExtra.length >= 4, 'scope and pulse pills draw full desktop children');

  for (const width of [1380, 1280, 1101]) {
    style.textContent = cssAt(width);
    for (const el of utils) assert.equal(w.getComputedStyle(el).display, 'none', `${el.id} collapses at ${width}px`);
    const ms = w.getComputedStyle(menu);
    assert.equal(ms.display, 'flex', `Menu shows at ${width}px`);
    assert.equal(ms.height, '32px', `Menu matches desktop pill height at ${width}px`);
    assert.equal(ms.paddingLeft, '8px', `Menu uses compact desktop side padding at ${width}px`);
    assert.equal(ms.paddingRight, '8px', `Menu uses compact desktop side padding at ${width}px`);
    assert.equal(ms.fontSize, '12px', `Menu uses compact desktop --fs-xs (0.75rem) font size at ${width}px`);
    assert.equal(w.getComputedStyle(scopeMuted).display, 'none', `Show: hides at ${width}px`);
    assert.notEqual(w.getComputedStyle(scopeName).display, 'none', `scope name stays visible at ${width}px`);
    assert.notEqual(w.getComputedStyle(pulseDot).display, 'none', `pulse dot stays visible at ${width}px`);
    assert.notEqual(w.getComputedStyle(pulseWord).display, 'none', `pulse state stays visible at ${width}px`);
    for (const el of pulseExtra) assert.equal(w.getComputedStyle(el).display, 'none', `pulse suffix "${el.textContent}" hides at ${width}px`);
  }

  // Every collapsed utility remains reachable inside Menu at 1280px.
  style.textContent = cssAt(1280);
  menu.click();
  const items = Array.from(w.document.querySelectorAll('#menu-pop .pop-row')).filter((el) => !el.hidden).map((el) => el.textContent.trim());
  for (const label of ['Command Palette', 'Account and security', 'Open Pulse', 'Preferences', 'Keyboard Shortcuts', 'User Guide']) {
    assert.ok(items.some((text) => text.startsWith(label)), `Menu lists ${label}: ${items.join(', ')}`);
  }

  // Above 1380px, utilities and full pill suffixes return and Menu hides.
  style.textContent = cssAt(1381);
  for (const el of utils) assert.notEqual(w.getComputedStyle(el).display, 'none', `${el.id} shows at 1381px`);
  assert.equal(w.getComputedStyle(menu).display, 'none', 'Menu hides at 1381px');
  assert.notEqual(w.getComputedStyle(scopeMuted).display, 'none', 'Show: shows at 1381px');
  for (const el of pulseExtra) assert.notEqual(w.getComputedStyle(el).display, 'none', `pulse suffix "${el.textContent}" shows at 1381px`);

  // Tablet widths (701px-1100px) keep collapsed state and preserve the tablet Menu button's .btn text and side padding.
  for (const width of [1100, 701]) {
    style.textContent = cssAt(width);
    const ms = w.getComputedStyle(menu);
    assert.equal(ms.display, 'flex', `Menu stays shown at ${width}px`);
    assert.equal(ms.height, '36px', `Menu uses 36px tablet height at ${width}px`);
    assert.equal(ms.minHeight, '36px', `Menu uses 36px tablet min-height at ${width}px`);
    assert.equal(ms.paddingLeft, '12px', `Menu keeps .btn 12px left padding at ${width}px`);
    assert.equal(ms.paddingRight, '12px', `Menu keeps .btn 12px right padding at ${width}px`);
    assert.equal(ms.fontSize, '13px', `Menu keeps .btn --fs-sm (0.8125rem) font size at ${width}px`);
  }
});

// Helper: extract concatenated bodies of all `@container panel-col (max-width: <px>px)` blocks from index.html's stylesheets.
function containerCss(px) {
  const src = css.replace(/\/\*[\s\S]*?\*\//g, '');
  const head = `@container panel-col (max-width: ${px}px)`;
  let out = '', i = 0;
  for (let at = src.indexOf(head, i); at >= 0; at = src.indexOf(head, i)) {
    const open = src.indexOf('{', at);
    let depth = 1, j = open + 1;
    for (; depth > 0; j++) { if (src[j] === '{') depth++; else if (src[j] === '}') depth--; }
    out += `${src.slice(open + 1, j - 1)}\n`;
    i = j;
  }
  return out;
}

// Bug it catches (#3631 D1): Action Dock stayed inline from 861px to 1100px (crushing .main-col to 240-405px), and
// above 1100px expanded/ops-only widths could still squeeze .main-col below readable width.
test('at <=1100px Action Dock switches to fixed overlay and above 1100px inline widths clamp to keep .main-col readable', () => {
  const w = page(1100, 'belt');
  const style = w.document.head.lastElementChild;
  const dock = $(w, '#action-dock');
  assert.equal(dock.hidden, false, 'Action Dock is open by default');
  for (const width of [861, 1100]) {
    style.textContent = cssAt(width);
    for (const expanded of [false, true]) {
      dock.classList.toggle('expanded', expanded);
      const s = w.getComputedStyle(dock);
      assert.equal(s.position, 'fixed', `dock is fixed overlay at ${width}px (expanded=${expanded})`);
      assert.equal(s.right, '0px', `dock pins to right edge at ${width}px`);
      assert.equal(s.bottom, '0px', `dock spans to bottom at ${width}px`);
    }
  }
  // Above 1100px, the dock returns to inline sticky layout: normal is 420px (>=681px left for .main-col), and wider modes clamp against calc(100vw - 560px).
  style.textContent = cssAt(1101);
  dock.classList.remove('expanded');
  assert.equal(w.getComputedStyle(dock).position, 'sticky', 'dock is inline sticky at 1101px');
  assert.equal(w.getComputedStyle(dock).width, '420px', 'normal dock is 420px inline at 1101px');
  dock.classList.add('expanded');
  assert.equal(w.getComputedStyle(dock).position, 'sticky', 'expanded dock is inline sticky at 1101px');
  // jsdom drops min() widths and ignores CSS nesting / :has() media rules, so the wider inline clamps and ops-only dock rules are read from css.
  const plain = css.replace(/\/\*[\s\S]*?\*\//g, '');
  assert.match(plain, /\.action-dock\.expanded\s*\{[^}]*width:\s*min\(1080px,\s*calc\(100vw - 560px\)\);/, 'expanded dock clamps inline width');
  assert.match(plain, /@media \(min-width: 1101px\)\s*\{\s*&:not\(\.expanded\)\s*\{\s*width:\s*min\(680px,\s*50vw,\s*calc\(100vw - 560px\)\);/, 'ops-only dock clamps above 1100px');
  assert.match(plain, /@media \(min-width: 1101px\)\s*\{\s*&:not\(\.expanded\)\s*\{\s*width:\s*min\(740px,\s*calc\(100vw - 560px\)\);/, 'auto-filed pipeline dock clamps above 1100px');
  // A dock selector can enclose the media query or sit inside it.
  const blocks = [];
  for (const [token] of plain.matchAll(/[^{};]*[{};]/g)) {
    if (token.endsWith('}')) blocks.pop();
    if (!token.endsWith('{')) continue;
    blocks.push(token.trim());
    if (blocks.some(rule => /\.action-dock\b/.test(rule))) {
      assert.doesNotMatch(blocks.join(' '), /@media\s*\((?:max-width:\s*860px|min-width:\s*861px)\)/, 'no stale 860/861px dock breakpoint remains');
    }
  }
});

// Bug it catches (#3631 D2): .main-col was not an inline-size container, panel grids only collapsed on viewport @media
// rules (clipping when the inline dock narrowed .main-col), .belt-stages enforced a 1,090px min grid, and .pcard-facts did not wrap.
test('.main-col is an inline-size container and panel grids plus Stages adapt to container width cleanly', () => {
  const w = page(1440, 'belt');
  const style = w.document.head.lastElementChild;
  const mainCol = $(w, '#main-col');
  const mainStyle = w.getComputedStyle(mainCol);
  assert.equal(mainStyle.getPropertyValue('container-name'), 'panel-col', '.main-col names its query container panel-col');
  assert.equal(mainStyle.getPropertyValue('container-type'), 'inline-size', '.main-col is an inline-size container');

  // Switch On the Belt to Stages and check stage order, Push terminus, card facts wrapping, and responsive column steps.
  panel(w, 'belt').querySelector('button[data-belt-view="stages"]').click();
  const stages = panel(w, 'belt').querySelector('.belt-stages');
  assert.equal(stages.hidden, false, 'Stages view is shown');
  const stageNames = Array.from(stages.querySelectorAll('.stage-col'), (el) => el.dataset.stage);
  assert.deepEqual(stageNames, ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'], 'Stages keeps exact stage order including Push');
  assert.ok(stages.querySelector('.stage-col.stage-push'), 'Push terminus column is present');
  assert.equal(w.getComputedStyle(stages).gridTemplateColumns, 'repeat(6, minmax(0px, 1fr))', 'desktop Stages uses 6 flexible columns without 175px overflow minimum');
  assert.equal(w.getComputedStyle(stages.querySelector('.stage-col')).minWidth, '0px', 'stage columns can shrink inside grid tracks');
  const facts = stages.querySelector('.pcard-facts');
  assert.ok(facts, 'a stage card renders .pcard-facts');
  assert.equal(w.getComputedStyle(facts).flexWrap, 'wrap', '.pcard-facts wraps at narrow card widths');

  style.textContent = cssAt(680);
  assert.equal(w.getComputedStyle(stages).gridTemplateColumns, 'repeat(2, minmax(0px, 1fr))', 'narrow width collapses Stages to 2 columns');
  style.textContent = cssAt(390);
  assert.equal(w.getComputedStyle(stages).gridTemplateColumns, 'minmax(0px, 1fr)', 'phone width collapses Stages to 1 column');
  assert.equal(w.getComputedStyle(stages.querySelector('.stage-col')).minHeight, '0px', 'phone stage columns drop fixed min-height');

  // jsdom lays nothing out and ignores @container blocks, so the @container panel-col rules are verified on the parsed stylesheet.
  const c1120 = containerCss(1120), c900 = containerCss(900), c700 = containerCss(700), c520 = containerCss(520);
  assert.match(c1120, /\.belt-stages\s*\{[^}]*grid-template-columns:\s*repeat\(3,\s*minmax\(0,\s*1fr\)\);/, 'Stages drops to 3 columns at <=1120px container');
  assert.match(c700, /\.belt-stages\s*\{[^}]*grid-template-columns:\s*repeat\(2,\s*minmax\(0,\s*1fr\)\);/, 'Stages drops to 2 columns at <=700px container');
  assert.match(c520, /\.belt-stages\s*\{[^}]*grid-template-columns:\s*minmax\(0,\s*1fr\);/, 'Stages drops to 1 column at <=520px container');
  assert.match(c700, /\.tl-item\s*\{[^}]*grid-template-areas:\s*"name state time" "meta meta meta" "lane lane lane";/, '.tl-item stacks at <=700px container');
  assert.match(c700, /\.metric-charts\.perf-charts\s*\{[^}]*grid-template-columns:\s*minmax\(0,\s*1fr\);/, '.metric-charts.perf-charts stacks at <=700px container');
  assert.match(c700, /\.metrics-reviewers thead,\s*\.tests-files \.tests-table thead\s*\{[^}]*display:\s*none;/, 'reviewers and tests tables hide thead at <=700px container');
  assert.match(c700, /\.metrics-reviewers tr,\s*\.tests-files \.tests-table tr\s*\{[^}]*display:\s*grid;\s*grid-template-columns:\s*repeat\(3,\s*minmax\(0,\s*1fr\)\);/, 'reviewers and tests rows stack at <=700px container');
  assert.match(c700, /\.tests-sort-pick\s*\{[^}]*display:\s*flex;/, '.tests-sort-pick appears when container hides thead');
  assert.match(c700, /\.tests-files \.tests-table \.tests-status\s*\{[^}]*position:\s*static;/, '.tests-status unsticks when container stacks rows');
  assert.match(c700, /\.board\s*\{[^}]*grid-template-columns:\s*minmax\(0,\s*1fr\);/, '.board stacks at <=700px container');
  assert.match(c900, /\.sh-split\s*\{[^}]*grid-template-columns:\s*minmax\(0,\s*1fr\);/, '.sh-split stacks at <=900px container');
  assert.match(c900, /\.sh-detail\s*\{[^}]*position:\s*static;/, '.sh-detail unsticks when .sh-split stacks');
});

// The picker stayed beyond the last figure at 390px even when the compact header had room for it.
test('the compact phone header restores the project picker beside Machine Pulse', () => {
  const w = v2({ width: 360, query: '?tab=live&view=landed' });
  deliver(w, two());
  const picker = $(w, '#pill-scope');
  assert.equal(picker.hidden, false);
  assert.equal(picker.parentElement, $(w, '#kpi-strip'));
  resizeTo(w, 390, 844);
  assert.equal(picker.nextElementSibling, $(w, '#pill-pulse'));
  assert.equal(picker.querySelector('.scope-name').textContent, 'All projects', 'the count no longer clips the phone label');
  assert.match(picker.getAttribute('aria-label'), /All projects \(2\)/);
});

// Bug it catches (#3631): shell controls outside .topbar (.sub-tab, .dock-fbtn, .ct-seg button, .seg button) sat below
// 44px on coarse-pointer/phone screens. At 390px the larger tablet controls pushed the page down by 7px.
test('at 390px and on coarse pointers uncovered shell controls reach 44px without overflowing --ct-top-h', () => {
  const w = phoneOverviewWithDock();
  for (const sel of ['.sub-tab', '.dock-fbtn', '.seg button']) {
    const els = Array.from(w.document.querySelectorAll(sel)).filter((el) => !el.closest('[hidden], [data-ct-off]'));
    assert.ok(els.length > 0, `overview at 390px draws ${sel}`);
    for (const el of els) assert.ok(tall(w, el) >= 44, `${sel} "${el.textContent.trim()}" is ${tall(w, el)}px (<44px)`);
  }
  // jsdom does not match (pointer: coarse), so read matching @media blocks with balanced braces to allow sibling rules
  // inside the same block (1.68.0 release fix: .term-kbd-open shares this @media block in ct-shell.css).
  const plain = css.replace(/\/\*[\s\S]*?\*\//g, '');
  let coarseBody = '';
  for (const m of plain.matchAll(/@media \(pointer: coarse\),\s*\(max-width: 700px\)\s*\{/g)) {
    let depth = 1, j = m.index + m[0].length;
    for (; depth > 0 && j < plain.length; j++) { if (plain[j] === '{') depth++; else if (plain[j] === '}') depth--; }
    assert.equal(depth, 0, 'balanced @media (pointer: coarse), (max-width: 700px) block');
    coarseBody += `${plain.slice(m.index + m[0].length, j - 1)}\n`;
  }
  assert.match(coarseBody, /(?:^|[}\s])\.sub-tab,\s*\.dock-fbtn,\s*\.ct-seg button,\s*\.seg button\s*\{\s*min-height:\s*44px;\s*\}/);
  // jsdom drops env() custom properties, so read the initial height before the shell measures the header.
  assert.match(cssAt(390), /\.ct\s*\{\s*--ct-top-h:\s*calc\(94px \+ env\(safe-area-inset-top\)\);/);
  assert.equal(w.getComputedStyle(w.document.querySelector('.topbar .nav-btn')).minHeight, '32px');
  for (const id of ['#pill-needs', '#pill-pulse', '#btn-mobile-menu']) {
    assert.equal(w.getComputedStyle($(w, id)).height, '30px', id);
  }
  assert.equal(w.getComputedStyle($(w, '.topbar')).gap, '7px 5px');
  assert.equal(w.getComputedStyle($(w, '.brand-mark')).display, 'block');
});

// Stylesheet check: jsdom performs no horizontal flex overflow layout, so assert the mobile right-edge clearance rule directly.
// Bug it catches (#3744 slice 1): mobile #top-nav lacked trailing scroll clearance, clipping the rightmost Telemetry tab and badge.
test('at <=700px .top-nav includes trailing right-edge scroll clearance for the final tab and badge', () => {
  const phone = cssAt(700);
  assert.match(phone, /\.top-nav\s*\{[^}]*padding-right:\s*8px;/);
  assert.match(phone, /\.top-nav\s*\{[^}]*scroll-padding-inline:\s*8px;/);
  assert.match(phone, /\.top-nav::after\s*\{\s*content:\s*['"]['"];\s*flex:\s*0\s+0\s+6px;\s*\}/);
});

// Bug it catches (#4626): #action-dock sat inside a hidden #workspace on Terminal, so clicking Needs you toggled hidden off
// #action-dock while its parent stayed display: none (0x0 px). Also ensures Needs you stays closed by default on Terminal,
// keeps #term-frame mounted across open/close, sits inline beside #term-view above 1100px and overlays at <=1100px, and
// restores Live Floor content and dock state when moving off Terminal and back.
test('on Terminal Needs you stays closed until opened, opens with no hidden parent beside/over the terminal, and restores on tab switch', async () => {
  const w = v2({
    width: 1280,
    query: '?tab=terminal',
    before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "local", enrolled: true, unlocked: true, sessions: [{ id: "ct-1" }] }) };',
  });
  const style = w.document.createElement('style');
  style.textContent = cssAt(1280);
  w.document.head.append(style);
  const d = full();
  d.panels.needs.data.cards.blocked = [{ repo: 'sample', card: 'c4626', issue: 4626, title: 'Blocked card on Terminal', reason: 'test failed', since: '2026-12-30T19:00:00Z' }];
  deliver(w, d);
  await settle();
  await settle();

  const dock = $(w, '#action-dock'), termView = $(w, '#term-view'), mainCol = $(w, '#main-col'), ws = $(w, '#workspace');
  const pill = $(w, '#pill-needs'), frame = $(w, '#term-frame');
  assert.equal(w.document.querySelectorAll('#action-dock').length, 1, 'single #action-dock in the page');
  assert.equal(w.document.documentElement.dataset.ctDest, 'terminal');
  assert.equal(ws.hidden, false, '#workspace is shown on Terminal');
  assert.equal(termView.parentElement, ws, '#term-view shares #workspace flex row with #action-dock');
  assert.equal(mainCol.hidden, true, '#main-col is hidden on Terminal');
  assert.equal(termView.hidden, false, '#term-view is shown on Terminal');
  assert.ok(frame, '#term-frame mounted on Terminal');
  assert.equal(dock.hidden, true, 'Needs you does not open by itself on Terminal');
  assert.equal(pill.getAttribute('aria-expanded'), 'false');

  // Click Needs you: panel opens with cards, no ancestor is hidden or display: none, and #term-frame stays mounted.
  pill.click();
  assert.equal(dock.hidden, false, 'first click opens #action-dock');
  assert.equal(pill.getAttribute('aria-expanded'), 'true');
  assert.match(dock.textContent, /Blocked card on Terminal/, 'open dock renders its cards on Terminal');
  for (let el = dock; el && el.nodeType === 1; el = el.parentElement) {
    assert.equal(el.hidden, false, `${el.tagName}#${el.id || ''} ancestor is not hidden`);
    assert.notEqual(w.getComputedStyle(el).display, 'none', `${el.tagName}#${el.id || ''} ancestor is not display: none`);
  }
  assert.equal($(w, '#term-frame'), frame, 'opening dock keeps #term-frame mounted');

  // At 1280px, dock is inline sticky beside #term-view inside #workspace.
  assert.equal(w.getComputedStyle(ws).display, 'flex');
  assert.equal(w.getComputedStyle(ws).flex, '1 1 0%');
  assert.equal(w.getComputedStyle(ws).minHeight, '0px');
  assert.equal(w.getComputedStyle(ws).overflow, 'hidden');
  assert.equal(w.getComputedStyle(termView).minWidth, '0px', '#term-view can shrink beside inline dock');
  assert.equal(w.getComputedStyle(dock).position, 'sticky', 'dock is inline sticky at 1280px');
  assert.equal(w.getComputedStyle(dock).maxHeight, '100%', 'inline dock caps height to #workspace on Terminal');

  // At 1100px and 390px, dock is a fixed overlay over the terminal.
  style.textContent = cssAt(1100);
  assert.equal(w.getComputedStyle(dock).position, 'fixed', 'dock overlays terminal at 1100px');
  style.textContent = cssAt(390);
  assert.equal(w.getComputedStyle(dock).position, 'fixed', 'dock overlays terminal at 390px');
  style.textContent = cssAt(1280);

  // Second click hides it and keeps #term-frame mounted.
  pill.click();
  assert.equal(dock.hidden, true, 'second click hides #action-dock');
  assert.equal(pill.getAttribute('aria-expanded'), 'false');
  assert.equal($(w, '#term-frame'), frame, 'closing dock keeps #term-frame mounted');

  // Key `n` toggles it on Terminal when focus is outside #term-frame, and goTo('needs') opens it.
  key(w, 'n');
  assert.equal(dock.hidden, false, 'key n opens dock on Terminal');
  key(w, 'n');
  assert.equal(dock.hidden, true, 'key n closes dock on Terminal');
  coreOf(w).goTo('needs');
  assert.equal(dock.hidden, false, 'goTo("needs") opens dock on Terminal');

  // Move Terminal -> Live Floor -> Terminal: Live Floor shows content and restored dock; Terminal hides #main-col and folds dock again.
  $(w, '#nav-live').click();
  assert.equal(w.document.documentElement.dataset.ctDest, 'live');
  assert.equal(termView.hidden, true, 'Live Floor hides #term-view');
  assert.equal(mainCol.hidden, false, 'Live Floor shows #main-col');
  assert.equal(ws.hidden, false, 'Live Floor shows #workspace');
  assert.equal(dock.hidden, false, 'Live Floor restores open dock');
  assert.equal($(w, '#term-frame'), frame, 'switching to Live Floor keeps #term-frame mounted');

  $(w, '#nav-terminal').click();
  assert.equal(w.document.documentElement.dataset.ctDest, 'terminal');
  assert.equal(termView.hidden, false, 'returning to Terminal shows #term-view');
  assert.equal(mainCol.hidden, true, 'returning to Terminal hides #main-col');
  assert.equal(ws.hidden, false, 'returning to Terminal keeps #workspace visible');
  assert.equal(dock.hidden, true, 'returning to Terminal does not open dock by itself');
  assert.equal($(w, '#term-frame'), frame, 'returning to Terminal keeps #term-frame mounted');
});

// Bug it catches (#4626 E1, updated for #4620): /?dock=open (Needs you URL) must stay on Live Floor instead of
// auto-opening Terminal, keep #action-dock open, and still fold closed on later manual entry to Terminal.
test('opening /?dock=open stays on Live Floor with Needs you open and folds on later manual entry to Terminal', async () => {
  const w = v2({
    width: 390,
    query: '?dock=open',
    before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "local", enrolled: true, unlocked: true, sessions: [{ id: "ct-1" }] }) };',
  });
  const style = w.document.createElement('style');
  style.textContent = cssAt(390);
  w.document.head.append(style);
  deliver(w, full());
  await settle();
  await settle();

  const dock = $(w, '#action-dock'), termView = $(w, '#term-view'), mainCol = $(w, '#main-col'), ws = $(w, '#workspace');
  const pill = $(w, '#pill-needs');
  assert.equal(w.document.documentElement.dataset.ctDest, 'live');
  assert.equal(ws.hidden, false);
  assert.equal(termView.hidden, true);
  assert.equal(mainCol.hidden, false);
  assert.equal(dock.hidden, false, '/?dock=open keeps #action-dock open on Live Floor');
  assert.equal(pill.getAttribute('aria-expanded'), 'true');
  for (let el = dock; el && el.nodeType === 1; el = el.parentElement) {
    assert.equal(el.hidden, false, `${el.tagName}#${el.id || ''} ancestor is not hidden`);
    assert.notEqual(w.getComputedStyle(el).display, 'none', `${el.tagName}#${el.id || ''} ancestor is not display: none`);
  }

  // Closing the dock, leaving Live Floor, and manually entering Terminal folds it closed.
  $(w, '#dock-close-btn').click();
  assert.equal(dock.hidden, true);
  $(w, '#nav-terminal').click();
  assert.equal(w.document.documentElement.dataset.ctDest, 'terminal');
  assert.equal(dock.hidden, true, 'manual entry to Terminal folds #action-dock closed');
  assert.equal(pill.getAttribute('aria-expanded'), 'false');
});
