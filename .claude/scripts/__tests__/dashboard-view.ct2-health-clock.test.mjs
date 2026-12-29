// SPDX-License-Identifier: Apache-2.0
// Health's Test times button and Data row against data that moves on (panels/health.js): another untimed run of the
// same plan, a heardAt published after the last heartbeat, and a page clock that is off from the host's; Machine
// tuning's Check again against a machine whose settings moved on since the reading the server kept.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { panel, deliver, full, cases, settle, tick, iso, next, T0 } from './dashboard-view.helpers.mjs';
import { telemetryPage, healthPage as page, aliveBeat as beat, dd, v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const health = (d) => d.panels.health.data;
const dataRow = (w) => dd(w, 'Age of the data on this page');

test('tapping warnings reveals disk and stale feed advice without pointing below the restart row', () => {
  const d = full();
  health(d).records[0].diskFreeKb = 1000;
  health(d).stream = { live: false, heardAt: iso(T0 - 600000) };
  const w = page(d);
  dd(w, 'Disk').previousElementSibling.click();
  assert.match(w.document.querySelector('#tip').textContent, /Free space on the disk/);
  dataRow(w).querySelector('.chip').click();
  assert.match(w.document.querySelector('#tip').textContent, /Restart the Board's feed\.$/);
});

// Bug it catches: the Done mark was keyed on the plan and the count of untimed runs, so one more untimed run of the
// same plan made the button work again while its held card waited, and a press put the refusal in place of Done.
test('Record test times stays greyed after Done when only the untimed count changes', async () => {
  const d = full();
  Object.assign(health(d).records[0], { untimed: 2, timesPlan: { kind: 'any' } });
  const w = page(d);
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('the card is filed') };
  const button = () => panel(w, 'health').querySelector('[data-act="record-times"]');
  button().click();
  await settle(); await settle();
  const same = full();
  Object.assign(health(same).records[0], { untimed: 3, timesPlan: { kind: 'any' } });
  next(w, same);
  assert.equal(button().disabled, true, 'a new untimed count made the same plan pressable again');
  assert.match(dd(w, 'Test times').textContent, /Done: the card is filed/);
});

// Bug it catches: after alive.js dropped the heartbeat, the age kept counting from the last beat even when data.js
// published a later heardAt (the 60 s cycle's polling read, which marks the stream down: dashboard_panels.sh).
test('the Data row counts from a later heardAt of data.js than the last heartbeat', () => {
  const d = full();
  health(d).stream = { live: true, heardAt: iso(T0 - 600000), since: null, error: null };
  const w = page(d);
  beat(w, iso(w.clock));
  tick(w, 1000);
  w.clock += 200000;
  beat(w, null);
  const d2 = full(w.clock);
  health(d2).stream = { live: false, heardAt: iso(w.clock - 30000), since: null,
    error: 'the live feed has stopped; Conveyor was read by the 60 s cycle' };
  next(w, d2);
  tick(w, 1000);
  const age = dataRow(w).querySelector('.chip').textContent;
  assert.equal(age, '31 s old', `the age counts from data.js's heardAt 31 s before, not the beat 3 minutes before: ${age}`);
});

// Bug it catches: Behind counted on from when this page first read the lag, so a page opened 5 s after stream.json
// wrote a lag of 119 s showed 1m, though the heartbeat it read said the host was 5 s past that write (124 s: 2m).
test('the rebuilding note counts the host time between the lag write and the page read', () => {
  const d = full();
  health(d).stream = { live: true, heardAt: iso(T0), since: null, error: null, rebuilding: [{ repo: 'sample', lag: 119, keptAt: iso(T0 - 119000) }] };
  const w = page(d);
  beat(w, iso(T0 + 5000));
  tick(w, 0);
  assert.equal(dataRow(w).querySelector('.fact-measure .fact-value').textContent.trim(), '2m', 'Behind lost the time before the page read the lag');
});

// Bug it catches: Behind counted from keptAt by this page's clock, so a page clock 35 s ahead of the host's showed a
// snapshot the host says is 90 s behind as 2m.
test('the rebuilding note counts no page clock skew', () => {
  const d = full();
  health(d).stream = { live: true, heardAt: iso(T0), since: null, error: null, rebuilding: [{ repo: 'sample', lag: 90, keptAt: iso(T0 - 90000) }] };
  const w = telemetryPage('health');
  w.clock = T0 + 35000;  // the page's clock is 35 s ahead of the host's from its first draw
  deliver(w, d);
  beat(w, iso(T0));
  tick(w, 0);
  assert.equal(dataRow(w).querySelector('.fact-measure .fact-value').textContent.trim(), '1m', 'Behind counted the page clock skew');
});

// Bug it catches: Check again on Machine tuning sent the same ask as the view's open, so the server gave the reading
// it kept, from before the owner changed a setting on the machine; it now asks for a fresh scan (fresh=1).
test('Machine tuning: Check again asks the server for a fresh scan', async () => {
  const w = v2({ list: ['health'], query: '?tab=overview&view=tuning' });
  const ok = { ok: true, status: 200, json: () => Promise.resolve({ command: 'conveyor.sh tuning --json', items: [], fine: [] }) };
  w.tuningReplies = { tuning: ok, 'tuning?fresh=1': ok };
  deliver(w, full());
  await settle(); await settle();
  const again = Array.from(panel(w, 'health').querySelectorAll('button')).find((b) => b.textContent.trim() === 'Check again');
  assert.ok(again, 'Machine tuning shows Check again');
  again.click();
  await settle(); await settle();
  assert.deepEqual(w.tuningAsks, ['tuning', 'tuning?fresh=1']);
});

// Bug it catches: the Records set aside next step was one sentence given as a plain string, so the shared text part
// (sentenceList) kept it as drawn and the owner read literal backticks around quarantined.jsonl and schema.py.
test('Records set aside: its advice shows the file names as code spans, with no backticks', () => {
  const d = full();
  health(d).records[0].quarantined = [{ line: 4, field: 'step', time: iso(T0) }];
  const next = dd(page(d), 'Records set aside').querySelector('.check-advice');
  assert.deepEqual(Array.from(next.querySelectorAll('code'), (c) => c.textContent), ['quarantined.jsonl', 'conveyor/pylib/schema.py']);
  assert.doesNotMatch(next.textContent, /`/);
});

// Bug it catches: on one machine (Health's host.local), a failed tuning read showed the Build machine | This machine
// switcher on the error alone, though there is no build machine to pick.
test('Machine tuning: a failed read on one machine offers no Build machine | This machine switcher', async () => {
  const w = v2({ list: ['health'], query: '?tab=overview&view=tuning' });
  const d = full();
  d.panels.health.data.host.local = true;
  deliver(w, d);  // no w.tuningReplies: the read of the machine fails (404)
  await settle(); await settle();
  assert.match(panel(w, 'health').textContent, /could not read the machine tuning/);
  assert.equal(panel(w, 'health').querySelector('.metrics-tabs[aria-label="Machine"]'), null);
});

// Self-heals entry h95d14fc1c98d. Bug it catches: STREAM_HEARD was updated only inside dataRow(), so a heartbeat read
// by alive.js while Health was not open was forgotten once alive.js dropped it, and opening Health counted from the
// older data.js content time instead.
test('the Data row remembers a heartbeat read before Health opened, after alive.js drops it', () => {
  const d = full();
  health(d).stream = { live: true, heardAt: iso(T0 - 600000), since: null, error: null };
  const w = v2({ query: '?tab=overview' });
  deliver(w, d);
  w.clock = T0 + 10000;
  beat(w, iso(w.clock));
  w.clock += 100000;
  beat(w, null);
  w.document.querySelector('[data-tab="telemetry"]')?.click();
  w.document.querySelector('[data-ct-sub="health"]')?.click();
  tick(w, 0);
  const age = dataRow(w).querySelector('.chip').textContent;
  assert.equal(age, '100 s old', `Health fell back to the 10-minute-old content time instead of the heartbeat 100 s ago: ${age}`);
});
