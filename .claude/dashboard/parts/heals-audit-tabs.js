// SPDX-License-Identifier: Apache-2.0
// One set of filters and tabs for single-project and read-only code audits.
window.DASH_APP.readAudit = async (params, signal) => {
  const res = await window.fetch('api/audit-findings?' + new URLSearchParams(params), { cache: 'no-store', signal });
  if (!res.ok) throw new Error(await res.text() || String(res.status));
  return res.json();
};
window.DASH_APP.part('heals-audit-tabs', ({ inst, redrawNow, resetFilters, auditLabel, countLabel, filedStates }) => {
  const { h } = inst.deps;
  const { ui, cfg } = inst;
  const pages = new Map();
  const size = 50;
  let scope, detail, focusRepo, serial = 0;

  function refresh(repo) {
    const state = pages.get(repo);
    if (state?.revision) pages.set(repo, { number: state.number });
  }

  function suspend() {
    ui.auditConfirm?.reset();
    ui.retry = null;
    detail = null;
    focusRepo = undefined;
    for (const [repo, state] of pages) {
      if (state.revision && !state.result) pages.delete(repo);
    }
  }

  function focusPage(sec) {
    if (focusRepo === undefined) return;
    const state = pages.get(focusRepo);
    if (state?.revision && !state.result && !state.error) return;
    const root = [...sec.querySelectorAll('.sh-ssot-group')].find(g => g.dataset.repo === focusRepo) || sec;
    focusRepo = undefined;
    const row = root.querySelector('[data-pair]') || root.querySelector('.sh-audit-pages button:enabled');
    if (!row) return;
    if (row.hasAttribute('data-pair')) row.tabIndex = -1;
    inst.deps.S.ctx.focusInto(row);
  }

  function reset() {
    pages.clear();
    focusRepo = undefined;
    detail = null;
    ui.checked.clear();
    ui.across = false;
    ui.selectionNote = '';
    ui.batchTarget = null;
  }

  function begin(lists) {
    const next = JSON.stringify([lists.map(x => x.repo), ui.tab, ui.cond, ui.query, ui.showDisputed, [...ui.signals]]);
    if (scope !== next) reset();
    scope = next;
  }

  const read = window.DASH_APP.readAudit;

  function params(repo) {
    const q = { repo, audit: cfg.prefix, status: ui.tab };
    if (ui.tab === 'open') {
      if (ui.cond !== 'all') q[cfg.resources ? 'resource' : 'condition'] = ui.cond;
      if (cfg.signals) {
        if (ui.signals.has('hot')) q.hot = '1';
        if (ui.signals.has('disputed')) q.disputed = 'only';
      } else if (!ui.showDisputed) q.disputed = 'hide';
      if (ui.query.trim()) q.q = ui.query.trim();
    }
    return q;
  }

  function button(text, onClick, disabled = false) {
    const b = h('button', 'btn btn-quiet', text);
    b.type = 'button';
    b.disabled = disabled || ui.busy;
    b.addEventListener('click', onClick);
    return b;
  }

  function move(repo, number) {
    const state = pages.get(repo);
    if (number !== state.number && !ui.across) ui.checked.clear();
    detail = null;
    focusRepo = repo;
    if (state.matches) {
      state.number = number;
      state.serial = ++serial;
    } else {
      pages.set(repo, { number });
      if (ui.cur?.repo === repo) ui.cur.pending = true;
    }
    redrawNow(inst);
  }

  // Never join pages from two stores. A new arrival can shift every page boundary.
  async function matching(repo, state, first) {
    const query = params(repo);
    const rows = [];
    for (let n = 1; n <= Math.ceil(first.total / size); n++) {
      if (pages.get(repo) !== state) return;
      const part = n === first.page ? first : await read({ ...query, page: n });
      if (!first.revision || part.revision !== first.revision || part.total !== first.total ||
          part.page !== n || !Array.isArray(part.rows) || part.rows.length !== Math.min(size, first.total - rows.length)) {
        throw new Error('Audit results changed. Reload the findings and try again.');
      }
      rows.push(...part.rows);
    }
    if (rows.some(f => !f.pairId || !f.version) || new Set(rows.map(f => f.pairId)).size !== rows.length) {
      throw new Error('Missing or duplicate finding identities. Reload the findings.');
    }
    state.matches = rows;
  }

  async function selectMatching(repo) {
    const state = pages.get(repo);
    if (!state || state.loading || ui.busy) return;
    state.loading = true;
    ui.selectionNote = '';
    try {
      if (!state.matches) {
        redrawNow(inst);
        await matching(repo, state, state.result);
      }
      if (pages.get(repo) !== state) return;
      ui.across = true;
      ui.checked.clear();
      for (const f of state.matches) ui.checked.add(f.pairId);
      ui.cur.identities = new Map(state.matches.map(f => [f.pairId, f]));
    } catch (err) {
      if (pages.get(repo) === state) {
        ui.selectionNote = err.message;
        refresh(repo);
      }
    } finally {
      state.loading = false;
      redrawNow(inst);
    }
  }

  function page(rows, repo = '', revision = '') {
    let state = pages.get(repo);
    if (!state || state.revision !== revision) {
      const number = state?.number || 1;
      state = { number, revision, serial: ++serial };
      pages.set(repo, state);
      if (revision || ui.cur?.data.totals) detail = null;
      if (revision) {
        read({ ...params(repo), page: number }).then(async result => {
          if (!Array.isArray(result.rows) || !Number.isInteger(result.total) || !result.totals ||
              !Number.isInteger(result.page)) throw new Error('Invalid findings page.');
          if (ui.across && ui.checked.size) await matching(repo, state, result);
          state.result = result;
          state.number = result.page;
        }).catch(err => { state.error = err.message; }).finally(() => {
          if (pages.get(repo) === state) redrawNow(inst);
        });
      }
    }
    const result = state.result;
    if (state.loading || (revision && !result)) {
      const bar = h('div', 'sh-chips sh-audit-pages');
      bar.setAttribute('role', 'status');
      bar.dataset.key = 'page:' + state.serial;
      if (state.error) bar.append(inst.deps.said(h('span', 'sh-hint'), 'Cannot load findings. ' + state.error, { repo }));
      else bar.append('Loading findings…');
      if (state.error) bar.append(button('Retry', () => move(repo, state.number)));
      return { shown: [], more: [bar], pending: true };
    }
    const total = result ? result.total : rows.length;
    state.number = Math.min(state.number, Math.max(1, Math.ceil(total / size)));
    const start = (state.number - 1) * size;
    if (!revision) state.matches = rows;
    const shown = state.matches ? state.matches.slice(start, start + size) : result.rows;
    const view = { shown, result, total, matches: state.matches };
    if (!revision && total <= size) return { ...view, more: [] };
    const range = inst.verify.resultBar(start, shown.length, total, delta => move(repo, state.number + delta), ui.busy);
    range.dataset.key = 'range:' + state.serial;
    return { ...view, more: [range] };
  }

  function results(x, data) {
    const rev = data.findingsRev;
    const rows = rev ? [] : ui.tab === 'open'
      ? inst.filter(data.open, ui.cond, ui.query, ui.showDisputed) : data[ui.tab];
    const view = page(rows, x.repo, rev);
    if (view.result) {
      const r = view.result;
      data.totals = r.totals;
      data.conditions = r.conditions;
      data.counts = { ...r.resourceCounts, ...r.signalCounts };
      if (r.filedCounts) data.filedCounts = r.filedCounts;
    }
    return view;
  }

  function evidence(x, f) {
    const { said } = inst.deps;
    const box = h('div', 'sh-audit-evidence');
    const key = JSON.stringify([x.repo, f.pairId, f.version, ui.tab]);
    box.dataset.key = key;
    const current = detail?.key === key ? detail : null;
    const load = () => {
      const request = { key };
      detail = request;
      if (f.version) read({ repo: x.repo, audit: cfg.prefix, status: ui.tab, id: f.pairId, version: f.version }).then(result => {
        if (result.finding?.pairId !== f.pairId) throw new Error('Finding changed.');
        request.finding = result.finding;
      }).catch(err => { request.error = err.message; }).finally(() => {
        if (detail === request) redrawNow(inst);
      });
      redrawNow(inst);
    };
    const toggle = button(current ? 'Close evidence' : 'Full evidence and card', () => {
      if (detail?.key === key) { detail = null; redrawNow(inst); }
      else load();
    });
    toggle.setAttribute('aria-expanded', String(Boolean(current)));
    if (f.previewCut) box.append(h('span', 'sh-hint', 'Short preview '));
    box.append(toggle);
    if (current) {
      const full = f.version ? current.finding : f;
      if (current.error) box.append(said(h('p', 'why-block'), current.error, x), button('Retry', load));
      else if (!full) box.append(h('span', 'sh-hint', 'Loading evidence…'));
      else {
        for (const [name, span] of Object.entries(full)) {
          if (span?.quote) box.append(said(h('p', 'why-block'), name + ' · ' + span.quote, x));
        }
        const corr = full.corroboration;
        const checkLabel = full.status === 'Verified' ? 'Verified' : 'Checked';
        const verifyLines = [
          full.landedSha ? `Landed revision: ${full.landedSha}` : '',
          full.verifiedSha ? `${checkLabel} revision: ${full.verifiedSha}` : '',
          full.verifiedAt ? `${checkLabel} at: ${full.verifiedAt}` : '',
          full.verifyReason ? `Verification reason: ${full.verifyReason}` : '',
        ];
        if (ui.tab === 'filed' && full.status) verifyLines.unshift(`Status: ${full.status}`);
        for (const text of [...verifyLines, full.quote, corr?.by, corr?.note, corr?.counterLoc, corr?.counterQuote,
          full.complexity, full.amplifier, full.invariant, full.measured?.text, full.card?.title, full.card?.body, full.body]) {
          if (text) box.append(said(h('p', 'why-block'), text, x));
        }
      }
    }
    return box;
  }

  function filedCountsOf(data) {
    const sum = Object.fromEntries(filedStates.map((s) => [s, 0]));
    for (const d of data.projects || [data]) {
      const fc = d.filedCounts;
      if (fc && typeof fc === 'object' && !Array.isArray(fc)) {
        if (filedStates.some((s) => !Number.isInteger(fc[s]) || fc[s] < 0)) return null;
        for (const s of filedStates) sum[s] += fc[s];
      } else if (d.hidden?.filed > 0) {
        return null;
      } else if (Array.isArray(d.filed)) {
        for (const f of d.filed) {
          const st = f?.status == null || f.status === '' ? 'Filed' : f.status;
          if (Object.hasOwn(sum, st)) sum[st]++;
        }
      }
    }
    return sum;
  }

  function filedSummary(data, cmd) {
    const counts = filedCountsOf(data);
    if (!counts) {
      return { counts: null, status: 'Tracked', tone: 'quiet',
        sub: `Status counts load with findings · Run \`${cmd}\` after fixes land.` };
    }
    const total = filedStates.reduce((n, s) => n + counts[s], 0);
    if (!total) {
      return { counts, status: 'None', tone: 'quiet', sub: `Run \`${cmd}\` after fixes land.` };
    }
    const status = counts['Still present'] > 0 ? `${counts['Still present']} still present`
      : counts['Could not verify'] > 0 ? `${counts['Could not verify']} could not verify`
        : counts.Landed > 0 ? `${counts.Landed} awaiting verify`
          : counts.Verified === total ? 'All verified' : 'Filed';
    const tone = counts['Still present'] > 0 ? 'bad'
      : counts['Could not verify'] > 0 || counts.Landed > 0 ? 'warn'
        : counts.Verified === total ? 'ok' : 'quiet';
    const breakdown = [
      `${counts.Filed} filed`,
      `${counts.Landed} landed awaiting verification`,
      `${counts.Verified} verified`,
      `${counts['Still present']} still present`,
      `${counts['Could not verify']} could not verify`,
    ].join(' · ');
    const hint = counts.Landed > 0 || counts['Still present'] > 0 || counts['Could not verify'] > 0
      ? `Run \`${cmd}\` to check landed fixes.`
      : counts.Filed > 0 ? `Run \`${cmd}\` after fixes land.` : `Run \`${cmd} <pair id>\` to recheck a verified fix.`;
    return { counts, status, tone, sub: `${breakdown} · ${hint}` };
  }

  function controls(projects) {
    const showUnjudged = Boolean(inst.cfg.showUnjudgedCount);
    const tiles = h('div', `vfy-kpis cols-${showUnjudged ? 4 : 3}`), tabs = h('div', 'vfy-tabs');
    const combined = { projects };
    const filed = filedSummary(combined, `conveyor.sh ${inst.cfg.prefix}-audit verify`);
    for (const [key, label, title, status, tone, sub] of [
      ['open', 'Open', 'Open Verified', '', '', inst.cfg.lede],
      ['filed', 'Filed & Landed', 'Filed & Landed', filed.status, filed.tone, filed.sub],
      ['dismissed', 'Dismissed', 'Dismissed', 'Intentional', 'quiet', 'Excluded from future runs'],
    ]) {
      combined[key] = projects.flatMap(data => data[key]);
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
        sub: uCount ? 'Review incomplete · Watermark held' : 'No unjudged candidates',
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
    const label = (key, match) => countLabel(data, d => inst.countOf(d, key, match));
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
    let disputedCount = 0;
    for (const d of data.projects || [data]) {
      if (d.conditions) {
        for (const [key, n] of Object.entries(d.conditions)) by.set(key, (by.get(key) || 0) + n);
        disputedCount += d.counts.disputed;
      } else {
        for (const f of d.open) by.set(f.condition, (by.get(f.condition) || 0) + 1);
        disputedCount += d.open.filter(f => inst.isDisputed?.(f)).length;
      }
    }
    inst.chips.forEach(({ label, chip, tone, key: k }) => {
      const b = h('button', `sh-chip sh-ssot-cond-${chip}`);
      b.type = 'button'; b.dataset.cond = k; b.dataset.focus = `${inst.cfg.prefix}-cond:${k}`; b.dataset.key = `cond:${k}`;
      b.setAttribute('aria-pressed', String(inst.ui.cond === k));
      b.append(h('span', `sh-dot sh-audit-dot-${tone || 'all'}`, ''), `${label} `, h('span', 'sh-chip-n', k === 'all' ? auditLabel(data, 'open') : String(by.get(k) || 0)));
      b.addEventListener('click', () => { inst.ui.cond = k; redrawNow(inst); });
      bar.append(b);
    });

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
  return { controls, filters, page, results, begin, suspend, evidence, refresh, focusPage, selectMatching, filedCountsOf, filedSummary };
});
