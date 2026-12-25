// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { cases, frames, full, settle } from './dashboard-view.helpers.mjs';
import { $, live } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const names = ['claude', 'codex', 'opencode', 'antigravity'];
function machine(key) {
  const clis = {};
  for (const cli of names) clis[cli] = { path: `/opt/${key}/${cli}`, state: 'up-to-date',
    version: '1.0', latest: '1.0', busyCards: [], busyProcesses: [] };
  Object.assign(clis.antigravity, { state: 'latest-unknown', latest: null, manualCommand: null, manualReason: 'Unmanaged' });
  return { clis };
}

test('AI CLIs counts before opening, reads live paths and busy history, then replaces stale versions and badge on SSE', async () => {
  const d = full(), host = machine('host'), local = machine('local');
  Object.assign(host.clis.claude, { state: 'update-available', latest: '2.0', canUpdate: true });
  Object.assign(host.clis.codex, { canUpdate: false, manualCommand: 'sudo npm i -g @openai/codex' });
  Object.assign(local.clis.claude, { version: '2.0', latest: '2.0' });
  const data = { twoMachine: true, host, local, checkedAt: d.updatedAt, history: [],
    drift: { clis: { claude: { host: '1.0', local: '2.0' } } } };
  d.panels.health.data.cliVersions = data;
  const w = live({ list: ['health'], query: '?tab=overview&view=health',
    before: 'window.meReply = { ok: true, json: async () => ({ user: "viewer", role: "member" }) };' }, d);
  const badge = () => $(w, '#sub-clis .sub-count')?.textContent;
  assert.equal(badge(), '1');
  const reply = structuredClone(data);
  reply.host.clis.claude.busyCards.push({ issue: 412, step: 'build' });
  reply.local.clis.codex.busyProcesses.push({ role: 'foreman', pid: 73 });
  reply.history.push({ machine: 'host', cli: 'codex', fromVersion: '0.9', toVersion: '1.0',
    status: 'done', ts: d.updatedAt, smokeOk: true, modelsCount: 3, outputTail: 'private log' });
  const fetch = w.fetch, requests = [];
  w.fetch = async (url, options) => {
    if (!String(url).endsWith('api/clis')) return fetch(url, options);
    requests.push(options?.method || 'GET');
    return { ok: true, json: async () => reply };
  };
  $(w, '#sub-clis').click();
  await settle();
  assert.equal(w.location.search, '?tab=overview&view=clis');
  const view = () => $(w, '.health-clis');
  assert.deepEqual(Array.from(view().querySelectorAll('thead th'), (th) => th.textContent), ['CLI', 'Host', 'Local']);
  for (const key of ['host', 'local']) {
    for (const cli of names) assert.ok(view().textContent.includes(`/opt/${key}/${cli}`), `${key} ${cli} path`);
  }
  assert.match(view().querySelector('.cli-drift').textContent, /claude.*1\.0 → 2\.0.*#412 \(build\).*2\.0/);
  assert.match(view().textContent, /foreman \(PID 73\)/);
  assert.match(view().textContent, /antigravity.*Latest version unknown.*Unmanaged/);
  assert.match(view().textContent, /Host · codex · 0.9 → 1.0.*Smoke passed · 3 models refreshed/);
  assert.doesNotMatch(view().textContent, /private log|Copy command/);
  assert.equal(view().querySelector('button'), null);

  const part = structuredClone(d.panels.health);
  const pushed = part.data.cliVersions;
  Object.assign(pushed.host.clis.claude, { version: '2.0', state: 'up-to-date' });
  pushed.drift.clis = {};
  for (const key of ['host', 'local']) Object.assign(pushed[key].clis.codex, { state: 'update-available', latest: '3.0' });
  w.sources[0].emit('panel', { id: 'health', part, updatedAt: d.updatedAt });
  frames(w);
  assert.equal(badge(), '2');
  assert.equal(view().querySelector('.cli-drift'), null);
  assert.match(view().textContent, /codex.*1\.0 → 3\.0/);
  assert.deepEqual(requests, ['GET']);
});

test('admin Check now replaces versions, badge and Checked without a feed push and copies only known commands', async () => {
  const d = full(), host = machine('host');
  const data = { twoMachine: true, host, local: machine('local'), checkedAt: d.updatedAt, drift: { clis: {} }, history: [] };
  d.panels.health.data.cliVersions = data;
  const w = live({ list: ['health'], query: '?tab=overview&view=health' }, d);
  const checked = structuredClone(data), command = 'sudo npm i -g @openai/codex';
  checked.local = { error: 'Local probe failed', clis: {}, worker: null, history: [] };
  checked.drift.error = checked.local.error;
  checked.checkedAt = new Date(Date.parse(d.updatedAt) + 15000).toISOString();
  Object.assign(checked.host.clis.codex, { state: 'update-available', latest: '3.0',
    canUpdate: false, manualReason: 'Requires sudo', manualCommand: command });
  const fetch = w.fetch, requests = [], copied = [];
  w.navigator.clipboard = { writeText: async (text) => copied.push(text) };
  let status = data;
  w.fetch = async (url, options) => {
    if (!url.startsWith('api/clis')) return fetch(url, options);
    requests.push([url, options?.method || 'GET']);
    if (url === 'api/clis/check') status = checked;
    return { ok: true, json: async () => status };
  };
  $(w, '#sub-clis').click();
  await settle();
  const stamp = () => $(w, '.health-clis time').dateTime;
  assert.equal(stamp(), data.checkedAt);
  assert.equal($(w, '#sub-clis .sub-count'), null);
  const check = $(w, '.health-clis button');
  assert.equal(check.textContent, 'Check now');
  check.click();
  await settle();
  assert.deepEqual(requests, [['api/clis', 'GET'], ['api/clis/check', 'POST']]);
  assert.equal(stamp(), checked.checkedAt);
  assert.equal($(w, '#sub-clis .sub-count').textContent, '1');
  const rows = $(w, '.cli-versions tbody').rows;
  assert.match(rows[1].textContent, /codex.*1\.0 → 3\.0.*Requires sudo/);
  assert.match(rows[3].textContent, /antigravity.*Latest version unknown.*Unmanaged/);
  assert.equal(rows[3].querySelector('button'), null);
  const copy = rows[1].querySelector('.cli-copy');
  assert.equal(copy.textContent, 'Copy command');
  copy.click();
  await settle();
  assert.deepEqual(copied, [command]);
  assert.equal(copy.textContent, 'Copied');

  // A failed Local probe leaves the feed stale. Navigation must not lose the Host update.
  $(w, '#sub-health').click();
  assert.equal($(w, '#sub-clis .sub-count')?.textContent, '1');
  $(w, '#sub-clis').click();
  await settle();
  assert.deepEqual(requests.at(-1), ['api/clis', 'GET']);
  assert.match($(w, '.cli-versions tbody').rows[1].textContent, /Update available/);
  assert.equal($(w, '#sub-clis .sub-count')?.textContent, '1');

  const part = structuredClone(d.panels.health);
  part.data.cliVersions.checkedAt = new Date(Date.parse(checked.checkedAt) + 60000).toISOString();
  w.sources[0].emit('panel', { id: 'health', part, updatedAt: d.updatedAt });
  frames(w);
  assert.equal($(w, '#sub-clis .sub-count'), null);
});

test('a completed worker published before or after GET resolves cannot erase admin history output', async () => {
  const d = full(), part = d.panels.health;
  const data = { twoMachine: false, host: machine('host'), local: null, checkedAt: d.updatedAt,
    drift: { clis: {} }, history: [] };
  part.data.cliVersions = data;
  const w = live({ list: ['health'], query: '?tab=overview&view=health' }, d);
  await settle();
  const fetch = w.fetch;
  let resolve;
  w.fetch = (url, options) => String(url).endsWith('api/clis')
    ? new Promise((done) => { resolve = done; }) : fetch(url, options);
  for (const first of ['push', 'reply']) {
    $(w, '#sub-clis').click();
    const cli = first === 'push' ? 'codex' : 'claude';
    Object.assign(data.host.clis[cli], { version: '2.0', latest: '2.0' });
    data.host.worker = { cli, state: 'done' };
    data.history.unshift({ machine: 'host', cli, status: 'done', ts: d.updatedAt, fromVersion: '1.0', toVersion: '2.0' });
    const reply = structuredClone(data);
    reply.host.worker.outputTail = reply.history[0].outputTail = `${cli} log`;
    const push = () => {
      w.sources[0].emit('panel', { id: 'health', part, updatedAt: d.updatedAt });
      frames(w);
    };
    if (first === 'push') push();
    resolve({ ok: true, json: async () => reply });
    await settle();
    if (first === 'reply') push();
    assert.equal($(w, '.cli-entry summary')?.textContent, 'Show output', first);
    assert.equal($(w, '.cli-entry pre').textContent, `${cli} log`);
    $(w, '#sub-health').click();
  }
});
