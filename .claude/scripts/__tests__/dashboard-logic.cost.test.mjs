// SPDX-License-Identifier: Apache-2.0
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const context = { window: { DASH_APP: { panel(panel) { this.cost = panel; } } } };
vm.runInNewContext(readFileSync(new URL('../../dashboard/panels/cost.js', import.meta.url), 'utf8'), context);

test('Cost hides an idle machine but keeps a zero-dollar request on its named machine', () => {
  const sessions = { machine: 'board-01', todayRequests: 0, todayUsd: 0, weekUsd: 0, todayComplete: true };
  const cards = { ...sessions, perCard: [] };
  assert.equal(context.sessionToday(sessions), '');
  sessions.todayRequests = 1;
  assert.equal(context.sessionToday(sessions), 'Every session on board-01 today');
  assert.equal(context.window.DASH_APP.cost.isEmpty({ sessions, cards }), false);
  assert.match(context.sessionToday({ ...sessions, todayRequests: null }), /could not read/);
});

test('Cost showed landed and retried cards in grey and blocked cards as warnings', () => {
  assert.deepEqual([...context.costChip('landed')], ['Landed', 'ok']);
  assert.deepEqual([...context.costChip('blocked')], ['Blocked', 'bad']);
  assert.deepEqual([...context.costChip('retried')], ['Retried', 'warn']);
});

test('the no-retry share was green even when every landed card needed a retry', () => {
  const rate = (firstTry) => [...context.noRetryShare({ landed: 3, firstTry })];
  assert.deepEqual(rate(0), ['0%', 'warn']);
  assert.deepEqual(rate(2), ['67%', 'info']);
  assert.deepEqual(rate(3), ['100%', 'ok']);
  assert.equal(context.noRetryShare({ landed: 0, firstTry: 0 }), null);
});

test('Replay compares both costs on one scale and never claims savings against a zero or unknown price', () => {
  const last = { agree: 42, findings: 46, recordedUsd: 2, usd: 0.5 };
  assert.deepEqual({ ...context.replayFigures(last) }, { agreement: 91, change: -75, scale: 2 });
  assert.equal(context.replayFigures({ ...last, recordedUsd: 0 }).change, null);
  assert.equal(context.replayFigures({ ...last, usd: null }).change, null);
  assert.equal(context.replayFigures({ ...last, findings: 0 }).agreement, null);
});

test('Cost keeps the card total separate and never counts an unpriced session as free', () => {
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
