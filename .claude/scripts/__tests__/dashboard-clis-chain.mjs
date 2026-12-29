// SPDX-License-Identifier: Apache-2.0
// Replay the collector's actual /events snapshot and HTTP replies in request order.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { advance, settle } from './dashboard-view.helpers.mjs';
import { $, live } from './dashboard-view.ct2-helpers.mjs';

const [snapshot, replies] = JSON.parse(readFileSync(0, 'utf8'));
const w = live({ list: ['health'], query: '?tab=overview&view=health' }, snapshot);
const fetch = w.fetch, requests = [];
w.fetch = async (url, options) => {
  if (!url.startsWith('api/clis')) return fetch(url, options);
  requests.push([url, options?.method || 'GET', options?.body && JSON.parse(options.body)]);
  const [status, data] = replies.shift();
  return { ok: true, status, json: async () => data };
};
assert.ok($(w, '#sub-clis .sub-count'));
$(w, '#sub-clis').click();
const row = () => $(w, '.cli-versions tbody').rows[0];
assert.match(row().textContent, /2\.1\.334 → 2\.1\.340/);
await settle();
// A compact path must still expose the full collector path on hover.
const path = row().querySelector('code').title;
assert.equal(row().querySelector('.cli-update').textContent, 'Update anyway');
assert.equal(path, snapshot.panels.health.data.cliVersions.host.clis.claude.path);
$(w, '.health-clis button').click();
await settle();
assert.match(row().textContent, /2\.1\.334 → 2\.1\.341/);
assert.equal(row().querySelector('.cli-update').textContent, 'Update', 'the check cleared the previous session');
row().querySelector('.cli-update').click();
await settle();
assert.match(row().textContent, /starting/);
advance(w, 3000);
await settle();
assert.match(row().textContent, /verifying/);
advance(w, 3000);
await settle();
assert.equal(row().querySelector('code').title, path);
assert.match(row().querySelector('code').textContent, /….*\/bin\/claude$/);
assert.match(row().textContent, /Up to date.*2\.1\.341/);
assert.match($(w, '.cli-entry').textContent, /Smoke passed · 3 models refreshed/);
assert.equal($(w, '.cli-entry pre').textContent, 'smoke <ok>');
const get = ['api/clis', 'GET', undefined];
assert.deepEqual(requests, [get, ['api/clis/check', 'POST', {}],
  ['api/clis/update', 'POST', { cli: 'claude', machine: 'host' }], get, get]);
w.close();
