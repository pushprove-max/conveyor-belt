// SPDX-License-Identifier: Apache-2.0
// The Health panel's Snapshot row while the snapshot builds fail (snapshotFailed, #2609). Shared setup:
// dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, panel, deliver, next, full, cases } from './dashboard-view.helpers.mjs';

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
