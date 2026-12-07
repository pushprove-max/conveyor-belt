// SPDX-License-Identifier: Apache-2.0
// The Push & Checks part's head line of the last full test run (parts/board-push.js lastHead), called with plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/board-push.js', import.meta.url), 'utf8');
const parts = {};
const ctx = { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } } };
vm.runInNewContext(src, ctx);
const { lastHead } = parts['board-push']({ S: {} });

// Bug it catches: a pass its time limit stopped (state cut, fulltest.sh) fell through to "Did not run", though its
// reason says 2 of 5 cases ran.
test('lastHead: a cut run says it was cut short, with how many cases ran', () => {
  const reason = 'stopped at its time limit, 600 s, after 2 of 5 cases; 3 not run';
  const got = lastHead({ kind: 'run', state: 'cut', reason }, 'abc1234def', [], '');
  assert.equal(got, `Cut short on abc1234def: ${reason}, and Conveyor pushed nothing`);
  assert.equal(lastHead({ kind: 'run', state: 'error', reason: 'no worktree' }, 'abc1234def', [], ''), 'Did not run on abc1234def: no worktree');
});
