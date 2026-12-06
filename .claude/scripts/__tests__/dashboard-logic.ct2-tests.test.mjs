// SPDX-License-Identifier: Apache-2.0
// The Tests page's rules that use no page (parts/tests-runs.js, window.DASH_TESTS_RULES), called with plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/tests-runs.js', import.meta.url), 'utf8');
const ctx = { window: {} };
vm.runInNewContext(src, ctx);
// Its result copied into this realm: an object of the vm's realm has another Object.prototype, so deepEqual refuses it.
const releaseLine = (r, at) => { const o = ctx.window.DASH_TESTS_RULES.releaseLine(r, at, NOW); return o && { ...o }; };
const NOW = Date.parse('2026-12-06T12:00:00Z'), DAY = 86400000;
const RT = { files: 5, lastWhole: '(the caller parses it)', staleDays: 14 };

// Bug it catches: the Release Tier's line not a warning when the last whole run is over staleDays old or missing, a
// warning for a recent run, or a line drawn for a snapshot with no releaseTier (a project with no Card Spine).
test('releaseLine: warns past staleDays and with no whole run, not for a recent run, none with no releaseTier', () => {
  assert.deepEqual(releaseLine(RT, NOW - 20 * DAY), { files: 5, at: NOW - 20 * DAY, warn: true });
  assert.deepEqual(releaseLine(RT, NOW - 2 * DAY), { files: 5, at: NOW - 2 * DAY, warn: false });
  assert.deepEqual(releaseLine(RT, null), { files: 5, at: null, warn: true });
  assert.equal(releaseLine(undefined, null), null);
});

// Bug it catches: the Card Spine warning missing while the Spine is set and Skip the Test step is on (runs false), or
// drawn when cards do run it, when the Spine is not set (no file to skip), or for an older engine's part with no spine.
test('spineOff: the warning only for a Spine with a file and runs false', () => {
  const S = ctx.window.DASH_TESTS_RULES.spineOff, one = [{ file: 'a.test.sh', sec: 3 }];
  assert.equal(S({ files: one, runs: false }), 'The Spine is set, but cards do not run it: Skip the Test step is on');
  assert.equal(S({ files: one, runs: true }), null);
  assert.equal(S({ files: [], runs: false }), null);
  assert.equal(S(undefined), null);
});
