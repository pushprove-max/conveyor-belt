// SPDX-License-Identifier: Apache-2.0
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

test('Cost keeps the card total separate and never counts an unpriced session as free', () => {
  const context = { window: { DASH_APP: { panel() {} } } };
  vm.runInNewContext(readFileSync(new URL('../../dashboard/panels/cost.js', import.meta.url), 'utf8'), context);
  const cards = { todayTokens: 90, todayUsd: 2 };
  const sessions = { outside: { Foreman: { tokens: 20, usd: 1 } }, buildCosts: [
    { Plans: { tokens: 5, usd: 1 }, 'Self-heals': { tokens: 2, usd: 1 },
      'Research reviews': { tokens: 7, usd: 2 }, 'Compare readings': { tokens: 1, usd: 1 } },
    { Plans: { tokens: 4, usd: 2 }, 'Self-heals': { tokens: 1, usd: 0 },
      'Research reviews': { tokens: 3, usd: 1 }, 'Compare readings': { tokens: 0, usd: 0 } },
  ] };
  const rows = context.sessionCosts(cards, sessions);
  assert.equal(rows.find(([name]) => name === 'Plans')[1].tokens, 9);
  assert.equal(rows[0][1].usd, 2);
  assert.equal(rows.at(-1)[1].usd, 11);
  assert.equal(rows.at(-1)[1].tokens, 133);
  // A step without a price made the partial card subtotal look complete in both rows.
  const partial = context.sessionCosts({ ...cards, todayLeftOut: 1 }, sessions);
  assert.equal(partial[0][1].usd, null);
  assert.equal(partial.at(-1)[1].usd, null);
  sessions.buildCosts[0].Plans.usd = null;
  assert.equal(context.sessionCosts(cards, sessions).at(-1)[1].usd, null);
  // A missing build snapshot used to look like zero spend.
  sessions.buildCosts[0] = null;
  const missing = context.sessionCosts(cards, sessions);
  assert.equal(missing.at(-1)[1].tokens, null);
  assert.equal(missing.at(-2)[1].missing, true);
  // An unmetered lane used to replace the warning about unread sessions.
  const warnings = context.sessionWarnings({ Lanes: { unmetered: true }, Foreman: { partial: true } });
  assert.equal(warnings.length, 2);
  assert.match(warnings.join(' '), /OpenCode/);
  assert.match(warnings.join(' '), /could not read all Claude or Codex sessions/);
});
