// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's SSOT Drift subribbon pane (parts/heals-page.js asks for it by name, DASH_APP.use):
// renders bounded SSOT drift audit controls, honest truncated-coverage banner, condition filter pills, batch filing,
// master-detail split with verified side-by-side Canonical vs Copy code quotes and diff highlights, inline editable
// consolidation card panel (Title, Priority, Body, File held / File & queue with partial-failure handling),
// Dismiss as intentional + collapsible Dismissed fold with Restore, collapsible Filed and landed fold with
// verification badges (Verified, Still present, Could not verify), Running audit progress with preserved previous
// results, First audit state (usable at 0 self-heals), and All projects read-only grouped view.
(() => {
  'use strict';
  const DIFF_CAP = 200;
  // Canonical filing limits live on panels/tests.js (DASH_APP.filingLimits, also read by dashboard_server_control.py).
  const limits = () => window.DASH_APP.filingLimits;
  const titleMax = () => limits().title;
  const bodyMax = () => limits().body;
  const whyMax = () => limits().said;
  const RUN_ID = /^[0-9a-f]{12}$/;
  const PAIR_ID = /^(?:duplicate-helper|diverged-contract|wrapper-bypass):[0-9a-f]{16}$/;
  const AREA_PATH = /^[A-Za-z0-9_./-]{1,200}$/;
  const START_NOTE = 'SSOT audit started.';
  const STOP_NOTE = 'SSOT audit stop requested.';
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
  const COND_ORDER = { Diverged: 0, Bypass: 1, 'Exact copy': 2 };
  const COND_TONE = { Diverged: 'bad', Bypass: 'warn', 'Exact copy': 'quiet' };
  const COND_PRIO = { Diverged: 'P1', Bypass: 'P2', 'Exact copy': 'P3' };
  const FILED_TONE = { Verified: 'ok', 'Still present': 'bad', 'Could not verify': 'warn', Landed: 'info', Filed: 'quiet' };
  const PRIOS = ['P0', 'P1', 'P2', 'P3'];
  const CONDITIONS = [['all', 'All'], ['Diverged', 'Diverged'], ['Bypass', 'Bypass'], ['Exact copy', 'Exact copy']];
  const TRUNC_WHY = {
    max_groups: 'candidate group limit reached',
    max_bytes: 'dossier byte limit reached',
    max_groups_and_max_bytes: 'candidate group and dossier byte limits reached',
    max_batches: 'wave limit reached',
    max_batches_and_max_bytes: 'wave and dossier byte limits reached',
  };
  const NO_ANSWER = 'the build machine did not answer. Make sure that it is on. Then try again';

  // ---- pure data helpers (exported for dashboard-logic.heals-ssot.test.mjs) ----
  const isObj = (v) => Boolean(v && typeof v === 'object' && !Array.isArray(v));
  const arr = (v) => (Array.isArray(v) ? v : []);
  const fin = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
  const str = (v) => (typeof v === 'string' ? v : '');

  function normalizeSsot(raw) {
    if (!isObj(raw)) return { present: false, run: null, coverage: null, open: [], dismissed: [], filed: [] };
    const run = isObj(raw.run) && typeof raw.run.state === 'string' ? raw.run : null;
    const cov = isObj(raw.coverage) ? raw.coverage : null;
    const rows = (k) => arr(raw[k]).filter((x) => isObj(x) && typeof x.pairId === 'string');
    return { present: true, run, coverage: cov, open: rows('open'), dismissed: rows('dismissed'), filed: rows('filed') };
  }

  const isRunning = (run) => Boolean(run && (run.state === 'running' || run.state === 'queued'));
  const defaultPrio = (cond) => COND_PRIO[cond] || 'P2';
  const condTone = (cond) => COND_TONE[cond] || 'quiet';
  const filedTone = (st) => FILED_TONE[st] || 'quiet';

  function sortOpen(items) {
    return arr(items).filter((x) => isObj(x) && typeof x.pairId === 'string').slice().sort((a, b) => {
      const ca = Object.hasOwn(COND_ORDER, a.condition) ? COND_ORDER[a.condition] : 9;
      const cb = Object.hasOwn(COND_ORDER, b.condition) ? COND_ORDER[b.condition] : 9;
      return ca - cb || str(a.pairId).localeCompare(str(b.pairId));
    });
  }

  function filterOpen(items, cond = 'all') {
    const sorted = sortOpen(items);
    return !cond || cond === 'all' ? sorted : sorted.filter((x) => x.condition === cond);
  }

  function lcsKeep(a, b) {
    const m = a.length, n = b.length;
    if (m > DIFF_CAP || n > DIFF_CAP) {
      const ka = new Set(), kb = new Set(), lim = Math.min(m, n);
      for (let i = 0; i < lim; i += 1) if (a[i] === b[i]) { ka.add(i); kb.add(i); }
      return [ka, kb];
    }
    const dp = Array.from({ length: m + 1 }, () => new Uint16Array(n + 1));
    for (let i = m - 1; i >= 0; i -= 1) {
      for (let j = n - 1; j >= 0; j -= 1) {
        dp[i][j] = a[i] === b[j] ? dp[i + 1][j + 1] + 1 : Math.max(dp[i + 1][j], dp[i][j + 1]);
      }
    }
    const ka = new Set(), kb = new Set();
    let i = 0, j = 0;
    while (i < m && j < n) {
      if (a[i] === b[j]) { ka.add(i); kb.add(j); i += 1; j += 1; }
      else if (dp[i + 1][j] >= dp[i][j + 1]) i += 1;
      else j += 1;
    }
    return [ka, kb];
  }

  function diffQuotes(canonText, copyText, cStart = 1, kStart = 1) {
    const a = typeof canonText === 'string' && canonText !== '' ? canonText.split('\n') : [];
    const b = typeof copyText === 'string' && copyText !== '' ? copyText.split('\n') : [];
    const cs = Number.isInteger(cStart) && cStart > 0 ? cStart : 1;
    const ks = Number.isInteger(kStart) && kStart > 0 ? kStart : 1;
    const [ka, kb] = lcsKeep(a, b);
    return {
      canonical: a.map((text, i) => ({ line: cs + i, text, diff: !ka.has(i) })),
      copy: b.map((text, i) => ({ line: ks + i, text, diff: !kb.has(i) })),
    };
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

  function validateDismissReason(why) {
    const wMax = whyMax();
    const w = str(why).trim();
    if (!w) return { ok: false, error: 'Give a one-line reason why this duplicate is intentional.' };
    if (/[\r\n]/.test(w)) return { ok: false, error: 'Dismiss reason must be one line.' };
    if (w.length > wMax) return { ok: false, error: `Dismiss reason exceeds ${wMax} characters.` };
    if (CTRL_LINE.test(w)) return { ok: false, error: 'Dismiss reason contains an unsupported control character.' };
    return { ok: true, why: w };
  }

  const posInt = (v) => (Number.isInteger(v) && v > 0 ? v : null);
  function cardFileInfo(item, run) {
    const f = isObj(item) ? item : {};
    const cards = isObj(run) && Array.isArray(run.cards) ? run.cards : [];
    const hit = cards.find((c) => isObj(c) && c.pairId === f.pairId) || null;
    const runId = hit && isObj(run) && RUN_ID.test(str(run.id)) ? run.id : null;
    const scanId = RUN_ID.test(str(f.scanId)) ? f.scanId : runId;
    const cardN = posInt(f.cardN) ?? posInt(hit && hit.n);
    const fCard = isObj(f.card) ? f.card : null;
    const origTitle = str(fCard && fCard.title) || str(hit && hit.title) || str(f.summary).slice(0, titleMax());
    const origBody = str(fCard && fCard.body) || str(hit && hit.body);
    return { scanId, cardN, origTitle, origBody, canFile: Boolean(scanId && cardN !== null) };
  }

  function buildFileArgs(scanId, entries, opts = {}) {
    if (!RUN_ID.test(str(scanId))) return { ok: false, error: 'Missing audit run ID for filing.' };
    const xs = arr(entries).filter((e) => isObj(e) && Number.isInteger(e.cardN) && e.cardN > 0);
    if (!xs.length) return { ok: false, error: 'No fileable cards selected.' };
    const args = [scanId, '--cards', xs.map((e) => String(e.cardN)).join(',')];
    if (opts.batch && xs.length >= 2) args.push('--batch');
    if (PRIOS.includes(opts.prio)) args.push('--prio', opts.prio);
    if (opts.mode === 'held') args.push('--held');
    else if (opts.mode === 'queue') args.push('--queue');
    for (const e of xs) {
      const t = str(e.title), b = str(e.body).replace(/\r\n/g, '\n');
      if (t === str(e.origTitle) && b === str(e.origBody).replace(/\r\n/g, '\n')) continue;
      const v = validateCardEdit(t, b);
      if (!v.ok) return { ok: false, error: `Card ${e.cardN}: ${v.error}` };
      args.push('--edit', String(e.cardN), v.title, v.body);
    }
    return { ok: true, args };
  }

  function groupBatchByScan(items, run, getDraft) {
    const by = new Map(), unfileable = [];
    for (const item of sortOpen(items)) {
      const info = cardFileInfo(item, run);
      if (!info.canFile) { unfileable.push(item); continue; }
      const d = typeof getDraft === 'function' ? getDraft(item, info) : null;
      const prio = d && PRIOS.includes(d.prio) ? d.prio : defaultPrio(item.condition);
      const entry = { item, ...info, title: d ? d.title : info.origTitle, body: d ? d.body : info.origBody, prio };
      const gk = `${info.scanId}|${prio}`;
      let g = by.get(gk);
      if (!g) { g = { scanId: info.scanId, prio, entries: [] }; by.set(gk, g); }
      g.entries.push(entry);
    }
    return { groups: Array.from(by.values()), unfileable };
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
    if ((ok || queueWarn) && filedSet.size === 0) arr(cardNs).forEach((n) => filedSet.add(n));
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

  function formatRunNote(text, stop) {
    const t = str(text).trim();
    if (!t || RUN_ID.test(t)) return stop ? STOP_NOTE : START_NOTE;
    return t;
  }

  function shouldClearStartNote(started, run) {
    if (!isObj(started) || !isObj(run)) return false;
    if (started.runId) return run.id === started.runId || isRunning(run);
    return isRunning(run) || (typeof run.id === 'string' && run.id !== '' && run.id !== started.prevId);
  }

  function validateArea(raw) {
    const a = str(raw).trim();
    if (!a) return { ok: true, area: '' };
    if (a.length > 200) return { ok: false, error: 'Area path exceeds 200 characters.' };
    if (a[0] === '/' || a[0] === '-') return { ok: false, error: 'Area path cannot start with / or -.' };
    if (a.includes('..') || a.includes('//') || a.split('/').includes('.')) {
      return { ok: false, error: 'Area path cannot contain .., //, or a . segment.' };
    }
    if (!AREA_PATH.test(a)) return { ok: false, error: 'Area path may only use letters, digits, _, ., /, and -.' };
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

  function waveProgress(run, hasCov) {
    if (!hasCov) return null;
    const batch = posInt(run.batch);
    const batches = posInt(run.batches);
    if (batch === null || batches === null || batches <= 1) return null;
    const cur = Math.min(batch, batches);
    return {
      pct: Math.round((0.3 + 0.55 * (cur / batches)) * 100) / 100,
      desc: `Reviewing wave ${cur} of ${batches}…`,
    };
  }

  function runningSteps(run) {
    const queued = !run || run.state === 'queued';
    const cov = !queued && isObj(run.coverage) ? run.coverage : null;
    const hasCov = Boolean(cov && fin(cov.scannedFiles) !== null);
    const wave = waveProgress(run, hasCov);
    const pct = queued ? 0.1 : !hasCov ? 0.3 : (wave ? wave.pct : 0.6);
    return {
      pct,
      steps: [
        { key: 'scan', title: '1. Pre-scan repository', status: queued ? 'Queued' : hasCov ? 'Done' : 'Running',
          tone: hasCov ? 'ok' : queued ? 'quiet' : 'info',
          desc: hasCov ? `Scanned ${cov.scannedFiles} files (${cov.includedGroups || 0} candidate groups).` : 'Deterministically scans tracked source files at the pinned commit.' },
        { key: 'judge', title: '2. Judge candidates', status: hasCov ? 'Running' : 'Waiting',
          tone: hasCov ? 'info' : 'quiet',
          desc: wave ? wave.desc : 'Read-only model reviews candidate groups and drafts consolidation cards.' },
        { key: 'gates', title: '3. Verify proof gates', status: 'Waiting', tone: 'quiet',
          desc: 'Checks pinned-SHA quotes byte-for-byte, non-overlap, and Done-when form.' },
      ],
    };
  }

  function coverageNote(cov) {
    if (!isObj(cov) || cov.truncated !== true) return null;
    const inc = fin(cov.includedGroups) ?? 0, tot = fin(cov.candidateGroupsTotal) ?? inc;
    const files = fin(cov.scannedFiles) ?? 0;
    const why = TRUNC_WHY[cov.truncationReason] || str(cov.truncationReason) || 'limit reached';
    const sk = isObj(cov.skipped)
      ? Object.entries(cov.skipped).filter(([, n]) => (fin(n) ?? 0) > 0).map(([k, n]) => skippedLabel(k, n)).join(', ')
      : '';
    return `Judged ${inc} of ${tot} ${tot === 1 ? 'candidate group' : 'candidate groups'} across ${files} ${files === 1 ? 'scanned file' : 'scanned files'} (${why}). Groups beyond the limit were not reviewed yet.${sk ? ` Skipped: ${sk}.` : ''}`;
  }

  function applyLocal(ssot, local) {
    const openIds = new Set(ssot.open.map((x) => x.pairId));
    const disIds = new Set(ssot.dismissed.map((x) => x.pairId));
    const filedIds = new Set(ssot.filed.map((x) => x.pairId));
    local.dismissed.forEach((_, id) => { if (disIds.has(id)) local.dismissed.delete(id); });
    local.restored.forEach((id) => { if (openIds.has(id)) local.restored.delete(id); });
    local.filed.forEach((_, id) => { if (filedIds.has(id)) local.filed.delete(id); });
    const open = [], dismissed = [], filed = ssot.filed.slice();
    for (const f of ssot.open) {
      if (local.dismissed.has(f.pairId)) {
        const d = local.dismissed.get(f.pairId);
        dismissed.push({ ...f, status: 'Dismissed', dismissReason: d.why, dismissedAt: d.at });
      } else if (local.filed.has(f.pairId)) {
        filed.unshift({ ...f, status: 'Filed', filedIssue: local.filed.get(f.pairId).ref });
      } else open.push(f);
    }
    for (const f of ssot.dismissed) {
      if (local.restored.has(f.pairId)) open.push({ ...f, status: 'Open', dismissReason: null, dismissedAt: null });
      else dismissed.push(f);
    }
    return { ...ssot, open, dismissed, filed };
  }

  const logic = {
    START_NOTE, STOP_NOTE,
    normalizeSsot, isRunning, defaultPrio, condTone, filedTone,
    sortOpen, filterOpen, diffQuotes, validateCardEdit, validateDismissReason, validateArea, cardFileInfo,
    buildFileArgs, groupBatchByScan, parseFileResult, formatRunNote, shouldClearStartNote, skippedLabel,
    runningSteps, coverageNote, applyLocal,
  };

  // ---- UI state and rendering ----
  let S, h, patch, cards, said, plural, audit, chk, NOT_READ;
  const UI = {
    repo: null, cond: 'all', sel: null, checked: new Set(), busy: false, note: '', started: null,
    areas: new Map(), drafts: new Map(), reasons: new Map(), folds: new Map(), local: new Map(), cur: null,
  };

  function localFor(repo) {
    if (!UI.local.has(repo)) UI.local.set(repo, { dismissed: new Map(), restored: new Set(), filed: new Map() });
    return UI.local.get(repo);
  }
  const foldKey = (repo, name) => `${repo}|${name}`;
  const draftKey = (repo, pairId) => `${repo}|${pairId}`;
  function draftOf(repo, item, info) {
    const k = draftKey(repo, item.pairId);
    if (!UI.drafts.has(k)) UI.drafts.set(k, { title: info.origTitle, body: info.origBody, prio: defaultPrio(item.condition) });
    return UI.drafts.get(k);
  }
  function noteTo(el, text) {
    if (el.dataset.said !== text) { el.dataset.said = text; el.replaceChildren(); if (text) said(el, text, {}, true); }
  }
  const redrawNow = () => { if (S.m && S.parts && !S.parts.panes.ssot.hidden) draw(S.m, true); };

  function postControl(action, args, repo) {
    return S.ctx.post('control', { action, args, repo })
      .then((res) => res.text().then((t) => {
        const raw = String(t).trim();
        return { ok: res.ok, status: res.status, raw, text: raw || `the build machine answered ${res.status}` };
      }), () => ({ ok: false, status: 0, raw: '', text: NO_ANSWER }));
  }

  function parseRef(raw) {
    const s = str(raw).trim();
    const issueUrl = /\/issues\/([0-9]+)$/.exec(s);
    if (issueUrl) return Number(issueUrl[1]);
    const hash = /^#([0-9]+)$/.exec(s);
    if (hash) return Number(hash[1]);
    const card = /card ([A-Za-z0-9._-]+) queued/.exec(s);
    return card ? card[1] : (s || null);
  }

  function markFiled(repo, pairId, ref) {
    localFor(repo).filed.set(pairId, { ref: parseRef(ref), at: new Date(S.ctx.now()).toISOString() });
    UI.checked.delete(pairId);
    UI.drafts.delete(draftKey(repo, pairId));
  }

  const setNote = (repo, msg) => { if (UI.repo === repo) { UI.note = msg; UI.started = null; } };

  // ---- mutations ----
  function runOrStop(repo, runId) {
    const stop = Boolean(runId && RUN_ID.test(runId));
    let args = stop ? [runId] : [];
    if (!stop) {
      const area = validateArea(UI.areas.get(repo) || '');
      if (!area.ok) { setNote(repo, `Not started: ${area.error}`); redrawNow(); return; }
      if (area.area) args = ['--area', area.area];
    }
    const prevId = UI.cur && UI.cur.repo === repo && UI.cur.ssot.run ? UI.cur.ssot.run.id : null;
    UI.busy = true;
    setNote(repo, stop ? 'Stopping audit…' : 'Starting SSOT audit…');
    redrawNow();
    postControl(stop ? 'ssot-audit-stop' : 'ssot-audit', args, repo).then((res) => {
      if (res.ok) {
        const msg = formatRunNote(res.raw, stop);
        setNote(repo, msg);
        if (!stop && msg === START_NOTE && UI.repo === repo) {
          UI.started = { repo, runId: RUN_ID.test(res.raw) ? res.raw : null, prevId };
        }
      } else {
        setNote(repo, `${stop ? 'Not stopped' : 'Not started'}: ${S.ctx.refusal(res.text)}`);
      }
      UI.busy = false;
      S.ctx.redraw();
    });
  }

  function fileOne(repo, pairId, mode) {
    const cur = UI.cur && UI.cur.repo === repo ? UI.cur : null;
    const item = cur && cur.ssot.open.find((x) => x.pairId === pairId);
    if (!item) return;
    const info = cardFileInfo(item, cur.ssot.run);
    if (!info.canFile) { setNote(repo, 'Not filed: this finding has no audit run card number.'); redrawNow(); return; }
    const d = draftOf(repo, item, info);
    const built = buildFileArgs(info.scanId, [{ ...info, title: d.title, body: d.body }], { prio: d.prio, mode });
    if (!built.ok) { setNote(repo, `Not filed: ${built.error}`); redrawNow(); return; }
    UI.busy = true;
    setNote(repo, mode === 'held' ? 'Filing held card…' : 'Filing and queueing card…');
    redrawNow();
    postControl('ssot-file', built.args, repo).then((res) => {
      const parsed = parseFileResult(res.text, res.ok, [info.cardN]);
      if (parsed.filedNs.includes(info.cardN)) markFiled(repo, item.pairId, parsed.refs.get(info.cardN));
      setNote(repo, res.ok ? `Filed: ${parsed.filedSummary || parsed.summary || res.text}`
        : parsed.queueWarn ? `Partial failure (filed, not queued): ${parsed.filedSummary ? `${parsed.filedSummary}. ` : ''}${parsed.errorText}`
          : `Not filed: ${S.ctx.refusal(parsed.errorText)}`);
      UI.busy = false;
      S.ctx.redraw();
    });
  }

  function runBatchGroups(repo, prepared) {
    const filedAll = [], saidAll = [];
    const step = (idx) => {
      if (idx >= prepared.length) return Promise.resolve({ ok: true });
      const g = prepared[idx];
      setNote(repo, prepared.length > 1 ? `Filing batch ${idx + 1} of ${prepared.length}…` : 'Filing selected cards…');
      redrawNow();
      return postControl('ssot-file', g.args, repo).then((res) => {
        const parsed = parseFileResult(res.text, res.ok, g.entries.map((e) => e.cardN));
        const byN = new Map(g.entries.map((e) => [e.cardN, e]));
        parsed.filedNs.forEach((n) => {
          const e = byN.get(n);
          if (!e) return;
          filedAll.push(e.item.pairId);
          markFiled(repo, e.item.pairId, parsed.refs.get(n));
        });
        if (parsed.filedSummary) saidAll.push(parsed.filedSummary);
        else if (res.ok && parsed.summary) saidAll.push(parsed.summary);
        if (!res.ok) {
          const rest = parsed.remainingNs.length + prepared.slice(idx + 1).reduce((n, x) => n + x.entries.length, 0);
          return { ok: false, err: parsed.errorText, remaining: rest };
        }
        return step(idx + 1);
      });
    };
    return step(0).then((out) => ({ ...out, filedAll, saidAll }));
  }

  function fileBatch(repo) {
    const cur = UI.cur && UI.cur.repo === repo ? UI.cur : null;
    if (!cur) return;
    const chosen = cur.ssot.open.filter((x) => UI.checked.has(x.pairId));
    const { groups, unfileable } = groupBatchByScan(chosen, cur.ssot.run, (item, info) => draftOf(repo, item, info));
    if (!groups.length) {
      setNote(repo, unfileable.length ? 'Not filed: selected findings have no audit run card numbers.' : 'No findings selected.');
      redrawNow();
      return;
    }
    const prepared = [];
    for (const g of groups) {
      const built = buildFileArgs(g.scanId, g.entries, { prio: g.prio, mode: 'held', batch: g.entries.length >= 2 });
      if (!built.ok) { setNote(repo, `Not filed: ${built.error}`); redrawNow(); return; }
      prepared.push({ ...g, args: built.args });
    }
    const skip = unfileable.length ? ` (${plural(unfileable.length, 'finding', 'findings')} skipped: no card number)` : '';
    UI.busy = true;
    runBatchGroups(repo, prepared).then((out) => {
      if (out.ok) setNote(repo, `Filed ${plural(out.filedAll.length, 'card', 'cards')}: ${out.saidAll.join('; ')}${skip}`);
      else if (out.filedAll.length) setNote(repo, `Partial failure: filed ${plural(out.filedAll.length, 'card', 'cards')} (${out.saidAll.join('; ')}); ${plural(out.remaining, 'card remains', 'cards remain')} selected${skip}. Error: ${S.ctx.refusal(out.err)}`);
      else setNote(repo, `Not filed: ${S.ctx.refusal(out.err)}${skip}`);
      UI.busy = false;
      S.ctx.redraw();
    });
  }

  function dismissFinding(repo, pairId) {
    if (!PAIR_ID.test(pairId)) { setNote(repo, 'Not dismissed: invalid finding ID.'); redrawNow(); return; }
    const k = draftKey(repo, pairId), v = validateDismissReason(UI.reasons.get(k) || '');
    if (!v.ok) { setNote(repo, `Not dismissed: ${v.error}`); redrawNow(); return; }
    UI.busy = true;
    setNote(repo, 'Dismissing finding…');
    redrawNow();
    postControl('ssot-dismiss', [pairId, '--why', v.why], repo).then((res) => {
      if (res.ok) {
        localFor(repo).dismissed.set(pairId, { why: v.why, at: new Date(S.ctx.now()).toISOString() });
        localFor(repo).restored.delete(pairId);
        UI.checked.delete(pairId);
        UI.reasons.delete(k);
        if (UI.sel === pairId) UI.sel = null;
        setNote(repo, res.text);
      } else setNote(repo, `Not dismissed: ${S.ctx.refusal(res.text)}`);
      UI.busy = false;
      S.ctx.redraw();
    });
  }

  function restoreFinding(repo, pairId) {
    if (!PAIR_ID.test(pairId)) { setNote(repo, 'Not restored: invalid finding ID.'); redrawNow(); return; }
    UI.busy = true;
    setNote(repo, 'Restoring finding…');
    redrawNow();
    postControl('ssot-restore', [pairId], repo).then((res) => {
      if (res.ok) {
        localFor(repo).dismissed.delete(pairId);
        localFor(repo).restored.add(pairId);
        setNote(repo, res.text);
      } else setNote(repo, `Not restored: ${S.ctx.refusal(res.text)}`);
      UI.busy = false;
      S.ctx.redraw();
    });
  }

  // ---- UI builders ----
  const runState = (run) => (run && run.state === 'queued' ? ['Queued', 'quiet'] : run && chk.STATE[run.state] ? chk.STATE[run.state] : null);

  function shaBadge(sha, repoUrl) {
    if (typeof sha !== 'string' || !sha) return null;
    const short = sha.slice(0, 7), code = h('code', 'sh-ssot-sha', short);
    code.title = sha;
    const wrap = h('span', 'sh-pill sh-ssot-sha-badge');
    wrap.append(h('span', 'sh-ssot-sha-label', 'SHA'), ' ', repoUrl ? S.ctx.text.linkTo(code, `${repoUrl}/commit/${sha}`, 'sh-ssot-sha-link') : code);
    return wrap;
  }

  function makeAreaInput(repo, run) {
    const running = isRunning(run);
    const inp = h('input', 'sh-search sh-ssot-area-in');
    inp.type = 'text';
    inp.maxLength = 200;
    inp.value = repo ? (UI.areas.get(repo) || '') : '';
    inp.placeholder = 'All areas (e.g. src/api)';
    inp.setAttribute('aria-label', 'Area path (optional)');
    inp.dataset.act = 'ssot-area';
    inp.dataset.focus = 'ssot-area';
    inp.dataset.key = `area:${repo || 'all'}`;
    inp.disabled = !repo || running || UI.busy;
    inp.title = !repo ? audit.ONE : 'Optional repository path to scope the SSOT audit';
    if (repo) inp.addEventListener('input', () => { UI.areas.set(repo, inp.value); });
    return inp;
  }

  function makeRunButton(repo, run) {
    const running = isRunning(run);
    const label = running ? 'Stop audit' : 'Run SSOT audit';
    const b = h('button', `btn ${running ? 'btn-quiet' : 'btn-primary'} sh-ssot-run-btn`, label);
    b.type = 'button';
    b.dataset.act = running ? 'ssot-stop' : 'ssot-run';
    b.dataset.focus = 'ssot-run';
    b.dataset.key = running ? `stop:${repo}:${run.id}` : `run:${repo || 'all'}`;
    b.disabled = !repo || UI.busy;
    if (!repo) { b.title = audit.ONE; return b; }
    const ask = running ? 'Click again to stop the SSOT audit' : 'Click again to run a bounded SSOT drift audit';
    return S.ctx.twice(b, running ? 'final' : 'spend', ask, () => runOrStop(repo, running ? run.id : null));
  }

  function topBarEl(x, ssot) {
    const bar = h('div', 'sh-tools-bar sh-ssot-top'), left = h('div', 'sh-ssot-top-main'), right = h('div', 'sh-ssot-top-acts');
    bar.dataset.key = 'top';
    const run = ssot.run, sha = (run && run.commit) || (ssot.open[0] && ssot.open[0].scanSha) || null;
    left.append(h('h3', 'sh-sub', 'SSOT Drift'), h('p', 'sh-lede', 'Compares repeated definitions, constants and rules against their single source of truth at a pinned commit.'));
    const meta = h('div', 'sh-ssot-meta');
    const badge = shaBadge(sha, x.repoUrl);
    if (badge) meta.append(badge);
    const st = runState(run);
    if (st) meta.append(S.ctx.chip(st[0], st[1]));
    if (run && run.modelSkipped === true) meta.append(S.ctx.chip('0 model calls', 'quiet'));
    if (run && run.end) meta.append(h('span', 'sh-hint', `Last audit ${chk.day(run.end, true)}`));
    if (meta.childNodes.length) left.append(meta);
    right.append(makeAreaInput(x.repo, run), makeRunButton(x.repo, run));
    bar.append(left, right);
    return bar;
  }

  function truncBannerEl(cov) {
    const msg = coverageNote(cov);
    if (!msg) return null;
    const box = h('div', 'sh-ssot-trunc');
    box.dataset.key = 'trunc';
    box.setAttribute('role', 'status');
    box.append(S.ctx.chip('Truncated coverage', 'warn'), h('span', 'sh-ssot-trunc-text', msg));
    return box;
  }

  function runningBoxEl(run, x, now) {
    const box = h('section', 'sh-chk sh-ssot-running'), head = h('div', 'sh-chk-head');
    box.dataset.key = 'running';
    const t0 = S.ctx.parse(run.start), dur = t0 !== null ? ` · ${S.ctx.dur(Math.max(0, now - t0) / 1000)}` : '';
    const st = runState(run) || ['Running', 'info'];
    const queued = run.state === 'queued';
    head.append(h('h4', 'sh-sub', queued ? 'Queued audit' : 'Running audit'), S.ctx.chip(`${st[0]}${dur}`, st[1]));
    const badge = shaBadge(run.commit, x.repoUrl);
    if (badge) head.append(badge);
    if (run.model) head.append(S.ctx.chip(S.ctx.modelName(run.model, x.repo), 'quiet'));
    const { pct, steps } = runningSteps(run);
    const bar = h('span', 'meter sh-ssot-meter'), fill = h('span', 'meter-fill');
    bar.setAttribute('role', 'progressbar');
    bar.setAttribute('aria-valuenow', String(Math.round(pct * 100)));
    bar.setAttribute('aria-valuemin', '0'); bar.setAttribute('aria-valuemax', '100');
    fill.style.transform = `scaleX(${pct})`;
    bar.append(fill);
    const grid = h('div', 'sh-chk-steps');
    steps.forEach((s) => {
      const card = h('div', 'sh-chk-step'), top = h('p', 'sh-chk-step-name');
      card.dataset.step = s.key;
      top.append(h('strong', null, s.title), S.ctx.chip(s.status, s.tone));
      card.append(top, h('p', 'sh-chk-step-what', s.desc));
      grid.append(card);
    });
    box.append(head, bar, grid);
    return box;
  }

  function filterBarEl(open) {
    const bar = h('div', 'sh-chips sh-ssot-filters');
    bar.dataset.key = 'filters';
    bar.setAttribute('role', 'group'); bar.setAttribute('aria-label', 'Filter SSOT findings by condition');
    const by = new Map();
    open.forEach((f) => by.set(f.condition, (by.get(f.condition) || 0) + 1));
    CONDITIONS.forEach(([k, label]) => {
      const tone = k === 'all' ? 'all' : k === 'Diverged' ? 'diverged' : k === 'Bypass' ? 'bypass' : 'exact';
      const b = h('button', `sh-chip sh-ssot-cond-${tone}`);
      b.type = 'button'; b.dataset.cond = k; b.dataset.focus = `ssot-cond:${k}`; b.dataset.key = `cond:${k}`;
      b.setAttribute('aria-pressed', String(UI.cond === k));
      b.append(h('span', 'sh-dot', ''), `${label} `, h('span', 'sh-chip-n', String(k === 'all' ? open.length : by.get(k) || 0)));
      b.addEventListener('click', () => { UI.cond = k; redrawNow(); });
      bar.append(b);
    });
    return bar;
  }

  function batchBarEl(repo, open) {
    const sel = open.filter((f) => UI.checked.has(f.pairId));
    if (!sel.length) return null;
    const bar = h('div', 'sh-bar sh-ssot-bar');
    bar.dataset.key = 'batch-bar';
    bar.setAttribute('role', 'region'); bar.setAttribute('aria-label', 'Selected SSOT findings');
    const multi = sel.length >= 2;
    const label = multi ? `File ${sel.length} selected as batch` : 'File 1 selected card';
    const ask = multi ? `Click again to file ${sel.length} selected findings as batch card(s) held` : 'Click again to file 1 selected card held';
    const btn = h('button', 'btn btn-primary', label);
    btn.type = 'button'; btn.dataset.act = 'ssot-file-batch'; btn.dataset.key = `batch:${sel.map((f) => f.pairId).join(',')}`;
    btn.dataset.focus = 'ssot-file-batch'; btn.disabled = UI.busy;
    S.ctx.twice(btn, 'spend', ask, () => fileBatch(repo));
    const clear = h('button', 'btn btn-quiet', 'Clear');
    clear.type = 'button'; clear.dataset.act = 'ssot-clear'; clear.disabled = UI.busy;
    clear.addEventListener('click', () => { UI.checked = cards.pickKeys(UI.checked, [], [], 'clear'); redrawNow(); });
    bar.append(h('strong', 'sh-bar-n', `${sel.length} selected`), btn, clear);
    return bar;
  }

  function pickBarEl(shown) {
    if (!shown.length) return null;
    const ids = shown.map((f) => f.pairId), st = cards.visiblePageState(UI.checked, ids);
    const bar = h('div', 'sh-pick-bar sh-ssot-pick-bar'), lab = h('label', 'rules-check sh-pick'), all = h('input', 'sh-check');
    bar.dataset.key = 'pick-bar';
    all.type = 'checkbox'; all.checked = st.checked; all.indeterminate = st.indeterminate; all.disabled = UI.busy;
    all.dataset.act = 'ssot-pick-all'; all.dataset.focus = 'ssot-pick-all';
    all.addEventListener('change', (ev) => {
      if (!UI.cur || UI.busy) return;
      const vis = filterOpen(UI.cur.ssot.open, UI.cond).map((f) => f.pairId);
      UI.checked = cards.pickKeys(UI.checked, vis, vis, ev.currentTarget.checked ? 'page-on' : 'page-off');
      redrawNow();
    });
    lab.append(all, h('span', null, `Select all (${st.count})`));
    const clear = h('button', 'btn btn-quiet', 'Clear');
    clear.type = 'button'; clear.dataset.act = 'ssot-pick-clear'; clear.dataset.focus = 'ssot-pick-clear';
    clear.disabled = UI.checked.size === 0 || UI.busy;
    clear.addEventListener('click', () => {
      if (UI.busy) return;
      UI.checked = cards.pickKeys(UI.checked, [], [], 'clear');
      redrawNow();
    });
    bar.append(lab, clear);
    return bar;
  }

  function locText(loc) {
    if (!isObj(loc) || !loc.path) return NOT_READ;
    const span = fin(loc.startLine) !== null ? `:${loc.startLine}${fin(loc.endLine) !== null && loc.endLine !== loc.startLine ? `-${loc.endLine}` : ''}` : '';
    return `${loc.path}${span}`;
  }

  function rowEl(f, x, readOnly) {
    const on = !readOnly && UI.sel === f.pairId, li = h('li', `sh-row sh-ssot-row${on ? ' is-selected' : ''}`);
    li.dataset.key = f.pairId; li.dataset.pair = f.pairId;
    if (!readOnly) {
      const box = h('input', 'sh-check');
      box.type = 'checkbox'; box.checked = UI.checked.has(f.pairId); box.disabled = UI.busy;
      box.dataset.act = 'ssot-check'; box.dataset.focus = `ssot-check:${f.pairId}`;
      box.setAttribute('aria-label', `Select: ${f.summary || f.pairId}`);
      box.addEventListener('change', () => { if (box.checked) UI.checked.add(f.pairId); else UI.checked.delete(f.pairId); redrawNow(); });
      li.append(box);
    }
    const main = h('div', 'sh-row-main'), head = h(readOnly ? 'div' : 'button', 'sh-open sh-ssot-open');
    if (!readOnly) {
      head.type = 'button'; head.dataset.act = 'ssot-open'; head.dataset.focus = `ssot-open:${f.pairId}`;
      if (on) head.setAttribute('aria-current', 'true');
      head.addEventListener('click', () => { UI.sel = f.pairId; redrawNow(); });
    }
    head.append(S.ctx.chip(f.condition || NOT_READ, condTone(f.condition)), S.ctx.chip(f.kind || NOT_READ, 'quiet'),
      said(h('span', 'sh-row-title'), f.summary || f.pairId, x, !readOnly));
    const meta = h('p', 'sh-row-meta');
    meta.append(h('code', 'sh-at', locText(f.canonical)), ' → ', h('code', 'sh-at', locText(f.copy)));
    if (f.fix) meta.append(S.ctx.chip(f.lintGuard ? `${f.fix} + LINT-GUARD` : f.fix, 'info'));
    main.append(head, meta);
    li.append(main);
    if (!readOnly) {
      li.addEventListener('click', (ev) => {
        if (ev.target.closest('input, button, a')) return;
        UI.sel = f.pairId; redrawNow();
      });
    }
    return li;
  }

  function quotePaneEl(label, loc, lines, x, sha) {
    const pane = h('div', 'sh-ssot-quote-pane'), head = h('div', 'sh-ssot-quote-head');
    pane.dataset.side = label.toLowerCase();
    const locStr = locText(loc);
    const placeEl = isObj(loc) && loc.path && x.repoUrl
      ? S.ctx.text.codeEl(x.repoUrl, locStr, new Set([loc.path]), 'sh-file', sha || undefined).el
      : h('code', 'sh-at', locStr);
    head.append(h('strong', null, label), ...(isObj(loc) && loc.symbol ? [h('code', 'sh-key', loc.symbol)] : []), placeEl);
    const pre = h('ol', 'sh-ssot-code');
    if (!lines.length) {
      pre.append(h('li', 'sh-ssot-code-empty', 'Quote not read.'));
    } else {
      lines.forEach((ln) => {
        const li = h('li', `sh-ssot-code-line${ln.diff ? ' is-diff' : ''}`);
        if (ln.diff) li.dataset.diff = 'true';
        li.append(h('span', 'sh-ssot-ln', String(ln.line)), h('code', 'sh-ssot-src', ln.text || ' '));
        pre.append(li);
      });
    }
    pane.append(head, pre);
    return pane;
  }

  function editorEl(x, f, run) {
    const info = cardFileInfo(f, run), d = draftOf(x.repo, f, info), sec = h('div', 'sh-ssot-editor');
    sec.append(h('h5', 'sh-label', 'Review & edit card'));
    const lt = h('label', 'sh-sheet-field', 'Title'), ti = h('input', 'sh-search sh-ssot-title-in');
    ti.type = 'text'; ti.maxLength = titleMax(); ti.value = d.title; ti.dataset.act = 'ssot-edit-title'; ti.dataset.focus = `ssot-title:${f.pairId}`;
    ti.addEventListener('input', () => { d.title = ti.value; });
    lt.append(ti);
    const lp = h('label', 'sh-sheet-field', 'Priority'), ps = h('select', 'sh-sort sh-ssot-prio');
    ps.dataset.act = 'ssot-edit-prio'; ps.dataset.focus = `ssot-prio:${f.pairId}`;
    PRIOS.forEach((p) => { const o = h('option', null, p); o.value = p; o.selected = d.prio === p; ps.append(o); });
    ps.addEventListener('change', () => { d.prio = ps.value; });
    lp.append(ps);
    const lb = h('label', 'sh-sheet-field', 'Body'), ta = h('textarea', 'sh-search sh-ssot-body-in');
    ta.rows = 6; ta.maxLength = bodyMax(); ta.value = d.body; ta.dataset.act = 'ssot-edit-body'; ta.dataset.focus = `ssot-body:${f.pairId}`;
    ta.addEventListener('input', () => { d.body = ta.value; });
    lb.append(ta);
    const acts = h('div', 'sh-acts'), held = h('button', 'btn', 'File held'), queue = h('button', 'btn btn-primary', 'File & queue');
    [['held', held, 'Click again to file held'], ['queue', queue, 'Click again to file and queue']].forEach(([mode, b, ask]) => {
      b.type = 'button'; b.dataset.act = `ssot-file-${mode}`; b.dataset.key = `file:${mode}:${f.pairId}`;
      b.dataset.focus = `ssot-file-${mode}:${f.pairId}`; b.disabled = UI.busy || !info.canFile;
      S.ctx.twice(b, 'spend', ask, () => fileOne(x.repo, f.pairId, mode));
    });
    acts.append(held, queue);
    sec.append(lt, lp, lb, acts);
    if (!info.canFile) sec.append(h('p', 'sh-hint', 'Run a new SSOT audit to attach a card number before filing.'));
    return sec;
  }

  function dismissEl(x, f) {
    const box = h('div', 'sh-ssot-dismiss'), k = draftKey(x.repo, f.pairId);
    const inp = h('input', 'sh-search sh-ssot-why-in');
    inp.type = 'text'; inp.maxLength = whyMax(); inp.value = UI.reasons.get(k) || '';
    inp.placeholder = 'Why this duplicate is intentional (one line)';
    inp.dataset.act = 'ssot-dismiss-why'; inp.dataset.focus = `ssot-why:${f.pairId}`;
    inp.setAttribute('aria-label', 'Reason this duplicate is intentional');
    inp.addEventListener('input', () => { UI.reasons.set(k, inp.value); });
    const btn = h('button', 'btn btn-quiet', 'Dismiss as intentional');
    btn.type = 'button'; btn.dataset.act = 'ssot-dismiss'; btn.dataset.focus = `ssot-dismiss:${f.pairId}`; btn.disabled = UI.busy;
    btn.addEventListener('click', () => dismissFinding(x.repo, f.pairId));
    box.append(h('p', 'sh-label', 'Dismiss as intentional'), inp, btn);
    return box;
  }

  function detailEl(x, f, run) {
    const det = h('aside', 'sh-detail sh-ssot-detail');
    det.dataset.key = f ? `det:${x.repo}:${f.pairId}` : 'det:none';
    det.setAttribute('aria-label', 'SSOT finding detail');
    if (!f) { det.append(h('p', 'sh-detail-none', 'Pick an SSOT finding to inspect verified quotes and edit its card.')); return det; }
    const top = h('div', 'sh-detail-top'), sha = f.scanSha || (run && run.commit) || '';
    top.append(S.ctx.chip(f.condition || NOT_READ, condTone(f.condition)), S.ctx.chip(f.kind || NOT_READ, 'quiet'));
    if (f.fix) top.append(S.ctx.chip(f.lintGuard ? `${f.fix} + LINT-GUARD` : f.fix, 'info'));
    top.append(h('code', 'sh-key', f.pairId));
    const dq = diffQuotes(isObj(f.canonical) ? f.canonical.quote : '', isObj(f.copy) ? f.copy.quote : '',
      isObj(f.canonical) ? f.canonical.startLine : 1, isObj(f.copy) ? f.copy.startLine : 1);
    const quotes = h('div', 'sh-ssot-quotes');
    quotes.append(quotePaneEl('Canonical', f.canonical, dq.canonical, x, sha), quotePaneEl('Copy', f.copy, dq.copy, x, sha));
    det.append(top, said(h('h4', 'sh-detail-title'), f.summary || f.pairId, x), quotes, editorEl(x, f, run), dismissEl(x, f));
    return det;
  }

  function foldEl(repo, name, title, items, renderItem) {
    if (!items.length) return null;
    const d = h('details', 'sh-ssot-fold'), fk = foldKey(repo, name);
    d.dataset.fold = name; d.dataset.key = `fold:${repo}:${name}`;
    d.open = Boolean(UI.folds.get(fk));
    d.addEventListener('toggle', () => { UI.folds.set(fk, d.open); });
    const ul = h('ul', 'sh-dropped sh-ssot-fold-list');
    items.forEach((item) => ul.append(renderItem(item)));
    d.append(h('summary', 'sh-ssot-fold-sum', `${title} (${items.length})`), ul);
    return d;
  }

  function dismissedRowEl(x, f) {
    const li = h('li', 'sh-ssot-fold-row'), meta = h('p', 'sh-row-meta');
    li.dataset.key = `dis:${x.repo}:${f.pairId}`; li.dataset.pair = f.pairId;
    meta.append(S.ctx.chip(f.condition || NOT_READ, condTone(f.condition)), h('code', 'sh-at', `${locText(f.canonical)} → ${locText(f.copy)}`));
    if (f.dismissedAt) meta.append(S.ctx.since(f.dismissedAt, ' ago'));
    const btn = h('button', 'btn btn-quiet', 'Restore');
    btn.type = 'button'; btn.dataset.act = 'ssot-restore'; btn.dataset.focus = `ssot-restore:${f.pairId}`; btn.disabled = UI.busy;
    btn.addEventListener('click', () => restoreFinding(x.repo, f.pairId));
    meta.append(btn);
    li.append(said(h('span', 'sh-row-title'), f.summary || f.pairId, x), meta);
    if (f.dismissReason) li.append(said(h('p', 'sh-fix'), `Reason: ${f.dismissReason}`, x));
    return li;
  }

  function filedRowEl(x, f) {
    const li = h('li', 'sh-ssot-fold-row'), meta = h('p', 'sh-row-meta'), T = S.ctx.text;
    li.dataset.key = `filed:${x.repo}:${f.pairId}`; li.dataset.pair = f.pairId;
    meta.append(S.ctx.chip(f.status || 'Filed', filedTone(f.status)), S.ctx.chip(f.condition || NOT_READ, condTone(f.condition)));
    if (f.filedIssue !== null && f.filedIssue !== undefined) {
      meta.append(typeof f.filedIssue === 'number'
        ? T.named('issue', `#${f.filedIssue}`, x.repoUrl ? `${x.repoUrl}/issues/${f.filedIssue}` : undefined)
        : T.named('card', String(f.filedIssue)));
    }
    if (typeof f.landedSha === 'string' && f.landedSha) meta.append(S.ctx.chip(`landed ${f.landedSha.slice(0, 7)}`, 'quiet'));
    if (typeof f.verifiedSha === 'string' && f.verifiedSha) meta.append(S.ctx.chip(`at ${f.verifiedSha.slice(0, 7)}`, 'quiet'));
    meta.append(h('code', 'sh-at', `${locText(f.canonical)} → ${locText(f.copy)}`));
    li.append(said(h('span', 'sh-row-title'), f.summary || f.pairId, x), meta);
    if (f.verifyReason) li.append(said(h('p', 'sh-fix'), f.verifyReason, x));
    return li;
  }

  function firstAuditEl(ssot) {
    const box = ssot.run
      ? S.ctx.state('empty', 'No open SSOT drift findings',
        `The latest audit found no open SSOT drift findings.${isObj(ssot.coverage) && fin(ssot.coverage.scannedFiles) !== null ? ` Scanned ${ssot.coverage.scannedFiles} files.` : ''}${ssot.run.modelSkipped === true ? ' No actionable candidates remained (0 model calls).' : ''}`)
      : S.ctx.state('empty', 'Run your first SSOT Drift audit',
        'Scans tracked source files at a pinned commit, verifies canonical vs copy quotes byte-for-byte, and drafts editable consolidation cards. Works even with 0 self-heals entries.');
    box.dataset.key = 'empty';
    return box;
  }

  function workEl(x, ssot) {
    const shown = filterOpen(ssot.open, UI.cond);
    if (!shown.some((f) => f.pairId === UI.sel)) UI.sel = shown[0] ? shown[0].pairId : null;
    const work = h('div', 'sh-ssot-work'), split = h('div', 'sh-split sh-ssot-split'), side = h('div', 'sh-list'), ul = h('ul', 'sh-rows sh-ssot-rows');
    work.dataset.key = 'work';
    const bar = batchBarEl(x.repo, ssot.open);
    if (bar) side.append(bar);
    const pick = pickBarEl(shown);
    if (pick) side.append(pick);
    if (shown.length) shown.forEach((f) => ul.append(rowEl(f, x, false)));
    else ul.append(h('li', 'sh-none', 'No open SSOT finding matches this condition filter.'));
    side.append(ul);
    split.append(side, detailEl(x, shown.find((f) => f.pairId === UI.sel) || null, ssot.run));
    work.append(filterBarEl(ssot.open), split);
    return work;
  }

  function renderAllProjects(sec, m) {
    UI.cur = null;
    const bar = h('div', 'sh-tools-bar sh-ssot-top'), left = h('div', 'sh-ssot-top-main'), right = h('div', 'sh-ssot-top-acts');
    bar.dataset.key = 'top-all';
    left.append(h('h3', 'sh-sub', 'SSOT Drift'), h('p', 'sh-lede', 'Showing all projects (read-only). Pick one project in Show to run an audit, file cards, or dismiss findings.'));
    right.append(makeAreaInput(null, null), makeRunButton(null, null));
    bar.append(left, right);
    const out = [bar];
    m.lists.forEach((x) => {
      const ssot = normalizeSsot(x.ssot), grp = h('section', 'sh-ssot-group'), head = h('div', 'sh-section-head');
      grp.dataset.repo = x.repo; grp.dataset.key = `grp:${x.repo}`;
      head.append(S.ctx.tag(x.repo), S.ctx.chip(`${ssot.open.length} open`, ssot.open.length ? 'info' : 'quiet'));
      const st = runState(ssot.run);
      if (st) head.append(S.ctx.chip(st[0], st[1]));
      const badge = shaBadge(ssot.run && ssot.run.commit, x.repoUrl);
      if (badge) head.append(badge);
      if (ssot.coverage && ssot.coverage.truncated) head.append(S.ctx.chip('Truncated coverage', 'warn'));
      grp.append(head);
      const open = sortOpen(ssot.open);
      if (open.length) {
        const ul = h('ul', 'sh-rows sh-ssot-rows');
        open.forEach((f) => ul.append(rowEl(f, x, true)));
        grp.append(ul);
      } else grp.append(h('p', 'sh-none', ssot.run ? 'No open SSOT drift findings.' : 'No SSOT drift audit run yet.'));
      if (ssot.dismissed.length || ssot.filed.length) grp.append(h('p', 'sh-hint', `${ssot.dismissed.length} dismissed · ${ssot.filed.length} filed or landed`));
      out.push(grp);
    });
    patch(sec, out);
  }

  function renderSingle(sec, x, m) {
    const ssot = applyLocal(normalizeSsot(x.ssot), localFor(x.repo));
    UI.cur = { repo: x.repo, x, ssot };
    if (UI.repo !== x.repo) { UI.repo = x.repo; UI.cond = 'all'; UI.sel = null; UI.checked.clear(); UI.note = ''; UI.started = null; }
    if (UI.started && UI.started.repo === x.repo && shouldClearStartNote(UI.started, ssot.run)) {
      if (UI.note === START_NOTE) UI.note = '';
      UI.started = null;
    }
    const openIds = new Set(ssot.open.map((f) => f.pairId));
    UI.checked.forEach((id) => { if (!openIds.has(id)) UI.checked.delete(id); });
    const out = [topBarEl(x, ssot)], note = h('p', 'sh-note sh-ssot-note');
    note.dataset.key = 'note'; note.setAttribute('aria-live', 'polite');
    noteTo(note, UI.note);
    out.push(note);
    if (ssot.run && ssot.run.state === 'failed' && ssot.run.reason) {
      const err = said(h('p', 'sh-hint sh-ssot-err'), `Last audit failed: ${ssot.run.reason}`, x);
      err.dataset.key = 'err';
      out.push(err);
    }
    const trunc = truncBannerEl(ssot.coverage);
    if (trunc) out.push(trunc);
    if (isRunning(ssot.run)) out.push(runningBoxEl(ssot.run, x, m.now));
    if (ssot.open.length) out.push(workEl(x, ssot));
    else if (!isRunning(ssot.run) || (!ssot.dismissed.length && !ssot.filed.length)) out.push(firstAuditEl(ssot));
    const disFold = foldEl(x.repo, 'dismissed', 'Dismissed', ssot.dismissed, (f) => dismissedRowEl(x, f));
    if (disFold) out.push(disFold);
    const filedFold = foldEl(x.repo, 'filed', 'Filed and landed', ssot.filed, (f) => filedRowEl(x, f));
    if (filedFold) out.push(filedFold);
    patch(sec, out);
  }

  function draw(m, active) {
    if (!active) return;
    const pane = S.parts.panes.ssot;
    let sec = pane.querySelector(':scope > .sh-ssot');
    if (!sec) {
      sec = h('section', 'sh-ssot');
      sec.dataset.part = 'ssot';
      pane.replaceChildren(sec);
    }
    if (!m.lists.length) {
      UI.cur = null;
      patch(sec, [S.ctx.state('empty', 'No project loaded', 'Pick a project to inspect SSOT Drift findings.')]);
      return;
    }
    if (m.lists.length > 1) renderAllProjects(sec, m);
    else renderSingle(sec, m.lists[0], m);
  }

  window.DASH_APP.part('heals-ssot', (shared) => {
    if (shared) ({ S, h, patch, cards, said, plural, audit, chk, NOT_READ } = shared);
    return { draw, ...logic };
  });
})();
