// SPDX-License-Identifier: Apache-2.0
// The command the Lanes panel offers for a lane (panels/lanes.js commandOf), called with plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/panels/lanes.js', import.meta.url), 'utf8');
const parts = {}, noop = () => {};
vm.runInNewContext(src, { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; }, panel: noop } } });
const { commandOf, MAKE, LAND, RESET, RESEARCH } = parts['lanes-rules']();
const fast = (o) => ({ present: true, ahead: 2, dirty: 0, landing: { state: 'none' }, ...o });

// Bug it catches: land and reset were offered while the Fast lane had files not committed, and lanehere
// (conveyor/lib/lane.sh) refuses either with a tracked change, so the command the Board gave failed.
test('commandOf: no land or reset while the Fast lane has files not committed', () => {
  assert.equal(commandOf('Fast lane', fast({ dirty: 1 })), null, 'land offered with a change not committed');
  assert.equal(commandOf('Fast lane', fast({ dirty: 1, landing: { state: 'landed' } })), null, 'reset offered with a change not committed');
  assert.equal(commandOf('Fast lane', fast({})), LAND, 'committed and ahead: land');
  assert.equal(commandOf('Fast lane', fast({ landing: { state: 'landed' } })), RESET, 'its card landed: reset');
  assert.equal(commandOf('Fast lane', fast({ dirty: null })), LAND, 'a count not read stops nothing');
  assert.equal(commandOf('Fast lane', { present: false, dirty: 3 }), MAKE, 'no worktree: make it');
  assert.equal(commandOf('Research lane', { present: false }), RESEARCH);
});
