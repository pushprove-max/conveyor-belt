// SPDX-License-Identifier: Apache-2.0
// The command the Lanes panel offers for a lane (panels/lanes.js commandOf), called with plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/panels/lanes.js', import.meta.url), 'utf8');
const parts = {}, noop = () => {};
vm.runInNewContext(src, { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; }, panel: noop } } });
const { laneStatus, commandOf, canOpenTerminal, laneHref, MAKE, LAND, RESET, RESEARCH } = parts['lanes-rules']();
const fast = (o) => ({ present: true, ahead: 2, dirty: 0, landing: { state: 'none' }, ...o });

test('Commits ahead do not replace the lane activity chip or hide unread changes', () => {
  const idle = laneStatus(fast({ subject: 'Ready to land' }));
  assert.equal(idle.word, 'Idle');
  assert.equal(idle.detail, 'Ready to land');
  assert.equal(laneStatus(fast({ dirty: null })).word, 'Change not read');
  assert.equal(laneStatus(fast({ dirty: 1 })).word, 'Not committed');
  assert.equal(laneStatus(fast({ dirty: 1, run: { active: true } })).word, 'Working');
});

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

// Bug it catches: Open in Terminal appeared for missing worktrees or disabled terminals, or hid when a Fast lane
// or Research lane worktree was present with terminals enabled, or built the wrong /terminal deep-link href.
test('canOpenTerminal and laneHref: support present Fast and Research lanes while terminals are enabled', () => {
  assert.equal(canOpenTerminal('Fast lane', fast({}), true), true);
  assert.equal(canOpenTerminal('Research lane', fast({}), true), true);
  assert.equal(canOpenTerminal('Fast lane', fast({}), false), false);
  assert.equal(canOpenTerminal('Research lane', fast({}), false), false);
  assert.equal(canOpenTerminal('Fast lane', { present: false }, true), false);
  assert.equal(canOpenTerminal('Research lane', { present: false }, true), false);
  assert.equal(canOpenTerminal('Fast lane', null, true), false);
  assert.equal(canOpenTerminal('Research lane', null, true), false);
  assert.equal(canOpenTerminal('Other lane', fast({}), true), false);
  assert.equal(laneHref('Fast lane', 'my/repo'), '/terminal?open=lane-fast&repo=my%2Frepo');
  assert.equal(laneHref('Research lane', 'my/repo'), '/terminal?open=lane-research&repo=my%2Frepo');
});
