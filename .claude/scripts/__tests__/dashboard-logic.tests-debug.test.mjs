// SPDX-License-Identifier: Apache-2.0
// The Tests panel's read of a debug run again a minute later (readDebug(), parts/tests-debug.js), run in a bare
// context with no page: its clock, its timers and GET debug are the test's own, and the Tests panel element is a plain
// object whose isConnected the test sets, as a tab switch takes the panel out of the page.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const flush = () => new Promise((done) => setImmediate(done));

// Bug it catches: after a switch to another tab, the minute timer still drew the Tests panel, which read GET debug
// again and set another timer, each minute while Tests was hidden. Back on Tests, the next minute reads it again.
test('readDebug: no draw and no read each minute while the Tests panel is off the page, and one again when it is back', async () => {
  let clock = 0, draws = 0, factory = null;
  const timers = [], reads = [];
  const c = vm.createContext({
    DASH_APP: { part: (n, f) => { if (n === 'tests-debug') factory = f; } },
    Date: { now: () => clock, parse: Date.parse },
    setTimeout: (f) => { timers.push(f); },
    fetch: (url) => { reads.push(url); return Promise.resolve({ ok: true, json: () => Promise.resolve({ debuggers: [] }) }); },
  });
  c.window = c;
  vm.runInContext(readFileSync(new URL('../../dashboard/parts/tests-debug.js', import.meta.url), 'utf8'), c);
  const S = { d: { repo: 'o/r' }, el: { isConnected: true } }, round = { round: '0123456789ab', items: [{ id: 'abcdef012345', state: 'done' }] };
  // The panel's draw with the round's box shown: it reads the round again when its last read is a minute old.
  const api = factory({ S, obj: (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null), draw: () => { draws += 1; api.readDebug(round); } });
  api.readDebug(round);
  await flush();
  assert.deepEqual([reads.length, draws, timers.length], [1, 1, 1]);
  S.el.isConnected = false;
  clock = 60000;
  timers.shift()();
  await flush();
  assert.deepEqual([reads.length, draws], [1, 1], 'the timer drew and read the hidden Tests panel');
  assert.equal(timers.length, 1, 'no timer is left to read it again once it is back');
  S.el.isConnected = true;
  clock = 120000;
  timers.shift()();
  await flush();
  assert.deepEqual([reads.length, draws], [2, 3], 'back on the page, the round is not read again');
});
