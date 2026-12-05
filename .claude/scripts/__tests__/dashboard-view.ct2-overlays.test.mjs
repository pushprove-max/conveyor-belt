// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's overlays (issue 2776: parts/ct-overlays.js, the overlay slot of parts/ct-shell.js, index.html and
// ct-shell.css) on its page, in jsdom: one overlay at a time, a modal's and a drawer's hold on the focus and the keys,
// the command palette, the Keys modal, the t and d keys, the toasts, the phone's Menu and the Needs you pill in Scope;
// then Needs you that cannot be hidden, and the words a tap opens in #tip in place of hover text (UX22, UX24).
// The palette's entries and the Needs you count's rule are checked with no page in dashboard-logic.ct2-shell.test.mjs.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { read, deliver, next, refresh, pending, iso, tick, full, cases, saved, later, T0, STORE, trackOf, openEvery, tile, clone } from './dashboard-view.helpers.mjs';
import { v2, live, $, key, two, shown as inView } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const current = (w) => Array.from(w.document.querySelectorAll('#top-nav [aria-current="page"]'), (b) => b.dataset.nav);
const query = (w) => new URL(w.location.href).searchParams;
// What a modal or a drawer makes inert, as the mockup does (M5057-5061): [workspace, KPI strip, view ribbon].
const inert = (w) => ['workspace', 'kpi-strip', 'subribbon'].map((id) => $(w, `#${id}`).hasAttribute('inert'));
const focused = (w) => w.document.activeElement;
const tab = (w, shiftKey = false) => key(w, 'Tab', focused(w), { shiftKey });
// The page on Overview (boot() reads o.query only with no o.tab), with data.
function page(o = {}, data = full()) {
  const w = v2(o.query ? o : { tab: 'overview', ...o });
  deliver(w, data);
  return w;
}

// Bugs it catches: a modal that lets Tab leave it, a page behind it that still takes the focus, a key (3, n) that moves
// the page behind it, Esc that leaves the focus on the page's body, and a drawer opened over a modal that stacks the
// two (the slot holds one) or gives the focus back to the modal's Close, which it hid.
test('v2 page: the Keys modal and a drawer trap Tab, make the page behind inert, stop the keys, and Esc gives the focus back', () => {
  const w = page();
  $(w, '#btn-keys').focus();
  $(w, '#btn-keys').click();
  const keys = $(w, '#keys'), bg = $(w, '#overlay-bg');
  assert.deepEqual([keys.hidden, bg.hidden, bg.classList.contains('center'), focused(w)], [false, false, true, $(w, '#keys-close')]);
  assert.deepEqual(inert(w), [true, true, true]);
  assert.match(keys.textContent, /1 – 8.*n.*\/.*⌘K \/ Ctrl\+K.*t \/ d.*\?.*Esc/s, 'the keys of the issue: 1–8, n, /, ⌘K, t, d, ?, Esc');
  tab(w);
  assert.equal(focused(w), $(w, '#keys-close'), 'Tab stays on the one control');
  for (const k of ['3', 'n', 't']) key(w, k, focused(w));
  assert.deepEqual([current(w), w.DASH_APP.tab, saved(w)], [['live'], 'overview', null], 'no key moves the page or changes the theme (nothing saved)');
  // A drawer (a later card's) takes the slot: the Keys modal closes, and Esc gives the focus to the Keys button.
  const drawer = w.document.createElement('div');
  drawer.className = 'drawer'; drawer.setAttribute('role', 'dialog'); drawer.hidden = true;
  drawer.innerHTML = '<button type="button" id="d1">One</button><input id="d2"><button type="button" id="d3">Three</button>';
  w.CT_OVERLAYS.dialog(drawer, 'drawer');
  assert.deepEqual([keys.hidden, drawer.hidden, drawer.parentElement, bg.classList.contains('center'), focused(w).id], [true, false, bg, false, 'd1']);
  tab(w, true);
  assert.equal(focused(w).id, 'd3', 'Shift+Tab from the first goes to the last');
  tab(w);
  assert.equal(focused(w).id, 'd1', 'Tab from the last goes to the first');
  key(w, 'Escape', focused(w));
  assert.deepEqual([drawer.hidden, bg.hidden, inert(w), focused(w)], [true, true, [false, false, false], $(w, '#btn-keys')]);
  key(w, '3');
  assert.deepEqual(current(w), ['belt3d'], 'the keys work again');
});

// Bugs it catches: two popovers open at once, a modal opened over a popover, an anchored popover that traps the focus
// or stops the keys (the mockup's do neither: M5129-5141), and Esc that leaves the focus in the closed popover.
test('v2 page: one overlay at a time; an anchored popover leaves the page and the keys alone, and Esc gives the focus back', () => {
  const w = page({}, two());
  $(w, '#pill-scope').click();
  assert.deepEqual([$(w, '#scope-pop').hidden, $(w, '#pill-scope').getAttribute('aria-expanded'), inert(w)], [false, 'true', [false, false, false]]);
  assert.ok($(w, '#scope-pop').contains(focused(w)), 'the focus goes in');
  $(w, '#pill-pulse').click();
  assert.deepEqual([$(w, '#scope-pop').hidden, $(w, '#pill-scope').getAttribute('aria-expanded'), $(w, '#pulse-pop').hidden], [true, 'false', false]);
  $(w, '#customize-open').click();
  assert.deepEqual([$(w, '#pulse-pop').hidden, $(w, '#customize').hidden, $(w, '#customize-open').getAttribute('aria-expanded')], [true, false, 'true']);
  key(w, 'k', focused(w), { ctrlKey: true });
  assert.deepEqual([$(w, '#customize').hidden, $(w, '#customize-open').getAttribute('aria-expanded'), $(w, '#cmdk').hidden], [true, 'false', false], 'Ctrl+K closes Preferences');
  key(w, 'Escape', focused(w));
  $(w, '#pill-scope').click();
  key(w, '2', focused(w));
  assert.deepEqual([current(w), $(w, '#scope-pop').hidden], [['queue'], false], 'a key goes on with a popover open');
  key(w, 'Escape', focused(w));
  assert.deepEqual([$(w, '#scope-pop').hidden, focused(w)], [true, $(w, '#pill-scope')]);
  $(w, '#pill-scope').click();
  $(w, '#grid').click();
  assert.equal($(w, '#scope-pop').hidden, true, 'a click outside closes it');
  // Bug: a modal opened by a strip button while a popover showed gave Esc's focus to that popover's button.
  $(w, '#pill-pulse').click();
  $(w, '#btn-keys').click();
  assert.deepEqual([$(w, '#pulse-pop').hidden, $(w, '#keys').hidden], [true, false]);
  key(w, 'Escape', focused(w));
  assert.equal(focused(w), $(w, '#btn-keys'), 'Esc gives the focus to Keys, which opened the modal, not to Machine Pulse');
});

// Bug it catches: Esc that closes an overlay and also reaches the page's own Esc handlers (Rules drops the lane kind
// it holds, the 3D View leaves its full window: each listens on the document as the key bubbles).
test('v2 page: Esc that closes an overlay does not reach the page behind it', () => {
  const w = page();
  let seen = 0;
  w.document.addEventListener('keydown', (e) => { if (e.key === 'Escape') seen += 1; });
  key(w, 'Escape');
  assert.equal(seen, 1, 'with no overlay, the page has Esc');
  for (const open of [() => $(w, '#btn-cmdk').click(), () => $(w, '#pill-pulse').click()]) {
    open();
    key(w, 'Escape', focused(w));
  }
  assert.deepEqual([seen, $(w, '#cmdk').hidden, $(w, '#pulse-pop').hidden], [1, true, true], 'the palette and a popover each took their Esc');
});

// Bugs it catches: a palette that does not open on ⌘K or its button, whose ↑ ↓ ↵ do not move and open, that leaves out
// a view the issue names (Commit Patterns, Diff Scan, Rules › All projects, Rules › Lanes), that takes a key typed in
// its field as a shortcut, or that keeps the focus in the closed palette.
test('v2 page: ⌘K opens the palette, typing finds a view, ↑ ↓ ↵ move and open it, and the focus goes back', () => {
  const w = page();
  $(w, '#btn-cmdk').focus();
  key(w, 'k', focused(w), { metaKey: true });
  const input = $(w, '#cmdk-in'), list = $(w, '#cmdk-list');
  assert.deepEqual([$(w, '#cmdk').hidden, focused(w), inert(w)], [false, input, [true, true, true]]);
  assert.equal(list.querySelectorAll('.cmdk-item').length, 16, 'the first 16');
  const type = (q) => { input.value = q; input.dispatchEvent(new w.Event('input')); };
  const labels = () => Array.from(list.querySelectorAll('.cmdk-item > span:first-child'), (s) => s.textContent);
  const active = () => list.querySelector('.cmdk-active > span').textContent;
  type('3');
  key(w, '3', input);
  assert.deepEqual(current(w), ['live'], 'a key typed in the field is not a shortcut');
  type('patterns');
  assert.deepEqual(labels(), ['Tests › Commit Patterns']);
  type('rules ›');
  assert.deepEqual(labels(), ['Rules › All projects', 'Rules › Rules (7 groups)', 'Rules › Lanes', 'Rules › Presets', 'Rules › Setup Wizard', 'Rules › Model Prices']);
  assert.equal($(w, '#cmdk-count').textContent, '6 matches');
  key(w, 'ArrowUp', input);
  assert.equal(active(), 'Rules › Model Prices', '↑ from the first goes round to the last');
  key(w, 'ArrowDown', input);
  key(w, 'ArrowDown', input);
  assert.equal(active(), 'Rules › Rules (7 groups)');
  type('nothing like it');
  assert.deepEqual([labels(), list.textContent, $(w, '#cmdk-count').textContent], [[], 'No view, card, rule group or action matches.', '0 matches']);
  key(w, 'Enter', input);
  assert.equal($(w, '#cmdk').hidden, false, '↵ with no match does nothing');
  type('diff scan');
  key(w, 'Enter', input);
  assert.deepEqual([current(w), query(w).get('view'), $(w, '#cmdk').hidden, focused(w)], [['tests'], 'diffscan', true, $(w, '#btn-cmdk')]);
  // Bug: a palette that found only its fixed entries, so a card on the belt (#63) and a Rules group gave no match.
  $(w, '#btn-cmdk').click();
  type('#63');
  assert.deepEqual([labels(), list.querySelector('.chip').textContent], [['#63 Rebuild the dashboard'], 'On the belt · sample']);
  key(w, 'Enter', input);
  assert.deepEqual([current(w), query(w).get('view')], [['live'], 'active'], 'a card opens Live Floor › On the Belt');
  const shows = (rule) => !$(w, `#panel-rules .rules-row[data-rule="${rule}"]`).closest('.rules-set').hidden;
  $(w, '#btn-cmdk').click();
  type('rule group: testing');
  list.querySelector('[data-cmd="0"]').click();
  assert.deepEqual([current(w), query(w).get('view'), shows('lint'), shows('lanes')], [['rules'], 'rules', true, false], 'Rules at Testing & checks');
  // Bugs: ↵ that opens the first match, not the one ↓ marked; Rules › Lanes that opens Rules at the group picked last,
  // with the Lanes row hidden.
  $(w, '#btn-cmdk').click();
  type('rules ›');
  key(w, 'ArrowDown', input);
  key(w, 'ArrowDown', input);
  key(w, 'Enter', input);
  assert.deepEqual([current(w), query(w).get('view'), shows('lanes'), shows('lint')], [['rules'], 'lanes', true, false], 'Rules › Lanes shows the Lanes row alone');
});

// Bug it catches: the palette offering a card of a project Scope leaves out.
test('v2 page: the palette offers the cards on the belt of the project Scope shows', () => {
  const w = page({ query: '?tab=overview&project=sample' }, two());
  $(w, '#btn-cmdk').click();
  const input = $(w, '#cmdk-in');
  input.value = 'on the belt ·';
  input.dispatchEvent(new w.Event('input'));
  assert.deepEqual(Array.from($(w, '#cmdk-list').querySelectorAll('.cmdk-item > span:first-child'), (s) => s.textContent), ['#63 Rebuild the dashboard'], 'widgetshop\'s #5 is left out');
});

// Bugs it catches: a card of issue 0 (a main-red fix) offered as "#0 <title>" in place of the Board's label of it (its
// snapshot name, app-text.js issueLabel), and a title drawn as plain text, its `⌘K` with its backticks in place of a
// code span (app-text.js fill).
test('v2 page: the palette labels a card as the Board does and draws its title with the shared text part', () => {
  const d = full();
  d.panels.belt.data.cards.push({ repo: 'sample', card: 'c9-0', issue: 0, name: 'Main is red (abc1234)', title: 'Fix the red main', step: 'build' },
    { repo: 'sample', card: 'c9-2776', issue: 2776, title: 'Overlay manager and `⌘K` palette', step: 'build' });
  const w = page({}, d);
  $(w, '#btn-cmdk').click();
  const input = $(w, '#cmdk-in'), items = () => Array.from($(w, '#cmdk-list').querySelectorAll('.cmdk-item > span:first-child'));
  input.value = 'red main';
  input.dispatchEvent(new w.Event('input'));
  assert.deepEqual(items().map((s) => s.textContent), ['Main is red (abc1234) Fix the red main'], 'named by its snapshot name, not #0');
  input.value = '#2776';
  input.dispatchEvent(new w.Event('input'));
  const [title] = items(), code = title.querySelector('code');
  assert.deepEqual([title.textContent.includes('`'), code && code.textContent], [false, '⌘K'], `the title is drawn with a code span: ${title.innerHTML}`);
  // The words the palette shows for it find it again, across the code span.
  input.value = title.textContent;
  input.dispatchEvent(new w.Event('input'));
  assert.deepEqual(items().map((s) => s.textContent), [title.textContent], `query "${title.textContent}"`);
});

// Bugs it catches: t and d that change nothing, or change it without saving it as Preferences does; no toast, or one
// that stays; an Undo toast that goes before its time (M4809-4824: 4.2 s, 7 s with Undo), or whose Undo does nothing.
test('v2 page: t and d change the theme and the density as Preferences does, with a toast; a toast with Undo stays 7 s', () => {
  const w = page();
  w.timeouts.length = 0;
  key(w, 't');
  key(w, 'd');
  assert.deepEqual([saved(w).theme, saved(w).density], ['dark', 'compact'], 'System goes to Dark; Comfortable to Compact');
  assert.equal($(w, '#customize-body input[name="choice-theme"]:checked').value, 'dark', 'Preferences shows it');
  const stack = $(w, '#toast-stack');
  assert.deepEqual(Array.from(stack.children, (t) => t.textContent), ['Theme: Dark', 'Density: Compact'], 'stacked, the newest last');
  assert.deepEqual(w.timeouts.filter((t) => t.ms === 4200).length, 2);
  key(w, 't');
  assert.equal(saved(w).theme, 'light');
  let undone = 0;
  const t = w.CT_OVERLAYS.toast('Held #12', 'ok', () => { undone += 1; });
  assert.equal(w.timeouts.at(-1).ms, 7000);
  t.querySelector('button').click();
  assert.deepEqual([undone, t.isConnected], [1, false]);
  later(w);
  assert.equal(stack.childElementCount, 0, 'each toast goes at its time');
});

// Bugs it catches: Menu with no Restart during a feed fault, or one that closes Menu on its first click so the second
// is out of reach; Menu's Command Palette, Preferences and Keys not opening, or Esc giving the focus to a button the
// phone hides (Preferences') in place of Menu.
test('v2 page: on a phone Menu holds the utilities, with a two-click Restart during a feed fault that keeps Menu open', () => {
  // Stale: the newest data is an hour old, which is a feed fault (#restart shown: app-feed.js status()).
  const w = page({ width: 700 }, full(T0 - 3600000));
  assert.equal($(w, '#restart').hidden, false, 'the fault');
  $(w, '#btn-mobile-menu').click();
  const menu = $(w, '#menu-pop');
  assert.deepEqual(Array.from(menu.querySelectorAll('.pop-row'), (b) => b.textContent),
    ['Command Palette⌘K', 'Account and security', 'Restart feed', 'Preferences', 'Keyboard Shortcuts', 'User Guide']);
  const r = menu.querySelector('[data-act="menu-restart"]'), was = w.posts.length;
  r.click();
  assert.deepEqual([w.posts.length, menu.hidden], [was, false], 'one click restarts nothing, and Menu stays open');
  r.click();
  assert.equal(w.posts.at(-1).url, 'restart', 'the second click restarts the feed');
  Array.from(menu.querySelectorAll('.pop-row')).find((b) => b.textContent === 'Preferences').click();
  assert.deepEqual([menu.hidden, $(w, '#customize').hidden], [true, false]);
  key(w, 'Escape', focused(w));
  assert.deepEqual([$(w, '#customize').hidden, focused(w)], [true, $(w, '#btn-mobile-menu')]);
  $(w, '#btn-mobile-menu').click();
  Array.from(menu.querySelectorAll('.pop-row')).find((b) => b.textContent === 'Keyboard Shortcuts').click();
  assert.deepEqual([menu.hidden, $(w, '#keys').hidden], [true, false]);
  key(w, 'Escape', focused(w));
  assert.equal(focused(w), $(w, '#btn-mobile-menu'));
  $(w, '#btn-mobile-menu').click();
  menu.querySelector('.pop-row').click();
  assert.deepEqual([$(w, '#cmdk').hidden, focused(w)], [false, $(w, '#cmdk-in')]);
  // The collapse at 1100px (a tablet and a phone: issue 2949) is a stylesheet rule and jsdom lays nothing out: the rule
  // and the controls it hides are what can be checked. Each utility of the strip is one Menu holds.
  const css = read('ct-shell.css'), narrow = css.slice(css.indexOf('@media (max-width: 1100px)'), css.indexOf('@media (max-width: 700px)'));
  assert.match(narrow, /\.top-right \.util-collapse \{ display: none; \}[\s\S]*#btn-mobile-menu \{ display: inline-flex; \}/);
  assert.deepEqual(Array.from(w.document.querySelectorAll('.top-right .util-collapse'), (b) => b.id), ['btn-cmdk', 'btn-account', 'customize-open', 'btn-keys', 'btn-guide']);
});

// Bugs it catches: an open Menu that keeps the Restart feed it was drawn with, so a feed fault that starts while it is
// open (Live, then Feed stopped) shows no Restart until Menu is opened again, and one that clears leaves a stale Restart.
test('v2 page: an open Menu shows Restart feed when the feed goes from Live to Feed stopped, and drops it when it is Live again', () => {
  const w = live({ tab: 'overview', width: 700 }, full());
  const word = () => $(w, '#status').textContent;
  // The collector's heartbeat (alive.js), read at each 15 s refresh: a new at is a beat.
  const beat = (at) => { refresh(w); w.DASH_ALIVE = { at: iso(at), view: 'v1', snapshotAgeSec: 5, cycleStartedAt: iso(at), lastCycleSec: 3 }; pending(w, 'alive.js').dispatchEvent(new w.Event('load')); };
  beat(T0);
  tick(w, 1000);
  const menu = $(w, '#menu-pop'), shown = () => Array.from(menu.querySelectorAll('.pop-row')).filter((b) => !b.hidden).map((b) => b.textContent);
  $(w, '#btn-mobile-menu').click();
  assert.deepEqual([word(), $(w, '#restart').hidden, shown().includes('Restart feed')], ['Live', true, false], 'Live: no Restart');
  // No new heartbeat for over 45 s (app.js ALIVE_MS): the mark says Feed stopped at the next 1 s tick.
  tick(w, 46000);
  assert.deepEqual([word(), menu.hidden, shown().includes('Restart feed')], ['Feed stopped', false, true], 'Feed stopped with Menu open: Restart shows');
  beat(w.clock);
  tick(w, 1000);
  assert.deepEqual([word(), menu.hidden, shown().includes('Restart feed')], ['Live', false, false], 'Live again with Menu open: Restart goes');
});

// Bug it catches: Preferences opened from Menu on a phone and closed by its Close button giving the focus to its own
// strip button, which the phone hides (ct-shell.css), in place of Menu, as Esc does.
test('v2 page: on a phone Preferences\' Close gives the focus back to Menu', () => {
  const w = page({ width: 700 });
  $(w, '#btn-mobile-menu').click();
  Array.from($(w, '#menu-pop').querySelectorAll('.pop-row')).find((b) => b.textContent === 'Preferences').click();
  assert.equal($(w, '#customize').hidden, false);
  $(w, '#customize-close').click();
  assert.deepEqual([$(w, '#customize').hidden, focused(w).id], [true, 'btn-mobile-menu'], 'clicked #customize-close after Menu › Preferences');
});

// Bugs it catches: the phone's row leaves the project picker out (ct-shell.css), so with no Show in Menu a phone
// cannot change the project; a Show row that opens nothing; and Menu's button that still says Menu is open (its
// aria-expanded) while the picker shows, or Esc that leaves the focus in the closed picker.
test('v2 page: on a phone with two projects Menu\'s first group is Project, whose Show names the project and opens the picker', () => {
  const w = page({ width: 700, query: '?tab=overview&project=sample' }, two()), menuBtn = $(w, '#btn-mobile-menu');
  menuBtn.click();
  const menu = $(w, '#menu-pop'), first = menu.querySelector('.sheet-body').children;
  assert.deepEqual(Array.from(first).slice(0, 3).map((el) => [el.tagName, el.textContent]), [['H3', 'Project'], ['BUTTON', 'Showsample'], ['H3', 'Board']]);
  first[1].click();
  assert.deepEqual([menu.hidden, $(w, '#scope-pop').hidden], [true, false], 'Show closes Menu and opens the picker');
  assert.deepEqual([menuBtn.getAttribute('aria-expanded'), $(w, '#pill-scope').getAttribute('aria-expanded')], ['false', 'true'], 'the picker\'s own button says it is open');
  assert.ok($(w, '#scope-pop [data-act="scope"][data-project="widgetshop"]'), 'the picker lists the projects');
  key(w, 'Escape', focused(w));
  assert.deepEqual([$(w, '#scope-pop').hidden, focused(w)], [true, menuBtn], 'Esc gives the focus back to Menu');
});

// Bug it catches: a Show row with one project, which has no picker to open.
test('v2 page: on a phone with one project Menu has no Project group', () => {
  const w = page({ width: 700 });
  $(w, '#btn-mobile-menu').click();
  assert.deepEqual([...$(w, '#menu-pop').querySelectorAll('h3, .menu-project')], [], 'one project: no Project group');
});

// Bug it catches: on a tablet, where the stylesheet hides Menu's Project group (the picker is in the row), Menu's
// focus going to its hidden Show, so the keyboard user's focus is lost, in place of Command Palette.
test('v2 page: on a tablet with two projects Menu has no Project group and its focus goes to Command Palette', () => {
  const w = page({ width: 820 }, two());
  $(w, '#btn-mobile-menu').click();
  assert.deepEqual([[...$(w, '#menu-pop').querySelectorAll('.menu-project')].length, focused(w).textContent], [0, 'Command Palette⌘K']);
});

// Bug it catches: a phone's row that shows a green Needs you 0, which takes the room of the destinations, or that hides
// Needs you while a card needs you. The phone rule hides the pill's mark for 0 (the class zero); jsdom lays nothing
// out, so the rule is read from the stylesheet and the mark from the page.
test('v2 page: Needs you carries the mark the phone hides at 0, and loses it when a card needs you', () => {
  const css = read('ct-shell.css'), phone = css.slice(css.indexOf('@media (max-width: 700px)'));
  assert.match(phone, /#pill-scope, \.needs-pill\.zero \{ display: none; \}/);
  const d = full(), none = clone(d);
  Object.assign(none.panels.needs.data.cards, { waiting: [], blocked: [], opened: [], asks: [] });
  const w = page({ width: 700 }, none), pill = $(w, '#pill-needs');
  assert.deepEqual([pill.getAttribute('aria-label'), pill.classList.contains('zero')], ['Needs you: 0', true], 'at 0: the mark');
  next(w, d);
  assert.match(pill.getAttribute('aria-label'), /^Needs you: [1-9]\d*$/, 'above 0: a count read, not "not read"');
  assert.equal(pill.classList.contains('zero'), false, 'above 0: no mark');
});

// Bug it catches: the Needs you pill counting a card of a project Scope leaves out (the mockup's needsCount(): M5149).
test('v2 page: the Needs you pill counts the cards of the project Scope shows, and every project\'s with none', () => {
  const d = two();
  d.panels.needs.data.cards.blocked.push({ repo: 'widgetshop', card: 'c9-5', issue: 5, title: 'Plugin thing', reason: 'tests failed twice', since: '2026-11-09T16:00:00Z' });
  const pill = (q) => $(page({ query: q }, d), '#pill-needs').getAttribute('aria-label');
  assert.deepEqual([pill('?tab=overview'), pill('?tab=overview&project=sample'), pill('?tab=overview&project=widgetshop')],
    ['Needs you: 3', 'Needs you: 2', 'Needs you: 1']);
});

// The Board audit's UX22 and UX24: Needs you cannot be hidden; and what was said only on hover (a step pill, a fix's reason, a line cut to fit, a cost figure's mark, the loop's
// controls) is open to a phone, which shows no hover text: a tap opens it in #tip (parts/app-tabs.js).
const tipEl = (w) => w.document.getElementById('tip');
const tipText = (w) => (tipEl(w) && !tipEl(w).hidden ? tipEl(w).textContent : null);

// Bug (UX22): Needs you had a hide control like every other panel, so a browser could hide what stops the loop for
// the owner, and a layout kept with it hidden kept it hidden. On v2 it is in the Action Dock. v2's Preferences hides
// the panel boxes and Restore default layout (ct-shell.css), so their checks went with the old Board.
test('v2 page: Needs you cannot be hidden: no hide control, and a kept layout that hid it shows it', () => {
  const kept = page({ store: { [STORE]: JSON.stringify({ tabs: { overview: { hidden: ['needs', 'health'] } } }) } });
  assert.equal($(kept, '#panel-needs .tool.hide'), null, 'Needs you has no hide control');
  assert.equal($(kept, '#panel-needs').hidden, false, 'a layout kept with Needs you hidden shows it');
  assert.equal($(kept, '#action-dock').hidden, false, 'in the Action Dock');
});

// Bug (UX24): a step pill's state and time (the time is not drawn at phone width), a fix's reason and a cut push
// failure were only in hover text, which a phone never shows. A tap now opens the words under the item; a second tap,
// a tap elsewhere or Escape closes them. On v2 the cut "now:" line opens Live Activity with the whole action instead
// (dashboard-view.ct2-belt-5.test.mjs).
test('v2 page: a step pill, a fix label and a push failure open their full words on a tap, and close again', () => {
  const w = v2({ query: '?tab=overview&view=active' });
  const data = full();
  const card = data.panels.belt.data.cards[0];
  card.track.reason = 'exit 1 (124 is the timeout, so the push hook ran past its limit)';
  const WHY = "main moved since the card's change was made, and the change no longer applied to it";
  data.panels.landed.data.cards[0].track = trackOf('++++++', '', { at: null, since: null, records: [{ name: 'building', state: 'done', sec: 600 },
    { name: 'fix 1', state: 'done', sec: 200, reason: WHY }, { name: 'tests passed', state: 'done', sec: 60 }] });
  deliver(w, data);
  const row = inView(w, 'belt').querySelector('li[data-key="sample:c3-63"]');
  const pill = row.querySelector('.track6 .step6[data-state="now"]');
  assert.equal(tipText(w), null, 'nothing is open before a tap');
  pill.click();
  assert.equal(tipText(w), pill.getAttribute('aria-label'), 'a tap on a step pill opens its words');
  assert.equal(tipText(w), 'Review 2 of 3: in progress');
  assert.equal(pill.getAttribute('aria-describedby'), 'tip');
  pill.click();
  assert.equal(tipText(w), null, 'a second tap closes them');
  const failed = row.querySelector('.track-now .failed');
  failed.click();
  assert.equal(tipText(w), `Push failed: ${card.track.reason}`, 'a cut push failure opens in full');
  w.document.body.click();
  assert.equal(tipText(w), null, 'a tap elsewhere closes it');
  assert.equal(failed.hasAttribute('aria-describedby'), false);
  failed.click();
  key(w, 'Escape');
  assert.equal(tipText(w), null, 'Escape closes it');
  const fix = Array.from(openEvery(w, inView(w, 'landed').querySelector('details.track-detail')).querySelectorAll('.timeline .tl-label')).find((l) => /^Fix 1/.test(l.textContent));
  fix.click();
  assert.equal(tipText(w), WHY, 'a fix label opens its reason');
  // The line drawn again (a new push failure came in) takes the item it was opened from away: the words close.
  const d2 = clone(data);
  d2.panels.belt.data.cards[0].track.reason = 'exit 1 (the remote refused the push)';
  inView(w, 'belt').querySelector('li[data-key="sample:c3-63"] .track-now .failed').click();
  assert.equal(tipText(w), `Push failed: ${card.track.reason}`, 'open before the new failure comes in');
  next(w, d2);
  tick(w, 1000);
  assert.equal(tipText(w), null, 'words of an item drawn again are closed, not left showing old text');
});

// Bug (review of UX24): a step pill is kept in its place and only its words change, so a pill opened while Review was
// in progress went on saying "in progress" after Review was done; tick() closes only items taken out of the page.
test('v2 page: an open step pill kept in its place shows its new words when its step changes', () => {
  const w = v2({ query: '?tab=overview&view=active' });
  const data = full();
  deliver(w, data);
  const pill = () => inView(w, 'belt').querySelector('li[data-key="sample:c3-63"] .track6 .step6:nth-child(2)');
  const before = pill();
  before.click();
  assert.equal(tipText(w), 'Review 2 of 3: in progress');
  const d2 = clone(data), t = d2.panels.belt.data.cards[0].track;
  t.steps[1].state = 'done'; t.steps[1].sec = 90; t.steps[3].state = 'now'; t.at = 3;
  next(w, d2);
  assert.equal(pill(), before, 'the same pill, kept in its place');
  assert.notEqual(pill().getAttribute('aria-label'), 'Review 2 of 3: in progress');
  assert.equal(tipText(w), pill().getAttribute('aria-label'), 'its open words are its new ones');
  tick(w, 1000);
  assert.equal(tipText(w), pill().getAttribute('aria-label'), 'and stay open');
});

// v2's page on Rules (Rules' own view), with the cost part leaving out 2 unpriced steps.
function unpriced() {
  const w = v2({ tab: 'rules' });
  const data = full();
  Object.assign(data.panels.cost.data.cards, { unpricedSteps: 2, todayLeftOut: 2 });
  deliver(w, data);
  return { w, data };
}

// Bug (review of UX24): a head tile's mark is kept and hidden when its figure no longer leaves anything out; its open
// words stayed showing what was left out before.
test('v2 page: an open KPI tile mark closes when its figure no longer leaves anything out, and shows new words when they change', () => {
  const { w, data } = unpriced();
  const mark = tile(w, 'today').querySelector('.stat-mark');
  mark.click();
  assert.equal(tipText(w), '2 steps have no price');
  const d2 = clone(data);
  Object.assign(d2.panels.cost.data.cards, { unpricedSteps: 3, todayLeftOut: 3 });
  next(w, d2);
  assert.equal(tile(w, 'today').querySelector('.stat-mark'), mark, 'the same mark, kept in its place');
  assert.equal(tipText(w), '3 steps have no price', 'its open words are its new ones');
  const d3 = clone(data);
  Object.assign(d3.panels.cost.data.cards, { unpricedSteps: 0, todayLeftOut: 0 });
  next(w, d3);
  assert.equal(mark.hidden, true);
  assert.equal(tipText(w), null, 'a mark with nothing to say closes its words');
  assert.equal(mark.hasAttribute('data-tip'), false, 'and a tap on the hidden mark has nothing to open');
});

// Bug (UX24): a cost figure that leaves out steps with no price said so only on hover over its mark; and the mark sits
// in a link, so a tap went to the Cost panel's tab and never showed the words.
test('v2 page: a KPI tile\'s mark opens its words on a tap and does not follow the tile\'s link; the rest of the tile still does', () => {
  const { w } = unpriced();
  const today = tile(w, 'today'), mark = today.querySelector('.stat-mark');
  assert.equal(mark.hidden, false);
  mark.click();
  assert.equal(tipText(w), '2 steps have no price', 'the mark opens what the figure leaves out');
  assert.equal(w.DASH_APP.tab, 'rules', 'and the tab did not change');
  today.querySelector('.stat-label').click();
  assert.equal(tipText(w), null);
  // Issue 408: the tile's first tap says its gap under the figure; the next opens its panel.
  assert.equal(today.querySelector('.stat-gap').textContent, '2 steps have no price');
  today.querySelector('.stat-label').click();
  assert.equal(w.DASH_APP.tab, 'overview', 'the tile itself still opens its panel');
});

// Bug (UX24): what Pause after current and Stop now do, and what pausing the machine does, was only in hover text. It
// is printed under the controls, at each width since issue 1883.
test('v2 page: the loop\'s controls print what they do under them', () => {
  const w = page();
  const note = inView(w, 'board-loop').querySelector('.board-bar .phone-note');
  assert.equal(note.textContent, 'Pause after current: the cards in progress finish, and Conveyor picks nothing new. Stop now: the cards in progress end and go back to the queue.');
  assert.match($(w, '#machine-head .phone-note').textContent, /^No project starts a new card; cards running finish/);
});

// Bug (#15): stopped, the note said "Start: Conveyor picks again", a button the bar does not have (it is "Resume
// <repo>"), and explained Stop now, which is disabled while stopped.
test('v2 page: the stopped loop\'s phone note names Resume and says nothing of the disabled Stop now', () => {
  const data = full();
  Object.assign(data.panels.board.data, { state: 'stopped', control: { ...data.panels.board.data.control, mode: 'stop' } });
  const w = page({}, data);
  assert.equal(inView(w, 'board-loop').querySelector('.board-bar .phone-note').textContent, 'Resume sample: Conveyor picks again.');
});

// Bug (#15): a lane not landing named fast-lane.sh, a script the plugin does not ship; the command is conveyor.sh lane
// fast land (docs/lanes.md).
test('v2 page: a lane that is not landing names the command that lands it', () => {
  const data = full();
  data.panels.lanes.data.records[0].fast.landing = { state: 'none' };
  const w = page({}, data);
  assert.match(inView(w, 'lanes').querySelector('li[data-lane="Fast lane"]').textContent, /Not landing\s*conveyor\.sh lane fast land starts it/);
});
