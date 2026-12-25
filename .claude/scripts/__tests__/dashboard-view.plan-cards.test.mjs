// SPDX-License-Identifier: Apache-2.0
// Plan 4-step workflow subbar, composer expectations, Saved Plan card metadata and Empty Trash.
import assert from 'node:assert/strict';
import { deliver, settle, full, cases, advance, cssAt, cssBlock, cssRule, cssVars, contrast, $ } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// jsdom cannot composite ancestor opacity or measure contrast across themes.
test('Archived plans and dismissed findings keep readable text and status tones without dimming the card', () => {
  for (const selector of ['.saved-card.archived', '.plan-review .finding.dismissed']) {
    const rule = cssRule(selector);
    assert.equal(rule.opacity, undefined);
    assert.equal(rule.background, 'var(--surface-2)');
    assert.equal(rule.color, 'var(--muted)');
  }
  for (const theme of [':root {', ':root[data-theme="dark"] {']) {
    const vars = cssVars(cssBlock(theme));
    assert.ok(contrast(vars.muted, vars['surface-2']) >= 4.5, theme);
    for (const tone of ['quiet', 'info', 'ok', 'warn', 'bad']) {
      const rule = cssRule('.chip-' + tone);
      assert.equal(rule.color, `var(--${tone})`);
      assert.equal(rule.background, `var(--${tone}-bg)`);
      assert.ok(contrast(vars[tone], vars[tone + '-bg']) >= 4.5, theme + tone);
    }
  }
});

const PLAN = { id: '0123456789ab', planRev: 1, cli: 'claude', model: 'claude-opus-5-5', effort: 'high', planusd: 5, state: 'done', run: 1, created: '2026-12-08T05:00:00Z', updated: '2026-12-08T05:01:00Z', reason: '', spent: 0.12 };
const ISSUES = [
  { number: 3341, title: 'Board: Surface stalled release checks in a digest strip', labels: [{ name: 'area:board' }, { name: 'P1' }], body: 'Show the failed checks.' },
  { number: 3334, title: 'Self-heals: show grouped batch preview before queueing', labels: [{ name: 'area:board' }, { name: 'area:engine' }] },
];
const reply = (list) => () => ({ ok: true, status: 200, json: () => Promise.resolve(list) });
const type = (w, sel, v) => { const f = $(w, sel); f.value = v; f.dispatchEvent(new w.Event('input', { bubbles: true })); };

// Bug it catches (#3609 D1): Plan subbar showed only 3 unnumbered tabs without a 4-step workflow progression,
// labeled open archived plans as "Active:", or kept "Start Planning" in the composer note in Load GitHub Issue mode.
test('Plan subbar renders 4 workflow steps with open/archived breadcrumb and mode-aware composer note', async () => {
  const drafted = {
    ...PLAN,
    id: 'fedcba987654',
    title: 'Workflow stepper rollout',
    decisions: [{ id: 'D-01', title: 'Store', chosen: 'A', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] }],
    batchFresh: true,
    batch: [{ at: 1, title: 'Add stepper', body: '## Done when\n- Shown.', ui: false, mockupLines: null, mockupRanges: null,
      batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok' }],
  };
  const archived = { ...PLAN, id: '999999999999', title: 'Old archived plan', archivedAt: PLAN.updated };
  const w = v2({ query: '?tab=plan' }), fetch = w.fetch;
  w.plansReply = () => reply([PLAN, drafted, archived])();
  w.fetch = (url, opt2) => url === 'api/plans/issues?repo=sample'
    ? Promise.resolve(reply({ issues: ISSUES })()) : fetch(url, opt2);
  deliver(w, full());
  await settle(); await settle();
  const expectNote = () => $(w, '#plan-composer-expect');
  $(w, '#plan-new').click();
  assert.ok(expectNote(), 'composer workflow note is drawn');
  assert.match(expectNote().textContent, /^Start Planning reads the repo, proposes visual decisions, and drafts issues\. Nothing writes to GitHub until you click File\.$/);
  // Load GitHub Issue mode updates the composer note to match the visible action button.
  $(w, '#plan-src-issue').click();
  await settle();
  assert.match(expectNote().textContent, /^Load & Refine Issue reads the repo.*Nothing writes to GitHub until you click File\.$/);
  $(w, '#gh-3341').click();
  assert.match(expectNote().textContent, /^Refine #3341 reads the repo.*Nothing writes to GitHub until you click File\.$/);
  const stepLabels = () => [...w.document.querySelectorAll('.subtabs button')].map((b) => b.textContent);
  assert.deepEqual(stepLabels(), ['1. Brief', '2. Decisions (0/0)', '3. Draft & Review', '4. Preflight & File']);
  assert.equal($(w, '#plan-back').getAttribute('aria-current'), 'step');
  assert.equal($(w, '#plan-file-step').disabled, true, 'Step 4 stays disabled for a plan with no draft');
  assert.equal($(w, '.subbar-crumb-label').textContent, 'Plan:');
  // Opening the drafted plan shows Open breadcrumb and enables Step 4.
  $(w, `#plan-resume-${drafted.id}`).click();
  assert.deepEqual(stepLabels(), ['1. Brief', '2. Decisions (1/1)', '3. Draft & Review', '4. Preflight & File']);
  assert.equal($(w, '#plan-stage-2').getAttribute('aria-current'), 'step');
  assert.equal($(w, '#plan-file-step').disabled, false, 'Step 4 enables once a draft exists');
  assert.equal($(w, '.subbar-crumb-label').textContent, 'Open:');
  assert.equal($(w, '#plan-subbar-target').textContent, 'Workflow stepper rollout');
  $(w, '#plan-file-step').click();
  assert.equal($(w, '#plan-file-step').getAttribute('aria-current'), 'step');
  assert.ok($(w, '#plan-file-preview'), 'clicking Step 4 opens the document and preflight/file section');
  assert.ok($(w, '.subbar #plan-back.done'));
  $(w, '#plan-switch').click();
  assert.equal($(w, '#plan-switch').getAttribute('aria-expanded'), 'true');
  $(w, `#plan-switch-${PLAN.id}`).click();
  assert.equal($(w, '#plan-stage-2').getAttribute('aria-current'), 'step', 'switching leaves the previous plan’s file step');
  assert.equal($(w, '.plan-head .plan-id-chip').textContent, PLAN.id);
  // Opening an archived plan labels the breadcrumb Archived:, never Active:.
  $(w, '#plan-back').click();
  $(w, '#plan-filter-Archived').click();
  $(w, `#plan-resume-${archived.id}`).click();
  assert.equal($(w, '.subbar-crumb-label').textContent, 'Archived:');
  assert.equal($(w, '#plan-subbar-target').textContent, 'Old archived plan');
  $(w, '#plan-back').click();
  assert.ok($(w, `.saved-card.is-selected #plan-title-${archived.id}`), 'the archived selection must survive Back');
});

// Bug it catches (#3609 D2): Saved Plan cards showed bare `0 / 3` pills without spend or CLI/model, wrapped Open -> onto
// an orphan second row on Archived cards, and Load GitHub Issue omitted the open issue count.
test('Saved Plan cards show stage badges, spend, model, non-wrapping footer rules, and Load GitHub Issue shows count', async () => {
  const opt = [{ id: 'A', name: 'One' }, { id: 'B', name: 'Two' }];
  const decs = [0, 1, 2].map((i) => ({ id: `D-${i + 1}`, title: `Q${i + 1}`, options: opt }));
  const active = { ...PLAN, id: '111111111111', title: 'Queue digest', spent: 2.73, cli: 'claude', model: 'claude-opus-5-5', decisions: decs };
  const archived = { ...PLAN, id: '222222222222', title: 'Old archive', spent: 1.5, cli: 'codex', model: 'gpt-6.2-sol', archivedAt: PLAN.updated };
  const w = v2({ query: '?tab=plan' }), fetch = w.fetch;
  w.plansReply = () => reply([active, archived])();
  w.fetch = (url, opt2) => url === 'api/plans/issues?repo=sample'
    ? Promise.resolve(reply({ issues: ISSUES })()) : fetch(url, opt2);
  deliver(w, full());
  await settle(); await settle();
  // jsdom has no layout. Apply the stylesheet at desktop width to verify Open -> stays non-wrapping in .saved-card-foot.
  const style = w.document.createElement('style');
  style.textContent = cssAt(1280);
  w.document.head.append(style);
  const card = $(w, `.saved-card:has(#plan-title-${active.id})`);
  const status = card.querySelector('.saved-card-head > .chip-info:not(.cat-pill)');
  assert.equal(status.textContent, 'Decisions 0/3');
  assert.equal(w.getComputedStyle(status).whiteSpace, 'normal');
  assert.equal(w.getComputedStyle(status).flexShrink, '0', 'long titles must not squeeze Decisions mid-word');
  assert.equal(w.getComputedStyle($(w, '#btn-shot-attach')).minHeight, '26px', 'composer defaults must respect btn-xs');
  assert.equal(card.querySelector('.saved-card-spend').textContent, '· $2.73');
  assert.equal(card.querySelector('.saved-card-seat').textContent, '· claude · claude-opus-5-5');
  assert.equal(w.getComputedStyle(card.querySelector('.saved-card-foot')).flexWrap, 'nowrap');
  assert.equal(w.getComputedStyle(card.querySelector('.saved-card-open')).whiteSpace, 'nowrap');
  assert.equal(w.getComputedStyle(card.querySelector('.saved-card-open')).flexShrink, '0');
  // Archived card keeps Unarchive + non-wrapping Open -> and labeled Archived badge.
  $(w, '#plan-filter-Archived').click();
  const archCard = $(w, `.saved-card:has(#plan-title-${archived.id})`);
  assert.equal(archCard.querySelector('.saved-card-head > .chip-quiet:not(.cat-pill)').textContent, 'Archived');
  assert.equal(archCard.querySelector('.saved-card-spend').textContent, '· $1.50');
  assert.equal(archCard.querySelector('.saved-card-seat').textContent, '· codex · gpt-6.2-sol');
  assert.equal(w.getComputedStyle(archCard.querySelector('.saved-card-foot')).flexWrap, 'nowrap');
  assert.equal(w.getComputedStyle(archCard.querySelector('.saved-card-open')).whiteSpace, 'nowrap');
  // Load GitHub Issue displays open issue count and updates it as the user filters.
  $(w, '#plan-src-issue').click();
  await settle();
  assert.equal($(w, '#gh-count').textContent, 'Showing 2 open issues');
  assert.equal(w.getComputedStyle($(w, '#btn-gh-refresh')).minHeight, '30px', 'composer defaults must respect btn-sm');
  type(w, '#gh-search', 'batch');
  assert.equal($(w, '#gh-count').textContent, 'Showing 1 of 2 open issues');
  type(w, '#gh-search', '');
  assert.equal($(w, '#gh-count').textContent, 'Showing 2 open issues');
});

// Bug it catches (#3609 D3): Trash had no Empty Trash action, showed it when empty or enabled in read-only mode,
// sent purges before confirmation, or swallowed partial failures instead of surfacing them.
test('Empty Trash hides when empty, disables read-only, confirms count, purges sequentially, and reports partial failures', async () => {
  const t1 = { ...PLAN, id: 'aaaaaaaaaaaa', title: 'Trash one', planRev: 3, deletedAt: PLAN.updated };
  const t2 = { ...PLAN, id: 'bbbbbbbbbbbb', title: 'Trash two', planRev: 5, deletedAt: PLAN.updated };
  const t3 = { ...PLAN, id: 'cccccccccccc', title: 'Trash three', planRev: 2, deletedAt: PLAN.updated };
  let list = [];
  let access = 'write';
  let failId = null;
  const posts = [];
  const w = v2({ query: '?tab=plan' }), fetch = w.fetch;
  w.plansReply = () => ({ ...reply(list)(), headers: new Map([['X-Plan-Access', access]]) });
  w.fetch = (url, opt) => {
    if (opt?.method !== 'POST' || !url.startsWith('api/plans/')) return fetch(url, opt);
    const body = JSON.parse(opt.body);
    posts.push([url, body]);
    const id = /^api\/plans\/([0-9a-f]{12})\/purge$/.exec(url)?.[1];
    if (id && id === failId) return Promise.resolve({ ok: false, status: 409, text: async () => 'Revision conflict' });
    if (id) list = list.filter((p) => p.id !== id);
    return Promise.resolve({ ok: true, status: 200, text: async () => '' });
  };
  deliver(w, full());
  await settle(); await settle();
  $(w, '#plan-filter-Trash').click();
  assert.equal($(w, '#plan-empty-trash'), null, 'Empty Trash is hidden when Trash is empty');

  // Read-only mode disables Empty Trash even when Trash has items.
  list = [t1, t2];
  access = 'read';
  advance(w, 30000); await settle(); await settle();
  assert.ok($(w, '#plan-empty-trash').disabled, 'Empty Trash is disabled in read-only mode');

  // Writable mode shows no-auto-expire note and Empty Trash confirmation dialog.
  access = 'write';
  advance(w, 30000); await settle(); await settle();
  assert.equal($(w, '#plan-empty-trash').disabled, false);
  assert.match($(w, '.plan-trash-bar').textContent, /do not auto-expire/i);
  $(w, '#plan-empty-trash').click();
  const dlg = $(w, '#plan-empty-trash-dialog');
  assert.ok(dlg?.open, 'confirmation dialog opens');
  assert.match(dlg.textContent, /Permanently delete 2 plans in Trash.*do not auto-expire/i);
  $(w, '#plan-cancel').click();
  assert.equal($(w, '#plan-empty-trash-dialog'), null, 'Cancel closes dialog');
  assert.deepEqual(posts, [], 'Cancel sends no purge requests');

  // Confirm purges all trashed plans sequentially and hides Empty Trash afterward.
  $(w, '#plan-empty-trash').click();
  $(w, '#plan-confirm-empty-trash').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(posts.splice(0), [
    [`api/plans/${t1.id}/purge`, { repo: 'sample', rev: 3 }],
    [`api/plans/${t2.id}/purge`, { repo: 'sample', rev: 5 }],
  ]);
  assert.equal($(w, '#plan-empty-trash-dialog'), null, 'dialog closes on full success');
  assert.equal($(w, '#plan-empty-trash'), null, 'Empty Trash hides once Trash is empty');
  assert.match($(w, '.plan-trash-status').textContent, /Emptied Trash\. Permanently deleted 2 plans/);

  // Partial failure: continues purging remaining plans, rereads list, and surfaces failure in the dialog.
  list = [t1, t2, t3];
  failId = t2.id;
  advance(w, 30000); await settle(); await settle();
  $(w, '#plan-empty-trash').click();
  $(w, '#plan-confirm-empty-trash').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(posts.splice(0), [
    [`api/plans/${t1.id}/purge`, { repo: 'sample', rev: 3 }],
    [`api/plans/${t2.id}/purge`, { repo: 'sample', rev: 5 }],
    [`api/plans/${t3.id}/purge`, { repo: 'sample', rev: 2 }],
  ]);
  const failedDlg = $(w, '#plan-empty-trash-dialog');
  assert.ok(failedDlg?.open, 'dialog stays open on partial failure');
  assert.match(failedDlg.querySelector('[role="status"]').textContent, /Deleted 2 of 3\. 1 failed\./);
  assert.match(failedDlg.querySelector('[role="alert"]').textContent, /Trash two: Revision conflict/);
  assert.equal($(w, '#plan-confirm-empty-trash').disabled, true, 'confirm button stays disabled after partial failure');
  $(w, '#plan-cancel').click();
  assert.equal($(w, '#plan-empty-trash-dialog'), null);
  assert.equal(w.document.querySelectorAll('.plan-resume-row').length, 1, 'only the failed plan remains in Trash');
});

// Bug it catches (#3609 E6): Step 4 ('file') was excluded from the document-view redraw signature, partsOf mockup
// tracking, and review drawer dismiss cache update, so approving wording kept File gated, delayed mockup reads stayed
// on "Reading the mockup", and dismissing then reopening the review drawer failed to redraw on Step 4.
test('Step 4 (4. Preflight & File) redraws on wording approval, delayed mockup read, and review drawer reopen', async () => {
  const sha = 'a'.repeat(64);
  const body = 'Benefit: Clear stepper.\nMockup lines: M1-1\n## What customers or staff will see\nShows a new stepper.\n';
  const drafted = {
    ...PLAN,
    id: 'fedcba987654',
    title: 'Step 4 redraw checks',
    decisions: [{ id: 'D-01', title: 'Store', chosen: 'A', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] }],
    saved: { decision: true, mockup: true, review: false, filed: false },
    mockups: [{ name: 'ui', sha256: sha }],
    batchFresh: true,
    batch: [{ at: 1, title: 'UI change', body, ui: true, mockupLines: 'Mockup lines: M1-1', mockupRanges: [[1, 1]],
      batchMockup: 'ui', batchMockupSha: sha, seen: 'change', section: 'Shows a new stepper.', approved: false, benefit: 'ok' }],
  };
  let resolveMockup;
  const w = v2({ query: '?tab=plan' }), fetch = w.fetch;
  w.plansReply = () => reply([drafted])();
  w.fetch = (url, opt) => {
    if (url.startsWith('plan/mockup?') && url.includes('source=1')) {
      return new Promise((r) => { resolveMockup = r; });
    }
    if (url.startsWith(`api/plans/${drafted.id}/draft?`)) {
      return Promise.resolve(reply({ rev: drafted.planRev, markdown: body, mockup: 'ui', issues: [{ title: 'UI change', body }] })());
    }
    if (url === `api/plans/${drafted.id}/preflight` && opt?.method === 'POST') {
      return Promise.resolve({ ok: true, status: 200, text: async () => 'Preflight passed' });
    }
    return fetch(url, opt);
  };
  deliver(w, full());
  await settle(); await settle();
  $(w, `#plan-resume-${drafted.id}`).click();
  $(w, '#plan-file-step').click();
  assert.equal($(w, '#plan-file-step').getAttribute('aria-current'), 'step');
  assert.match($(w, '.plan-file-controls').textContent, /Reading the mockup/);

  // Delayed mockup source load redraws the Mockup control map on Step 4.
  resolveMockup({ ok: true, status: 200, headers: new Map([['Content-Type', 'text/plain; charset=utf-8']]), text: async () => '<button>Save</button>\n' });
  await settle(); await settle();
  assert.match($(w, '.plan-file-controls').textContent, /M1 button "Save"/, 'mockup control map redraws once readDoc finishes on Step 4');

  // A redraw used to leave the issue card without a direct route to its draft body.
  const edit = $(w, '.plan-file-issue #plan-edit-issue-1');
  assert.equal(edit.textContent, 'Edit issue');
  edit.click();
  await settle();
  assert.equal(w.document.activeElement.id, 'plan-edit-body-0');
  assert.equal(w.document.activeElement.value, body);
  $(w, '#plan-close').click();
  assert.equal(w.document.activeElement.id, edit.id, 'Close returns to the issue card instead of the document header');

  // Preflight passes, File stays gated until Approve wording redraws Step 4 and enables File.
  $(w, '#plan-preflight').click();
  await settle(); await settle();
  assert.equal($(w, '#plan-file').disabled, true, 'File stays disabled before visible wording approval');
  assert.ok($(w, '#plan-file-yes-1'), 'Approve wording button is shown');
  $(w, '#plan-file-yes-1').click();
  assert.equal($(w, '#plan-file-yes-1'), null, 'Approve wording button clears after approval on Step 4');
  assert.match($(w, '#plan-file-preview').textContent, /Visible wording approved/);
  assert.equal($(w, '#plan-file').disabled, false, 'File enables after approving wording on Step 4');

  // Review drawer opens, dismiss updates renderParts on Step 4, and clicking Review again reopens it.
  $(w, '#btn-open-drawer').click();
  assert.ok($(w, '.plan-review-drawer')?.open, 'review drawer opens on Step 4');
  $(w, '#plan-review-close').click();
  assert.equal($(w, '.plan-review-drawer'), null, 'review drawer closes on Step 4');
  $(w, '#btn-open-drawer').click();
  assert.ok($(w, '.plan-review-drawer')?.open, 'review drawer reopens on Step 4 after dismiss');
});
