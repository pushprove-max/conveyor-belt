// SPDX-License-Identifier: Apache-2.0
// Shared CLI / Model / Effort picker part used by Debug a case (tests-debug.js), Commit patterns
// (tests-patterns.js), and every Code Audit's inline Models drawer (heals-codeaudit.js).
// Backed by window.CT_SHELL.roleModels() and conveyor/lib/efforts.json (including OpenCode `default`).
(() => {
  'use strict';
  const OTHER = '*other';
  const MAX_FALLBACKS = 2;
  const MAX_ROWS = 1 + MAX_FALLBACKS;
  const obj = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null);
  const list = (v) => (Array.isArray(v) ? v : []);
  const strs = (v) => list(v).filter((x) => typeof x === 'string' && x);
  const CLI_LABELS = { claude: 'Claude', codex: 'Codex', opencode: 'OpenCode', antigravity: 'Antigravity' };
  const cliLabel = (c) => CLI_LABELS[c] || String(c || '');

  const installedClis = (clis) => {
    const map = obj(clis) || {};
    return Object.keys(map).filter((c) => obj(map[c]));
  };

  const modelsOf = (catalog, cli, clis) => {
    const map = obj(clis) || {};
    if (!cli || !obj(map[cli])) return [];
    const shell = window.CT_SHELL;
    if (shell && typeof shell.roleModels === 'function') return shell.roleModels(catalog, cli, obj(map[cli]));
    return strs(map[cli].models);
  };

  const effortsOf = (cli, clis) => {
    const map = obj(clis) || {};
    return cli && obj(map[cli]) ? strs(map[cli].efforts) : [];
  };

  const effortFor = (cli, want, clis) => {
    const es = effortsOf(cli, clis);
    if (want && es.includes(want)) return want;
    if (es.includes('medium')) return 'medium';
    return es[0] || '';
  };

  const defaultEffortFor = (cli, rawEffort, clis) => {
    if (typeof rawEffort === 'string' && rawEffort) return rawEffort;
    const es = effortsOf(cli, clis);
    if (cli === 'opencode' && es.includes('default')) return 'default';
    return effortFor(cli, '', clis);
  };

  // Colon-safe serialization and parsing: split first ':' for CLI and last ':' for effort so
  // local/versioned model IDs containing ':' (e.g. ollama/deepseek-r1:32b) round-trip losslessly.
  const formatSpec = (row) => `${String(row?.cli || '').trim()}:${String(row?.model || '').trim()}:${String(row?.effort || '').trim()}`;

  function parseSpec(spec) {
    if (typeof spec !== 'string') return null;
    const i = spec.indexOf(':');
    const j = spec.lastIndexOf(':');
    if (i <= 0 || j <= i + 1 || j >= spec.length - 1) return null;
    return { cli: spec.slice(0, i), model: spec.slice(i + 1, j), effort: spec.slice(j + 1) };
  }

  const validRow = (row, modelRx) => Boolean(
    row && typeof row.cli === 'string' && row.cli.trim()
    && typeof row.model === 'string' && modelRx.test(row.model.trim())
    && typeof row.effort === 'string' && row.effort.trim()
  );

  function chainArgs(rows, modelRx) {
    const xs = list(rows);
    if (!xs.length) return { ok: true, args: [] };
    if (xs.length > MAX_ROWS) return { ok: false, error: `At most ${MAX_FALLBACKS} fallback models are allowed.` };
    for (let i = 0; i < xs.length; i++) {
      if (!validRow(xs[i], modelRx)) {
        const who = i === 0 ? 'Primary' : `Fallback ${i}`;
        return { ok: false, error: `${who}: pick a CLI, a valid model name, and an effort.` };
      }
    }
    const args = ['--model', formatSpec(xs[0])];
    for (let i = 1; i < xs.length; i++) args.push('--fallback', formatSpec(xs[i]));
    return { ok: true, args };
  }

  function savedChainToRows(entry, clis) {
    const e = obj(entry);
    if (!e || !obj(e.model) || typeof e.model.cli !== 'string' || typeof e.model.model !== 'string') return [];
    const one = (s) => ({
      cli: s.cli,
      model: s.model,
      effort: defaultEffortFor(s.cli, s.effort, clis),
    });
    const out = [one(e.model)];
    for (const fb of list(e.fallbacks).slice(0, MAX_FALLBACKS)) {
      if (obj(fb) && typeof fb.cli === 'string' && typeof fb.model === 'string') out.push(one(fb));
    }
    return out;
  }

  function rowFromSeat(seat, clis) {
    const clisList = installedClis(clis);
    const s = obj(seat);
    const cli = s && typeof s.cli === 'string' && (!clisList.length || clisList.includes(s.cli)) ? s.cli : (clisList[0] || '');
    const model = s && s.cli === cli && typeof s.model === 'string' ? s.model : (modelsOf(null, cli, clis)[0] || '');
    const effort = defaultEffortFor(cli, s && s.cli === cli ? s.effort : '', clis);
    return { cli, model, effort };
  }

  function alternateRow(refusedSpecs, clis, catalog) {
    const tried = new Set(strs(refusedSpecs));
    for (const cli of installedClis(clis)) {
      const ms = modelsOf(catalog, cli, clis);
      const eff = cli === 'opencode' && effortsOf(cli, clis).includes('default') ? 'default' : effortFor(cli, '', clis);
      for (const model of ms) {
        const spec = formatSpec({ cli, model, effort: eff });
        if (!tried.has(spec)) return { cli, model, effort: eff };
      }
    }
    const first = installedClis(clis)[0] || 'opencode';
    return { cli: first, model: '', effort: defaultEffortFor(first, '', clis) };
  }

  function shortModel(model) {
    const s = String(model || '').trim();
    if (!s) return 'custom';
    const tail = s.includes('/') ? s.split('/').pop() : s;
    return tail.length > 24 ? `${tail.slice(0, 23)}…` : tail;
  }

  function savedSkepticOf(entry, clis) {
    const e = obj(entry), sk = e && obj(e.skeptic);
    if (!sk || typeof sk.cli !== 'string' || typeof sk.model !== 'string' || !sk.cli || !sk.model) return null;
    return { enabled: true, cli: sk.cli, model: sk.model, effort: defaultEffortFor(sk.cli, sk.effort, clis) };
  }

  function skepticArgs(skeptic, hadSaved, modelRx) {
    if (!skeptic) return { ok: true, args: [] };
    if (!skeptic.enabled) return { ok: true, args: hadSaved ? ['--skeptic', 'off'] : [] };
    if (!validRow(skeptic, modelRx)) {
      return { ok: false, error: 'Skeptic: pick a CLI, a valid model name, and an effort.' };
    }
    return { ok: true, args: ['--skeptic', formatSpec(skeptic)] };
  }

  function summaryLabel(rows, skeptic) {
    const xs = list(rows);
    const base = !xs.length || !xs[0]?.model
      ? 'Tests model'
      : `${shortModel(xs[0].model)}${xs.length - 1 > 0 ? ` · +${xs.length - 1} ${xs.length - 1 === 1 ? 'fallback' : 'fallbacks'}` : ''}`;
    if (skeptic && skeptic.enabled && skeptic.model) return `${base} · Skeptic: ${shortModel(skeptic.model)}`;
    return base;
  }

  function selectEl(h, act, label, opts, value, onChange, cls = 'field board-select') {
    const s = h('select', cls);
    opts.forEach(([val, text]) => {
      const o = h('option', null, text);
      o.value = val;
      o.selected = val === value;
      s.append(o);
    });
    if (act) s.dataset.act = act;
    if (label) s.setAttribute('aria-label', label);
    s.addEventListener('change', () => onChange(s.value));
    return s;
  }

  function inputEl(h, act, label, value, onInput, opts = {}) {
    const inp = h('input', opts.cls || 'field board-select mp-model-in');
    inp.type = 'text';
    inp.maxLength = opts.max || 192;
    inp.value = value || '';
    inp.placeholder = opts.placeholder || 'model name';
    if (act) inp.dataset.act = act;
    if (label) inp.setAttribute('aria-label', label);
    inp.addEventListener('input', () => onInput(inp.value));
    return inp;
  }

  // Reusable single model-field input: select when model is listed (plus Other… when allowOther),
  // or free-text input when CLI has no models, model is unlisted (e.g. colon/provider spec), or custom is set.
  function renderModelField({ h, act, label, cli, model, catalog, clis, onSelect, onInput, allowOther = false, cls = 'field board-select', keepSelect = false }) {
    const listed = cli ? modelsOf(catalog, cli, clis) : [];
    const cur = String(model || '');
    const custom = keepSelect
      ? Boolean(cli && !listed.length)
      : (!listed.length || (cur !== '' && !listed.includes(cur)));
    if (custom) {
      return inputEl(h, act, label, cur, onInput, { placeholder: cli ? `a ${cli} model` : 'model name', cls: `${cls} mp-model-in` });
    }
    const opts = (keepSelect && cur !== '' && !listed.includes(cur) ? [cur, ...listed] : listed).map((m) => [m, m]);
    if (allowOther) opts.push([OTHER, 'Custom model…']);
    return selectEl(h, act, label, opts, cur, (v) => {
      if (v === OTHER) onSelect(OTHER);
      else onSelect(v);
    }, cls);
  }

  // Shared inline row for Code Audit Models drawer and Retry picker.
  function renderAuditRow(opts) {
    const { h, row, index, label, clis, catalog, prefix, onChange, onRemove, canRemove, badge, disabled } = opts;
    const ms = modelsOf(catalog, row.cli, clis);
    const showText = Boolean(row.custom || !ms.length || (row.model && !ms.includes(row.model)));
    const line = h('div', 'mp-row');
    line.dataset.row = String(index);
    line.dataset.key = `mp-row:${index}:${row.cli}:${showText ? 'text' : 'sel'}`;
    const cliList = installedClis(clis);
    const cliOpts = (row.cli && !cliList.includes(row.cli) ? [row.cli, ...cliList] : cliList).map((c) => [c, cliLabel(c)]);
    if (!cliOpts.length) cliOpts.push([row.cli || '', row.cli ? cliLabel(row.cli) : 'No CLI']);
    const cliSel = selectEl(h, `${prefix}-models-cli`, `${label}: CLI`, cliOpts, row.cli, (nextCli) => {
      const nextModels = modelsOf(catalog, nextCli, clis);
      const nextEff = nextCli === 'opencode' && effortsOf(nextCli, clis).includes('default') ? 'default' : effortFor(nextCli, row.effort, clis);
      onChange({ cli: nextCli, model: nextModels[0] || '', effort: nextEff, custom: false });
    });
    let modelCtl;
    if (showText) {
      const wrap = h('span', 'mp-model-wrap');
      const txt = inputEl(h, `${prefix}-models-model`, `${label}: model`, row.model, (val) => {
        onChange({ model: val, custom: true }, true);
      }, { placeholder: row.cli === 'opencode' ? 'provider/model (e.g. ollama/qwen3-coder)' : `a ${row.cli || 'CLI'} model`, cls: 'field mp-mono mp-model-in' });
      txt.disabled = Boolean(disabled);
      wrap.append(txt);
      if (ms.length) {
        const back = h('button', 'btn btn-quiet mp-list-btn', 'List');
        back.type = 'button';
        back.dataset.act = `${prefix}-models-list`;
        back.setAttribute('aria-label', `${label}: choose from listed models`);
        back.disabled = Boolean(disabled);
        back.addEventListener('click', () => onChange({ model: ms[0] || '', custom: false }));
        wrap.append(back);
      }
      modelCtl = wrap;
    } else {
      modelCtl = selectEl(h, `${prefix}-models-model`, `${label}: model`, ms.map((m) => [m, m]).concat([[OTHER, 'Custom model…']]),
        row.model || ms[0] || '', (val) => {
          if (val === OTHER) onChange({ model: '', custom: true });
          else onChange({ model: val, custom: false });
        }, 'field board-select mp-mono');
    }
    const es = effortsOf(row.cli, clis);
    const effList = row.effort && !es.includes(row.effort) ? [row.effort, ...es] : es;
    const effSel = selectEl(h, `${prefix}-models-effort`, `${label}: effort`,
      effList.length ? effList.map((e) => [e, e]) : [[row.effort || '', row.effort || 'default']],
      row.effort, (val) => onChange({ effort: val }));
    cliSel.disabled = effSel.disabled = Boolean(disabled);
    if (modelCtl.tagName === 'SELECT') modelCtl.disabled = Boolean(disabled);
    let tail;
    if (canRemove) {
      tail = h('button', 'btn btn-quiet mp-remove-btn', 'Remove');
      tail.type = 'button';
      tail.dataset.act = `${prefix}-models-remove`;
      tail.setAttribute('aria-label', `Remove ${label}`);
      tail.disabled = Boolean(disabled);
      tail.addEventListener('click', onRemove);
    } else {
      tail = h('span', 'chip chip-quiet mp-badge', badge || 'Default');
    }
    line.append(h('strong', 'mp-row-label', label), cliSel, modelCtl, effSel, tail);
    return line;
  }

  function renderSkepticRow(opts) {
    const { h, skeptic, clis, catalog, prefix, disabled, onChange } = opts;
    const on = Boolean(skeptic && skeptic.enabled);
    const row = obj(skeptic) || { cli: installedClis(clis)[0] || '', model: '', effort: '' };
    const ms = modelsOf(catalog, row.cli, clis);
    const showText = Boolean(row.custom || !ms.length || (row.model && !ms.includes(row.model)));
    const line = h('div', `mp-sk-row${on ? ' is-on' : ''}`);
    line.dataset.key = `mp-sk:${on ? 'on' : 'off'}:${row.cli}:${showText ? 'text' : 'sel'}`;
    const lab = h('label', 'mp-sk-label');
    const chk = h('input', 'sh-check');
    chk.type = 'checkbox';
    chk.checked = on;
    chk.disabled = Boolean(disabled);
    chk.dataset.act = `${prefix}-models-skeptic-on`;
    chk.setAttribute('aria-label', 'Enable Skeptic cross-check');
    chk.addEventListener('change', () => onChange({ enabled: chk.checked }));
    lab.append(chk, h('strong', null, 'Skeptic'));
    const cliList = installedClis(clis);
    const cliOpts = (row.cli && !cliList.includes(row.cli) ? [row.cli, ...cliList] : cliList).map((c) => [c, cliLabel(c)]);
    if (!cliOpts.length) cliOpts.push([row.cli || '', row.cli ? cliLabel(row.cli) : 'No CLI']);
    const cliSel = selectEl(h, `${prefix}-models-skeptic-cli`, 'Skeptic: CLI', cliOpts, row.cli, (nextCli) => {
      const nextModels = modelsOf(catalog, nextCli, clis);
      const nextEff = nextCli === 'opencode' && effortsOf(nextCli, clis).includes('default') ? 'default' : effortFor(nextCli, row.effort, clis);
      onChange({ cli: nextCli, model: nextModels[0] || '', effort: nextEff, custom: false });
    });
    let modelCtl;
    if (showText) {
      const wrap = h('span', 'mp-model-wrap');
      const txt = inputEl(h, `${prefix}-models-skeptic-model`, 'Skeptic: model', row.model, (val) => {
        onChange({ model: val, custom: true }, true);
      }, { placeholder: row.cli === 'opencode' ? 'provider/model' : `a ${row.cli || 'CLI'} model`, cls: 'field mp-mono mp-model-in' });
      txt.disabled = Boolean(disabled || !on);
      wrap.append(txt);
      if (ms.length) {
        const back = h('button', 'btn btn-quiet mp-list-btn', 'List');
        back.type = 'button';
        back.disabled = Boolean(disabled || !on);
        back.addEventListener('click', () => onChange({ model: ms[0] || '', custom: false }));
        wrap.append(back);
      }
      modelCtl = wrap;
    } else {
      modelCtl = selectEl(h, `${prefix}-models-skeptic-model`, 'Skeptic: model', ms.map((m) => [m, m]).concat([[OTHER, 'Custom model…']]),
        row.model || ms[0] || '', (val) => {
          if (val === OTHER) onChange({ model: '', custom: true });
          else onChange({ model: val, custom: false });
        }, 'field board-select mp-mono');
    }
    const es = effortsOf(row.cli, clis);
    const effList = row.effort && !es.includes(row.effort) ? [row.effort, ...es] : es;
    const effSel = selectEl(h, `${prefix}-models-skeptic-effort`, 'Skeptic: effort',
      effList.length ? effList.map((e) => [e, e]) : [[row.effort || '', row.effort || 'default']],
      row.effort, (val) => onChange({ effort: val }));
    cliSel.disabled = effSel.disabled = Boolean(disabled || !on);
    if (modelCtl.tagName === 'SELECT') modelCtl.disabled = Boolean(disabled || !on);
    line.append(lab, cliSel, modelCtl, effSel, h('span', 'chip chip-info mp-badge', '~1.2x · findings only'));
    return line;
  }

  function renderAuditToggle(opts) {
    const { h, prefix, open, rows, skeptic, disabled, onToggle } = opts;
    const active = list(rows).length > 0 || Boolean(skeptic && skeptic.enabled);
    const label = `Models: ${summaryLabel(rows, skeptic)} ${open ? '▴' : '▾'}`;
    const btn = h('button', `btn mp-toggle${open || active ? ' mp-toggle-active' : ''}`, label);
    btn.type = 'button';
    btn.dataset.act = `${prefix}-models-toggle`;
    btn.dataset.focus = `${prefix}-models-toggle`;
    btn.setAttribute('aria-expanded', String(Boolean(open)));
    btn.disabled = Boolean(disabled);
    btn.addEventListener('click', onToggle);
    return btn;
  }

  function renderAuditDrawer(opts) {
    const { h, prefix, rows, hasSaved, skeptic, testsSeat, clis, catalog, busy, note,
      onChangeRow, onAddFallback, onRemoveFallback, onChangeSkeptic, onSaveDefault, onResetDefault, onDone } = opts;
    const box = h('section', 'mp-drawer');
    box.dataset.key = 'models-drawer';
    box.setAttribute('aria-label', 'Audit models');
    const head = h('div', 'mp-drawer-head');
    const titleWrap = h('div', 'mp-drawer-title');
    titleWrap.append(h('strong', null, 'Audit models'), ' ',
      h('span', 'mp-sub', '· Shared across all Code Audits (default: Tests model)'));
    const resetBtn = h('button', 'btn btn-quiet', 'Use Tests model');
    resetBtn.type = 'button';
    resetBtn.dataset.act = `${prefix}-models-reset`;
    resetBtn.disabled = Boolean(busy || (!hasSaved && !rows.length && !(skeptic && skeptic.enabled)));
    resetBtn.addEventListener('click', onResetDefault);
    head.append(titleWrap, resetBtn);
    box.append(head);

    const effectiveRows = rows.length ? rows : [rowFromSeat(testsSeat, clis)];
    const isDefaultRow = !rows.length && !hasSaved;
    effectiveRows.forEach((row, i) => {
      const label = i === 0 ? 'Primary' : `Fallback ${i}`;
      box.append(renderAuditRow({
        h, row, index: i, label, clis, catalog, prefix, disabled: busy,
        canRemove: i > 0,
        badge: isDefaultRow ? 'Default' : (hasSaved ? 'Saved' : 'Override'),
        onChange: (next, silent) => onChangeRow(i, next, silent),
        onRemove: () => onRemoveFallback(i),
      }));
    });
    if (typeof onChangeSkeptic === 'function') {
      const fallbackSk = alternateRow(effectiveRows.map(formatSpec), clis, catalog);
      const skRow = skeptic ? { ...fallbackSk, ...skeptic } : { ...fallbackSk, enabled: false };
      box.append(renderSkepticRow({ h, skeptic: skRow, clis, catalog, prefix, disabled: busy, onChange: onChangeSkeptic }));
    }

    if (note) {
      box.append(h('p', 'mp-note', note));
    }

    const foot = h('div', 'mp-drawer-foot');
    const addBtn = h('button', 'btn btn-quiet', '+ Add fallback');
    addBtn.type = 'button';
    addBtn.dataset.act = `${prefix}-models-add`;
    addBtn.disabled = Boolean(busy || effectiveRows.length >= MAX_ROWS);
    addBtn.addEventListener('click', onAddFallback);

    const right = h('div', 'mp-drawer-actions');
    const saveBtn = h('button', 'btn mp-btn-ok', 'Save as default');
    saveBtn.type = 'button';
    saveBtn.dataset.act = `${prefix}-models-save`;
    saveBtn.disabled = Boolean(busy || !installedClis(clis).length);
    saveBtn.addEventListener('click', onSaveDefault);

    const doneBtn = h('button', 'btn btn-quiet', 'Done');
    doneBtn.type = 'button';
    doneBtn.dataset.act = `${prefix}-models-done`;
    doneBtn.addEventListener('click', onDone);

    right.append(saveBtn, doneBtn);
    foot.append(addBtn, right);
    box.append(foot);
    return box;
  }

  window.DASH_APP.part('model-picker', () => ({
    OTHER, MAX_FALLBACKS, MAX_ROWS,
    cliLabel, installedClis, modelsOf, effortsOf, effortFor, defaultEffortFor,
    formatSpec, parseSpec, validRow, chainArgs, savedChainToRows, savedSkepticOf, skepticArgs, rowFromSeat, alternateRow,
    summaryLabel, renderModelField, renderAuditToggle, renderAuditDrawer, renderAuditRow, renderSkepticRow,
  }));
})();
