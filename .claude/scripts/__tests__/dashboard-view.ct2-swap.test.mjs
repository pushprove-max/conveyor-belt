// SPDX-License-Identifier: Apache-2.0
// The swap (issue 2796): the Board's address, index.html, opens Control Tower v2 and nothing of the old Board. The
// page is started through its own scripts (boot's loader), as a browser loads it. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { boot, deliver, full, cases } from './dashboard-view.helpers.mjs';
import { CT, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// Bug it catches: index.html still the old masonry Board (its head header.top, the tab bar #tabs, the skip link to
// the panel grid and the head's link to account.html), or a v2 page on index.html whose scripts fail or whose brand
// link opens the temporary v2 page, which is deleted (a link to it by any path: v2.… or /v2.…). (v2 keeps the ids #grid and #stats for its own parts.)
test('index.html: the Board\'s address opens Control Tower v2 with its 8 destinations and none of the old Board', () => {
  const w = boot({ loader: true, page: 'index.html', tab: 'overview' });
  assert.deepEqual(w.scriptErrors, []);
  deliver(w, full());
  assert.ok(w.document.documentElement.classList.contains('ct'), `index.html's root class: ${w.document.documentElement.className}`);
  assert.deepEqual(Array.from(w.document.querySelectorAll('#top-nav [data-nav]'), (b) => b.dataset.nav), CT.DESTS.map((d) => d[0]));
  const brand = $(w, '.ct-brand');
  assert.deepEqual([brand.getAttribute('href'), brand.dataset.nav], ['index.html?tab=overview', 'live']);
  const old = ['header.top', '#tabs', 'a.skip[href="#grid"]', 'a[href*="account.html"]', 'a[href*="v2."]'].filter((s) => $(w, s));
  assert.deepEqual(old, [], `old Board parts on index.html: ${old.join(', ')}`);
});
