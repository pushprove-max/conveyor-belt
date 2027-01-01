// SPDX-License-Identifier: Apache-2.0
// Pure rules for Saved Plan card stage badges, card metadata and open issue counts.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { trackerWords } from './dashboard-logic.tracker.mjs';

const load = (rel, ctx) => vm.runInNewContext(readFileSync(new URL(rel, import.meta.url), 'utf8'), ctx);
const ctx = { window: { DASH_BENCH_PAGES: [] } };
load('../../dashboard/parts/ct-shell-rules.js', ctx);
const CT = ctx.window.CT_SHELL;
const deps = { window: { CT_SHELL: CT } };
load('../../dashboard/parts/plan-review.js', deps);
load('../../dashboard/parts/plan-decisions.js', deps);
load('../../dashboard/parts/plan-file.js', deps);
const PF = deps.window.PLAN_FILE;
Object.assign(ctx.window, { PLAN_DEC: deps.window.PLAN_DEC, PLAN_REVIEW: deps.window.PLAN_REVIEW, PLAN_FILE: PF });
const plain = (x) => JSON.parse(JSON.stringify(x));

// Bug it catches (#3609 D2): Saved Plan cards showed bare unlabeled `0 / 3` chips and no stage distinction for
// Draft ready, Preflight passed, Filed, Running, Archived, or Trash, or falsely promoted stale/refused drafts.
test('planStageBadge derives labeled stage text and tone with precedence and rejects stale drafts or preflights', () => {
  const opt = [{ id: 'A', name: 'One' }, { id: 'B', name: 'Two' }];
  const decs = (picked) => [0, 1, 2].map((i) => ({ id: `D-${i + 1}`, title: `Q${i + 1}`, options: opt, ...(i < picked ? { chosen: 'A' } : {}) }));
  const base = { id: '0123456789ab', planRev: 2, state: 'done', decisions: decs(0) };
  assert.deepEqual(plain(CT.planStageBadge(base)), { text: 'Decisions 0/3', tone: 'info' });
  assert.deepEqual(plain(CT.planStageBadge({ ...base, decisions: decs(3) })), { text: 'Decisions 3/3', tone: 'ok' });
  const batch = [{ at: 1, title: 'T1', body: 'b' }];
  assert.deepEqual(plain(CT.planStageBadge({ ...base, decisions: decs(3), batch, batchFresh: true })), { text: 'Draft ready', tone: 'ok' });
  assert.deepEqual(plain(CT.planStageBadge({ ...base, decisions: decs(3), batch, batchFresh: false })), { text: 'Decisions 3/3', tone: 'ok' }, 'stale draft must not show Draft ready');
  assert.deepEqual(plain(CT.planStageBadge({ ...base, decisions: decs(1), batch: 'refused' })), { text: 'Decisions 1/3', tone: 'info' }, 'refused batch must not show Draft ready');
  assert.deepEqual(plain(CT.planStageBadge({ ...base, decisions: decs(1), batch: [] })), { text: 'Decisions 1/3', tone: 'info' }, 'empty batch must not show Draft ready');
  const drafted = { ...base, decisions: decs(3), batch, batchFresh: true };
  assert.deepEqual(plain(CT.planStageBadge(drafted, { pre: { ok: true, key: PF.preKey(drafted) } })), { text: 'Preflight passed', tone: 'ok' });
  assert.deepEqual(plain(CT.planStageBadge(drafted, { pre: { ok: false, key: PF.preKey(drafted) } })), { text: 'Draft ready', tone: 'ok' }, 'failed preflight must not show Preflight passed');
  assert.deepEqual(plain(CT.planStageBadge(drafted, { pre: { ok: true, key: 'stale-key' } })), { text: 'Draft ready', tone: 'ok' }, 'superseded preflight must not show Preflight passed');
  assert.deepEqual(plain(CT.planStageBadge({ ...drafted, filing: { state: 'done', running: false, issues: [] } })), { text: 'Filed', tone: 'ok' });
  assert.deepEqual(plain(CT.planStageBadge({ ...drafted, state: 'running' })), { text: 'Running', tone: 'info' });
  assert.deepEqual(plain(CT.planStageBadge({ ...drafted, archivedAt: '2026-12-08T05:00:00Z' })), { text: 'Archived', tone: 'quiet' });
  assert.deepEqual(plain(CT.planStageBadge({ ...drafted, archivedAt: '2026-12-08T05:00:00Z', deletedAt: '2026-12-09T05:00:00Z' })), { text: 'Trash', tone: 'bad' }, 'Trash overrides Archived');
  assert.deepEqual(plain(CT.planStageBadge({ ...base, decisions: [{ id: 'bad' }] })), { text: 'Unreadable', tone: 'bad' });
});

// Bug it catches (#3609 D2): Saved Plan cards omitted spend and CLI/model summary, crashed on null spend,
// duplicated OpenCode prefix, or misformatted singular/plural/filtered Load GitHub Issue counts.
test('planCardMeta formats spend and seat summary and planIssueCount formats open issue counts', () => {
  const money = (v) => `$${v.toFixed(2)}`;
  assert.deepEqual(plain(CT.planCardMeta({ spent: 2.73, planusd: 10, cli: 'claude', model: 'claude-opus-5-5', shots: [{}, {}] }, { money })),
    { spend: '$2.73 / $10.00', seat: 'claude · claude-opus-5-5', shots: 2 });
  assert.deepEqual(plain(CT.planCardMeta({ spent: 0, cli: 'opencode', model: 'opencode:vendor/gpt-6' }, { money, modelName: (m) => m.toUpperCase() })),
    { spend: '$0.00', seat: 'opencode · VENDOR/GPT-6', shots: 0 });
  assert.deepEqual(plain(CT.planCardMeta({ spent: 2.73, cli: 'claude', model: 'claude-opus-5-5' })),
    { spend: null, seat: 'claude · claude-opus-5-5', shots: 0 }, 'omitted money formatter leaves spend null without duplicating formatting');
  assert.deepEqual(plain(CT.planCardMeta({ spent: null, cli: '', model: '' }, { money })),
    { spend: null, seat: null, shots: 0 });
  assert.equal(CT.planIssueCount(25, 25, false), 'Showing 25 open issues');
  assert.equal(CT.planIssueCount(1, 1, false), 'Showing 1 open issue');
  assert.equal(CT.planIssueCount(0, 0, false), 'Showing 0 open issues');
  assert.equal(CT.planIssueCount(3, 25, true), 'Showing 3 of 25 open issues');
  assert.equal(CT.planIssueCount(0, 1, true), 'Showing 0 of 1 open issue');
});

// Bug it catches (h738e495ce9b9): planCardMeta read only rec.spent and ignored live.usd, so a running plan's
// Saved Plan card showed settled spend ($0.12) next to Running while Plan spend showed settled + live ($1.38 / $5.00).
test('planCardMeta includes live planner spend during an active turn without double-counting settled or review runs', () => {
  const money = (v) => `$${v.toFixed(2)}`;
  const running = { spent: 0.12, state: 'running', run: 2, draftRun: 2, live: { kind: 'chat', run: 2, usd: 1.26 }, cli: 'claude', model: 'claude-opus-5-5' };
  assert.equal(CT.planCardMeta(running, { money }).spend, '$1.38', 'active planner turn adds live.usd');
  assert.equal(CT.planCardMeta({ ...running, spent: 1.38, state: 'done' }, { money }).spend, '$1.38', 'settled run does not double-count lingering live.usd');
  assert.equal(CT.planCardMeta({ ...running, spent: 0.5, live: { kind: 'review', run: 2, usd: 0.4 } }, { money }).spend, '$0.50', 'review live.usd already includes settled seats');
  assert.equal(CT.planCardMeta({ ...running, spent: 0.5, run: 3, live: { kind: 'chat', run: 2, usd: 0.4 } }, { money }).spend, '$0.50', 'stale live run is ignored');
  assert.equal(CT.planCardMeta({ ...running, spent: null }, { money }).spend, null, 'unpriced settled spend stays null');
});

// Bug it catches (#3609 E6): workSnap() only included file approvals/preflight, mockup read state, and review drawer
// state for stage 'document', so step 4 ('file') produced identical renderKey values and skipped redraws on changes.
test('PLAN_PAGE.renderKey: step 4 (file) tracks preflight/wording approvals, mockup state, and review drawer', () => {
  const pageCtx = {
    window: { CT_SHELL: CT, DASH_TRACKER: trackerWords(), PLAN_STATE: { draftOf: () => ({}), readOf: () => ({}), discardDraft() {} }, PLAN_ACTIONS: { tick() {} }, DASH_APP: { panel() {} } },
    document: { addEventListener() {} },
  };
  load('../../dashboard/parts/plan-page.js', pageCtx);
  const { renderKey } = pageCtx.window.PLAN_PAGE;
  const plan = { id: '0123456789ab', planRev: 2, state: 'done', run: 1, spent: 0.25, planusd: 5 };
  const base = {
    repo: 'sample', repos: ['sample'], theme: 'light', mockup: 'loading',
    dr: { screen: 'work', open: plan.id, sections: { [plan.id]: 'file' }, reviewOpen: false, file: { [plan.id]: { pre: null, yes: {} } } },
    r: { list: [plan], failed: null, readOnly: false }, plan, selected: plan,
  };
  const k0 = renderKey(base);
  assert.notEqual(renderKey({ ...base, dr: { ...base.dr, file: { [plan.id]: { pre: null, yes: { 1: 'Shows stepper.' } } } } }), k0, 'wording approval changes step 4 renderKey');
  assert.notEqual(renderKey({ ...base, dr: { ...base.dr, file: { [plan.id]: { pre: { rev: 2, key: 'k', ok: true, text: 'ok' }, yes: {} } } } }), k0, 'preflight result changes step 4 renderKey');
  assert.notEqual(renderKey({ ...base, mockup: 'ready' }), k0, 'mockup read completion changes step 4 renderKey');
  assert.notEqual(renderKey({ ...base, dr: { ...base.dr, reviewOpen: true } }), k0, 'review drawer toggle changes step 4 renderKey');
});
