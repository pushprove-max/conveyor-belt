// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { deliver, settle, full, cases } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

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
async function page(plan) {
  const d = full();
  const { reviewer } = d.panels.rules.data.modelSettings;
  reviewer.allowed.codex.push('gpt-6.2-sol');
  reviewer.allowed.claude.push('claude-opus-5-5');
  const w = v2({ query: '?tab=plan' }), fetch = w.fetch;
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve(Array.isArray(plan) ? plan : [plan]) });
  w.planPosts = [];
  const answer = (ok, status, t) => Promise.resolve({ ok, status, text: () => Promise.resolve(t) });
  w.fetch = (url, opt) => {
    if (url === `plan/mockup?repo=sample&id=${PLAN.id}&name=v1&sha256=${SHA}&source=1`) {
      return Promise.resolve({ ok: true, headers: new w.Headers({ 'Content-Type': 'text/plain' }), text: async () => '<button>Save</button>' });
    }
    if (!opt || !/^api\/plans(\/|$)/.test(url)) return fetch(url, opt);
    const body = JSON.parse(opt.body);
    w.planPosts.push({ url, body });
    return answer(true, 202, `{"plan":"${PLAN.id}","run":3,"runId":"${PLAN.id}.3"}`);
  };
  deliver(w, d);
  await settle(); await settle();
  $(w, '.saved-card .btn-primary').click();
  return w;
}
// Bug it catches: a plan whose review round ran had no Stop, as the bar offered one for a running planner turn alone,
// so its seats ran on and spent; or the stop named no round, so a newer round started since was the one stopped.
test('Stop review must name the running round and disappear after it ends', async () => {
  const running = { ...PLAN, round: { ...ROUND, round: 2, state: 'running', findings: [], previousP0: 1 } };
  const stopped = { ...PLAN, round: { ...running.round, state: 'stopped', reason: 'stopped by plan stop' } };
  const w = await page(running);
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([w.planPosts.some((x) => /\/stop$/.test(x.url)) ? stopped : running]) });
  $(w, `#plan-stop-review-${PLAN.id}`).click();
  await settle(); await settle(); await settle();
  assert.deepEqual(JSON.parse(JSON.stringify(w.planPosts)), [{ url: `api/plans/${PLAN.id}/stop`, body: { repo: w.planPosts[0].body.repo, round: 2, rev: PLAN.planRev } }]);
  assert.ok(!w.document.getElementById(`plan-stop-review-${PLAN.id}`), 'no Stop is left for the stopped round');
});

test('Plan records a finding against its round and sends the selected seats on review', async () => {
  const w = await page(PLAN);
  $(w, '#plan-document').click();
  await settle();
  assert.match($(w, '.plan-file-controls').textContent, /M1 button "Save"/);
  $(w, '#btn-open-drawer').click();
  $(w, '#plan-rv-defer-0').click();
  await settle(); await settle();
  const [decision] = w.planPosts;
  assert.equal(decision.url, `api/plans/${PLAN.id}/decide`);
  assert.deepEqual([decision.body.finding, decision.body.round, decision.body.how], ['F1', 1, 'defer']);
  $(w, '#plan-rv-setup').click();
  const model = $(w, '#plan-rv1-model');
  model.value = 'claude claude-opus-5-5';
  model.dispatchEvent(new w.Event('change'));
  $(w, '#plan-rv-run').click();
  assert.equal(w.planPosts.length, 1);
  $(w, '#plan-confirm').click();
  await settle();
  const review = w.planPosts[1];
  assert.equal(review.url, `api/plans/${PLAN.id}/review`);
  assert.equal(review.body.seats[0].model, 'claude-opus-5-5');
});
