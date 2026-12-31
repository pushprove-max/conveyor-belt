// SPDX-License-Identifier: Apache-2.0
// Resource Leaks pane in the Code Audits hub (parts/heals-leaks.js, panels/index.js):
// verifies shared registry loading, condition filter chips, Acquire / growth site and Lifecycle / teardown
// quote labels (with Lifecycle omitted when absent), and standard filing/dismiss controls routed to leak-* actions.
import assert from 'node:assert/strict';
import { cases, full, settle } from './dashboard-view.helpers.mjs';
import { live, snap } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const id = '0123456789ab';
const finding = (det, condition, cardN, withLifecycle = false) => ({
  pairId: det + ':' + String(cardN).repeat(16), condition, cardN, scanId: id,
  kind: det === 'unbounded-growth' ? 'Collection' : det === 'unreleased-handle' ? 'Handle/lock' : 'Listener/timer',
  fix: det === 'unbounded-growth' ? 'CAP-OR-EVICT' : det === 'unreleased-handle' ? 'USE-CONTEXT-MANAGER' : 'ADD-CLEANUP',
  summary: `Leak ${det} ${cardN}`,
  trigger: `Trigger for ${det}`,
  impact: `Impact for ${det}`,
  acquire: { path: `app/m${cardN}.py`, startLine: 10, endLine: 12, quote: `acquire_${cardN}()` },
  ...(withLifecycle ? { lifecycle: { path: `app/m${cardN}.py`, startLine: 30, endLine: 32, quote: `dispose_${cardN}()` } } : {}),
  card: { title: `Fix ${det}`, body: `## Cause\nLeak.\n\n## Design\nRelease resource.\n\n## Done when\n- Released on all paths.` },
});
const snapshot = (leaks) => {
  const data = full();
  data.panels.declined.data.heals = [{ repo: 'sample', entries: [], dropped: [], areas: [], leaks }];
  return data;
};

// Bug it catches: heals-leaks.js missing from DASH_CODE_AUDITS/DASH_PARTS, missing Acquire / growth site or
// Lifecycle / teardown quote labels, broken condition filters, or filing controls missing or using the wrong prefix.
test('Resource Leaks loads from shared registry, shows Acquire/Lifecycle quotes, and routes controls to leak-audit', async () => {
  const w = live({ query: '?tab=selfheals&view=leaks&project=sample' }, snapshot({ open: [] }));
  const get = (selector) => w.document.querySelector(selector);
  const all = (selector) => Array.from(w.document.querySelectorAll(selector));
  const act = (name) => get(`[data-act="leak-${name}"]`);
  const badge = () => get('#subribbon [data-sub="audits"] .sub-count').textContent;
  const pillBadge = () => get('.sh-audits-hub [data-audit="leaks"] .chip').textContent;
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

  // Legacy ?view=leaks resolves into Code Audits hub via shared DASH_CODE_AUDITS registry.
  const u = new URL(w.location.href);
  assert.equal(u.searchParams.get('view'), 'audits');
  assert.equal(u.searchParams.get('audit'), 'leaks');
  assert.equal(get('.sh-audits-hub [data-audit="leaks"]').getAttribute('aria-selected'), 'true');
  assert.equal(get('.sh-pane-leaks').hidden, false);

  await post('run', 'leak-audit', [], id);
  w.ACT_FEEDBACK.clear('leak-audit:sample:start');
  snap(w, snapshot({ run: { id, state: 'running' } }));
  assert.equal(badge(), 'LIVE');
  assert.equal(pillBadge(), 'LIVE');
  await post('stop', 'leak-audit-stop', [id], id);

  const neverRel = finding('undisposed-listener', 'Never released', 1, true);
  const errLeak = finding('unreaped-child-temp', 'Error path leaks', 2, false);
  const growth = finding('unbounded-growth', 'Grows forever', 3, true);
  snap(w, snapshot({ run: { id, state: 'done' }, open: [neverRel, errLeak, growth], filed: [], dismissed: [] }));
  assert.equal(badge(), '3');
  assert.equal(pillBadge(), '3');

  // Never released finding includes both Acquire / growth site and Lifecycle / teardown quotes.
  get('.sh-pane-leaks [data-cond="Never released"]').click();
  assert.deepEqual(all('.sh-pane-leaks .sh-ssot-row').map((el) => el.dataset.pair), [neverRel.pairId]);
  const neverText = get('.sh-pane-leaks .sh-ssot-detail').textContent;
  assert.match(neverText, /Trigger: Trigger for undisposed-listener/);
  assert.match(neverText, /Impact: Impact for undisposed-listener/);
  assert.match(neverText, /Acquire \/ growth site.*acquire_1\(\).*Lifecycle \/ teardown.*dispose_1\(\)/s);

  act('open').click();
  assert.equal(act('file-held').disabled, false);
  assert.equal(act('file-queue').disabled, false);
  await post('file-held', 'leak-file', [id, '--cards', '1', '--prio', 'P1', '--held'], 'Card 1, wave 1: #61');

  // Error path leaks finding without lifecycle evidence omits the Lifecycle / teardown quote pane.
  get('.sh-pane-leaks [data-cond="Error path leaks"]').click();
  assert.deepEqual(all('.sh-pane-leaks .sh-ssot-row').map((el) => el.dataset.pair), [errLeak.pairId]);
  const errText = get('.sh-pane-leaks .sh-ssot-detail').textContent;
  assert.match(errText, /Acquire \/ growth site.*acquire_2\(\)/s);
  assert.doesNotMatch(errText, /Lifecycle \/ teardown/);

  // Dismiss sends through leak-dismiss.
  const whyIn = act('dismiss-why');
  whyIn.value = 'Bounded by external process restart';
  whyIn.dispatchEvent(new w.Event('input'));
  w.reply = { ok: true, status: 200, text: async () => 'Dismissed.' };
  act('dismiss').click();
  await settle();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{
    action: 'leak-dismiss',
    args: [errLeak.pairId, '--why', 'Bounded by external process restart'],
    repo: 'sample',
  }]);

  // Grows forever finding submits File & queue through the shared dashboard action path.
  get('.sh-pane-leaks [data-cond="Grows forever"]').click();
  assert.deepEqual(all('.sh-pane-leaks .sh-ssot-row').map((el) => el.dataset.pair), [growth.pairId]);
  act('open').click();
  assert.equal(act('file-queue').disabled, false);
  await post('file-queue', 'leak-file', [id, '--cards', '3', '--prio', 'P2', '--queue'], 'Card 3, wave 1: #62');
});
