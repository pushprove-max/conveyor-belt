// SPDX-License-Identifier: Apache-2.0
// The Tests page's Commit patterns box (#2665, parts/tests-patterns.js): the watermark and the landed patterns' rates,
// the scan modes and the model of one run, each sent as POST control pattern-scan with its exact flags, Run scan
// disabled with no Tests model and no model picked, a running scan's bar, text, Stop and Copy, and the drawer of the
// newest scan that ended done, whose Dismiss and File are the only controls that send. Shared setup:
// dashboard-view.helpers.mjs (TA.snap()).
import assert from 'node:assert/strict';
import { boot, deliver, next, settle, act, cases, TA } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const { snap, tp, rec, type, pick, said, reply, ID1 } = TA;
const SCAN = 'ccccccccccc1', A = 'a'.repeat(40), B = 'b'.repeat(40);
// The project's origin (the Tests part's repoUrl), not the repository of the fixture's issue links (sample-project).
const ORIGIN = 'https://github.com/example/pattern-origin';
const box = (w) => tp(w).querySelector('.tests-patterns');
const posts = (w) => w.posts.splice(0).map((p) => [p.body.action, p.body.args]);
const LATEST = {
  id: SCAN, start: '2026-11-21T00:00:00Z', end: '2026-11-21T00:10:00Z', commit: A, cli: 'claude', model: 'claude-sonnet-5-5', effort: 'medium',
  mode: 'history', since: 'all', area: null, diffSpec: null, diffs: 'hotspots', skipped: [],
  patterns: [
    { id: 'sleep-poll', tier: 'TEST-INVARIANT', severity: 'P1', summary: 'Tests wait on a sleep loop', target: 'conveyor/tests/ckpt.sh', signature: null, baselinePerWeek: 2 },
    { id: 'unquoted-var', tier: 'LINT', severity: 'P2', summary: 'An unquoted variable splits a path', target: '.conveyor/lint-shell.sh', signature: 'sig-1', baselinePerWeek: 1.5 },
    { id: 'old-rule', tier: 'RULE-AUDIT', severity: 'P3', summary: 'A rule no card follows', target: 'conveyor/rules/card-core.md', signature: null, baselinePerWeek: 0.5 }],
  cards: [
    { n: 1, title: 'Lint `$var` unquoted in paths', pattern: 'unquoted-var', tier: 'LINT', target: '.conveyor/lint-shell.sh', proof: [A, B], body: 'Add a check of `$var`.\n\n## Done when\n- `lint-shell.sh` fails' },
    { n: 2, title: 'Wait on a FIFO, not `sleep`', pattern: 'sleep-poll', tier: 'TEST-INVARIANT', target: 'conveyor/tests/ckpt.sh', proof: [A], body: 'Use a FIFO.\n\n## Done when\n- no sleep' },
    { n: 3, title: 'Drop the old rule', pattern: 'old-rule', tier: 'RULE-AUDIT', target: 'conveyor/rules/card-core.md', proof: [B], body: 'Drop it.\n\n## Done when\n- gone' }],
};
const entry = (id, status, o = {}) => ({ id, tier: 'LINT', severity: 'P2', summary: `The ${id} bug`, target: 'a.sh', status, baselinePerWeek: 1, afterPerWeek: null, landedSha: null, ...o });
// The store: two patterns proposed, one dismissed, and five landed: one that helped, one that still recurs, one with no
// rate after it yet, one with no signature, which the engine never measures, and one stored with a signature a scan
// counts no commits of (raw-fsyn, signatureKnown false), which no scan will rate either.
const PS = {
  running: null, latest: LATEST, watermarkSha: A, commitsSinceWatermark: 7, lastScanId: SCAN, lastScanAt: '2026-11-21T00:10:00Z',
  patterns: [entry('sleep-poll', 'proposed'), entry('unquoted-var', 'proposed'), entry('old-rule', 'dismissed', { dismissReason: 'Covered by `lint-js.sh`' }),
    entry('fewer-retries', 'landed', { baselinePerWeek: 3, afterPerWeek: 1, landedSha: A, signature: 'sig-3' }),
    entry('lock-race', 'landed', { baselinePerWeek: 1, afterPerWeek: 1.5, landedSha: B, signature: 'sig-4' }),
    entry('new-lint', 'landed', { baselinePerWeek: 2, landedSha: B, signature: 'sig-5' }), entry('no-sig', 'landed', { baselinePerWeek: 2, landedSha: B, signature: null }),
    entry('sig-typo', 'landed', { baselinePerWeek: 2, landedSha: B, signature: 'raw-fsyn', signatureKnown: false })],
  tracked: [{ id: 'fewer-retries', landedSha: A, baselinePerWeek: 3, afterPerWeek: 1, delta: -2 }, { id: 'lock-race', landedSha: B, baselinePerWeek: 1, afterPerWeek: 1.5, delta: 0.5 }],
};
const EMPTY = { running: null, latest: null, watermarkSha: null, commitsSinceWatermark: null, lastScanId: null, lastScanAt: null, patterns: [], tracked: [] };
// A snapshot of the Tests page with tests.patternScan <ps>, of a project whose origin is ORIGIN.
function withScan(o = {}, ps = PS) {
  const d = snap(o);
  d.panels.tests.data.tests.patternScan = ps;
  d.panels.tests.data.repoUrl = ORIGIN;
  return d;
}

// Bugs it guards: with no Tests model and no model picked, Run scan could be clicked and sent a scan the build machine
// refuses, with no word of why; a model picked for one run was not sent as --model, so the scan ran on no model; a
// store with no watermark read as scanned.
test('Commit patterns: Run scan is disabled with no Tests model and no model picked; a model picked for the run is sent as --model', async () => {
  const w = boot({ tab: 'tests' });
  deliver(w, withScan({ model: null }, EMPTY));
  assert.equal(box(w).querySelector('.tests-patterns-mark').textContent, 'Not scanned yet.');
  assert.equal(box(w).querySelector('.tests-patterns-eff').textContent, 'No landed pattern has a rate after it yet.');
  const run = act(box(w), 'pattern-run');
  assert.equal(run.disabled, true, 'Run scan is disabled with no Tests model and no model picked');
  assert.equal(run.nextElementSibling.textContent, 'Set the Tests model first. Or pick a CLI, a model and an effort for this scan.');
  run.click();
  assert.equal(w.posts.length, 0, 'a click on the disabled button sends nothing');

  pick(act(box(w), 'pattern-cli'), 'codex');
  assert.equal(w.posts.length, 0, 'picking a model sends nothing');
  assert.deepEqual([act(box(w), 'pattern-model').value, act(box(w), 'pattern-effort').value], ['gpt-6.1-sol', 'high'], 'the CLI\'s first model and an effort it takes');
  assert.equal(act(box(w), 'pattern-run').disabled, false, 'a model picked for the run enables Run scan');
  w.reply = reply('0123456789ab');
  act(box(w), 'pattern-run').click();
  assert.deepEqual(posts(w), [['pattern-scan', ['--source', 'both', '--model', 'codex:gpt-6.1-sol:high']]]);
  await settle();
});

// Bugs it guards: a mode sent the flags of another (Last 30d as all, an area with no --area, a diff as --since), or the
// default in place of the path or range typed; an empty area or range was sent; the range typed was lost at the next
// snapshot; the watermark's commits or the landed patterns' rates were not said; a Diff scan with no Source picked sent
// --source both, so it read the self-heals the engine leaves out of a diff.
test('Commit patterns: each mode sends its exact flags, an empty area or diff sends nothing, and the range typed stays across a snapshot', async () => {
  const w = boot({ tab: 'tests' });
  deliver(w, withScan());
  assert.equal(box(w).querySelector('.tests-patterns-mark').textContent, '7 commits since last scan.');
  assert.equal(box(w).querySelector('.tests-patterns-eff').textContent, '1 of 2 landed patterns reduced recurrence.');
  const MODES = [['incremental', null, []], ['30d', null, ['--since', '30d']], ['all', null, ['--since', 'all']],
    ['area', 'conveyor/lib/', ['--since', 'all', '--area', 'conveyor/lib/']], ['diff', 'v1.0.0..main', ['--diff', 'v1.0.0..main']]];
  for (const [mode, typed, args] of MODES) {
    pick(act(box(w), 'pattern-mode'), mode);
    if (typed) type(act(box(w), `pattern-${mode}`), typed);
    w.reply = reply('0123456789ab');
    act(box(w), 'pattern-run').click();
    // The Source goes after the mode's flags: not picked, Commits only for a Diff scan (the engine's own default with
    // --diff), Commits + Self-heals for the others.
    assert.deepEqual(posts(w), [['pattern-scan', [...args, '--source', mode === 'diff' ? 'commits' : 'both']]], `the mode ${mode}`);
    await settle();
  }
  next(w, withScan());
  assert.equal(act(box(w), 'pattern-diff').value, 'v1.0.0..main', 'the range typed stays at the next snapshot');
  for (const [mode, why] of [['diff', 'Not started: type the range (base..head) or the commit SHA to scan.'], ['area', 'Not started: type the area or file to scan.']]) {
    pick(act(box(w), 'pattern-mode'), mode);
    type(act(box(w), `pattern-${mode}`), '  ');
    act(box(w), 'pattern-run').click();
    assert.equal(w.posts.length, 0, `an empty ${mode} is not sent`);
    assert.equal(said(w), why);
  }
});

// Bugs it guards: a running scan showed no bar, no text, no Stop or no Copy; its text stayed the first one sent while
// the next snapshots brought more; Copy copied nothing, or the text of an earlier snapshot; its Stop sent testaction
// stop, or stopped another action.
test('Commit patterns: a running scan shows its bar, text as it comes, Stop and Copy, and Stop sends pattern-scan stop', async () => {
  const w = boot({ tab: 'tests' }), copied = [], MORE = 'Reading 40 commits.\nFound 3 patterns.\n';
  Object.defineProperty(w.navigator, 'clipboard', { value: { writeText: (t) => { copied.push(t); return Promise.resolve(); } } });
  deliver(w, withScan({ acts: [rec({ action: 'pattern-scan', file: null, text: 'Reading 40 commits.\n' })] }, { ...PS, latest: null }));
  const live = () => box(w).querySelector('.tests-patterns-live');
  assert.ok(live(), 'a running scan has its box');
  assert.equal(act(box(w), 'pattern-run'), null, 'no second Run scan while one runs');
  assert.equal(live().querySelector('progress').getAttribute('aria-label'), 'Time used: Commit pattern scan');
  assert.equal(live().querySelector('pre.tests-out').textContent, 'Reading 40 commits.\n', 'the text so far shows');
  next(w, withScan({ acts: [rec({ action: 'pattern-scan', file: null, text: MORE })] }, { ...PS, latest: null }));
  assert.equal(live().querySelector('pre.tests-out').textContent, MORE, 'the text of the next snapshot shows');
  act(live(), 'pattern-copy').click();
  await settle();
  assert.deepEqual(copied, [MORE], 'Copy copies the text as it is now');
  assert.equal(said(w), 'Copied.');
  w.reply = reply('conveyor: stopped');
  act(live(), 'pattern-stop').click();
  assert.deepEqual(posts(w), [['pattern-scan', ['stop', ID1]]]);
  await settle();
});

// Bug it guards: a card's Copy copied its original text after the preview showed an edit, as the redraw of a checkbox
// toggle keeps the Copy button (put()) and its click listener held the text of its first draw.
test('Commit patterns: after an edit and a redraw, a card\'s Copy copies the edited text the preview shows', async () => {
  const w = boot({ tab: 'tests' }), copied = [], EDIT = 'Use a FIFO barrier.\n\n## Done when\n- no sleep poll';
  Object.defineProperty(w.navigator, 'clipboard', { value: { writeText: (t) => { copied.push(t); return Promise.resolve(); } } });
  deliver(w, withScan());
  const card = () => box(w).querySelector('.tests-patterns-card[data-item="card:2"]');
  const copy = () => card().querySelector('.tests-patterns-body .output-copy');
  const first = copy();
  type(act(card(), 'pattern-card-body'), EDIT);
  act(card(), 'pattern-card').click();
  assert.equal(copy(), first, 'the redraw keeps the Copy button (the path of the bug)');
  assert.equal(card().querySelector('.tests-patterns-body .text-rows').textContent, 'Use a FIFO barrier.## Done when- no sleep poll', 'the preview shows the edit');
  copy().click();
  await settle();
  assert.deepEqual(copied, [EDIT], 'Copy copies the edited text, not the scan\'s');
});

// Bug it guards: File sent large edits in parts, one request after another, so the host filed the first cards before
// it refused an edit of a later part (it checks every edit of one request before it files any). Five cards of 2,180
// three-byte characters each (over 32,768 bytes) go in one request, the fifth with no Done-when item: one refusal, and
// no second request.
test('Commit patterns: File sends every selected card and edit in one request, however large', async () => {
  const w = boot({ tab: 'tests' }), FIVE = [1, 2, 3, 4, 5];
  const body = (n) => `${'€'.repeat(2180)}\n${n === 5 ? 'No list here' : `## Done when\n- card ${n} ok`}`;
  const cards = FIVE.map((n) => ({ ...LATEST.cards[1], n, title: `Card ${n}` }));
  deliver(w, withScan({}, { ...PS, latest: { ...LATEST, cards } }));
  const card = (n) => box(w).querySelector(`.tests-patterns-card[data-item="card:${n}"]`);
  FIVE.forEach((n) => type(act(card(n), 'pattern-card-body'), body(n)));
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('conveyor: the text of card 5 has no Done-when item; nothing filed') };
  act(box(w).querySelector('.tests-patterns-drawer'), 'pattern-file').click();
  await settle();
  await settle();
  const edit = (n) => ['--edit', String(n), `Card ${n}`, body(n)];
  assert.deepEqual(posts(w), [['pattern-scan-file', [SCAN, '--cards', '1,2,3,4,5', ...FIVE.flatMap(edit)]]], 'one request, all five cards and edits');
  assert.match(said(w), /^Not done: .*nothing filed/);
});

// Bugs it guards: the patterns were not grouped by tier in order; a backticked name, card text or dismissal reason
// showed its backticks, not a code span; a card's proof had no link to its commits, or linked them only through an
// issue of a test run, not the project's origin; a dismissed pattern's card could be filed; a box ticked, a text typed
// or a reason typed sent something; Dismiss sent with no reason; File sent a card not selected or the scan's text in
// place of the one edited; a card filed stayed chosen, so the next File sent it again with its edit and the build
// machine refused the whole request; a landed pattern did not say whether its rate went down, or said Waiting for
// commits for one with no signature, which is never measured.
test('Commit patterns: the drawer groups by tier, draws code spans, and sends only on Dismiss and File; landed patterns say Helped, Still recurring, Waiting or Not measured', async () => {
  const w = boot({ tab: 'tests' });
  deliver(w, withScan());
  const drawer = () => box(w).querySelector('.tests-patterns-drawer');
  const pat = (id) => drawer().querySelector(`.tests-patterns-pattern[data-item="pattern:${id}"]`);
  const card = (n) => drawer().querySelector(`.tests-patterns-card[data-item="card:${n}"]`);
  assert.ok(drawer().open, 'the drawer is open');
  assert.deepEqual(Array.from(drawer().querySelectorAll('.tests-patterns-tier > .board-label'), (x) => x.textContent), ['Lint checks', 'Test invariants', 'Ignored rules']);
  assert.deepEqual(Array.from(pat('unquoted-var').querySelectorAll(':scope > .chip'), (x) => [x.textContent, x.className]).slice(0, 2),
    [['P2', 'chip chip-warn'], ['Recurs 1.5 a week', 'chip chip-info']], 'the severity and the recurrence as chips');
  const title = card(1).querySelector('.tests-patterns-title');
  assert.equal(title.querySelector('code').textContent, '$var', 'a backticked name is a code span');
  assert.ok(!title.textContent.includes('`'), 'no backtick shows');
  assert.equal(pat('sleep-poll').querySelector('.tests-patterns-summary code').textContent, 'conveyor/tests/ckpt.sh');
  const body = card(1).querySelector('.tests-patterns-body');
  assert.deepEqual(Array.from(body.querySelectorAll('code'), (c) => c.textContent), ['$var', 'lint-shell.sh'], 'the card\'s text draws its code spans');
  assert.ok(!body.querySelector('.text-rows').textContent.includes('`'), 'no backtick shows in the card\'s text');
  assert.deepEqual(Array.from(card(1).querySelectorAll('a.tests-patterns-proof'), (a) => a.href),
    [`${ORIGIN}/commit/${A}`, `${ORIGIN}/commit/${B}`], 'the proof links to the commits in the project\'s origin');
  const why = pat('old-rule').querySelector('.tests-patterns-why');
  assert.equal(why.querySelector('code').textContent, 'lint-js.sh', 'the dismissal reason draws its code span');
  assert.equal(why.textContent, 'Covered by lint-js.sh', 'no backtick shows in the reason');
  assert.equal(act(pat('old-rule'), 'pattern-dismiss'), null, 'a dismissed pattern has no Dismiss');
  assert.equal(act(card(3), 'pattern-card').disabled, true, 'a dismissed pattern\'s card cannot be chosen');
  assert.equal(act(drawer(), 'pattern-file').textContent, 'File 2 selected cards');

  act(card(2), 'pattern-card').click();
  assert.equal(act(drawer(), 'pattern-file').textContent, 'File 1 selected card');
  type(act(card(1), 'pattern-card-title'), 'Lint unquoted `$var`');
  type(act(card(1), 'pattern-card-body'), 'Add the check.\n\n## Done when\n- it fails');
  type(act(pat('sleep-poll'), 'pattern-why'), 'Covered by the FIFO helper');
  assert.equal(w.posts.length, 0, 'ticking a box or typing a title, text or reason sends nothing');
  act(pat('unquoted-var'), 'pattern-dismiss').click();
  assert.equal(w.posts.length, 0, 'Dismiss with no reason sends nothing');
  assert.equal(said(w), 'Not dismissed: give the reason unquoted-var is an accepted limit.');

  w.reply = reply('Pattern sleep-poll: dismissed');
  act(pat('sleep-poll'), 'pattern-dismiss').click();
  assert.deepEqual(posts(w), [['pattern-scan-dismiss', [SCAN, 'sleep-poll', '--why', 'Covered by the FIFO helper']]]);
  await settle();
  w.reply = reply('Card 1: #101');
  act(drawer(), 'pattern-file').click();
  assert.deepEqual(posts(w), [['pattern-scan-file', [SCAN, '--cards', '1', '--edit', '1', 'Lint unquoted `$var`', 'Add the check.\n\n## Done when\n- it fails']]]);
  await settle();
  assert.match(said(w), /^Filed: Card 1: #101/);

  // The next snapshot says card 1 filed: it cannot be chosen or edited, and File with card 2 sends card 2 alone, with no
  // edit of card 1 (the engine refuses an edit of a card filed before, and the whole request with it).
  next(w, withScan({}, { ...PS, latest: { ...LATEST, filed: { 1: '#101' } }, patterns: PS.patterns.map((x) => (x.id === 'unquoted-var' ? { ...x, status: 'filed', filedIssue: 101 } : x)) }));
  assert.equal(act(card(1), 'pattern-card').disabled, true, 'a card filed cannot be chosen');
  assert.equal(act(card(1), 'pattern-card').checked, false, 'a card filed is not checked');
  assert.equal(act(card(1), 'pattern-card-title'), null, 'a card filed has no editor');
  assert.match(card(1).textContent, /Filed as #101/);
  assert.equal(act(drawer(), 'pattern-file').disabled, true, 'no card left selected');
  act(card(2), 'pattern-card').click();
  w.reply = reply('Card 2: #102');
  act(drawer(), 'pattern-file').click();
  assert.deepEqual(posts(w), [['pattern-scan-file', [SCAN, '--cards', '2']]]);
  await settle();

  const after = Array.from(box(w).querySelectorAll('.tests-patterns-after'), (li) => Array.from(li.querySelectorAll(':scope > .chip'), (c) => c.textContent));
  assert.deepEqual(after, [['Before → After: 3 → 1 a week', 'Helped'], ['Before → After: 1 → 1.5 a week', 'Still recurring'],
    ['Before → After: no rate after yet', 'Waiting for commits'], ['Before → After: no signature to count', 'Not measured'],
    // Bug it catches: a landed pattern stored with a signature no scan counts (raw-fsyn) waited for commits for ever.
    ['Before → After: no scan counts its signature', 'Not measured']]);
});
