// SPDX-License-Identifier: Apache-2.0
// The rules of a card's step track (parts/app-track.js) that use no page, run as plain data: the name of the fix in
// progress (fixNow) and the commit a step's reason links its files at (DASH_TRACK_RULES.reasonRef).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const read = (f) => readFileSync(new URL(`../../dashboard/${f}`, import.meta.url), 'utf8');
// The six step names from their one source, app.js.
const STEP_NAMES = JSON.parse(/const STEP_NAMES = (\[[^\]]*\]);/.exec(read('app.js'))[1].replaceAll("'", '"'));
const app = { bind: (f) => f(), num: (v) => typeof v === 'number' && Number.isFinite(v), STEP_NAMES };
// DASH_SPLIT and DASH_SENTENCE: the parts loaded before it (parts/app-split.js, parts/app-sentence.js).
const win = { DASH_APP: { core: (fn) => Object.assign(app, fn(app)) }, DASH_SPLIT: {} };
vm.runInNewContext(read('parts/app-sentence.js'), win);
vm.runInNewContext(read('parts/app-track.js'), { window: win });
const six = (push) => ({ steps: STEP_NAMES.map((name, i) => ({ name, state: i === 5 ? push : 'done' })) });

test('an unapproved finding keeps its ID and place and does not swallow the repeated finding', () => {
  const text = '[P2] [visible-unapproved] [E3] a.txt:2 Table omits this. Proof: "; [P1]"; [P1] [E1] b.txt:3 Wrong value.';
  const rows = win.DASH_TRACK_RULES.blockFindings(text);
  assert.deepEqual(Array.from(rows, (m) => Array.from(m).slice(1)), [
    ['P2', '[visible-unapproved] [E3] ', 'a.txt:2', 'Table omits this. Proof: "; [P1]"'],
    ['P1', '[E1] ', 'b.txt:3', 'Wrong value.'],
  ]);
});

test('stepName: preparation must not look like an active Test run', () => {
  const { stepName } = win.DASH_TRACK_RULES;
  for (const name of ['Test', 'Land']) {
    assert.equal(stepName({ name, state: 'now', ready: true }), `${name}: getting ready`);
  }
  assert.equal(stepName({ name: 'Test', state: 'now' }), 'Test');
});

// Bug it catches: when the fast resolver failed, the failed "fits main" row came between the passed tests and the
// running fix, so the fix was named "Fix 1" with no cause, not "Fix 1: main changed under it".
test('fixNow: a fix running after a failed fit to main is named for main having moved', () => {
  const t = { records: [{ name: 'tests passed', state: 'done' }, { name: 'fits main', state: 'failed' }, { name: 'fix after failed tests', state: 'now' }] };
  assert.equal(app.fixNow(t).name, 'Fix 1: main changed under it');
});

// Bug it catches: with a review's judge row after its review (track.py lorder()), the judge was the step before the
// fix, so a done fix after a NO-GO review lost its cause and was named "Fix 1", not "Fix 1: review findings".
test('stepBefore: a fix after a judged review reads the review, not its judge', () => {
  const { stepBefore } = win.DASH_TRACK_RULES;
  const all = [{ name: 'review 1 (NO-GO)', state: 'done' }, { name: 'judge', state: 'done' }, { name: 'fix 1', state: 'done' }];
  assert.equal(stepBefore(all, 2).name, 'review 1 (NO-GO)');
});

// Bug it catches: a step's reason linked a file the card's change adds to the default branch (blob/HEAD) before the
// card was pushed, where the file is not yet: a dead link. A pushed card's reasons link to that branch.
test('reasonRef: no link before the Push step is done, the default branch once it is', () => {
  const { reasonRef } = win.DASH_TRACK_RULES;
  assert.equal(reasonRef(six('todo')), null, 'a card not pushed yet');
  assert.equal(reasonRef({ records: [] }), null, 'a track with no six steps');
  assert.equal(reasonRef(six('done')), undefined, 'a pushed card');
});

// Bug it catches (h2e17e8e0dc3d): failedTests() matched only "after their N fix rounds", so a repeat test block
// (cardland.sh + testrepeatwhy) reported 0 fix rounds and hid the count on the Board.
test('failure: a repeat test block reports its fix-round count', () => {
  const track = { records: [{ name: 'tests', state: 'failed', failures: { of: 1, files: [{ file: 'b.test', cases: [{ name: 'flaky' }] }] } }] };
  const one = app.failure({ track, reason: 'the changed tests failed again the same way as before an earlier test-fix round: on the same base commit and main, with the same staged tree and the same failing cases and output, so another round would see the same failure, after 1 fix round (exit 1); nothing landed.' });
  assert.equal(one.tests.fixes, 1, '1 fix round counted');
  assert.match(one.said, /after 1 fix round: flaky$/, `1 fix round named: ${one.said}`);
  const two = app.failure({ track, reason: 'the changed tests failed again the same way as before an earlier test-fix round: on the same base commit and main, with the same staged tree and the same failing cases and output, so another round would see the same failure, after 2 fix rounds (exit 1); nothing landed.' });
  assert.equal(two.tests.fixes, 2, '2 fix rounds counted');
  assert.match(two.said, /after 2 fix rounds: flaky$/, `2 fix rounds named: ${two.said}`);
});
