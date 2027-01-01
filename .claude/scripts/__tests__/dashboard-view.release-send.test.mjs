// SPDX-License-Identifier: Apache-2.0
// The Release panel in jsdom (panels/release.js): what a release-run request whose answer never arrives whole leaves
// behind. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, full, cases, act, advance, settle } from './dashboard-view.helpers.mjs';
import { telemetryPage } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// Bug it catches: an answer whose body could not be read (the connection dropped after its headers: text() rejects)
// kept the request counted as out, so Release without tests stayed off until the page reloaded.
test('Release: a lost body keeps the successful status and enables Release without tests again', async () => {
  const d = full(), r = d.panels.release.data.records[0], T = '2026-12-01T10:00:00Z';
  Object.assign(r.release, { written: ['1.3.0'], drafts: [] });
  r.suites = [{ kind: 'release', step: 'release-prep', version: '1.3.0', since: T, ended: T, state: 'failed', sha: r.release.head, machine: null,
    files: { failed: ['a.test.sh'] }, cases: ['a.test.sh: one case'] }];
  const w = telemetryPage('release');
  deliver(w, d);
  const p = () => w.document.getElementById('panel-release');
  w.reply = { ok: true, status: 200, body: {}, text: () => Promise.reject(new Error('the connection dropped')) };
  act(p(), 'release-skip').click(); act(p(), 'release-skip').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.map((x) => x.body.args[0]), ['skip'], 'Release without tests sent');
  assert.match(p().textContent, /Release 1\.3\.0 started without the test suite/, 'a lost body cannot undo the 200');
  assert.match(act(p(), 'release-skip').textContent, /✓ Started/);
  advance(w, 2500);
  assert.equal(act(p(), 'release-skip').disabled, false, 'body read failed: Release without tests is on again');
});
