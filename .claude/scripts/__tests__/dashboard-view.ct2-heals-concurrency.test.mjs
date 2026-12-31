// SPDX-License-Identifier: Apache-2.0
// Concurrency pane in the Code Audits hub (parts/heals-concurrency.js, panels/index.js):
// verifies shared registry loading, condition filter chips, Risky site and Contender quote labels
// (with Contender omitted when absent), and standard filing/dismiss controls routed to concurrency-* actions.
import assert from 'node:assert/strict';
import { cases, full, settle } from './dashboard-view.helpers.mjs';
import { live, snap } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const id = '0123456789ab';
const finding = (det, condition, cardN, withContender = false) => ({
  pairId: det + ':' + String(cardN).repeat(16), condition, cardN, scanId: id,
  kind: det === 'unsafe-write' ? 'File state' : det === 'blocking-lock' ? 'Lock scope' : det === 'stale-async' ? 'Async UI' : 'Network/DB',
  fix: det === 'unsafe-write' ? 'ATOMIC-WRITE' : det === 'blocking-lock' ? 'MOVE-OUT-OF-LOCK' : det === 'stale-async' ? 'GUARD-STALE-ASYNC' : 'ADD-TIMEOUT',
  summary: `Concurrency ${det} ${cardN}`,
  trigger: `Trigger for ${det}`,
  impact: `Impact for ${det}`,
  site: { path: `app/m${cardN}.py`, startLine: 10, endLine: 12, quote: `risky_${cardN}()` },
  ...(withContender ? { contender: { path: `app/m${cardN}.py`, startLine: 30, endLine: 32, quote: `contend_${cardN}()` } } : {}),
  card: { title: `Fix ${det}`, body: `## Cause\nRace.\n\n## Design\nSynchronize.\n\n## Done when\n- Safe under contention.` },
});
const snapshot = (concurrency) => {
  const data = full();
  data.panels.declined.data.heals = [{ repo: 'sample', entries: [], dropped: [], areas: [], concurrency }];
  return data;
};

// Bug it catches: heals-concurrency.js missing from DASH_CODE_AUDITS/DASH_PARTS, missing Risky site or
// Contender quote labels, broken condition filters, or filing controls missing or using the wrong prefix.
test('Concurrency loads from shared registry, shows Risky site/Contender quotes, and routes controls to concurrency-audit', async () => {
  const w = live({ query: '?tab=selfheals&view=concurrency&project=sample' }, snapshot({ open: [] }));
  const get = (selector) => w.document.querySelector(selector);
  const all = (selector) => Array.from(w.document.querySelectorAll(selector));
  const act = (name) => get(`[data-act="concurrency-${name}"]`);
  const badge = () => get('#subribbon [data-sub="audits"] .sub-count').textContent;
  const pillBadge = () => get('.sh-audits-hub [data-audit="concurrency"] .chip').textContent;
  const post = async (name, action, args, reply) => {
    const button = act(name);
    w.reply = { ok: true, status: 200, text: async () => reply };
    button.click();
    assert.equal(w.posts.length, 0, `${name} must arm before posting`);
    button.click();
    await settle();
    await settle();
    assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action, args, repo: 'sample' }]);
  };

  // Legacy ?view=concurrency resolves into Code Audits hub via shared DASH_CODE_AUDITS registry.
  const u = new URL(w.location.href);
  assert.equal(u.searchParams.get('view'), 'audits');
  assert.equal(u.searchParams.get('audit'), 'concurrency');
  assert.equal(get('.sh-audits-hub [data-audit="concurrency"]').getAttribute('aria-selected'), 'true');
  assert.equal(get('.sh-pane-concurrency').hidden, false);

  await post('run', 'concurrency-audit', [], id);
  w.ACT_FEEDBACK.clear('concurrency-audit:sample:start');
  snap(w, snapshot({ run: { id, state: 'running' } }));
  assert.equal(badge(), 'LIVE');
  assert.equal(pillBadge(), 'LIVE');
  await post('stop', 'concurrency-audit-stop', [id], id);

  const corrupts = finding('unsafe-write', 'Corrupts state', 1, true);
  const hangs = finding('missing-timeout', 'Hangs forever', 2, false);
  const stale = finding('stale-async', 'Stale response', 3, true);
  const stalls = finding('blocking-lock', 'Stalls work', 4, true);
  snap(w, snapshot({ run: { id, state: 'done' }, open: [corrupts, hangs, stale, stalls], filed: [], dismissed: [] }));
  assert.equal(badge(), '4');
  assert.equal(pillBadge(), '4');

  // Corrupts state finding includes both Risky site and Contender quotes.
  get('.sh-pane-concurrency [data-cond="Corrupts state"]').click();
  assert.deepEqual(all('.sh-pane-concurrency .sh-ssot-row').map((el) => el.dataset.pair), [corrupts.pairId]);
  const corruptsText = get('.sh-pane-concurrency .sh-ssot-detail').textContent;
  assert.match(corruptsText, /Trigger: Trigger for unsafe-write/);
  assert.match(corruptsText, /Impact: Impact for unsafe-write/);
  assert.match(corruptsText, /Risky site.*risky_1\(\).*Contender.*contend_1\(\)/s);

  act('open').click();
  assert.equal(act('file-held').disabled, false);
  assert.equal(act('file-queue').disabled, false);
  await post('file-held', 'concurrency-file', [id, '--cards', '1', '--prio', 'P1', '--held'], 'Card 1, wave 1: #61');

  // Hangs forever finding without contender evidence omits the Contender quote pane.
  get('.sh-pane-concurrency [data-cond="Hangs forever"]').click();
  assert.deepEqual(all('.sh-pane-concurrency .sh-ssot-row').map((el) => el.dataset.pair), [hangs.pairId]);
  const hangsText = get('.sh-pane-concurrency .sh-ssot-detail').textContent;
  assert.match(hangsText, /Risky site.*risky_2\(\)/s);
  assert.doesNotMatch(hangsText, /Contender/);

  // Dismiss sends through concurrency-dismiss.
  const whyIn = act('dismiss-why');
  whyIn.value = 'Bounded by external wrapper timeout';
  whyIn.dispatchEvent(new w.Event('input'));
  w.reply = { ok: true, status: 200, text: async () => 'Dismissed.' };
  act('dismiss').click();
  await settle();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{
    action: 'concurrency-dismiss',
    args: [hangs.pairId, '--why', 'Bounded by external wrapper timeout'],
    repo: 'sample',
  }]);

  // Stale response finding submits File & queue through the shared dashboard action path.
  get('.sh-pane-concurrency [data-cond="Stale response"]').click();
  assert.deepEqual(all('.sh-pane-concurrency .sh-ssot-row').map((el) => el.dataset.pair), [stale.pairId]);
  act('open').click();
  assert.equal(act('file-queue').disabled, false);
  await post('file-queue', 'concurrency-file', [id, '--cards', '3', '--prio', 'P2', '--queue'], 'Card 3, wave 1: #62');

  // Stalls work condition filter maps to P3 findings and shows both quotes.
  get('.sh-pane-concurrency [data-cond="Stalls work"]').click();
  assert.deepEqual(all('.sh-pane-concurrency .sh-ssot-row').map((el) => el.dataset.pair), [stalls.pairId]);
  assert.match(get('.sh-pane-concurrency .sh-ssot-detail').textContent, /Risky site.*risky_4\(\).*Contender.*contend_4\(\)/s);
});
