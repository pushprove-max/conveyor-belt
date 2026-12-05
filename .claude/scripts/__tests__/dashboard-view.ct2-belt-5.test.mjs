// SPDX-License-Identifier: Apache-2.0
// A card on Control Tower v2's page (index.html), how it moves along its steps: its row and track as its step changes,
// its Test step, its times, the step in progress, and its steps as bars on one time axis, at Live Floor's On the Belt
// and Landed Today. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { css, T0, iso, clone, deliver, next, tick, P, STEPS, DETAIL, trackOf, timesOf, counts, full, cases, openEvery, measures, factText } from './dashboard-view.helpers.mjs';
import { v2, $, shown, CT } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// The track the snapshot sends for a card blocked after Test failed, from its own track() (conveyor/pylib/snapshot/track.py)
// on a log as testroute() (lib/mainred.sh) makes it: Test failed again after each of the TESTFIXES (3) test-fix rounds, a
// fix and its review, so Fix is done. One python3 start, as only the real code gives the shape it sends.
const blockedAfterTest = () => JSON.parse(execFileSync('python3', ['-I', '-c', `import sys, json
sys.path.insert(0, ${JSON.stringify(fileURLToPath(new URL('../../../conveyor', import.meta.url)))})
from pylib.snapshot import track
L = lambda step, t, **k: {"step": step, "time": "2026-12-04T" + t + "Z", **k}
M = lambda m: "10:%02d:00" % m
print(json.dumps(track.track({"card": "c2-13", "issue": 13, "step": "blocked", "result": "blocked", "x": {"log": [
  L("picked", "10:00:00"), L("worktree", "10:01:00", took=5), L("deps", "10:02:00", took=2), L("brief", "10:03:00", took=1),
  L("start", "10:03:01", of="build"), L("build", "10:20:00", took=900), L("review", "10:25:00", took=200, verdict="GO", round=1),
  L("start", "10:25:01", of="test"), L("test", "10:30:00", took=280, result="fail")] + [x for k in range(3) for x in (
  L("start", M(31 + 9 * k), of="fix"), L("fix", M(34 + 9 * k), took=170), L("review", M(36 + 9 * k), took=110, verdict="GO", round=2 + k),
  L("start", M(37 + 9 * k), of="test"), L("test", M(39 + 9 * k), took=110, result="fail"))] + [L("blocked", "10:58:00", took=1)]}}, 3, None)))`], { encoding: 'utf8' }));
// The page's waiting frames, run in order: a beat puts its class back two frames after the tick (belt.js).
const frames = (w) => { for (let i = 0; i < 5 && w.frames.length; i += 1) w.frames.splice(0).forEach((f) => f()); };

// ---- motion: a card moves along its steps, numbers count, a new item draws the eye once ----
test('a card keeps its row and each step of its track as its step changes, so only what changed is redrawn', () => {
  const w = v2();
  deliver(w, full());
  const row = shown(w, 'belt').querySelector('li[data-key="sample:c3-63"]');
  const track = row.querySelector('ol.track6'), steps = Array.from(track.children);
  const marks = () => Array.from(track.children, (s) => ({ done: '+', now: '>', skipped: '-', failed: '!', todo: '.' }[s.dataset.state])).join('');
  const names = () => Array.from(track.children, (s) => s.querySelector('.step-name').textContent);
  assert.deepEqual(names(), ['Build', 'Review 2 of 3', 'Fix', 'Test', 'Land', 'Push'], 'the six steps, in order; a step that ran more than once shows its count');
  assert.equal(marks(), '+>+...');
  assert.equal(track.querySelector('[aria-current="step"]').querySelector('.step-name').textContent, 'Review 2 of 3');
  assert.equal(steps[0].getAttribute('aria-label'), 'Build: done, took 30 s', 'a state is never colour alone');
  assert.deepEqual(Array.from(track.children, (s) => s.querySelector('.step-mark').textContent), ['✓', '▶', '✓', '·', '·', '·'], 'each state has a mark of its own shape');
  assert.equal(steps[0].querySelector('.step-time').textContent, '30 s', 'a done step says how long it took');
  assert.equal(steps[1].querySelector('.step-time').textContent, '5 min', 'the step in progress, its running time');
  assert.deepEqual(Array.from(track.children, (s) => s.querySelector('.join').dataset.filled), ['true', 'true', 'true', 'false', 'false', 'false'], 'the joins fill as the card moves on');
  assert.ok(!row.classList.contains('enter'), 'the first cards do not animate in');
  // Every step a card can be at: Fix skipped after a GO; Build skipped for a card landed from a kept patch; a card
  // that landed and is being pushed has Land done and Push current; a failed push is Push failed with its reason.
  // A fix's pill names what started it from its steps (the test below); a track without them says Fix alone.
  for (const [m, label, over, pill] of [['>.....', 'building'], ['++>...', 'fix after review 1', {}, 'Fix'], ['++->..', 'tests'], ['++-+>.', 'landing'], ['-+-+>.', 'landing'],
    ['++-++>', 'pushing'], ['++-++!', 'push failed; it is tried again', { reason: 'pre-push hook refused' }], ['++-++>', 'waiting for GitHub to close the issue']]) {
    const data = full();
    data.panels.belt.data.cards[0].track = trackOf(m, label, over);
    next(w, data);
    const again = shown(w, 'belt').querySelector('li[data-key="sample:c3-63"]');
    assert.equal(again, row, `the card's row is the same element at ${label}`);
    assert.deepEqual(Array.from(track.children), steps, 'and so is each of its steps');
    assert.equal(marks(), m, `the track at ${label}`);
    assert.deepEqual(names().map((n) => n.replace(/ .*/, '')), STEPS, 'the order is Build, Review, Fix, Test, Land, Push at every step');
    assert.ok(row.querySelector('.row-main .chip').textContent.includes(pill || label[0].toUpperCase() + label.slice(1)));
  }
  // A failed push: Push failed, and why.
  assert.equal(track.children[5].dataset.state, 'now');
  const failed = full();
  failed.panels.belt.data.cards[0].track = trackOf('++-++!', 'push failed; it is tried again', { reason: 'pre-push hook refused' });
  next(w, failed);
  assert.equal(track.children[5].dataset.state, 'failed');
  assert.match(track.children[5].getAttribute('aria-label'), /^Push: failed: pre-push hook refused$/);
  assert.match(row.querySelector('.track-now').textContent, /Push failed: pre-push hook refused/);
  // A skipped Fix shows as skipped: its dash, struck through, and the word.
  const skipped = full();
  skipped.panels.belt.data.cards[0].track = trackOf('++->..', 'tests');
  next(w, skipped);
  assert.equal(track.children[2].dataset.state, 'skipped');
  assert.equal(track.children[2].querySelector('.step-mark').textContent, '–');
  assert.equal(track.children[2].getAttribute('aria-label'), 'Fix: skipped');
  // Every recorded step, on demand.
  assert.equal(row.querySelector('details.track-detail').open, false);
  const det = openEvery(w, row.querySelector('details.track-detail'));
  assert.deepEqual(Array.from(det.querySelectorAll('.timeline > li .tl-label'), (l) => l.textContent),
    ['Setup', 'Build', 'Review 1', 'Fix 1', 'Review 2', 'Fix 2', 'Review 3', 'Tests', 'Rebuild', 'Land', 'Push', 'Issue closed', 'Follow-ups filed'],
    'every recorded step but the queue, the set-up folded into one');
  assert.deepEqual(Array.from(det.querySelectorAll('.tl-parts li'), (li) => li.textContent.split(':')[0]), DETAIL.slice(1, 5));
  const data = full();
  data.panels.belt.data.cards.push({ repo: 'sample', card: 'c7-9', issue: 9, title: 'New card', url: `${P}/9`, step: 'odd-step', review: null, of: 3, stepAt: iso(T0), model: null, tokens: { claude: 0, codex: 0 }, usd: null, reading: true });
  next(w, data);
  const added = shown(w, 'belt').querySelector('li[data-key="sample:c7-9"]');
  assert.ok(added.classList.contains('enter'), 'a card that joins the belt comes in with motion');
  assert.equal(added.querySelector('.track6').hidden, true, 'a card whose snapshot gives no track shows none, and no step of the page\'s own guessing');
  assert.match(added.textContent, /Step: odd-step.*no AI model in this step.*not priced/);
  // A card in the Test step runs no model by design: its line says so, and does not read as an error.
  data.panels.belt.data.cards.push({ repo: 'sample', card: 'c8-10', issue: 10, title: 'Testing card', url: `${P}/10`, step: 'tests', review: null, of: 3, stepAt: iso(T0), model: null, tokens: { claude: 0, codex: 0 }, usd: null, reading: true });
  next(w, data);
  const testing = shown(w, 'belt').querySelector('li[data-key="sample:c8-10"]');
  assert.match(testing.querySelector('.row-meta').textContent, /running tests/);
  assert.doesNotMatch(shown(w, 'belt').textContent, /no model for this step/, 'no card reads as if its step lacked a model');
  data.panels.belt.data.cards.pop();
  data.panels.belt.data.cards.shift();
  next(w, data);
  assert.equal(shown(w, 'belt').querySelector('li[data-key="sample:c3-63"]'), null, 'a card that left the belt leaves the list');
});

// Issue 650: a fix the Done-when check on the build's reply started runs before the first review. Bug: the strip read
// Build ✓, Review 1 of 3 (running), Fix ✓, as if the fix came after the review. Its tracks are track.jq's for build,
// fix 1 (reply check), review 1 (running); the fix running; and build, review 1 (NO-GO), fix 1 (review findings), review 2.
test('a reply-check fix shows on the Build step, and Fix is ticked only for a fix after a review', () => {
  const w = v2();
  const row = () => shown(w, 'belt').querySelector('li[data-key="sample:c3-63"]');
  const strip = () => Array.from(row().querySelector('ol.track6').children, (s) => [s.querySelector('.step-mark').textContent, s.querySelector('.step-name').textContent]);
  const show = (marks, label, at, build, n) => {
    const data = full(), t = trackOf(marks, label, { at });
    t.steps[1].n = n[0]; t.steps[2].n = n[1];
    if (build) t.steps[0].replyFix = build;
    data.panels.belt.data.cards[0].track = t;
    next(w, data);
    return strip();
  };
  deliver(w, full());
  assert.deepEqual(show('+>....', 'review 1 of 3', 1, 'done', [1, 0]),
    [['✓', 'Build · reply check fixed'], ['▶', 'Review 1 of 3'], ['·', 'Fix'], ['·', 'Test'], ['·', 'Land'], ['·', 'Push']]);
  assert.match(row().querySelector('ol.track6').children[0].getAttribute('aria-label'), /^Build · reply check fixed: done/);
  assert.deepEqual(show('>.....', 'fix after review 0', 0, 'now', [0, 0]).slice(0, 3), [['▶', 'Build · reply check fix'], ['·', 'Review'], ['·', 'Fix']]);
  assert.deepEqual(show('+>+...', 'review 2 of 3', 1, null, [2, 1]).slice(0, 3), [['✓', 'Build'], ['▶', 'Review 2 of 3'], ['✓', 'Fix']]);
});

// Issue 261 (track.jq lintFix). Bugs: the review gate's lint fix after the build read as a Fix round before the first
// review, and the landing gate's as a bare "Fix 2", so a lint fix could not be told from a review's.
test('a lint fix shows on Build at the review gate and as "Fix N: lint findings" at the landing gate', () => {
  const w = v2();
  const row = () => shown(w, 'belt').querySelector('li[data-key="sample:c3-63"]');
  const strip = () => Array.from(row().querySelector('ol.track6').children, (s) => [s.querySelector('.step-mark').textContent, s.querySelector('.step-name').textContent]);
  const show = (marks, label, at, set, n) => {
    const data = full(), t = trackOf(marks, label, { at });
    t.steps[1].n = n[0]; t.steps[2].n = n[1];
    set(t.steps, t);
    data.panels.belt.data.cards[0].track = t;
    next(w, data);
    return strip().slice(0, 3);
  };
  deliver(w, full());
  assert.deepEqual(show('>.....', 'fix after review 0', 0, (s) => { s[0].lintFix = 'now'; }, [0, 0]), [['▶', 'Build · lint fix'], ['·', 'Review'], ['·', 'Fix']]);
  assert.equal(row().querySelector('.row-main .chip').textContent, 'Build · lint fix', 'the pill names the step as the strip does');
  assert.deepEqual(show('+>....', 'review 1 of 3', 1, (s) => { s[0].lintFix = 'done'; }, [1, 0]), [['✓', 'Build · lint fixed'], ['▶', 'Review 1 of 3'], ['·', 'Fix']]);
  assert.deepEqual(show('++>...', 'fix after review 2', 2, (s) => { s[2].lintFix = 'now'; }, [2, 2]), [['✓', 'Build'], ['✓', 'Review 2 of 3'], ['▶', 'Fix 2: lint findings']]);
  // Issue 1110. Bug it catches: at the review gate's lint fix after review 1's fix (t_lintgatefix's second), the strip
  // said "Fix 1: lint findings" and the pill and its bar "Fix 3", counting the Build lint fix and the review fix lines.
  const LINT = 'lint: 1 finding(s) of the change', lint = { name: 'lint', state: 'done', sec: 5 };
  const recs = [{ name: 'building', state: 'done', sec: 600 }, lint, { name: 'fix 1', state: 'done', sec: 60, reason: LINT }, lint,
    { name: 'review 1 (NO-GO)', state: 'done', sec: 120 }, { name: 'fix 2', state: 'done', sec: 300 }, lint, { name: 'fix after review 1', state: 'now', sec: null }];
  assert.deepEqual(show('++>...', 'fix after review 1', 2, (s, t) => { s[0].lintFix = 'done'; s[2].lintFix = 'now'; t.records = recs; }, [1, 1])[2], ['▶', 'Fix 1: lint findings']);
  assert.equal(row().querySelector('.row-main .chip').textContent, 'Fix 1: lint findings', 'the pill numbers the fix as the strip does');
  const bars = openEvery(w, row().querySelector('details.track-detail')).querySelectorAll('.timeline > li.tl-item .tl-label');
  assert.equal(bars[bars.length - 1].textContent, 'Fix 1: lint findings', 'the bar in progress numbers the fix as the strip does');
  // Bug it catches (review of 1110): once that fix's line is "fix 3", its bar said "Fix 3: lint findings", and the Build
  // lint fix's bar "Fix 1: lint findings": each lint line names its gate (track.jq gate), so each keeps its name.
  // Bug it catches (review of 1110): the review fix's bar said "Fix 2: review findings", its own lint fix's "Fix 1": a
  // fix is numbered by its Fix round, so the two share one.
  const gated = { ...lint, gate: 'review' }, done = [...recs.slice(0, -1).map((r) => (r === lint ? gated : r)), { name: 'fix 3', state: 'done', sec: 60, reason: LINT }, gated];
  const fixBars = (records) => {
    show('+>+...', 'review 2 of 3', 1, (s, t) => { s[0].lintFix = 'done'; t.records = [...records, { name: 'review 2 of 3', state: 'now', sec: null }]; }, [2, 1]);
    return Array.from(openEvery(w, row().querySelector('details.track-detail')).querySelectorAll('.timeline > li.tl-item .tl-label'), (b) => b.textContent)
      .filter((x) => /^(Build|Fix|Land) /.test(x));
  };
  assert.deepEqual(fixBars(done), ['Build · lint fix', 'Fix 1: review findings', 'Fix 1: lint findings'], 'a finished lint fix keeps the name it had while it ran');
  // Bug it catches (review of 1110): with no case for them, the landing gate's lint fix (a Fix round of its own) and the
  // review gate's after a rebuild (Land's) could lose their names unseen.
  const more = [...done, { name: 'tests passed', state: 'done', sec: 60 }, { ...lint, gate: 'land' }, { name: 'fix 4', state: 'done', sec: 60, reason: LINT },
    { name: 'rebuild', state: 'done', sec: 60 }, gated, { name: 'fix 5', state: 'done', sec: 60, reason: LINT }];
  assert.deepEqual(fixBars(more).slice(3), ['Fix 2: lint findings', 'Land · lint fix'], 'the landing gate\'s lint fix is a round; the review gate\'s after a rebuild is Land\'s');
  // Bug it catches: the review gate's lint fix after a rebuild (on Land) read as a plain "Land".
  show('++-+>.', 'fix after review 1', 4, (s) => { s[4].lintFix = 'now'; }, [1, 0]);
  assert.equal(row().querySelector('ol.track6').children[4].querySelector('.step-name').textContent, 'Land · lint fix');
  assert.equal(row().querySelector('.row-main .chip').textContent, 'Land · lint fix', 'the pill names the step as the strip does');
});

// Bug: a card in its Test step showed only its turns (always 0: a test run has no model) and when it last printed,
// and a run of one test file with 205 cases read "0 of 1" until it ended. Its live line and its "Every step" say how
// many tests have run of how many and how many failed (track.tests); with no case count, its test files (track.files).
test('a card in its Test step shows its tests run of how many and those failed, else its test files, and no turns', () => {
  const w = v2();
  const data = full(), c = data.panels.belt.data.cards[0];
  Object.assign(c, { step: 'tests', model: null, live: { turns: 4, lastOutputAt: iso(T0 - 4000), action: null } });
  c.track = trackOf('++-+..', 'tests', { at: 3, files: { run: 3, of: 6 }, tests: { done: 3, of: 5, failed: 1 } });
  c.track.steps[3].state = 'now';
  c.track.detail[11].state = 'now'; c.track.detailAt = 11;
  deliver(w, data);
  const row = () => shown(w, 'belt').querySelector('li[data-key="sample:c3-63"]');
  openEvery(w, row().querySelector('details.track-detail'));
  const live = () => row().querySelector('.track-now').textContent;
  const detail = () => Array.from(row().querySelectorAll('.track-detail .tl-tests'), (p) => p.textContent);
  assert.match(live(), /3 of 5 tests · 1 failed/, `the live line counts the tests: ${live()}`);
  assert.doesNotMatch(live(), /test files/, 'the files are not drawn beside the tests');
  assert.doesNotMatch(live(), /turn/, `a test run, which runs no model, shows no turns count: ${live()}`);
  assert.deepEqual(detail(), ['3 of 5 tests · 1 failed'], 'the step in progress in "Every step" says it too, once');
  const none = clone(data);
  none.panels.belt.data.cards[0].track.tests = { done: 2, of: 5, failed: 0 };
  next(w, none);
  assert.match(live(), /2 of 5 tests(?! ·)/, `no failed count while none failed: ${live()}`);
  const files = clone(data);
  files.panels.belt.data.cards[0].track.tests = null;
  next(w, files);
  assert.match(live(), /3 of 6 test files/, `with no case count, the test files: ${live()}`);
  assert.doesNotMatch(live(), /turn/);
  assert.deepEqual(detail(), ['3 of 6 test files']);
  // Bug (#15): a run of one file read "1 of 1 test files".
  const one = clone(files);
  one.panels.belt.data.cards[0].track.files = { run: 1, of: 1 };
  next(w, one);
  assert.match(live(), /1 of 1 test file(?!s)/, `one file is singular: ${live()}`);
  // Bug (#360): a run that ran more test files than it selected read "101 of 86". The engine counts it 86 of 86 with
  // over: the extra files are said apart.
  const over = clone(files);
  over.panels.belt.data.cards[0].track.files = { run: 86, of: 86, over: 15 };
  next(w, over);
  assert.match(live(), /86 of 86 test files · 15 more files than selected/, `the extra files are their own warning: ${live()}`);
  // A build session's turns are still drawn.
  const build = full();
  build.panels.belt.data.cards[0].live = { turns: 4, lastOutputAt: iso(T0 - 4000), action: null };
  next(w, build);
  assert.match(live(), /4 model replies/);
  assert.deepEqual(detail(), [], 'a card in no test run says nothing of tests');
});

// Bug it catches (#281): while a bug card's new tests ran on main's code without its fix (mainrun/<card>.unfixed.live),
// the Board named the review that comes after it ("Review 1 of 3", its Codex model) and no review ran. The snapshot
// gives that card as conveyor/tests/snapshot.test.sh t_snapproof checks: step proof, no review, its track on Build,
// labelled "proof run", with the run's files; the card says that step, its count and that tests run, not a review.
test("a bug card's proof run shows as its own step with its files run, not as a review", () => {
  const w = v2();
  const data = full(), c = data.panels.belt.data.cards[0];
  Object.assign(c, { step: 'proof', review: null, of: 3, model: null, live: null });
  c.track = trackOf('>.....', 'proof run', { at: 0, files: { run: 297, of: 1161 }, tests: null });
  c.track.detail[5].state = 'now'; c.track.detailAt = 5;
  deliver(w, data);
  const row = shown(w, 'belt').querySelector('li[data-key="sample:c3-63"]');
  const head = row.querySelector('.row-main').textContent, live = row.querySelector('.track-now').textContent;
  assert.match(head, /Proof run/, `the card names its step: ${head}`);
  assert.doesNotMatch(head, /Review/, `no review is named while none runs: ${head}`);
  assert.match(live, /297 of 1161 test files/, `the step says how far the run has got: ${live}`);
  assert.match(row.querySelector('.row-meta').textContent, /running tests/, 'the card runs tests, not an AI model');
  // Bug it catches (#281 review): a proof run that waits for a test slot (testrun.sh: its live action, files run 0)
  // read "running tests" though none ran. The snapshot gives that action as the card's live action.
  const wait = clone(data), wc = wait.panels.belt.data.cards[0];
  wc.live = { turns: 0, lastOutputAt: null, action: 'waiting for a test slot (2 of 2 in use)', at: iso(T0 - 4000) };
  wc.track.files = { run: 0, of: null };
  next(w, wait);
  const waiting = shown(w, 'belt').querySelector('li[data-key="sample:c3-63"]');
  assert.match(waiting.querySelector('.track-now').textContent, /now: waiting for a test slot \(2 of 2 in use\)/, 'the card says it waits for a slot');
  assert.doesNotMatch(waiting.querySelector('.row-meta').textContent, /running tests/, `no tests run while it waits: ${waiting.querySelector('.row-meta').textContent}`);
});

// Bug it catches (#147): a card's test step ran the whole suite or only the tests its change touched, and the Board
// did not say which, so a 20-minute step read as stuck. The live line gives the list the run was given (track.list:
// "changed: 7 files", "whole suite") and how many test files ran.
test('a card in its Test step shows whether it runs the changed tests or the whole suite, and how many files ran', () => {
  const w = v2();
  const data = full(), c = data.panels.belt.data.cards[0];
  Object.assign(c, { step: 'tests', model: null, live: { turns: 0, lastOutputAt: iso(T0 - 4000), action: null } });
  c.track = trackOf('++-+..', 'tests', { at: 3, files: { run: 2, of: null }, tests: null, list: { mode: 'changed', files: 7 } });
  c.track.steps[3].state = 'now';
  deliver(w, data);
  const live = () => shown(w, 'belt').querySelector('li[data-key="sample:c3-63"] .track-now').textContent;
  assert.match(live(), /changed: 7 files · 2 test files/, `the mode and the files run: ${live()}`);
  const whole = clone(data);
  whole.panels.belt.data.cards[0].track.list = { mode: 'whole', why: 'package.json: shared setup or config' };
  next(w, whole);
  assert.match(live(), /whole suite: package\.json: shared setup or config · 2 test files/, `the whole suite and why: ${live()}`);
  assert.doesNotMatch(live(), /changed:/);
});

// Bug it catches (#150): the Board did not say whether a card's tests came from the test map or were guessed by name,
// nor how old the map was, so a card that ran too few tests read like any other. The list's by and age say so.
test('a card in its Test step says whether its tests came from the test map or by name, and the map\'s age', () => {
  const w = v2();
  const data = full(), c = data.panels.belt.data.cards[0];
  Object.assign(c, { step: 'tests', model: null, live: { turns: 0, lastOutputAt: iso(T0 - 4000), action: null } });
  c.track = trackOf('++-+..', 'tests', { at: 3, files: { run: 2, of: null }, tests: null, list: { mode: 'changed', files: 3, by: 'map', age: 12 } });
  c.track.steps[3].state = 'now';
  deliver(w, data);
  const live = () => shown(w, 'belt').querySelector('li[data-key="sample:c3-63"] .track-now').textContent;
  assert.match(live(), /changed: 3 files \(map\) · map 12 commits old · 2 test files/, `from the map, with its age: ${live()}`);
  const byName = clone(data);
  byName.panels.belt.data.cards[0].track.list = { mode: 'changed', files: 1, by: 'name' };
  next(w, byName);
  assert.match(live(), /changed: 1 file \(by name\) · 2 test files/, `by name: ${live()}`);
  assert.doesNotMatch(live(), /map/);
});

// Bug: the running card's "now:" text wrapped onto a second and third line as the action streamed, so the card, the
// panel and the page grew and shrank under the reader. The line is one line high and cuts the text (ct-shell.css,
// .track-now): the cut text must still be readable in full, in Live Activity, and the rule that keeps it to one line
// must hold.
test('the "now:" text opens its full action in Live Activity and the step line never wraps', () => {
  const w = v2();
  const data = full(), action = `Reading ${'.claude/dashboard/panels/belt.js and ct-shell.css, '.repeat(9)}to the end`.slice(0, 400);
  data.panels.belt.data.cards[0].live = { turns: 4, lastOutputAt: iso(T0 - 4000), action };
  data.panels.belt.data.cards[0].track.reason = 'pre-push hook refused';
  deliver(w, data);
  const line = shown(w, 'belt').querySelector('li[data-key="sample:c3-63"] .track-now');
  const now = line.querySelector('.live-action');
  assert.equal(now.textContent, `now: ${action}`);
  // On v2 a press opens Live Activity (parts/belt-inspect.js), whose terminal box holds the whole action, not the cut
  // text; it puts the line's number, 1, before the line.
  now.click();
  assert.equal($(w, '#live-activity .term-body').textContent, `1${action}`, 'Live Activity holds the whole action, not the cut text');
  assert.equal(line.querySelector('.failed').title, 'Push failed: pre-push hook refused', 'a push failure, cut the same way, keeps its full text too');
  const rule = (sel) => (css.match(new RegExp(`(?:^|\\n)${sel.replace(/[.>]/g, (m) => `\\${m}`)}[^{]*\\{([^}]*)\\}`)) || [])[1] || '';
  assert.match(rule('.track-now'), /flex-wrap: nowrap/, 'the line\'s parts never wrap onto a second line');
  assert.match(rule('.track-now'), /white-space: nowrap/, 'no part\'s text wraps inside it');
  assert.match(rule('.track-now > .live-action'), /min-width: 0;[^}]*text-overflow: ellipsis/, 'the action shrinks to the width left and ends in "…"');
});

// The owner's audit of 186 test runs: one number held a test's wait for a slot and its run together, so nobody could
// say how long a card waited for a slot. A card's Test step shows the two apart where it shows the step's time; a
// track whose test lines give no split (recorded before it was) shows the one time as before.
test("a card's test time is drawn as its wait for a test slot and its run, apart", () => {
  const w = v2();
  const data = full();
  data.panels.belt.data.cards[0].track = trackOf('++-+>.', 'landing', {});
  Object.assign(data.panels.belt.data.cards[0].track.steps[3], { sec: 350, wait: 300, run: 45 });
  deliver(w, data);
  const step = () => shown(w, 'belt').querySelector('li[data-key="sample:c3-63"] ol.track6').children[3];
  assert.equal(step().querySelector('.step-time').textContent, 'wait 5 min · run 45 s');
  assert.equal(step().getAttribute('aria-label'), 'Test: done, wait 5 min · run 45 s','a screen reader hears the two apart too');
  const old = full();
  old.panels.belt.data.cards[0].track = trackOf('++-+>.', 'landing', {});
  next(w, old);
  assert.equal(step().querySelector('.step-time').textContent, '33 s', 'a test step with no split shows the time it took');
});

// No time is estimated from past cards. A card shows what was measured: the time in its
// step, the time each finished step took, when it was picked up and its overall time. The Tests page's "slower than
// usual" (#520) is no estimate: it compares a test file's measured runs with its own measured median. That median is
// the engine's "usual" (lib/testfiles.sh, the usual measure of lib/testrules.sh): the Tests page reads it as f.usual,
// sends it as 'usual' and names it "its usual" (#521). A card's usual time, or a bare "usual", still fails.
// Every tab of v2's destinations (CT.DESTS) is drawn, with a card hours into its step (one an estimate would call
// late): no panel prints an estimate, and no card's row fills a bar against a usual time. Needs you (CT.DOCKED) is
// in the Action Dock, not the grid: bug it catches, an estimate or a meter on a blocked card in the dock.
test('no view prints an estimate of time, on any tab, for a card long in its step', () => {
  const data = full();
  data.panels.belt.data.cards[0].track = trackOf('+++>..', 'tests', { since: iso(T0 - 5 * 3600000) });
  // full() gives blocked card #13 no track, so the dock drew no .track6 and its meter check never ran. Its track is the
  // snapshot's own track() of a card blocked after Test failed, not a hand-made copy that can miss a field the Board gets.
  data.panels.needs.data.cards.blocked[0].track = blockedAfterTest();
  const { steps: [, , fixStep, testStep], at } = data.panels.needs.data.cards.blocked[0].track;
  assert.deepEqual([fixStep.state, testStep.state, typeof testStep.sec, at], ['done', 'failed', 'number', null], 'the log gives a card blocked after its test-fix rounds');
  for (const tab of new Set(CT.DESTS.map((d) => d[2]))) {
    const w = v2({ tab });
    deliver(w, data);
    const panels = [...w.document.querySelectorAll(`#grid > [data-panel], #action-dock [data-panel="${CT.DOCKED}"]`)];
    assert.ok(panels.some((el) => el.dataset.panel === CT.DOCKED), `${tab}: Needs you, in the Action Dock, is checked too`);
    assert.ok(panels.some((el) => el.dataset.panel === CT.DOCKED && el.querySelector('.track6')), `${tab}: the blocked card's track is drawn in the dock, so its meter check runs`);
    for (const el of panels) {
      // Only the Tests page may say "usual": a test file's "slower than usual" and "its usual", its measured median.
      const estimate = el.dataset.panel === 'tests' ? /(?<![Ss]lower than |its )usual|to landing|no estimate yet/ : /usual|to landing|no estimate yet/;
      assert.doesNotMatch(el.textContent, estimate, `${el.dataset.panel} prints no estimate`);
      for (const t of el.querySelectorAll('.track6')) assert.equal((t.closest('li') || t.parentNode).querySelector('.meter, .meter-fill'), null, `${el.dataset.panel}: no bar fills on a card's track`);
    }
  }
});

test('a card shows its time in the step, its start and its overall time so far', () => {
  const w = v2({ open: ['landed'] });  // Landed today starts collapsed, and is drawn only when open (#1973)
  const data = full();
  data.panels.belt.data.cards[0].track.files = { run: 3, of: 12 };
  deliver(w, data);
  const row = shown(w, 'belt').querySelector('li[data-key="sample:c3-63"]');
  assert.doesNotMatch(shown(w, 'belt').textContent, /usual|to landing|estimate/);
  assert.equal(row.querySelector('.meter'), null, 'no bar fills against a usual time');
  assert.equal(row.querySelector('.track-now').textContent, '5 min in this step3 of 12 test files');
  // Bug it catches (Board facts as parts): the times were the sentence "started 11:20 AM · 40 min overall"; they are two
  // measures, with the same values, and no other text.
  const times = () => [measures(row.querySelector('.card-times')), factText(row.querySelector('.card-times'))];
  assert.deepEqual(times(), [[['Started', '11:20 AM'], ['Overall', '40 min']], 'Started 11:20 AMOverall 40 min'], 'in its head line: when it was picked up and its overall time');
  // A card resumed from a kept patch counts the earlier card's time and shows its first start.
  const resumed = full();
  Object.assign(resumed.panels.belt.data.cards[0], timesOf(T0, 1200));
  next(w, resumed);
  assert.deepEqual(times()[0], [['Started', '11:00 AM'], ['Overall', '1 h 00 min']]);
  // Picked up on an earlier day: the date is given with the time.
  const old = full();
  Object.assign(old.panels.belt.data.cards[0], { start: '2026-11-08T20:15:00Z', pickedAt: '2026-11-08T20:15:00Z', priorSec: 0 });
  next(w, old);
  assert.deepEqual(times()[0], [['Started', '11/08/2026, 3:15 PM'], ['Overall', '20 h 45 min']]);
  // With no pick-up time to count from, the overall time is said not read, beside the start's measure.
  const unread = full();
  Object.assign(unread.panels.belt.data.cards[0], { start: iso(T0 - 600000), pickedAt: null, totalSec: null });
  next(w, unread);
  assert.deepEqual(times(), [[['Started', '11:50 AM']], 'Started 11:50 AMoverall time not read']);
  // A card that has landed stays on the belt until it is pushed and its issue is closed. It holds no builder slot:
  // the count against the cap is the cards still being built.
  const after = full();
  Object.assign(after.panels.belt.data.cards[0], { landed: true, step: 'push', model: null, track: trackOf('++-++>', 'pushing') });
  next(w, after);
  assert.equal(shown(w, 'belt').querySelector('.panel-count').textContent.trim(), '1 of 3');
  assert.equal(shown(w, 'belt').querySelectorAll('li.belt-card').length, 2, 'the landed card is still shown');
  // A landed card shows its start and its overall time from pick-up to landing.
  assert.match(shown(w, 'landed').querySelector('li').textContent, /started 10:30 AM.*30 min overall.*landed 11:00 AM/);
});

test('the step in progress beats now and then with motion on, and never under reduced motion', () => {
  for (const [reducedMotion, beats] of [[false, true], [true, false]]) {
    const w = v2({ reducedMotion });
    deliver(w, full());
    tick(w, 5000);
    frames(w);
    const now = shown(w, 'belt').querySelector('.step6[data-state="now"] .step-chip');
    assert.equal(now.classList.contains('beat'), beats);
  }
  assert.match(css, /\.step-chip\.beat \{ animation: beat 260ms/);
});

// The owner could not read a card's 13-17 step lines at a glance: how long each step took against the others, where the
// rounds went, what failed. Every step is a bar on one time axis, as long as it ran; the queue is said apart so a long
// wait squashes no bar; the set-up is one bar that opens; the step in progress pulses and a finished card has none.
test("a card's steps are bars in order on one time axis, the set-up folded, a review with its verdict, failed tests red, the step in progress pulsing", () => {
  const P0 = T0 - 3600000;
  const at = (s) => iso(P0 + s * 1000);
  const steps = [
    { name: 'queued', state: 'done', sec: 1800, at: at(0) }, { name: 'picked', state: 'done', sec: null, at: at(0) },
    { name: 'worktree ready', state: 'done', sec: 10, at: at(10) }, { name: 'dependencies linked', state: 'done', sec: 5, at: at(15) },
    { name: 'brief written', state: 'done', sec: 45, at: at(60) }, { name: 'building', state: 'done', sec: 600, at: at(660) },
    { name: 'review 1 (NO-GO)', state: 'done', sec: 120, at: at(780), counts: counts(0, 1, 2, 0) }, { name: 'fix 1', state: 'done', sec: 300, at: at(1080) },
    { name: 'review 2 (NO-GO)', state: 'done', sec: 120, at: at(1200), counts: counts(0, 0, 1, 0) }, { name: 'fix 2', state: 'done', sec: 240, at: at(1440) },
    { name: 'review 3 (GO)', state: 'done', sec: 60, at: at(1500), counts: counts(0, 0, 0, 0) }, { name: 'tests failed', state: 'failed', sec: 180, at: at(1680), why: 'exit 124: timeout' },
    { name: 'fix 3', state: 'done', sec: 300, at: at(1980) }, { name: 'review 4 (GO)', state: 'done', sec: 60, at: at(2040), counts: counts(0, 0, 0, 0) },
  ];
  const open = [...steps, { name: 'tests again', state: 'now', sec: null }];
  for (const [reducedMotion, beats] of [[false, true], [true, false]]) {
    const w = v2({ reducedMotion });
    const data = full();
    data.panels.belt.data.cards[0].track = trackOf('++++>.', 'tests again', { since: at(2040), records: open });
    deliver(w, data);
    openEvery(w, shown(w, 'belt').querySelector('li[data-key="sample:c3-63"] details.track-detail'));
    const items = Array.from(shown(w, 'belt').querySelectorAll('li[data-key="sample:c3-63"] details.track-detail .timeline > li.tl-item'));
    assert.deepEqual(items.map((li) => li.querySelector('.tl-label').firstChild.textContent),
      ['Setup', 'Build', 'Review 1', 'Fix 1: review findings', 'Review 2', 'Fix 2: review findings', 'Review 3', 'Tests', 'Fix 3: tests failed', 'Review 4', 'Tests again'], 'in order, the queue not among them');
    // Each bar as long as its step ran, on an axis from the pick-up to now (3600 s) and a tenth more for the running
    // step to grow into (3960 s), one after the other with no gap.
    const secs = [60, 600, 120, 300, 120, 240, 60, 180, 300, 60, 1560];
    let off = 0;
    items.forEach((li, i) => {
      const bar = li.querySelector('.tl-bar');
      assert.ok(Math.abs(parseFloat(bar.style.left) - (off / 3960) * 100) < 0.01, `the start of ${i}: ${bar.style.left}`);
      assert.ok(Math.abs(parseFloat(bar.style.width) - (secs[i] / 3960) * 100) < 0.01, `the length of ${i}: ${bar.style.width}`);
      off += secs[i];
    });
    // Each time is in the row's own time column, a long bar's and a short one's alike, never on the bar or in its lane.
    assert.equal(items[10].querySelector(':scope > .tl-dur').textContent, '26 min', "a long bar's time is in its column");
    assert.equal(items[1].querySelector(':scope > .tl-dur').textContent, '10 min', "a short bar's time is in its column");
    assert.ok(items.every((li) => !li.querySelector('.tl-lane .tl-dur, .tl-bar .tl-dur')), 'no time is drawn on a bar or in its lane');
    assert.equal(items[1].querySelector('.tl-tip').textContent, 'Build: done, 10 min, 11:01 AM to 11:11 AM', 'clock times in local time');
    // Bug it catches: the tip said the step's state as a plain word; it is a chip in the row's colour (barWords).
    assert.equal(items[1].querySelector('.tl-tip > .chip-ok').textContent, 'done', 'the state in the tip is an ok chip');
    assert.equal(shown(w, 'belt').querySelector('.tl-total').textContent, '1 h 00 min from 11:00 AM to now · waited 30 min in the queue before',
      'the wait is said apart from the axis');
    // The set-up is one bar that opens to its four steps.
    assert.deepEqual(Array.from(items[0].querySelectorAll('.tl-parts li'), (li) => li.textContent), ['picked: done', 'worktree ready: done, 10 s', 'dependencies linked: done, 5 s', 'brief written: done, 45 s']);
    assert.equal(items[0].querySelector('.tl-parts').open, false);
    // Bug it catches (#2954 D5): the Card Timeline's review row drew its counts as one bare span, "1 P1, 2 P2". It has
    // the review parts' state chip and one severity mark a count, each with its level, and no judge chips or lists.
    const rv = items[2].querySelector('.tl-review');
    assert.equal(rv.querySelector('.chip').textContent, 'Review 1: changes asked');
    assert.deepEqual(Array.from(rv.querySelectorAll('.declined-level.insp-sev'), (m) => [m.textContent, m.dataset.level]), [['1 P1', 'P1'], ['2 P2', 'P2']]);
    assert.ok(!rv.textContent.includes('1 P1, 2 P2'), `no sentence of counts: ${rv.textContent}`);
    assert.equal(items[2].querySelector('.insp-judge-chip, .review-judge-at, .insp-judge-at'), null, 'no judge chip and no list');
    assert.equal(items[6].querySelector('.tl-review .chip').textContent, 'Review 3: passed');
    assert.equal(items[6].querySelector('.tl-review .insp-sev'), null, 'a review with no findings has no mark');
    // The failed tests: red (failed), with the run's recorded reason in its text, read on hover or focus; each item is focusable.
    assert.equal(items[7].dataset.state, 'failed');
    assert.equal(items[7].querySelector('.tl-tip').textContent, 'Tests: failed, 3 min, 11:25 AM to 11:28 AM: exit 124: timeout');
    assert.ok(items.every((li) => li.tabIndex === 0));
    // The step in progress, and only it, is current and pulses now and then, never under reduced motion.
    assert.deepEqual(items.map((li) => li.dataset.state === 'now'), [...Array(10).fill(false), true]);
    assert.equal(items[10].getAttribute('aria-current'), 'step');
    tick(w, 5000);
    frames(w);
    assert.equal(items[10].querySelector('.tl-bar').classList.contains('beat'), beats);
    // A minute on with no new snapshot: the step in progress has grown into the axis's room; the axis and the bars
    // before it stay as drawn (3960 s).
    tick(w, 55000);
    assert.equal(items[10].querySelector('.tl-bar').style.width, `${((1620 / 3960) * 100).toFixed(2)}%`);
    assert.equal(items[10].querySelector('.tl-dur').textContent, '27 min');
    assert.equal(items[1].querySelector('.tl-bar').style.width, `${((600 / 3960) * 100).toFixed(2)}%`);
    // A redraw (the tokens counted on) keeps the set-up open and the keyboard on the bar it was on.
    const row = shown(w, 'belt').querySelector('li[data-key="sample:c3-63"]');
    row.querySelector('details.track-detail').open = true;
    row.querySelector('.tl-parts').open = true;
    row.querySelectorAll('.tl-item')[2].focus();
    data.panels.belt.data.cards[0].tokens = { claude: 2000000, codex: 1000000 };
    next(w, data);
    assert.equal(row.querySelector('details.track-detail').open, true);
    assert.equal(row.querySelector('.tl-parts').open, true, 'the set-up stays open');
    assert.equal(w.document.activeElement, row.querySelectorAll('.tl-item')[2], 'the focus stays on Review 1');
  }
  assert.match(css, /\.tl-item\[data-state="now"\] \.tl-bar\.beat \{ animation: pulse 260ms/);
  assert.match(css, /\.tl-item\[data-state="failed"\] \.tl-bar \{ background: var\(--bad\); \}/);
  // A landed card: its steps end at its landing, and none pulses. Its tests began 10 minutes after its last review
  // ended (a pause, as when a review is restarted): the pause is a gap on the axis, never a step stretched over it.
  const w = v2({ open: ['landed'] });  // Landed today starts collapsed, and is drawn only when open (#1973)
  const data = full();
  const done = [...steps, { name: 'tests passed', state: 'done', sec: 120, at: at(2760) }, { name: 'landing', state: 'done', sec: 30, at: at(2790) }, { name: 'pushed', state: 'done', sec: 5, at: at(2795) },
    { name: 'issue not closed', state: 'failed', sec: 5, at: at(2800), why: 'permission denied' }, { name: 'follow-ups filed', state: 'done', sec: 9, at: at(2809), n: 4 }];
  data.panels.landed.data.cards[0].track = trackOf('++++++', '', { at: null, since: null, records: done });
  deliver(w, data);
  const landed = Array.from(openEvery(w, shown(w, 'landed').querySelector('details.track-detail')).querySelectorAll('.timeline > li.tl-item'));
  assert.deepEqual(landed.slice(-5).map((li) => li.querySelector('.tl-label').textContent), ['Tests', 'Land', 'Push', 'Issue not closed', 'Follow-ups filed (4)'], 'the filing with its count');
  assert.equal(landed[landed.length - 2].querySelector('.tl-tip').textContent, 'Issue not closed: failed, 5 s, 11:46 AM to 11:46 AM: permission denied', 'the failed close with its reason');
  assert.ok(landed.every((li) => li.dataset.state !== 'now' && !li.hasAttribute('aria-current')), 'a landed card has no step in progress');
  assert.ok(Math.abs(parseFloat(landed[landed.length - 1].querySelector('.tl-bar').style.width) - (9 / 2809) * 100) < 0.01, 'its axis ends at its end');
  assert.ok(Math.abs(parseFloat(landed[landed.length - 5].querySelector('.tl-bar').style.left) - (2640 / 2809) * 100) < 0.01, 'the tests start after the pause');
  assert.equal(shown(w, 'landed').querySelector('.tl-total').textContent, '46 min from 11:00 AM to 11:46 AM, 36 min of it in steps · waited 30 min in the queue before');
  // A push that failed after the landing: its red bar says the push's error, and every bar keeps its clock times and
  // the pause (one bar without a time once put them all end to end, with no clock times).
  const w2 = v2();
  const data2 = full();
  const pushfail = [...done.slice(0, -3), { name: 'push failed; it is tried again', state: 'failed', sec: null, at: at(2790), why: 'pre-push hook refused' }];
  data2.panels.belt.data.cards[0].track = trackOf('+++++!', 'push failed; it is tried again', { since: at(2790), records: pushfail });
  deliver(w2, data2);
  openEvery(w2, shown(w2, 'belt').querySelector('li[data-key="sample:c3-63"] details.track-detail'));
  const failed =Array.from(shown(w2, 'belt').querySelectorAll('li[data-key="sample:c3-63"] .timeline > li.tl-item'));
  // The push has no seconds recorded: it shows no time and no bar, and its words name no time.
  assert.equal(failed[failed.length - 1].querySelector('.tl-tip').textContent, 'Push failed; it is tried again: failed, 11:46 AM to 11:46 AM: pre-push hook refused');
  assert.equal(failed[failed.length - 1].querySelector('.tl-bar').hidden, true);
  assert.equal(failed[1].querySelector('.tl-tip').textContent, 'Build: done, 10 min, 11:01 AM to 11:11 AM');
  assert.ok(Math.abs(parseFloat(failed[failed.length - 3].querySelector('.tl-bar').style.left) - (2640 / 2790) * 100) < 0.01, 'the pause is still a gap');
});

// Bug: a judge's bar read "0 s" for a judge that ran for minutes (its record had no seconds, track.jq). Its seconds
// are also in its review's, so the time in steps counts them once.
test("a judge's bar shows the judge's own seconds, and the time in steps counts them once", () => {
  const P0 = T0 - 3600000;
  const at = (s) => iso(P0 + s * 1000);
  const records = [{ name: 'picked', state: 'done', sec: null, at: at(0) }, { name: 'worktree ready', state: 'done', sec: 10, at: at(10) },
    { name: 'building', state: 'done', sec: 600, at: at(610) }, { name: 'judge', state: 'done', sec: 290, at: at(910) },
    { name: 'review 1 (GO)', state: 'done', sec: 300, at: at(910), counts: counts(0, 0, 0, 0) },
    { name: 'tests passed', state: 'done', sec: 60, at: at(1150) }, { name: 'landing', state: 'done', sec: 30, at: at(1180) }];
  const w = v2({ open: ['landed'] });  // Landed today starts collapsed, and is drawn only when open (#1973)
  const data = full();
  data.panels.landed.data.cards[0].track = trackOf('++++++', '', { at: null, since: null, records });
  deliver(w, data);
  const judge = Array.from(openEvery(w, shown(w, 'landed').querySelector('details.track-detail')).querySelectorAll('.timeline > li.tl-item')).find((li) => li.querySelector('.tl-label').textContent.startsWith('Judge'));
  assert.equal(judge.querySelector('.tl-dur').textContent, '4 min', 'the judge bar of a judge record with sec 290');
  // 1180 s from the pick-up to the landing, 1000 s of it in steps (the judge's 290 s within the review's 300 s).
  assert.equal(shown(w, 'landed').querySelector('.tl-total').textContent, '19 min from 11:00 AM to 11:19 AM, 16 min of it in steps', 'the total of a judge with sec 290 inside a review of 300');
});

// Bug (#545): a retried card's overall time counted its earlier card's seconds, but "Every step" showed only its own
// steps, so the two did not add up and nothing said why. The earlier attempt is a closed line above its steps, with
// its times and why it ended, opening to its own steps; the overall time says on hover that it includes it.
test('a card with an earlier attempt shows it above its steps, and its overall time is both attempts added', () => {
  const w = v2();
  const data = full();
  const prior = { card: 'c3-60', start: iso(T0 - 3600000), end: iso(T0 - 2400000), sec: 1200, reason: 'a follow-up could not be held, so nothing landed', track: trackOf('++++!.', '', { at: null, since: null }) };
  Object.assign(data.panels.belt.data.cards[0], timesOf(T0, 1200), { earlier: [prior] });
  deliver(w, data);
  const row = shown(w, 'belt').querySelector('li[data-key="sample:c3-63"]');
  const all = row.querySelector('.card-times time');
  assert.equal(all.textContent, '1 h 00 min', 'the overall time is the earlier 20 min and the 40 min since its own pick-up');
  assert.match(all.title, /^Includes the earlier attempt/);
  const det = openEvery(w, row.querySelector('details.track-detail')), earlier = det.querySelectorAll(':scope > details.tl-earlier');
  assert.equal(earlier.length, 1);
  // Its line is parts (app-parts.js earlierLine): the words, the times, the duration, a bad Ended chip, and the part
  // Ended because with the reason. Bug it catches: the line ran its times, duration and reason together in one text.
  const sum = earlier[0].querySelector('summary');
  assert.deepEqual([sum.querySelector('.earlier-name').textContent, ...Array.from(sum.querySelectorAll(':scope > .board-from'), (x) => x.textContent)],
    ['Earlier attempt', '11:00 AM to 11:20 AM', '20 min']);
  assert.equal(sum.querySelector(':scope > .chip.chip-bad').textContent, 'Ended');
  assert.equal(sum.querySelector('.earlier-why [data-part="Ended because"] .finding-part-value').textContent, 'a follow-up could not be held, so nothing landed');
  assert.equal(earlier[0].open, false, 'closed by default');
  assert.ok(earlier[0].compareDocumentPosition(det.querySelector(':scope > ol.timeline')) & w.Node.DOCUMENT_POSITION_FOLLOWING, 'above the current steps');
  assert.equal(earlier[0].querySelectorAll('.timeline > li.tl-item').length, 13, 'it opens to its own steps');
  // A card with no earlier attempt shows no such line, and its overall time says nothing of one.
  next(w, full());
  assert.equal(row.querySelector('details.tl-earlier'), null);
  assert.doesNotMatch(row.querySelector('.card-times time').title, /earlier/);
});

// Bug (#561): the belt row is keyed by the card id and a retry starts a new card id, so the retried card's row was new
// and drew "Every step" and its earlier attempts closed: the card got shorter under the reader. The new row takes what
// was open from the row of its earlier card id.
test('a retried card keeps "Every step" and its earlier attempt open when its card id changes', () => {
  const w = v2();
  const data = full();
  const card = data.panels.belt.data.cards[0];
  const first = { card: 'c3-60', start: iso(T0 - 3600000), end: iso(T0 - 2400000), sec: 1200, reason: 'tests failed', track: trackOf('++++!.', '', { at: null, since: null }) };
  Object.assign(card, timesOf(T0, 1200), { earlier: [first] });
  deliver(w, data);
  const det = openEvery(w, shown(w, 'belt').querySelector('li[data-key="sample:c3-63"] details.track-detail'));
  det.querySelector(':scope > details.tl-earlier').open = true;
  const second = { card: 'c3-63', start: iso(T0 - 2400000), end: iso(T0 - 600000), sec: 1800, reason: 'review said NO-GO', track: trackOf('++!...', '', { at: null, since: null }) };
  Object.assign(card, { card: 'c3-64', earlier: [first, second] });
  next(w, data);
  assert.equal(shown(w, 'belt').querySelector('li[data-key="sample:c3-63"]'), null, 'the old row is gone');
  const now = shown(w, 'belt').querySelector('li[data-key="sample:c3-64"] details.track-detail');
  assert.equal(now.open, true, '"Every step" is still open');
  const [a, b] = now.querySelectorAll(':scope > details.tl-earlier');
  assert.equal(a.dataset.card, 'c3-60');
  assert.equal(a.open, true, 'the earlier attempt the reader opened is still open');
  assert.equal(b.dataset.card, 'c3-63');
  assert.equal(b.open, false, 'the attempt that was the card itself starts closed');
});

// Bug (#1540): an earlier attempt blocked by a review finding showed the whole finding as its closed line, cut in
// the middle of its sentence ("... did not"), so what happened and when did not read at a glance. The line is short
// ("blocked: the fix did not hold after 1 round"); the finding opens under it, with its file as a link.
test('an earlier attempt blocked by a long finding says how it ended in short text and keeps the finding readable', () => {
  const w = v2();
  const data = full();
  const claim = 'A card still frees a slot while it reruns checks after main moves.';
  // The reason as card.sh writes it: the finding cut to its first 300 characters, here inside the code span `cardtest()`,
  // then " did not hold after 1 round".
  let head = `[P1] [E1] conveyor/lib/a.sh:169 ${claim} Proof: A \`STALE\` result sends the card back to `;
  while ([...head].length < 292) head += 'more ';
  const cut = `${head}\`cardtest()\` and the rest of the proof`.slice(0, 300);
  assert.match(cut, /`c\w*$/, 'the engine\'s cut ends inside a code span, in a word');
  const reason = `the fix for ${cut} did not hold after 1 round`;
  const prior = { card: 'c3-60', start: iso(T0 - 3600000), end: iso(T0 - 2400000), sec: 2640, reason, track: trackOf('++++!.', '', { at: null, since: null }) };
  Object.assign(data.panels.belt.data.cards[0], timesOf(T0, 2640), { earlier: [prior] });
  deliver(w, data);
  const det = openEvery(w, shown(w, 'belt').querySelector('li[data-key="sample:c3-63"] details.track-detail'));
  const old = det.querySelector(':scope > details.tl-earlier');
  assert.equal(old.querySelector('summary').textContent, 'Earlier attempt: 11:00 AM to 11:20 AM, 44 min, blocked: the fix did not hold after 1 round');
  // Bug it catches: "blocked" was a plain word in the line; it is a bad chip (earlierLines).
  assert.equal(old.querySelector('summary > .chip-bad').textContent, 'blocked', 'the state of the earlier attempt is a bad chip');
  const why = old.querySelector(':scope > .why-block');
  assert.ok(why, 'the finding is under the line');
  assert.equal(why.querySelector('.finding-claim').textContent, claim);
  const at = why.querySelector('.finding-at a');
  assert.equal(at.textContent, 'conveyor/lib/a.sh:169');
  assert.equal(at.href, 'https://github.com/example/sample-project/blob/HEAD/conveyor/lib/a.sh#L169', 'the finding\'s file is a link to its line');
  assert.ok(why.querySelector('.finding-proof-text code'), 'the backticks of the proof are drawn as code');
  // The half word and its open code span are gone: the proof ends at its last whole word, with "…".
  const proofText = why.querySelector('.finding-proof-text').textContent;
  assert.ok(proofText.endsWith('more…'), `the proof ends at a whole word: ${proofText.slice(-30)}`);
  assert.doesNotMatch(why.textContent, /`|cardt/, 'no open backtick and no part of the cut word');
  // Bug (review of #1540): a cut at a space inside an open code span left two spaces before " did not hold", the pattern
  // took both, the finding came out 299 characters and was drawn with its open backtick.
  const filler = (to) => `[P1] conveyor/lib/a.sh:169 ${claim} Proof: A result sends the card back to ${'x '.repeat(200)}`.slice(0, to);
  const spaced = `${filler(283)} \`cardtest() and `;
  assert.equal([...spaced].length, 300, 'the engine cut after a space inside the open code span');
  Object.assign(prior, { reason: `the fix for ${spaced} did not hold after 1 round` });
  next(w, data);
  const open = shown(w, 'belt').querySelector('li[data-key="sample:c3-63"] details.tl-earlier > .why-block');
  assert.ok(open.querySelector('.finding-proof-text').textContent.endsWith('x…'), open.textContent);
  assert.doesNotMatch(open.textContent, /`|cardtest/, 'no open backtick, no part of the open span');
  // Bug (review of #1540): a finding whose 300th character closes a code span lost that whole span and its link.
  const span = '`conveyor/tests/a.test.sh:75`', closed = `${filler(299 - span.length)} ${span}`;
  assert.equal([...closed].length, 300, 'the engine cut right after a closed code span');
  Object.assign(prior, { reason: `the fix for ${closed} did not hold after 1 round` });
  next(w, data);
  const kept = shown(w, 'belt').querySelector('li[data-key="sample:c3-63"] details.tl-earlier > .why-block .finding-proof-text');
  assert.ok(kept.textContent.endsWith('conveyor/tests/a.test.sh:75…'), `the closed span stays: ${kept.textContent.slice(-40)}`);
  const keptLink = kept.querySelector('a');
  assert.ok(kept.querySelector('a code, code a'), 'its code span is drawn as code with a link');
  assert.equal(keptLink.href, 'https://github.com/example/sample-project/blob/HEAD/conveyor/tests/a.test.sh#L75', 'the link opens the span\'s file at its line');
  // Bug (review of #1540): a block of the last review ("review 2 is the last review and still holds a P0 finding, so it
  // files no follow-up: [P0] ...") took the long form: the closed line held the finding and its raw backticks.
  Object.assign(prior, { reason: `review 2 is the last review and still holds a P0 finding, so it files no follow-up: [P0] conveyor/lib/a.sh:622 \`--again\` overwrites the earlier result. Proof: Run \`a --again\`.` });
  next(w, data);
  const lastRev = shown(w, 'belt').querySelector('li[data-key="sample:c3-63"] details.tl-earlier');
  assert.equal(lastRev.querySelector('summary').textContent, 'Earlier attempt: 11:00 AM to 11:20 AM, 44 min, blocked: the last review still holds a P0 finding');
  assert.equal(lastRev.querySelector(':scope > .why-block .finding-at a').textContent, 'conveyor/lib/a.sh:622');
  assert.ok(lastRev.querySelector(':scope > .why-block .finding-claim code'), 'the finding is under the line, its backticks drawn as code');
  // Bug (review of #1540): a note after the block (the issue comment was refused, push.sh) kept the reason from matching
  // the block form, so the line fell back to the long text and the finding row was lost. The finding and the short
  // line stay; the note is under them.
  Object.assign(prior, { reason: `${reason} [the review's findings not posted on the issue: GitHub said no]` });
  next(w, data);
  const noted = shown(w, 'belt').querySelector('li[data-key="sample:c3-63"] details.tl-earlier');
  assert.equal(noted.querySelector('summary').textContent, 'Earlier attempt: 11:00 AM to 11:20 AM, 44 min, blocked: the fix did not hold after 1 round');
  assert.equal(noted.querySelector(':scope > .why-block .finding-claim').textContent, claim);
  assert.match(noted.querySelector(':scope > .why-block').textContent, /GitHub said no\]$/);
  // Bug (review of #1540): the note of a card the loop retried itself was part of the reason, so the last review's
  // finding was no longer 300 characters, its cut word stayed ("If St; retried once ..."), and a "the fix for" block
  // lost its short line. The snapshot gives the note apart (retried): the finding ends at a whole word, the note under it.
  // As the engine writes it (card.sh, the P1 form after the fix round), cut in plain words, outside any code span.
  const prose = `${filler(294)} If St`;
  assert.equal([...prose].length, 300, 'the engine cut the finding at 300 characters, inside the word "Stays"');
  const lastCut = `review 2 is the last review and still holds a P1 finding after its one fix round, so it files no follow-up: ${prose}`;
  Object.assign(prior, { reason: lastCut, retried: 'retried once with its kept work' });
  next(w, data);
  const retried = shown(w, 'belt').querySelector('li[data-key="sample:c3-63"] details.tl-earlier');
  assert.equal(retried.querySelector('summary').textContent, 'Earlier attempt: 11:00 AM to 11:20 AM, 44 min, blocked: the last review still holds a P1 finding after its one fix round', lastCut);
  const proof = retried.querySelector(':scope > .why-block .finding-proof-text').textContent;
  assert.ok(proof.endsWith('x x If…'),`the cut word is gone (${proof.slice(-20)}): ${lastCut}`);
  assert.doesNotMatch(proof, /St\b|retried/, `no half word, no retry note in the proof: ${lastCut}`);
  assert.match(retried.querySelector(':scope > .why-block').textContent, /…retried once with its kept work$/, lastCut);
  Object.assign(prior, { reason, retried: 'retried once with its kept work' });
  next(w, data);
  const retriedFix = shown(w, 'belt').querySelector('li[data-key="sample:c3-63"] details.tl-earlier');
  assert.equal(retriedFix.querySelector('summary').textContent, 'Earlier attempt: 11:00 AM to 11:20 AM, 44 min, blocked: the fix did not hold after 1 round', reason);
  assert.match(retriedFix.querySelector(':scope > .why-block').textContent, /more…retried once with its kept work$/, reason);
  delete prior.retried;
  // A reason with no review finding in it, too long for one line, is cut at a sentence; the whole reason is under it.
  Object.assign(prior, { reason: `tests failed in the second run. ${'x '.repeat(100)}end` });
  next(w, data);
  const again = shown(w, 'belt').querySelector('li[data-key="sample:c3-63"] details.tl-earlier');
  assert.equal(again.querySelector('summary .earlier-reason').textContent, 'tests failed in the second run.', again.querySelector('summary').textContent);
  assert.match(again.querySelector(':scope > .why-block').textContent, /end$/);
});

// Follow-up of #1540: card.sh cuts a review block's finding at 300 characters and gives no sign whether its last word
// was whole, so the Board dropped a whole word in both forms ("The same…" for a cut before " accepts", and "calls"
// before " the finding"). The attempt's review record holds each finding whole: what follows the cut there decides.
test('an earlier attempt blocked by a cut finding keeps the last word its review wrote whole', () => {
  const w = v2();
  const data = full();
  const line = (head, tail) => `${head} Proof: ${'x '.repeat(150)}`.slice(0, 300 - tail.length - 1).trimEnd().padEnd(299 - tail.length, 'x') + ` ${tail}`;
  const check = line('[P1] [E1] conveyor/bench/a.sh:584 A running session meets the wait check.', 'The same check'), calls = line('[P0] conveyor/lib/a.sh:12 The rule fires.', 'the reason calls');
  const halfWord = line('[P1] [E1] conveyor/lib/b.sh:9 A slot is freed.', 'it acce');
  const notice = line('[P2] conveyor/lib/c.sh:4 The hold ends.', 'with no notice'), span = line('[P2] conveyor/lib/d.sh:7 The pack is read.', 'from `.inputs`');
  const said = [`${check} accepts an idle field.`, `${calls} the finding a gap.`, `${halfWord}pts it.`, `${notice}.`, `${span}, then more.`, '[P2] c.txt:3 other'];
  for (const l of [check, calls, halfWord, notice, span]) assert.equal([...l].length, 300, `the fixture's cut is 300 characters: ${l}`);
  // As in the saved cases, review 1 holds another finding and the blocking one is in review 2: a Board that reads only
  // the first review drops the word.
  const records = [{ name: 'review 1 (NO-GO)', state: 'done', sec: 30, at: iso(T0 - 2700000), output: '[P2] d.txt:1 an earlier finding' },
    { name: 'review 2 (NO-GO)', state: 'done', sec: 30, at: iso(T0 - 2500000), output: said.join('\n') }];
  const prior = { card: 'c3-60', start: iso(T0 - 3600000), end: iso(T0 - 2400000), sec: 2640, reason: `the fix for ${check} did not hold after 1 round`, track: trackOf('++++!.', '', { at: null, since: null, records }) };
  Object.assign(data.panels.belt.data.cards[0], timesOf(T0, 2640), { earlier: [prior] });
  deliver(w, data);
  openEvery(w, shown(w, 'belt').querySelector('li[data-key="sample:c3-63"] details.track-detail'));
  const proof = () => shown(w, 'belt').querySelector('li[data-key="sample:c3-63"] details.tl-earlier > .why-block .finding-proof-text').textContent;
  assert.ok(proof().endsWith('x The same check…'), `the "the fix for" form keeps "check": ${proof().slice(-30)} for ${prior.reason}`);
  prior.reason = `review 2 is the last review and still holds a P0 finding, so it files no follow-up: ${calls}`;
  next(w, data);
  assert.ok(proof().endsWith('x the reason calls…'), `the last review's form keeps "calls": ${proof().slice(-30)} for ${prior.reason}`);
  // A cut before closing marks keeps the word or code span whole ("notice." and "`.inputs`,"): a check that takes only
  // a space after the cut as whole dropped "notice" and the closed `.inputs` span. The "notice" line ends at its ".", as
  // in the saved case, so a check that wants a space after the marks drops it too.
  prior.reason = `the fix for ${notice} did not hold after 1 round`;
  next(w, data);
  assert.ok(proof().endsWith('x with no notice…'), `a word before "." stays whole: ${proof().slice(-30)} for ${prior.reason}`);
  prior.reason = `the fix for ${span} did not hold after 1 round`;
  next(w, data);
  assert.ok(proof().endsWith('x from .inputs…'), `a closed code span before "," stays whole: ${proof().slice(-30)} for ${prior.reason}`);
  // The record also shows a half word as half: "acce" of "accepts" goes.
  prior.reason = `the fix for ${halfWord} did not hold after 1 round`;
  next(w, data);
  assert.ok(proof().endsWith('x it…'), `the half word goes: ${proof().slice(-30)} for ${prior.reason}`);
  // A finding of exactly 300 characters that its review wrote so was not cut: it is drawn whole, with no "…".
  records[1].output = [check, ...said].join('\n');
  prior.reason = `the fix for ${check} did not hold after 1 round`;
  next(w, data);
  assert.ok(proof().endsWith('x The same check'), `an uncut finding stays whole: ${proof().slice(-30)} for ${prior.reason}`);
});
