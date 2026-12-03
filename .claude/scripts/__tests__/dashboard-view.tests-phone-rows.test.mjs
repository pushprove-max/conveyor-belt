// SPDX-License-Identifier: Apache-2.0
// The Tests table on a phone (issue 2679): app.css hides its head row and shows each file as a block, so each figure
// shows under its heading (data-label), each long Status note is cut at 2 lines with the whole text in its title, and
// a Sort select over the table sorts in place of the hidden headings. Shared setup: dashboard-view.helpers.mjs
// (TA.snap(): the Tests part's three timed files).
import assert from 'node:assert/strict';
import { boot, deliver, act, cases, cssAt, TA } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const { MERGE, snap, tp, rowOf, open } = TA;
const WHOLE = 'conveyor/conveyor.test.sh';
const show = (d = snap()) => { const w = boot({ tab: 'tests' }); deliver(w, d); return w; };
const names = (w) => Array.from(tp(w).querySelectorAll('.tests-row'), (r) => r.dataset.file);
// The headings of the table's columns, in order, as its head row draws them from COLS (panels/tests.js).
const heads = (w) => Array.from(tp(w).querySelectorAll('.tests-table thead .tests-sort'), (b) => b.getAttribute('aria-label').replace(/^Sort by /, ''));

// Bug it catches: with the head row hidden on a phone, a figure cell with no data-label, or with another column's,
// shows a bare number, or one under the wrong name.
test('Tests on a phone: each figure cell of a file row has its column\'s heading as data-label', () => {
  const w = show(), row = rowOf(w, MERGE), cells = Array.from(row.children);
  assert.deepEqual(heads(w).slice(1, -1), ['CPU s now', 'Median', 'Against its median', 'Last runs', 'Clock / CPU', 'Runs', 'Last run took', 'Caught', 'Mutants caught']);
  assert.deepEqual(cells.slice(1, -1).map((td) => td.dataset.label), heads(w).slice(1, -1), `the figure cells of ${MERGE}`);
});

// Bug it catches: a long Status note (here a wholeOnly file's cost sentence) ran to 15 lines or more in a phone's
// narrow column. Its class must be the one app.css cuts at 2 lines on a phone only, and its title the whole text.
// TA.snap() with a wholeOnly file, WHOLE, whose Status has a long note: what a change to it costs.
function withWhole() {
  const d = snap(), t = d.panels.tests.data.tests, base = t.files.find((x) => x.file === MERGE);
  t.suite = { time: '2026-11-16T03:00:00Z', cpu: 812.4 };
  t.files.push({ ...base, file: WHOLE, wholeOnly: true, slower: false, hollow: null, waits: null });
  return show(d);
}
test('Tests on a phone: a long status note carries the clamp class and its title holds the whole text', () => {
  const note = rowOf(withWhole(), WHOLE).querySelector('.tests-whole-cost');
  assert.ok(note.textContent.length > 80, `a note long enough to run past 2 lines: ${note.textContent}`);
  assert.ok(note.classList.contains('tests-clamp'), `the note's classes: ${note.className}`);
  assert.equal(note.title, note.textContent, 'the title holds the whole text');
  // jsdom lays nothing out, so no line can be counted: this reads the rule that cuts the note at each width.
  const clamp = (width) => /\.tests-files \.tests-table \.tests-clamp \{[^}]*-webkit-line-clamp: 2;/.test(cssAt(width));
  assert.equal(clamp(390), true, 'the note is cut at 2 lines on a 390px phone');
  assert.equal(clamp(1024), false, 'the note is whole on a 1024px tablet');
});

// TA.snap() with MERGE given a proxy check line whose why has a code span, and an issue, so a note sits between chips.
const WHY = 'it waits for `git worktree remove` to end';
function withProxy() {
  const d = snap(), f = d.panels.tests.data.tests.files.find((x) => x.file === MERGE);
  f.proxy = [{ line: 133, kind: 'polls', text: 'until git worktree list', why: WHY }];
  f.issue = 2600;
  return show(d);
}
// Bug it catches: the phone's layout of the notes changed the desktop and tablet Status too, where a proxy line's why
// must still follow its chip in the same wrapping group, ahead of the issue link. Only the phone rule moves the notes
// under the chips (order), and jsdom lays nothing out, so the rule is read at each width.
test('Tests: a status note keeps its place after its chip on a desktop, and goes under the chips on a phone only', () => {
  const chips = rowOf(withProxy(), MERGE).querySelector('.tests-status .rules-marks'), note = chips.querySelector('.tests-proxy-why');
  assert.ok(note, `a proxy note among the chips of ${MERGE}: ${chips.textContent}`);
  assert.ok(note.previousElementSibling.classList.contains('tests-proxy'), `the note before it: ${note.previousElementSibling.className}`);
  assert.ok(note.nextElementSibling, `a chip after the note (the issue link): ${chips.textContent}`);
  const under = (width) => /\.tests-files \.tests-table \.tests-clamp \{[^}]*order: 1;[^}]*flex: 0 0 100%;/.test(cssAt(width));
  assert.equal(under(390), true, 'the notes go under the chips on a 390px phone');
  assert.equal(under(1024), false, 'the notes stay in place on a 1024px tablet');
});

// Bug it catches: a note was drawn as plain text, so its backticks showed in place of a code span, in the row and in
// the open file's Overview.
test('Tests: a status note shows its code as a code span, in the row and in the Overview', () => {
  const w = withProxy(), cut = rowOf(w, MERGE).querySelector('.tests-proxy-why');
  const whole = open(w, MERGE).querySelector('.tests-overview .tests-notes-whole .tests-proxy-why');
  for (const [where, el] of [['row', cut], ['Overview', whole]]) {
    assert.equal(el.querySelector('code') && el.querySelector('code').textContent, 'git worktree remove', `the ${where} note of ${MERGE} for the why "${WHY}": ${el.innerHTML}`);
    assert.ok(!el.textContent.includes('`'), `the ${where} note of ${MERGE} shows no backticks: ${el.textContent}`);
  }
  assert.equal(cut.title, cut.textContent, 'the title holds the whole text, as shown');
});

// Bug it catches: a phone cuts a note at 2 lines and has no hover for its title, so the rest of it could be read
// nowhere: the open row's Overview shows each note whole, with no cut.
test('Tests on a phone: the Overview of an open file shows its cut status notes whole', () => {
  const w = withWhole(), cut = Array.from(rowOf(w, WHOLE).querySelectorAll('.tests-clamp'), (s) => s.textContent);
  const whole = open(w, WHOLE).querySelector('.tests-overview .tests-notes-whole');
  assert.ok(whole, `the Overview of ${WHOLE} has its notes`);
  assert.ok(cut.length >= 2 && cut.some((x) => x.startsWith('A change to it is tested only')), `the cut notes of ${WHOLE}: ${cut.join(' | ')}`);
  assert.deepEqual(Array.from(whole.children, (p) => p.textContent), cut, `the notes in the Overview of ${WHOLE}`);
  assert.equal(whole.querySelector('.tests-clamp'), null, 'no note in the Overview is cut');
});

// Bug it catches: the head row is hidden on a phone, so with no other way to sort, the table could not be sorted there;
// a select that sorted in its own way would show another order than the headings do.
test('Tests on a phone: a column chosen in the Sort select sorts the rows as a click on its heading does', () => {
  const byHead = show(), w = show(), sel = act(tp(w), 'sort-pick'), before = names(w);
  act(tp(byHead), 'sort-median').click();
  assert.equal(sel.value, '', 'no column picked before a sort');
  sel.value = 'median';
  sel.dispatchEvent(new w.Event('change'));
  assert.notDeepEqual(names(byHead), before, 'a click on Median changes the order');
  assert.deepEqual(names(w), names(byHead), 'the rows sorted by Median in the select, as by its heading');
  assert.equal(act(tp(w), 'sort-pick').value, 'median', 'the select shows Median after the draw');
});

// Bug it catches: a select fires no change when its column is picked again, so on a phone a sort could not be reversed
// as a second click on its heading reverses it. Reverse does that.
test('Tests on a phone: Reverse after a column picked in the Sort select sorts as a second click on its heading does', () => {
  const byHead = show(), w = show(), sel = act(tp(w), 'sort-pick');
  assert.equal(act(tp(w), 'sort-flip').disabled, true, 'Reverse is disabled with no sort picked');
  act(tp(byHead), 'sort-median').click();
  const once = names(byHead);
  act(tp(byHead), 'sort-median').click();
  sel.value = 'median';
  sel.dispatchEvent(new w.Event('change'));
  act(tp(w), 'sort-flip').click();
  assert.notDeepEqual(names(byHead), once, 'a second click on Median reverses the order');
  assert.deepEqual(names(w), names(byHead), 'Median picked, then Reverse: the order of two clicks on its heading');
});

// Bug it catches: the head row, hidden on a phone, held the only checkbox that selects every file that matches.
test('Tests on a phone: the bar over the table has the checkbox that selects every file that matches', () => {
  const w = show(), all = act(tp(w), 'select-pick');
  assert.ok(all.closest('.tests-sort-pick'), 'the checkbox is in the phone bar, not the hidden head row');
  all.click();
  assert.deepEqual(Array.from(tp(w).querySelectorAll('.tests-row [data-act="select"]'), (c) => c.checked), [true, true, true], 'each row is selected');
  assert.equal(act(tp(w), 'select-pick').checked, true, 'the bar\'s checkbox shows all selected');
});
