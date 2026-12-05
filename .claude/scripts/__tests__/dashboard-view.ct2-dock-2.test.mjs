// SPDX-License-Identifier: Apache-2.0
// The cards of Needs you in Control Tower v2's Action Dock (index.html): a blocked card, its failed step, sentence and
// output, a NO-GO review's findings and the failing tests; and what draws the eye: the steps at phone width, numbers
// that count, a new Needs you item marked once. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { css, T0, SEEN, iso, clone, deliver, next, settle, P, STEPS, trackOf, counts, full, cases, outText, openEvery, countTiles } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// The Needs you panel, in the Action Dock on every view; Held & Queued's Board panel, at Queue's view.
const needs = (w) => shown(w, 'needs');
const held = (w) => shown(w, 'board');
// The steps of blocked card c2-13's "Show the time of every step", opened as a reader opens it: Needs you draws them only then.
const steps13 = (w) => openEvery(w, needs(w).querySelector('li[data-key="blocked:c2-13"] details.track-detail')).querySelectorAll('.timeline > li');

// Bug: a build, fix or landing that failed took the card off the belt, and the blocked card's row showed
// neither the step that failed nor how long it ran.
test('a blocked card shows the step it failed at with its seconds, its track and its reviews', () => {
  const w = v2();
  const data = full();
  const failed = trackOf('++!...', '');
  failed.steps[2].sec = 754; failed.steps[2].n = 1;
  Object.assign(data.panels.needs.data.cards.blocked[0], { reason: 'fix: session failed (exit 124)', track: { ...failed, at: null }, reviews: [{ round: 1, verdict: 'NO-GO', counts: counts(0, 1, 2, 0), sec: 200, fixed: true }] });
  Object.assign(data.panels.needs.data.cards.waiting[0], { track: { ...trackOf('++....', ''), at: null }, reviews: [{ round: 1, verdict: 'GO', counts: counts(0, 0, 0, 0), sec: 60, fixed: false }] });
  deliver(w, data);
  const row = (key) => needs(w).querySelector(`li[data-key="${key}"]`);
  const blocked = row('blocked:c2-13');
  // Board facts as parts: the step it failed at is a state chip, which step of how many and how long it ran are measures.
  const stopped = blocked.querySelector('.stopped');
  assert.deepEqual(Array.from(stopped.children, (x) => [x.className, x.textContent.trim()]),
    [['chip chip-bad', 'Failed at Fix'], ['fact-measure fact-share', 'Step3 of 6'], ['fact-measure', 'Ran for12 min']], stopped.outerHTML);
  assert.equal(stopped.querySelector('.fact-fill').style.width, '50%', 'step 3 of 6 is half the bar');
  const steps = Array.from(blocked.querySelectorAll('ol.track6 > li.step6'));
  assert.deepEqual(steps.map((s) => s.querySelector('.step-name').textContent), STEPS, 'the same six steps as on the belt');
  assert.equal(steps.map((s) => ({ done: '+', now: '>', skipped: '-', failed: '!', todo: '.' }[s.dataset.state])).join(''), '++!...');
  assert.equal(steps[2].getAttribute('aria-label'), 'Fix: failed', 'a state is never colour alone');
  assert.equal(steps[2].querySelector('.step-time').textContent, '12 min');
  assert.equal(steps[4].getAttribute('aria-label'), 'Land: to come');
  // At phone width, the steps keep their marks and names and hide their times, drawn through jsdom's cascade with
  // ct-shell.css (a done step's label keeps its time: dashboard-view.ct2-belt-5). The sheets are ct-shell.css's one-line rules
  // that name a step's time, mark or name: the whole file costs jsdom far more to parse and match. jsdom applies no
  // @media rule, so the phone sheet is the rules of the 700px blocks, unwrapped.
  const stepRules = (lines) => lines.filter((l) => /^(?![@\s]).*\.step-(time|mark|name)\b.*\{.*\}$/.test(l)).join('\n');
  const phoneBlocks = Array.from(css.matchAll(/^@media \(max-width: 700px\) \{\n([\s\S]*?)^\}/gm), (m) => m[1]).join('\n');
  const addSheet = (text) => { const s = w.document.createElement('style'); s.textContent = text; w.document.head.append(s); };
  const shown = (el) => w.getComputedStyle(el).display !== 'none';
  // Every step, not one: a rule tied to a state (done, failed, to come) would hide one step's part and still satisfy a check
  // of another step. The timed steps are Build, Review (done) and Fix (failed).
  const timed = steps.filter((s) => s.querySelector('.step-time').textContent);
  assert.deepEqual(timed.map((s) => s.dataset.state), ['done', 'done', 'failed'], 'the fixture times a done and a failed step');
  const shownTimes = () => timed.filter((s) => shown(s.querySelector('.step-time'))).map((s) => s.querySelector('.step-name').textContent);
  const lost = () => steps.flatMap((s) => ['.step-mark', '.step-name'].filter((p) => !shown(s.querySelector(p))).map((p) => `${s.getAttribute('aria-label')} ${p}`));
  addSheet(stepRules(css.split('\n')));
  assert.deepEqual(shownTimes(), STEPS.slice(0, 3), 'a wide window shows the step times');
  addSheet(stepRules(phoneBlocks.split('\n').map((l) => l.trim())));
  assert.deepEqual(shownTimes(), [], 'at phone width the step times are hidden');
  assert.deepEqual(lost(), [], 'at phone width every step keeps its mark and name');
  // The blocked card as drawn, not the stylesheet's text: no 17-step line and no bar against a usual time.
  assert.deepEqual(Array.from(blocked.querySelectorAll('.track-short, .progress'), (el) => el.className), [], 'no 17-step line and no bar against a usual time');
  assert.ok(blocked.querySelector('details.track-detail'), 'every recorded step, on demand');
  assert.match(blocked.querySelector('.reviews').textContent, /R1\s*NO-GO\s*1 P1, 2 P2/);
  // A card that waits for a yes failed no step: its track and its review, and no "Failed at" line.
  const waiting = row('waiting:c1-12');
  assert.equal(waiting.querySelector('.stopped'), null);
  assert.equal(waiting.querySelectorAll('ol.track6 > li.step6').length, 6);
  assert.match(waiting.querySelector('.reviews').textContent, /R1\s*GO/);
  // A record that gives a blocked card no track (an older loop): the case 'a new "Needs you" item is marked once'.
});

// Bug: a blocked card showed its whole reason as one paragraph: the test output's line breaks lost, the worktree's
// long path on every line, five identical lines run together with the passing ones. The owner reads the sentence
// first, and the output only when they ask for it.
test('a blocked card shows its sentence, and its output folded, shortened and closed until asked for', async () => {
  const w = v2();
  const copied = [];
  Object.defineProperty(w.navigator, 'clipboard', { value: { writeText: (t) => { copied.push(t); return Promise.resolve(); } } });
  const data = full();
  const stat = "cp: cannot stat '~/cards/c2-13/conveyor/../.conveyor/hooks.json': No such file or directory";
  const tail = ['ok 1 - packs', ...Array(5).fill(stat), 'ok 2 - hooks', 'FAIL conveyor/lib/pack.test.sh', 'not ok 3 - error: pack did not load', 'ok 4 - ~/cards/c2-13.test is kept', ''].join('\n');
  const sentence = 'the changed tests failed again after their one fix round (exit 1); nothing landed.';
  Object.assign(data.panels.needs.data.cards.blocked[0], { reason: sentence, tail });
  deliver(w, data);
  const row = needs(w).querySelector('li[data-key="blocked:c2-13"]');
  assert.equal(row.querySelector('.reason').textContent, sentence, 'the sentence alone is the headline');
  const out = row.querySelector('details.output');
  assert.ok(out, 'the output is there, under a toggle');
  assert.equal(out.open, false, 'closed until the owner opens it');
  assert.equal(out.querySelector('summary').textContent, 'Show output');
  const shown = ['ok 1 - packs', "cp: cannot stat './conveyor/../.conveyor/hooks.json': No such file or directory ×5", 'ok 2 - hooks',
    'FAIL conveyor/lib/pack.test.sh', 'not ok 3 - error: pack did not load', 'ok 4 - ~/cards/c2-13.test is kept'];
  // The file-copy error the issue was raised for is a failure too, folded to one.
  assert.equal(out.querySelector('.output-count').textContent, '3 failures');
  assert.deepEqual(Array.from(out.querySelectorAll('.output-fails li'), (x) => x.textContent), [shown[1], shown[3], shown[4]]);
  // F2 of the #1883 follow-up: the output is one row a line, never a raw text block; Copy output gives the raw text.
  const pre = out.querySelector('ol.output-rows');
  assert.equal(out.querySelector('pre'), null, 'no raw text block in Show output');
  assert.equal(outText(out), shown.join('\n'), 'one row a line, the worktree as ./, five identical lines one line ×5');
  assert.deepEqual(Array.from(pre.querySelectorAll('.output-line.is-fail'), (x) => x.dataset.line),
    ["cp: cannot stat './conveyor/../.conveyor/hooks.json': No such file or directory ×5", shown[3], shown[4]], 'the failures stand out');
  assert.equal(out.querySelector('a'), null, 'nothing in it is a link');
  // E4 of the #1883 follow-up: docs/board.md says a path with no line number stays text; this log has one.
  assert.equal(out.querySelector('code'), null, `no code span in ${JSON.stringify(shown[3])}: its path has no line number`);
  out.querySelector('button.output-copy').click();
  await settle();
  assert.deepEqual(copied, [shown.join('\n')], 'Copy takes the output as shown, as plain text');
  assert.equal(out.querySelector('button.output-copy').textContent, 'Copied');
  // A reason with no output shows its sentence alone: the case 'a new "Needs you" item is marked once'.
  const pc = v2({ tab: 'overview' });
  deliver(pc, full());
  assert.equal(held(pc).querySelector('.bcard[data-issue="13"] .output'), null);
});

// Bugs: the card's steps showed only names, so a NO-GO review's findings and the blocked step's output were not
// there to open; a worktree under a folder with a space was cut at the space ("/tmp/my ./hooks.json").
test("a card's steps show a NO-GO review's findings and the blocked step's sentence and output; a quoted path with a space is shortened whole", () => {
  const w = v2();
  const data = full();
  const records = [
    { name: 'review 1 (NO-GO)', state: 'done', sec: 60, output: '[P1] a.sh:1 wrong\n[P2] b.sh:2 slow' },
    { name: 'stopped', state: 'failed', sec: 5, why: 'the changed tests failed; nothing landed.',
      output: "cp: cannot stat '/tmp/my cards/c2-13/hooks.json'\ncp: cannot stat '/tmp/my cards/c2-13/hooks.json'\nFAIL x.test\nERROR:/tmp/cards/c2-13/hooks.json\nPATH=/usr/bin:/tmp/cards/c2-13/bin ran" },
  ];
  Object.assign(data.panels.needs.data.cards.blocked[0], { track: { ...trackOf('++!...', ''), at: null, records } });
  deliver(w, data);
  const items = steps13(w);
  assert.equal(items.length, 2);
  const [review, stopped] = items;
  assert.equal(review.querySelector('details.tl-review-fold').open, false, 'the review is closed until asked for');
  // A review's findings are rows (dashboard-view.ct2-output-review), on a card's steps too.
  assert.deepEqual(Array.from(review.querySelectorAll('.output-finding'), (x) => [x.querySelector('.chip').textContent, x.querySelector('.finding-text').textContent,
    x.querySelector('.finding-at').textContent]), [['P1', 'wrong', 'a.sh:1'], ['P2', 'slow', 'b.sh:2']]);
  assert.ok(review.querySelector('button.review-copy'), 'its raw text is reached through its Copy button');
  assert.equal(review.querySelector('details.output'), null, 'no Show output for a review whose findings are rows');
  assert.equal(stopped.querySelector('.detail-why').textContent, 'the changed tests failed; nothing landed.');
  assert.equal(outText(stopped), "cp: cannot stat './hooks.json' ×2\nFAIL x.test\nERROR:./hooks.json\nPATH=/usr/bin:./bin ran",
    'the whole quoted worktree path is ./; what stands before an unquoted one stays');
  assert.equal(stopped.querySelector('.output-count').textContent, '3 failures');
});

// Bug: a failed Tests step showed one wall of text: the end of the test log cut mid-word, a note on exit 124 beside an
// exit 1, cleanup warnings and dozens of `ok` case names run together, with the failing test named nowhere. The step
// names the failing files and cases; the log is under a closed toggle, a line a line.
test('a failed Tests step names the failing files and cases, and keeps its output under a closed "Show full output"', () => {
  const w = v2();
  const data = full();
  const log = '== tests/a.test.sh\nok alpha\n== conveyor/conveyor.test.sh\nok lane\nFAIL [views]: the snapshot lacks its steps\nconveyor: left 2 stubs running\n'
    + '== tests/b.test.sh\nFAIL [beta]: expected 2, got 3\nok gamma';
  const records = [
    { name: 'tests failed', state: 'failed', sec: 60, why: 'exit 1', output: log, failures: { of: 41, timeout: null, files: [
      { file: 'conveyor/conveyor.test.sh', cases: [{ name: 'views', line: 'FAIL [views]: the snapshot lacks its steps' }, { name: 'track', line: 'FAIL [track]: no bar' }] },
      { file: 'tests/b.test.sh', cases: [{ name: 'beta', line: 'FAIL [beta]: expected 2, got 3' }] }] } },
    { name: 'fix 1', state: 'done', sec: 60 },
    { name: 'tests failed', state: 'failed', sec: 3600, why: 'exit 124: timed out after 3600s in conveyor/conveyor.test.sh', output: '== conveyor/conveyor.test.sh\nok lane',
      failures: { of: 1, files: [], timeout: { sec: 3600, file: 'conveyor/conveyor.test.sh' } } },
    { name: 'stopped', state: 'failed', sec: 5, why: 'the changed tests failed again; nothing landed.', output: 'ok lane' },
  ];
  Object.assign(data.panels.needs.data.cards.blocked[0], { track: { ...trackOf('++!...', ''), at: null, records } });
  deliver(w, data);
  const [failed, , timed, stopped] = steps13(w);
  assert.equal(failed.querySelector('.test-sum').textContent, '2 of 41 test files failed');
  const rows = Array.from(failed.querySelectorAll('.test-files > li'));
  assert.deepEqual(rows.map((r) => r.querySelector('.test-file-name').textContent), ['conveyor/conveyor.test.sh', 'tests/b.test.sh'], 'one row a failing file, no passing one');
  // Bug it guards (#1884, D8): a failing file was loose text lines. Its row is its name as a code span, a result chip
  // and its time, and a closed fold whose cases each open to the labelled parts Case, Expected, Got and Output.
  assert.ok(rows.every((r) => r.querySelector('details.test-file-fold > summary code.test-file-name') && !r.querySelector('details').open), 'each file is a closed fold under its name');
  assert.deepEqual(rows.map((r) => r.querySelector('summary .chip').textContent.trim()), ['Failed', 'Failed']);
  const parts = (r) => Array.from(r.querySelectorAll('.test-case-parts'), (c) => Array.from(c.children, (p) => [p.dataset.part, p.querySelector('.finding-part-value').textContent]));
  assert.deepEqual(rows.map(parts), [
    [[['Case', 'views'], ['Output', 'the snapshot lacks its steps']], [['Case', 'track'], ['Output', 'no bar']]],
    [[['Case', 'beta'], ['Expected', '2'], ['Got', '3'], ['Output', 'expected 2, got 3']]]], 'each failing case with its parts; Expected and Got only when its line says them');
  // Outside the toggle: no ok name, no cleanup warning, and no note on an exit that did not happen.
  const toggle = failed.querySelector('details.output');
  const outside = Array.from(failed.children).filter((el) => el !== toggle).map((el) => el.textContent).join('\n');
  for (const s of ['ok ', 'alpha', 'gamma', 'left 2 stubs', '124', 'exit 1']) assert.ok(!outside.includes(s), `"${s}" shows outside the toggle: ${outside}`);
  assert.equal(failed.querySelector('.detail-why'), null, 'the rows stand in place of the raw reason');
  assert.equal(failed.querySelector('.tl-tip').textContent, 'Tests: failed, 1 min: 2 of 41 test files failed');
  assert.equal(toggle.open, false, 'the full output is closed until asked for');
  assert.equal(toggle.querySelector('summary').textContent, 'Show full output');
  assert.equal(outText(toggle), log, 'the full output keeps its lines as lines');
  // A run that timed out says so, with the file that was still running.
  assert.equal(timed.querySelector('.test-sum').textContent, 'Timed out after 60 min in conveyor/conveyor.test.sh');
  assert.equal(timed.querySelector('.test-files'), null);
  // Another step's output keeps its own words.
  assert.equal(stopped.querySelector('details.output summary').textContent, 'Show output');
  assert.match(css, /\.tl-item > \.test-fails,/);
});

// Bug this guards (#1616): a card's test step that stopped at its first failure named its failed case, but not the
// test files it did not run (the record's failures.notRun), so a reader took them as passed.
test('a failed Tests step that stopped at its first failure names the test files it did not run', () => {
  const w = v2();
  const data = full();
  const records = [{ name: 'tests failed', state: 'failed', sec: 5, why: 'exit 1', output: '== a.test.sh\nFAIL [first]: broken',
    failures: { of: 2, timeout: null, files: [{ file: 'a.test.sh', cases: [{ name: 'first', line: 'FAIL [first]: broken' }] }], notRun: ['b.test.sh'] } }];
  Object.assign(data.panels.needs.data.cards.blocked[0], { track: { ...trackOf('++!...', ''), at: null, records } });
  deliver(w, data);
  const [failed] = steps13(w);
  assert.deepEqual(Array.from(failed.querySelectorAll('.test-case-name'), (c) => c.textContent), ['first'], 'the failed case is named, as before');
  const said = failed.querySelector('.test-notrun');
  assert.ok(said, `the step does not name the files not run: ${failed.textContent}`);
  assert.equal(said.textContent, 'Not run, as the run stopped at its first failure: b.test.sh');
});

// Bug (R1): the project's checks failing before any test file ran is recorded as {of: 0, files: [{file: <the command>,
// cases: []}]}; the step history called that command "1 test file failed" in place of the recorded reason.
test('a Tests step the project\'s checks failed shows its recorded reason, not a failed test file', () => {
  const w = v2();
  const data = full();
  const records = [{ name: 'tests failed', state: 'failed', sec: 3, why: 'the project\'s checks failed; no test file ran', failures: { of: 0, timeout: null, files: [{ file: 'bash .conveyor/test-changed.sh', cases: [] }] } }];
  Object.assign(data.panels.needs.data.cards.blocked[0], { track: { ...trackOf('++!...', ''), at: null, records } });
  deliver(w, data);
  const [step] = steps13(w);
  assert.equal(step.querySelector('.test-sum'), null, 'no "test file failed" line');
  assert.equal(step.querySelector('.detail-why').textContent, 'the project\'s checks failed; no test file ran');
});

// Bug: a step's reason was written as plain text, so a split kept whole showed the judge's why (track.jq) with its
// backticks as written, not as code spans.
test("a step's reason draws its backticked code as code spans, not as backticks", () => {
  const w = v2();
  const data = full();
  const why = 'apart: `lib/a.sh` and `lib/b.sh` change apart; no slice is filed, so the change is kept whole.';
  const records = [{ name: 'kept whole: 5 files', state: 'done', sec: 1, why }];
  Object.assign(data.panels.needs.data.cards.blocked[0], { track: { ...trackOf('++!...', ''), at: null, records } });
  deliver(w, data);
  const [step] = steps13(w);
  const said = step.querySelector('.detail-why');
  assert.deepEqual(Array.from(said.querySelectorAll('code.why-code'), (c) => c.textContent), ['lib/a.sh', 'lib/b.sh'], `the code spans of ${why}`);
  assert.equal(said.textContent, why.replaceAll('`', ''), `the reason ${why} is shown whole, with no backticks`);
});

// Bug: a URL naming the card was taken for its worktree, so two different URLs both became "https:./log" and were
// folded into one line ×2, losing which host each named; a protocol-relative //host URL likewise became "?path=./log",
// and a quoted one became "'./log'".
test("a URL that names the card is not shortened as its worktree, so different URLs stay apart", () => {
  const w = v2();
  const data = full();
  const records = [{ name: 'stopped', state: 'failed', sec: 5, why: 'the changed tests failed; nothing landed.',
    output: 'https://example.com/cards/c2-13/log\nhttps://other.example.com/cards/c2-13/log\n'
      + 'https://example.com/?path=/one/c2-13/log\nhttps://example.com/?path=/two/c2-13/log\n'
      + "https://example.com/?path='/one/c2-13/log'\nhttps://example.com/?path='/two/c2-13/log'\n"
      + '//example.com/?path=/one/c2-13/log\n//example.com/?path=/two/c2-13/log\n'
      + "'//example.com/?path=/one/c2-13/log'\n'//example.com/?path=/two/c2-13/log'\nsee /tmp/cards/c2-13/log" }];
  Object.assign(data.panels.needs.data.cards.blocked[0], { track: { ...trackOf('++!...', ''), at: null, records } });
  deliver(w, data);
  const stopped = steps13(w)[0];
  assert.equal(outText(stopped),
    'https://example.com/cards/c2-13/log\nhttps://other.example.com/cards/c2-13/log\n'
      + 'https://example.com/?path=/one/c2-13/log\nhttps://example.com/?path=/two/c2-13/log\n'
      + "https://example.com/?path='/one/c2-13/log'\nhttps://example.com/?path='/two/c2-13/log'\n"
      + '//example.com/?path=/one/c2-13/log\n//example.com/?path=/two/c2-13/log\n'
      + "'//example.com/?path=/one/c2-13/log'\n'//example.com/?path=/two/c2-13/log'\nsee ./log",
    'each URL kept whole and on its own line; a worktree path is still ./');
});

// Bug it catches: a new figure drawn at once, or counted up from zero, so the eye missed the change or read a false
// value; a count that never ended, or one to a total that is not known.
test('a number counts from the value shown to the new one', () => {
  const w = v2({ query: '?tab=overview&view=cost' });  // Telemetry's Cost & Judge Replay, the view that shows Cost
  deliver(w, full());
  const figure = () => shown(w, 'cost').querySelector('[data-figure="today"] .num');
  assert.equal(figure().textContent, '$4.25', 'the first value is shown at once');
  // The frame the first draw asked for is the layout's own round (each panel measured again at its new width), not a
  // count: run, it leaves the value as it is.
  while (w.frames.length) w.frames.shift()();
  assert.equal(figure().textContent, '$4.25', 'the first value does not count up');
  const data = full();
  data.panels.cost.data.cards.todayUsd = 6.25;
  next(w, data);
  assert.equal(figure().textContent, '$4.25', 'the count starts from the value shown');
  w.clock += 130;
  for (const f of w.frames.splice(0)) f();
  const mid = Number(figure().textContent.slice(1));
  assert.ok(mid > 4.25 && mid < 6.25, `half way it is in between: ${mid}`);
  w.clock += 200;
  for (const f of w.frames.splice(0)) f();
  assert.equal(figure().textContent, '$6.25', 'it ends on the new value, inside 300 ms');
  assert.equal(w.frames.length, 0, 'and stops');
  data.panels.cost.data.cards.todayUsd = null;
  next(w, clone(data));
  assert.equal(figure().textContent, 'not priced', 'an unknown total is said, never counted to');
});

// Bug it catches: every item marked new on each visit, an item marked again at each snapshot, or a reload that marked
// again what this browser had shown, so the mark no longer said what had just arrived.
test('a new "Needs you" item is marked once, in this browser', () => {
  const w = v2();
  deliver(w, full());
  assert.equal(needs(w).querySelectorAll('.is-new').length, 0, 'what is there on a first visit is not new');
  // full()'s cards have no track (a record of an older loop) and its blocked card no output: the reason shows alone.
  assert.equal(needs(w).querySelector('.track6, .stopped, .reviews'), null, 'a card with no track shows no steps');
  const plain = needs(w).querySelector('li[data-key="blocked:c2-13"]');
  assert.equal(plain.querySelector('.reason').textContent, 'tests failed twice');
  assert.equal(plain.querySelector('.output'), null, 'a reason with no output shows its sentence alone');
  const data = full();
  data.panels.needs.data.cards.blocked.push({ repo: 'sample', card: 'c8-14', issue: 14, title: 'Second break', reason: 'landing conflict twice', since: iso(T0), url: `${P}/14` });
  next(w, data);
  const fresh = Array.from(needs(w).querySelectorAll('.is-new'));
  assert.deepEqual(fresh.map((li) => li.dataset.key), ['blocked:c8-14'], 'only the item that just arrived is marked');
  const later = clone(data);
  later.panels.needs.data.decisions.push({ repo: 'bookshop', id: 'q-two', askedAt: '2026-11-09T12:00:00Z', question: 'Another?', options: null, proposedDefault: null, source: 'main' });
  next(w, later);
  assert.deepEqual(Array.from(needs(w).querySelectorAll('.is-new')).map((li) => li.dataset.key), ['decision:bookshop:q-two@2026-11-09T12:00:00Z'], 'the earlier item is marked once, not again');
  const again = v2({ store: { [SEEN]: w.localStorage.getItem(SEEN) } });
  deliver(again, later);
  assert.equal(needs(again).querySelectorAll('.is-new').length, 0, 'a reload does not mark what this browser has shown');
});

// Bug: a card that the Test step blocked after its fix rounds ("the changed tests failed again after their 3 fix
// rounds") led on the Board and in Needs you with the failed cases or the timeout only ("The tests timed out in
// a.test.sh"): the owner could not see that the card had used its fix rounds, though the issue comment says it.
test('a card the Test step blocked after its fix rounds says the round count beside its failed cases or its timeout', () => {
  const w = v2();
  const data = full();
  const ran = (failures) => ({ ...trackOf('+++!..', ''), at: null, records: [{ name: 'tests failed', state: 'failed', sec: 60, failures }] });
  const blocked = data.panels.needs.data.cards.blocked;
  Object.assign(blocked[0], { reason: 'the changed tests failed again after their 3 fix rounds (exit 124); nothing landed.',
    track: ran({ of: 1, files: [], timeout: { sec: 600, file: 'a.test.sh' } }) });
  blocked.push({ ...clone(blocked[0]), card: 'c8-14', issue: 14, reason: 'the changed tests failed again after their 1 fix round (exit 1); nothing landed.',
    track: ran({ of: 4, timeout: null, files: [{ file: 'b.test.sh', cases: [{ name: 'beta', line: 'FAIL [beta]' }] }] }) });
  deliver(w, data);
  const saidEl = (card) => needs(w).querySelector(`li[data-key="blocked:${card}"] .why-said`), said = (card) => saidEl(card).textContent;
  assert.equal(said('c2-13'), 'The tests timed out in a.test.sh after 3 fix rounds', `a timeout, for the reason: ${blocked[0].reason}`);
  // The failed cases are drawn as parts (parts/app-track.js saidEl): the round count is a count tile beside the cases.
  assert.deepEqual([countTiles(saidEl('c8-14')), Array.from(saidEl('c8-14').querySelectorAll('code'), (c) => c.textContent)], [['1 test', '1 fix round'], ['beta']],
    `a failed case, for the reason: ${blocked[1].reason}`);
});
