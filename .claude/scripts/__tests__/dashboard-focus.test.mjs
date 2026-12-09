// SPDX-License-Identifier: Apache-2.0
// The Board's two focus helpers (focus.js: DASH_FOCUS, and each panel's ctx) and the lint rule that refuses a bare
// focus call in the Board's files (eslint.config.js, no-restricted-syntax). Bug they catch: a focus call made while
// the page draws or refreshes, with no preventScroll, scrolled the page to the element, so on a phone the page jumped
// at each redraw.
import assert from 'node:assert/strict';
import path from 'node:path';
import { JSDOM } from 'jsdom';
import { ESLint } from 'eslint';
import { cases, read, VIEW } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const ROOT = path.join(VIEW, '..', '..');

// focus.js run alone in a page with one button; each focus call on it is kept with its options, as JSON: the options
// object is made in the page's own realm, which deepEqual does not take as equal to one made here.
function page() {
  const w = new JSDOM('<button id="b">B</button>', { runScripts: 'outside-only' }).window;
  w.eval(read('focus.js'));
  const b = w.document.getElementById('b'), calls = [], own = b.focus.bind(b);
  b.focus = (...a) => { calls.push(JSON.stringify(a)); own(...a); };
  return { w, b, calls };
}

// Bug it catches: a list's "N more" button (parts/app-facts.js) put the focus on the first link it opened with no
// scroll (focusQuiet), so on a narrow Board that link sat below the window, out of sight: the press is a move the user
// asked for (focusInto). app-facts.js runs with a stub of the app it is given: no Board need boot for one button.
test('the "N more" button of a list of names moves the focus to the first name it opened and lets the page scroll', () => {
  const { w } = page();
  const app = {
    h: (tag, cls, text) => { const e = w.document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; },
    bind: (f) => f(), edited: (_list, f) => f(), findingText: {},
  };
  w.DASH_APP = { core: (fn) => fn(app) };
  w.eval(read('parts/app-facts.js'));
  const links = ['a', 'b', 'c', 'd', 'e'].map((x) => { const a = w.document.createElement('a'); a.href = `#${x}`; a.textContent = x; return a; });
  const list = app.findingText.names(links, null, null, 'here');
  w.document.body.append(list);
  const calls = [], own = w.HTMLElement.prototype.focus;
  w.HTMLElement.prototype.focus = function (...a) { calls.push([this, JSON.stringify(a)]); return own.apply(this, a); };
  try { list.querySelector('.fact-more').click(); } finally { w.HTMLElement.prototype.focus = own; }
  assert.equal(w.document.activeElement, links[3], 'the focus is on the first name the button opened');
  assert.deepEqual(calls.map(([el, a]) => [el.textContent, a]), [['d', '[]']], 'focused with no preventScroll');
});

// Bug it catches: a list's key held the shown text of a list inside one of its names (a card's slices), "3 more"
// included, so opening that inner list changed the outer key and the next redraw drew the outer list closed.
test('opening a list inside an open list of names keeps the outer list open at the next redraw', () => {
  const { w } = page();
  const app = {
    h: (tag, cls, text) => { const e = w.document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; },
    bind: (f) => f(), edited: (_list, f) => f(), findingText: {},
  };
  w.DASH_APP = { core: (fn) => fn(app) };
  w.eval(read('parts/app-facts.js'));
  // Five waits, each with five slices of its own in a list of its place: the outer list and #4's inner list.
  const draw = () => app.findingText.names([1, 2, 3, 4, 5], null, (n) => {
    const s = w.document.createElement('span');
    s.append(`#${n} `, app.findingText.names([1, 2, 3, 4, 5].map((k) => `#${n}${k}`), null, null, `slices of ${n}`));
    return s;
  }, 'waits');
  const first = draw();
  w.document.body.append(first);
  first.querySelector(':scope > .fact-more').click();
  const four = [...first.children].find((x) => x.textContent.startsWith('#4 '));
  four.querySelector('.fact-more').click();
  const again = draw();
  assert.equal(again.querySelector(':scope > .fact-more'), null, 'the outer list is drawn open');
  const fourAgain = [...again.children].find((x) => x.textContent.startsWith('#4 '));
  assert.ok(fourAgain && !fourAgain.querySelector('.fact-more'), "#4's slice list is drawn open too");
});

// Bug it catches: a refresh that drew a card's tags anew (renew, parts/app-parts.js: its priority chip changed, P2 to
// P1) put the tags in place of the old ones and left the focus on nothing, so the name the "N more" press had focused
// lost it. The focus goes to the name at its place in the new tags, and the list stays open.
test('a part drawn anew by renew keeps the focus on the name at its place in an opened list', () => {
  const { w } = page();
  const app = {
    h: (tag, cls, text) => { const e = w.document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; },
    bind: (f) => f(), findingText: {},
  };
  w.DASH_APP = { core: (fn) => Object.assign(app, fn(app)) };
  w.eval(read('parts/app-facts.js'));
  w.eval(read('parts/app-parts.js'));
  const tags = (p) => {
    const t = app.h('div', 'board-tags');
    t.append(app.h('span', 'chip', p), app.findingText.names('issue', ['#1', '#2', '#3', '#4', '#5'], (i) => `#i${i}`, '#30 split'));
    return t;
  };
  const row = app.h('div', 'board-card');
  row.append(tags('P2'));
  app.marked(row);
  w.document.body.append(row);
  row.querySelector('.fact-more').click();
  assert.equal(w.document.activeElement.textContent, '#4', 'the press focused the first name it opened');
  const fresh = app.h('div', 'board-card');
  fresh.append(tags('P1'));
  app.renew(row, fresh);
  assert.equal(row.querySelector('.chip').textContent, 'P1', 'the tags were drawn anew');
  assert.equal(row.querySelector('.fact-more'), null, 'the list stays open');
  assert.equal(w.document.activeElement, row.querySelectorAll('.fact-names a')[3], 'the focus is on #4 of the new tags');
});

// Bug it catches: focusQuiet without preventScroll scrolls the page at a redraw; focusInto with it leaves a move the
// user asked for (a jump to a row) out of sight. A missing element (a row that a draw took out) must not throw.
test('focusQuiet focuses with no scroll, focusInto lets the page scroll, and each does nothing for a missing element', () => {
  const { w, b, calls } = page(), F = w.DASH_FOCUS;
  F.focusQuiet(b);
  assert.deepEqual(calls, ['[{"preventScroll":true}]'], 'focusQuiet passes preventScroll: true');
  assert.equal(w.document.activeElement, b, 'focusQuiet puts the keyboard on the element');
  b.blur();
  F.focusInto(b);
  assert.deepEqual(calls.slice(1), ['[]'], 'focusInto passes no option, so the page scrolls to the element');
  assert.equal(w.document.activeElement, b, 'focusInto puts the keyboard on the element');
  for (const none of [null, undefined]) {
    assert.doesNotThrow(() => F.focusQuiet(none), `focusQuiet(${none})`);
    assert.doesNotThrow(() => F.focusInto(none), `focusInto(${none})`);
  }
  assert.equal(calls.length, 2, 'a missing element makes no focus call');
});

// Bug it catches: with no rule, a bare focus call lands in a Board file and the page jumps at a redraw; a rule that
// also hit the helpers' own file or a test file would refuse the one place that must call focus(). A rule that reads
// only the dotted name lets el['focus']() and el[`focus`]() through, which focus the same way.
test('the lint refuses a bare focus call in a Board file, not in focus.js or a test file', async () => {
  const lint = new ESLint({ cwd: ROOT });
  const code = "(function () {\n  'use strict';\n  document.body.focus();\n  document.body['focus']();\n  document.body[`focus`]();\n}());\n";
  const found = async (file) => (await lint.lintText(code, { filePath: path.join(ROOT, file), warnIgnored: false }))
    .flatMap((r) => r.messages).filter((m) => m.ruleId === 'no-restricted-syntax').map((m) => [m.line, m.message]);
  const msg = 'Use ctx.focusQuiet(el), or ctx.focusInto(el) for a move the user asked for';
  assert.deepEqual(await found('.claude/dashboard/parts/a-part.js'), [[3, msg], [4, msg], [5, msg]], 'a Board part');
  assert.deepEqual(await found('.claude/dashboard/focus.js'), [], 'the helpers\' own file');
  assert.deepEqual(await found('.claude/scripts/__tests__/a-file.test.mjs'), [], 'a test file');
});
