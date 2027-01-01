// SPDX-License-Identifier: Apache-2.0
// One set of filters and tabs for single-project and read-only code audits.
window.DASH_APP.part('heals-audit-tabs', ({ inst, redrawNow, resetFilters, auditLabel, countLabel }) => {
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
    const showUnjudged = Boolean(inst.cfg.showUnjudgedCount);
    const tiles = h('div', `vfy-kpis cols-${showUnjudged ? 4 : 3}`), tabs = h('div', 'vfy-tabs');
    const combined = { hidden: {}, projects };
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
    if (showUnjudged) {
      const uCount = projects.reduce((n, data) => n + (Array.isArray(data.unjudged) ? data.unjudged.length : 0), 0);
      const onUnjudged = () => {
        const el = inst.deps.S.parts?.panes?.[inst.cfg.key]?.querySelector('.sh-unjudged');
        el?.scrollIntoView?.({ block: 'nearest' });
      };
      tiles.append(inst.verify.kpiTileEl({
        label: 'Unjudged', value: String(uCount), active: false, onClick: onUnjudged,
        sub: uCount ? 'Model refused; watermark held' : 'No unjudged candidates',
        status: uCount ? 'Held' : 'Clear', tone: uCount ? 'warn' : 'ok',
      }));
      const uTab = h('button', '', 'Unjudged ');
      uTab.append(h('span', 'vfy-count', `(${uCount})`));
      uTab.type = 'button';
      uTab.disabled = !uCount;
      uTab.addEventListener('click', onUnjudged);
      tabs.append(uTab);
    }
    return { tiles, tabs, combined };
  }

  // The resource and signal chips of a scanner with cfg.resources and cfg.signals. Each signal narrows the list.
  function facetChips(data, bar) {
    const { prefix, resources, signals } = inst.cfg, { ui } = inst;
    const label = (key, match) => countLabel((data.projects || [data]).map((d) => inst.countOf(d, key, match))
      .reduce((sum, c) => ({ n: sum.n + c.n, hidden: sum.hidden + c.hidden }), { n: 0, hidden: 0 }));
    const add = (text, key, count, on, click) => {
      const b = h('button', 'sh-chip', `${text} `);
      b.type = 'button'; b.dataset.focus = `${prefix}-${key}`; b.dataset.key = key;
      b.setAttribute('aria-pressed', String(on));
      b.append(h('span', 'sh-chip-n', count));
      b.addEventListener('click', () => { click(); redrawNow(inst); });
      bar.append(b);
      return b;
    };
    add('All', 'cond:all', auditLabel(data, 'open'), ui.cond === 'all' && !ui.signals.size, () => { ui.cond = 'all'; ui.signals.clear(); }).dataset.cond = 'all';
    resources.forEach((r) => {
      add(r.label, `cond:${r.label}`, label(r.label, (f) => f.resource === r.label), ui.cond === r.label, () => { ui.cond = r.label; }).dataset.cond = r.label;
    });
    signals.forEach((s) => {
      add(s.label, `signal:${s.key}`, label(s.key, (f) => s.match(f, inst)), ui.signals.has(s.key),
        () => { if (!ui.signals.delete(s.key)) ui.signals.add(s.key); }).dataset.signal = s.key;
    });
  }

  function conditionChips(data, bar) {
    const by = new Map();
    for (const f of data.open) {
      by.set(f.condition, (by.get(f.condition) || 0) + 1);
    }
    inst.chips.forEach(({ label, chip, tone, key: k }) => {
      const b = h('button', `sh-chip sh-ssot-cond-${chip}`);
      b.type = 'button'; b.dataset.cond = k; b.dataset.focus = `${inst.cfg.prefix}-cond:${k}`; b.dataset.key = `cond:${k}`;
      b.setAttribute('aria-pressed', String(inst.ui.cond === k));
      b.append(h('span', `sh-dot sh-audit-dot-${tone || 'all'}`, ''), `${label} `, h('span', 'sh-chip-n', k === 'all' ? auditLabel(data, 'open') : String(by.get(k) || 0)));
      b.addEventListener('click', () => { inst.ui.cond = k; redrawNow(inst); });
      bar.append(b);
    });
    const disputedCount = data.open.filter((f) => inst.isDisputed?.(f)).length;
    if (disputedCount > 0) {
      const disBtn = h('button', `btn sh-disputed-toggle${inst.ui.showDisputed ? ' is-on' : ''}`, `Show Disputed (${disputedCount})`);
      disBtn.type = 'button';
      disBtn.dataset.act = `${inst.cfg.prefix}-show-disputed`;
      disBtn.dataset.focus = `${inst.cfg.prefix}-show-disputed`;
      disBtn.dataset.key = 'show-disputed';
      disBtn.setAttribute('aria-pressed', String(Boolean(inst.ui.showDisputed)));
      disBtn.addEventListener('click', () => { inst.ui.showDisputed = !inst.ui.showDisputed; redrawNow(inst); });
      bar.append(disBtn);
    }
  }

  function filters(data) {
    const bar = h('div', 'sh-chips sh-ssot-filters'), facets = Boolean(inst.cfg.resources);
    bar.dataset.key = 'filters';
    bar.setAttribute('role', 'group'); bar.setAttribute('aria-label', `Filter ${inst.cfg.name} findings by ${facets ? 'resource or signal' : 'condition'}`);
    (facets ? facetChips : conditionChips)(data, bar);
    const search = h('input', 'sh-search'), reset = h('button', 'btn btn-quiet', 'Reset');
    search.type = 'search';
    search.placeholder = inst.cfg.searchHint || 'Filter findings (/)';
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
