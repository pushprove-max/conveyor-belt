// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  const rules = window.HEALTH_CLIS;
  let current, pendingCheck, checkedBadge;
  // GET can publish its own reading without admin output before or after the response arrives.
  function readingKey(data) {
    return JSON.stringify(data, (key, value) => {
      if (key === 'outputTail') return undefined;
      if (!value || typeof value !== 'object' || Array.isArray(value)) return value;
      return Object.fromEntries(Object.keys(value).sort().map((k) => [k, value[k]]));
    });
  }
  async function update(ctx, request, target) {
    const res = await ctx.post('api/clis/update', target);
    if (!res.ok) {
      const reason = res.headers.get('content-type')?.includes('application/json')
        ? (await res.json()).error : (await res.text()).trim();
      if (res.status !== 409) throw new Error(reason || `HTTP ${res.status}`);
      request.actionError = [`Could not update ${target.cli} on ${target.machine}`, reason || 'HTTP 409'];
      return;
    }
    const data = await res.json();
    if (res.status !== 202 || data?.status !== 'started' || data.machine !== target.machine
      || data.cli !== target.cli || data.worker?.cli !== target.cli || data.worker.state !== 'starting') {
      throw new Error('Invalid CLI update response');
    }
    request.data = { ...request.shown, [target.machine]: { ...request.shown[target.machine], worker: data.worker } };
    request.key = request.cacheKey;
  }
  async function fetchStatus(ctx, check) {
    const res = await (check ? ctx.post('api/clis/check', {}) : window.fetch('api/clis'));
    if (!res.ok) throw new Error((await res.text()).trim() || `HTTP ${res.status}`);
    const data = await res.json();
    if (!rules.valid(data)) throw new Error('Invalid CLI status');
    return data;
  }
  async function read(ctx, action = 'read', target) {
    if (!current || current.pending) return;
    // A click replaces a background poll. Its late reply belongs to the old view state.
    const request = { ...current, pending: action !== 'poll', readError: null };
    if (request.pending) request.actionError = null;
    current = request;
    window.clearTimeout(request.timer);
    const check = action === 'check';
    if (check) pendingCheck = request;
    let refresh = ['check', 'poll'].includes(action);
    let badgeChanged = false;
    try {
      if (target) {
        await update(ctx, request, target);
        if (!request.actionError || current !== request) return;
        refresh = true;
      }
      const data = await fetchStatus(ctx, check);
      request.data = data;
      if (refresh && (current === request || pendingCheck === request)) {
        request.key = request.cacheKey;
        // A failed Local probe prevents publication. Keep the count across visits until the feed changes.
        checkedBadge = { key: request.key, count: rules.count(data) };
        pendingCheck = null;
        badgeChanged = true;
      }
      request.liveKey = readingKey(data);
    } catch (e) {
      if (target && !refresh) request.actionError = [`Could not update ${target.cli} on ${target.machine}`, e.message];
      else if (check) request.actionError = ['Could not check AI CLIs', e.message];
      else request.readError = ['Could not read api/clis', e.message];
    } finally {
      request.timer = null;
      request.pending = false;
      if (pendingCheck === request) pendingCheck = null;
      if (current === request) ctx.redraw();
      if (badgeChanged) window.DASH_APP.redrawSub();
    }
  }
  function poll(ctx, request) {
    if (request.pending || request.timer) return;
    request.timer = window.setTimeout(() => {
      if (current === request) read(ctx, 'poll');
    }, 3000);
  }
  function cell(ctx, item) {
    const h = ctx.h, td = h('td');
    const note = (s) => ctx.text.fill(h('div', 'detail'), s, null, new Set(), 'text-sentence');
    if (item.error) { td.append(note(item.error)); return td; }
    const line = h('div', 'ct-row-wrap');
    line.append(h('span', 'ct-mono', item.versions), ctx.chip(...item.status));
    if (item.copy) line.append(ctx.rawButton(item.manualCommand, 'Copy command', 'cli-copy'));
    td.append(line);
    if (item.path) td.append(h('code', 'ct-dim', item.path));
    if (item.stage) td.append(ctx.chip(item.stage, 'info'));
    for (const busy of item.busy) td.append(ctx.chip(busy, 'warn'));
    if (item.update) {
      const force = item.update.force;
      const b = h('button', 'btn cli-update', force ? 'Update anyway' : 'Update');
      b.type = 'button';
      b.disabled = current.pending;
      const send = () => { read(ctx, 'update', item.update); ctx.redraw(); };
      if (force) {
        b.dataset.arm = JSON.stringify([item.update, item.busy]);
        ctx.twice(b, 'spend', 'Click again to update anyway', send);
      } else b.addEventListener('click', send);
      (force ? td : line).append(b);
    }
    for (const s of item.notes) td.append(note(s));
    return td;
  }
  function count(cache) {
    if (checkedBadge && checkedBadge.key !== readingKey(cache)) checkedBadge = null;
    return checkedBadge ? checkedBadge.count : rules.count(cache);
  }
  function header(ctx, button, live, data) {
    const h = ctx.h, head = h('div', 'ct-between'), title = h('div', 'ct-row-wrap');
    title.append(h('strong', null, live ? 'AI CLIs' : 'Cached AI CLIs'));
    if (data?.checkedAt) {
      const stamp = h('span', 'ct-dim', 'Checked ');
      stamp.append(ctx.since(data.checkedAt, ' ago'));
      title.append(stamp);
    }
    head.append(title);
    if (window.DASH_APP.update?.isAdmin()) {
      head.append(button(ctx, 'Check now', () => { read(ctx, 'check'); ctx.redraw(); }, current.pending));
    }
    return head;
  }
  function open(ctx, key) {
    // Rejoin the check on return so a cached GET cannot race its newer versions.
    if (pendingCheck && pendingCheck.cacheKey === key) current = pendingCheck;
    else {
      current = { key };
      read(ctx);
    }
  }
  function view(ctx, cache, button) {
    const key = readingKey(cache), h = ctx.h, box = h('div', 'health-clis');
    if (!current) open(ctx, key);
    current.cacheKey = key;
    if (current.key !== key) current.key = null;
    const live = current.data && (current.key === key || current.liveKey === key);
    const data = live ? current.data : cache;
    current.shown = data;
    if (current.pending) box.append(h('div', 'ct-dim', 'Reading AI CLIs…'));
    if (current.actionError) box.append(ctx.state('error', ...current.actionError));
    if (current.readError) box.append(ctx.state('error', ...current.readError));
    box.append(header(ctx, button, live, data));
    if (!rules.valid(data)) {
      if (data) box.append(ctx.state('error', 'Invalid CLI cache', 'Health returned an invalid CLI reading.'));
      else if (!current.pending && !current.readError) box.append(h('div', null, 'No cached CLI reading.'));
      return box;
    }
    // Regular checks refresh busy processes and cooldowns but omit admin output.
    const history = current.data?.history;
    const reading = !live && history && readingKey(history) === readingKey(data.history) ? { ...data, history } : data;
    const model = rules.table(reading, window.DASH_APP.update?.me());
    if (model.polling) poll(ctx, current);
    const stats = h('div', 'figures cli-stats');
    for (const [label, value] of [['CLIs tracked', model.tracked], ['Host / local drift', reading.twoMachine ? model.drift : 'One machine'],
      ['Busy cards & processes', model.busy ?? 'Unknown'], ['AI CLIs probe', live ? 'Live' : 'Cached']]) {
      const tile = h('div', 'figure');
      tile.append(h('span', 'figure-label', label), h('strong', 'num', String(value)));
      stats.append(tile);
    }
    box.append(stats);
    const table = h('table', 'metrics-table cli-versions'), tr = table.createTHead().insertRow();
    tr.append(h('th', null, 'CLI'), ...model.columns.map((name) => h('th', null, name)));
    const body = table.createTBody();
    for (const row of model.rows) {
      const line = body.insertRow(), name = h('th', null, row.cli);
      if (row.drift) { line.className = 'cli-drift'; name.append(ctx.chip('Drift', 'warn')); }
      line.append(name, ...row.cells.map((item, i) => {
        const td = cell(ctx, item);
        td.prepend(h('strong', 'figure-label', model.columns[i]));
        return td;
      }));
    }
    const log = h('details', 'cli-history');
    log.dataset.key = 'cli-history';
    log.append(h('summary', null, `Update history (${model.history.length})`));
    box.append(table, log);
    if (!model.history.length) log.append(h('div', 'ct-dim', 'No updates recorded.'));
    for (const item of model.history) {
      const entry = h('div', 'cli-entry', item.title);
      entry.append(h('div', 'ct-dim', `${ctx.when(item.ts)} · ${item.verdict}`));
      if (item.output) {
        const details = h('details');
        details.append(h('summary', null, 'Show output'), h('pre', null, item.output));
        entry.append(details);
      }
      log.append(entry);
    }
    return box;
  }
  function leave() {
    window.clearTimeout(current?.timer);
    current = null;
  }
  window.DASH_APP.part('health-clis', () => ({ view, count, leave }));
})();
