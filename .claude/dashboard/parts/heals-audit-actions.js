// SPDX-License-Identifier: Apache-2.0
// Code audit mutation handlers and ACT_FEEDBACK wiring for the Code Audits hub.
// Loaded right before parts/heals-codeaudit.js (panels/index.js).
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
  function begin(map, repo, prevId) {
    const s = { prevId, at: Date.now(), state: 'sending' };
    map.set(repo, s);
    return s;
  }

  function answer(s, text, lost) {
    s.state = lost ? 'unknown' : 'started';
    const id = text.split('\n').pop().trim();
    s.runId = window.DASH_APP.auditRun.id.test(id) ? id : null;
    s.text = s.runId ? text.slice(0, text.lastIndexOf(id)).trim() : text;
    s.accepted = Date.now();
  }

  // Bridge the panel cache only for a confirmed action. The visible hub supplies the clock.
  function watch(audit, redraw) {
    let current;
    const projects = new Map();
    const coverage = window.DASH_APP.use('heals-coverage');
    function suspend() {
      current?.request?.abort();
    }
    function observe(repo, pending, snapshot) {
      if (current?.repo !== repo) {
        suspend();
        current = projects.get(repo);
      }
      const id = pending ? pending.runId : current?.id;
      if (!current || current.id !== id) {
        suspend();
        current = { repo, id, attempts: 0, next: 0, changed: pending?.accepted };
        projects.set(repo, current);
      }
      const w = current;
      const matching = id && snapshot?.id === id;
      const newer = !pending && w.run && snapshot && !matching && Date.parse(snapshot.start) > Date.parse(w.run.start);
      if (newer || (matching && !coverage.active(snapshot))) {
        w.id = undefined;
        w.run = null;
        suspend();
      } else if (matching && !coverage.stale(w.run, snapshot)) {
        w.run = snapshot;
      }
      const run = w.run || snapshot;
      if (run && (!pending || run.id === id)) {
        const signature = coverage.progressKey(run);
        if (signature !== w.signature) {
          w.signature = signature;
          w.changed = Date.now();
          w.error = '';
        }
      }
      return run;
    }
    async function check(w) {
      if (w.request || !w.id || (w.run && !coverage.active(w.run))) return;
      const request = w.request = new window.AbortController();
      w.next = Date.now() + (++w.attempts < 4 ? 1000 : 5000);
      const timer = window.setTimeout(() => {
        w.error = 'The action read timed out.';
        request.abort();
      }, 30000);
      try {
        const { run } = await window.DASH_APP.readAudit({ repo: w.repo, audit, status: 'progress', id: w.id }, request.signal);
        if (request.signal.aborted || current !== w) return;
        if (run?.id !== w.id || !coverage.knownState(run)) throw new Error('No matching action record.');
        w.error = '';
        if (coverage.stale(w.run, run) || coverage.progressKey(run) === w.signature) return;
        w.run = { ...run, awaitingResults: !coverage.active(run) };
      } catch (err) {
        if (!request.signal.aborted) w.error = err.message;
        return;
      } finally {
        window.clearTimeout(timer);
        w.request = null;
      }
      redraw();
      if (w.run?.awaitingResults) window.CT_OVERLAYS.refreshHeals(w.repo);
    }
    function update(ctx, pane) {
      const w = current;
      if (!w || !pane || pane.closest('[hidden], [data-ct-off]') || document.hidden) return;
      const age = pane.querySelector('.audit-age');
      if (!age) return;
      const now = ctx.now();
      const took = at => ctx.text.clockTook(Math.max(0, now - at) / 1000);
      const elapsed = pane.querySelector('.audit-duration');
      if (elapsed) elapsed.textContent = took(Number(elapsed.dataset.start));
      if (w.changed) {
        const error = w.error ? `Status unavailable. ${w.error}${/[.!?]$/.test(w.error) ? '' : '.'} ` : '';
        const message = `${error}No new progress reported for ${took(w.changed)}.`;
        age.replaceChildren();
        ctx.text.fill(age, message, null, new Set(), 'notes');
      }
      if (w.attempts < 16 && now >= w.next) check(w);
    }
    return { observe, update, suspend, check: () => check(current) };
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

  // Keep the button and its label in place. The question goes below the row.
  function confirm(ctx, ui, b, bar, details, go, stop = false) {
    const h = ctx.h, key = b.dataset.focus;
    const question = h('div', 'sh-audit-confirm');
    const note = h('span');
    note.setAttribute('role', 'status');
    const cancel = h('button', 'btn btn-quiet', 'Cancel');
    cancel.type = 'button';
    question.append(note, cancel);
    bar.append(question);
    b.dataset.guard = stop ? 'final' : 'spend';
    b.classList.add(stop ? 'btn-final' : 'btn-cost');
    const reset = (btn, box) => {
      if (ui.auditConfirm?.key === key) ui.auditConfirm = null;
      btn.setAttribute('aria-pressed', 'false');
      box.hidden = true;
    };
    const questionFor = btn => btn.closest('.vfy-scanlive, .vfy-scanbar, .sh-unjudged-item').querySelector('.sh-audit-confirm');
    // Snapshot patches can keep the live controls and discard the ones being drawn.
    const resetLive = () => {
      ui.auditConfirm = null;
      for (const btn of document.querySelectorAll('[data-guard][aria-pressed="true"]')) {
        if (btn.dataset.focus === key) reset(btn, questionFor(btn));
      }
    };
    const show = (value, btn, box) => {
      if (ui.auditConfirm?.key !== key) ui.auditConfirm?.reset();
      ui.auditConfirm = { key, value, reset: resetLive };
      btn.setAttribute('aria-pressed', 'true');
      box.hidden = false;
      box.firstElementChild.replaceChildren();
      ctx.text.fill(box.firstElementChild, stop ? 'Select Stop again to stop this audit.'
        : `${value}. Each batch may cost money. Select the same button again to confirm.`, null, new Set(), 'notes');
    };
    if (ui.auditConfirm?.key === key && ui.auditConfirm.value === details()) show(ui.auditConfirm.value, b, question);
    else reset(b, question);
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
      if (ui.auditConfirm?.key !== key || ui.auditConfirm.value !== value) {
        show(value, btn, box);
        return;
      }
      reset(btn, box);
      go(btn);
    };
  }

  function jump(ctx, selector) {
    const b = ctx.h('button', 'btn btn-quiet', 'View findings');
    b.type = 'button';
    b.onclick = (e) => e.currentTarget.closest('.sh-pane').querySelector(selector)?.scrollIntoView?.({ block: 'start' });
    return b;
  }
  return { begin, answer, waiting, tick, confirm, jump, watch };
})();

window.DASH_APP.part('heals-audit-actions', (ctxObj) => {
  'use strict';
  const {
    inst, RUN_ID, str, isObj, normalizeSsot, cardFileInfo, buildFileArgs,
    groupBatchByScan, parseFileResult, formatRunNote, validateArea,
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
  const restoreFbKey = (repo, pairId) => `${pfx()}-restore:${repo}:${pairId}`;
  const restoreFocus = (repo, pairId) => `${pfx()}-restore:${repo}:${pairId}`;

  const selSig = (ids) => ids.slice().sort().join(',');

  function postControl(action, args, repo) {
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

  function fmtRef(raw) {
    const parsed = parseRef(raw);
    if (typeof parsed === 'number') return `#${parsed}`;
    return parsed ? String(parsed) : '';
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
    if (st && st.phase !== 'run' && !(st.phase === 'ok' && !selIds.length) && inst.ui.batchTarget !== selSig(selIds)) {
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
  function runOrStop(repo, runId, btn, retry = null, resume = null) {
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
      const area = validateArea(inst, inst.ui.areas.get(repo) || '');
      if (!area.ok) { failLocal(fbOpts, `Not started: ${area.error}`); return; }
      if (area.area) args = ['--area', area.area];
      const rows = inst.ui.modelDrafts.get(repo);
      if (Array.isArray(rows) && rows.length) {
        const built = mp().chainArgs(rows, MODEL_RX);
        if (!built.ok) { failLocal(fbOpts, `Not started: ${built.error}`); return; }
        args = args.concat(built.args);
      }
      if (inst.ui.skepticDrafts.has(repo)) {
        const snapX = S.m?.lists?.find((l) => l.repo === repo);
        const sk = mp().skepticArgs(inst.ui.skepticDrafts.get(repo), Boolean(savedSkepticOf(inst, snapX)), MODEL_RX);
        if (!sk.ok) { failLocal(fbOpts, `Not started: ${sk.error}`); return; }
        args = args.concat(sk.args);
      }
    }
    const prevId = inst.ui.cur && inst.ui.cur.repo === repo && inst.ui.cur.data.run ? inst.ui.cur.data.run.id : null;
    const ctrl = startFb(fbOpts);
    if (window.ACT_FEEDBACK && !ctrl) return;
    const start = window.DASH_APP.auditStart;
    const pending = stop ? null : start.begin(inst.ui.started, repo, prevId);
    inst.ui.busy = stop;
    redrawNow(inst);
    postControl(stop ? `${pfx()}-audit-stop` : `${pfx()}-audit`, args, repo).then((res) => {
      if (stop) inst.ui.busy = false;
      if (res.ok) {
        const msg = formatRunNote(inst, res.raw, stop);
        if (pending) start.answer(pending, res.raw, false);
        ctrl?.ok({ note: msg });
      } else if (pending && !res.status && (!res.localError || /^No answer\b/.test(res.localError))) {
        const reason = res.localError || 'The Board received no reply. Check status before starting again.';
        start.answer(pending, reason, true);
        ctrl?.lost({ msg: reason });
      } else {
        if (pending) inst.ui.started.delete(repo);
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

  function runBatchGroups(repo, prepared, ctrl, outcomes, refMap) {
    const filedAll = [], saidAll = [], failedIds = [], unsentIds = [];
    const multi = prepared.length > 1;
    let firstErr = '', localError = null;
    const step = (idx) => {
      if (idx >= prepared.length) return Promise.resolve({ ok: true });
      const g = prepared[idx];
      if (multi) {
        g.entries.forEach((e) => { outcomes.set(e.item.pairId, { state: 'filing' }); });
        ctrl?.progress({ completed: filedAll.length, refs: refMap, outcomes });
        redrawNow(inst);
      }
      return postControl(`${pfx()}-file`, g.args, repo).then((res) => {
        const parsed = parseFileResult(res.text, res.ok, g.entries.map((e) => e.cardN));
        const byN = new Map(g.entries.map((e) => [e.cardN, e]));
        parsed.filedNs.forEach((n) => {
          const e = byN.get(n);
          if (!e) return;
          const ref = fmtRef(parsed.refs.get(n));
          filedAll.push(e.item.pairId);
          refMap[e.item.pairId] = { ref };
          outcomes.set(e.item.pairId, { state: 'filed', ref });
          markFiled(repo, e.item.pairId, parsed.refs.get(n));
        });
        if (parsed.filedSummary) saidAll.push(parsed.filedSummary);
        else if (res.ok && parsed.summary) saidAll.push(parsed.summary);
        if (!res.ok || parsed.remainingNs.length) {
          localError = res.localError || null;
          firstErr = res.ok ? 'Missing filing references. Check the audit before retrying.' : res.localError || parsed.errorText;
          const errShown = parsed.queueWarn ? parsed.errorText : res.localError || inst.deps.S.ctx.refusal(firstErr);
          parsed.remainingNs.forEach((n) => {
            const e = byN.get(n);
            if (!e) return;
            failedIds.push(e.item.pairId);
            outcomes.set(e.item.pairId, { state: 'not-filed', reason: errShown });
          });
          prepared.slice(idx + 1).forEach((restG) => {
            restG.entries.forEach((e) => {
              unsentIds.push(e.item.pairId);
              outcomes.set(e.item.pairId, { state: 'not-sent' });
            });
          });
          return { ok: false, err: firstErr, localError, errShown, queueWarn: parsed.queueWarn };
        }
        return step(idx + 1);
      });
    };
    return step(0).then((out) => ({ ...out, filedAll, saidAll, failedIds, unsentIds }));
  }

  function fileBatch(repo, btn, retryIds = null) {
    const { S, plural } = inst.deps;
    const cur = inst.ui.cur && inst.ui.cur.repo === repo ? inst.ui.cur : null;
    if (!cur || inst.ui.busy || cur.pending) return;
    const retrySet = Array.isArray(retryIds) && retryIds.length ? new Set(retryIds.map(String)) : null;
    const chosen = Array.from(inst.ui.checked).filter(id => !retrySet || retrySet.has(id)).map(id => cur.identities.get(id));
    const refMap = {};
    const totals = n => {
      const refs = new Set(Object.values(refMap).map(x => x.ref));
      const issues = [...refs].filter(ref => ref.startsWith('#')).length;
      return `${plural(n, 'finding', 'findings')} filed in ${plural(refs.size, 'card', 'cards')} · ${plural(issues, 'issue', 'issues')}`;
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
        prepared.push({ entries, args: built.args });
      }
    }
    const allEntries = prepared.flatMap((g) => g.entries);
    const allIds = allEntries.map((e) => e.item.pairId);
    const infoByPair = new Map(allEntries.map((e) => [e.item.pairId, e]));
    const multi = prepared.length > 1;
    const skip = unfileable.length ? ` (${plural(unfileable.length, 'finding', 'findings')} skipped: no card number)` : '';
    const outcomes = new Map();
    if (multi) {
      prepared.forEach((g, idx) => {
        g.entries.forEach((e) => { outcomes.set(e.item.pairId, { state: idx === 0 ? 'filing' : 'waiting' }); });
      });
    }
    const ctrl = startFb({
      ...baseOpts,
      items: allIds,
      hasRows: true,
      realCountOnly: !multi,
      customOutcomes: multi,
      readItem: !multi ? (pid) => liveAuditRef(repo, pid, infoByPair) : null,
      poll: !multi ? () => window.CT_OVERLAYS?.refreshHeals?.(repo) : null,
    });
    if (window.ACT_FEEDBACK && !ctrl) return;
    inst.ui.batchTarget = currentSel;
    if (multi) ctrl?.progress({ completed: 0, outcomes });
    inst.ui.busy = true;
    redrawNow(inst);
    runBatchGroups(repo, prepared, ctrl, outcomes, refMap).then((out) => {
      if (out.filedAll.length) inst.nav.refresh(repo);
      inst.ui.busy = false;
      if (out.ok) {
        if (inst.ui.repo === repo) inst.ui.batchTarget = remainingSel() || null;
        ctrl?.ok({ count: out.filedAll.length, refs: refMap, note: `${out.saidAll.join('; ')}${skip}` });
      } else {
        const retryKeys = [...out.failedIds, ...out.unsentIds];
        if (inst.ui.repo === repo) inst.ui.batchTarget = remainingSel();
        const sum = window.ACT_FEEDBACK?.rules?.summaryText(out.filedAll.length, out.failedIds.length, out.unsentIds.length) || '';
        const reason = `${out.filedAll.length ? totals(out.filedAll.length) + '. ' : ''}${out.saidAll.length ? `${out.saidAll.join('; ')}. ` : ''}${out.errShown}${skip}`;
        ctrl?.fail({
          reason,
          taken: !retryKeys.length,
          takenTitle: out.queueWarn ? 'Filed, not queued' : 'Filed',
          forceToast: out.queueWarn || !retryKeys.length,
          refs: refMap,
          outcomes,
          retryKeys,
          ...(skip ? { summary: `${sum}${skip}` } : {}),
        });
      }
      S.ctx.redraw();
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

  function restoreFinding(repo, pairId, btn) {
    const { S } = inst.deps;
    const fbOpts = {
      key: restoreFbKey(repo, pairId),
      focus: restoreFocus(repo, pairId),
      btn, repo,
      running: 'Restoring',
      done: 'Restored',
      onRetry: () => restoreFinding(repo, pairId, null),
    };
    if (!inst.cfg.pairId.test(pairId)) { failLocal(fbOpts, 'Not restored: invalid finding ID.'); return; }
    const ctrl = startFb(fbOpts);
    if (window.ACT_FEEDBACK && !ctrl) return;
    inst.ui.busy = true;
    redrawNow(inst);
    postControl(`${pfx()}-restore`, [pairId], repo).then((res) => {
      inst.ui.busy = false;
      if (res.ok) {
        localFor(inst, repo).dismissed.delete(pairId);
        inst.nav.refresh(repo);
        localFor(inst, repo).restored.add(pairId);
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
    runFbKey, runFocus, batchFbKey, batchFocus, fileFbKey, fileFocus, dismissFbKey, dismissFocus, restoreFbKey, restoreFocus,
    clearFinishedStart, clearIdleBatchIfChanged, clearIdleBatch, rowFbState,
    runOrStop, fileOne, fileBatch, dismissFinding, restoreFinding,
    saveAuditDefault, resetAuditDefault, retryUnjudged, dismissUnjudged,
  };
});
