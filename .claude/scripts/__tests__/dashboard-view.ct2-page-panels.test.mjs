// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's page (index.html) as a whole, its panels: one file a panel, one entry of the list, and the first half
// of the list's three states (data, empty, failed to load); dashboard-view.ct2-page-states holds the second half, so
// the runner runs the two side by side. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { createRequire } from 'node:module';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { VIEW, read, css, STORE, LIST, TAB, family, titleOf, state, deliver, full, frames, cases, caseNames, moreText, act, key, next, recordFocus, newCopy, seen, settle, tick } from './dashboard-view.helpers.mjs';
import { v2, shown, $, panelState, PANEL_STATES, PANEL_DRAWN } from './dashboard-view.ct2-helpers.mjs';

const { JSDOM } = createRequire(import.meta.url)('jsdom');

const test = cases(import.meta.url);
// A panel of extra's own, drawn by v2 in the first view of its tab (ct-shell-rules.js shownPanels(): no view names it).
const page = (list, extra) => v2({ tab: 'overview', list, extra });

// ---- the panel list: one file and one entry a panel ----
// Bug it catches: a panel file the list does not name (never loaded), or a panel whose title is not its own in v2.
test('v2 page: every panel is one file in panels/ and one entry of the list, each shown under its view title', () => {
  const files = fs.readdirSync(path.join(VIEW, 'panels')).filter((f) => f !== 'index.js').map((f) => f.replace(/\.js$/, '')).sort();
  assert.deepEqual(files, LIST.slice().sort(), 'the files in panels/ are exactly the list');
  assert.deepEqual(LIST, ['machine', 'board', 'rules', 'needs', 'belt', 'belt3d', 'tests', 'bench', 'landed', 'release', 'declined', 'health', 'lanes', 'cost', 'metrics'], 'the panels the issues name, in their default order');
  const w = v2({ tab: 'overview' });
  deliver(w, full());
  for (const id of LIST.flatMap(family)) {
    const p = shown(w, id);
    const active = $(w, '#subribbon .sub-tab.active');
    if (active && id !== 'needs') assert.equal($(w, '#page-title').textContent, active.firstChild.textContent, `${id} shows its view title`);
    if (id === 'needs' || !p.querySelector('.collapse').hidden) assert.equal(p.querySelector('.panel-title').textContent, titleOf(id));
    else assert.equal(p.querySelector('.collapse').disabled, true, `${id} has no fold`);
  }
});

// Switching tabs detaches the old panel before the shell moves its count back.
test('v2 page: the Projects count leaves the title on 3D View and returns with Projects', () => {
  const w = v2({ tab: 'overview' });
  deliver(w, full());
  const projects = shown(w, 'machine');
  const count = $(w, '#page-title + .panel-count');
  assert.equal(count.textContent, '1');
  assert.equal(projects.contains(count), false);
  shown(w, 'belt3d');
  assert.ok(projects.contains(count));
  assert.equal($(w, '#page-title + .panel-count').hidden, true);
  shown(w, 'machine');
  assert.equal($(w, '#page-title + .panel-count'), count);
});

// A saved fold used to leave 3D View with only a closed line. Check the page title before moving to Tests.
test('v2 page: 3D ignores a saved fold and shows its floor under the page heading', () => {
  const store = { [STORE]: JSON.stringify({ tabs: { belt3d: { collapsed: ['belt3d'] } } }) };
  const w = v2({ tab: 'belt3d', store }), st = w.document.createElement('style');
  st.textContent = css;
  w.document.head.append(st);
  deliver(w, full());
  const floor = $(w, '#panel-belt3d');
  assert.equal(floor.querySelector('.tool.collapse').disabled, true);
  assert.equal(floor.querySelector('.panel-body').hidden, false);
  assert.ok(floor.querySelector('.b3v'));
  assert.deepEqual(Array.from(w.document.querySelectorAll('.panel-title-group > :not([hidden])'), (el) => el.textContent),
    ['Interactive 3D Factory Floor', 'BELT3D', 'All projects']);
  const look = (id) => {
    shown(w, id);
    const c = w.getComputedStyle($(w, '#page-title'));
    return [c.position, c.width, c.height, c.overflow, c.clipPath, c.display, c.visibility];
  };
  const belt = look('belt3d'), tests = look('tests');
  assert.notEqual(belt[1], '1px', 'the Belt 3D title is not cut to one pixel');
  assert.notEqual(belt[0], 'absolute', 'the Belt 3D title is not taken out of the header');
  assert.deepEqual(belt, tests, 'the Belt 3D title has the same look as the Tests title');
  assert.deepEqual([tests[5], tests[6]], ['block', 'visible'], 'the titles are shown');
});

// A panel states its tab and its default length in its module; the page shows it cut to that length: about 5 to 8 rows
// for a list, the whole content for figures. Bug it catches: a panel drawn at another length than its module states.
test('v2 page: each panel states its tab and its default length: about 5 to 8 rows for a list, the whole content for figures', () => {
  const stated = {};
  for (const tab of [...new Set(LIST.map(TAB))]) {
    const w = v2({ tab });
    deliver(w, full());
    for (const id of LIST.flatMap(family).filter((x) => TAB(x) === tab)) {
      // The tab is the one the drawn panel carries (app.js sets data-tab from its module), not the fixture's TAB().
      const p = shown(w, id);
      frames(w); // Switching views schedules the visible panel's length measurement for the next frame.
      const length = p.dataset.length;
      stated[id] = [p.dataset.tab, length === 'all' ? 'all' : Number(length)];
    }
  }
  // A panel with a shared long list (needs, landed, declined, cost, metrics) is cut at its length (5) while that list
  // fits on one page, as each does here; a longer list is then its length control ('all', the cases below). Machine is
  // on Overview: v2 moves it there for Telemetry's Projects & Foremen (ct-shell.js), though its module states Rules.
  assert.deepEqual(stated, {
    machine: ['overview', 'all'], 'machine-all': ['rules', 'all'], 'board-loop': ['overview', 'all'], 'board-push': ['overview', 'all'], board: ['overview', 'all'],
    rules: ['rules', 'all'], 'rules-presets': ['rules', 'all'],'rules-produce': ['overview', 'all'], 'rules-prices': ['rules', 'all'], 'rules-issues': ['overview', 'all'], needs: ['overview', 5], belt: ['overview', 5], belt3d: ['belt3d', 'all'], tests: ['tests', 'all'], 'tests-settings': ['tests', 'all'], bench: ['bench', 'all'], landed: ['overview', 5], release: ['overview', 'all'], 'release-diffscan': ['tests', 'all'], declined: ['overview', 5],
    health: ['overview', 'all'], lanes: ['overview', 'all'], cost: ['overview', 5], metrics: ['overview', 5],
  });
  for (const [id, [, rows]] of Object.entries(stated)) if (rows !== 'all') assert.ok(rows >= 5 && rows <= 8, `${id} shows ${rows} rows by default`);
});

// Bug it catches: a list entry whose file did not load left a hole, or took the other panels with it.
test('v2 page: a list entry whose file did not load is drawn after the others and says so; the others draw', () => {
  const w = page(['belt', 'ghost', 'health']);
  deliver(w, full());
  const ghost = shown(w, 'ghost');
  assert.deepEqual(Array.from(w.document.querySelectorAll('#grid > .panel'), (p) => p.dataset.panel).slice(-1), ['ghost'], 'the one whose file did not load comes last');
  // Issue 415 (UX5): what to try in words; the file name on tap only.
  assert.match(ghost.textContent, /This panel is missingIts code did not load\. Reload the page to load it again\./);
  assert.equal(ghost.querySelector('.state-detail').dataset.tip, 'Details: panels/ghost.js did not load.');
  assert.doesNotMatch(ghost.textContent, /\.js/);
  assert.equal(state(w, 'belt'), 'ready');
  assert.equal(shown(w, 'health').dataset.state, 'ready');
});

function failingPage(session) {
  const extra = `window.DASH_APP.panel({ id: 'boom', title: 'Boom', isEmpty: () => false, empty() {}, error() {},
    render(body, data) {
      if (data.edit) body.append(document.createElement('textarea'));
      else throw new Error('kaput');
    } });`;
  return v2({ tab: 'overview', list: ['belt', 'boom'], extra, session });
}
function boomData(edit = false) {
  const data = full();
  data.panels.boom = { error: null, data: { edit } };
  return data;
}

// Bug it catches: a panel whose render throws blanks the page, or another panel.
test('v2 page: a panel that throws shows its own error and takes no other panel with it', () => {
  const w = failingPage();
  deliver(w, boomData());
  assert.equal(w.navigations, 0, 'no version change');
  const boom = shown(w, 'boom');
  assert.equal(boom.dataset.state, 'error');
  assert.equal(boom.querySelector('[data-draw-error]')?.dataset.drawError, 'boom', 'shots must distinguish a render failure from missing rows');
  // Issue 415 (UX5): what to try in words; the thrown error on tap only.
  assert.match(boom.textContent, /The Board could not draw BoomReload the page to draw it again\./);
  assert.equal(boom.querySelector('.state-detail').dataset.tip, 'Details: kaput');
  assert.equal(state(w, 'belt'), 'ready');
});

async function afterDrawReload() {
  const w = failingPage();
  await settle();
  w.scrollY = 120;
  newCopy(w);
  assert.equal(w.navigations, 0);
  deliver(w, boomData());
  assert.equal(w.navigations, 1);

  // Only the next page in this tab can show whether the retry survives navigation.
  return failingPage(w.sessionStorage);
}

// Bug it catches: a failed draw waits for scroll to return to the top, then reloads on every new page.
test('a failed draw after a version change reloads once across page loads', async () => {
  const again = await afterDrawReload();
  deliver(again, boomData());
  await settle();
  newCopy(again);
  tick(again, 1000);
  assert.equal(again.navigations, 0);
  assert.match(shown(again, 'boom').textContent, /The Board could not draw Boom/);
});

// Bug it catches: the first retry blocked all future retries, even after the panel recovered.
test('a successful draw after reload allows a failed draw on a later version to reload', async () => {
  const again = await afterDrawReload();
  deliver(again, boomData(true));
  await settle();
  assert.equal(state(again, 'boom'), 'ready');
  again.scrollY = 120;
  newCopy(again);
  assert.equal(again.navigations, 0);
  next(again, boomData());
  assert.equal(again.navigations, 1);
});

// Bug it catches: the next changed snapshot clears the error body and reloads over its draft.
test('a failed draw keeps unsaved text and blocks automatic reload even when hidden', async () => {
  const w = failingPage();
  deliver(w, boomData(true));
  await settle();
  const field = shown(w, 'boom').querySelector('textarea');
  field.value = 'unfinished';
  field.dispatchEvent(new w.Event('input', { bubbles: true }));
  newCopy(w);
  next(w, boomData());
  assert.match(shown(w, 'boom').textContent, /The Board could not draw Boom/);
  const changed = boomData();
  changed.panels.boom.data.revision = 2;
  next(w, changed);
  assert.match(shown(w, 'boom').textContent, /The Board could not draw Boom/);
  const unread = boomData();
  unread.panels.boom = { error: 'read failed', data: null };
  next(w, unread);
  assert.ok(shown(w, 'boom').querySelector('.panel-note'));
  assert.equal(shown(w, 'boom').querySelector('textarea')?.value, 'unfinished');
  seen(w, false);
  assert.equal(w.navigations, 0);
  // A retained draft must not freeze the panel when a good snapshot arrives.
  seen(w, true);
  next(w, boomData(true));
  assert.equal(state(w, 'boom'), 'ready');
  assert.equal(shown(w, 'boom').querySelector('[data-draw-error]'), null);
});

// A panel of 20 items whose list uses ctx.more, at a length of 3.
const LONGS = `window.DASH_APP.panel({ id: 'longs', title: 'Longs', rows: 3, isEmpty: () => false, empty() {}, error() {},
  render(el, d, ctx) { const ul = ctx.h('ul', 'rows'); el.replaceChildren(ul, ctx.more('items', d.items, (xs) => ctx.list(ul, xs, String, (x) => ctx.h('li', 'row', x)))); } });`;
const longs = (extra = LONGS, items = { items: Array.from({ length: 20 }, (_, i) => `item ${i}`) }) => {
  const w = page(['belt', 'longs'], extra);
  const data = full();
  data.panels.longs = { error: null, data: items };
  deliver(w, data);
  return [w, shown(w, 'longs'), data];
};

// Bug: a panel with a shared long list had two Show all controls (the list's and its foot's), its foot counted the
// rows drawn ("3 of 5") rather than the items, and the list's step (5) was not the panel's length.
test('v2 page: a panel whose list uses ctx.more: the step is its length, its foot has no Show all and counts every item', () => {
  const [w, p] = longs();
  const rows = () => p.querySelectorAll('.rows > li').length;
  const foot = () => [p.querySelector('.panel-foot').hidden, p.querySelector('.panel-rows').textContent, p.querySelector('.panel-foot .show-all').hidden];
  assert.equal(rows(), 3, 'the panel length, 3, is the first page');
  assert.deepEqual(moreText(p), ['Show 3 more', 'Show all (20)'], 'and the step');
  assert.deepEqual(foot(), [false, '3 of 20', true], 'the foot counts the 20 items and has no Show all of its own');
  // Bug: Show more put the focus on the first new row with no scroll (focusQuiet), so a reader who pressed it was left
  // at the button and did not see where the new rows start. It is a move the user asked for: focusInto, with no option.
  const calls = recordFocus(w, () => act(p, 'list-more').click());
  const fourth = p.querySelectorAll('.rows > li')[3];
  assert.equal(w.document.activeElement, fourth, 'the focus is on the first new row');
  assert.deepEqual(calls.filter(([el]) => el === fourth).map(([, a]) => a), ['[]'], 'focused with no preventScroll');
  assert.equal(rows(), 6);
  assert.equal(p.querySelector('.scrolls'), null, 'the rows the list shows are not cut at the panel length');
  assert.deepEqual(foot(), [false, '6 of 20', true]);
  act(p, 'list-all').click();
  assert.equal(rows(), 20);
  // Bug (issue 1430): once all showed, the list's controls and the foot were gone, so nothing set the panel back to
  // its first page. The foot offers Show fewer, which does, with the focus on the list's Show more.
  assert.deepEqual(foot(), [false, '', false], 'all shown: nothing to count, and the foot\'s one control');
  const fewer = p.querySelector('.panel-foot .show-all');
  assert.equal(fewer.textContent, 'Show fewer');
  fewer.click();
  for (const f of w.frames.splice(0)) f();
  assert.equal(rows(), 3, 'back to the first page');
  assert.deepEqual(moreText(p), ['Show 3 more', 'Show all (20)']);
  assert.deepEqual(foot(), [false, '3 of 20', true]);
  assert.equal(w.document.activeElement, act(p, 'list-more'), 'the focus is on the list\'s Show more');
});

// Bug: a ctx.more list that fits on one page (its control hidden) still took the panel's default length to all, so
// Needs you with five blocked cards, one waiting card and one decision showed all seven, uncut and with no foot. On v2
// Needs you is in the Action Dock, shown whole: a grid panel of length 3 with two rows of its own and a list of three
// (one page of its step) has the same five rows past its length.
test('v2 page: a panel whose ctx.more list fits on one page keeps its default length: five rows at a length of 3 are cut', () => {
  const extra = `window.DASH_APP.panel({ id: 'longs', title: 'Longs', rows: 3, isEmpty: () => false, empty() {}, error() {},
    render(el, d, ctx) { const h = ctx.h, top = h('ul', 'rows'), ul = h('ul', 'rows'); top.append(h('li', 'row', 'waiting'), h('li', 'row', 'decision'));
      el.replaceChildren(top, ul, ctx.more('items', d.items, (xs) => ctx.list(ul, xs, String, (x) => h('li', 'row', x)))); } });`;
  const [, p] = longs(extra, { items: ['blocked 1', 'blocked 2', 'blocked 3'] });
  assert.equal(p.querySelectorAll('.show-more:not([hidden])').length, 0, 'three items: one page, no list control');
  assert.equal(p.dataset.length, '3', 'the default length, not all');
  assert.ok(p.querySelector('.scrolls'), 'the body is cut');
  assert.deepEqual([p.querySelector('.panel-foot').hidden, p.querySelector('.panel-rows').textContent, p.querySelector('.panel-foot .show-all').hidden], [false, '3 of 5', false], 'the foot counts the five rows');
});

// Bug: with a length the owner set (Home on the handle), the list's Show all showed the list whole but left the panel
// cut at one row, "1 of 20", and with the list's controls gone the panel had no Show all at all.
test('v2 page: a panel whose list uses ctx.more, cut at a length the owner set: the list\'s Show all shows the whole panel', () => {
  const [w, p] = longs();
  const footAll = p.querySelector('.panel-foot .show-all');
  key(w, p.querySelector('.panel-length'), 'Home');
  assert.equal(p.querySelector('.panel-rows').textContent, '1 of 20', 'cut at one row');
  assert.equal(footAll.hidden, true, 'the list\'s Show all is the one shown');
  act(p, 'list-all').click();
  assert.equal(p.querySelector('.scrolls'), null, 'the panel is no longer cut');
  assert.deepEqual([p.querySelector('.panel-rows').textContent, footAll.textContent], ['', 'Show fewer'], 'all 20 shown');
  // Cut again with the list whole: the foot's Show all is then the panel's one Show all.
  key(w, p.querySelector('.panel-length'), 'Home');
  assert.deepEqual([p.querySelector('.panel-rows').textContent, footAll.hidden, p.querySelectorAll('.show-more:not([hidden])').length], ['1 of 20', false, 0]);
  footAll.click();
  assert.equal(p.querySelector('.scrolls'), null);
});

// Bug: the foot counted every row drawn, nested ones too: a batch of eight cards counted eight ("13 of 14" beside
// "Show all (6)"), and a closed list inside a row (Release's changes) added its items ("1 of 3" with all shown).
test('v2 page: a panel whose list uses ctx.more counts an item with rows in it once, and a list inside a row as part of that row', () => {
  const extra = `window.DASH_APP.panel({ id: 'longs', title: 'Longs', rows: 3, isEmpty: () => false, empty() {}, error() {},
    render(el, d, ctx) {
      const h = ctx.h, top = h('ul', 'rows'), row = h('li', 'row', 'project'), det = h('details'), inner = h('ul', 'rows');
      det.append(h('summary', null, 'changes'), inner, ctx.more('changes', ['c1', 'c2', 'c3'], (xs) => inner.replaceChildren(...xs.map((x) => h('li', 'row', x))), 1));
      row.append(det); top.append(row);
      const ul = h('ul', 'rows');
      const item = (x) => { if (!Array.isArray(x)) return h('li', 'row', x); const li = h('li', 'row batch'), u = h('ul', 'rows'); u.append(...x.map((c) => h('li', 'row', c))); li.append(u); return li; };
      el.replaceChildren(top, ul, ctx.more('items', d.items, (xs) => ul.replaceChildren(...xs.map(item))));
    } });`;
  const [, p] = longs(extra, { items: [['a1', 'a2', 'a3', 'a4', 'a5', 'a6', 'a7', 'a8'], 'b1', 'b2', 'b3', 'b4', 'b5'] });
  // The project row and the first 3 of the 6 items: the batch, b1 and b2.
  assert.equal(p.querySelector('.panel-rows').textContent, '4 of 7');
  p.querySelector('[data-list="longs:items"] [data-act="list-all"]').click();
  assert.deepEqual([p.querySelector('.panel-rows').textContent, p.querySelector('.panel-foot .show-all').textContent], ['', 'Show fewer'], 'every item shown: no count, and Show fewer');
});

// Bug: a panel whose only list is inside a row (Release: a project's changes) counted the changes as its rows: cut at
// one row by Home, its foot said "1 of 21" for one project, with a Show all beside the list's Show all (26). And the
// list's Show all, which shows that project's changes, cleared the length the owner set for the whole panel.
test('v2 page: a panel whose only ctx.more list is inside a row counts its rows, not the list\'s, and that list\'s Show all keeps the panel\'s length', () => {
  const extra = `window.DASH_APP.panel({ id: 'longs', title: 'Longs', rows: 3, isEmpty: () => false, empty() {}, error() {},
    render(el, d, ctx) {
      const h = ctx.h, top = h('ul', 'rows');
      for (const name of d.projects) {
        const row = h('li', 'row', name), inner = h('ul', 'rows');
        row.append(inner, ctx.more(\`changes:\${name}\`, d.changes, (xs) => inner.replaceChildren(...xs.map((x) => h('li', 'row', x))), 10));
        top.append(row);
      }
      el.replaceChildren(top);
    } });`;
  const [w, p, data] = longs(extra, { projects: ['one'], changes: Array.from({ length: 26 }, (_, i) => `change ${i}`) });
  const foot = p.querySelector('.panel-foot');
  p.querySelector('[data-act="list-more"]').click();
  key(w, p.querySelector('.panel-length'), 'Home');
  assert.deepEqual([foot.hidden, p.querySelector('.panel-rows').textContent], [true, ''], 'one project, shown: nothing to count or show');
  // Two projects, cut at one: the foot counts the projects, and its Show all is the one that shows the second.
  data.panels.longs.data.projects = ['one', 'two'];
  next(w, data);
  key(w, p.querySelector('.panel-length'), 'Home');
  assert.deepEqual([p.querySelector('.panel-rows').textContent, p.querySelector('.panel-foot .show-all').hidden], ['1 of 2', false]);
  p.querySelector('[data-list="longs:changes:one"] [data-act="list-all"]').click();
  assert.equal(p.querySelector('.panel-rows').textContent, '1 of 2', 'the panel stays at the length the owner set');
  assert.ok(p.querySelector('.scrolls'));
});

// ---- Page script coverage (CONVEYOR_TEST_LINES) ----
// A child node --test with the env set checks what the worker writes after one case draws v2's page.
// The record covers some of app.js. The helpers wrap the panel list in a function, so its coverage is null.
test('v2 page: a test file run with CONVEYOR_TEST_LINES succeeds and writes the lines of each page script its cases ran', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'dash-lines-'));
  try {
    const file = path.join(dir, 'one.test.mjs'), at = (f) => JSON.stringify(new URL(f, import.meta.url).href);
    fs.writeFileSync(file, `import assert from 'node:assert/strict';\nimport { cases } from ${at('./dashboard-view.helpers.mjs')};\n`
      + `import { v2 } from ${at('./dashboard-view.ct2-helpers.mjs')};\n`
      + "const test = cases(import.meta.url);\ntest('the page opens', () => assert.ok(v2({ list: ['board'] }).document.body));\n");
    const env = { ...process.env, CONVEYOR_TEST_LINES: dir };
    delete env.NODE_TEST_CONTEXT;
    execFileSync(process.execPath, ['--test', file], { env, stdio: 'pipe' });
    const wrote = fs.readdirSync(dir).filter((f) => f.endsWith('.json'));
    assert.equal(wrote.length, 1, 'the one worker that ran the case wrote its record');
    const rec = JSON.parse(fs.readFileSync(path.join(dir, wrote[0]), 'utf8')), app = rec['app.js'];
    // Narrowing must keep coverage for the loaded panel and shell without listing unused panels.
    assert.ok(rec['panels/board.js']?.lines.length > 0);
    assert.equal(rec['panels/needs.js'], undefined);
    assert.ok(rec['head.js']?.lines.length > 0);
    assert.equal(rec['parts/ct-shell.js'], null, 'v2 runs the shell inside the combined page script');
    const code = read('app.js').split('\n').filter((l) => /\S/.test(l)).length;
    assert.ok(app && app.lines.length > 0 && app.lines.length < code, 'app.js: some of its lines ran, not all of them');
    assert.ok(app.gaps.length > 0 && app.lines.every((n, i) => Number.isInteger(n) && n >= 1 && (i === 0 || n > app.lines[i - 1])), 'its lines are line numbers in order');
    // A function the case never called: its first line counts as run (its name is the page's to use), its body not.
    const text = read('app.js').split('\n'), heads = text.map((l, i) => (/^\s*function \w+\(.*\{$/.test(l) ? i + 1 : 0)).filter(Boolean);
    assert.ok(heads.length > 0 && heads.every((n) => app.lines.includes(n)), 'the first line of each function of app.js is on record');
    assert.ok(heads.some((n) => /\S/.test(text[n]) && !app.lines.includes(n + 1)), 'the body of a function that no case called is not');
    assert.equal(rec['panels/index.js'], null, 'a script that was not run as the page runs it has no lines');
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

// ---- startup bundles and individual-file fallback (boot.js, issue #3630) ----
// Minimal simulated loader for boot.js tests: drives newly appended <script> tags in document order, running each
// file's script body and firing load or error until no new scripts are queued.
function driveBoot(w, files, failing = new Set()) {
  const ran = [], counts = Object.create(null);
  const seen = new Set(w.document.querySelectorAll('script'));
  w.eval(read('boot.js'));
  for (;;) {
    const added = Array.from(w.document.querySelectorAll('script')).filter((s) => !seen.has(s));
    if (!added.length) break;
    for (const s of added) {
      seen.add(s);
      const src = s.getAttribute('src'), ok = !failing.has(src) && Object.prototype.hasOwnProperty.call(files, src);
      if (ok) {
        ran.push(src);
        counts[src] = (counts[src] || 0) + 1;
        w.eval(files[src]);
      }
      s.dispatchEvent(new w.Event(ok ? 'load' : 'error'));
    }
  }
  return { ran, counts };
}

// Bug it catches (#3630): over HTTP, boot.js re-fetched scripts already executed by bundle/core.js and bundle/panels.js
// (double-executing modules), or over file:// it failed to load individual files in exact manifest order.
test('v2 page: boot.js starts immediately when HTTP bundles loaded and loads individual files in order on file://', () => {
  const bootSrc = '<!doctype html><html><head>'
    + '<link rel="stylesheet" href="bundle/styles.css" data-fallback="ct-base.css,ct-panels.css">'
    + '</head><body><div id="grid"></div>'
    + '<script src="bundle/core.js"></script><script src="bundle/panels.js"></script>'
    + '<script src="boot.js" data-bundles="1" data-init="focus.js,app.js,panels/index.js"></script></body></html>';
  const httpWin = new JSDOM(bootSrc, { url: 'https://dash.test/', runScripts: 'outside-only' }).window;
  Object.defineProperty(httpWin.document.querySelector('link[data-fallback]'), 'sheet', { value: {} });
  let starts = 0;
  httpWin.DASH_APP = { parts: ['parts/app-a.js', 'parts/app-b.js'], start() { starts += 1; } };
  httpWin.DASH_PARTS = ['parts/p-1.js'];
  httpWin.DASH_PANELS = ['alpha', 'beta'];
  httpWin.__DASH_CORE_OK = true;
  httpWin.__DASH_LOADED = Object.assign(Object.create(null), {
    'focus.js': true, 'app.js': true, 'panels/index.js': true,
    'parts/app-a.js': true, 'parts/app-b.js': true, 'parts/p-1.js': true,
    'panels/alpha.js': true, 'panels/beta.js': true,
  });
  const httpRes = driveBoot(httpWin, {});
  assert.deepEqual(httpRes.ran, [], 'HTTP bundled boot appends zero individual scripts');
  assert.equal(starts, 1, 'DASH_APP.start() runs once');
  assert.deepEqual(Array.from(httpWin.document.querySelectorAll('link[rel="stylesheet"]'), (l) => l.getAttribute('href')),
    ['bundle/styles.css'], 'loaded CSS bundle stays in place');

  // file:// opening: unmodified index.html has no data-bundles/data-init; boot.js loads individual files in exact order.
  const fileWin = new JSDOM('<!doctype html><html><head><link rel="stylesheet" href="ct-base.css"></head><body><div id="grid"></div><script src="boot.js"></script></body></html>',
    { url: 'file:///board/index.html', runScripts: 'outside-only' }).window;
  let fileStarts = 0;
  const order = [];
  fileWin.__log = (name) => order.push(name);
  fileWin.DASH_APP = { parts: ['parts/app-a.js', 'parts/app-b.js'], start() { fileStarts += 1; } };
  fileWin.DASH_PARTS = ['parts/p-1.js'];
  fileWin.DASH_PANELS = ['alpha', 'beta'];
  const fileRes = driveBoot(fileWin, {
    'parts/app-a.js': 'window.__log("parts/app-a.js");',
    'parts/app-b.js': 'window.__log("parts/app-b.js");',
    'parts/p-1.js': 'window.__log("parts/p-1.js");',
    'panels/alpha.js': 'window.__log("panels/alpha.js");',
    'panels/beta.js': 'window.__log("panels/beta.js");',
  });
  const want = ['parts/app-a.js', 'parts/app-b.js', 'parts/p-1.js', 'panels/alpha.js', 'panels/beta.js'];
  assert.deepEqual(fileRes.ran, want, 'file:// loads every individual script in manifest order');
  assert.deepEqual(order, want, 'file:// executes scripts in exact manifest order');
  assert.equal(fileStarts, 1);
});

// Builds a real server bundle using dashboard_server_bundle.py's _bundle_format so jsdom tests exercise the actual
// wrapper code the server sends (not a hand-written copy).
function formatBundle(route, items) {
  const scriptsDir = path.join(VIEW, '..', 'scripts');
  return execFileSync('python3', [
    '-c',
    'import json, sys\n'
    + 'sys.path.insert(0, sys.argv[1])\n'
    + 'import dashboard_server_bundle as bundle\n'
    + "items = [(rel, raw.encode('utf-8')) for rel, raw in json.loads(sys.stdin.read())]\n"
    + 'sys.stdout.buffer.write(bundle._bundle_format(sys.argv[2], items))\n',
    scriptsDir, route,
  ], { input: JSON.stringify(items), encoding: 'utf8' });
}

// Bug it catches (#3630): missing/404 bundle/panels.js, bundle/core.js, or bundle/styles.css over HTTP either failed to
// start the Board or double-executed scripts that had already loaded.
test('v2 page: boot.js falls back cleanly on missing bundles without double-executing loaded modules', () => {
  const htmlDoc = '<!doctype html><html><head>'
    + '<link rel="stylesheet" href="bundle/styles.css" data-fallback="ct-base.css,ct-panels.css">'
    + '</head><body><div id="grid"></div><p id="banner" hidden></p>'
    + '<script src="bundle/core.js"></script><script src="bundle/panels.js"></script>'
    + '<script src="boot.js" data-bundles="1" data-init="focus.js,app.js,panels/index.js"></script></body></html>';

  // Case A: bundle/core.js ran, bundle/panels.js 404ed, and bundle/styles.css 404ed (link.sheet is null).
  const wA = new JSDOM(htmlDoc, { url: 'https://dash.test/', runScripts: 'outside-only' }).window;
  const execA = {};
  wA.__hit = (name) => { execA[name] = (execA[name] || 0) + 1; };
  wA.DASH_APP = { parts: ['parts/app-a.js'], start() { execA.start = (execA.start || 0) + 1; } };
  wA.DASH_PARTS = ['parts/p-1.js'];
  wA.DASH_PANELS = ['alpha', 'beta'];
  wA.__DASH_CORE_OK = true;
  wA.__DASH_LOADED = Object.assign(Object.create(null), {
    'focus.js': true, 'app.js': true, 'panels/index.js': true, 'parts/app-a.js': true,
  });
  for (const k of Object.keys(wA.__DASH_LOADED)) wA.__hit(k);
  const resA = driveBoot(wA, {
    'focus.js': 'window.__hit("focus.js");',
    'app.js': 'window.__hit("app.js");',
    'panels/index.js': 'window.__hit("panels/index.js");',
    'parts/app-a.js': 'window.__hit("parts/app-a.js");',
    'parts/p-1.js': 'window.__hit("parts/p-1.js");',
    'panels/alpha.js': 'window.__hit("panels/alpha.js");',
    'panels/beta.js': 'window.__hit("panels/beta.js");',
  });
  assert.deepEqual(resA.ran, ['parts/p-1.js', 'panels/alpha.js', 'panels/beta.js'], 'missing panels bundle loads only panel parts and panels');
  assert.deepEqual(execA, {
    'focus.js': 1, 'app.js': 1, 'panels/index.js': 1, 'parts/app-a.js': 1,
    'parts/p-1.js': 1, 'panels/alpha.js': 1, 'panels/beta.js': 1, start: 1,
  }, 'zero double-execution when falling back from missing panels bundle');
  assert.deepEqual(Array.from(wA.document.querySelectorAll('link[rel="stylesheet"]'), (l) => l.getAttribute('href')),
    ['ct-base.css', 'ct-panels.css'], 'failed CSS bundle falls back to individual stylesheets in order');

  // Case B: bundle/core.js 404ed, so the server's real bundle/panels.js wrapper must no-op on !window.__DASH_CORE_OK
  // and boot.js recovers from data-init.
  const wB = new JSDOM(htmlDoc, { url: 'https://dash.test/', runScripts: 'outside-only' }).window;
  const orderB = [], execB = Object.create(null);
  wB.__hit = (name) => { orderB.push(name); execB[name] = (execB[name] || 0) + 1; };
  wB.eval(formatBundle('/bundle/panels.js', [['panels/alpha.js', 'window.__hit("should-not-run");']]));
  driveBoot(wB, {
    'focus.js': 'window.__hit("focus.js");',
    'app.js': 'window.__hit("app.js"); window.DASH_APP = { parts: ["parts/app-a.js"], start() { window.__hit("start"); } };',
    'panels/index.js': 'window.__hit("panels/index.js"); window.DASH_PARTS = ["parts/p-1.js"]; window.DASH_PANELS = ["alpha"];',
    'parts/app-a.js': 'window.__hit("parts/app-a.js");',
    'parts/p-1.js': 'window.__hit("parts/p-1.js");',
    'panels/alpha.js': 'window.__hit("panels/alpha.js");',
  });
  assert.deepEqual(orderB, ['focus.js', 'app.js', 'panels/index.js', 'parts/app-a.js', 'parts/p-1.js', 'panels/alpha.js', 'start'],
    'missing core bundle recovers init, app parts, panel parts and panels in exact order');
  for (const [k, n] of Object.entries(execB)) assert.equal(n, 1, `${k} ran once`);
});

// Bug it catches (#3630): a broken optional panel throwing inside the server's real bundle/panels.js wrapper stopped
// later panels from executing/registering or caused boot.js to re-execute panels during fallback.
test('v2 page: a throwing optional panel inside bundle/panels.js isolates to its own missing card without blocking others', () => {
  const panelsBundle = formatBundle('/bundle/panels.js', [
    ['panels/belt.js', read('panels/belt.js')],
    ['panels/broken.js', "window.__brokenRuns += 1;\nthrow new Error('broken optional panel');\n"],
    ['panels/health.js', read('panels/health.js')],
  ]);
  const w = v2({
    tab: 'overview',
    // list: [] ensures boot() loads zero panels itself; belt, broken and health run only through the server's real bundle.
    list: [],
    before: `window.DASH_PANELS = ['belt', 'broken', 'health'];
      window.__DASH_CORE_OK = true;
      window.__DASH_LOADED = Object.create(null);
      window.DASH_APP.parts.forEach((f) => { window.__DASH_LOADED[f] = true; });
      (window.DASH_PARTS || []).forEach((f) => { window.__DASH_LOADED[f] = true; });`,
    extra: `
      const origErr = console.error;
      window.__bundleErrors = [];
      window.__brokenRuns = 0;
      console.error = (...a) => window.__bundleErrors.push(a.map((x) => (x && x.message) || String(x)).join(' '));
      ${panelsBundle}
      console.error = origErr;`,
  });
  // Running boot.js after the bundled panels must not append fallback scripts or re-run panels/broken.js.
  const beforeScripts = w.document.querySelectorAll('script').length;
  const origStart = w.DASH_APP.start;
  let bootStarts = 0;
  w.DASH_APP.start = () => { bootStarts += 1; };
  w.eval(read('boot.js'));
  const afterBootScripts = w.document.querySelectorAll('script').length;
  w.DASH_APP.start = origStart;
  deliver(w, full());
  assert.equal(afterBootScripts, beforeScripts, 'no fallback script tags appended for already-attempted broken panel');
  assert.equal(bootStarts, 1, 'boot.js proceeds directly to start()');
  assert.equal(w.__brokenRuns, 1, 'broken panel ran exactly once');
  assert.equal(w.__DASH_LOADED['panels/belt.js'], true, 'belt marked loaded by real panels bundle');
  assert.equal(w.__DASH_LOADED['panels/broken.js'], true, 'broken panel marked loaded by real panels bundle finally block');
  assert.equal(w.__DASH_LOADED['panels/health.js'], true, 'health panel after throwing panel still ran and marked loaded');
  assert.ok(w.__bundleErrors.some((m) => m.includes('panels/broken.js') && m.includes('broken optional panel')), `bundle logged isolated error: ${w.__bundleErrors}`);
  assert.equal(state(w, 'belt'), 'ready', 'belt panel before throwing panel starts and renders');
  assert.equal(shown(w, 'health').dataset.state, 'ready', 'health panel after throwing panel still starts and renders');
  assert.match(shown(w, 'broken').textContent, /This panel is missing/, 'broken optional panel shows its missing-panel card');
});

// ---- each panel: data, empty, failed to load; the second half is in dashboard-view.ct2-page-states ----
// One `test(` line a case: this case reads each panel's state cases from those lines of the two files' text.
test('v2 page: every panel of the list has its four state cases, each on its own test line, in ct2-page-panels or ct2-page-states', async () => {
  const named = new Map();
  const ran = [];
  for (const f of ['dashboard-view.ct2-page-panels.test.mjs', 'dashboard-view.ct2-page-states.test.mjs']) {
    const file = new URL(f, import.meta.url);
    const names = await caseNames(file.href);
    ran.push(...names);
    const src = fs.readFileSync(file, 'utf8');
    for (const [, id, says, key, arg, drawn] of src.matchAll(/^test\('([a-z0-9]+): ([a-z ]+)', \(\) => assert\.equal\(panelState\.([a-z]+)\('([a-z0-9]+)'\), '([a-z]+)'\)\);$/gm)) {
      assert.equal(PANEL_STATES[key], says, `${f}: "${id}: ${says}" runs the ${key} case`);
      assert.equal(arg, id, `${f}: "${id}: ${says}" runs on ${id}`);
      assert.equal(drawn, PANEL_DRAWN[key], `${f}: "${id}: ${says}" asserts the state the ${key} case leaves`);
      assert.ok(!named.has(`${id}:${key}`), `${id}: ${says} is named once`);
      named.set(`${id}:${key}`, f);
    }
  }
  assert.deepEqual([...named.keys()].sort(), LIST.flatMap((id) => Object.keys(PANEL_STATES).map((k) => `${id}:${k}`)).sort());
  // The two files, loaded, register each panel's four cases once between them.
  for (const id of LIST) for (const says of Object.values(PANEL_STATES)) {
    assert.equal(ran.filter((n) => n === `${id}: ${says}`).length, 1, `"${id}: ${says}" is registered once`);
  }
});
test('machine: with data', () => assert.equal(panelState.data('machine'), 'ready'));
test('machine: empty', () => assert.equal(panelState.empty('machine'), 'empty'));
test('machine: failed to load', () => assert.equal(panelState.failed('machine'), 'error'));
test('machine: draws from its own part alone', () => assert.equal(panelState.own('machine'), 'ready'));
test('board: with data', () => assert.equal(panelState.data('board'), 'ready'));
test('board: empty', () => assert.equal(panelState.empty('board'), 'empty'));
test('board: failed to load', () => assert.equal(panelState.failed('board'), 'error'));
test('board: draws from its own part alone', () => assert.equal(panelState.own('board'), 'ready'));
test('rules: with data', () => assert.equal(panelState.data('rules'), 'ready'));
test('rules: empty', () => assert.equal(panelState.empty('rules'), 'empty'));
test('rules: failed to load', () => assert.equal(panelState.failed('rules'), 'error'));
test('rules: draws from its own part alone', () => assert.equal(panelState.own('rules'), 'ready'));
test('needs: with data', () => assert.equal(panelState.data('needs'), 'ready'));
test('needs: empty', () => assert.equal(panelState.empty('needs'), 'empty'));
test('needs: failed to load', () => assert.equal(panelState.failed('needs'), 'error'));
test('needs: draws from its own part alone', () => assert.equal(panelState.own('needs'), 'ready'));
test('belt: with data', () => assert.equal(panelState.data('belt'), 'ready'));
test('belt: empty', () => assert.equal(panelState.empty('belt'), 'empty'));
test('belt: failed to load', () => assert.equal(panelState.failed('belt'), 'error'));
test('belt: draws from its own part alone', () => assert.equal(panelState.own('belt'), 'ready'));
test('belt3d: with data', () => assert.equal(panelState.data('belt3d'), 'ready'));
test('belt3d: empty', () => assert.equal(panelState.empty('belt3d'), 'empty'));
test('belt3d: failed to load', () => assert.equal(panelState.failed('belt3d'), 'error'));
test('belt3d: draws from its own part alone', () => assert.equal(panelState.own('belt3d'), 'ready'));
