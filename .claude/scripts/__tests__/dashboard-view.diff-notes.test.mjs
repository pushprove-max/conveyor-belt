// SPDX-License-Identifier: Apache-2.0
// jsdom tests for inline diff annotations, Review Notes tray, Brief preview, Screenshots tab, draft survival,
// stale-patch (409) recovery, Request changes · Retry submission, distinct Approve/Decline handlers, and touch CSS.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { cases, deliver, next, full, settle, iso, T0, P } from './dashboard-view.helpers.mjs';
import { v2, shown, inspectSteps, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const SHA_A = '8f3a1c2d'.repeat(5);
const SHA_B = '9b1e77a0'.repeat(5);

const PATCH = [
  'diff --git a/src/checkout/ConfirmPanel.tsx b/src/checkout/ConfirmPanel.tsx',
  '--- a/src/checkout/ConfirmPanel.tsx',
  '+++ b/src/checkout/ConfirmPanel.tsx',
  '@@ -38,3 +38,4 @@ export function ConfirmPanel()',
  '   const confirmRef = useRef(null);',
  '-  const handleKey = (e) => { if (e.key === "Escape") onCancel(); };',
  '+  if (e.key === "Enter" && !e.shiftKey) onConfirm();',
  '+};',
  '',
  'Untracked files:',
  '- src/checkout/notes.tmp',
].join('\n');

const diffPayload = (card, patchSha = SHA_A, overrides = {}) => ({
  ok: true,
  status: 200,
  json: () => Promise.resolve({
    card,
    source: 'kept',
    files: [
      { path: 'src/checkout/ConfirmPanel.tsx', added: 2, removed: 1 },
      { path: 'src/checkout/notes.tmp', added: 1, removed: 0 },
    ],
    diff: PATCH,
    truncated: false,
    totalBytes: PATCH.length,
    patchSha,
    ...overrides,
  }),
});

function waitingCard(overrides = {}) {
  return {
    repo: 'sample',
    card: 'c20261231T000000-sample-1842',
    issue: 1842,
    title: 'Improve checkout confirmation panel',
    url: `${P}/1842`,
    since: iso(T0 - 60000),
    sentence: 'Adds keyboard Enter handling',
    files: { count: 2, paths: ['src/checkout/ConfirmPanel.tsx', 'src/checkout/notes.tmp'] },
    patch: SHA_A,
    reviews: [],
    track: null,
    ...overrides,
  };
}

// Bug it catches: inline notes could not be added/edited/removed for single lines and same-hunk ranges, Clear range
// failed, Brief preview omitted notes, or untracked/truncated lines remained annotatable.
test('Card Inspector and Needs you share tabs, Brief preview, CRUD notes, Clear range, and un-annotatable labels', async () => {
  const w = v2({ query: '?tab=overview', open: ['belt', 'needs'] });
  const d = full();
  const c = d.panels.belt.data.cards[0];
  w.diffReply = (url) => diffPayload(url.includes(c.card) ? c.card : 'c20261231T000000-sample-1842', SHA_A, { truncated: true, totalBytes: 327680 });
  deliver(w, d);

  inspectSteps(w, shown(w, 'belt').querySelector(`li[data-key*="${c.card}"]`));
  $(w, '#card-inspect .insp-tabs [data-tab="diff"]').click();
  await settle();
  await settle();

  const root = $(w, '#card-inspect .dn-root');
  assert.ok(root, 'Card Inspector renders shared .dn-root review pane');
  assert.deepEqual([...root.querySelectorAll('.dn-tab')].map((b) => b.textContent), ['Diff', 'Screenshots', 'Brief preview']);

  // Truncated and untracked rows are labeled and disabled.
  const untracked = root.querySelector('.dn-line[data-untracked="true"]');
  assert.ok(untracked, 'untracked line is labeled');
  assert.match(untracked.textContent, /Untracked: cannot annotate/);
  assert.equal(untracked.querySelector('.dn-gutter').disabled, true);
  const trunc = root.querySelector('.dn-line[data-truncated="true"]');
  assert.ok(trunc, 'truncated region sentinel is labeled');
  assert.match(trunc.textContent, /cannot be annotated/i);
  assert.equal(trunc.querySelector('.dn-gutter').disabled, true);
  assert.match($(w, '#card-inspect .diff-files').textContent, /Untracked: cannot annotate/);

  // Single-line old coordinate selection + Clear range.
  root.querySelector('.dn-line[data-old="39"] .dn-gutter').click();
  assert.match(root.querySelector('.dn-editor-title').textContent, /old L39/);
  root.querySelector('.dn-clear').click();
  assert.equal(root.querySelector('.dn-editor'), null, 'Clear range dismisses editor');

  // Contiguous same-hunk range selection on new lines 39..40.
  root.querySelector('.dn-line[data-new="39"] .dn-gutter').click();
  root.querySelector('.dn-line[data-new="40"] .dn-gutter').click();
  assert.match(root.querySelector('.dn-editor-title').textContent, /L39–L40/);
  const ta = root.querySelector('.dn-editor-text');
  ta.value = 'Keep Enter guard enabled.';
  ta.dispatchEvent(new w.Event('input'));
  root.querySelector('.dn-save').click();
  assert.match(root.querySelector('.dn-tray').textContent, /1 note/);
  assert.match(root.querySelector('.dn-note').textContent, /ConfirmPanel\.tsx:L39–L40/);

  // Edit note.
  root.querySelector('.dn-note-edit').click();
  const editTa = root.querySelector('.dn-editor-text');
  editTa.value = 'Keep Enter guard only when button enabled.';
  editTa.dispatchEvent(new w.Event('input'));
  root.querySelector('.dn-save').click();
  assert.match(root.querySelector('.dn-note-body').textContent, /only when button enabled/);

  // Add custom note and check Brief preview tab.
  const customTa = root.querySelector('.dn-custom-text');
  customTa.value = 'Restore focus on Escape.';
  customTa.dispatchEvent(new w.Event('input'));
  root.querySelector('.dn-add-custom').click();
  assert.match(root.querySelector('.dn-tray').textContent, /2 notes/);
  root.querySelector('.dn-tab[data-review-tab="brief"]').click();
  const brief = root.querySelector('.dn-brief').textContent;
  assert.match(brief, /Owner retry feedback/);
  assert.match(brief, /\[diff src\/checkout\/ConfirmPanel\.tsx:39-40 \(new\)\] Keep Enter guard only when button enabled\./);
  assert.match(brief, /\[text\] Restore focus on Escape\./);

  // Screenshots tab renders empty state when no shots exist.
  root.querySelector('.dn-tab[data-review-tab="screenshots"]').click();
  assert.match(root.querySelector('.dn-shots').textContent, /No screenshots were kept/);

  // Clicking Edit from Screenshots switches back to Diff and opens the inline editor (E2).
  root.querySelector('.dn-note-edit').click();
  assert.equal(root.querySelector('.dn-tab[data-review-tab="diff"]').getAttribute('aria-selected'), 'true', 'Edit switches back to Diff tab');
  assert.ok(root.querySelector('.dn-editor'), 'Edit from Screenshots opens the editor');
  root.querySelector('.dn-save').click();

  // Clicking Edit from Brief preview also switches back to Diff and opens the inline editor (E2).
  root.querySelector('.dn-tab[data-review-tab="brief"]').click();
  root.querySelector('.dn-note-edit').click();
  assert.equal(root.querySelector('.dn-tab[data-review-tab="diff"]').getAttribute('aria-selected'), 'true', 'Edit from Brief switches back to Diff tab');
  assert.ok(root.querySelector('.dn-editor'), 'Edit from Brief opens the editor');
  root.querySelector('.dn-save').click();

  // Remove note updates count.
  root.querySelector('.dn-note-rm').click();
  assert.match(root.querySelector('.dn-tray').textContent, /1 note/);
});

// Bug it catches: drafts wiped on polling redraws, or 409 stale-patch response discarded draft notes instead of
// preserving them with a recovery banner.
test('drafts survive polling redraws and 409 preserves all drafts with stale-patch recovery banner', async () => {
  const w = v2({ query: '?tab=overview', open: ['needs'] });
  const card = waitingCard();
  const d = full();
  d.panels.needs.data.cards.waiting = [card];
  w.diffReply = () => diffPayload(card.card, SHA_A);
  w.feedbackReply = () => ({
    ok: false,
    status: 409,
    text: () => Promise.resolve(JSON.stringify({ stale: true, currentPatch: SHA_B, error: 'kept patch changed' })),
  });
  deliver(w, d);
  await settle();

  const fold = shown(w, 'needs').querySelector(`details.diff-fold[data-card="${card.card}"]`);
  fold.open = true;
  fold.dispatchEvent(new w.Event('toggle'));
  await settle();
  await settle();

  // Add one diff note and one custom note.
  fold.querySelector('.dn-line[data-new="39"] .dn-gutter').click();
  const ta = fold.querySelector('.dn-editor-text');
  ta.value = 'Fix Enter handling.';
  ta.dispatchEvent(new w.Event('input'));
  fold.querySelector('.dn-save').click();

  const customTa = fold.querySelector('.dn-custom-text');
  customTa.value = 'Restore focus on Escape.';
  customTa.dispatchEvent(new w.Event('input'));
  fold.querySelector('.dn-add-custom').click();
  assert.match(fold.querySelector('.dn-tray').textContent, /2 notes/);

  // Polling redraw updates title; both drafts survive.
  const d2 = full();
  d2.panels.needs.data.cards.waiting = [waitingCard({ title: 'Updated title after poll' })];
  next(w, d2);
  await settle();
  assert.match(fold.querySelector('.dn-tray').textContent, /2 notes/);

  // Submit hits 409 stale patch -> banner shown, BOTH notes preserved, publicComment defaults to false.
  assert.equal(fold.querySelector('.dn-public').checked, false);
  fold.querySelector('.dn-submit').click();
  await settle();
  await settle();

  const fbPost = w.posts.find((p) => p.url === `api/cards/${card.card}/feedback`);
  assert.ok(fbPost, 'posts to /api/cards/<card>/feedback');
  assert.equal(fbPost.body.patch, SHA_A);
  assert.equal(fbPost.body.publicComment, false);
  assert.equal(fbPost.body.notes.length, 2);

  const stale = fold.querySelector('.dn-stale');
  assert.ok(stale, '409 renders stale-patch recovery banner');
  assert.match(stale.textContent, /9b1e77a0/);
  assert.match(stale.textContent, /All 2 draft notes stay preserved/);
  assert.equal(fold.querySelectorAll('.dn-note').length, 2, 'every draft note remains in the tray');

  // Clicking Reload diff loads patch SHA_B and keeps the 2 notes from SHA_A visible for manual recovery (E1).
  w.diffReply = () => diffPayload(card.card, SHA_B);
  fold.querySelector('.dn-reload').click();
  await settle();
  await settle();
  const recovered = fold.querySelector('.dn-recovered');
  assert.ok(recovered, 'Reload diff keeps earlier patch notes visible in recovery banner');
  assert.match(recovered.textContent, /Preserved 2 draft notes from patch 8f3a1c2d/);
  assert.equal(recovered.querySelectorAll('.dn-recovered-note').length, 2, 'both preserved notes are visible after Reload diff');
  assert.match(recovered.textContent, /Fix Enter handling\./);
  assert.match(recovered.textContent, /Restore focus on Escape\./);
  recovered.querySelector('.dn-recover-copy').click();
  assert.equal(fold.querySelector('.dn-recovered'), null, 'copying clears recovery banner');
  assert.equal(fold.querySelectorAll('.dn-note').length, 2, 'copied notes enter the active patch draft');
  assert.match(fold.querySelector('.dn-submit').textContent, /Request changes · Retry \(2\)/);
  assert.match(fold.querySelector('.dn-tray').textContent, /\[src\/checkout\/ConfirmPanel\.tsx:L39 @ 8f3a1c2d\] Fix Enter handling\./);
});

// Bug it catches: Request changes · Retry checked public commenting by default, failed to clear drafts on 200, or
// Approve/Decline bypassed the existing Needs you yesActions handlers.
test('Request changes · Retry submits batch private by default; Approve and Decline invoke existing handlers', async () => {
  const w = v2({ query: '?tab=overview', open: ['needs'] });
  const card = waitingCard();
  const d = full();
  d.panels.needs.data.cards.waiting = [card];
  w.diffReply = () => diffPayload(card.card, SHA_A);
  w.feedbackReply = () => ({
    ok: true,
    status: 200,
    text: () => Promise.resolve(JSON.stringify({ ok: true, commentPosted: false, idempotent: false })),
  });
  deliver(w, d);
  await settle();

  const row = shown(w, 'needs').querySelector(`details.diff-fold[data-card="${card.card}"]`).closest('li');
  const fold = row.querySelector('details.diff-fold');
  fold.open = true;
  fold.dispatchEvent(new w.Event('toggle'));
  await settle();
  await settle();

  // Distinct Approve and Decline buttons delegate to existing yesActions two-click handlers.
  const yesApprove = row.querySelector(':scope > .yes [data-act="approve"]');
  const yesDecline = row.querySelector(':scope > .yes [data-act="decline"]');
  fold.querySelector('.dn-approve').click();
  assert.equal(yesApprove.getAttribute('aria-pressed'), 'true', 'tray Approve arms existing yesActions Approve');
  fold.querySelector('.dn-decline').click();
  assert.match(row.querySelector(':scope > .yes .answer-note').textContent, /Say why first\./, 'tray Decline invokes existing yesActions validation');

  // Add note and submit private batch.
  const customTa = fold.querySelector('.dn-custom-text');
  customTa.value = 'Check keyboard flow.';
  customTa.dispatchEvent(new w.Event('input'));
  fold.querySelector('.dn-add-custom').click();
  assert.equal(fold.querySelector('.dn-public').checked, false, 'public commenting unchecked by default');
  assert.equal(fold.querySelector('.dn-submit').textContent, 'Request changes · Retry (1)');
  fold.querySelector('.dn-submit').click();
  await settle();
  await settle();

  const fbPost = w.posts.find((p) => p.url === `api/cards/${card.card}/feedback`);
  assert.equal(fbPost.body.publicComment, false);
  assert.deepEqual(fbPost.body.notes, [{ kind: 'text', text: 'Check keyboard flow.' }]);
  assert.equal(fold.querySelectorAll('.dn-note').length, 0, '200 clears sent notes');
  assert.match(fold.querySelector('.dn-status').textContent, /Sent 1 private note to retry\./);
});

// Bug it catches: HTTP 502 (retried=true) and HTTP 500 (ok=true) reported an already-retried batch as Not sent and
// left the sent notes queued (E3), and backticks in server errors appeared literally instead of code spans (E4).
test('partial-success feedback replies clear sent notes and status renders backticks as code spans', async () => {
  const w = v2({ query: '?tab=overview', open: ['needs'] });
  const card = waitingCard();
  const d = full();
  d.panels.needs.data.cards.waiting = [card];
  w.diffReply = () => diffPayload(card.card, SHA_A);
  deliver(w, d);
  await settle();

  const fold = shown(w, 'needs').querySelector(`details.diff-fold[data-card="${card.card}"]`);
  fold.open = true;
  fold.dispatchEvent(new w.Event('toggle'));
  await settle();
  await settle();

  const addNote = (text) => {
    const customTa = fold.querySelector('.dn-custom-text');
    customTa.value = text;
    customTa.dispatchEvent(new w.Event('input'));
    fold.querySelector('.dn-add-custom').click();
  };

  // E4: 409 non-stale error with backticks renders a <code> span with no literal backticks.
  addNote('Retry me.');
  w.feedbackReply = () => ({
    ok: false,
    status: 409,
    text: () => Promise.resolve(JSON.stringify({ stale: false, error: 'run `conveyor.sh decide c1 1` first' })),
  });
  fold.querySelector('.dn-submit').click();
  await settle();
  await settle();
  const errEl = fold.querySelector('.dn-status-bad');
  assert.ok(errEl, 'non-stale 409 renders error status');
  assert.equal(errEl.querySelector('code')?.textContent, 'conveyor.sh decide c1 1', 'backticked command renders as code span');
  assert.doesNotMatch(errEl.textContent, /`/, 'no literal backticks appear in status text');
  assert.equal(fold.querySelectorAll('.dn-note').length, 1, 'non-stale 409 preserves notes');

  // E3a: 502 with retried=true clears sent notes and reports partial success.
  w.feedbackReply = () => ({
    ok: false,
    status: 502,
    text: () => Promise.resolve(JSON.stringify({ ok: false, retried: true, commentPosted: false, error: 'comment failed' })),
  });
  fold.querySelector('.dn-submit').click();
  await settle();
  await settle();
  assert.equal(fold.querySelectorAll('.dn-note').length, 0, 'retried=true clears sent notes');
  assert.match(fold.querySelector('.dn-status-warn').textContent, /Sent 1 private note to retry, but the public comment failed: comment failed/);
  assert.doesNotMatch(fold.querySelector('.dn-status').textContent, /Not sent/);

  // E3b: 500 with ok=true (ruling NOT logged) clears sent notes and reports partial success.
  addNote('Second note.');
  w.feedbackReply = () => ({
    ok: false,
    status: 500,
    text: () => Promise.resolve(JSON.stringify({ ok: true, error: 'done; ruling NOT logged' })),
  });
  fold.querySelector('.dn-submit').click();
  await settle();
  await settle();
  assert.equal(fold.querySelectorAll('.dn-note').length, 0, 'ok=true on 500 clears sent notes');
  assert.match(fold.querySelector('.dn-status-warn').textContent, /Sent 1 private note to retry, but the ruling log failed: done; ruling NOT logged/);
  assert.doesNotMatch(fold.querySelector('.dn-status').textContent, /Not sent/);
});

// Bug it catches: touch controls lost 44px minimum target sizing at 660px and 390px viewports.
test('ct-shell.css enforces 44px touch targets at 660px and 390px', () => {
  // No browser/layout in jsdom: check the exact stylesheet media rule directly.
  const css = fs.readFileSync(new URL('../../dashboard/ct-shell.css', import.meta.url), 'utf8');
  assert.match(css, /@media \(pointer: coarse\), \(max-width: 660px\)\s*\{[^}]*\.dn-gutter[^}]*min-height:\s*44px;\s*min-width:\s*44px;/);
  assert.match(css, /@media \(max-width: 700px\)\s*\{\s*\.dn-grid\s*\{\s*grid-template-columns:\s*1fr;/);
});
