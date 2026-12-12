// SPDX-License-Identifier: Apache-2.0
// Plan's stage 5 Mockup control map (parts/plan-file.js controlsEl) drawn on the page: its refusals go through the
// Board's shared text part. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, settle, full, cases, $ } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const ID = '0123456789ab', A = 'a'.repeat(64);
const item = (at, more) => ({ at, title: `Issue ${at}`, body: '## Cause\nx\n\nBenefit: y.', ui: false, mockupLines: null, mockupRanges: null,
  batchMockup: 'ui', batchMockupSha: A, seen: 'none', section: null, approved: false, benefit: 'ok', ...more });
// The filing's refusal of @2's `Mockup lines:` line, which quotes the line as written, in backticks.
const NO = 'conveyor: planissues: issue 2: "Mockup lines: `M1-9`": "`M1-9`" is not M<a>-<b> or M<a>; nothing filed';
const PLAN = { id: ID, planRev: 3, cli: 'claude', model: 'claude-opus-5-5', effort: 'high', planusd: 5, state: 'done', run: 1,
  created: '2026-12-08T05:00:00Z', updated: '2026-12-08T05:01:00Z', reason: '', spent: 0.12,
  saved: { decision: true, filed: false, mockup: true, review: true }, mockups: [{ name: 'ui', sha256: A }],
  batch: [item(1), item(2, { ui: true, mockupLines: 'Mockup lines: `M1-9`', mockupRanges: NO })], filing: null };

// Bug it catches: the map's refusal chip was plain text, so a value the filing quotes in backticks showed its
// backticks, not a code span.
test('the Mockup control map shows a refused range line with its backticked value as a code span', async () => {
  const w = v2({ query: '?tab=plan' }), fetch = w.fetch;
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([PLAN]) });
  w.fetch = (url, opt) => {
    if (opt || !/^plan\/mockup\?/.test(url)) return fetch(url, opt);
    const source = /&source=1$/.test(url);
    return Promise.resolve({ ok: true, status: 200, headers: new w.Headers({ 'Content-Type': `text/${source ? 'plain' : 'html'}; charset=utf-8` }),
      text: () => Promise.resolve(source ? '<p>a</p>\n<button>Start</button>' : '<p>Text</p>') });
  };
  deliver(w, full());
  await settle(); await settle();
  $(w, '.plan-resume-row .btn').click();
  $(w, '#plan-stage-5').click();
  for (let i = 0; i < 4; i++) await settle();
  const chip = Array.from(w.document.querySelectorAll('.plan-file-controls .chip')).find((c) => c.textContent.startsWith('The filing will refuse @2'));
  assert.ok(chip, 'the refusal chip shows');
  assert.ok(!chip.textContent.includes('`'), `no literal backtick: ${chip.textContent}`);
  assert.equal(chip.querySelector('code, .why-code').textContent, 'M1-9');
});
