// SPDX-License-Identifier: Apache-2.0
// More of the Health panel on Control Tower v2's page (index.html), at Telemetry's Health Status: the Conveyor's version
// row, no Machine room row, a kept snapshot's age, the cards not pushed, and the Board on one machine (each panel). The
// rest of Health Status:
// dashboard-view.ct2-health.test.mjs. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs
// (index.html's page).
import assert from 'node:assert/strict';
import { T0, iso, panel, deliver, tick, full, cases, OVERVIEW, settle, clone, next, P } from './dashboard-view.helpers.mjs';
import { telemetryPage as page, failingRows, dd, v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// Issue 185. Bug it catches: the machine's Conveyor ran an older commit that refused a pack field it did not know, and
// Health showed no sign of it. The row is a fault that names the commit, the field and what to run; none without it.
test("Health: the machine's Conveyor on an older commit that refuses the pack names the field and what to run", () => {
  const w = page('health');
  const data = full();
  data.panels.health.data.records[0].serviceOld = { commit: `090ab497${'0'.repeat(32)}`, refused: '.tests', project: `c4bc952b${'1'.repeat(32)}` };
  deliver(w, data);
  assert.equal(failingRows(w)[0], "Conveyor's version", 'a fault, first');
  const row = dd(w, "Conveyor's version");
  assert.match(row.textContent, /^Too old for the pack.*Conveyor 090ab4970000 on the build machine refuses the pack: \.tests/);
  assert.match(row.querySelector('.check-next').textContent, /^Next: Run conveyor\.sh install-service in the project's checkout on the build machine\. It starts Conveyor again on the project's commit c4bc952b1111\.$/);
  const ok = page('health');
  deliver(ok, full());
  assert.equal(panel(ok, 'health').querySelector('dt[data-check="Conveyor\'s version"]'), null, 'no row while the machine reads the pack');
});
// Issue 346. Bug it catches: the machine room is removed, so no card or test waits for the machine's pressure, yet a
// snapshot from an engine that still sends it drew a Strained "Machine room" warning that holds nothing back.
test('Health: no Machine room row, even from a snapshot that still carries the pressure', () => {
  const w = page('health');
  const data = full();
  data.panels.health.data.records[0].pressure = { state: 'Strained', cpu: 85.5, memory: 1.5, wakeMs: 0.2, freeMB: null, why: 'CPU pressure 85.5% is at or above 80%', gates: true };
  deliver(w, data);
  assert.equal(panel(w, 'health').querySelector('dt[data-check="Machine room"]'), null);
  assert.doesNotMatch(panel(w, 'health').textContent, /Machine room|Strained|wake delay/);
});
// Issue 398. Bug it catches: readers print the kept snapshot, which can be older than what the page shows it as; a
// snapshot over a minute old says so (its age) with what to do, and a newer one adds no row. One shown at 30 s that
// grows over a minute old with no new data (an equal part draws nothing) turns into the warning on a tick.
test('Health: a kept snapshot turns into a warning with its age on the tick it is over a minute old, with no new data', () => {
  const w = page('health');
  const data = full();
  data.panels.health.data.records[0].snapshotAt = iso(T0 - 30000);
  deliver(w, data);
  assert.equal(panel(w, 'health').querySelector('dt[data-check="Snapshot (state record of Conveyor)"]'), null, 'no row for a snapshot 30 s old');
  tick(w, 25000);
  assert.equal(panel(w, 'health').querySelector('dt[data-check="Snapshot (state record of Conveyor)"]'), null, 'still no row at 55 s');
  tick(w, 35000);
  assert.ok(failingRows(w).includes('Snapshot (state record of Conveyor)'), 'the snapshot now 90 s old is a failing row');
  const row = dd(w, 'Snapshot (state record of Conveyor)');
  assert.match(row.textContent, /^Old.*made.*1 min.*ago/);
  assert.match(row.querySelector('.check-next').textContent, /^Next: .*conveyor\.sh snapshot --fresh/);
});

// Bug: a landed card not pushed sent the owner to the Rules tab for Push landed, which is on the Control tab.
test('Health: cards not pushed name Push landed on the Overview tab', () => {
  const w = page('health');
  const data = full();
  data.panels.health.data.records[0].unpushed = [{ card: 'c1-7', issue: 7, since: iso(T0 - 600000) }];
  deliver(w, data);
  assert.match(dd(w, 'Last push').querySelector('.check-next').textContent, /Push landed on the Overview tab pushes them\.$/);
});

// The Board on one machine (issue 112): Conveyor runs on the machine the Board runs on, and the host file names no
// build machine (the collector marks it: Health's host.local). Bug caught: every panel told the owner to make sure
// that the build machine was on, and Health said "this project must name its build machine", on an install that has
// none.
const one = () => {
  const data = full();
  data.panels.health.data.host = { name: 'devbox', local: true, reachable: true, error: null };
  return data;
};
// The text of each panel of the old Board's Overview, each shown as a user shows it on v2 (shown()).
const overviewText = (w) => OVERVIEW.map((id) => shown(w, id).textContent).join('\n');

test('One machine: every Overview panel shows its data, Health shows this machine, and no text names a build machine', () => {
  const w = v2();
  deliver(w, one());
  for (const id of OVERVIEW) assert.equal(shown(w, id).dataset.state, 'ready', `${id} shows its data`);
  const row = shown(w, 'health').querySelector('dt[data-check="This machine (devbox)"]');
  assert.ok(row, `Health has no row for this machine: ${panel(w, 'health').textContent}`);
  assert.match(row.nextElementSibling.textContent, /Conveyor read/);
  assert.doesNotMatch(overviewText(w), /build machine|Build machine/);
});

test('One machine: a panel the Board cannot read says why on tap and what to do, and names no build machine', () => {
  const w = v2();
  const data = one(), why = 'conveyor/host.json records are not understood: each needs a repo name and the path of its main checkout';
  data.panels.belt = { error: why, data: null };
  Object.assign(data.panels.needs.data, { cards: null, cardsError: why });
  deliver(w, data);
  const belt = shown(w, 'belt');
  assert.equal(belt.dataset.state, 'error');
  assert.ok(belt.textContent.includes('The Board could not get this panel from Conveyor, so it cannot show it. Press Restart the Board\'s feed in this panel. If this continues, the details say what to correct.'), belt.textContent);
  assert.equal(belt.querySelector('.state-detail').dataset.tip, `Details: ${why}`);
  assert.match(shown(w, 'needs').textContent, /The Board could not read the cards, so it shows none\. Press Restart the Board's feed in this panel\./);
  assert.doesNotMatch(overviewText(w), /build machine|Build machine/);
});

// Bug it catches (Board facts as parts): on a Board of one project whose host file has no records, its Health record is
// named "project" (hostfile.sh), while Work now names the project by its checkout's folder ("sample"): the lookup by
// name missed, and the issue had no link though Health had the project's address. With two records, a project that
// neither names gets none.
test('Health: Work now links the issue of a Board of one project whose Health record has another name', async () => {
  const w = page('health'), data = full(), groups = [{ card: 'c20261117T000001-sample-5', issue: 5, project: 'sample', step: 'test', closed: false, cpu: 90, stop: null, processes: [] }];
  Object.assign(data.panels.health.data.records[0], { repo: 'project', repoUrl: 'https://github.com/example/sample-project' });
  deliver(w, data);
  w.workReply = { ok: true, status: 200, json: () => Promise.resolve({ host: 'devbox', groups, other: [] }) };
  const work = () => panel(w, 'health').querySelector('details.work-now');
  work().open = true;
  work().dispatchEvent(new w.Event('toggle'));
  for (let i = 0; i < 4; i += 1) await settle();
  const href = () => { const a = work().querySelector('.work-head > .fact-id'); return a && (a.href || null); };
  assert.equal(href(), `${P}/5`, 'records [{repo: "project"}], group project "sample"');
  const two = clone(data);
  two.panels.health.data.records.push({ ...two.panels.health.data.records[0], repo: 'other', repoUrl: 'https://github.com/example/other' });
  next(w, two);
  assert.equal(href(), null, 'records "project" and "other", group project "sample": no record is its own');
});

// Bug it catches: with Show at one project (?project=sample) on a host of two, the filter left Health one record
// (sample's), while GET work answers for the whole host: another project's busy card #5 took that one record and
// linked to sample's repository. The records are read before the filter, so belt's #5 links to belt's.
test('Health: Work now links another project\'s issue to its own repository with Show at one project', async () => {
  const w = v2({ query: '?tab=overview&view=health&project=sample' }), data = full();
  const groups = [{ card: 'c20261117T000001-belt-5', issue: 5, project: 'belt', step: 'test', closed: false, cpu: 90, stop: null, processes: [] }];
  data.panels.machine.data.repos = ['sample', 'belt'];
  data.panels.health.data.records[0].repoUrl = 'https://github.com/example/sample-project';
  data.panels.health.data.records.push({ ...data.panels.health.data.records[0], repo: 'belt', repoUrl: 'https://github.com/example/belt' });
  deliver(w, data);
  w.workReply = { ok: true, status: 200, json: () => Promise.resolve({ host: 'devbox', groups, other: [] }) };
  const work = () => panel(w, 'health').querySelector('details.work-now');
  work().open = true;
  work().dispatchEvent(new w.Event('toggle'));
  for (let i = 0; i < 4; i += 1) await settle();
  const a = work().querySelector('.work-head > .fact-id');
  assert.equal(a && a.href, 'https://github.com/example/belt/issues/5', 'belt\'s #5 at Show sample');
});
