// SPDX-License-Identifier: Apache-2.0
// The Declined panel's expiry rules as the Board reads them (panels/declined.js expired, nextLeave), called with plain
// data and a time.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/panels/declined.js', import.meta.url), 'utf8');
const parts = {}, noop = () => {};
vm.runInNewContext(src, { window: { DASH_APP: { text: {}, part: (name, fn) => { parts[name] = fn; }, panel: noop, use: () => ({}) } } });
const { expired, nextLeave } = parts['declined-rules']();
const DAY = 86400000, T = Date.parse('2026-11-09T17:00:00Z');
const at = (ms) => ({ time: new Date(ms).toISOString() });

// Bug it catches: the rule read the page's clock itself, so whether a line was still open could not be told for a
// time given, and a line that leaves at a set time was not found before it left.
test('expired and nextLeave: a line leaves 7 days after its time, and the next to leave is the soonest still in', () => {
  assert.equal(expired(at(T - 7 * DAY), T), true, 'at 7 days it has left');
  assert.equal(expired(at(T - 7 * DAY + 1), T), false, 'a millisecond before, it is in');
  assert.equal(expired({ time: 'not a time' }, T), false, 'a line with no readable time stays');
  assert.equal(nextLeave([at(T - DAY), at(T - 6 * DAY), at(T - 8 * DAY), { time: null }], T), T + DAY, 'the soonest of the lines still in');
  assert.equal(nextLeave([at(T - 8 * DAY)], T), null, 'none left to leave');
});
