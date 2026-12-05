// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's page (index.html) as a whole: nothing a source wrote becomes markup, a refresh redraws only what
// changed, one look, the status mark and the live feed. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { readFileSync } from 'node:fs';
import { read, css, LIST, T0, iso, clone, RULES_IDS, BELT3D_IDS, TAB, OVERVIEW, OVERVIEW_IDS, $, panel, expand, state, pending, deliver, refresh, next, tick, later, seen, act, rulesP, P, full, SAYS, cases, settle, cssBlock, cssRule, cssVars, contrast } from './dashboard-view.helpers.mjs';
import { v2, shown, V2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// The page's read of alive.js answered as the Board's heartbeat writes it, with the live feed's stream-alive.json
// heard at `at` (ms). Defined in this file, not in the helpers: the bug check puts only the card's test files on main's
// code, where a new helper is missing.
const heard = (w, at) => {
  w.DASH_ALIVE = { at: iso(w.clock), view: null, snapshotAgeSec: 5, cycleStartedAt: null, lastCycleSec: null, stream: { heardAt: iso(at), host: 'buildhost' } };
  pending(w, 'alive.js').dispatchEvent(new w.Event('load'));
};
// A case loads only the panels it reads (`list`): a tab's panels are on the page only while that tab is open, and
// each panel file a worker loads is code it compiles again, so loading every panel is most of the file's time.

// ---- nothing a source wrote becomes markup, and only a GitHub issue address becomes a link ----
test('v2 page: source text is shown as text, never as markup', () => {
  const w = v2({ list: OVERVIEW });
  const evil = '<img src=x onerror=alert(1)><b>bold</b>';
  const data = full();
  data.panels.belt.data.cards[0].title = evil;
  data.panels.needs.data.decisions[0].question = evil;
  data.panels.needs.data.cards.blocked[0].reason = evil;
  data.panels.landed.data.cards[0].title = evil;
  data.panels.lanes.data.records[0].research.run.topic = evil;
  data.panels.health.data.host.error = evil;
  data.panels.cost.data.cards.perCard[0].title = evil;
  data.panels.cost = { error: evil, data: null };
  data.panels.board.data.queue[0].title = evil;
  data.panels.board.data.waiting[0].sentence = evil;
  data.panels.board.data.blocked[0].reason = evil;
  data.panels.board.data.open = { count: 1, split: { queued: 0, you: 0, labelOrRule: 1, belt: 0 }, held: [{ issue: 99, title: evil, priority: 'P2', labels: [evil], reasons: [{ kind: 'label', label: evil }] }] };
  deliver(w, data);
  // A count tile's number is the Board's own b.fact-n (parts/app-facts.js), not markup from source text.
  assert.equal(w.document.querySelectorAll('img, b:not(.fact-n)').length, 0, 'no element came from source text');
  assert.ok(panel(w, 'belt').textContent.includes(evil), 'the text itself is shown');
  const c = v2({ list: ['board'] });
  deliver(c, data);
  assert.equal(c.document.querySelectorAll('img, b:not(.fact-n)').length, 0, 'no element came from source text in the Board\'s panels');
  assert.ok(panel(c, 'board').textContent.includes(evil));
});

test('v2 page: an issue number is a link only to a GitHub issue address', () => {
  const w = v2({ list: ['belt'] });
  const data = full();
  const [first, second] = data.panels.belt.data.cards;
  data.panels.belt.data.cards = [first, { ...clone(second), card: 'c9-90', issue: 90, url: 'javascript:alert(1)' },
    { ...clone(second), card: 'c9-91', issue: 91, url: 'https://github.com.evil.example/a/b/issues/91' }];
  deliver(w, data);
  const a = panel(w, 'belt').querySelector('a.issue');
  assert.equal(a.href, `${P}/63`);
  assert.equal(a.rel, 'noopener noreferrer');
  assert.equal(a.textContent, '#63');
  assert.equal(panel(w, 'belt').querySelectorAll('a').length, 1, 'a javascript: address and one of another host are no link: their numbers show as text');
});

// ---- a refresh leaves a panel alone unless its own data changed ----
test('v2 page: a refresh re-renders only the panels whose data changed', () => {
  const w = v2({ list: OVERVIEW, open: OVERVIEW });  // a collapsed panel is not drawn until it opens
  deliver(w, full());
  const kept = Object.fromEntries(OVERVIEW.map((id) => [id, panel(w, id).querySelector('.panel-body').firstElementChild]));
  const same = full();
  same.updatedAt = iso(T0 + 15000);
  next(w, same);
  for (const id of OVERVIEW) {
    assert.equal(panel(w, id).dataset.renders, '1', `${id} was not drawn again for the same data`);
    assert.equal(panel(w, id).querySelector('.panel-body').firstElementChild, kept[id], `${id} keeps its nodes`);
  }
  const changed = full();
  changed.panels.landed.data.cards.pop();
  next(w, changed);
  assert.equal(panel(w, 'landed').dataset.renders, '2');
  for (const id of OVERVIEW) if (id !== 'landed') assert.equal(panel(w, id).dataset.renders, '1', `${id} did not change, so it was not drawn again`);
});

test('v2 page: a time keeps counting between refreshes without a re-render: the time in the step and the overall time', () => {
  const w = v2({ list: ['belt'] });
  deliver(w, full());
  const row = panel(w, 'belt').querySelector('li[data-key="sample:c3-63"]');
  const t = row.querySelector('.row-meta > time[data-since]'), all = row.querySelector('.card-times time[data-since]');
  assert.equal(t.textContent, '5 min in this step');
  assert.equal(all.textContent, '40 min');
  tick(w, 120000);
  assert.equal(t.textContent, '7 min in this step');
  assert.equal(all.textContent, '42 min');
  assert.equal(panel(w, 'belt').dataset.renders, '1');
});

// ---- one look: variables, contrast, focus, skeletons ----
const block = cssBlock, vars = cssVars;

test('v2 page: text meets AA contrast on every surface it is used on, in both themes', () => {
  const light = vars(block(':root {')), dark = vars(block(':root[data-theme="dark"] {'));
  const system = vars(block(':root:not([data-theme]) {'));
  for (const [k, v] of Object.entries(dark)) assert.equal(system[k], v, `the system's dark theme and the chosen one give --${k} the same value`);
  const pairs = [['text', 'bg'], ['text', 'surface'], ['text', 'surface-2'], ['muted', 'bg'], ['muted', 'surface'], ['muted', 'surface-2'], ['accent', 'surface'], ['accent', 'bg'],
    ['on-accent', 'accent'], ['ok', 'ok-bg'], ['warn', 'warn-bg'], ['bad', 'bad-bg'], ['info', 'info-bg'], ['quiet', 'quiet-bg'], ['ok', 'surface'], ['bad', 'surface'], ['warn', 'surface']];
  for (const [name, theme] of [['light', light], ['dark', dark]]) {
    for (const [fg, bg] of pairs) {
      const ratio = contrast(theme[fg], theme[bg]);
      assert.ok(ratio >= 4.5, `${name}: --${fg} on --${bg} is ${ratio.toFixed(2)}:1`);
    }
    // A control's edge and the focus ring are seen against the surface: 3:1.
    for (const fg of ['focus']) assert.ok(contrast(theme[fg], theme.surface) >= 3, `${name}: --${fg} on the surface`);
  }
});

test('v2 page: one type scale, one spacing scale and one colour set, all variables', () => {
  const root = vars(block(':root {'));
  for (const k of ['fs-xs', 'fs-sm', 'fs-md', 'fs-lg', 'fs-xl', 'fs-2xl', 'sp-1', 'sp-2', 'sp-3', 'sp-4', 'sp-5', 'sp-6', 'motion', 'font']) assert.ok(root[k], `--${k} is defined`);
  const rules = css.slice(css.indexOf('* { box-sizing'));
  // Issue 575: a comment that names an issue as '#521' reads as a hex colour below, so comments write 'issue 521'.
  for (const [c] of css.matchAll(/\/\*[\s\S]*?\*\//g)) assert.doesNotMatch(c, /#\d/, `a comment names an issue as #N, not 'issue N': ${c}`);
  // A mask's gradient (the top row's fade, issue 2949) is read for its alpha alone and paints no colour: it is left out.
  assert.doesNotMatch(rules.replace(/(?:-webkit-)?mask-image:[^;]*;/g, ''), /#[0-9a-fA-F]{3,8}\b/, 'no colour is written outside the variables');
  // The whole sheet, its shell part too: a px size there (the KPI strip's 13px figure) passed while only the look was read.
  for (const [, size] of css.matchAll(/font-size:\s*([^;}]+)/g)) assert.match(size.trim(), /^var\(--fs-[a-z0-9]+\)$|^16px$/, `ct-shell.css: a font size off the scale: ${size}`);
  assert.match(rules, /:focus-visible \{ outline: 2px solid var\(--focus\); outline-offset: 2px;/, 'focus is visible on everything that takes it');
});

// index.html puts the machine's projects panel on the Overview tab, at Telemetry's Projects & Foremen (parts/ct-shell.js).
const TAB2 = (id) => (id === 'machine' ? 'overview' : TAB(id));
test('v2 page: the page loads only its own files, and each panel shows a skeleton until its data comes', () => {
  assert.match(V2, /<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'self'; style-src 'self';[^"]*connect-src 'self'[^"]*">/);
  assert.deepEqual(Array.from(V2.matchAll(/<script src="([^"]+)">/g), (m) => m[1]),
    ['app.js', 'head.js', 'panels/index.js', 'parts/ct-shell-rules.js', 'parts/ct-overlays.js', 'parts/ct-account.js', 'parts/ct-top.js', 'parts/ct-shell.js', 'boot.js']);
  assert.doesNotMatch(V2, /<script>|<style|style="|https?:\/\//, 'no inline code or style, and nothing from another host');
  for (const tab of ['overview', 'rules']) {
    const w = v2({ tab, list: LIST.filter((x) => TAB2(x) === tab) });
    for (const id of LIST.filter((x) => TAB2(x) === tab)) {
      assert.equal(state(w, id), 'loading');
      assert.ok(panel(w, id).querySelector('.panel-body .skeleton'), `${id} shows a skeleton until its data arrives`);
      assert.equal(panel(w, id).getAttribute('aria-labelledby'), `panel-${id}-title`);
      for (const b of panel(w, id).querySelectorAll('button')) assert.ok(b.getAttribute('aria-label') && b.type === 'button', `every control of ${id} has a name and is reachable by keyboard`);
    }
    assert.equal(w.document.getElementById('grid').getAttribute('aria-busy'), 'true');
    deliver(w, full());
    assert.equal(w.document.getElementById('grid').getAttribute('aria-busy'), 'false');
  }
});

// Bug it guards (#2628): each loading shell was three thin bars, so the Overview grid jumped (a layout shift of 0.83) as
// the panels filled. A stylesheet check: jsdom lays nothing out, so no height can be measured.
test('v2 page: a panel shell holds the height of its first rows until its data comes', () => {
  const shell = parseFloat(cssRule('.skeleton')['min-height']), body = parseFloat(cssRule('.panel-body')['min-height']);
  assert.ok(shell >= 2 * body, `the loading shell reserves more than an empty body's ${body}px: ${shell}px`);
});

// The other cases load the panels themselves (helpers.mjs boot): this one runs the page's own loader, boot.js. A
// loader that took its files from anywhere but the list, or started the page before every file had loaded or
// failed, draws panels with no code behind them or never starts at all.
test('v2 page: the loader adds one file per listed panel and starts the page once each has loaded or failed', () => {
  const { JSDOM, VirtualConsole } = createRequire(import.meta.url)('jsdom');
  const w = new JSDOM('<!doctype html><head></head><body></body>', { runScripts: 'outside-only', virtualConsole: new VirtualConsole() }).window;
  let started = 0;
  w.DASH_APP = { start: () => { started += 1; } };
  w.DASH_PANELS = ['belt', 'ghost'];
  w.eval(read('boot.js'));
  const files = Array.from(w.document.head.querySelectorAll('script'));
  assert.deepEqual(files.map((s) => s.getAttribute('src')), ['panels/belt.js', 'panels/ghost.js'], 'one file per entry of the list, in its order');
  assert.equal(started, 0, 'the page waits for its panels');
  files[0].dispatchEvent(new w.Event('load'));
  assert.equal(started, 0, 'one panel loaded is not all of them');
  files[1].dispatchEvent(new w.Event('error'));
  assert.equal(started, 1, 'a file that fails does not hold the page');
});

// ---- the top bar: is this live ----
test('v2 page: the status says whether the data is fresh, stale or missing', () => {
  const w = v2({ list: [] });
  const word = () => w.document.getElementById('status').textContent;
  assert.equal(word(), 'Loading');
  deliver(w, full());
  assert.equal(word(), 'Polling', 'fresh data from data.js, with no feed');
  assert.equal(w.document.getElementById('updated').textContent, 'under a minute ago');
  tick(w, 400000);
  assert.equal(word(), 'Stale', 'a snapshot over five minutes old is stale');
  assert.equal(w.document.getElementById('updated').textContent, '7 min ago');
  // Issue 415: Stale has a short line that says what it means and the one thing to try.
  assert.equal(w.document.getElementById('banner').hidden, false);
  assert.equal(w.document.getElementById('banner').textContent,
    "Stale: the newest data is 7 min old, so what you see can be out of date. If it stays old, press Restart the Board's feed, beside the mark above (in Menu on a phone).");
});

// Bug this guards: docs/board.md said a line under the head tells you what to do for every status mark, while the
// page hides that line on Polling. The guide's two lists of marks are checked against the banner the page shows.
const headLine = () => {
  const doc = readFileSync(new URL('../../../docs/board.md', import.meta.url), 'utf8').replace(/\s+/g, ' ');
  const m = doc.match(/When the mark says (.+?), a line under the head tells you what to do\. When it says (.+?), there is no line\./);
  assert.ok(m, 'docs/board.md names the marks that have a line under the head and the marks that have none');
  const marks = (s) => [...s.matchAll(/\*\*(.+?)\*\*/g)].map((x) => x[1]);
  return { shown: marks(m[1]), none: marks(m[2]) };
};
const bannerAsGuideSays = (w) => {
  const mark = w.document.getElementById('status').textContent;
  const { shown: lined, none } = headLine();
  const hidden = lined.includes(mark) ? false : none.includes(mark) ? true : undefined;
  assert.notEqual(hidden, undefined, `docs/board.md does not say if the mark "${mark}" has a line under the head`);
  assert.equal(w.document.getElementById('banner').hidden, hidden, `docs/board.md and the page differ on the line under the mark "${mark}"`);
};

// Bug caught (issue 2673): the page showed Stale, and told the owner to restart the feed, 300 s into a healthy idle
// Board's 600 s cycle. alive.js's idleSec (dashboard.sh's alive) moves the line out by one idle cycle, no more.
test('v2 page: an idle Board is Stale only once its data is older than one idle cycle past the usual limit', () => {
  const w = v2({ list: [] });
  const word = () => w.document.getElementById('status').textContent;
  deliver(w, full());
  const beat = (idleSec) => {
    refresh(w);
    w.DASH_ALIVE = { at: iso(w.clock), view: null, snapshotAgeSec: 5, cycleStartedAt: null, lastCycleSec: null, stream: null, idleSec };
    pending(w, 'alive.js').dispatchEvent(new w.Event('load'));
    tick(w, 0);  // status() is drawn on the 1 s tick
  };
  for (let i = 0; i < 40; i += 1) { tick(w, 15000); beat(600); }
  assert.equal(word(), 'Polling', 'given idleSec 600, data 600 s old on a beating idle Board read as Stale');
  tick(w, 15000); beat(null);
  assert.equal(word(), 'Stale', 'given idleSec null, data 615 s old did not read as Stale');
  for (const odd of ['600', -600, 600.5]) { beat(odd); assert.equal(word(), 'Stale', `given idleSec ${JSON.stringify(odd)}, the page took it as idle`); }
  for (let i = 0; i < 20; i += 1) { tick(w, 15000); beat(600); }
  assert.equal(word(), 'Stale', 'given idleSec 600, data 915 s old (past 300 s + 600 s) did not read as Stale');
});

test('v2 page: a first load that fails says so in every panel; a later one keeps the last snapshot', () => {
  // Each panel open: a collapsed panel is not drawn until it opens (dashboard-view.ct2-panel-collapsed.test.mjs).
  const w = v2({ list: [...OVERVIEW, ...BELT3D_IDS, 'board', 'machine', 'rules'], open: [...OVERVIEW_IDS, 'machine'] });
  pending(w, 'data.js').dispatchEvent(new w.Event('error'));
  assert.equal(w.document.getElementById('status').textContent, 'No data');
  assert.equal(w.document.getElementById('banner').hidden, false);
  bannerAsGuideSays(w);
  // #112: before any data the page does not know of a build machine, so it names none.
  assert.match(w.document.getElementById('banner').textContent, /^No data: the page could not load the Board's data, so there is nothing to show\. Press Restart/);
  for (const id of OVERVIEW) {
    assert.equal(state(w, id), 'error', `${id} is not left as a skeleton`);
    assert.ok(panel(w, id).textContent.includes(SAYS[id].failed));
  }
  for (const id of [...OVERVIEW_IDS.filter((x) => !OVERVIEW.includes(x)), 'machine']) assert.equal(state(w, id), 'error', `${id} is not left as a skeleton`);
  // The other tab, opened before any data: its panels say so too.
  w.document.getElementById('nav-belt3d').click();
  for (const id of BELT3D_IDS) assert.equal(state(w, id), 'error', `${id} is not left as a skeleton`);
  w.document.getElementById('nav-rules').click();
  // The machine's projects panel is on the Overview tab on v2 (TAB2), checked there above.
  const rulesIds = RULES_IDS.filter((x) => TAB2(x) === 'rules');
  rulesIds.forEach((id) => expand(w, id));
  for (const id of rulesIds) assert.equal(state(w, id), 'error', `${id} is not left as a skeleton`);
  w.document.getElementById('nav-live').click();
  next(w, full());
  assert.equal(w.document.getElementById('status').textContent, 'Polling');
  assert.equal(w.document.getElementById('banner').hidden, true);
  bannerAsGuideSays(w);
  for (const id of OVERVIEW) assert.equal(state(w, id), 'ready');
  for (let i = 0; i < 2; i += 1) { refresh(w); pending(w, 'data.js').dispatchEvent(new w.Event('error')); }
  for (const id of OVERVIEW) assert.equal(state(w, id), 'ready', `${id} keeps the last snapshot`);
  assert.equal(w.document.getElementById('status').textContent, 'Stale');
  bannerAsGuideSays(w);
  assert.match(w.document.getElementById('banner').textContent, /^Stale: the last refreshes could not reach the build machine\. This is the last data that loaded/);
  next(w, { nonsense: true });
  assert.equal(state(w, 'belt'), 'ready', 'a data.js that is not the collector\'s shape is a failed load');
  assert.equal(w.document.getElementById('status').textContent, 'Stale');
});

test('v2 page: a heartbeat that stops is a stopped collector, and a changed page reloads itself', async () => {
  const w = v2({ list: [] });
  const beat = (at, view) => { w.DASH_ALIVE = { at: iso(at), view, snapshotAgeSec: 5, cycleStartedAt: iso(at), lastCycleSec: 3 }; pending(w, 'alive.js').dispatchEvent(new w.Event('load')); };
  deliver(w, full());
  await settle();  // the page's history read is answered: no request in flight
  beat(T0, 'v1');
  tick(w, 30000);
  assert.equal(w.document.getElementById('status').textContent, 'Polling');
  refresh(w);
  beat(T0, 'v1');
  deliver(w, full());
  tick(w, 30000);
  assert.equal(w.document.getElementById('status').textContent, 'Feed stopped', 'the same heartbeat for over 45 s is no heartbeat');
  bannerAsGuideSays(w);
  assert.match(w.document.getElementById('banner').textContent, /^Feed stopped: .*Press Restart the Board's feed/);
  refresh(w);
  beat(w.clock, 'v1');
  tick(w, 1000);
  assert.notEqual(w.document.getElementById('status').textContent, 'Feed stopped');
  assert.equal(w.navigations, 0);
  refresh(w);
  beat(w.clock, 'v2');
  assert.equal(w.navigations, 1, 'a new copy of the page files reloads an idle page');
  tick(w, 1000);
  assert.equal(w.navigations, 1, 'once: the next tick does not reload it again');
  assert.equal(w.document.getElementById('new-view').hidden, true, 'an idle page shows no notice');
});

// Issue 509: a new copy of the page waits while the owner is at work on it, as a reload loses what they typed, an armed
// button or a question, or a request's answer. jsdom forbids replacing location.reload: each call of it is counted as w.navigations.
const newCopy = (w) => {
  const beat = (view) => { w.DASH_ALIVE = { at: iso(w.clock), view, snapshotAgeSec: 5, cycleStartedAt: iso(w.clock), lastCycleSec: 3 }; pending(w, 'alive.js').dispatchEvent(new w.Event('load')); };
  beat('v1');
  refresh(w);
  beat('v2');
};
const answerField = (w) => panel(w, 'needs').querySelector('input[aria-label="Answer to q-ship"]');
const type = (w, field, text) => { field.value = text; field.dispatchEvent(new w.Event('input', { bubbles: true })); };

test('v2 page: a new copy waits while a Needs you answer has text, says so in the alert strip, and reloads once the field is cleared', async () => {
  const w = v2({ list: ['needs'] });
  deliver(w, full());
  await settle();
  type(w, answerField(w), 'Ship on Monday');
  newCopy(w);
  tick(w, 1000);
  assert.equal(w.navigations, 0, 'the typed answer is not lost to a reload');
  const note = w.document.getElementById('new-view');
  assert.equal(note.hidden, false);
  assert.equal(note.textContent, 'New version. Reload');
  assert.equal(note.closest('#alert-strip').hidden, false, 'the notice shows in the alert strip');
  assert.equal(note.querySelector('button').textContent, 'Reload');
  type(w, answerField(w), '');
  assert.equal(w.navigations, 1, 'an emptied field leaves nothing to lose');
  tick(w, 1000);
  assert.equal(w.navigations, 1, 'once');
});

test('v2 page: a new copy that waits on a typed answer reloads once the page is hidden', async () => {
  const w = v2({ list: ['needs'] });
  deliver(w, full());
  await settle();  // the history read is answered: the draft alone holds the reload
  type(w, answerField(w), 'Ship on Monday');
  newCopy(w);
  assert.equal(w.navigations, 0);
  seen(w, false);
  assert.equal(w.navigations, 1, 'a hidden page is not being read');
});

// Bug it catches: the notice's Reload, clicked while a Needs you answer holds a typed draft, reloaded the page at once
// and lost the draft.
test('v2 page: the notice\'s Reload button waits while a typed draft would be lost, and says so', async () => {
  const w = v2({ list: ['needs'] });
  deliver(w, full());
  await settle();  // the history read is answered: the draft alone holds the reload
  type(w, answerField(w), 'Ship on Monday');
  newCopy(w);
  tick(w, 1000);  // v2 shows the alert strip, with the notice's Reload, at the next 1 s tick
  const button = w.document.querySelector('#new-view button');
  button.focus();
  button.click();
  assert.equal(w.navigations, 0, 'the typed answer is not lost to the click');
  assert.equal(w.document.getElementById('new-view').textContent, 'New version. It loads once you finish. Reload');
  assert.equal(w.document.getElementById('announce').textContent, 'New version. It loads once you finish. ');
  assert.equal(answerField(w).value, 'Ship on Monday');
});

// Bug it catches: a Reload that waits on busy() never loading, as its own click is what took the focus off the field.
test('v2 page: the notice\'s Reload button reloads the page when only the focus in a field held it', async () => {
  const w = v2({ list: ['needs'] });
  deliver(w, full());
  await settle();
  answerField(w).focus();
  newCopy(w);
  assert.equal(w.navigations, 0, 'a focused field holds the reload by itself');
  tick(w, 1000);  // v2 shows the alert strip, with the notice's Reload, at the next 1 s tick
  const button = w.document.querySelector('#new-view button');
  button.focus();  // jsdom's click() moves no focus, as a browser's press does
  button.click();
  assert.equal(w.navigations, 1);
});

test('v2 page: a new copy waits while a field has the focus', async () => {
  const w = v2({ list: ['needs'] });
  deliver(w, full());
  await settle();
  answerField(w).focus();
  newCopy(w);
  tick(w, 1000);
  assert.equal(w.navigations, 0, 'the owner is about to type');
  answerField(w).blur();
  tick(w, 1000);
  assert.equal(w.navigations, 1);
});

test('v2 page: a new copy waits while a two-click button is armed', async () => {
  const w = v2({ list: [] });
  deliver(w, full());
  await settle();
  w.document.getElementById('restart').click();
  newCopy(w);
  tick(w, 1000);
  assert.equal(w.navigations, 0, 'the second click would land on a new page');
  later(w);  // the button disarms
  await settle();  // and the history read the timers sent again is answered
  tick(w, 1000);
  assert.equal(w.navigations, 1);
});

// Bug: the arm was found by a "Click again" label, so a panel's own two-click button with another label (Rules' "Turn
// P2 off: skip 2") reloaded the page between its two clicks.
test('v2 page: a new copy waits while a panel\'s own two-click button is armed, whatever its label says', () => {
  const w = v2({ tab: 'rules', list: ['rules'] });
  deliver(w, full());
  act(rulesP(w), 'rule-P2').click();
  assert.equal(act(rulesP(w), 'rule-P2').textContent, 'Turn P2 off: skip 2');
  newCopy(w);
  tick(w, 1000);
  assert.equal(w.navigations, 0);
  later(w);  // the arm lapses
  tick(w, 1000);
  assert.equal(w.navigations, 1);
});

// Bug: a panel drew a typed field again as a new element (Release's version), and the new one was not known as typed:
// the page reloaded and lost the draft.
const releaseRec = (repo) => ({ repo, url: `https://github.com/example/${repo}`, suites: [],
  release: { tag: null, count: 1, next: '1.0.0', notes: true, written: ['1.0.0'], head: 'b'.repeat(40), releases: true, commits: [] } });
const versions = (w) => Array.from(panel(w, 'release').querySelectorAll('[data-field="version"]'));
test('v2 page: a new copy waits while a draft the panel drew again has text', async () => {
  const w = v2({ list: ['release'], open: ['release'] });  // collapsed, it is not drawn until it opens
  const d = full();
  d.panels.release.data.records = [releaseRec('plugin')];
  deliver(w, d);
  await settle();  // the history read is answered: the draft alone holds the reload
  const was = versions(w)[0];
  type(w, was, '1.1.0');
  assert.notEqual(versions(w)[0], was, 'the panel drew the field again');
  versions(w)[0].blur();
  newCopy(w);
  tick(w, 1000);
  assert.equal(w.navigations, 0, 'the draft 1.1.0 is not lost');
  type(w, versions(w)[0], '');
  versions(w)[0].blur();
  tick(w, 1000);
  assert.equal(w.navigations, 1, 'the cleared field holds it no more');
});

// Bug (E5): a typed field was known by its panel and label only, and each project in Release has a "Version to
// release" field: after one was typed in and cleared, the other's untouched version counted as typed and held the
// reload; and a draft in one must still hold it after the other is cleared.
test('v2 page: a typed field cleared no longer holds a new copy, though another field has its label and a value', async () => {
  const w = v2({ list: ['release'], open: ['release'] });  // collapsed, it is not drawn until it opens
  const d = full();
  d.panels.release.data.records = [releaseRec('plugin'), releaseRec('widgets'), releaseRec('tools')];
  deliver(w, d);
  await settle();
  assert.equal(versions(w).length, 3);
  type(w, versions(w)[0], '1.1.0');
  type(w, versions(w)[1], '2.0.0');
  type(w, versions(w)[1], '');
  versions(w)[1].blur();
  newCopy(w);
  tick(w, 1000);
  assert.equal(w.navigations, 0, 'the draft 1.1.0 of the first project is not lost');
  type(w, versions(w)[0], '');
  versions(w)[0].blur();
  assert.equal(versions(w)[2].value, '1.0.0', 'the third project shows its own version, untouched');
  tick(w, 1000);
  assert.equal(w.navigations, 1, 'nothing typed is left');
});

// Bug it catches: busy() counted a typed field only while it had text, so release notes opened for an edit and cleared
// were lost to the notice's Reload (its click takes the focus off the box).
test('v2 page: the notice\'s Reload waits while an edit of saved release notes is cleared', async () => {
  const w = v2({ list: ['release'], open: ['release'] });  // collapsed, it is not drawn until it opens
  w.notesBody = () => ({ source: 'main', text: '## Fixed\n- A fix.\n' });
  const d = full();
  d.panels.release.data.records = [releaseRec('plugin')];
  deliver(w, d);
  await settle(); await settle();
  act(panel(w, 'release').querySelector('#release-notes'), 'notes-edit').click();
  await settle(); await settle(); await settle();
  const box = () => panel(w, 'release').querySelector('#release-notes textarea');
  assert.equal(box().value, '## Fixed\n- A fix.\n', 'Edit opened the saved notes');
  box().focus();
  type(w, box(), '');
  newCopy(w);
  tick(w, 1000);  // v2 shows the alert strip, with the notice's Reload, at the next 1 s tick
  const button = w.document.querySelector('#new-view button');
  button.focus();
  button.click();
  tick(w, 1000);
  assert.equal(w.navigations, 0, 'the cleared notes are not lost to the click');
  assert.equal(box().value, '', 'the box still holds the edit');
  act(panel(w, 'release').querySelector('#release-notes'), 'notes-cancel').click();
  tick(w, 1000);
  assert.equal(w.navigations, 1, 'once the edit is dropped, the new copy loads');
});

// Bug it catches: a typed field was known by its place among the panel's fields of its label, and the notes boxes of
// two projects at one version share a label: Cancel on the first moved the second's cleared edit to the first place,
// so it no longer counted as typed and the notice's Reload lost it.
test('v2 page: the notice\'s Reload waits for cleared release notes after another project\'s notes box at that version closes', async () => {
  const w = v2({ list: ['release'], open: ['release'] });  // collapsed, it is not drawn until it opens
  w.notesBody = () => ({ source: 'main', text: '## Fixed\n- A fix.\n' });
  const d = full();
  d.panels.release.data.records = [releaseRec('plugin'), releaseRec('widgets')];
  deliver(w, d);
  await settle(); await settle();
  const parts = () => Array.from(panel(w, 'release').querySelectorAll('.release-notes'));
  assert.equal(parts().length, 2, 'each project shows its notes');
  for (const p of parts()) act(p, 'notes-edit').click();
  await settle(); await settle(); await settle();
  const boxes = () => Array.from(panel(w, 'release').querySelectorAll('.release-notes textarea'));
  assert.equal(boxes().length, 2, 'both boxes are open');
  type(w, boxes()[1], '');
  act(parts()[0], 'notes-cancel').click();
  assert.equal(boxes().length, 1, 'the first project\'s box closed');
  boxes()[0].focus();
  newCopy(w);
  tick(w, 1000);  // v2 shows the alert strip, with the notice's Reload, at the next 1 s tick
  const button = w.document.querySelector('#new-view button');
  button.focus();
  button.click();
  tick(w, 1000);
  assert.equal(w.navigations, 0, 'the second project\'s cleared notes are not lost to the click');
  assert.equal(boxes()[0].value, '', 'the box still holds the edit');
});

// Bug: only the fields in the page were looked at: a draft left on Overview while the owner looked at another tab was
// lost to a reload. On v2 Needs you is in the Action Dock on every destination, so the draft out of the page is
// Release's version (Live Floor's Release), while Rules is in view.
test('v2 page: a new copy waits while a draft has text in a panel of another tab', async () => {
  const w = v2({ list: ['release', 'machine'], open: ['release'], query: '?tab=overview&view=release' });
  const d = full();
  d.panels.release.data.records = [releaseRec('plugin')];
  deliver(w, d);
  await settle();  // the history read is answered: the draft alone holds the reload
  const release = panel(w, 'release');
  type(w, versions(w)[0], '1.1.0');
  versions(w)[0].blur();
  w.document.getElementById('nav-rules').click();
  assert.equal(release.isConnected, false, 'Release is out of the page');
  await settle();  // every read the page sent is answered: the draft alone holds the reload
  newCopy(w);
  tick(w, 1000);
  assert.equal(w.navigations, 0);
  w.document.getElementById('nav-live').click();
  shown(w, 'release');
  await settle();
  assert.equal(versions(w)[0].value, '1.1.0', 'the draft is back with its panel');
  type(w, versions(w)[0], '');
  versions(w)[0].blur();
  tick(w, 1000);
  assert.equal(w.navigations, 1, 'the draft was what held it');
});

// Bug (E4): Rules' Undo on the note line kept its armed mark after its arm lapsed (the note is not drawn again), and
// the page never reloaded.
test('v2 page: a new copy waits while the Rules note\'s Undo is armed, and reloads once its arm lapses', async () => {
  const w = v2({ tab: 'rules', list: ['rules'] });
  const off = full();
  off.panels.rules.data.control.rules.P2 = false;
  deliver(w, off);
  act(rulesP(w), 'rule-P2').click();
  await settle();
  const undo = () => act(rulesP(w).querySelector('.rules-note'), 'undo');
  undo().click();
  await settle();
  assert.equal(undo().textContent, 'Undo: skip 2', 'armed');
  newCopy(w);
  tick(w, 1000);
  assert.equal(w.navigations, 0, 'the second click would land on a new page');
  later(w);  // the arm lapses
  await settle();
  tick(w, 1000);
  assert.equal(undo().textContent, 'Undo', 'the button no longer says it is armed');
  assert.equal(w.navigations, 1);
});

// Bug: a request a panel sent itself (Health's Work now) was not counted, and a counted one stopped counting at its
// answer's headers, before its body was read: a reload lost the answer.
test('v2 page: a new copy waits while a request is in flight, until its answer\'s body is read', async () => {
  const w = v2({ list: ['health'] });
  let body;
  w.workReply = { ok: true, status: 200, json: () => new Promise((r) => { body = r; }) };
  deliver(w, full());
  const work = panel(w, 'health').querySelector('details.work-now');
  work.open = true;
  work.dispatchEvent(new w.Event('toggle'));
  await settle();
  newCopy(w);
  tick(w, 1000);
  assert.equal(w.workAsks, 1);
  assert.equal(w.navigations, 0, 'the answer is still being read');
  body({ host: 'devbox', groups: [], other: [] });
  await settle();
  tick(w, 1000);
  assert.equal(w.navigations, 1);
});

// Issue 407: a restart costs the collector's time, so it acts on a second click like every such button, and looks it.
test('v2 page: the collector can be restarted from the page, on a second click', async () => {
  const w = v2({ list: [] });
  const restart = w.document.getElementById('restart');
  assert.equal(restart.dataset.guard, 'spend');
  w.reply = { ok: true, status: 202, text: () => Promise.resolve('restarting') };
  restart.click();
  await settle();
  assert.deepEqual(w.posts, [], 'the first click only asks');
  assert.equal(restart.textContent, 'Click again to restart the Board\'s feed');
  restart.click();
  await settle();
  assert.deepEqual(w.posts, [{ url: 'restart', body: {} }]);
  assert.equal(restart.textContent, 'Restart the Board\'s feed');
  assert.match(w.document.getElementById('restart-note').textContent, /Restarting/);
  w.reply = { ok: false, status: 429, text: () => Promise.resolve('restarted under a minute ago') };
  restart.click(); restart.click();
  await settle();
  assert.equal(w.document.getElementById('restart-note').textContent, 'Not restarted: restarted under a minute ago');
});

// ---- the live feed: the page server's /events ----
// The page, not a panel, decides what the feed draws: three panels are enough to see one drawn and the others not.
const FEW = ['belt', 'landed', 'health'];
test('v2 page: the live feed: its snapshot draws the page, a change redraws only its own panel, and data.js is read only while it is closed', () => {
  const w = v2({ feed: true, list: FEW, open: FEW });  // a collapsed panel is not drawn until it opens
  assert.deepEqual(w.sources.map((s) => s.url), ['events'], 'the page opens one feed, at its own address');
  const es = w.sources[0];
  // Issue 565: the feed's first message is the whole of data.js, so a page with a feed does not read data.js too at start.
  assert.equal(pending(w, 'data.js'), null, 'data.js is not read at start while the feed is opening');
  assert.ok(pending(w, 'alive.js'), 'the heartbeat is still read at start');
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', full());
  // Only the tab in view is drawn: Overview's panels.
  for (const id of FEW) assert.equal(state(w, id), 'ready');
  const before = Object.fromEntries(FEW.map((id) => [id, Number(panel(w, id).dataset.renders)]));
  const part = clone(full().panels.belt);
  part.data.cards[0].live = { turns: 7, lastOutputAt: iso(T0 - 4000), action: 'Bash: npm test' };
  part.data.cards[0].tokens = { claude: 700000, codex: 12300 };
  es.emit('panel', { id: 'belt', part, updatedAt: iso(T0) });
  const belt = panel(w, 'belt').textContent;
  assert.ok(belt.includes('712ktokens'), `the belt row shows the new cost: ${belt}`);
  assert.equal(Number(panel(w, 'belt').dataset.renders), before.belt + 1, 'the panel the change is for is drawn again');
  for (const id of FEW) if (id !== 'belt') assert.equal(Number(panel(w, id).dataset.renders), before[id], `${id} is not drawn again`);
  // The live line is in the card's Card Inspector (the row shows none).
  panel(w, 'belt').querySelector('li[data-key="sample:c3-63"] [data-act="inspect"]').click();
  const line = $(w, '#card-inspect .insp-live').textContent;
  for (const s of ['now: running a command', '7 model replies', '4 s since its last output']) assert.ok(line.includes(s), `the Inspector shows "${s}": ${line}`);
  // On v2 a press on the line opens the command itself in Live Activity (parts/belt-inspect.js), its line numbered 1.
  $(w, '#card-inspect .insp-live .live-action').click();
  assert.equal($(w, '#live-activity .term-body').textContent, '1Bash: npm test', 'the command itself on a press');
  assert.equal($(w, '#updated').textContent, 'under a minute ago', 'the change carries when it was published');
  refresh(w);
  assert.equal(pending(w, 'data.js'), null, 'no data.js is read while the feed is open');
  // The server refuses the feed for good (a lost login, too many pages): data.js again, and the feed asked for later.
  es.readyState = 2; es.emit('error');
  refresh(w);
  assert.ok(pending(w, 'data.js'), 'data.js is read again once the feed is closed');
  later(w);
  assert.equal(w.sources.length, 2, 'a feed closed for good is asked for again later');
});

test('v2 page: the live feed: a feed that does not open at start has the page read data.js at once, and once', () => {
  const w = v2({ feed: true, list: FEW, open: FEW });  // a collapsed panel is not drawn until it opens
  const es = w.sources[0];
  assert.equal(pending(w, 'data.js'), null);
  // The feed fails before it opens (the browser tries again): the page does not wait for the next refresh to draw.
  es.readyState = 0; es.emit('error');
  assert.ok(pending(w, 'data.js'), 'data.js is read when the feed does not open');
  es.emit('error');
  assert.equal(w.document.head.querySelectorAll('script[src^="data.js"]').length, 1, 'a second failed try does not ask for data.js again');
  deliver(w, full());
  for (const id of FEW) assert.equal(state(w, id), 'ready', `${id} is drawn from data.js`);
});

// The newer snapshot's card drawn: its 200k tokens (full() has 412k).
const newer2 = (w) => /200ktokens/.test(panel(w, 'belt').querySelector('li[data-key="sample:c3-63"] .row-meta').textContent);
test('v2 page: the live feed: a data.js asked for before the feed\'s snapshot, answering after it, is not drawn over it', () => {
  const w = v2({ feed: true, list: FEW });
  const es = w.sources[0];
  es.readyState = 0; es.emit('error');
  deliver(w, full());
  // The page's feed is down a moment: data.js is asked for, and is slow to answer.
  refresh(w);
  // Issue 550: each poll asks for the same address, so the browser revalidates by ETag (a 304 while unchanged) and
  // does not keep a new cached copy per poll; a query string added again fails here.
  assert.equal(pending(w, 'data.js')?.getAttribute('src'), 'data.js', 'data.js is polled at one stable address');
  assert.equal(pending(w, 'alive.js')?.getAttribute('src'), 'alive.js', 'alive.js is polled at one stable address');
  // The feed opens and its snapshot is newer: a card's new token count.
  const newer = full(T0 + 5000);
  newer.panels.belt.data.cards[0].tokens = { claude: 200000, codex: 0 };
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', newer);
  assert.ok(newer2(w));
  // The old data.js answers now: it is dropped, and every panel stays the feed's.
  const renders = Object.fromEntries(FEW.map((id) => [id, Number(panel(w, id).dataset.renders)]));
  deliver(w, full());
  assert.ok(newer2(w), 'the older data.js did not draw over the feed\'s snapshot');
  for (const id of FEW) assert.equal(Number(panel(w, id).dataset.renders), renders[id], `${id} is not drawn again from the old data.js`);
  // The same when the feed opened and closed again before data.js answered: its snapshot is newer all the same.
  es.readyState = 0; es.emit('error');
  refresh(w);
  // Issue 551: the second refresh asks for alive.js at the same address as the first (a per-poll address is a new
  // cached copy each time, never a 304).
  const alives = Array.from(w.document.head.querySelectorAll('script[src^="alive.js"]'), (s) => s.getAttribute('src'));
  assert.ok(alives.length >= 2 && alives.every((s) => s === 'alive.js'), `alive.js at one address on two refreshes: ${alives}`);
  es.readyState = 1; es.emit('open');
  es.emit('snapshot', newer);
  es.readyState = 0; es.emit('error');
  deliver(w, full());
  assert.ok(newer2(w));
});

test('v2 page: health says how old what the page shows is: Live, or the seconds since the host was last heard, counting', () => {
  const w = v2({ feed: true, list: ['health'] });
  const es = w.sources[0];
  const data = full();
  data.panels.health.data.stream = { live: false, heardAt: iso(T0 - 12000), since: iso(T0 - 9000), error: 'buildhost: no line in 30 s' };
  es.readyState = 0; es.emit('error'); // the feed does not open: the page is drawn from data.js
  deliver(w, data);
  const text = () => panel(w, 'health').textContent;
  assert.match(text(), /Age of the data on this page.*12 s old.*buildhost: no line in 30 s/, 'a stream that is down: its age and why');
  assert.ok(panel(w, 'health').querySelector('dd .chip-warn'), 'stale is a warning');
  tick(w, 5000);
  assert.match(text(), /Age of the data on this page.*17 s old/, 'the age counts each second, with no new data');
  tick(w, 120000);
  assert.match(text(), /Age of the data on this page.*2 min old/, 'past two minutes it is minutes');
  // The stream is up again and this page's feed is open: Live.
  es.readyState = 1; es.emit('open');
  const up = clone(data.panels.health);
  up.data.stream = { live: true, heardAt: iso(w.clock), since: null, error: null };
  heard(w, w.clock);
  es.emit('panel', { id: 'health', part: up, updatedAt: iso(w.clock) });
  assert.match(text(), /Age of the data on this page.*Live.*each change as it happens/);
  assert.doesNotMatch(text(), /s old/);
  assert.equal(w.document.getElementById('status').textContent, 'Live');
  bannerAsGuideSays(w);
  // This page's own feed drops: the host's stream is still live, but what the page shows is as old as data.js.
  es.readyState = 0; es.emit('error');
  tick(w, 3000);
  assert.match(text(), /Age of the data on this page.*3 s old.*this page asks the build machine for news every 15 s/);
});

// Issue 2672: data.js is built only on a change (no keep-alive publish), so the page takes the stream's age from
// alive.js, which carries the live feed's stream-alive.json. Bug caught: Live read when data.js was written, so a quiet
// live feed went to "the live feed stopped" 90 s after its last change; or Live stayed once the host went quiet.
test('v2 page: health says Live from alive.js with no new data.js, and stops when alive.js stops hearing the host', () => {
  const w = v2({ feed: true, list: ['health'] });
  const es = w.sources[0];
  const data = full();
  data.panels.health.data.stream = { live: true, heardAt: iso(T0), since: null, error: null };
  heard(w, T0);
  es.readyState = 0; es.emit('error'); // the feed opens after a first failed try: the page is drawn from data.js meanwhile
  deliver(w, data);
  es.readyState = 1; es.emit('open');
  es.emit('panel', { id: 'health', part: clone(data.panels.health), updatedAt: iso(T0) });
  const text = () => panel(w, 'health').textContent;
  assert.match(text(), /Age of the data on this page.*Live/);
  // Ten quiet minutes: no data.js and no part comes, only alive.js every 15 s with the host's last beat.
  for (let i = 0; i < 40; i += 1) { tick(w, 15000); refresh(w); heard(w, w.clock - 5000); }
  assert.equal(pending(w, 'data.js'), null, 'the page asked for data.js while its feed was open');
  assert.match(text(), /Age of the data on this page.*Live/, 'a quiet live feed stays Live on alive.js alone');
  // The host goes quiet: alive.js keeps its last heard time, 5 s before now.
  tick(w, 84000);
  assert.match(text(), /Age of the data on this page.*Live/, 'within STREAM_EXPIRE_MS (90 s) of the last line it is still live');
  tick(w, 2000);
  assert.doesNotMatch(text(), /Live/);
  assert.match(text(), /Age of the data on this page.*91 s old.*the live feed stopped/, 'its age counts from when the host was last heard');
  // Heard again: Live at the next tick, with no new data.js.
  refresh(w); heard(w, w.clock);
  tick(w, 1000);
  assert.match(text(), /Age of the data on this page.*Live/, 'a host heard again is Live again');
  // alive.js with no stream (the feed no longer writes its alive file): not live, aged from data.js's heardAt.
  refresh(w);
  w.DASH_ALIVE = { at: iso(w.clock), view: null, snapshotAgeSec: 5, cycleStartedAt: null, lastCycleSec: null, stream: null };
  pending(w, 'alive.js').dispatchEvent(new w.Event('load'));
  tick(w, 1000);
  assert.doesNotMatch(text(), /Live/, 'alive.js with no stream was taken for a live one');
  assert.match(text(), /Age of the data on this page.*11 min old.*the live feed stopped/);
});

test('v2 page: the live feed: a change to a panel of the other tab is kept and drawn when that tab opens', () => {
  const w = v2({ feed: true, list: ['board'], tab: 'rules' });
  const es = w.sources[0];
  es.readyState = 0; es.emit('error'); // the feed opens after a first failed try: the page is drawn from data.js meanwhile
  const d = full();
  d.panels.needs.data.cards = { waiting: [], blocked: [] };
  deliver(w, d);
  es.readyState = 1; es.emit('open');
  const part = clone(full().panels.board);
  part.data.state = 'paused';
  es.emit('panel', { id: 'board', part, updatedAt: iso(T0) });
  assert.equal(panel(w, 'board-loop'), null, 'Pause and stop is not drawn on Rules');
  w.document.getElementById('nav-live').click();
  assert.equal(state(w, 'board-loop'), 'ready');
  assert.match(panel(w, 'board-loop').querySelector('.board-state').textContent, /Paused/, 'drawn from the change kept while Rules was in view');
});

test('v2 page: the seconds since a running step\'s last output count each second', () => {
  const w = v2({ feed: true, list: ['belt'] });
  const es = w.sources[0];
  es.readyState = 0; es.emit('error'); // the feed opens after a first failed try: the page is drawn from data.js meanwhile
  deliver(w, full());
  es.readyState = 1; es.emit('open');
  const part = clone(full().panels.belt);
  part.data.cards[0].live = { turns: 1, lastOutputAt: iso(w.clock - 6000), action: 'Read' };
  es.emit('panel', { id: 'belt', part, updatedAt: iso(w.clock) });
  // It is in the card's Card Inspector (the row shows no live line), which the panel's tick counts on.
  assert.ok(!panel(w, 'belt').textContent.includes('since its last output'), 'not on the row');
  panel(w, 'belt').querySelector('li[data-key="sample:c3-63"] [data-act="inspect"]').click();
  const line = () => $(w, '#card-inspect .insp-live').textContent;
  assert.ok(line().includes('6 s since its last output'), line());
  tick(w, 3000);
  assert.ok(line().includes('9 s since its last output'), line());
});

test('v2 page: health has no age line for a reading that names no stream', () => {
  const w = v2({ list: ['health'] });
  deliver(w, full());
  assert.doesNotMatch(panel(w, 'health').textContent, /Age of the data on this page|s old|Live/);
});
