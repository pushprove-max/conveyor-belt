// SPDX-License-Identifier: Apache-2.0
// On the Belt's rules on Control Tower v2 (parts/belt-rules.js, window.BELT_RULES), with no page: the Stages column of
// a card, the columns and the Push column's boxes, the words of a split, of a slot beyond the cap and of a wait, the Done-when
// count, the judge's full breakdown, what came of a finding's fix and the Card Inspector's tabs. What the page does
// with them: dashboard-view.ct2-belt.test.mjs.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { test } from 'node:test';

const SRC = fs.readFileSync(new URL('../../dashboard/parts/belt-rules.js', import.meta.url), 'utf8');
// queuedFollowups counts with DASH_FOLLOWUPS (parts/app-followups.js), which the page loads first: given here on the
// same window, so no global is left set.
const FU = fs.readFileSync(new URL('../../dashboard/parts/app-followups.js', import.meta.url), 'utf8');
const R = (() => { const win = {}; new Function('globalThis', FU)(win); new Function('window', SRC)(win); return win.BELT_RULES; })();
const STEPS = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'];
// A track whose steps are marks (+ done, > now, ! failed, . todo), one a step.
const track = (marks) => ({ steps: STEPS.map((name, i) => ({ name, state: { '+': 'done', '>': 'now', '!': 'failed', '.': 'todo' }[marks[i]] })) });

// Bug it catches: a card drawn in the wrong Stages column: a fix round shown in Review (the snapshot's step), a card
// with a failed step in Build, a landed card that waits for its push out of the Push terminus, or odd data (no track,
// a track with no step in work, an unknown step, no card) that throws or drops the card.
test('stageOf: the track\'s step in work, else its failed step, else the step\'s column; a landed card is in Push', () => {
  assert.equal(R.stageOf({ step: 'review', track: track('++>...') }), 'Fix', 'the track wins over the step');
  assert.equal(R.stageOf({ step: 'tests', track: track('+++!..') }), 'Test', 'a failed step');
  assert.equal(R.stageOf({ step: 'push', landed: true, track: track('+++++.') }), 'Push');
  assert.equal(R.stageOf({ step: 'landing', track: null }), 'Land', 'no track: the step');
  assert.equal(R.stageOf({ step: 'waiting', track: { steps: [] } }), 'Land', 'a card waiting on a same-file card');
  assert.equal(R.stageOf({ step: 'issue', landed: true }), 'Push', 'landed, waiting for its issue to close');
  assert.equal(R.stageOf({ step: 'toString' }), 'Build', 'a step no column names (not an inherited name either)');
  assert.equal(R.stageOf(null), 'Build');
  assert.equal(R.stageOf({ step: 'build', track: { steps: [{ name: 'Other', state: 'now' }] } }), 'Build', 'a step not of the six is not a column');
});

// Bug it catches: a column missing (the Push terminus) or out of order, or a card in two columns or none.
test('columns: six columns in the track\'s order, each card once', () => {
  const cards = [{ card: 'a', repo: 'x', step: 'build' }, { card: 'b', repo: 'y', step: 'push', landed: true }, { card: 'c', repo: 'x', step: 'push', landed: true },
    { card: 'd', repo: 'x', step: 'review', track: track('+>....') }, null];
  const cols = R.columns(cards);
  assert.deepEqual(cols.map((c) => c.name), STEPS);
  assert.deepEqual(cols.map((c) => c.cards.map((x) => x.card)), [['a'], ['d'], [], [], [], ['b', 'c']]);
  assert.deepEqual(R.columns(undefined).map((c) => c.cards.length), [0, 0, 0, 0, 0, 0], 'no cards: six empty columns');
});

// Bug it catches: the Push column counted the belt's landed rows (a pushed card whose issue is still open too) and
// left out a project with nothing to push, with its suite, Landing PR and check run; or odd data (no list, an entry
// with no project, an unpushed entry that is not an object, a check run with no counts) that throws or draws a box.
test('pushBoxes: a box a project in scope, with its unpushed commits, suite, Landing PR and check run', () => {
  const boxes = R.pushBoxes([
    { repo: 'x', unpushed: [{ card: 'c1', issue: 7, sha: 'abcdef0123' }, { card: 'c2', issue: null, name: 'fix `lint`', sha: 'f00' }, null], suite: 'failed',
      landingPr: { number: 12, url: 'https://example.com/pr/12' }, checkRun: { name: 'nightly', done: 4, all: 10, failed: 1 } },
    { repo: 'y', unpushed: [], suite: 'passed', landingPr: null, checkRun: { error: 'unreadable' } },
    { repo: 'z', unpushed: null, suite: null },
    { repo: '' }, null]);
  assert.deepEqual(boxes, [
    { repo: 'x', unpushed: [{ ref: '#7', sha: 'abcdef0' }, { ref: 'fix `lint`', sha: 'f00' }], suite: ['Suite red', 'bad'], pr: 12, run: { name: 'nightly', done: 4, all: 10, failed: 1 }, lastPushAt: null },
    { repo: 'y', unpushed: [], suite: ['Suite green', 'ok'], pr: null, run: null, lastPushAt: null },
    { repo: 'z', unpushed: [], suite: null, pr: null, run: null, lastPushAt: null }]);
  assert.deepEqual(['running', 'flaky'].map((s) => R.pushBoxes([{ repo: 'x', suite: s }])[0].suite), [['Suite running', 'info'], ['Suite flaky', 'warn']]);
  assert.deepEqual(R.pushBoxes(null), []);
});

// Bug it catches: a project with everything pushed showed "All pushed" with no last push time, where Health shows the
// same record's lastPushAt; or odd data (missing, empty, not a time, not a string) given on as a time.
test('pushBoxes: each box carries its project\'s last push time, else null', () => {
  const at = '2026-01-01T00:00:00Z';
  assert.deepEqual(R.pushBoxes([{ repo: 'a', lastPushAt: at }, { repo: 'b' }, { repo: 'c', lastPushAt: '' }, { repo: 'd', lastPushAt: 'soon' }, { repo: 'e', lastPushAt: 5 }])
    .map((b) => [b.repo, b.lastPushAt]), [['a', at], ['b', null], ['c', null], ['d', null], ['e', null]]);
});

// Bug it catches: the follow-up count measured the follow-up cards on the belt, so a held follow-up beside an ordinary
// card building showed no count; or it counted a card on the belt the queue still lists, one a rule skips or that
// waits, merged two projects' issue numbers, or threw on odd data.
test('queuedFollowups: the follow-ups queued and held in scope, each project on its own', () => {
  const fu = (card, over = {}) => ({ card, cardKind: 'followup', held: false, waitsFor: [], rule: null, ...over });
  const building = [{ repo: 'sample', card: 'c1', issue: 4, followup: false }];
  assert.equal(R.queuedFollowups([{ repo: 'sample', cards: [fu('c9', { held: true })], queue: [] }], building), 1, 'the proof: a held follow-up, an ordinary card building');
  assert.equal(R.queuedFollowups([{ repo: 'sample', cards: [], queue: [] }], [{ repo: 'sample', card: 'c2', followup: true }]), 0, 'a follow-up on the belt is not queued');
  assert.equal(R.queuedFollowups([{ repo: 'sample', cards: [fu('c2'), fu('c3', { rule: 'area:infra' }), fu('c4', { waitsFor: [20] }), fu('c5', { release: '1.2.0' }), { card: 'c6', cardKind: 'test' }], queue: [] }],
    [{ repo: 'sample', card: 'c2', followup: true }]), 0, 'one on the belt the queue still lists, a skipped one, waiting ones and another kind');
  assert.equal(R.queuedFollowups([{ repo: 'sample', cards: [fu('c2')], queue: [{ issue: 7, followup: true }] }, { repo: 'widgetshop', cards: [fu('c2')], queue: [{ issue: 7, followup: true }] }], []), 4,
    'two projects with the same card id and issue number count apart');
  assert.deepEqual([R.queuedFollowups(null, null), R.queuedFollowups([], []), R.queuedFollowups([null, { repo: '' }, { repo: 'x' }, { repo: 'y', cards: 'no', queue: [null] }], undefined)], [0, 0, 0]);
});

// Bug it catches: the "Waiting behind" chip with no word of what the card does while it waits (fits its change onto
// main, or fixes its failed tests), or a name in backticks shown with its backticks.
test('gaveWayTip: what the card does while it waits behind another; null when it waits behind none', () => {
  assert.equal(R.gaveWayTip({ gaveWay: 12 }), 'It let #12 land first. While it waits, it fits its change onto main.');
  assert.equal(R.gaveWayTip({ gaveWay: 'fix `lint`', gaveWayFixing: true }), 'It let fix lint land first. While it waits, it fixes its failed tests.');
  assert.equal(R.gaveWayTip({ gaveWay: '  ' }), null);
  assert.equal(R.gaveWayTip({}), null);
  assert.equal(R.gaveWayTip(null), null);
});

// Bug it catches (splitNote): a split drawn with no slices named, "Would have split into null" for a shadow split with
// no count, a kept issue drawn as split, or a filed issue list with odd items.
test('splitText: the issues filed, else the cards, else the count of a shadow split; null for a kept issue', () => {
  assert.equal(R.splitText({ result: 'split', filed: [81, 'x', 82], cards: ['c1'] }), 'Split into #81, #82');
  assert.equal(R.splitText({ result: 'split', filed: [], cards: ['c1-a', '', 'c1-b'] }), 'Split into c1-a, c1-b');
  assert.equal(R.splitText({ result: 'split', slices: 2 }), 'Would have split into 2');
  assert.equal(R.splitText({ result: 'split' }), null, 'a shadow split with no count says nothing');
  assert.equal(R.splitText({ result: 'kept', slices: 2 }), null);
  assert.equal(R.splitText(null), null);
});

// Bug it catches (beyondCap): a slot beyond the cap not said, or Start now on a card with no issue not named by its
// card id (the owner cannot tell which card took the slot).
test('beyondText: why the card took a slot beyond the cap; a card with no issue that Start now started is named by its id', () => {
  assert.equal(R.beyondText({ beyond: 'main-red fix', issue: 4, card: 'c4' }), 'beyond the cap: main-red fix');
  assert.equal(R.beyondText({ beyond: 'control now', issue: null, card: 'c9-x' }), 'beyond the cap: control now c9-x');
  assert.equal(R.beyondText({ beyond: 'control now', issue: 7, card: 'c7' }), 'beyond the cap: control now');
  assert.equal(R.beyondText({ beyond: '' }), null);
  assert.equal(R.beyondText({}), null);
  assert.equal(R.beyondText(null), null);
});

// Bug it catches: the Done when tab with no count, a count of a check with no met figure that says NaN, or a count
// for a card with no check.
test('doneCount and tabs: Reviews and Done when carry their counts', () => {
  assert.equal(R.doneCount({ items: 3, met: 2 }), '2/3');
  assert.equal(R.doneCount({ items: 3 }), '0/3');
  assert.equal(R.doneCount({ met: 2 }), null);
  assert.equal(R.doneCount(null), null);
  assert.deepEqual(R.tabs({ reviews: [{}, {}], doneWhen: { items: 4, met: 4 } }),
    [['steps', 'Steps & Timeline'], ['reviews', 'Reviews (2)'], ['donewhen', 'Done when (4/4)'], ['seats', 'Seats & Actions']]);
  assert.deepEqual(R.tabs({}).map((t) => t[1]), ['Steps & Timeline', 'Reviews (0)', 'Done when', 'Seats & Actions'], 'no reviews and no check');
});

// Bug it catches: the judge breakdown leaving out a zero count (the owner cannot tell "none outside" from "not
// counted"), a count that is no number, or a breakdown for a review the judge did not read.
test('breakdown: all four counts, a zero too; null when the judge did not read the review', () => {
  assert.deepEqual(R.breakdown({ ran: true, accepted: 2, declined: 1, outside: 0, selfheals: 'x' }), [['Accepted', 2], ['Declined', 1], ['Outside', 0], ['Self-heals', 0]]);
  assert.equal(R.breakdown({ ran: false, accepted: 2 }), null);
  assert.equal(R.breakdown(null), null);
});

// Bug it catches: one of the 7 Fix outcomes drawn as another: a declined, outside or self-heals finding shown as not
// fixed, a fix that came back shown as holding, a finding of a running card shown as not fixed when it waits for the
// next review, or a loop that ended shown as waiting.
test('fixOutcome: each of the 7 outcomes, and unsaid for a next review that did not answer', () => {
  const at = (o) => R.fixOutcome({ sort: 'accepted', answer: null, next: false, end: '', running: false, ...o });
  assert.deepEqual([at({ sort: 'declined', answer: 'holds' }), at({ sort: 'outside' }), at({ sort: 'selfheals', running: true })], ['declined', 'outside', 'selfheals']);
  assert.equal(at({ answer: 'holds', next: true }), 'holds');
  assert.equal(at({ answer: 'still there', next: true }), 'came-back');
  assert.equal(at({ next: true }), 'unsaid');
  assert.equal(at({ end: 'the review passed (1 review)', running: true }), 'not-fixed', 'the loop ended: not waiting');
  assert.equal(at({ running: true }), 'waiting');
  assert.equal(at({}), 'not-fixed', 'a card that landed with no fix round after the review');
});

// Bug it catches (#2958): a card getting ready to land after its review passed showed no word of that review, so its
// row read as a card sent back to Build; or a review that asked for changes, no review or odd data said "passed".
test('passedChip: "Review N passed" for a last review that passed, else null', () => {
  assert.deepEqual(R.passedChip({ lastReview: { round: 3, verdict: 'GO' } }), ['Review 3 passed', 'ok']);
  assert.equal(R.passedChip({ lastReview: { round: 3, verdict: 'NO-GO' } }), null, 'a review that asked for changes');
  for (const t of [{ lastReview: null }, {}, null, undefined, { lastReview: { round: 0, verdict: 'GO' } }, { lastReview: { round: '3', verdict: 'GO' } }, { lastReview: 'GO' }]) {
    assert.equal(R.passedChip(t), null, `no chip for ${JSON.stringify(t)}`);
  }
});

// Bug it catches (#2958): a card that rebuilt after a GO because its change no longer fit main showed no word of why;
// or a card not back in Build, a back with no reason or odd data showed "Back to Build".
test('backChips: "Back to Build" and the reason while the card rebuilds after a conflict, else null', () => {
  assert.deepEqual(R.backChips({ back: { reason: 'Conflict in a.txt with #5' } }),
    [['Back to Build', 'warn'], ['Conflict in a.txt with #5', 'warn']]);
  for (const t of [{ back: null }, {}, null, undefined, { back: { reason: '' } }, { back: { reason: 3 } }, { back: 'yes' }]) {
    assert.equal(R.backChips(t), null, `no chips for ${JSON.stringify(t)}`);
  }
});
