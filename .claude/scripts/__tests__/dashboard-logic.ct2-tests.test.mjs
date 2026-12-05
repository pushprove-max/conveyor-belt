// SPDX-License-Identifier: Apache-2.0
// The Tests page's words for what ran a run (parts/tests-runs.js, window.DASH_TESTS_RULES), with no page.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { test } from 'node:test';

const SRC = fs.readFileSync(new URL('../../dashboard/parts/tests-runs.js', import.meta.url), 'utf8');
// Given on a window of its own, so no global is left set.
const T = (() => { const win = {}; new Function('window', SRC)(win); return win.DASH_TESTS_RULES; })();

// Bug it catches: a run of chosen files by hand (suiteruns.jsonl, how "hand": no card, not a whole-suite run) was said
// "a card" with no result in the Timeline and the Optimize preview, and "card" on the hover of Last run took.
test('runBy and runKind: a run by hand is "run by hand" with its result', () => {
  const hand = { whole: false, hand: true, card: null };
  assert.equal(T.runBy({ ...hand, result: 'ok' }), 'run by hand, passed', JSON.stringify(hand));
  assert.equal(T.runBy({ ...hand, result: 'fail' }), 'run by hand, failed', JSON.stringify(hand));
  assert.equal(T.runBy({ ...hand, result: null }), 'run by hand', 'no result: no result words');
  assert.equal(T.runKind(hand), 'run by hand');
});

// Bug it catches: the other kinds' words changed with the hand run's: a whole-suite run said with no result, a survey
// time or a card run said "run by hand", a card run "card null", or odd data that throws.
test('runBy and runKind: a whole-suite run, a survey time, a card run and odd data keep their words', () => {
  assert.equal(T.runBy({ whole: true, result: 'fail' }), 'whole suite, failed');
  assert.equal(T.runBy({ whole: true, hand: true, result: 'ok' }), 'whole suite, passed', 'whole wins over hand');
  assert.equal(T.runBy({ whole: false, survey: true, result: 'ok' }), 'test-speed survey', 'a survey time has no result words');
  assert.equal(T.runBy({ whole: false, card: 'c3-509', issue: 509 }), 'card #509');
  assert.equal(T.runBy({ whole: false, card: null, issue: null }), 'a card');
  assert.equal(T.runKind({ whole: false, card: 'c1', issue: 5 }), null, 'a card run has no kind of its own');
  for (const odd of [null, undefined, 'x', []]) assert.equal(T.runKind(odd), null, JSON.stringify(odd));
  assert.equal(T.runBy(null), 'a card', 'no run: no throw');
});
