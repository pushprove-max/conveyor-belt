// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's page (parts/heals-page.js) and its batch sheet (parts/heals-sheet.js): the area card's age bar
// with a Self-heals expiry under 3 days, the tab's count kept for the whole part while the panel counts the project
// Show picks, the focus after the sheet's Add, and a sheet of a project Show no longer shows. No other file owns these.
// Shared setup: dashboard-view.helpers.mjs (the snapshot) and dashboard-view.ct2-helpers.mjs (the page, two projects).
import assert from 'node:assert/strict';
import { T0, deliver, settle, cases } from './dashboard-view.helpers.mjs';
import { v2, two } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const HOUR = 3600000;
// An entry of project repo and area, last seen ago ms before the snapshot.
const ENTRY = (repo, id, area, ago) => ({ repo, id, area, effect: 'self-heals', heal: 'wait', why: 'w', time: new Date(T0 - ago).toISOString(), finding: `[P2] src/${id}.js:4 the ${id} row lags` });
const LIST = (repo, days, entries) => ({ repo, repoUrl: `https://github.com/example/${repo}`, sorted: null, days, areas: [], dropped: [], entries, docs: { areas: [], entries: [] } });
// sample: an entry stays 1 day unseen; two board entries 2 and 20 hours old, and one engine entry. widgetshop: one entry.
const HEALS = () => [LIST('sample', 1, [ENTRY('sample', 'a1', 'area:board', 2 * HOUR), ENTRY('sample', 'a2', 'area:board', 20 * HOUR), ENTRY('sample', 'a3', 'area:engine', HOUR)]),
  LIST('widgetshop', 30, [ENTRY('widgetshop', 'b1', 'area:board', HOUR)])];
function show(query = '?tab=selfheals') {
  const w = v2({ query }), d = two();
  d.panels.declined.data.heals = HEALS();
  deliver(w, d);
  return w;
}
const card = (w, repo, area) => Array.from(w.document.querySelectorAll('.sh-area')).find((c) => c.dataset.area === area && c.querySelector(`.project-tag[data-project="${repo}"]`));

// Bug it catches: with the expiry at 1 day the parts ended at 1 and 2 days, so every live entry (healsexpiry() takes
// it off at 1 day) fell in the first part, and "leaving soon" stayed empty even for an entry 20 hours old.
test('Age bar: with an entry staying 1 day, an entry 20 hours old is in the leaving-soon part', () => {
  const bar = card(show(), 'sample', 'area:board').querySelector('.sh-age');
  assert.equal(bar.getAttribute('aria-label'), 'Age: 1 of 0–8 hours, 0 of 8–16 hours, 1 of 16 hours or more, leaving soon');
});

// Bug it catches: the count kept one data object, so the panel's count of the copy cut to one project put out the tab
// mark's count of the whole part, and the next feed event counted the same unchanged entries again.
test('Count: the panel counting a project\'s copy does not make the tab mark count the whole part again', () => {
  const w = show();
  // The part as the page registered it is not reachable from here; use() gives the same count, kept in the part file.
  const mod = w.DASH_APP.use('heals-page', {});
  let reads = 0;
  const lists = HEALS(), raw = { get heals() { reads += 1; return lists; } };
  assert.equal(mod.attention(raw), 4);
  assert.equal(mod.count({ heals: [lists[1]] }), 1);
  assert.equal(mod.attention(raw), 4);
  assert.equal(reads, 1, 'the whole part was counted again after the panel counted the project copy');
});

// Bug it catches: Add leaves the add list with its entry and nothing took the focus, so it fell to the page's body
// and a keyboard user had to tab back into the sheet.
test('Batch sheet: after Add, the focus is on the added entry\'s check box', async () => {
  const w = show(), doc = w.document;
  card(w, 'sample', 'area:board').querySelector('.sh-area-batch').click();
  await settle();
  doc.querySelector('.sh-sheet [data-act="sheet-more"]').click();
  await settle();
  const add = doc.querySelector('.sh-sheet [data-act="sheet-add"]');
  add.focus(); add.click();
  await settle();
  assert.equal(doc.activeElement && doc.activeElement.dataset.focus, 'keep:sample:a3');
});

// Bug it catches: an address that keeps the open sheet while Show picks another project (Back or Forward to it) left
// the first project's sheet drawn, with none of its entries, over the list of the project picked.
test('Batch sheet: Show at another project with the sheet still in the address ends the sheet', async () => {
  const w = show(), doc = w.document;
  card(w, 'sample', 'area:board').querySelector('.sh-area-batch').click();
  await settle();
  const sheet = new URL(w.location.href).searchParams.get('sheet');
  assert.equal(sheet, 'batch|sample|area:board');
  w.history.pushState({}, '', `?tab=selfheals&project=widgetshop&repo=widgetshop&sheet=${encodeURIComponent(sheet)}`);
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle(); await settle();
  assert.ok(doc.querySelector('.sh-drawer').hidden, 'the drawer of the sample sheet is still open');
  assert.equal(new URL(w.location.href).searchParams.get('sheet'), null, 'the address still names the sheet');
  assert.deepEqual(Array.from(doc.querySelectorAll('.sh-entries .sh-row .sh-at'), (c) => c.textContent), ['src/b1.js:4']);
});

// Bug it catches (h73a6de80b250): empty() bypassed render() without clearing S.pill, so switching Show from sample (with
// a kind pill pressed) to an empty project and back to sample left the old pill pressed instead of ending the filter.
test('Kind pill: switching Show through an empty project and back clears the pressed pill', async () => {
  const w = v2({ query: '?tab=selfheals&project=sample' }), d = two();
  d.panels.declined.data.heals = [HEALS()[0], LIST('widgetshop', 30, [])];
  deliver(w, d);
  const doc = w.document;
  const pill = doc.querySelector('.sh-area[data-area="area:board"] button.sh-kind[data-kind="wait"]');
  pill.click();
  assert.equal(pill.getAttribute('aria-pressed'), 'true');
  assert.equal(doc.querySelectorAll('.sh-entries .sh-row').length, 2);
  w.history.pushState({}, '', '?tab=selfheals&project=widgetshop');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle();
  assert.ok(doc.querySelector('.state-empty'), 'empty project did not render the empty view');
  w.history.pushState({}, '', '?tab=selfheals&project=sample');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  await settle();
  const after = doc.querySelector('.sh-area[data-area="area:board"] button.sh-kind[data-kind="wait"]');
  assert.equal(after.getAttribute('aria-pressed'), 'false', 'pressed pill survived a switch through an empty project');
  assert.equal(doc.querySelectorAll('.sh-entries .sh-row').length, 3, 'all sample entries should show after the switch');
});
