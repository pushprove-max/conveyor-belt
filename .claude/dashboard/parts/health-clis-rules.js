// SPDX-License-Identifier: Apache-2.0
// GET api/clis and Health's cliVersions share dashboard_clis.py's machine and drift records.
(() => {
  'use strict';
  const states = {
    'up-to-date': ['Up to date', 'ok'],
    'update-available': ['Update available', 'info'],
    'below-minimum': ['Below minimum', 'bad'],
    'latest-unknown': ['Latest version unknown', 'warn'],
    'not-installed': ['Not installed', 'quiet'],
    updating: ['Updating', 'info'],
  };
  const machines = (data) => data.twoMachine ? ['host', 'local'] : ['host'];
  const label = (key) => key === 'host' ? 'Host' : 'Local';
  const object = (x) => x && typeof x === 'object' && !Array.isArray(x);
  function valid(data) {
    return typeof data?.twoMachine === 'boolean' && Array.isArray(data.history) && data.history.every(object)
      && object(data.drift?.clis) && machines(data).every((key) => {
        const rows = data[key]?.clis;
        return object(rows) && (Object.keys(rows).length || data[key].error)
          && Object.values(rows).every((r) => object(r) && Object.hasOwn(states, r.state)
            && (r.version == null || typeof r.version === 'string') && (r.latest == null || typeof r.latest === 'string')
            && (r.path == null || typeof r.path === 'string')
            && Array.isArray(r.busyCards) && r.busyCards.every(object)
            && Array.isArray(r.busyProcesses) && r.busyProcesses.every(object));
      });
  }
  function count(data) {
    if (!valid(data)) return 0;
    return machines(data).flatMap((key) => Object.values(data[key].clis))
      .filter((r) => r.state === 'update-available' || r.state === 'below-minimum').length;
  }
  function newer(r) {
    if (!r.version || !r.latest) return false;
    if (r.state === 'update-available') return true;
    // These states take precedence over the engine's version comparison.
    if (r.state !== 'below-minimum' && r.state !== 'updating') return false;
    const installed = r.version.split('.'), latest = r.latest.split('.');
    for (let i = 0; i < Math.max(installed.length, latest.length); i++) {
      const delta = Number(latest[i] ?? 0) - Number(installed[i] ?? 0);
      if (delta !== 0) return delta > 0;
    }
    return false;
  }
  const active = (worker) => !worker?.stale && ['starting', 'updating', 'verifying'].includes(worker?.state);
  function cell(data, key, cli, admin) {
    const machine = data[key];
    const r = machine.clis[cli];
    if (!r) return { error: machine.error || 'No CLI reading' };
    const busy = [
      ...r.busyCards.map((c) => [c.project, c.issue ? `#${c.issue}` : c.card, c.step && `(${c.step})`].filter(Boolean).join(' ')),
      ...r.busyProcesses.map((p) => `${p.role} (PID ${p.pid})`),
    ];
    if (machine.busyUnknown) busy.push('Busy state unknown');
    const worker = machine.worker;
    const stage = worker?.cli === cli && active(worker) ? worker.state : null;
    const available = newer(r);
    const version = r.version || (r.path ? 'Version unknown' : '');
    return {
      status: states[stage ? 'updating' : r.state], path: r.path, stage, busy,
      versions: available ? `${version} → ${r.latest}` : version,
      update: admin && available && r.canUpdate === true && !active(worker) && r.state !== 'updating'
        ? { machine: key, cli, ...(busy.length && { force: true }) } : null,
      notes: [r.latestError, r.manualReason].filter(Boolean),
      copy: admin && !r.canUpdate && typeof r.manualCommand === 'string' && Boolean(r.manualCommand.trim()),
      manualCommand: r.manualCommand,
    };
  }
  // Leave the executable visible even when the directory needs a second cut in a narrow box.
  function pathParts(path) {
    const chars = Array.from(path), tail = Math.min(14, Math.floor(chars.length / 2));
    return [chars.length > 32 ? chars.slice(0, 17).join('') + '…' : chars.slice(0, chars.length - tail).join(''),
      chars.slice(chars.length - tail).join('')];
  }
  function compactField(setting, draft) {
    const format = (n) => n === 'cli' ? '' : Number(n).toLocaleString('en-US');
    const text = draft ?? format(setting.value);
    const n = /^(?:\d+|\d{1,3}(?:,\d{3})+)$/.test(text) ? Number(text.replaceAll(',', '')) : NaN;
    const value = text === '' ? 'cli' : n;
    const invalid = value !== 'cli' && !(n >= 100000 && n <= 1000000);
    return { text, value, invalid, changed: String(value) !== setting.value,
      reset: setting.value !== setting.default,
      note: setting.default === 'cli' ? "Default: the CLI's own limit" : 'Default ' + format(setting.default) };
  }
  function table(data, me) {
    const keys = machines(data), admin = window.UPDATE_RULES.isAdmin(me);
    const names = new Set(keys.flatMap((key) => Object.keys(data[key].clis)));
    const readings = keys.flatMap((key) => Object.values(data[key].clis));
    return {
      admin,
      tracked: names.size,
      drift: [...names].filter((cli) => data.twoMachine && Object.hasOwn(data.drift.clis, cli)).length,
      busy: keys.some((key) => data[key].busyUnknown || data[key].error) ? null
        : readings.reduce((n, r) => n + r.busyCards.length + r.busyProcesses.length, 0),
      columns: keys.map(label),
      polling: keys.some((key) => active(data[key].worker)),
      rows: Array.from(names, (cli) => ({
        cli, drift: data.twoMachine && Object.hasOwn(data.drift.clis, cli),
        comparable: data.twoMachine && !data.drift.error && keys.every((key) => data[key].clis[cli]?.version),
        cells: keys.map((key) => cell(data, key, cli, admin)),
      })),
      history: data.history.map((item) => ({
        title: `${label(item.machine)} · ${item.cli} · ${item.fromVersion || '?'} → ${item.toVersion || '?'} · ${item.status}`,
        verdict: [item.error, item.smokeOk === true ? 'Smoke passed' : item.smokeOk === false ? 'Smoke failed' : 'No smoke result',
          item.modelsCount != null && `${item.modelsCount} models refreshed`].filter(Boolean).join(' · '),
        ts: item.ts, output: admin && item.outputTail,
      })),
    };
  }
  window.HEALTH_CLIS = { valid, count, table, pathParts, compactField };
})();
