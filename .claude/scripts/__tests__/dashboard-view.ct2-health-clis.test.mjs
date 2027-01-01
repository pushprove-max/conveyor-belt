// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { advance, cases, frames, full, settle } from './dashboard-view.helpers.mjs';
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

async function updates(busy = false) {
  const d = full(), data = { twoMachine: true, host: machine('host'), local: machine('local'),
    checkedAt: d.updatedAt, history: [], drift: { clis: {} } };
  for (const key of ['host', 'local']) {
    Object.assign(data[key].clis.claude, { state: 'update-available', latest: '2.0', canUpdate: true });
  }
  if (busy) {
    data.host.clis.claude.busyCards.push({ issue: 412, step: 'build' });
    data.local.clis.claude.busyProcesses.push({ role: 'foreman', pid: 73 });
  }
  const w = live({ list: ['health'], query: '?tab=overview&view=health' }, d);
  const fetch = w.fetch, requests = [];
  w.fetch = async (url, options) => {
    if (url === 'api/clis') {
      requests.push(options?.method || 'GET');
      return { ok: true, json: async () => structuredClone(data) };
    }
    if (url !== 'api/clis/update') return fetch(url, options);
    const body = JSON.parse(options.body);
    requests.push([options.method, body]);
    const worker = { cli: body.cli, state: 'starting', jobId: body.machine };
    data[body.machine].worker = worker;
    data[body.machine].clis.claude.state = 'updating';
    return { ok: true, status: 202, json: async () => ({ ...body, status: 'started', jobId: worker.jobId, worker }) };
  };
  $(w, '#sub-clis').click();
  await settle();
  const cell = (key) => $(w, '.cli-versions tbody').rows[0].cells[key === 'host' ? 1 : 2];
  const poll = async () => { advance(w, 3000); await settle(); };
  return { w, data, cell, requests, poll };
}

test('an open Update history stays open when the live roster refreshes', async () => {
  const { w, data, cell, poll } = await updates();
  const log = $(w, '.cli-history');
  assert.equal(log.open, false);
  log.open = true;
  cell('local').querySelector('.cli-update').click();
  await settle();
  data.local.worker.state = 'done';
  data.history.push({ machine: 'local', cli: 'claude', status: 'done', ts: data.checkedAt });
  await poll();
  assert.equal($(w, '.cli-history').open, true);
  assert.match($(w, '.cli-history .cli-entry').textContent, /claude.*done/);
});

test('idle Local update waits three seconds per read, stops at done and keeps admin output literal', async () => {
  const { w, data, cell, requests, poll } = await updates();
  const update = cell('local').querySelector('button');
  assert.equal(update.textContent, 'Update');
  update.click();
  await settle();
  assert.match(cell('local').textContent, /starting/);
  data.local.worker.state = 'updating';
  advance(w, 2999);
  assert.deepEqual(requests, ['GET', ['POST', { machine: 'local', cli: 'claude' }]]);
  advance(w, 1);
  await settle();
  assert.match(cell('local').textContent, /updating/);
  data.local.worker.state = 'verifying';
  await poll();
  assert.match(cell('local').textContent, /verifying/);
  data.local.worker.state = 'done';
  Object.assign(data.local.clis.claude, { state: 'up-to-date', version: '2.0' });
  const outputTail = '<b>literal</b> &amp;';
  data.history.push({ machine: 'local', cli: 'claude', status: 'done', ts: data.checkedAt,
    fromVersion: '1.0', toVersion: '2.0', smokeOk: true, modelsCount: 4, outputTail });
  await poll();
  assert.match(cell('local').textContent, /Up to date.*2\.0.*\/opt\/local\/claude/);
  assert.match($(w, '.cli-entry').textContent, /Local · claude · 1\.0 → 2\.0.*Smoke passed · 4 models refreshed/);
  assert.equal($(w, '.cli-entry details pre').textContent, outputTail);
  assert.equal($(w, '.cli-entry pre').childElementCount, 0);
  await poll();
  assert.deepEqual(requests.slice(2), ['GET', 'GET', 'GET']);
});

test('Host card and Local Foreman each need a second click and polling continues until both workers finish', async () => {
  const { data, cell, requests, poll } = await updates(true);
  for (const key of ['host', 'local']) {
    assert.match(cell(key).textContent, key === 'host' ? /#412 \(build\)/ : /foreman \(PID 73\)/);
    const b = cell(key).querySelector('button'), before = requests.length;
    assert.equal(b.textContent, 'Update anyway');
    b.click();
    assert.equal(b.getAttribute('aria-pressed'), 'true');
    assert.equal(requests.length, before);
    b.click();
    await settle();
    assert.deepEqual(requests.slice(before), [['POST', { machine: key, cli: 'claude', force: true }]]);
    assert.match(cell(key).textContent, /starting/);
  }
  data.host.worker.state = 'done';
  Object.assign(data.host.clis.claude, { state: 'up-to-date', version: '2.0' });
  data.local.worker.state = 'verifying';
  await poll();
  assert.match(cell('host').textContent, /Up to date.*2\.0/);
  assert.match(cell('local').textContent, /verifying/);
  data.local.worker.state = 'failed';
  data.local.clis.claude.state = 'update-available';
  await poll();
  assert.match(cell('local').textContent, /Update available/);
  await poll();
  assert.deepEqual(requests.slice(3), ['GET', 'GET']);
});

test('a worker poll that started before Save cannot restore the previous compact limit', async () => {
  const { w, data, cell, poll } = await updates();
  data.compact = { claude: { value: '400000', default: '400000' } };
  cell('host').querySelector('button').click();
  await settle();
  await poll();
  const fetch = w.fetch, pending = Promise.withResolvers();
  data.host.worker.state = 'verifying';
  const stale = Response.json(data);
  w.fetch = async (url, options) => {
    if (url === 'api/clis') return pending.promise;
    if (url === 'api/clis/compact') return Response.json({ ok: true });
    return fetch(url, options);
  };
  await poll();
  const input = $(w, '#cmp-claude');
  input.value = '350000';
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '.cli-compact .btn-primary').click();
  await settle();
  assert.match($(w, '.cli-compact').textContent, /Saved\. New sessions use it\./);
  pending.resolve(stale);
  await settle();
  assert.match(cell('host').textContent, /verifying/);
  assert.equal($(w, '#cmp-claude').value, '350,000');
});

test('a slow Host poll cannot drop a confirmed Local update or overwrite its 202 reply', async () => {
  const { w, data, cell, requests, poll } = await updates(true);
  const host = cell('host').querySelector('button');
  host.click();
  host.click();
  await settle();
  const fetch = w.fetch, pending = Promise.withResolvers();
  const stale = Response.json(data);
  w.fetch = (url, options) => {
    if (url !== 'api/clis') return fetch(url, options);
    requests.push('GET');
    return pending.promise;
  };
  const local = cell('local').querySelector('button');
  local.click();
  await poll();
  assert.equal(requests.at(-1), 'GET');
  local.click();
  await settle();
  assert.deepEqual(requests.at(-1), ['POST', { machine: 'local', cli: 'claude', force: true }]);
  pending.resolve(stale);
  await settle();
  assert.match(cell('local').textContent, /starting/);
});

test('a busy refusal refreshes the idle row without printing JSON or retrying and survives other worker polls', async () => {
  const { w, data, cell, requests, poll } = await updates();
  const fetch = w.fetch, busyCards = [{ issue: 412, step: 'build' }];
  data.host.clis.claude.busyCards = busyCards;
  data.local.worker = { cli: 'claude', state: 'updating', jobId: 'local' };
  let attempts = 0;
  w.fetch = (url, options) => {
    if (url !== 'api/clis/update') return fetch(url, options);
    attempts++;
    return Promise.resolve(Response.json({ ok: false, error: 'busy', cli: 'claude', busyUnknown: false,
      busyCards, busyProcesses: [], requiresForce: true }, { status: 409 }));
  };
  cell('host').querySelector('button').click();
  await settle();
  assert.equal(attempts, 1);
  assert.deepEqual(requests, ['GET', 'GET']);
  const text = $(w, '.health-clis').textContent;
  assert.match(text, /Could not update claude on host.*busy/);
  assert.doesNotMatch(text, /requiresForce/);
  assert.match(cell('host').textContent, /#412 \(build\)/);
  assert.equal(cell('host').querySelector('button').textContent, 'Update anyway');
  data.local.worker.state = 'done';
  await poll();
  assert.deepEqual(requests, ['GET', 'GET', 'GET']);
  assert.equal(attempts, 1);
  assert.match($(w, '.health-clis').textContent, /Could not update claude on host.*busy/);
  w.fetch = fetch;
  cell('local').querySelector('button').click();
  await settle();
  assert.doesNotMatch($(w, '.health-clis').textContent, /Could not update/);
});

test('a changed busy warning cancels confirmation and leaving System stops the active poll', async () => {
  const { w, data, cell, requests, poll } = await updates(true);
  const button = () => cell('host').querySelector('button');
  button().click();
  data.host.clis.claude.busyCards[0].issue = 413;
  const part = full().panels.health;
  part.data.cliVersions = data;
  w.sources[0].emit('panel', { id: 'health', part, updatedAt: data.checkedAt });
  frames(w);
  assert.match(cell('host').textContent, /#413/);
  button().click();
  assert.deepEqual(requests, ['GET']);
  button().click();
  await settle();
  assert.match(cell('host').textContent, /starting/);
  $(w, '#nav-live').click();
  await poll();
  assert.equal(requests.length, 2);
});

test('leaving AI CLIs cancels a pending worker timer even after returning to the same view', async () => {
  const { w, cell, requests, poll } = await updates();
  cell('host').querySelector('button').click();
  await settle();
  $(w, '#sub-health').click();
  $(w, '#sub-clis').click();
  await settle();
  await poll();
  assert.deepEqual(requests.slice(2), ['GET', 'GET']);
  $(w, '#sub-health').click();
  await poll();
  assert.equal(requests.length, 4);
});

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
  assert.match(view().querySelector('.cli-drift').textContent, /Claude Code.*1\.0 → 2\.0.*#412 \(build\).*2\.0/);
  assert.match(view().textContent, /foreman \(PID 73\)/);
  assert.match(view().textContent, /Antigravity.*Latest version unknown.*Unmanaged/);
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
  assert.match(view().textContent, /Codex CLI.*1\.0 → 3\.0/);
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
  assert.match(rows[1].textContent, /Codex CLI.*1\.0 → 3\.0.*Requires sudo/);
  assert.match(rows[3].textContent, /Antigravity.*Latest version unknown.*Unmanaged/);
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

  // Leaving before the POST resolves must still show the Host update when Local fails.
  advance(w, 2500);
  const pending = Promise.withResolvers(), previous = w.fetch;
  w.fetch = (url, options) => url === 'api/clis/check' ? pending.promise : previous(url, options);
  $(w, '.health-clis button').click();
  $(w, '#sub-health').click();
  pending.resolve({ ok: true, json: async () => checked });
  await settle();
  assert.equal($(w, '#sub-clis .sub-count')?.textContent, '1');
  $(w, '#sub-clis').click();
  await settle();
  assert.match($(w, '.cli-versions tbody').rows[1].textContent, /Update available/);
  assert.equal($(w, '#sub-clis .sub-count')?.textContent, '1');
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
    Object.assign(data.host, { cacheHit: true, cooldown: true, cooldownSeconds: 60 });
    data.host.clis[cli].busyProcesses = [{ role: 'build', pid: 42 }];
    push();
    assert.match($(w, '.health-clis').textContent, /PID 42/);
    assert.equal($(w, '.cli-entry pre')?.textContent, `${cli} log`, 'regular check lost admin output');
    $(w, '#sub-health').click();
  }
});

// Bug it catches (E4, E7): leaving AI CLIs while Update was in flight skipped fb.ok()/fb.fail() so the
// Updating toast stayed stuck forever, and Check now/Update still showed the legacy "Reading AI CLIs…" line.
test('AI CLIs: Update hides Reading AI CLIs… and settles toast after switching away', async () => {
  const d = full(), data = { twoMachine: true, host: machine('host'), local: machine('local'),
    checkedAt: d.updatedAt, history: [], drift: { clis: {} } };
  Object.assign(data.host.clis.claude, { state: 'update-available', latest: '2.0', canUpdate: true });
  d.panels.health.data.cliVersions = data;
  const w = live({ list: ['health'], query: '?tab=overview&view=health' }, d);
  const fetch = w.fetch;
  let resolveUpdate;
  w.fetch = async (url, options) => {
    if (url === 'api/clis') return { ok: true, json: async () => structuredClone(data) };
    if (url !== 'api/clis/update') return fetch(url, options);
    return new Promise((r) => { resolveUpdate = r; });
  };
  $(w, '#sub-clis').click();
  await settle();
  const btn = $(w, '.cli-versions tbody').rows[0].cells[1].querySelector('.cli-update');
  btn.click();
  await settle();
  assert.match(btn.textContent, /Updating/, 'Update button shows Updating');
  assert.doesNotMatch($(w, '.health-clis').textContent, /Reading AI CLIs/, 'no legacy Reading AI CLIs… line during Update');
  // Switch away while Update is in flight (calls leave()).
  $(w, '#sub-health').click();
  await settle();
  const worker = { cli: 'claude', state: 'starting', jobId: 'host' };
  resolveUpdate({ ok: true, status: 202, json: async () => ({ machine: 'host', cli: 'claude', status: 'started', jobId: 'host', worker }) });
  await settle(); await settle();
  assert.equal(w.ACT_FEEDBACK.stateOf('health:cli-update:host:claude')?.phase, 'ok', 'Update feedback settled to ok after leaving AI CLIs');
  assert.match(w.document.getElementById('toast-stack').textContent, /Started/, 'toast updates from Updating to Started');
});
