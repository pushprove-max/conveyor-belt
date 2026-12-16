// SPDX-License-Identifier: Apache-2.0
// The command the Lanes panel offers for a lane with new files only (panels/lanes.js commandOf), called with plain
// data. A file of its own: Conveyor locks dashboard-logic.lanes.test.mjs as this card's proved failing test.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/panels/lanes.js', import.meta.url), 'utf8');
const parts = {}, noop = () => {};
vm.runInNewContext(src, { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; }, panel: noop } } });
const { commandOf, LAND, RESET } = parts['lanes-rules']();
const fast = (o) => ({ present: true, ahead: 2, dirty: 1, landing: { state: 'none' }, ...o });

// Bug it catches: one new file (dirty 1, tracked 0) hid land and reset, though lanehere (conveyor/lib/lane.sh)
// refuses a tracked change only, so the Board hid a command that would run.
test('commandOf: a new file alone keeps land and reset; a tracked change hides them', () => {
  assert.equal(commandOf('Fast lane', fast({ tracked: 0 })), LAND, 'land hidden by a new file');
  assert.equal(commandOf('Fast lane', fast({ tracked: 0, landing: { state: 'landed' } })), RESET, 'reset hidden by a new file');
  assert.equal(commandOf('Fast lane', fast({ tracked: 1 })), null, 'land offered with a tracked change');
});

// Bug it catches (h82a61f550031): an untracked or ignored file that main tracks blocks `lane fast reset`'s
// `checkout --no-overwrite-ignore -B`, so the Board offered a reset command that fails; land still runs.
test('commandOf: resetBlocked hides reset while keeping land', () => {
  assert.equal(commandOf('Fast lane', fast({ tracked: 0, resetBlocked: true, landing: { state: 'landed' } })), null, 'reset offered when an untracked file blocks checkout');
  assert.equal(commandOf('Fast lane', fast({ tracked: 0, resetBlocked: false, landing: { state: 'landed' } })), RESET, 'reset hidden when no untracked file collides with main');
  assert.equal(commandOf('Fast lane', fast({ tracked: 0, resetBlocked: true, landing: { state: 'none' } })), LAND, 'land hidden by a reset-only collision');
});
