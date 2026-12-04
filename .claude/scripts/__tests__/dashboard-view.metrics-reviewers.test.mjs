// SPDX-License-Identifier: Apache-2.0
// The Metrics panel's Reviewers table: a row for each reviewer model and effort of the record's reviewerRates (the
// snapshot's, conveyor/lib/snapshot.sh reviewerrates()), with the figures as the part holds them. The tests use jsdom
// only (no browser). Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, panel, deliver, full, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const text = (el) => el.textContent.replace(/\s+/g, ' ').trim();
const table = (w) => panel(w, 'metrics').querySelector('table.metrics-reviewers');
const rowsOf = (w) => Array.from(table(w).querySelectorAll('tbody tr'), (tr) => [tr.dataset.key, ...Array.from(tr.children, text)]);

function data(rates) {
  const d = full();
  d.panels.metrics.data.records[0].reviewerRates = rates;
  // The pack names one reviewer model, so its row shows that display name (modelName()); the other shows its ID.
  d.panels.rules.data.prices = { ...d.panels.rules.data.prices, overrides: { 'claude-opus-5-5': { name: 'Opus 5.5' } } };
  return d;
}

const TWO = [
  { key: 'claude-opus-5-5/high', model: 'claude-opus-5-5', effort: 'high', reviews: 2, findings: 6, accepted: 3, declined: 2, outside: 1, declinedPct: 33, byKind: { 'rare case': 1, 'claim wrong': 2 } },
  { key: 'gpt-5.5-codex/', model: 'gpt-5.5-codex', effort: null, reviews: 1, findings: 0, accepted: 0, declined: 0, outside: 0, declinedPct: null, byKind: {} },
];

// Bug it catches: the Board had no view of the judge's rulings by reviewer, so a reviewer whose findings the judge
// mostly declines could not be seen. Each reviewer model is a row with its figures, its declined share and its kinds
// (most first); a share with no finding shows "—", never 0%.
test('metrics: the Reviewers table has a row for each reviewer model with the figures of reviewerRates', () => {
  const w = boot();
  deliver(w, data(TWO));
  assert.ok(table(w), `no Reviewers table in the Metrics panel for reviewerRates ${JSON.stringify(TWO)}`);
  // Bugs it catches: a title other than the mockup's, and a populated table that no longer says archived cards are
  // left out of its figures (reviewerrates() reads the live records only), so a user reads them as all-time counts.
  assert.equal(text(table(w).querySelector('caption')), 'Reviewers (30 days)', `the Reviewers caption for reviewerRates ${JSON.stringify(TWO)}`);
  assert.equal(text(table(w).querySelector('tfoot')), 'What the judge did with the findings of each reviewer. Archived cards are left out.',
    `the Reviewers footnote for reviewerRates ${JSON.stringify(TWO)}`);
  assert.deepEqual(Array.from(table(w).querySelectorAll('thead th'), text),
    ['Reviewer', 'Reviews', 'Findings', 'Accepted', 'Declined', 'Outside', 'Declined share', 'Declined by kind']);
  const rows = rowsOf(w);
  assert.equal(rows.length, 2, `two reviewer models give two rows: ${JSON.stringify(rows)}`);
  // Bug it catches: a row that showed another reviewer's name, or no effort, beside the right figures.
  assert.deepEqual(rows[0], ['reviewer:claude-opus-5-5/high', 'Opus 5.5 · high', '2', '6', '3', '2', '1', '33%', 'claim wrong 2, rare case 1'],
    `the first reviewer's row for ${JSON.stringify(TWO[0])}`);
  assert.deepEqual(rows[1], ['reviewer:gpt-5.5-codex/', 'gpt-5.5-codex', '1', '0', '0', '0', '0', '—', '—'],
    `the second reviewer's row (no effort, no display name) for ${JSON.stringify(TWO[1])}`);
  // The phone layout labels each figure from its column (the stylesheet's ::before reads data-label).
  assert.deepEqual(Array.from(table(w).querySelector('tbody tr').querySelectorAll('td'), (td) => td.dataset.label),
    ['Reviews', 'Findings', 'Accepted', 'Declined', 'Outside', 'Declined share', 'Declined by kind']);
});

// Bug it catches: an empty list (no judged review in 30 days) drew an empty table that reads as a failure to load,
// and a snapshot without reviewerRates (null, an older engine) drew a table of nothing.
test('metrics: the Reviewers table says when no review was judged, and is not drawn without reviewerRates', () => {
  const w = boot();
  deliver(w, data([]));
  assert.deepEqual(rowsOf(w), [['none', 'No review the judge ruled on in the last 30 days, archived cards left out.']], 'reviewerRates [] gives the one row that says so');
  const v = boot();
  deliver(v, data(null));
  assert.equal(table(v), null, 'reviewerRates null draws no Reviewers table');
});
