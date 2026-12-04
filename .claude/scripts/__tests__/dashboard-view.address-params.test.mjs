// SPDX-License-Identifier: Apache-2.0
// Issue 2631: the page's address keeps only what the view in it shows. Show at every project leaves no ?project= or
// ?repo=; a tab other than Rules keeps no ?view= (the Rules tab's view, parts/rules-studio.js); and Self-heals' link
// Rules › Self-heals opens the Self-heals expiry setting for the project Show picked. Shared setup:
// dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, deliver, full, iso, pickProject, tabBtn, cases, P, T0 } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const query = (w) => new URL(w.location.href).searchParams;
// Two projects on the host, so Show offers a choice of one, and one Self-heals entry, so the Self-heals page draws.
function two() {
  const d = full(), entry = { repo: 'sample', id: 'h00000000001', card: 'c3-1', issue: 63, url: `${P}/63`, from: 'review', seen: null,
    sightings: null, area: 'area:board', time: iso(T0 - 86400000), effect: 'self-heals', why: 'a slower redraw', heal: 'wait', finding: '[P2] a.js:1 the badge is late' };
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  d.panels.declined.data.heals = [{ repo: 'sample', sorted: null, days: 30, areas: [], entries: [entry], dropped: [] }];
  return d;
}

// Bug it catches: Show at a project wrote ?project= and ?repo=, and Show at All projects took out ?project= only, so
// the address kept a stale ?repo=<name> that named a project no longer in view.
test('Show at a project and back at All projects leaves neither ?project= nor ?repo= in the address', () => {
  const w = boot({ tab: 'overview' });
  deliver(w, two());
  pickProject(w, 'sample');
  assert.equal(`${query(w).get('project')} ${query(w).get('repo')}`, 'sample sample', `Show at sample names it (${w.location.href})`);
  pickProject(w, '');
  assert.deepEqual([query(w).has('project'), query(w).has('repo')], [false, false], `Show at All projects: ${w.location.href}`);
});

// Bug it catches: the Rules tab's view (Onboarding & Setup: ?view=setup) stayed in the address after a switch to
// another tab, which shows no such view.
test('a switch from ?tab=rules&view=setup to another tab takes ?view= out of the address', () => {
  const w = boot({ query: '?tab=rules&view=setup' });
  deliver(w, two());
  assert.equal(query(w).get('view'), 'setup', `the Rules tab keeps its view (${w.location.href})`);
  tabBtn(w, 'tests').click();
  assert.equal(query(w).get('tab'), 'tests', w.location.href);
  assert.equal(query(w).has('view'), false, `Tests keeps no Rules view: ${w.location.href}`);
});

// Bugs it catches: the link was index.html?tab=rules&view=rules, so opened in a new tab it named no project (at All
// projects in that tab, Rules showed the project choice) and no group (Rules opened on its first group, Models, with
// the expiry setting hidden); it was view=rules&rule=healsdays, not the Automation jump the issue asks for
// (view=settings&group=automation), so ?view=settings was not read as the Rules view, nor ?group= as a group.
test('Rules › Self-heals links to the Automation group, which holds the Self-heals expiry setting, and keeps the project Show picked', () => {
  const w = boot({ tab: 'selfheals' });
  deliver(w, two());
  const href = () => new URL(w.document.querySelector('.sh-rules').href);
  const at = (u) => Object.fromEntries(['tab', 'view', 'group', 'rule', 'project', 'repo'].map((k) => [k, u.searchParams.get(k)]));
  assert.deepEqual(at(href()), { tab: 'rules', view: 'settings', group: 'automation', rule: null, project: null, repo: null }, `All projects: ${href()}`);
  pickProject(w, 'sample');
  const u = href();
  assert.deepEqual(at(u), { tab: 'rules', view: 'settings', group: 'automation', rule: null, project: 'sample', repo: 'sample' }, `Show at sample: ${u}`);
  assert.equal(u.hash, '#panel-rules', String(u));
  // The link opened as a new page: its Rules panel shows the group that holds the expiry setting.
  const fresh = boot({ query: u.search });
  deliver(fresh, two());
  const row = fresh.document.querySelector('.rules-row[data-rule="healsdays"]');
  assert.ok(row && !row.hidden && !row.closest('.rules-set').hidden, `the page at ${u.search} shows the Self-heals expiry setting`);
  assert.equal(fresh.document.getElementById('grid').dataset.rulesView, 'rules', `${u.search}: settings shows the Rules view`);
  assert.equal(query(fresh).get('group'), null, `the group is read once: ${fresh.location.href}`);
  // A key that is not a group's leaves the address and picks no group: Rules opens on its first group.
  const odd = boot({ query: '?tab=rules&view=settings&group=nope&project=sample&repo=sample' });
  deliver(odd, two());
  assert.equal(query(odd).get('group'), null, `group=nope leaves the address: ${odd.location.href}`);
  assert.equal(odd.document.querySelector('.rules-row[data-rule="healsdays"]').closest('.rules-set').hidden, true, 'group=nope does not open Automation');
});
