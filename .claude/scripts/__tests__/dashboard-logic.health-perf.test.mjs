// SPDX-License-Identifier: Apache-2.0
// Health › Performance's host readings as data, with no page: anomalies (parts/health-perf.js), which readings a perf
// reading has (read) and has not (unread). What the callout draws with them: dashboard-view.ct2-telemetry-2.test.mjs.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { test } from 'node:test';

const SRC = fs.readFileSync(new URL('../../dashboard/parts/health-perf.js', import.meta.url), 'utf8');
// The part as health-tuning.js asks for it; its load adds a visibilitychange listener: a stub document takes it.
const { anomalies } = (() => {
  let make = null;
  new Function('window', 'document', SRC)({ DASH_APP: { part: (name, f) => { make = f; } } }, { addEventListener() {} });
  return make({});
})();
// A calm reading of no anomaly, with the host readings o.
const reading = (o) => ({ ai: {}, pipeline: { hookMs: 40 }, disk: { freePct: 50 }, ramGB: { used: 4, total: 16 }, ...o });

// Bug it catches: CPU counted as read when the reading had only CPU use or only I/O wait, so a macOS reading (CPU use,
// no I/O wait: portable.sh p_hostlook) never named the I/O wait reading it lacks.
test('anomalies: a macOS reading, CPU use with no I/O wait and no /tmp, has I/O wait and /tmp unread', () => {
  const a = anomalies(reading({ cpu: { user: 30.5, sys: 4.5 } }));
  assert.deepEqual([a.read, a.unread], [['CPU', 'memory', 'disk', 'hook times'], ['I/O wait', '/tmp']]);
});

// The other side: I/O wait alone (no user and sys) is no CPU use reading.
test('anomalies: I/O wait with no CPU use has CPU unread; a reading of both has both read', () => {
  assert.deepEqual(anomalies(reading({ cpu: { iowait: 2 } })).unread, ['CPU', '/tmp']);
  const both = anomalies(reading({ cpu: { user: 1, sys: 1, iowait: 2 }, tmpfsGB: { used: 1, total: 10 } }));
  assert.deepEqual([both.read, both.unread], [['CPU', 'I/O wait', 'memory', '/tmp', 'disk', 'hook times'], []]);
});

// Missing and odd data: no cpu object, or one of another shape, reads nothing of the CPU.
test('anomalies: a missing or odd cpu has CPU and I/O wait unread', () => {
  for (const cpu of [undefined, null, [], { user: '30', iowait: null }]) {
    const a = anomalies(reading({ cpu }));
    assert.deepEqual(a.unread.slice(0, 2), ['CPU', 'I/O wait'], JSON.stringify(cpu));
  }
});
