// SPDX-License-Identifier: Apache-2.0
// The Plan stepper's stage rules (parts/ct-shell-rules.js, window.CT_SHELL.planStages), called with plain data: which
// stages are done and open from the saved artifacts alone, and the stage shown for the one asked for; and the brief a
// record picked in Start plan fills in (CT_SHELL.planRecords).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/ct-shell-rules.js', import.meta.url), 'utf8');
const ctx = { window: { DASH_BENCH_PAGES: [] } };  // the Benchmarks views come from panels/index.js, loaded before it
vm.runInNewContext(src, ctx);
const CT = ctx.window.CT_SHELL;
// Stage 4's rules (parts/plan-review.js, window.PLAN_REVIEW), loaded on their own: they reach no page until el() draws.
const rvCtx = { window: {} };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-review.js', import.meta.url), 'utf8'), rvCtx);
const RV = rvCtx.window.PLAN_REVIEW;
// Its results copied into this realm: an object of the vm's realm has another Object.prototype, so deepEqual refuses it.
const plain = (x) => JSON.parse(JSON.stringify(x));
const ARTS = ['plan', 'decision', 'mockup', 'review', 'filed'];  // the artifact of stages 1 to 5, in order

// Bug it catches: a stage marked done or opened from the stage asked for rather than from the saved artifacts, or a
// stage opened while one before it has no artifact (a later artifact saved past a gap).
test('planStages: each stage opens only once every earlier stage has its artifact', () => {
  for (let k = 0; k <= ARTS.length; k += 1) {
    const saved = Object.fromEntries(ARTS.slice(0, k).map((a) => [a, true]));
    const r = plain(CT.planStages(saved, 5));
    assert.deepEqual(r.stages.map((s) => [s.n, s.done, s.open]),
      ARTS.map((_, i) => [i + 1, i < k, i <= k]), `the first ${k} artifacts saved`);
    assert.equal(r.met, k, `met with the first ${k} artifacts saved`);
  }
  const gap = plain(CT.planStages({ plan: true, decision: true, review: true, filed: true }, 5));
  assert.deepEqual(gap.stages.map((s) => s.open), [true, true, true, false, false], 'a saved review does not open stage 4 with no mockup');
  assert.deepEqual(gap.stages.map((s) => s.done), [true, true, false, true, true]);
  // Past the gap: stage 3 is shown, not stage 4 from the 4 artifacts saved; met counts each saved artifact, not only the
  // 2 before the gap.
  assert.equal(gap.at, 3, 'stage 5 asked for past a missing mockup shows stage 3');
  assert.equal(gap.met, 4, 'met counts the saved review and filing past the gap');
  assert.equal(plain(CT.planStages({ plan: 'true' }, 5)).stages[1].open, false, 'only true is a saved artifact');
});

// Bug it catches: Review plan sent with a seat that is not whole or cannot start (the review is refused on the host
// after a confirmation), or with the Judge's seat in the Reviewer's place.
test('planReviewBody: the Reviewer and Judge seats, each whole and able to start, else why not', () => {
  const role = { agent: 'codex', clis: { codex: { models: [], efforts: ['low', 'high'] }, claude: { models: [], efforts: ['high'] } } };
  const pm = { codex: ['gpt-6.2-sol'], claude: ['claude-opus-5-5'] };
  const reviewer = { cli: 'codex', model: 'gpt-6.2-sol', effort: 'low' }, judge = { cli: 'claude', model: 'claude-opus-5-5', effort: 'high' };
  assert.deepEqual(plain(CT.planReviewBody({ reviewer, judge }, { reviewer: role, judge: role }, pm)), { body: { reviewer, judge } });
  assert.deepEqual(plain(CT.planReviewBody({ reviewer, judge: { ...judge, effort: '' } }, { reviewer: role, judge: role }, pm)),
    { error: 'Pick the Judge\'s effort before you review the plan.' });
  assert.deepEqual(plain(CT.planReviewBody({ reviewer: { ...reviewer, model: 'gpt-6.1-sol' }, judge }, { reviewer: role, judge: role }, pm)),
    { error: 'The Reviewer cannot start: a plan runs codex on gpt-6.2-sol, not gpt-6.1-sol.' });
  assert.match(CT.planReviewBody({ judge }, { reviewer: role, judge: role }, pm).error, /Pick the Reviewer's CLI and model/);
});

// Bug it catches: the stepper shows a stage past the last open one (its way forward not shut), or an invalid stage
// number (0, 6, a fraction, a string) opens some stage other than 1.
test('planStages: a stage past the last open is cut back to it, an invalid stage number is 1', () => {
  const two = { plan: true, decision: true };  // stages 1 to 3 open
  assert.deepEqual([1, 2, 3, 4, 5].map((n) => CT.planStages(two, n).at), [1, 2, 3, 3, 3]);
  assert.equal(CT.planStages({}, 5).at, 1, 'nothing saved: only stage 1 is open');
  const all = Object.fromEntries(ARTS.map((a) => [a, true]));
  [0, -1, 6, 2.5, '3', 'x', null, undefined, NaN].forEach((n) => assert.equal(CT.planStages(all, n).at, 1, `stage ${String(n)}`));
});

// Bug it catches: the Board's own copy of the reviewer cap (it arms more reviewers than `plan review` takes once the
// engine's PRVSEATS changes), or a review called current after the plan's planRev moved past its round's (a planner
// turn), which the filing gate refuses.
test('plan review: the reviewer cap is the plan record\'s seatsMax, and a round of an older planRev is stale', () => {
  const st = { reviewers: [{ lens: 'general', seat: null }], judge: true, disp: {} };
  assert.equal(RV.capOf({ seatsMax: 2 }), 2);
  assert.ok(RV.addSeat(st, RV.capOf({ seatsMax: 2 })), 'a 2nd reviewer under a cap of 2');
  assert.ok(!RV.addSeat(st, RV.capOf({ seatsMax: 2 })), 'no 3rd reviewer under a cap of 2');
  [{}, { seatsMax: 0 }, { seatsMax: '6' }, { seatsMax: 2.5 }, null].forEach((p) => assert.equal(RV.capOf(p), 0, `no cap read from ${JSON.stringify(p)}`));
  const round = (rev) => ({ round: 1, state: 'done', key: { planRev: rev }, seats: [], findings: [] });
  const r = RV.roundOf({ planRev: 4, round: round(3) }).round;
  assert.equal(RV.staleOf(st, r, false, 4), 'the plan changed after review round 1: planRev 3 then, 4 now');
  assert.equal(RV.staleOf(st, RV.roundOf({ round: round(4) }).round, false, 4), '', 'the round of the plan\'s planRev is current');
  assert.match(RV.roundOf({ round: { ...round(1), key: {} } }).bad, /no planRev in its key/, 'a round with no planRev is not read');
});

// Bug it catches: an estimate that ignores the seat's model (one figure for every seat), one that counts a model the
// host never reviewed on as free, or a Send dispositions order with an accept first: it marks the round stale, and
// `plan decide` then refuses each decline after it.
test('plan review: each seat is estimated by its own model, and accepts are recorded last', () => {
  const p = { seatUsd: [{ cli: 'codex', model: 'm1', effort: 'low', usd: 0.2, n: 1 }, { cli: 'codex', model: 'm1', effort: 'high', usd: 0.5, n: 3 },
    { cli: 'claude', model: 'm2', effort: 'high', usd: 1, n: 2 }] };
  assert.equal(RV.seatUsd(p, { cli: 'codex', model: 'm1', effort: 'high' }), 0.5, 'its own effort\'s mean');
  assert.equal(RV.seatUsd(p, { cli: 'codex', model: 'm1', effort: 'medium' }), (0.2 + 0.5 * 3) / 4, 'another effort: the model\'s mean by count');
  assert.equal(RV.seatUsd(p, { cli: 'claude', model: 'm3', effort: 'high' }), null, 'a model never reviewed on has no estimate');
  const c2 = { cli: 'claude', model: 'm2', effort: 'high' };
  assert.deepEqual(plain(RV.estimate(p, [{ cli: 'codex', model: 'm1', effort: 'high' }, c2], c2)), { reviewers: 1.5, judge: 1 });
  assert.deepEqual(plain(RV.estimate(p, [{ cli: 'claude', model: 'm3', effort: 'high' }], null)), { reviewers: null, judge: 0 });
  const f = (id) => ({ id, disposition: null });
  const st = { disp: { F1: { state: 'accept', reason: '' }, F2: { state: 'decline', reason: 'why' }, F3: { state: 'defer', reason: '' } } };
  assert.deepEqual(plain(RV.dispositions(st, { findings: [f('F1'), f('F2'), f('F3'), { id: 'F4', disposition: { state: 'defer' } }] })),
    [{ id: 'F2', how: 'decline', reason: 'why' }, { id: 'F3', how: 'defer' }, { id: 'F1', how: 'accept' }]);
});

// Bug it catches: a picked issue's or report's brief held only its number or path and title, which the planner, in a
// worktree of main with no GitHub token and no report, cannot read; the queue latency report's brief left out that it
// found a way to cut snapshot latency on 500-issue repos.
test('planRecords: an issue\'s brief carries its lead, a report\'s what it found', () => {
  const board = { repo: 'b', open: { issues: [{ issue: 7, title: 'Slow scan', lead: ' Scan only new commits. ' }] } };
  const rules = { repo: 'b', researchReports: [{ path: 'reports/2026-12-05/queue.md', title: 'Queue latency', found: 'Reduce queue snapshot latency on 500-issue repos.' }] };
  assert.equal(CT.planRecords('issue', { board }, 'b')[0].brief, 'Plan GitHub issue #7: Slow scan\n\nScan only new commits.');
  assert.equal(CT.planRecords('report', { rules }, 'b')[0].brief,
    'Plan from research report reports/2026-12-05/queue.md: Queue latency\n\nIt found: Reduce queue snapshot latency on 500-issue repos.');
});
