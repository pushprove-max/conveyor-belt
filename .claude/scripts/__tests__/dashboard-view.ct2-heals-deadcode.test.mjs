// SPDX-License-Identifier: Apache-2.0
// Dead Code pane in the Code Audits hub (parts/heals-deadcode.js, panels/index.js):
// verifies shared registry loading, Test-only and Unreferenced filter chips, Checked callout,
// and that both File held and File & queue submit through the registered deadcode-audit actions.
import assert from 'node:assert/strict';
import { cases, full, settle } from './dashboard-view.helpers.mjs';
import { live, snap } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const id = '0123456789ab';
const finding = (kind, condition, cardN, withCaller = false) => ({
  pairId: kind + ':' + String(cardN).repeat(16), condition, cardN, scanId: id,
  kind: kind === 'orphan-module' ? 'File' : 'Function',
  fix: withCaller ? 'MOVE-TO-TESTS' : 'DELETE',
  summary: `Dead ${kind} ${cardN}`,
  checked: 'No live references across repository',
  site: { path: `src/m${cardN}.py`, startLine: 1, endLine: 2, quote: `def dead_${cardN}(): return ${cardN}` },
  ...(withCaller ? { caller: { path: `tests/test_m${cardN}.py`, startLine: 4, endLine: 4, quote: `dead_${cardN}()` } } : {}),
  card: { title: `Remove dead ${cardN}`, body: `Remove dead_${cardN}.` },
});
const snapshot = (deadcode) => {
  const data = full();
  data.panels.declined.data.heals = [{ repo: 'sample', entries: [], dropped: [], areas: [], deadcode }];
  return data;
};

// Bug it catches: heals-deadcode.js missing from DASH_CODE_AUDITS/DASH_PARTS, broken Test-only or Unreferenced chips,
// or File held / File & queue missing or submitting under the wrong action prefix.
test('Dead Code loads from shared registry, filters Test-only/Unreferenced chips, and exposes File held and File & queue', async () => {
  const w = live({ query: '?tab=selfheals&view=deadcode&project=sample' }, snapshot({ open: [] }));
  const get = (selector) => w.document.querySelector(selector);
  const act = (name) => get(`[data-act="deadcode-${name}"]`);
  const badge = () => get('#subribbon [data-sub="audits"] .sub-count').textContent;
  const pillBadge = () => get('.sh-audits-hub [data-audit="deadcode"] .chip').textContent;
  const post = async (name, action, args, reply) => {
    const button = act(name);
    if (reply) {
      w.reply = { ok: true, status: 200, text: async () => reply };
      button.click();
      assert.equal(w.posts.length, 0, name + ' must arm before posting');
    }
    button.click();
    await settle();
    await settle();
    assert.deepEqual(w.posts.splice(0).map(p => p.body), [{ action, args, repo: 'sample' }]);
  };

  // Legacy ?view=deadcode resolves into Code Audits hub via shared DASH_CODE_AUDITS registry.
  const u = new URL(w.location.href);
  assert.equal(u.searchParams.get('view'), 'audits');
  assert.equal(u.searchParams.get('audit'), 'deadcode');
  assert.equal(get('.sh-audits-hub [data-audit="deadcode"]').getAttribute('aria-selected'), 'true');
  assert.equal(get('.sh-pane-deadcode').hidden, false);

  await post('run', 'deadcode-audit', [], id);
  w.ACT_FEEDBACK.clear('deadcode-audit:sample:start');
  snap(w, snapshot({ run: { id, state: 'running' } }));
  assert.equal(badge(), 'LIVE');
  assert.equal(pillBadge(), 'LIVE');
  await post('stop', 'deadcode-audit-stop', [id], id);

  const testOnly = finding('test-only-symbol', 'Test-only', 1, true);
  const unref = finding('unreferenced-symbol', 'Unreferenced', 2, false);
  const orphan = finding('orphan-module', 'Unreferenced', 3, false);
  snap(w, snapshot({ run: { id, state: 'done' }, open: [testOnly, unref, orphan], filed: [], dismissed: [] }));
  assert.equal(badge(), '3');
  assert.equal(pillBadge(), '3');

  // Test-only filter chip keeps only test-only findings and shows Checked + Test caller.
  get('.sh-pane-deadcode [data-cond="Test-only"]').click();
  assert.deepEqual(Array.from(w.document.querySelectorAll('.sh-pane-deadcode .sh-ssot-row'), el => el.dataset.pair), [testOnly.pairId]);
  assert.match(get('.sh-pane-deadcode .sh-ssot-detail').textContent, /Checked: No live references across repository.*Dead site.*Test caller/s);

  // Both File held and File & queue are exposed, enabled, and submit through deadcode-file.
  act('open').click();
  assert.equal(act('file-held').disabled, false);
  assert.equal(act('file-queue').disabled, false);
  await post('file-held', 'deadcode-file', [id, '--cards', '1', '--prio', 'P2', '--held'], 'Card 1, wave 1: #41');

  // Unreferenced filter chip keeps only unreferenced-symbol and orphan-module findings, sorted by pairId.
  get('.sh-pane-deadcode [data-cond="Unreferenced"]').click();
  assert.deepEqual(Array.from(w.document.querySelectorAll('.sh-pane-deadcode .sh-ssot-row'), el => el.dataset.pair), [orphan.pairId, unref.pairId]);
  act('open').click();
  assert.equal(act('file-queue').disabled, false);
  await post('file-queue', 'deadcode-file', [id, '--cards', '3', '--prio', 'P3', '--queue'], 'Card 3, wave 1: #42');
});
