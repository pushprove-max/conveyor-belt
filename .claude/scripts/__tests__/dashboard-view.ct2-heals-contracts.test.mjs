// SPDX-License-Identifier: Apache-2.0
// Contract Drift pane in the Code Audits hub (parts/heals-contracts.js, panels/index.js):
// verifies shared registry loading, condition filter chips, Producer and Consumer quotes,
// and that both File held and File & queue submit through the registered contract-audit actions.
import assert from 'node:assert/strict';
import { cases, full, settle } from './dashboard-view.helpers.mjs';
import { live, snap } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const id = '0123456789ab';
const finding = (det, condition, cardN) => ({
  pairId: det + ':' + String(cardN).repeat(16), condition, cardN, scanId: id,
  kind: det === 'cli-flag-drift' ? 'CLI flag' : det === 'payload-key-drift' ? 'JSON payload' : 'Env/config',
  fix: 'ALIGN-CONSUMER',
  summary: `Drift ${det} ${cardN}`,
  mismatch: `Mismatch for ${det}`,
  impact: `Impact for ${det}`,
  producer: { path: `srv/p${cardN}.py`, startLine: 1, endLine: 2, quote: `producer_${cardN} = "ok"` },
  consumer: { path: `web/c${cardN}.py`, startLine: 4, endLine: 4, quote: `consumer_${cardN}()` },
  card: { title: `Align ${det}`, body: `Align both sides.\n\n## Done when\n- Add focused cross-boundary test.` },
});
const snapshot = (contracts) => {
  const data = full();
  data.panels.declined.data.heals = [{ repo: 'sample', entries: [], dropped: [], areas: [], contracts }];
  return data;
};

// Bug it catches: heals-contracts.js missing from DASH_CODE_AUDITS/DASH_PARTS, missing Producer/Consumer quotes,
// broken condition chips, or File held / File & queue missing or submitting under the wrong action prefix.
test('Contract Drift loads from shared registry, shows Producer/Consumer quotes, and routes controls to contract-audit', async () => {
  const w = live({ query: '?tab=selfheals&view=contracts&project=sample' }, snapshot({ open: [] }));
  const get = (selector) => w.document.querySelector(selector);
  const act = (name) => get(`[data-act="contract-${name}"]`);
  const badge = () => get('#subribbon [data-sub="audits"] .sub-count').textContent;
  const pillBadge = () => get('.sh-audits-hub [data-audit="contracts"] .chip').textContent;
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

  // Legacy ?view=contracts resolves into Code Audits hub via shared DASH_CODE_AUDITS registry.
  const u = new URL(w.location.href);
  assert.equal(u.searchParams.get('view'), 'audits');
  assert.equal(u.searchParams.get('audit'), 'contracts');
  assert.equal(get('.sh-audits-hub [data-audit="contracts"]').getAttribute('aria-selected'), 'true');
  assert.equal(get('.sh-pane-contracts').hidden, false);

  await post('run', 'contract-audit', [], id);
  w.ACT_FEEDBACK.clear('contract-audit:sample:start');
  snap(w, snapshot({ run: { id, state: 'running' } }));
  assert.equal(badge(), 'LIVE');
  assert.equal(pillBadge(), 'LIVE');
  await post('stop', 'contract-audit-stop', [id], id);

  const breaks = finding('cli-flag-drift', 'Breaks call', 1);
  const missing = finding('payload-key-drift', 'Missing requirement', 2);
  const incompat = finding('env-name-drift', 'Incompatible response', 3);
  snap(w, snapshot({ run: { id, state: 'done' }, open: [breaks, missing, incompat], filed: [], dismissed: [] }));
  assert.equal(badge(), '3');
  assert.equal(pillBadge(), '3');

  get('.sh-pane-contracts [data-cond="Breaks call"]').click();
  assert.deepEqual(Array.from(w.document.querySelectorAll('.sh-pane-contracts .sh-ssot-row'), el => el.dataset.pair), [breaks.pairId]);
  const detailText = get('.sh-pane-contracts .sh-ssot-detail').textContent;
  assert.match(detailText, /Mismatch: Mismatch for cli-flag-drift/);
  assert.match(detailText, /Impact: Impact for cli-flag-drift/);
  assert.match(detailText, /Producer.*producer_1 = "ok".*Consumer.*consumer_1\(\)/s);

  act('open').click();
  assert.equal(act('file-held').disabled, false);
  assert.equal(act('file-queue').disabled, false);
  await post('file-held', 'contract-file', [id, '--cards', '1', '--prio', 'P1', '--held'], 'Card 1, wave 1: #51');

  get('.sh-pane-contracts [data-cond="Incompatible response"]').click();
  assert.deepEqual(Array.from(w.document.querySelectorAll('.sh-pane-contracts .sh-ssot-row'), el => el.dataset.pair), [incompat.pairId]);
  act('open').click();
  assert.equal(act('file-queue').disabled, false);
  await post('file-queue', 'contract-file', [id, '--cards', '3', '--prio', 'P2', '--queue'], 'Card 3, wave 1: #52');
});
