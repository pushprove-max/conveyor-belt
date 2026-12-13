// SPDX-License-Identifier: Apache-2.0
// Plan's stage 4, Review plan (parts/plan-review.js, drawn by parts/plan-page.js): 1 to 6 reviewers each with its own
// seat and lens and the Judge apart, each with its own estimate; Review plan runs `plan review`; the latest round's seat
// status and its findings' quotes and consensus over the reviewers that returned; each disposition runs `plan decide`
// at its click, a decline only with a reason; an accept marks the review stale; a new round drops the last one's
// Decline form; and a
// finding's links to its Decision (stage 2) and Mockup pin (stage 3). Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, advance, full, cases } from './dashboard-view.helpers.mjs';
import { v2, $, key, frameSeen } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const SHA = 'a'.repeat(64);
const seat = (n, role, lens, status, reason = null) => ({ seat: n, role, cli: 'codex', model: 'gpt-6.1-sol', effort: 'low', lens, status, reason });
// The latest round as `plan list` gives it (lib/planreview.sh round.json): 3 reviewers, one returned, one stopped by a
// rate limit and one skipped, and the Judge, all of the plan's planRev now; F1 names decision D-02 (not the first, which
// stage 2 shows anyway) and pin #1, and F2 nothing to link, with a quote of an artifact and one of a file.
const ROUND = { round: 1, state: 'done', key: { commitSha: 'b'.repeat(40), planRev: 3, artifactManifestSha: SHA }, stale: false, staleWhy: null, reason: null,
  seats: [seat(1, 'reviewer', 'architecture', 'ok'), seat(2, 'reviewer', 'security', 'failed', 'exit 1: 429 Too Many Requests'), seat(3, 'reviewer', 'ux', 'skipped', 'no lens'),
    seat(4, 'judge', null, 'ok')],
  findings: [{ id: 'F1', seat: 1, severity: 'P0', title: 'Decline keeps no reason', detail: 'D-02 picks tabs, and pin #1 asks for undo.', quotes: [], quoteMatch: 'none',
    verdict: 'valid', judgeWhy: null, consensus: { raised: 1, of: 3 }, disposition: null },
  { id: 'F2', seat: 1, severity: 'P1', title: 'The rail has no count', quotes: [{ artifact: 'mockup/v1', anchor: 'Stage 1 of 5', match: 'match' },
    { file: 'docs/board.md', line: 12, text: 'the rail', match: 'mismatch' }], quoteMatch: 'failed', verdict: 'valid', judgeWhy: null, consensus: { raised: 1, of: 3 }, disposition: null }] };
// A plan record as `conveyor.sh plan list` gives it, with stages 1 to 4 saved (ROUND is of its artifacts now, so
// saved.review is true, as plansaved() gives it), a decision, a mockup, a batch drafted from them as they are
// (batchFresh, planbatchfresh()), the engine's cap of 6 reviewers (PRVSEATS), the host's review seat costs
// (planseatusd(): $0.30 a Codex seat at medium, $1.20 a Claude Opus one at high, the Reviewer and Judge roles' first
// seats), and ROUND.
const PLAN = { id: '0123456789ab', planRev: 3, cli: 'claude', model: 'claude-opus-5-5', effort: 'high', planusd: 5, state: 'done', run: 2,
  created: '2026-12-08T05:00:00Z', updated: '2026-12-08T05:01:00Z', reason: '', spent: 0.6, saved: { decision: true, mockup: true, review: true, filed: false },
  batch: [1, 2].map((at) => ({ at, title: 'Issue ' + at, body: 'Details', ui: false, mockupLines: null, mockupRanges: null,
    batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok' })),
  decisions: [{ id: 'D-01', title: 'Store', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] }, { id: 'D-02', title: 'Layout', options: [{ id: 'A', name: 'Tabs' }, { id: 'B', name: 'Stack' }] }],
  mockups: [{ name: 'v1', sha256: SHA }], seatsMax: 6, round: ROUND, batchFresh: true,
  seatUsd: [{ cli: 'codex', model: 'gpt-6.1-sol', effort: 'medium', usd: 0.3, n: 2 }, { cli: 'claude', model: 'claude-opus-5-5', effort: 'high', usd: 1.2, n: 1 }] };
// The page on Plan's stage 4 (or the stage named; 0: none clicked) of plan record plan (PLAN; or a list of records), with the models a plan runs (the Reviewer and Judge seats' own). A POST to api/plans… is
// kept in w.planPosts and answered as the server does: a review's 202 with the host's line, a decision's 200 (a 409
// for the finding named in w.refuse), else a launch's 202; a GET of plan/mockup gets a page with a Save button, so a
// GET of plan/mockup-seen finds each lab frame served (frameSeen()); the pin layer is 1000 by 500 at (0, 0), as jsdom
// lays nothing out.
async function page(stage = 4, plan = PLAN) {
  const d = full();
  const { reviewer } = d.panels.rules.data.modelSettings;
  reviewer.allowed.codex.push('gpt-6.2-sol');
  reviewer.allowed.claude.push('claude-opus-5-5');
  const w = v2({ query: '?tab=plan' }), fetch = w.fetch;
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve(Array.isArray(plan) ? plan : [plan]) });
  w.planPosts = [];
  const answer = (ok, status, t) => Promise.resolve({ ok, status, text: () => Promise.resolve(t) });
  const seen = frameSeen(w, () => 200);
  w.fetch = (url, opt) => {
    const got = seen(url, opt);
    if (got) return got;
    if (!opt && /^plan\/mockup\?/.test(url)) return answer(true, 200, '<main><button>Save</button></main>');
    if (!opt || !/^api\/plans(\/|$)/.test(url)) return fetch(url, opt);
    const body = JSON.parse(opt.body);
    w.planPosts.push({ url, body });
    if (/\/review$/.test(url)) return answer(true, 202, `conveyor: plan ${PLAN.id}: review round 2 started`);
    if (/\/decide$/.test(url) && body.finding === w.refuse) return answer(false, 409, `review round 1 of plan ${PLAN.id} is stale`);
    if (/\/decide$/.test(url)) { if (w.onDecide) w.onDecide(body); return answer(true, 200, `finding ${body.finding}: ${body.how}`); }
    return answer(true, 202, `{"plan":"${PLAN.id}","run":3,"runId":"${PLAN.id}.3"}`);
  };
  const box = w.HTMLElement.prototype.getBoundingClientRect;
  w.HTMLElement.prototype.getBoundingClientRect = function () {
    return this.id === 'plan-mock-layer' ? { left: 0, top: 0, width: 1000, height: 500, right: 1000, bottom: 500 } : box.call(this);
  };
  deliver(w, d);
  await settle(); await settle();
  $(w, '.plan-resume-row .btn').click();
  if (stage) { $(w, `#plan-stage-${stage}`).click(); await settle(); }
  return w;
}
const lenses = (w) => Array.from(w.document.querySelectorAll('[id^="plan-rv-lens-"]'), (s) => s.value);
const findingText = (w, id) => $(w, `.plan-rv-finding[data-finding="${id}"]`).textContent;
const typeIn = (w, sel, v) => { const f = $(w, sel); f.value = v; f.dispatchEvent(new w.Event('input', { bubbles: true })); };
const pickIn = (w, sel, v) => { const s = $(w, sel); s.value = v; s.dispatchEvent(new w.Event('change')); };
// The host's `plan decide` (prvset() in lib/planreview.sh) on w's plan list from now: each decide the fixture answers
// 200 is written on its finding (open sets it back to null) with its count decided one up, and an accept marks the
// round stale.
function recording(w, plan = PLAN) {
  let p = plan;
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([p]) });
  w.onDecide = (b) => {
    const findings = p.round.findings.map((f) => (f.id !== b.finding ? f
      : { ...f, decided: (f.decided || 0) + 1, disposition: b.how === 'open' ? null : { state: b.how, reason: b.reason || null } }));
    const stale = b.how === 'accept' ? { stale: true, staleWhy: `the finding ${b.finding} was accepted: the plan must change and be reviewed again` } : {};
    p = { ...p, round: { ...p.round, findings, ...stale } };
  };
}
// Review plan armed and confirmed:Confirm and run reads the plan list (w.plansReply) again, then sends the review.
async function review(w) {
  $(w, '#plan-rv-run').click();
  await settle();
  $(w, '#plan-confirm').click();
  await settle(); await settle();
}

// Bug it catches: a plan whose review round ran had no Stop, as the bar offered one for a running planner turn alone,
// so its seats ran on and spent; or the stop named no round, so a newer round started since was the one stopped; or
// the round that the stop ended (state stopped) was not read, so Review plan showed no round.
test('Stop review on a running round sends a stop that names the round, and the round then shows stopped', async () => {
  const running = { ...PLAN, round: { ...ROUND, round: 2, state: 'running', findings: [], previousP0: 1 } };
  const stopped = { ...PLAN, round: { ...running.round, state: 'stopped', reason: 'stopped by plan stop' } };
  const w = await page(4, running);
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([w.planPosts.some((x) => /\/stop$/.test(x.url)) ? stopped : running]) });
  $(w, `#plan-stop-review-${PLAN.id}`).click();
  await settle();
  assert.match($(w, '#plan-bar').textContent, /Stop plan 0123456789ab, review round 2/);
  $(w, '#plan-confirm').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(JSON.parse(JSON.stringify(w.planPosts)), [{ url: `api/plans/${PLAN.id}/stop`, body: { repo: w.planPosts[0].body.repo, round: 2, rev: PLAN.planRev } }]);
  assert.match($(w, '.plan-rv-round').textContent, /1 blocking P0 from the last completed review/, 'Stop hid the previous blocker');
  assert.ok(!w.document.getElementById(`plan-stop-review-${PLAN.id}`), 'no Stop is left for the stopped round');
  assert.deepEqual(Array.from($(w, '.plan-rv-round').querySelector('.plan-seat').querySelectorAll('.chip'), (c) => c.textContent)[0], 'stopped');
});

// Bug it catches: a 7th reviewer seat armed (`plan review` refuses more than 6, so the run is lost), or the last one
// removed (a round needs 1); or a seat changed after Review plan was armed while the bar keeps the old seats to send.
test('the reviewers are 1 to 6, each with its own lens', async () => {
  const w = await page();
  const toggle = (label) => {
    const s = $(w, '#plan-rv-setup'), before = s.parentNode.open;
    assert.equal(s.textContent, 'Next review · ' + label);
    s.click();
    assert.equal(s.parentNode.open, !before);
  };
  toggle('1 seat + Judge');
  pickIn(w, '#plan-rv-lens-1', 'architecture');
  pickIn(w, '#plan-rv1-model', 'codex gpt-6.2-sol');
  pickIn(w, '#plan-rv1-effort', 'low');
  assert.equal($(w, '#plan-rv1-effort').value, 'low');
  pickIn(w, '#plan-rv1-effort', 'medium');
  assert.deepEqual(lenses(w), ['architecture']);
  assert.ok($(w, '#plan-rv-del-1').disabled, 'the one reviewer cannot be removed');
  $(w, '#plan-rv-run').click();
  await settle();
  assert.ok($(w, '#plan-confirm'), 'Review plan is armed in the bar');
  $(w, '#plan-rv-add').click();
  assert.ok(!w.document.getElementById('plan-confirm'), 'a seat added drops the armed review');
  $(w, '#plan-rv-judge').click();
  toggle('2 seats');
  toggle('2 seats');
  pickIn(w, '#plan-rv-lens-2', 'tests');
  pickIn(w, '#plan-rv2-model', 'claude claude-opus-5-5');
  for (let n = 3; n <= 6; n += 1) $(w, '#plan-rv-add').click();
  assert.equal(lenses(w).length, 6);
  assert.ok($(w, '#plan-rv-add').disabled, '+ Add reviewer stops at 6');
  toggle('6 seats');
  toggle('6 seats');
  assert.deepEqual(lenses(w).slice(0, 2), ['architecture', 'tests']);
  assert.equal($(w, '#plan-rv1-model').value, 'codex gpt-6.2-sol');
  assert.equal($(w, '#plan-rv1-effort').value, 'medium');
  assert.equal($(w, '#plan-rv2-model').value, 'claude claude-opus-5-5');
  assert.equal($(w, '#plan-rv-judge').checked, false);
  $(w, '#plan-rv-add').click();
  assert.equal(lenses(w).length, 6, 'a click on the stopped button adds none');
  pickIn(w, '#plan-rv-lens-2', 'scope');
  assert.equal(lenses(w)[1], 'scope');
  for (let n = 6; n > 1; n -= 1) $(w, `#plan-rv-del-${n}`).click();
  assert.deepEqual(lenses(w), ['architecture']);
  assert.ok($(w, '#plan-rv-del-1').disabled);
});

// Bug it catches: Review plan sent as a planner turn (no reviewer or Judge runs, no round is saved); every reviewer put
// on one seat; the estimates kept when a seat's model changes, or the Judge's folded into the reviewers' (or left out);
// or a review with no --judge, or with the Judge as one more reviewer.
test('each reviewer and the Judge have their own seat and estimate, and Review plan runs plan review', async () => {
  const w = await page();
  $(w, '#plan-rv-add').click(); $(w, '#plan-rv-add').click();
  assert.equal($(w, '#plan-rv-est-reviewers').textContent, 'Reviewers ~$0.90', '3 Codex reviewers at $0.30 a seat');
  assert.equal($(w, '#plan-rv-est-judge').textContent, 'Judge ~$1.20', 'the Claude Judge at its own model\'s cost');
  pickIn(w, '#plan-rv2-model', 'claude claude-opus-5-5');
  assert.equal($(w, '#plan-rv2-model').value, 'claude claude-opus-5-5', 'reviewer 2 on its own seat');
  assert.equal($(w, '#plan-rv1-model').value, 'codex gpt-6.1-sol', 'reviewer 1 keeps its seat');
  assert.equal($(w, '#plan-rv-est-reviewers').textContent, 'Reviewers ~$1.80', 'reviewer 2 at the Claude seat\'s cost');
  pickIn(w, '#plan-rvjudge-model', 'codex gpt-6.1-sol');
  assert.equal($(w, '#plan-rv-est-judge').textContent, 'Judge ~$0.30', 'the Judge at its new model\'s cost');
  await review(w);
  const effort = (k) => $(w, `#plan-${k}-effort`).value, post = w.planPosts.at(-1);
  assert.equal(post.url, `api/plans/${PLAN.id}/review`);
  assert.deepEqual(post.body, { repo: post.body.repo, seats: [{ cli: 'codex', model: 'gpt-6.1-sol', effort: effort('rv1'), lens: 'scope' },
    { cli: 'claude', model: 'claude-opus-5-5', effort: effort('rv2'), lens: 'architecture' }, { cli: 'codex', model: 'gpt-6.1-sol', effort: effort('rv3'), lens: 'accessibility' }],
  judge: { cli: 'codex', model: 'gpt-6.1-sol', effort: effort('rvjudge') } });
  assert.match($(w, '#plan-bar').textContent, /review round 2 started/);
  $(w, '#plan-rv-judge').click();
  await settle();
  assert.equal($(w, '#plan-rv-est-judge').textContent, 'Judge off', 'no Judge, no Judge cost');
  assert.equal($(w, '#plan-rv-est-reviewers').textContent, 'Reviewers ~$1.80', 'the reviewers\' estimate does not change with the Judge');
});

// A failed seat must stay in the assigned count without inflating returns or hiding the source of a quote.
test('each seat shows its status, assigned and returned counts stay separate, and a finding shows its quotes', async () => {
  const w = await page();
  const words = Array.from(w.document.querySelectorAll('.plan-rv-round [data-seat] .chip'), (c) => c.textContent);
  assert.deepEqual(words, ['completed', 'rate-limited', 'skipped', 'completed']);
  assert.equal($(w, '#plan-rv-returned').textContent, '1 of 3 reviewers returned');
  assert.match(findingText(w, 'F1'), /1 of 3 assigned raised this · 1 returned/);
  assert.doesNotMatch($(w, '.plan-rv-round').textContent, /failed seat blocks filing|even when deferred/);
  $(w, '#plan-rv-check').click();
  assert.ok($(w, '#plan-rv-setup').parentElement.open);
  const quotes = Array.from(w.document.querySelectorAll('.plan-rv-finding[data-finding="F2"] .plan-rv-quote'));
  assert.deepEqual(quotes.map((q) => q.textContent), ['mockup/v1 Stage 1 of 5 (match)', 'docs/board.md:12 the rail (mismatch)']);
  assert.deepEqual(quotes.map((q) => (q.querySelector('code') || {}).textContent), ['mockup/v1', 'docs/board.md:12'], 'where each quote is from is a code span');
});

test('filters do not lose deferred findings or attach evidence to the wrong issue', async () => {
  const findings = ['P0', 'P1', 'P2', 'P3'].map((severity, i) => ({
    ...ROUND.findings[0], severity, id: `F${i + 1}`, disposition: i === 0 ? { state: 'defer' } : null,
    quotes: i < 2 ? [{ artifact: 'decision/batch', anchor: `Quote ${i + 2}`, match: 'match' }] : [], quoteMatch: 'verified',
  }));
  const batch = [1, 2, 3].map((at) => ({ ...PLAN.batch[0], at, body: `Quote ${at}` }));
  const w = await page(4, { ...PLAN, batch, round: { ...ROUND, findings } });
  for (const [label, ids] of Object.entries({ Open: 'F2 F3 F4', P0: 'F1', P1: 'F2', P2: 'F3', P3: 'F4', All: 'F1 F2 F3 F4' })) {
    const b = $(w, '#plan-rv-filter-' + label.replace(/^(Open|All)$/, (s) => s.toLowerCase()));
    assert.equal(b.textContent, label);
    b.click();
    assert.equal(Array.from(w.document.querySelectorAll('.plan-rv-finding'), (c) => c.dataset.finding).join(' '), ids);
  }
  for (const at of [2, 3]) {
    const s = $(w, `[data-finding="F${at - 1}"] summary`);
    assert.equal(s.textContent, `Evidence · @${at}`);
    assert.ok(!s.parentElement.open);
    s.click();
    assert.ok(s.parentElement.open);
    assert.match(s.parentElement.textContent, new RegExp(`Quote ${at} \\(match\\)`));
  }
  const see = $(w, '[data-finding="F2"] details button');
  assert.equal(see.textContent, 'See issues');
  see.click();
  await settle();
  assert.ok($(w, '#plan-file-preview'));
});

// The page's decide requests: [finding, how, round, decided, reason] of each POST api/plans/<id>/decide.
const decides = (w) => w.planPosts.filter((p) => p.url === `api/plans/${PLAN.id}/decide`).map((p) => [p.body.finding, p.body.how, p.body.round, p.body.decided, p.body.reason]);

test('a custom option warns about stale review without hiding Decline or Reopen on a current round', async () => {
  const findings = [ROUND.findings[0], { ...ROUND.findings[1], disposition: { state: 'defer' } }];
  const w = await page(2, { ...PLAN, round: { ...ROUND, findings } });
  typeIn(w, '#plan-dec-custom', 'keep a backup');
  $(w, '#plan-stage-4').click();
  assert.match($(w, '.plan-rv-round').textContent, /a decision changed since the last review/);
  assert.ok(!$(w, '#plan-rv-reopen-1').disabled);
  $(w, '#plan-rv-decline-0').click();
  assert.ok($(w, '#plan-rv-reason'));
});

// Bug it catches: Accept into plan kept as a draft that waits for Send dispositions (the mockup applies it at the
// click), so `plan decide` never recorded it; a decide with no round or count, which `plan decide` then cannot refuse
// on an old round or over another tab's newer write; a second click sent while the first is in flight (the accept
// makes the round stale, so `plan decide` refuses it); or more dispositions offered on the round the accept made stale.
test('Accept into plan sends one decide for that finding at the click', async () => {
  const w = await page();
  recording(w);
  $(w, '#plan-rv-accept-1').click();
  assert.deepEqual(decides(w), [['F2', 'accept', 1, 0, undefined]], 'the Accept click alone sends the decide');
  $(w, '#plan-rv-defer-0').click();  // before the answer: the page is busy, so this click sends nothing
  await settle(); await settle();
  assert.deepEqual(decides(w), [['F2', 'accept', 1, 0, undefined]]);
  assert.equal(w.planPosts.length, 1, 'one request, no other');
  assert.ok(!w.document.getElementById('plan-rv-send'), 'no Send dispositions');
  assert.match($(w, '.plan-rv-round').textContent, /Review stale/);
  assert.match(findingText(w, 'F2'), /accepted/);
  assert.ok(!w.document.getElementById('plan-rv-accept-0'), 'the stale round takes no more dispositions');
});

// Bug it catches: a P0 declined with no reason or a blank reason sent; the reason left out
// of the request; or the reason drawn as plain text past the Board's text part.
test('Record decline with a blank reason sends nothing, and with a reason sends it', async () => {
  const w = await page();
  recording(w);
  $(w, '#plan-rv-decline-0').click();
  await settle();
  assert.equal(w.document.activeElement.id, 'plan-rv-reason', 'the inline form takes the focus');
  assert.equal($(w, '#plan-rv-reason').placeholder, 'Recorded reason (required)');
  typeIn(w, '#plan-rv-reason', '   ');
  $(w, '#plan-rv-decline-save').click();
  await settle();
  assert.match($(w, '#plan-rv-decline-form').textContent, /Enter a reason to decline/);
  assert.deepEqual(w.planPosts, [], 'no request with a blank reason');
  typeIn(w, '#plan-rv-reason', 'The gate reads it from `plan decide`');
  $(w, '#plan-rv-decline-save').click();
  await settle(); await settle();
  assert.deepEqual(decides(w), [['F1', 'decline', 1, 0, 'The gate reads it from `plan decide`']]);
  assert.ok(!w.document.getElementById('plan-rv-decline-form'), 'the form closes once the decline is recorded');
  // The reason goes through the Board's text part: its backticks show as a code span, not as plain text.
  const why = $(w, '.plan-rv-finding[data-finding="F1"] .plan-rv-reason');
  assert.equal(why.querySelector('code').textContent, 'plan decide');
  assert.doesNotMatch(why.textContent, /`/);
});

// Bug it catches: Cancel that records the decline, or leaves the form open.
test('Cancel closes the decline form and sends nothing', async () => {
  const w = await page();
  $(w, '#plan-rv-decline-0').click();
  typeIn(w, '#plan-rv-reason', 'Out of scope');
  $(w, '#plan-rv-decline-cancel').click();
  await settle();
  assert.ok(!w.document.getElementById('plan-rv-decline-form'));
  assert.deepEqual(w.planPosts, []);
});

// Bug it catches: Cancel or Escape closing the form while its decline is in flight, so the form says nothing was
// recorded while the host records the decline.
test('Cancel and Escape do nothing while a decline is sent', async () => {
  const w = await page();
  recording(w);
  $(w, '#plan-rv-decline-0').click();
  typeIn(w, '#plan-rv-reason', 'Out of scope');
  $(w, '#plan-rv-decline-save').click();
  assert.ok($(w, '#plan-rv-decline-cancel').disabled, 'Cancel is off until the host answers');
  key(w, 'Escape', $(w, '#plan-rv-reason'));
  assert.ok(w.document.getElementById('plan-rv-decline-form'), 'Escape keeps the form while the decline is in flight');
  await settle(); await settle();
  assert.deepEqual(decides(w), [['F1', 'decline', 1, 0, 'Out of scope']]);
  assert.match(findingText(w, 'F1'), /declined/);
});

// Bug it catches: Defer or Reopen kept on the Board alone (the mockup records each at the click), or a Reopen sent
// with the count from before the defer, which `plan decide --decided` refuses as a newer write.
test('deferring a P0 clears the blocker even with a failed seat, and reopening restores it', async () => {
  const plan = { ...PLAN, round: { ...ROUND } };
  const w = await page(4, plan);
  recording(w, plan);
  const status = () => $(w, '.plan-rv-round').textContent;
  $(w, '#plan-rv-defer-0').click();
  await settle(); await settle();
  assert.match(findingText(w, 'F1'), /deferred/);
  assert.match(status(), /Round 1 · complete.*0 blocking P0 · 1 open/);
  assert.equal(w.document.activeElement.id, 'plan-rv-reopen-0', 'the focus goes to Reopen once the defer is drawn');
  $(w, '#plan-rv-reopen-0').click();
  await settle(); await settle();
  assert.deepEqual(decides(w), [['F1', 'defer', 1, 0, undefined], ['F1', 'open', 1, 1, undefined]]);
  assert.ok($(w, '#plan-rv-accept-0'), 'the reopened finding takes a disposition again');
  $(w, '#plan-rv-decline-0').click();
  assert.equal($(w, '#plan-rv-decline-cancel').textContent, 'Close');
  $(w, '#plan-rv-decline-cancel').click();
  assert.equal(decides(w).length, 2);
  assert.match(status(), /1 blocking P0 · 2 open/);
  $(w, '#plan-rv-decline-0').click();
  $(w, '#plan-rv-decline-save').click();
  assert.match(status(), /1 blocking P0/);
  typeIn(w, '#plan-rv-reason', 'Covered by tests');
  $(w, '#plan-rv-decline-save').click();
  await settle(); await settle();
  assert.match(status(), /Round 1 · complete.*0 blocking P0 · 1 open/);
  assert.match(findingText(w, 'F1'), /Covered by tests/);
  $(w, '#plan-rv-reopen-0').click();
  await settle(); await settle();
  assert.match(status(), /Round 1 · blocked.*1 blocking P0/);
  assert.equal($(w, '#plan-rv-accept-0').textContent, 'Accept & mark stale');
  $(w, '#plan-rv-accept-0').click();
  await settle(); await settle();
  assert.match(status(), /Round 1 · stale.*0 blocking P0/);
  assert.equal(w.document.querySelector('.plan-rv-finding button[id^="plan-rv-accept"], .plan-rv-finding button[id^="plan-rv-reopen"], .plan-rv-finding button[id^="plan-rv-decline"], .plan-rv-finding button[id^="plan-rv-defer"]'), null);
});

// Bug it catches: a finding shown as decided when `plan decide` refused it (an old round, another tab's newer write),
// or a refusal that says nothing.
test('a refused decide keeps the finding\'s state and the chat says why', async () => {
  const w = await page();
  w.refuse = 'F1';
  $(w, '#plan-rv-defer-0').click();
  await settle(); await settle();
  assert.deepEqual(decides(w), [['F1', 'defer', 1, 0, undefined]]);
  assert.doesNotMatch(findingText(w, 'F1'), /deferred/);
  assert.ok($(w, '#plan-rv-accept-0') && !$(w, '#plan-rv-defer-0').disabled, 'F1 is open, and takes a disposition again');
  assert.match($(w, '#plan-chat-log').textContent, /F1 was not recorded: review round 1 of plan 0123456789ab is stale/);
});

// Bug it catches: the chat's /accept, /decline and /defer answered "Unknown command" (the mockup settles a finding
// from the chat); a /decline with no reason, or an id the newest round does not have, sent to `plan decide`; a
// refusal of the route that the chat does not show; a disposition sent on the round an accept made stale (`plan
// decide` refuses it); or /help that does not list the 3 commands.
test('/accept, /decline and /defer in the chat send the decide of that finding of the newest round', async () => {
  const w = await page();
  recording(w);
  const say = async (v) => {
    typeIn(w, '#plan-chat-input', v);
    key(w, 'Enter', $(w, '#plan-chat-input'));
    await settle(); await settle();
    return Array.from(w.document.querySelectorAll('#plan-chat-log .cli-msg')).pop();
  };
  let line = await say('/decline F2');
  assert.ok(line.classList.contains('error'), '/decline with no reason is an error line');
  assert.match(line.textContent, /Declining F2 needs a reason: \/decline F2 <reason>/);
  line = await say('/accept F9');
  assert.ok(line.classList.contains('error'), 'an id the round does not have is an error line');
  assert.match(line.textContent, /Review round 1 has no finding F9/);
  assert.deepEqual(w.planPosts, [], 'neither sends a request of any kind');
  w.refuse = 'F1';
  line = await say('/defer f1');
  assert.deepEqual(decides(w), [['F1', 'defer', 1, 0, undefined]]);
  assert.match(line.textContent, /F1 was not recorded: review round 1 of plan 0123456789ab is stale/, 'the refusal shows its reason');
  w.refuse = undefined;
  await say('/decline F1 Out of scope here');
  assert.deepEqual(decides(w).at(-1), ['F1', 'decline', 1, 0, 'Out of scope here'], 'the reason is the rest of the line');
  await say('/accept F2');
  assert.deepEqual(decides(w).at(-1), ['F2', 'accept', 1, 0, undefined], '/accept F2 sends the decide of F2');
  const sent = w.planPosts.length;
  line = await say('/defer F1');
  assert.ok(line.classList.contains('error') && /is stale/.test(line.textContent), 'the round the accept made stale takes no more');
  assert.equal(w.planPosts.length, sent, 'and nothing is sent');
  line = await say('/help');
  for (const c of ['/accept F<n>', '/decline F<n> <reason>', '/defer F<n>']) assert.ok(line.textContent.includes(c), `/help lists ${c}`);
});

// Bug it catches: an open Decline form of F1 in one round carried over to the F1 of the next round, which `plan
// review` numbers from F1 again: a decline of the new finding with the old reason.
test('a new round drops the Decline form of the last one', async () => {
  const w = await page();
  $(w, '#plan-rv-decline-1').click();
  typeIn(w, '#plan-rv-reason', 'Out of scope');
  await settle();
  const next = { ...ROUND, round: 2, findings: [{ ...ROUND.findings[1], id: 'F1', title: 'Another finding' }, { ...ROUND.findings[0], id: 'F2' }] };
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, round: next }]) });
  await review(w);
  assert.match($(w, '.plan-rv-round').textContent, /Round 2 · blocked/);
  assert.ok($(w, '#plan-rv-accept-0') && $(w, '#plan-rv-accept-1'), 'both findings of round 2 are open');
  assert.ok(!w.document.getElementById('plan-rv-decline-form'), 'no Decline form of round 1 is left open');
});

// Bug it catches: a finding that names a decision or a pin with no way to it, a link that opens the stage on another
// decision, or on a version, width or theme where the pin is not drawn; or a link to a pin of a version saved over
// since, which stage 3 draws on no version.
test('a finding links to the Decision and the Mockup pin it names', async () => {
  const w = await page();
  assert.equal(w.document.querySelectorAll('.plan-rv-finding[data-finding="F2"] .plan-rv-link').length, 0, 'F2 names no decision or pin');
  assert.equal($(w, '#plan-rv-dec-0-0').textContent, 'Open D-02');
  $(w, '#plan-rv-dec-0-0').click();
  await settle();
  assert.equal($(w, '.plan-decisions [aria-current="step"]').textContent, 'D-02 · Open', 'stage 2 on D-02, not the first decision');
  $(w, '#plan-stage-3').click();
  await settle(); await settle();
  $(w, '#plan-mock-vp-desktop').click();
  $(w, '#plan-mock-tool-pin').click();
  $(w, '#plan-mock-layer').dispatchEvent(new w.MouseEvent('click', { bubbles: true, clientX: 500, clientY: 250 }));
  typeIn(w, '#plan-pin-text', 'Add undo');
  $(w, '#plan-pin-save').click();
  await settle(); await settle();  // a new pin is kept once its version is read again
  $(w, '#plan-mock-vp-mobile').click();
  $(w, '#plan-stage-4').click();
  await settle();
  assert.ok(!w.document.getElementById('plan-rv-pin-0-2'), 'no link to a pin that is not there');
  $(w, '#plan-rv-pin-0-1').click();
  await settle();
  assert.ok($(w, '.plan-mockup'), 'stage 3');
  assert.equal($(w, '#plan-mock-vp-desktop').getAttribute('aria-pressed'), 'true', 'on the width the pin was put on');
  assert.ok($(w, '#plan-mock-layer [data-pin="pin-1"]').classList.contains('active'), 'the pin is drawn and active');
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, mockups: [{ name: 'v1', sha256: 'c'.repeat(64) }] }]) });
  $(w, '#plan-stage-4').click();
  await review(w);
  assert.ok($(w, '#plan-rv-dec-0-0'), 'the decision link stays');
  assert.ok(!w.document.getElementById('plan-rv-pin-0-1'), 'no link to pin #1 once v1 is saved over');
});

// Bug it catches: a quote's artifact decision/<name> matched to a decision's JSON id, not to the name `plan list`
// gives it was saved as (decisionNames): F2 quotes decision/d1, the name D-01 was saved as, and got no Open D-01, or
// an Open d1 for the decision whose JSON id is d1.
test('a finding links to the decision saved as the name its quote cites', async () => {
  const dec = (id) => ({ id, title: 'Store', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] });
  const f2 = { ...ROUND.findings[1], quotes: [{ artifact: 'decision/d1', anchor: 'Files', match: 'match' }] };
  const w = await page(4, { ...PLAN, decisions: [dec('D-01'), dec('d1')], decisionNames: ['d1', 'other'], round: { ...ROUND, findings: [ROUND.findings[0], f2] } });
  const links = Array.from(w.document.querySelectorAll('.plan-rv-finding[data-finding="F2"] .plan-rv-link'), (b) => b.textContent);
  assert.deepEqual(links, ['Open D-01'], `F2, quoting {"artifact":"decision/d1"}, links to D-01 alone: ${links}`);
});

// Bug it catches: the chat's /review sent as a planner turn (`/step`), which cannot run `plan review`, so no reviewer
// or Judge ran; it must arm what the Review plan button arms, on the same seats, and send the same body: a /review
// that dropped the Judge, or changed a reviewer's model or effort, under the same label.
test('/review in the chat arms the same review as the Review plan button', async () => {
  const w = await page();
  $(w, '#plan-rv-run').click();
  await settle();
  const bar = $(w, '#plan-bar').textContent;
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  const button = w.planPosts.at(-1);
  assert.ok(button.body.judge, 'the button sends the Judge');
  const f = $(w, '#plan-chat-input');
  f.value = '/review'; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  key(w, 'Enter', f);
  await settle();
  assert.equal($(w, '#plan-bar').textContent, bar, '/review arms what Review plan arms');
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  const post = w.planPosts.at(-1);
  assert.notEqual(post, button, '/review sent a review of its own');
  assert.deepEqual(post, button, 'the same route, and the same reviewers (CLI, model, effort, lens) and Judge');
});

// Bug it catches: arming /review pins reviewer 1 to the old Rules seat before Review plan first opens.
test('after cancelling /review, Review plan uses the updated Reviewer role from Rules', async () => {
  const w = await page(1);
  const f = $(w, '#plan-chat-input');
  f.value = '/review'; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  key(w, 'Enter', f);
  await settle();
  assert.match($(w, '#plan-bar').textContent, /Run plan review/);
  $(w, '#plan-cancel').click();
  await settle();
  const d = full(), rules = d.panels.rules.data;
  const current = w.DASH_APP.partData('rules');
  rules.modelSettings.reviewer = rules.modelSettings.builder;
  assert.notEqual(current.modelSettings.reviewer.agent, rules.modelSettings.reviewer.agent);
  next(w, d);
  await settle();
  $(w, '#plan-stage-4').click();
  await settle();
  await review(w);
  assert.equal(w.planPosts.at(-1).body.seats[0].cli, 'claude', 'reviewer 1 follows the new Rules seat without a manual pick');
});

// Bug it catches: the chat's /review armed a review while Review plan was locked (a decision has no pick and the plan
// has no saved mockup, so stage 4 is shut), and Confirm and run started paid reviewer and Judge seats on an unfinished plan.
test('/review on a plan whose Review plan is locked arms nothing and says why', async () => {
  const w = await page(1, { ...PLAN, saved: { ...PLAN.saved, decision: false, mockup: false }, mockups: [] });
  const f = $(w, '#plan-chat-input');
  f.value = '/review'; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  key(w, 'Enter', f);
  await settle();
  assert.ok(!$(w, '#plan-confirm'), 'no review is armed');
  assert.match($(w, '#plan-chat-log').textContent, /Review plan is locked: Decisions is not done yet/);
  assert.deepEqual(w.planPosts, []);
});

// A draft with no mockup uses the saved picks. Only its start event is available at first.
const empty = { ...PLAN, batch: null, batchFresh: false, mockups: [], round: null, saved: { ...PLAN.saved, mockup: false, review: false } };
async function confirmDraft(list = [empty]) {
  const w = await page(4, list);
  w.logReply = { events: [{ run: 3, kind: 'start', cli: 'claude' }], cursor: 1, more: false };
  const draft = $(w, '#plan-rv-draft');
  assert.equal(draft.textContent, list[0].batch ? 'Draft again' : 'Draft issues');
  draft.click();
  assert.deepEqual(w.planPosts, []);
  await settle();
  const bar = $(w, '#plan-bar').textContent;
  $(w, '#plan-confirm').click();
  await settle(); await settle(); await settle();
  return { w, bar };
}
// The draft's end event, of state end, read at the next read of its log (LOG_MS later).
async function endDraft(w, end) {
  w.logReply = { events: [{ run: 3, kind: 'end', state: end, reason: end === 'done' ? null : 'the batch block is not closed' }], cursor: 2, more: false };
  advance(w, 2000); await settle(); await settle(); await settle();
  return w.planPosts.map((p) => p.url);
}
test('a draft without a mockup never buys a review until Run review is confirmed', async () => {
  const { w, bar } = await confirmDraft();
  assert.match(bar, /saved picks, no mockup and chat.*No estimate.*Final cost unknown/);
  assert.deepEqual(w.planPosts, [{ url: `api/plans/${PLAN.id}/draft`, body: { repo: 'sample', rev: PLAN.planRev } }]);
  assert.ok(w.logAsks.includes(`api/plans/${PLAN.id}/log?repo=sample&cursor=0`));
  const current = { ...empty, batch: PLAN.batch, batchFresh: true, planRev: 4 };
  w.plansReply = () => ({ ok: true, json: async () => [current] });
  assert.deepEqual(await endDraft(w, 'done'), [`api/plans/${PLAN.id}/draft`]);
  assert.match($(w, '.plan-review').textContent, /Current draft · 2 issues/);
  $(w, '#plan-rv-run').click();
  assert.equal(w.planPosts.length, 1);
  assert.match($(w, '#plan-bar').textContent, /reviewers ~\$0.30, Judge ~\$1.20/);
  assert.match($(w, 'dialog.plan-confirm').textContent, /Review seats can exceed the cap/);
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.equal(w.planPosts[1].url, `api/plans/${PLAN.id}/review`);
});

test('a failed draft shows its reason and offers retry without launching reviewers', async () => {
  const { w } = await confirmDraft();
  w.plansReply = () => ({ ok: true, json: async () => [{ ...empty, state: 'failed', run: 3, draftRun: 3, reason: 'the batch block is not closed' }] });
  assert.deepEqual(await endDraft(w, 'failed'), [`api/plans/${PLAN.id}/draft`]);
  assert.match($(w, '#plan-chat-log').textContent, /The run ended failed: the batch block is not closed/);
  assert.match($(w, '#plan-bar').textContent, /Draft · the batch block is not closed.*Retry last turn/);
});

test('Draft again warns about replacement and a changed pick disables review', async () => {
  const { w, bar } = await confirmDraft([{ ...PLAN, mockups: [...PLAN.mockups, { name: 'v2', sha256: SHA }] }]);
  assert.match(bar, /newest mockup v2.*replaces the existing draft/);
  const updated = { ...PLAN, batch: [...PLAN.batch, { ...PLAN.batch[1], at: 3 }], planRev: 4 };
  w.plansReply = () => ({ ok: true, json: async () => [updated] });
  assert.deepEqual(await endDraft(w, 'done'), [`api/plans/${PLAN.id}/draft`]);
  assert.match($(w, '.plan-review').textContent, /Current draft · 3 issues/);
  updated.decisions = [{ ...PLAN.decisions[0], chosen: 'B' }];
  updated.batchFresh = false;
  updated.planRev++;
  advance(w, 30000); await settle(); await settle();
  assert.ok($(w, '#plan-rv-run').disabled);
  const f = $(w, '#plan-chat-input');
  typeIn(w, '#plan-chat-input', '/review');
  key(w, 'Enter', f);
  await settle();
  assert.match($(w, '#plan-chat-log').textContent, /Save a current draft/);
  assert.equal(w.planPosts.length, 1);
});

test('Review links open the requested section even before picks or a batch exist', async () => {
  const p = { ...empty, saved: { ...empty.saved, decision: false } };
  const w = await page(4, p);
  const go = (label, stage) => {
    const b = [...w.document.querySelectorAll('.plan-stage button')].find((x) => x.textContent === label);
    assert.ok(b, label);
    b.click();
    assert.equal($(w, '.plan-stage').dataset.stage, String(stage), label);
  };
  assert.ok($(w, '#plan-rv-draft').disabled);
  go('Open decisions', 2);
  $(w, '#plan-stage-5').click();
  go('Draft & review', 4);
  w.plansReply = () => ({ ok: true, json: async () => [empty] });
  advance(w, 30000); await settle(); await settle();
  $(w, '#plan-stage-3').click();
  go('Draft & review →', 4);
  w.plansReply = () => ({ ok: true, json: async () => [PLAN] });
  advance(w, 30000); await settle(); await settle();
  $(w, '#plan-stage-2').click();
  go('Draft & review →', 4);
  $(w, '#plan-stage-3').click();
  go('Draft & review →', 4);
  go('Read & edit', 5);
  assert.match($(w, '#plan-file-preview').textContent, /Issue 2/);
  $(w, '#plan-stage-4').click();
  go('Check issues →', 5);
});

test('switching plans during a draft cannot buy a review in the background', async () => {
  const other = { ...PLAN, id: 'fedcba987654', state: 'running', run: 5, batchFresh: true, created: '2026-12-08T04:00:00Z' };
  const { w } = await confirmDraft([{ ...PLAN, batchFresh: false }, other]);
  $(w, '#plan-back').click(); await settle();
  $(w, `#plan-resume-${other.id}`).click(); await settle(); await settle();
  advance(w, 5000); await settle(); await settle();  // the page's own 5 s list read, which follows the run in view
  assert.ok(w.logAsks.includes(`api/plans/${other.id}/log?repo=sample&cursor=0`), 'the opened plan\'s run is followed');
  assert.deepEqual(await endDraft(w, 'done'), [`api/plans/${PLAN.id}/draft`]);
});

// Issue 3269 (D4, D9). Bug it catches: Review plan shows no cost, so the owner confirms a paid round without seeing
// it; the figure leaves out the Judge or keeps the last list's seatUsd; or a seat with no cost gives a figure too low.
test('Review plan shows the round\'s estimate from the plan list and arms the review', async () => {
  // The one Codex reviewer at $0.26 and the Claude Judge at $0.50: $0.76 in all.
  const costs = (codex) => ({ ...PLAN, seatUsd: [...(codex === null ? [] : [{ cli: 'codex', model: 'gpt-6.1-sol', effort: 'medium', usd: codex, n: 1 }]),
    { cli: 'claude', model: 'claude-opus-5-5', effort: 'high', usd: 0.5, n: 1 }] });
  const w = await page(4, costs(0.26));
  const btn = () => $(w, '#plan-rv-run');
  assert.equal(btn().textContent, 'Run review');
  btn().click();
  await settle();
  assert.ok($(w, '#plan-confirm'), 'the bar has its confirm');
  assert.match($(w, '#plan-bar').textContent, /plan review.*~\$0.76 total/);
  $(w, '#plan-cancel').click();
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([costs(0.4)]) });
  advance(w, 30000); await settle(); await settle();  // the page's own 30 s list read, while no plan runs
  btn().click();
  assert.match($(w, '#plan-bar').textContent, /~\$0.90 total/);
  $(w, '#plan-cancel').click();
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([costs(null)]) });
  advance(w, 30000); await settle(); await settle();
  btn().click();
  assert.match($(w, '#plan-bar').textContent, /no estimate total/);
});
