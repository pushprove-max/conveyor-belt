// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { cases, full, settle } from './dashboard-view.helpers.mjs';
import { live, snap } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const id = '0123456789ab';
const finding = (kind, condition, cardN) => ({
  pairId: kind + ':' + String(cardN).repeat(16), condition, cardN, scanId: id,
  kind: 'Config/parse', fix: 'PROPAGATE', summary: 'Missing settings look valid',
  trigger: 'Reading `config` fails', hiddenEffect: 'The caller overwrites settings',
  site: { path: 'src/config.js', startLine: 8, endLine: 8, quote: 'catch { return {}; }' },
  card: { title: 'Report missing settings', body: 'Keep the read error.' },
});
const snapshot = (fallbacks) => {
  const data = full();
  data.panels.declined.data.heals = [{ repo: 'sample', entries: [], dropped: [], areas: [], fallbacks }];
  return data;
};

test('Silent Fallbacks at zero entries keeps focus across Run/Stop and files and restores the selected pair IDs', async () => {
  const w = live({ query: '?tab=selfheals&view=fallbacks&project=sample' }, snapshot({ open: [] }));
  const get = (selector) => w.document.querySelector(selector);
  const act = (name) => get(`[data-act="fallback-${name}"]`);
  const badge = () => get('#subribbon [data-sub="audits"] .sub-count').textContent;
  const pillBadge = () => get('.sh-audits-hub [data-audit="fallbacks"] .chip').textContent;
  const input = (name, value, event = 'input') => {
    const el = act(name);
    el.value = value;
    el.dispatchEvent(new w.Event(event));
  };
  const post = async (name, action, args, reply) => {
    const button = act(name);
    if (reply) {
      w.reply = { ok: true, status: 200, text: async () => reply };
      button.click();
      await settle();
      assert.equal(w.posts.length, 0, name + ' must arm before posting');
    }
    button.click();
    await settle();
    await settle();
    assert.deepEqual(w.posts.splice(0).map(p => p.body), [{ action, args, repo: 'sample' }]);
  };
  assert.equal(get('.sh-pane-fallbacks').hidden, false);
  input('area', 'src');
  await post('run', 'fallback-audit', ['--area', 'src'], id);
  // ACT_FEEDBACK disables the button during its 2.5s ✓ Audit started confirmation; clear it before checking Run->Stop focus transfer.
  w.ACT_FEEDBACK.clear('fallback-audit:sample:start');
  act('run').focus();
  snap(w, snapshot({ run: { id, state: 'running' } }));
  assert.equal(badge(), 'LIVE');
  assert.equal(pillBadge(), 'LIVE');
  assert.equal(w.document.activeElement, act('stop'));
  await post('stop', 'fallback-audit-stop', [id], id);

  const a = finding('swallowed-error', 'Hides failure', 1);
  a.site.quote = 'x'.repeat(1024);
  a.caller = { path: 'src/app.js', startLine: 7, endLine: 7, quote: '😀' + 'x'.repeat(1022) + '…' };
  const b = finding('default-fallback', 'Masks missing', 2);
  const c = finding('silent-degrade', 'Silent degrade', 3);
  const verified = { ...finding('error-coerced', 'Hides failure', 4), status: 'Verified', filedIssue: 42 };
  snap(w, snapshot({ run: { id, state: 'done' }, open: [a, b, c], filed: [verified] }));
  assert.equal(badge(), '3');
  assert.equal(pillBadge(), '3');
  get('.sh-pane-fallbacks .vfy-kpi:nth-child(2)').click();
  assert.match(get('[data-fold="filed"]').textContent, /Verified/);
  get('.vfy-tabs button').click();
  const detail = () => get('.sh-pane-fallbacks .sh-ssot-detail').textContent;
  assert.match(detail(), /Trigger: Reading config fails.*Hidden effect: The caller overwrites settings.*Fallback site.*Caller \/ impact/s);
  const quotes = () => Array.from(get('.vfy-card').querySelectorAll('.sh-ssot-src'), el => el.textContent);
  assert.deepEqual(quotes(), [a.site.quote, a.caller.quote]);
  // Bug caught: quotePaneEl() limited cut-quote warnings to SSOT Drift, marking clipped fallback quotes Verified.
  const cutCaller = get('.vfy-card [data-side="caller / impact"]');
  assert.match(cutCaller.textContent, /Quote may be cut/);
  assert.doesNotMatch(cutCaller.textContent, /Verified/);
  assert.equal(cutCaller.querySelector('button'), null);
  assert.ok(get('.vfy-card [data-side="fallback site"] button'), 'an unclipped quote at the limit stays copyable');
  get('[data-cond="Masks missing"]').click();
  assert.deepEqual(quotes(), [b.site.quote]);
  assert.doesNotMatch(detail(), /Caller \/ impact|Quote not read/);
  assert.equal(w.document.querySelectorAll('.sh-ssot-row').length, 1);
  get('.vfy-card summary').click();
  input('dismiss-why', 'Optional settings');
  await post('dismiss', 'fallback-dismiss', [b.pairId, '--why', 'Optional settings']);
  get('.vfy-tabs button:last-child').click();
  await post('restore', 'fallback-restore', [b.pairId]);
  get('.vfy-tabs button').click();
  act('open').click();
  assert.equal(get('.sh-ssot-row').dataset.pair, b.pairId);

  input('edit-title', 'Keep settings');
  input('edit-prio', 'P1', 'change');
  input('edit-body', 'Report the read error.');
  await post('file-queue', 'fallback-file', [id, '--cards', '2', '--prio', 'P1', '--queue',
    '--edit', '2', 'Keep settings', 'Report the read error.'], 'Card 2, wave 1: #43');
  get('[data-cond="all"]').click();
  get(`[data-pair="${c.pairId}"] [data-act="fallback-open"]`).click();
  input('edit-prio', 'P1', 'change');
  for (const f of [a, c]) get(`[data-pair="${f.pairId}"] [data-act="fallback-check"]`).click();
  await post('file-batch', 'fallback-file', [id, '--cards', '1,3', '--batch', '--prio', 'P1', '--queue'], 'Batch 1 (cards 1,3): #44');
  assert.equal(get('.sh-ssot-row'), null);
});
