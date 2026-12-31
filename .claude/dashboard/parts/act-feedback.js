// SPDX-License-Identifier: Apache-2.0
// Shared inline action feedback and real multi-item filing progress (index.html loads this right after
// parts/act-feedback-rules.js). Keeps action state by key across redraws, snapshots, project switches and tab switches.
// Buttons lock width on press, show a ring (and "Filing M of N" + fill bar when items have real counts), turn green
// with "✓ <done>" for 2.5 s on success, or show "Try again" / "Try the K again" with the failure reason beside them
// (below on phones). A lost answer never says "Not done" or "Not filed": later snapshots complete the count.
// While the button is out of view or another view is open, the toast stack shows the same count, bar and Show button.
(() => {
  'use strict';
  const {
    parseFailedKey,
    itemWordsOf,
    summaryText,
    countsOf,
    classifyPartial,
    hasReloadFiling,
    runningLabel,
    toastTitle,
    verbs,
    doneLabel,
    buttonRetryLabel,
    lostText,
  } = window.ACT_FEEDBACK_RULES;
  const DEFAULT_ROW_WORDS = { waiting: 'Waiting', filing: 'Filing', filed: 'Filed', notFiled: 'Not filed', notSent: 'Not sent' };
  const OK_MS = 2500;
  const TOAST_OK_MS = 6000;
  const POLL_MS = 2000;

  const states = new Map();       // key -> action state
  const byFocus = new Map();      // data-focus -> key
  const origOnclicks = new WeakMap(); // button element -> { orig, ours }
  let viewObs = null, inSync = false, toastHandler = null;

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

  function isShown(el) {
    return Boolean(el && el.isConnected && !(typeof el.closest === 'function' && el.closest('[hidden]')));
  }

  function observeBtn(st, btn) {
    if (!btn) return;
    if (typeof window === 'undefined' || typeof window.IntersectionObserver !== 'function') {
      st.obsEl = btn;
      st.inView = isShown(btn) && !btn.closest?.('[hidden]') && onSameView(st);
      return;
    }
    if (st.obsEl === btn) return;
    unobserve(st);
    st.obsEl = btn;
    st.obs = new window.IntersectionObserver((entries) => {
      if (!entries || !entries.length) return;
      const entry = entries[entries.length - 1];
      st.inView = Boolean(entry.isIntersecting);
      updateToast(st);
    });
    st.obs.observe(btn);
  }

  const noopClick = (e) => { e.preventDefault(); e.stopPropagation(); };

  function rememberClick(btn) {
    if (!btn) return;
    const prev = origOnclicks.get(btn);
    if (!prev || btn.onclick !== prev.ours) origOnclicks.set(btn, { orig: btn.onclick, ours: btn.onclick });
  }

  function saveAndSetOnclick(btn, fn) {
    rememberClick(btn);
    origOnclicks.get(btn).ours = fn;
    btn.onclick = fn;
  }

  function restoreOnclick(btn) {
    const prev = origOnclicks.get(btn);
    if (!prev) return;
    if (btn.onclick === prev.ours) btn.onclick = prev.orig || null;
    origOnclicks.delete(btn);
  }

  const restoreClick = restoreOnclick;

  function clearBtn(btn, st) {
    if (!btn) return;
    restoreClick(btn);
    btn.classList.remove('is-run', 'is-ok');
    btn.removeAttribute('aria-busy');
    delete btn.dataset.afPhase;
    delete btn.dataset.afRetry;
    btn.style.minWidth = '';
    clearSibling(btn, 'af-ring');
    clearSibling(btn, 'af-check');
    if (!st || !st.inline) {
      if (btn.dataset.afDisabled === '1' && (!st || st.phase === 'run' || st.phase === 'ok')) btn.disabled = false;
      delete btn.dataset.afDisabled;
      if (st?.origLabel && (st.phase === 'run' || st.phase === 'ok' || st.phase === 'bad')) btn.textContent = st.origLabel;
    }
    clearSibling(btn, 'af-why');
    clearSibling(btn, 'af-sum');
    clearSibling(btn, 'af-ctl-state');
    clearSibling(btn, 'af-state');
  }

  function resetButtonEl(btn, st) {
    if (!btn) return;
    const hadPhase = Boolean(btn.dataset.afPhase);
    const taken = st.phase === 'bad' && st.taken;
    clearBtn(btn);
    if (st.kind === 'toggle' || (hadPhase && !taken)) btn.disabled = Boolean(st.origDisabled);
    if (hadPhase && !taken && st.kind !== 'toggle' && btn.tagName !== 'SELECT') {
      if (st.origNodes && st.origNodes.length) btn.replaceChildren(...st.origNodes.map((n) => n.cloneNode(true)));
      else if (st.origLabel) btn.textContent = st.origLabel;
    }
  }

  function clearState(key) {
    const st = states.get(key);
    if (!st) return;
    stopPoll(st);
    stopOkTimer(st);
    unobserve(st);
    const btn = findByFocus(st.focus);
    resetButtonEl(btn, st);
    if (btn && st.keepDisabled && st.phase === 'ok' && st.kind !== 'toggle') {
      btn.disabled = true;
      if (btn.tagName !== 'SELECT') btn.textContent = st.doneText || st.origLabel || btn.textContent;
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

  function applyOutcomes(st, outcomes) {
    if (!outcomes) return;
    const entries = outcomes instanceof Map ? outcomes.entries() : Object.entries(outcomes);
    for (const [k, v] of entries) {
      if (v && typeof v === 'object') st.itemStates.set(String(k), { ...v });
    }
  }

  function syncItems(st) {
    if (!st.items.length) return countsOf([], st.itemStates, st.completed);
    if (st.customOutcomes && (st.phase === 'run' || st.phase === 'bad')) {
      return countsOf(st.items, st.itemStates, st.completed);
    }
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
        const res = classifyPartial(st.items, (k) => readItemMerged(st, k), st.reason, st.failedKey, st.failedKeys, st.itemWords);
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
    if (st.phase === 'ok' && st.doneDetail) return st.doneDetail;
    if (st.phase === 'bad') return st.reason || place;
    if (st.phase === 'lost') return lostText(st, c);
    if (st.phase === 'ok' && st.doneDetail) return st.doneDetail;
    return place;
  }

  function updateToast(st) {
    const send = toastHandler || (window.CT_OVERLAYS && typeof window.CT_OVERLAYS.actionToast === 'function' ? window.CT_OVERLAYS.actionToast : null);
    if (!send) return;
    const same = onSameView(st);
    const btn = same ? findByFocus(st.focus) : null;
    const isHidden = Boolean(btn && (btn.hidden || btn.closest?.('[hidden], [data-ct-off], [data-dock-off], .is-pending')));
    const shown = isShown(btn) && !isHidden;
    const visible = Boolean(same && shown && st.inView !== false);
    if (st.phase === 'run') {
      if (visible) {
        if (st.toastEl && st.toastEl.isConnected) st.toastEl.remove();
        st.toastEl = null;
        return;
      }
      const c = countsOf(st.items, st.itemStates, st.completed);
      st.toastEl = send({
        el: st.toastEl,
        tone: 'run',
        title: toastTitle(st, c),
        detail: st.okMsg || metaDetail(st, c),
        pct: c.total > 0 && (!st.realCountOnly || c.done > 0) ? c.fillPct : null,
        show: () => showTarget(st),
        closeable: false,
        duration: null,
      });
      return;
    }
    if (st.phase === 'ok') {
      if (st.toastDoneShown) return;
      const needToast = Boolean(!visible || st.forceToast || st.showToast || st.doneAction || st.doneDetail);
      if (!needToast) {
        if (st.toastEl && st.toastEl.isConnected) st.toastEl.remove();
        st.toastEl = null;
        return;
      }
      st.toastDoneShown = true;
      const c = countsOf(st.items, st.itemStates, st.completed);
      const action = st.doneAction || defaultDoneAction(st);
      const duration = typeof st.doneDuration === 'number' ? st.doneDuration
        : typeof st.toastDuration === 'number' ? st.toastDuration
        : action?.label === 'Undo' ? undefined : (action ? 7000 : TOAST_OK_MS);
      st.toastEl = send({
        el: st.toastEl,
        tone: 'ok',
        title: toastTitle(st, c),
        detail: st.doneDetail || st.okMsg || metaDetail(st, c),
        action,
        closeable: Boolean(st.doneAction),
        duration: st.doneDuration || duration,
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
      st.toastEl = send({
        el: st.toastEl,
        tone: st.phase === 'bad' && !st.taken ? 'bad' : 'warn',
        title: toastTitle(st, c),
        detail: st.okMsg || metaDetail(st, c),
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
    st.okTimer = window.setTimeout(() => {
      st.okTimer = null;
      const onDraw = st.onDraw;
      clearState(st.key);
      if (typeof onDraw === 'function') onDraw();
    }, OK_MS);
    const refresh = () => {
      if (typeof st.onDraw === 'function') st.onDraw();
      updateToast(st);
    };
    if (typeof st.onDraw === 'function') {
      if (inSync) window.queueMicrotask(refresh);
      else refresh();
    } else {
      const b = findByFocus(st.focus);
      if (b && onSameView(st)) paintButton(b, st);
      updateToast(st);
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
    const btn = (opts.btn && opts.btn.isConnected ? opts.btn : null) || findByFocus(focus);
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
      showToast: Boolean(opts.showToast),
      toastDuration: typeof opts.toastDuration === 'number' ? opts.toastDuration : null,
      itemNoun: opts.itemNoun || ['item', 'items'],
      itemWords: opts.itemWords || null,
      rowWords: opts.rowWords ? { ...DEFAULT_ROW_WORDS, ...opts.rowWords } : DEFAULT_ROW_WORDS,
      realCountOnly: Boolean(opts.realCountOnly),
      customOutcomes: Boolean(opts.customOutcomes),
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
      failedKeys: null,
      lostMsg: '',
      summary: '',
      retryKeys: [],
      doneText: '',
      okMsg: '',
      width: opts.kind === 'toggle' ? 0 : width,
      origLabel: (sameFocus && prev.origLabel) || (btn && btn.tagName !== 'SELECT' ? btn.textContent : ''),
      origNodes: (sameFocus && prev.origNodes) || (btn && opts.kind !== 'toggle' && btn.tagName !== 'SELECT' && btn.childNodes ? Array.from(btn.childNodes, (n) => n.cloneNode(true)) : null),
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
      inView: btn ? (isShown(btn) && onSameView(opts)) : true,
      startedAt: Date.now(),
      endedAt: null,
    };
    if (prev) {
      stopPoll(prev);
      stopOkTimer(prev);
      unobserve(prev);
      if (!sameFocus) {
        if (byFocus.get(prev.focus) === st.key) byFocus.delete(prev.focus);
        resetButtonEl(findByFocus(prev.focus), prev);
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
      progress({ completed, refs, currentKey, outcomes, summary } = {}) {
        if (states.get(st.key) !== st || st.phase !== 'run') return;
        if (refs) for (const [k, v] of Object.entries(refs)) st.refs.set(String(k), typeof v === 'string' ? { ref: v } : v);
        if (outcomes) applyOutcomes(st, outcomes);
        if (typeof summary === 'string') st.summary = summary;
        if (typeof completed === 'number' && Number.isFinite(completed)) st.completed = Math.max(st.completed, completed);
        if (!st.customOutcomes) {
          syncItems(st);
          if (currentKey && !st.refs.has(String(currentKey))) {
            for (const k of st.items) {
              if (st.itemStates.get(k)?.state === 'filing') st.itemStates.set(k, { state: 'waiting' });
            }
            st.itemStates.set(String(currentKey), { state: 'filing' });
          }
        }
        const b = findByFocus(st.focus);
        if (b) paintButton(b, st);
        updateToast(st);
      },
      ok({ count, refs, doneText, doneDetail, note, detail, action, doneAction, duration, doneDuration, toastDuration, forceToast, showToast, keepDisabled } = {}) {
        if (states.get(st.key) !== st) return;
        if (refs) for (const [k, v] of Object.entries(refs)) st.refs.set(String(k), typeof v === 'string' ? { ref: v } : v);
        for (const k of st.items) {
          const cur = st.itemStates.get(k);
          if (!cur || (cur.state !== 'filed' && cur.state !== 'skipped')) {
            const live = readItemMerged(st, k);
            st.itemStates.set(k, { state: 'filed', ref: live?.ref || '', url: live?.url || '' });
          }
        }
        if (doneText) st.done = doneText;
        st.okMsg = note ? String(note) : '';
        if (detail !== undefined) st.doneDetail = detail ? String(detail) : '';
        else st.doneDetail = doneDetail ? String(doneDetail) : '';
        if (action !== undefined) st.doneAction = action || null;
        if (doneAction !== undefined) st.doneAction = doneAction || null;
        if (duration !== undefined) st.doneDuration = duration;
        if (typeof doneDuration === 'number' && doneDuration > 0) st.doneDuration = doneDuration;
        if (typeof toastDuration === 'number') st.toastDuration = toastDuration;
        if (forceToast !== undefined) st.forceToast = Boolean(forceToast);
        if (showToast !== undefined) st.showToast = Boolean(showToast);
        if (keepDisabled !== undefined) st.keepDisabled = Boolean(keepDisabled);
        finishOk(st, typeof count === 'number' ? count : (st.total || 1));
      },
      fail({ reason, failedKey, failedKeys, refs, outcomes, retryKeys, summary, taken, takenTitle, forceToast } = {}) {
        if (states.get(st.key) !== st) return;
        stopPoll(st);
        if (refs) for (const [k, v] of Object.entries(refs)) st.refs.set(String(k), typeof v === 'string' ? { ref: v } : v);
        st.phase = 'bad';
        st.endedAt = Date.now();
        st.reason = String(reason || 'The request failed.');
        st.failedKey = failedKey != null ? String(failedKey) : null;
        st.failedKeys = Array.isArray(failedKeys) ? failedKeys.map(String) : null;
        st.taken = Boolean(taken);
        if (takenTitle) st.takenTitle = String(takenTitle);
        if (forceToast !== undefined) st.forceToast = Boolean(forceToast);
        if (outcomes) {
          st.customOutcomes = true;
          st.itemStates = new Map();
          applyOutcomes(st, outcomes);
          const c = countsOf(st.items, st.itemStates, st.completed);
          st.retryKeys = Array.isArray(retryKeys) ? retryKeys.map(String) : c.retryKeys;
          st.summary = typeof summary === 'string'
            ? summary
            : summaryText(c.filed, c.notFiled, c.notSent, c.skipped, st.itemWords);
        } else if (st.total > 0 && st.hasRows) {
          const res = classifyPartial(st.items, (k) => readItemMerged(st, k), st.reason, st.failedKey, st.failedKeys, st.itemWords);
          st.itemStates = res.itemStates;
          st.retryKeys = res.retryKeys;
          st.summary = res.summary;
        } else {
          st.summary = summary ? String(summary) : '';
        }
        st.toastDismissed = false;
        const b = findByFocus(st.focus);
        if (b && onSameView(st)) paintButton(b, st);
        if (typeof st.onDraw === 'function') st.onDraw();
        updateToast(st);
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
          else {
            const b = findByFocus(st.focus);
            if (b && onSameView(st)) paintButton(b, st);
          }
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

  function paintControl(btn, st, c) {
    btn.dataset.focus = st.focus;
    btn.dataset.afPhase = st.phase;
    clearSibling(btn, 'af-ring');
    clearSibling(btn, 'af-check');
    clearSibling(btn, 'af-why');
    clearSibling(btn, 'af-sum');
    if (st.phase === 'run') {
      btn.disabled = true;
      btn.setAttribute('aria-busy', 'true');
      const r = ringEl();
      r.dataset.forFocus = st.focus;
      btn.after(r);
    } else if (st.phase === 'ok') {
      btn.disabled = false;
      btn.removeAttribute('aria-busy');
      const ok = h('span', 'af-check', '✓');
      ok.dataset.forFocus = st.focus;
      ok.setAttribute('role', 'status');
      ok.setAttribute('aria-label', st.doneText || doneLabel(st, c.total || 1));
      btn.after(ok);
    } else if (st.phase === 'bad') {
      btn.disabled = false;
      btn.removeAttribute('aria-busy');
      putSibling(btn, 'af-why', st.reason, 'alert');
    } else if (st.phase === 'lost') {
      btn.disabled = false;
      btn.removeAttribute('aria-busy');
      putSibling(btn, 'af-sum', lostText(st, c), 'status');
    }
  }

  function paintButton(btn, st) {
    if (!btn) return;
    if (st.inline) { paintInline(btn, st); return; }
    rememberClick(btn);
    const c = syncItems(st);
    if (btn.tagName === 'SELECT') { paintControl(btn, st, c); return; }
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
    clearSibling(btn, 'af-ring');
    clearSibling(btn, 'af-check');
    if (st.phase === 'run') {
      if (!btn.disabled) btn.dataset.afDisabled = '1';
      btn.disabled = true;
      delete btn.dataset.afRetry;
      btn.classList.add('is-run');
      btn.setAttribute('aria-busy', 'true');
      const parts = [];
      if (c.total > 0 && (!st.realCountOnly || c.done > 0)) {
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
      saveAndSetOnclick(btn, noopClick);
    } else if (st.phase === 'ok') {
      if (!btn.disabled) btn.dataset.afDisabled = '1';
      btn.disabled = true;
      delete btn.dataset.afRetry;
      btn.classList.add('is-ok');
      const txt = h('span', null, `✓ ${st.doneText || doneLabel(st, c.total || 1)}`);
      txt.setAttribute('role', 'status');
      btn.replaceChildren(txt);
      clearSibling(btn, 'af-why');
      if (st.okMsg) putSibling(btn, 'af-sum', st.okMsg, 'status');
      else clearSibling(btn, 'af-sum');
      saveAndSetOnclick(btn, noopClick);
    } else if (st.phase === 'bad') {
      if (btn.dataset.afDisabled === '1') { btn.disabled = false; delete btn.dataset.afDisabled; }
      if (!st.taken) {
        if (btn.disabled) {
          delete btn.dataset.afRetry;
          restoreClick(btn);
          clearSibling(btn, 'af-why');
          clearSibling(btn, 'af-sum');
          return;
        }
        btn.dataset.afRetry = '1';
      }
      if (st.taken) {
        delete btn.dataset.afRetry;
        btn.disabled = true;
        btn.textContent = st.origLabel || btn.textContent;
        clearSibling(btn, 'af-sum');
        putSibling(btn, 'af-why', st.reason, 'alert');
        saveAndSetOnclick(btn, noopClick);
      } else {
        btn.disabled = false;
        btn.textContent = buttonRetryLabel(st, c);
        if (st.hasRows && c.total > 0) {
          clearSibling(btn, 'af-why');
          putSibling(btn, 'af-sum', st.summary || summaryText(c.filed, c.notFiled, c.notSent, c.skipped, st.itemWords), 'status');
        } else if (st.summary) {
          putSibling(btn, 'af-sum', st.summary, 'status');
          putSibling(btn, 'af-why', st.reason, 'alert');
        } else {
          clearSibling(btn, 'af-sum');
          putSibling(btn, 'af-why', st.reason, 'alert');
        }
        if (typeof st.onRetry === 'function') {
          saveAndSetOnclick(btn, () => {
            const keys = st.hasRows && c.total > 0 ? (st.retryKeys.length ? st.retryKeys.slice() : c.retryKeys.slice()) : [];
            st.onRetry(keys);
          });
        } else {
          restoreClick(btn);
        }
      }
    } else if (st.phase === 'lost') {
      if (btn.dataset.afDisabled === '1') { btn.disabled = false; delete btn.dataset.afDisabled; }
      delete btn.dataset.afRetry;
      if (btn.disabled) {
        restoreClick(btn);
        clearSibling(btn, 'af-why');
        putSibling(btn, 'af-sum', lostText(st, c), 'status');
        return;
      }
      const [doneW] = itemWordsOf(st.itemWords);
      btn.textContent = c.total > 0 && st.hasRows ? `${c.filed} of ${c.total} ${doneW}` : (st.origLabel || btn.textContent);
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
    if (btn.isConnected) observeBtn(st, btn);
    paintButton(btn, st);
    if (btn.isConnected) updateToast(st);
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
    const words = st?.rowWords || DEFAULT_ROW_WORDS;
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
    const w = st?.itemWords || null;
    if (info.state === 'waiting') {
      li.classList.add('is-wait');
      slot.append(window.DASH_APP.chip(w?.waitChip || words.waiting, 'quiet'));
    } else if (info.state === 'filing') {
      li.classList.add('is-now');
      slot.append(ringEl(), h('span', null, w?.activeChip || words.filing));
      slot.setAttribute('role', 'status');
    } else if (info.state === 'filed') {
      li.classList.add('is-done');
      slot.append(window.DASH_APP.chip(w?.doneChip || words.filed, 'ok'));
      const ref = info.ref || filedRef;
      if (ref) slot.append(linkForRef(ref, repoUrl));
    } else if (info.state === 'skipped') {
      li.classList.add('is-wait');
      slot.append(window.DASH_APP.chip(w?.skipChip || 'Skipped', 'quiet'));
      if (info.reason) {
        const why = h('span', 'af-sum');
        fillText(why, info.reason);
        slot.append(why);
      }
    } else if (info.state === 'not-filed') {
      li.classList.add('is-bad');
      const why = h('span', 'af-why');
      const fallback = w && !Array.isArray(w) && words.notFiled === DEFAULT_ROW_WORDS.notFiled ? 'Not done.' : `${words.notFiled}.`;
      fillText(why, info.reason || fallback);
      why.setAttribute('role', 'alert');
      slot.append(window.DASH_APP.chip(w?.badChip || words.notFiled, 'bad'), why);
    } else if (info.state === 'not-sent') {
      li.classList.add('is-wait');
      slot.append(window.DASH_APP.chip(w?.notSentChip || words.notSent, 'quiet'));
    }
    return slot;
  }

  function stateOf(key) { return states.get(key) || null; }
  function isRunning(key) { const s = states.get(key); return Boolean(s && s.phase === 'run'); }
  function isActive(key) { return states.has(key); }
  function setToastHandler(fn) { toastHandler = typeof fn === 'function' ? fn : null; }
  function refreshToasts() {
    for (const st of states.values()) {
      const btn = findByFocus(st.focus);
      if (!st.obs || st.obsEl !== btn) {
        st.inView = Boolean(btn && isShown(btn) && onSameView(st));
      }
      updateToast(st);
    }
  }

  window.ACT_FEEDBACK = {
    start,
    apply,
    sync,
    onSnapshot,
    rowState,
    stateOf,
    isRunning,
    isActive,
    setToastHandler,
    refreshToasts,
    clear: clearState,
    verbs,
    rules: { parseFailedKey, summaryText, countsOf, classifyPartial, hasReloadFiling, runningLabel, toastTitle, buttonRetryLabel },
  };
})();
