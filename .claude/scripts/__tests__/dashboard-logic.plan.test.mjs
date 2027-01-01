// SPDX-License-Identifier: Apache-2.0
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { JSDOM } from 'jsdom';
import { trackerWords } from './dashboard-logic.tracker.mjs';

const src = readFileSync(new URL('../../dashboard/parts/ct-shell-rules.js', import.meta.url), 'utf8');
const DASH_TRACKER = trackerWords([{ repo: 'sample', trackerType: 'github' }, { repo: 'jr', trackerType: 'jira' }, { repo: 'lc', trackerType: 'local' }]);
const ctx = { window: { DASH_BENCH_PAGES: [], DASH_TRACKER } };  // the Benchmarks views come from panels/index.js, loaded before it
vm.runInNewContext(src, ctx);
const CT = ctx.window.CT_SHELL;
// Stage 4's rules (parts/plan-review.js, window.PLAN_REVIEW), loaded with the shell's rules they call (CT_SHELL): they
// reach no page until el() draws.
const rvCtx = { window: { CT_SHELL: CT, DASH_TRACKER } };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-review.js', import.meta.url), 'utf8'), rvCtx);
// Stage 2's rules (parts/plan-decisions.js, window.PLAN_DEC), whose decisionsOf names the Board passes to linksOf.
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-decisions.js', import.meta.url), 'utf8'), rvCtx);
const RV = rvCtx.window.PLAN_REVIEW;
// Its results copied into this realm: an object of the vm's realm has another Object.prototype, so deepEqual refuses it.
const plain = (x) => JSON.parse(JSON.stringify(x));
test('a live run cancels conflicting confirmations even at the same revision', () => {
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

test('Duplicate leaves room for the suffix without splitting a Unicode character', () => {
  const prefix = 'x'.repeat(72) + '🐈';
  assert.equal(CT.planCopyName(prefix + 'tail'), prefix + ' (Copy)');
});

test('issue search finds a later label even when the title misses and other issues have no labels', () => {
  const issue = { number: 7, title: 'Slow scan', labels: [{ name: 'bug' }, { name: 'Board' }] };
  assert.deepEqual(plain(CT.planRecords([{ number: 8, title: 'Slow scan' }, issue], 'board')), [issue]);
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

test('a stale batch cannot promote filing and a blocked draft always has a reason', () => {
  const p = { id: '0123456789ab', saved: { decision: true, filed: false, review: false, mockup: false },
    batch: [{}], batchFresh: false };
  const draft = RV.draftAction(p, false, 1, null);
  assert.equal(draft.primary, true);
  assert.equal(draft.why, '');
  assert.ok(RV.draftAction(p, true, 1, null).why);
  assert.ok(RV.draftAction({ ...p, saved: {} }, false, 1, null).why);
});

test('draft and review require saved picks, but talk alone leaves review available', () => {
  const p = { id: '0123456789ab', saved: { decision: true, filed: false, review: false, mockup: false }, batchFresh: true };
  assert.equal(RV.reviewWhy({ ...p, planRev: 9 }), '');
  assert.ok(RV.reviewWhy({ ...p, batchFresh: false }));
  assert.ok(RV.draftWhy({ ...p, saved: { ...p.saved, decision: false } }));
  assert.ok(RV.draftWhy({ ...p, state: 'running' }));
  assert.ok(RV.draftWhy({ ...p, round: { state: 'running' } }));
  assert.ok(RV.draftWhy({ ...p, filing: {} }));
});

// Bug it catches (#3902): draftWhy() stayed clear for a non-draft unanswered turn, allowing a guaranteed-refused /draft,
// while blocking a failed draft turn that Draft Plan & Issues should resume instead.
test('draftWhy blocks non-draft unanswered turns and keeps failed draft turns enabled', () => {
  const p = { id: '0123456789ab', saved: { decision: true, filed: false, review: false, mockup: false }, batchFresh: false };
  assert.equal(RV.draftWhy({ ...p, run: 2, draftRun: 1, state: 'failed' }), 'Retry the unanswered turn first.');
  assert.equal(RV.draftWhy({ ...p, run: 2, state: 'stopped' }), 'Retry the unanswered turn first.');
  assert.equal(RV.draftWhy({ ...p, run: 2, draftRun: 2, state: 'failed' }), '');
  // A chat that failed to launch must not make Re-draft resume the completed draft.
  assert.equal(RV.draftWhy({ ...p, run: 2, draftRun: 2, state: 'done', unanswered: true }), 'Retry the unanswered turn first.');
});

// Bug it catches (#3902): resumeArm() dropped dr.reseat[plan.id] or let an incomplete reseat arm POST /resume.
test('PLAN_ACTIONS.resumeArm validates dr.reseat and attaches seat and retryRun', () => {
  const { resumeArm } = ctx.window.PLAN_ACTIONS;
  const role = { clis: { claude: { models: ['claude-opus-5-5'], efforts: ['low', 'medium', 'high'] } } };
  const plan = { id: '0123456789ab', planRev: 3, state: 'failed', run: 2, cli: 'claude', model: 'claude-opus-5-5', effort: 'high' };
  const bad = resumeArm(plan, { reseat: { [plan.id]: { cli: 'claude', model: '', effort: 'high' } } }, role, 'Retry');
  assert.match(bad.error, /Pick the Planner's CLI and model before you retry/);
  const reseat = { cli: 'claude', model: 'claude-opus-5-5', effort: 'medium' };
  const ok = resumeArm(plan, { reseat: { [plan.id]: reseat } }, role, 'Retry');
  assert.deepEqual(plain(ok.body), { rev: 3, seat: reseat });
  assert.deepEqual(plain(ok.more.reseat), reseat);
  assert.equal(ok.act, 'resume');
});

// Bug it catches (#3603): Review with Another Model stayed enabled before a draft existed or while a run was active,
// or blocked access to an existing review round when the draft became stale or another run started.
test('reviewDrawerWhy blocks opening before a fresh draft or during a run unless a prior review round exists', () => {
  const p = { id: '0123456789ab', saved: { decision: true, filed: false, review: false, mockup: false }, batchFresh: true };
  const round = { round: 1, state: 'done', key: { planRev: 3 }, seats: [], findings: [] };
  assert.equal(RV.reviewDrawerWhy(p), '');
  assert.match(RV.reviewDrawerWhy({ ...p, batch: null, batchFresh: false }), /Save a current draft/);
  assert.match(RV.reviewDrawerWhy({ ...p, state: 'running' }), /Wait for the run to finish/);
  assert.equal(RV.reviewDrawerWhy({ ...p, batch: null, batchFresh: false, round }), '');
  assert.equal(RV.reviewDrawerWhy({ ...p, state: 'running', round }), '');
});

// Bug it catches (issue 3218): the Board compared the round's planRev, which a turn of talk alone raises, so it showed
// a review stale that `plan list`'s saved.review and the filing gate still count; or it missed a real change.
test('plan review: read the host cap and use saved.review to detect stale rounds', () => {
  assert.equal(RV.capOf({ seatsMax: 2 }), 2);
  [{}, { seatsMax: 0 }, { seatsMax: '6' }, { seatsMax: 2.5 }, null].forEach((p) => assert.equal(RV.capOf(p), 0, `no cap read from ${JSON.stringify(p)}`));
  const round = (rev) => ({ round: 1, state: 'done', key: { planRev: rev }, seats: [], findings: [] });
  const r = RV.roundOf({ planRev: 4, round: round(3) }).round;
  assert.equal(RV.staleOf(r, false, { review: true }), '', 'a round of an older planRev that saved.review counts is current');
  assert.equal(RV.staleOf(r, false, { review: false }), 'the decisions or mockups changed after review round 1');
  assert.equal(RV.staleOf(r, false, null), 'the decisions or mockups changed after review round 1', 'no saved record: not counted');
  assert.equal(RV.staleOf({ ...r, state: 'running' }, false, { review: false }), '', 'a round still running is not stale');
  assert.match(RV.roundOf({ round: { ...round(1), key: {} } }).bad, /no planRev in its key/, 'a round with no planRev is not read');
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

// Bug it catches (#3949): accepting one finding locked out remaining open findings on the round, rejected legacy
// accept-stale rounds lacking staleBy, or unlocked rounds stale by a change or unknown staleBy.
test('plan review: staleByAccept, canDecide, decideBatchOf and selectionOf follow engine accept-stale rules', () => {
  const tail = 'the finding F1 was accepted: the plan must change and be reviewed again';
  const base = { round: 2, state: 'done', key: { planRev: 3 }, seats: [], findings: [
    { id: 'F1', seat: 1, severity: 'P1', title: 'One', disposition: { state: 'accept' }, decided: 1 },
    { id: 'F2', seat: 1, severity: 'P2', title: 'Two', disposition: null, decided: 0 },
    { id: 'F3', seat: 1, severity: 'P3', title: 'Three', disposition: null, decided: 2 },
  ] };
  const acc = RV.roundOf({ round: { ...base, stale: true, staleBy: 'accept', staleWhy: tail } }).round;
  const legacy = RV.roundOf({ round: { ...base, stale: true, staleWhy: tail } }).round;
  const changed = RV.roundOf({ round: { ...base, stale: true, staleBy: 'change', staleWhy: tail } }).round;
  const unknown = RV.roundOf({ round: { ...base, stale: true, staleBy: 'other', staleWhy: tail } }).round;
  const running = RV.roundOf({ round: { ...base, state: 'running', stale: false } }).round;
  const stopped = RV.roundOf({ round: { ...base, state: 'stopped', stale: false } }).round;
  const failed = RV.roundOf({ round: { ...base, state: 'failed', stale: false } }).round;
  assert.equal(acc.staleBy, 'accept');
  assert.equal(legacy.staleBy, null);
  assert.equal(changed.staleBy, 'change');
  assert.equal(RV.staleByAccept(acc), true);
  assert.equal(RV.staleByAccept(legacy), true);
  assert.equal(RV.staleByAccept(changed), false);
  assert.equal(RV.staleByAccept(unknown), false);
  assert.equal(RV.canDecide(acc, false, { review: false }), true, 'accept-stale allows deciding even with saved.review false');
  assert.equal(RV.canDecide(legacy, false, { review: false }), true, 'legacy accept-stale allows deciding');
  assert.equal(RV.canDecide(acc, true, { review: false }), false, 'unsent decision edit blocks deciding');
  assert.equal(RV.canDecide(changed, false, { review: true }), false);
  assert.equal(RV.canDecide(unknown, false, { review: true }), false);
  assert.equal(RV.canDecide(running, false, { review: true }), false);
  assert.equal(RV.canDecide(stopped, false, { review: true }), false);
  assert.equal(RV.canDecide(failed, false, { review: true }), false);
  assert.equal(RV.canDecide(RV.roundOf({ round: { ...base, stale: false } }).round, false, { review: false }), false);
  assert.deepEqual(plain(RV.decideOf(acc, acc.findings[1], 'accept')), { body: { finding: 'F2', how: 'accept', round: 2, decided: 0 } });
  assert.match(RV.decideOf(changed, changed.findings[1], 'accept').cannot, /stale/);
  assert.match(RV.decideOf(running, running.findings[1], 'accept').cannot, /not done/);
  const open = acc.findings.slice(1);
  assert.deepEqual(plain(RV.decideBatchOf(acc, open, 'accept')),
    { body: { findings: [{ finding: 'F2', decided: 0 }, { finding: 'F3', decided: 2 }], how: 'accept', round: 2 } });
  assert.match(RV.decideBatchOf(acc, [], 'accept').cannot, /at least one/);
  assert.match(RV.decideBatchOf(acc, [acc.findings[0]], 'accept').cannot, /accepted already/);
  assert.match(RV.decideBatchOf(acc, Array.from({ length: 201 }, (_, i) => ({ id: `F${i + 1}`, disposition: null, decided: 0 })), 'accept').cannot, /at most 200/);
  assert.match(RV.decideBatchOf(acc, open, 'decline').cannot, /Enter a reason/);
  assert.deepEqual(plain(RV.selectionOf({ 'p:2': new Set(['F1', 'F2']) }, 'p', acc)),
    { openIds: ['F2', 'F3'], ids: ['F2'], count: 1, all: false, partial: true });
});

test('the default reviewer avoids the planner family even when another CLI offers that family first', () => {
  const role = { clis: { claude: { models: ['claude-opus'], efforts: ['high'] },
    opencode: { models: ['vendor/claude', 'vendor/gpt-6'], efforts: ['medium'] } } };
  const seat = RV.reviewerOf(role, { cli: 'claude', model: 'claude-opus' });
  assert.deepEqual(plain(CT.planSeatSent(seat, role, 'Reviewer', 'review').seat),
    { cli: 'opencode', model: 'opencode:vendor/gpt-6', effort: 'medium' });
});

// Bug it catches: a family chip classified an unknown model as the planner's family.
test('planFamily marks unknown models', () => {
  const claude = { cli: 'claude', model: 'claude-opus-5-5' };
  assert.equal(CT.planFamily(claude, { cli: 'claude', model: 'claude-sonnet-5-5' }).text, 'Same family');
  assert.equal(CT.planFamily(claude, { cli: 'codex', model: 'gpt-6.1-sol' }).text, 'Other family');
  assert.equal(CT.planFamily(claude, { cli: 'opencode', model: 'acme/anthropic-claude-4' }).text, 'Same family', 'an OpenCode model by its name');
  assert.equal(CT.planFamily(claude, { cli: 'opencode', model: 'acme/coder-9' }).text, 'Unknown family');
  assert.equal(CT.planFamily(claude, null).text, 'Unknown family', 'a row with no seat yet');
});

test('a batch quote shared by two tasks highlights neither, while unique quotes link both tasks', () => {
  const issues = [1, 2].map((at) => ({ at, pos: '@' + at, title: 'Task ' + at, body: 'Shared' }));
  const tasks = (...anchors) => plain(RV.tasksOf({ quotes: anchors.map((anchor) => ({ artifact: 'decision/batch', anchor })) }, issues));
  assert.deepEqual(tasks('Shared'), []);
  assert.deepEqual(tasks('Task 1', 'Task 2'), ['task-1', 'task-2']);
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
  assert.deepEqual(plain(RV.linksOf(f, ids, decs.names).decisions), ['D-01']);
  // (3) With no name map, linksOf took each name as an id and linked decision/d1 to d1: it now refuses the call.
  assert.throws(() => RV.linksOf(f, ids), /names must be decisionsOf's name map/);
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
  assert.deepEqual(plain(RV.linksOf(f, ['D-01', 'D-02'], RV.liveNames(names, r, 4)).decisions), [], 'an older round links no name');
  assert.deepEqual(plain(RV.linksOf(f, ['D-01', 'D-02'], RV.liveNames(names, r, 3)).decisions), ['D-02'], 'the round of planRev now does');
});

test('planRecords keeps the full issue body for preview even when only the title matches', () => {
  const body = 'Scan only new commits.\n\nKeep the cache.';
  assert.equal(CT.planRecords([{ number: 7, title: 'Slow scan', body }], 'slow')[0].body, body);
});

// Review follow-ups of 3217, F5. Bug it catches: a decision of the valid id `constructor` read the inherited function
// of the draft's changes ({}), so choices() called .trim() on a function; the choice is the plan record's chosen.
test('PLAN_DEC: a decision of id constructor is decided only by the chosen the plan saved', () => {
  const D = rvCtx.window.PLAN_DEC, st = D.stateOf({}, 'p1');
  const d = { id: 'constructor', title: 'Store', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] };
  assert.equal(D.choices(st, [d]), '');
  assert.equal(D.choices(st, [{ ...d, chosen: 'B' }]), 'constructor (Store): Option B');
});

test('More options must keep the decision readable and allow picking H under its saved name', () => {
  const D = rvCtx.window.PLAN_DEC, options = Array.from('ABCDEFGH', (id) => ({ id, name: id }));
  const p = { planRev: 3, decisions: [{ id: 'layout', title: 'Layout', options }], decisionNames: ['d1'] };
  assert.deepEqual(plain(D.pickOf(p, 'layout', 'H')), { body: { decision: 'd1', option: 'H', rev: 3 } });
  for (const bad of [{ visualHtml: 1 }, { worksWellWhen: 'fast' }, { watchOutFor: ['slow', null] }]) {
    options[7] = { id: 'H', name: 'H', ...bad };
    assert.equal(D.decisionsOf(p).bad, 1, JSON.stringify(bad));
  }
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

test('Next Decision includes saved questions and stops at the Plan instead of wrapping', () => {
  const D = rvCtx.window.PLAN_DEC, list = [{ id: 'a' }, { id: 'b', chosen: 'A' }, { id: 'c', chosen: 'B' }];
  assert.equal(D.nextOf(list, list[0]), list[1]);
  assert.equal(D.nextOf(list, list[1]), list[2]);
  assert.equal(D.nextOf(list, list[2]), undefined);
});

// Stage 5's rules (parts/plan-file.js, window.PLAN_FILE) with parts/plan-md.js for unfencedLines (matching DASH_PARTS):
// they reach no page until el() draws. controlRows reads a mockup's labels with the browser's HTML parser, here jsdom's.
const pfCtx = { window: { CT_SHELL: CT, DASH_TRACKER, DOMParser: new JSDOM('').window.DOMParser } };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-md.js', import.meta.url), 'utf8'), pfCtx);
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-file.js', import.meta.url), 'utf8'), pfCtx);
const PF = pfCtx.window.PLAN_FILE;
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-file-edit.js', import.meta.url), 'utf8'), pfCtx);

test('unmatched bullets offer note or removal and issue choices keep paths out of titles', () => {
  const { pointView } = pfCtx.window.PLAN_FILE_EDIT;
  const list = [{ at: 1, title: '**Read** `check` /tmp/input' }];
  assert.deepEqual(plain(pointView({ kind: 'notFiled' }, list).choices), [['remove', 'Remove the bullet'], ['note', 'Keep it as a note']]);
  assert.deepEqual(plain(pointView({ kind: 'planItem' }, list).choices[0]), [1, 'Add to 1 · Read']);
});

test('repair includes each named source issue once and keeps its batch number', () => {
  const { repairRequest } = pfCtx.window.PLAN_FILE_EDIT;
  const source = { issues: [{ title: 'Skip' }, { title: 'Fix', body: 'Raw' }] };
  const draftPoints = [{ issue: 2 }, { issue: null }, { issue: 2 }];
  assert.deepEqual(plain(repairRequest(draftPoints, source)), { draftPoints, issues: [{ at: 2, title: 'Fix', body: 'Raw' }] });
  assert.equal(repairRequest([{ issue: null }], source), null);
  // Invalid item numbers alone used to start a paid turn that could never clear them.
  assert.equal(repairRequest([{ kind: 'planItems', issue: 2 }], source), null);
});

test('draft fixes preserve issue titles and match batch positions even for path-only titles', () => {
  const { pointView } = pfCtx.window.PLAN_FILE_EDIT;
  const list = [{ at: 1, pos: '@1', title: 'Add read/write mode' }, { at: 2, pos: '@2', title: 'Hide `Retry` on saved drafts src/view.js' }, { at: 3, pos: '@3', title: 'src/file.js' }];
  assert.match(pointView({ kind: 'cause', issue: 3 }, list).text, /^@3 · /);
  assert.match(pointView({ kind: 'cause', issue: 2 }, list).text, /^Hide Retry on saved drafts · /);
  assert.deepEqual(plain(pointView({ kind: 'planItem' }, list).choices),
    [[1, 'Add to @1 · Add read/write mode'], [2, 'Add to @2 · Hide Retry on saved drafts'], [3, 'Add to @3'], ['leave', 'Leave it out']]);
});

test('planner prose keeps code examples and questions after markup or raw payloads in both roles', () => {
  const example = 'Which layout?\n```text\nsrc/a.js\nsrc/b.js\n```\nReply 1 or 2.';
  const details = '<details>\n<summary>Costs</summary>\nA is cheap.\n</details>\nWhich one?';
  const user = '{path} goes here.\n```json\n{"path":"src"}\n```';
  const turns = pfCtx.window.PLAN_MD.proseTurns([
    { role: 'user', text: user },
    { role: 'assistant', text: example + '\n<html>mockup</html>\n{\n"issues":[{"title":"}"}]\n}\n' + details },
  ]);
  assert.deepEqual(plain(turns), [{ role: 'user', text: user }, { role: 'assistant', text: example + '\n' + details }]);
});

test('planner prose keeps Markdown paragraphs around fences and excludes saved form instructions and raw payloads', () => {
  const turns = pfCtx.window.PLAN_MD.proseTurns([
    { role: 'note', text: 'decision block not saved' },
    // A retried draft must hide both engine instructions and keep the revision.
    { role: 'user', mode: 'draft', text: 'Your last draft failed this check: Missing cause. Write the plan and its issues again so that this check passes.\n\n' +
      'Revise the drafted plan and its issues with these changes from the owner:\nSplit issue 2.\n\n' +
      'Write the plan and its issues from the decisions as chosen.\n\n# The form of a plan and its issues' },
    // Older draft turns have no mode. Their prompt must not appear as the owner's words.
    { role: 'user', text: 'Write the plan and its issues from the decisions as chosen and the newest mockup. ' +
      'Answer with one fenced block.\n\n# The form of a plan and its issues\nFiling rules' },
    { role: 'user', text: 'Use tabs.\n\n# The form of a plan and its issues\nFiling rules' },
    { role: 'assistant', text: 'First.\n\n~~~html\n<div>mockup</div>\n~~~\n**Second.**\n[mockup v1 saved]' },
    { role: 'assistant', text: '[\n{"title":"issue"}\n]' },
  ]);
  assert.deepEqual(plain(turns), [{ role: 'user', text: 'Split issue 2.' },
    { role: 'user', text: 'Use tabs.' }, { role: 'assistant', text: 'First.\n\n**Second.**' }]);
});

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

// The Board's shared text parts (parts/app-text.js, DASH_APP.text), whose CODE regex briefPreview uses.
const textApp = { h: () => ({}), bind: (f) => f(), findingText: {}, num: (v) => typeof v === 'number', tagged: (s, lead, text) => text(s) };
ctx.window.DASH_APP = {};
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/app-text.js', import.meta.url), 'utf8'),
  { window: { DASH_APP: { core: (fn) => { ctx.window.DASH_APP.text = fn(textApp).findingText; } }, sessionStorage: { getItem: () => null, setItem() {} } } });
Object.assign(ctx.window, { PLAN_DEC: rvCtx.window.PLAN_DEC, PLAN_REVIEW: RV, PLAN_FILE: PF });
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-actions.js', import.meta.url), 'utf8'), ctx);
pfCtx.window.PLAN_ACTIONS = ctx.window.PLAN_ACTIONS;

vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-state.js', import.meta.url), 'utf8'), ctx);
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-start.js', import.meta.url), 'utf8'), ctx);

test('All Plans keeps the selected plan across reordering, skips unopened archived plans, and never targets trash', () => {
  const { selected } = ctx.window.PLAN_STATE;
  const first = { id: 'a' }, running = { id: 'b', state: 'running' };
  const archived = { id: 'c', archivedAt: 'today', state: 'running' };
  assert.equal(selected({}, [first, running]), running);
  assert.equal(selected({ last: 'a' }, [running, first]), first);
  assert.equal(selected({ last: 'b' }, [{ ...running, deletedAt: 'today' }, first]), first);
  // Bug it catches (#3601 D2): 0 active plans and >=1 archived plan auto-bound Decisions/Plan tabs to an unopened archived plan.
  assert.equal(selected({}, [archived]), undefined);
  assert.equal(selected({ last: 'c' }, [archived]), archived, 'an explicitly opened archived plan stays selected');
  assert.equal(selected({ last: 'c' }, [{ ...archived, deletedAt: 'today' }]), undefined);
  assert.equal(selected({}, null), undefined);
});

// Bug it catches (#3601 D1): empty Active tab with Archived or Trash plans showed "No matching plans" and a no-op Clear filters button.
test('planEmptyState distinguishes search misses, empty Active with other statuses, empty Archived, and empty Trash', () => {
  assert.deepEqual(plain(CT.planEmptyState({ filter: 'Active', q: '' }, { Active: 0, Archived: 0, Trash: 0 })),
    { heading: 'No saved plans yet', body: 'Start with a plan brief above.', action: null });
  const onlyArchived = plain(CT.planEmptyState({ filter: 'Active', q: '' }, { Active: 0, Archived: 2, Trash: 0 }));
  assert.equal(onlyArchived.heading, 'No active plans yet');
  assert.deepEqual(onlyArchived.action, { id: 'plan-view-archived', label: 'View Archived', kind: 'archived' });
  const onlyTrash = plain(CT.planEmptyState({ filter: 'Active', q: '' }, { Active: 0, Archived: 0, Trash: 1 }));
  assert.equal(onlyTrash.heading, 'No active plans yet');
  assert.equal(onlyTrash.action, null);
  assert.equal(CT.planEmptyState({ filter: 'Archived', q: '' }, { Active: 1, Archived: 0, Trash: 0 }).heading, 'No archived plans');
  assert.equal(CT.planEmptyState({ filter: 'Archived', q: '' }, { Active: 1, Archived: 0, Trash: 0 }).action, null);
  assert.equal(CT.planEmptyState({ filter: 'Trash', q: '' }, { Active: 1, Archived: 0, Trash: 0 }).heading, 'Trash is empty');
  const searchMiss = plain(CT.planEmptyState({ filter: 'Active', q: 'missing' }, { Active: 2, Archived: 0, Trash: 0 }));
  assert.equal(searchMiss.heading, 'No matching plans');
  assert.deepEqual(searchMiss.action, { id: 'plan-clear', label: 'Clear search', kind: 'clear' });
});

// Bug it catches (#3601 D3, D4): Discard draft was enabled when empty and wiped dr.planner and dr.issues; Start Planning stayed enabled on blank New Idea briefs.
test('planDraftState, discardDraft, planStartGate, and planShortTitle enforce draft guards and keep planner and issues', () => {
  const { discardDraft } = ctx.window.PLAN_STATE;
  assert.deepEqual(plain(CT.planDraftState({ source: 'prompt', brief: '   ', idea: '', record: '', shots: [] })),
    { hasBrief: false, hasIdea: false, hasIssue: false, shotCount: 0, hasDraft: false, needsConfirm: false });
  assert.equal(CT.planDraftState({ record: '#42', brief: '', shots: [] }).hasDraft, true);
  assert.equal(CT.planDraftState({ record: '#42', brief: '', shots: [] }).needsConfirm, false);
  assert.equal(CT.planDraftState({ brief: 'Add filter', shots: [] }).needsConfirm, true);
  assert.equal(CT.planDraftState({ brief: '', shots: [{ name: 'a.png', src: 'data:...' }] }).needsConfirm, true);
  const planner = { cli: 'codex', model: 'gpt-6.2-sol', effort: 'low' };
  const issues = { loading: false, rows: [{ number: 12, title: 'Fix empty state' }] };
  const dr = { source: 'issue', record: '#12', brief: 'Refine this', idea: 'Old idea', issueQuery: 'empty', shots: [{ name: 'a.png' }], shotError: 'err', discardConfirm: true, planner, issues };
  discardDraft(dr);
  assert.deepEqual(plain({ source: dr.source, record: dr.record, brief: dr.brief, idea: dr.idea, issueQuery: dr.issueQuery, shots: dr.shots, shotError: dr.shotError, discardConfirm: dr.discardConfirm }),
    { source: 'prompt', record: '', brief: '', idea: '', issueQuery: '', shots: [], shotError: '', discardConfirm: false });
  assert.equal(dr.planner, planner, 'discard keeps selected planner seat');
  assert.equal(dr.issues, issues, 'discard keeps cached GitHub issues');
  assert.equal(CT.planStartGate({ source: 'prompt', brief: '  ', shots: [] }).disabled, true);
  assert.match(CT.planStartGate({ source: 'prompt', brief: '  ', shots: [] }).title, /plan brief/i);
  assert.equal(CT.planStartGate({ source: 'prompt', brief: 'Build queue', shots: [] }).disabled, false);
  assert.equal(CT.planStartGate({ source: 'prompt', brief: 'Build queue', shots: [] }, { running: true }).title, 'This plan is running.');
  assert.equal(CT.planStartGate({ source: 'issue', record: '#12', brief: '', shots: [] }, { selected: true }).disabled, false);
  assert.equal(CT.planStartGate({ source: 'issue', record: '', brief: '', shots: [] }, { selected: false }).disabled, true);
  assert.equal(CT.planShortTitle('Short title', 20), 'Short title');
  assert.equal(CT.planShortTitle('a'.repeat(10) + '🐈'.repeat(5), 12), 'a'.repeat(10) + '🐈…');
});

// Bug it catches (#3599): spendOf ignored live.usd during an in-flight planner run, or could double-count settled
// spend once a run ended, for a mismatched run, or during a review whose live.usd already includes settled seats.
test('Brief omits the cap, spendAmount/spendOf include live planner spend without double-counting settled spend', () => {
  const { spendOf, spendAmount } = ctx.window.PLAN_ACTIONS, money = (n) => '$' + n.toFixed(2);
  assert.equal(spendOf({ money }, { spent: 0, planusd: 5 }, ''), '$0.00');
  assert.equal(spendOf({ money }, {}, ''), spendOf({ money }, {}));
  assert.equal(spendOf({ money }, null), 'no plan open');
  assert.equal(spendAmount({ spent: 0, state: 'running', run: 2, live: { kind: 'chat', run: 2, usd: 1.26 } }), 1.26);
  assert.equal(spendOf({ money }, { spent: 0.12, planusd: 5, state: 'running', run: 2, live: { kind: 'chat', run: 2, usd: 1.26 } }), '$1.38 / $5.00');
  assert.equal(spendAmount({ spent: 1.38, state: 'done', run: 2, live: { kind: 'chat', run: 2, usd: 1.26 } }), 1.38, 'settled run does not double-count');
  assert.equal(spendAmount({ spent: 0.5, state: 'running', run: 2, live: { kind: 'review', run: 2, usd: 0.4 } }), 0.5, 'review live.usd already includes settled seats');
  assert.equal(spendAmount({ spent: 0.5, state: 'running', run: 3, live: { kind: 'chat', run: 2, usd: 0.4 } }), 0.5, 'stale live run ignored');
  assert.equal(spendAmount({ spent: 0.5, state: 'running', run: 2, live: { kind: 'chat', run: 2, usd: null } }), 0.5);
  assert.equal(spendAmount({ spent: 0.5, state: 'running', run: 2, live: { kind: 'chat', run: 2, usd: -0.2 } }), 0.5);
  assert.equal(spendAmount({ spent: null, state: 'running', run: 2, live: { kind: 'chat', run: 2, usd: 1.26 } }), null);
});

// Bug it catches: briefPreview crashes on missing briefs, leaves raw newlines, leaves trailing space before ellipsis,
// splits surrogate pairs, or cuts inside a backtick code span so ctx.text.fill draws a stray backtick.
test('briefPreview collapses whitespace, truncates by code points, and stops before a cut code span', () => {
  const { briefPreview } = ctx.window.PLAN_ACTIONS;
  assert.equal(briefPreview(null), '');
  assert.equal(briefPreview('  \n\t '), '');
  assert.equal(briefPreview('  First line\n\n  second line  '), 'First line second line');
  assert.equal(briefPreview('a'.repeat(140)), 'a'.repeat(140));
  assert.equal(briefPreview('a'.repeat(141)), 'a'.repeat(139) + '…');
  assert.equal(briefPreview('hello world', 7), 'hello…');
  assert.equal(briefPreview('🧰'.repeat(5), 4), '🧰🧰🧰…');
  const lead = 'a '.repeat(62);
  assert.equal(briefPreview(`${lead}see \`conveyor/lib/planrun.sh\` now`), `${lead}see…`);
  assert.equal(briefPreview('Use `a` and `conveyor/lib/planrun.sh` now', 20), 'Use `a` and…');
  assert.equal(briefPreview('Use ``a ` b`` now', 10), 'Use…');
  assert.equal(briefPreview('`conveyor/lib/planrun.sh` now', 10), '…');
  assert.equal(briefPreview('See `abc` more text', 10), 'See `abc`…');
});

test('the document must count open findings of every severity and never report unread findings as clean', () => {
  const round = { n: 2, state: 'done', findings: [
    { severity: 'P2' }, { severity: 'P0', disposition: { state: 'decline' } }, { severity: 'P3' }] };
  assert.equal(RV.summaryOf(round, 0, ''), 'Review round 2 done · 3 findings (2 open)');
  assert.match(RV.summaryOf({ ...round, findings: [] }, 1, ''), /Unread findings: 1/);
});

test('equal saved names remain searchable as separate plans and blank names fall back to the brief', () => {
  const p = { id: 'bbbbbbbbbbbb', name: 'Queue filters', title: 'Remember' };
  const feed = [p, { ...p, id: 'aaaaaaaaaaaa', issueNum: 42 }, { ...p, id: 'cccccccccccc', name: ' ' }];
  const rows = (q) => plain(CT.planList(feed, { filter: 'Active', q }).rows.map((r) => [r.p.id, r.title]));
  assert.deepEqual(rows('queue'), [['aaaaaaaaaaaa', p.name], [p.id, p.name]]);
  assert.deepEqual(rows('remember'), [['cccccccccccc', p.title]]);
  assert.deepEqual(rows('#42'), [['aaaaaaaaaaaa', p.name]]);
});

test('Saved plans breaks ties by ID without reordering the feed or marking a stale review as Reviewed', () => {
  const p = { id: 'bbbbbbbbbbbb', title: 'x'.repeat(128), saved: { decision: true, mockup: true, review: true, filed: false } };
  const feed = [p, { ...p, id: 'aaaaaaaaaaaa', round: { round: 1, state: 'done', stale: true, seats: [], key: { planRev: 1 } } }];
  const { rows } = CT.planList(feed, { filter: 'Active', q: p.title + 'y' });
  assert.deepEqual(plain(rows.map((r) => [r.p.id, r.badge])), [['aaaaaaaaaaaa', 'Decisions 0/0'], ['bbbbbbbbbbbb', 'Reviewed']]);
  assert.equal(feed[0], p);
});

test('Trash takes precedence over archive and a description search does not shrink the counts', () => {
  const p = { id: 'aaaaaaaaaaaa', archivedAt: 'today', description: 'Add `filters`' };
  const feed = [p, { ...p, id: 'bbbbbbbbbbbb', deletedAt: 'today' }, { id: 'cccccccccccc' }];
  const { counts, rows } = CT.planList(feed, { filter: 'Archived', q: 'FILTERS' });
  assert.deepEqual(plain(counts), { Active: 1, Archived: 1, Trash: 1 });
  assert.deepEqual(plain(rows.map((r) => r.p.id)), [p.id]);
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
  // The filing notice must name the revision in plain language before the first check.
  assert.match(PF.gate(p, {}).why, /revision 3/);
  assert.match(PF.gate({ ...p, batch: null }, {}).why, /Draft the issues/);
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
  // The map and refusal must use the same batch positions with or without dependencies.
  const dep = plain(PF.controlRows(html, [x(1, [[3, 3]]), { ...x(2, [[3, 4]]), body: 'Depends on: @1\nMockup lines: M3-4' }, x(3, no)]));
  assert.deepEqual(dep.rows[1].ats, ['@1', '@2']);
  assert.deepEqual(dep.bad, [`The filing will refuse @3: ${no}`]);
  const one = plain(PF.controlRows('<button>Go</button>', [x(1, [[1, 1]])]));
  assert.deepEqual(one.rows[0].ats, ['Issue 1']);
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

// Bug it catches: a plan whose review round runs (plan.json not running) offered no stop, so its seats ran on and spent;
// or none while a planner turn of the plan runs too (Stop review hidden); or a stop of a round that has ended.
test('planStopRound: the running review round of a plan, a turn of it live or not, else none', () => {
  const p = { id: '0123456789ab', state: 'done', run: 2, round: { round: 3, state: 'running' } };
  assert.equal(CT.planStopRound(p), 3);
  assert.equal(CT.planStopRound({ ...p, round: { round: 3, state: 'stopped' } }), null, 'a round that ended');
  assert.equal(CT.planStopRound({ ...p, state: 'running' }), 3, 'a running turn does not hide the round');
  assert.equal(CT.planStopRound({ ...p, round: null }), null, 'no round');
});

// Bug it catches (#3599): planRunLabel lacked draft detection (leaving chat draft runs as "The planner answers the
// chat") and planDraftInFlight must distinguish an active draft from idle, failed, chat, or same-numbered review runs.
test('the run bar must distinguish planner work, chat, draft, mockup and the numbered review round', () => {
  assert.equal(CT.planRunLabel({ kind: 'start' }), 'The planner is working');
  assert.equal(CT.planRunLabel({ kind: 'chat' }), 'The planner answers the chat');
  assert.equal(CT.planRunLabel({ kind: 'draft' }), 'Drafting the plan and issues');
  assert.equal(CT.planRunLabel({ kind: 'chat', run: 2 }, { draftRun: 2 }), 'Drafting the plan and issues');
  assert.equal(CT.planRunLabel({ kind: 'chat', run: 2 }, { draftRun: 1 }), 'The planner answers the chat');
  assert.equal(CT.planRunLabel({ kind: 'chat' }, {}), 'The planner answers the chat', 'missing run and draftRun do not match');
  assert.equal(CT.planRunLabel({ kind: 'review', run: 2 }, { draftRun: 2 }), 'Review round 2 is running');
  assert.equal(CT.planRunLabel({ kind: 'mockup', run: 2 }, { draftRun: 2 }), 'The mockup is being created');
  assert.equal(CT.planRunLabel({ kind: 'mockup' }), 'The mockup is being created');
  assert.equal(CT.planRunLabel({ kind: 'review', run: 3 }), 'Review round 3 is running');
  assert.equal(CT.planRunLabel({}), 'The plan is running');
  assert.equal(CT.planDraftInFlight({ state: 'running', run: 2, draftRun: 2, live: { kind: 'chat', run: 2 } }), true);
  assert.equal(CT.planDraftInFlight({ state: 'running', run: 2, live: { kind: 'draft', run: 2 } }), true);
  assert.equal(CT.planDraftInFlight({ state: 'done', run: 2, draftRun: 2 }), false);
  assert.equal(CT.planDraftInFlight({ state: 'failed', run: 2, draftRun: 2 }), false);
  assert.equal(CT.planDraftInFlight({ state: 'running', run: 3, draftRun: 2, live: { kind: 'chat', run: 3 } }), false);
  assert.equal(CT.planDraftInFlight({ state: 'done', run: 2, draftRun: 2, live: { kind: 'review', run: 2 } }), false);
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

// Bug it catches (#3602): issueEl() showed two duplicate issue Markdown disclosures even when x.body only added
// trailing whitespace or the `Plan:` footer appended by heldform().
test('plan file bodyDiffers: ignores whitespace and trailing Plan footer, reports real body differences', () => {
  const raw = 'Labels: area:board\n\n## Cause\nBroken regex.\nDepends on: @2\n';
  assert.equal(PF.bodyDiffers(raw, raw), false);
  assert.equal(PF.bodyDiffers('Labels: area:board  \r\n\r\n## Cause\r\nBroken regex.\r\nDepends on: @2\r\n\r\nPlan: plan 0123456789ab', raw), false);
  assert.equal(PF.bodyDiffers(raw + '\nPlan: plan abcd', raw), false);
  assert.equal(PF.bodyDiffers(raw.replace('@2', '#202') + '\nPlan: plan 0123456789ab', raw), true, 'dependency substitution differs');
  assert.equal(PF.bodyDiffers('## Cause\nEdited.\n\nPlan: plan 0123456789ab', raw), true, 'changed prose differs');
  assert.equal(PF.bodyDiffers('Plan: plan 0123456789ab', ''), false, 'footer-only filed body against empty source');
});

// Bug it catches (#3602): documentEl() picked `Labels: area:board` as the task summary instead of skipping metadata
// headers, preferring Benefit / Cause / What to build prose, and extracting labels for quiet pills.
test('plan file taskSummaryOf: extracts labels and skips metadata lines to pick a real summary', () => {
  assert.deepEqual(plain(PF.taskSummaryOf('Labels: area:board, bug\nDepends on: @1\n\nBenefit: Stops duplicate disclosures.\n\n## Cause\nTwo blocks.')),
    { summary: 'Stops duplicate disclosures.', labels: ['area:board', 'bug'] });
  assert.deepEqual(plain(PF.taskSummaryOf('Labels: area:board\nDepends on: @1\n\n## Context\nBackground.\n\n## Cause\nRegex bolds paths.')),
    { summary: 'Regex bolds paths.', labels: ['area:board'] });
  assert.deepEqual(plain(PF.taskSummaryOf('Labels: area:engine\n\n## What to build\nAdd a summary helper.')),
    { summary: 'Add a summary helper.', labels: ['area:engine'] });
  assert.deepEqual(plain(PF.taskSummaryOf('Labels: area:board, area:board, \nDepends on: @1\nPlan: plan 0123456789ab')),
    { summary: '', labels: ['area:board'] }, 'metadata-only body yields no Labels: summary');
  assert.deepEqual(plain(PF.taskSummaryOf('## Cause\n```md\nLabels: fake\nBenefit: fake\n```\nReal cause.')),
    { summary: 'Real cause.', labels: [] }, 'ignores fenced metadata');
  assert.deepEqual(plain(PF.taskSummaryOf('')), { summary: '', labels: [] });
  assert.deepEqual(plain(PF.taskSummaryOf(null)), { summary: '', labels: [] });
});

// Bug it catches: plan-file.js kept a copied fence reader fallback when window.PLAN_MD was absent, so tests loading
// plan-file.js without plan-md.js tested the copy instead of window.PLAN_MD.unfencedLines.
test('plan file taskSummaryOf: delegates to PLAN_MD.unfencedLines with no fallback copy', () => {
  const sample = '## Cause\n```md\nLabels: fake\nBenefit: fake\n```\nReal cause.';
  const realMd = pfCtx.window.PLAN_MD;
  assert.equal(typeof realMd?.unfencedLines, 'function', 'pfCtx loads parts/plan-md.js');
  let calls = 0;
  const orig = realMd.unfencedLines;
  realMd.unfencedLines = (s) => { calls++; return orig(s); };
  try {
    assert.deepEqual(plain(PF.taskSummaryOf(sample)), { summary: 'Real cause.', labels: [] });
    assert.equal(calls, 1, 'taskSummaryOf delegates to window.PLAN_MD.unfencedLines');
  } finally {
    realMd.unfencedLines = orig;
  }
  pfCtx.window.PLAN_MD = undefined;
  try {
    assert.throws(() => PF.taskSummaryOf(sample), { name: 'TypeError' }, 'no standalone fence fallback when PLAN_MD is missing');
  } finally {
    pfCtx.window.PLAN_MD = realMd;
  }
});

// Bug it catches (#3602): el() rendered the Mockup controls disclosure even on plans with no mockup, no UI issues,
// and no mockup refusal.
test('plan file showControls: omits Mockup controls only when a plan has no mockup, UI issue or refusal', () => {
  const nonUi = { list: [{ at: 1, ui: false, batchMockup: null }], refused: false, missingMockup: null };
  const ui = { list: [{ at: 1, ui: true, batchMockup: 'v1' }], refused: false, missingMockup: null };
  const refused = { list: [], refused: true, missingMockup: null };
  const vs = [{ name: 'v1', digest: 'a'.repeat(64) }];
  assert.equal(PF.showControls([], nonUi), false);
  assert.equal(PF.showControls(vs, nonUi), true, 'plan with a saved mockup still shows the map');
  assert.equal(PF.showControls([], ui), true, 'plan with a UI issue still shows the map');
  assert.equal(PF.showControls([], refused), true, 'refused batch still shows why');
});

// Bug it catches (#3598): draft and re-draft omitted dr.reseat[plan.id] as body.seat, silently ignoring Planner CLI,
// model and effort changes inside an open plan.
test('planDraftBody: attaches a validated reseat seat to draft and revise bodies and surfaces seat errors', () => {
  const role = { clis: { claude: { models: ['claude-opus-5-5'], efforts: ['low', 'high'] },
    opencode: { models: ['acme/coder-1'], efforts: ['medium'] } } };
  const p = { id: '0123456789ab', planRev: 4 };
  assert.deepEqual(plain(CT.planDraftBody(p, null, role)), { body: { rev: 4 } }, 'no reseat keeps rev alone');
  assert.deepEqual(plain(CT.planDraftBody(p, { cli: 'claude', model: 'claude-opus-5-5', effort: 'low' }, role)),
    { body: { rev: 4, seat: { cli: 'claude', model: 'claude-opus-5-5', effort: 'low' } } });
  assert.deepEqual(plain(CT.planDraftBody(p, { cli: 'opencode', model: 'acme/coder-1', effort: 'medium' }, role, '  Tighten @1  ')),
    { body: { rev: 4, message: 'Tighten @1', seat: { cli: 'opencode', model: 'opencode:acme/coder-1', effort: 'medium' } } });
  assert.match(CT.planDraftBody(p, { cli: 'claude', model: '', effort: 'high' }, role).error, /Pick the Planner's CLI and model/);
  assert.match(CT.planDraftBody(p, { cli: 'codex', model: 'gpt-6', effort: 'high' }, role).error, /codex is not installed/);
  assert.ok(CT.planDraftBody({ id: '0123456789ab' }, null, role).error, 'missing planRev is refused');
});

// Bugs it catches (#3598): (1) unsent customization notes in dr.dec[id].custom were silently dropped on draft;
// (2) final decision navigation labelled View Plan launched an unconfirmed paid draft; (3) picking or editing on a
// brand-new plan with no draft and no review round showed "Review stale. Update the draft and review it again.".
test('plan decisions: unsentCustom, nextAction and staleNotice/staleOf gate draft warnings and stale badges', () => {
  const D = rvCtx.window.PLAN_DEC;
  const list = [{ id: 'D-01', title: 'Store' }, { id: 'D-02', title: 'Layout' }];
  assert.deepEqual(plain(D.unsentCustom(null, list)), [], 'missing state gives no unsent notes');
  assert.deepEqual(plain(D.unsentCustom({ custom: { 'D-01': '   ', 'D-02': '' } }, list)), [], 'blank notes ignored');
  assert.deepEqual(plain(D.unsentCustom({ custom: { 'D-01': '  Use WAL  ', 'D-02': 'Keep tabs', removed: 'old' } }, list)), [
    { id: 'D-01', title: 'Store', note: 'Use WAL' }, { id: 'D-02', title: 'Layout', note: 'Keep tabs' }]);
  assert.deepEqual(plain(D.unsentCustom({ custom: {} }, [{ id: 'constructor', title: 'Proto' }])), [], 'inherited keys ignored');

  const ready = { id: '0123456789ab', batch: null, filing: null, saved: { decision: true, filed: false, mockup: false, review: false } };
  assert.deepEqual(plain(D.nextAction(ready, list[1], false)), { label: 'Next decision →', draft: false });
  assert.deepEqual(plain(D.nextAction(ready, undefined, false)), { label: 'Draft plan →', draft: true });
  assert.deepEqual(plain(D.nextAction({ ...ready, batch: [{}] }, undefined, false)), { label: 'View plan →', draft: false });
  assert.deepEqual(plain(D.nextAction({ ...ready, saved: { ...ready.saved, decision: false } }, undefined, false)), { label: 'View plan →', draft: false });
  assert.deepEqual(plain(D.nextAction(ready, undefined, true)), { label: 'View plan →', draft: false });

  const doneRound = { round: 1, state: 'done', key: { planRev: 1 }, seats: [], findings: [] };
  const freshPlan = { id: '0123456789ab', batch: null, round: null };
  assert.equal(D.staleNotice(freshPlan, { stale: true }), '', 'brand-new plan never shows stale review or draft');
  assert.equal(D.staleNotice({ ...freshPlan, batch: [{}] }, { stale: true }), 'Draft stale. Update the draft on the Plan tab.');
  assert.equal(D.staleNotice({ ...freshPlan, round: doneRound }, { stale: true }), 'Review stale. Update the draft and review it again.');
  assert.equal(D.staleNotice({ ...freshPlan, round: { ...doneRound, state: 'running' } }, { stale: true }), '', 'running round is not stale');
  assert.equal(RV.staleOf(null, true, { review: false }), '', 'no review round is never stale in staleOf');
  assert.equal(RV.staleOf(RV.roundOf({ round: { ...doneRound, state: 'running' } }).round, true, { review: true }), '');
  assert.equal(RV.staleOf(RV.roundOf({ round: doneRound }).round, true, { review: true }), 'a decision changed since the last review');
});

// Bug it catches (#3600): paint() had no structural render key, so idle 30s polls and live 2s ticks rebuilt the whole
// .plan-studio DOM, while a too-coarse key (e.g. planRev alone) would miss review/filing/cap/busy/theme changes.
test('PLAN_PAGE.renderKey: stable across idle/live ticks and spend updates, distinct on structural changes', () => {
  const pageCtx = {
    window: { CT_SHELL: CT, DASH_TRACKER, PLAN_STATE: { draftOf: () => ({}), readOf: () => ({}), fresh: {} }, PLAN_ACTIONS: { tick() {} }, DASH_APP: { panel() {} } },
    document: { addEventListener() {} },
  };
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-page.js', import.meta.url), 'utf8'), pageCtx);
  const { renderKey } = pageCtx.window.PLAN_PAGE;
  const live = { kind: 'start', run: 2, startedAt: '2026-12-16T12:00:00Z', alive: true, lastOutputAt: '2026-12-16T12:00:05Z', usd: 0.12 };
  const plan = { id: '0123456789ab', planRev: 1, state: 'running', run: 2, spent: 0.25, planusd: 5, live, decisions: [{ id: 'D-01', chosen: '' }], round: null, filing: null };
  const base = {
    repo: 'sample', repos: ['sample'], theme: 'light',
    dr: { screen: 'work', open: plan.id, sections: { [plan.id]: 2 }, busy: false, armed: null, note: null, dec: { [plan.id]: { active: 'D-01', custom: {}, stale: false } } },
    r: { list: [plan], failed: null, readOnly: false }, plan, selected: plan,
  };
  const k0 = renderKey(base);
  assert.equal(renderKey({ ...base }), k0, 'identical state yields identical key');
  // Live-tick fields and below-cap spend must keep the same structural key so paint() patches in place.
  const ticked = { ...plan, spent: 0.45, live: { ...live, alive: false, lastOutputAt: '2026-12-16T12:00:09Z', usd: 0.35 } };
  assert.equal(renderKey({ ...base, plan: ticked, selected: ticked, r: { ...base.r, list: [ticked] } }), k0, 'live tick and below-cap spend keep structural key');
  // In-place typed custom text must not force a full rebuild on the next poll.
  assert.equal(renderKey({ ...base, dr: { ...base.dr, dec: { [plan.id]: { active: 'D-01', custom: { 'D-01': 'draft' }, stale: false } } } }), k0);

  // Structural changes must change the key.
  const atCap = { ...plan, spent: 5 };
  assert.notEqual(renderKey({ ...base, plan: atCap, selected: atCap }), k0, 'crossing planAtCap changes key');
  assert.notEqual(renderKey({ ...base, plan: { ...plan, live: null }, selected: { ...plan, live: null } }), k0, 'live ending changes key');
  assert.notEqual(renderKey({ ...base, plan: { ...plan, planRev: 2 } }), k0, 'planRev bump changes key');
  assert.notEqual(renderKey({ ...base, plan: { ...plan, round: { round: 1, state: 'done', findings: [] } } }), k0, 'round update at same planRev changes key');
  assert.notEqual(renderKey({ ...base, plan: { ...plan, filing: { state: 'filing', running: true, issues: [] } } }), k0, 'filing update at same planRev changes key');
  assert.notEqual(renderKey({ ...base, dr: { ...base.dr, busy: true } }), k0, 'busy change changes key');
  assert.notEqual(renderKey({ ...base, dr: { ...base.dr, armed: { act: 'step', id: plan.id, rev: `${plan.id}@1`, label: 'Send' } } }), k0, 'armed action changes key');
  assert.notEqual(renderKey({ ...base, dr: { ...base.dr, note: { word: 'ok', tone: 'ok', text: 'Done' } } }), k0, 'note change changes key');
  assert.notEqual(renderKey({ ...base, dr: { ...base.dr, dec: { [plan.id]: { active: 'D-02', custom: {}, stale: false } } } }), k0, 'active decision changes key');
  assert.notEqual(renderKey({ ...base, dr: { ...base.dr, sections: { [plan.id]: 'document' } } }), k0, 'stage tab changes key');
  assert.notEqual(renderKey({ ...base, dr: { ...base.dr, sections: { [plan.id]: 'document' }, reviewOpen: true } }),
    renderKey({ ...base, dr: { ...base.dr, sections: { [plan.id]: 'document' }, reviewOpen: false } }), 'review drawer toggle changes key');
  assert.notEqual(renderKey({ ...base, theme: 'dark' }), k0, 'theme change changes key');

  // Empty, missing, and multi-plan list inputs stay deterministic and distinguish unread vs empty list.
  assert.equal(typeof renderKey(), 'string', 'empty call succeeds');
  const unread = renderKey({ repo: 'sample', dr: { screen: 'list' }, r: { list: null } });
  const empty = renderKey({ repo: 'sample', dr: { screen: 'list' }, r: { list: [] } });
  assert.notEqual(unread, empty, 'unread null list differs from loaded empty list');
  const p2 = { ...plan, id: 'fedcba987654', planRev: 1 };
  const listBase = { repo: 'sample', dr: { screen: 'list', brief: '' }, r: { list: [plan, p2] }, selected: plan };
  const kList = renderKey(listBase);
  assert.equal(renderKey({ ...listBase, dr: { ...listBase.dr, brief: 'Typing a brief' } }), kList, 'typing brief keeps list structural key');
  assert.equal(renderKey({ ...listBase, r: { list: [plan, { ...p2, live: { ...live, usd: 0.99 } }] } }), kList, 'second plan live usd tick keeps list structural key');
  assert.notEqual(renderKey({ ...listBase, r: { list: [plan, { ...p2, planRev: 2 }] } }), kList, 'second plan rev change updates list structural key');
  assert.notEqual(renderKey({ ...listBase, dr: { ...listBase.dr, list: { q: 'alp', filter: 'Active', edits: new Map() } } }), kList, 'saved-list query change updates list structural key');
  assert.notEqual(renderKey({ ...listBase, dr: { ...listBase.dr, list: { q: '', filter: 'Archived', edits: new Map() } } }), kList, 'saved-list filter change updates list structural key');
  assert.notEqual(renderKey({ ...base, dr: { ...base.dr, dec: { [plan.id]: { active: 'D-01', custom: {}, stale: false, pendingPick: { id: 'D-01', option: 'B' } } } } }), k0, 'optimistic pendingPick changes structural key');
});

// Bugs it catches (#3605): (1) optimistic picks had no pure state reader so card/rail/subbar lagged until reread or
// failed to ignore invalid/mismatched pendingPick; (2) prevOf/nextClass/recommendedPicks/shouldSkipCardClick/settledRow
// could miscompute Previous bounds, Next tone, undecided recommended targets, text-selection skip, or settled row links.
test('plan decisions and settled rows (#3605): optimistic chosenOf, Previous/Next helpers, recommendedPicks, selection skip and settledRow', () => {
  const D = rvCtx.window.PLAN_DEC;
  const opts = [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }];
  const d1 = { id: 'D-01', title: 'Store', options: opts, recommended: 'A', chosen: '' };
  const d2 = { id: 'D-02', title: 'Layout', options: opts, recommended: 'B', chosen: 'A' };
  const d3 = { id: 'D-03', title: 'Sync', options: opts, recommended: '', chosen: '' };
  const d4 = { id: 'D-04', title: 'Cache', options: opts, recommended: 'B', chosen: '' };
  const list = [d1, d2, d3, d4];

  assert.equal(D.chosenOf(d1, null), '', 'unpicked decision with no state');
  assert.equal(D.chosenOf(d2, { pendingPick: { id: 'D-01', option: 'B' } }), 'A', 'other decision pendingPick does not affect d2');
  assert.equal(D.chosenOf(d1, { pendingPick: { id: 'D-01', option: 'B' } }), 'B', 'matching pendingPick overrides unpicked');
  assert.equal(D.chosenOf(d2, { pendingPick: { id: 'D-02', option: 'none' } }), '', 'pendingPick none clears optimistically');
  assert.equal(D.chosenOf(d1, { pendingPick: { id: 'D-01', option: 'Z' } }), '', 'unknown pending option is ignored');
  assert.equal(D.decidedOf(list, new Set(), { pendingPick: { id: 'D-01', option: 'A' } }), 2, 'decidedOf counts optimistic pick');
  assert.equal(D.decidedOf(list, new Set(['D-01']), { pendingPick: { id: 'D-01', option: 'A' } }), 1, 'revisit still excluded from decidedOf');

  assert.equal(D.prevOf(list, d1), undefined, 'no Previous before Decision 1');
  assert.equal(D.prevOf(list, d2), d1, 'Previous on Decision 2 returns Decision 1');
  assert.equal(D.prevOf([], d1), undefined, 'empty list has no Previous');
  assert.equal(D.nextClass(''), 'btn btn-sm', 'unpicked Next decision uses neutral styling');
  assert.equal(D.nextClass('A'), 'btn btn-ok btn-sm', 'picked Next decision uses green primary styling');

  assert.deepEqual(plain(D.recommendedPicks(list, null)), [
    { id: 'D-01', option: 'A' }, { id: 'D-04', option: 'B' },
  ], 'only undecided decisions with recommended option are returned');
  assert.deepEqual(plain(D.recommendedPicks(list, { pendingPick: { id: 'D-01', option: 'A' } })), [
    { id: 'D-04', option: 'B' },
  ], 'optimistically picked decision leaves recommendedPicks');
  assert.deepEqual(plain(D.recommendedPicks(null, null)), [], 'empty/missing list returns no recommended picks');

  assert.equal(D.shouldSkipCardClick({ closest: () => null }, ''), false, 'normal card click proceeds');
  assert.equal(D.shouldSkipCardClick({ closest: () => null }, 'selected copy'), true, 'non-empty text selection skips card click');
  assert.equal(D.shouldSkipCardClick({ closest: (s) => (s.includes('button') ? {} : null) }, ''), true, 'clicks inside nested button do not double-trigger card handler');

  const moneyCtx = { money: (n) => `~$${n.toFixed(2)}` };
  assert.equal(D.moreText(moneyCtx, null, { runUsd: 0.08 }), 'Generate 4 more options with the planner (paid run, ~$0.08)');
  assert.equal(D.moreText(moneyCtx, null, {}), 'Generate 4 more options with the planner (paid run)');
  assert.match(D.sendChoicesHelp(true), /follow-up questions before drafting/);
  assert.match(D.sendChoicesHelp(false), /Pick every decision first/);

  assert.deepEqual(plain(PF.settledRow(d2, 1)), {
    id: 'D-02', title: '2. Layout', status: 'Option A: Files', chosen: true, hint: 'Open decision 2: Layout',
  });
  assert.deepEqual(plain(PF.settledRow(d1, 0)), {
    id: 'D-01', title: '1. Store', status: 'Not chosen yet', chosen: false, hint: 'Open decision 1: Store',
  });
});

// Bug it catches (#4725): the filing's badges, receipt and answer named GitHub and `#n` for an issue of another tracker,
// and a plan's issue could be updated once the project had moved to another tracker.
test('a filing and a plan issue name their own tracker, key and what it lacks', () => {
  const at = (n, more) => ({ at: n, title: `t${n}`, state: 'filed', url: null, number: 11 + n, key: `ABC-${11 + n}`, ready: true, attached: null, ui: false, mockup: false, ...more });
  const bad = { state: 'ambiguous', number: null, key: null, ready: false };
  const item = { at: 2, seen: 'nothing', benefit: 'ok', ui: false };
  const filing = (tracker, more) => ({ state: 'stopped', reason: null, running: false, repo: `${tracker}:place`, tracker, issues: [at(1), at(2, more)] });
  const jira = PF.filingOf({ filing: filing('jira', bad) }, 2);
  assert.equal(jira.error, '');
  assert.match(PF.recovery({ id: 'p' }, jira.filing, true).join(' '), /may be on Jira: its create was asked and gave no key\..*--found <its key>/);
  assert.match(PF.gate({ batch: [], filing: null }, {}).why, /Draft|batch/);
  assert.match(PF.issueBadgeCopy(item, jira.filing.issues[1], undefined, true, { filing: jira.filing }).created.title, /^Jira did not return an issue key/);
  const local = filing('local'), badge = plain(PF.issueBadgeCopy(item, local.issues[1], undefined, true, { filing: local }));
  assert.deepEqual([badge.created.text, badge.attached.text, badge.attached.title],
    ['Created ABC-13', 'No sub-issues', 'Local Markdown has no sub-issues, so this issue is not attached to its parent.']);
  assert.ok(PF.filingOf({ filing: filing('bogus') }, 2).error, 'an unknown tracker is not shown as another');
  assert.equal(PF.trackerOf('jr', { issues: [] }).name, 'GitHub', 'a journal with no tracker was filed on GitHub, whatever the project uses now');
  const T = DASH_TRACKER, found = (text) => plain(T.foundIssue(jira.filing, text));
  assert.deepEqual(found(' ABC-20 '), { url: 'ABC-20', ref: 'ABC-20' });
  assert.deepEqual(found('https://example.com/browse/ABC-20'), { url: 'https://example.com/browse/ABC-20', ref: 'ABC-20' });
  for (const no of ['ABC-12', 'ABC', 'https://example.com/browse/', 'ABC-20 x']) assert.equal(found(no), null, no);
  const gh = { repo: 'https://github.com/o/r', issues: [at(1)] };
  assert.deepEqual(plain(T.foundIssue(gh, 'https://github.com/o/r/issues/9')), { url: 'https://github.com/o/r/issues/9', ref: '#9' });
  for (const no of ['9', 'https://github.com/o/other/issues/9', 'https://github.com/o/r/issues/12']) assert.equal(T.foundIssue(gh, no), null, no);
  const old = { issueNum: 7, issueRepo: 'github.com/o/r' }, own = { issueNum: 7, issueKey: 'ABC-7', issueTarget: 'jira:example.com/ABC' };
  assert.deepEqual([T.planIssue(old, 'sample').w.issue, T.planIssue(old, 'sample').key, T.planIssue(old, 'sample').moved], ['GitHub issue', '#7', '']);
  assert.match(T.planIssue(old, 'jr').moved, /in GitHub, but jr now keeps its issues in Jira/);
  assert.deepEqual([T.planIssue(own, 'jr').w.issue, T.planIssue(own, 'jr').key, T.planIssue(own, 'jr').moved], ['Jira issue', 'ABC-7', '']);
  // Bug they catch (#4725): a Jira project's page named a "GitHub issue" for a plan or a filing kept from before.
  assert.equal(T.planIssue(old, 'jr').w.issue, 'issue');
  const kept = PF.trackerOf('jr', { issues: [] });
  assert.deepEqual([kept.issue, kept.issues, kept.aSub, kept.on], ['issue', 'issues', 'a sub-issue', ' on GitHub']);
  assert.equal(PF.trackerOf('sample', { issues: [] }).aSub, 'a GitHub sub-issue');
});

// Bug it catches (#3607, E1, E5): unfiled issue chips showed cryptic "Mockup decisions to register", filed UI/child
// issues with unregistered mockups or unattached sub-issues showed unfiled copy ("Mockup attached" / "once filed"),
// and the gate named a different issue label than the card in dependency-free batches.
test('plan file issueBadgeCopy and gate: separates unfiled vs filed mockup/attach badges and matches batch chips without dependencies', () => {
  const x = (more) => ({ at: 1, pos: '@1', role: 'Issue', title: 'T', body: 'B', ui: true, mockupLines: 'Mockup lines: M1-2',
    mockupRanges: [[1, 2]], batchMockup: 'decisions', seen: 'none', section: null, approved: false, benefit: 'ok', ...more });
  const unfiled = plain(PF.issueBadgeCopy(x(), null, undefined));
  assert.equal(unfiled.mockup.text, 'Mockup attached');
  assert.equal(unfiled.mockup.tone, 'info');
  assert.match(unfiled.mockup.title, /mockup "decisions".*when filed/i);
  assert.equal(unfiled.held.text, 'Held once created');
  assert.match(unfiled.held.title, /held.*Queue/i);
  assert.equal(unfiled.visible.text, 'Visible change not stated');
  assert.equal(unfiled.visible.tone, null);
  assert.match(unfiled.visible.title, /What customers or staff will see/);
  const filedPending = plain(PF.issueBadgeCopy(x(),
    { state: 'filed', number: 41, ready: false, attached: false, ui: true, mockup: false }, undefined));
  assert.equal(filedPending.mockup.text, 'Mockup not registered yet');
  assert.equal(filedPending.mockup.tone, 'warn');
  assert.match(filedPending.mockup.title, /was filed.*not registered/i);
  assert.equal(filedPending.attached.text, 'Not attached yet');
  assert.equal(filedPending.attached.tone, 'warn');
  assert.match(filedPending.attached.title, /was filed.*not attached/i);
  const filed = plain(PF.issueBadgeCopy(x({ seen: 'change', section: 'New button.' }),
    { state: 'filed', number: 42, ready: true, attached: true, ui: true, mockup: true }, 'New button.'));
  assert.equal(filed.created.text, 'Created #42');
  assert.equal(filed.held.text, 'Held');
  assert.equal(filed.attached.text, 'Attached to parent');
  assert.equal(filed.visible.text, 'Visible wording approved');
  assert.equal(filed.mockup.text, 'Mockup registered');
  const singleAsk = { id: '0123456789ab', planRev: 1, batch: [x({ seen: 'change', section: 'A button.' })], filing: null };
  const g = PF.gate(singleAsk, { pre: { rev: 1, key: PF.preKey(singleAsk), ok: true }, yes: {} });
  assert.equal(g.why, 'Approve the visible change of Issue 1 first.');
  const multiNoDeps = { id: '0123456789ab', planRev: 1, batch: [x({ at: 1 }), x({ at: 2, seen: 'change', section: 'A button.' })], filing: null };
  assert.equal(PF.gate(multiNoDeps, { pre: { rev: 1, key: PF.preKey(multiNoDeps), ok: true }, yes: {} }).why,
    'Approve the visible change of @2 first.');
  const multiWithDeps = { id: '0123456789ab', planRev: 1,
    batch: [x({ at: 1 }), x({ at: 2, body: 'Depends on: @1', seen: 'change', section: 'A button.' })], filing: null };
  assert.equal(PF.gate(multiWithDeps, { pre: { rev: 1, key: PF.preKey(multiWithDeps), ok: true }, yes: {} }).why,
    'Approve the visible change of @2 first.');
});

// Bug it catches (#3925): issues with no `## What customers or staff will see` section showed "No visible change" as if
// the issue itself stated nothing changes, instead of reporting what is known from `seen` and `rules.visible`.
test('plan file visibleNeed and issueBadgeCopy: distinguishes missing section from Nothing visible changes.', () => {
  const x = (more) => ({ at: 1, pos: '@1', role: 'Issue', title: 'T', body: 'B', ui: false, mockupLines: null,
    mockupRanges: null, batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok', ...more });
  const ruleOffTip = 'Approve visible changes is off for this project, so this issue waits for no approval. This badge does not say whether the page changes.';
  const notStatedTip = 'The issue has no section What customers or staff will see. Add the section, or write Nothing visible changes. in it.';

  // seen: 'none' with rule off -> "No approval needed", no tone, not "No visible change".
  assert.equal(PF.visibleNeed(x(), undefined, false).need, 'no-approval');
  const offBadge = plain(PF.issueBadgeCopy(x(), null, undefined, false).visible);
  assert.deepEqual(offBadge, { text: 'No approval needed', tone: null, title: ruleOffTip });
  assert.doesNotMatch(offBadge.text, /No visible change/);

  // seen: 'none' with rule on -> "Visible change not stated", warn tone.
  assert.equal(PF.visibleNeed(x(), undefined, true).need, 'not-stated');
  assert.deepEqual(plain(PF.issueBadgeCopy(x(), null, undefined, true).visible),
    { text: 'Visible change not stated', tone: 'warn', title: notStatedTip });

  // seen: 'none' with unreadable control record or non-boolean visible -> "Visible change not stated", no tone.
  for (const r of [null, undefined]) {
    assert.equal(PF.visibleNeed(x(), undefined, r).need, 'not-stated-unknown');
    assert.deepEqual(plain(PF.issueBadgeCopy(x(), null, undefined, r).visible),
      { text: 'Visible change not stated', tone: null, title: notStatedTip });
  }

  // seen: 'nothing' -> "No visible change (as the issue says)" regardless of rule state.
  for (const r of [false, true, null]) {
    const nothing = x({ seen: 'nothing', section: 'Nothing visible changes.' });
    assert.equal(PF.visibleNeed(nothing, undefined, r).need, 'nothing');
    const b = plain(PF.issueBadgeCopy(nothing, null, undefined, r).visible);
    assert.equal(b.text, 'No visible change (as the issue says)');
    assert.equal(b.tone, null);
  }

  // seen: 'change' keeps the three approval badges and preflightSummary count unchanged.
  const ch = x({ seen: 'change', section: 'Button label changes.' });
  assert.equal(PF.issueBadgeCopy(ch, null, undefined, false).visible.text, 'Visible change needs your yes');
  assert.equal(PF.issueBadgeCopy(ch, null, 'Old label.', true).visible.text, 'Wording changed: approve it again');
  assert.equal(PF.issueBadgeCopy(ch, null, ch.section, null).visible.text, 'Visible wording approved');
  const preOk = { rev: 1, key: PF.preKey({ planRev: 1, batch: [x(), ch] }), ok: true, text: '' };
  const ps = PF.preflightSummary({ planRev: 1, batch: [x(), ch], filing: null }, { list: [x(), ch], refused: false }, preOk, {});
  assert.match(ps.summary, /1 visible change awaiting approval/);

  // Already-filed issue shows the badge of its body as filed.
  const filed = { state: 'filed', number: 12, ready: true, attached: null, ui: false, mockup: false };
  assert.equal(PF.issueBadgeCopy(x(), filed, undefined, false).visible.text, 'No approval needed');
  assert.equal(PF.issueBadgeCopy(x(), filed, undefined, true).visible.text, 'Visible change not stated');
  assert.equal(PF.issueBadgeCopy(x({ seen: 'nothing', section: 'Nothing visible changes.' }), filed, undefined, true).visible.text,
    'No visible change (as the issue says)');

  // Filing gate stays open for non-change issues regardless of rules.visible.
  for (const item of [x(), x({ seen: 'nothing', section: 'Nothing visible changes.' })]) {
    const p = { id: '0123456789ab', planRev: 1, batch: [item], filing: null };
    assert.equal(PF.gate(p, { pre: { rev: 1, key: PF.preKey(p), ok: true }, yes: {} }).ok, true);
  }

  // visibleRuleOf reads boolean control.rules.visible safely.
  assert.equal(PF.visibleRuleOf(null), null);
  assert.equal(PF.visibleRuleOf({ control: null }), null);
  assert.equal(PF.visibleRuleOf({ control: { rules: [] } }), null);
  assert.equal(PF.visibleRuleOf({ control: { rules: {} } }), null);
  assert.equal(PF.visibleRuleOf({ control: { rules: { visible: 'off' } } }), null);
  assert.equal(PF.visibleRuleOf({ control: { rules: { visible: false } } }), false);
  assert.equal(PF.visibleRuleOf({ control: { rules: { visible: true } } }), true);

  // PLAN_PAGE.renderKey changes when control.rules.visible flips so the Plan page redraws the badge.
  const pageCtx = {
    window: { CT_SHELL: CT, DASH_TRACKER, PLAN_FILE: PF, PLAN_STATE: { draftOf: () => ({}), readOf: () => ({}), fresh: {} }, PLAN_ACTIONS: { tick() {} }, DASH_APP: { panel() {} } },
    document: { addEventListener() {} },
  };
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-page.js', import.meta.url), 'utf8'), pageCtx);
  const { renderKey } = pageCtx.window.PLAN_PAGE;
  const base = { repo: 'sample', dr: { screen: 'work', open: '0123456789ab', sections: { '0123456789ab': 'document' } }, r: { list: [] }, plan: { id: '0123456789ab', planRev: 1 } };
  assert.notEqual(
    renderKey({ ...base, d: { control: { rules: { visible: false } } } }),
    renderKey({ ...base, d: { control: { rules: { visible: true } } } }),
    'changing control.rules.visible must change renderKey',
  );
  assert.notEqual(
    renderKey({ ...base, d: { control: null } }),
    renderKey({ ...base, d: { control: { rules: { visible: false } } } }),
    'control record becoming unreadable must change renderKey',
  );
});

// Bug it catches (#3607): single-issue plans exposed raw @1 notation, or matched @1
// inside fenced code blocks.
test('plan file issueChipOf and hasDepRefs: numbers multi-issue batches even without dependencies', () => {
  assert.deepEqual(plain(PF.issueChipOf({ at: 1, pos: '@1', role: 'Issue' }, true)), { text: 'Issue 1', title: '' });
  assert.deepEqual(plain(PF.issueChipOf({ at: 1, pos: '@1', role: 'Parent' }, false)), { text: '@1 · Parent', title: '' });
  const multiDep = plain(PF.issueChipOf({ at: 2, pos: '@2', role: 'Child' }, true));
  assert.equal(multiDep.text, '@2 · Child');
  assert.match(multiDep.title, /@2.*Depends on/);
  assert.equal(PF.hasDepRefs('Depends on: @1'), true);
  assert.equal(PF.hasDepRefs('Depends on: #42'), false);
  assert.equal(PF.hasDepRefs('```md\nDepends on: @1\n```'), false);
  assert.equal(PF.hasDepRefs(''), false);
  assert.equal(PF.hasDepRefs(null), false);
});

test('preflight targets the refused issue, never copied text or an issue outside the batch', () => {
  const b = { list: [{ at: 1 }, { at: 2 }, { at: 3 }] };
  const target = (text) => PF.preflightSummary({}, b, { ok: false, text }, {}).issue;
  assert.equal(target('conveyor: issue 2: missing ## Cause'), 2);
  assert.equal(target('Issue 1: missing section'), 1);
  assert.equal(target('conveyor: issue @2 of the batch is over the limit'), 2);
  assert.equal(target('conveyor: planissues: issue 2: invalid mockup range'), 2);
  assert.equal(target('conveyor: mockup line 3: "Issue 2 button" is the label of no "## Controls" bullet of issue 3'), 3);
  assert.equal(target('conveyor: plan abc: @1, the umbrella, has a "Mockup lines:" line'), 1);
  assert.equal(target('conveyor: issue 4 has no Benefit line'), undefined);
  assert.equal(target('The line "Issue 1" is invalid'), undefined);
  assert.equal(target('conveyor: plan line 12: approving Issue 1 focuses the next approval'), undefined);
  assert.equal(target('the P0 finding F1 of review round 1 is open: Issue 2 has no rollback'), undefined);
});

// Bug it catches (#3607): passed preflight showed only "Ready. All issues will stay held." without a check breakdown,
// or treated stale/superseded preflight results as passed.
test('plan file currentPreflight and preflightSummary: summarizes passed checks and rejects stale or superseded results', () => {
  const mk = (at, more) => ({ at, title: `T${at}`, body: 'B', ui: false, mockupLines: null, mockupRanges: null,
    batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok', ...more });
  const single = { id: '0123456789ab', planRev: 3, batch: [mk(1)], filing: null };
  const singleBatch = PF.batchOf(single);
  const idle = plain(PF.preflightSummary(single, singleBatch, null, {}));
  assert.equal(idle.state, 'idle');
  assert.equal(idle.passed, false);
  assert.equal(idle.label, 'Run preflight');
  assert.equal(idle.pill, 'Not checked');
  const key = PF.preKey(single);
  assert.equal(PF.currentPreflight(single, { rev: 3, key: 'stale', ok: true }), null);
  assert.equal(PF.currentPreflight(single, { rev: 2, key: PF.preKey({ ...single, planRev: 2 }), ok: true }), null);
  assert.equal(PF.currentPreflight(single, { rev: 3 }), null);
  const curOk = PF.currentPreflight(single, { rev: 3, key, ok: true, text: 'OK' });
  const passedSingle = plain(PF.preflightSummary(single, singleBatch, curOk, {}));
  assert.equal(passedSingle.state, 'passed');
  assert.equal(passedSingle.passed, true);
  assert.equal(passedSingle.label, '✓ Preflight passed');
  assert.equal(passedSingle.summary, '1 issue valid · benefit stated · no visible-change approval needed · held on create');
  const curFail = PF.currentPreflight(single, { rev: 3, key, ok: false, text: 'bad' });
  const failed = plain(PF.preflightSummary(single, singleBatch, curFail, {}));
  assert.equal(failed.state, 'failed');
  assert.equal(failed.pill, 'Preflight failed');
  assert.equal(failed.tone, 'bad');
  assert.equal(failed.summary, '');
  const multi = { id: '0123456789ab', planRev: 4, batch: [mk(1), mk(2, { seen: 'change', section: 'Shows pill.' }), mk(3, { benefit: 'hold' })], filing: null };
  const multiBatch = PF.batchOf(multi);
  const mCur = PF.currentPreflight(multi, { rev: 4, key: PF.preKey(multi), ok: true });
  const awaiting = plain(PF.preflightSummary(multi, multiBatch, mCur, {}));
  assert.equal(awaiting.summary, '3 issues valid · 1 benefit hold · 1 visible change awaiting approval · all held on create');
  const approved = plain(PF.preflightSummary(multi, multiBatch, mCur, { 2: 'Shows pill.' }));
  assert.equal(approved.summary, '3 issues valid · 1 benefit hold · visible wording approved · all held on create');
  // A mismatched journal must never turn a passed preflight into a Filed chip.
  assert.equal(PF.preflightSummary({ ...single, filing: { state: 'done', issues: [] } }, singleBatch, curOk, {}).state, 'error');
});

// Bug it catches (#3607, #3903): Plan spend ($X.XX / $5.00) tooltip must explain budget cap behavior and raising the limit to continue.
test('plan actions spendTip: explains budget cap behavior under cap, at cap, unpriced, and uncapped', () => {
  const { spendTip } = ctx.window.PLAN_ACTIONS, money = (n) => '$' + n.toFixed(2);
  assert.equal(spendTip({ money }, null), '');
  assert.match(spendTip({ money }, { spent: 0.12, planusd: 5 }), /\$5\.00.*stop.*raise.*continue/i);
  assert.match(spendTip({ money }, { spent: 5, planusd: 5 }), /\$5\.00.*reached.*raise.*continue.*new plan/i);
  assert.match(spendTip({ money }, { spent: null, planusd: 5 }), /not priced.*\$5\.00/i);
  assert.match(spendTip({ money }, { spent: 1, planusd: 0 }), /No budget cap/i);
});

// Bug it catches (#3903): budget dialog default/validation must reject invalid amounts, >6 decimals, and <= spent when continuing.
test('plan actions budgetDefault and parseBudgetUsd: enforce decimal contract and spent floor', () => {
  const { budgetDefault, parseBudgetUsd } = ctx.window.PLAN_ACTIONS, money = (n) => '$' + n.toFixed(2);
  assert.equal(budgetDefault({ spent: 5.12, planusd: 5 }, true), '11');
  assert.equal(budgetDefault({ spent: 5, planusd: 5 }, true), '10');
  assert.equal(budgetDefault({ spent: 0.12, planusd: 7.5 }, false), '7.5');
  assert.equal(budgetDefault({ spent: 0.12, planusd: 0 }, false), '6');
  assert.deepEqual(plain(parseBudgetUsd('12.50', 5, true, money)), { usd: 12.5 });
  assert.deepEqual(plain(parseBudgetUsd('10.123456', 5, false, money)), { usd: 10.123456 });
  assert.match(parseBudgetUsd('0', 0, false, money).error, /\$0\.01/);
  assert.match(parseBudgetUsd('0.0001', 0, false, money).error, /\$0\.01/);
  assert.match(parseBudgetUsd('5.1234567', 0, false, money).error, /6 decimal/);
  assert.match(parseBudgetUsd('abc', 0, false, money).error, /\$0\.01/);
  assert.match(parseBudgetUsd('05', 0, false, money).error, /\$0\.01/);
  assert.match(parseBudgetUsd('5', 5, true, money).error, /above.*\$5\.00/);
  assert.match(parseBudgetUsd('4.99', 5, true, money).error, /above.*\$5\.00/);
  assert.deepEqual(plain(parseBudgetUsd('5', 5, false, money)), { usd: 5 });
});

// Bug it catches (#3611): Copy Markdown enabled without loaded rev-matched Markdown, dropped its 2-second confirmation
// or error state on redraws, failed to expire at 2 seconds or on rev change, or produced unsanitized .md filenames.
test('plan file copyMarkdownState and markdownFilename: gate missing/stale Markdown, hold 2 s status, and sanitize filenames', () => {
  const p = { id: '0123456789ab', planRev: 3, name: 'Wide Editor / Copy: Plan?' };
  const ready = { rev: 3, source: { rev: 3, markdown: '# Plan\n' } };
  assert.deepEqual(plain(PF.copyMarkdownState(null, ready, null, 1000)),
    { disabled: true, label: 'Copy Markdown', title: 'No saved plan Markdown is loaded.', markdown: null });
  assert.equal(PF.copyMarkdownState({ id: p.id }, { source: { markdown: '# Plan' } }, null, 1000).disabled, true);
  assert.deepEqual(plain(PF.copyMarkdownState(p, null, null, 1000)),
    { disabled: true, label: 'Copy Markdown', title: 'No saved plan Markdown is loaded.', markdown: null });
  assert.equal(PF.copyMarkdownState(p, { rev: 3, message: 'Reading the saved draft…' }, null, 1000).title, 'Reading the saved draft…');
  assert.equal(PF.copyMarkdownState(p, { rev: 3, message: 'Could not read this revision. Reload the page to try again.' }, null, 1000).disabled, true);
  assert.equal(PF.copyMarkdownState(p, { rev: 2, source: { rev: 2, markdown: '# Old' } }, null, 1000).disabled, true);
  assert.equal(PF.copyMarkdownState(p, { rev: 3, source: { rev: 2, markdown: '# Old' } }, null, 1000).title, 'No saved plan Markdown is loaded.');
  assert.match(PF.copyMarkdownState(p, { rev: 3, source: { rev: 3, markdown: null } }, null, 1000).title, /another plan file/);
  assert.equal(PF.copyMarkdownState(p, { rev: 3, source: { rev: 3, markdown: '  \n' } }, null, 1000).disabled, true);

  assert.deepEqual(plain(PF.copyMarkdownState(p, ready, null, 1000)),
    { disabled: false, label: 'Copy Markdown', title: '', markdown: '# Plan\n' });
  assert.deepEqual(plain(PF.copyMarkdownState(p, ready, { rev: 3, status: 'ok', until: 3000 }, 2999)),
    { disabled: false, label: '✓ Copied', title: '', markdown: '# Plan\n' });
  assert.equal(PF.copyMarkdownState(p, ready, { rev: 3, status: 'ok', until: 3000 }, 3000).label, 'Copy Markdown', 'expires at exact boundary');
  assert.equal(PF.copyMarkdownState(p, ready, { rev: 2, status: 'ok', until: 3000 }, 1500).label, 'Copy Markdown', 'ignores prior planRev copy state');
  assert.equal(PF.copyMarkdownState(p, ready, { rev: 3, status: 'constructor', until: 3000 }, 1500).label, 'Copy Markdown', 'ignores inherited status keys');
  assert.deepEqual(plain(PF.copyMarkdownState(p, ready, { rev: 3, status: 'unavailable', until: 3000 }, 1500)),
    { disabled: false, label: 'Copy unavailable', title: 'Clipboard access is not available in this browser.', markdown: '# Plan\n' });
  assert.deepEqual(plain(PF.copyMarkdownState(p, ready, { rev: 3, status: 'error', until: 3000 }, 1500)),
    { disabled: false, label: 'Copy failed', title: 'Could not copy Markdown to the clipboard.', markdown: '# Plan\n' });

  assert.equal(PF.markdownFilename(p), 'wide-editor-copy-plan.md');
  assert.equal(PF.markdownFilename({ id: p.id, name: '../etc/passwd' }), 'etc-passwd.md');
  assert.equal(PF.markdownFilename({ id: p.id, title: 'Fallback Title!' }), 'fallback-title.md');
  assert.equal(PF.markdownFilename({ id: p.id, name: '   ???   ' }), 'plan-0123456789ab.md');
  assert.equal(PF.markdownFilename({ id: p.id }), 'plan-0123456789ab.md');
  assert.equal(PF.markdownFilename({ id: '///' }), 'plan.md');
  assert.equal(PF.markdownFilename(null), 'plan.md');
  assert.equal(PF.markdownFilename({ id: p.id, name: `${'a'.repeat(63)} tail` }), `${'a'.repeat(63)}.md`, 'caps at 64 chars with no trailing hyphen');
});

// Bug it catches (#3599): #plan-bar used one amber tone for ok/bad/warn notices with no dismiss rule or viewport check,
// empty-brief validation had no pure rule for inline highlight/error, and preflightSummary lacked a running state.
test('plan notice helpers, briefValidation, and running preflightSummary return tone, dismiss, scroll, and inline feedback states', () => {
  const { barTone, barDismissible, barOffScreen } = ctx.window.PLAN_ACTIONS;
  const { briefValidation } = ctx.window.PLAN_START;
  assert.equal(barTone({ note: null }), null);
  assert.equal(barTone({ busy: true }), 'info', 'working alone must not show a warning');
  assert.equal(barTone({ note: { tone: 'info' } }), 'info');
  assert.equal(barTone({ busy: true, note: { tone: 'bad' } }), 'bad', 'working must not mask a failure');
  assert.equal(barTone({ note: { tone: 'ok', word: 'started', text: 'Started' } }), 'ok');
  assert.equal(barTone({ note: { tone: 'bad', word: 'refused', text: 'Bad' } }), 'bad');
  assert.equal(barTone({ note: { tone: 'warn', word: 'not kept', text: 'Warn' } }), 'warn');
  assert.equal(barTone({ note: { tone: 'other', word: 'note', text: 'Fallback' } }), 'warn');
  assert.equal(barDismissible({ note: { tone: 'bad' }, busy: false }), true);
  assert.equal(barDismissible({ note: { tone: 'ok' }, busy: false }), true);
  assert.equal(barDismissible({ note: { tone: 'ok' }, busy: true }), false);
  assert.equal(barDismissible({ note: null, busy: false }), false);
  assert.equal(barOffScreen({ top: -40, bottom: -10 }, 800), true);
  assert.equal(barOffScreen({ top: 760, bottom: 820 }, 800), true);
  assert.equal(barOffScreen({ top: 20, bottom: 72 }, 800), false);
  assert.equal(barOffScreen({ top: 0, bottom: 0 }, 800), false);
  assert.equal(barOffScreen(null, 800), false);
  assert.deepEqual(plain(briefValidation({ source: 'prompt', brief: '', briefTouched: false, startError: '' })),
    { invalid: false, error: '' });
  assert.deepEqual(plain(briefValidation({ source: 'prompt', brief: '   \n ', briefTouched: false, startError: '' })),
    { invalid: true, error: 'Write a plan brief before starting.' });
  assert.deepEqual(plain(briefValidation({ source: 'prompt', brief: '', briefTouched: true, startError: '' })),
    { invalid: true, error: 'Write a plan brief before starting.' });
  assert.deepEqual(plain(briefValidation({ source: 'prompt', brief: '', briefTouched: true, startError: '' }, { running: true })),
    { invalid: false, error: '' });
  assert.deepEqual(plain(briefValidation({ source: 'prompt', brief: 'Build it', briefTouched: true, startError: '' })),
    { invalid: false, error: '' });
  assert.deepEqual(plain(briefValidation({ source: 'issue', brief: '', briefTouched: true, startError: 'Pick an issue.' })),
    { invalid: false, error: 'Pick an issue.' });
  const single = { id: '0123456789ab', planRev: 3, batch: [{ at: 1, title: 'T1', body: 'B', ui: false, mockupLines: null, mockupRanges: null,
    batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok' }], filing: null };
  const running = plain(PF.preflightSummary(single, PF.batchOf(single), null, {}, true));
  assert.equal(running.state, 'running');
  assert.equal(running.passed, false);
  assert.equal(running.label, 'Running preflight…');
});

// Bug it catches (#3608 D1): Antigravity models with embedded effort suffixes (gemini-4-neon-high, claude-opus-5-5-medium)
// were not detected, letting planSeatMove/planSeatSent drift to a contradictory effort; or non-Antigravity models such as
// OpenCode qwen/qwen-max were misclassified as encoding effort.
test('modelEncodesEffort, planSeatMove and planSeatSent: sync embedded Antigravity effort and leave suffix-free models enabled', () => {
  for (const [m, want] of [['gemini-4-neon-low', 'low'], ['claude-opus-5-5-medium', 'medium'],
    ['gemini-4-neon-high', 'high'], ['gemini-4-neon-xhigh', 'xhigh'], ['claude-opus-5-5-max', 'max'],
    [' gemini-4-neon-high ', 'high']]) {
    assert.equal(CT.modelEncodesEffort('antigravity', m), want, m);
  }
  for (const [cli, m] of [['antigravity', 'gemini-3.1-pro'], ['antigravity', '-high'], ['antigravity', ''],
    ['claude', 'claude-opus-5-5'], ['claude', 'claude-opus-5-5-medium'], ['codex', 'gpt-6.2-sol'],
    ['opencode', 'qwen/qwen-max'], ['opencode', 'opencode:qwen/qwen-max'], [null, null]]) {
    assert.equal(CT.modelEncodesEffort(cli, m), null, `${cli}:${m}`);
  }
  const role = {
    clis: {
      claude: { models: ['claude-opus-5-5'], efforts: ['low', 'high'] },
      antigravity: { models: ['gemini-4-neon-high', 'gemini-4-neon-medium', 'gemini-3.1-pro'], efforts: ['low', 'medium', 'high', 'xhigh'] },
    },
    modelEfforts: { 'gemini-4-neon-high': ['low', 'medium', 'high'], 'gemini-4-neon-medium': ['low', 'medium', 'high'], 'gemini-3.1-pro': ['low', 'medium', 'high'] },
  };
  const fromClaude = CT.planSeatMove(role, { cli: 'claude', model: 'claude-opus-5-5', effort: 'low' }, { cli: 'antigravity' });
  assert.deepEqual(plain(fromClaude), { cli: 'antigravity', model: 'gemini-4-neon-high', effort: 'high', other: false });
  assert.equal(CT.planSeatMove(role, fromClaude, { model: 'gemini-4-neon-medium' }).effort, 'medium');
  assert.equal(CT.planSeatMove(role, fromClaude, { effort: 'low' }).effort, 'high', 'embedded suffix cannot drift on effort change');
  const unsuffixed = CT.planSeatMove(role, fromClaude, { model: 'gemini-3.1-pro' });
  assert.equal(CT.planSeatMove(role, unsuffixed, { effort: 'low' }).effort, 'low', 'suffix-free model keeps independent effort');
  assert.deepEqual(plain(CT.planSeatSent({ cli: 'antigravity', model: 'gemini-4-neon-high', effort: 'low' }, role, 'Planner', 'start').seat),
    { cli: 'antigravity', model: 'gemini-4-neon-high', effort: 'high' }, 'stale mismatched effort normalizes to embedded suffix');
  assert.deepEqual(plain(CT.planEffortLock({ cli: 'antigravity', model: 'gemini-4-neon-high' }, ['low', 'high'])),
    { effort: 'high', title: 'Effort (high) is set by the selected model.' });
  assert.equal(CT.planEffortLock({ cli: 'antigravity', model: 'gemini-4-neon-high' }, ['low']), null);
  assert.equal(CT.planEffortLock({ cli: 'antigravity', model: 'gemini-3.1-pro' }, ['low', 'high']), null);
});

// Bug it catches (#3608 D1/D2): formatPricePerMillion crashed on null seat, ignored pack overrides or Antigravity
// base-model prices, or failed to return "No price (not listed)" for unlisted models.
test('PLAN_START.formatPricePerMillion: formats built-in, override, Antigravity, unlisted and missing-data pricing purely from data', () => {
  let rpInit = null;
  const startCtx = { window: { CT_SHELL: CT, DASH_APP: { part: (name, fn) => { if (name === 'rules-prices') rpInit = fn; } } } };
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/rules-prices.js', import.meta.url), 'utf8'), startCtx);
  rpInit({ ROLES: ['builder', 'reviewer', 'judge'], S: { priceSaved: new Map(), d: null, read: null },
    num: (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null), list: (v) => (Array.isArray(v) ? v : []), ctl: () => ({}) });
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-start.js', import.meta.url), 'utf8'), startCtx);
  const { formatPricePerMillion } = startCtx.window.PLAN_START;
  const rate = (model, input, output) => ({ model, input, output, cacheRead: input / 10 });
  const d = { repo: 'sample', prices: {
    builtIn: [rate('claude-opus-5-5', 4, 20), rate('gemini-4-neon', 3, 15)],
    aliases: {}, names: {}, seen: [], missing: [],
    overrides: { 'claude-opus-5-5': { input: 5, output: 25, cacheRead: 0.5 }, 'opencode:prov/m-2': { input: 1, output: 2, cacheRead: 0.1 } },
  } };
  assert.equal(formatPricePerMillion(d, { cli: 'claude', model: 'claude-opus-5-5' }), '$5 / $25 per 1M', 'pack override wins');
  assert.equal(formatPricePerMillion(d, { cli: 'antigravity', model: 'gemini-4-neon-high' }), '$3 / $15 per 1M', 'Antigravity slug prices via base model');
  assert.equal(formatPricePerMillion(d, { cli: 'opencode', model: 'prov/m-2' }), '$1 / $2 per 1M', 'OpenCode bare model prices via opencode: ID');
  assert.equal(formatPricePerMillion(d, { cli: 'claude', model: 'claude-sonnet-5-5' }), 'No price (not listed)');
  assert.equal(formatPricePerMillion(d, { cli: 'opencode', model: 'prov/unpriced' }), 'No price (not listed)');
  for (const [data, seat] of [[null, { cli: 'claude', model: 'claude-opus-5-5' }], [{}, { cli: 'claude', model: 'claude-opus-5-5' }],
    [d, null], [d, { cli: 'claude', model: '  ' }]]) {
    assert.equal(formatPricePerMillion(data, seat), null);
  }
});

// Bug it catches: sendChoicesHelp only took ready (false when bad > 0), so a plan with unreadable decisions told
// the user to pick every decision first instead of naming the unreadable decisions.
test('plan decisions sendChoicesHelp names unreadable decisions instead of asking to pick every decision', () => {
  const D = rvCtx.window.PLAN_DEC;
  assert.equal(D.sendChoicesHelp(false, 1), 'Cannot send choices while 1 decision of the plan could not be read.');
  assert.equal(D.sendChoicesHelp(false, 2), 'Cannot send choices while 2 decisions of the plan could not be read.');
  assert.equal(D.sendChoicesHelp(true, 1), 'Cannot send choices while 1 decision of the plan could not be read.');
  assert.match(D.sendChoicesHelp(false, 0), /Pick every decision first/);
  assert.match(D.sendChoicesHelp(true, 0), /follow-up questions before drafting/);
});

// Bug it catches (#3606): Plan duplicated the shell scope chip's project picker when All projects was active, and
// repeated the active Planner seat across header, banner, and document even when the recorded seat matched.
test('planShowLocalPicker and planSameSeat hide duplicate pickers and matching seat badges', () => {
  assert.equal(CT.planShowLocalPicker(['a'], false), false);
  assert.equal(CT.planShowLocalPicker(['a', 'b'], true), false,
    'omits local picker when the shell scope chip is shown');
  assert.equal(CT.planShowLocalPicker(['a', 'b'], false), true,
    'shows local picker with 2+ repos when the shell scope chip is not shown');
  assert.equal(CT.planShowLocalPicker([], false), false);
  assert.equal(CT.planShowLocalPicker(null, false), false);
  assert.equal(CT.planShowLocalPicker(['a', ''], false), false);

  const claude = { cli: 'claude', model: 'claude-opus-5-5', effort: 'high' };
  assert.equal(CT.planSameSeat(claude, { ...claude }), true);
  assert.equal(CT.planSameSeat(claude, { ...claude, effort: 'medium' }), false);
  assert.equal(CT.planSameSeat(claude, { ...claude, model: 'claude-sonnet-5-5' }), false);
  assert.equal(CT.planSameSeat(claude, { ...claude, cli: 'codex' }), false);
  assert.equal(CT.planSameSeat(
    { cli: 'opencode', model: 'opencode:deepseek/deepseek-r1', effort: 'high' },
    { cli: 'opencode', model: 'deepseek/deepseek-r1', effort: 'high' },
  ), true, 'normalizes opencode: model prefix when comparing seats');
  assert.equal(CT.planSameSeat(claude, null), false);
  assert.equal(CT.planSameSeat(null, claude), false);
});

// Bug it catches (#3611): Plan keyboard helpers misclassified modified/composing Enter or Arrow keys, failed to map
// Alt+1..Alt+8 by layout-independent e.code, or wrapped/crashed when stepping decisions at bounds or with stale/empty lists.
test('PLAN_STATE.isSubmitKey and PLAN_DEC decisionKeyAction / activeOf / prevOf / nextOf: classify shortcuts and clamp decision steps', () => {
  const { isSubmitKey } = ctx.window.PLAN_STATE;
  const { decisionKeyAction, activeOf, prevOf, nextOf } = rvCtx.window.PLAN_DEC;

  assert.equal(isSubmitKey({ key: 'Enter', metaKey: true }), true);
  assert.equal(isSubmitKey({ key: 'Enter', ctrlKey: true }), true);
  assert.equal(isSubmitKey({ key: 'Enter' }), false, 'plain Enter does not submit');
  assert.equal(isSubmitKey({ key: 'Enter', metaKey: true, shiftKey: true }), false);
  assert.equal(isSubmitKey({ key: 'Enter', ctrlKey: true, altKey: true }), false);
  assert.equal(isSubmitKey({ key: 'Enter', ctrlKey: true, isComposing: true }), false);
  assert.equal(isSubmitKey({ key: 'Enter', ctrlKey: true, defaultPrevented: true }), false);
  assert.equal(isSubmitKey({ key: 'a', metaKey: true }), false);
  assert.equal(isSubmitKey(null), false);

  assert.deepEqual(plain(decisionKeyAction({ code: 'Digit1', altKey: true, key: '¡' })), { kind: 'pick', option: 'A' });
  assert.deepEqual(plain(decisionKeyAction({ code: 'Digit8', altKey: true })), { kind: 'pick', option: 'H' });
  assert.equal(decisionKeyAction({ code: 'Digit9', altKey: true }), null);
  assert.equal(decisionKeyAction({ code: 'Digit1', altKey: true, ctrlKey: true }), null);
  assert.equal(decisionKeyAction({ code: 'Digit1', altKey: true, metaKey: true }), null);
  assert.deepEqual(plain(decisionKeyAction({ key: 'ArrowLeft' })), { kind: 'step', delta: -1 });
  assert.deepEqual(plain(decisionKeyAction({ key: 'ArrowRight' })), { kind: 'step', delta: 1 });
  assert.equal(decisionKeyAction({ key: 'ArrowRight', shiftKey: true }), null);
  assert.equal(decisionKeyAction({ key: 'ArrowLeft', altKey: true }), null);
  assert.equal(decisionKeyAction({ key: 'ArrowRight', ctrlKey: true }), null);
  assert.equal(decisionKeyAction({ key: 'ArrowRight', metaKey: true }), null);
  assert.equal(decisionKeyAction({ key: 'ArrowRight', isComposing: true }), null);
  assert.equal(decisionKeyAction({ key: 'ArrowRight', defaultPrevented: true }), null);
  assert.equal(decisionKeyAction(null), null);

  const list = [{ id: 'D-01' }, { id: 'D-02' }, { id: 'D-03' }];
  const step = (items, active, delta) => (delta < 0 ? prevOf : nextOf)(items, activeOf({ active }, items));
  assert.equal(step(list, 'D-01', -1), undefined, 'clamps before first decision');
  assert.equal(step(list, 'D-01', 1).id, 'D-02');
  assert.equal(step(list, 'D-02', -1).id, 'D-01');
  assert.equal(step(list, 'D-02', 1).id, 'D-03');
  assert.equal(step(list, 'D-03', 1), undefined, 'clamps past last decision');
  assert.equal(step(list, '', 1).id, 'D-02', 'empty activeId defaults to first decision');
  assert.equal(step(list, 'stale', 1).id, 'D-02', 'stale activeId defaults to first decision');
  assert.equal(step(list, 'stale', -1), undefined);
  assert.equal(step([{ id: 'D-01' }], 'D-01', 1), undefined, 'single decision does not step');
  assert.equal(step([], 'D-01', 1), undefined);
});

// Bug it catches (#3610, #3899): start/chat/draft runs lacked a pure activity formatter and event-list builder,
// earlier tool rows shadowed thinking/writing phases and live recent rows were capped at 5 instead of 15, and
// live->idle completion transitions (including draftRun on chat kind, review rounds, and excluding stops/trash) were undetected.
test('planActivitySummary, planActivityItems and planCompletedRuns format live activity and detect completion transitions', () => {
  // planActivitySummary: start/chat/draft shape and mockup shape, plus empty/malformed inputs.
  assert.equal(CT.planActivitySummary(null), '');
  assert.equal(CT.planActivitySummary({ activity: { phase: 'starting', reads: 0, recent: [] } }), '');
  assert.equal(CT.planActivitySummary({ activity: { phase: 'reading', reads: 1, recent: ['Reading a.js'] } }), 'Reading a.js · 1 read');
  assert.equal(CT.planActivitySummary({ activity: { phase: 'reading', reads: 12, recent: ['Searching foo', 'Reading plan-file.js'] } }),
    'Reading plan-file.js · 12 reads');
  assert.equal(CT.planActivitySummary({ activity: { phase: 'thinking', reads: 3, recent: [] } }), 'Thinking · 3 reads');
  // Thinking and writing phases must not be shadowed by earlier tool or thinking entries in recent.
  assert.equal(CT.planActivitySummary({ activity: { phase: 'thinking', reads: 3, recent: ['Reading a.js'] } }), 'Thinking · 3 reads');
  assert.equal(CT.planActivitySummary({ activity: { phase: 'thinking', reads: 3, recent: ['Reading a.js', 'Thinking: Checking plan state'] } }),
    'Thinking: Checking plan state · 3 reads');
  assert.equal(CT.planActivitySummary({ activity: { phase: 'thinking', reads: 2, recent: ['Drafting options'] } }), 'Thinking · 2 reads');
  assert.equal(CT.planActivitySummary({ activity: { phase: 'writing', reads: 0, recent: [] } }), 'Writing answer');
  for (const stale of ['Reading a.js', 'Searching foo', 'Running rg foo', 'Listing src', 'Editing a.js', 'Thinking: Checking plan state']) {
    assert.equal(CT.planActivitySummary({ activity: { phase: 'writing', reads: 4, recent: [stale] } }),
      'Writing answer · 4 reads', `phase=writing should replace stale entry: ${stale}`);
  }
  assert.equal(CT.planActivitySummary({ activity: { phase: 'writing', reads: 4, recent: ['Reading a.js', 'Drafting decisions'] } }),
    'Drafting decisions · 4 reads');
  assert.equal(CT.planActivitySummary({ activity: { reads: 2, files: ['a.txt', 'b.txt'] } }), 'Reading b.txt · 2 reads');
  assert.equal(CT.planActivitySummary({ activity: { reads: 0, files: [] } }), '');

  // planActivityItems: merges start/saved/note events with recent activity, skips text/end, bounds list.
  const events = [
    { run: 2, kind: 'start', time: '2026-12-16T10:00:00Z', cli: 'claude', model: 'claude-opus-5-5', effort: 'high', sharedAccount: true },
    { run: 2, kind: 'text', time: '2026-12-16T10:00:05Z', text: 'huge markdown body ignored' },
    { run: 2, kind: 'saved', time: '2026-12-16T10:00:10Z', artifact: 'decision/D-01' },
    { run: 2, kind: 'note', time: '2026-12-16T10:00:12Z', level: 'error', text: 'Skipped invalid block' },
    { run: 2, kind: 'end', time: '2026-12-16T10:00:15Z', state: 'done' },
  ];
  const items = plain(CT.planActivityItems({ activity: { phase: 'reading', reads: 2, recent: ['Reading plan-file.js'] } }, events));
  assert.deepEqual(items.map((x) => [x.kind, x.label, x.detail]), [
    ['start', 'Start', 'claude · claude-opus-5-5 · high · shared account'],
    ['saved', 'Saved', 'decision/D-01'],
    ['note', 'Warning', 'Skipped invalid block'],
    ['activity', 'Activity', 'Reading plan-file.js'],
  ]);
  const many = Array.from({ length: 30 }, (_, i) => ({ kind: 'saved', artifact: `decision/D-${i}` }));
  assert.equal(CT.planActivityItems({ activity: { recent: ['Step A'] } }, many).length, 20, 'capped to 20 entries');
  // Bug it catches (#3899): drawer sliced live recent rows to 5 even though planActivityItems allows 20 total.
  const recent18 = Array.from({ length: 18 }, (_, i) => `Step ${i + 1}`);
  const live15 = plain(CT.planActivityItems({ activity: { recent: recent18 } }, []));
  assert.deepEqual(live15.map((x) => x.detail), recent18.slice(-15), 'retains last 15 live recent rows');
  const events10 = Array.from({ length: 10 }, (_, i) => ({ kind: 'saved', artifact: `decision/D-${i + 1}` }));
  const mixed = plain(CT.planActivityItems({ activity: { recent: recent18 } }, events10));
  assert.equal(mixed.length, 20, 'combined events + 15 live rows capped to 20');
  assert.deepEqual(mixed.slice(0, 5).map((x) => x.detail), ['decision/D-6', 'decision/D-7', 'decision/D-8', 'decision/D-9', 'decision/D-10']);
  assert.deepEqual(mixed.slice(5).map((x) => x.detail), recent18.slice(-15));

  // planCompletedRuns: detects start/chat/draft/mockup/review completions, ignores manual stops, trash, and unchanged plans.
  const base = { id: '0123456789ab', name: 'Live feed', run: 2, state: 'running', live: { kind: 'start', run: 2 } };
  const draftPrev = { id: 'fedcba987654', title: 'Draft plan', run: 3, draftRun: 3, state: 'running', live: { kind: 'chat', run: 3 } };
  // Repairs used to open Decisions and announce a chat instead of the draft.
  const repair = { ...draftPrev, draftRun: 2, repairRun: 3 };
  assert.equal(CT.planRunLabel(repair.live, repair), CT.planRunLabel(draftPrev.live, draftPrev));
  assert.equal(CT.planCompletedRuns([repair], [{ ...repair, state: 'done', live: null }])[0].kind, 'draft');
  const stopPrev = { id: 'aaaaaaaaaaaa', title: 'Stopped', run: 1, state: 'running', live: { kind: 'chat', run: 1 } };
  const revPrev = { id: 'bbbbbbbbbbbb', title: 'Reviewed', run: 1, state: 'done', round: { round: 2, state: 'running' } };
  // Older zero-answer rounds were saved as done and could announce a successful review.
  const legacy = { ...revPrev, round: { round: 2, state: 'done', consensus: { ok: 0 }, key: { planRev: 1 }, seats: [] } };
  assert.equal(RV.roundOf(legacy).round.state, 'failed');
  const [notice] = CT.planCompletedRuns([revPrev], [legacy]);
  assert.equal(notice.tone, 'bad');
  assert.match(notice.message, /review failed/);
  const trashPrev = { id: 'cccccccccccc', title: 'Trashed', run: 1, state: 'running', live: { kind: 'start', run: 1 } };
  const doneList = [
    { ...base, state: 'done', live: null },
    { ...draftPrev, state: 'done', live: null },
    { ...stopPrev, state: 'stopped', live: null },
    { ...revPrev, round: { round: 2, state: 'done' } },
    { ...trashPrev, state: 'done', live: null, deletedAt: '2026-12-16T10:05:00Z' },
  ];
  assert.deepEqual(plain(CT.planCompletedRuns([base, draftPrev, stopPrev, revPrev, trashPrev], doneList)), [
    { id: base.id, run: 2, kind: 'start', state: 'done', title: 'Live feed', tone: 'ok', message: 'Plan "Live feed" decisions ready', stage: 2 },
    { id: draftPrev.id, run: 3, kind: 'draft', state: 'done', title: 'Draft plan', tone: 'ok', message: 'Plan "Draft plan" draft ready', stage: 'document' },
    { id: revPrev.id, run: 2, kind: 'review', state: 'done', title: 'Reviewed', tone: 'ok', message: 'Plan "Reviewed" review ready', stage: 'document' },
  ]);
  assert.deepEqual(plain(CT.planCompletedRuns([base], [{ ...base, state: 'failed', live: null }])), [
    { id: base.id, run: 2, kind: 'start', state: 'failed', title: 'Live feed', tone: 'bad', message: 'Plan "Live feed" run failed', stage: 2 },
  ]);
  assert.deepEqual(plain(CT.planCompletedRuns(null, doneList)), []);
  assert.deepEqual(plain(CT.planCompletedRuns([], [])), []);
});

// Bug it catches (#3608 D3, E1, E2): paidActionHint and moreText quoted planner runUsd for review actions instead of
// seatUsd, left stale runUsd in + 4 More's tooltip after reseating, or failed to normalize OpenCode and Antigravity IDs.
test('PLAN_START.paidActionHint and PLAN_DEC.moreText: price planner runs from runUsd, reviews from seatUsd, and drop stale estimates on reseat', () => {
  const { paidActionHint } = ctx.window.PLAN_START, D = rvCtx.window.PLAN_DEC;
  const moneyCtx = { money: (v, est) => `${est ? '~' : ''}$${v.toFixed(2)}` };
  assert.equal(paidActionHint(moneyCtx, { runUsd: 0.08 }, null), '~$0.08');
  assert.equal(paidActionHint(moneyCtx, { runUsd: 0 }, null), '~$0.00');
  const plan = {
    cli: 'claude', model: 'claude-opus-5-5', effort: 'high', runUsd: 0.12,
    seatUsd: [
      { cli: 'codex', model: 'gpt-6.1-sol', effort: 'medium', usd: 0.3, n: 2 },
      { cli: 'claude', model: 'claude-opus-5-5', effort: 'high', usd: 1.2, n: 1 },
      { cli: 'opencode', model: 'opencode:prov/m-2', effort: 'high', usd: 0.25, n: 1 },
      { cli: 'antigravity', model: 'gemini-4-neon-high', effort: 'high', usd: 0.45, n: 1 },
    ],
  };
  const same = { cli: 'claude', model: 'claude-opus-5-5', effort: 'high' };
  const reseated = { cli: 'claude', model: 'claude-opus-5-5', effort: 'medium' };
  assert.equal(paidActionHint(moneyCtx, plan, same), '~$0.12');
  assert.equal(paidActionHint(moneyCtx, { cli: 'opencode', model: 'opencode:prov/m-2', effort: 'high', runUsd: 0.05 },
    { cli: 'opencode', model: 'prov/m-2', effort: 'high' }), '~$0.05', 'normalizes OpenCode prefix');
  assert.equal(paidActionHint(moneyCtx, { cli: 'antigravity', model: 'gemini-4-neon-high', effort: 'high', runUsd: 0.09 },
    { cli: 'antigravity', model: 'gemini-4-neon-high', effort: 'low' }), '~$0.09', 'normalizes embedded Antigravity effort');
  assert.equal(paidActionHint(moneyCtx, plan, { cli: 'codex', model: 'gpt-6.1-sol', effort: 'high' }), 'Paid run', 'different CLI drops stale runUsd');
  assert.equal(paidActionHint(moneyCtx, plan, { cli: 'claude', model: 'claude-sonnet-5-5', effort: 'high' }), 'Paid run', 'different model drops stale runUsd');
  assert.equal(paidActionHint(moneyCtx, plan, reseated), 'Paid run', 'different effort drops stale runUsd');
  assert.equal(paidActionHint(moneyCtx, plan, { cli: 'claude', model: '', effort: 'high' }), 'Paid run', 'unpicked model drops stale runUsd');
  assert.equal(D.moreText(moneyCtx, null, plan, same), 'Generate 4 more options with the planner (paid run, ~$0.12)');
  assert.equal(D.moreText(moneyCtx, null, plan, reseated), 'Generate 4 more options with the planner (paid run)', 'moreText drops stale runUsd after reseat');
  assert.equal(D.moreUsd([{ role: 'assistant', usd: 0.08 }], { cli: 'claude', model: 'claude-opus-5-5', effort: 'high' }, reseated), null, 'legacy talk estimate drops after reseat');
  assert.equal(paidActionHint(moneyCtx, plan, same, 'review'), '~$1.20', 'review uses seatUsd, never planner runUsd');
  assert.equal(paidActionHint(moneyCtx, plan, { cli: 'codex', model: 'gpt-6.1-sol', effort: 'medium' }, 'review'), '~$0.30');
  assert.equal(paidActionHint(moneyCtx, plan, { cli: 'opencode', model: 'prov/m-2', effort: 'high' }, 'review'), '~$0.25', 'review normalizes OpenCode prefix');
  assert.equal(paidActionHint(moneyCtx, plan, { cli: 'antigravity', model: 'gemini-4-neon-high', effort: 'low' }, 'review'), '~$0.45', 'review normalizes Antigravity effort');
  assert.equal(paidActionHint(moneyCtx, plan, reseated, 'review'), 'Paid run', 'unmatched review seat falls back to Paid run');
  assert.equal(paidActionHint(moneyCtx, { ...plan, seatUsd: [] }, same, 'review'), 'Paid run', 'empty seatUsd never falls back to runUsd');
  assert.equal(paidActionHint(moneyCtx, plan, { cli: 'claude', model: '', effort: 'high' }, 'review'), 'Paid run', 'incomplete review seat returns Paid run');
  assert.equal(paidActionHint(moneyCtx, { seatUsd: [{ ...same, usd: -1 }] }, same, 'review'), 'Paid run', 'negative seatUsd returns Paid run');
  for (const [p, s] of [[null, same], [{}, null], [{ runUsd: null }, null], [{ runUsd: -0.01 }, null],
    [{ runUsd: Number.NaN }, null], [{ runUsd: Number.POSITIVE_INFINITY }, null], [{ runUsd: '0.08' }, null]]) {
    assert.equal(paidActionHint(moneyCtx, p, s), 'Paid run');
  }
});

// Bug it catches (review E4 of #3600): the render key read only data-theme, missing OS prefers-color-scheme under the
// default "system" theme (no data-theme attribute), so preview iframes kept the old color-scheme after an OS switch.
test('PLAN_DEC.previewTheme: resolves explicit data-theme and system prefers-color-scheme identically for preview and renderKey', () => {
  const { previewTheme } = rvCtx.window.PLAN_DEC;
  const mm = (dark) => (q) => ({ matches: dark && q === '(prefers-color-scheme: dark)' });
  assert.equal(previewTheme({ dataset: {} }, mm(false)), 'light', 'system theme follows light OS');
  assert.equal(previewTheme({ dataset: {} }, mm(true)), 'dark', 'system theme follows dark OS');
  assert.equal(previewTheme({ dataset: { theme: 'light' } }, mm(true)), 'light', 'explicit light overrides dark OS');
  assert.equal(previewTheme({ dataset: { theme: 'dark' } }, mm(false)), 'dark', 'explicit dark overrides light OS');
  assert.equal(previewTheme({ dataset: {} }, null), 'light', 'missing matchMedia defaults to light');
});

// Bug it catches (#3891 D1): planStartGate allowed Start under All projects without a chosen project, or
// briefValidation falsely marked a brief invalid with the missing-project message or stopped flagging a
// blank brief when the gate's message wording changed.
test('planStartGate and briefValidation require a chosen project and key off gate reason', () => {
  const { briefValidation } = ctx.window.PLAN_START;
  const dr = { source: 'prompt', brief: 'Build filters', briefTouched: true, startError: '', shots: [] };
  const gated = CT.planStartGate(dr, { needProject: true, project: '' });
  assert.deepEqual(plain(gated), { disabled: true, reason: 'project', title: 'Choose a project before starting.' });
  assert.deepEqual(plain(briefValidation(dr, { needProject: true, project: '' }, gated)),
    { invalid: false, error: '' });
  assert.deepEqual(plain(briefValidation({ ...dr, brief: '' }, { needProject: true, project: '' }, gated)),
    { invalid: false, error: '' });
  const reworded = { disabled: true, reason: 'brief', title: 'Custom brief prompt.' };
  assert.deepEqual(plain(briefValidation({ ...dr, brief: '' }, {}, reworded)),
    { invalid: true, error: 'Custom brief prompt.' });
  assert.deepEqual(plain(CT.planStartGate(dr, { needProject: true, project: 'widgetshop' })),
    { disabled: false, reason: '', title: '' });
});

// Bug it catches (#3891): a plan header hid which project record owned the plan, or failed to keep an open plan visible
// and marked when its project disappeared from the host file's repo list in a real server snapshot.
test('PLAN_ACTIONS.projectChip and resolveView: flag projects removed from the host file and keep open plans visible', () => {
  const { projectChip, hostMissing, resolveView } = ctx.window.PLAN_ACTIONS;
  assert.deepEqual(plain(projectChip('Workshop', ['Workshop', 'Studio'])), { text: 'Workshop', missing: false });
  assert.deepEqual(plain(projectChip('Studio', ['Workshop'])), { text: 'Studio (not on this Board)', missing: true });
  assert.deepEqual(plain(projectChip('Workshop', [])), { text: 'Workshop (not on this Board)', missing: true });
  assert.deepEqual(plain(projectChip('sample', null)), { text: 'sample', missing: false });
  assert.deepEqual(plain(projectChip('sample', undefined)), { text: 'sample', missing: false });
  assert.equal(projectChip('', ['Workshop']), null);
  assert.equal(projectChip(null, ['Workshop']), null);
  assert.equal(hostMissing('Studio', ['Workshop']), true);
  assert.equal(hostMissing('Workshop', ['Workshop']), false);
  assert.equal(hostMissing('Workshop', null), false);

  const studioRules = { repo: 'Studio' }, workshopRules = { repo: 'Workshop' };
  const prev = { repo: 'Studio', global: 'Workshop', d: studioRules };
  // Real server shape after removing Studio: repo ('Workshop') is in repos (['Workshop']).
  const removed = { repo: 'Workshop', repos: ['Workshop'], others: {} };
  const kept = resolveView(prev, removed, 'Workshop', null, { sameEl: true, hasOpenPlan: true, steering: false });
  assert.equal(kept.keep, true);
  assert.equal(kept.repo, 'Studio');
  assert.equal(kept.d, studioRules, 'keeps the removed project own rules instead of borrowing Workshop');
  assert.deepEqual(plain(kept.hostRepos), ['Workshop']);
  assert.equal(kept.missingHost, true);

  // Without an open plan, Plan falls back to the Board project as before.
  const fellBack = resolveView(prev, removed, 'Workshop', null, { sameEl: true, hasOpenPlan: false, steering: false });
  assert.equal(fellBack.keep, false);
  assert.equal(fellBack.repo, 'Workshop');
  assert.equal(fellBack.missingHost, false);

  // Explicit choice switches away from the removed project.
  const switched = resolveView(prev, removed, 'Workshop', 'Workshop', { sameEl: true, hasOpenPlan: true, steering: false });
  assert.equal(switched.keep, false);
  assert.equal(switched.repo, 'Workshop');
  assert.equal(switched.missingHost, false);

  // Global/steered project replaced by another project still keeps its open plan visible (even while steering).
  const prevGlobal = { repo: 'Workshop', global: 'Workshop', d: workshopRules };
  const replaced = { repo: 'Studio', repos: ['Studio'], others: {} };
  const keptGlobal = resolveView(prevGlobal, replaced, 'Studio', null, { sameEl: true, hasOpenPlan: true, steering: true });
  assert.equal(keptGlobal.keep, true);
  assert.equal(keptGlobal.repo, 'Workshop');
  assert.equal(keptGlobal.d, workshopRules);
  assert.equal(keptGlobal.missingHost, true);

  // Last project removed from host file (global null, repos []).
  const empty = resolveView(prevGlobal, { repo: null, repos: [], others: {} }, null, null, { sameEl: true, hasOpenPlan: true, steering: true });
  assert.equal(empty.keep, true);
  assert.equal(empty.repo, 'Workshop');
  assert.deepEqual(plain(empty.hostRepos), []);
  assert.equal(empty.missingHost, true);

  // Project re-added to host file resumes live rules and clears missingHost.
  const newStudio = { repo: 'Studio', updated: true };
  const restored = resolveView(
    { ...prev, missingHost: true },
    { repo: 'Workshop', repos: ['Workshop', 'Studio'], others: { Studio: newStudio } },
    'Workshop', null, { sameEl: true, hasOpenPlan: true, steering: false },
  );
  assert.equal(restored.keep, false);
  assert.equal(restored.repo, 'Studio');
  assert.equal(restored.d, newStudio);
  assert.equal(restored.missingHost, false);

  const pageCtx = {
    window: { CT_SHELL: CT, DASH_TRACKER, PLAN_STATE: { draftOf: () => ({}), readOf: () => ({}), fresh: {} }, PLAN_ACTIONS: { tick() {} }, DASH_APP: { panel() {} } },
    document: { addEventListener() {} },
  };
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-page.js', import.meta.url), 'utf8'), pageCtx);
  const { renderKey } = pageCtx.window.PLAN_PAGE;
  const plan = { id: '0123456789ab', planRev: 1, state: 'done', run: 1, spent: 0, planusd: 5, live: null, decisions: [], round: null, filing: null };
  const base = {
    repo: 'Studio', repos: ['Workshop', 'Studio'], hostRepos: ['Workshop', 'Studio'],
    dr: { screen: 'work', open: plan.id, sections: { [plan.id]: 2 }, busy: false, armed: null, note: null, dec: {} },
    r: { list: [plan], failed: null, readOnly: false }, plan, selected: plan,
  };
  assert.notEqual(renderKey({ ...base, hostRepos: ['Workshop'] }), renderKey(base), 'hostRepos change updates renderKey');
});

// Bug it catches (#3891): Move to… stayed enabled for filed, running, missing-host, or single-project plans, or listed the current project.
test('PLAN_ACTIONS.otherProjects and moveState gate moving plans between projects', () => {
  const { otherProjects, moveState } = ctx.window.PLAN_ACTIONS;
  assert.deepEqual(plain(otherProjects('Workshop', ['Workshop', 'Studio', 'Lab'])), ['Studio', 'Lab']);
  assert.deepEqual(plain(otherProjects('Workshop', ['Workshop'])), []);
  assert.deepEqual(plain(otherProjects('Workshop', null)), []);

  const idle = { id: '0123456789ab', state: 'done', planRev: 2 };
  assert.deepEqual(plain(moveState(idle, 'Workshop', ['Workshop', 'Studio'])), {
    disabled: false, title: 'Move this plan to another project', targets: ['Studio'],
  });
  assert.equal(moveState(idle, 'Workshop', ['Workshop']).disabled, true, 'single project disables move');
  assert.equal(moveState(idle, 'Studio', ['Workshop']).disabled, true, 'project removed from host disables move');
  assert.equal(moveState({ ...idle, state: 'running' }, 'Workshop', ['Workshop', 'Studio']).disabled, true, 'running turn disables move');
  assert.equal(moveState({ ...idle, live: { run: 1, kind: 'chat' } }, 'Workshop', ['Workshop', 'Studio']).disabled, true, 'live run disables move');
  assert.equal(moveState({ ...idle, round: { n: 1, state: 'running' } }, 'Workshop', ['Workshop', 'Studio']).disabled, true, 'running review disables move');
  assert.equal(moveState({ ...idle, filing: { state: 'done', issues: [{ state: 'filed', number: 1 }] } }, 'Workshop', ['Workshop', 'Studio']).disabled, true, 'filed journal disables move');
  assert.equal(moveState({ ...idle, filing: { state: 'stopped', issues: [{ state: 'filed', number: 1 }] } }, 'Workshop', ['Workshop', 'Studio']).disabled, true, 'partial filed journal disables move');
  assert.equal(moveState({ ...idle, filing: { state: 'stopped', issues: [{ state: 'ambiguous' }] } }, 'Workshop', ['Workshop', 'Studio']).disabled, true, 'unfinished filing disables move');
  assert.equal(moveState({ ...idle, saved: { decision: false, filed: true, mockup: false, review: false } }, 'Workshop', ['Workshop', 'Studio']).disabled, true, 'saved filed flag disables move');
});

// Bug it catches (follow-up of #3891): clearing dr.live when missingHost interrupts readLog must not clobber a newer
// live handle, must clear only a log-read error note owned by that handle, and must preserve cursor, ran, and liveEvents.
test('PLAN_ACTIONS.dropLive clears only the matching live handle and its own log error note', () => {
  const { dropLive } = ctx.window.PLAN_ACTIONS;
  const oldLive = { id: '0123456789ab', run: 2, cursor: 3, ac: new AbortController() };
  const newLive = { id: '0123456789ab', run: 3, cursor: 0, ac: new AbortController() };
  const otherNote = { word: 'error', tone: 'bad', text: 'unrelated', forRun: { id: oldLive.id, run: 2 } };
  const dr = { live: newLive, note: otherNote, cursor: { [oldLive.id]: 3 }, ran: {}, liveEvents: { [oldLive.id]: { run: 2, items: [1] } }, shared: { [oldLive.id]: { run: 2, on: true } } };

  assert.equal(dropLive(dr, oldLive), false, 'stale live handle cannot clear a newer handle');
  assert.equal(dr.live, newLive);
  assert.equal(newLive.ac.signal.aborted, false);
  assert.equal(dr.note, otherNote);

  assert.equal(dropLive(dr), true, 'omitting live clears the current handle');
  assert.equal(newLive.ac.signal.aborted, true);
  assert.equal(dr.live, null);
  assert.equal(dr.note, otherNote, 'forRun note is preserved');
  assert.equal(dr.cursor[oldLive.id], 3, 'saved cursor is preserved');
  assert.deepEqual(plain(dr.liveEvents[oldLive.id]), { run: 2, items: [1] }, 'live events are preserved');
  assert.deepEqual(plain(dr.shared[oldLive.id]), { run: 2, on: true }, 'shared flag is preserved');

  const drLog = { live: oldLive, note: { word: 'error', tone: 'bad', text: 'log failed', forLog: oldLive } };
  assert.equal(dropLive(drLog, oldLive), true);
  assert.equal(drLog.live, null);
  assert.equal(drLog.note, null, 'forLog note owned by the dropped handle is cleared');
});

// Bug it catches (#3910): review Start rows dropped seat lens/role, liveSigOf/liveEventsSig mixed planner
// dr.liveEvents into review rounds that share the same run number instead of ignoring them and tracking review fields,
// and planActivitySummary let seat-prefixed tool or thinking lines shadow the writing or thinking phase.
test('planActivityItems formats review seat lens/role, planActivitySummary handles seat prefixes, and PLAN_PATCH.liveSigOf isolates review rounds from planner liveEvents', () => {
  assert.equal(CT.planActivitySummary({ activity: { phase: 'writing', reads: 3, recent: ['[scope] Writing answer', '[security] Reading auth.js'] } }),
    'Writing answer · 3 reads');
  assert.equal(CT.planActivitySummary({ activity: { phase: 'writing', reads: 3, recent: ['[scope] Writing answer', '[security] Thinking'] } }),
    'Writing answer · 3 reads');
  assert.equal(CT.planActivitySummary({ activity: { phase: 'writing', reads: 3, recent: ['[scope] Writing answer', '[judge] Thinking: Checking'] } }),
    'Writing answer · 3 reads');
  assert.equal(CT.planActivitySummary({ activity: { phase: 'writing', reads: 3, recent: ['[seat 1] Searching foo'] } }),
    'Writing answer · 3 reads');
  assert.equal(CT.planActivitySummary({ activity: { phase: 'writing', reads: 3, recent: ['[security] Reading auth.js', '[scope] Writing answer'] } }),
    '[scope] Writing answer · 3 reads');
  assert.equal(CT.planActivitySummary({ activity: { phase: 'thinking', reads: 2, recent: ['[security] Reading auth.js', '[judge] Thinking: Checking'] } }),
    '[judge] Thinking: Checking · 2 reads');
  assert.equal(CT.planActivitySummary({ activity: { phase: 'thinking', reads: 2, recent: ['[security] Reading auth.js'] } }),
    'Thinking · 2 reads');

  const events = [
    { kind: 'start', time: '2026-12-16T10:00:00Z', cli: 'codex', model: 'gpt-6.1-sol', effort: 'low', lens: '  security  ', role: 'reviewer' },
    { kind: 'start', time: '2026-12-16T10:00:00Z', cli: 'claude', model: 'claude-opus-5-5', effort: 'high', lens: null, role: 'judge' },
    { kind: 'start', time: '2026-12-16T10:00:00Z', cli: 'codex', model: 'gpt-6.1-sol', effort: 'low', lens: '   ', role: 'judge' },
    { kind: 'start', time: '2026-12-16T10:00:00Z', cli: 'claude', model: 'claude-opus-5-5', effort: 'high' },
  ];
  const items = plain(CT.planActivityItems({ activity: { phase: 'reading', reads: 2, recent: ['[security] Reading a.js'] } }, events));
  assert.deepEqual(items.map((x) => [x.kind, x.label, x.detail]), [
    ['start', 'Start', 'security · codex · gpt-6.1-sol · low'],
    ['start', 'Start', 'judge · claude · claude-opus-5-5 · high'],
    ['start', 'Start', 'judge · codex · gpt-6.1-sol · low'],
    ['start', 'Start', 'claude · claude-opus-5-5 · high'],
    ['activity', 'Activity', '[security] Reading a.js'],
  ]);

  const patchCtx = { window: {} };
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-patch.js', import.meta.url), 'utf8'), patchCtx);
  const { liveSigOf } = patchCtx.window.PLAN_PATCH;
  const revLive = {
    kind: 'review', run: 1, startedAt: '2026-12-16T12:00:00Z', alive: true,
    lastOutputAt: '2026-12-16T12:00:05Z', usd: 0.12, activity: { phase: 'reading', reads: 1, recent: ['Reading a.js'] },
  };
  const revPlan = { id: '0123456789ab', live: revLive };
  const drEmpty = { liveEvents: {} };
  const drSameRun = { liveEvents: { [revPlan.id]: { run: 1, items: [{ kind: 'note', text: 'planner note' }] } } };
  const sigRev = liveSigOf(revPlan, drEmpty);
  assert.equal(liveSigOf(revPlan, drSameRun), sigRev, 'planner liveEvents for run 1 do not change review round 1 signature');
  assert.notEqual(liveSigOf({ ...revPlan, live: { ...revLive, lastOutputAt: '2026-12-16T12:00:09Z' } }, drEmpty), sigRev);
  assert.notEqual(liveSigOf({ ...revPlan, live: { ...revLive, usd: 0.25 } }, drEmpty), sigRev);
  assert.notEqual(liveSigOf({ ...revPlan, live: { ...revLive, activity: { phase: 'writing', reads: 2, recent: ['Writing answer'] } } }, drEmpty), sigRev);

  const startPlan = { id: revPlan.id, live: { ...revLive, kind: 'start' } };
  assert.notEqual(liveSigOf(startPlan, drSameRun), liveSigOf(startPlan, drEmpty), 'planner runs still reflect liveEvents');
});

// Bug it catches (#3926): filingOf rejected legacy journals without queue/queued or accepted malformed queue/queued,
// gate omitted queueLabel/queueWhy, and issueBadgeCopy did not distinguish Queued, Held as the parent, and benefit hold.
test('plan file queue fields: filingOf defaults/validates queue and queued, gate exposes queueLabel/queueWhy, and issueBadgeCopy classifies release states', () => {
  const issue = (at, more) => ({ at, title: `T${at}`, state: 'filed', url: `https://github.com/o/r/issues/${100 + at}`,
    number: 100 + at, ready: true, attached: at === 1 ? null : true, ui: false, mockup: false, ...more });
  const batch = [
    { at: 1, pos: '@1', role: 'Parent', title: 'P', body: 'B', ui: false, mockupLines: null, mockupRanges: null, batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok' },
    { at: 2, pos: '@2', role: 'Child', title: 'C1', body: 'B', ui: false, mockupLines: null, mockupRanges: null, batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok' },
    { at: 3, pos: '@3', role: 'Child', title: 'C2', body: 'B', ui: false, mockupLines: null, mockupRanges: null, batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'hold' },
  ];
  const issues = [issue(1), issue(2), issue(3)];
  // A synchronous File request can be pending before the first journal arrives.
  const pending = PF.preflightSummary({}, { list: batch }, null, {}, false, undefined, true);
  assert.equal(pending.pill, 'Filing 1 of 3');
  // Progress must advance past filed issues and stop when the command ends.
  const progress = { state: 'filing', reason: null, running: true, issues: [issues[0],
    ...[2, 3].map((at) => issue(at, { state: 'pending', number: null, url: null, ready: false, attached: null }))] };
  const status = () => PF.preflightSummary({ filing: progress }, { list: batch }, null, {}).pill;
  assert.equal(status(), 'Filing 2 of 3');
  progress.running = false;
  assert.equal(status(), 'Filing stopped');
  const legacy = PF.filingOf({ filing: { state: 'done', reason: null, running: false, issues } }, 3);
  assert.equal(legacy.error, '');
  assert.equal(PF.preflightSummary({ filing: legacy.filing }, { list: batch }, null, {}).state, 'filed');
  assert.equal(legacy.filing.queue, false);
  assert.equal(legacy.filing.queued, null);

  for (const bad of [{ queue: 'yes' }, { queue: 1 }, { queued: 123 }]) {
    const r = PF.filingOf({ filing: { state: 'done', reason: null, running: false, issues, ...bad } }, 3);
    assert.ok(r.error, `expected error for ${JSON.stringify(bad)}`);
  }

  const queued = { state: 'done', reason: null, running: false, queue: true, queued: '2026-12-21T23:00:00Z', issues };
  assert.equal(PF.issueBadgeCopy(batch[0], issues[0], undefined, null, { filing: queued, multi: true }).held.text, 'Held as the parent');
  assert.equal(PF.issueBadgeCopy(batch[1], issues[1], undefined, null, { filing: queued, multi: true }).held.text, 'Queued');
  assert.equal(PF.issueBadgeCopy(batch[1], issues[1], undefined, null, { filing: queued, multi: true }).held.tone, 'ok');
  assert.equal(PF.issueBadgeCopy(batch[2], issues[2], undefined, null, { filing: queued, multi: true }).held.text, 'Held');
  assert.equal(PF.issueBadgeCopy(batch[2], issues[2], undefined, null, { filing: queued, multi: true }).held.tone, 'warn');
  // Single issue with benefit ok becomes Queued.
  assert.equal(PF.issueBadgeCopy(batch[0], issues[0], undefined, null, { filing: queued, multi: false }).held.text, 'Queued');
  // Unreleased journal (queued: null) keeps Held.
  assert.equal(PF.issueBadgeCopy(batch[1], issues[1], undefined, null, { filing: { ...queued, queued: null }, multi: true }).held.text, 'Held');

  const p = { id: '0123456789ab', planRev: 1, batch, filing: null };
  const g = PF.gate(p, { pre: { rev: 1, key: PF.preKey(p), ok: true }, yes: {} }, undefined, true);
  assert.equal(g.queueLabel, 'File and queue 3 issues');
  assert.match(g.queueWhy, /permission to release/i);
  const single = { ...p, batch: [batch[0]] };
  assert.equal(PF.gate(single, { pre: null, yes: {} }, undefined, false).queueLabel, 'File and queue 1 issue');
});
