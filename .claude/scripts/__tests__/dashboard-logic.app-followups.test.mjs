// SPDX-License-Identifier: Apache-2.0
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

test('merging cards keeps a waiting P0 before ready P1 and P2 issues in Builds next', () => {
  const ctx = {};
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/app-followups.js', import.meta.url), 'utf8'), ctx);
  const issues = [{ issue: 24, waitsFor: [20] }, { issue: 20, pick: 1 }, { issue: 22, pick: 2 }];
  const rows = ctx.DASH_FOLLOWUPS.pickRows(issues, [{ card: 'C', pick: 0 }], [], []);
  assert.deepEqual(Array.from(rows, (x) => x.issue ?? x.card), ['C', 24, 20, 22]);
});
