// SPDX-License-Identifier: Apache-2.0
// A card's lint step shows a row for each lint command (#1366), from the record's lint commands, and a failed test
// step a row for each failing test file (#1884). Shared setup:
// dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { T0, iso, boot, panel, deliver, next, trackOf, full, cases, openEvery } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const at = (s) => iso(T0 - 1000000 + s * 1000);

const SHELL = 'bash .conveyor/lint-shell.sh {files}';
const RUFF = "command -v ruff >/dev/null || { echo 'lint: missing ruff'; exit 127; }; ruff check --no-fix {files}";
const REASON = 'lint command 1 (bash .conveyor/lint-shell.sh {files}): pass, 4 s; lint command 2 (size, limit 800 lines): pass, 1 s';

// The Every step detail of a card whose steps are the records, as the Board draws it.
function shown(records, now = 'review 1') {
  const w = boot();
  const data = full();
  const card = data.panels.belt.data.cards[0];
  const put = (name) => { card.track = trackOf('+>....', 'review', { since: at(900), records: [
    { name: 'picked', state: 'done', sec: null, at: at(0) }, ...records, { name, state: 'now', sec: null }] }); };
  put(now);
  deliver(w, data);
  const row = () => panel(w, 'belt').querySelector(`li[data-key="sample:${card.card}"]`);
  const d = openEvery(w, row().querySelector('details.track-detail'));
  return { w, d, redraw: (name) => { put(name); next(w, data); return row().querySelector('details.track-detail'); } };
}
const detail = (records) => shown(records).d;

// Bug it guards (#1366): the step showed its commands as one long sentence. Five commands (as in the owner's screenshot)
// are five rows with a short name, a result chip and a time, the whole command on the name's hover and under "Show
// command", and none of the reason's sentence.
test('a lint step with five commands shows five rows, and not the reason sentence', () => {
  const d = detail([{ name: 'lint', state: 'done', sec: 5, at: at(10), why: REASON, lint: [
    { n: 1, run: SHELL, result: 'pass', sec: 4, findings: 0 },
    { n: 2, run: 'bash .conveyor/lint-funcs.sh --max 100 --exempt .conveyor/size-exempt.txt {files}', result: 'pass', sec: 1, findings: 0 },
    { n: 3, run: 'size, limit 800 lines', result: 'pass', sec: 0, findings: 0 },
    { n: 4, run: RUFF, result: 'no files', sec: 0, findings: 0 },
    { n: 5, run: 'bash .conveyor/lint-js.sh {files}', result: 'findings', sec: 0, findings: 0 }] }]);
  const rows = Array.from(d.querySelectorAll('.lint-cmds .lint-cmd'));
  assert.deepEqual(rows.map((r) => [r.querySelector('.lint-cmd-word').textContent, r.querySelector('.chip').textContent.trim(), r.querySelector('.lint-cmd-sec').textContent]), [
    ['lint-shell.sh', 'Pass', '4 s'], ['lint-funcs.sh', 'Pass', '1 s'], ['Size, limit 800 lines', 'Pass', '0 s'],
    ['ruff', 'No files', '0 s'], ['lint-js.sh', 'Findings: 0 of this change', '0 s']]);
  assert.equal(rows[3].querySelector('.lint-cmd-word').title, RUFF, 'the whole command is on the name');
  assert.equal(rows[3].querySelector('.lint-cmd-show code').textContent, RUFF, 'and under Show command');
  assert.equal(d.querySelector('.detail-why'), null, 'the reason sentence is not shown');
});

// Bug it guards (#1366): a command with findings of this change sat among the passing ones with its findings nowhere. It
// comes first, with a Findings chip and its findings under it; an error comes first too, with its reason under it.
test('a command with findings or an error comes first, with its findings under the row', () => {
  const d = detail([{ name: 'lint', state: 'failed', sec: 5, at: at(10), why: REASON, lint: [
    { n: 1, run: SHELL, result: 'pass', sec: 4, findings: 0 },
    { n: 2, run: 'bash .conveyor/lint-js.sh {files}', result: 'findings', sec: 2, findings: 2,
      reported: [{ file: 'src/a.js', line: 7, text: 'Unused variable' }, { file: 'src/b.js', line: 9, text: 'Missing semicolon' }] },
    { n: 3, run: RUFF, result: 'error', sec: 1, findings: 0, why: 'the base run: its worktree could not be made' }] }]);
  const rows = Array.from(d.querySelectorAll('.lint-cmds .lint-cmd'));
  assert.deepEqual(rows.map((r) => r.querySelector('.lint-cmd-word').textContent), ['lint-js.sh', 'ruff', 'lint-shell.sh']);
  assert.equal(rows[0].querySelector('.chip').textContent.trim(), 'Findings: 2 of this change');
  assert.notEqual(rows[0].querySelector('.chip-bad'), null, 'a Findings chip is red');
  assert.equal(rows[1].querySelector('.chip').textContent.trim(), 'Error');
  assert.deepEqual(Array.from(d.querySelectorAll('.lint-finding'), (li) => li.textContent),
    ['src/a.js:7Unused variable', 'src/b.js:9Missing semicolon', 'the base run: its worktree could not be made']);
  assert.equal(rows[0].querySelectorAll('.lint-finding').length, 2, 'the findings are in their own row');
});

// Bug it guards (#1884, D8): the lint step was an open table, and a failed command's findings were loose lines under
// it. The step is one closed fold that counts its commands; a failed command's row is a closed fold that opens to the
// labelled parts Command (a code block), Output (one list item a line) and Files, and stays open through a redraw.
test('a lint step is one closed fold that counts its commands; a failed command opens to Command, Output and Files', () => {
  const { d, redraw } = shown([{ name: 'lint', state: 'failed', sec: 5, at: at(10), why: REASON, lint: [
    { n: 1, run: SHELL, result: 'pass', sec: 4, findings: 0 },
    { n: 2, run: 'bash .conveyor/lint-js.sh {files}', result: 'findings', sec: 2, findings: 3, reported: [
      { file: 'src/a.js', line: 7, text: 'Unused variable `x`' }, { file: 'src/a.js', line: 9, text: 'No var' }, { file: 'src/b.js', line: 1, text: 'Missing semicolon' }] },
    { n: 3, run: RUFF, result: 'no files', sec: 0, findings: 0 },
    { n: 4, run: 'size, limit 800 lines', result: 'findings', sec: 0, findings: 0 }] }]);
  const fold = d.querySelector('details.lint-fold');
  assert.equal(fold.open, false, 'the fold starts closed');
  assert.equal(fold.querySelector(':scope > summary').textContent, '4 lint commands · 1 pass · 2 with no file or no finding of this change');
  const failed = fold.querySelector('.lint-cmd.is-failed > details.lint-cmd-fold');
  assert.equal(failed.open, false, 'a failed command starts closed');
  assert.deepEqual(Array.from(failed.querySelector('summary').children[0].children, (x) => x.textContent), ['lint-js.sh', 'Findings: 3 of this change', '2 s'],
    'its summary is its name, its chip and its time');
  const parts = Array.from(failed.querySelectorAll('.finding-part'));
  assert.deepEqual(parts.map((p) => p.dataset.part), ['Command', 'Output', 'Files']);
  assert.equal(parts[0].querySelector('code.finding-code').textContent, 'bash .conveyor/lint-js.sh {files}', 'the command is a code block');
  assert.deepEqual(Array.from(parts[1].querySelectorAll('li'), (li) => li.textContent), ['src/a.js:7Unused variable x', 'src/a.js:9No var', 'src/b.js:1Missing semicolon'],
    'one list item a finding, its backticks drawn as code');
  assert.notEqual(parts[1].querySelector('.lint-finding-text code.why-code'), null, 'the backticked name is a code span');
  assert.deepEqual(Array.from(parts[2].querySelectorAll('li code'), (c) => c.textContent), ['src/a.js', 'src/b.js'], 'each file once');
  // A passing command has no parts, and its Show command opens the command as a code block.
  const passing = Array.from(fold.querySelectorAll('.lint-cmd:not(.is-failed)'));
  assert.equal(passing.length, 3);
  assert.ok(passing.every((r) => !r.querySelector('.finding-parts') && r.querySelector('details.lint-cmd-show code.finding-code')));
  fold.open = true;
  failed.open = true;
  const again = redraw('review 2');
  assert.equal(again.querySelector('details.lint-fold').open, true, 'the step fold stays open');
  assert.equal(again.querySelector('details.lint-cmd-fold').open, true, 'the command fold stays open');
});

// Bug it guards (#1884): an error with no finding of the change opened to an empty Files part.
test('a lint error opens to Command and Output with its reason, and no Files part', () => {
  const d = detail([{ name: 'lint', state: 'failed', sec: 5, at: at(10), why: REASON, lint: [
    { n: 1, run: RUFF, result: 'error', sec: 1, findings: 0, why: 'the base run: its worktree could not be made' }] }]);
  const parts = Array.from(d.querySelectorAll('details.lint-cmd-fold .finding-part'));
  assert.deepEqual(parts.map((p) => [p.dataset.part, p.querySelector('.finding-part-value').textContent]),
    [['Command', RUFF], ['Output', 'the base run: its worktree could not be made']]);
  assert.equal(d.querySelector('details.lint-fold > summary').textContent, '1 lint command · 0 pass · 0 with no file or no finding of this change');
});

// Bug it guards (#1884, D8): a failing test file's place, the file the run timed out in and a file with no case named
// were loose lines. A case's " (at <place>)" is an Output item of its own, the timed-out file's chip says so, its time
// shows, a file with no case opens to its place, and an opened file stays open through a redraw. Bugs it guards (#1884
// review): a TAP case's own expected and actual values (testfails()) showed no Expected and Got, and a shell file
// with only a `FAIL: ` line (fail) had nothing to open.
test('a failing test file row has its chip and time, and opens to its cases; an opened one stays open', () => {
  const { d, redraw } = shown([{ name: 'tests failed', state: 'failed', sec: 60, at: at(10), failures: { of: 5, timeout: { sec: 60, file: 'tests/slow.test.sh' }, files: [
    { file: 'tests/a.test.sh', sec: 12, cases: [{ name: 'pays', line: 'FAIL [pays]: expected: 1 but got: 2 (at tests/a.test.sh:40: assert_eq 1 "$n")' }] },
    { file: 'tests/slow.test.sh', cases: [] },
    { file: 't.py', cases: [], at: 't.py:3: assert x' },
    { file: 'n.test.mjs', sec: 3, cases: [{ name: 'adds', line: 'not ok 1 - adds', expected: '3', actual: '7' }, { name: 'lists', line: 'not ok 2 - lists', actual: '2' }] },
    { file: 'b.test.sh', cases: [], fail: 'FAIL: count is 2 (want 3)' }] } }]);
  const rows = Array.from(d.querySelectorAll('.test-fails .test-files > li'));
  assert.deepEqual(rows.map((r) => Array.from(r.querySelector('.test-file-head').children, (x) => x.textContent.trim())),
    [['tests/a.test.sh', 'Failed', '12 s'], ['tests/slow.test.sh', 'Timed out', ''], ['t.py', 'Failed', ''], ['n.test.mjs', 'Failed', '3 s'], ['b.test.sh', 'Failed', '']]);
  const parts = (r) => Array.from(r.querySelectorAll('.finding-part'), (p) => [p.dataset.part, Array.from(p.querySelectorAll('li'), (li) => li.textContent).join(' | ') || p.textContent.slice(p.dataset.part.length)]);
  assert.deepEqual(parts(rows[0]), [['Case', 'pays'], ['Expected', '1'], ['Got', '2'], ['Output', 'expected: 1 but got: 2 | at tests/a.test.sh:40: assert_eq 1 "$n"']]);
  assert.equal(rows[1].querySelector('details'), null, 'a file with nothing to open is its row alone');
  assert.deepEqual(parts(rows[2]), [['Output', 't.py:3: assert x']]);
  assert.deepEqual(parts(rows[3]), [['Case', 'adds'], ['Expected', '3'], ['Got', '7'], ['Output', 'not ok 1 - adds'], ['Case', 'lists'], ['Got', '2'], ['Output', 'not ok 2 - lists']]);
  assert.deepEqual(parts(rows[4]), [['Output', 'FAIL: count is 2 (want 3)']]);
  rows[0].querySelector('details.test-file-fold').open = true;
  const again = Array.from(redraw('review 2').querySelectorAll('details.test-file-fold'), (x) => x.open);
  assert.deepEqual(again, [true, false, false, false]);
});

// Bugs it guards (#1884 review): F1, a failed `assert.deepEqual` of arrays or objects, whose values node's TAP reporter
// prints on lines (testfails() joins them with newlines, "" for an empty one), opened with no Expected and no Got;
// F2, a file its own time limit stopped (ownLimit, never in files) had no row and no Timed out chip, and a run with
// only such a file showed nothing. The first step is a run with both, the second one whose only failure is such a file.
test('a case with values on lines opens to code blocks, and a file its own limit stopped is a Timed out row', () => {
  const d = detail([
    { name: 'tests failed', state: 'failed', sec: 60, at: at(10), failures: { of: 3, timeout: null, ownLimit: ['tests/hang.test.sh', 'tests/hang.test.sh', ''], files: [
      { file: 'n.test.mjs', cases: [{ name: 'arr', line: 'not ok 1 - arr', expected: "0: 'a'\n1: 'c'", actual: '' }] }] } },
    { name: 'tests failed', state: 'failed', sec: 60, at: at(80), failures: { of: 2, timeout: null, ownLimit: ['tests/hang.test.sh'], files: [] } }]);
  const boxes = Array.from(d.querySelectorAll('.test-fails'));
  assert.equal(boxes.length, 2, 'a run whose only failure is a file its own limit stopped shows it');
  const heads = (b) => Array.from(b.querySelectorAll('.test-files > li'), (r) => Array.from(r.querySelector('.test-file-head').children, (x) => x.textContent.trim()));
  assert.deepEqual(heads(boxes[0]), [['n.test.mjs', 'Failed', ''], ['tests/hang.test.sh', 'Timed out', '']], 'each file its own limit stopped is one Timed out row');
  assert.deepEqual(heads(boxes[1]), [['tests/hang.test.sh', 'Timed out', '']]);
  assert.equal(boxes[0].querySelector('.test-sum').textContent, '2 of 3 test files failed');
  const want = boxes[0].querySelector('.finding-part[data-part="Expected"] code.finding-code');
  assert.equal(want && want.textContent, "0: 'a'\n1: 'c'", 'a value on lines is a code block that keeps its lines');
  assert.equal(boxes[0].querySelector('.finding-part[data-part="Got"] .chip').textContent, 'Empty', 'an empty value says so');
});

// Bug it guards (#1884 follow-up, F1): a failed assert.deepEqual in a file of the Board's case pool (as this file's own
// at the lint rows above) reached node's TAP reporter as a plain Error, so the run printed no `expected:` and no
// `actual:` and the Board's failed case row had no Expected and no Got. The fixture is run by node --test with the TAP
// reporter, as .conveyor/test-changed.sh runs a Board file: only that run shows what the reporter prints of a case
// that a pool worker ran. Its other cases: a value a worker cannot copy (a function) still fails its case with its
// message, and a plain error prints no values.
test('a failed deepEqual of a pooled case prints its expected and actual values in the TAP run', async () => {
  const { mkdtempSync, writeFileSync, rmSync } = await import('node:fs');
  const { execFileSync } = await import('node:child_process');
  const os = await import('node:os');
  const dir = mkdtempSync(`${os.tmpdir()}/pool-vals-`);
  try {
    const file = `${dir}/v.test.mjs`;
    writeFileSync(file, [
      "import assert from 'node:assert/strict';",
      `import { cases } from ${JSON.stringify(new URL('./dashboard-view.helpers.mjs', import.meta.url).href)};`,
      'const test = cases(import.meta.url);',
      "test('arr', () => { assert.deepEqual(['a', 'b'], ['a', 'c']); });",
      "test('fn', () => { assert.deepEqual({ f() {} }, {}); });",
      "test('plain', () => { throw new Error('broken'); });",
    ].join('\n'));
    // Not this run's test context: a node --test given it reports to its parent runner, not as TAP.
    const env = { ...process.env };
    delete env.NODE_TEST_CONTEXT;
    let out = 'the run passed';
    try {
      execFileSync(process.execPath, ['--max-old-space-size=4096', '--test', '--test-reporter=tap', file], { encoding: 'utf8', timeout: 120000, env });
    } catch (e) { out = `${e.stdout}${e.stderr}`; }
    const block = (name) => { const m = new RegExp(`^not ok \\d+ - ${name}\\n([\\s\\S]*?)^  \\.\\.\\.$`, 'm').exec(out); return m ? m[1] : null; };
    const arr = block('arr');
    assert.ok(arr && arr.includes("  expected:\n    0: 'a'\n    1: 'c'\n") && arr.includes("  actual:\n    0: 'a'\n    1: 'b'\n"),
      `the failed deepEqual of ['a', 'b'] and ['a', 'c'] did not print both arrays below expected: and actual: in the TAP run of ${file}:\n${out}`);
    const fn = block('fn');
    assert.ok(fn && fn.includes('deep-equal') && !fn.includes('expected:'),
      `a deepEqual of a value with a function did not fail its case with its message alone in the TAP run of ${file}:\n${out}`);
    const plain = block('plain');
    assert.ok(plain && plain.includes('broken') && !plain.includes('expected:'), `a plain Error('broken') did not fail its case with no values in the TAP run of ${file}:\n${out}`);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

// Bug it guards (#1884, D4): on a phone a lint command's name, chip and time were squeezed on one row. The name has a
// line of its own, the chip and the time under it. A text check: jsdom has no layout to measure.
test('on a phone a lint command shows its name on one line, then its chip and its time', () => {
  const phone = /@media \(max-width: 700px\) \{[^}]*\.lint-cmd-head, \.test-file-head \{ grid-template-columns: max-content max-content; \}\s*\.lint-cmd-head > \.lint-cmd-word,[^{]*\{ grid-column: 1 \/ -1; \}/;
  assert.match(readFileSync(new URL('../../dashboard/app.css', import.meta.url), 'utf8'), phone);
});

// Bug it guards (#1366): a command with 0 findings of this change (a finding on an unchanged line) sorted ahead of one
// with findings of this change, and the ESLint command of Conveyor setup was named "[", the guard's first word.
test('a command with 0 findings of this change does not come before one with findings; ESLint is named eslint', () => {
  const ESLINT = "[ -x node_modules/.bin/eslint ] || { echo 'lint: missing eslint'; exit 127; }; node_modules/.bin/eslint --max-warnings 0 {files}";
  const d = detail([{ name: 'lint', state: 'failed', sec: 5, at: at(10), why: REASON, lint: [
    { n: 1, run: RUFF, result: 'findings', sec: 1, findings: 0 },
    { n: 2, run: ESLINT, result: 'findings', sec: 2, findings: 1, reported: [{ file: 'a.js', line: 1, text: 'No var' }] }] }]);
  const rows = Array.from(d.querySelectorAll('.lint-cmds .lint-cmd'));
  assert.deepEqual(rows.map((r) => [r.querySelector('.lint-cmd-word').textContent, r.querySelector('.chip').textContent.trim()]),
    [['eslint', 'Findings: 1 of this change'], ['ruff', 'Findings: 0 of this change']]);
});

// Bug it guards (#1541): a `findings` command with a count of 0 (the findings are on lines the change did not touch)
// showed the red chip of a failure though the step passed. Count 0 is quiet, count 2 stays red, and a result with no
// count stays red, as the gate cannot show it passed.
test('a Findings chip with a count of 0 is not red; a count above 0, or no count, is', () => {
  const d = detail([{ name: 'lint', state: 'done', sec: 5, at: at(10), why: REASON, lint: [
    { n: 1, run: SHELL, result: 'findings', sec: 1, findings: 0 },
    { n: 2, run: RUFF, result: 'findings', sec: 1, findings: 2, reported: [{ file: 'a.py', line: 1, text: 'E1' }] },
    { n: 3, run: 'bash .conveyor/lint-js.sh {files}', result: 'findings', sec: 1 }] }]);
  const chip = (word) => Array.from(d.querySelectorAll('.lint-cmds .lint-cmd')).find((r) => r.querySelector('.lint-cmd-word').textContent === word).querySelector('.chip');
  assert.equal(chip('lint-shell.sh').classList.contains('chip-bad'), false, 'count 0 is not red');
  assert.equal(chip('lint-shell.sh').classList.contains('chip-quiet'), true, 'count 0 is quiet');
  assert.equal(chip('ruff').classList.contains('chip-bad'), true, 'count 2 is red');
  assert.equal(chip('lint-js.sh').classList.contains('chip-bad'), true, 'no count is red');
});

// Bug it guards (#1366): the whole command showed on hover and tap only. A keyboard reader who tabs to the name sees it
// in the tip, and it closes when the focus leaves.
test('keyboard focus on a command name shows the whole command', () => {
  const { w, d } = shown([{ name: 'lint', state: 'done', sec: 5, at: at(10), why: REASON, lint: [{ n: 1, run: RUFF, result: 'pass', sec: 1, findings: 0 }] }]);
  const word = d.querySelector('.lint-cmd-word');
  word.focus();
  const box = w.document.getElementById('tip');
  assert.ok(box && !box.hidden, 'the tip opens on focus');
  assert.equal(box.textContent, RUFF);
  word.blur();
  assert.equal(box.hidden, true, 'and closes when the focus leaves');
});

// Bug it guards (#1366): a redraw of the card (the next step starts) closed a "Show command" the reader had opened.
test('an open Show command stays open when the card is drawn again', () => {
  const { d, redraw } = shown([{ name: 'lint', state: 'done', sec: 5, at: at(10), why: REASON, lint: [
    { n: 1, run: SHELL, result: 'pass', sec: 4, findings: 0 }, { n: 2, run: RUFF, result: 'pass', sec: 1, findings: 0 }] }]);
  const first = d.querySelectorAll('.lint-cmd-show')[1];
  first.open = true;
  const again = redraw('review 2');
  assert.notEqual(again.querySelectorAll('.lint-cmd-show')[1], first, 'the toggle was drawn again');
  assert.deepEqual(Array.from(again.querySelectorAll('.lint-cmd-show'), (x) => x.open), [false, true]);
});

// Bug it guards (#1367): a live update (the review ends) drew the card's timeline again and the keyboard fell off the
// command name, which closed its tip. The focus returns to the same name in the new timeline, with its tip open.
test('keyboard focus stays on a command name, and its tip stays open, when the card is drawn again', () => {
  const { w, d, redraw } = shown([{ name: 'lint', state: 'done', sec: 5, at: at(10), why: REASON, lint: [
    { n: 1, run: SHELL, result: 'pass', sec: 4, findings: 0 }, { n: 2, run: RUFF, result: 'pass', sec: 1, findings: 0 }] }]);
  const old = d.querySelectorAll('.lint-cmd-word')[1];
  old.focus();
  const again = redraw('review 2');
  const word = again.querySelectorAll('.lint-cmd-word')[1];
  assert.notEqual(word, old, 'the name was drawn again');
  assert.equal(w.document.activeElement, word, 'the keyboard is on the same name');
  const box = w.document.getElementById('tip');
  assert.ok(!box.hidden && box.textContent === RUFF, 'its tip is open');
});

// Bug it guards (#1367): the keyboard returning to the name fired focusin, which opened again a tip the reader had
// closed with Escape. The focus returns and the tip stays shut.
test('a tip closed with Escape stays shut when the card is drawn again', () => {
  const { w, d, redraw } = shown([{ name: 'lint', state: 'done', sec: 5, at: at(10), why: REASON, lint: [{ n: 1, run: RUFF, result: 'pass', sec: 1, findings: 0 }] }]);
  d.querySelector('.lint-cmd-word').focus();
  w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape' }));
  const box = w.document.getElementById('tip');
  assert.equal(box.hidden, true, 'Escape closed the tip');
  const word = redraw('review 2').querySelector('.lint-cmd-word');
  assert.equal(w.document.activeElement, word, 'the keyboard is on the same name');
  assert.equal(box.hidden, true, 'its tip is still shut');
});

// Bug it guards (#1367): the same in Landed, whose row is drawn again when its push state changes.
test('in the Landed panel, a tip closed with Escape stays shut when the row is drawn again', () => {
  const w = boot();
  const data = full();
  const card = data.panels.landed.data.cards[0];
  card.pushed = false;
  card.track = trackOf('++-++>', 'pushing', { records: [{ name: 'picked', state: 'done', sec: null, at: at(0) },
    { name: 'lint', state: 'done', sec: 5, at: at(10), why: REASON, lint: [{ n: 1, run: RUFF, result: 'pass', sec: 1, findings: 0 }] }] });
  deliver(w, data);
  panel(w, 'landed').querySelector('.tool.collapse').click();  // Landed today starts closed on Overview
  const row = () => panel(w, 'landed').querySelector(`li[data-key="sample/${card.card}"]`);
  openEvery(w, row().querySelector('details.track-detail')).querySelector('.lint-cmd-word').focus();
  w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape' }));
  const box = w.document.getElementById('tip');
  assert.equal(box.hidden, true, 'Escape closed the tip');
  card.pushed = true;
  next(w, data);
  assert.equal(w.document.activeElement, row().querySelector('.lint-cmd-word'), 'the keyboard is on the same name');
  assert.equal(box.hidden, true, 'its tip is still shut');
});

// Bug it guards (#1367): a landed card's row is drawn again when its push state changes, and the keyboard fell off the
// command name, which closed its tip. The row is drawn in place (#1940): the name is the node it was.
test('keyboard focus stays on a command name in the Landed panel when the row is drawn again', () => {
  const w = boot();
  const data = full();
  const card = data.panels.landed.data.cards[0];
  card.pushed = false;
  card.track = trackOf('++-++>', 'pushing', { records: [{ name: 'picked', state: 'done', sec: null, at: at(0) },
    { name: 'lint', state: 'done', sec: 5, at: at(10), why: REASON, lint: [{ n: 1, run: SHELL, result: 'pass', sec: 4, findings: 0 }, { n: 2, run: RUFF, result: 'pass', sec: 1, findings: 0 }] }] });
  deliver(w, data);
  panel(w, 'landed').querySelector('.tool.collapse').click();  // Landed today starts closed on Overview
  const row = () => panel(w, 'landed').querySelector(`li[data-key="sample/${card.card}"]`);
  const d = openEvery(w, row().querySelector('details.track-detail'));
  const old = d.querySelectorAll('.lint-cmd-word')[1];
  old.focus();
  card.pushed = true;
  const renders = panel(w, 'landed').dataset.renders;
  next(w, data);
  assert.notEqual(panel(w, 'landed').dataset.renders, renders, 'the panel was drawn again');
  const word = row().querySelectorAll('.lint-cmd-word')[1];
  assert.equal(word, old, 'the name is the node it was');
  assert.equal(w.document.activeElement, word, 'the keyboard is on the same name');
  const box = w.document.getElementById('tip');
  assert.ok(!box.hidden && box.textContent === RUFF, 'its tip is open');
});

// Bug it guards (#1366): a line written before the commands were recorded has none, and its reason is all there is: it
// shows as before, as one sentence.
test('a lint step with no commands shows its reason as before', () => {
  const d = detail([{ name: 'lint', state: 'done', sec: 5, at: at(10), why: REASON }]);
  assert.equal(d.querySelector('.lint-cmds'), null);
  assert.equal(d.querySelector('.detail-why').textContent, REASON);
});
