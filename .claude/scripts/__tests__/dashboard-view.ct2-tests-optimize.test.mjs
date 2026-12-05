// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Tests › File Explorer (index.html): the results and Optimize history (issue 74): a judge's result
// formatted in its row, its verdict line with Optimize with this verdict, a queued action in its row, Recent actions,
// and each file's Optimize issues with their state and numbers, the run where one landed, and the files an Optimize
// removed. Shared setup: dashboard-view.helpers.mjs (TA.snap(): the three files of TESTS, with the Tests model and the
// actions) and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { deliver, settle, act, cases, iso, T0, P, TA } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

// A page of the repository (a name with no folder is a page of docs/), its bold marks taken out and its lines joined. Defined in
// this file, not in the helpers: the bug check puts only the card's test files on main's code, where a new helper is missing.
const guide = (name) => readFileSync(new URL(`../../../${name.includes('/') ? name : `docs/${name}`}`, import.meta.url), 'utf8').replace(/\*\*/g, '').replace(/\s+/g, ' ');
const test = cases(import.meta.url);
const { MERGE, X, ID1, ID2, rec, snap, tp, rowOf, opened, open, type } = TA;
const OLD = 'conveyor/tests/old.test.sh';
// A judge's text as a model writes it: a bold heading, a numbered list, a `-` list, a backticked path, and a script
// tag that must stay text.
const JUDGED = '**What it tests**\nIt checks the merge of two cards.\n\n1. The first case runs `conveyor/tests/merge.test.sh`.\n'
  + '2. The second case <script>window.ran = 1</script> waits.\n\n- one\n- two\n\nVERDICT: delete\n';
const judged = (verdict, text = JUDGED) => rec({ state: 'done', end: iso(Date.now()), verdict, text });
const show = (d) => { const w = v2({ query: '?tab=tests&view=explorer' }); deliver(w, d); return w; };
// The engine's own check of an issue's form (issueform(), conveyor/lib/issueform.sh), as gh_write reads the body.
const issueform = (body) => spawnSync('bash', ['-c', '. "$1" && issueform "$2"', '_', fileURLToPath(new URL('../../../conveyor/lib/issueform.sh', import.meta.url)), body], { encoding: 'utf8' });

// Bug it guards (D1): a judge's result shown as raw markdown in a monospace box, `**` and backticks as typed; or a
// formatter that set HTML from the text, so a <script> in it became an element. Copy still copies the raw text.
test('Tests results: an ended judge\'s text is formatted, with strong, ol, ul and code, and a script stays text', async () => {
  const w = show(snap({ acts: [judged('delete')] }));
  const copied = [];
  Object.defineProperty(w.navigator, 'clipboard', { value: { writeText: (t) => { copied.push(t); return Promise.resolve(); } } });
  const md = open(w, MERGE).querySelector('.tests-box .tests-md');
  assert.ok(md, 'the text is formatted');
  assert.equal(md.querySelector('strong').textContent, 'What it tests');
  assert.deepEqual(Array.from(md.querySelectorAll('ol > li'), (l) => l.textContent),
    ['The first case runs conveyor/tests/merge.test.sh.', 'The second case <script>window.ran = 1</script> waits.']);
  assert.deepEqual(Array.from(md.querySelectorAll('ul > li'), (l) => l.textContent), ['one', 'two']);
  assert.equal(md.querySelector('code').textContent, 'conveyor/tests/merge.test.sh');
  assert.ok(!md.textContent.includes('**') && !md.textContent.includes('`'), md.textContent);
  assert.equal(md.querySelector('script'), null, 'no script element');
  assert.equal(w.ran, undefined);
  assert.equal(tp(w).querySelector('.tests-box pre'), null, 'no monospace box for a judge');
  act(opened(w, MERGE).querySelector('.tests-box'), 'copy').click();
  await settle();
  assert.deepEqual(copied, [JUDGED], 'Copy copies the raw text');
});

// Bug it guards (D2): nothing turned a judge's verdict into the next step. A verdict that Optimize acts on has
// "Optimize with this verdict", which opens the Optimize preview with the verdict and the result's text in its body.
test('Tests results: a delete verdict shows "Verdict: delete" and Optimize with this verdict opens the preview with its text', () => {
  const w = show(snap({ acts: [judged('delete')] }));
  const line = open(w, MERGE).querySelector('.tests-verdict');
  assert.match(line.textContent, /^Verdict: delete/);
  assert.equal(line.querySelector('.chip').textContent, 'delete');
  act(line, 'optimize-verdict').click();
  const body = act(opened(w, MERGE), 'issue-body').value;
  assert.equal(act(opened(w, MERGE), 'issue-title').value, `Optimize the test file ${MERGE}`);
  assert.match(body, /The judge's verdict \(.+\): delete\./);
  assert.ok(body.includes('It checks the merge of two cards.') && body.includes('VERDICT: delete'), body);
  // Bug it guards: the draft had no Done-when section, so File the issue unedited was refused by gh_write. The engine's
  // own check reads the body, as gh_write does.
  const form = issueform(body);
  assert.equal(form.status, 0, `issueform refused the Optimize draft: ${form.stdout}${form.stderr}\n${body}`);
});

// Bug it guards: a judge's text with a code block longer than the body was cut from its end, so the draft kept the
// block's closing fence and lost its opener: the fence left opened a block that hid the Done-when section after it.
test('Tests results: Optimize with a verdict whose long code block is cut keeps a Done-when section issueform reads', () => {
  const text = `What it tests\n\`\`\`\n${Array.from({ length: 60 }, (_, i) => `line ${i} ${'x'.repeat(70)}`).join('\n')}\n\`\`\`\nVERDICT: delete\n`;
  const w = show(snap({ acts: [judged('delete', text)] }));
  act(open(w, MERGE).querySelector('.tests-verdict'), 'optimize-verdict').click();
  const body = act(opened(w, MERGE), 'issue-body').value;
  assert.ok(body.includes('The end of its text:\n…') && !body.includes('What it tests'), `the text is cut from its end: ${body}`);
  const form = issueform(body);
  assert.equal(form.status, 0, `issueform refused the Optimize draft: ${form.stdout}${form.stderr}\n${body}`);
});

// Bug it guards (D2): a keep verdict, which asks for no change, offered to file an Optimize issue.
test('Tests results: a keep verdict shows "Verdict: keep" and no Optimize with this verdict', () => {
  const w = show(snap({ acts: [judged('keep', 'Keep it.\nVERDICT: keep\n')] }));
  const line = open(w, MERGE).querySelector('.tests-verdict');
  assert.match(line.textContent, /^Verdict: keep/);
  assert.equal(act(line, 'optimize-verdict'), null);
});

// Bug it guards (D3): a queued action showed nowhere in its row, or as running with no way to take it off. Its row
// shows its newest action: queued, how many wait before it, and Stop.
test('Tests results: an opened row with a queued action shows "Queued, 1 ahead" and Stop', () => {
  const ahead = rec({ id: ID2, file: X, state: 'queued', start: null, asked: iso(T0 - 60000) });
  const mine = rec({ id: 'fedcba987654', state: 'queued', start: null, asked: iso(T0 - 30000) });
  const w = show(snap({ acts: [mine, ahead, judged('keep', 'Keep it.\n')] }));
  const box = open(w, MERGE).querySelector('.tests-box');
  assert.equal(box.dataset.id, 'fedcba987654', 'the newest action of the file');
  assert.match(box.textContent, /Queued, 1 ahead/);
  assert.ok(act(box, 'stop'), 'Stop');
  // #100: queued shows a bar too, one with no value (it goes on), not the time used.
  assert.equal(box.querySelector('progress').hasAttribute('value'), false, 'no time bar before it runs');
});

// Bug it guards (D4): the results sat open under all the rows, far from their files, with no count of what runs.
// Recent actions starts collapsed, counts the running and queued actions, and a click on a file opens its row, also
// when the search hides it. On v2 the search is in File Explorer and Recent actions in Edits, Removed & Actions.
test('Tests results: Recent actions starts collapsed, counts running and queued, and a file in it opens its row', async () => {
  const w = show(snap({ acts: [rec({ id: ID2, file: X, state: 'queued', start: null, asked: iso(T0) }), rec({ file: MERGE }), judged('keep')] }));
  type(tp(w).querySelector('[data-act="search"]'), 'x.test');
  assert.equal(rowOf(w, MERGE), undefined, 'the search hides it');
  $(w, '#sub-history').click(); await settle();
  const sec = tp(w).querySelector('.tests-results');
  assert.equal(sec.tagName, 'DETAILS');
  assert.equal(sec.open, false, 'collapsed');
  assert.equal(sec.querySelector('summary').textContent, 'Recent actions: 1 running, 1 queued');
  const row = Array.from(tp(w).querySelectorAll('.tests-results .tests-result-row')).find((r) => r.dataset.id === ID1);
  act(row, 'goto').click(); await settle();
  assert.ok(opened(w, MERGE), 'its row is open');
  assert.equal(w.document.activeElement, act(rowOf(w, MERGE), 'open'));
});

// MERGE has two Optimize issues: #600, landed between its runs of 3 and 2 hours ago (sped up, 11 CPU s before, 6
// after, a median of 7.5 since), and #610, filed after it and open. OLD was merged into MERGE by #620.
function history() {
  const d = snap(), files = d.panels.tests.data.tests.files, merge = files.find((f) => f.file === MERGE);
  merge.optimize = [
    { issue: 600, url: `${P}/600`, time: iso(T0 - 5 * 3600000), state: 'landed', reason: null, sha: 'abc1234def5678', landed: iso(T0 - 2.5 * 3600000),
      fix: 'sped up', into: [], before: 11, after: 6, since: 7.5, sinceRuns: 2 },
    { issue: 610, url: `${P}/610`, time: iso(T0 - 1800000), state: 'open', reason: null, sha: null, landed: null, fix: null, into: [], before: null, after: null, since: null, sinceRuns: 0 }];
  files.push({ file: OLD, cpu: 5, median: 6, change: null, runs: [{ cpu: 5, sec: 6, card: 'c9-500', time: iso(T0 - 9 * 3600000) }], timedRuns: 3, removed: true,
    optimize: [{ issue: 620, url: `${P}/620`, time: iso(T0 - 8 * 3600000), state: 'landed', sha: 'fed4321', landed: iso(T0 - 7 * 3600000), fix: 'merged', into: [MERGE],
      before: 6, after: null, since: null, sinceRuns: 0 }] });
  return d;
}

// Bug it guards (D5): Optimize's results were not seen: what each issue did, and whether the file got faster. Issue
// 130: several numbers in one run of text ("CPU s before: 11.0 (since it landed: …), after: 6.0") did not say whether
// it helped, or by how much; each landed one says before → after, its change and Helped or Did not help.
test('Tests history: an opened row\'s Timeline lists its Optimize issues newest first, the landed one as before → after with its change and Helped', () => {
  const w = show(history());
  const items = Array.from(open(w, MERGE).querySelectorAll('.tests-tl .tests-opt'));
  assert.deepEqual(items.map((i) => i.dataset.issue), ['610', '600'], 'newest first');
  const what = (i) => i.querySelector('.tests-tl-what').textContent;
  // Its link, its state as a chip, then each fact a measure with its label (#2957): [label, value].
  const facts = (i) => Array.from(i.querySelectorAll('.fact-measure'), (m) => [m.querySelector('.fact-label').textContent, m.querySelector('.fact-value').textContent]);
  const chips = (i) => Array.from(i.querySelectorAll('.chip'), (c) => [c.textContent, c.className]);
  assert.equal(what(items[0]), '#610filed, open');
  assert.deepEqual(chips(items[0]), [['filed, open', 'chip chip-info']]);
  assert.equal(items[0].querySelector('a').href, `${P}/610`);
  assert.deepEqual(facts(items[1]), [['Fix', 'sped up'], ['CPU', '11.0 → 6.0 CPU s (-45%)'], ['Since it landed', '7.5 CPU s, the median of 2 runs']]);
  assert.deepEqual(chips(items[1]), [['landed as abc1234', 'chip chip-ok'], ['Helped', 'chip chip-ok']]);
  // An Optimize that left the file slower says so.
  const d = history();
  Object.assign(d.panels.tests.data.tests.files.find((f) => f.file === MERGE).optimize[0], { after: 12 });
  const w2 = show(d);
  const worse = Array.from(open(w2, MERGE).querySelectorAll('.tests-tl .tests-opt')).find((i) => i.dataset.issue === '600');
  assert.match(what(worse), /11\.0 → 12\.0 CPU s \(\+9%\)/);
  assert.deepEqual(chips(worse)[1], ['Did not help', 'chip chip-warn']);
});

// Bug it guards (D6): the run where an Optimize took effect was not seen, so the change in time could not be read.
test('Tests history: the first run after the landed Optimize is marked in the row\'s bars and in its runs', () => {
  const w = show(history());
  const bars = Array.from(rowOf(w, MERGE).querySelectorAll('.tests-bar'));
  assert.deepEqual(bars.map((b) => b.classList.contains('tests-bar-opt')), [false, true, false], 'oldest first: the run of 2 hours ago');
  assert.match(bars[1].title, /^11\.5 CPU s: the first run after Optimize #600 landed$/);
  const runs = Array.from(open(w, MERGE).querySelectorAll('.tests-runs .tests-run'));
  assert.deepEqual(runs.map((r) => r.classList.contains('tests-run-opt')), [false, true, false], 'newest first');
  assert.match(runs[1].textContent, /the first run after Optimize #600 landed/);
});

// Bug it guards (D6): once the first run after the landing left the row's kept runs, a later run was marked as the
// first run after Optimize. Here 5 timed runs came after #600 landed, and the row keeps only 2 of them.
test('Tests history: no run is marked when the first run after the landed Optimize is no longer kept', () => {
  const d = history();
  d.panels.tests.data.tests.files.find((f) => f.file === MERGE).optimize[0].sinceRuns = 5;
  const w = show(d);
  assert.equal(rowOf(w, MERGE).querySelector('.tests-bar-opt'), null);
  assert.equal(open(w, MERGE).querySelector('.tests-run-opt'), null);
});

// Bug it guards (D7): a file an Optimize merged away lost its history, or stayed in the table as if main had it. On
// v2 the table is in File Explorer, and Removed by Optimize with Recent actions in Edits, Removed & Actions.
test('Tests history: a file an Optimize merged shows under Removed by Optimize with its issue and the file that took its cases, and Recent actions names it as plain text', () => {
  assert.equal(rowOf(show(history()), OLD), undefined, 'not in the table');
  const w = v2({ query: '?tab=tests&view=history' });
  deliver(w, history());
  assert.equal(tp(w).querySelector('.tests-files'), null, 'no table in Edits, Removed & Actions');
  const sec = tp(w).querySelector('.tests-removed');
  assert.equal(sec.querySelector('h3').textContent, 'Removed by Optimize');
  const item = sec.querySelector('.tests-gone');
  assert.equal(item.dataset.file, OLD);
  // The file as code, then its facts as measures (#2957), its issue between them.
  assert.equal(item.querySelector('code.fact-file').textContent, OLD);
  assert.match(item.textContent, new RegExp(`^${OLD}Its last run5\\.0 CPU sIts median6\\.0 CPU s#620FixmergedLanded.+Its cases are now in${MERGE}$`));
  // Bug it guards: the file that took its cases was plain text, where the Board draws a file as code. In Recent actions
  // the Fix of #620, "merged into" it, draws it as code too.
  assert.deepEqual(Array.from(item.querySelectorAll('code.fact-file'), (c) => c.textContent), [OLD, MERGE]);
  const fix = Array.from(tp(w).querySelectorAll('.tests-results .tests-result-row[data-issue="620"] .fact-measure')).find((m) => m.querySelector('.fact-label').textContent === 'Fix');
  assert.equal(fix.querySelector('.fact-value').textContent, `merged into ${MERGE}`);
  assert.equal(fix.querySelector('.fact-value code.fact-file').textContent, MERGE, fix.outerHTML);
  // Bug it guards (#1436), on the same render: the guide said to click a file name in Recent actions to open its row, but the
  // name of a file an Optimize removed has no row, so it is plain text and a click does nothing. The name of a file that has a row is a button.
  const names = Array.from(tp(w).querySelectorAll('.tests-results .tests-result-file'));
  const old = names.find((n) => n.textContent === OLD), kept = names.find((n) => n.textContent === MERGE);
  assert.ok(old, `the removed file is listed: ${names.map((n) => n.textContent)}`);
  assert.equal(old.tagName, 'SPAN', 'plain text, no button');
  assert.ok(kept, `the file with a row is listed: ${names.map((n) => n.textContent)}`);
  assert.equal(kept.tagName, 'BUTTON');
  assert.ok(guide('board.md').includes('The name of a file that Optimize removed is plain text'), 'docs/board.md says the removed file has no button');
});

// Bug it guards: an Optimize that split a file into two (as the engine records one, conveyor/tests/speedproof.test.sh)
// drew only its first file as the Fix, in the opened row's Timeline and in Recent actions.
test('Tests history: a split into two files names both files as code in the Timeline\'s and Recent actions\' Fix', () => {
  const A = 'conveyor/tests/merge-a.test.sh', B = 'conveyor/tests/merge-b.test.sh', d = history();
  Object.assign(d.panels.tests.data.tests.files.find((f) => f.file === MERGE).optimize[0], { fix: 'split', into: [A, B] });
  // The Timeline is in File Explorer's opened row; Recent actions in Edits, Removed & Actions: one page of each.
  const w = v2({ query: '?tab=tests&view=history' });
  deliver(w, d);
  const fixOf = (el) => Array.from(el.querySelectorAll('.fact-measure')).find((m) => m.querySelector('.fact-label').textContent === 'Fix').querySelector('.fact-value');
  const timeline = Array.from(open(show(d), MERGE).querySelectorAll('.tests-tl .tests-opt')).find((i) => i.dataset.issue === '600');
  const recent = tp(w).querySelector('.tests-results .tests-result-row[data-issue="600"]');
  for (const [where, el] of [['Timeline', timeline], ['Recent actions', recent]]) {
    assert.ok(el, `${where} lists #600`);
    const v = fixOf(el);
    assert.equal(v.textContent, `split into ${A}, ${B}`, `${where}: ${v.outerHTML}`);
    assert.deepEqual(Array.from(v.querySelectorAll('code.fact-file'), (c) => c.textContent), [A, B], `${where}: ${v.outerHTML}`);
  }
});
