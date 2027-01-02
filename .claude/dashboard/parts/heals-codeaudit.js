// SPDX-License-Identifier: Apache-2.0
// Code audit panes share rendering and filing rules. Each registration gets its own drafts and actions.
(() => {
  'use strict';
  // Canonical filing limits live on panels/tests.js (DASH_APP.filingLimits, also read by dashboard_server_control.py).
  const limits = () => window.DASH_APP.filingLimits;
  const titleMax = () => limits().title;
  const bodyMax = () => limits().body;
  const whyMax = () => limits().said;
  const RUN_ID = /^[0-9a-f]{12}$/;
  const AREA_PATH = /^[A-Za-z0-9_./[\]-]{1,200}$/;
  const SKIPPED_LABELS = {
    binary: ['binary', 'binary'],
    fixtures: ['fixture', 'fixtures'],
    generated: ['generated', 'generated'],
    nonRegular: ['non-regular', 'non-regular'],
    nonSource: ['non-source', 'non-source'],
    parseErrors: ['parse error', 'parse errors'],
    symlinks: ['symlink', 'symlinks'],
    tooLarge: ['too large', 'too large'],
    vendored: ['vendored', 'vendored'],
  };
  const CTRL_LINE = /[\x00-\x1f\x7f]/; // eslint-disable-line no-control-regex
  const CTRL_BODY = /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/; // eslint-disable-line no-control-regex
  const FILED_TONE = { Verified: 'ok', 'Still present': 'bad', 'Could not verify': 'warn', Landed: 'info', Filed: 'quiet' };
  const FILED_STATES = Object.keys(FILED_TONE);
  const PRIOS = ['P0', 'P1', 'P2', 'P3'];
  const TRUNC_WHY = {
    max_groups: 'candidate group limit reached',
    max_bytes: 'dossier byte limit reached',
    max_groups_and_max_bytes: 'candidate group and dossier byte limits reached',
    max_batches: 'wave limit reached',
    max_batches_and_max_bytes: 'wave and dossier byte limits reached',
    quota: 'scanner selection limit reached',
  };

  // ---- pure data helpers (exported for dashboard-logic.heals-ssot.test.mjs) ----
  const isObj = (v) => Boolean(v && typeof v === 'object' && !Array.isArray(v));
  const arr = (v) => (Array.isArray(v) ? v : []);
  const fin = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
  const str = (v) => (typeof v === 'string' ? v : '');
  const findingTitle = (f) => str(f.summary) || str(f.card?.title) || str(f.pairId);

  function normalizeSsot(raw) {
    if (!isObj(raw)) return { present: false, run: null, coverage: null, open: [], dismissed: [], filed: [] };
    const run = isObj(raw.run) && typeof raw.run.state === 'string' ? raw.run : null;
    const cov = run?.coverage || (!isRunning(run) && isObj(raw.coverage) ? raw.coverage : null);
    const rows = (k) => arr(raw[k]).filter((x) => isObj(x) && typeof x.pairId === 'string');
    const data = { present: true, run, coverage: cov, hidden: {} };
    for (const key of ['open', 'dismissed', 'filed']) {
      data[key] = rows(key);
      const total = raw[key + 'Total'];
      if (Number.isInteger(total) && total > data[key].length) data.hidden[key] = total - data[key].length;
    }
    data.unjudged = rows('unjudged');
    data.watermarkHeld = typeof raw.watermarkHeld === 'boolean' ? raw.watermarkHeld : data.unjudged.length > 0;
    data.decidedPairs = fin(cov?.reviewedPairs);
    data.expectedPairs = data.decidedPairs !== null && fin(cov?.remainingPairs) !== null
      ? data.decidedPairs + cov.remainingPairs : null;
    if (typeof raw.repoVisibility === 'string') data.repoVisibility = raw.repoVisibility;
    if (typeof raw.findingsRev === 'string' && raw.findingsRev) data.findingsRev = raw.findingsRev;
    data.listed = data.open;
    data.counts = { ...raw.resourceCounts, ...raw.signalCounts };
    if (isObj(raw.filedCounts)) data.filedCounts = raw.filedCounts;
    return data;
  }

  // The open findings that match, and how many more the snapshot counted (resourceCounts, signalCounts) before its cut.
  function countOf(data, key, match) {
    if (data.totals) return { n: data.counts[key], hidden: 0 };
    const hidden = (fin(data.counts?.[key]) ?? 0) - arr(data.listed).filter(match).length;
    return { n: data.open.filter(match).length, hidden: Math.max(0, hidden) };
  }
  function countLabel(data, count) {
    const { n, hidden } = (data.projects || [data]).map(count)
      .reduce((sum, c) => ({ n: sum.n + c.n, hidden: sum.hidden + c.hidden }), { n: 0, hidden: 0 });
    return hidden ? `${n} of ${n + hidden}` : String(n);
  }

  // Local dismissals, restores and filings move visible rows only.
  const auditLabel = (data, key) => countLabel(data, d => d.totals
    ? { n: d.totals[key], hidden: 0 }
    : { n: d[key].length, hidden: d.hidden?.[key] || 0 });

  const isRunning = (run) => Boolean(run && (run.state === 'running' || run.state === 'queued'));
  const defaultPrio = (inst, cond) => inst.conditions.get(cond)?.priority || 'P2';
  const rankOf = (inst, f) => (inst.cfg.rankOf ? inst.cfg.rankOf(f) : f.condition);
  const condTone = (inst, cond) => inst.conditions.get(cond)?.tone || 'quiet';
  const filedTone = (st) => FILED_TONE[st] || 'quiet';

  function sortOpen(inst, items) {
    return arr(items).filter((x) => isObj(x) && typeof x.pairId === 'string').slice().sort((a, b) => {
      const ca = inst.conditions.get(rankOf(inst, a))?.order ?? Infinity;
      const cb = inst.conditions.get(rankOf(inst, b))?.order ?? Infinity;
      return ca - cb || str(a.pairId).localeCompare(str(b.pairId));
    });
  }

  function filterOpen(inst, items, cond = 'all', query = '', showDisputed = false) {
    const q = query.trim().toLowerCase();
    const { signals } = inst.cfg, field = inst.cfg.resources ? 'resource' : 'condition';
    return sortOpen(inst, items).filter((f) => (signals ? signals.every((s) => !inst.ui.signals.has(s.key) || s.match(f, inst)) : showDisputed || !inst.isDisputed?.(f)) &&
      (!cond || cond === 'all' || f[field] === cond) &&
      (!q || [f, ...Object.values(f).filter(isObj)].some(obj =>
        Object.values(obj).some(v => str(v).toLowerCase().includes(q)))));
  }

  function resetFilters(inst) {
    inst.ui.cond = 'all';
    inst.ui.query = '';
    inst.ui.showDisputed = false;
    inst.ui.signals.clear();
  }

  function validateCardEdit(title, body) {
    const tMax = titleMax(), bMax = bodyMax();
    const t = str(title).trim(), b = str(body).replace(/\r\n/g, '\n').trim();
    if (!t) return { ok: false, error: 'Card title cannot be empty.' };
    if (/[\r\n]/.test(t)) return { ok: false, error: 'Card title must be one line.' };
    if (t.length > tMax) return { ok: false, error: `Card title exceeds ${tMax} characters.` };
    if (CTRL_LINE.test(t)) return { ok: false, error: 'Card title contains an unsupported control character.' };
    if (!b) return { ok: false, error: 'Card body cannot be empty.' };
    if (b.length > bMax) return { ok: false, error: `Card body exceeds ${bMax} characters.` };
    if (CTRL_BODY.test(b)) return { ok: false, error: 'Card body contains an unsupported control character.' };
    return { ok: true, title: t, body: b };
  }

  function validateDismissReason(inst, why) {
    const wMax = whyMax();
    const w = str(why).trim();
    if (!w) return { ok: false, error: `Give a one-line reason why this ${inst.cfg.finding} is intentional.` };
    if (/[\r\n]/.test(w)) return { ok: false, error: 'Dismiss reason must be one line.' };
    if (w.length > wMax) return { ok: false, error: `Dismiss reason exceeds ${wMax} characters.` };
    if (CTRL_LINE.test(w)) return { ok: false, error: 'Dismiss reason contains an unsupported control character.' };
    return { ok: true, why: w };
  }

  const posInt = (v) => (Number.isInteger(v) && v > 0 ? v : null);
  function cardFileInfo(item, run) {
    const f = isObj(item) ? item : {};
    const cards = isObj(run) ? arr(run.cards) : [];
    const hit = (!f.scanId || f.scanId === run?.id) && cards.find((c) => isObj(c) && c.pairId === f.pairId);
    const runId = hit && RUN_ID.test(str(run.id)) ? run.id : null;
    const scanId = RUN_ID.test(str(f.scanId)) ? f.scanId : runId;
    const cardN = posInt(f.cardN ?? hit?.n);
    const fCard = isObj(f.card) ? f.card : null;
    const origTitle = str(fCard && fCard.title) || str(hit && hit.title) || str(f.summary).slice(0, titleMax());
    const bodyCard = str(fCard?.body) ? fCard : hit;
    const origBody = str(bodyCard?.body);
    const bodyCut = bodyCard?.bodyCut === true;
    return { scanId, cardN, origTitle, origBody, bodyCut, canFile: Boolean(scanId && cardN !== null && cardN <= 999) };
  }

  function buildFileArgs(inst, scanId, entries, opts = {}) {
    if (!RUN_ID.test(str(scanId))) return { ok: false, error: 'Missing audit run ID for filing.' };
    const xs = arr(entries).filter((e) => isObj(e) && Number.isInteger(e.cardN) && e.cardN > 0);
    if (!xs.length) return { ok: false, error: 'No fileable cards selected.' };
    const args = [scanId, '--cards', xs.map((e) => String(e.cardN)).join(',')];
    if (opts.batch && xs.length >= 2) args.push('--batch');
    const auto = xs.filter((e) => e.auto).map((e) => String(e.cardN));
    if (PRIOS.includes(opts.prio) && auto.length < xs.length) {
      args.push('--prio', opts.prio);
      if (auto.length) args.push('--auto', auto.join(','));
    }
    if (inst.cfg.forceHeld || opts.mode === 'held') args.push('--held');
    else if (opts.mode === 'queue') args.push('--queue');
    for (const e of xs) {
      const t = str(e.title), b = str(e.body).replace(/\r\n/g, '\n');
      if (t === str(e.origTitle) && b === str(e.origBody).replace(/\r\n/g, '\n')) continue;
      if (e.bodyCut) return { ok: false, error: `Card ${e.cardN}: The Board shows only part of the body. File the original card without edits.` };
      const v = validateCardEdit(t, b);
      if (!v.ok) return { ok: false, error: `Card ${e.cardN}: ${v.error}` };
      args.push('--edit', String(e.cardN), v.title, v.body);
    }
    return { ok: true, args };
  }

  // The priority shown for the card. `auto`: nobody picked it and it can expire before the filing, so the engine ranks it.
  const filePrio = (inst, item, d) => ({
    prio: d && PRIOS.includes(d.prio) ? d.prio : defaultPrio(inst, rankOf(inst, item)),
    auto: !d?.picked && Boolean(inst.cfg.expires?.(item)),
  });

  function groupBatchByScan(inst, items, run, getDraft) {
    const by = new Map(), unfileable = [];
    for (const item of sortOpen(inst, items)) {
      const info = cardFileInfo(item, run);
      if (!info.canFile) { unfileable.push(item); continue; }
      const d = typeof getDraft === 'function' ? getDraft(item, info) : null;
      const { prio, auto } = filePrio(inst, item, d);
      const entry = { item, ...info, title: d ? d.title : info.origTitle, body: d ? d.body : info.origBody, prio, auto };
      const mode = inst.cfg.forceHeld || item.forceHeld ? 'held' : 'queue';
      const gk = `${info.scanId}|${prio}|${mode}`;
      let g = by.get(gk);
      if (!g) { g = { scanId: info.scanId, prio, mode, entries: [] }; by.set(gk, g); }
      g.entries.push(entry);
    }
    // A refusal on a mandatory hold must not block approved cards.
    const groups = Array.from(by.values()).sort((a, b) => Number(a.mode === 'held') - Number(b.mode === 'held'));
    return { groups, unfileable };
  }

  function parseFileResult(text, ok, cardNs) {
    const raw = str(text), filedSet = new Set(), refs = new Map();
    const lines = raw.split('\n').map((s) => s.trim()).filter(Boolean);
    const filedLines = [], errLines = [];
    for (const ln of lines) {
      const bm = /^Batch [1-9][0-9]* \(cards ([1-9][0-9]*(?:,[1-9][0-9]*)*)\):\s*(.+)$/.exec(ln);
      if (bm) {
        const ref = bm[2].trim();
        bm[1].split(',').forEach((s) => { const n = Number(s); filedSet.add(n); refs.set(n, ref); });
        filedLines.push(ln);
        continue;
      }
      const m = /^Card ([1-9][0-9]*), wave [0-9]+:\s*(.+)$/.exec(ln)
        || /^Card ([1-9][0-9]*): filed before as (.+)$/.exec(ln);
      if (m) { const n = Number(m[1]); filedSet.add(n); refs.set(n, m[2].trim()); filedLines.push(ln); }
      else errLines.push(ln);
    }
    const queueWarn = /is filed, but could not be queued/.test(raw);
    const want = arr(cardNs);
    const filedNs = want.filter((n) => filedSet.has(n));
    const remainingNs = want.filter((n) => !filedSet.has(n));
    return {
      filedNs, remainingNs, refs, queueWarn,
      filedSummary: filedLines.join('; '),
      errorText: errLines.join('; ') || raw,
      summary: lines.join('; '),
    };
  }

  function formatRunNote(inst, text, stop) {
    const t = str(text).trim();
    if (!t || RUN_ID.test(t)) return stop ? inst.STOP_NOTE : inst.START_NOTE;
    return t;
  }

  function shouldClearStartNote(started, run) {
    if (!isObj(started) || !isObj(run)) return false;
    if (typeof run.id !== 'string' || !RUN_ID.test(run.id) || run.id === started.prevId || started.state === 'sending') return false;
    if (started.runId) return run.id === started.runId;
    const ms = coverage().runTime(run.asked || run.start);
    return ms === null || ms >= Math.floor(started.at / 1000) * 1000;
  }
  window.DASH_APP.auditRun = { id: RUN_ID, matches: shouldClearStartNote };

  function validateArea(inst, raw) {
    const a = str(raw).trim();
    if (!a) return { ok: true, area: '' };
    if (a.length > 200) return { ok: false, error: 'Area path exceeds 200 characters.' };
    if (a[0] === '/' || a[0] === '-') return { ok: false, error: 'Area path cannot start with / or -.' };
    if (a.includes('..') || a.includes('//') || a.split('/').includes('.')) {
      return { ok: false, error: 'Area path cannot contain .., //, or a . segment.' };
    }
    if (!(inst.cfg.areaPath || AREA_PATH).test(a)) return { ok: false, error: 'Area path may only use letters, digits, _, ., /, [, ], and -.' };
    return { ok: true, area: a };
  }

  function skippedLabel(key, count) {
    if (Object.hasOwn(SKIPPED_LABELS, key)) {
      const [one, many] = SKIPPED_LABELS[key];
      return `${count} ${count === 1 ? one : many}`;
    }
    const clean = str(key).replace(/([a-z0-9])([A-Z])/g, '$1 $2').replace(/[_-]+/g, ' ').trim().toLowerCase();
    return `${count} ${clean || 'other'}`;
  }

  function runningSteps(inst, run) {
    const queued = !run || run.state === 'queued';
    const cov = !queued && isObj(run.coverage) ? run.coverage : null;
    const hasCov = Boolean(cov && fin(cov.scannedFiles) !== null);
    const wave = coverage().waveProgress(run, hasCov);
    const pct = cov && Number.isInteger(cov.reviewedPairs) && Number.isInteger(cov.remainingPairs)
      && cov.reviewedPairs + cov.remainingPairs > 0 ? Math.min(0.99, cov.reviewedPairs / (cov.reviewedPairs + cov.remainingPairs)) : null;
    return {
      pct,
      steps: [
        { key: 'scan', title: '1. Pre-scan repository', status: queued ? 'Queued' : hasCov ? 'Scanned' : 'Running',
          tone: queued ? 'quiet' : 'info',
          desc: hasCov ? `Scanned ${cov.scannedFiles.toLocaleString('en-US')} ${cov.scannedFiles === 1 ? 'file' : 'files'}.` : 'Deterministically scans tracked source files at the pinned commit.' },
        { key: 'judge', title: '2. Judge candidates', status: hasCov ? 'Running' : 'Waiting',
          tone: hasCov ? 'info' : 'quiet',
          desc: wave ? wave.desc : inst.cfg.judge },
        { key: 'gates', title: '3. Verify proof gates', status: 'Waiting', tone: 'quiet',
          desc: 'Checks pinned-SHA quotes byte-for-byte, non-overlap, and Done-when form.' },
      ],
    };
  }

  function coverageNote(cov) {
    if (!isObj(cov) || cov.truncated !== true) return null;
    const inc = fin(cov.includedGroups), tot = fin(cov.candidateGroupsTotal), held = fin(cov.handledGroups);
    const excluded = [inc, tot, held].includes(null) ? '' : ` ${(tot - held - inc).toLocaleString('en-US')} excluded.`;
    const why = TRUNC_WHY[cov.truncationReason] || str(cov.truncationReason) || 'limit reached';
    return `Included ${inc === null ? 'unknown' : inc.toLocaleString('en-US')} of ${tot === null ? 'unknown' : tot.toLocaleString('en-US')} ${tot === 1 ? 'candidate group' : 'candidate groups'} (${why}).${excluded} Groups beyond the limit were not reviewed yet.`;
  }

  function applyLocal(data, local) {
    const openIds = new Set(data.open.map((x) => x.pairId));
    const disIds = new Set(data.dismissed.map((x) => x.pairId));
    const filedIds = new Set(data.filed.map((x) => x.pairId));
    local.dismissed.forEach((_, id) => { if (disIds.has(id)) local.dismissed.delete(id); });
    local.restored.forEach((id) => { if (openIds.has(id)) local.restored.delete(id); });
    local.filed.forEach((_, id) => { if (filedIds.has(id)) local.filed.delete(id); });
    const open = [], dismissed = [], filed = data.filed.slice();
    let localFiled = 0;
    for (const f of data.open) {
      if (local.dismissed.has(f.pairId)) {
        const d = local.dismissed.get(f.pairId);
        dismissed.push({ ...f, status: 'Dismissed', dismissReason: d.why, dismissedAt: d.at });
      } else if (local.filed.has(f.pairId)) {
        filed.unshift({ ...f, status: 'Filed', filedIssue: local.filed.get(f.pairId).ref });
        localFiled++;
      } else open.push(f);
    }
    for (const f of data.dismissed) {
      if (local.restored.has(f.pairId)) open.push({ ...f, status: 'Open', dismissReason: null, dismissedAt: null });
      else dismissed.push(f);
    }
    const runId = data.run?.id || '';
    if (local.unjudgedRunId !== runId) {
      local.unjudgedRunId = runId;
      local.unjudgedDismissed = new Set();
    }
    const disU = local.unjudgedDismissed || new Set();
    const unjudged = arr(data.unjudged).filter((u) => !disU.has(u.pairId));
    const next = { ...data, open, dismissed, filed, unjudged };
    if (localFiled && isObj(data.filedCounts) && Number.isInteger(data.filedCounts.Filed)) {
      next.filedCounts = { ...data.filedCounts, Filed: data.filedCounts.Filed + localFiled };
    }
    return next;
  }

  function localFor(inst, repo) {
    if (!inst.ui.local.has(repo)) inst.ui.local.set(repo, { dismissed: new Map(), restored: new Set(), filed: new Map(), unjudgedDismissed: new Set(), unjudgedRunId: '' });
    return inst.ui.local.get(repo);
  }
  const draftKey = (repo, pairId) => `${repo}|${pairId}`;
  function draftOf(inst, repo, item, info) {
    const k = draftKey(repo, item.pairId);
    const fresh = !inst.ui.drafts.has(k);
    if (fresh) inst.ui.drafts.set(k, {});
    const draft = inst.ui.drafts.get(k);
    // A rank can change under an open editor, as when its profile expires. A priority the user picked stays.
    if (!draft.picked) draft.prio = defaultPrio(inst, rankOf(inst, item));
    if (!fresh && !info.bodyCut && !draft.bodyCut) {
      return draft;
    }
    // The page keeps the controls and their listeners across redraws.
    draft.title = info.origTitle;
    draft.body = info.origBody;
    draft.bodyCut = info.bodyCut;
    return draft;
  }
  const redrawNow = (inst) => {
    const { S } = inst.deps;
    const pane = S.parts?.panes?.[inst.cfg.key];
    if (S.m && pane && !pane.hidden && !S.parts.panes.audits?.hidden) draw(inst, S.m, true);
  };

  function modelsOf(inst) {
    if (!inst.models) {
      inst.models = window.DASH_APP.use('heals-audit-models', {
        inst, isObj, redrawNow, actionsOf,
      });
    }
    return inst.models;
  }

  function actionsOf(inst) {
    if (!inst.actions) {
      const mm = modelsOf(inst);
      inst.actions = window.DASH_APP.use('heals-audit-actions', {
        inst, RUN_ID, str, isObj, normalizeSsot, cardFileInfo, buildFileArgs,
        groupBatchByScan, parseFileResult, formatRunNote, validateArea,
        validateDismissReason, localFor, draftKey, draftOf, filePrio, redrawNow,
        snapAuditsSig: mm.snapAuditsSig, savedChainOf: mm.savedChainOf, savedSkepticOf: mm.savedSkepticOf,
      });
    }
    return inst.actions;
  }

  // ---- UI builders ----
  const coverage = () => window.DASH_APP.use('heals-coverage');
  const runState = (inst, run, cov) => run && coverage().stateOf(run, cov || run.coverage, inst.deps.chk.STATE);

  function shaBadge(inst, sha, repoUrl) {
    const { S, h } = inst.deps;
    if (typeof sha !== 'string' || !sha) return null;
    const short = sha.slice(0, 7), code = h('code', 'sh-ssot-sha', short);
    code.title = sha;
    const wrap = h('span', 'chip chip-quiet sh-ssot-sha-badge');
    wrap.append(h('span', 'sh-ssot-sha-label', 'SHA'), ' ', repoUrl ? S.ctx.text.linkTo(code, `${repoUrl}/commit/${sha}`, 'sh-ssot-sha-link') : code);
    return wrap;
  }

  function makeAreaInput(inst, repo, run) {
    const { h, audit } = inst.deps;
    const running = isRunning(run);
    const inp = h('input', 'sh-search sh-ssot-area-in');
    inp.type = 'text';
    inp.maxLength = 200;
    inp.value = repo ? (inst.ui.areas.get(repo) || '') : '';
    inp.placeholder = 'All areas (e.g. src/api)';
    inp.setAttribute('aria-label', 'Area path (optional)');
    inp.dataset.act = `${inst.cfg.prefix}-area`;
    inp.dataset.focus = `${inst.cfg.prefix}-area`;
    inp.dataset.key = `area:${repo || 'all'}`;
    inp.disabled = !repo || running || inst.ui.busy || inst.ui.started.has(repo);
    inp.title = !repo ? audit.ONE : `Optional repository path to scope the ${inst.cfg.name} audit`;
    if (repo) inp.addEventListener('input', () => {
      inst.ui.auditConfirm?.reset();
      inst.ui.areas.set(repo, inp.value);
    });
    return inp;
  }

  function makeRunButton(inst, repo, run) {
    const { h, audit } = inst.deps;
    const running = isRunning(run);
    const waiting = run?.awaitingResults, stopping = running && inst.progress?.isStopping?.(repo, run.id);
    const label = waiting ? 'Loading results' : stopping ? 'Stopping…' : running ? 'Stop audit' : run && !run.canContinue && (run.state !== 'done' || run.coverage?.truncated)
      ? 'Start new audit' : `Run ${inst.cfg.title} audit`;
    const b = h('button', `btn ${running || waiting ? 'btn-quiet' : 'btn-primary'} sh-ssot-run-btn`, label);
    b.type = 'button';
    b.dataset.act = running ? `${inst.cfg.prefix}-stop` : `${inst.cfg.prefix}-run`;
    b.dataset.focus = repo ? actionsOf(inst).runFocus(repo, running ? run.id : null) : `${inst.cfg.prefix}-run:all`;
    b.dataset.key = running ? `stop:${repo}:${run.id}` : `run:${repo || 'all'}`;
    b.disabled = !repo || waiting || stopping || inst.ui.busy || inst.ui.started.has(repo) || (running && !RUN_ID.test(run.id));
    if (!repo) b.title = audit.ONE;
    return b;
  }

  const mp = () => window.DASH_APP.use('model-picker');

  function topBarEl(inst, x, data, now) {
    const { S, h, chk } = inst.deps;
    const left = h('div', 'sh-ssot-top sh-ssot-meta');
    const pending = inst.ui.started.get(x.repo), start = window.DASH_APP.auditStart;
    const run = pending ? null : data.run;
    const sha = pending || isRunning(run) ? null : run?.commit || data.open[0]?.scanSha;
    const meta = h('div', 'sh-ssot-meta');
    const badge = shaBadge(inst, sha, x.repoUrl);
    if (badge) meta.append(badge);
    const st = runState(inst, run, data.coverage);
    if (st && !isRunning(run)) meta.append(S.ctx.chip(st[0], st[1]));
    if (run && run.modelSkipped === true) meta.append(S.ctx.chip('0 model calls', 'quiet'));
    if (run && run.end) meta.append(h('span', 'sh-hint', `Last audit ${chk.day(run.end, true)}`));
    if (meta.childNodes.length) left.append(meta);
    const row = h('div', 'vfy-scan-row');
    const scope = h('label', 'sh-ssot-scope', 'Area path (optional)');
    scope.append(makeAreaInput(inst, x.repo, run));
    const mm = modelsOf(inst);
    const toggle = mp().renderAuditToggle({
      h, prefix: inst.cfg.prefix, open: inst.ui.modelsOpen.has(x.repo),
      rows: mm.activeModelRows(x), skeptic: mm.activeSkeptic(x), disabled: !x.repo || inst.ui.busy,
      onToggle: () => {
        if (!inst.ui.modelsOpen.delete(x.repo)) inst.ui.modelsOpen.add(x.repo);
        redrawNow(inst);
      },
    });
    const b = makeRunButton(inst, x.repo, run);
    row.append(scope, toggle, b);
    const more = coverage().continueButton(S, run, data.coverage, x.repo, (b) =>
      actionsOf(inst).runOrStop(x.repo, null, b, null, run.id));
    if (more) {
      b.classList.remove('btn-primary');
      b.classList.add('btn-quiet');
      if (inst.ui.busy || inst.ui.started.has(x.repo)) more.disabled = true;
      row.append(more);
    }
    const runningBoxEl = (inst, run, x, now) => coverage().runningBoxEl(inst, run, x, now, { runningSteps, runState, shaBadge });
    const scan = isRunning(run) ? h('div', 'vfy-scanlive') : inst.verify.scanBarEl(row, '', left);
    scan.dataset.key = 'top';
    if (isRunning(run)) scan.append(left, row);
    if (pending) {
      b.dataset.key = `waiting:${x.repo}`;
      b.textContent = pending.state === 'sending' ? 'Starting…' : 'Waiting for status';
      scan.append(start.waiting(S.ctx, inst.ui.started, x.repo, () => {
        actionsOf(inst).clearFinishedStart(x.repo);
        redrawNow(inst);
      }, () => inst.progress.check()));
    } else {
      const details = () => {
        const rows = mm.activeModelRows(x), skeptic = mm.activeSkeptic(x);
        const models = rows.length ? rows : [x.testsSeat];
        const names = models.concat(skeptic?.enabled ? [skeptic] : []).map(r => r?.model ? mp().formatSpec(r) : 'Tests model');
        return `${inst.ui.areas.get(x.repo) || 'All areas'} · ${names.join(', ')}`;
      };
      start.confirm(S.ctx, inst.ui, b, scan, details, btn => actionsOf(inst).runOrStop(x.repo, isRunning(run) ? run.id : null, btn), isRunning(run));
    }
    if (data.open.length && inst.ui.tab === 'open') left.append(start.jump(S.ctx, '.sh-ssot-work'));
    if (!isRunning(run) && !left.childElementCount) left.parentElement.hidden = true;
    if (isRunning(run)) scan.append(runningBoxEl(inst, run, x, now));
    return scan;
  }

  function truncBannerEl(inst, cov) {
    const { S, h } = inst.deps;
    const msg = coverageNote(cov);
    if (!msg) return null;
    const box = h('div', 'sh-ssot-trunc');
    box.dataset.key = 'trunc';
    box.setAttribute('role', 'status');
    box.append(S.ctx.chip('Truncated coverage', 'warn'), h('span', 'sh-ssot-trunc-text', msg));
    return box;
  }


  function batchBarEl(inst, repo) {
    const { S, h } = inst.deps;
    const { identities, data } = inst.ui.cur;
    const sel = Array.from(inst.ui.checked, id => identities.get(id));
    if (!sel.length) return null;
    const bar = h('div', 'sh-bar sh-ssot-bar vfy-dock');
    bar.dataset.key = 'batch-bar';
    bar.setAttribute('role', 'region'); bar.setAttribute('aria-label', `Selected ${inst.cfg.name} findings`);
    const { groups, unfileable } = groupBatchByScan(inst, sel, data.run);
    const held = groups.reduce((n, g) => n + (g.mode === 'held' ? g.entries.length : 0), 0);
    const count = sel.length - unfileable.length;
    const label = count > held ? `File and queue ${count - held}` : count ? 'File held' : 'Nothing to file';
    const action = label + (held ? ` · ${held} held for review` : '');
    const ask = `Click again to confirm · ${action}`;
    const acts = actionsOf(inst);
    const btn = h('button', 'btn btn-primary', action);
    btn.type = 'button'; btn.dataset.act = `${inst.cfg.prefix}-file-batch`;
    btn.dataset.key = JSON.stringify([repo, action, sel.map(f => [f.pairId, f.scanId, f.version, f.cardN, f.forceHeld])]);
    btn.dataset.focus = acts.batchFocus(repo); btn.disabled = inst.ui.busy || !count;
    S.ctx.twice(btn, 'spend', ask, () => acts.fileBatch(repo, btn));
    const clear = h('button', 'btn btn-quiet', 'Clear');
    clear.type = 'button'; clear.dataset.act = `${inst.cfg.prefix}-clear`; clear.disabled = inst.ui.busy;
    clear.addEventListener('click', () => { acts.clearIdleBatch(repo); inst.ui.checked.clear(); redrawNow(inst); });
    bar.append(h('strong', 'sh-bar-n', `${sel.length} selected`));
    if (unfileable.length) bar.append(h('span', 'sh-hint', `${unfileable.length} skipped: no audit run or card number`));
    bar.append(btn, clear);
    return bar;
  }

  function pickBarEl(inst, shown, total) {
    const { h, cards } = inst.deps;
    if (!shown.length) return null;
    const ids = shown.map((f) => f.pairId), st = cards.visiblePageState(inst.ui.checked, ids);
    // The retained Invert listener reads this same Set on each click.
    const select = next => {
      inst.ui.checked.clear();
      next.forEach(id => inst.ui.checked.add(id));
      redrawNow(inst);
    };
    const lab = h('label', 'rules-check sh-pick'), all = h('input', 'sh-check');
    all.type = 'checkbox'; all.checked = st.checked; all.indeterminate = st.indeterminate; all.disabled = inst.ui.busy;
    all.dataset.act = `${inst.cfg.prefix}-pick-all`; all.dataset.focus = `${inst.cfg.prefix}-pick-all`;
    all.addEventListener('change', (ev) => {
      if (!inst.ui.cur || inst.ui.busy) return;
      select(cards.pickKeys(inst.ui.checked, ids, ids, ev.currentTarget.checked ? 'page-on' : 'page-off'));
    });
    lab.append(all, h('span', null, `Select all visible (${st.count})`));
    const specs = h('button', 'btn btn-quiet', ids.every(id => inst.ui.expanded.has(id)) ? 'Collapse all specs' : 'Expand all specs');
    specs.type = 'button';
    specs.addEventListener('click', () => {
      const collapse = ids.every(id => inst.ui.expanded.has(id));
      ids.forEach(id => collapse ? inst.ui.expanded.delete(id) : inst.ui.expanded.add(id));
      redrawNow(inst);
    });
    const bar = inst.verify.selToolbarEl(ids, inst.ui.checked, select, specs, lab);
    bar.classList.add('sh-ssot-pick-bar');
    bar.dataset.key = JSON.stringify(ids);
    const [, invert, clear] = bar.children;
    const matching = h('button', 'btn btn-quiet', `Select all matching (${total})`);
    matching.type = 'button';
    matching.dataset.act = `${inst.cfg.prefix}-pick-matching`;
    matching.disabled = inst.ui.busy;
    matching.addEventListener('click', () => inst.nav.selectMatching(inst.ui.repo));
    clear.after(matching);
    clear.dataset.act = `${inst.cfg.prefix}-pick-clear`;
    clear.dataset.focus = clear.dataset.act;
    if (inst.ui.busy) invert.disabled = clear.disabled = true;
    return bar;
  }

  function locText(inst, loc) {
    const { NOT_READ } = inst.deps;
    if (!isObj(loc) || !loc.path) return NOT_READ;
    const span = fin(loc.startLine) !== null ? `:${loc.startLine}${fin(loc.endLine) !== null && loc.endLine !== loc.startLine ? `-${loc.endLine}` : ''}` : '';
    return `${loc.path}${span}`;
  }

  function editorEl(inst, x, f, run) {
    const { h } = inst.deps;
    const info = cardFileInfo(f, run), d = draftOf(inst, x.repo, f, info), sec = h('div', 'sh-ssot-editor');
    sec.append(h('h5', 'sh-label', 'Review & edit card'));
    const lt = h('label', 'sh-sheet-field', 'Title'), ti = h('input', 'sh-search sh-ssot-title-in');
    ti.type = 'text'; ti.maxLength = titleMax(); ti.value = d.title; ti.dataset.act = `${inst.cfg.prefix}-edit-title`; ti.dataset.focus = `${inst.cfg.prefix}-title:${f.pairId}`;
    ti.addEventListener('input', () => { d.title = ti.value; });
    lt.append(ti);
    const lp = h('label', 'sh-sheet-field', 'Priority'), ps = h('select', 'sh-sort sh-ssot-prio');
    ps.dataset.act = `${inst.cfg.prefix}-edit-prio`; ps.dataset.focus = `${inst.cfg.prefix}-prio:${f.pairId}`;
    const { prio, auto } = filePrio(inst, f, d);
    const option = (value, label, on) => { const o = h('option', null, label); o.value = value; o.selected = on; ps.append(o); };
    if (inst.cfg.expires?.(f)) option('', `Automatic (${defaultPrio(inst, rankOf(inst, f))})`, auto);
    PRIOS.forEach((p) => option(p, p, !auto && prio === p));
    ps.addEventListener('change', () => { d.prio = ps.value; d.picked = ps.value !== ''; });
    lp.append(ps);
    const lb = h('label', 'sh-sheet-field', 'Body'), ta = h('textarea', 'sh-search sh-ssot-body-in');
    ta.rows = 6; ta.maxLength = bodyMax(); ta.value = d.body; ta.dataset.act = `${inst.cfg.prefix}-edit-body`; ta.dataset.focus = `${inst.cfg.prefix}-body:${f.pairId}`;
    ta.addEventListener('input', () => { d.body = ta.value; });
    lb.append(ta);
    if (info.bodyCut) {
      ti.readOnly = ta.readOnly = true;
      sec.append(h('p', 'sh-hint', 'The Board shows only part of the body. Filing uses the full original title and body.'));
    }
    sec.append(lt, lp, lb);
    if (!inst.cfg.cardActions) sec.append(fileActsEl(inst, x, f, info));
    if (f.forceHeld) sec.append(h('p', 'sh-hint', 'This change relaxes a guard. File it held for owner approval.'));
    if (!info.canFile) sec.append(h('p', 'sh-hint', noCardHint(inst)));
    return sec;
  }

  const noCardHint = (inst) => `Run a new ${inst.cfg.name} audit to attach a card number before filing.`;

  // In the card's editor, or in the card's own row of buttons (cfg.cardActions).
  function fileActsEl(inst, x, f, info) {
    const { S, h } = inst.deps;
    const acts = h('div', 'sh-acts'), held = h('button', 'btn', 'File held'), queue = h('button', 'btn btn-primary', 'File & queue');
    [['held', held, 'Click again to file held'], ['queue', queue, 'Click again to file and queue']].forEach(([mode, b, ask]) => {
      if (mode === 'queue' && inst.cfg.forceHeld) return;
      acts.append(b);
      b.type = 'button'; b.dataset.act = `${inst.cfg.prefix}-file-${mode}`; b.dataset.key = `file:${mode}:${f.pairId}`;
      b.dataset.focus = actionsOf(inst).fileFocus(x.repo, f.pairId, mode); b.disabled = inst.ui.busy || !info.canFile;
      if (!info.canFile) b.title = noCardHint(inst);
      S.ctx.twice(b, 'spend', ask, () => actionsOf(inst).fileOne(x.repo, f.pairId, mode, b));
    });
    if (f.forceHeld) queue.disabled = true;
    return acts;
  }

  function dismissEl(inst, x, f) {
    const { h } = inst.deps;
    const box = h('details', 'vfy-drawer'), bar = h('div', 'vfy-dismiss-bar'), k = draftKey(x.repo, f.pairId);
    const inp = h('input', 'sh-search sh-ssot-why-in');
    inp.type = 'text'; inp.maxLength = whyMax(); inp.value = inst.ui.reasons.get(k) || '';
    inp.placeholder = `Why this ${inst.cfg.finding} is intentional (one line)`;
    inp.dataset.act = `${inst.cfg.prefix}-dismiss-why`; inp.dataset.focus = `${inst.cfg.prefix}-why:${f.pairId}`;
    inp.setAttribute('aria-label', `Reason this ${inst.cfg.finding} is intentional`);
    inp.addEventListener('input', () => { inst.ui.reasons.set(k, inp.value); });
    const btn = h('button', 'btn btn-quiet', 'Dismiss as intentional');
    btn.type = 'button'; btn.dataset.act = `${inst.cfg.prefix}-dismiss`; btn.dataset.focus = actionsOf(inst).dismissFocus(x.repo, f.pairId); btn.disabled = inst.ui.busy;
    btn.addEventListener('click', (ev) => { if (btn.disabled || ev.currentTarget?.dataset?.afRetry) return; actionsOf(inst).dismissFinding(x.repo, f.pairId, btn); });
    const cancel = h('button', 'btn btn-quiet', 'Cancel');
    cancel.type = 'button';
    cancel.addEventListener('click', () => { box.open = false; });
    bar.append(inp, btn, cancel);
    box.append(h('summary', null, 'Dismiss'), bar);
    return box;
  }

  function cardEl(inst, x, f, run) {
    const { S, h, said, NOT_READ } = inst.deps;
    const id = f.pairId, severity = defaultPrio(inst, rankOf(inst, f));
    const det = h('li', `vfy-card sev-${severity} sh-ssot-row sh-ssot-detail`);
    det.dataset.key = JSON.stringify([x.repo, id, f.scanId, f.version]);
    det.dataset.pair = id;
    const top = h('div', 'sh-detail-top'), sha = f.scanSha || (run && run.commit) || '';
    if (inst.ui.cur) {
      const box = h('input', 'sh-check');
      box.type = 'checkbox'; box.checked = inst.ui.checked.has(f.pairId); box.disabled = inst.ui.busy;
      box.dataset.act = `${inst.cfg.prefix}-check`; box.dataset.focus = `${inst.cfg.prefix}-check:${f.pairId}`;
      box.setAttribute('aria-label', `Select: ${findingTitle(f)}`);
      box.addEventListener('change', () => { if (box.checked) inst.ui.checked.add(f.pairId); else inst.ui.checked.delete(f.pairId); redrawNow(inst); });
      top.append(box);
      if (box.checked) det.classList.add('selected');
    }
    top.append(S.ctx.chip(severity, severity === 'P1' ? 'bad' : severity === 'P2' ? 'warn' : 'quiet'));
    if (inst.cfg.topChips) top.append(...inst.cfg.topChips(inst, f));
    else {
      top.append(S.ctx.chip(f.condition || NOT_READ, condTone(inst, f.condition)));
      if (f.cwe) top.append(S.ctx.chip(f.cwe, 'quiet'));
      if (f.direct) top.append(S.ctx.chip('Direct · 0 LLM', 'info'));
      top.append(S.ctx.chip(f.kind || NOT_READ, 'quiet'));
      if (f.fix) top.append(S.ctx.chip(f.lintGuard ? `${f.fix} + LINT-GUARD` : f.fix, 'info'));
    }
    if (f.forceHeld) top.append(S.ctx.chip('Files held', 'warn'));
    const cBadge = inst.corrBadge?.(inst, f), corr = inst.corrOf?.(f);
    if (cBadge) top.append(cBadge);
    if (corr?.verdict === 'confirmed' || corr?.verdict === 'disputed') det.classList.add(`sh-corr-${corr.verdict}`);
    const title = said(h('h4', 'sh-detail-title'), findingTitle(f), x);
    if (inst.cfg.headEnd) {
      const lead = h('div', 'sh-detail-top sh-detail-lead');
      lead.append(...top.childNodes, title);
      top.append(lead, inst.cfg.headEnd(inst, f, x));
      det.append(top);
    } else {
      top.append(h('code', 'sh-key', f.pairId));
      det.append(top, title);
    }
    const cStrip = inst.corrStrip?.(inst, f, x);
    if (cStrip && !inst.cfg.stripLast) det.append(cStrip);
    const customCallouts = inst.cfg.calloutsEl?.(inst, f, x);
    if (customCallouts) det.append(customCallouts);
    else if (inst.cfg.callouts) {
      const impactLabel = inst.cfg.impactLabel || 'Impact:';
      if (f.trigger) det.append(said(h('p', 'why-block'), `Trigger: ${f.trigger}`, x));
      if (f.impact) det.append(said(h('p', 'why-block'), `${impactLabel} ${f.impact}`, x));
      if (f.hiddenEffect) det.append(said(h('p', 'why-block'), `Hidden effect: ${f.hiddenEffect}`, x));
      if (f.effect) det.append(said(h('p', 'why-block'), `Effect: ${f.effect}`, x));
      if (f.checked) det.append(said(h('p', 'why-block'), `Checked: ${f.checked}`, x));
      if (f.mismatch) det.append(said(h('p', 'why-block'), `Mismatch: ${f.mismatch}`, x));
    }
    if (cStrip && inst.cfg.stripLast) det.append(cStrip);
    det.append(inst.quotesEl(inst, f, x, sha), inst.nav.evidence(x, f));
    const slot = inst.ui.cur ? actionsOf(inst).rowFbState(det, x.repo, id, x.repoUrl) : null;
    if (slot) det.append(slot);
    if (!inst.ui.cur) return det;
    const toggle = h('button', 'btn btn-quiet', inst.cfg.editLabel || 'Preview card spec');
    toggle.type = 'button';
    toggle.dataset.act = `${inst.cfg.prefix}-open`;
    toggle.dataset.focus = `${inst.cfg.prefix}-open:${id}`;
    toggle.setAttribute('aria-expanded', String(inst.ui.expanded.has(id)));
    toggle.addEventListener('click', () => {
      if (!inst.ui.expanded.delete(id)) inst.ui.expanded.add(id);
      redrawNow(inst);
    });
    const editor = inst.ui.expanded.has(id) ? [editorEl(inst, x, f, run)] : [];
    if (inst.cfg.cardActions) {
      const row = h('div', 'sh-card-acts');
      row.dataset.key = 'acts';
      row.append(toggle, dismissEl(inst, x, f), fileActsEl(inst, x, f, cardFileInfo(f, run)));
      det.append(...editor, row);
    } else det.append(toggle, ...editor, dismissEl(inst, x, f));
    return det;
  }

  function firstAuditEl(inst, data) {
    const { S } = inst.deps, uCount = arr(data.unjudged).length;
    const text = uCount > 0
      ? `Review incomplete: ${uCount} unjudged. No open ${inst.cfg.subject} findings confirmed yet.`
      : data.run
        ? `No open ${inst.cfg.subject} findings.${data.run.modelSkipped === true ? ' No actionable candidates remained (0 model calls).' : ''}`
        : `Run your first ${inst.cfg.title} audit.`;
    const box = S.ctx.h('p', 'sh-none state-empty', text);
    if (!data.run && !uCount) box.title = inst.cfg.first;
    box.dataset.key = 'empty';
    return box;
  }

  function workEl(inst, x, data, { shown, more, pending, total }) {
    const { h } = inst.deps;
    const work = h('div', 'sh-ssot-work'), ul = h('ul', 'sh-rows sh-ssot-rows');
    work.dataset.key = 'work';
    work.append(inst.nav.filters(data), ...more);
    if (pending) return work;
    const pick = pickBarEl(inst, shown, total);
    if (pick) work.append(pick);
    if (shown.length) shown.forEach((f) => ul.append(cardEl(inst, x, f, data.run)));
    else ul.append(h('li', 'sh-none', 'No open findings match these filters.'));
    work.append(ul);
    const bar = batchBarEl(inst, x.repo);
    if (bar) {
      work.classList.add('tests-has-selbar');
      work.append(bar);
    }
    return work;
  }

  function renderAllProjects(inst, sec, m) {
    const { S, h, patch } = inst.deps;
    inst.ui.cur = null;
    inst.ui.retry = null;
    inst.ui.auditConfirm?.reset();
    const projects = m.lists.map((x) => {
      const raw = x[inst.cfg.key];
      const source = window.DASH_APP.auditStart?.resolveSource?.(x.repo, inst.cfg.key, raw) || raw;
      return { x, data: normalizeSsot(source) };
    });
    inst.nav.begin(m.lists);
    const separate = projects.some(p => p.data.findingsRev);
    if (separate) projects.forEach(p => { p.view = inst.nav.results(p.x, p.data); });
    const { tiles, tabs, combined } = inst.nav.controls(projects.map(p => p.data));
    const row = h('div', 'vfy-scan-row');
    row.append(h('span', 'sh-hint', 'Area path (optional)'), makeAreaInput(inst, null, null), makeRunButton(inst, null, null));
    const scan = inst.verify.scanBarEl(row, h('span', '', m.lists.length
      ? 'Showing all projects (read-only). Pick one project in Show to run an audit, file cards, or dismiss findings.'
      : 'No project loaded. Pick a project in Show.'), '');
    scan.dataset.key = 'top-all';
    const out = [tiles, scan, tabs], key = inst.ui.tab;
    if (key === 'open') out.push(inst.nav.filters(combined));
    const rows = separate ? [] : projects.flatMap(({ x, data }) => (key === 'open'
      ? filterOpen(inst, data.open, inst.ui.cond, inst.ui.query, inst.ui.showDisputed) : data[key]).map(f => ({ x, f })));
    const { shown, more } = separate ? { more: [] } : inst.nav.page(rows);
    out.push(...more);
    const totalUnjudged = projects.reduce((sum, p) => sum + arr(p.data.unjudged).length, 0);
    projects.forEach(({ x, data, view }) => {
      const grp = h('section', 'sh-ssot-group'), head = h('div', 'sh-section-head');
      grp.dataset.repo = x.repo; grp.dataset.key = `grp:${x.repo}`;
      head.append(S.ctx.tag(x.repo), S.ctx.chip(`${auditLabel(data, 'open')} open`, data.open.length ? 'info' : 'quiet'));
      const st = runState(inst, data.run, data.coverage);
      if (st) head.append(S.ctx.chip(st[0], st[1]));
      const badge = shaBadge(inst, data.run && data.run.commit, x.repoUrl);
      if (badge) head.append(badge);
      if (data.coverage && data.coverage.truncated) head.append(S.ctx.chip('Truncated coverage', 'warn'));
      const uLen = arr(data.unjudged).length;
      if (uLen > 0) head.append(S.ctx.chip(`${uLen} unjudged`, 'warn'));
      if (uLen > 0 && data.watermarkHeld) head.append(S.ctx.chip('Watermark held', 'warn'));
      grp.append(head);
      if (data.run || data.coverage) grp.append(coverage().summary(S, data.run, data.coverage, x, skippedLabel, {
        unjudged: coverage().active(data.run) ? [] : data.unjudged,
      }));
      const trunc = truncBannerEl(inst, data.coverage);
      if (trunc) grp.append(trunc);
      if (view) grp.append(...view.more);
      const items = view ? view.shown.map(f => ({ f })) : shown.filter(item => item.x === x);
      if (view && !items.length && !view.pending) grp.append(h('p', 'sh-none', 'No matching findings.'));
      if (items.length && key === 'filed') grp.append(inst.rows.filedTable(x, items.map(item => item.f), true));
      else if (items.length) {
        const ul = h('ul', 'sh-rows sh-ssot-rows');
        for (const { f } of items) {
          const li = key === 'open' ? cardEl(inst, x, f, data.run) : inst.rows.dismissedRowEl(x, f);
          li.prepend(S.ctx.tag(x.repo));
          ul.append(li);
        }
        grp.append(ul);
      }
      if (data.dismissed.length || data.filed.length) grp.append(h('p', 'sh-hint', `${auditLabel(data, 'dismissed')} dismissed · ${auditLabel(data, 'filed')} in Filed & Landed`));
      out.push(grp);
    });
    if (!separate && !rows.length) {
      out.push(h('p', 'sh-none', key === 'open' && totalUnjudged > 0
        ? `Review incomplete: ${totalUnjudged} unjudged. No open ${inst.cfg.subject} findings confirmed yet.`
        : `No ${key} findings.`));
    }
    patch(sec, out);
  }

  function renderSingle(inst, sec, x, m) {
    const { h, patch } = inst.deps;
    const acts = actionsOf(inst);
    const raw = x[inst.cfg.key];
    const hadPending = inst.ui.started.has(x.repo);
    const run = inst.progress.observe(x.repo, inst.ui.started.get(x.repo), raw?.run);
    const curRun = inst.ui.cur?.repo === x.repo ? inst.ui.cur.data.run : null;
    const switchingActive = Boolean(run && curRun && run.id !== curRun.id &&
      coverage().active(run) && !coverage().active(curRun));
    if (curRun && !switchingActive && (coverage().stale(curRun, run) ||
      (!hadPending && !inst.ui.cur?.pending && !coverage().active(curRun) && coverage().stale(curRun, raw?.run)))) return;
    const source = window.DASH_APP.auditStart?.resolveSource?.(x.repo, inst.cfg.key, raw, run) || raw;
    const data = applyLocal(normalizeSsot(source), localFor(inst, x.repo));

    if (inst.ui.repo !== x.repo) {
      inst.ui.auditConfirm?.reset();
      inst.ui.repo = x.repo;
      resetFilters(inst);
      inst.ui.tab = 'open';
      inst.ui.expanded.clear();
      inst.ui.checked.clear();
      inst.ui.batchTarget = null;
    }
    if (shouldClearStartNote(inst.ui.started.get(x.repo), data.run)) {
      inst.ui.started.delete(x.repo);
      acts.clearFinishedStart(x.repo);
    }
    const pending = inst.ui.started.has(x.repo);
    inst.nav.begin(m.lists);
    const view = inst.nav.results(x, data);
    const open = inst.ui.tab === 'open' ? view.shown : [];
    // Keep off-page identities only for a deliberate cross-page selection.
    const previous = inst.ui.cur?.identities;
    const candidates = inst.ui.across && inst.ui.checked.size && inst.ui.tab === 'open' ? view.matches : open;
    const identities = view.pending ? previous : new Map(candidates.map(f => [f.pairId, f]));
    inst.ui.cur = { repo: x.repo, data: { ...data, open }, identities, pending: view.pending };
    if (!view.pending) {
      let skipped = 0;
      for (const id of inst.ui.checked) {
        const before = previous?.get(id), now = identities.get(id);
        if (!before || !now || before.scanId !== now.scanId || before.version !== now.version ||
            (!now.version && JSON.stringify(before) !== JSON.stringify(now))) {
          inst.ui.checked.delete(id);
          inst.ui.drafts.delete(draftKey(x.repo, id));
          skipped++;
        }
      }
      if (skipped) inst.ui.selectionNote = `${skipped} skipped. The findings changed or left this list.`;
      if (!inst.ui.checked.size) inst.ui.across = false;
      acts.clearIdleBatchIfChanged(x.repo, Array.from(inst.ui.checked));
    }
    const { tiles, tabs } = inst.nav.controls([data]);
    const out = [topBarEl(inst, x, data, m.now)];
    const prior = pending || isRunning(data.run) || data.run?.awaitingResults;
    if (!pending && (data.run || data.coverage)) {
      const summary = coverage().summary(inst.deps.S, data.run, data.coverage, x, skippedLabel, {
        unjudged: prior ? [] : data.unjudged,
        hasProgress: isRunning(data.run),
        unavailable: Boolean(isRunning(data.run) && inst.progress?.error?.()),
      });
      out.push(summary);
    }
    if (prior && (data.open.length || data.filed.length || data.dismissed.length || data.unjudged?.length)) {
      out.push(h('p', 'sh-hint', 'Previous audit results'));
    }
    out.push(tiles);
    const drawer = modelsOf(inst).modelsDrawerEl(x);
    if (drawer) out.push(drawer);
    const unjudgedBannerEl = window.DASH_APP.use('heals-unjudged', { arr, str, fin, mp, modelsOf, draftKey, redrawNow, coverage, actionsOf });
    const unjudged = unjudgedBannerEl(inst, x, data, { showProgress: pending || prior || !coverage().showsPairs(data.run, data.coverage) });
    if (unjudged) out.push(unjudged);
    const trunc = !pending && truncBannerEl(inst, data.coverage);
    if (trunc) out.push(trunc);
    const banner = inst.cfg.bannerEl?.(inst, data, x);
    if (banner) out.push(banner);
    const repoBadge = inst.cfg.repoBadgeEl?.(inst, data, x);
    if (repoBadge) {
      const tabsRow = h('div', 'sh-audit-tabs-row');
      tabsRow.append(tabs, repoBadge);
      out.push(tabsRow);
    } else {
      out.push(tabs);
    }
    const key = inst.ui.tab;
    if (inst.ui.selectionNote) out.push(inst.deps.said(h('p', 'sh-hint'), inst.ui.selectionNote, x));
    const { shown, more } = view;
    if (view.pending && key !== 'open') {
      out.push(...more);
    } else if (key !== 'open') {
      const list = key === 'filed' ? inst.rows.filedTable(x, shown) : h('ul', 'sh-dropped sh-ssot-fold-list');
      list.dataset.key = key;
      list.dataset.fold = key;
      if (key === 'dismissed') {
        shown.forEach(f => list.append(inst.rows.dismissedRowEl(x, f)));
        if (!shown.length) list.append(h('li', 'sh-none', 'No dismissed findings.'));
      }
      out.push(...more, list);
    } else if (data.open.length || view.result || view.pending) out.push(workEl(inst, x, data, view));
    else {
      out.push(inst.nav.filters(data));
      if (!prior) out.push(firstAuditEl(inst, data));
    }
    const activeRunBtn = document.activeElement?.closest?.('.sh-ssot-run-btn');
    const hadRunFocus = Boolean(activeRunBtn && sec.contains(activeRunBtn));
    patch(sec, out);
    window.ACT_FEEDBACK?.sync?.(sec);
    if (hadRunFocus) {
      const nextRunBtn = sec.querySelector('.sh-ssot-run-btn');
      if (nextRunBtn && !nextRunBtn.disabled && document.activeElement !== nextRunBtn) {
        inst.deps.S.ctx.focusQuiet(nextRunBtn);
      }
    }
  }

  function draw(inst, m, active) {
    const { S, h } = inst.deps;
    if (!active) return;
    inst.progress ||= window.DASH_APP.auditStart.watch(inst.cfg.prefix, () => redrawNow(inst), inst.cfg.key, S.ctx);
    const pane = S.parts.panes[inst.cfg.key];
    let sec = pane.querySelector(':scope > .sh-ssot');
    if (!sec) {
      sec = h('section', 'sh-ssot');
      sec.dataset.part = inst.cfg.key;
      pane.replaceChildren(sec);
    }
    inst.verify = window.DASH_APP.use('verify-ui', S.ctx);
    if (!inst.nav) inst.nav = window.DASH_APP.use('heals-audit-tabs', { inst, redrawNow, resetFilters, auditLabel, countLabel, filedStates: FILED_STATES });
    if (!inst.rows) inst.rows = window.DASH_APP.use('heals-audit-rows', { inst, findingTitle, condTone, filedTone, actionsOf });
    if (m.all || m.lists.length !== 1) {
      inst.progress.detach();
      renderAllProjects(inst, sec, m);
    }
    else renderSingle(inst, sec, m.lists[0], m);
    inst.nav.focusPage(sec);
  }

  window.DASH_APP.part('heals-codeaudit', ({ cfg, deps }) => {
    const { diffQuotes, quotesEl, corroborationOf, isDisputed, corroborationBadgeEl, corroborationStripEl } = window.DASH_APP.use('heals-quotes');
    const ui = {
      repo: null, cond: 'all', query: '', showDisputed: false, signals: new Set(), tab: 'open', checked: new Set(), busy: false, started: new Map(), batchTarget: null,
      areas: new Map(), drafts: new Map(), reasons: new Map(), expanded: new Set(), local: new Map(), cur: null,
      modelsOpen: new Set(), modelDrafts: new Map(), skepticDrafts: new Map(), modelNotes: new Map(), savedOverrides: new Map(), retry: null,
    };
    const chips = cfg.conditions.map((c, order) => ({ ...c, key: c.label, order }));
    const inst = {
      cfg, ui, deps, quotesEl, corrOf: corroborationOf, isDisputed, corrBadge: corroborationBadgeEl, corrStrip: corroborationStripEl, locText, countOf,
      filter: (...args) => filterOpen(inst, ...args),
      leftKey: cfg.leftKey || 'canonical', rightKey: cfg.rightKey || 'copy',
      conditions: new Map(chips.map((c) => [c.key, c])),
      chips: [{ key: 'all', label: 'All', chip: 'all' }, ...chips],
      START_NOTE: `${cfg.name} audit started.`,
      STOP_NOTE: `${cfg.name} audit stop requested.`,
    };
    return {
      draw: draw.bind(null, inst),
      get progress() { return inst.progress; },
      suspend: () => {
        inst.progress?.suspend();
        inst.nav?.suspend();
      },
      START_NOTE: inst.START_NOTE, STOP_NOTE: inst.STOP_NOTE,
      normalizeSsot, isRunning, defaultPrio: defaultPrio.bind(null, inst), condTone: condTone.bind(null, inst), filedTone, filedStates: FILED_STATES,
      sortOpen: sortOpen.bind(null, inst), filterOpen: filterOpen.bind(null, inst), diffQuotes, validateCardEdit, validateDismissReason: validateDismissReason.bind(null, inst), validateArea: validateArea.bind(null, inst), cardFileInfo,
      buildFileArgs: buildFileArgs.bind(null, inst), groupBatchByScan: groupBatchByScan.bind(null, inst), parseFileResult, formatRunNote: formatRunNote.bind(null, inst), shouldClearStartNote, skippedLabel,
      runningSteps: runningSteps.bind(null, inst), coverageNote, applyLocal, auditLabel,
    };
  });
})();
