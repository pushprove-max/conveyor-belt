// SPDX-License-Identifier: Apache-2.0
// Restore default layout in Preferences on Control Tower v2's page (index.html) after another Board tab changed the
// choices kept in the same store (parts/app-layout.js reset() and save()). Its own file: the layout cases are in
// dashboard-view.ct2-layout.test.mjs. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { STORE, saved, settle, cases } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const pick = (w, name, value) => {
  $(w, '#customize-open').click();
  const r = $(w, `#customize input[name="choice-${name}"][value="${value}"]`);
  r.checked = true;
  r.dispatchEvent(new w.Event('change', { bubbles: true }));
};

// Bug it catches: Restore in a tab that still had the defaults kept the 24-hour Time and dd/mm/yyyy Date another tab had
// set (save() kept a stored value this tab had not changed), and the server kept that tab's 24-hour Time. Each jsdom
// page has its own store: the copy stands in for the one store both tabs read.
test('Restore default layout puts back the choices another tab made', async () => {
  const one = v2(), two = v2();
  pick(one, 'time', '24-hour');
  pick(one, 'date', 'dd/mm/yyyy');
  two.localStorage.setItem(STORE, one.localStorage.getItem(STORE));
  $(two, '#customize-open').click();
  $(two, '#restore-layout').click();
  await settle();
  assert.deepEqual([saved(two).time, saved(two).date], ['12-hour', 'mm/dd/yyyy'], 'the stored choices are the defaults');
  assert.deepEqual(two.posts, [{ url: 'time', body: { time: '12-hour' } }], 'the default Time goes to the server');
});
