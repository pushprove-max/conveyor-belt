// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { deliver, settle, seen, full, cases, cssAt, advance } from './dashboard-view.helpers.mjs';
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
// (planledgeragg(): $0.30 a Codex seat at medium, $1.20 a Claude Opus one at high, the Reviewer and Judge roles' first
// seats), and ROUND.
const PLAN = { id: '0123456789ab', planRev: 3, cli: 'claude', model: 'claude-opus-5-5', effort: 'high', planusd: 5, state: 'done', run: 2,
  created: '2026-12-08T05:00:00Z', updated: '2026-12-08T05:01:00Z', reason: '', spent: 0.6, saved: { decision: true, mockup: true, review: true, filed: false },
  batch: [1, 2].map((at) => ({ at, title: 'Issue ' + at, body: 'Details', ui: false, mockupLines: null, mockupRanges: null,
    batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok' })),
  decisions: [{ id: 'D-01', title: 'Store', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] }, { id: 'D-02', title: 'Layout', options: [{ id: 'A', name: 'Tabs' }, { id: 'B', name: 'Stack' }] }],
  mockups: [{ name: 'v1', sha256: SHA }], seatsMax: 6, round: ROUND, batchFresh: true,
  seatUsd: [{ cli: 'codex', model: 'gpt-6.1-sol', effort: 'medium', usd: 0.3, n: 2 }, { cli: 'claude', model: 'claude-opus-5-5', effort: 'high', usd: 1.2, n: 1 }] };
async function page(plan, prices, edit) {
  const d = full();
  const { reviewer } = d.panels.rules.data.modelSettings;
  reviewer.models.codex.push('gpt-6.3-astra');
  reviewer.models.claude.push('claude-opus-5-5');
  if (prices) d.panels.rules.data.prices = prices;
  if (edit) edit(d);
  const w = v2({ query: '?tab=plan' }), fetch = w.fetch;
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve(Array.isArray(plan) ? plan : [plan]) });
  w.planPosts = [];
  let round = 0;
  const answer = (ok, status, t) => Promise.resolve({ ok, status, text: () => Promise.resolve(t) });
  w.fetch = (url, opt) => {
    if (url === `plan/mockup?repo=sample&id=${PLAN.id}&name=v1&sha256=${SHA}&source=1`) {
      return Promise.resolve({ ok: true, headers: new w.Headers({ 'Content-Type': 'text/plain' }), text: async () => '<button>Save</button>' });
    }
    if (opt?.method !== 'POST' || !/^api\/plans(\/|$)/.test(url)) return fetch(url, opt);
    const body = JSON.parse(opt.body);
    w.planPosts.push({ url, body });
    if (url.endsWith('/review')) return answer(true, 202, `conveyor: plan ${PLAN.id}: review round ${++round} started`);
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
  // A failed poll used to lock both Stop controls even with a known review target.
  $(w, '#plan-document').click();
  w.plansReply = () => ({ ok: false, status: 503, text: async () => 'Host busy' });
  advance(w, 2000);
  await settle();
  assert.ok($(w, '#plan-retry'));
  const banner = () => $(w, `#plan-stop-review-${PLAN.id}`);
  const review = () => $(w, '#plan-review-stop');
  assert.equal(banner().disabled, false);
  assert.equal(review().disabled, false);
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([w.planPosts.some((x) => /\/stop$/.test(x.url)) ? stopped : running]) });
  review().click();
  assert.equal(review().textContent, 'Stopping');
  assert.equal(review().getAttribute('aria-busy'), 'true');
  assert.equal(banner().textContent, 'Stopping');
  assert.equal(banner().getAttribute('aria-busy'), 'true');
  await settle(); await settle(); await settle();
  assert.deepEqual(JSON.parse(JSON.stringify(w.planPosts)), [{ url: `api/plans/${PLAN.id}/stop`, body: { repo: w.planPosts[0].body.repo, round: 2, rev: PLAN.planRev } }]);
  assert.ok(!w.document.getElementById(`plan-stop-review-${PLAN.id}`), 'no Stop is left for the stopped round');
});

test('a failed refresh keeps prior P0 blockers and seat errors visible without announcing review ready', async () => {
  const running = { ...ROUND, round: 2, state: 'running', findings: [], previousP0: 2,
    seats: ROUND.seats.slice(0, 2).map((s) => ({ ...s, status: 'running', reason: null })) };
  const plan = { ...PLAN, saved: { ...PLAN.saved, review: false }, round: running };
  const w = await page(plan);
  $(w, '#plan-document').click();
  await settle();
  $(w, '#btn-open-drawer').click();
  const results = () => $(w, '.plan-review-drawer[open] #drawer-results').textContent;
  async function update(next) {
    w.plansReply = () => ({ ok: true, status: 200, json: async () => [next] });
    seen(w, false);
    seen(w, true);
    await settle(); await settle();
  }
  await update({ ...plan, round: { ...running, state: 'failed', consensus: { ok: 0, of: 2, failed: 2 },
    seats: [seat(1, 'reviewer', 'architecture', 'failed', 'timed out'), ROUND.seats[1]] } });
  assert.match(results(), /Review failed · 0 of 2 reviewers answered/);
  assert.match(results(), /Reviewer 1 \(architecture\) failed: timed out/);
  assert.match(results(), /Reviewer 2 \(security\) failed: exit 1: 429 Too Many Requests/);
  assert.match(results(), /2 open P0 findings.*block filing/);
  assert.doesNotMatch(results(), /Reviewed by|\b0 findings/);
  const toast = $(w, '.toast-stack').textContent;
  assert.match(toast, /review failed/);
  assert.doesNotMatch(toast, /review ready/);
  await update({ ...PLAN, round: { ...ROUND, round: 3 } });
  assert.match(results(), /1 of 3 reviewers answered/);
  assert.match(results(), /429 Too Many Requests/);
  assert.match(results(), /skipped: no lens/);
  assert.doesNotMatch(results(), /block filing|timed out/);
});

test('the start banner survives a lagging list but disappears when the open drawer shows the running review', async () => {
  const plan = { ...PLAN, round: null, saved: { ...PLAN.saved, review: false } };
  const w = await page(plan);
  $(w, '#plan-document').click();
  await settle();
  $(w, '#btn-open-drawer').click();
  $(w, '#btn-run-rev').click();
  await settle(); await settle();
  assert.match($(w, '#plan-bar').textContent, /review round 1 started/);
  plan.round = { ...ROUND, state: 'running', findings: [] };
  for (const value of [true, false]) {
    Object.defineProperty(w.document, 'hidden', { configurable: true, value });
    w.document.dispatchEvent(new w.Event('visibilitychange'));
  }
  await settle(); await settle();
  assert.match($(w, '.plan-review-drawer[open] #drawer-meta').textContent, /Review running/);
  assert.doesNotMatch($(w, '#plan-bar').textContent, /review round 1 started/);
});

test('closing the drawer must not hide review progress, results or failure on the document', async () => {
  const plan = { ...PLAN, round: { ...ROUND, state: 'running', findings: [] },
    live: { kind: 'review', run: 1, startedAt: PLAN.updated } };
  const w = await page(plan);
  $(w, '#plan-document').click();
  await settle();
  const strip = () => $(w, '#plan-document-view .plan-doc-head ~ .plan-review-status');
  const check = (pattern) => {
    assert.match($(w, '#btn-open-drawer').textContent, pattern);
    assert.match(strip().textContent, pattern);
  };
  check(/round 1 running/);
  assert.match(strip().textContent, /codex · gpt-6\.1-sol/);
  assert.match(strip().querySelector('time').textContent, /\d+m \d+s/);
  assert.equal(strip().querySelector('button').textContent, 'Stop review');
  const next = { ...PLAN, round: { ...plan.round, state: 'stopped', reason: 'stopped by plan stop' } };
  w.plansReply = () => ({ ok: true, status: 200, json: async () => [w.planPosts.length ? next : plan] });
  strip().querySelector('button').click();
  await settle(); await settle(); await settle();
  assert.equal(w.planPosts[0].body.round, 1);
  check(/round 1 stopped/);
  assert.match(strip().textContent, /stopped by plan stop/);
  async function refresh(round) {
    next.round = round;
    for (const value of [true, false]) {
      Object.defineProperty(w.document, 'hidden', { configurable: true, value });
      w.document.dispatchEvent(new w.Event('visibilitychange'));
    }
    await settle(); await settle();
  }
  await refresh({ ...ROUND, round: 2, findings: [] });
  check(/round 2 done · 0 findings \(0 open\)/);
  assert.match(strip().textContent, /codex · gpt-6\.1-sol/);
  await refresh({ ...ROUND, round: 3, stale: true, findings: [
    { ...ROUND.findings[0], disposition: { state: 'accept' } }, ROUND.findings[1]] });
  check(/2 findings \(1 open\).*Stale/);
  await refresh({ ...ROUND, round: 4, state: 'failed', findings: [], reason: 'exit 1: 429 Too Many Requests' });
  check(/round 4 failed/);
  assert.match(strip().textContent, /429 Too Many Requests/);
  strip().querySelector('button').click();
  assert.ok($(w, '.plan-review-drawer[open]'));
});

test('the drawer sorts findings by severity and distinguishes the two red levels by name', async () => {
  const findings = ['P3', 'P1', 'P2', 'P0'].map((severity, i) => ({ ...ROUND.findings[0], id: 'F' + (i + 1), severity }));
  const w = await page({ ...PLAN, round: { ...ROUND, findings } });
  $(w, '#plan-document').click();
  await settle();
  $(w, '#btn-open-drawer').click();
  const badges = w.document.querySelectorAll('#drawer-findings .sev');
  assert.deepEqual(Array.from(badges, (b) => [b.textContent, b.classList.contains('is-high'), b.classList.contains('is-warn')]),
    [['P0 · Blocker', true, false], ['P1 · High', true, false], ['P2', false, true], ['P3', false, false]]);
});

test('optional review posts only the selected reviewer, highlights the quoted task and records each choice on its own round', async () => {
  const plan = { ...PLAN, round: null, saved: { ...PLAN.saved, review: false } };
  const w = await page(plan);
  $(w, '#plan-file-step').click();
  await settle();
  assert.match($(w, '.plan-file-controls').textContent, /M1 button "Save"/);
  $(w, '#plan-document').click();
  $(w, '#btn-open-drawer').click();
  // A draft without images used to show an empty screenshot section, and backdrop clicks left the drawer open.
  assert.doesNotMatch($(w, '.plan-doc').textContent, /Attached reference screenshots/);
  assert.equal($(w, '.plan-doc .shot-thumbs'), null);
  assert.match($(w, '#drawer-results .review-empty').textContent, /optional review/);
  $(w, '.plan-review').click();
  $(w, '.plan-review-drawer[open]').click();
  assert.equal($(w, '.plan-review-drawer'), null);
  $(w, '#btn-open-drawer').click();
  const choose = (id, value) => {
    const field = $(w, '#r-' + id);
    field.value = value;
    assert.equal(field.value, value);
    field.dispatchEvent(new w.Event('change'));
  };
  assert.equal($(w, '#r-cli').value, 'codex');
  choose('cli', 'claude');
  assert.equal($(w, '#r-model').value, 'claude-opus-5-5');
  choose('cli', 'codex');
  choose('model', 'gpt-6.3-astra');
  choose('effort', 'low');
  choose('effort', 'high');
  const click = async (label) => {
    const b = [...w.document.querySelectorAll('.plan-review-drawer button')].find((el) => el.textContent === label);
    b.click();
    await settle(); await settle();
    return w.planPosts.at(-1);
  };
  const reviewer = { cli: 'codex', model: 'gpt-6.3-astra', effort: 'high', lens: 'general' };
  const fresh = (round) => {
    plan.saved.review = true;
    plan.round = { ...ROUND, round, seats: [{ ...ROUND.seats[0], ...reviewer }],
      findings: [{ ...ROUND.findings[0], quotes: [{ artifact: 'decision/batch', anchor: 'Issue 2' }] }, ROUND.findings[1]] };
  };
  assert.equal(w.planPosts.length, 0);
  fresh(1);
  const base = 'api/plans/' + PLAN.id;
  assert.deepEqual(await click('Run optional review Paid run'), { url: base + '/review', body: { repo: 'sample', rev: PLAN.planRev, seats: [reviewer] } });
  // A fast review can finish before the first list refresh and leave the start banner over its results.
  assert.equal($(w, '.plan-review-drawer[open] .finding')?.dataset.finding, 'F1');
  assert.doesNotMatch($(w, '#plan-bar').textContent, /review round 1 started/);
  const card = $(w, '.finding');
  card.dispatchEvent(new w.MouseEvent('mouseenter'));
  assert.equal($(w, '.task-row.highlighted').id, 'task-2');
  card.dispatchEvent(new w.MouseEvent('mouseleave'));
  assert.equal($(w, '.task-row.highlighted'), null);
  // Keyboard users must be able to find and reach the quoted task behind the modal.
  const link = card.querySelector('a[href="#task-2"]');
  link.focus();
  assert.equal($(w, '.task-row.highlighted').id, 'task-2');
  link.blur();
  assert.equal($(w, '.task-row.highlighted'), null);
  link.click();
  assert.equal(w.document.activeElement.id, 'task-2');
  $(w, '#btn-open-drawer').click();
  assert.match($(w, '#drawer-results').textContent, /Accept finding records your decision\. Then click Re-draft here to put it in the plan\./);
  plan.round.findings[0].disposition = { state: 'accept' };
  plan.round.stale = true;
  plan.round.staleBy = 'accept';
  plan.saved.review = false;
  assert.deepEqual(await click('Accept finding'), { url: base + '/decide',
    body: { repo: 'sample', round: 1, decided: 0, finding: 'F1', how: 'accept' } });
  assert.match($(w, '.finding.accepted').textContent, /Accepted/);
  assert.deepEqual(Array.from(w.document.querySelectorAll('.finding.accepted button'), b => b.textContent), ['Reopen']);
  assert.ok($(w, '#accept-F2') && $(w, '#decline-F2'), 'other open findings keep Accept finding and Dismiss after an accept');
  fresh(2);
  advance(w, 2500);
  await click('Run optional review Paid run');
  plan.round.findings[1] = { ...ROUND.findings[1], disposition: { state: 'decline' } };
  // A read-only refresh must lock writes without trapping the owner in the dialog.
  w.plansReply = () => ({ ok: true, headers: new w.Headers({ 'X-Plan-Access': 'read' }), json: async () => [plan] });
  const dismiss = $(w, '#decline-F2');
  assert.equal(dismiss.textContent, 'Dismiss');
  dismiss.click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts.at(-1), { url: base + '/decide',
    body: { repo: 'sample', round: 2, decided: 0, finding: 'F2', how: 'decline', reason: 'Dismissed in Plan' } });
  assert.equal($(w, '.finding.dismissed .chip-quiet').textContent, 'Dismissed');
  assert.ok($(w, '.finding.dismissed #open-F2').disabled, 'read-only refresh locks Reopen');
  assert.ok($(w, '#btn-run-rev').disabled);
  await click('Close');
  assert.equal($(w, '.plan-review-drawer'), null);
  assert.equal(w.planPosts.length, 4);
});

test('a refresh without X-Plan-Access locks review writes but leaves Close available', async () => {
  const plan = { ...PLAN, round: null, saved: { ...PLAN.saved, review: false } };
  const w = await page(plan);
  $(w, '#plan-document').click();
  await settle();
  $(w, '#btn-open-drawer').click();
  w.plansReply = () => ({ ok: true, headers: new w.Headers(), json: async () => [plan] });
  $(w, '#btn-run-rev').click();
  await settle(); await settle();
  assert.equal(w.planPosts.length, 1);
  assert.ok($(w, '#btn-run-rev').disabled);
  $(w, '#plan-review-close').click();
  assert.equal($(w, '.plan-review-drawer'), null);
});

// Bug it catches (#3603): the Review drawer omitted the selected reviewer model's per-1M token pricing.
test('the review drawer shows the selected reviewer model price per 1M tokens and updates on selection', async () => {
  const rate = (m, i, o) => ({ model: m, input: i, output: o, cacheRead: i / 10 });
  const prices = { builtIn: [rate('gpt-6.1-sol', 2, 8), rate('claude-opus-5-5', 5, 25)],
    aliases: {}, names: {}, overrides: {}, seen: [], missing: [] };
  const w = await page({ ...PLAN, round: null, saved: { ...PLAN.saved, review: false } }, prices);
  $(w, '#plan-document').click();
  await settle();
  $(w, '#btn-open-drawer').click();
  const price = () => $(w, '.plan-review .plan-seat-price')?.textContent;
  assert.equal(price(), '$2 / $8 per 1M');
  const choose = (id, value) => {
    const field = $(w, '#r-' + id);
    field.value = value;
    field.dispatchEvent(new w.Event('change'));
  };
  choose('cli', 'claude');
  assert.equal(price(), '$5 / $25 per 1M');
  choose('cli', 'codex');
  choose('model', 'gpt-6.3-astra');
  assert.equal(price(), 'No price (not listed)');
});

// Bug it catches (E1 / #3608 D1): picking an Antigravity model with an embedded effort suffix in the Review drawer
// left #r-effort enabled as a dead control whose changes planSeatMove silently undid, with no tooltip explaining why.
test('the review drawer locks Effort with tooltip on embedded-effort Antigravity models and unlocks on suffix-free models', async () => {
  const plan = { ...PLAN, round: null, saved: { ...PLAN.saved, review: false } };
  const w = await page(plan, null, (d) => {
    const rev = d.panels.rules.data.modelSettings.reviewer;
    rev.clis.antigravity = { models: ['gemini-4-neon-high', 'gemini-4-neon-medium', 'gemini-3.1-pro'], efforts: ['low', 'medium', 'high', 'xhigh'] };
    rev.models.antigravity = [];
    rev.modelEfforts = {
      'gemini-4-neon-high': ['low', 'medium', 'high'],
      'gemini-4-neon-medium': ['low', 'medium', 'high'],
      'gemini-3.1-pro': ['low', 'medium', 'high'],
    };
  });
  $(w, '#plan-document').click();
  await settle();
  $(w, '#btn-open-drawer').click();
  const choose = (id, value) => {
    const field = $(w, '#r-' + id);
    field.value = value;
    field.dispatchEvent(new w.Event('change'));
  };
  assert.equal($(w, '#r-effort').disabled, false, 'non-embedded model keeps Reviewer Effort enabled');
  assert.equal($(w, '#r-effort').title, '');
  choose('cli', 'antigravity');
  assert.equal($(w, '#r-model').value, 'gemini-4-neon-high');
  assert.equal($(w, '#r-effort').value, 'high');
  assert.equal($(w, '#r-effort').disabled, true, 'embedded-effort model locks Reviewer Effort');
  assert.match($(w, '#r-effort').title, /Effort \(high\) is set by the selected model/);
  choose('model', 'gemini-4-neon-medium');
  assert.equal($(w, '#r-effort').value, 'medium');
  assert.equal($(w, '#r-effort').disabled, true);
  assert.match($(w, '#r-effort').title, /Effort \(medium\) is set by the selected model/);
  $(w, '#btn-run-rev').click();
  await settle(); await settle();
  assert.deepEqual(JSON.parse(JSON.stringify(w.planPosts)), [{
    url: `api/plans/${PLAN.id}/review`,
    body: { repo: 'sample', rev: PLAN.planRev, seats: [{ cli: 'antigravity', model: 'gemini-4-neon-medium', effort: 'medium', lens: 'general' }] },
  }]);
  choose('model', 'gemini-3.1-pro');
  assert.equal($(w, '#r-effort').disabled, false, 'suffix-free Antigravity model unlocks Reviewer Effort');
  assert.equal($(w, '#r-effort').title, '');
  choose('effort', 'low');
  assert.equal($(w, '#r-effort').value, 'low');
});

// Bug it catches (#3608 D3, E1): Run Optional Review omitted its .cost-hint cue, showed the planner's runUsd instead
// of the host's per-seat review cost (seatUsd), or attached .cost-hint to free drawer actions.
test('Run Optional Review renders .cost-hint from seatUsd, ignores planner runUsd, and leaves free drawer actions unmarked', async () => {
  const w = await page({ ...PLAN, runUsd: 0.15 });
  $(w, '#plan-document').click();
  await settle();
  $(w, '#btn-open-drawer').click();
  const hint = (sel) => $(w, `${sel} .cost-hint`);
  const choose = (id, value) => {
    const field = $(w, '#r-' + id);
    field.value = value;
    field.dispatchEvent(new w.Event('change'));
  };
  assert.equal($(w, '#r-cli').value, 'codex');
  assert.equal(hint('#btn-run-rev')?.textContent, 'Paid run', 'unpriced codex high review seat shows Paid run');
  choose('effort', 'medium');
  assert.equal(hint('#btn-run-rev')?.textContent, '~$0.30', 'priced codex medium review seat shows seatUsd');
  choose('cli', 'claude');
  assert.equal($(w, '#r-model').value, 'claude-opus-5-5');
  assert.equal(hint('#btn-run-rev')?.textContent, 'Paid run', 'unpriced claude medium review seat shows Paid run');
  choose('effort', 'high');
  assert.equal(hint('#btn-run-rev')?.textContent, '~$1.20', 'matching planner seat shows review seatUsd ($1.20), not planner runUsd ($0.15)');
  choose('effort', 'low');
  assert.equal(hint('#btn-run-rev')?.textContent, 'Paid run', 'unpriced reviewer effort reverts to Paid run');
  for (const sel of ['#plan-review-close', '#accept-F1', '#decline-F1']) {
    assert.equal(hint(sel), null, `free drawer button ${sel} has no .cost-hint`);
  }
});

// Bug it catches (#3909): findingCardEl() rendered review finding details as plain text instead of formatted Markdown.
test('review finding detail renders formatted Markdown safely through PLAN_MD.el()', async () => {
  const detail = '### Cause\n> Check **bold**, ~~old~~, and `code`.\n\n- [ ] Fix it\n\n<img src=x onerror=alert(1)>';
  const w = await page({ ...PLAN, round: { ...ROUND, findings: [{ ...ROUND.findings[0], detail }] } });
  $(w, '#plan-document').click();
  await settle();
  $(w, '#btn-open-drawer').click();
  const body = $(w, '#drawer-findings .finding .plan-md');
  assert.ok(body.classList.contains('board-from'));
  assert.equal(body.querySelector('h4.plan-md-h').textContent, 'Cause');
  assert.equal(body.querySelector('blockquote strong').textContent, 'bold');
  assert.equal(body.querySelector('blockquote del').textContent, 'old');
  assert.equal(body.querySelector('code.why-code').textContent, 'code');
  assert.equal(body.querySelector('input.plan-md-check').checked, false);
  assert.equal(body.querySelector('img'), null);
  assert.match(body.textContent, /<img src=x onerror=alert\(1\)>/);
});

// Bug it catches (#3949): accepting one of 3 open findings locked the other two and reset drawer scroll position.
test('accepting one of three findings keeps buttons on the others and preserves drawer scroll', async () => {
  const findings = [1, 2, 3].map((i) => ({ ...ROUND.findings[0], id: `F${i}`, title: `Finding ${i}`, decided: i - 1 }));
  const plan = { ...PLAN, round: { ...ROUND, findings } };
  const w = await page(plan);
  $(w, '#plan-document').click();
  await settle();
  $(w, '#btn-open-drawer').click();
  $(w, '.plan-review.drawer').scrollTop = 180;
  plan.round = { ...plan.round, stale: true, staleBy: 'accept', staleWhy: 'the finding F1 was accepted: the plan must change and be reviewed again',
    findings: [{ ...findings[0], disposition: { state: 'accept' }, decided: 1 }, findings[1], findings[2]] };
  plan.saved = { ...plan.saved, review: false };
  $(w, '#accept-F1').click();
  await settle(); await settle();
  assert.equal($(w, '.finding.accepted button').textContent, 'Reopen');
  for (const id of ['F2', 'F3']) {
    assert.ok($(w, `#accept-${id}`), `${id} keeps Accept finding`);
    assert.ok($(w, `#decline-${id}`), `${id} keeps Dismiss`);
  }
  assert.equal($(w, '.plan-review.drawer').scrollTop, 180, 'drawer scroll stays after accept');
  // Reopening must target the decision we saw, even if the next list has already cleared it.
  plan.round = { ...ROUND, findings };
  plan.saved = PLAN.saved;
  $(w, '#open-F1').click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts.at(-1), { url: `api/plans/${PLAN.id}/decide`,
    body: { repo: 'sample', round: 1, decided: 1, finding: 'F1', how: 'open' } });
  assert.ok($(w, '#accept-F1'));
});

// Bug it catches (#3949): bulk selection bar, single-request Accept selected / Accept all, persistence across redraw,
// close and list reload, dropping decided findings, hiding when non-decidable or unread, and preserving selection on refusal.
test('review drawer supports selecting open findings, Accept selected, Accept all, persistence and error handling', async () => {
  const findings = [1, 2, 3].map((i) => ({ ...ROUND.findings[0], id: `F${i}`, title: `Gap ${i}`, decided: i - 1 }));
  const plan = { ...PLAN, round: { ...ROUND, findings } };
  const w = await page(plan);
  let resolvePost = null;
  let nextReply = { ok: true, status: 200, text: 'ok' };
  const origFetch = w.fetch;
  w.fetch = (url, opt) => {
    if (opt && url.endsWith('/decide')) {
      const body = JSON.parse(opt.body);
      w.planPosts.push({ url, body });
      return new Promise((resolve) => {
        resolvePost = () => resolve({ ok: nextReply.ok, status: nextReply.status, text: async () => nextReply.text });
      });
    }
    return origFetch(url, opt);
  };
  $(w, '#plan-document').click();
  await settle();
  $(w, '#btn-open-drawer').click();
  const bulk = () => $(w, '.plan-review-bulk');
  const allBox = () => $(w, '#plan-review-select-all');
  const selBtn = () => $(w, '#plan-review-accept-selected');
  const allBtn = () => $(w, '#plan-review-accept-all');
  assert.equal($(w, '#select-F1').getAttribute('aria-label'), 'Select Gap 1');
  assert.equal(allBox().checked, false);
  assert.equal(allBox().indeterminate, false);
  assert.equal($(w, '.plan-review-count').textContent, '0 of 3 selected');
  assert.equal(selBtn().textContent, 'Accept selected (0)');
  assert.equal(selBtn().disabled, true);
  assert.equal(allBtn().textContent, 'Accept all 3 open');
  assert.equal(allBtn().disabled, false);

  // Partial selection -> indeterminate Select all, persists across close/reopen and plan list reload.
  $(w, '#select-F1').click();
  $(w, '#select-F3').click();
  assert.equal(allBox().checked, false);
  assert.equal(allBox().indeterminate, true);
  assert.equal($(w, '.plan-review-count').textContent, '2 of 3 selected');
  assert.equal(selBtn().textContent, 'Accept selected (2)');
  assert.equal(selBtn().disabled, false);
  $(w, '#plan-review-close').click();
  // Closing resets reviewSel in renderParts so an idle plan list reload patches in place instead of rebuilding.
  const studio = $(w, '.plan-studio');
  for (const value of [true, false]) {
    Object.defineProperty(w.document, 'hidden', { configurable: true, value });
    w.document.dispatchEvent(new w.Event('visibilitychange'));
  }
  await settle(); await settle();
  assert.equal($(w, '.plan-studio'), studio, 'closing drawer keeps renderSig matched on idle reload');
  $(w, '#btn-open-drawer').click();
  assert.equal($(w, '#select-F1').checked, true, 'selection survives close and reopen');
  assert.equal($(w, '#select-F3').checked, true, 'selection survives close and reopen');
  assert.equal($(w, '#select-F2').checked, false);
  for (const value of [true, false]) {
    Object.defineProperty(w.document, 'hidden', { configurable: true, value });
    w.document.dispatchEvent(new w.Event('visibilitychange'));
  }
  await settle(); await settle();
  assert.equal($(w, '.plan-review-count').textContent, '2 of 3 selected', 'selection survives plan list reload');

  // Refused batch request leaves selection, scrolls error into view, and displays host error text.
  $(w, '.plan-review.drawer').scrollTop = 240;
  nextReply = { ok: false, status: 409, text: 'finding F3 was decided again' };
  selBtn().click();
  assert.equal(w.planPosts.length, 1, 'no confirmation step');
  assert.deepEqual(w.planPosts[0], {
    url: `api/plans/${PLAN.id}/decide`,
    body: { repo: 'sample', findings: [{ finding: 'F1', decided: 0 }, { finding: 'F3', decided: 2 }], how: 'accept', round: 1 },
  });
  assert.equal(selBtn().disabled, true, 'Accept selected disabled while running');
  assert.equal(allBtn().disabled, true, 'Accept all disabled while running');
  assert.equal($(w, '#select-F1').disabled, true, 'checkbox disabled while running');
  resolvePost();
  await settle(); await settle();
  assert.equal($(w, '.plan-review.drawer').scrollTop, 0, 'refusal scrolls drawer to show error text');
  assert.equal($(w, '.plan-review-count').textContent, '2 of 3 selected', 'refusal keeps selection');
  assert.match($(w, '.plan-review .why-block').textContent, /finding F3 was decided again/);
  $(w, '.plan-review.drawer').scrollTop = 120;
  $(w, '#select-F2').click();
  assert.equal($(w, '.plan-review.drawer').scrollTop, 120, 'seen error does not jump scroll on later redraw');
  $(w, '#select-F2').click();

  // Successful Accept selected drops decided findings from selection.
  nextReply = { ok: true, status: 200, text: 'ok' };
  plan.round = { ...plan.round, stale: true, staleBy: 'accept', staleWhy: 'the finding F1 was accepted: the plan must change and be reviewed again',
    findings: [{ ...findings[0], disposition: { state: 'accept' }, decided: 1 }, findings[1], { ...findings[2], disposition: { state: 'accept' }, decided: 3 }] };
  plan.saved = { ...plan.saved, review: false };
  selBtn().click();
  resolvePost();
  await settle(); await settle();
  assert.equal($(w, '.plan-review-count').textContent, '0 of 1 selected');
  assert.equal($(w, '#select-F1'), null, 'decided finding loses checkbox');
  assert.equal($(w, '#select-F3'), null, 'decided finding loses checkbox');
  assert.equal(allBtn().textContent, 'Accept all 1 open');

  // Accept all sends all open findings in one request, including unread excluded from open count.
  plan.round = { ...ROUND, findings: [...findings, { id: 'F4', bad: true }] };
  plan.saved = { ...plan.saved, review: true };
  for (const value of [true, false]) {
    Object.defineProperty(w.document, 'hidden', { configurable: true, value });
    w.document.dispatchEvent(new w.Event('visibilitychange'));
  }
  await settle(); await settle();
  assert.equal(allBtn().textContent, 'Accept all 3 open', 'unread finding excluded from open count');
  allBtn().click();
  assert.deepEqual(w.planPosts.at(-1), {
    url: `api/plans/${PLAN.id}/decide`,
    body: { repo: 'sample', findings: [{ finding: 'F1', decided: 0 }, { finding: 'F2', decided: 1 }, { finding: 'F3', decided: 2 }], how: 'accept', round: 1 },
  });
  plan.round = { ...plan.round, stale: true, staleBy: 'accept',
    findings: [...findings.map((f) => ({ ...f, disposition: { state: 'accept' } })), { id: 'F4', bad: true }] };
  plan.saved = { ...plan.saved, review: false };
  resolvePost();
  await settle(); await settle();
  assert.equal(bulk(), null, 'bar hidden when only unread or decided findings remain');

  // Hidden on running, stopped, failed, change-stale.
  for (const round of [
    { ...ROUND, state: 'running', findings: [] },
    { ...ROUND, state: 'stopped', findings },
    { ...ROUND, state: 'failed', findings },
    { ...ROUND, state: 'done', stale: true, staleBy: 'change', staleWhy: 'plan changed', findings },
  ]) {
    plan.round = round;
    for (const value of [true, false]) {
      Object.defineProperty(w.document, 'hidden', { configurable: true, value });
      w.document.dispatchEvent(new w.Event('visibilitychange'));
    }
    await settle(); await settle();
    assert.equal(bulk(), null, `bar hidden for ${round.state}/${round.staleBy}`);
  }
});

async function notePage() {
  const w = await page(PLAN);
  $(w, '#plan-stage-2').click();
  const type = (value) => {
    const field = $(w, '#plan-dec-custom');
    field.value = value;
    field.dispatchEvent(new w.Event('input', { bubbles: true }));
  };
  type('Keep the label');
  return { w, type };
}

test('clearing a note while Apply awaits its reply keeps the accepted turn from reopening stale findings', async () => {
  const { w, type } = await notePage();
  const fetch = w.fetch, reply = Promise.withResolvers();
  w.fetch = (url, opt) => {
    const response = fetch(url, opt);
    return url === `api/plans/${PLAN.id}/step` ? reply.promise.then(() => response) : response;
  };
  $(w, '#plan-apply').click();
  $(w, '#plan-confirm').click();
  await settle();
  assert.match(w.planPosts[0].body.message, /D-01.*Keep the label/);
  type('');
  reply.resolve();
  await settle(); await settle();
  assert.match($(w, '.plan-decisions').textContent, /Review stale/);
  $(w, '#plan-document').click();
  await settle();
  $(w, '#btn-open-drawer').click();
  assert.equal($(w, '#accept-F1'), null);
});

test('clearing a decision note restores finding controls only if no earlier note was sent', async () => {
  const { w, type } = await notePage();
  assert.match($(w, '.plan-decisions').textContent, /Review stale/);
  type('');
  assert.doesNotMatch($(w, '.plan-decisions').textContent, /Review stale/);
  $(w, '#plan-document').click();
  await settle();
  $(w, '#btn-open-drawer').click();
  assert.equal($(w, '#accept-F1').disabled, false);
  assert.equal($(w, '#decline-F1').disabled, false);
  assert.equal(w.planPosts.length, 0);

  $(w, '#plan-review-close').click();
  $(w, '#plan-stage-2').click();
  type('Keep the label');
  $(w, '#plan-apply').click();
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.equal($(w, '#plan-dec-custom').value, '');
  $(w, '#plan-dec-2').click();
  type('x');
  type('');
  assert.match($(w, '.plan-decisions').textContent, /Review stale/);
  $(w, '#plan-document').click();
  await settle();
  $(w, '#btn-open-drawer').click();
  assert.equal($(w, '#accept-F1'), null);
});

// Bug it catches (#4014): accepting findings in the review panel showed only text telling the user to update the plan
// elsewhere, with no Re-draft button in the panel.
test('accepting one of three findings shows Re-draft with planner cost cue and open count in one sticky block', async () => {
  const findings = [1, 2, 3].map((i) => ({ ...ROUND.findings[0], id: `F${i}`, title: `Finding ${i}`, decided: i - 1 }));
  const plan = { ...PLAN, runUsd: 0.15, round: { ...ROUND, findings } };
  const w = await page(plan);
  $(w, '#plan-document').click();
  await settle();
  $(w, '#btn-open-drawer').click();
  assert.equal($(w, '#plan-review-redraft'), null, 'no Re-draft button before the first accept');
  plan.unappliedCount = 1;
  assert.match($(w, '.plan-review-hint').textContent, /Accept finding records your decision\. Then click Re-draft here to put it in the plan\./);
  plan.round = { ...plan.round, stale: true, staleBy: 'accept', staleWhy: 'the finding F1 was accepted: the plan must change and be reviewed again',
    findings: [{ ...findings[0], disposition: { state: 'accept' }, decided: 1 }, findings[1], findings[2]] };
  plan.saved = { ...plan.saved, review: false };
  $(w, '#accept-F1').click();
  await settle(); await settle();
  const btn = $(w, '#plan-review-redraft');
  assert.ok(btn, 'Re-draft button appears once a finding is accepted');
  assert.equal(btn.disabled, false, 'button stays enabled with open findings remaining');
  assert.ok(btn.classList.contains('btn-ok'));
  // jsdom has no layout paint. Apply the Board's stylesheets to confirm the drawer button gets the green .btn-ok fill.
  const style = w.document.createElement('style');
  style.textContent = cssAt(1440);
  w.document.head.append(style);
  const btnStyle = w.getComputedStyle(btn);
  assert.equal(btnStyle.backgroundColor, 'rgb(21, 128, 61)', 'drawer Re-draft button gets the green --ok-line fill');
  assert.equal(btnStyle.color, 'rgb(255, 255, 255)', 'drawer Re-draft button uses --on-accent text');
  assert.equal(btn.textContent, 'Re-draft with 1 accepted finding Paid run');
  assert.equal(btn.querySelector('.cost-hint').textContent, 'Paid run', 're-draft has no draft price');
  const row = $(w, '.plan-review-redraft');
  assert.match(row.textContent, /2 still open\. A re-draft ends this round, so decide on them first\./);
  assert.equal($(w, '.plan-review-hint'), null, 'hint text is replaced once a finding is accepted');
  const sticky = $(w, '.plan-review-sticky');
  assert.ok(sticky && sticky.contains(row) && sticky.contains($(w, '.plan-review-bulk')), 're-draft row and bulk bar share one sticky block');
});

// Bug it catches (#4014): clicking Re-draft in the review panel could leave two dialogs open or post before confirm.
test('clicking Re-draft in the review panel closes the drawer, focuses Confirm and run, and posts once on confirm', async () => {
  const findings = [1, 2, 3].map((i) => ({ ...ROUND.findings[0], id: `F${i}`, title: `Finding ${i}`, decided: i - 1 }));
  const plan = { ...PLAN, unappliedCount: 1, runUsd: 0.15, round: { ...ROUND, stale: true, staleBy: 'accept',
    staleWhy: 'the finding F1 was accepted: the plan must change and be reviewed again',
    findings: [{ ...findings[0], disposition: { state: 'accept' }, decided: 1 }, findings[1], findings[2]] },
  saved: { ...PLAN.saved, review: false } };
  const w = await page(plan);
  $(w, '#plan-document').click();
  await settle();
  $(w, '#btn-open-drawer').click();
  $(w, '#plan-review-redraft').click();
  assert.equal($(w, '.plan-review-drawer'), null, 'review drawer closes before confirm dialog opens');
  const confirmBtn = $(w, 'dialog.plan-confirm #plan-confirm');
  assert.ok(confirmBtn, 'confirm step opens');
  assert.equal(w.document.activeElement, confirmBtn, 'focus moves to Confirm and run');
  assert.equal(w.planPosts.length, 0, 'nothing posted before confirm click');
  confirmBtn.click();
  await settle(); await settle();
  assert.deepEqual(JSON.parse(JSON.stringify(w.planPosts)), [{
    url: `api/plans/${PLAN.id}/draft`,
    body: { repo: 'sample', rev: PLAN.planRev },
  }]);
});

// Bug it catches (#4014): a round marked stale by a change after accepts must not still offer Re-draft or the pre-accept hint.
test('a round with staleBy change and accepted findings hides the Re-draft button and pre-accept hint', async () => {
  const findings = [1, 2].map((i) => ({ ...ROUND.findings[0], id: `F${i}`, title: `Finding ${i}`, decided: 1,
    disposition: { state: 'accept' } }));
  const plan = { ...PLAN, unappliedCount: 3, round: { ...ROUND, stale: true, staleBy: 'change', staleWhy: 'plan changed', findings },
    saved: { ...PLAN.saved, review: false } };
  const w = await page(plan);
  $(w, '#plan-document').click();
  await settle();
  $(w, '#btn-open-drawer').click();
  assert.equal($(w, '#plan-review-redraft'), null);
  assert.equal($(w, '.plan-review-hint'), null);
  // A locked round must not hide earlier accepts from the document after the drawer closes.
  $(w, '#plan-review-close').click();
  assert.match($(w, '.plan-doc .plan-unapplied').textContent, /3 accepted findings are not in the draft yet\.Re-draft plan/);
  $(w, '#plan-unapplied').click();
  assert.ok($(w, 'dialog.plan-confirm #plan-confirm'));
  assert.equal(w.planPosts.length, 0);
});

// Bug it catches (#4014): a plan at its cap left the panel Re-draft button enabled or hid the reason it was disabled.
test('a plan at its cap disables the panel Re-draft button and shows the cap reason', async () => {
  const findings = [{ ...ROUND.findings[0], id: 'F1', title: 'Finding 1', decided: 1, disposition: { state: 'accept' } },
    { ...ROUND.findings[0], id: 'F2', title: 'Finding 2', decided: 1, disposition: { state: 'accept' } }];
  const plan = { ...PLAN, unappliedCount: 2, spent: 5, planusd: 5, round: { ...ROUND, stale: true, staleBy: 'accept',
    staleWhy: 'the finding F1 was accepted: the plan must change and be reviewed again', findings },
  saved: { ...PLAN.saved, review: false } };
  const w = await page(plan);
  $(w, '#plan-document').click();
  await settle();
  $(w, '#btn-open-drawer').click();
  const btn = $(w, '#plan-review-redraft');
  assert.ok(btn, 'Re-draft button still renders when disabled');
  assert.equal(btn.disabled, true);
  assert.match(btn.textContent, /^Re-draft with 2 accepted findings/);
  assert.match($(w, '.plan-review-redraft').textContent, /This plan reached its cap\./);
  assert.ok($(w, '#plan-unapplied').disabled);
});

// Bug it catches (#4645 slice 4): accepting/dismissing/reopening findings showed no ACT_FEEDBACK progress or result
// label when the button switched to Reopen, and left no shared toast message after controls disappeared.
test('Decide finding and Run optional review use ACT_FEEDBACK with action-specific progress and result labels', async () => {
  const plan = { ...PLAN, saved: { ...PLAN.saved, review: true }, round: { ...ROUND, stale: false, staleBy: null, findings: [
    { ...ROUND.findings[0], id: 'F1', disposition: null, decided: 0 },
  ] } };
  const w = await page(plan);
  $(w, '#plan-document').click();
  await settle();
  $(w, '#btn-open-drawer').click();
  let finish;
  const orig = w.fetch;
  w.fetch = (url, opt) => (opt?.method === 'POST' && /\/decide$/.test(url)
    ? new Promise((res) => { finish = res; }) : orig(url, opt));
  const acc = $(w, '#accept-F1');
  acc.click();
  assert.equal(acc.textContent, 'Accepting');
  assert.equal(acc.getAttribute('aria-busy'), 'true');
  assert.ok(acc.querySelector('.af-ring'));
  plan.round.findings[0].disposition = { state: 'accept' };
  plan.round.stale = true;
  plan.round.staleBy = 'accept';
  plan.saved.review = false;
  finish({ ok: true, status: 200, text: async () => 'ok' });
  await settle(); await settle();
  assert.match($(w, '#toast-stack').textContent, /Accepted/);
  assert.match($(w, '#toast-stack').textContent, /F1 accepted\./);
  const reopen = $(w, '#open-F1');
  reopen.click();
  assert.equal(reopen.textContent, 'Reopening');
  assert.equal(reopen.getAttribute('aria-busy'), 'true');
  plan.round.findings[0].disposition = null;
  plan.round.stale = false;
  plan.round.staleBy = null;
  plan.saved.review = true;
  finish({ ok: true, status: 200, text: async () => 'ok' });
  await settle(); await settle();
  assert.match($(w, '#toast-stack').textContent, /Reopened/);
});

// Bug it catches (#4645 E9): #plan-unapplied lacked dataset.focus, so redraws shifted its progress and retry onto #plan-rv-draft.
test('Re-draft plan from #plan-unapplied keeps progress and retry off #plan-rv-draft across redraws', async () => {
  const plan = { ...PLAN, unappliedCount: 2, saved: { ...PLAN.saved, review: false } };
  const w = await page(plan);
  $(w, '#plan-document').click();
  await settle();
  const unapplied = $(w, '#plan-unapplied');
  assert.equal(unapplied.dataset.focus, `plan:sample:${PLAN.id}:draft:unapplied`);
  assert.equal($(w, '#plan-rv-draft').dataset.focus, `plan:sample:${PLAN.id}:draft`);
  let finish;
  const orig = w.fetch;
  w.fetch = (url, opt) => (opt?.method === 'POST' && /\/draft$/.test(url)
    ? new Promise((res) => { finish = res; }) : orig(url, opt));
  unapplied.click();
  $(w, '#plan-confirm').click();
  await settle();
  assert.equal($(w, '#plan-unapplied').getAttribute('aria-busy'), 'true', '#plan-unapplied keeps progress across redraw');
  assert.equal($(w, '#plan-rv-draft').getAttribute('aria-busy'), null, '#plan-rv-draft does not steal #plan-unapplied progress');
  finish({ ok: false, status: 409, text: async () => 'draft refused' });
  await settle(); await settle();
  assert.equal($(w, '#plan-unapplied').dataset.afRetry, '1', '#plan-unapplied keeps retry across redraw');
  assert.equal($(w, '#plan-rv-draft').dataset.afRetry, undefined, '#plan-rv-draft does not receive #plan-unapplied retry');
});
