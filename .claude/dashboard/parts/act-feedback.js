// SPDX-License-Identifier: Apache-2.0
// Shared inline action feedback and real multi-item filing progress (index.html loads this right after
// parts/ct-overlays.js). Keeps action state by key across redraws, snapshots, project switches and tab switches.
// Buttons lock width on press, show a ring (and "Filing M of N" + fill bar when items have real counts), turn green
// with "✓ <done>" for 2.5 s on success, or show "Try again" / "Try the K again" with the failure reason beside them
// (below on phones). A lost answer never says "Not done" or "Not filed": later snapshots complete the count.
// While the button is out of view or another view is open, the toast stack shows the same count, bar and Show button.
(() => {
  'use strict';
  const OK_MS = 2500;
  const TOAST_OK_MS = 6000;
  const POLL_MS = 2000;

  const states = new Map();       // key -> action state
  const byFocus = new Map();      // data-focus -> key
  let viewObs = null, inSync = false;

  // ---- pure rules (tested directly in dashboard-logic.act-feedback.test.mjs) ----

  function parseFailedKey(items, text) {
    if (!items.length || typeof text !== 'string' || !text) return null;
    const set = new Set(items.map(String));
    for (const m of text.matchAll(/\bcard\s+([A-Za-z0-9_.-]+)\b/gi)) {
      if (set.has(m[1])) return m[1];
    }
    return null;
  }

  function summaryText(filed, notFiled, notSent) {
    const parts = [];
    if (filed > 0) parts.push(`${filed} filed`);
    if (notFiled > 0) parts.push(`${notFiled} not filed`);
    if (notSent > 0) parts.push(`${notSent} not sent`);
    return parts.join(', ');
  }

  function countsOf(items, itemStates, completed = 0) {
    const total = items.length;
    let filed = 0, notFiled = 0, notSent = 0, currentKey = null;
    const retryKeys = [];
    for (const k of items) {
      const s = itemStates.get(k);
      if (s && s.state === 'filed') filed += 1;
      else {
        if (currentKey === null) currentKey = k;
        if (s && s.state === 'not-filed') { notFiled += 1; retryKeys.push(k); }
        else if (s && s.state === 'not-sent') { notSent += 1; retryKeys.push(k); }
      }
    }
    const done = Math.max(filed, Math.min(total, completed || 0));
    const showNum = total > 0 ? Math.min(done + 1, total) : 0;
    const fillPct = total > 0 ? Math.max(0, Math.min(100, (100 * done) / total)) : 0;
    return { total, filed, done, notFiled, notSent, retryKeys, currentKey, showNum, fillPct };
  }

  function classifyPartial(items, readRef, reason, explicitKey) {
    const itemStates = new Map();
    const unfiled = [];
    let filedCount = 0;
    for (const raw of items) {
      const k = String(raw);
      const ref = readRef ? readRef(k) : null;
      if (ref && ref.state === 'filed') {
        itemStates.set(k, { state: 'filed', ref: ref.ref || '', url: ref.url || '' });
        filedCount += 1;
      } else {
        unfiled.push(k);
      }
    }
    let failedKey = explicitKey != null ? String(explicitKey) : parseFailedKey(unfiled, reason);
    if (!failedKey || !unfiled.includes(failedKey)) failedKey = unfiled[0] || null;
    let sawFail = false;
    const retryKeys = [];
    let notFiledCount = 0, notSentCount = 0;
    for (const k of unfiled) {
      if (k === failedKey && !sawFail) {
        sawFail = true;
        itemStates.set(k, { state: 'not-filed', reason: reason || 'Could not be filed.' });
        notFiledCount += 1;
      } else {
        itemStates.set(k, { state: 'not-sent' });
        notSentCount += 1;
      }
      retryKeys.push(k);
    }
    return {
      itemStates,
      filedCount,
      notFiledCount,
      notSentCount,
      retryKeys,
      summary: summaryText(filedCount, notFiledCount, notSentCount),
    };
  }

  function hasReloadFiling(items, readFiled) {
    if (!Array.isArray(items) || !items.length || typeof readFiled !== 'function') return false;
    let filed = 0;
    for (const k of items) if (readFiled(String(k))) filed += 1;
    return filed > 0 && filed < items.length;
  }

  function runningLabel(st, c) {
    const verb = st.running || 'Working';
    return c.total > 0 ? `${verb} ${c.showNum} of ${c.total}` : verb;
  }

  function toastTitle(st, c) {
    if (st.phase === 'run') {
      const noun = st.itemNoun ? st.itemNoun[1] : 'items';
      return c.total > 0 ? `${st.running || 'Working'} ${noun}: ${c.showNum} of ${c.total}` : (st.running || 'Working');
    }
    if (st.phase === 'ok') return st.doneText || doneLabel(st, c.total);
    if (st.phase === 'lost') return 'No answer from the build machine';
    if (st.phase === 'bad' && st.taken) return st.takenTitle || 'Recorded with warning';
    if (st.hasRows && c.total > 0 && (c.notFiled > 0 || c.notSent > 0)) return `${c.filed} filed, ${c.notFiled + c.notSent} not filed`;
    return `${st.running || 'Action'} failed`;
  }

  const VERBS = {
    retry: ['Retrying', 'Retried'],
    'retry-fresh': ['Starting over', 'Started'],
    'retry-land': ['Landing', 'Queued to land'],
    'comment-retry': ['Retrying', 'Retried'],
    fix: ['Fixing', 'Fixed'],
    unblock: ['Holding', 'Held'],
    release: ['Releasing', 'Released'],
    queue: ['Queuing', 'Queued'],
    hold: ['Holding', 'Held'],
    close: ['Closing', 'Closed'],
    approve: ['Approving', 'Approved'],
    decline: ['Declining', 'Declined'],
    decide: ['Answering', 'Answered'],
    answer: ['Answering', 'Answered'],
    send: ['Sending', 'Sent'],
    shut: ['Shutting', 'Shut'],
    'stop-card': ['Stopping', 'Stopped'],
    'skip-tests-land': ['Stopping tests', 'Started'],
    'skip-tests-fix': ['Stopping tests', 'Started'],
    'start-over': ['Starting over', 'Started'],
    resume: ['Resuming', 'Started'],
    rules: ['Enabling', 'Enabled'],
    depends: ['Removing', 'Removed'],
    'whole-dismiss': ['Dismissing', 'Dismissed'],
    'ask-push': ['Asking', 'Asked'],
    'push-now': ['Pushing', 'Started'],
    'merge-pr': ['Merging', 'Started'],
    standing: ['Saving', 'Saved'],
    part: ['Saving', 'Saved'],
    'undo-auto': ['Undoing', 'Undone'],
    add: ['Adding', 'Added'],
    remove: ['Removing', 'Removed'],
    'card-issue': ['Filing', 'Filed'],
  };
  function verbs(action, args) {
    if (action === 'retry' && Array.isArray(args)) {
      if (args.includes('--fresh')) return VERBS['retry-fresh'];
      if (args.includes('--land')) return VERBS['retry-land'];
    }
    return VERBS[action] || ['Working', 'Done'];
  }

  function doneLabel(st, count) {
    if (typeof st.done === 'function') return st.done(count);
    if (typeof st.done === 'string' && st.done) return st.done;
    return 'Done';
  }

  function buttonRetryLabel(st, c) {
    if (st.hasRows && c.total > 0 && c.retryKeys.length > 0 && c.retryKeys.length < c.total) {
      return `Try the ${c.retryKeys.length} again`;
    }
    return 'Try again';
  }

  function lostText(st, c) {
    if (st.lostMsg) return st.lostMsg;
    if (c && c.total > 0 && st.hasRows) {
      return `No answer came back. ${c.filed} of ${c.total} are filed. The Board checks the next snapshot.`;
    }
    if (c && c.total > 0 && c.filed > 0) {
      return `No answer came back. ${c.filed} of ${c.total} done so far. The Board checks the next snapshot.`;
    }
    return 'No answer came back. The Board checks the next snapshot.';
  }

  // ---- DOM helpers ----
  const h = (tag, cls, text) => {
    const el = document.createElement(tag);
    if (cls) el.className = cls;
    if (text !== undefined && text !== null) el.textContent = text;
    return el;
  };

  function ringEl() {
    const r = h('i', 'af-ring');
    r.setAttribute('aria-hidden', 'true');
    return r;
  }

  function fillText(el, text) {
    window.DASH_APP.text.fill(el, String(text ?? ''), null, new Set(), 'notes');
    return el;
  }

  function findByFocus(focus) {
    if (!focus || typeof document === 'undefined') return null;
    const all = document.querySelectorAll('[data-focus]');
    for (const el of all) if (el.dataset.focus === focus) return el;
    return null;
  }

  function onSameView(st) {
    if (typeof document === 'undefined') return true;
    const ds = document.documentElement.dataset;
    if (st.dest && ds.ctDest && ds.ctDest !== st.dest) return false;
    if (st.sub && ds.ctSub && ds.ctSub !== st.sub) return false;
    const curRepo = window.CT_OVERLAYS?.currentRepo?.() || '';
    // Only filter by currentRepo on single-project views (which pass dest without multiRepo, e.g. Tests). Multi-project views
    // (Needs you, Belt, 3D View, Landed) show rows for several repos at once; missing buttons fall back to toast.
    if (!st.multiRepo && st.dest && st.repo && curRepo && curRepo !== st.repo) return false;
    return true;
  }

  function ensureViewWatch() {
    if (viewObs || typeof window === 'undefined' || typeof window.MutationObserver !== 'function') return;
    viewObs = new window.MutationObserver(() => {
      for (const st of states.values()) updateToast(st);
    });
    viewObs.observe(document.documentElement, { attributes: true, attributeFilter: ['data-ct-dest', 'data-ct-sub'] });
  }

  function maybeStopViewWatch() {
    if (states.size === 0 && viewObs) {
      viewObs.disconnect();
      viewObs = null;
    }
  }

  function stopPoll(st) {
    if (st.pollTimer !== null) {
      window.clearTimeout(st.pollTimer);
      st.pollTimer = null;
    }
  }
  function schedulePoll(st) {
    stopPoll(st);
    if (st.phase !== 'run' || st.total <= 0 || !st.hasRows || typeof st.poll !== 'function') return;
    st.pollTimer = window.setTimeout(() => {
      st.pollTimer = null;
      if (st.phase !== 'run') return;
      st.poll();
      schedulePoll(st);
    }, POLL_MS);
  }

  function stopOkTimer(st) {
    if (st.okTimer !== null) {
      window.clearTimeout(st.okTimer);
      st.okTimer = null;
    }
  }

  function unobserve(st) {
    if (st.obs) { st.obs.disconnect(); st.obs = null; }
    st.obsEl = null;
  }

  function observeBtn(st, btn) {
    if (!btn || st.obsEl === btn) return;
    unobserve(st);
    st.obsEl = btn;
    if (typeof window === 'undefined' || typeof window.IntersectionObserver !== 'function') {
      st.inView = btn.isConnected && onSameView(st);
      return;
    }
    st.obs = new window.IntersectionObserver((entries) => {
      if (!entries || !entries.length) return;
      const entry = entries[entries.length - 1];
      st.inView = Boolean(entry.isIntersecting);
      updateToast(st);
    });
    st.obs.observe(btn);
  }

  const ownClick = new WeakSet();
  const origClick = new WeakMap();
  const noopClick = (e) => { e.preventDefault(); e.stopPropagation(); };
  ownClick.add(noopClick);
  function rememberClick(btn) {
    if (btn && (!btn.onclick || !ownClick.has(btn.onclick))) origClick.set(btn, btn.onclick || null);
  }
  function restoreClick(btn) {
    if (btn && btn.onclick && ownClick.has(btn.onclick)) btn.onclick = origClick.has(btn) ? origClick.get(btn) : null;
  }

  function clearBtn(btn) {
    if (!btn) return;
    restoreClick(btn);
    btn.classList.remove('is-run', 'is-ok');
    btn.removeAttribute('aria-busy');
    btn.style.minWidth = '';
    clearSibling(btn, 'af-why');
    clearSibling(btn, 'af-sum');
    clearSibling(btn, 'af-ctl-state');
  }

  function clearState(key) {
    const st = states.get(key);
    if (!st) return;
    stopPoll(st);
    stopOkTimer(st);
    unobserve(st);
    const btn = findByFocus(st.focus);
    clearBtn(btn);
    if (btn) {
      clearSibling(btn, 'af-state');
      if (st.keepDisabled && st.phase === 'ok' && st.kind !== 'toggle') {
        btn.disabled = true;
        btn.textContent = st.doneText || st.origLabel || btn.textContent;
      } else if (st.kind === 'toggle') {
        btn.disabled = Boolean(st.origDisabled);
      } else if (st.origNodes && !(st.phase === 'bad' && st.taken)) {
        btn.replaceChildren(...st.origNodes.map((n) => n.cloneNode(true)));
        btn.disabled = Boolean(st.origDisabled);
        restoreClick(btn);
      }
    }
    if (st.toastEl && st.toastEl.isConnected && st.phase !== 'ok') st.toastEl.remove();
    states.delete(key);
    if (byFocus.get(st.focus) === key) byFocus.delete(st.focus);
    maybeStopViewWatch();
  }

  function readItemMerged(st, k) {
    const live = st.readItem ? st.readItem(k) : null;
    if (live && live.state === 'filed') return live;
    const saved = st.refs.get(k);
    if (saved) return { state: 'filed', ref: saved.ref, url: saved.url };
    return null;
  }

  function syncItems(st) {
    if (!st.items.length) return countsOf([], st.itemStates, st.completed);
    let newlyFiled = false;
    if (st.phase === 'bad' && st.hasRows) {
      for (const k of st.items) {
        const live = readItemMerged(st, k);
        if (live && live.state === 'filed' && st.itemStates.get(k)?.state !== 'filed') {
          newlyFiled = true;
          break;
        }
      }
      if (newlyFiled) {
        const res = classifyPartial(st.items, (k) => readItemMerged(st, k), st.reason, st.failedKey);
        st.itemStates = res.itemStates;
        st.retryKeys = res.retryKeys;
        st.summary = res.summary;
        const c = countsOf(st.items, st.itemStates, st.completed);
        if (res.retryKeys.length === 0) finishOk(st, res.filedCount);
        return c;
      }
      return countsOf(st.items, st.itemStates, st.completed);
    }
    let firstUnfiled = null;
    for (const k of st.items) {
      const live = readItemMerged(st, k);
      if (live && live.state === 'filed') {
        st.itemStates.set(k, { state: 'filed', ref: live.ref || '', url: live.url || '' });
      } else if (st.phase === 'run') {
        if (firstUnfiled === null) {
          firstUnfiled = k;
          st.itemStates.set(k, { state: 'filing' });
        } else {
          st.itemStates.set(k, { state: 'waiting' });
        }
      } else if (st.phase === 'lost') {
        st.itemStates.set(k, { state: 'waiting' });
      }
    }
    const c = countsOf(st.items, st.itemStates, st.completed);
    if (st.phase === 'lost' && c.total > 0 && c.filed >= c.total) {
      finishOk(st, c.filed);
    }
    return c;
  }

  function showTarget(st) {
    const ov = window.CT_OVERLAYS;
    if (typeof st.onShow === 'function') {
      st.onShow();
    } else {
      const curRepo = ov?.currentRepo?.() || '';
      if (st.repo && !st.multiRepo && curRepo && curRepo !== st.repo && typeof ov?.setProject === 'function') {
        ov.setProject(st.repo);
      }
      if (!onSameView(st) && ov && typeof ov.go === 'function' && st.dest) {
        ov.go(st.dest, st.sub || null);
      }
    }
    let btn = findByFocus(st.focus);
    if (!btn) {
      const scope = ov?.projectOnly?.() || '';
      if (st.repo && scope && scope !== st.repo && typeof ov?.setProject === 'function') {
        ov.setProject(st.repo);
        btn = findByFocus(st.focus);
      }
    }
    if (!btn) return;
    const motion = document.documentElement.dataset.motion !== 'off';
    if (typeof btn.scrollIntoView === 'function') btn.scrollIntoView({ block: 'center', behavior: motion ? 'smooth' : 'auto' });
    window.DASH_FOCUS?.focusQuiet(btn);
  }

  function defaultDoneAction(st) {
    if (st.doneAction) return st.doneAction;
    if (st.total > 0 && st.itemNoun && st.itemNoun[0] === 'card') {
      const ov = window.CT_OVERLAYS;
      if (ov && typeof ov.go === 'function') {
        return { label: 'Open Queue', run: () => ov.go('queue', 'board') };
      }
    }
    return null;
  }

  function metaDetail(st, c) {
    const place = [st.repo, st.page].filter(Boolean).join(' · ');
    if (st.phase === 'bad') return st.reason || place;
    if (st.phase === 'lost') return lostText(st, c);
    return place;
  }

  function updateToast(st) {
    const ov = window.CT_OVERLAYS;
    if (!ov || typeof ov.actionToast !== 'function') return;
    const same = onSameView(st);
    const btn = same ? findByFocus(st.focus) : null;
    const isHidden = Boolean(btn && (btn.hidden || btn.closest?.('[hidden], [data-ct-off], [data-dock-off], .is-pending')));
    const visible = Boolean(same && btn && btn.isConnected && !isHidden && st.inView !== false);
    if (st.phase === 'run') {
      if (visible) {
        if (st.toastEl && st.toastEl.isConnected) st.toastEl.remove();
        st.toastEl = null;
        return;
      }
      const c = countsOf(st.items, st.itemStates, st.completed);
      st.toastEl = ov.actionToast({
        el: st.toastEl,
        tone: 'run',
        title: toastTitle(st, c),
        detail: metaDetail(st, c),
        pct: c.total > 0 ? c.fillPct : null,
        show: () => showTarget(st),
        closeable: false,
        duration: null,
      });
      return;
    }
    if (st.phase === 'ok') {
      if (st.toastDoneShown) return;
      const wantToast = !visible || st.forceToast || Boolean(st.doneDetail) || Boolean(st.doneAction);
      if (!wantToast) {
        if (st.toastEl && st.toastEl.isConnected) st.toastEl.remove();
        st.toastEl = null;
        return;
      }
      st.toastDoneShown = true;
      const c = countsOf(st.items, st.itemStates, st.completed);
      const act = st.doneAction || defaultDoneAction(st);
      const dur = typeof st.doneDuration === 'number' ? st.doneDuration : (act?.label === 'Undo' ? undefined : TOAST_OK_MS);
      st.toastEl = ov.actionToast({
        el: st.toastEl,
        tone: 'ok',
        title: toastTitle(st, c),
        detail: st.doneDetail || metaDetail(st, c),
        action: act,
        closeable: Boolean(st.doneAction),
        duration: dur,
      });
      return;
    }
    if (st.phase === 'bad' || st.phase === 'lost') {
      if (st.toastDismissed) return;
      if (visible && !st.forceToast) {
        if (st.toastEl && st.toastEl.isConnected) st.toastEl.remove();
        st.toastEl = null;
        return;
      }
      const c = countsOf(st.items, st.itemStates, st.completed);
      st.toastEl = ov.actionToast({
        el: st.toastEl,
        tone: st.phase === 'bad' && !st.taken ? 'bad' : 'warn',
        title: toastTitle(st, c),
        detail: metaDetail(st, c),
        show: visible ? null : () => showTarget(st),
        closeable: true,
        duration: null,
        onClose: () => { st.toastDismissed = true; st.toastEl = null; },
      });
    }
  }

  function finishOk(st, count) {
    stopPoll(st);
    stopOkTimer(st);
    st.phase = 'ok';
    st.endedAt = Date.now();
    st.doneText = doneLabel(st, count);
    st.toastDoneShown = false;
    const b = findByFocus(st.focus);
    if (b && onSameView(st)) paintButton(b, st);
    updateToast(st);
    st.okTimer = window.setTimeout(() => {
      st.okTimer = null;
      const onDraw = st.onDraw;
      clearState(st.key);
      if (typeof onDraw === 'function') onDraw();
    }, OK_MS);
    if (typeof st.onDraw === 'function') {
      if (inSync) window.queueMicrotask(st.onDraw);
      else st.onDraw();
    }
  }

  function start(opts) {
    if (!opts || !opts.key) return null;
    const prev = states.get(opts.key);
    if (prev && prev.phase === 'run') return null;  // double-press does nothing
    const focus = opts.focus || opts.key;
    const sameFocus = Boolean(prev && prev.focus === focus);
    const prevFocusKey = byFocus.get(focus);
    if (prevFocusKey && prevFocusKey !== opts.key && states.get(prevFocusKey)?.phase !== 'run') {
      clearState(prevFocusKey);
    }
    const btn = opts.btn || findByFocus(focus);
    const inline = Boolean(opts.inline);
    let width = !inline && sameFocus && prev.width ? prev.width : 0;
    if (!inline && !width && btn && typeof btn.getBoundingClientRect === 'function') {
      const w = Math.ceil(btn.getBoundingClientRect().width || 0);
      if (w > 0) width = w;
    }
    const items = Array.isArray(opts.items) ? opts.items.map(String) : [];
    const hasRows = Boolean(opts.hasRows || typeof opts.readItem === 'function');
    const st = {
      key: opts.key,
      focus,
      inline,
      repo: opts.repo || '',
      page: opts.page || 'Tests',
      dest: opts.dest || '',
      sub: opts.sub || '',
      multiRepo: Boolean(opts.multiRepo),
      onShow: typeof opts.onShow === 'function' ? opts.onShow : null,
      running: opts.running || 'Working',
      done: opts.done || 'Done',
      kind: opts.kind || 'button',
      itemNoun: opts.itemNoun || ['item', 'items'],
      doneAction: opts.doneAction || null,
      doneDetail: opts.doneDetail ? String(opts.doneDetail) : '',
      doneDuration: typeof opts.doneDuration === 'number' ? opts.doneDuration : undefined,
      forceToast: Boolean(opts.forceToast),
      keepDisabled: Boolean(opts.keepDisabled),
      taken: false,
      takenTitle: opts.takenTitle || '',
      phase: 'run',
      items,
      total: items.length,
      hasRows,
      readItem: opts.readItem || null,
      itemStates: new Map(),
      refs: sameFocus && opts.retry && prev ? new Map(prev.refs) : new Map(),
      completed: 0,
      reason: '',
      failedKey: null,
      lostMsg: '',
      summary: '',
      retryKeys: [],
      doneText: '',
      width: opts.kind === 'toggle' ? 0 : width,
      origLabel: (sameFocus && prev.origLabel) || (btn ? btn.textContent : ''),
      origNodes: (sameFocus && prev.origNodes) || (btn && opts.kind !== 'toggle' && btn.childNodes ? Array.from(btn.childNodes, (n) => n.cloneNode(true)) : null),
      origDisabled: sameFocus ? prev.origDisabled : Boolean(btn?.disabled),
      onRetry: opts.onRetry || null,
      onDraw: opts.onDraw || null,
      poll: opts.poll || null,
      pollTimer: null,
      okTimer: null,
      toastEl: prev?.toastEl?.isConnected ? prev.toastEl : null,
      toastDoneShown: false,
      toastDismissed: false,
      obs: null,
      obsEl: null,
      inView: btn ? (btn.isConnected && onSameView(opts)) : true,
      startedAt: Date.now(),
      endedAt: null,
    };
    if (prev) {
      stopPoll(prev);
      stopOkTimer(prev);
      unobserve(prev);
      if (!sameFocus) {
        if (byFocus.get(prev.focus) === st.key) byFocus.delete(prev.focus);
        const oldBtn = findByFocus(prev.focus);
        clearBtn(oldBtn);
        if (oldBtn && prev.origLabel) oldBtn.textContent = prev.origLabel;
        if (oldBtn && prev.phase === 'ok') oldBtn.disabled = false;
      }
    }
    states.set(st.key, st);
    byFocus.set(st.focus, st.key);
    ensureViewWatch();
    syncItems(st);
    if (btn) { observeBtn(st, btn); paintButton(btn, st); }
    if (st.total > 0 && st.hasRows && typeof st.poll === 'function') schedulePoll(st);
    updateToast(st);
    return {
      key: st.key,
      progress({ completed, refs, currentKey } = {}) {
        if (states.get(st.key) !== st || st.phase !== 'run') return;
        if (refs) for (const [k, v] of Object.entries(refs)) st.refs.set(String(k), typeof v === 'string' ? { ref: v } : v);
        if (typeof completed === 'number' && Number.isFinite(completed)) st.completed = Math.max(st.completed, completed);
        syncItems(st);
        if (currentKey && !st.refs.has(String(currentKey))) {
          for (const k of st.items) {
            if (st.itemStates.get(k)?.state === 'filing') st.itemStates.set(k, { state: 'waiting' });
          }
          st.itemStates.set(String(currentKey), { state: 'filing' });
        }
        const b = findByFocus(st.focus);
        if (b) paintButton(b, st);
        updateToast(st);
      },
      ok({ count, refs, doneText, detail, action, duration, forceToast, keepDisabled } = {}) {
        if (states.get(st.key) !== st) return;
        if (refs) for (const [k, v] of Object.entries(refs)) st.refs.set(String(k), typeof v === 'string' ? { ref: v } : v);
        for (const k of st.items) {
          const cur = st.itemStates.get(k);
          if (!cur || cur.state !== 'filed') {
            const live = readItemMerged(st, k);
            st.itemStates.set(k, { state: 'filed', ref: live?.ref || '', url: live?.url || '' });
          }
        }
        if (doneText) st.done = doneText;
        if (detail !== undefined) st.doneDetail = detail ? String(detail) : '';
        if (action !== undefined) st.doneAction = action || null;
        if (duration !== undefined) st.doneDuration = duration;
        if (forceToast !== undefined) st.forceToast = Boolean(forceToast);
        if (keepDisabled !== undefined) st.keepDisabled = Boolean(keepDisabled);
        finishOk(st, typeof count === 'number' ? count : (st.total || 1));
      },
      fail({ reason, failedKey, refs, taken, takenTitle, forceToast } = {}) {
        if (states.get(st.key) !== st) return;
        stopPoll(st);
        if (refs) for (const [k, v] of Object.entries(refs)) st.refs.set(String(k), typeof v === 'string' ? { ref: v } : v);
        st.phase = 'bad';
        st.endedAt = Date.now();
        st.reason = String(reason || 'The request failed.');
        st.failedKey = failedKey != null ? String(failedKey) : null;
        st.taken = Boolean(taken);
        if (takenTitle) st.takenTitle = String(takenTitle);
        if (forceToast !== undefined) st.forceToast = Boolean(forceToast);
        if (st.total > 0 && st.hasRows) {
          const res = classifyPartial(st.items, (k) => readItemMerged(st, k), st.reason, st.failedKey);
          st.itemStates = res.itemStates;
          st.retryKeys = res.retryKeys;
          st.summary = res.summary;
        }
        st.toastDismissed = false;
        const b = findByFocus(st.focus);
        if (b && onSameView(st)) paintButton(b, st);
        updateToast(st);
        if (typeof st.onDraw === 'function') st.onDraw();
      },
      lost({ refs, msg } = {}) {
        if (states.get(st.key) !== st) return null;
        stopPoll(st);
        if (refs) for (const [k, v] of Object.entries(refs)) st.refs.set(String(k), typeof v === 'string' ? { ref: v } : v);
        st.phase = 'lost';
        st.endedAt = Date.now();
        st.lostMsg = msg ? String(msg) : '';
        st.toastDismissed = false;
        const c = syncItems(st);
        if (st.phase === 'lost') {
          const b = findByFocus(st.focus);
          if (b && onSameView(st)) paintButton(b, st);
          updateToast(st);
          if (typeof st.onDraw === 'function') st.onDraw();
        }
        return { ...c, msg: lostText(st, c) };
      },
    };
  }

  function clearSibling(btn, cls) {
    const parent = btn.parentElement;
    if (!parent) return;
    const focus = btn.dataset.focus || '';
    for (const el of Array.from(parent.querySelectorAll(`.${cls}`))) {
      if (el.dataset.forFocus === focus) el.remove();
    }
  }

  function putSibling(btn, cls, text, role) {
    clearSibling(btn, cls);
    if (!text) return;
    const span = h('span', cls);
    fillText(span, text);
    span.dataset.forFocus = btn.dataset.focus || '';
    if (role) span.setAttribute('role', role);
    btn.after(span);
  }

  function putCtlState(anchor, ok) {
    clearSibling(anchor, 'af-ctl-state');
    const span = h('span', ok ? 'af-ctl-state is-ok' : 'af-ctl-state');
    span.dataset.forFocus = anchor.dataset.focus || '';
    span.setAttribute('role', 'status');
    if (ok) span.textContent = '✓';
    else span.append(ringEl());
    anchor.after(span);
  }

  function paintInline(anchor, st) {
    const c = syncItems(st);
    anchor.dataset.focus = st.focus;
    if (st.phase === 'run') {
      clearSibling(anchor, 'af-why');
      clearSibling(anchor, 'af-sum');
      putCtlState(anchor, false);
    } else if (st.phase === 'ok') {
      clearSibling(anchor, 'af-why');
      clearSibling(anchor, 'af-sum');
      putCtlState(anchor, true);
    } else if (st.phase === 'bad') {
      clearSibling(anchor, 'af-ctl-state');
      clearSibling(anchor, 'af-sum');
      putSibling(anchor, 'af-why', st.reason, 'alert');
    } else if (st.phase === 'lost') {
      clearSibling(anchor, 'af-ctl-state');
      clearSibling(anchor, 'af-why');
      putSibling(anchor, 'af-sum', lostText(st, c), 'status');
    }
  }

  function paintButton(btn, st) {
    if (!btn) return;
    if (st.inline) { paintInline(btn, st); return; }
    rememberClick(btn);
    const c = syncItems(st);
    btn.dataset.focus = st.focus;
    btn.dataset.afPhase = st.phase;
    if (st.kind === 'toggle') {
      btn.removeAttribute('aria-busy');
      clearSibling(btn, 'af-state');
      clearSibling(btn, 'af-why');
      clearSibling(btn, 'af-sum');
      if (st.phase === 'run') {
        btn.disabled = true;
        btn.setAttribute('aria-busy', 'true');
        const slot = h('span', 'af-state');
        slot.dataset.forFocus = st.focus;
        slot.setAttribute('role', 'status');
        slot.append(ringEl());
        btn.after(slot);
      } else if (st.phase === 'ok') {
        btn.disabled = false;
        const slot = h('span', 'af-state af-check');
        slot.dataset.forFocus = st.focus;
        slot.setAttribute('role', 'status');
        slot.textContent = '✓';
        btn.after(slot);
      } else if (st.phase === 'bad') {
        btn.disabled = false;
        putSibling(btn, 'af-why', st.reason, 'alert');
      } else if (st.phase === 'lost') {
        btn.disabled = false;
        putSibling(btn, 'af-sum', lostText(st, c), 'status');
      }
      return;
    }
    if (st.width > 0) btn.style.minWidth = `${st.width}px`;
    btn.classList.remove('is-run', 'is-ok');
    btn.removeAttribute('aria-busy');
    if (st.phase === 'run') {
      btn.disabled = true;
      btn.classList.add('is-run');
      btn.setAttribute('aria-busy', 'true');
      const parts = [];
      if (c.total > 0) {
        const fill = h('i', 'af-fill');
        fill.style.width = `${c.fillPct}%`;
        fill.setAttribute('aria-hidden', 'true');
        parts.push(fill);
      }
      const txt = h('span', null, runningLabel(st, c));
      txt.setAttribute('role', 'status');
      parts.push(ringEl(), txt);
      btn.replaceChildren(...parts);
      clearSibling(btn, 'af-why');
      clearSibling(btn, 'af-sum');
      btn.onclick = noopClick;
    } else if (st.phase === 'ok') {
      btn.disabled = true;
      btn.classList.add('is-ok');
      const txt = h('span', null, `✓ ${st.doneText || doneLabel(st, c.total || 1)}`);
      txt.setAttribute('role', 'status');
      btn.replaceChildren(txt);
      clearSibling(btn, 'af-why');
      clearSibling(btn, 'af-sum');
      btn.onclick = noopClick;
    } else if (st.phase === 'bad') {
      if (st.taken) {
        btn.disabled = true;
        btn.textContent = st.origLabel || btn.textContent;
        clearSibling(btn, 'af-sum');
        putSibling(btn, 'af-why', st.reason, 'alert');
        btn.onclick = noopClick;
      } else {
        btn.disabled = false;
        btn.textContent = buttonRetryLabel(st, c);
        if (st.hasRows && c.total > 0) {
          clearSibling(btn, 'af-why');
          putSibling(btn, 'af-sum', summaryText(c.filed, c.notFiled, c.notSent), 'status');
        } else {
          clearSibling(btn, 'af-sum');
          putSibling(btn, 'af-why', st.reason, 'alert');
        }
        if (typeof st.onRetry === 'function') {
          const retryClick = () => {
            const keys = st.hasRows && c.total > 0 ? c.retryKeys.slice() : [];
            st.onRetry(keys);
          };
          ownClick.add(retryClick);
          btn.onclick = retryClick;
        } else {
          restoreClick(btn);
        }
      }
    } else if (st.phase === 'lost') {
      btn.disabled = false;
      btn.textContent = c.total > 0 && st.hasRows ? `${c.filed} of ${c.total} filed` : (st.origLabel || btn.textContent);
      clearSibling(btn, 'af-why');
      putSibling(btn, 'af-sum', lostText(st, c), 'status');
      restoreClick(btn);
    }
  }

  function apply(btn, key) {
    if (!btn) return null;
    const st = states.get(key);
    if (!st) return null;
    if (btn.dataset?.focus && st.focus && btn.dataset.focus !== st.focus) return null;
    if (!onSameView(st)) return null;
    observeBtn(st, btn);
    paintButton(btn, st);
    updateToast(st);
    return st;
  }

  function onSnapshot() {
    if (!states.size) return;
    for (const st of Array.from(states.values())) {
      const prevPhase = st.phase, prevSum = st.summary;
      const prevFiled = countsOf(st.items, st.itemStates, st.completed).filed;
      const c = syncItems(st);
      if (prevPhase !== 'ok' && st.phase === 'ok') continue;  // finishOk already updated toast and scheduled onDraw
      updateToast(st);
      if (st.phase !== prevPhase || st.summary !== prevSum || c.filed !== prevFiled) {
        if (onSameView(st) && typeof st.onDraw === 'function') {
          if (inSync) window.queueMicrotask(st.onDraw);
          else st.onDraw();
        }
      }
    }
  }

  function sync(root) {
    if (!root || !states.size || inSync) return;
    inSync = true;
    try {
      for (const btn of root.querySelectorAll('[data-focus]')) {
        const key = byFocus.get(btn.dataset.focus);
        const st = key && states.get(key);
        if (!st || btn.dataset.focus !== st.focus || !onSameView(st)) continue;
        observeBtn(st, btn);
        paintButton(btn, st);
        updateToast(st);
      }
      for (const st of Array.from(states.values())) {
        syncItems(st);
        updateToast(st);
      }
    } finally {
      inSync = false;
    }
  }

  function linkForRef(ref, repoUrl) {
    const text = String(ref || '');
    const m = /^#([1-9][0-9]*)$/.exec(text);
    const linkFn = window.CT_OVERLAYS?.issueLink;
    if (m && typeof linkFn === 'function') {
      const el = linkFn({ issue: Number(m[1]) }, repoUrl);
      el.classList.add('issue-link');
      return el;
    }
    const a = h('a', 'issue-link', text || 'Open card');
    a.href = 'index.html?tab=overview&view=board';
    a.addEventListener('click', (e) => {
      if (e.button || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return;
      if (window.CT_OVERLAYS && typeof window.CT_OVERLAYS.go === 'function') {
        e.preventDefault();
        window.CT_OVERLAYS.go('queue', 'board');
      }
    });
    return a;
  }

  // Decorates a card row <li> using either an active action state (key) or reload recovery from filedRef.
  function rowState(li, key, itemKey, filedRef, repoUrl, reloading) {
    const k = String(itemKey);
    const st = key ? states.get(key) : null;
    let info = null;
    if (st) {
      syncItems(st);
      info = st.itemStates.get(k) || null;
      if (!info && filedRef) info = { state: 'filed', ref: filedRef };
    } else if (filedRef) {
      info = { state: 'filed', ref: filedRef };
    } else if (reloading) {
      info = { state: 'waiting' };
    }
    li.classList.remove('is-now', 'is-bad', 'is-done', 'is-wait');
    if (!info) return null;
    const slot = h('span', 'af-state');
    if (info.state === 'waiting') {
      li.classList.add('is-wait');
      slot.append(window.DASH_APP.chip('Waiting', 'quiet'));
    } else if (info.state === 'filing') {
      li.classList.add('is-now');
      slot.append(ringEl(), h('span', null, 'Filing'));
      slot.setAttribute('role', 'status');
    } else if (info.state === 'filed') {
      li.classList.add('is-done');
      slot.append(window.DASH_APP.chip('Filed', 'ok'), linkForRef(info.ref || filedRef, repoUrl));
    } else if (info.state === 'not-filed') {
      li.classList.add('is-bad');
      const why = h('span', 'af-why');
      fillText(why, info.reason || 'Not filed.');
      why.setAttribute('role', 'alert');
      slot.append(window.DASH_APP.chip('Not filed', 'bad'), why);
    } else if (info.state === 'not-sent') {
      li.classList.add('is-wait');
      slot.append(window.DASH_APP.chip('Not sent', 'quiet'));
    }
    return slot;
  }

  function stateOf(key) { return states.get(key) || null; }
  function isRunning(key) { const s = states.get(key); return Boolean(s && s.phase === 'run'); }
  function isActive(key) { return states.has(key); }

  window.ACT_FEEDBACK = {
    start,
    apply,
    sync,
    onSnapshot,
    rowState,
    stateOf,
    isRunning,
    isActive,
    clear: clearState,
    verbs,
    rules: { parseFailedKey, summaryText, countsOf, classifyPartial, hasReloadFiling, runningLabel, toastTitle, buttonRetryLabel },
  };
})();
