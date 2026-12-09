// SPDX-License-Identifier: Apache-2.0
// The Health panel's Performance tab's rules that use no page (parts/health-perf.js, its part's anomalies), called
// with plain data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/health-perf.js', import.meta.url), 'utf8');
const parts = {};
vm.runInNewContext(src, { window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } }, document: { addEventListener() {} } });
const { anomalies } = parts['health-perf']({});
const reading = (more) => ({ ai: {}, pipeline: {}, ...more });

// Bug it catches: 2.26 / 5.65 * 100 is 39.99999999999999 in floating point, so a /tmp at exactly the 40% limit was
// not a bottleneck and the tab showed the healthy callout.
test('anomalies: a /tmp at exactly its 40% limit is a bottleneck', () => {
  // Array.from: the list is made in the part's own realm, which deepEqual does not take as equal to one made here.
  assert.deepEqual(Array.from(anomalies(reading({ tmpfsGB: { used: 2.26, total: 5.65 } })).host), ['/tmp is 40% full (2.3 / 5.7 GB).']);
});
