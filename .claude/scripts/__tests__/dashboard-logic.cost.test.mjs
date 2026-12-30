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

test('Cost keeps known spend when calls lack a price, includes Test actions and 7 days, and warns on partial reads', () => {
  // Bug it catches (#4638): unpriced calls or missing snapshots wiped known totals, Test actions were omitted, and
  // the obsolete unmetered warning hid unreadable lane reads.
  const cards = { todayTokens: 90, todayUsd: 2, weekTokens: 300, weekUsd: 10 };
  const sessions = {
    outside: { Foreman: { tokens: 20, usd: 1, leftOut: 0, partial: false }, Lanes: { tokens: 10, usd: 3, leftOut: 1, partial: false } },
    outsideWeek: { Foreman: { tokens: 50, usd: 4, leftOut: 0, partial: false }, Lanes: { tokens: 40, usd: 8, leftOut: 1, partial: false } },
    buildCosts: [
      { Plans: { tokens: 5, usd: 1 }, 'Self-heals': { tokens: 2, usd: 1 },
        'Research reviews': { tokens: 7, usd: 2 }, 'Compare readings': { tokens: 1, usd: 1 }, 'Test actions': { tokens: 3, usd: 0.5 } },
      { Plans: { tokens: 4, usd: 2 }, 'Self-heals': { tokens: 1, usd: 0 },
        'Research reviews': { tokens: 3, usd: 1 }, 'Compare readings': { tokens: 0, usd: 0 }, 'Test actions': { tokens: 2, usd: 0.25 } },
    ],
    buildCostsWeek: [
      { Plans: { tokens: 10, usd: 2 }, 'Self-heals': { tokens: 4, usd: 2 },
        'Research reviews': { tokens: 9, usd: 3 }, 'Compare readings': { tokens: 1, usd: 1 }, 'Test actions': { tokens: 5, usd: 1 } },
      { Plans: { tokens: 6, usd: 3 }, 'Self-heals': { tokens: 2, usd: 1 },
        'Research reviews': { tokens: 5, usd: 2 }, 'Compare readings': { tokens: 0, usd: 0 }, 'Test actions': { tokens: 3, usd: 0.5 } },
    ],
  };
  const rows = context.sessionCosts(cards, sessions);
  assert.equal(rows.find(([name]) => name === 'Plans')[1].tokens, 9);
  assert.equal(rows.find(([name]) => name === 'Test actions')[1].usd, 0.75);
  assert.equal(rows[0][1].usd, 2);
  assert.equal(rows.at(-1)[1].usd, 14.75);
  assert.equal(rows.at(-1)[1].tokens, 148);
  assert.equal(rows.at(-1)[1].leftOut, 1);
  assert.equal(rows.at(-1)[1].week.usd, 37.5);
  // A step without a price keeps the known sum and counts leftOut.
  const partial = context.sessionCosts({ ...cards, todayLeftOut: 1 }, sessions);
  assert.equal(partial[0][1].usd, 2);
  assert.equal(partial[0][1].leftOut, 1);
  assert.equal(partial.at(-1)[1].usd, 14.75);
  assert.equal(partial.at(-1)[1].leftOut, 2);
  // An unpriced Plans entry keeps the other parts' sum and adds to leftOut.
  sessions.buildCosts[0].Plans.usd = null;
  const unp = context.sessionCosts(cards, sessions);
  assert.equal(unp.at(-1)[1].usd, 13.75);
  assert.equal(unp.at(-1)[1].leftOut, 2);
  // A missing build snapshot marks only that row missing without clearing known spend.
  sessions.buildCosts[0] = null;
  const missing = context.sessionCosts(cards, sessions);
  assert.equal(missing.find(([name]) => name === 'Plans')[1].missing, true);
  assert.equal(missing.at(-1)[1].usd, 9.25);
  // Partial warnings cover both Lanes and Foreman without the obsolete unmetered text.
  const warnings = context.sessionWarnings({ Lanes: { partial: true }, Foreman: { partial: true } });
  assert.equal(warnings.length, 2);
  assert.match(warnings.join(' '), /lane sessions/);
  assert.match(warnings.join(' '), /Claude or Codex sessions/);
  // Bug it catches (E8): unread entries returned 0 tokens instead of null, and missing host kinds added 5 to leftOut.
  const unread = context.sumKind([{ tokens: null, usd: null, leftOut: 1 }]);
  assert.equal(unread.tokens, null);
  assert.equal(unread.usd, null);
  assert.equal(unread.leftOut, 1);
  const noBuild = context.sessionCosts(cards, { buildCosts: [null] });
  assert.equal(noBuild.at(-1)[1].leftOut, 0);
});
