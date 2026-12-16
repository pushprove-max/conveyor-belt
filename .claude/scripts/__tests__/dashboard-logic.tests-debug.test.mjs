// SPDX-License-Identifier: Apache-2.0
// The Tests panel's read of a debug run again a minute later (readDebug(), parts/tests-debug.js), run in a bare
// context with no page: its clock, its timers and GET debug are the test's own, and the Tests panel element is a plain
// object whose isConnected the test sets, as a tab switch takes the panel out of the page.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const flush = () => new Promise((done) => setImmediate(done));

// Bug it catches: after a switch to another tab, the minute timer still drew the Tests panel or re-armed itself every
// minute while Tests was off the page. Back on Tests, the panel's draw reads it again (or re-arms for the time left).
test('readDebug: no draw, no read and no minute timer while Tests is off the page, and reads again when back', async () => {
  let clock = 0, draws = 0, factory = null;
  const timers = [], reads = [];
  const c = vm.createContext({
    DASH_APP: { part: (n, f) => { if (n === 'tests-debug') factory = f; } },
    Date: { now: () => clock, parse: Date.parse },
    setTimeout: (f, ms) => { timers.push([f, ms]); },
    fetch: (url) => { reads.push(url); return Promise.resolve({ ok: true, json: () => Promise.resolve({ debuggers: [] }) }); },
  });
  c.window = c;
  vm.runInContext(readFileSync(new URL('../../dashboard/parts/tests-debug.js', import.meta.url), 'utf8'), c);
  const S = { d: { repo: 'o/r' }, el: { isConnected: true } }, round = { round: '0123456789ab', items: [{ id: 'abcdef012345', state: 'done' }] };
  // The panel's draw with the round's box shown: it reads the round again when its last read is a minute old.
  const draw = () => { draws += 1; api.readDebug(round); };
  const api = factory({ S, obj: (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null), draw });
  api.readDebug(round);
  await flush();
  assert.deepEqual([reads.length, draws, timers.length], [1, 1, 1]);
  S.el.isConnected = false;
  clock = 60000;
  timers.shift()[0]();
  await flush();
  assert.deepEqual([reads.length, draws], [1, 1], 'the timer drew and read the hidden Tests panel');
  assert.equal(timers.length, 0, 'the timer re-armed itself while Tests stayed off the page');
  S.el.isConnected = true;
  clock = 120000;
  draw();
  await flush();
  assert.deepEqual([reads.length, draws, timers.length], [2, 3, 1], 'back on the page, the panel draws and reads the stale round again');
});

// Bug it catches: a comparison reply arriving after leaving Tests still drew the detached panel (starting another
// comparison when the round's state had changed while busy) and armed a timer off the page.
test('readDebug: a reply arriving after leaving Tests does not draw, re-read or arm a timer', async () => {
  let clock = 0, draws = 0, factory = null, resolveFetch = null;
  const timers = [], reads = [];
  const c = vm.createContext({
    DASH_APP: { part: (n, f) => { if (n === 'tests-debug') factory = f; } },
    Date: { now: () => clock, parse: Date.parse },
    setTimeout: (f, ms) => { timers.push([f, ms]); },
    fetch: (url) => { reads.push(url); return new Promise((res) => { resolveFetch = res; }); },
  });
  c.window = c;
  vm.runInContext(readFileSync(new URL('../../dashboard/parts/tests-debug.js', import.meta.url), 'utf8'), c);
  const S = { d: { repo: 'o/r' }, el: { isConnected: true } }, round = { round: '0123456789ab', items: [{ id: 'abcdef012345', state: 'running' }] };
  const draw = () => { draws += 1; api.readDebug(round); };
  const api = factory({ S, obj: (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null), draw });
  api.readDebug(round);
  assert.equal(reads.length, 1);
  // State changes while the request is in flight, then user leaves Tests before the reply arrives.
  round.items[0].state = 'done';
  S.el.isConnected = false;
  resolveFetch({ ok: true, json: () => Promise.resolve({ debuggers: [] }) });
  await flush();
  assert.deepEqual([reads.length, draws, timers.length], [1, 0, 0], 'the off-page reply drew, re-read or armed a timer');
  // Returning to Tests draws and reads the changed state; returning before 60s on an unchanged round arms once for the time left.
  S.el.isConnected = true;
  draw();
  assert.equal(reads.length, 2, 'returning to Tests reads the changed round');
  S.el.isConnected = false;
  clock = 10000;
  resolveFetch({ ok: true, json: () => Promise.resolve({ debuggers: [] }) });
  await flush();
  assert.equal(timers.length, 0, 'off-page reply arms no timer');
  S.el.isConnected = true;
  clock = 25000;
  draw();
  assert.deepEqual([reads.length, timers.length, timers[0][1]], [2, 1, 35000], 'returning early re-arms one timer for the time left');
});
