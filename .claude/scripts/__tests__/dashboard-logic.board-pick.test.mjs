// SPDX-License-Identifier: Apache-2.0
// The Board's pick state after a Run the host took and Start now's line (parts/board-cards.js pickState, nowSaid), on
// plain data: the part runs with stand-ins for the parts it is given, so no page is needed.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/board-cards.js', import.meta.url), 'utf8');
const parts = {};
vm.runInNewContext(src, { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } } });
const issues = (xs) => (Array.isArray(xs) ? xs : []);
const num = (x) => (typeof x === 'number' && Number.isFinite(x) ? x : null);

// The part on a project's data (d) and the control record the host just answered (ctl).
function picking(d, ctl) {
  const S = { d, ctl, ctx: { machineState: () => 'running', pausedSaid: (st) => (st === 'running' ? null : `${st}.`) } };
  const own = (x) => ({ building: issues(x.building), review: issues(x.review) });
  return parts['board-cards']({ S, issues, num, ownCols: own, ctl: () => S.ctl || d.control });
}

// Bug it catches: a Run with a daily limit or guard that Rules saved after the snapshot showed Running ($95 spent, the
// limit raised from $50 to $100: the picker still holds at $90), or the snapshot's old pause. The snapshot's runState
// is of its own record's limits, so with others the state is resuming until the next snapshot.
test('pickState: a Run with limits the snapshot did not judge is resuming, not running or paused', () => {
  const d = { repo: 'r', control: { mode: 'pause', guard: 50, rules: { dayusd: 50 } }, state: 'paused', runState: 'paused by daily limit', todayUsd: 95 };
  const day = picking(d, { mode: 'run', guard: 50, rules: { dayusd: 100 } }).pickState();
  assert.equal(day.st, 'resuming', 'a raised daily limit');
  assert.match(day.why, /checks the weekly-limit guard and the daily limit at the next pick/);
  assert.equal(picking({ ...d, runState: 'paused by guard' }, { mode: 'run', guard: 60, rules: { dayusd: 50 } }).pickState().st, 'resuming', 'a moved guard');
  assert.equal(picking({ ...d, runState: 'running' }, { mode: 'run', guard: 50, rules: { dayusd: 10 } }).pickState().st, 'resuming', 'a lowered limit');
  assert.equal(picking(d, { mode: 'run', guard: 50, rules: { dayusd: 50 } }).pickState().st, 'paused by daily limit', 'the same limits keep the engine state');
});

// Bug it catches: with nowMax Start now cards beyond the cap, Start now said the issue waits for a free slot under the
// cap, while nowroom() (lib/control.sh) starts it at the next pick under a cap Rules raised since the snapshot (five
// cards, the cap raised from two to six). The line says that a free slot now starts it at the next pick, and the
// other way it starts.
test('nowSaid: with nowMax Start now cards beyond the cap, the line never says the issue waits', () => {
  const now = { beyond: 'control now' }, d = { repo: 'r', loop: true, state: 'running', control: { mode: 'run' }, nowMax: 3, guard: null };
  const full = picking({ ...d, building: [{}, {}, now, now], review: [now] }, null).nowSaid('7');
  assert.match(full, /When a slot under the cap is free now, as after you raise Cards at once, that is the next pick\./);
  assert.match(full, /Else it starts beyond the cap at the first pick after one of those cards ends\.$/);
});
