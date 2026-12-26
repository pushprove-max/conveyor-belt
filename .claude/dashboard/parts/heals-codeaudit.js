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
  const PRIOS = ['P0', 'P1', 'P2', 'P3'];
  const TRUNC_WHY = {
    max_groups: 'candidate group limit reached',
    max_bytes: 'dossier byte limit reached',
    max_groups_and_max_bytes: 'candidate group and dossier byte limits reached',
    max_batches: 'wave limit reached',
    max_batches_and_max_bytes: 'wave and dossier byte limits reached',
  };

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
    const data = { present: true, run, coverage: cov, hidden: {} };
    for (const key of ['open', 'dismissed', 'filed']) {
      data[key] = rows(key);
      const total = raw[key + 'Total'];
      if (Number.isInteger(total) && total > data[key].length) data.hidden[key] = total - data[key].length;
    }
    return data;
  }

  // Local dismissals, restores and filings move visible rows only.
  function auditLabel(data, key) {
    const n = data[key].length, hidden = data.hidden?.[key];
    return hidden ? `${n} of ${n + hidden}` : String(n);
  }

  const isRunning = (run) => Boolean(run && (run.state === 'running' || run.state === 'queued'));
  const defaultPrio = (inst, cond) => inst.conditions.get(cond)?.priority || 'P2';
  const condTone = (inst, cond) => inst.conditions.get(cond)?.tone || 'quiet';
  const filedTone = (st) => FILED_TONE[st] || 'quiet';

  function sortOpen(inst, items) {
    return arr(items).filter((x) => isObj(x) && typeof x.pairId === 'string').slice().sort((a, b) => {
      const ca = inst.conditions.get(a.condition)?.order ?? Infinity;
      const cb = inst.conditions.get(b.condition)?.order ?? Infinity;
      return ca - cb || str(a.pairId).localeCompare(str(b.pairId));
    });
  }

  function filterOpen(inst, items, cond = 'all') {
    const sorted = sortOpen(inst, items);
    return !cond || cond === 'all' ? sorted : sorted.filter((x) => x.condition === cond);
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
    const hit = cards.find((c) => isObj(c) && c.pairId === f.pairId);
    const runId = hit && RUN_ID.test(str(run.id)) ? run.id : null;
    const scanId = RUN_ID.test(str(f.scanId)) ? f.scanId : runId;
    const cardN = posInt(f.cardN) ?? posInt(hit && hit.n);
    const fCard = isObj(f.card) ? f.card : null;
    const origTitle = str(fCard && fCard.title) || str(hit && hit.title) || str(f.summary).slice(0, titleMax());
    const bodyCard = str(fCard?.body) ? fCard : hit;
    const origBody = str(bodyCard?.body);
    const bodyCut = bodyCard?.bodyCut === true;
    return { scanId, cardN, origTitle, origBody, bodyCut, canFile: Boolean(scanId && cardN !== null) };
  }

  function buildFileArgs(inst, scanId, entries, opts = {}) {
    if (!RUN_ID.test(str(scanId))) return { ok: false, error: 'Missing audit run ID for filing.' };
    const xs = arr(entries).filter((e) => isObj(e) && Number.isInteger(e.cardN) && e.cardN > 0);
    if (!xs.length) return { ok: false, error: 'No fileable cards selected.' };
    const args = [scanId, '--cards', xs.map((e) => String(e.cardN)).join(',')];
    if (opts.batch && xs.length >= 2) args.push('--batch');
    if (PRIOS.includes(opts.prio)) args.push('--prio', opts.prio);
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

  function groupBatchByScan(inst, items, run, getDraft) {
    const by = new Map(), unfileable = [];
    for (const item of sortOpen(inst, items)) {
      const info = cardFileInfo(item, run);
      if (!info.canFile) { unfileable.push(item); continue; }
      const d = typeof getDraft === 'function' ? getDraft(item, info) : null;
      const prio = d && PRIOS.includes(d.prio) ? d.prio : defaultPrio(inst, item.condition);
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

  function formatRunNote(inst, text, stop) {
    const t = str(text).trim();
    if (!t || RUN_ID.test(t)) return stop ? inst.STOP_NOTE : inst.START_NOTE;
    return t;
  }

  function shouldClearStartNote(started, run) {
    if (!isObj(started) || !isObj(run)) return false;
    if (started.runId) return run.id === started.runId || isRunning(run);
    return isRunning(run) || (typeof run.id === 'string' && run.id !== '' && run.id !== started.prevId);
  }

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

  function runningSteps(inst, run) {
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
          desc: wave ? wave.desc : inst.cfg.judge },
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

  function applyLocal(data, local) {
    const openIds = new Set(data.open.map((x) => x.pairId));
    const disIds = new Set(data.dismissed.map((x) => x.pairId));
    const filedIds = new Set(data.filed.map((x) => x.pairId));
    local.dismissed.forEach((_, id) => { if (disIds.has(id)) local.dismissed.delete(id); });
    local.restored.forEach((id) => { if (openIds.has(id)) local.restored.delete(id); });
    local.filed.forEach((_, id) => { if (filedIds.has(id)) local.filed.delete(id); });
    const open = [], dismissed = [], filed = data.filed.slice();
    for (const f of data.open) {
      if (local.dismissed.has(f.pairId)) {
        const d = local.dismissed.get(f.pairId);
        dismissed.push({ ...f, status: 'Dismissed', dismissReason: d.why, dismissedAt: d.at });
      } else if (local.filed.has(f.pairId)) {
        filed.unshift({ ...f, status: 'Filed', filedIssue: local.filed.get(f.pairId).ref });
      } else open.push(f);
    }
    for (const f of data.dismissed) {
      if (local.restored.has(f.pairId)) open.push({ ...f, status: 'Open', dismissReason: null, dismissedAt: null });
      else dismissed.push(f);
    }
    return { ...data, open, dismissed, filed };
  }

  function localFor(inst, repo) {
    if (!inst.ui.local.has(repo)) inst.ui.local.set(repo, { dismissed: new Map(), restored: new Set(), filed: new Map() });
    return inst.ui.local.get(repo);
  }
  const foldKey = (repo, name) => `${repo}|${name}`;
  const draftKey = (repo, pairId) => `${repo}|${pairId}`;
  function draftOf(inst, repo, item, info) {
    const k = draftKey(repo, item.pairId);
    let draft = inst.ui.drafts.get(k);
    if (!draft) {
      draft = { prio: defaultPrio(inst, item.condition) };
      inst.ui.drafts.set(k, draft);
    } else if (!info.bodyCut && !draft.bodyCut) {
      return draft;
    }
    // The page keeps the controls and their listeners across redraws.
    draft.title = info.origTitle;
    draft.body = info.origBody;
    draft.bodyCut = info.bodyCut;
    return draft;
  }
  function noteTo(inst, el, text) {
    const { said } = inst.deps;
    if (el.dataset.said !== text) { el.dataset.said = text; el.replaceChildren(); if (text) said(el, text, {}, true); }
  }
  const redrawNow = (inst) => {
    const { S } = inst.deps;
    if (S.m && S.parts && !S.parts.panes[inst.cfg.key].hidden) draw(inst, S.m, true);
  };

  function postControl(inst, action, args, repo) {
    const { S } = inst.deps;
    return S.ctx.post('control', { action, args, repo })
      .then((res) => window.DASH_APP.textOrStatus(res).then((t) => {
        const raw = String(t).trim();
        return { ok: res.ok, status: res.status, raw, text: raw || `the build machine answered ${res.status}` };
      }), (e) => ({ ok: false, status: 0, raw: '', localError: e?.localError, text: e?.localError || window.DASH_APP.NO_ANSWER }));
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

  function markFiled(inst, repo, pairId, ref) {
    const { S } = inst.deps;
    localFor(inst, repo).filed.set(pairId, { ref: parseRef(ref), at: new Date(S.ctx.now()).toISOString() });
    inst.ui.checked.delete(pairId);
    inst.ui.drafts.delete(draftKey(repo, pairId));
  }

  const setNote = (inst, repo, msg) => { if (inst.ui.repo === repo) { inst.ui.note = msg; inst.ui.started = null; } };

  // ---- mutations ----
  function runOrStop(inst, repo, runId) {
    const { S } = inst.deps;
    const stop = Boolean(runId && RUN_ID.test(runId));
    let args = stop ? [runId] : [];
    if (!stop) {
      const area = validateArea(inst, inst.ui.areas.get(repo) || '');
      if (!area.ok) { setNote(inst, repo, `Not started: ${area.error}`); redrawNow(inst); return; }
      if (area.area) args = ['--area', area.area];
    }
    const prevId = inst.ui.cur && inst.ui.cur.repo === repo && inst.ui.cur.data.run ? inst.ui.cur.data.run.id : null;
    inst.ui.busy = true;
    setNote(inst, repo, stop ? 'Stopping audit…' : `Starting ${inst.cfg.name} audit…`);
    redrawNow(inst);
    postControl(inst, stop ? `${inst.cfg.prefix}-audit-stop` : `${inst.cfg.prefix}-audit`, args, repo).then((res) => {
      if (res.ok) {
        const msg = formatRunNote(inst, res.raw, stop);
        setNote(inst, repo, msg);
        if (!stop && msg === inst.START_NOTE && inst.ui.repo === repo) {
          inst.ui.started = { repo, runId: RUN_ID.test(res.raw) ? res.raw : null, prevId };
        }
      } else {
        setNote(inst, repo, res.localError || `${stop ? 'Not stopped' : 'Not started'}: ${S.ctx.refusal(res.text)}`);
      }
      inst.ui.busy = false;
      S.ctx.redraw();
    });
  }

  function fileOne(inst, repo, pairId, mode) {
    const { S } = inst.deps;
    const cur = inst.ui.cur && inst.ui.cur.repo === repo ? inst.ui.cur : null;
    const item = cur && cur.data.open.find((x) => x.pairId === pairId);
    if (!item || (mode === 'queue' && item.forceHeld)) return;
    const info = cardFileInfo(item, cur.data.run);
    if (!info.canFile) { setNote(inst, repo, 'Not filed: this finding has no audit run card number.'); redrawNow(inst); return; }
    const d = draftOf(inst, repo, item, info);
    const built = buildFileArgs(inst, info.scanId, [{ ...info, title: d.title, body: d.body }], { prio: d.prio, mode });
    if (!built.ok) { setNote(inst, repo, `Not filed: ${built.error}`); redrawNow(inst); return; }
    inst.ui.busy = true;
    setNote(inst, repo, mode === 'held' ? 'Filing held card…' : 'Filing and queueing card…');
    redrawNow(inst);
    postControl(inst, `${inst.cfg.prefix}-file`, built.args, repo).then((res) => {
      const parsed = parseFileResult(res.text, res.ok, [info.cardN]);
      if (parsed.filedNs.includes(info.cardN)) markFiled(inst, repo, item.pairId, parsed.refs.get(info.cardN));
      setNote(inst, repo, res.ok ? `Filed: ${parsed.filedSummary || parsed.summary || res.text}`
        : parsed.queueWarn ? `Partial failure (filed, not queued): ${parsed.filedSummary ? `${parsed.filedSummary}. ` : ''}${parsed.errorText}`
          : res.localError || `Not filed: ${S.ctx.refusal(parsed.errorText)}`);
      inst.ui.busy = false;
      S.ctx.redraw();
    });
  }

  function runBatchGroups(inst, repo, prepared) {
    const filedAll = [], saidAll = [];
    const step = (idx) => {
      if (idx >= prepared.length) return Promise.resolve({ ok: true });
      const g = prepared[idx];
      setNote(inst, repo, prepared.length > 1 ? `Filing batch ${idx + 1} of ${prepared.length}…` : 'Filing selected cards…');
      redrawNow(inst);
      return postControl(inst, `${inst.cfg.prefix}-file`, g.args, repo).then((res) => {
        const parsed = parseFileResult(res.text, res.ok, g.entries.map((e) => e.cardN));
        const byN = new Map(g.entries.map((e) => [e.cardN, e]));
        parsed.filedNs.forEach((n) => {
          const e = byN.get(n);
          if (!e) return;
          filedAll.push(e.item.pairId);
          markFiled(inst, repo, e.item.pairId, parsed.refs.get(n));
        });
        if (parsed.filedSummary) saidAll.push(parsed.filedSummary);
        else if (res.ok && parsed.summary) saidAll.push(parsed.summary);
        if (!res.ok) {
          const rest = parsed.remainingNs.length + prepared.slice(idx + 1).reduce((n, x) => n + x.entries.length, 0);
          return { ok: false, err: res.localError || parsed.errorText, localError: res.localError, remaining: rest };
        }
        return step(idx + 1);
      });
    };
    return step(0).then((out) => ({ ...out, filedAll, saidAll }));
  }

  function fileBatch(inst, repo) {
    const { S, plural } = inst.deps;
    const cur = inst.ui.cur && inst.ui.cur.repo === repo ? inst.ui.cur : null;
    if (!cur) return;
    const chosen = cur.data.open.filter((x) => inst.ui.checked.has(x.pairId));
    const { groups, unfileable } = groupBatchByScan(inst, chosen, cur.data.run, (item, info) => draftOf(inst, repo, item, info));
    if (!groups.length) {
      setNote(inst, repo, unfileable.length ? 'Not filed: selected findings have no audit run card numbers.' : 'No findings selected.');
      redrawNow(inst);
      return;
    }
    const prepared = [];
    for (const g of groups) {
      const built = buildFileArgs(inst, g.scanId, g.entries, { prio: g.prio, mode: 'held', batch: g.entries.length >= 2 });
      if (!built.ok) { setNote(inst, repo, `Not filed: ${built.error}`); redrawNow(inst); return; }
      prepared.push({ ...g, args: built.args });
    }
    const skip = unfileable.length ? ` (${plural(unfileable.length, 'finding', 'findings')} skipped: no card number)` : '';
    inst.ui.busy = true;
    runBatchGroups(inst, repo, prepared).then((out) => {
      if (out.ok) setNote(inst, repo, `Filed ${plural(out.filedAll.length, 'card', 'cards')}: ${out.saidAll.join('; ')}${skip}`);
      else if (out.filedAll.length) setNote(inst, repo, `Partial failure: filed ${plural(out.filedAll.length, 'card', 'cards')} (${out.saidAll.join('; ')}); ${plural(out.remaining, 'card remains', 'cards remain')} selected${skip}. Error: ${S.ctx.refusal(out.err)}`);
      else setNote(inst, repo, out.localError || `Not filed: ${S.ctx.refusal(out.err)}${skip}`);
      inst.ui.busy = false;
      S.ctx.redraw();
    });
  }

  function dismissFinding(inst, repo, pairId) {
    const { S } = inst.deps;
    if (!inst.cfg.pairId.test(pairId)) { setNote(inst, repo, 'Not dismissed: invalid finding ID.'); redrawNow(inst); return; }
    const k = draftKey(repo, pairId), v = validateDismissReason(inst, inst.ui.reasons.get(k) || '');
    if (!v.ok) { setNote(inst, repo, `Not dismissed: ${v.error}`); redrawNow(inst); return; }
    inst.ui.busy = true;
    setNote(inst, repo, 'Dismissing finding…');
    redrawNow(inst);
    postControl(inst, `${inst.cfg.prefix}-dismiss`, [pairId, '--why', v.why], repo).then((res) => {
      if (res.ok) {
        localFor(inst, repo).dismissed.set(pairId, { why: v.why, at: new Date(S.ctx.now()).toISOString() });
        localFor(inst, repo).restored.delete(pairId);
        inst.ui.checked.delete(pairId);
        inst.ui.reasons.delete(k);
        if (inst.ui.sel === pairId) inst.ui.sel = null;
        setNote(inst, repo, res.text);
      } else setNote(inst, repo, res.localError || `Not dismissed: ${S.ctx.refusal(res.text)}`);
      inst.ui.busy = false;
      S.ctx.redraw();
    });
  }

  function restoreFinding(inst, repo, pairId) {
    const { S } = inst.deps;
    if (!inst.cfg.pairId.test(pairId)) { setNote(inst, repo, 'Not restored: invalid finding ID.'); redrawNow(inst); return; }
    inst.ui.busy = true;
    setNote(inst, repo, 'Restoring finding…');
    redrawNow(inst);
    postControl(inst, `${inst.cfg.prefix}-restore`, [pairId], repo).then((res) => {
      if (res.ok) {
        localFor(inst, repo).dismissed.delete(pairId);
        localFor(inst, repo).restored.add(pairId);
        setNote(inst, repo, res.text);
      } else setNote(inst, repo, res.localError || `Not restored: ${S.ctx.refusal(res.text)}`);
      inst.ui.busy = false;
      S.ctx.redraw();
    });
  }

  // ---- UI builders ----
  const runState = (inst, run) => (run && run.state === 'queued' ? ['Queued', 'quiet'] : run && inst.deps.chk.STATE[run.state] ? inst.deps.chk.STATE[run.state] : null);

  function shaBadge(inst, sha, repoUrl) {
    const { S, h } = inst.deps;
    if (typeof sha !== 'string' || !sha) return null;
    const short = sha.slice(0, 7), code = h('code', 'sh-ssot-sha', short);
    code.title = sha;
    const wrap = h('span', 'sh-pill sh-ssot-sha-badge');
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
    inp.disabled = !repo || running || inst.ui.busy;
    inp.title = !repo ? audit.ONE : `Optional repository path to scope the ${inst.cfg.name} audit`;
    if (repo) inp.addEventListener('input', () => { inst.ui.areas.set(repo, inp.value); });
    return inp;
  }

  function makeRunButton(inst, repo, run) {
    const { S, h, audit } = inst.deps;
    const running = isRunning(run);
    const label = running ? 'Stop audit' : `Run ${inst.cfg.name} audit`;
    const b = h('button', `btn ${running ? 'btn-quiet' : 'btn-primary'} sh-ssot-run-btn`, label);
    b.type = 'button';
    b.dataset.act = running ? `${inst.cfg.prefix}-stop` : `${inst.cfg.prefix}-run`;
    b.dataset.focus = `${inst.cfg.prefix}-run`;
    b.dataset.key = running ? `stop:${repo}:${run.id}` : `run:${repo || 'all'}`;
    b.disabled = !repo || inst.ui.busy;
    if (!repo) { b.title = audit.ONE; return b; }
    const ask = running ? `Click again to stop the ${inst.cfg.name} audit` : `Click again to run a bounded ${inst.cfg.subject} audit`;
    return S.ctx.twice(b, running ? 'final' : 'spend', ask, () => runOrStop(inst, repo, running ? run.id : null));
  }

  function topBarEl(inst, x, data) {
    const { S, h, chk } = inst.deps;
    const bar = h('div', 'sh-tools-bar sh-ssot-top'), left = h('div', 'sh-ssot-top-main'), right = h('div', 'sh-ssot-top-acts');
    bar.dataset.key = 'top';
    const run = data.run, sha = (run && run.commit) || (data.open[0] && data.open[0].scanSha) || null;
    left.append(h('h3', 'sh-sub', inst.cfg.title), h('p', 'sh-lede', inst.cfg.lede));
    const meta = h('div', 'sh-ssot-meta');
    const badge = shaBadge(inst, sha, x.repoUrl);
    if (badge) meta.append(badge);
    const st = runState(inst, run);
    if (st) meta.append(S.ctx.chip(st[0], st[1]));
    if (run && run.modelSkipped === true) meta.append(S.ctx.chip('0 model calls', 'quiet'));
    if (run && run.end) meta.append(h('span', 'sh-hint', `Last audit ${chk.day(run.end, true)}`));
    if (meta.childNodes.length) left.append(meta);
    right.append(makeAreaInput(inst, x.repo, run), makeRunButton(inst, x.repo, run));
    bar.append(left, right);
    return bar;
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

  function runningBoxEl(inst, run, x, now) {
    const { S, h } = inst.deps;
    const box = h('section', 'sh-chk sh-ssot-running'), head = h('div', 'sh-chk-head');
    box.dataset.key = 'running';
    const t0 = S.ctx.parse(run.start), dur = t0 !== null ? ` · ${S.ctx.dur(Math.max(0, now - t0) / 1000)}` : '';
    const st = runState(inst, run) || ['Running', 'info'];
    const queued = run.state === 'queued';
    head.append(h('h4', 'sh-sub', queued ? 'Queued audit' : 'Running audit'), S.ctx.chip(`${st[0]}${dur}`, st[1]));
    const badge = shaBadge(inst, run.commit, x.repoUrl);
    if (badge) head.append(badge);
    if (run.model) head.append(S.ctx.chip(S.ctx.modelName(run.model, x.repo), 'quiet'));
    const { pct, steps } = runningSteps(inst, run);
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

  function filterBarEl(inst, data) {
    const { h } = inst.deps;
    const bar = h('div', 'sh-chips sh-ssot-filters');
    bar.dataset.key = 'filters';
    bar.setAttribute('role', 'group'); bar.setAttribute('aria-label', `Filter ${inst.cfg.name} findings by condition`);
    const by = new Map();
    data.open.forEach((f) => by.set(f.condition, (by.get(f.condition) || 0) + 1));
    inst.chips.forEach(({ label, chip, tone, key: k }) => {
      const b = h('button', `sh-chip sh-ssot-cond-${chip}`);
      b.type = 'button'; b.dataset.cond = k; b.dataset.focus = `${inst.cfg.prefix}-cond:${k}`; b.dataset.key = `cond:${k}`;
      b.setAttribute('aria-pressed', String(inst.ui.cond === k));
      b.append(h('span', `sh-dot sh-audit-dot-${tone || 'all'}`, ''), `${label} `, h('span', 'sh-chip-n', k === 'all' ? auditLabel(data, 'open') : String(by.get(k) || 0)));
      b.addEventListener('click', () => { inst.ui.cond = k; redrawNow(inst); });
      bar.append(b);
    });
    return bar;
  }

  function batchBarEl(inst, repo, open) {
    const { S, h, cards } = inst.deps;
    const sel = open.filter((f) => inst.ui.checked.has(f.pairId));
    if (!sel.length) return null;
    const bar = h('div', 'sh-bar sh-ssot-bar');
    bar.dataset.key = 'batch-bar';
    bar.setAttribute('role', 'region'); bar.setAttribute('aria-label', `Selected ${inst.cfg.name} findings`);
    const multi = sel.length >= 2;
    const label = multi ? `File ${sel.length} selected as batch` : 'File 1 selected card';
    const ask = multi ? `Click again to file ${sel.length} selected findings as batch card(s) held` : 'Click again to file 1 selected card held';
    const btn = h('button', 'btn btn-primary', label);
    btn.type = 'button'; btn.dataset.act = `${inst.cfg.prefix}-file-batch`; btn.dataset.key = `batch:${sel.map((f) => f.pairId).join(',')}`;
    btn.dataset.focus = `${inst.cfg.prefix}-file-batch`; btn.disabled = inst.ui.busy;
    S.ctx.twice(btn, 'spend', ask, () => fileBatch(inst, repo));
    const clear = h('button', 'btn btn-quiet', 'Clear');
    clear.type = 'button'; clear.dataset.act = `${inst.cfg.prefix}-clear`; clear.disabled = inst.ui.busy;
    clear.addEventListener('click', () => { inst.ui.checked = cards.pickKeys(inst.ui.checked, [], [], 'clear'); redrawNow(inst); });
    bar.append(h('strong', 'sh-bar-n', `${sel.length} selected`), btn, clear);
    return bar;
  }

  function pickBarEl(inst, shown) {
    const { h, cards } = inst.deps;
    if (!shown.length) return null;
    const ids = shown.map((f) => f.pairId), st = cards.visiblePageState(inst.ui.checked, ids);
    const bar = h('div', 'sh-pick-bar sh-ssot-pick-bar'), lab = h('label', 'rules-check sh-pick'), all = h('input', 'sh-check');
    bar.dataset.key = 'pick-bar';
    all.type = 'checkbox'; all.checked = st.checked; all.indeterminate = st.indeterminate; all.disabled = inst.ui.busy;
    all.dataset.act = `${inst.cfg.prefix}-pick-all`; all.dataset.focus = `${inst.cfg.prefix}-pick-all`;
    all.addEventListener('change', (ev) => {
      if (!inst.ui.cur || inst.ui.busy) return;
      const vis = filterOpen(inst, inst.ui.cur.data.open, inst.ui.cond).map((f) => f.pairId);
      inst.ui.checked = cards.pickKeys(inst.ui.checked, vis, vis, ev.currentTarget.checked ? 'page-on' : 'page-off');
      redrawNow(inst);
    });
    lab.append(all, h('span', null, `Select all (${st.count})`));
    const clear = h('button', 'btn btn-quiet', 'Clear');
    clear.type = 'button'; clear.dataset.act = `${inst.cfg.prefix}-pick-clear`; clear.dataset.focus = `${inst.cfg.prefix}-pick-clear`;
    clear.disabled = inst.ui.checked.size === 0 || inst.ui.busy;
    clear.addEventListener('click', () => {
      if (inst.ui.busy) return;
      inst.ui.checked = cards.pickKeys(inst.ui.checked, [], [], 'clear');
      redrawNow(inst);
    });
    bar.append(lab, clear);
    return bar;
  }

  function locText(inst, loc) {
    const { NOT_READ } = inst.deps;
    if (!isObj(loc) || !loc.path) return NOT_READ;
    const span = fin(loc.startLine) !== null ? `:${loc.startLine}${fin(loc.endLine) !== null && loc.endLine !== loc.startLine ? `-${loc.endLine}` : ''}` : '';
    return `${loc.path}${span}`;
  }

  function rowEl(inst, f, x, readOnly) {
    const { S, h, said, NOT_READ } = inst.deps;
    const on = !readOnly && inst.ui.sel === f.pairId, li = h('li', `sh-row sh-ssot-row${on ? ' is-selected' : ''}`);
    li.dataset.key = f.pairId; li.dataset.pair = f.pairId;
    if (!readOnly) {
      const box = h('input', 'sh-check');
      box.type = 'checkbox'; box.checked = inst.ui.checked.has(f.pairId); box.disabled = inst.ui.busy;
      box.dataset.act = `${inst.cfg.prefix}-check`; box.dataset.focus = `${inst.cfg.prefix}-check:${f.pairId}`;
      box.setAttribute('aria-label', `Select: ${f.summary || f.pairId}`);
      box.addEventListener('change', () => { if (box.checked) inst.ui.checked.add(f.pairId); else inst.ui.checked.delete(f.pairId); redrawNow(inst); });
      li.append(box);
    }
    const main = h('div', 'sh-row-main'), head = h(readOnly ? 'div' : 'button', 'sh-open sh-ssot-open');
    if (!readOnly) {
      head.type = 'button'; head.dataset.act = `${inst.cfg.prefix}-open`; head.dataset.focus = `${inst.cfg.prefix}-open:${f.pairId}`;
      if (on) head.setAttribute('aria-current', 'true');
      head.addEventListener('click', () => { inst.ui.sel = f.pairId; redrawNow(inst); });
    }
    head.append(S.ctx.chip(f.condition || NOT_READ, condTone(inst, f.condition)), S.ctx.chip(f.kind || NOT_READ, 'quiet'),
      said(h('span', 'sh-row-title'), f.summary || f.pairId, x, !readOnly));
    const meta = h('p', 'sh-row-meta');
    meta.append(h('code', 'sh-at', locText(inst, f[inst.leftKey])));
    if (inst.cfg.right && f[inst.rightKey]) meta.append(' → ', h('code', 'sh-at', locText(inst, f[inst.rightKey])));
    if (f.fix) meta.append(S.ctx.chip(f.lintGuard ? `${f.fix} + LINT-GUARD` : f.fix, 'info'));
    main.append(head, meta);
    li.append(main);
    if (!readOnly) {
      li.addEventListener('click', (ev) => {
        if (ev.target.closest('input, button, a')) return;
        inst.ui.sel = f.pairId; redrawNow(inst);
      });
    }
    return li;
  }

  function quotePaneEl(inst, label, loc, lines, x, sha) {
    const { S, h } = inst.deps;
    const pane = h('div', 'sh-ssot-quote-pane'), head = h('div', 'sh-ssot-quote-head');
    pane.dataset.side = label.toLowerCase();
    const locStr = locText(inst, loc);
    const placeEl = isObj(loc) && loc.path && x.repoUrl
      ? S.ctx.text.codeEl(x.repoUrl, locStr, new Set([loc.path]), 'sh-file', sha || undefined).el
      : h('code', 'sh-at', locStr);
    head.append(h('strong', null, label), ...(isObj(loc) && loc.symbol ? [h('code', 'sh-key', loc.symbol)] : []), placeEl);
    const pre = h('ol', 'sh-ssot-code');
    if (!lines.length) {
      pre.append(h('li', 'sh-ssot-code-empty', 'Quote not read.'));
    } else {
      lines.forEach((ln) => {
        const li = h('li', `sh-ssot-code-line${inst.cfg.compare && ln.diff ? ' is-diff' : ''}`);
        if (inst.cfg.compare && ln.diff) li.dataset.diff = 'true';
        li.append(h('span', 'sh-ssot-ln', String(ln.line)), h('code', 'sh-ssot-src', ln.text || ' '));
        pre.append(li);
      });
    }
    pane.append(head, pre);
    return pane;
  }

  function editorEl(inst, x, f, run) {
    const { S, h } = inst.deps;
    const info = cardFileInfo(f, run), d = draftOf(inst, x.repo, f, info), sec = h('div', 'sh-ssot-editor');
    sec.append(h('h5', 'sh-label', 'Review & edit card'));
    const lt = h('label', 'sh-sheet-field', 'Title'), ti = h('input', 'sh-search sh-ssot-title-in');
    ti.type = 'text'; ti.maxLength = titleMax(); ti.value = d.title; ti.dataset.act = `${inst.cfg.prefix}-edit-title`; ti.dataset.focus = `${inst.cfg.prefix}-title:${f.pairId}`;
    ti.addEventListener('input', () => { d.title = ti.value; });
    lt.append(ti);
    const lp = h('label', 'sh-sheet-field', 'Priority'), ps = h('select', 'sh-sort sh-ssot-prio');
    ps.dataset.act = `${inst.cfg.prefix}-edit-prio`; ps.dataset.focus = `${inst.cfg.prefix}-prio:${f.pairId}`;
    PRIOS.forEach((p) => { const o = h('option', null, p); o.value = p; o.selected = d.prio === p; ps.append(o); });
    ps.addEventListener('change', () => { d.prio = ps.value; });
    lp.append(ps);
    const lb = h('label', 'sh-sheet-field', 'Body'), ta = h('textarea', 'sh-search sh-ssot-body-in');
    ta.rows = 6; ta.maxLength = bodyMax(); ta.value = d.body; ta.dataset.act = `${inst.cfg.prefix}-edit-body`; ta.dataset.focus = `${inst.cfg.prefix}-body:${f.pairId}`;
    ta.addEventListener('input', () => { d.body = ta.value; });
    lb.append(ta);
    if (info.bodyCut) {
      ti.readOnly = ta.readOnly = true;
      sec.append(h('p', 'sh-hint', 'The Board shows only part of the body. Filing uses the full original title and body.'));
    }
    const acts = h('div', 'sh-acts'), held = h('button', 'btn', 'File held'), queue = h('button', 'btn btn-primary', 'File & queue');
    [['held', held, 'Click again to file held'], ['queue', queue, 'Click again to file and queue']].forEach(([mode, b, ask]) => {
      if (mode === 'queue' && inst.cfg.forceHeld) return;
      acts.append(b);
      b.type = 'button'; b.dataset.act = `${inst.cfg.prefix}-file-${mode}`; b.dataset.key = `file:${mode}:${f.pairId}`;
      b.dataset.focus = `${inst.cfg.prefix}-file-${mode}:${f.pairId}`; b.disabled = inst.ui.busy || !info.canFile;
      S.ctx.twice(b, 'spend', ask, () => fileOne(inst, x.repo, f.pairId, mode));
    });
    sec.append(lt, lp, lb, acts);
    if (f.forceHeld) {
      queue.disabled = true;
      sec.append(h('p', 'sh-hint', 'This change relaxes a guard. File it held for owner approval.'));
    }
    if (!info.canFile) sec.append(h('p', 'sh-hint', `Run a new ${inst.cfg.name} audit to attach a card number before filing.`));
    return sec;
  }

  function dismissEl(inst, x, f) {
    const { h } = inst.deps;
    const box = h('div', 'sh-ssot-dismiss'), k = draftKey(x.repo, f.pairId);
    const inp = h('input', 'sh-search sh-ssot-why-in');
    inp.type = 'text'; inp.maxLength = whyMax(); inp.value = inst.ui.reasons.get(k) || '';
    inp.placeholder = `Why this ${inst.cfg.finding} is intentional (one line)`;
    inp.dataset.act = `${inst.cfg.prefix}-dismiss-why`; inp.dataset.focus = `${inst.cfg.prefix}-why:${f.pairId}`;
    inp.setAttribute('aria-label', `Reason this ${inst.cfg.finding} is intentional`);
    inp.addEventListener('input', () => { inst.ui.reasons.set(k, inp.value); });
    const btn = h('button', 'btn btn-quiet', 'Dismiss as intentional');
    btn.type = 'button'; btn.dataset.act = `${inst.cfg.prefix}-dismiss`; btn.dataset.focus = `${inst.cfg.prefix}-dismiss:${f.pairId}`; btn.disabled = inst.ui.busy;
    btn.addEventListener('click', () => dismissFinding(inst, x.repo, f.pairId));
    box.append(h('p', 'sh-label', 'Dismiss as intentional'), inp, btn);
    return box;
  }

  function detailEl(inst, x, f, run) {
    const { S, h, said, NOT_READ } = inst.deps;
    const det = h('aside', 'sh-detail sh-ssot-detail');
    det.dataset.key = f ? `det:${x.repo}:${f.pairId}` : 'det:none';
    det.setAttribute('aria-label', `${inst.cfg.name} finding detail`);
    if (!f) { det.append(h('p', 'sh-detail-none', inst.cfg.pick)); return det; }
    const top = h('div', 'sh-detail-top'), sha = f.scanSha || (run && run.commit) || '';
    top.append(S.ctx.chip(f.condition || NOT_READ, condTone(inst, f.condition)), S.ctx.chip(f.kind || NOT_READ, 'quiet'));
    if (f.fix) top.append(S.ctx.chip(f.lintGuard ? `${f.fix} + LINT-GUARD` : f.fix, 'info'));
    top.append(h('code', 'sh-key', f.pairId));
    det.append(top, said(h('h4', 'sh-detail-title'), f.summary || f.pairId, x));
    if (inst.cfg.callouts) {
      if (f.trigger) det.append(said(h('p', 'why-block'), `Trigger: ${f.trigger}`, x));
      if (f.impact) det.append(said(h('p', 'why-block'), `Broken functionality: ${f.impact}`, x));
      if (f.hiddenEffect) det.append(said(h('p', 'why-block'), `Hidden effect: ${f.hiddenEffect}`, x));
      if (f.effect) det.append(said(h('p', 'why-block'), `Effect: ${f.effect}`, x));
    }
    det.append(quotesEl(inst, f, x, sha), editorEl(inst, x, f, run), dismissEl(inst, x, f));
    return det;
  }

  function quotesEl(inst, f, x, sha) {
    const { h } = inst.deps;
    const left = f[inst.leftKey], right = inst.cfg.right && f[inst.rightKey];
    const dq = inst.diffQuotes(left?.quote, right?.quote, left?.startLine, right?.startLine);
    const quotes = h('div', right ? 'sh-ssot-quotes' : null);
    quotes.append(quotePaneEl(inst, inst.cfg.left, left, dq.canonical, x, sha));
    if (right) quotes.append(quotePaneEl(inst, inst.cfg.right, right, dq.copy, x, sha));
    return quotes;
  }

  function foldEl(inst, repo, name, title, data, renderItem) {
    const items = data[name];
    const { h } = inst.deps;
    if (!items.length) return null;
    const d = h('details', 'sh-ssot-fold'), fk = foldKey(repo, name);
    d.dataset.fold = name; d.dataset.key = `fold:${repo}:${name}`;
    d.open = Boolean(inst.ui.folds.get(fk));
    d.addEventListener('toggle', () => { inst.ui.folds.set(fk, d.open); });
    const ul = h('ul', 'sh-dropped sh-ssot-fold-list');
    items.forEach((item) => ul.append(renderItem(item)));
    d.append(h('summary', 'sh-ssot-fold-sum', `${title} (${auditLabel(data, name)})`), ul);
    return d;
  }

  function locations(inst, f) {
    const left = locText(inst, f[inst.leftKey]), right = inst.cfg.right && f[inst.rightKey];
    return right ? `${left} → ${locText(inst, right)}` : left;
  }

  function dismissedRowEl(inst, x, f) {
    const { S, h, said, NOT_READ } = inst.deps;
    const li = h('li', 'sh-ssot-fold-row'), meta = h('p', 'sh-row-meta');
    li.dataset.key = `dis:${x.repo}:${f.pairId}`; li.dataset.pair = f.pairId;
    meta.append(S.ctx.chip(f.condition || NOT_READ, condTone(inst, f.condition)), h('code', 'sh-at', locations(inst, f)));
    if (f.dismissedAt) meta.append(S.ctx.since(f.dismissedAt, ' ago'));
    const btn = h('button', 'btn btn-quiet', 'Restore');
    btn.type = 'button'; btn.dataset.act = `${inst.cfg.prefix}-restore`; btn.dataset.focus = `${inst.cfg.prefix}-restore:${f.pairId}`; btn.disabled = inst.ui.busy;
    btn.addEventListener('click', () => restoreFinding(inst, x.repo, f.pairId));
    meta.append(btn);
    li.append(said(h('span', 'sh-row-title'), f.summary || f.pairId, x), meta);
    if (f.dismissReason) li.append(said(h('p', 'sh-fix'), `Reason: ${f.dismissReason}`, x));
    return li;
  }

  function filedRowEl(inst, x, f) {
    const { S, h, said, NOT_READ } = inst.deps;
    const li = h('li', 'sh-ssot-fold-row'), meta = h('p', 'sh-row-meta'), T = S.ctx.text;
    li.dataset.key = `filed:${x.repo}:${f.pairId}`; li.dataset.pair = f.pairId;
    meta.append(S.ctx.chip(f.status || 'Filed', filedTone(f.status)), S.ctx.chip(f.condition || NOT_READ, condTone(inst, f.condition)));
    if (f.filedIssue !== null && f.filedIssue !== undefined) {
      meta.append(typeof f.filedIssue === 'number'
        ? T.named('issue', `#${f.filedIssue}`, x.repoUrl ? `${x.repoUrl}/issues/${f.filedIssue}` : undefined)
        : T.named('card', String(f.filedIssue)));
    }
    if (typeof f.landedSha === 'string' && f.landedSha) meta.append(S.ctx.chip(`landed ${f.landedSha.slice(0, 7)}`, 'quiet'));
    if (typeof f.verifiedSha === 'string' && f.verifiedSha) meta.append(S.ctx.chip(`at ${f.verifiedSha.slice(0, 7)}`, 'quiet'));
    meta.append(h('code', 'sh-at', locations(inst, f)));
    li.append(said(h('span', 'sh-row-title'), f.summary || f.pairId, x), meta);
    if (f.verifyReason) li.append(said(h('p', 'sh-fix'), f.verifyReason, x));
    return li;
  }

  function firstAuditEl(inst, data) {
    const { S } = inst.deps;
    const box = data.run
      ? S.ctx.state('empty', `No open ${inst.cfg.subject} findings`,
        `The latest audit found no open ${inst.cfg.subject} findings.${isObj(data.coverage) && fin(data.coverage.scannedFiles) !== null ? ` Scanned ${data.coverage.scannedFiles} files.` : ''}${data.run.modelSkipped === true ? ' No actionable candidates remained (0 model calls).' : ''}`)
      : S.ctx.state('empty', `Run your first ${inst.cfg.title} audit`,
        inst.cfg.first);
    box.dataset.key = 'empty';
    return box;
  }

  function workEl(inst, x, data) {
    const { h } = inst.deps;
    const shown = filterOpen(inst, data.open, inst.ui.cond);
    if (!shown.some((f) => f.pairId === inst.ui.sel)) inst.ui.sel = shown[0] ? shown[0].pairId : null;
    const work = h('div', 'sh-ssot-work'), split = h('div', 'sh-split sh-ssot-split'), side = h('div', 'sh-list'), ul = h('ul', 'sh-rows sh-ssot-rows');
    work.dataset.key = 'work';
    const bar = batchBarEl(inst, x.repo, data.open);
    if (bar) side.append(bar);
    const pick = pickBarEl(inst, shown);
    if (pick) side.append(pick);
    if (shown.length) shown.forEach((f) => ul.append(rowEl(inst, f, x, false)));
    else ul.append(h('li', 'sh-none', `No open ${inst.cfg.name} finding matches this condition filter.`));
    side.append(ul);
    split.append(side, detailEl(inst, x, shown.find((f) => f.pairId === inst.ui.sel) || null, data.run));
    work.append(filterBarEl(inst, data), split);
    return work;
  }

  function renderAllProjects(inst, sec, m) {
    const { S, h, patch } = inst.deps;
    inst.ui.cur = null;
    const bar = h('div', 'sh-tools-bar sh-ssot-top'), left = h('div', 'sh-ssot-top-main'), right = h('div', 'sh-ssot-top-acts');
    bar.dataset.key = 'top-all';
    left.append(h('h3', 'sh-sub', inst.cfg.title), h('p', 'sh-lede', 'Showing all projects (read-only). Pick one project in Show to run an audit, file cards, or dismiss findings.'));
    right.append(makeAreaInput(inst, null, null), makeRunButton(inst, null, null));
    bar.append(left, right);
    const out = [bar];
    m.lists.forEach((x) => {
      const data = normalizeSsot(x[inst.cfg.key]), grp = h('section', 'sh-ssot-group'), head = h('div', 'sh-section-head');
      grp.dataset.repo = x.repo; grp.dataset.key = `grp:${x.repo}`;
      head.append(S.ctx.tag(x.repo), S.ctx.chip(`${auditLabel(data, 'open')} open`, data.open.length ? 'info' : 'quiet'));
      const st = runState(inst, data.run);
      if (st) head.append(S.ctx.chip(st[0], st[1]));
      const badge = shaBadge(inst, data.run && data.run.commit, x.repoUrl);
      if (badge) head.append(badge);
      if (data.coverage && data.coverage.truncated) head.append(S.ctx.chip('Truncated coverage', 'warn'));
      grp.append(head);
      const open = sortOpen(inst, data.open);
      if (open.length) {
        const ul = h('ul', 'sh-rows sh-ssot-rows');
        open.forEach((f) => ul.append(rowEl(inst, f, x, true)));
        grp.append(ul);
      } else grp.append(h('p', 'sh-none', data.run ? `No open ${inst.cfg.subject} findings.` : `No ${inst.cfg.subject} audit run yet.`));
      if (data.dismissed.length || data.filed.length) grp.append(h('p', 'sh-hint', `${auditLabel(data, 'dismissed')} dismissed · ${auditLabel(data, 'filed')} filed or landed`));
      out.push(grp);
    });
    patch(sec, out);
  }

  function renderSingle(inst, sec, x, m) {
    const { h, patch, said } = inst.deps;
    const data = applyLocal(normalizeSsot(x[inst.cfg.key]), localFor(inst, x.repo));
    inst.ui.cur = { repo: x.repo, data };
    if (inst.ui.repo !== x.repo) { inst.ui.repo = x.repo; inst.ui.cond = 'all'; inst.ui.sel = null; inst.ui.checked.clear(); inst.ui.note = ''; inst.ui.started = null; }
    if (inst.ui.started && inst.ui.started.repo === x.repo && shouldClearStartNote(inst.ui.started, data.run)) {
      if (inst.ui.note === inst.START_NOTE) inst.ui.note = '';
      inst.ui.started = null;
    }
    const openIds = new Set(data.open.map((f) => f.pairId));
    inst.ui.checked.forEach((id) => { if (!openIds.has(id)) inst.ui.checked.delete(id); });
    const out = [topBarEl(inst, x, data)], note = h('p', 'sh-note sh-ssot-note');
    note.dataset.key = 'note'; note.setAttribute('aria-live', 'polite');
    noteTo(inst, note, inst.ui.note);
    out.push(note);
    if (data.run && data.run.state === 'failed' && data.run.reason) {
      const err = said(h('p', 'sh-hint sh-ssot-err'), `Last audit failed: ${data.run.reason}`, x);
      err.dataset.key = 'err';
      out.push(err);
    }
    const trunc = truncBannerEl(inst, data.coverage);
    if (trunc) out.push(trunc);
    if (isRunning(data.run)) out.push(runningBoxEl(inst, data.run, x, m.now));
    if (data.open.length) out.push(workEl(inst, x, data));
    else if (!isRunning(data.run) || (!data.dismissed.length && !data.filed.length)) out.push(firstAuditEl(inst, data));
    const disFold = foldEl(inst, x.repo, 'dismissed', 'Dismissed', data, (f) => dismissedRowEl(inst, x, f));
    if (disFold) out.push(disFold);
    const filedFold = foldEl(inst, x.repo, 'filed', 'Filed and landed', data, (f) => filedRowEl(inst, x, f));
    if (filedFold) out.push(filedFold);
    patch(sec, out);
  }

  function draw(inst, m, active) {
    const { S, h, patch } = inst.deps;
    if (!active) return;
    const pane = S.parts.panes[inst.cfg.key];
    let sec = pane.querySelector(':scope > .sh-ssot');
    if (!sec) {
      sec = h('section', 'sh-ssot');
      sec.dataset.part = inst.cfg.key;
      pane.replaceChildren(sec);
    }
    if (!m.lists.length) {
      inst.ui.cur = null;
      patch(sec, [S.ctx.state('empty', 'No project loaded', `Pick a project to inspect ${inst.cfg.title} findings.`)]);
      return;
    }
    if (m.lists.length > 1) renderAllProjects(inst, sec, m);
    else renderSingle(inst, sec, m.lists[0], m);
  }

  window.DASH_APP.part('heals-codeaudit', ({ cfg, deps }) => {
    const diffQuotes = window.DASH_APP.use('heals-quotes');
    const ui = {
      repo: null, cond: 'all', sel: null, checked: new Set(), busy: false, note: '', started: null,
      areas: new Map(), drafts: new Map(), reasons: new Map(), folds: new Map(), local: new Map(), cur: null,
    };
    const chips = cfg.conditions.map((c, order) => ({ ...c, key: c.label, order }));
    const inst = {
      cfg, ui, deps, diffQuotes,
      leftKey: cfg.leftKey || 'canonical', rightKey: cfg.rightKey || 'copy',
      conditions: new Map(chips.map((c) => [c.key, c])),
      chips: [{ key: 'all', label: 'All', chip: 'all' }, ...chips],
      START_NOTE: `${cfg.name} audit started.`,
      STOP_NOTE: `${cfg.name} audit stop requested.`,
    };
    return {
      draw: draw.bind(null, inst),
      START_NOTE: inst.START_NOTE, STOP_NOTE: inst.STOP_NOTE,
      normalizeSsot, isRunning, defaultPrio: defaultPrio.bind(null, inst), condTone: condTone.bind(null, inst), filedTone,
      sortOpen: sortOpen.bind(null, inst), filterOpen: filterOpen.bind(null, inst), diffQuotes, validateCardEdit, validateDismissReason: validateDismissReason.bind(null, inst), validateArea: validateArea.bind(null, inst), cardFileInfo,
      buildFileArgs: buildFileArgs.bind(null, inst), groupBatchByScan: groupBatchByScan.bind(null, inst), parseFileResult, formatRunNote: formatRunNote.bind(null, inst), shouldClearStartNote, skippedLabel,
      runningSteps: runningSteps.bind(null, inst), coverageNote, applyLocal, auditLabel,
    };
  });
})();
