// SPDX-License-Identifier: Apache-2.0
// One set of filters and tabs for single-project and read-only code audits.
window.DASH_APP.part('heals-audit-tabs', ({ inst, redrawNow, resetFilters, auditLabel, defaultPrio }) => {
  const { h } = inst.deps;
  let pager;
  function page(rows) {
    const size = 50;
    if (rows.length <= size) return { shown: rows, more: [] };
    const key = JSON.stringify([inst.cfg.key, inst.ui.cur?.repo, inst.ui.tab]);
    let shown;
    pager = inst.deps.S.ctx.more(key, rows, part => {
      // A click changes the visible IDs for the selection bar as well as the rows.
      if (shown) redrawNow(inst);
      else shown = part;
    }, size, pager);
    pager.dataset.key = key;
    return { shown, more: [pager] };
  }

  function controls(projects) {
    const tiles = h('div', 'vfy-kpis cols-3'), tabs = h('div', 'vfy-tabs');
    const combined = { hidden: {} };
    for (const [key, label, title, status, tone, sub] of [
      ['open', 'Open', 'Open Verified', '', '', inst.cfg.lede],
      ['filed', 'Filed & Landed', 'Filed & Verified', 'Tracked', 'ok', 'Re-checked automatically after landing'],
      ['dismissed', 'Dismissed', 'Dismissed', 'Intentional', 'quiet', 'Excluded from future runs'],
    ]) {
      combined[key] = projects.flatMap(data => data[key]);
      combined.hidden[key] = projects.reduce((n, data) => n + (data.hidden?.[key] || 0), 0);
      const active = inst.ui.tab === key, value = auditLabel(combined, key);
      const onClick = () => { inst.ui.tab = key; redrawNow(inst); };
      tiles.append(inst.verify.kpiTileEl({ label: title, value, active, onClick, sub,
        status: status || value, tone: tone || (combined.open.length ? 'bad' : 'ok') }));
      const tab = h('button', active ? 'active' : '', label + ' ');
      tab.append(h('span', 'vfy-count', `(${value})`));
      tab.type = 'button';
      tab.setAttribute('aria-pressed', String(active));
      tab.addEventListener('click', onClick);
      tabs.append(tab);
    }
    return { tiles, tabs, combined };
  }

  function filters(data) {
    const bar = h('div', 'sh-chips sh-ssot-filters');
    bar.dataset.key = 'filters';
    bar.setAttribute('role', 'group'); bar.setAttribute('aria-label', `Filter ${inst.cfg.name} findings by condition`);
    const by = new Map();
    for (const f of data.open) {
      for (const key of [f.condition, defaultPrio(inst, f.condition)]) by.set(key, (by.get(key) || 0) + 1);
    }
    inst.chips.forEach(({ label, chip, tone, key: k }) => {
      const b = h('button', `sh-chip sh-ssot-cond-${chip}`);
      b.type = 'button'; b.dataset.cond = k; b.dataset.focus = `${inst.cfg.prefix}-cond:${k}`; b.dataset.key = `cond:${k}`;
      b.setAttribute('aria-pressed', String(inst.ui.cond === k));
      b.append(h('span', `sh-dot sh-audit-dot-${tone || 'all'}`, ''), `${label} `, h('span', 'sh-chip-n', k === 'all' ? auditLabel(data, 'open') : String(by.get(k) || 0)));
      b.addEventListener('click', () => { inst.ui.cond = k; redrawNow(inst); });
      bar.append(b);
    });
    const search = h('input', 'sh-search'), reset = h('button', 'btn btn-quiet', 'Reset');
    search.type = 'search';
    search.placeholder = 'Filter findings (/)';
    search.setAttribute('aria-label', search.placeholder);
    search.dataset.focus = `${inst.cfg.prefix}-search`;
    search.value = inst.ui.query;
    search.addEventListener('input', () => { inst.ui.query = search.value; redrawNow(inst); });
    reset.type = 'button';
    reset.addEventListener('click', () => { resetFilters(inst); redrawNow(inst); });
    bar.append(search, reset);
    return bar;
  }
  return { controls, filters, page };
});
