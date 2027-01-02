// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { cases, full, settle } from './dashboard-view.helpers.mjs';
import { $, live, resizeTo, snap } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const id = '0123456789ab';
const finding = (cardN, kind, condition, forceHeld = false) => ({
  pairId: kind + ':' + String(cardN).repeat(16), condition, cardN, scanId: id,
  kind: 'Hook/sandbox', fix: forceHeld ? 'RELAX-GUARD' : 'ALIGN-CONTRACT', forceHeld,
  summary: 'The hook refuses writes', trigger: 'Save a draft', impact: 'The draft is lost',
  guard: { path: 'hook.js', startLine: 2, endLine: 2, quote: 'deny("Write");' },
  conflict: { path: 'save.js', startLine: 8, endLine: 8, quote: 'use("Write");' },
  card: { title: 'Allow draft saves', body: 'Preserve the draft.' },
});

test('Guard Conflicts stays usable with zero entries, keeps focus and blocks queueing only for held findings', async () => {
  const data = full();
  const snapshot = (state, open = [], filed = []) => {
    const guards = { run: state === null ? null : { id, state }, open, filed };
    data.panels.declined.data.heals = [{ repo: 'sample', entries: [], dropped: [], areas: [], guards }];
    return data;
  };
  // The selected findings belong to a new run. A finished run cannot go back to running.
  const w = live({ query: '?tab=selfheals&view=guards&project=sample' }, snapshot(null));
  const act = name => $(w, `[data-act="guard-${name}"]`);
  const badge = () => $(w, '#subribbon [data-sub="audits"] .sub-count').textContent;
  const pillBadge = () => $(w, '.sh-audits-hub [data-audit="guards"] .chip').textContent;
  const send = async (name, action, args, reply) => {
    if (reply) {
      w.reply = { ok: true, status: 200, text: async () => reply };
      act(name).click();
      await settle();
      assert.equal(w.posts.length, 0, name + ' needs confirmation');
    }
    act(name).click();
    await settle();
    await settle();
    assert.deepEqual(w.posts.splice(0).map(p => p.body), [{ action, args, repo: 'sample' }]);
  };
  assert.equal($(w, '.sh-pane-guards').hidden, false);
  await send('run', 'guard-audit', [], id);
  // ACT_FEEDBACK disables the button during its 2.5s ✓ Audit started confirmation; clear it before checking Run->Stop focus transfer.
  w.ACT_FEEDBACK.clear('guard-audit:sample:start');
  act('run').focus();
  snap(w, snapshot('running'));
  assert.equal(badge(), 'LIVE');
  assert.equal(pillBadge(), 'LIVE');
  assert.equal(w.document.activeElement, act('stop'));
  await send('stop', 'guard-audit-stop', [id], id);

  const a = finding(1, 'guard-blocks-feature', 'Breaks feature', true);
  a.guard.quote = 'x'.repeat(1024);
  a.conflict.quote = '😀' + 'x'.repeat(1022) + '…';
  const b = finding(2, 'guard-contradiction', 'Contradicts guard');
  const c = finding(3, 'guard-false-positive', 'False positive');
  const d = finding(4, 'guard-breaks-recovery', 'Breaks feature', true);
  const verified = { ...finding(5, 'guard-blocks-feature', 'Breaks feature'), status: 'Verified', filedIssue: 42 };
  snap(w, snapshot('done', [a, d, b, c], [verified]));
  assert.equal(badge(), '4');
  assert.equal(pillBadge(), '4');
  $(w, '.sh-pane-guards .vfy-kpi:nth-child(2)').click();
  assert.match($(w, '[data-fold="filed"]').textContent, /Verified/);
  $(w, '.vfy-tabs button').click();
  resizeTo(w, 375, 700);
  $(w, '[data-cond="Breaks feature"]').click();
  assert.match($(w, '.sh-ssot-detail').textContent, /Trigger: Save a draft.*Broken functionality: The draft is lost.*Guard.*Conflicting feature \/ guard/s);
  assert.deepEqual(Array.from($(w, '.vfy-card').querySelectorAll('.sh-ssot-src'), el => el.textContent), [a.guard.quote, a.conflict.quote]);
  // Bug caught: quotePaneEl() limited cut-quote warnings to SSOT Drift, marking clipped guard quotes Verified.
  const cutConflict = $(w, '.vfy-card [data-side="conflicting feature / guard"]');
  assert.match(cutConflict.textContent, /Quote may be cut/);
  assert.doesNotMatch(cutConflict.textContent, /Verified/);
  assert.equal(cutConflict.querySelector('button'), null);
  assert.ok($(w, '.vfy-card [data-side="guard"] button'), 'an unclipped quote at the limit stays copyable');
  assert.match($(w, '.vfy-card.sev-P1').textContent, /Files held/);
  act('open').click();
  assert.equal(act('file-queue').disabled, true);
  assert.match($(w, '.sh-ssot-editor').textContent, /held for owner approval/);
  await send('file-held', 'guard-file', [id, '--cards', '1', '--prio', 'P1', '--held'], 'Card 1, wave 1: #43');

  $(w, '[data-cond="False positive"]').click();
  assert.equal($(w, '.sh-ssot-row').dataset.pair, c.pairId);
  $(w, '.vfy-card summary').click();
  act('dismiss-why').value = 'Read only';
  act('dismiss-why').dispatchEvent(new w.Event('input'));
  await send('dismiss', 'guard-dismiss', [c.pairId, '--why', 'Read only']);
  $(w, '.vfy-tabs button:last-child').click();
  await send('restore', 'guard-restore', [c.pairId]);
  $(w, '.vfy-tabs button').click();
  act('open').click();
  act('edit-title').value = 'Save drafts';
  act('edit-title').dispatchEvent(new w.Event('input'));
  await send('file-queue', 'guard-file', [id, '--cards', '3', '--prio', 'P2', '--queue',
    '--edit', '3', 'Save drafts', c.card.body], 'Card 3, wave 1: #44');

  $(w, '[data-cond="Contradicts guard"]').click();
  assert.equal($(w, '.sh-ssot-row').dataset.pair, b.pairId);
  $(w, '[data-cond="all"]').click();
  for (const f of [d, b]) $(w, `[data-pair="${f.pairId}"] [data-act="guard-check"]`).click();
  const batch = act('file-batch');
  assert.match(batch.textContent, /File and queue 1.*1 held/);
  batch.click();
  assert.equal(w.posts.length, 0);
  w.reply = { ok: true, status: 200, text: async () => w.posts.length === 1 ? 'Card 2, wave 1: #45' : 'Card 4, wave 1: #46' };
  batch.click();
  await settle();
  assert.deepEqual(w.posts.map(p => p.body), [
    { action: 'guard-file', args: [id, '--cards', '2', '--prio', 'P1', '--queue'], repo: 'sample' },
    { action: 'guard-file', args: [id, '--cards', '4', '--prio', 'P1', '--held'], repo: 'sample' },
  ]);
  assert.equal($(w, '.sh-ssot-row'), null);
});
