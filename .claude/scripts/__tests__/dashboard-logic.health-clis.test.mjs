// SPDX-License-Identifier: Apache-2.0
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const win = {};
for (const name of ['update-rules', 'health-clis-rules']) {
  new Function('window', readFileSync(new URL(`../../dashboard/parts/${name}.js`, import.meta.url), 'utf8'))(win);
}
const { count, table } = win.HEALTH_CLIS;
const row = (state) => ({ state, busyCards: [], busyProcesses: [] });

test('a long CLI path loses its middle, never its executable or a partial Unicode character', () => {
  const show = (path) => win.HEALTH_CLIS.pathParts(path).join('');
  const limit = '/opt/' + 'a'.repeat(21) + '/codex';
  assert.equal(show(limit), limit);
  assert.equal(show('/opt/' + 'a'.repeat(11) + '🧰/versions/current/bin/codex'), '/opt/' + 'a'.repeat(11) + '🧰…rent/bin/codex');
});

test('the roster counts a CLI once across two machines and never reports unknown workers as idle', () => {
  const cli = row('up-to-date');
  const data = { twoMachine: true, host: { clis: { claude: cli } }, history: [], drift: { clis: { claude: {} } },
    local: { clis: { claude: { ...cli, busyProcesses: [{ role: 'review', pid: 42 }] } } } };
  const result = table(data);
  assert.deepEqual([result.tracked, result.drift, result.busy], [1, 1, 1]);
  data.host.busyUnknown = true;
  assert.equal(table(data).busy, null);
});

test('a timeout before smoke shows the update error without blaming smoke', () => {
  const history = [{ machine: 'host', status: 'failed', smokeOk: null, error: 'update timed out after 300s' }];
  const result = table({ host: { clis: {} }, history }).history[0];
  assert.match(result.verdict, /update timed out after 300s/);
  assert.doesNotMatch(result.verdict, /Smoke failed/);
});

test('unknown usage requires force and an active worker locks only its machine until it finishes or goes stale', () => {
  const clis = { codex: { ...row('update-available'), version: '1', latest: '2', canUpdate: true } };
  const worker = { cli: 'claude', state: 'verifying' };
  const data = { twoMachine: true, host: { clis, worker }, local: { clis, busyUnknown: true }, history: [], drift: { clis: {} } };
  const actions = (role) => table(data, { role }).rows[0].cells.map((c) => c.update);
  assert.deepEqual(actions('member'), [null, null]);
  assert.deepEqual(actions('admin'), [null, { machine: 'local', cli: 'codex', force: true }]);
  worker.stale = true;
  assert.equal(table(data).polling, false);
  assert.deepEqual(actions('admin')[0], { machine: 'host', cli: 'codex' });
});

test('a cached latest cannot suggest a downgrade or an update from a missing version', () => {
  const clis = {
    claude: { ...row('up-to-date'), version: '2.1.341', latest: '2.1.340' },
    codex: { ...row('not-installed'), version: null, latest: '0.171.0' },
    opencode: { ...row('below-minimum'), version: '2.9.0', latest: '2.10.0' },
    antigravity: { ...row('below-minimum'), version: '1.10.0', latest: '1.9.0' },
  };
  const { rows } = table({ host: { clis }, history: [] });
  assert.deepEqual(rows.map((r) => r.cells[0].versions), ['2.1.341', '', '2.9.0 → 2.10.0', '1.10.0']);
});

test('unknown and absent versions never inflate the badge or claim to be current', () => {
  const host = { clis: { claude: row('update-available'), codex: row('up-to-date'),
    opencode: row('not-installed'), antigravity: row('latest-unknown') } };
  const data = { twoMachine: false, host, history: [], drift: { clis: {} } };
  assert.equal(count(data), 1);
  const single = table(data);
  assert.deepEqual(single.columns, ['Host']);
  assert.equal(single.rows[1].cells[0].status[0], 'Up to date');
  assert.equal(single.rows[3].cells[0].status[0], 'Latest version unknown');
  assert.ok(single.rows.every((r) => !r.drift));
  data.twoMachine = true;
  data.local = { clis: { ...host.clis, claude: row('below-minimum'), codex: row('updating') } };
  data.drift.clis.claude = { host: '2', local: '1' };
  assert.equal(count(data), 2);
  const pair = table(data);
  assert.deepEqual(pair.columns, ['Host', 'Local']);
  assert.deepEqual(pair.rows.map((r) => r.drift), [true, false, false, false]);
});

test('busy cards, processes and unknown usage coexist without disclosing admin output or offering a null command', () => {
  const cli = { ...row('latest-unknown'), manualCommand: null, busyCards: [{ issue: 412, step: 'build' }],
    busyProcesses: [{ role: 'foreman', pid: 42 }] };
  const data = { twoMachine: false, host: { clis: { claude: cli }, busyUnknown: true },
    history: [{ machine: 'host', outputTail: 'log' }] };
  const model = (role) => table(data, { role });
  const cell = (role) => model(role).rows[0].cells[0];
  assert.deepEqual(cell('member').busy, ['#412 (build)', 'foreman (PID 42)', 'Busy state unknown']);
  assert.equal(cell('admin').copy, false);
  cli.manualCommand = 'claude update';
  assert.equal(cell('admin').copy, true);
  assert.equal(cell('member').copy, false);
  assert.equal(model('member').history[0].output, false);
  assert.equal(model('admin').history[0].output, 'log');
});
