// SPDX-License-Identifier: Apache-2.0
// The timeline's rules of parts/app-track.js that use nothing of the page (window.DASH_TRACK_RULES), with no page.
// What the page does with them: dashboard-view.ct2-timeline.test.mjs.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { test } from 'node:test';

const SRC = fs.readFileSync(new URL('../../dashboard/parts/app-track.js', import.meta.url), 'utf8');
// Given on a window of its own, with a DASH_APP that hands the part nothing, so no global is left set.
const T = (() => { const win = { DASH_APP: { core: () => {} } }; new Function('window', SRC)(win); return win.DASH_TRACK_RULES; })();

// Bug it catches: a fix after the waits before a Land step was named for the "between steps" row before it (no
// cause, so a plain "Fix 1"), not for the tests that passed before main moved; and odd data (no records, a first
// record, a record that is not an object) that throws.
test('stepBefore: the record before, read past "between steps" rows; { name: "" } when none', () => {
  const all = [{ name: 'tests passed' }, { name: 'between steps', waits: [{ name: 'turn', sec: 9 }] }, { name: 'between steps' }, { name: 'fix 1' }];
  assert.equal(T.stepBefore(all, 3).name, 'tests passed', `the step before fix 1 of ${JSON.stringify(all)}`);
  assert.equal(T.stepBefore(all, 1).name, 'tests passed', 'no wait row before it: the record just before');
  assert.deepEqual(T.stepBefore(all, 0), { name: '' }, 'the first record has none');
  assert.deepEqual(T.stepBefore([{ name: 'between steps' }, { name: 'fix 1' }], 1), { name: '' }, 'only wait rows before it');
  assert.equal(T.stepBefore([{ name: 'lint' }, null, 'x', { name: 'fix 1' }], 3).name, 'lint', 'a record that is not an object is passed over');
  assert.deepEqual(T.stepBefore(undefined, 2), { name: '' }, 'no records');
});
