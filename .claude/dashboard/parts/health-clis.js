// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  const rules = window.HEALTH_CLIS;
  let current, checkedBadge;
  // GET can publish its own reading without admin output before or after the response arrives.
  function readingKey(data) {
    return JSON.stringify(data, (key, value) => {
      if (key === 'outputTail') return undefined;
      if (!value || typeof value !== 'object' || Array.isArray(value)) return value;
      return Object.fromEntries(Object.keys(value).sort().map((k) => [k, value[k]]));
    });
  }
  function read(ctx, check = false) {
    const request = current;
    request.pending = true;
    request.error = null;
    const reply = check ? ctx.post('api/clis/check', {}) : window.fetch('api/clis');
    reply.then(async (res) => {
      if (!res.ok) throw new Error((await res.text()).trim() || `HTTP ${res.status}`);
      const data = await res.json();
      if (!rules.valid(data)) throw new Error('Invalid CLI status');
      request.data = data;
      if (check && current === request) {
        request.key = request.cacheKey;
        // A failed Local probe prevents publication. Keep the count across visits until the feed changes.
        checkedBadge = { key: request.key, count: rules.count(data) };
      }
      request.liveKey = readingKey(data);
    }).catch((e) => {
      request.error = [check ? 'Could not check AI CLIs' : 'Could not read api/clis', e.message];
    }).finally(() => {
      request.pending = false;
      if (current !== request) return;
      ctx.redraw();
      if (check) window.DASH_APP.redrawSub();
    });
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
    if (item.stage) td.append(h('div', null, item.stage));
    for (const busy of item.busy) td.append(ctx.chip(busy, 'warn'));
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
      head.append(button(ctx, 'Check now', () => { read(ctx, true); ctx.redraw(); }, current.pending));
    }
    return head;
  }
  function view(ctx, cache, button) {
    const key = readingKey(cache), h = ctx.h, box = h('div', 'health-clis');
    if (!current) {
      current = { key };
      read(ctx);
    }
    current.cacheKey = key;
    if (current.key !== key) current.key = null;
    const live = current.data && (current.key === key || current.liveKey === key);
    const data = live ? current.data : cache;
    if (current.pending) box.append(h('div', 'ct-dim', 'Reading AI CLIs…'));
    if (current.error) box.append(ctx.state('error', ...current.error));
    box.append(header(ctx, button, live, data));
    if (!rules.valid(data)) {
      if (data) box.append(ctx.state('error', 'Invalid CLI cache', 'Health returned an invalid CLI reading.'));
      else if (!current.pending && !current.error) box.append(h('div', null, 'No cached CLI reading.'));
      return box;
    }
    const model = rules.table(data, window.DASH_APP.update?.me());
    const table = h('table', 'metrics-table cli-versions'), tr = table.createTHead().insertRow();
    tr.append(h('th', null, 'CLI'), ...model.columns.map((name) => h('th', null, name)));
    const body = table.createTBody();
    for (const row of model.rows) {
      const line = body.insertRow(), name = h('th', null, row.cli);
      if (row.drift) { line.className = 'cli-drift'; name.append(ctx.chip('Drift', 'warn')); }
      line.append(name, ...row.cells.map((item) => cell(ctx, item)));
    }
    box.append(table, h('strong', null, 'Update history'));
    if (!model.history.length) box.append(h('div', 'ct-dim', 'No updates recorded.'));
    for (const item of model.history) {
      const entry = h('div', 'cli-entry', item.title);
      entry.append(h('div', 'ct-dim', `${ctx.when(item.ts)} · ${item.verdict}`));
      if (item.output) {
        const details = h('details');
        details.append(h('summary', null, 'Show output'), h('pre', null, item.output));
        entry.append(details);
      }
      box.append(entry);
    }
    return box;
  }
  window.DASH_APP.part('health-clis', () => ({ view, count, leave() { current = null; } }));
})();
