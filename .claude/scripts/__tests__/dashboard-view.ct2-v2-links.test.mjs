// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's links to a panel, opened in a new tab (a click with a key held), in jsdom: each one is the page's
// own address, so the new tab opens v2 too (app.panelHref, the v2 shell's wrap in parts/ct-shell.js). The page's
// address is moved to /board/index.html first: boot() loads every page at /index.html, where a link to the page's own
// path and one to the site's root index.html read the same. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, iso, T0, P, cases } from './dashboard-view.helpers.mjs';
import { v2, two, dayLimited } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// index.html, in the folder board/, at the address query, with data delivered.
function at(query, data) {
  const w = v2({ query });
  w.history.replaceState(null, '', `/board/index.html${query}`);
  deliver(w, data);
  return w;
}
const pathOf = (a) => new URL(a.href).pathname;

// Bug it catches: on v2, Rules › Self-heals opened in a new tab opened another page than the one in view: the test of
// its link read only the query, never the path.
test('v2 Self-heals: Rules › Self-heals links to the page in view, at the Automation group', () => {
  const d = two();
  const entry = { repo: 'sample', id: 'h00000000001', card: 'c3-1', issue: 63, url: `${P}/63`, from: 'review', seen: null, sightings: null,
    area: 'area:board', time: iso(T0 - 86400000), effect: 'self-heals', why: 'a slower redraw', heal: 'wait', finding: '[P2] a.js:1 the badge is late' };
  d.panels.declined.data.heals = [{ repo: 'sample', sorted: null, days: 30, areas: [], entries: [entry], dropped: [] }];
  const a = at('?tab=selfheals', d).document.querySelector('.sh-rules');
  assert.equal(pathOf(a), '/board/index.html', a.href);
  assert.equal(new URL(a.href).searchParams.get('group'), 'automation', a.href);
});

// Bug it catches: Machine Pulse's Raise or turn off the limit was given app-feed.js's own panelHref, not the v2 shell's,
// so with a key held it opened index.html?tab=rules&view=projects#panel-machine-all, the classic Board.
test('v2 Machine Pulse: Raise or turn off the limit links to the page in view, at Rules › Projects', () => {
  const w = at('?tab=overview&view=projects', dayLimited('paused by all-projects daily limit'));
  const a = w.document.querySelector('#machine-head .machine-raise');
  assert.ok(a, 'the machine the limit paused has the link');
  assert.equal(pathOf(a), '/board/index.html', a.href);
  assert.deepEqual([new URL(a.href).searchParams.get('tab'), new URL(a.href).searchParams.get('view'), new URL(a.href).hash], ['rules', 'projects', '#panel-machine-all'], a.href);
});
