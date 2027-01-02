// SPDX-License-Identifier: Apache-2.0
// The plain-data rules of parts/app-parts.js, run with no page: waitLine(), the shared Wait-line helper for the Board
// and Rules panels.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readdirSync, readFileSync, statSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';

const VIEW = fileURLToPath(new URL('../../dashboard', import.meta.url));
const read = (f) => readFileSync(path.join(VIEW, f), 'utf8');
const dashFiles = () => readdirSync(VIEW, { recursive: true })
  .map((f) => f.replaceAll(path.sep, '/'))
  .filter((f) => !f.startsWith('vendor/') && statSync(path.join(VIEW, f)).isFile());

test('a visible approval mark must not hide the title ID chip or leave the place in the claim', () => {
  const app = { bind: (fn) => fn(), chip: (text) => ({ text, dataset: {} }),
    h: (tag, cls, text) => ({ cls, text }), fill: (el, text) => ({ ...el, text }) };
  const window = { EventTarget: class {}, DASH_APP: { core: (fn) => Object.assign(app, fn(app)) } };
  vm.runInNewContext(read('parts/app-parts.js'), { window, document: { addEventListener() {} } });
  const title = { textContent: '[P1] [visible-unapproved] [E3] a.txt:2 Table omits this.',
    children: [], querySelectorAll: () => [], replaceChildren(...nodes) { this.children = nodes; } };
  app.findingTitle(title);
  assert.deepEqual(title.children.filter((c) => c.text).map((c) => c.text), ['P1', 'E3', 'Table omits this.', 'a.txt:2']);
});

// Bug it catches: Board and Rules each duplicated wait/clearWait and the Wait string literal instead of sharing one
// DASH_APP.waitLine helper, so wording or kept-Undo changes could drift between panels.
test('app-parts: waitLine shares the Wait text, preserves Undo across repeated waits, and clears via clear(where)', async () => {
  const ctlOut = new Set();
  const win = {
    EventTarget: { prototype: { addEventListener() {}, removeEventListener() {} } },
    Element: function Element() {},
    DASH_APP: {
      core: (fn) => fn({ bind() {} }),
      control: { out: (r) => ctlOut.has(r) },
    },
  };
  vm.runInNewContext(read('parts/app-parts.js'), { window: win, document: { addEventListener() {} } });
  const { waitLine } = win.DASH_APP;
  assert.equal(typeof waitLine, 'function', 'DASH_APP.waitLine must be exposed by parts/app-parts.js');
  assert.equal(waitLine.text, 'Wait: the build machine did not answer the last change yet.');

  const S = { d: { repo: 'sample' }, from: 'board', said: null, out: new Set() };
  let guardSay = false;
  const cleared = [];
  const say = (text, undo, where = S.from, repo = S.d && S.d.repo) => {
    if (guardSay) return;
    S.said = { text, undo: undo || null, where, repo };
  };
  const { wait, clearWait } = waitLine(S, say, (where) => cleared.push(where));

  const undoFn = () => {};
  say('Done. The Board shows it in about a minute.', undoFn, 'board', 'sample');
  ctlOut.add('sample');
  assert.equal(await wait(), false);
  assert.equal(S.said.text, waitLine.text);
  assert.equal(S.said.undo, undoFn);
  assert.equal(S.said.waiting, 'sample');
  assert.equal(S.said.was, 'Done. The Board shows it in about a minute.');
  // Second wait while already waiting keeps the original `was`, not the Wait text.
  assert.equal(await wait('sample'), false);
  assert.equal(S.said.was, 'Done. The Board shows it in about a minute.');
  assert.equal(S.said.undo, undoFn);

  // clearWait ignores another repo and stays waiting while control.out or S.out is still active.
  clearWait('other');
  assert.equal(S.said.waiting, 'sample');
  clearWait('sample');
  assert.equal(S.said.waiting, 'sample', 'stays waiting while control.out(sample) is true');
  ctlOut.delete('sample');
  S.out.add('sample');
  clearWait('sample');
  assert.equal(S.said.waiting, 'sample', 'stays waiting while S.out has sample');
  S.out.delete('sample');
  clearWait('sample');
  assert.equal(S.said.text, 'Done. The Board shows it in about a minute.');
  assert.equal(S.said.undo, undoFn);
  assert.equal(S.said.waiting, undefined);

  // Without an Undo (or on a different panel), wait() drops the other panel's Undo and clearWait() calls clear(where).
  S.from = 'board-loop';
  assert.equal(await wait('sample'), false);
  assert.equal(S.said.undo, null);
  assert.equal(S.said.was, '');
  clearWait('sample');
  assert.equal(S.said, null);
  assert.deepEqual(cleared, ['board-loop']);

  // When say() declines to overwrite S.said (e.g. another repo's line kept on screen), S.said is not mutated.
  say('Widgetshop done.', undoFn, 'board', 'widgetshop');
  S.from = 'board';
  guardSay = true;
  assert.equal(await wait('sample'), false);
  assert.equal(S.said.text, 'Widgetshop done.');
  assert.equal(S.said.waiting, undefined);
});

// Bug it catches (F1): the "build machine did not answer" wording was duplicated as local NO_ANSWER constants in three
// parts and typed inline across nine more files, so a wording change could drift. Source files are scanned because no
// single runtime test can catch a future inline copy added to another dashboard file.
test('app.js: DASH_APP.NO_ANSWER is the single source of the no-answer wording across the dashboard', async () => {
  const win = { document: {} };
  win.window = win;
  vm.runInNewContext(read('app-shared.js') + read('app.js'), win);
  const expected = 'the build machine did not answer. Make sure that it is on. Then try again';
  assert.equal(win.DASH_APP.NO_ANSWER, expected, 'app.js exposes canonical DASH_APP.NO_ANSWER');

  // Verify heals-check.js reads window.DASH_APP.NO_ANSWER at call time instead of a local copy.
  const parts = {};
  const checkWin = { DASH_APP: { part: (name, fn) => { parts[name] = fn; }, NO_ANSWER: 'custom-no-answer' } };
  vm.runInNewContext(read('parts/heals-check.js'), { window: checkWin });
  const S = {
    busy: false,
    note: '',
    ctx: { post: () => Promise.reject(new Error('offline')), refusal: (s) => s, redraw() {} },
  };
  const chk = parts['heals-check']({ S });
  await chk.post('heals-check', [], 'sample', 'Not started');
  assert.equal(S.note, 'Not started: custom-no-answer', 'heals-check post() reads DASH_APP.NO_ANSWER dynamically');

  // Guard every file under .claude/dashboard/ so no inline copy or local NO_ANSWER constant slips back in.
  const copies = dashFiles().filter((f) => f !== 'app.js' && read(f).includes(expected));
  assert.deepEqual(copies, [], 'literal no-answer wording must appear only in app.js');
  for (const partFile of ['parts/heals-check.js', 'parts/heals-codeaudit.js', 'parts/heals-ssot.js', 'parts/release-notes.js']) {
    assert.doesNotMatch(read(partFile), /\bconst\s+NO_ANSWER\b/, `${partFile} must not declare its own NO_ANSWER`);
  }
});

// Bug it catches (F2): parts/board-rows.js declared its own const MOTION_MS = 260 instead of reading DASH_APP.MOTION_MS
// from app.js, so changing app.js's animation length left board card glides behind. Source files are also scanned
// because a dead local const MOTION_MS in another file would not be caught by calling glide() alone.
test('app.js: board-rows.js glide() reads DASH_APP.MOTION_MS instead of defining a local MOTION_MS', () => {
  const win = { document: {} };
  win.window = win;
  vm.runInNewContext(read('app-shared.js') + read('app.js'), win);
  assert.equal(win.DASH_APP.MOTION_MS, 260, 'app.js exposes canonical DASH_APP.MOTION_MS');

  const parts = {}, timers = [];
  const rowWin = {
    DASH_APP: { part: (name, fn) => { parts[name] = fn; }, MOTION_MS: 185 },
    setTimeout: (fn, ms) => { timers.push({ fn, ms }); return timers.length; },
  };
  vm.runInNewContext(read('parts/board-rows.js'), { window: rowWin, WeakMap });
  const { boxes, glide } = parts['board-rows']({ S: { d: { repo: 'sample' } } });

  const colA = { dataset: { col: 'held' } }, colB = { dataset: { col: 'queue' } };
  let col = colA, top = 0;
  const card = {
    dataset: { issue: '42' },
    style: { transition: '', transform: '' },
    classList: { add() {} },
    closest: (sel) => (sel === '.board-col' ? col : null),
    getBoundingClientRect: () => ({ left: 0, top }),
  };
  const el = { querySelectorAll: () => [card], offsetWidth: 0 };
  const before = boxes(el, true);
  col = colB; top = 80;
  glide(el, before, false);

  assert.equal(card.style.transition, 'transform 185ms cubic-bezier(.2,.7,.2,1)', 'glide() uses DASH_APP.MOTION_MS for transition duration');
  assert.equal(timers.length, 1);
  assert.equal(timers[0].ms, 205, 'glide() clears transition after DASH_APP.MOTION_MS + 20');
  timers[0].fn();
  assert.equal(card.style.transition, '', 'cleanup timer clears transition');

  const motionDefs = dashFiles().filter((f) => /\bconst\s+MOTION_MS\b/.test(read(f)));
  assert.deepEqual(motionDefs, ['app.js'], 'const MOTION_MS must be defined only in app.js');
});

// Bug it catches (F2): panels/board.js and panels/rules.js each declared their own const DEPENDS_MAX = 20 instead of
// reading window.DASH_APP.DEPENDS_MAX from app.js, so changing the limit in one panel left the other out of sync.
// Source files are scanned because a dead local const DEPENDS_MAX in a panel file would not be caught by calling app.js alone.
test('app.js: DASH_APP.DEPENDS_MAX is the single browser definition across dashboard files', () => {
  const win = { document: {} };
  win.window = win;
  vm.runInNewContext(read('app-shared.js') + read('app.js'), win);
  assert.equal(win.DASH_APP.DEPENDS_MAX, 20, 'app.js exposes canonical DASH_APP.DEPENDS_MAX');
  const depDefs = dashFiles().filter((f) => /\bconst\s+DEPENDS_MAX\b/.test(read(f)));
  assert.deepEqual(depDefs, ['app.js'], 'const DEPENDS_MAX must be defined only in app.js');
  for (const panelFile of ['panels/board.js', 'panels/rules.js']) {
    assert.match(read(panelFile), /DEPENDS_MAX:\s*window\.DASH_APP\.DEPENDS_MAX/, `${panelFile} must share window.DASH_APP.DEPENDS_MAX`);
  }
});

// Bug it catches: the 5000 ms default confirmation duration was duplicated across app.js, panels/board.js,
// panels/rules.js, parts/rules-automations.js, parts/units-actions.js, and hooks/units-actions.tsx, so changing it drifted.
test('app-shared.js: DASH_SHARED.ARM_MS is the single default confirmation duration for twice() and consumers', () => {
  const now = 100000;
  const timers = [];
  const win = {
    document: {},
    setTimeout: (fn, ms) => { timers.push({ fn, ms, cleared: false }); return timers.length; },
    clearTimeout: (id) => { if (timers[id - 1]) timers[id - 1].cleared = true; },
  };
  const sandbox = { window: win, Date: { now: () => now } };
  vm.runInNewContext(read('app-shared.js'), sandbox);
  assert.equal(sandbox.DASH_SHARED.ARM_MS, 5000, 'app-shared.js sets globalThis.DASH_SHARED.ARM_MS');
  assert.equal(win.DASH_SHARED.ARM_MS, 5000, 'app-shared.js sets window.DASH_SHARED.ARM_MS when window !== globalThis');

  win.DASH_SHARED = Object.freeze({ ...win.DASH_SHARED, ARM_MS: 3200 });
  vm.runInNewContext(read('app.js'), { ...sandbox, window: win, document: win.document });
  const listeners = {};
  const attrs = new Map();
  const node = (text) => ({ text, cloneNode: () => node(text) });
  const btn = {
    childNodes: [node('Stop')],
    dataset: {},
    disabled: false,
    isConnected: true,
    classList: { add() {} },
    getAttribute: (k) => (attrs.has(k) ? attrs.get(k) : null),
    setAttribute: (k, v) => attrs.set(k, v),
    replaceChildren() {},
    addEventListener: (ev, fn) => { (listeners[ev] ||= []).push(fn); },
  };
  let fired = 0, twice;
  win.DASH_APP.core((a) => { ({ twice } = a); return {}; });
  twice(btn, 'final', 'Confirm', () => { fired += 1; });
  const click = () => listeners.click.forEach((fn) => fn({ currentTarget: btn }));

  click();
  assert.equal(btn.dataset.armEnd, String(now + 3200), 'twice() arms using window.DASH_SHARED.ARM_MS');
  assert.equal(timers[0].ms, 3200, 'twice() expiry timer uses window.DASH_SHARED.ARM_MS');
  timers[0].fn();
  assert.equal(btn.dataset.armed, undefined, 'expiry clears data-armed');
  click();
  assert.equal(fired, 0, 'click after expiry re-arms instead of firing');
  click();
  assert.equal(fired, 1, 'second click within window fires');

  // Source files are scanned because a dead local default constant in another file is not caught by calling twice() alone.
  const fiveSecDefs = dashFiles().filter((f) => f !== 'app-shared.js' && /\b(?:const|let|var)\s+ARM_MS\s*=\s*5000\b/.test(read(f)));
  assert.deepEqual(fiveSecDefs, [], 'default ARM_MS = 5000 must live only in app-shared.js');
  assert.match(read('panels/board.js'), /function\s+arm\([^)]*=\s*window\.DASH_SHARED\.ARM_MS\)/);
  assert.match(read('panels/rules.js'), /\bconst\s+ARM_MS\s*=\s*window\.DASH_SHARED\.ARM_MS\s*;/);
  assert.match(read('parts/rules-automations.js'), /sh\.ARM_MS/);
  assert.doesNotMatch(read('parts/units-actions.js'), /\b5000\b|within 5 seconds/);
  const hookSrc = readFileSync(new URL('../../../hooks/units-actions.tsx', import.meta.url), 'utf8');
  assert.match(hookSrc, /import '\.\.\/\.claude\/dashboard\/app-shared\.js'/);
  assert.doesNotMatch(hookSrc, /\bARM_MS\s*=\s*5000\b/);
});
