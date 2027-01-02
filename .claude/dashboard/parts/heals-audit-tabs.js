// SPDX-License-Identifier: Apache-2.0
// One set of filters and tabs for single-project and read-only code audits.
window.DASH_APP.readAudit = async (params, signal) => {
  const res = await window.fetch('api/audit-findings?' + new URLSearchParams(params), { cache: 'no-store', signal });
  if (!res.ok) {
    const err = new Error(await res.text() || String(res.status));
    err.status = res.status;
    throw err;
  }
  return res.json();
};
window.DASH_APP.part('heals-audit-tabs', ({ inst, redrawNow, resetFilters, auditLabel, countLabel, filedStates }) => {
  const { h } = inst.deps;
  const { ui, cfg } = inst;
  const pages = new Map();
  const size = 50;
  const ALL_KEY = '\0all';
  const CHANGED_MSG = 'Audit results changed. Reload the findings and try again.';
  const changedError = () => Object.assign(new Error(CHANGED_MSG), { changed: true });
  const rowId = r => r?.pairId ?? (r?.x?.repo !== undefined ? r.x.repo + '\0' + r.f?.pairId : undefined);
  const samePrefix = (prev, next, count, cmp) => {
    if (!prev || next.length < count) return false;
    for (let i = 0; i < count; i++) {
      if (rowId(prev[i]) !== rowId(next[i])) return false;
      if (cmp && cmp(prev[i], next[i]) !== 0) return false;
    }
    return true;
  };
  const sameOrder = (prev, next, cmp) => prev && prev.length === next.length && samePrefix(prev, next, prev.length, cmp);
  const carriedRevisionOf = state => {
    if (ui.tab !== 'open' || !state) return undefined;
    return state.number > 1 ? (state.result?.revision || state.expectedRevision) : (!state.result ? state.expectedRevision : undefined);
  };
  let scope, detail, focusRepo, serial = 0;

  function refresh(repo) {
    const state = pages.get(repo);
    if (state?.revision) {
      const expectedRevision = carriedRevisionOf(state);
      pages.set(repo, { number: state.number, expectedRevision, forRevision: expectedRevision ? state.revision : undefined });
    }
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
    if (state && (state.loading || (state.revision && !state.result && !state.error))) return;
    const root = focusRepo === ALL_KEY
      ? sec
      : [...sec.querySelectorAll('.sh-ssot-group')].find(g => g.dataset.repo === focusRepo) || sec;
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

  function move(repo, number, fresh = false) {
    const state = pages.get(repo);
    if (number !== state.number && !ui.across) ui.checked.clear();
    detail = null;
    focusRepo = repo;
    if (state.all) {
      if (!fresh && state.mergedFor >= number) {
        state.number = number;
        state.serial = ++serial;
      } else if (state.streams && ((!fresh && number !== state.number) || (fresh && number === state.number && !state.changed && number > 1))) {
        state.number = number;
        state.serial = ++serial;
        state.loading = true;
        state.error = '';
      } else {
        pages.set(repo, { all: true, number, serial: ++serial });
      }
      redrawNow(inst);
      return;
    }
    if (!fresh && state.matches) {
      state.number = number;
      state.serial = ++serial;
    } else {
      const keepRev = ui.tab === 'open' && !state.changed &&
        ((!fresh && number !== state.number) || (fresh && number === state.number));
      const expectedRevision = keepRev ? (state.result?.revision || state.expectedRevision) : undefined;
      pages.set(repo, { number, expectedRevision, forRevision: expectedRevision ? state.revision : undefined });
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
      const part = n === first.page ? first : await read({ ...query, page: n, revision: first.revision });
      if (!first.revision || part.revision !== first.revision || part.total !== first.total ||
          part.page !== n || !Array.isArray(part.rows) || part.rows.length !== Math.min(size, first.total - rows.length)) {
        throw changedError();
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

  function applyResultMeta(data, r) {
    data.totals = r.totals;
    data.conditions = r.conditions;
    data.counts = { ...r.resourceCounts, ...r.signalCounts };
    if (r.filedCounts) data.filedCounts = r.filedCounts;
  }

  function statusBar(repo, state) {
    const bar = h('div', 'sh-chips sh-audit-pages');
    bar.setAttribute('role', 'status');
    bar.dataset.key = 'page:' + state.serial;
    if (state.error) {
      const reload = Boolean(state.changed);
      bar.append(inst.deps.said(h('span', 'sh-hint'), 'Cannot load findings. ' + state.error, { repo }),
        button(reload ? 'Reload page 1' : 'Retry', () => move(repo, reload ? 1 : state.number, true)));
    } else bar.append('Loading findings…');
    return bar;
  }

  function mergeLoaded(state, compare, need) {
    const idx = state.streams.map(() => 0);
    const merged = [];
    while (merged.length < need) {
      let missing = null, best = -1;
      for (let i = 0; i < state.streams.length; i++) {
        const st = state.streams[i];
        if (idx[i] >= st.rows.length) {
          if (st.total === null || st.rows.length < st.total) { missing = st; break; }
          continue;
        }
        if (best < 0 || compare(st.rows[idx[i]], state.streams[best].rows[idx[best]]) < 0) best = i;
      }
      if (missing) return { missing };
      if (best < 0) break;
      merged.push(state.streams[best].rows[idx[best]++]);
    }
    return { merged };
  }

  function validPage(result, expectedPage, expectedRev, expectedTotal, loadedLen) {
    if (!result || !Array.isArray(result.rows) || !Number.isInteger(result.total) ||
        !result.totals || !Number.isInteger(result.page)) return false;
    if (expectedRev !== null && (!expectedRev || result.revision !== expectedRev ||
        result.total !== expectedTotal || result.page !== expectedPage ||
        result.rows.length !== Math.min(size, expectedTotal - loadedLen))) return false;
    return true;
  }

  function acceptsLagging(runId, run, lastScanId) {
    if (!runId) return true;
    const accepts = window.DASH_APP.auditStart?.acceptsScanId;
    return typeof accepts === 'function' ? accepts(run, lastScanId) : lastScanId === runId;
  }

  function ensureAllPage(state, compare) {
    const runSerial = state.serial;
    state.inFlight = runSerial;
    const stale = () => pages.get(ALL_KEY) !== state || state.inFlight !== runSerial;
    (async () => {
      const firsts = state.streams.filter(st => st.rev && st.pagesLoaded === 0);
      if (firsts.length) {
        const settled = await Promise.allSettled(firsts.map(st => read({ ...params(st.repo), page: 1 })));
        if (stale()) return;
        let firstErr = null;
        firsts.forEach((st, i) => {
          const item = settled[i];
          if (item.status === 'rejected') { firstErr ||= item.reason; return; }
          const r = item.value;
          if (!validPage(r, 1, null, null, 0)) { firstErr ||= new Error('Invalid findings page.'); return; }
          if (st.data.laggingRunId) {
            if (!acceptsLagging(st.data.laggingRunId, st.data.run, r.lastScanId)) {
              firstErr ||= new Error('Results for this run are not saved yet.');
              return;
            }
            window.DASH_APP.auditStart?.recordScopedResult?.(st.repo, cfg.key, st.data.laggingRunId, r);
          }
          st.firstResult = r;
          st.total = r.total;
          st.serverRev = r.revision;
          st.pagesLoaded = 1;
          st.rows = r.rows.map(f => ({ x: st.x, data: st.data, f }));
        });
        if (firstErr) throw firstErr;
      }
      const need = state.number * size;
      while (true) {
        const step = mergeLoaded(state, compare, need);
        if (!step.missing) {
          state.merged = step.merged;
          state.total = state.streams.reduce((sum, st) => sum + st.total, 0);
          state.number = Math.min(state.number, Math.max(1, Math.ceil(state.total / size)));
          state.mergedFor = state.number;
          break;
        }
        const st = step.missing;
        const nextPage = st.pagesLoaded + 1;
        const part = await read({ ...params(st.repo), page: nextPage, revision: st.serverRev });
        if (stale()) return;
        if (!validPage(part, nextPage, st.serverRev, st.total, st.rows.length)) {
          throw changedError();
        }
        st.rows.push(...part.rows.map(f => ({ x: st.x, data: st.data, f })));
        st.pagesLoaded = nextPage;
      }
    })().catch(err => {
      if (stale()) return;
      state.error = err.message;
      state.changed = Boolean(err.changed || (err.status === 409 && state.streams.some(st => st.serverRev)));
    }).finally(() => {
      if (stale()) return;
      state.inFlight = 0;
      state.loading = false;
      redrawNow(inst);
    });
  }

  function allOpen(projects, compare) {
    const revKey = JSON.stringify(projects.map(p => [p.x.repo, p.data.findingsRev || '']));
    const byRepo = new Map(projects.map(p => [p.x.repo, p]));
    const localOf = p => inst.filter(p.data.open, ui.cond, ui.query, ui.showDisputed, p.data.priorities)
      .map(f => ({ x: p.x, data: p.data, f }));
    let state = pages.get(ALL_KEY);
    if (!state || !state.all || !state.streams) {
      if (ui.tab === 'open' && state && !state.all && state.number > 1 && (state.matches || state.changed)) {
        state = { all: true, number: state.number, serial: ++serial, error: CHANGED_MSG, changed: true, streams: [] };
        pages.set(ALL_KEY, state);
        return { shown: [], more: [statusBar(ALL_KEY, state)], pending: true };
      }
      const number = state?.all ? state.number || 1 : 1;
      const streams = projects.map(p => {
        const rev = p.data.findingsRev || '';
        const local = rev ? null : localOf(p);
        return { repo: p.x.repo, x: p.x, data: p.data, rev, rows: local || [],
          total: local ? local.length : null, pagesLoaded: rev ? 0 : 1, serverRev: null, firstResult: null };
      });
      state = { all: true, number, revKey, serial: state?.serial || ++serial, streams, merged: [], mergedFor: 0, total: null, loading: true };
      pages.set(ALL_KEY, state);
    } else if (state.error) {
      for (const st of state.streams) {
        const p = byRepo.get(st.repo);
        if (p && st.firstResult) applyResultMeta(p.data, st.firstResult);
      }
      return { shown: [], more: [statusBar(ALL_KEY, state)], pending: true };
    } else {
      let localChanged = false;
      const revChanged = state.revKey !== revKey;
      const swapped = new Map();
      for (const st of state.streams) {
        const p = byRepo.get(st.repo);
        if (!p) continue;
        st.x = p.x; st.data = p.data;
        if (!st.rev && !revChanged) {
          const next = localOf(p);
          if (!sameOrder(st.rows, next, compare)) {
            if (state.number > 1) {
              state.error = CHANGED_MSG; state.changed = true; state.loading = false;
              break;
            }
            st.rows = next; st.total = next.length; localChanged = true;
          } else {
            // Order matched, but finding fields (such as an expired profile measurement) can still change.
            st.rows.forEach((row, i) => swapped.set(row, next[i]));
            st.rows = next;
          }
        }
      }
      if (!state.error && revChanged) {
        if (state.number > 1) {
          state.error = CHANGED_MSG; state.changed = true; state.loading = false;
        } else {
          state = { all: true, number: 1, revKey, serial: ++serial, streams: projects.map(p => {
            const rev = p.data.findingsRev || '';
            const local = rev ? null : localOf(p);
            return { repo: p.x.repo, x: p.x, data: p.data, rev, rows: local || [],
              total: local ? local.length : null, pagesLoaded: rev ? 0 : 1, serverRev: null, firstResult: null };
          }), merged: [], mergedFor: 0, total: null, loading: true };
          pages.set(ALL_KEY, state);
        }
      } else if (!state.error && localChanged) {
        state.merged = []; state.mergedFor = 0; state.total = null;
        if (state.streams.every(st => st.pagesLoaded > 0)) {
          const step = mergeLoaded(state, compare, state.number * size);
          if (!step.missing) {
            state.merged = step.merged;
            state.total = state.streams.reduce((sum, st) => sum + st.total, 0);
            state.mergedFor = state.number;
            state.loading = false;
          } else state.loading = true;
        } else state.loading = true;
      } else if (!state.error && swapped.size && state.merged.length) {
        state.merged = state.merged.map(row => swapped.get(row) || row);
      }
    }
    for (const st of state.streams) {
      const p = byRepo.get(st.repo);
      if (p && st.firstResult) applyResultMeta(p.data, st.firstResult);
    }
    if (state.error) return { shown: [], more: [statusBar(ALL_KEY, state)], pending: true };
    if (state.mergedFor < state.number) {
      state.loading = true;
      if (state.inFlight !== state.serial) ensureAllPage(state, compare);
      return { shown: [], more: [statusBar(ALL_KEY, state)], pending: true };
    }
    const start = (state.number - 1) * size;
    const shown = state.merged.slice(start, start + size).map(r => {
      const p = byRepo.get(r.x.repo);
      return p ? { x: p.x, data: p.data, f: r.f } : r;
    });
    const more = state.total <= size ? [] : [(() => {
      const range = inst.verify.resultBar(start, shown.length, state.total, delta => move(ALL_KEY, state.number + delta), ui.busy);
      range.dataset.key = 'range:' + state.serial;
      return range;
    })()];
    return { shown, more, total: state.total, pending: false };
  }

  function page(rows, repo = ALL_KEY, revision = '', laggingRunId = '', laggingRun = null) {
    let state = pages.get(repo);
    if (!state || state.revision !== revision) {
      const number = state?.number || 1;
      const pendingPrev = Boolean(!state?.result && state?.expectedRevision);
      const modeChanged = ui.tab === 'open' && (
        Boolean(state?.changed) ||
        (number > 1 && (
          (!state?.revision && revision && state?.matches) ||
          (state?.all && (state.mergedFor > 0 || state.streams))
        )) ||
        (!revision && (
          Boolean(state?.revision && number > 1 && (state.result || state.expectedRevision)) ||
          pendingPrev
        ))
      );
      if (modeChanged) {
        state = { number, revision, serial: ++serial, error: CHANGED_MSG, changed: true };
        pages.set(repo, state);
      } else {
        const carriedRevision = carriedRevisionOf(state);
        const expectedRevision = state?.forRevision === revision ? state.expectedRevision : carriedRevision;
        state = { number, revision, expectedRevision, serial: ++serial };
        pages.set(repo, state);
        if (revision || ui.cur?.data.totals) detail = null;
        if (revision) {
          const q = { ...params(repo), page: number };
          if (expectedRevision) q.revision = expectedRevision;
          read(q).then(async result => {
            if (pages.get(repo) !== state) return;
            if (!validPage(result, number, null, null, 0)) throw new Error('Invalid findings page.');
            if (expectedRevision && result.revision !== expectedRevision) throw changedError();
            if (laggingRunId && !acceptsLagging(laggingRunId, laggingRun, result.lastScanId)) {
              throw new Error('Results for this run are not saved yet.');
            }
            if (laggingRunId) {
              window.DASH_APP.auditStart?.recordScopedResult?.(repo, cfg.key, laggingRunId, result);
            }
            if (ui.across && ui.checked.size) await matching(repo, state, result);
            if (pages.get(repo) !== state) return;
            state.result = result;
            state.number = result.page;
          }).catch(err => {
            if (pages.get(repo) !== state) return;
            state.error = err.message;
            state.changed = Boolean(err.changed || (expectedRevision && err.status === 409));
          }).finally(() => {
            if (pages.get(repo) === state) redrawNow(inst);
          });
        }
      }
    }
    const result = state.result;
    if (state.loading || state.error || (revision && !result)) {
      return { shown: [], more: [statusBar(repo, state)], pending: true };
    }
    const total = result ? result.total : rows.length;
    if (!revision) {
      const prevStart = (state.number - 1) * size;
      if (ui.tab === 'open' && state.number > 1 && state.matches &&
          (rows.length <= prevStart || !samePrefix(state.matches, rows, prevStart))) {
        state.error = CHANGED_MSG;
        state.changed = true;
        return { shown: [], more: [statusBar(repo, state)], pending: true };
      }
      state.matches = rows;
    }
    state.number = Math.min(state.number, Math.max(1, Math.ceil(total / size)));
    const start = (state.number - 1) * size;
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
      ? inst.filter(data.open, ui.cond, ui.query, ui.showDisputed, data.priorities) : data[ui.tab];
    const view = page(rows, x.repo, rev, data.laggingRunId || '', data.run || null);
    if (view.result) applyResultMeta(data, view.result);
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
        if (inst.ui.retry && !inst.ui.retry.open) {
          inst.ui.retry.open = true;
          redrawNow(inst);
        }
        const el = inst.deps.S.parts?.panes?.[inst.cfg.key]?.querySelector('.sh-unjudged');
        el?.scrollIntoView?.({ block: 'start' });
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
  function missingPrios(items) {
    if (!items.some((d) => d.open.length && !d.priorities)) return [];
    const p = h('p', 'sh-hint', 'Priority rules are missing from this snapshot; open findings are sorted by recency instead.');
    p.dataset.key = 'prio-missing';
    return [p];
  }
  return { ALL_KEY, controls, filters, page, allOpen, results, begin, suspend, evidence, refresh, focusPage, selectMatching, filedCountsOf, filedSummary, missingPrios };
});
