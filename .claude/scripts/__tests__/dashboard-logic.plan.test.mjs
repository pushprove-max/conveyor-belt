// SPDX-License-Identifier: Apache-2.0
// The Plan stepper's stage rules (parts/ct-shell-rules.js, window.CT_SHELL.planStages), called with plain data: which
// stages are done and open from the saved artifacts alone, and the stage shown for the one asked for; and the brief a
// record picked in Start plan fills in (CT_SHELL.planRecords).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { JSDOM } from 'jsdom';

const src = readFileSync(new URL('../../dashboard/parts/ct-shell-rules.js', import.meta.url), 'utf8');
const ctx = { window: { DASH_BENCH_PAGES: [] } };  // the Benchmarks views come from panels/index.js, loaded before it
vm.runInNewContext(src, ctx);
const CT = ctx.window.CT_SHELL;
// Stage 4's rules (parts/plan-review.js, window.PLAN_REVIEW), loaded with the shell's rules they call (CT_SHELL): they
// reach no page until el() draws.
const rvCtx = { window: { CT_SHELL: CT } };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-review.js', import.meta.url), 'utf8'), rvCtx);
// Stage 2's rules (parts/plan-decisions.js, window.PLAN_DEC), whose decisionsOf names the Board passes to linksOf.
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-decisions.js', import.meta.url), 'utf8'), rvCtx);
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
    // Stage 4 (i 3) opens with the decisions saved (k 2) too: Review plan drafts a plan that needs no mockup.
    assert.deepEqual(r.stages.map((s) => [s.n, s.done, s.open]),
      ARTS.map((_, i) => [i + 1, i < k, i <= k || (i === 3 && k >= 2)]), `the first ${k} artifacts saved`);
    assert.equal(r.met, k, `met with the first ${k} artifacts saved`);
  }
  const gap = plain(CT.planStages({ plan: true, decision: true, review: true, filed: true }, 5));
  assert.deepEqual(gap.stages.map((s) => s.open), [true, true, true, true, false], 'a saved review and filing do not open stage 5 with no mockup');
  assert.deepEqual(gap.stages.map((s) => s.done), [true, true, false, true, true]);
  // Past the gap: stage 4 is shown, not stage 5 from the 4 artifacts saved; met counts each saved artifact, not only the
  // 2 before the gap.
  assert.equal(gap.at, 4, 'stage 5 asked for past a missing mockup shows stage 4');
  assert.equal(gap.met, 4, 'met counts the saved review and filing past the gap');
  assert.equal(plain(CT.planStages({ plan: 'true' }, 5)).stages[1].open, false, 'only true is a saved artifact');
});

// Bug it catches: a saved mockup v1 that could not open in the Mockup lab while D-02 had no pick (stage 3 cut to 2),
// or a saved mockup that opens stage 4 past an open decision.
test('planStages: a saved mockup opens stage 3 while a decision has no pick, and nothing past it', () => {
  const r = plain(CT.planStages({ plan: true, decision: false, mockup: true, review: true }, 5));
  assert.deepEqual(r.stages.map((s) => s.open), [true, true, true, false, false]);
  assert.equal(r.at, 3, 'stage 5 asked for shows stage 3, not stage 2');
});

// Issue 3241, W3. Bug it catches: a plan with each decision picked and no mockup (none needed) kept Review plan shut,
// as stage 4 opened only on the Mockup lab tick, which such a plan gets only from a draft that Review plan starts.
test('planStages: picked decisions with no mockup open Review plan, and File held issues stays shut', () => {
  const rec = { id: '0123456789ab', saved: { decision: true, mockup: false, review: false, filed: false }, filing: null };
  const r = plain(CT.planStages(CT.planSaved(rec), 4));
  assert.deepEqual(r.stages.map((s) => s.open), [true, true, true, true, false]);
  assert.equal(r.at, 4, 'stage 4 asked for is shown, not cut to stage 3');
  assert.equal(CT.planStages(CT.planSaved({ ...rec, saved: { ...rec.saved, decision: false } }), 4).at, 2, 'a decision with no pick still shuts stages 3 and 4');
});

// Bug it catches: a draft's stored batch could not be seen while its review ran or after the review failed, as stage 5
// opened only on a review that passed, so the chat's Issues draft link was plain text.
test('planStages: a stored batch opens stage 5 before its review passes', () => {
  const r = plain(CT.planStages({ plan: true, decision: true, mockup: true, review: false, batch: true }, 5));
  assert.deepEqual(r.stages.map((s) => [s.done, s.open]), [[true, true], [true, true], [true, true], [false, true], [false, true]]);
  assert.equal(r.at, 5, 'stage 5 asked for is shown, not cut to stage 4');
});

// Bug it catches: the stepper shows a stage past the last open one (its way forward not shut), or an invalid stage
// number (0, 6, a fraction, a string) opens some stage other than 1.
test('planStages: a stage past the last open is cut back to it, an invalid stage number is 1', () => {
  const two = { plan: true, decision: true };  // stages 1 to 4 open
  assert.deepEqual([1, 2, 3, 4, 5].map((n) => CT.planStages(two, n).at), [1, 2, 3, 4, 4]);
  assert.equal(CT.planStages({}, 5).at, 1, 'nothing saved: only stage 1 is open');
  const all = Object.fromEntries(ARTS.map((a) => [a, true]));
  [0, -1, 6, 2.5, '3', 'x', null, undefined, NaN].forEach((n) => assert.equal(CT.planStages(all, n).at, 1, `stage ${String(n)}`));
});

test('a live run replaces only its own stage count and cancels conflicting confirmations even at the same revision', () => {
  for (const [kind, n] of [['start', 1], ['chat', 2], ['mockup', 3], ['review', 4]]) {
    const stages = CT.planStages({}, 1).stages;
    assert.deepEqual(plain(stages.filter((s) => CT.planStepLine(s, 1, { kind }).count === 'running').map((s) => s.n)), [n]);
  }
  const p = { id: '0123456789ab', planRev: 1, live: { kind: 'mockup' } };
  const rev = CT.planRevOf([p], p.id);
  assert.equal(CT.planArmedLive({ id: p.id, rev, act: 'review' }, [p]), null);
  assert.equal(CT.planArmedLive({ id: null, rev, act: 'start' }, [p]), null);
  // A dead turn's retry must not buy a replacement turn at the same revision.
  const retry = { id: p.id, rev, act: 'resume', retryRun: 2 };
  const dead = { ...p, state: 'running', run: 2, live: { kind: 'mockup', run: 2, alive: false } };
  assert.equal(CT.planArmedLive(retry, [dead]), retry);
  // A refused retry must not replace another plan's or a later run's retry with Stop.
  assert.equal(CT.planRetryOnly(dead, 2, { id: 'other', run: 2 }), true);
  assert.equal(CT.planRetryOnly(dead, 2, { id: p.id, run: 1 }), true);
  // At the cap there is no retry to expose Stop.
  assert.equal(CT.planRetryOnly({ ...dead, planusd: 1, spent: 1 }, 2), false);
  assert.equal(CT.planArmedLive(retry, [{ ...dead, run: 3, live: { ...dead.live, run: 3 } }]), null);
  assert.equal(CT.planArmedLive(retry, [{ ...dead, live: { ...dead.live, kind: 'review' } }]), null);
});

// Bug it catches: a stage button with its fixed line in place of the plan's counts, a tick on the stage in view or on
// a stage not done, or counts with no plan open.
test('planStepLine: each stage\'s count line from the plan\'s counts, and a tick only on a done stage out of view', () => {
  const st = plain(CT.planStages(Object.fromEntries(ARTS.map((a) => [a, true])), 3).stages);
  const c = { spend: '$1.62', decided: 1, decisions: 3, version: 'v2', pins: 4, review: '1 P0', findings: 5, open: 2, issues: 7 };
  assert.deepEqual(st.map((s) => plain(CT.planStepLine(s, 3, c))), [{ num: '✓', count: '$1.62', line: 'Brief and seats' },
    { num: '✓', count: '1/3', line: '1/3 decided' }, { num: '3', count: 'v2', line: 'v2 · 4 open pins' },
    { num: '✓', count: '1 P0', line: '5 findings · 2 open' }, { num: '✓', count: '7 issues', line: '7 issues' }]);
  assert.equal(CT.planStepLine(st[2], 3, { ...c, version: '' }).count, 'Optional');
  const none = plain(CT.planStages({}, 1).stages);
  assert.deepEqual(none.map((s) => plain(CT.planStepLine(s, 1, null))), plain(CT.PLAN_STAGES).map(([n, , line]) => ({ num: String(n), line })), 'no plan: each stage\'s own line, no tick');
});

// Bug it catches (B13): the File stage button of a refused batch, whose count is not known (issues null), says
// "0 issues" or "null issues" in place of saying the batch is refused.
test('planStepLine: a refused batch (issues null) says Batch refused, not a count', () => {
  const s5 = plain(CT.planStages(Object.fromEntries(ARTS.map((a) => [a, true])), 5).stages).find((s) => s.n === 5);
  const c = { decided: 1, decisions: 3, version: 'v2', pins: 4, findings: 5, open: 2, issues: null };
  assert.equal(CT.planStepLine(s5, 5, c).count, 'Batch refused');
  assert.equal(CT.planStepLine(s5, 5, c).line, 'Batch refused');
  assert.equal(CT.planStepLine(s5, 5, { ...c, issues: 0 }).count, 'No draft');
  assert.equal(CT.planStepLine(s5, 5, { ...c, issues: 0 }).line, '0 issues', 'an empty batch that is known keeps its count');
});

test('Duplicate leaves room for the suffix without splitting a Unicode character', () => {
  const prefix = 'x'.repeat(72) + '🐈';
  assert.equal(CT.planCopyName(prefix + 'tail'), prefix + ' (copy)');
});

test('Duplicate needs an answered turn and accepts only finished filings', () => {
  assert.equal(CT.planCopyReady({ state: 'failed', run: 2 }), false);
  assert.equal(CT.planCopyReady({ state: 'done', filing: { state: 'filing', running: false } }), false);
  assert.equal(CT.planCopyReady({ state: 'done', filing: { state: 'done' } }), true);
  assert.equal(CT.planCopyReady({ state: 'done' }), true);
});

// Bug it catches: the Plan page read the list only every 30 seconds while a review round or a filing ran (they have no
// log to follow, so the list is all that shows their seats and journal), or every 5 seconds once each had ended.
test('planBusy: a running plan, review round or filing command makes the list busy, and nothing else does', () => {
  const done = { id: 'a', state: 'done', round: { state: 'done' }, filing: { state: 'done', running: false } };
  assert.equal(CT.planBusy([done, { ...done, state: 'running' }]), true, 'a plan runs');
  assert.equal(CT.planBusy([{ ...done, round: { state: 'running' } }]), true, 'a review round runs');
  assert.equal(CT.planBusy([{ ...done, filing: { state: 'filing', running: true } }]), true, 'a filing runs');
  assert.equal(CT.planBusy([{ ...done, filing: { state: 'filing', running: false } }]), false, 'a filing whose command ended runs no more');
  [[done], [], null, 'x', [null, 'running']].forEach((list) => assert.equal(CT.planBusy(list), false, JSON.stringify(list)));
});

test('draft and review require saved picks, but talk alone leaves review available', () => {
  const p = { id: '0123456789ab', saved: { decision: true, filed: false, review: false, mockup: false }, batchFresh: true };
  assert.equal(RV.reviewWhy({ ...p, planRev: 9 }), '');
  assert.ok(RV.reviewWhy({ ...p, batchFresh: false }));
  assert.ok(RV.draftWhy({ ...p, saved: { ...p.saved, decision: false } }));
  assert.ok(RV.draftWhy({ ...p, state: 'running' }));
  assert.ok(RV.draftWhy({ ...p, filing: {} }));
});

// Bug it catches: the Board's own copy of the reviewer cap (it arms more reviewers than `plan review` takes once the
// engine's PRVSEATS changes), or a review called current after the plan's planRev moved past its round's (a planner
// turn), which the filing gate refuses.
// Bug it catches (issue 3218): the Board compared the round's planRev, which a turn of talk alone raises, so it showed
// a review stale that `plan list`'s saved.review and the filing gate still count; or it missed a real change.
test('plan review: the reviewer cap is the plan record\'s seatsMax, and a round is stale only when saved.review is not true', () => {
  const st = { reviewers: [{ lens: 'general', seat: null }], judge: true };
  assert.equal(RV.capOf({ seatsMax: 2 }), 2);
  assert.ok(RV.addSeat(st, RV.capOf({ seatsMax: 2 })), 'a 2nd reviewer under a cap of 2');
  assert.ok(!RV.addSeat(st, RV.capOf({ seatsMax: 2 })), 'no 3rd reviewer under a cap of 2');
  [{}, { seatsMax: 0 }, { seatsMax: '6' }, { seatsMax: 2.5 }, null].forEach((p) => assert.equal(RV.capOf(p), 0, `no cap read from ${JSON.stringify(p)}`));
  const round = (rev) => ({ round: 1, state: 'done', key: { planRev: rev }, seats: [], findings: [] });
  const r = RV.roundOf({ planRev: 4, round: round(3) }).round;
  assert.equal(RV.staleOf(r, false, { review: true }), '', 'a round of an older planRev that saved.review counts is current');
  assert.equal(RV.staleOf(r, false, { review: false }), 'the decisions or mockups changed after review round 1');
  assert.equal(RV.staleOf(r, false, null), 'the decisions or mockups changed after review round 1', 'no saved record: not counted');
  assert.equal(RV.staleOf({ ...r, state: 'running' }, false, { review: false }), '', 'a round still running is not stale');
  assert.match(RV.roundOf({ round: { ...round(1), key: {} } }).bad, /no planRev in its key/, 'a round with no planRev is not read');
});

// Bug it catches: an estimate that ignores the seat's model (one figure for every seat), one that counts a model the
// host never reviewed on as free.
test('plan review: each seat is estimated by its own model', () => {
  const p = { seatUsd: [{ cli: 'codex', model: 'm1', effort: 'low', usd: 0.2, n: 1 }, { cli: 'codex', model: 'm1', effort: 'high', usd: 0.5, n: 3 },
    { cli: 'claude', model: 'm2', effort: 'high', usd: 1, n: 2 }] };
  assert.equal(RV.seatUsd(p, { cli: 'codex', model: 'm1', effort: 'high' }), 0.5, 'its own effort\'s mean');
  assert.equal(RV.seatUsd(p, { cli: 'codex', model: 'm1', effort: 'medium' }), (0.2 + 0.5 * 3) / 4, 'another effort: the model\'s mean by count');
  assert.equal(RV.seatUsd(p, { cli: 'claude', model: 'm3', effort: 'high' }), null, 'a model never reviewed on has no estimate');
  const c2 = { cli: 'claude', model: 'm2', effort: 'high' };
  assert.deepEqual(plain(RV.estimate(p, [{ cli: 'codex', model: 'm1', effort: 'high' }, c2], c2)), { reviewers: 1.5, judge: 1 });
  assert.deepEqual(plain(RV.estimate(p, [{ cli: 'claude', model: 'm3', effort: 'high' }], null)), { reviewers: null, judge: 0 });
});

// Issue 3269. Bug it catches: the review confirmation's figure without the Judge, or a figure when the Judge's seat has
// no estimate (too low, not "no estimate").
test('plan review: the Review plan figure adds the reviewers and the Judge', () => {
  assert.equal(RV.reviewUsd({ reviewers: 0.26, judge: 0.5 }), 0.76);
  assert.equal(RV.reviewUsd({ reviewers: 0.26, judge: 0 }), 0.26, 'no Judge counts nothing');
  assert.equal(RV.reviewUsd({ reviewers: 0.26, judge: null }), null, 'a Judge with no estimate: no figure');
  assert.equal(RV.reviewUsd({ reviewers: null, judge: 0.5 }), null, 'a reviewer with no estimate: no figure');
});

// Bug it catches: an OpenCode seat with "no estimate" after a paid review on its model, in Start plan and Review plan:
// the spend ledger keeps the model as sent (opencode:<provider>/<model>), the draft seat keeps it bare, and seatUsd
// compared the two texts as they are.
test('plan review: an OpenCode seat is estimated from the spend recorded on its model', () => {
  const m = 'openrouter/deepseek/deepseek-v4.1-flash-1017';
  const p = { seatUsd: [{ cli: 'opencode', model: `opencode:${m}`, effort: 'high', usd: 0.04, n: 2 }] };
  const s = { cli: 'opencode', model: m, effort: 'high' };
  assert.equal(RV.seatUsd(p, s), 0.04, 'the bare draft model matches its sent form in the ledger');
  assert.deepEqual(plain(RV.estimate(p, [s], s)), { reviewers: 0.04, judge: 0.04 });
});

// Bug it catches: a disposition sent with no round or count, so `plan decide` recorded a decline made on round 1's F1
// on round 2's F1 (another finding), or over a newer write of another tab; a decline sent with a blank reason; a
// recorded disposition replaced with no Reopen; or a disposition sent on a stale round, which `plan decide` refuses.
test('plan review: each disposition names its round and count, and a recorded one is changed only after a Reopen', () => {
  const f = { id: 'F1', disposition: { state: 'decline', reason: 'old' }, decided: 2 }, open = { id: 'F2', disposition: null }, r = { n: 7, stale: false };
  assert.deepEqual(plain(RV.decideOf(r, open, 'defer')), { body: { finding: 'F2', how: 'defer', round: 7 } }, 'decided left out of a finding never decided: the host takes 0');
  assert.deepEqual(plain(RV.decideOf(r, f, 'open')), { body: { finding: 'F1', how: 'open', round: 7, decided: 2 } });
  assert.deepEqual(plain(RV.decideOf(r, open, 'decline', '  why ')), { body: { finding: 'F2', how: 'decline', round: 7, reason: 'why' } });
  assert.equal(RV.decideOf(r, open, 'decline', '   ').cannot, 'Enter a reason to decline');
  const limit = '😀'.repeat(20000);
  assert.equal(RV.decideOf(r, open, 'decline', limit).body.reason, limit);
  assert.ok(RV.decideOf(r, open, 'decline', limit + 'x').cannot);
  assert.match(RV.decideOf(r, f, 'defer').cannot, /F1 is declined already: Reopen it first/);
  assert.match(RV.decideOf(r, open, 'open').cannot, /F2 is open already/);
  assert.match(RV.decideOf({ n: 7, stale: true }, open, 'accept').cannot, /stale/);
  assert.match(RV.decideOf(r, open, 'drop').cannot, /No disposition drop/);
});

// Bug it catches: Review plan's reviewers on other seats than the rows Start plan shows (two seat states, where the
// mockup draws one, M1801-1822), a row turned off still sent or named in a refusal by its place among the rows on,
// a Judge turned off still sent, or a reviewer with no seat put on another than its Rules role's.
test('plan review: the review runs the rows of the draft\'s one seat state that are on', () => {
  const rules = { cli: 'codex', model: 'gpt-6.1-sol', effort: 'low', other: false }, picked = { cli: 'claude', model: 'claude-opus-5-5', effort: 'high', other: false };
  const seat = (holder, prop) => { if (!holder[prop]) holder[prop] = { ...rules }; return { seat: holder[prop], cannot: holder[prop].cli === 'bad' ? 'no CLI' : '' }; };
  const dr = { judge: null, seats: { reviewers: [{ lens: 'security', seat: { ...picked, cli: 'bad' }, on: false }, { lens: 'architecture', seat: picked, on: true }], judge: false } };
  const x = RV.armOf({ plan: { id: 'p1', seatsMax: 6 }, dr, seat });
  assert.equal(x.cannot, '', 'a row that is off does not stop the review');
  assert.deepEqual(plain(x.body), { seats: [{ cli: 'claude', model: 'claude-opus-5-5', effort: 'high', lens: 'architecture' }] }, 'the row on, and no Judge');
  assert.deepEqual(plain(RV.armOf({ plan: { id: 'p2', seatsMax: 6 }, dr, seat }).body), plain(x.body), 'another plan of the project: the same seats');
  dr.seats.reviewers.push({ lens: 'ux', seat: { ...picked, cli: 'bad' }, on: true });
  assert.equal(RV.armOf({ plan: { id: 'p1', seatsMax: 6 }, dr, seat }).cannot, 'Reviewer 3 cannot start: no CLI', 'the row\'s own number');
  dr.seats.reviewers.forEach((r) => { r.on = false; });
  assert.match(RV.armOf({ plan: { id: 'p1', seatsMax: 6 }, dr, seat }).cannot, /Each reviewer is off/);
  assert.deepEqual(plain(RV.armOf({ plan: { id: 'p1', seatsMax: 6 }, dr: { judge: null }, seat }).body.seats[0]),
    { cli: 'codex', model: 'gpt-6.1-sol', effort: 'low', lens: 'scope' }, 'a row with no seat: the Rules role\'s');
});

// Bug it catches: a family chip that calls an unknown model the planner's family (or another), against the rule of
// the mockup's M539-554; a source badge counted from no list, or a cap sent that `plan start --usd` refuses.
test('planFamily, planSourceBadge and planCap: the chips and the cap of Start plan', () => {
  const claude = { cli: 'claude', model: 'claude-opus-5-5' };
  assert.equal(CT.planFamily(claude, { cli: 'claude', model: 'claude-sonnet-5-5' }).text, 'Same family');
  assert.equal(CT.planFamily(claude, { cli: 'codex', model: 'gpt-6.1-sol' }).text, 'Other family');
  assert.equal(CT.planFamily(claude, { cli: 'opencode', model: 'acme/anthropic-claude-4' }).text, 'Same family', 'an OpenCode model by its name');
  assert.equal(CT.planFamily(claude, { cli: 'opencode', model: 'acme/coder-9' }).text, 'Unknown family');
  assert.equal(CT.planFamily(claude, null).text, 'Unknown family', 'a row with no seat yet');
  assert.deepEqual(['prompt', 'issue', 'report', 'note'].map((k) => CT.planSourceBadge(k, [1, 2])), ['Empty brief', '2 open', '2 reports', '2 items']);
  assert.equal(CT.planSourceBadge('issue', null), 'not read', 'a list not read is no count of 0');
  assert.deepEqual(plain(CT.planCap(' ')), { usd: null });
  assert.deepEqual(plain(CT.planCap('7.5')), { usd: 7.5 });
  ['0', '-1', '1e3', '1234567', '1.1234567', 'abc'].forEach((t) => assert.match(CT.planCap(t).error, /budget cap/i, t));
});

// Bug it catches: a grounding chip or step 1 in the wrong tone for the plan's `ground` (M1791, M1825), or a value the
// engine never writes (a stale or hand-edited record) shown as a state of its own in place of pending.
test('planGround: the tone of the grounding chip and of step 1 for each `ground`', () => {
  assert.deepEqual(['pending', 'running', 'complete', 'failed'].map((g) => plain(CT.planGround(g))), [
    { state: 'pending', tone: 'quiet', step: 'quiet' }, { state: 'running', tone: 'info', step: 'info' },
    { state: 'complete', tone: 'ok', step: 'quiet' }, { state: 'failed', tone: 'bad', step: 'quiet' }]);
  [undefined, null, '', 'toString', 'grounding'].forEach((g) => assert.equal(CT.planGround(g).state, 'pending', String(g)));
});

// Bug it catches: Review plan sent an OpenCode seat picked from the model menu as its bare provider/model, which
// `plan review` (planseat(), lib/planrun.sh) refuses: it takes opencode:<provider>/<model>, as Start plan sends it.
test('plan review: an OpenCode reviewer or Judge seat is sent as opencode:<provider>/<model>', () => {
  const oc = { cli: 'opencode', model: 'acme/m1', effort: 'high' }, cx = { cli: 'codex', model: 'm1', effort: 'low' };
  assert.deepEqual(plain(RV.reviewBody({ reviewers: [{ lens: 'ux' }, { lens: 'scope' }] }, [oc, cx], { ...oc, model: 'opencode:acme/m2' })), {
    seats: [{ cli: 'opencode', model: 'opencode:acme/m1', effort: 'high', lens: 'ux' }, { cli: 'codex', model: 'm1', effort: 'low', lens: 'scope' }],
    judge: { cli: 'opencode', model: 'opencode:acme/m2', effort: 'high' },
  });
});

// Bugs it catches: (1) a finding that names a decision only in its quote's artifact (`decision/<name>`, as a reviewer
// quotes a saved decision) got no Open link, as linksOf read each quote's anchor or text but never its artifact. (2) The
// artifact names the decision by the name it was saved as, which the Board maps to its id with decisionsOf's names: a
// map that took each name as the id linked decision/d1 to the decision whose JSON id is d1, not to D-01 saved as d1.
test('plan review: a finding links to the decision saved as the name its quote\'s artifact cites', () => {
  const D = rvCtx.window.PLAN_DEC;
  const dec = (id) => ({ id, title: 'Store', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] });
  const decs = D.decisionsOf({ decisions: [dec('D-01'), dec('d1')], decisionNames: ['d1', 'other'] }), ids = decs.list.map((d) => d.id);
  const f = { title: 'The store is unsafe', detail: '', quotes: [{ artifact: 'decision/d1', anchor: 'Files', match: '' }] };
  assert.deepEqual(plain(RV.linksOf(f, ids, [], decs.names).decisions), ['D-01']);
  // (3) With no name map, linksOf took each name as an id and linked decision/d1 to d1: it now refuses the call.
  assert.throws(() => RV.linksOf(f, ids, []), /names must be decisionsOf's name map/);
});

// Bug it catches (issue 3223): the Decisions rail marked a decision revisit for an accepted finding though its text
// changed since the round (or a finding not accepted), so it asked again for a decision already reworked.
test('revisitOf: a decision an accepted finding names, only while its sha256 is the round\'s', () => {
  const D = rvCtx.window.PLAN_DEC, sha = (c) => c.repeat(64);
  const dec = (id) => ({ id, title: 'Store', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] });
  const f = (state) => ({ id: 'F1', seat: 1, severity: 'P1', title: 'D-01 keeps no backup', disposition: { state } });
  const plan = (now, state = 'accept') => ({ planRev: 1, decisions: [dec('D-01'), dec('D-02')], decisionNames: ['d1', 'd2'], decisionShas: [now, sha('b')],
    round: { round: 1, state: 'done', key: { planRev: 1 }, seats: [], findings: [f(state)], decisionIds: { d1: 'D-01', d2: 'D-02' },
      manifest: [{ artifact: 'decision/d1', sha256: sha('a') }, { artifact: 'decision/d2', sha256: sha('b') }] } });
  assert.deepEqual([...D.revisitOf(plan(sha('a')))], ['D-01'], 'the same text as the round: revisit');
  assert.deepEqual([...D.revisitOf(plan(sha('c')))], [], 'saved again since the round: no revisit');
  assert.deepEqual([...D.revisitOf(plan(sha('a'), 'defer'))], [], 'a deferred finding: no revisit');
});

// Bug it catches (issue 3223): + More options showed a cost from runs with no price (null usd), or one with none.
test('moreUsd: the mean usd of the planner lines that have one; null with none', () => {
  const D = rvCtx.window.PLAN_DEC, line = (usd) => ({ role: 'assistant', text: 'x', usd });
  assert.ok(Math.abs(D.moreUsd([line(0.06), { role: 'user', usd: 9 }, line(null), line(0.10)]) - 0.08) < 1e-9);
  assert.equal(D.moreUsd([line(null), { role: 'user', text: 'x' }]), null, 'no run priced: no cost');
  assert.equal(D.moreUsd(null), null, 'no talk read yet');
});

// Bug it catches: a round of an older planRev resolved its quote of `decision/d1` through the name d1 as it is saved
// now, so a finding on D-01 showed Open D-02 once d1 was saved again as D-02 (which raised the plan's planRev).
test('plan review: a quote\'s artifact name links only on a round of the plan\'s planRev now', () => {
  const f = { title: 'The store is unsafe', detail: '', quotes: [{ artifact: 'decision/d1', anchor: 'Files', match: '' }] };
  const names = new Map([['d1', 'D-02']]), r = { n: 1, rev: 3 };
  assert.deepEqual(plain(RV.linksOf(f, ['D-01', 'D-02'], [], RV.liveNames(names, r, 4)).decisions), [], 'an older round links no name');
  assert.deepEqual(plain(RV.linksOf(f, ['D-01', 'D-02'], [], RV.liveNames(names, r, 3)).decisions), ['D-02'], 'the round of planRev now does');
});

// Bug it catches: a second finding accepted in a round: the first accept `plan decide` records marks the round stale,
// so it refuses the second; the Board must not send it, even from a list that gives the accept with no stale mark.
test('plan review: a round takes one accept', () => {
  const r = { n: 1, stale: false, findings: [{ id: 'F1', disposition: { state: 'accept', reason: '' }, decided: 1 }, { id: 'F2', disposition: null }] };
  assert.match(RV.decideOf(r, r.findings[1], 'accept').cannot, /F1 is accepted already/);
  assert.ok(RV.decideOf(r, r.findings[1], 'defer').body, 'another disposition is still taken');
  assert.ok(RV.decideOf({ ...r, findings: [{ id: 'F1', disposition: null }, r.findings[1]] }, r.findings[1], 'accept').body, 'F1 reopened: F2 may be accepted in its place');
});

// Bug it catches: a picked issue's or report's brief held only its number or path and title, which the planner, in a
// worktree of main with no GitHub token and no report, cannot read; the queue latency report's brief left out that it
// found a way to cut snapshot latency on 500-issue repos.
test('planRecords: an issue\'s brief carries its lead, a report\'s what it found', () => {
  const rules = { repo: 'b', open: { issues: [{ issue: 7, title: 'Slow scan', lead: ' Scan only new commits. ' }] },
    researchReports: [{ path: 'reports/2026-12-05/queue.md', title: 'Queue latency', found: 'Reduce queue snapshot latency on 500-issue repos.' }] };
  assert.equal(CT.planRecords('issue', { rules }, 'b')[0].brief, 'Plan GitHub issue #7: Slow scan\n\nScan only new commits.');
  assert.equal(CT.planRecords('report', { rules }, 'b')[0].brief,
    'Plan from research report reports/2026-12-05/queue.md: Queue latency\n\nIt found: Reduce queue snapshot latency on 500-issue repos.');
});

// Bug it catches: a saved message of a run the page started (whose lines the chat has) shown again, the owner's and
// the planner's turns swapped, or a line of another shape (no run, another role, no text) drawn as a message.
test('planTalk: the saved talk as chat lines, a run the page followed and a line of another shape left out', () => {
  const msgs = [{ run: 1, role: 'user', text: 'Plan the queue.' }, { run: 1, role: 'assistant', text: 'Two options.' },
    { run: 2, role: 'user', text: 'Which one?' }, { run: '3', role: 'user', text: 'x' }, { run: 3, role: 'system', text: 'x' }, { run: 3, role: 'user' }, null];
  assert.deepEqual(plain(CT.planTalk(msgs, 'p1', 'claude · opus · high', [2])), [
    { role: 'you', actor: 'you', text: 'Plan the queue.', live: false, plan: 'p1', run: 1, saved: true },
    { role: 'planner', actor: 'claude · opus · high', text: 'Two options.', live: false, plan: 'p1', run: 1, saved: true }]);
  assert.deepEqual(plain(CT.planTalk('not a list', 'p1', '', undefined)), []);
});

// Review follow-ups of 3217, F3 and F4. Bug it catches: the engine's saved note of a decision block not kept (role
// note, plandecnote()) was left out of the saved talk, so after a reload the chat did not tell the owner why.
test('planTalk: a saved note of the engine shows as an error line of conveyor plan', () => {
  const msgs = [{ run: 1, role: 'assistant', text: 'One decision.' }, { run: 1, role: 'note', text: 'decision block 1 not saved: it is not JSON' }];
  assert.deepEqual(plain(CT.planTalk(msgs, 'p1', 's')).map((m) => `${m.role}:${m.actor}:${m.text}`),
    ['planner:s:One decision.', 'error:conveyor plan:decision block 1 not saved: it is not JSON']);
});

// Review follow-ups of 3217, F5. Bug it catches: a decision of the valid id `constructor` read the inherited function
// of the draft's changes ({}), so choices() called .trim() on a function; the choice is the plan record's chosen.
test('PLAN_DEC: a decision of id constructor is decided only by the chosen the plan saved', () => {
  const D = rvCtx.window.PLAN_DEC, st = D.stateOf({}, 'p1');
  const d = { id: 'constructor', title: 'Store', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] };
  assert.equal(D.choices(st, [d]), '');
  assert.equal(D.choices(st, [{ ...d, chosen: 'B' }]), 'constructor (Store): Option B');
});

// Bug it catches: a pick kept in the page and never sent to the engine, sent under the decision's id and not the name
// it was saved as (`plan pick` knows only the name), sent on no planRev, or the option already chosen sent again (one
// more planRev for no change). A decision with no saved name is refused with the CLI step that works.
test('PLAN_DEC: pickOf() gives the pick route\'s body under the saved name and planRev', () => {
  const D = rvCtx.window.PLAN_DEC, opts = [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }];
  const p = { planRev: 4, decisions: [{ id: 'D-01', title: 'Store', options: opts }, { id: 'D-02', title: 'Layout', chosen: 'A', options: opts }], decisionNames: ['store', 'layout'] };
  assert.deepEqual(plain(D.pickOf(p, 'D-01', 'B')), { body: { decision: 'store', option: 'B', rev: 4 } });
  assert.deepEqual(plain(D.pickOf(p, 'D-02', 'none')), { body: { decision: p.decisionNames[1], option: 'none', rev: 4 } }, 'Clear pick uses the same revision');
  assert.deepEqual(plain(D.pickOf(p, 'D-02', 'A')), { none: true }, 'the option chosen already');
  assert.match(D.pickOf(p, 'D-01', 'C').cannot, /D-01 has no Option C/);
  assert.match(D.pickOf({ ...p, decisionNames: undefined }, 'D-01', 'B').cannot, /no saved name .*Pick it with `conveyor\.sh plan pick`/);
});

// A gap before the active question was unreachable from the last question.
test('Next open decision wraps past saved picks and includes revisit', () => {
  const D = rvCtx.window.PLAN_DEC, list = [{ id: 'a', chosen: 'A' }, { id: 'b' }, { id: 'c', chosen: 'B' }];
  assert.equal(D.nextOpen(list, list[2], new Set()), list[1]);
  assert.equal(D.nextOpen(list, list[2], new Set(['a'])), list[0]);
  assert.equal(D.nextOpen(list, list[1], new Set()), undefined);
});

// Bug it catches: the chat not put in run order (a note said after run 1 shown after run 2's saved prompt), a page line
// shown again once the saved talk has its role for that run, or a page line not yet saved (run 2's answer) dropped.
// The saved talk has no answer for run 2, so a page line stays and the sort decides where each line goes.
test('planChat: saved talk and page lines in run order, a page line of a saved run and role left out', () => {
  const msgs = [{ run: 1, role: 'user', text: 'Plan the queue.' }, { run: 1, role: 'assistant', text: 'Two options.' },
    { run: 2, role: 'user', text: 'Which one?' }];
  const local = [
    { role: 'planner', actor: 's', text: 'Take the first.', live: true, plan: 'p1', run: 2 },
    { role: 'you', actor: 'you', text: 'Which one?', live: false, plan: 'p1', run: 2 },
    { role: 'error', actor: 'conveyor plan', text: 'Not armed.', live: false, plan: 'p1', at: 1 },
    { role: 'planner', actor: 's', text: 'Two opt', live: true, plan: 'p1', run: 1 }];
  assert.deepEqual(plain(CT.planChat(msgs, local, 'p1', 's')).map((m) => `${m.role}:${m.text}`), [
    'you:Plan the queue.', 'planner:Two options.', 'error:Not armed.', 'you:Which one?', 'planner:Take the first.']);
});

// Bug it catches: a filing that stopped part way, whose review then went stale (a new batch saved with `plan artifact`),
// shut stage 5, so its journal and the steps to go on with an ambiguous issue were no longer shown.
test('planStages: a plan with a filing journal keeps stage 5 open though its review is stale', () => {
  const rec = { id: '0123456789ab', saved: { decision: true, mockup: true, review: false, filed: false },
    filing: { state: 'stopped', reason: 'gh timed out', running: false, issues: [] } };
  const saved = plain(CT.planSaved(rec));
  assert.equal(saved.filing, true, 'a record with a filing journal');
  const r = plain(CT.planStages(saved, 5));
  assert.deepEqual(r.stages.map((s) => s.open), [true, true, true, true, true]);
  assert.equal(r.at, 5, 'stage 5 asked for is shown');
  assert.equal(CT.planStages(plain(CT.planSaved({ ...rec, filing: null })), 5).at, 4, 'with no journal, a stale review still shuts stage 5');
});

// Stage 5's rules (parts/plan-file.js, window.PLAN_FILE), loaded on their own: they reach no page until el() draws.
// controlRows reads a mockup's labels with the browser's HTML parser, here jsdom's.
const pfCtx = { window: { CT_SHELL: CT, DOMParser: new JSDOM('').window.DOMParser } };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-file.js', import.meta.url), 'utf8'), pfCtx);
const PF = pfCtx.window.PLAN_FILE;

test('a stale read, legacy batch, live run or frozen filing cannot seed an editable draft', () => {
  const p = { planRev: 3, batchFresh: true, batch: [{ batchMockup: null }, { batchMockup: null }] };
  const source = { rev: 3, markdown: '# Plan', mockup: null, issues: [1, 2].map((i) => ({ title: String(i), body: 'raw' })) };
  assert.ok(PF.canEdit(p, PF.sourceOf(p, source, 2)));
  assert.equal(PF.sourceOf(p, { ...source, rev: 2 }, 2), null);
  assert.equal(PF.sourceOf(p, { ...source, issues: [] }, 2), null);
  assert.ok(!PF.canEdit(p, { ...source, markdown: null }));
  for (const change of [{ batchFresh: false }, { state: 'running' }, { round: { state: 'running' } }, { filing: {} }, { frozen: true }]) {
    assert.ok(!PF.canEdit({ ...p, ...change }, source), JSON.stringify(change));
  }
});

Object.assign(ctx.window, { PLAN_DEC: rvCtx.window.PLAN_DEC, PLAN_REVIEW: RV, PLAN_FILE: PF });
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-stepper.js', import.meta.url), 'utf8'), ctx);

test('Brief omits the cap but keeps the same unpriced text as the plan header', () => {
  const { spendOf } = ctx.window.PLAN_STEPPER, money = (n) => '$' + n.toFixed(2);
  assert.equal(spendOf({ money }, { spent: 0, planusd: 5 }, ''), '$0.00');
  assert.equal(spendOf({ money }, {}, ''), spendOf({ money }, {}));
});

test('Review counts deferred and unexplained P0s and never reports zero for an unreadable round', () => {
  const label = (findings) => ctx.window.PLAN_STEPPER.reviewText(RV.roundOf({
    round: { round: 1, state: 'done', seats: [], key: { planRev: 1 }, findings },
  }), { review: true });
  const f = { id: 'F1', seat: 1, severity: 'P0', title: 'Lost change' };
  assert.equal(label([f, { ...f, id: 'F2', severity: 'P1' }, { ...f, id: 'F3', disposition: { state: 'decline', reason: 'Covered' } }]), '1 P0');
  assert.equal(label([{ ...f, disposition: { state: 'defer' } }, { ...f, id: 'F2', disposition: { state: 'decline', reason: ' ' } }]), '2 P0');
  assert.equal(label([null]), 'Unreadable');
});

test('equal saved names remain searchable as separate plans and blank names fall back to the brief', () => {
  const p = { id: 'bbbbbbbbbbbb', name: 'Queue filters', title: 'Remember' };
  const feed = [p, { ...p, id: 'aaaaaaaaaaaa' }, { ...p, id: 'cccccccccccc', name: ' ' }];
  const rows = (q) => plain(CT.planList(feed, { filter: 'All', q, sort: 'Name' }).rows.map((r) => [r.p.id, r.title]));
  assert.deepEqual(rows('queue'), [['aaaaaaaaaaaa', p.name], [p.id, p.name]]);
  assert.deepEqual(rows('remember'), [['cccccccccccc', p.title]]);
});

test('Saved plans breaks ties by ID without reordering the feed or sending a stale review to File', () => {
  const p = { id: 'bbbbbbbbbbbb', title: 'x'.repeat(128), saved: { decision: true, mockup: true, review: false, filed: false } };
  const feed = [p, { ...p, id: 'aaaaaaaaaaaa', round: { round: 1, state: 'done', stale: true, seats: [], key: { planRev: 1 } } }];
  for (const sort of ['Last changed', 'Newest', 'Name']) {
    const { rows } = CT.planList(feed, { filter: 'Needs you', q: p.title + 'y', sort });
    assert.deepEqual(plain(rows.map((r) => [r.p.id, r.stage])), [['aaaaaaaaaaaa', 4], ['bbbbbbbbbbbb', 3]]);
    assert.equal(feed[0], p);
  }
});

test('a confirmed absence expires on a journal change even when the same position stays ambiguous', () => {
  const batch = [1, 2].map((at) => ({ at, title: 'Title', body: 'Body', ui: false, mockupLines: null, mockupRanges: null,
    batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok' }));
  const issues = batch.map(({ at, title }) => ({ at, title, state: at === 1 ? 'ambiguous' : 'unfiled',
    url: null, number: null, ready: false, attached: at === 1 ? null : false, ui: false, mockup: false }));
  const filing = { state: 'stopped', reason: null, running: false, issues, digest: 'a'.repeat(64), repo: 'https://github.com/o/r' };
  const p = { batch, filing }, answer = { resolution: 'absent', at: 1, journalSha: filing.digest };
  assert.equal(PF.gate(p, {}, answer).ok, true);
  assert.equal(PF.gate(p, {}, { ...answer, at: 2 }).ok, false);
  filing.digest = 'b'.repeat(64);
  assert.equal(PF.gate(p, {}, answer).ok, false);
});

// Bug it catches: a `Visible change approved:` line carried over in the batch body when the planner changed @2's
// visible wording armed File with no yes of yours to the new wording.
test('plan file gate: an approval line in the batch body is no yes to the visible wording', () => {
  const x = (at, more) => ({ at, title: `Issue ${at}`, body: 'b', ui: false, mockupLines: null, mockupRanges: null, batchMockup: null, seen: 'none', section: null,
    approved: false, benefit: 'ok', ...more });
  const two = x(2, { seen: 'change', section: 'The list shows the new wording.', approved: true });
  const p = { id: '0123456789ab', planRev: 3, batch: [x(1), two], filing: null };
  const st = { pre: { rev: 3, key: PF.preKey(p), ok: true, text: '' }, yes: {} };
  assert.equal(PF.visibleNeed(two).need, 'ask', 'a carried approval line still asks for your yes');
  assert.deepEqual(plain(PF.gate(p, st)).ok, false, 'File stays off with no yes to the wording now');
  st.yes[2] = 'The list shows the old wording.';
  assert.equal(PF.visibleNeed(two, st.yes[2]).need, 'changed', 'a yes to the old wording is cancelled');
  assert.equal(PF.gate(p, st).ok, false);
  st.yes[2] = two.section;
  assert.equal(PF.gate(p, st).ok, true, 'File is on once the wording now has your yes');
  assert.equal(PF.gate({ ...p, filing: { state: 'done', issues: [] } }, st).ok, false, 'an incomplete journal must not allow a second filing');
  // A pass cannot follow a changed review or artifact even when planRev stays at 3.
  p.round = { round: 1, findings: [{ id: 'F1', decided: 0 }] };
  st.pre.key = PF.preKey(p);
  assert.equal(PF.gate(p, st).ok, true);
  for (const change of [{ round: { ...p.round, round: 2 } }, { round: { ...p.round, findings: [{ id: 'F1', decided: 1 }] } },
    { mockups: [{ name: 'v2' }] }, { batch: [x(1, { body: 'changed' }), two] }]) {
    const gate = PF.gate({ ...p, ...change }, st);
    assert.equal(gate.ok, false);
    assert.equal(gate.why, 'The plan or review changed. Run preflight again.');
  }
  assert.equal(RV.evidence({ artifact: 'decision/batch', anchor: 'b' }, PF.batchOf(p).list), 'decision/batch', 'shared words cannot identify an issue');
});

// Bug it catches: the Mockup control map showed one issue of two whose ranges hold a line, a range line the filing
// refuses as if it held no line, or a UI child's ranges read from its body rather than the engine's mockupRanges (the
// engine's fence reader and range reader, planbatch()). Its labels were read from one line of text: a button whose
// text is on its next line had none, a select showed all its options, and a `>` in a quoted attribute cut the label.
test('plan file controlRows: each issue that holds a line, a refused range line named, labels as the filing reads them', () => {
  const x = (at, ranges) => ({ at, pos: `@${at}`, body: 'Mockup lines: M1-9', ui: ranges !== null, mockupRanges: ranges });
  const html = ['<p>a</p>', '<BUTTON title="Start > first">Go <b>now</b></BUTTON>', '<nav class="n">', '<h2 id=t>Title</h2>',
    '<button>', '  &#83;top</button>', '<select><option>All</option><option selected label="My issues">Mine</option></select>',
    '<script>v.innerHTML = "<div class=\'x\' role="tab">" + n + "</div>"</script>'].join('\n');
  const no = 'conveyor: planissues: issue 3: "Mockup lines: L2": "L2" is not M<a>-<b> or M<a>; nothing filed';
  const r = plain(PF.controlRows(html, [x(1, [[3, 3]]), x(2, [[3, 4], [7, 7]]), x(3, no), x(4, null)]));
  assert.deepEqual(r.rows, [{ line: 2, tag: 'button', label: 'Go now', ats: [] }, { line: 3, tag: 'nav', label: '', ats: ['@1', '@2'] },
    { line: 4, tag: 'h2', label: 'Title', ats: ['@2'] }, { line: 5, tag: 'button', label: 'Stop', ats: [] },
    { line: 7, tag: 'select', label: 'My issues', ats: ['@2'] }, { line: 8, tag: 'div', label: '" + n + "', ats: [] }]);
  assert.deepEqual(r.bad, [`The filing will refuse @3: ${no}`]);
});

// Bug it catches: the map read each label from the whole mockup parsed as one page, so an <iframe> named in a script's
// comment swallowed the controls after it up to a closing iframe (and their labels showed empty).
test('plan file controlRows: a tag left open elsewhere in the mockup does not empty a control\'s label', () => {
  const html = ['<script>', '// a frame: <iframe sandbox="">', 'v.innerHTML = "<button>Theme</button>";', '</script>',
    '<a href="#">Help</a>', '<p>x</iframe></p>'].join('\n');
  assert.deepEqual(plain(PF.controlRows(html, []).rows), [{ line: 3, tag: 'button', label: 'Theme', ats: [] },
    { line: 5, tag: 'a', label: 'Help', ats: [] }]);
});

// Bug it catches: the map read the newest mockup, so a batch drafted against v1 with `Mockup lines: M100` was mapped
// onto a shorter v2 saved later, which the filing never checks it against. The map reads the version the batch names.
test('plan file mockupOf: the version the batch names, not the newest; the newest only for a batch with none', () => {
  const vs = [{ name: 'v1', digest: 'a'.repeat(64) }, { name: 'v2', digest: 'b'.repeat(64) }];
  const x = (at, name) => ({ at, batchMockup: name });
  assert.equal(PF.mockupOf(vs, [x(1, 'v1'), x(2, 'v1')]).v.name, 'v1', 'the batch names v1, v2 is newer');
  assert.equal(PF.mockupOf(vs, [x(1, null), x(2, null)]).v.name, 'v2', 'a batch with no mockup');
  assert.equal(PF.mockupOf(vs, []).v.name, 'v2', 'no batch');
  assert.deepEqual(plain(PF.mockupOf(vs, [x(1, 'v9'), x(2, 'v9')])), { why: 'The batch names the mockup v9, which the plan does not list.' });
  assert.deepEqual(plain(PF.mockupOf([], [])), {});
});

// Bug it catches: a batch item without the engine's mockupRanges or batchMockup, or with ranges of another shape, was
// read, so the map drew chips from ranges the Board does not have.
test('plan file batchOf: refuses a UI child with no ranges, bad ranges or another batch mockup', () => {
  const x = (at, more) => ({ at, title: 't', body: 'b', ui: false, mockupLines: null, mockupRanges: null, batchMockup: 'v1', seen: 'none',
    section: null, approved: false, benefit: 'ok', ...more });
  const ui = { ui: true, mockupLines: 'Mockup lines: M1-5' };
  const ok = (two) => PF.batchOf({ batch: [x(1), x(2, two)] }).error === '';
  const batch = Array.from({ length: 41 }, (_, i) => x(i + 1));
  assert.equal(PF.batchOf({ batch: batch.slice(0, 40) }).list.length, 40);
  assert.ok(PF.batchOf({ batch }).error, 'a 41st issue must not reach filing');
  assert.ok(ok({ ...ui, mockupRanges: [[1, 5]] }));
  assert.ok(ok({ ...ui, mockupRanges: 'conveyor: planissues: issue 2: refused' }), 'the filing\'s refusal');
  assert.ok(!ok({ ...ui }), 'no ranges');
  assert.ok(!ok({ ...ui, mockupRanges: [[5, 1]] }), 'b below a');
  assert.ok(!ok({ ...ui, mockupRanges: [] }), 'no range');
  assert.ok(!ok({ ...ui, mockupRanges: [[1, 5]], batchMockup: 'v2' }), 'another batch mockup than @1');
});

// Bug it catches: before the planner stored a batch, Stage 5 said "Decisions locked in this batch" beside a preview
// that says there is no batch.
test('plan file decisions: the heading names a batch only when the plan has one', () => {
  assert.equal(PF.decisionsHead(0), 'Decisions saved in the plan', 'no batch stored yet');
  assert.equal(PF.decisionsHead(2), 'Decisions locked in this batch', 'a batch of 2 issues');
});

// Issue 3237 (B13). Bug it catches: a batch the filing does not take (`refused`), whose count is not known, drawn as a
// batch of 0 issues: "File 0 held issues".
test('plan file gate: a refused batch names no count of issues', () => {
  const g = PF.gate({ id: '0123456789ab', planRev: 1, batch: 'refused', filing: null }, PF.stateOf({}, '0123456789ab'));
  assert.deepEqual([g.ok, g.label], [false, 'File held issues']);
});

// Bug it catches: a stop that names a run of another plan the chat follows, or a run the plan list no longer says
// runs, so the host stops the wrong run or the bar offers a stop of nothing.
test('planStopRun: the run the chat follows of this plan, else the run the list says runs, else none', () => {
  const p = { id: '0123456789ab', state: 'running', run: 2 };
  assert.equal(CT.planStopRun({ id: p.id, run: 3 }, p), 3, 'the run whose answer the chat follows');
  assert.equal(CT.planStopRun({ id: 'ba9876543210', run: 7 }, p), 2, 'never the run of another plan the chat follows');
  assert.equal(CT.planStopRun(null, p), 2);
  assert.equal(CT.planStopRun(null, { ...p, state: 'done' }), null, 'no run of a plan that is not running');
});

// Bug it catches: a plan whose review round runs (plan.json not running) offered no stop, so its seats ran on and spent;
// or none while a planner turn of the plan runs too (Stop review hidden); or a stop of a round that has ended.
test('planStopRound: the running review round of a plan, a turn of it live or not, else none', () => {
  const p = { id: '0123456789ab', state: 'done', run: 2, round: { round: 3, state: 'running' } };
  assert.equal(CT.planStopRound(p), 3);
  assert.equal(CT.planStopRound({ ...p, round: { round: 3, state: 'stopped' } }), null, 'a round that ended');
  assert.equal(CT.planStopRound({ ...p, state: 'running' }), 3, 'a running turn does not hide the round');
  assert.equal(CT.planStopRound({ ...p, round: null }), null, 'no round');
});

test('the run bar must distinguish planner work, chat, mockup and the numbered review round', () => {
  assert.equal(CT.planRunLabel({ kind: 'start' }), 'The planner is working');
  assert.equal(CT.planRunLabel({ kind: 'chat' }), 'The planner answers the chat');
  assert.equal(CT.planRunLabel({ kind: 'mockup' }), 'The mockup is being created');
  assert.equal(CT.planRunLabel({ kind: 'review', run: 3 }), 'Review round 3 is running');
  assert.equal(CT.planRunLabel({}), 'The plan is running');
});

test('elapsed seconds roll over at a minute but output age stays in seconds and never goes negative', () => {
  assert.equal(CT.planRunTime(60999, 1000), '0m 59s');
  assert.equal(CT.planRunTime(61000, 1000), '1m 0s');
  assert.equal(CT.planRunTime(61000, 1000, true), '60 s ago');
  assert.equal(CT.planRunTime(999, 1000, true), '0 s ago');
});

// Bug it catches: a plan whose planner turn and review round both run showed Stop run alone, so the round's seats could
// not be stopped without the turn; or Stop review sent no round, so it stopped a newer round started since.
test('planStops: a stop for the turn that runs and one for the round that runs, each naming its own', () => {
  const p = { id: '0123456789ab', state: 'running', run: 2, round: { round: 3, state: 'running' } };
  assert.deepEqual(JSON.parse(JSON.stringify(CT.planStops(p).map((s) => [s.word, s.id, s.what, s.body]))), [
    ['Stop run', 'plan-stop-0123456789ab', 'run 2', { run: 2 }],
    ['Stop review', 'plan-stop-review-0123456789ab', 'review round 3', { round: 3 }]]);
  assert.equal(CT.planStops({ ...p, run: 1000000000, round: { state: 'running', round: 1000000 } }).length, 0, 'no untargeted stop');
  assert.equal(CT.planStops({ ...p, run: 999999999, round: { state: 'running', round: 999999 } }).length, 2);
  assert.equal(CT.planStops({ ...p, state: 'done', round: { round: 3, state: 'done' } }).length, 0, 'nothing runs');
});

// Plan's Markdown part (parts/plan-md.js, window.PLAN_MD), drawn with an element maker of plain objects. Its inline
// pattern is built from the shared text part's code span pattern; these answers hold no code span, so a pattern that
// never matches stands in for it.
const mdCtx = { window: { DASH_APP: { text: { CODE: /(?!)/, unpad: (c) => c } } } };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-md.js', import.meta.url), 'utf8'), mdCtx);
const mdH = (tag, cls, text) => {
  const kids = text == null ? [] : [String(text)];
  return { tag, cls: cls || null, kids, append: (...xs) => { kids.push(...xs); } };
};
const mdText = (n) => (typeof n === 'string' ? n : n.kids.map(mdText).join(''));
const mdTags = (n) => (typeof n === 'string' ? [] : [n.cls === 'board-from' ? `${n.tag}.board-from` : n.tag, ...n.kids.flatMap(mdTags)]);
const live = (s) => mdCtx.window.PLAN_MD.el(mdH, s, null, true);

// Bug it catches: the live check of an open block read fences at any indent, where the drawing reads them only at an
// indent of 0 to 3: a closer indented 4 spaces ended the block early and showed half of it as code, and a line
// indented 4 spaces that starts with backticks hid the text after it. And the check cut the answer at the open block
// before the length limit was read, so an answer over the limit was drawn as Markdown.
test('PLAN_MD.el live: an open block is read as the drawing reads fences, and the length limit holds', () => {
  const open = live('# Run\n```\npwd\n    ```');
  assert.deepEqual(mdTags(open), ['div', 'h1', 'p.board-from'], 'a closer indented 4 spaces does not close the block');
  assert.equal(mdText(open), 'Runwriting a block');
  const shut = live('# Run\n```\npwd\n    ```\n```\n\n    ```not a fence\nafter');
  assert.deepEqual(mdTags(shut), ['div', 'h1', 'pre', 'code', 'p'], 'an indented line is no opener');
  assert.match(mdText(shut), /after$/);
  const long = live(`# Run\n\`\`\`\n${'x'.repeat(200001)}`);
  assert.deepEqual(mdTags(long), ['div'], 'over the limit the whole answer is plain text');
  assert.match(mdText(long), /^# Run\n```\nx/);
});

const saved = (s) => mdCtx.window.PLAN_MD.el(mdH, s, null, false);
// Bug it catches: the HTML check missed a declaration (<!DOCTYPE ...>), so the line went to the inline parser and its
// asterisks showed as bold, where a line of HTML shows as text.
test('PLAN_MD.el: an HTML declaration line shows as text, its asterisks kept', () => {
  const d = saved('<!DOCTYPE html SYSTEM "**draft**">');
  assert.deepEqual(mdTags(d), ['div', 'p']);
  assert.equal(mdText(d), '<!DOCTYPE html SYSTEM "**draft**">');
});

// Bug it catches: a body row followed by a row of dashes was read as a new header and separator, so the table split in
// two with no body rows.
test('PLAN_MD.el: a table body row of dashes only stays a body row of the same table', () => {
  const t = saved('| Task | Owner |\n| --- | --- |\n| Back up | Ops |\n| - | - |');
  assert.deepEqual(mdTags(t), ['div', 'table', 'thead', 'tr', 'th', 'th', 'tbody', 'tr', 'td', 'td', 'tr', 'td', 'td']);
  assert.equal(mdText(t), 'TaskOwnerBack upOps--');
});

// Bug it catches: a rule indented under a list item ended the outer list, so the rule showed at the top level and the
// next nested item started a top-level list of its own.
test('PLAN_MD.el: a rule inside a list item stays in the item and keeps the nested list under it', () => {
  const kidTags = (n) => n.kids.map((k) => (typeof k === 'string' ? 'text' : k.tag));
  const l = saved('- Back up\n  - - -\n  - Restore');
  assert.deepEqual(kidTags(l), ['ul'], 'one top-level list, no top-level rule');
  assert.deepEqual(kidTags(l.kids[0].kids[0]), ['text', 'hr', 'ul'], 'the rule and the nested list are in the item');
  assert.equal(mdText(l), 'Back upRestore');
  assert.deepEqual(kidTags(saved('- Back up\n- - -\n- Restore')), ['ul', 'hr', 'ul'], 'a rule at the list\'s indent still ends it');
});

for (const rule of ['***', '---']) {
  test(`PLAN_MD.el: a blank line before an indented ${rule} must not split the list`, () => {
    const l = saved(`- Back up\n\n  ${rule}\n  - Restore`);
    assert.equal(l.kids.length, 1);
    const item = l.kids[0].kids[0];
    assert.equal(item.kids[1].tag, 'hr');
    assert.equal(item.kids[2].tag, 'ul');
  });
}

test('PLAN_MD.el: a rule under a nested item must not become another bullet', () => {
  const l = saved('- Back up\n  - Copy\n    - - -\n  - Restore');
  const nested = l.kids[0].kids[0].kids[1];
  assert.equal(nested.kids.length, 2);
  assert.equal(nested.kids[0].kids[1].tag, 'hr');
  assert.equal(mdText(l), 'Back upCopyRestore');
});

// The element maker with a click hook, for the lines of saved blocks (buttons); the texts of the nodes of one tag.
const linkH = (tag, cls, text) => Object.assign(mdH(tag, cls, text), { addEventListener() {} });
const mdAll = (n, tag) => (typeof n === 'string' ? [] : [...(n.tag === tag ? [mdText(n)] : []), ...n.kids.flatMap((k) => mdAll(k, tag))]);
const fenced = (w, body) => `\`\`\`${w}\n${body}\n\`\`\``;
const decJson = (id) => JSON.stringify({ id, title: 'Store', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] });
const talkTo = { kind: 'talk', notSaved: new Set(), decisions: new Map([['D-01', 'Store'], ['D-02', 'Store']]), decision: () => {} };

// Review F1 of issue 3221. Bug it catches: one line that the chat's fence read might read apart from the engine's (an
// HTML line, a fence after a list marker) made every block of the answer show as code, so the blocks the engine saved
// had no button. An HTML block that holds a fence line, or one that runs to an end mark of its own, still shows no
// block as saved, as the engine reads no fence in it.
test('PLAN_MD.el: an HTML line or a fence after a list marker leaves the saved blocks of the answer as their lines', () => {
  // t_plandraft's resumed draft (conveyor/tests/plan.test.sh pl_draft, pl_dec mk 2, then the line <html>a page</html>).
  const issues = JSON.stringify([{ title: 'a' }, { title: 'b' }, { title: 'c' }]);
  const draft = `The plan and its issues.\n${fenced('plan', '# Plan')}\n\n${fenced('issues', issues)}\n${fenced('decision', decJson('mk'))}\n<html>a page</html>`;
  const d = mdCtx.window.PLAN_MD.el(linkH, draft, { kind: 'draft', issues: () => {} });
  assert.deepEqual(mdAll(d, 'button'), ['Issues draft: 3 issues'], 'the saved issues block is its button');
  assert.match(mdText(d), /^The plan and its issues\.Plan draft/, 'the saved plan block is drawn under Plan draft');
  // D-01 the engine saves. D-02 opens after "- " on its line: the engine reads it as a block but saves none, as its
  // marked opener keeps the marker (fenceblocks, jq/plandecision.jq), so it is code and is no count of the notes.
  const item = fenced('decision', decJson('D-02')).replace(/\n/g, '\n  ');
  const talk = mdCtx.window.PLAN_MD.el(linkH, `${fenced('decision', decJson('D-01'))}\n\nAlso:\n- ${item}\n- next`, talkTo);
  assert.deepEqual(mdAll(talk, 'button'), ['Decision D-01: Store'], 'the saved block is its button');
  assert.match(mdAll(talk, 'pre')[0], /^\{"id":"D-02"/, 'the block after a list marker is code');
  for (const s of [`<div>\n${fenced('decision', decJson('D-01'))}`, `<pre>\n\n${fenced('decision', decJson('D-01'))}\n</pre>`]) {
    assert.deepEqual(mdAll(mdCtx.window.PLAN_MD.el(linkH, s, talkTo), 'button'), [], `a fence in an HTML block is no saved block: ${s}`);
  }
});

// The chat's rules (parts/plan-chat.js, window.PLAN_CHAT), with the Markdown part they draw with.
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-chat.js', import.meta.url), 'utf8'), mdCtx);

// Review F2 of issue 3221. Bug it catches: a turn read as a mockup turn from its answer's last line, so a talk answer
// that quotes "[mockup v2 saved]" on its last line had the decisions planfinish() saved from it drawn as code. A mockup
// turn is the one whose saved talk line names its version (planmocksave(), lib/planrun.sh), as planTalk() reads it.
// Review E1 of issue 3221's second follow-up: runs 1 and 2 were saved before the engine wrote mockup, so neither line
// has it. Bug it catches: such a line read by its text alone made run 2's talk answer, which quotes the v2 line of run
// 1's mockup turn, a mockup turn, and its saved D-01 drew as code. Run 1 names v2 first, so it stays a mockup turn.
test('PLAN_CHAT.savedAs: a talk answer that ends with a mockup line is a talk turn; a saved mockup line is a mockup turn', () => {
  const ask = { run: 2, role: 'user', text: 'Decide.' }, said = `${fenced('decision', decJson('D-01'))}\n\nThe lab says:\n\n[mockup v2 saved]`;
  const chat = CT.planTalk([{ run: 1, role: 'user', text: 'Mock it up.' }, { run: 1, role: 'assistant', text: 'Here.\n\n[mockup v2 saved]' },
    ask, { run: 2, role: 'assistant', text: said }, { run: 3, role: 'user', text: 'Mock it up.' },
    { run: 3, role: 'assistant', text: 'Here it is.\n\n[mockup v3 saved]', mockup: 'v3' }], 'p1', 's');
  const SA = (m) => mdCtx.window.PLAN_CHAT.savedAs(chat, m, undefined).kind;
  assert.deepEqual([SA(chat[1]), SA(chat[3]), SA(chat[5])], [null, 'talk', null]);
  const d = mdCtx.window.PLAN_MD.el(linkH, said, { ...talkTo, ...mdCtx.window.PLAN_CHAT.savedAs(chat, chat[3], undefined) });
  assert.deepEqual(mdAll(d, 'button'), ['Decision D-01: Store'], 'the talk turn\'s saved decision is its button');
});
// Review E7 of issue 3222. Bug it catches: a quick command sent at the limit of 50 sent lines dropped the oldest line
// and left the walk's place as it was, so the walk's next line was the shown one again (ArrowUp) or skipped a kept
// line (ArrowDown from the dropped oldest line).
test('PLAN_CHAT.sentLine: a quick command that drops the oldest of 50 lines keeps the walk on the line it shows', () => {
  const C = mdCtx.window.PLAN_CHAT, dr = {};
  for (let i = 1; i <= 50; i += 1) C.sentLine(dr, 'p1', `line ${i}`, true);
  assert.equal(C.walkTo(dr, 'p1', -1, 'draft'), 'line 50');
  assert.equal(C.walkTo(dr, 'p1', -1, 'line 50'), 'line 49');
  C.sentLine(dr, 'p1', '/help', false);
  assert.deepEqual([dr.sent.length, dr.sent[0], dr.sent[49]], [50, 'line 2', '/help'], 'the oldest line is dropped');
  assert.equal(C.walkTo(dr, 'p1', -1, 'line 49'), 'line 48');
  while (C.walkTo(dr, 'p1', -1, '') !== null);  // to the oldest line kept, line 2
  C.sentLine(dr, 'p1', '/stop', false);
  assert.equal(C.walkTo(dr, 'p1', 1, 'line 2'), 'line 3', 'ArrowDown from the dropped line gives the oldest line kept');
  assert.equal(C.walkTo(dr, 'p1', 1, 'line 3'), 'line 4');
});
// Bug it catches: /accept, /decline or /defer read as "Unknown command"; a /decline with no reason, an id that is not
// F<n>, or text after the id of /accept or /defer taken as a whole command (so the page sends a decide for it); or the
// reason cut at its first word, or the id kept in it.
test('PLAN_CHAT.parse: /accept, /decline and /defer give the finding id, the disposition and the reason', () => {
  const P = (line) => JSON.parse(JSON.stringify(mdCtx.window.PLAN_CHAT.parse(line, {}, {})));
  assert.deepEqual(P('/accept F2'), { kind: 'decide', how: 'accept', id: 'F2', reason: '' });
  assert.deepEqual(P('/DEFER f12'), { kind: 'decide', how: 'defer', id: 'F12', reason: '' });
  assert.deepEqual(P('/decline F1  Out of  scope '), { kind: 'decide', how: 'decline', id: 'F1', reason: 'Out of  scope' });
  assert.deepEqual(P('/decline F2'), { kind: 'error', text: 'Declining F2 needs a reason: /decline F2 <reason>.' });
  assert.deepEqual(P('/accept'), { kind: 'error', text: 'Type /accept F<n>, for example /accept F1.' });
  assert.deepEqual(P('/decline D-01 why'), { kind: 'error', text: 'Type /decline F<n> <reason>, for example /decline F1 <reason>.' });
  assert.deepEqual(P('/defer F0'), { kind: 'error', text: 'Type /defer F<n>, for example /defer F1.' });
  assert.deepEqual(P('/accept F2 now'), { kind: 'error', text: 'Type /accept F<n>: /accept takes no text after the id.' });
});
// Reviews E2 and E3 of issue 3221's second follow-up. The engine (pylib/fences.py) saves no block from each answer
// here, so D-01 has no button. Bugs it catches: E3, a tab in the gap after "-" counted one column, so "- \t  Example"
// (five columns, the text one past the marker) put a fence indented six spaces in the item; E2, "2." after a line of
// text, which starts no list there, and a marker four spaces past the item's text, which is that item's text, each
// started an item, and the fence under it showed as a saved block.
test('PLAN_MD.el: a fence under a tab gap, or under a line the engine reads as no item, is no saved block', () => {
  const under = (n) => fenced('decision', decJson('D-01')).replace(/^/gm, ' '.repeat(n));
  const said = {
    'a tab in the gap after "-"': `- \t  Example\n${under(6)}\n<!-- end -->`,
    '"2." after a line of text': `Examples follow:\n2.     Example\n${under(4)}`,
    'a marker four spaces past the item\'s text': `- Outer\n      -     Example\n${under(8)}`,
  };
  for (const [k, s] of Object.entries(said)) assert.deepEqual(mdAll(mdCtx.window.PLAN_MD.el(linkH, s, talkTo), 'button'), [], k);
});
// Review F1 of issue 3221's third follow-up: runs 1 and 2 were saved before the engine wrote mockup. Bug it catches:
// run 1's talk answer, which quotes "[mockup v1 saved]" before any mockup, took v1 by its text, so its saved D-01 drew
// as code, and run 2, the real v1 mockup turn (the plan's mockupRun), read as talk and its copy of D-01 got a button.
test('PLAN_CHAT.savedAs: a talk answer that quotes a mockup line before that mockup is a talk turn', () => {
  const quote = `${fenced('decision', decJson('D-01'))}\n\nNext:\n\n[mockup v1 saved]`;
  const chat = CT.planTalk([{ run: 1, role: 'user', text: 'Decide.' }, { run: 1, role: 'assistant', text: quote },
    { run: 2, role: 'user', text: 'Mock it up.' }, { run: 2, role: 'assistant', text: `Here.\n\n${fenced('decision', decJson('D-01'))}\n\n[mockup v1 saved]` },
    { run: 3, role: 'user', text: 'Thanks.' }, { run: 3, role: 'assistant', text: 'Fine.', mockup: null }], 'p1', 's');
  const SA = (m) => mdCtx.window.PLAN_CHAT.savedAs(chat, m, undefined, 2);
  assert.deepEqual([SA(chat[1]).kind, SA(chat[3]).kind, SA(chat[5]).kind], ['talk', null, 'talk']);
  assert.deepEqual(mdAll(mdCtx.window.PLAN_MD.el(linkH, quote, { ...talkTo, ...SA(chat[1]) }), 'button'), ['Decision D-01: Store']);
});
// Reviews F2 and F3 of issue 3221's third follow-up. The engine (pylib/fences.py, its loose read) saves D-01 in the
// list item and D-02 at the margin. Bugs it catches: F2, the chat read "2. Example" as paragraph text after a "==="
// underline, and under "- ## Intro", where para() ends the paragraph, so D-01 had no button; F3, the one-line comment
// "<!-- end -->" cut the saved blocks of the answer from it, so D-02 drew as code.
test('PLAN_MD.el: a numbered item after an underline or a heading item keeps its saved block, and one after a closed comment too', () => {
  const under = (id) => fenced('decision', decJson(id)).replace(/^/gm, '      ');
  const said = {
    'an "===" underline': `Intro\n===\n2. Example\n${under('D-01')}\n<!-- end -->`,
    'a heading after "- "': `- ## Intro\n  2. Example\n${under('D-01')}\n<!-- end -->`,
  };
  for (const [k, s] of Object.entries(said)) {
    assert.deepEqual(mdAll(mdCtx.window.PLAN_MD.el(linkH, `${s}\n${fenced('decision', decJson('D-02'))}`, talkTo), 'button'),
      ['Decision D-01: Store', 'Decision D-02: Store'], k);
  }
});

// Issue 3222. Bug it catches: the saved talk read dropped the time of each line and the usd that planfinish() writes on
// the planner's line (lib/planrun.sh), so the chat could show neither; or a line that is not the planner's, or a usd
// that is not a number, showed a cost.
test('planTalk: a line keeps its time, and a planner line its usd; a line with no usd has none', () => {
  const t = '2026-12-08T05:00:30Z', got = plain(CT.planTalk([{ run: 1, role: 'user', text: 'Q', time: t, usd: 9 },
    { run: 1, role: 'assistant', text: 'A', time: t, usd: 0.08 }, { run: 2, role: 'assistant', text: 'B', usd: 'x' }], 'p1', 's'));
  assert.deepEqual(got.map((m) => [m.time, m.usd]), [[t, undefined], [t, 0.08], [undefined, undefined]]);
});

// Issue 3222. Bug it catches: the chat's input history kept more than 50 lines, or a step past either end gave a line
// (or the draft) that is not there.
test('PLAN_CHAT.remember keeps the last 50 lines sent; recall steps inside them and to the draft after them', () => {
  const PC = mdCtx.window.PLAN_CHAT;
  let sent = [];
  for (let i = 1; i <= 52; i++) sent = PC.remember(sent, ` line ${i} `);
  assert.equal(sent.length, 50);
  assert.deepEqual([sent[0], sent[49]], ['line 3', 'line 52']);
  assert.deepEqual(plain(PC.remember(['a'], '   ')), ['a'], 'a blank line is not kept');
  assert.equal(PC.recall(['a', 'b'], null, -1), 1, 'ArrowUp from the draft gives the newest');
  assert.equal(PC.recall(['a', 'b'], 0, -1), null, 'no line before the oldest');
  assert.equal(PC.recall(['a', 'b'], 1, 1), 2, 'ArrowDown from the newest gives the draft');
  assert.equal(PC.recall(['a', 'b'], null, 1), null, 'no line after the draft');
  assert.equal(PC.recall([], null, -1), null, 'no history');
});

// The Mockup lab's merge after a refused save, for the cases below. They are here because the Mockup lab's save cases
// file is locked for this card; the lab's keepPins() PUTs through the window's fetch, answered at once, and its
// one-second wait is a timer called by hand.
const mkWin = { addEventListener() {} };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-mockup.js', import.meta.url), 'utf8'), { window: mkWin });
const MK = mkWin.PLAN_MOCKUP, mkApi = { plan: { id: 'p1' }, repo: 'r', paint() {} };
const mkPin = (num) => ({ id: `pin-${num}`, num, digest: 'a'.repeat(64), viewport: 'desktop', theme: 'dark', kind: 'pin', x: 10, y: 10,
  w: 0, h: 0, note: `Note ${num}`, anchor: '', control: '', status: 'open', replies: [] });
// keepPins()'s PUT of lab st, answered ok or refused: the pins it sent.
const mkPut = async (st, ok) => {
  const timers = [], sent = [];
  Object.assign(mkWin, { setTimeout: (fn) => timers.push(fn), fetch: (url, o) => { sent.push(JSON.parse(o.body).pins);
    return Promise.resolve({ ok, status: ok ? 200 : 400, text: () => Promise.resolve('over 200 pins') }); } });
  MK.keepPins(st, mkApi);
  timers.splice(0).forEach((fn) => fn());
  await new Promise((done) => setImmediate(done));
  delete mkWin.setTimeout; delete mkWin.fetch;
  return sent[0];
};
// Tab A's lab of host list host, after the change made by edit and the host's refusal of it, then tab B's list theirs
// read by tab A, and a change of tab A that the host takes (pin 201 deleted): the pin 1 that PUT sent, and tab A's
// copy of pin 1 under the next free number (202) when tab B changed pin 1 too.
const mkRound = async (host, edit, theirs) => {
  const dr = {}, st = MK.stateOf(dr, { id: 'p1', pins: host });
  st.pins = st.pins.concat(mkPin(200), mkPin(201));
  edit(st.pins[0]);
  await mkPut(st, false);                                       // the host refuses the 201 pins
  MK.stateOf(dr, MK.listRead([{ id: 'p1', pins: theirs }], MK.mark())[0]);  // tab B's save; tab A reads it
  st.pins = st.pins.filter((p) => p.num !== 201);
  const sent = await mkPut(st, true), copy = sent.find((p) => p.id === 'pin-202');
  assert.equal(sent.length, copy ? 201 : 200);
  return [sent.find((p) => p.id === 'pin-1'), copy];
};
const mkHost = () => Array.from({ length: 199 }, (_, i) => mkPin(i + 1));

// Review E1 of the Mockup lab's refused-save follow-up. Bug it catches: after the host refused tab A's pins, tab A's
// edit of pin 1 replaced the whole of tab B's pin 1 in the merge, so tab A's next PUT dropped the reply tab B saved.
test('mockup lab: after a refused save, an edit of a pin keeps the reply another tab saved to it', async () => {
  const host = mkHost();
  const [one, copy] = await mkRound(host, (p) => { p.note = 'Edited in tab A'; }, host.map((p, i) => (i === 0 ? { ...p, replies: ['Tab B reply'] } : p)));
  assert.deepEqual([one.note, one.replies], ['Note 1', ['Tab B reply']], 'the PUT keeps tab B\'s pin 1 as tab B saved it');
  assert.deepEqual([copy.note, copy.replies], ['Edited in tab A', []], 'and tab A\'s edit as a pin of its own');
});

// Review E2 of the same follow-up. Bug it catches: the merge put the reply tab A's Undo removed (in the save the host
// refused) back in tab A's pin when tab B edited the same pin's note.
test('mockup lab: after a refused save, a reply Undo removed does not come back in tab A\'s pin', async () => {
  const host = mkHost().map((p, i) => (i === 0 ? { ...p, replies: ['Saved reply'] } : p));
  const [one, copy] = await mkRound(host, (p) => { p.replies = []; }, host.map((p, i) => (i === 0 ? { ...p, note: 'Edited in tab B' } : p)));
  assert.deepEqual([one.note, one.replies], ['Edited in tab B', ['Saved reply']], 'the PUT keeps tab B\'s pin 1 as tab B saved it');
  assert.deepEqual([copy.note, copy.replies], ['Note 1', []], 'tab A\'s pin has no reply back');
});

// Review E3 of the same follow-up. Bug it catches: tab B deleted pin 1 and saved a new pin 1 at another spot; the
// merge put tab A's edited note of the old pin 1 on tab B's new pin 1.
test('mockup lab: after a refused save, an edit of a pin another tab deleted does not land on its new pin of that number', async () => {
  const host = mkHost();
  const [one, copy] = await mkRound(host, (p) => { p.note = 'Edited in tab A'; },
    host.map((p, i) => (i === 0 ? { ...p, note: 'New pin of tab B', x: 60, y: 70 } : p)));
  assert.deepEqual([one.note, one.x], ['New pin of tab B', 60], 'the PUT keeps tab B\'s new pin 1 whole');
  assert.deepEqual([copy.note, copy.x], ['Edited in tab A', 10], 'and tab A\'s edited old pin as a pin of its own');
});

// Review E4 of the same follow-up. Bug it catches: with replies Yes, Why?, Yes and tab A's Undo of the last Yes, the
// merge took away the first Yes, so tab A's pin had Why?, Yes.
test('mockup lab: after a refused save, an Undo of a repeated reply keeps the replies in their order', async () => {
  const host = mkHost().map((p, i) => (i === 0 ? { ...p, replies: ['Yes', 'Why?', 'Yes'] } : p));
  const [, copy] = await mkRound(host, (p) => { p.replies.pop(); }, host.map((p, i) => (i === 0 ? { ...p, note: 'Edited in tab B' } : p)));
  assert.deepEqual(copy.replies, ['Yes', 'Why?']);
});

// Review E5 of the same follow-up. Bug it catches: tab A's delete of pin 1 was refused; tab B deleted pin 1, saved, then
// put it back with Undo. Tab A passed over the empty list (its own refused list), so the merge still held pin 1 as
// in the base and as deleted in tab A, and tab A's next PUT erased the pin tab B put back.
test('mockup lab: after a refused delete, a pin another tab deleted and put back stays on the host', async () => {
  const dr = {}, st = MK.stateOf(dr, { id: 'p1', pins: [mkPin(1)] });
  st.pins = [];                                                    // tab A deletes pin 1, offline
  await mkPut(st, false);
  MK.stateOf(dr, MK.listRead([{ id: 'p1', pins: [] }], MK.mark())[0]);         // tab B deletes pin 1; tab A reads it
  MK.stateOf(dr, MK.listRead([{ id: 'p1', pins: [mkPin(1)] }], MK.mark())[0]);  // tab B's Undo; tab A reads it
  st.pins = st.pins.concat(mkPin(2));                              // tab A adds a pin; the host takes it
  assert.deepEqual((await mkPut(st, true)).map((p) => p.id), ['pin-1', 'pin-2']);
});

// Tab A makes change edit(st, api) (by default it marks pin 2 of pins 1 and 2 addressed); the host stores that PUT,
// but its answer waits. tabB(list) is tab B's save, which tab A's poll reads while the PUT is in flight; tab A clicks
// Undo, takes step then(st), and the PUT answers. Returns the lists the host took after the first PUT, each pin as
// [num, status, replies].
const mkMarkTwo = (st, api) => MK.change(st, api, 'Marked addressed pin #2.', () => { st.pins[1].status = 'addressed'; });
async function mkUndoInFlight(tabB, then = () => {}, edit = mkMarkTwo) {
  const dr = {}, mkRead = (list) => MK.listRead([{ id: 'p1', pins: list }], MK.mark())[0];
  const st = MK.stateOf(dr, mkRead([mkPin(1), mkPin(2)])), host = { list: [mkPin(1), mkPin(2)], timers: [], took: [] };
  let answer;
  const api = { ...mkApi, read: () => Promise.resolve({ list: [mkRead(host.list)] }) };
  const fire = async () => { host.timers.splice(0).forEach((fn) => fn()); await new Promise((done) => setImmediate(done)); };
  Object.assign(mkWin, { setTimeout: (fn) => host.timers.push(fn), fetch: (url, o) => {
    const b = JSON.parse(o.body);
    if (JSON.stringify(b.base) !== JSON.stringify(host.list)) return Promise.resolve({ ok: false, status: 409, text: () => Promise.resolve('changed') });
    host.list = b.pins;
    if (answer === undefined) return new Promise((done) => { answer = () => done({ ok: true, status: 200 }); });
    host.took.push(b.pins);
    return Promise.resolve({ ok: true, status: 200 });
  } });
  try {
    edit(st, api);
    await fire();                                   // the PUT is sent and stored; no answer yet
    host.list = tabB(host.list);
    MK.stateOf(dr, mkRead(host.list));              // tab A's poll sees tab B's save
    MK.undo(st, api);
    then(st, api);
    await fire();
    answer();
    await new Promise((done) => setImmediate(done));
    await fire();
    return host.took.map((l) => l.map((p) => [p.num, p.status, p.replies.length]));
  } finally { delete mkWin.setTimeout; delete mkWin.fetch; }
}

// Bug it catches: a change after that Undo copied the pins for its own Undo, and undoing it put back a copy of the
// open pin 2 that the merge took as a change of tab A, so the host stored the pin tab B deleted again.
test('mockup lab: a second Undo after Undo before the PUT answers does not put back a pin another tab deleted', async () => {
  const took = await mkUndoInFlight((list) => list.filter((p) => p.num !== 2), (st, api) => {
    MK.change(st, api, 'Marked addressed pin #1.', () => { st.pins[0].status = 'addressed'; });
    MK.undo(st, api);                               // before that change is sent
  });
  assert.deepEqual(took, [[[1, 'open', 0]]]);
});

// Bug it catches: a reply to pin 2 after that Undo was taken as the old pin Undo put back, so the merge with tab B's
// reply to pin 2 dropped tab A's reply in place of keeping it as a pin of its own.
test('mockup lab: a reply after Undo before the PUT answers is kept beside another tab\'s reply', async () => {
  const took = await mkUndoInFlight((list) => list.map((p) => (p.num === 2 ? { ...p, replies: ['Done?'] } : p)),
    (st, api) => MK.change(st, api, 'Replied to pin #2.', () => { st.pins[1].replies.push('Not yet'); }));
  assert.deepEqual(took, [[[1, 'open', 0], [2, 'addressed', 1], [3, 'open', 1]]]);
});

// Bug it catches: tab A marks pin 2 addressed and then replies to it, and the host refuses the PUT of both (tab B
// replied to pin 2 first). Undo of the reply alone was taken as an old pin put back, and the merge with tab B's reply
// dropped tab A's Mark addressed, which was never undone and never reached the host.
test('mockup lab: Undo after a refused PUT keeps the earlier change of the same pin', async () => {
  const dr = {}, read = (list) => MK.listRead([{ id: 'p1', pins: list }], MK.mark())[0];
  const st = MK.stateOf(dr, read([mkPin(1), mkPin(2)]));
  MK.change(st, mkApi, 'Marked addressed pin #2.', () => { st.pins[1].status = 'addressed'; });
  MK.change(st, mkApi, 'Replied to pin #2.', () => { st.pins[1].replies.push('Not yet'); });
  await mkPut(st, false);                                       // the host refuses both changes
  MK.undo(st, mkApi);                                           // Undo of the reply, before tab A's next poll
  MK.stateOf(dr, read([mkPin(1), { ...mkPin(2), replies: ['Done?'] }]));  // the poll reads tab B's reply
  assert.deepEqual(Array.from(st.pins, (p) => [p.num, p.status, p.replies.length]), [[1, 'open', 0], [2, 'open', 1], [3, 'addressed', 0]]);
});

// Bug it catches: tab A replied to pin 2 and marked it addressed before one PUT sent both; Undo of the mark put back an
// open pin 2 with the reply, a copy the host never had, and the merge kept it as a change of tab A, so the host stored
// the pin tab B deleted again.
test('mockup lab: Undo of the second of two changes in one PUT does not put back a pin another tab deleted', async () => {
  const took = await mkUndoInFlight((list) => list.filter((p) => p.num !== 2), undefined, (st, api) => {
    MK.change(st, api, 'Replied to pin #2.', () => { st.pins[1].replies.push('Not yet'); });
    mkMarkTwo(st, api);                             // before the timer sends the reply
  });
  assert.deepEqual(took, [[[1, 'open', 0]]]);
});

// Bug it catches: tab A reopened pin 2 after the host took its Mark addressed, and tab B replied to pin 2 first; the
// merge took the reopened pin as the open copy the host once had and dropped it, in place of keeping it under the next
// free number.
test('mockup lab: a Reopen the host refused is kept beside another tab\'s reply', async () => {
  const dr = {}, read = (list) => MK.listRead([{ id: 'p1', pins: list }], MK.mark())[0];
  const st = MK.stateOf(dr, read([mkPin(1), mkPin(2)]));
  mkMarkTwo(st, mkApi);
  await mkPut(st, true);                                        // the host takes the Mark addressed
  MK.change(st, mkApi, 'Reopened pin #2.', () => { st.pins[1].status = 'open'; });
  await mkPut(st, false);                                       // the host refuses it: tab B replied first
  MK.stateOf(dr, read([mkPin(1), { ...mkPin(2), status: 'addressed', replies: ['Done?'] }]));  // the poll reads that reply
  assert.deepEqual(Array.from(st.pins, (p) => [p.num, p.status, p.replies.length]), [[1, 'open', 0], [2, 'addressed', 1], [3, 'open', 0]]);
});
