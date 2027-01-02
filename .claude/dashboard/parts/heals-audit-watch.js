// SPDX-License-Identifier: Apache-2.0
// Code audit pane opener, start confirmation, and live progress watcher for the Code Audits hub.
// Loaded right before parts/heals-audit-actions.js (panels/index.js).
window.DASH_APP.openAuditPane = function openAuditPane(key, repo, S) {
  'use strict';
  const ov = window.CT_OVERLAYS;
  const ctx = S?.ctx;
  const curRepo = ov?.currentRepo?.() || '';
  if (repo && curRepo && curRepo !== repo && typeof ov?.setProject === 'function') {
    ov.setProject(repo);
  }
  const ds = document.documentElement.dataset;
  const want = { view: 'audits', audit: key, list: null };
  if (ds.ctDest !== 'selfheals' || ds.ctSub !== 'audits') {
    ov?.go?.('selfheals', 'audits', true, false, null, want);
    if (ctx?.param?.('view') !== 'audits' || ctx?.param?.('audit') !== key) ctx?.params?.(want);
  } else if (ctx?.param?.('view') !== 'audits' || ctx?.param?.('audit') !== key) {
    ctx?.params?.(want);
  }
  if (S?.parts?.panes?.[key]?.hidden !== false) ctx?.redraw?.();
};

// A start belongs to one scanner and project. Feedback toasts may expire before
// the snapshot arrives. Only a changed action needs a redraw between snapshots.
window.DASH_APP.auditStart = (() => {
  function begin(map, repo, prevId, now = Date.now()) {
    const s = { prevId, at: now, state: 'sending' };
    map.set(repo, s);
    return s;
  }

  function answer(s, text, lost, now = Date.now()) {
    s.state = lost ? 'unknown' : 'started';
    const id = text.split('\n').pop().trim();
    s.runId = window.DASH_APP.auditRun.id.test(id) ? id : null;
    s.text = s.runId ? text.slice(0, text.lastIndexOf(id)).trim() : text;
    s.accepted = now;
  }

  // Bridge the panel cache only for a confirmed action or displayed live run. The visible hub supplies the clock.
  const endedRuns = new Map();
  const activeRuns = new Map();
  const latestEndedMap = new Map();
  const endedKey = (repo, key) => `${repo}\0${key}`;
  function endedRun(repo, key, id) {
    return (id && endedRuns.get(endedKey(repo, key))?.get(id)?.run) || null;
  }
  function endedSnapshot(repo, key, id) {
    return (id && endedRuns.get(endedKey(repo, key))?.get(id)?.raw) || null;
  }
  function scopedOf(repo, key, id) {
    return (id && endedRuns.get(endedKey(repo, key))?.get(id)?.scoped) || null;
  }
  function latestEndedOf(repo, key) {
    return latestEndedMap.get(endedKey(repo, key)) || null;
  }
  function isSnapshotLagging(run, raw) {
    const cov = window.DASH_APP.use('heals-coverage');
    if (!run?.id || cov.active(run)) return false;
    const rr = raw?.run;
    if (!rr || !rr.id) return true;
    if (rr.id !== run.id) return !cov.isNewer(run, rr);
    if (cov.active(rr) || cov.stale(run, rr) || rr.awaitingResults) return true;
    const rRev = rr.coverage?.reviewedPairs ?? rr.reviewed;
    const tRev = run.coverage?.reviewedPairs ?? run.reviewed;
    if (typeof tRev === 'number' && Number.isFinite(tRev) && (typeof rRev !== 'number' || rRev < tRev)) return true;
    if (typeof run.findingCount === 'number' && Number.isFinite(run.findingCount)
      && (typeof rr.findingCount !== 'number' || rr.findingCount < run.findingCount)) return true;
    return false;
  }
  function isPatternLagging(run, raw) {
    const cov = window.DASH_APP.use('heals-coverage');
    if (!run?.id || cov.active(run)) return false;
    if (raw?.running?.id === run.id && cov.active(raw.running)) return true;
    const latest = raw?.latest;
    if (latest?.id && cov.isNewer(run, latest)) return false;
    if (run.state === 'done') return latest?.id !== run.id;
    return !(raw?.status?.id === run.id && !cov.active(raw.status));
  }
  function acceptsStore(run, store) {
    if (!run?.id || !store || typeof store.lastScanId !== 'string') return false;
    if (store.lastScanId === run.id) return true;
    if (run.state === 'done') return false;
    return Boolean(run.storeWritten === false
      && typeof run.previousScanToken === 'string' && run.previousScanToken
      && typeof store.lastScanToken === 'string' && store.lastScanToken
      && store.lastScanToken === run.previousScanToken);
  }
  function previousResultsOf(repo, key, run, rawRun = null) {
    if (!run?.id) return null;
    if (rawRun?.id === run.id && typeof rawRun.previousResults === 'boolean') return rawRun.previousResults;
    if (typeof run.previousResults === 'boolean') return run.previousResults;
    const entry = endedRuns.get(endedKey(repo, key))?.get(run.id);
    if (entry?.scoped && entry.scoped.forRunId === run.id) return entry.scoped.lastScanId !== run.id;
    if (typeof entry?.previousResults === 'boolean') return entry.previousResults;
    return null;
  }
  function activeOf(repo, key, snapRun = null) {
    const active = activeRuns.get(endedKey(repo, key));
    if (!active) return null;
    const cov = window.DASH_APP.use('heals-coverage');
    if (active.id && endedRun(repo, key, active.id)) return null;
    if (!active.pending && !cov.active(active)) return null;
    if (snapRun?.id && active.id === snapRun.id && !cov.active(snapRun)) return null;
    if (snapRun?.id && !active.pending && cov.isNewer(active, snapRun)) return null;
    return active;
  }
  function setActiveRun(repo, key, run) {
    const k = endedKey(repo, key);
    if (run) activeRuns.set(k, run);
    else activeRuns.delete(k);
  }
  function recordEnded(repo, key, run, raw = undefined, { mismatch = false } = {}) {
    if (!repo || !key || !run?.id) return null;
    const cov = window.DASH_APP.use('heals-coverage');
    if (cov.active(run)) return null;
    const k = endedKey(repo, key);
    let byId = endedRuns.get(k);
    if (!byId) {
      byId = new Map();
      endedRuns.set(k, byId);
    }
    const prev = byId.get(run.id);
    const isMismatch = mismatch || run.storeMismatch === true;
    const keepRaw = raw !== undefined ? raw : (isMismatch ? null : prev?.raw || null);
    // A fresh non-lagging snapshot or a server mismatch snapshot supersedes any earlier scoped lag counts for this run.
    const keepScoped = (raw !== undefined || isMismatch) ? null : prev?.scoped || null;
    const prevResults = typeof run.previousResults === 'boolean'
      ? run.previousResults
      : (isMismatch
          ? null
          : (prev?.scoped && prev.scoped.forRunId === run.id
              ? prev.scoped.lastScanId !== run.id
              : (typeof prev?.previousResults === 'boolean' ? prev.previousResults : null)));
    const storedRun = prevResults !== null && run.previousResults !== prevResults
      ? { ...run, previousResults: prevResults }
      : run;
    byId.delete(run.id);
    byId.set(run.id, { run: storedRun, raw: keepRaw, scoped: keepScoped, previousResults: prevResults });
    if (byId.size > 20) byId.delete(byId.keys().next().value);
    const curActive = activeRuns.get(k);
    if (curActive && (!curActive.id || curActive.id === storedRun.id)) activeRuns.delete(k);
    const prevLatest = latestEndedMap.get(k);
    if (!prevLatest || prevLatest.id === storedRun.id || cov.isNewer(prevLatest, storedRun)) {
      latestEndedMap.set(k, storedRun);
    }
    return storedRun;
  }
  function recordScopedResult(repo, key, runId, result) {
    if (!repo || !key || !runId || !result || !result.totals) return false;
    const k = endedKey(repo, key);
    const entry = endedRuns.get(k)?.get(runId);
    if (!entry) return false;
    if (!acceptsStore(entry.run, result)) return false;
    entry.scoped = {
      forRunId: runId,
      lastScanId: result.lastScanId,
      lastScanToken: typeof result.lastScanToken === 'string' && result.lastScanToken ? result.lastScanToken : null,
      revision: result.revision,
      totals: result.totals,
      filedCounts: result.filedCounts || null,
    };
    window.DASH_APP.redrawAuditPills?.();
    window.DASH_APP.redrawSub?.();
    return true;
  }
  function summaryOf(repo, key, raw) {
    if (!repo || !key) return null;
    const k = endedKey(repo, key);
    const cov = window.DASH_APP.use('heals-coverage');
    const snapRun = key === 'patterns' ? (raw?.running || raw?.status || raw?.latest) : raw?.run;
    const active = activeOf(repo, key, snapRun);
    const ended = latestEndedMap.get(k);
    const snapEnded = snapRun?.id ? endedRun(repo, key, snapRun.id) : null;
    const activeLive = Boolean(active);
    const snapLive = Boolean(snapRun && cov.active(snapRun) && !snapEnded
      && (!ended || (snapRun.id !== ended.id && cov.isNewer(ended, snapRun))));
    const live = activeLive || snapLive;
    const authEnded = ended && (!snapRun || snapRun.id === ended.id || !cov.isNewer(ended, snapRun)) ? ended : null;
    if (key === 'patterns') {
      if (!live && authEnded && isPatternLagging(authEnded, raw)) {
        return { live: false, open: null, updating: true };
      }
      return { live };
    }
    if (!live && authEnded && isSnapshotLagging(authEnded, raw)) {
      const entry = endedRuns.get(k)?.get(authEnded.id);
      if (entry?.scoped && entry.scoped.forRunId === authEnded.id
        && acceptsStore(authEnded, entry.scoped)
        && typeof entry.scoped.totals?.open === 'number') {
        return { live: false, open: entry.scoped.totals.open };
      }
      const saved = entry?.raw;
      if (saved && !isSnapshotLagging(authEnded, saved)) {
        return { live: false, source: saved };
      }
      return { live: false, open: null, updating: true };
    }
    if (!live && (raw?.run?.awaitingResults || raw?.run?.storeMismatch) && !cov.active(raw.run)) {
      return { live: false, open: null, updating: true };
    }
    return { live };
  }
  function resolveSource(repo, key, raw, run = undefined) {
    const cov = window.DASH_APP.use('heals-coverage');
    const snapRun = key === 'patterns' ? (raw?.running || raw?.status || raw?.latest) : raw?.run;
    const effectiveRun = run || activeOf(repo, key, snapRun);
    if (effectiveRun && cov.active(effectiveRun)) {
      return effectiveRun === raw?.run ? raw
        : {
          ...raw,
          run: effectiveRun,
          coverage: effectiveRun.coverage !== undefined ? effectiveRun.coverage : (effectiveRun.pending ? null : raw?.coverage),
        };
    }
    const latest = latestEndedOf(repo, key);
    const target = run
      || (raw?.run && cov.active(raw.run) ? endedRun(repo, key, raw.run.id) : null)
      || (latest && (!raw?.run || latest.id === raw.run.id || cov.isNewer(raw.run, latest)) ? latest : null);
    if (!target) return raw;
    const mergeTerminal = (t, r, prevRes) => {
      const mismatch = r?.id === t.id && r.storeMismatch === true;
      const curMismatch = t.storeMismatch === true;
      if (!t.awaitingResults && mismatch === curMismatch && (prevRes === null || t.previousResults === prevRes)) {
        return t;
      }
      const next = { ...t, awaitingResults: false, ...(prevRes !== null ? { previousResults: prevRes } : {}) };
      if (mismatch) next.storeMismatch = true;
      else delete next.storeMismatch;
      return next;
    };
    if (!isSnapshotLagging(target, raw)) {
      const prevRes = previousResultsOf(repo, key, target, raw?.run);
      const doneRun = mergeTerminal(target, raw?.run, prevRes);
      const merged = doneRun === raw?.run ? raw : { ...raw, run: doneRun, coverage: doneRun.coverage ?? raw?.coverage };
      recordEnded(repo, key, doneRun, merged);
      return merged;
    }
    const saved = endedSnapshot(repo, key, target.id);
    if (saved && !isSnapshotLagging(target, saved)) {
      const prevRes = previousResultsOf(repo, key, target, saved.run);
      const doneRun = mergeTerminal(target, saved.run, prevRes);
      return { ...saved, run: doneRun, coverage: doneRun.coverage };
    }
    const scoped = scopedOf(repo, key, target.id);
    if (scoped && scoped.forRunId === target.id && acceptsStore(target, scoped)) {
      return {
        ...raw,
        run: { ...target, awaitingResults: false, previousResults: scoped.lastScanId !== target.id },
        coverage: target.coverage,
        open: [], dismissed: [], filed: [], unjudged: [],
        openTotal: scoped.totals.open,
        dismissedTotal: scoped.totals.dismissed,
        filedTotal: scoped.totals.filed,
        ...(scoped.filedCounts ? { filedCounts: scoped.filedCounts } : {}),
        findingsRev: 'lag:' + target.id,
        laggingRunId: target.id,
      };
    }
    return {
      ...raw,
      run: { ...target, awaitingResults: true },
      coverage: target.coverage,
      open: [], dismissed: [], filed: [], unjudged: [],
      openTotal: undefined, dismissedTotal: undefined, filedTotal: undefined,
      findingsRev: 'lag:' + target.id,
      laggingRunId: target.id,
    };
  }
  const validRunId = id => typeof id === 'string' && window.DASH_APP.auditRun.id.test(id);
  const isWaiting = s => Boolean(s && s.state !== 'refused' && s.state !== 'ended');
  // HTTP 502 (SSH disconnect, exit 255) and 504 (timeout) can arrive after the build machine received the request.
  const isLostReply = ({ status, localError } = {}) =>
    status === 502 || status === 504 || (!status && (!localError || /^No answer\b/.test(localError)));

  function watch(audit, redraw, key = audit, defaultCtx = null) {
    let current, lastCtx = defaultCtx, lastPane = null;
    const projects = new Map();
    const coverage = window.DASH_APP.use('heals-coverage');
    const isStrictlyNewer = (prev, next) => coverage.isNewer(prev, next);
    function setStopNote(w, runId, errMsg = '') {
      const s = runId ? w?.stops.get(runId) : null;
      if (!s?.ctrl?.progress) return;
      const err = errMsg ? `Status unavailable. ${coverage.sentence(errMsg)}` : '';
      const lost = s.lost && s.lostMsg ? coverage.sentence(s.lostMsg) : '';
      s.ctrl.progress({ summary: [err, lost].filter(Boolean).join(' ') });
    }
    function paneOf() {
      return lastPane?.isConnected ? lastPane : document.getElementById(`sh-audit-pane-${key}`);
    }
    function isPaneHidden() {
      const paneEl = paneOf();
      return Boolean(document.hidden || !paneEl || paneEl.closest('[hidden], [data-ct-off]'));
    }
    function nowOf(ctx = lastCtx) {
      return typeof ctx?.now === 'function' ? ctx.now() : Date.now();
    }
    function paintAge(ctx, pane, w, now) {
      const age = pane?.querySelector('.audit-age');
      if (!age) return;
      if (age.dataset.runId && w.id && age.dataset.runId !== w.id) {
        age.replaceChildren();
        return;
      }
      const stop = w.id ? w.stops.get(w.id) : null;
      const lostNote = stop?.lost && stop.lostMsg ? stop.lostMsg : '';
      if (!w.changed && !w.error && !lostNote) {
        if (age.childNodes.length || age.textContent) age.replaceChildren();
        return;
      }
      const error = w.error ? `Status unavailable. ${coverage.sentence(w.error)} ` : '';
      const stopPart = lostNote ? `${coverage.sentence(lostNote)} ` : '';
      const startMs = w.run && w.run.id === w.id ? coverage.runTime(w.run.start || w.run.asked) : null;
      const since = w.changed && startMs !== null && startMs <= now ? Math.max(w.changed, startMs) : w.changed;
      const tail = since ? `No new progress reported for ${ctx.text.clockTook(Math.max(0, now - since) / 1000)}.` : '';
      age.replaceChildren();
      ctx.text.fill(age, `${error}${stopPart}${tail}`.trim(), null, new Set(), 'notes');
    }
    function readerFor(w, runId) {
      let r = w.reads.get(runId);
      if (!r) {
        r = { id: runId, request: null, polls: 0, failures: 0, next: 0 };
        w.reads.set(runId, r);
      }
      return r;
    }
    function abortReader(r) {
      if (!r?.request) return;
      const req = r.request;
      r.request = null;
      req.abort();
    }
    function dropReader(w, runId) {
      const r = runId ? w?.reads.get(runId) : null;
      if (!r) return;
      w.reads.delete(runId);
      abortReader(r);
    }
    function suspend() {
      if (!current) return;
      current.wasHidden = true;
      for (const r of current.reads.values()) abortReader(r);
    }
    function detach() {
      suspend();
      current = null;
      lastCtx = defaultCtx;
      lastPane = null;
    }
    function stopResult(run, fallbackNote) {
      const noun = key === 'patterns' ? 'Scan' : 'Audit';
      const state = run?.state;
      if (!state || state === 'stopped') return { note: fallbackNote || 'Stop confirmed.' };
      const doneText = state === 'done' ? `${noun} finished` : state === 'failed' ? `${noun} failed`
        : state === 'timed out' ? `${noun} timed out` : `${noun} ended`;
      return { doneText, note: `${noun} ended: ${state}.` };
    }
    function finishStop(w, runId, run) {
      const s = runId ? w?.stops.get(runId) : null;
      if (!s) return;
      w.stops.delete(runId);
      s.ctrl?.ok(stopResult(run, s.note));
    }
    function confirmEnded(w, run, { awaiting = false, mismatch = false, redrawOnMatch = false, refresh = true } = {}) {
      if (!w || !run?.id || coverage.active(run)) return false;
      const isShown = w.id === run.id;
      const holdsRun = isShown || w.run?.id === run.id;
      recordEnded(w.repo, key, run, undefined, { mismatch });
      dropReader(w, run.id);
      if (isShown) {
        w.id = undefined;
        w.error = '';
        w.changed = 0;
        w.signature = '';
      }
      if (holdsRun) {
        w.run = awaiting ? { ...run, awaitingResults: true } : null;
        w.lastSnapKey = '';
        w.lastCostKey = '';
        w.costKey = awaiting ? coverage.costKey(run) : '';
      }
      finishStop(w, run.id, run);
      if (redrawOnMatch && holdsRun) {
        redraw();
        window.DASH_APP.redrawAuditPills?.();
        window.DASH_APP.redrawSub?.();
      }
      if (refresh && !w.refreshed.has(run.id)) {
        w.refreshed.add(run.id);
        window.CT_OVERLAYS.refreshHeals(w.repo);
      }
      return true;
    }
    function handoffStop(w, prevId) {
      if (!prevId || !w.stops.has(prevId)) return;
      const r = readerFor(w, prevId);
      if (current === w && !isPaneHidden()) {
        if (!r.request && !r.failures) readRun(w, prevId, typeof lastCtx?.now === 'function' ? lastCtx.now() : Date.now(), false);
      } else {
        r.next = 0;
        w.wasHidden = true;
      }
    }
    function releasePrev(w, prevId) {
      if (!prevId) return;
      if (w.stops.has(prevId)) handoffStop(w, prevId);
      else dropReader(w, prevId);
    }
    function ensureProject(repo) {
      let w = projects.get(repo);
      if (!w) {
        w = { repo, id: undefined, run: null, pending: null, lastSnapKey: '', lastCostKey: '', costKey: '', changed: 0, signature: '',
          error: '', reads: new Map(), stops: new Map(), refreshed: new Set(), wasHidden: false };
        projects.set(repo, w);
      }
      return w;
    }
    function syncBadge(repo, prevLive) {
      const nowLive = Boolean(activeRuns.has(endedKey(repo, key)));
      if (prevLive !== nowLive) {
        window.DASH_APP.redrawAuditPills?.();
        window.DASH_APP.redrawSub?.();
      }
    }
    function observe(repo, rawPending, snapshot, clockNow) {
      if (current?.repo !== repo) {
        suspend();
        current = ensureProject(repo);
      }
      const w = current;
      const now = typeof clockNow === 'number' && Number.isFinite(clockNow) ? clockNow : nowOf();
      const prevLive = activeRuns.has(endedKey(repo, key));
      const pending = isWaiting(rawPending) ? rawPending : null;
      const newPending = Boolean(pending && w.pending !== pending);
      w.pending = pending;
      const pendingEnded = pending && validRunId(pending.runId) ? endedRun(repo, key, pending.runId) : null;
      const snapEnded = snapshot?.id ? endedRun(repo, key, snapshot.id) : null;
      const otherRun = Boolean((w.id && w.id !== snapshot?.id) || (w.run?.id && w.run.id !== snapshot?.id));
      const heldEnded = pendingEnded && (!snapshot || snapshot.id !== pendingEnded.id || coverage.active(snapshot))
        ? pendingEnded
        : (snapEnded && snapshot && coverage.active(snapshot) && !pending && !otherRun ? snapEnded : null);
      if (heldEnded) {
        const held = w.run?.id === heldEnded.id && !coverage.active(w.run) ? w.run : heldEnded;
        recordEnded(repo, key, held);
        dropReader(w, heldEnded.id);
        if (w.id === heldEnded.id) w.id = undefined;
        w.run = held;
        finishStop(w, heldEnded.id, held);
        const signature = coverage.progressKey(held);
        if (signature !== w.signature) {
          w.signature = signature;
          w.changed = now;
          w.error = '';
        }
        w.costKey = coverage.costKey(held);
        syncBadge(repo, prevLive);
        return held;
      }
      const snapKey = snapshot ? coverage.progressKey(snapshot) : '';
      const snapCostKey = snapshot ? coverage.costKey(snapshot) : '';
      const snapActive = Boolean(snapshot && coverage.active(snapshot) && validRunId(snapshot.id));
      const snapNotStale = !w.run || !coverage.active(w.run) ||
        (snapshot && (snapshot.id === w.run.id || isStrictlyNewer(w.run, snapshot)));
      let id;
      if (pending) id = validRunId(pending.runId) && !pendingEnded ? pending.runId : undefined;
      else if (snapActive && !snapEnded && (w.id === snapshot.id || snapNotStale)) id = snapshot.id;
      else id = w.id;
      if (w.id !== id || newPending) {
        const prevId = w.id;
        const keepTerminal = !newPending && !id && w.run && !coverage.active(w.run);
        w.id = id;
        w.error = '';
        if (!keepTerminal) {
          w.run = snapActive && snapshot.id === id ? snapshot : null;
          w.lastSnapKey = w.run ? snapKey : '';
          w.lastCostKey = w.run ? snapCostKey : '';
        }
        w.changed = pending?.accepted || 0;
        w.signature = '';
        w.costKey = '';
        if (prevId !== id) releasePrev(w, prevId);
      }
      const matching = w.id && snapshot?.id === w.id;
      const terminalMatch = snapshot?.id && !coverage.active(snapshot) &&
        (snapshot.id === w.id || snapshot.id === w.run?.id);
      const newer = !pending && w.run && snapshot && snapshot.id !== w.run.id &&
        !(snapEnded && coverage.active(snapshot)) &&
        coverage.isNewer(w.run, snapshot);
      const prevRunFor = (next) => (w.run?.id === next.id ? w.run : (snapEnded?.id === next.id ? snapEnded : null));
      const keepPrevCost = (next) => {
        const prev = prevRunFor(next);
        return prev && coverage.costStale(prev, next) ? { ...next, cost: prev.cost } : next;
      };
      let terminalSnap = null;
      if (terminalMatch && (!w.run || w.run.id !== snapshot.id || !coverage.stale(w.run, snapshot))) {
        terminalSnap = keepPrevCost(snapshot);
        confirmEnded(w, terminalSnap, { mismatch: terminalSnap.awaitingResults === true || terminalSnap.storeMismatch === true, refresh: false });
      } else if (newer) {
        const replacedId = w.id;
        w.id = snapActive ? snapshot.id : undefined;
        w.run = snapActive ? snapshot : null;
        w.lastSnapKey = snapActive ? snapKey : '';
        w.lastCostKey = snapActive ? snapCostKey : '';
        w.error = '';
        if (replacedId !== w.id) releasePrev(w, replacedId);
      } else if (matching && !coverage.stale(w.run, snapshot)) {
        const nextSnap = keepPrevCost(snapshot);
        const nextSnapCostKey = coverage.costKey(nextSnap);
        if (!w.run || snapKey !== w.lastSnapKey || nextSnapCostKey !== w.lastCostKey) {
          w.run = nextSnap;
          w.lastSnapKey = snapKey;
          w.lastCostKey = nextSnapCostKey;
        }
      } else if (snapshot?.id && !coverage.active(snapshot) && w.stops.has(snapshot.id)) {
        terminalSnap = keepPrevCost(snapshot);
        confirmEnded(w, terminalSnap, { mismatch: terminalSnap.awaitingResults === true || terminalSnap.storeMismatch === true, refresh: false });
      }
      const run = w.run || terminalSnap || (snapEnded && snapshot && coverage.active(snapshot) ? snapEnded
        : (snapshot?.id && !coverage.active(snapshot) && snapEnded ? keepPrevCost(snapshot) : snapshot));
      if (pending && (!pending.runId || !endedRun(repo, key, pending.runId))) {
        setActiveRun(repo, key, w.run && coverage.active(w.run) && w.run.id === w.id
          ? w.run : { id: validRunId(pending.runId) ? pending.runId : null, state: 'queued', pending: true });
      } else if (w.run && coverage.active(w.run) && w.id === w.run.id) {
        setActiveRun(repo, key, w.run);
      } else if (!w.id) {
        setActiveRun(repo, key, null);
      }
      if (run && (!pending || run.id === w.id)) {
        const signature = coverage.progressKey(run);
        if (signature !== w.signature) {
          w.signature = signature;
          w.changed = now;
          w.error = '';
        }
        w.costKey = coverage.costKey(run);
      }
      syncBadge(repo, prevLive);
      return run;
    }
    async function readRun(w, runId, clockNow, force = false) {
      if (!w || !runId) return;
      if (w.id === runId && w.run && !coverage.active(w.run)) return;
      const already = endedRun(w.repo, key, runId);
      if (already) {
        confirmEnded(w, already, { awaiting: w.id === runId, redrawOnMatch: w.id === runId, refresh: false });
        return;
      }
      const reader = readerFor(w, runId);
      if (reader.request) {
        if (!force) return;
        abortReader(reader);
      }
      const request = reader.request = new window.AbortController();
      let timedOut = false;
      const now = typeof clockNow === 'number' && Number.isFinite(clockNow) ? clockNow : Date.now();
      reader.next = now + (++reader.polls < 4 ? 1000 : 5000);
      const timer = window.setTimeout(() => {
        timedOut = true;
        request.abort();
      }, 30000);
      try {
        const { run } = await window.DASH_APP.readAudit({ repo: w.repo, audit, status: 'progress', id: runId }, request.signal);
        if ((request.signal.aborted && !timedOut) || current !== w || reader.request !== request) return;
        if (run?.id !== runId || !coverage.knownState(run)) throw new Error('No matching action record.');
        reader.failures = 0;
        reader.request = null;
        if (w.id === runId) {
          const hadError = Boolean(w.error);
          w.error = '';
          if (!coverage.active(run)) {
            const finalRun = w.run?.id === run.id && coverage.costStale(w.run, run, { fresh: true })
              ? { ...run, cost: w.run.cost } : run;
            confirmEnded(w, finalRun, { awaiting: true, redrawOnMatch: true });
            return;
          }
          const staleRun = coverage.stale(w.run, run);
          const stop = w.stops.get(runId);
          setStopNote(w, runId, '');
          const livePane = paneOf();
          const nextRun = coverage.costStale(w.run, run, { fresh: true }) ? { ...run, cost: w.run.cost } : run;
          const nextCostKey = coverage.costKey(nextRun);
          const sameProgress = coverage.progressKey(nextRun) === w.signature;
          const sameCost = nextCostKey === w.costKey;
          if (staleRun || (sameProgress && sameCost)) {
            if (hadError) redraw();
            if (lastCtx && livePane && (hadError || stop?.lost)) paintAge(lastCtx, livePane, w, now);
            return;
          }
          w.run = nextRun;
          w.costKey = nextCostKey;
          redraw();
          if (lastCtx && paneOf()) paintAge(lastCtx, paneOf(), w, now);
          return;
        }
        if (!coverage.active(run)) confirmEnded(w, run);
        else setStopNote(w, runId, '');
      } catch (err) {
        if (request.signal.aborted && !timedOut) return;
        if (current !== w || reader.request !== request) return;
        const failedAt = typeof lastCtx?.now === 'function' ? lastCtx.now() : Date.now();
        reader.failures += 1;
        reader.next = failedAt + Math.min(30000, 1000 * (2 ** Math.min(reader.failures - 1, 5)));
        const errMsg = timedOut ? 'The action read timed out.' : (err?.message || 'Read failed.');
        setStopNote(w, runId, errMsg);
        if (w.id === runId) {
          const hadError = Boolean(w.error);
          w.error = errMsg;
          if (!hadError) redraw();
          const livePane = paneOf();
          if (lastCtx && livePane) paintAge(lastCtx, livePane, w, failedAt);
        }
      } finally {
        window.clearTimeout(timer);
        if (reader.request === request) reader.request = null;
      }
    }
    function stopRequested(repo, runId, ctrl, note, opts = {}) {
      const already = endedRun(repo, key, runId);
      if (already) {
        ctrl?.ok(stopResult(already, note));
        return;
      }
      const w = ensureProject(repo);
      if (w.run && w.run.id === runId && !coverage.active(w.run)) {
        ctrl?.ok(stopResult(w.run, note));
        return;
      }
      if (!validRunId(runId)) return;
      w.stops.set(runId, {
        id: runId,
        ctrl: ctrl || null,
        note: note || '',
        lost: Boolean(opts.unconfirmed),
        lostMsg: opts.lostMsg || '',
      });
      const r = readerFor(w, runId);
      r.polls = 0;
      r.failures = 0;
      r.next = 0;
      if (w.id === runId) w.error = '';
      if (current === w && !isPaneHidden()) readRun(w, runId, nowOf(), true);
      else w.wasHidden = true;
    }
    function stopFailed(repo, runId) {
      const w = projects.get(repo);
      if (!w || !runId) return;
      if (!w.stops.delete(runId)) return;
      if (w.id !== runId) dropReader(w, runId);
    }
    function isStopping(repo, runId) {
      const w = projects.get(repo);
      return Boolean(w && w.stops.has(runId) && !endedRun(repo, key, runId));
    }
    function resume(ctx, pane) {
      const w = current;
      if (!w || !pane || pane.closest('[hidden], [data-ct-off]') || document.hidden) return;
      if (ctx) lastCtx = ctx;
      lastPane = pane;
      const hasStops = Array.from(w.stops.values()).some((s) => s.id !== w.id);
      if ((!w.id || (w.run && !coverage.active(w.run))) && !hasStops) return;
      w.wasHidden = false;
      const now = ctx?.now?.();
      if (w.id && (!w.run || coverage.active(w.run))) {
        const r = readerFor(w, w.id);
        r.next = 0;
        if (!r.request) readRun(w, w.id, now, false);
      }
      for (const s of w.stops.values()) {
        if (s.id === w.id) continue;
        const r = readerFor(w, s.id);
        r.next = 0;
        if (!r.request) readRun(w, s.id, now, false);
      }
    }
    function update(ctx, pane) {
      const w = current;
      if (!w || !pane) return;
      if (pane.closest('[hidden], [data-ct-off]') || document.hidden) {
        suspend();
        return;
      }
      if (w.wasHidden) {
        w.wasHidden = false;
        for (const r of w.reads.values()) r.next = 0;
      }
      const now = ctx.now();
      const elapsed = pane.querySelector('.audit-duration');
      if (elapsed && (!elapsed.dataset.runId || !w.id || elapsed.dataset.runId === w.id)) {
        const start = Number(elapsed.dataset.start);
        const end = elapsed.dataset.end ? Number(elapsed.dataset.end) : NaN;
        if (Number.isFinite(end)) elapsed.textContent = ctx.text.clockTook(Math.max(0, end - start) / 1000);
        else if (w.id && Number.isFinite(start)) elapsed.textContent = ctx.text.clockTook(Math.max(0, now - start) / 1000);
      }
      lastCtx = ctx;
      lastPane = pane;
      for (const s of w.stops.values()) {
        if (s.id !== w.id && now >= readerFor(w, s.id).next) readRun(w, s.id, now, false);
      }
      if (!w.id || (w.run && !coverage.active(w.run))) return;
      paintAge(ctx, pane, w, now);
      if (now >= readerFor(w, w.id).next) readRun(w, w.id, now, false);
    }
    return {
      observe, update, suspend, detach, resume,
      check: () => current?.id && readRun(current, current.id, nowOf(), false),
      stopRequested, stopFailed, isStopping,
      error: () => current?.error || '',
      paint: (ctx, pane) => {
        if (!current || !pane || !current.id || (current.run && !coverage.active(current.run))) return;
        paintAge(ctx, pane, current, nowOf(ctx));
      },
    };
  }

  function tick(ctx, box) {
    const ms = Math.max(0, ctx.now() - Number(box.dataset.wait));
    box.querySelector('.sh-audit-elapsed').textContent = ctx.text.clockTook(ms / 1000);
    box.lastElementChild.hidden = box.dataset.sending === 'true' || ms < 5 * 60 * 1000;
  }

  function waiting(ctx, map, repo, redraw, checkAction) {
    const s = map.get(repo), h = ctx.h;
    const box = h('div', 'sh-audit-wait');
    box.dataset.wait = String(s.at);
    box.dataset.sending = String(s.state === 'sending');
    const label = s.state === 'sending' ? 'Starting…' : s.state === 'unknown'
      ? 'The audit may have started.' : 'Started. Waiting for progress.';
    const note = ctx.text.fill(h('span'), [label, s.text].filter(Boolean).join(' '), null, new Set(), 'notes');
    note.setAttribute('role', 'status');
    const check = h('button', 'btn btn-quiet', 'Check status');
    check.type = 'button';
    check.onclick = () => {
      window.CT_OVERLAYS.refreshHeals(repo);
      if (s.runId && checkAction) checkAction(repo);
    };
    const release = h('button', 'btn btn-quiet', 'I verified that no audit is active');
    release.type = 'button';
    release.onclick = () => {
      if (map.get(repo) !== s) return;
      map.delete(repo);
      redraw();
    };
    box.append(note, h('span', 'sh-audit-elapsed'), h('span', 'audit-age'), check, release);
    tick(ctx, box);
    return box;
  }

  let confirmSeq = 0;

  // Keep the button and its label in place. The question goes below the row.
  function confirm(ctx, ui, b, bar, details, go, stop = false, opts = {}) {
    const h = ctx.h, key = b.dataset.focus, prepare = typeof opts.prepare === 'function' ? opts.prepare : null;
    const label = opts.label || b.textContent || 'Run';
    const previewApi = window.DASH_APP.auditPreview;
    const question = h('div', 'sh-audit-confirm');
    const note = h('span');
    note.setAttribute('role', 'status');
    const cancel = h('button', 'btn btn-quiet', 'Cancel');
    cancel.type = 'button';
    question.append(note, cancel);
    bar.append(question);
    b.dataset.guard = stop ? 'final' : 'spend';
    b.classList.add(stop ? 'btn-final' : 'btn-cost');
    const questionFor = btn => btn.closest('.vfy-scanlive, .vfy-scanbar, .sh-unjudged-item')?.querySelector('.sh-audit-confirm');
    const liveBtnFor = () => {
      for (const btn of document.querySelectorAll('[data-guard]')) {
        if (btn.dataset.focus === key && btn.isConnected) return btn;
      }
      return b;
    };
    const cleanup = (st) => {
      if (!st) return;
      if (st.timer) { window.clearTimeout(st.timer); st.timer = null; }
      if (st.controller) { st.controller.abort(); st.controller = null; }
    };
    const reset = (btn, box) => {
      if (ui.auditConfirm?.key === key) {
        cleanup(ui.auditConfirm);
        ui.auditConfirm = null;
      }
      if (btn) btn.setAttribute('aria-pressed', 'false');
      if (box) box.hidden = true;
    };
    // Snapshot patches can keep the live controls and discard the ones being drawn.
    const resetLive = () => {
      const prev = ui.auditConfirm;
      if (prev?.key === key) cleanup(prev);
      ui.auditConfirm = null;
      for (const btn of document.querySelectorAll('[data-guard][aria-pressed="true"]')) {
        if (btn.dataset.focus === key) reset(btn, questionFor(btn));
      }
    };
    const makeCancel = (box) => {
      const c = h('button', 'btn btn-quiet', 'Cancel');
      c.type = 'button';
      c.onclick = (e) => {
        const curBox = e.currentTarget.closest('.sh-audit-confirm') || box;
        const btn = curBox?.parentElement?.querySelector('[data-guard]') || liveBtnFor();
        reset(btn, curBox);
        ctx.focusQuiet(btn);
      };
      return c;
    };
    const paint = (st, btn, box) => {
      if (!box) return;
      if (btn) btn.setAttribute('aria-pressed', 'true');
      box.hidden = false;
      if (prepare && previewApi) {
        previewApi.render(ctx, box, st, { label, cancelBtn: makeCancel(box) });
        return;
      }
      const n = h('span');
      n.setAttribute('role', 'status');
      ctx.text.fill(n, stop ? 'Select Stop again to stop this audit.'
        : `${st.value}. Each batch may cost money. Select the same button again to confirm.`, null, new Set(), 'notes');
      const active = document.activeElement;
      const hadCancelFocus = Boolean(active && box.contains(active) && active.tagName === 'BUTTON');
      const nextCancel = makeCancel(box);
      box.replaceChildren(n, nextCancel);
      if (hadCancelFocus) ctx.focusQuiet(nextCancel);
    };
    const show = (value, btn, box) => {
      if (ui.auditConfirm?.key !== key) ui.auditConfirm?.reset();
      const st = { key, value, phase: 'ready', reset: resetLive };
      ui.auditConfirm = st;
      paint(st, btn, box);
    };
    const startPreview = (value, btn, box) => {
      if (ui.auditConfirm) ui.auditConfirm.reset();
      const controller = new window.AbortController();
      const token = ++confirmSeq;
      const st = {
        key, value, token, phase: 'loading', startedAt: ctx.now(), elapsedSec: 0,
        preview: null, error: '', controller, timer: null, reset: resetLive,
      };
      ui.auditConfirm = st;
      paint(st, btn, box);
      const scheduleTick = () => {
        st.timer = window.setTimeout(() => {
          if (ui.auditConfirm !== st || st.phase !== 'loading') { st.timer = null; return; }
          st.elapsedSec = Math.max(0, Math.floor((ctx.now() - st.startedAt) / 1000));
          const liveBtn = liveBtnFor();
          const liveBox = questionFor(liveBtn);
          if (liveBox) {
            const s = liveBox.querySelector('.sh-audit-preview-status');
            if (s) s.textContent = `Preparing preview… · ${st.value} · ${st.elapsedSec} s`;
          }
          scheduleTick();
        }, 1000);
      };
      scheduleTick();
      let req;
      try {
        req = Promise.resolve(prepare({ signal: controller.signal }));
      } catch (err) {
        req = Promise.reject(err);
      }
      req.then((pv) => {
        if (ui.auditConfirm !== st || st.token !== token) return;
        if (st.timer) { window.clearTimeout(st.timer); st.timer = null; }
        st.controller = null;
        const head = opts.currentHead?.();
        if (value !== details()) {
          resetLive();
          return;
        }
        if (head && pv?.commit && pv.commit !== head) {
          st.phase = 'error';
          st.error = 'HEAD changed while preparing preview.';
        } else {
          st.phase = 'ready';
          st.preview = pv;
        }
        const liveBtn = liveBtnFor();
        paint(st, liveBtn, questionFor(liveBtn) || box);
      }).catch((err) => {
        if (err?.name === 'AbortError' || ui.auditConfirm !== st || st.token !== token) return;
        if (st.timer) { window.clearTimeout(st.timer); st.timer = null; }
        st.controller = null;
        st.phase = 'error';
        st.error = err?.message || 'Cannot prepare preview.';
        const liveBtn = liveBtnFor();
        paint(st, liveBtn, questionFor(liveBtn) || box);
      });
    };
    const cur = ui.auditConfirm;
    if (cur?.key === key && cur.value === details()) {
      const head = opts.currentHead?.();
      if (cur.phase === 'ready' && head && cur.preview?.commit && cur.preview.commit !== head) {
        reset(b, question);
      } else {
        paint(cur, b, question);
      }
    } else {
      reset(b, question);
    }
    question.onkeydown = (e) => {
      if (e.key !== 'Escape') return;
      e.preventDefault();
      const box = e.currentTarget;
      const btn = box.parentElement?.querySelector('[data-guard]') || liveBtnFor();
      reset(btn, box);
      ctx.focusQuiet(btn);
    };
    b.onkeydown = (e) => {
      if (e.key !== 'Escape' || ui.auditConfirm?.key !== key) return;
      e.preventDefault();
      resetLive();
      ctx.focusQuiet(e.currentTarget);
    };
    cancel.onclick = e => {
      const box = e.currentTarget.parentElement;
      const btn = box.parentElement.querySelector('[data-guard]');
      reset(btn, box);
      ctx.focusQuiet(btn);
    };
    b.onclick = (e) => {
      const btn = e.currentTarget;
      if (!btn.isConnected || btn.disabled) return;
      const box = questionFor(btn);
      const value = details();
      const st = ui.auditConfirm;
      if (!prepare) {
        if (st?.key !== key || st.value !== value) {
          show(value, btn, box);
          return;
        }
        reset(btn, box);
        go(btn);
        return;
      }
      if (st?.key !== key || st.value !== value || st.phase === 'error') {
        startPreview(value, btn, box);
        return;
      }
      if (st.phase === 'loading') return;
      const head = opts.currentHead?.();
      if (head && st.preview?.commit && st.preview.commit !== head) {
        startPreview(value, btn, box);
        return;
      }
      const pv = st.preview;
      reset(btn, box);
      go(btn, pv);
    };
  }

  function jump(ctx, selector) {
    const b = ctx.h('button', 'btn btn-quiet', 'View findings');
    b.type = 'button';
    b.onclick = (e) => e.currentTarget.closest('.sh-pane').querySelector(selector)?.scrollIntoView?.({ block: 'start' });
    return b;
  }
  return { begin, answer, waiting, tick, confirm, jump, watch, endedRun, resolveSource, recordScopedResult, acceptsStore, summaryOf, isLostReply, isWaiting };
})();
