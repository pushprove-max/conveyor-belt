// SPDX-License-Identifier: Apache-2.0
// Rules -> Schedules & Automations view (?tab=rules&view=automations).
// Loaded through DASH_PARTS in panels/index.js and wired by panels/rules.js (DASH_APP.use).
// Reads GET /api/automations?repo=<repo> and GET /api/automations/<id>/runs?repo=<repo>.
// Admins can create/edit (POST /api/automations), run now (POST /api/automations/<id>/run),
// pause/resume (POST /api/automations/<id>/toggle), and delete with 2-click confirm
// (DELETE /api/automations/<id>?repo=<repo>). Non-admin viewers see read-only schedules and findings.
// Completed findings runs offer Open findings in Plan, which prefills the Plan brief composer
// without filing an issue or starting a paid plan run.
(() => {
  'use strict';

  const ARM_MS = 5000;
  const CLIS = ['claude', 'codex', 'opencode', 'antigravity'];
  const DAYS = [
    ['mon', 'Mon'], ['tue', 'Tue'], ['wed', 'Wed'], ['thu', 'Thu'],
    ['fri', 'Fri'], ['sat', 'Sat'], ['sun', 'Sun'],
  ];
  const DAY_LABEL = Object.fromEntries(DAYS);
  const ACTIONS = [
    ['plan', 'Findings report (Open in Plan)'],
    ['held-issue', 'File 1 held issue'],
  ];
  const STORE = new Map();

  let sh = null;
  let rootEl = null;
  let lastCtx = null;
  let lastData = null;
  let lastView = false;
  let lastAdmin = false;
  let lastRepo = null;

  const isAdmin = () => Boolean(window.DASH_APP?.update?.isAdmin?.());
  const isAutomationsView = () => window.DASH_APP.tab === 'rules' && Boolean(lastCtx) && lastCtx.param('view') === 'automations';
  const fillText = (el, txt) => (window.DASH_APP?.text
    ? window.DASH_APP.text.fill(el, String(txt ?? ''), null, new Set(), 'notes')
    : ((el.textContent = String(txt ?? '')), el));

  function hEl(tag, cls, text) {
    if (lastCtx && typeof lastCtx.h === 'function') return lastCtx.h(tag, cls, text);
    const el = document.createElement(tag);
    if (cls) el.className = cls;
    if (text !== undefined && text !== null) el.textContent = String(text);
    return el;
  }

  function chipEl(label, tone) {
    if (lastCtx && typeof lastCtx.chip === 'function') return lastCtx.chip(label, tone);
    if (window.DASH_APP && typeof window.DASH_APP.chip === 'function') return window.DASH_APP.chip(label, tone);
    return hEl('span', `chip chip-${tone || 'quiet'}`, label);
  }

  function mkBtn(label, cls, act, title, onClick, disabled) {
    const b = hEl('button', `btn ${cls || ''}`.trim(), label);
    b.type = 'button';
    if (act) b.dataset.act = act;
    if (title) b.title = title;
    if (disabled) b.disabled = true;
    if (onClick) b.addEventListener('click', onClick);
    return b;
  }

  function currentRepo() {
    if (sh?.S?.d && typeof sh.S.d.repo === 'string' && sh.S.d.repo) return sh.S.d.repo;
    if (lastData && lastCtx?.project) {
      const proj = lastCtx.project(lastData);
      if (proj && typeof proj.repo === 'string' && proj.repo) return proj.repo;
    }
    const p = lastCtx?.param?.('repo');
    return typeof p === 'string' && p ? p : null;
  }

  function stateOf(repo) {
    if (!STORE.has(repo)) {
      STORE.set(repo, {
        items: [],
        presets: [],
        loaded: false,
        loading: false,
        error: '',
        notice: null,
        selectedId: null,
        creating: false,
        draft: null,
        dirty: false,
        idTouched: false,
        saving: false,
        running: false,
        toggling: false,
        deleting: false,
        armId: null,
        armTimer: null,
        runs: [],
        runsFor: null,
        runsLoaded: false,
        runsLoading: false,
        runsError: '',
        lastRunById: new Map(),
        listSeq: 0,
        runsSeq: 0,
      });
    }
    return STORE.get(repo);
  }

  function slugId(name) {
    return String(name || '')
      .toLowerCase()
      .replace(/[^a-z0-9_-]+/g, '-')
      .replace(/^[^a-z0-9]+/, '')
      .replace(/-+/g, '-')
      .slice(0, 64);
  }

  function blankDraft(presets) {
    const first = Array.isArray(presets) && presets[0] ? presets[0] : null;
    return {
      id: '',
      name: '',
      cadence: 'weekly',
      day: 'mon',
      time: '09:00',
      timezone: 'UTC',
      cli: 'codex',
      model: '',
      effort: '',
      gatePreset: '',
      gateCmd: first ? first.gateCmd : '',
      gateTimeoutSec: '60',
      budgetUsd: '',
      action: 'plan',
      prompt: '',
      enabled: true,
    };
  }

  function draftFromItem(item) {
    return {
      id: item.id || '',
      name: item.name || '',
      cadence: item.cadence === 'daily' ? 'daily' : 'weekly',
      day: item.day || 'mon',
      time: item.time || '09:00',
      timezone: item.timezone || 'UTC',
      cli: CLIS.includes(item.cli) ? item.cli : 'codex',
      model: item.model || '',
      effort: item.effort || '',
      gatePreset: item.gatePreset || '',
      gateCmd: item.gateCmd || '',
      gateTimeoutSec: item.gateTimeoutSec != null ? String(item.gateTimeoutSec) : '60',
      budgetUsd: item.budgetUsd != null ? String(item.budgetUsd) : '',
      action: item.action === 'held-issue' ? 'held-issue' : 'plan',
      prompt: item.prompt || '',
      enabled: item.enabled !== false,
    };
  }

  function clearArm(st) {
    if (st.armTimer) {
      window.clearTimeout(st.armTimer);
      st.armTimer = null;
    }
    st.armId = null;
  }

  function armDelete(st, id) {
    clearArm(st);
    st.armId = id;
    st.armTimer = window.setTimeout(() => {
      if (st.armId === id) {
        st.armId = null;
        st.armTimer = null;
        render();
      }
    }, ARM_MS);
  }

  function formatUsd(usd, spendKnown, status) {
    if (typeof usd === 'number' && Number.isFinite(usd) && spendKnown !== false) {
      return `$${usd.toFixed(2)}`;
    }
    if (status === 'skipped' || status === 'gate-failed') return '$0.00';
    return 'cost unknown';
  }

  function formatShortUsd(usd, spendKnown, status) {
    if (typeof usd === 'number' && Number.isFinite(usd) && spendKnown !== false) {
      return usd === 0 ? '$0' : `$${usd.toFixed(2)}`;
    }
    if (status === 'skipped' || status === 'gate-failed') return '$0';
    return 'cost unknown';
  }

  function statusMeta(status, { usd, spendKnown, shortZero = false } = {}) {
    const cost = shortZero ? formatShortUsd(usd, spendKnown, status) : formatUsd(usd, spendKnown, status);
    if (status === 'findings') return { label: usd != null || spendKnown === true ? `Findings · ${cost}` : 'Findings', runLabel: 'Findings', tone: 'ok' };
    if (status === 'skipped') return { label: `Skipped · ${cost}`, runLabel: `Skipped · ${cost}`, tone: 'quiet' };
    if (status === 'gate-failed') return { label: `Gate failed · ${cost}`, runLabel: `Gate failed · ${cost}`, tone: 'bad' };
    if (status === 'clean') return { label: usd != null || spendKnown === true ? `Clean · ${cost}` : 'Clean', runLabel: 'Clean', tone: 'info' };
    if (status === 'failed') return { label: usd != null || spendKnown === true ? `Failed · ${cost}` : 'Failed', runLabel: 'Failed', tone: 'bad' };
    return { label: 'Not run', runLabel: status || 'Unknown', tone: 'quiet' };
  }

  function cadenceLine(item) {
    const when = item.cadence === 'weekly'
      ? `Weekly · ${DAY_LABEL[item.day] || item.day || ''} ${item.time || ''} ${item.timezone || 'UTC'}`.replace(/\s+/g, ' ').trim()
      : `Daily · ${item.time || ''} ${item.timezone || 'UTC'}`.trim();
    const runner = item.model ? `${item.cli} / ${item.model}` : (item.cli || '');
    const action = item.action === 'held-issue' ? 'Action: File 1 held issue' : 'Action: Findings → Plan';
    return [when, runner, action].filter(Boolean).join(' · ');
  }

  function formatRunTime(isoStr) {
    if (typeof isoStr !== 'string' || !isoStr) return 'Run';
    const d = new Date(isoStr);
    if (Number.isNaN(d.getTime())) return isoStr;
    return d.toLocaleString('en-US', {
      weekday: 'short', hour: '2-digit', minute: '2-digit', hour12: false, timeZone: 'UTC',
    }) + ' UTC';
  }

  function apiErrorOf(data, res, fallback) {
    if (data && typeof data.error === 'string' && data.error.trim()) return data.error.trim();
    return `${fallback} (HTTP ${res.status})`;
  }

  async function apiJson(url, opts = {}) {
    const headers = { ...(opts.headers || {}) };
    if (opts.body !== undefined) headers['Content-Type'] = 'application/json';
    const res = await window.fetch(url, {
      ...opts,
      headers,
      body: opts.body !== undefined ? JSON.stringify(opts.body) : undefined,
    });
    if (window.DASH_APP?.goLogin) window.DASH_APP.goLogin(res);
    try {
      const data = await res.json();
      return { res, data };
    } catch {
      return { res, data: null };
    }
  }

  function findItem(st, id) {
    return st.items.find((x) => x.id === id) || null;
  }

  function syncSelectionAfterLoad(st) {
    if (st.creating) return;
    const still = st.selectedId ? findItem(st, st.selectedId) : null;
    if (still) {
      if (!st.dirty) st.draft = draftFromItem(still);
      return;
    }
    clearArm(st);
    const first = st.items[0] || null;
    st.selectedId = first ? first.id : null;
    st.draft = first ? draftFromItem(first) : null;
    st.dirty = false;
    st.runs = [];
    st.runsFor = null;
    st.runsLoaded = false;
    st.runsError = '';
  }

  async function loadList(repo, force = false) {
    const st = stateOf(repo);
    if (st.loading && !force) return;
    const seq = ++st.listSeq;
    st.loading = true;
    if (!st.loaded) st.error = '';
    render();
    try {
      const { res, data } = await apiJson(`/api/automations?repo=${encodeURIComponent(repo)}`);
      if (seq !== st.listSeq) return;
      if (!res.ok) {
        st.error = apiErrorOf(data, res, 'Could not load automations');
        return;
      }
      if (!data || !Array.isArray(data.automations)) {
        st.error = 'Server returned an unexpected automations list.';
        return;
      }
      st.items = data.automations;
      st.presets = Array.isArray(data.presets) ? data.presets : [];
      st.loaded = true;
      st.error = '';
      syncSelectionAfterLoad(st);
      if (sh?.paintViews) sh.paintViews();
      if (!st.creating && st.selectedId && (force || st.runsFor !== st.selectedId)) {
        loadRuns(repo, st.selectedId);
      }
    } catch (err) {
      if (seq !== st.listSeq) return;
      st.error = `Could not load automations: ${err?.message || String(err)}`;
    } finally {
      if (seq === st.listSeq) {
        st.loading = false;
        render();
      }
    }
  }

  async function loadRuns(repo, autoId) {
    const st = stateOf(repo);
    const seq = ++st.runsSeq;
    st.runsLoading = true;
    st.runsFor = autoId;
    st.runsError = '';
    render();
    try {
      const { res, data } = await apiJson(`/api/automations/${encodeURIComponent(autoId)}/runs?repo=${encodeURIComponent(repo)}`);
      if (seq !== st.runsSeq || st.runsFor !== autoId) return;
      if (!res.ok) {
        st.runsError = apiErrorOf(data, res, 'Could not load run history');
        return;
      }
      if (!data || !Array.isArray(data.runs)) {
        st.runsError = 'Server returned an unexpected run history shape.';
        return;
      }
      st.runs = data.runs;
      st.runsLoaded = true;
      st.runsError = '';
      if (data.runs.length && data.runs[0] && typeof data.runs[0] === 'object') {
        st.lastRunById.set(autoId, data.runs[0]);
      } else {
        st.lastRunById.delete(autoId);
      }
    } catch (err) {
      if (seq !== st.runsSeq || st.runsFor !== autoId) return;
      st.runsError = `Could not load run history: ${err?.message || String(err)}`;
    } finally {
      if (seq === st.runsSeq && st.runsFor === autoId) {
        st.runsLoading = false;
        render();
      }
    }
  }

  function selectItem(repo, id) {
    const st = stateOf(repo);
    const item = findItem(st, id);
    if (!item) return;
    clearArm(st);
    st.creating = false;
    st.selectedId = id;
    st.draft = draftFromItem(item);
    st.dirty = false;
    st.idTouched = true;
    st.notice = null;
    st.runs = [];
    st.runsLoaded = false;
    st.runsError = '';
    render();
    loadRuns(repo, id);
  }

  function startNew(repo) {
    const st = stateOf(repo);
    if (!isAdmin()) return;
    clearArm(st);
    st.creating = true;
    st.selectedId = null;
    st.draft = blankDraft(st.presets);
    st.dirty = false;
    st.idTouched = false;
    st.notice = null;
    st.runs = [];
    st.runsFor = null;
    st.runsLoaded = false;
    st.runsError = '';
    render();
  }

  function buildPayload(repo, d) {
    const id = String(d.id || '').trim();
    const name = String(d.name || '').trim();
    const time = String(d.time || '').trim();
    const timezone = String(d.timezone || 'UTC').trim() || 'UTC';
    const gateCmd = String(d.gateCmd || '').trim();
    const prompt = String(d.prompt || '').trim();
    if (!name) return { error: 'Name is required.' };
    if (!/^[a-z0-9][a-z0-9_-]{0,63}$/.test(id)) {
      return { error: 'ID must use lowercase letters, digits, hyphens, or underscores (1 to 64 chars).' };
    }
    if (!/^([01][0-9]|2[0-3]):[0-5][0-9]$/.test(time)) return { error: 'Time must be HH:MM (00:00 to 23:59).' };
    if (!gateCmd) return { error: 'Gate command is required.' };
    if (!prompt) return { error: 'Prompt is required.' };
    const rawGto = String(d.gateTimeoutSec || '').trim();
    let gateTimeoutSec = 60;
    if (rawGto) {
      const parsed = Number(rawGto);
      if (!Number.isInteger(parsed) || parsed < 1) return { error: 'Gate timeout must be a positive whole number.' };
      gateTimeoutSec = parsed;
    }
    const rawBudget = String(d.budgetUsd || '').trim();
    let budgetUsd = null;
    if (rawBudget) {
      const parsed = Number(rawBudget);
      if (!Number.isFinite(parsed) || parsed < 0) return { error: 'Budget must be a number of 0 or greater.' };
      budgetUsd = parsed;
    }
    const payload = {
      repo,
      id,
      name,
      cadence: d.cadence === 'daily' ? 'daily' : 'weekly',
      time,
      timezone,
      cli: d.cli,
      model: String(d.model || '').trim() || null,
      effort: String(d.effort || '').trim() || null,
      gateCmd,
      gateTimeoutSec,
      budgetUsd,
      action: d.action === 'held-issue' ? 'held-issue' : 'plan',
      prompt,
      enabled: d.enabled !== false,
    };
    if (payload.cadence === 'weekly') payload.day = d.day || 'mon';
    if (d.gatePreset) {
      const match = stPresetById(repo, d.gatePreset);
      if (match && match.gateCmd === gateCmd) payload.gatePreset = match.id;
    }
    return { payload };
  }

  function stPresetById(repo, id) {
    const st = STORE.get(repo);
    return st ? st.presets.find((p) => p.id === id) || null : null;
  }

  async function saveSchedule(repo) {
    const st = stateOf(repo);
    if (!isAdmin() || st.saving || !st.draft) return;
    const built = buildPayload(repo, st.draft);
    if (built.error) {
      st.notice = { tone: 'bad', text: built.error };
      render();
      return;
    }
    st.saving = true;
    st.notice = null;
    render();
    try {
      const { res, data } = await apiJson('/api/automations', { method: 'POST', body: built.payload });
      if (!res.ok) {
        st.notice = { tone: 'bad', text: apiErrorOf(data, res, 'Could not save schedule') };
        return;
      }
      const saved = data && data.automation;
      if (!saved || typeof saved.id !== 'string') {
        st.notice = { tone: 'bad', text: 'Server returned an unexpected save response.' };
        return;
      }
      const idx = st.items.findIndex((x) => x.id === saved.id);
      if (idx >= 0) st.items[idx] = saved;
      else st.items.push(saved);
      st.items.sort((a, b) => a.id.localeCompare(b.id));
      st.creating = false;
      st.selectedId = saved.id;
      st.draft = draftFromItem(saved);
      st.dirty = false;
      st.idTouched = true;
      st.notice = { tone: 'ok', text: data.mode === 'created' ? `Created ${saved.name}.` : `Saved ${saved.name}.` };
      if (sh?.paintViews) sh.paintViews();
      loadRuns(repo, saved.id);
    } catch (err) {
      st.notice = { tone: 'bad', text: `Could not save schedule: ${err?.message || String(err)}` };
    } finally {
      st.saving = false;
      render();
    }
  }

  async function runNow(repo, id) {
    const st = stateOf(repo);
    if (!isAdmin() || st.running) return;
    clearArm(st);
    st.running = true;
    st.notice = { tone: 'info', text: 'Running gate and schedule…' };
    render();
    try {
      const { res, data } = await apiJson(`/api/automations/${encodeURIComponent(id)}/run`, {
        method: 'POST',
        body: { repo },
      });
      if (!res.ok) {
        const msg = apiErrorOf(data, res, 'Run failed');
        st.notice = { tone: 'bad', text: msg };
        if (data?.run) {
          st.lastRunById.set(id, data.run);
          if (!st.creating && st.selectedId === id && st.runsFor === id) {
            st.runs = [data.run, ...st.runs.filter((r) => r.id !== data.run.id)];
            st.runsLoaded = true;
          }
        }
        return;
      }
      const meta = statusMeta(data?.status, { usd: data?.run?.usd, spendKnown: data?.run?.spendKnown });
      st.notice = { tone: meta.tone === 'bad' ? 'bad' : 'ok', text: `Run finished: ${meta.label}.` };
      await loadList(repo, true);
    } catch (err) {
      st.notice = { tone: 'bad', text: `Run failed: ${err?.message || String(err)}` };
    } finally {
      st.running = false;
      render();
    }
  }

  async function toggleEnabled(repo, item) {
    const st = stateOf(repo);
    if (!isAdmin() || st.toggling) return;
    clearArm(st);
    const next = item.enabled === false;
    st.toggling = true;
    st.notice = null;
    render();
    try {
      const { res, data } = await apiJson(`/api/automations/${encodeURIComponent(item.id)}/toggle`, {
        method: 'POST',
        body: { repo, enabled: next },
      });
      if (!res.ok) {
        st.notice = { tone: 'bad', text: apiErrorOf(data, res, next ? 'Could not resume schedule' : 'Could not pause schedule') };
        return;
      }
      const updated = data && data.automation;
      if (updated && updated.id) {
        const idx = st.items.findIndex((x) => x.id === updated.id);
        if (idx >= 0) st.items[idx] = updated;
        if (!st.dirty && st.selectedId === updated.id) st.draft = draftFromItem(updated);
      }
      st.notice = { tone: 'ok', text: next ? `Resumed ${item.name}.` : `Paused ${item.name}.` };
    } catch (err) {
      st.notice = { tone: 'bad', text: `Could not update schedule: ${err?.message || String(err)}` };
    } finally {
      st.toggling = false;
      render();
    }
  }

  async function deleteSchedule(repo, item) {
    const st = stateOf(repo);
    if (!isAdmin() || st.deleting) return;
    if (st.armId !== item.id) {
      armDelete(st, item.id);
      render();
      return;
    }
    clearArm(st);
    st.deleting = true;
    st.notice = null;
    render();
    try {
      const { res, data } = await apiJson(
        `/api/automations/${encodeURIComponent(item.id)}?repo=${encodeURIComponent(repo)}`,
        { method: 'DELETE' },
      );
      if (!res.ok) {
        st.notice = { tone: 'bad', text: apiErrorOf(data, res, 'Could not delete schedule') };
        return;
      }
      st.items = st.items.filter((x) => x.id !== item.id);
      st.lastRunById.delete(item.id);
      st.notice = { tone: 'ok', text: `Deleted ${item.name}.` };
      st.selectedId = null;
      st.dirty = false;
      syncSelectionAfterLoad(st);
      if (sh?.paintViews) sh.paintViews();
      if (st.selectedId) loadRuns(repo, st.selectedId);
    } catch (err) {
      st.notice = { tone: 'bad', text: `Could not delete schedule: ${err?.message || String(err)}` };
    } finally {
      st.deleting = false;
      render();
    }
  }

  function openInPlan(repo, run) {
    const st = stateOf(repo);
    const md = (typeof run.findingsMarkdown === 'string' && run.findingsMarkdown.trim())
      ? run.findingsMarkdown
      : (typeof run.reportMarkdown === 'string' && run.reportMarkdown.trim() ? run.reportMarkdown : '');
    if (!md) {
      const why = run.findingsError || 'No findings report is available for this run.';
      st.notice = { tone: 'bad', text: why };
      render();
      return;
    }
    if (!window.PLAN_START?.prefillBrief || !window.DASH_APP?.openPlanBrief) {
      st.notice = { tone: 'bad', text: 'Plan composer is not loaded yet.' };
      render();
      return;
    }
    window.PLAN_START.prefillBrief(repo, md);
    window.DASH_APP.openPlanBrief();
  }

  function ensureRoot() {
    if (rootEl && rootEl.isConnected) return rootEl;
    const anchor = document.querySelector('#project-wizard, #onboard-line, #grid');
    if (!anchor) return null;
    rootEl = hEl('section', 'rules-automations');
    rootEl.id = 'rules-automations';
    rootEl.setAttribute('aria-label', 'Schedules and Automations');
    rootEl.hidden = true;
    anchor.before(rootEl);
    return rootEl;
  }

  function captureFocus(el) {
    const a = document.activeElement;
    if (!a || !el.contains(a) || !a.dataset?.act) return null;
    const snap = { act: a.dataset.act, runId: a.closest('[data-run-id]')?.dataset?.runId || '' };
    if (typeof a.selectionStart === 'number') {
      snap.start = a.selectionStart;
      snap.end = a.selectionEnd;
    }
    return snap;
  }

  function restoreFocus(el, snap) {
    if (!snap) return;
    const scope = snap.runId ? el.querySelector(`[data-run-id="${snap.runId}"]`) : el;
    const target = scope?.querySelector(`[data-act="${snap.act}"]`);
    if (!target || target.disabled) return;
    if (lastCtx?.focusQuiet) lastCtx.focusQuiet(target);
    else if (window.DASH_FOCUS?.focusQuiet) window.DASH_FOCUS.focusQuiet(target);
    if (typeof snap.start === 'number' && typeof target.setSelectionRange === 'function') {
      try { target.setSelectionRange(snap.start, snap.end); } catch { /* input type rejects selection */ }
    }
  }

  function labeled(cls, labelText, control) {
    const wrap = hEl('label', cls);
    wrap.append(hEl('span', 'auto-label', labelText), control);
    return wrap;
  }

  function textInput(act, value, placeholder, disabled, onInput) {
    const input = hEl('input', 'field auto-input');
    input.type = 'text';
    input.dataset.act = act;
    input.value = value || '';
    if (placeholder) input.placeholder = placeholder;
    input.disabled = disabled;
    input.addEventListener('input', () => onInput(input.value));
    return input;
  }

  function selectField(act, options, value, disabled, onChange) {
    const sel = hEl('select', 'field auto-input');
    sel.dataset.act = act;
    sel.disabled = disabled;
    for (const [v, label] of options) {
      const opt = hEl('option', null, label);
      opt.value = v;
      sel.append(opt);
    }
    sel.value = value;
    sel.addEventListener('change', () => onChange(sel.value));
    return sel;
  }

  function listColumn(repo, st) {
    const col = hEl('div', 'auto-list');
    if (st.loading && !st.loaded) {
      col.append(hEl('p', 'auto-muted', 'Loading schedules…'));
      return col;
    }
    if (!st.items.length) {
      const empty = hEl('div', 'auto-empty');
      empty.append(hEl('strong', null, 'No schedules yet.'));
      empty.append(hEl('p', 'auto-muted', isAdmin()
        ? 'Create a schedule with a gate command that exits 1 to skip at $0.'
        : 'An admin has not added any scheduled automations for this project.'));
      col.append(empty);
      return col;
    }
    for (const item of st.items) {
      const active = !st.creating && st.selectedId === item.id;
      const card = hEl('button', `auto-item${active ? ' active' : ''}`);
      card.type = 'button';
      card.dataset.act = `auto-pick-${item.id}`;
      card.dataset.autoId = item.id;
      card.setAttribute('aria-pressed', String(active));
      const top = hEl('div', 'auto-between');
      const titleRow = hEl('div', 'auto-row');
      titleRow.append(fillText(hEl('strong', 'auto-item-name'), item.name || item.id));
      if (item.enabled === false) titleRow.append(chipEl('Paused', 'quiet'));
      const last = item.state && typeof item.state === 'object' ? item.state : null;
      const cached = st.lastRunById.get(item.id) || null;
      const lastUsd = typeof last?.lastUsd === 'number' ? last.lastUsd : cached?.usd;
      const lastSpendKnown = typeof last?.lastSpendKnown === 'boolean' ? last.lastSpendKnown : cached?.spendKnown;
      const lastStatus = last?.lastStatus || cached?.status;
      const meta = statusMeta(lastStatus, {
        usd: lastUsd,
        spendKnown: lastSpendKnown,
      });
      top.append(titleRow, chipEl(meta.label, meta.tone));
      const gateExit = last?.gateExit ?? cached?.gateExit;
      const subText = lastStatus === 'gate-failed' && typeof gateExit === 'number'
        ? cadenceLine(item).replace(/ · Action:.*$/, '') + ` · Gate exited ${gateExit}`
        : cadenceLine(item);
      const sub = hEl('div', 'auto-muted', subText);
      card.append(top, sub);
      card.addEventListener('click', () => selectItem(repo, item.id));
      col.append(card);
    }
    return col;
  }

  function runCard(repo, run) {
    const card = hEl('div', 'auto-item auto-run-item');
    card.dataset.runId = run.id || '';
    const top = hEl('div', 'auto-between');
    const cost = formatUsd(run.usd, run.spendKnown, run.status);
    top.append(
      hEl('strong', 'auto-run-title', `${formatRunTime(run.startedAt)} · ${cost}`),
      (() => {
        const meta = statusMeta(run.status, { usd: run.usd, spendKnown: run.spendKnown, shortZero: true });
        return chipEl(meta.runLabel, meta.tone);
      })(),
    );
    card.append(top);
    const details = [];
    if (typeof run.durationSec === 'number') details.push(`${run.durationSec}s`);
    if (run.trigger) details.push(run.trigger);
    if (typeof run.sha === 'string' && run.sha) details.push(run.sha.slice(0, 7));
    if (typeof run.gateExit === 'number' && run.gateExit !== 0) details.push(`Gate exited ${run.gateExit}`);
    if (typeof run.issue === 'number') details.push(`Issue #${run.issue}`);
    if (details.length) card.append(hEl('div', 'auto-muted auto-run-meta', details.join(' · ')));

    const bodyText = run.findingsSummary || run.error || run.findingsError || (run.gateStderr ? `Gate stderr: ${run.gateStderr}` : '');
    if (bodyText) {
      const p = hEl('p', `auto-run-summary${run.error || run.findingsError ? ' auto-text-bad' : ''}`);
      fillText(p, bodyText);
      card.append(p);
    }

    const canOpenPlan = run.status === 'findings' && (run.planReady === true || Boolean(run.findingsMarkdown) || Boolean(run.reportMarkdown) || Boolean(run.findingsError));
    if (canOpenPlan) {
      const row = hEl('div', 'auto-row');
      const btn = mkBtn('Open findings in Plan', 'auto-btn-ok', 'auto-open-plan', 'Open this run\'s findings in the Plan brief composer', () => openInPlan(repo, run), false);
      row.append(btn);
      card.append(row);
    }
    return card;
  }

  function runsSection(repo, st) {
    const box = hEl('div', 'auto-runs');
    box.append(hEl('h3', 'auto-runs-head', 'Run history'));
    if (st.runsLoading && !st.runsLoaded) {
      box.append(hEl('p', 'auto-muted', 'Loading runs…'));
      return box;
    }
    if (st.runsError) {
      const er = hEl('p', 'auto-notice auto-notice-bad');
      er.setAttribute('role', 'alert');
      fillText(er, st.runsError);
      box.append(er);
      return box;
    }
    if (!st.runs.length) {
      box.append(hEl('p', 'auto-muted', 'No runs yet.'));
      return box;
    }
    for (const run of st.runs) box.append(runCard(repo, run));
    return box;
  }

  function detailColumn(repo, st, admin) {
    const col = hEl('div', 'auto-detail');
    if (!st.draft) {
      col.append(hEl('p', 'auto-muted', st.items.length ? 'Select a schedule to inspect it.' : 'No schedule selected.'));
      return col;
    }
    const d = st.draft;
    const item = !st.creating && st.selectedId ? findItem(st, st.selectedId) : null;
    const mark = () => { st.dirty = true; };

    const head = hEl('div', 'auto-between auto-detail-head');
    head.append(fillText(hEl('strong', 'auto-detail-title'), st.creating ? 'New schedule' : (item?.name || d.name || d.id)));
    if (admin && item) {
      const acts = hEl('div', 'auto-row');
      acts.append(
        mkBtn(st.running ? 'Running…' : 'Run now', 'btn-primary', 'auto-run', 'Run gate and schedule now', () => runNow(repo, item.id), st.running || st.deleting),
        mkBtn(item.enabled === false ? 'Resume' : 'Pause', '', 'auto-toggle', item.enabled === false ? 'Resume scheduled runs' : 'Pause scheduled runs', () => toggleEnabled(repo, item), st.toggling || st.deleting),
        mkBtn(
          st.armId === item.id ? 'Confirm delete?' : 'Delete',
          st.armId === item.id ? 'board-danger' : '',
          'auto-delete',
          st.armId === item.id ? 'Click again to delete this schedule and its run history' : 'Delete this schedule',
          () => deleteSchedule(repo, item),
          st.deleting || st.running,
        ),
      );
      head.append(acts);
    }
    col.append(head);

    if (!admin) {
      col.append(hEl('p', 'auto-muted', 'Read-only view. Only an admin can edit or run schedules.'));
    }

    const ro = !admin;
    const form = hEl('div', 'auto-form');
    const row1 = hEl('div', 'auto-fields-2');
    const idInput = textInput('auto-id', d.id, 'flaky-test-sweep', ro || !st.creating, (v) => {
      st.idTouched = true;
      d.id = v;
      mark();
    });
    const nameInput = textInput('auto-name', d.name, 'Flaky test sweep', ro, (v) => {
      d.name = v;
      if (st.creating && !st.idTouched) {
        d.id = slugId(v);
        idInput.value = d.id;
      }
      mark();
    });
    row1.append(labeled('auto-field-wrap', 'Name', nameInput), labeled('auto-field-wrap', 'ID', idInput));
    form.append(row1);

    const row2 = hEl('div', 'auto-fields-schedule');
    const dayWrap = labeled('auto-field-wrap', 'Day', selectField('auto-day', DAYS, d.day, ro, (v) => { d.day = v; mark(); }));
    dayWrap.hidden = d.cadence !== 'weekly';
    row2.append(
      labeled('auto-field-wrap', 'Cadence', selectField('auto-cadence', [['daily', 'Daily'], ['weekly', 'Weekly']], d.cadence, ro, (v) => {
        d.cadence = v;
        dayWrap.hidden = v !== 'weekly';
        mark();
      })),
      dayWrap,
      labeled('auto-field-wrap', 'Time (HH:MM)', textInput('auto-time', d.time, '09:00', ro, (v) => { d.time = v; mark(); })),
      labeled('auto-field-wrap', 'Timezone', textInput('auto-timezone', d.timezone, 'UTC', ro, (v) => { d.timezone = v; mark(); })),
    );
    form.append(row2);

    const row3 = hEl('div', 'auto-fields-model');
    row3.append(
      labeled('auto-field-wrap', 'CLI', selectField('auto-cli', CLIS.map((c) => [c, c]), d.cli, ro, (v) => { d.cli = v; mark(); })),
      labeled('auto-field-wrap', 'Model (optional)', textInput('auto-model', d.model, 'default', ro, (v) => { d.model = v; mark(); })),
      labeled('auto-field-wrap', 'Effort (optional)', textInput('auto-effort', d.effort, 'default', ro, (v) => { d.effort = v; mark(); })),
      labeled('auto-field-wrap', 'Daily budget USD', textInput('auto-budget', d.budgetUsd, 'none', ro, (v) => { d.budgetUsd = v; mark(); })),
    );
    form.append(row3);

    const gateInput = hEl('input', 'field auto-input auto-field-mono');
    gateInput.type = 'text';
    gateInput.dataset.act = 'auto-gate';
    gateInput.value = d.gateCmd || '';
    gateInput.placeholder = 'test "$(jq length state/flaky.json)" -gt 0';
    gateInput.disabled = ro;
    let presetSelect = null;
    gateInput.addEventListener('input', () => {
      d.gateCmd = gateInput.value;
      const match = st.presets.find((p) => p.gateCmd === gateInput.value);
      d.gatePreset = match ? match.id : '';
      if (presetSelect) presetSelect.value = d.gatePreset;
      mark();
    });

    if (st.presets.length && admin) {
      const presetOpts = [['', 'Custom gate command'], ...st.presets.map((p) => [p.id, p.name])];
      presetSelect = selectField('auto-gate-preset', presetOpts, d.gatePreset || '', ro, (v) => {
        d.gatePreset = v;
        const p = st.presets.find((x) => x.id === v);
        if (p) {
          d.gateCmd = p.gateCmd;
          gateInput.value = p.gateCmd;
        }
        mark();
      });
      form.append(labeled('auto-field-wrap', 'Gate preset', presetSelect));
    }
    form.append(labeled('auto-field-wrap', 'Gate command (exit 0 run · exit 1 skip at $0 · other fail)', gateInput));

    const promptEl = hEl('textarea', 'field auto-input auto-prompt');
    promptEl.dataset.act = 'auto-prompt';
    promptEl.rows = 3;
    promptEl.value = d.prompt || '';
    promptEl.placeholder = 'Investigate the evidence printed by the gate command and write concise findings.';
    promptEl.disabled = ro;
    promptEl.addEventListener('input', () => { d.prompt = promptEl.value; mark(); });
    form.append(labeled('auto-field-wrap', 'Prompt', promptEl));

    const foot = hEl('div', 'auto-between auto-form-foot');
    foot.append(
      labeled('auto-field-wrap auto-action-wrap', 'Output action', selectField('auto-action', ACTIONS, d.action, ro, (v) => {
        d.action = v;
        mark();
      })),
    );
    if (admin) {
      foot.append(mkBtn(st.saving ? 'Saving…' : 'Save', 'btn-primary', 'auto-save', 'Save this schedule', () => saveSchedule(repo), st.saving));
    }
    form.append(foot);

    if (st.notice) {
      const note = hEl('p', `auto-notice auto-notice-${st.notice.tone || 'info'}`);
      note.setAttribute('role', st.notice.tone === 'bad' ? 'alert' : 'status');
      fillText(note, st.notice.text);
      form.append(note);
    }

    col.append(form);
    if (item) col.append(runsSection(repo, st));
    return col;
  }

  function render() {
    const el = ensureRoot();
    if (!el) return;
    if (!isAutomationsView()) {
      lastView = false;
      el.hidden = true;
      return;
    }
    const repo = currentRepo();
    const admin = isAdmin();
    const entering = !lastView || admin !== lastAdmin || repo !== lastRepo;
    lastView = true;
    lastAdmin = admin;
    lastRepo = repo;
    el.hidden = false;

    const focusSnap = entering ? null : captureFocus(el);
    if (!repo) {
      el.replaceChildren(hEl('p', 'auto-muted', 'Pick a project to view its schedules and automations.'));
      return;
    }
    const st = stateOf(repo);
    if (!st.loaded && !st.loading && !st.error) {
      loadList(repo, false);
    }

    const card = hEl('section', 'auto-card');
    const hd = hEl('div', 'auto-hd');
    const hdLeft = hEl('div', 'auto-row');
    hdLeft.append(hEl('h2', 'auto-title', 'Schedules & Automations'), chipEl('Gate exit 1 skips at $0', 'info'));
    hd.append(hdLeft);
    if (admin) {
      hd.append(mkBtn('New schedule', 'btn-primary', 'auto-new', 'Create a new scheduled automation', () => startNew(repo), false));
    }
    const bd = hEl('div', 'auto-bd');
    if (st.error) {
      const er = hEl('p', 'auto-notice auto-notice-bad');
      er.setAttribute('role', 'alert');
      fillText(er, st.error);
      const retry = mkBtn('Retry', '', 'auto-retry', 'Reload schedules', () => loadList(repo, true), st.loading);
      const erRow = hEl('div', 'auto-between');
      erRow.append(er, retry);
      bd.append(erRow);
    }
    const grid = hEl('div', 'auto-grid');
    grid.append(listColumn(repo, st), detailColumn(repo, st, admin));
    bd.append(grid);
    card.append(hd, bd);
    el.replaceChildren(card);
    restoreFocus(el, focusSnap);
  }

  window.DASH_APP.part('rules-automations', (shared) => {
    sh = shared;
    const api = {
      redraw: render,
      count: (repo) => {
        const st = repo ? STORE.get(repo) : null;
        return st && st.loaded ? st.items.length : null;
      },
    };
    window.DASH_APP.rulesAutomations = api;
    window.DASH_APP.overlay({
      part: 'rules',
      draw(d, ctx) {
        lastData = d;
        lastCtx = ctx;
        render();
      },
    });
    return api;
  });
})();
