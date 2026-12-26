// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests › File Explorer (index.html), its table on a phone (issue 2679): ct-panels.css and ct-board.css hide its head row
// and show each file as a block, so each figure shows under its heading (data-label), each long Status note is cut at
// 2 lines with the whole text in its title, and a Sort select over the table sorts in place of the hidden headings.
// Also the selection bar's Bulk Optimize modal, closed by a redraw.
// Shared setup: dashboard-view.helpers.mjs (TA.snap(): the Tests part's three timed files) and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, act, cases, cssAt, settle, recordFocus, later, TA } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { MERGE, X, snap, tp, rowOf, open } = TA;
const WHOLE = 'conveyor/conveyor.test.sh';
const show = (d = snap()) => { const w = v2({ query: '?tab=tests&view=explorer' }); deliver(w, d); return w; };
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
// narrow column. Its class must be the one ct-board.css cuts at 2 lines on a phone only, and its title the whole text.
// TA.snap() with a wholeOnly file, WHOLE, whose Status has a long note: what a change to it costs.
// more: other fields of WHOLE.
function withWhole(more = {}) {
  const d = snap(), t = d.panels.tests.data.tests, base = t.files.find((x) => x.file === MERGE);
  t.suite = { time: '2026-11-16T03:00:00Z', cpu: 812.4 };
  t.files.push({ ...base, file: WHOLE, wholeOnly: true, slower: false, hollow: null, waits: null, ...more });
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
// nowhere: the open row's Overview shows each note whole, with no cut. WHOLE has a proxy line too, for two cut notes:
// its "Failed:" note is count tiles, never cut (fact-row), so the Overview shows it too, uncut in both places.
test('Tests on a phone: the Overview of an open file shows its cut status notes whole', () => {
  const w = withWhole({ proxy: [{ line: 133, kind: 'polls', text: 'until git worktree list', why: WHY }] });
  const cut = Array.from(rowOf(w, WHOLE).querySelectorAll('.tests-clamp'), (s) => s.textContent);
  const whole = open(w, WHOLE).querySelector('.tests-overview .tests-notes-whole');
  assert.ok(whole, `the Overview of ${WHOLE} has its notes`);
  assert.ok(cut.length >= 2 && cut.some((x) => x.startsWith('A change to it is tested only')), `the cut notes of ${WHOLE}: ${cut.join(' | ')}`);
  const notes = Array.from(whole.children).filter((p) => !p.classList.contains('fact-row'));
  assert.deepEqual(notes.map((p) => p.textContent), cut, `the notes in the Overview of ${WHOLE}`);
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

// Bug it catches: while a request waited for its answer, the phone's select-all checkbox was disabled, though the
// head row's one, which does the same, stayed usable. Run's answer is held, so the panel stays busy.
test('Tests on a phone: the bar\'s select-all checkbox stays usable while a Run waits for its answer', async () => {
  const w = show();
  act(rowOf(w, MERGE), 'select').click();
  w.reply = { ok: true, status: 200, text: () => new Promise(() => {}) };
  act(tp(w), 'bulk-run').click();
  await settle();
  assert.equal(act(tp(w), 'bulk-judge').disabled, true, 'the panel waits: Judge is disabled');
  assert.equal(act(tp(w), 'select-pick').disabled, false, 'the phone\'s select-all is not');
});

function selectedFiles() {
  const d = snap(), data = d.panels.tests.data.tests;
  const ids = Array.from({ length: 45 }, (_, i) => `t/run${i}.test.sh`);
  data.files = ids.map((file) => ({ ...data.files[0], file }));
  const w = show(d);
  act(tp(w), 'select-pick').click();
  w.posts.splice(0);
  return { w, ids };
}

test('Run keeps sending to the original project and counts replies after a project switch', async () => {
  const { w } = selectedFiles();
  let reply;
  w.reply = new Promise((resolve) => { reply = resolve; });
  act(tp(w), 'bulk-run').click();
  const other = snap();
  other.panels.tests.data.repo = 'other';
  next(w, other);
  assert.equal(tp(w).querySelector('.tests-selbar'), null, 'the new project cleared the old selection');
  w.reply = { ok: true, text: async () => 'sent' };
  reply(w.reply);
  await settle();
  assert.deepEqual(w.posts.filter((p) => p.body.action === 'testaction').map((p) => p.body.repo), ['sample', 'sample', 'sample']);
  assert.match(tp(w).querySelector('.tests-note').textContent, /45 of 45 taken/);
});

test('Mutation check preserves file order when each wave prepends and shows the whole queued count', async () => {
  const { w } = selectedFiles(), expected = names(w), queue = [];
  w.reply = { ok: true, text: async () => {
    const { action, args } = w.posts.at(-1).body;
    assert.equal(action, 'mutate');
    queue.unshift(...args);
    return `conveyor: mutation check asked of ${args.length} file(s), at the front of the idle queue.`;
  } };
  act(tp(w), 'bulk-mutate').click();
  await settle();
  assert.deepEqual(queue, expected);
  assert.match(tp(w).querySelector('.tests-said').textContent, /45 files/);
});

test('Optimize keeps edited unfiled issues and removes filed issues after a second-wave refusal', async () => {
  const { w } = selectedFiles();
  act(tp(w), 'bulk-optimize').click();
  const modal = w.document.querySelector('.tests-optimize-modal');
  const items = () => [...modal.querySelectorAll('.tests-preview[data-file]')];
  const before = items().map((el) => el.dataset.file);
  TA.type(act(items().at(-1), 'many-title'), 'Edited title');
  TA.type(act(items().at(-1), 'many-body'), 'Edited body');
  w.reply = { ok: true, text: async () => {
    w.reply = { ok: false, status: 409, text: async () => 'queue full' };
    return 'filed';
  } };
  act(modal, 'bulk-file').click();
  await settle();
  assert.equal(modal.hidden, false);
  assert.deepEqual(items().map((el) => el.dataset.file), before.slice(20));
  assert.equal(act(items().at(-1), 'many-title').value, 'Edited title');
  assert.equal(act(items().at(-1), 'many-body').value, 'Edited body');
  assert.match(modal.querySelector('.tests-refused').textContent, /queue full/);
});

for (const refuse of [false, true]) {
  test(`Run accepts 45 files and ${refuse ? 'stops on wave two with unfinished rows selected' : 'waits for each reply before sending the next wave'}`, async () => {
    const { w, ids } = selectedFiles();
    let reply;
    w.reply = new Promise((resolve) => { reply = resolve; });
    act(tp(w), 'bulk-run').click();
    const requests = () => w.posts.filter((p) => p.body.action === 'testaction').map((p) => p.body.args);
    const status = () => tp(w).querySelector('.tests-selbar-status').textContent;
    for (const [i, size] of (refuse ? [20, 20] : [20, 20, 5]).entries()) {
      await settle();
      assert.equal(requests().length, i + 1);
      const [verb, ...files] = requests()[i];
      assert.equal(verb, 'run');
      assert.equal(files.length, size);
      assert.ok(status().includes(`Wave ${i + 1} of 3…`), status());
      const ok = !refuse || i !== 1;
      reply({ ok, status: ok ? 200 : 409, text: async () => ok ? JSON.stringify({ results: files.map((file) => ({ file, id: '123456789abc' })) }) : 'queue full' });
      w.reply = new Promise((resolve) => { reply = resolve; });
    }
    await settle();
    const sent = requests().flatMap((args) => args.slice(1));
    if (refuse) {
      assert.equal(requests().length, 2);
      assert.match(status(), /20 of 45.*queue full/);
      const selected = Array.from(tp(w).querySelectorAll('.tests-row [data-act="select"]:checked'), (box) => box.closest('.tests-row').dataset.file);
      assert.deepEqual(selected.sort(), ids.filter((id) => !sent.slice(0, 20).includes(id)).sort());
    } else assert.deepEqual(sent.sort(), ids.sort());
  });
}

// Bug it catches: a tracked file with no timed run showed "Not timed yet" over every figure, its Mutants caught too,
// and sorted last by Mutants caught, though its mutation check was done. TA.snap()'s timed files have no check.
const UNTIMED = 't/untimed.test.sh';
function withUntimed() {
  const d = snap(), t = d.panels.tests.data.tests, base = t.files.find((x) => x.file === MERGE);
  t.files.push({ ...base, file: UNTIMED, runs: [], cpu: null, median: null, change: null, lastRun: null, timedRuns: 0, slower: false,
    mutation: { state: 'done', killed: 3, of: 4, at: '2026-11-20T10:00:00Z', sha: 'abcdef0123' } });
  return show(d);
}
test('Tests: a file never timed shows its Mutants caught, and sorts by it', () => {
  const w = withUntimed(), row = rowOf(w, UNTIMED);
  assert.equal(row.querySelector('.tests-untimed').textContent, 'Not timed yet', `the figures of ${UNTIMED}`);
  assert.equal(row.querySelector('td[data-label="Mutants caught"]').textContent, '3 / 4', `Mutants caught of ${UNTIMED}`);
  act(tp(w), 'sort-mutants').click();
  assert.equal(names(w)[0], UNTIMED, `the only file with a mutation check comes first by Mutants caught: ${names(w).join(', ')}`);
});

// Bug it catches: an Optimize card of no GitHub issue was keyed by its filing time, exact to the second only, so of
// two filed in the same second the newer took the older's row. Each has its own id in the snapshot.
test('Tests: two Optimize cards of no issue filed in one second have their own Timeline rows', () => {
  const d = snap(), at = '2026-11-20T10:00:00Z';
  const opt = (id) => ({ issue: null, time: at, state: 'open', reason: null, sha: null, landed: null, fix: null, into: [], before: null, after: null,
    since: null, sinceRuns: 0, mutantsBefore: null, mutantsAfter: null, card: null, name: 'No issue', id });
  d.panels.tests.data.tests.files.find((x) => x.file === MERGE).optimize = [opt('c2'), opt('c1')];
  const w = show(d), more = open(w, MERGE);
  act(more, 'tab-timeline').click();
  const keys = Array.from(open(w, MERGE).querySelectorAll('.tests-timeline .tests-tl-item[data-kind="optimize"]'), (li) => li.dataset.item);
  assert.deepEqual(keys, ['optimize|c2', 'optimize|c1'], `the Timeline keys of the two Optimize cards of ${MERGE}`);
});

// Bug it catches: Recent actions keyed an Optimize row by its issue, else its filing time (o.issue ?? o.time), so two
// cards of no issue filed in one second shared a row key and the newer took the older's row.
test('Tests: two Optimize cards of no issue filed in one second have their own Recent actions rows', () => {
  const d = snap(), at = '2026-11-20T10:00:00Z';
  const opt = (id) => ({ issue: null, time: at, state: 'open', reason: null, sha: null, landed: null, fix: null, into: [], before: null, after: null,
    since: null, sinceRuns: 0, mutantsBefore: null, mutantsAfter: null, card: null, name: 'No issue', id });
  d.panels.tests.data.tests.files.find((x) => x.file === MERGE).optimize = [opt('c2'), opt('c1')];
  const w = v2({ query: '?tab=tests&view=history' });
  deliver(w, d);
  const keys = Array.from(tp(w).querySelectorAll('.tests-results .tests-result-row[data-item^="optimize|"]'), (li) => li.dataset.item);
  assert.deepEqual(keys, [`optimize|c2|${MERGE}`, `optimize|c1|${MERGE}`], `the Recent actions keys of the two Optimize cards of ${MERGE}`);
});

// Bug it catches: Recent actions drew a running suite plan (file null) with the text "null" in its row and named its
// Stop button "Stop: Suite speed plan, null".
test('Tests: a running suite plan in Recent actions names no file', () => {
  const w = v2({ query: '?tab=tests&view=history' });
  deliver(w, snap({ acts: [TA.rec({ action: 'suite-plan', file: null })] }));
  const li = tp(w).querySelector(`.tests-results .tests-result-row[data-id="${TA.ID1}"]`);
  assert.equal(li.querySelector('[data-act="stop"]').getAttribute('aria-label'), 'Stop: Suite speed plan', 'its Stop button names the plan alone');
  assert.doesNotMatch(li.textContent, /null/, 'its row shows no "null"');
});

// Bug it catches: a snapshot that drops the last selected file clears Bulk Optimize's preview, and the redraw closed the
// modal with the focus back on Optimize with no preventScroll, so the page behind the backdrop jumped to the button.
test('Tests: a snapshot that drops the last selected file closes Bulk Optimize with no scroll of the page', () => {
  const d = snap(), w = show(d), doc = w.document;
  act(rowOf(w, MERGE), 'select').click();
  act(tp(w), 'bulk-optimize').click();
  const modal = doc.querySelector('.tests-optimize-modal');
  assert.equal(modal.hidden, false, 'Optimize opens its preview');
  const opener = act(tp(w), 'bulk-optimize');
  const t = d.panels.tests.data.tests;
  t.files = t.files.filter((f) => f.file !== MERGE);
  const calls = recordFocus(w, () => next(w, d));
  assert.equal(modal.hidden, true, 'the redraw closes the preview');
  assert.deepEqual(calls.filter(([el]) => el === opener).map(([, a]) => a), ['[{"preventScroll":true}]'], 'the focus goes back to Optimize with no scroll');
});

// Bulk Optimize's modal open on the files of d (each selected), and the issue box of file in it.
function optimizing(d, files) {
  const w = show(d);
  files.forEach((f) => act(rowOf(w, f), 'select').click());
  act(tp(w), 'bulk-optimize').click();
  const modal = w.document.querySelector('.tests-optimize-modal');
  return { w, modal, item: (f) => Array.from(modal.querySelectorAll('.tests-preview[data-file]')).find((x) => x.dataset.file === f), note: () => modal.querySelector('.tests-refused') };
}

// Bug it catches: Remove drew the preview again but not the note beside it, so after File refused a blank title the
// modal still asked to fix the title of the issue just removed.
test('Tests: Remove of the issue whose title File refused takes its error out of Bulk Optimize', () => {
  const { modal, item, note } = optimizing(snap(), [MERGE, X]);
  TA.type(act(item(MERGE), 'many-title'), '');
  act(modal, 'bulk-file').click();
  const input = `drafts ${MERGE} (title blank) and ${X}, File, then Remove ${MERGE}`;
  assert.match(note().textContent, new RegExp(`issue about ${MERGE} first`), `${input}: File says to fix ${MERGE}`);
  act(item(MERGE), 'many-remove').click();
  assert.equal(note().textContent, '', `${input}: no error is left of the issue removed`);
  assert.equal(note().hidden, true, `${input}: the error line is hidden`);
});

// Bug it catches: Ctrl+K while File waited for the build machine opened the command palette, which closed Bulk
// Optimize and hid its progress while the filing went on.
test('Tests: Ctrl+K while Bulk Optimize files keeps the modal open and opens no palette', () => {
  const { w, modal } = optimizing(snap(), [MERGE]);
  act(modal, 'bulk-file').click();
  assert.equal(modal.getAttribute('aria-busy'), 'true', 'File waits for the build machine');
  w.document.body.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'k', ctrlKey: true, bubbles: true, cancelable: true }));
  assert.equal(modal.hidden, false, 'Ctrl+K while filing: Bulk Optimize stays open');
  assert.equal(w.document.getElementById('cmdk').hidden, true, 'Ctrl+K while filing: the palette stays closed');
});

// Bug it catches: when the newest snapshot made the only file of the preview a runner (or the user removed the last
// draft), File took it out and the note or the preview heading still asked the user to edit and file with nothing left.
test('Tests: File with its only file now wholeOnly does not ask to file again', () => {
  const d = snap(), { w, modal, note } = optimizing(d, [MERGE]);
  d.panels.tests.data.tests.files.find((f) => f.file === MERGE).wholeOnly = true;
  next(w, d);
  act(modal, 'bulk-file').click();
  const input = `preview of ${MERGE}, a snapshot marks it wholeOnly, then File`;
  assert.match(note().textContent, /Nothing was filed\. No issue is left to file\./, `${input}: the note`);
  assert.doesNotMatch(note().textContent, /file it/, `${input}: the note asks to file nothing`);
  const head = modal.querySelector('.tests-selbar-preview > .board-head').textContent;
  assert.doesNotMatch(head, /Edit them|file them/, `${input}: the preview heading asks to file nothing`);
  assert.equal(act(modal, 'bulk-file').disabled, true, `${input}: File is disabled`);
  // Removing the only draft directly leaves no edit/file prompt either.
  const rm = optimizing(snap(), [MERGE]);
  act(rm.item(MERGE), 'many-remove').click();
  assert.doesNotMatch(rm.modal.querySelector('.tests-selbar-preview > .board-head').textContent, /Edit them|file them/);
});

// The Tests part of a window `width` px wide: index.html's stylesheets' rules at that width (cssAt) in a style element, so
// getComputedStyle gives what that width shows (jsdom lays nothing out, but it applies the rules).
const styled = (w, width) => { const s = w.document.createElement('style'); s.textContent = cssAt(width); w.document.head.append(s); return w; };
const style = (el) => el.ownerDocument.defaultView.getComputedStyle(el);
// TA.snap() with WALL, a file with clock times only (no CPU run): Wall only; `over` sets more of its fields.
const WALL = 'src/a.test.ts';
function withWall(over = {}) {
  const d = snap(), t = d.panels.tests.data.tests, base = t.files.find((x) => x.file === MERGE);
  t.files.push({ ...base, file: WALL, runs: [{ ...base.runs[0], cpu: null, sec: 4.2 }], cpu: null, median: null, change: null,
    lastRun: { sec: 4.2, cpu: null, clockPerCpu: null }, timedRuns: 0, slower: false, hollow: null, waits: null, ...over });
  return show(d);
}

// Bug it catches: the Overview's whole notes, there for a phone, showed on a desktop and a tablet too, so a Wall only
// file's reason showed twice in its Overview (the diagnosis and the notes).
test('Tests: the Overview shows the whole status notes on a phone only, and a Wall only reason once', () => {
  for (const width of [1024, 390]) {
    const w = styled(withWall(), width), ov = open(w, WALL).querySelector('.tests-overview');
    const notes = ov.querySelector('.tests-notes-whole'), why = rowOf(w, WALL).querySelector('.tests-wall-why').textContent;
    assert.equal(notes ? style(notes).display : 'none', width > 700 ? 'none' : 'flex', `the notes of ${WALL} at ${width}px: ${notes && notes.textContent}`);
    assert.equal(ov.textContent.split(why).length - 1, 1, `the Wall only reason "${why}" in the Overview of ${WALL} at ${width}px`);
  }
});
// Bug it catches: a file both wholeOnly and Wall only has the whole-suite sentence as its state, so dropping the Wall
// only note from the phone's Overview left its reason only in the row's clamped Status cell.
test('Tests on a phone: the Overview of a wholeOnly file that is Wall only keeps its Wall only reason whole', () => {
  const w = styled(withWall({ wholeOnly: true }), 390), ov = open(w, WALL).querySelector('.tests-overview');
  const why = rowOf(w, WALL).querySelector('.tests-wall-why').textContent, notes = ov.querySelector('.tests-notes-whole');
  assert.match(ov.querySelector('.tests-diag-state').textContent, /^This file runs only in whole-suite runs/, `the state of ${WALL}, wholeOnly and Wall only`);
  assert.equal(notes && notes.textContent.split(why).length - 1, 1, `the Wall only reason "${why}" in the Overview notes of ${WALL}: ${notes && notes.textContent}`);
});

// Bug it catches: no check held the phone's table form: its head row hidden and each file a grid of 3 figures a line.
// On a tablet the row must stay a table row: a check that only refused a 3-column grid passed a 2-column grid there.
test('Tests on a phone: the head row is hidden and each file row is a 3-column grid; a tablet keeps the table', () => {
  for (const width of [390, 1024]) {
    const w = styled(show(), width), head = tp(w).querySelector('.tests-table thead'), row = style(rowOf(w, MERGE));
    assert.equal(style(head).display === 'none', width <= 700, `the head row's display at ${width}px: ${style(head).display}`);
    const said = `the row of ${MERGE} at ${width}px: ${row.display}, ${row.gridTemplateColumns}`;
    if (width <= 700) assert.ok(row.display === 'grid' && /^repeat\(3,/.test(row.gridTemplateColumns), said);
    else assert.equal(row.display, 'table-row', said);
  }
});

// Bug it catches: a file with no CPU run left Last runs blank, so a phone showed its label with nothing under it.
test('Tests: a Wall only file shows a dash under Last runs', () => {
  const td = rowOf(withWall(), WALL).querySelector('td[data-label="Last runs"]');
  assert.equal(td.textContent, '—', `Last runs of ${WALL}, which has no CPU run`);
});

// Bug it catches: the file cell was nowrap and the name 24ch wide at least, so a "Case:" match beside the name made
// the row wider than a 320px phone, which then scrolled sideways. The matched text kept its own nowrap (.tests-quiet)
// too, so a long case name stayed one line. jsdom lays nothing out, so the rules that let each wrap are read.
test('Tests on a phone: a file cell with a case match wraps, and its name may shrink', () => {
  const d = snap(), long = 'a file an Optimize merged shows under Removed by Optimize with its issue and the file that took its cases';
  d.panels.tests.data.tests.files.find((x) => x.file === MERGE).cases = [long];
  const w = styled(show(d), 320), s = act(tp(w), 'search'), q = 'a file an Optimize merged';
  s.value = q; s.dispatchEvent(new w.Event('input')); later(w);
  const cellOf = rowOf(w, MERGE).querySelector('.tests-file'), hit = cellOf.querySelector('.tests-matched');
  assert.equal(hit.textContent, `Case: ${long}`, `the search "${q}" finds ${MERGE} by its case`);
  assert.equal(style(cellOf).whiteSpace, 'normal', `the file cell of ${MERGE} at 320px, search "${q}"`);
  assert.equal(style(cellOf.querySelector('.tests-name')).minWidth, '0px', `the name of ${MERGE} at 320px, search "${q}"`);
  assert.deepEqual([style(hit).whiteSpace, style(hit).overflowWrap], ['normal', 'anywhere'], `the matched case of ${MERGE} at 320px, search "${q}"`);
});

// Bug it catches (self-heals h1a9b39cf6043): tests-rows.js kept a github.com-only ISSUE_URL regex, so a Tests
// snapshot with no repoUrl and a GHES run URL drew the file's issue as plain text instead of a GHES link.
test('Tests: a GHES run URL links the file issue when repoUrl is absent', () => {
  const d = snap();
  d.panels.tests.data.repoUrl = null;
  for (const x of d.panels.tests.data.tests.files) {
    x.runs = (x.runs || []).map((r) => ({ ...r, url: null }));
  }
  const f = d.panels.tests.data.tests.files.find((x) => x.file === MERGE);
  f.issue = 7;
  f.runs = [{ ...(f.runs[0] || {}), url: 'https://ghe.example.com/o/r/issues/7' }];
  const w = show(d), a = rowOf(w, MERGE).querySelector('.tests-status a.issue');
  assert.ok(a, 'file issue renders as a link for a GHES run URL');
  assert.equal(a.getAttribute('href'), 'https://ghe.example.com/o/r/issues/7');
});
