// SPDX-License-Identifier: Apache-2.0
// Code audit mutation handlers and ACT_FEEDBACK wiring for the Code Audits hub.
// Loaded right after parts/heals-audit-watch.js and before parts/heals-codeaudit.js (panels/index.js).
window.DASH_APP.part('heals-audit-actions', (ctxObj) => {
  'use strict';
  const {
    inst, RUN_ID, isObj, normalizeSsot, cardFileInfo, buildFileArgs,
    groupBatchByScan, parseRef, fmtRef, parseFileResult, formatRunNote, validateArea,
    validateDismissReason, localFor, draftKey, draftOf, filePrio, redrawNow, snapAuditsSig, savedChainOf, savedSkepticOf,
  } = ctxObj;

  const pfx = () => inst.cfg.prefix;
  const runFbKey = (repo, runId) => (runId ? `${pfx()}-audit:${repo}:stop:${runId}` : `${pfx()}-audit:${repo}:start`);
  const runFocus = (repo, runId) => (runId ? `${pfx()}-stop:${repo}:${runId}` : `${pfx()}-run:${repo}`);
  const batchFbKey = (repo) => `${pfx()}-file-batch:${repo}`;
  const batchFocus = (repo) => `${pfx()}-file-batch:${repo}`;
  const fileFbKey = (repo, pairId, mode) => `${pfx()}-file:${repo}:${pairId}:${mode}`;
  const fileFocus = (repo, pairId, mode) => `${pfx()}-file-${mode}:${repo}:${pairId}`;
  const dismissFbKey = (repo, pairId) => `${pfx()}-dismiss:${repo}:${pairId}`;
  const dismissFocus = (repo, pairId) => `${pfx()}-dismiss:${repo}:${pairId}`;
  const restoreFbKey = (repo, pairId, legacy = false) => `${pfx()}-restore:${repo}:${legacy ? 'legacy:' : ''}${pairId}`;
  const restoreFocus = (repo, pairId, legacy = false) => `${pfx()}-restore:${repo}:${legacy ? 'legacy:' : ''}${pairId}`;

  const selSig = (ids) => ids.slice().sort().join(',');

  function postControl(action, args, repo) {
    const { S } = inst.deps;
    return S.ctx.post('control', { action, args, repo })
      .then((res) => window.DASH_APP.textOrStatus(res).then((t) => {
        const raw = String(t).trim();
        return { ok: res.ok, status: res.status, raw, text: raw || `the build machine answered ${res.status}` };
      }), (e) => ({ ok: false, status: 0, raw: '', localError: e?.localError, text: e?.localError || window.DASH_APP.NO_ANSWER }));
  }

  function markFiled(repo, pairId, ref) {
    const { S } = inst.deps;
    localFor(inst, repo).filed.set(pairId, { ref: parseRef(ref), at: new Date(S.ctx.now()).toISOString() });
    if (inst.ui.repo === repo) inst.ui.checked.delete(pairId);
    inst.ui.drafts.delete(draftKey(repo, pairId));
  }

  function startFb(opts) {
    const af = window.ACT_FEEDBACK;
    if (!af) return null;
    const onShow = () => window.DASH_APP.openAuditPane(inst.cfg.key, opts.repo, inst.deps.S);
    return af.start({
      page: inst.cfg.title, dest: 'selfheals', sub: 'audits',
      onShow,
      onDraw: () => redrawNow(inst),
      ...opts,
      ...(opts.onDraw ? { onDraw: opts.onDraw } : {}),
    });
  }

  function failLocal(opts, reason) {
    const ctrl = startFb(opts);
    if (ctrl) ctrl.fail({ reason });
    else if (typeof inst.deps.S?.ctx?.redraw === 'function') redrawNow(inst);
  }

  // Clear finished start feedback once the run appears running/queued so Stop is never overwritten.
  function clearFinishedStart(repo) {
    const af = window.ACT_FEEDBACK;
    if (!af) return;
    const k = runFbKey(repo, null);
    const st = af.stateOf?.(k);
    if (st && st.phase !== 'run') af.clear(k);
  }

  function clearIdleBatchIfChanged(repo, selIds) {
    const af = window.ACT_FEEDBACK;
    if (!af) return;
    const k = batchFbKey(repo);
    const st = af.stateOf?.(k);
    const lateOk = inst.ui.batches.get(repo)?.phase === 'ok' && !selIds.length;
    if (st && st.phase !== 'run' && !(st.phase === 'ok' && !selIds.length) && !lateOk && inst.ui.batchTarget !== selSig(selIds)) {
      af.clear(k);
      inst.ui.batchTarget = null;
    }
  }

  function clearIdleBatch(repo) {
    const af = window.ACT_FEEDBACK;
    const k = batchFbKey(repo);
    const st = af?.stateOf?.(k);
    if (st && st.phase !== 'run') {
      af.clear(k);
      inst.ui.batchTarget = null;
    }
  }

  function rowFbState(li, repo, pairId, repoUrl) {
    const af = window.ACT_FEEDBACK;
    if (!af) return null;
    const k = batchFbKey(repo);
    const st = af.stateOf?.(k);
    if (!st || !st.hasRows || !st.items.includes(pairId)) return null;
    return af.rowState(li, k, pairId, '', repoUrl, false);
  }

  // Read confirmed filing marks for a code audit item from the live snapshot (run.filed[cardN] or data.filed[]).
  // run.filed is keyed by String(cardN) (conveyor/lib/codeaudit.sh), so verify data.run.id matches info.scanId first.
  function liveAuditRef(repo, pairId, infoByPair) {
    const { S } = inst.deps;
    const x = S.m?.lists?.find((l) => l.repo === repo);
    if (!x) return null;
    const data = normalizeSsot(x[inst.cfg.key]);
    const info = infoByPair.get(pairId);
    if (info && info.scanId && info.cardN !== null && data.run && data.run.id === info.scanId
      && data.run.filed && typeof data.run.filed === 'object') {
      const ref = data.run.filed[String(info.cardN)];
      if (typeof ref === 'string' && ref.trim()) return { state: 'filed', ref: fmtRef(ref) };
    }
    const hit = data.filed.find((f) => f.pairId === pairId);
    if (hit) {
      const v = hit.filedIssue;
      const ref = typeof v === 'number' ? `#${v}` : (typeof v === 'string' && v.trim() ? fmtRef(v) : '');
      return { state: 'filed', ref };
    }
    return null;
  }

  const MODEL_RX = /^[A-Za-z0-9][A-Za-z0-9._:/@[\]-]{0,191}$/;
  const mp = () => window.DASH_APP.use('model-picker');

  // ---- mutations ----
  function buildStartArgs(repo) {
    const { S } = inst.deps;
    let args = [];
    const area = validateArea(inst, inst.ui.areas.get(repo) || '');
    if (!area.ok) return { ok: false, error: area.error };
    if (area.area) args = ['--area', area.area];
    const rows = inst.ui.modelDrafts.get(repo);
    if (Array.isArray(rows) && rows.length) {
      const built = mp().chainArgs(rows, MODEL_RX);
      if (!built.ok) return { ok: false, error: built.error };
      args = args.concat(built.args);
    }
    if (inst.ui.skepticDrafts.has(repo)) {
      const snapX = S.m?.lists?.find((l) => l.repo === repo);
      const sk = mp().skepticArgs(inst.ui.skepticDrafts.get(repo), Boolean(savedSkepticOf(inst, snapX)), MODEL_RX);
      if (!sk.ok) return { ok: false, error: sk.error };
      args = args.concat(sk.args);
    }
    return { ok: true, args };
  }

  function prepareRun(repo, { signal } = {}) {
    const built = buildStartArgs(repo);
    if (!built.ok) return Promise.reject(new Error(built.error));
    const api = window.DASH_APP.auditPreview;
    return api.fetchPreview(api.paramsFromArgs(repo, pfx(), built.args), signal);
  }

  function runOrStop(repo, runId, btn, retry = null, resume = null, previewId = null) {
    if (resume && (inst.ui.busy || inst.ui.cur?.repo !== repo ||
      inst.ui.cur.data.run?.id !== resume || !inst.ui.cur.data.run.canContinue)) return;
    const { S } = inst.deps;
    const stop = Boolean(runId && RUN_ID.test(runId));
    const fbKey = runFbKey(repo, stop ? runId : null);
    const focus = runFocus(repo, stop ? runId : null);
    const fbOpts = {
      key: fbKey, focus, btn, repo,
      running: stop ? 'Stopping' : 'Starting',
      done: stop ? 'Audit stopped' : 'Audit started',
    };
    let args = stop ? [runId] : resume ? ['--continue', resume] : [];
    if (!stop && inst.ui.started.has(repo)) return;
    if (retry) {
      const built = mp().chainArgs([retry.row], MODEL_RX);
      if (!built.ok) { failLocal(fbOpts, `Not started: ${built.error}`); return; }
      args = ['--retry', resume, ...built.args, ...retry.ids];
    } else if (!stop && !resume) {
      const built = buildStartArgs(repo);
      if (!built.ok) { failLocal(fbOpts, `Not started: ${built.error}`); return; }
      args = previewId ? ['--preview-id', previewId, ...built.args] : built.args;
    }
    const prevId = inst.ui.cur && inst.ui.cur.repo === repo && inst.ui.cur.data.run ? inst.ui.cur.data.run.id : null;
    const ctrl = startFb(fbOpts);
    if (window.ACT_FEEDBACK && !ctrl) return;
    const start = window.DASH_APP.auditStart;
    const pending = stop ? null : start.begin(inst.ui.started, repo, prevId, S.ctx.now());
    inst.ui.busy = stop;
    redrawNow(inst);
    postControl(stop ? `${pfx()}-audit-stop` : `${pfx()}-audit`, args, repo).then((res) => {
      if (stop) inst.ui.busy = false;
      if (res.ok) {
        const msg = formatRunNote(inst, res.raw, stop);
        if (pending) start.answer(pending, res.raw, false, S.ctx.now());
        if (stop) {
          inst.progress?.stopRequested?.(repo, runId, ctrl, msg);
          redrawNow(inst);
          return;
        }
        ctrl?.ok({ note: msg });
      } else if (start.isLostReply(res) && (pending || stop)) {
        if (pending) {
          const reason = res.localError || (res.status ? res.text : 'The Board received no reply. Check status before starting again.');
          start.answer(pending, reason, true, S.ctx.now());
          ctrl?.lost({ msg: reason });
        } else {
          const detail = (res.localError || (res.status ? res.text : 'No answer came back')).replace(/[.!?]+$/, '');
          inst.progress?.stopRequested?.(repo, runId, ctrl, 'Stop confirmed.', {
            unconfirmed: true,
            lostMsg: `${detail}. Checking status; the stop may still be taking effect.`,
          });
          redrawNow(inst);
        }
      } else {
        if (pending) inst.ui.started.delete(repo);
        if (stop) inst.progress?.stopFailed?.(repo, runId);
        const reason = res.localError || `${stop ? 'Not stopped' : 'Not started'}: ${S.ctx.refusal(res.text)}`;
        ctrl?.fail({ reason });
      }
      // Feedback already redraws this scanner on success, loss and refusal.
      if (!ctrl) redrawNow(inst);
    });
  }

  function fileOne(repo, pairId, mode, btn) {
    const { S } = inst.deps;
    const cur = inst.ui.cur && inst.ui.cur.repo === repo ? inst.ui.cur : null;
    const item = cur && cur.data.open.find((x) => x.pairId === pairId);
    if (!item || (mode === 'queue' && item.forceHeld)) return;
    const fbOpts = {
      key: fileFbKey(repo, pairId, mode),
      focus: fileFocus(repo, pairId, mode),
      btn, repo,
      running: 'Filing',
      done: mode === 'held' ? 'Filed held' : 'Filed',
      onRetry: () => fileOne(repo, pairId, mode, null),
    };
    const info = cardFileInfo(item, cur.data.run);
    if (!info.canFile) { failLocal(fbOpts, 'Not filed: this finding has no audit run card number.'); return; }
    const d = draftOf(inst, repo, item, info);
    const { prio, auto } = filePrio(inst, item, d);
    const built = buildFileArgs(inst, info.scanId, [{ ...info, title: d.title, body: d.body, auto }], { prio, mode });
    if (!built.ok) { failLocal(fbOpts, `Not filed: ${built.error}`); return; }
    const ctrl = startFb(fbOpts);
    if (window.ACT_FEEDBACK && !ctrl) return;
    inst.ui.busy = true;
    redrawNow(inst);
    postControl(`${pfx()}-file`, built.args, repo).then((res) => {
      inst.ui.busy = false;
      const parsed = parseFileResult(res.text, res.ok, [info.cardN]);
      const filed = res.ok || parsed.filedNs.includes(info.cardN);
      if (filed) {
        markFiled(repo, item.pairId, parsed.refs.get(info.cardN));
        inst.nav.refresh(repo);
      }
      if (res.ok) {
        ctrl?.ok({ count: 1, note: parsed.filedSummary || parsed.summary || res.text });
      } else if (parsed.queueWarn) {
        const msg = `${parsed.filedSummary ? `${parsed.filedSummary}. ` : ''}${parsed.errorText}`;
        ctrl?.fail({ taken: true, takenTitle: 'Filed, not queued', reason: msg, forceToast: true });
      } else {
        ctrl?.fail({ reason: res.localError || `Not filed: ${S.ctx.refusal(parsed.errorText)}` });
      }
      S.ctx.redraw();
    });
  }

  const AB = () => window.DASH_APP.auditBatch;
  const BATCH_POLL_MAX = 60;
  const BATCH_READ_TIMEOUT_MS = 30000;
  let activePoller = null;
  let activeRetry = null;

  function stopPoller(batch) {
    if (activePoller && (!batch || activePoller.batch === batch)) {
      window.clearTimeout(activePoller.timer);
      activePoller.ctrl.abort();
      activePoller = null;
    }
  }

  function suspendBatch() {
    stopPoller(null);
    if (activeRetry) {
      for (const c of activeRetry.ctrls) { window.clearTimeout(c.timer); c.ctrl.abort(); }
      activeRetry = null;
      inst.ui.busy = false;
    }
  }

  function syncBatchTargetAfterMark(repo, wasMatched, batch) {
    if (!wasMatched || inst.ui.repo !== repo) return;
    const next = selSig(Array.from(inst.ui.checked));
    inst.ui.batchTarget = batch.phase === 'ok' ? (next || null) : next;
  }

  function applyProgressFiled(repo, batch, scanId, data, markNow = false) {
    const filed = data?.run?.id === scanId && isObj(data.run.filed) ? data.run.filed : null;
    if (!filed) return { valid: false, changed: false, added: 0 };
    const targetMatched = markNow && inst.ui.repo === repo && inst.ui.batchTarget !== null
      && inst.ui.batchTarget === selSig(Array.from(inst.ui.checked));
    let changed = false, added = 0;
    for (const pairId of batch.allIds) {
      const e = batch.entries.get(pairId);
      if (!e || e.scanId !== scanId || e.cardN === null) continue;
      const ref = filed[String(e.cardN)];
      if (typeof ref === 'string' && ref.trim()) {
        if (!batch.confirmed.has(pairId)) added += 1;
        if (AB().recordConfirmed(batch, pairId, fmtRef(ref), 'saved')) changed = true;
        if (markNow) markFiled(repo, pairId, ref);
      }
    }
    if (added && targetMatched) syncBatchTargetAfterMark(repo, true, batch);
    return { valid: true, changed, added };
  }

  function readAuditWithTimeout(repo, scanId, onTimeout) {
    const ctrl = new window.AbortController();
    const state = { ctrl, timedOut: false, timer: null };
    state.timer = window.setTimeout(() => {
      state.timedOut = true;
      ctrl.abort();
      if (onTimeout) onTimeout(state);
    }, BATCH_READ_TIMEOUT_MS);
    const promise = window.DASH_APP.readAudit({ repo, audit: pfx(), status: 'progress', id: scanId }, ctrl.signal)
      .finally(() => window.clearTimeout(state.timer));
    return { state, promise };
  }

  function reconcileProgress(repo, batch, scanIds) {
    const ctrls = [];
    const job = { batch, ctrls };
    activeRetry = job;
    const tasks = scanIds.map((scanId) => {
      const { state, promise } = readAuditWithTimeout(repo, scanId);
      ctrls.push(state);
      return promise.then((data) => {
        if (state.timedOut) return { ok: false, error: 'The action read timed out.' };
        if (state.ctrl.signal.aborted) return { ok: true, aborted: true };
        const applied = applyProgressFiled(repo, batch, scanId, data, true);
        return applied.valid ? { ok: true, added: applied.added } : { ok: false, error: 'No matching action record.' };
      }).catch((err) => {
        if (state.timedOut) return { ok: false, error: 'The action read timed out.' };
        if (state.ctrl.signal.aborted) return { ok: true, aborted: true };
        return { ok: false, error: err?.message || 'Status read failed.' };
      });
    });
    return Promise.all(tasks).then((results) => {
      if (activeRetry === job) activeRetry = null;
      if (results.some((r) => r.aborted)) return { aborted: true };
      const added = results.reduce((n, r) => n + (r.added || 0), 0);
      const bad = results.find((r) => !r.ok);
      return bad ? { ok: false, error: bad.error, added } : { ok: true, added };
    });
  }

  function readAuditLive(repo, pairId, infoByPair) {
    return liveAuditRef(repo, pairId, infoByPair);
  }

  function batchOutcome(batch) {
    const { plural } = inst.deps, ab = AB();
    const sum = ab.summarize(batch);
    const retryKeys = ab.outstandingIds(batch).filter((id) => batch.failed.has(id) || batch.unsent.has(id));
    const qErrs = ab.queueErrors(batch);
    const fErrs = ab.filingErrors(batch);
    const hasQueueErr = Boolean(sum.queueFailed || qErrs.length);
    const allClean = !retryKeys.length && !sum.pending && !hasQueueErr && !fErrs.length;
    const skip = batch.skippedUnfileable ? ` (${plural(batch.skippedUnfileable, 'finding', 'findings')} skipped: no card number)` : '';
    const skipText = skip.trim();
    const toastDetail = skipText ? `${batch.repo} · ${inst.cfg.title} ${skipText}` : `${batch.repo} · ${inst.cfg.title}`;
    return { sum, retryKeys, qErrs, fErrs, hasQueueErr, allClean, skip, toastDetail, refsObj: ab.refsObject(batch) };
  }

  function applyBatchOutcome(repo, batch, ctrl, forceToast = false, out = batchOutcome(batch)) {
    const { plural } = inst.deps, ab = AB();
    if (out.allClean) {
      batch.phase = 'ok';
      batch.readError = '';
      ctrl?.ok({ count: out.sum.confirmed, refs: out.refsObj, note: `${ab.refsLine(out.sum, plural)}${out.skip}`, detail: out.toastDetail });
    } else {
      batch.phase = out.sum.confirmed || out.hasQueueErr ? 'partial' : 'bad';
      const sumText = window.ACT_FEEDBACK?.rules?.summaryText(out.sum.confirmed, out.sum.failed, out.sum.unsent) || '';
      ctrl?.fail({
        reason: ab.failReason(batch, out.sum, plural, out.skip),
        taken: !out.retryKeys.length,
        takenTitle: out.hasQueueErr ? 'Filed, not queued' : 'Filed',
        forceToast: forceToast || out.hasQueueErr || !out.retryKeys.length,
        refs: out.refsObj,
        outcomes: ab.outcomesMap(batch),
        retryKeys: out.retryKeys,
        ...(out.skip ? { summary: `${sumText}${out.skip}` } : {}),
      });
    }
    return out;
  }

  function syncSettledBatch(repo, batch, { defer = false, forceToast = false } = {}) {
    if (!batch || batch.phase === 'run') return false;
    const out = batchOutcome(batch);
    batch.phase = out.allClean ? 'ok' : (out.sum.confirmed || out.hasQueueErr ? 'partial' : 'bad');
    if (out.allClean) batch.readError = '';
    const ctrl = batch.ctrl;
    const st = window.ACT_FEEDBACK?.stateOf?.(batchFbKey(repo));
    if (!ctrl || !st || st.phase !== 'bad') return false;
    const run = () => {
      if (inst.ui.batches.get(repo) !== batch || batch.phase === 'run') return;
      const curSt = window.ACT_FEEDBACK?.stateOf?.(batchFbKey(repo));
      if (!curSt || curSt.phase !== 'bad') return;
      applyBatchOutcome(repo, batch, ctrl, forceToast);
    };
    if (defer) window.queueMicrotask(run);
    else run();
    return true;
  }

  function syncBatchProgress(batch, ctrl) {
    if (!batch || !ctrl) return;
    const ab = AB(), sum = ab.summarize(batch);
    ctrl.progress({
      completed: sum.confirmed,
      refs: ab.refsObject(batch),
      outcomes: ab.outcomesMap(batch),
      progressNote: ab.progressNote(batch),
    });
  }

  function reconcileBatch(repo, markNow = false, { deferCtrl = false, syncCtrl = true } = {}) {
    const batch = inst.ui.batches.get(repo);
    if (!batch) return [];
    const targetMatched = inst.ui.repo === repo && inst.ui.batchTarget !== null
      && inst.ui.batchTarget === selSig(Array.from(inst.ui.checked));
    const added = AB().reconcileLive(batch, (pid) => readAuditLive(repo, pid, batch.entries));
    const shouldMark = markNow || (batch.phase !== 'run' && added.length > 0);
    if (shouldMark && added.length) {
      for (const pid of added) markFiled(repo, pid, batch.confirmed.get(pid)?.ref);
    }
    if (added.length && batch.phase === 'run' && batch.ctrl) {
      batch.readError = '';
      syncBatchProgress(batch, batch.ctrl);
    } else if (added.length && batch.phase !== 'run') {
      const out = batchOutcome(batch);
      batch.phase = out.allClean ? 'ok' : (out.sum.confirmed || out.hasQueueErr ? 'partial' : 'bad');
      if (out.allClean) batch.readError = '';
      syncBatchTargetAfterMark(repo, targetMatched, batch);
      if (syncCtrl) syncSettledBatch(repo, batch, { defer: deferCtrl });
    }
    return added;
  }

  function pollBatchProgress(repo, batch) {
    if (!batch.active || batch.phase !== 'run') return;
    window.CT_OVERLAYS?.refreshHeals?.(repo);
    const added = reconcileBatch(repo);
    if (added.length) redrawNow(inst);
    if (AB().outstandingIds(batch).length === 0) return;
    const activeG = batch.groups[batch.activeGroup];
    const scanId = activeG?.scanId;
    if (!scanId || typeof window.DASH_APP.readAudit !== 'function') return;
    const now = inst.deps.S.ctx.now();
    if (activePoller || batch.readAttempts >= BATCH_POLL_MAX || now < batch.nextReadAt) return;
    const { state, promise } = readAuditWithTimeout(repo, scanId, (s) => {
      if (activePoller !== s || !batch.active || batch.phase !== 'run') return;
      activePoller = null;
      batch.readBackoff = Math.min(30000, batch.readBackoff * 2);
      batch.nextReadAt = inst.deps.S.ctx.now() + batch.readBackoff;
      batch.readError = 'The action read timed out.';
      redrawNow(inst);
    });
    state.batch = batch;
    activePoller = state;
    batch.readAttempts += 1;
    promise.then((data) => {
      if (state.timedOut || state.ctrl.signal.aborted || !batch.active || batch.phase !== 'run') return;
      const applied = applyProgressFiled(repo, batch, scanId, data, false);
      if (!applied.valid) return;
      batch.readError = '';
      batch.readBackoff = 2000;
      if (applied.changed) {
        syncBatchProgress(batch, batch.ctrl);
        redrawNow(inst);
      }
    }).catch((err) => {
      if (state.timedOut || state.ctrl.signal.aborted || !batch.active || batch.phase !== 'run') return;
      batch.readBackoff = Math.min(30000, batch.readBackoff * 2);
      batch.nextReadAt = inst.deps.S.ctx.now() + batch.readBackoff;
      batch.readError = err?.message || 'Status read failed.';
      redrawNow(inst);
    }).finally(() => {
      if (activePoller === state) activePoller = null;
    });
  }

  function batchReceiptEl(x) {
    const batch = inst.ui.batches.get(x.repo);
    if (!batch || batch.dismissed) return null;
    const { S, h, plural } = inst.deps, ab = AB(), sum = ab.summarize(batch);
    const qErrs = ab.queueErrors(batch), fErrs = ab.filingErrors(batch);
    const sec = h('section', 'sh-ssot-receipt');
    sec.dataset.key = 'batch-receipt';
    sec.setAttribute('aria-label', 'Batch filing receipt');
    const head = h('div', 'sh-ssot-receipt-head');
    const chipInfo = batch.phase === 'run' ? ['Filing', 'info']
      : batch.phase === 'ok' ? (sum.held === sum.confirmed ? ['Held', 'info'] : sum.queued === sum.confirmed ? ['Queued', 'ok'] : ['Filed', 'ok'])
      : (sum.queueFailed || qErrs.length) && !sum.failed && !sum.unsent && !fErrs.length ? ['Not queued', 'warn']
      : sum.confirmed ? ['Partial', 'warn'] : ['Failed', 'bad'];
    head.append(S.ctx.chip(chipInfo[0], chipInfo[1]));
    const sumEl = h('span', 'sh-ssot-receipt-sum', ab.headline(batch, sum, plural));
    sumEl.setAttribute('role', 'status');
    head.append(sumEl);
    if (batch.phase !== 'run') {
      const close = h('button', 'btn btn-quiet sh-ssot-receipt-close', 'Dismiss');
      close.type = 'button';
      close.addEventListener('click', () => { batch.dismissed = true; redrawNow(inst); });
      head.append(close);
    }
    sec.append(head);
    if (batch.phase === 'run' && sum.total > 0 && sum.confirmed > 0) {
      const bar = h('div', 'mk-bar'), fill = h('i');
      fill.style.width = `${Math.max(0, Math.min(100, (100 * sum.confirmed) / sum.total))}%`;
      bar.append(fill);
      sec.append(bar);
    }
    if (sum.cards.length) {
      const ul = h('ul', 'sh-ssot-receipt-cards');
      const linkForRef = window.ACT_FEEDBACK_DOM?.linkForRef;
      const badge = { queued: ['Queued', 'ok'], held: ['Held', 'info'], saved: ['Saved', 'quiet'], 'queue-failed': ['Not queued', 'warn'] };
      for (const c of sum.cards) {
        const li = h('li', 'sh-ssot-receipt-card');
        if (c.ref && linkForRef) li.append(linkForRef(c.ref, x.repoUrl, c.url));
        else if (c.ref) li.append(h('span', null, c.ref));
        li.append(h('span', 'sh-hint', plural(c.count, 'finding', 'findings')));
        const [lbl, tone] = badge[c.status] || badge.saved;
        li.append(S.ctx.chip(lbl, tone));
        ul.append(li);
      }
      sec.append(ul);
    }
    if (qErrs.length) {
      const p = h('p', 'af-why sh-ssot-receipt-err');
      p.setAttribute('role', 'alert');
      window.DASH_APP.text.fill(p, `Queue failure: ${qErrs.join('; ')}`, null, new Set(), 'notes');
      sec.append(p);
    }
    if (fErrs.length) {
      const p = h('p', 'af-why sh-ssot-receipt-err');
      p.setAttribute('role', 'alert');
      window.DASH_APP.text.fill(p, `Filing failure: ${fErrs.join('; ')}`, null, new Set(), 'notes');
      sec.append(p);
    }
    if (batch.readError) {
      const p = h('p', 'sh-hint sh-ssot-receipt-err');
      p.setAttribute('role', batch.phase === 'run' ? 'status' : 'alert');
      window.DASH_APP.text.fill(p, `Live status unavailable. ${batch.readError}`, null, new Set(), 'notes');
      sec.append(p);
    }
    return sec;
  }

  function runBatchGroups(repo, prepared, batch, ctrl) {
    const ab = AB();
    const step = (idx) => {
      if (idx >= prepared.length) return Promise.resolve();
      const g = prepared[idx];
      batch.activeGroup = idx;
      reconcileBatch(repo);
      const pending = g.entries.filter((e) => !batch.confirmed.has(e.item.pairId));
      if (!pending.length) return step(idx + 1);
      let args = g.args;
      if (pending.length < g.entries.length) {
        const rebuilt = buildFileArgs(inst, g.scanId, pending, { prio: g.prio, mode: g.mode, batch: true });
        if (!rebuilt.ok) {
          const msg = `Not filed: ${rebuilt.error}`;
          for (const e of pending) ab.recordFailed(batch, e.item.pairId, msg);
          for (const restG of prepared.slice(idx + 1)) for (const e of restG.entries) ab.recordUnsent(batch, e.item.pairId);
          return Promise.resolve();
        }
        args = rebuilt.args;
      }
      syncBatchProgress(batch, ctrl);
      redrawNow(inst);
      return postControl(`${pfx()}-file`, args, repo).then((res) => {
        reconcileBatch(repo);
        const parsed = parseFileResult(res.text, res.ok, pending.map((e) => e.cardN));
        const byN = new Map(pending.map((e) => [e.cardN, e]));
        const beforeSet = new Set(parsed.beforeNs || []);
        const lostSet = new Set(parsed.recordLostNs || []);
        const qSet = parsed.queueFailedRefs || new Set();
        const qByRef = parsed.queueErrorByRef || new Map();
        const qErrText = parsed.queueWarn ? (parsed.queueErrorText || parsed.errorText) : '';
        const fErrText = res.localError || inst.deps.S.ctx.refusal(
          parsed.fileErrorText || (res.ok || parsed.queueWarn
            ? 'Missing filing references. Check the audit before retrying.'
            : parsed.errorText),
        );
        const matchedQRefs = new Set();
        parsed.filedNs.forEach((n) => {
          const e = byN.get(n);
          if (!e) return;
          const rawRef = parsed.refs.get(n);
          const ref = fmtRef(rawRef);
          const qFailed = parsed.queueWarn && (qSet.has(ref) || !qSet.size);
          if (qFailed && qSet.has(ref)) matchedQRefs.add(ref);
          const status = qFailed ? 'queue-failed'
            : (beforeSet.has(n) || lostSet.has(n)) ? 'saved'
            : g.mode === 'held' ? 'held'
            : 'queued';
          const reason = qFailed ? (qByRef.get(ref) || qErrText) : '';
          ab.recordConfirmed(batch, e.item.pairId, ref, status, reason ? { reason } : {});
          markFiled(repo, e.item.pairId, rawRef);
        });
        if (parsed.queueWarn) {
          const unmatched = qSet.size
            ? Array.from(qSet).filter((r) => !matchedQRefs.has(r)).map((r) => qByRef.get(r) || qErrText)
            : (parsed.filedNs.length ? [] : [qErrText]);
          for (const msg of unmatched) ab.recordExtraQueueError(batch, msg);
        }
        if (!res.ok || parsed.remainingNs.length) {
          const hasFileErr = Boolean(res.localError || parsed.fileErrorText || !parsed.queueWarn || parsed.remainingNs.length);
          if (hasFileErr && !parsed.remainingNs.length) ab.recordExtraFileError(batch, fErrText);
          parsed.remainingNs.forEach((n) => {
            const e = byN.get(n);
            if (e) ab.recordFailed(batch, e.item.pairId, fErrText);
          });
          prepared.slice(idx + 1).forEach((restG) => {
            restG.entries.forEach((e) => ab.recordUnsent(batch, e.item.pairId));
          });
          return;
        }
        return step(idx + 1);
      });
    };
    return step(0);
  }

  function finishBatch(repo, batch, ctrl, remainingSel, forceToast = false) {
    const { S } = inst.deps;
    batch.active = false;
    batch.activeGroup = -1;
    batch.readError = '';
    stopPoller(batch);
    for (const pid of batch.confirmed.keys()) markFiled(repo, pid, batch.confirmed.get(pid)?.ref);
    const out = batchOutcome(batch);
    if (out.sum.confirmed > 0) {
      inst.nav.refresh(repo);
      window.CT_OVERLAYS?.refreshHeals?.(repo);
    }
    inst.ui.busy = false;
    if (inst.ui.repo === repo) inst.ui.batchTarget = out.allClean ? (remainingSel() || null) : remainingSel();
    applyBatchOutcome(repo, batch, ctrl, forceToast, out);
    S.ctx.redraw();
  }

  function fileBatch(repo, btn, retryIds = null) {
    const cur = inst.ui.cur && inst.ui.cur.repo === repo ? inst.ui.cur : null;
    if (!cur || inst.ui.busy || cur.pending) return;
    const retrySet = Array.isArray(retryIds) && retryIds.length ? new Set(retryIds.map(String)) : null;
    const prevBatch = retrySet ? inst.ui.batches.get(repo) : null;
    if (prevBatch) {
      const snapAdded = reconcileBatch(repo, true, { syncCtrl: false });
      const scanIds = Array.from(new Set(
        prevBatch.allIds
          .filter((pid) => retrySet.has(pid) && !prevBatch.confirmed.has(pid))
          .map((pid) => prevBatch.entries.get(pid)?.scanId)
          .filter(Boolean),
      ));
      if (scanIds.length && typeof window.DASH_APP.readAudit === 'function') {
        inst.ui.busy = true;
        reconcileProgress(repo, prevBatch, scanIds).then((res) => {
          inst.ui.busy = false;
          if (res.aborted) return;
          if (inst.ui.batches.get(repo) !== prevBatch || inst.ui.cur?.repo !== repo || inst.ui.cur.pending) return;
          if (!res.ok) {
            const lateAdded = reconcileBatch(repo, true, { syncCtrl: false });
            const retryPending = prevBatch.allIds.some((pid) => retrySet.has(pid) && !prevBatch.confirmed.has(pid));
            if (prevBatch.phase === 'ok' || !retryPending) {
              prevBatch.readError = '';
              if (!syncSettledBatch(repo, prevBatch)) redrawNow(inst);
              return;
            }
            prevBatch.readError = `${res.error} Retry stopped so saved findings are not sent twice.`;
            if (!(snapAdded.length || res.added || lateAdded.length) || !syncSettledBatch(repo, prevBatch)) redrawNow(inst);
            return;
          }
          prevBatch.readError = '';
          runFileBatch(repo, btn, retrySet, prevBatch);
        });
        return;
      }
    }
    runFileBatch(repo, btn, retrySet, prevBatch);
  }

  function runFileBatch(repo, btn, retrySet, prevBatch) {
    const { plural } = inst.deps, ab = AB();
    const cur = inst.ui.cur && inst.ui.cur.repo === repo ? inst.ui.cur : null;
    if (!cur || inst.ui.busy || cur.pending) return;
    const chosenIds = Array.from(inst.ui.checked)
      .filter((id) => (!retrySet || retrySet.has(id)) && !prevBatch?.confirmed?.has(id));
    const chosen = chosenIds.map((id) => cur.identities.get(id)).filter(Boolean);
    const totals = () => {
      const b = inst.ui.batches.get(repo);
      return b ? ab.totalsText(ab.summarize(b), plural) : 'Filed';
    };
    const fbKey = batchFbKey(repo), focus = batchFocus(repo);
    const baseOpts = {
      key: fbKey, focus, btn, repo,
      retry: Boolean(retrySet),
      running: 'Filing',
      done: totals,
      itemNoun: ['finding', 'findings'],
      onRetry: (keys) => fileBatch(repo, null, keys),
    };
    const remainingSel = () => selSig(Array.from(inst.ui.checked));
    const currentSel = remainingSel();
    if (retrySet && prevBatch && !chosen.length) {
      const ctrl = startFb({ ...baseOpts, items: prevBatch.allIds, hasRows: true, realCountOnly: true, customOutcomes: true });
      finishBatch(repo, prevBatch, ctrl, remainingSel, true);
      return;
    }
    const { groups, unfileable } = groupBatchByScan(inst, chosen, cur.data.run, (item, info) => draftOf(inst, repo, item, info));
    if (!groups.length) {
      inst.ui.batchTarget = currentSel;
      failLocal(baseOpts, unfileable.length ? 'Not filed: selected findings have no audit run card numbers.' : 'No findings selected.');
      return;
    }
    const prepared = [];
    for (const g of groups) {
      // AUDIT_FILE_BODY allows 40 edited cards at three bytes per character.
      for (const entries of inst.deps.cards.wavesOf(g.entries, 40)) {
        const built = buildFileArgs(inst, g.scanId, entries, { prio: g.prio, mode: g.mode, batch: true });
        if (!built.ok) { inst.ui.batchTarget = currentSel; failLocal(baseOpts, `Not filed: ${built.error}`); return; }
        prepared.push({ scanId: g.scanId, prio: g.prio, mode: g.mode, entries, args: built.args });
      }
    }
    const allEntries = prepared.flatMap((g) => g.entries);
    const allIds = allEntries.map((e) => e.item.pairId);
    const entryMap = new Map(allEntries.map((e) => [e.item.pairId, e]));
    const batch = ab.create({ repo, groups: prepared, allIds, entries: entryMap, skippedUnfileable: unfileable.length, prev: prevBatch });
    inst.ui.batches.set(repo, batch);
    reconcileBatch(repo);
    const sumStart = ab.summarize(batch);
    const ctrl = startFb({
      ...baseOpts,
      items: batch.allIds,
      hasRows: true,
      realCountOnly: true,
      customOutcomes: true,
      progressNote: ab.progressNote(batch),
      readItem: (pid) => readAuditLive(repo, pid, batch.entries),
      poll: () => pollBatchProgress(repo, batch),
    });
    if (window.ACT_FEEDBACK && !ctrl) return;
    batch.ctrl = ctrl;
    inst.ui.batchTarget = currentSel;
    if (sumStart.confirmed > 0 || batch.groups.length > 1) syncBatchProgress(batch, ctrl);
    inst.ui.busy = true;
    redrawNow(inst);
    runBatchGroups(repo, prepared, batch, ctrl).then(() => {
      finishBatch(repo, batch, ctrl, remainingSel);
    });
  }

  function dismissFinding(repo, pairId, btn) {
    if (inst.ui.cur?.repo !== repo || !inst.ui.cur.data.open.some(f => f.pairId === pairId)) return;
    const { S } = inst.deps;
    const fbOpts = {
      key: dismissFbKey(repo, pairId),
      focus: dismissFocus(repo, pairId),
      btn, repo,
      running: 'Dismissing',
      done: 'Dismissed',
      onRetry: () => dismissFinding(repo, pairId, null),
    };
    if (!inst.cfg.pairId.test(pairId)) { failLocal(fbOpts, 'Not dismissed: invalid finding ID.'); return; }
    const k = draftKey(repo, pairId), v = validateDismissReason(inst, inst.ui.reasons.get(k) || '');
    if (!v.ok) { failLocal(fbOpts, `Not dismissed: ${v.error}`); return; }
    const ctrl = startFb(fbOpts);
    if (window.ACT_FEEDBACK && !ctrl) return;
    inst.ui.busy = true;
    redrawNow(inst);
    postControl(`${pfx()}-dismiss`, [pairId, '--why', v.why], repo).then((res) => {
      inst.ui.busy = false;
      if (res.ok) {
        inst.nav.refresh(repo);
        localFor(inst, repo).dismissed.set(pairId, { why: v.why, at: new Date(S.ctx.now()).toISOString() });
        localFor(inst, repo).restored.delete(pairId);
        inst.ui.checked.delete(pairId);
        inst.ui.reasons.delete(k);
        ctrl?.ok({ note: res.text });
      } else {
        ctrl?.fail({ reason: res.localError || `Not dismissed: ${S.ctx.refusal(res.text)}` });
      }
      S.ctx.redraw();
    });
  }

  function restoreFinding(repo, pairId, btn, legacy = false) {
    const { S } = inst.deps;
    const fbOpts = {
      key: restoreFbKey(repo, pairId, legacy),
      focus: restoreFocus(repo, pairId, legacy),
      btn, repo,
      running: 'Restoring',
      done: 'Restored',
      onRetry: () => restoreFinding(repo, pairId, null, legacy),
    };
    if (!inst.cfg.pairId.test(pairId)) { failLocal(fbOpts, 'Not restored: invalid finding ID.'); return; }
    const ctrl = startFb(fbOpts);
    if (window.ACT_FEEDBACK && !ctrl) return;
    inst.ui.busy = true;
    redrawNow(inst);
    const args = legacy ? [pairId, '--legacy'] : [pairId];
    postControl(`${pfx()}-restore`, args, repo).then((res) => {
      inst.ui.busy = false;
      if (res.ok) {
        if (!legacy) {
          localFor(inst, repo).dismissed.delete(pairId);
          localFor(inst, repo).restored.add(pairId);
        }
        inst.nav.refresh(repo);
        ctrl?.ok({ note: res.text });
      } else {
        ctrl?.fail({ reason: res.localError || `Not restored: ${S.ctx.refusal(res.text)}` });
      }
      S.ctx.redraw();
    });
  }

  function saveAuditDefault(repo, rows) {
    const { S } = inst.deps;
    const built = mp().chainArgs(rows, MODEL_RX);
    if (!built.ok) { inst.ui.modelNotes.set(repo, `Not saved: ${built.error}`); redrawNow(inst); return; }
    if (!built.args.length) { resetAuditDefault(repo); return; }
    const snapX = S.m?.lists?.find((l) => l.repo === repo);
    const savedSk = savedSkepticOf(inst, snapX);
    const hadSk = Boolean(savedSk);
    const skDraft = inst.ui.skepticDrafts.has(repo) ? inst.ui.skepticDrafts.get(repo) : null;
    const skBuilt = mp().skepticArgs(skDraft || savedSk, hadSk, MODEL_RX);
    if (!skBuilt.ok) { inst.ui.modelNotes.set(repo, `Not saved: ${skBuilt.error}`); redrawNow(inst); return; }
    const args = [inst.cfg.key, ...built.args, ...skBuilt.args];
    const sig = snapAuditsSig(inst, snapX);
    inst.ui.busy = true;
    inst.ui.modelNotes.set(repo, 'Saving default…');
    redrawNow(inst);
    postControl('control-audits', args, repo).then((res) => {
      inst.ui.busy = false;
      if (res.ok) {
        const [primary, ...fbs] = rows.map((r) => ({ cli: r.cli, model: r.model.trim(), effort: r.effort }));
        const nextChain = { model: primary, fallbacks: fbs };
        const effectiveSk = skDraft ? (skDraft.enabled ? skDraft : null) : savedSk;
        if (effectiveSk && effectiveSk.enabled) {
          nextChain.skeptic = { cli: effectiveSk.cli, model: effectiveSk.model.trim(), effort: effectiveSk.effort };
        }
        inst.ui.savedOverrides.set(repo, { chain: nextChain, sig, hasKey: true });
        inst.ui.modelDrafts.delete(repo);
        inst.ui.skepticDrafts.delete(repo);
        inst.ui.modelNotes.set(repo, `Saved default for ${inst.cfg.title}.`);
      } else {
        inst.ui.modelNotes.set(repo, `Not saved: ${res.localError || S.ctx.refusal(res.text)}`);
      }
      S.ctx.redraw();
    });
  }

  function resetAuditDefault(repo) {
    const { S } = inst.deps;
    const x = S.m?.lists?.find((l) => l.repo === repo);
    savedChainOf(inst, x); // drop any override superseded by a newer snapshot
    const ov = inst.ui.savedOverrides.get(repo);
    const defChain = isObj(x?.audits?.default) ? x.audits.default : null;
    const hasSaved = ov ? Boolean(ov.hasKey) : Boolean(isObj(x?.audits?.[inst.cfg.key]));
    if (!hasSaved) {
      inst.ui.modelDrafts.delete(repo);
      inst.ui.skepticDrafts.delete(repo);
      inst.ui.modelNotes.set(repo, defChain ? 'Using shared default audit model (set with control audits default).' : 'Using Tests model.');
      redrawNow(inst);
      return;
    }
    const sig = snapAuditsSig(inst, x);
    inst.ui.busy = true;
    inst.ui.modelNotes.set(repo, 'Clearing saved default…');
    redrawNow(inst);
    postControl('control-audits', [inst.cfg.key, '--reset'], repo).then((res) => {
      inst.ui.busy = false;
      if (res.ok) {
        inst.ui.savedOverrides.set(repo, { chain: defChain, sig, hasKey: false });
        inst.ui.modelDrafts.delete(repo);
        inst.ui.skepticDrafts.delete(repo);
        inst.ui.modelNotes.set(repo, defChain ? 'Reset to shared default audit model.' : 'Reset to Tests model.');
      } else {
        inst.ui.modelNotes.set(repo, `Not reset: ${res.localError || S.ctx.refusal(res.text)}`);
      }
      S.ctx.redraw();
    });
  }

  function retryUnjudged(repo, run, row, ids, btn) {
    if (!ids.length || !run?.id || !ids.every(id => inst.ui.cur?.data.unjudged.some(u => u.pairId === id))) return;
    runOrStop(repo, null, btn, { row, ids }, run.id);
  }

  function dismissUnjudged(repo, pairId) {
    const loc = localFor(inst, repo);
    if (!loc.unjudgedDismissed) loc.unjudgedDismissed = new Set();
    loc.unjudgedDismissed.add(pairId);
    redrawNow(inst);
  }

  return {
    MODEL_RX,
    runFbKey, runFocus, batchFbKey, batchFocus, fileFbKey, fileFocus, dismissFbKey, dismissFocus, restoreFbKey, restoreFocus,
    clearFinishedStart, clearIdleBatchIfChanged, clearIdleBatch, rowFbState, reconcileBatch, suspendBatch, batchReceiptEl,
    prepareRun, runOrStop, fileOne, fileBatch, dismissFinding, restoreFinding,
    saveAuditDefault, resetAuditDefault, retryUnjudged, dismissUnjudged,
  };
});
