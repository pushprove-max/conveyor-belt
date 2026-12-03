// SPDX-License-Identifier: Apache-2.0
// The Health panel's Snapshot row while the snapshot builds fail (snapshotFailed, #2609), or while it is Old. Shared
// setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, boot, panel, deliver, next, tick, full, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const LABEL = 'Snapshot (state record of Conveyor)';
const row = (w) => panel(w, 'health').querySelector(`dt[data-check="${LABEL}"]`);

// Bug it catches (#2609): every snapshot build failed for an hour, and the Board showed the last good snapshot, which
// said the belt was paused, with no reason. While the failure stands, the row says when the last snapshot was made
// and the error, as `foreman status` says it; once a build is kept again, the failure is gone and so is the row.
test('Health: a snapshot that cannot be made says since when and its error, and the row goes once one is made', () => {
  const w = boot({ list: ['health'] }), data = full(), r = data.panels.health.data.records[0];
  r.snapshotAt = new Date().toISOString();
  r.snapshotFailed = { since: '2026-12-02T18:47:00Z', error: 'conveyor/lib/snapshot.sh: line 1348: /usr/bin/jq: Argument list too long' };
  deliver(w, data);
  const dt = row(w);
  assert.ok(dt, 'no Snapshot row while snapshotFailed is set');
  const said = dt.nextElementSibling.textContent;
  assert.match(said, /^Failing/, said);
  assert.ok(said.includes('the snapshot could not be made since 2026-12-02T18:47:00Z: conveyor/lib/snapshot.sh: line 1348: /usr/bin/jq: Argument list too long'), said);
  // The same page that shows the row gets the next data: a refresh must remove the row it drew.
  const fine = full();
  fine.panels.health.data.records[0].snapshotAt = new Date().toISOString();
  fine.panels.health.data.records[0].snapshotFailed = null;
  next(w, fine);
  assert.equal(row(w), null, 'the Snapshot row stays after data with snapshotFailed null and a new snapshot');
});

// Bug it catches: the live feed reads an unchanged project only every snapshotEvery seconds (300 with an empty belt),
// and each read dates the kept snapshot again (a same line). Health marked it Old a minute after each read, so a
// current snapshot showed as Old for most of the time between two reads. It stays quiet until its next read is late
// (snapshotEvery plus 30 s), and then shows Old on a tick with no new data.
test('Health: a snapshot read again every 300 s shows Old only once its next read is late', () => {
  const w = boot({ list: ['health'] }), data = full(), r = data.panels.health.data.records[0];
  r.snapshotAt = iso(T0 - 30000);
  r.snapshotEvery = 300;
  deliver(w, data);
  tick(w, 270000);
  assert.equal(row(w), null, 'a Snapshot row 300 s after a read with snapshotEvery 300: its next read is not late');
  tick(w, 31000);
  assert.ok(row(w), 'no Snapshot row 331 s after a read with snapshotEvery 300: its next read is late');
  assert.match(row(w).nextElementSibling.textContent, /^Old.*made.*5 min.*ago/);
});

// Bug it catches: a snapshotEvery the page does not understand (here a string, not a number of seconds) put off the
// Old row for ever, or by its text. It keeps the one minute that a feed with no snapshotEvery has.
test('Health: a snapshotEvery that is not a number keeps the one minute before Old', () => {
  const w = boot({ list: ['health'] }), data = full(), r = data.panels.health.data.records[0];
  r.snapshotAt = iso(T0 - 90000);
  r.snapshotEvery = '300';
  deliver(w, data);
  assert.ok(row(w), 'no Snapshot row for a snapshot 90 s old with snapshotEvery "300"');
});
