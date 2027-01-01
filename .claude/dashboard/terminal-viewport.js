// SPDX-License-Identifier: Apache-2.0
// Viewport resize, ResizeObserver, and visualViewport pinning shared by standalone /terminal and the Board shell (#3930).
(() => {
  'use strict';

  const KEYBOARD_SHRINK_MIN_PX = 100;
  const PINCH_ZOOM_MAX_SCALE = 1.01;
  const TURN_STABLE_MS = 300;
  const TURN_MAX_MS = 2000;

  function isHidden(win) {
    // index.html loads terminal-viewport.js without terminal-ui.js.
    if (typeof window.DASH_TERM_UI?.isHiddenViewport === 'function') {
      return window.DASH_TERM_UI.isHiddenViewport(win.innerWidth, win.innerHeight);
    }
    return (typeof win.innerWidth === 'number' && win.innerWidth <= 0)
      || (typeof win.innerHeight === 'number' && win.innerHeight <= 0);
  }

  function nowMs(win) {
    return win.performance && typeof win.performance.now === 'function'
      ? win.performance.now()
      : Date.now();
  }

  function orientationSource(win) {
    const orientation = win.screen && win.screen.orientation;
    return {
      source: orientation || win,
      event: orientation ? 'change' : 'orientationchange',
    };
  }

  function scrollToZero(win) {
    if ((win.scrollY || win.scrollX) && typeof win.scrollTo === 'function') {
      win.scrollTo(0, 0);
    }
  }

  function clearPin(win, targetEl, pinClass, heightVar, topVar) {
    targetEl.classList.remove(pinClass);
    targetEl.style.removeProperty(heightVar);
    targetEl.style.removeProperty(topVar);
    scrollToZero(win);
  }

  function readVvMetrics(win, vv) {
    const scale = Number(vv.scale);
    if (Number.isFinite(scale) && scale > PINCH_ZOOM_MAX_SCALE) return null;
    const innerW = Number(win.innerWidth);
    const innerH = Number(win.innerHeight);
    const vvH = Number(vv.height);
    if (!Number.isFinite(innerW) || !Number.isFinite(innerH) || !Number.isFinite(vvH) || innerW <= 0 || innerH <= 0 || vvH <= 0) return null;
    const rawTop = Number(vv.offsetTop);
    const safeTop = Number.isFinite(rawTop) && rawTop > 0 ? Math.round(rawTop) : 0;
    return { innerW, innerH, vvH, height: Math.round(vvH), safeTop };
  }

  function updateVvTracking(state, m, kbdOpen, extFocused, prevVvH, fullH) {
    if (!kbdOpen) {
      if (state.lastWidth !== m.innerW) {
        state.lastWidth = m.innerW;
        state.baseHeight = extFocused ? null : fullH;
      } else if (!extFocused) {
        state.baseHeight = fullH;
      } else if (state.baseHeight !== null && fullH !== state.baseHeight) {
        // While an external input has focus, a shrink may be either its soft keyboard or split screen;
        // clearing baseHeight lets recovery use minKbdHeight in both cases.
        state.baseHeight = fullH > state.baseHeight ? fullH : null;
      }
      state.shrunkForKeyboard = false;
      state.minKbdHeight = null;
      return;
    }
    if (state.lastWidth !== m.innerW) {
      state.lastWidth = m.innerW;
      state.baseHeight = null;
      state.shrunkForKeyboard = false;
      state.minKbdHeight = m.vvH;
      return;
    }
    const lowH = prevVvH !== null ? Math.min(prevVvH, m.vvH) : m.vvH;
    if (state.baseHeight !== null) {
      if (state.baseHeight - lowH >= KEYBOARD_SHRINK_MIN_PX) state.shrunkForKeyboard = true;
    } else if (state.minKbdHeight === null || lowH < state.minKbdHeight) {
      state.minKbdHeight = lowH;
    }
  }

  function allowOffset(opts, m, kbdOpen, extFocused) {
    if (m.vvH >= m.innerH - 1) return false;
    if (typeof opts.canKeepOffset === 'function') return Boolean(opts.canKeepOffset(m));
    return kbdOpen || extFocused;
  }

  function applyVvState(opts, state, m, afterTurn = false) {
    const {
      win,
      targetEl,
      heightVar,
      topVar,
      pinClass,
      onKeyboardDismissed,
      isKeyboardOpen,
      isExternalInputFocused,
    } = opts;
    const kbdOpen = Boolean(isKeyboardOpen && isKeyboardOpen());
    const fullH = Math.max(m.innerH, m.vvH);
    const prevVvH = state.lastVvH;
    state.lastVvH = m.vvH;
    const extFocused = !kbdOpen && Boolean(isExternalInputFocused && isExternalInputFocused());
    updateVvTracking(state, m, kbdOpen, extFocused, prevVvH, fullH);
    const keepOffset = allowOffset(opts, m, kbdOpen, extFocused);
    const safeTop = keepOffset ? m.safeTop : 0;
    if (m.vvH < m.innerH - 1 || safeTop > 0) {
      targetEl.style.setProperty(heightVar, `${m.height}px`);
      targetEl.style.setProperty(topVar, `${safeTop}px`);
      targetEl.classList.add(pinClass);
      state.pinned = true;
      if (afterTurn && !keepOffset) scrollToZero(win);
      return;
    }
    if (state.pinned) {
      state.pinned = false;
      clearPin(win, targetEl, pinClass, heightVar, topVar);
    } else if (afterTurn && !keepOffset) {
      scrollToZero(win);
    }
    if (!kbdOpen) return;
    const recovered = state.baseHeight !== null
      ? (state.shrunkForKeyboard && m.vvH >= state.baseHeight - 1)
      : (m.vvH - state.minKbdHeight >= KEYBOARD_SHRINK_MIN_PX);
    if (recovered) {
      state.shrunkForKeyboard = false;
      state.minKbdHeight = null;
      state.baseHeight = fullH;
      if (typeof onKeyboardDismissed === 'function') onKeyboardDismissed();
    }
  }

  let vvFitPending = false;

  function watchVisualViewport(opts) {
    const { win, targetEl, heightVar, topVar, pinClass, onHeightChange, onVvResize, isBrowserKbdFocused } = opts;
    const vv = win && win.visualViewport;
    if (!vv || !targetEl) return { sync: () => {}, dispose: () => {} };
    const vvState = { shrunkForKeyboard: false, lastHeight: null, lastVvH: null, lastWidth: null, baseHeight: null, minKbdHeight: null, pinned: false };

    let settleFrame = null;
    const orient = orientationSource(win);

    const cancelSettle = () => {
      if (settleFrame === null) return;
      if (typeof win.cancelAnimationFrame === 'function') win.cancelAnimationFrame(settleFrame);
      settleFrame = null;
    };

    const sync = (notifyHeight = true, afterTurn = false) => {
      if (settleFrame !== null && !afterTurn) return;
      const m = readVvMetrics(win, vv);
      if (!m) return;
      const heightChanged = vvState.lastHeight !== m.height;
      const browserKbd = Boolean(isBrowserKbdFocused && isBrowserKbdFocused());
      const willSchedule = Boolean(heightChanged && notifyHeight && !browserKbd && typeof onHeightChange === 'function');
      if (willSchedule) vvFitPending = true;
      try {
        applyVvState(opts, vvState, m, afterTurn);
      } finally {
        if (willSchedule) vvFitPending = false;
      }
      if (heightChanged) {
        vvState.lastHeight = m.height;
        if (notifyHeight && typeof onVvResize === 'function') onVvResize();
        if (willSchedule) onHeightChange();
      }
    };

    const startSettle = () => {
      cancelSettle();
      if (win.document?.hidden || isHidden(win)) return;
      if (typeof win.requestAnimationFrame !== 'function') {
        sync(true, true);
        return;
      }
      const started = nowMs(win);
      let lastSig = null;
      let stableSince = started;

      const tick = () => {
        settleFrame = null;
        if (win.document?.hidden || isHidden(win)) return;
        const now = nowMs(win);
        const m = readVvMetrics(win, vv);
        const sig = m ? `${m.innerW}x${m.innerH}:${m.height}:${m.safeTop}` : null;
        if (sig !== lastSig) {
          lastSig = sig;
          stableSince = now;
        }
        if (now - stableSince >= TURN_STABLE_MS || now - started >= TURN_MAX_MS) {
          sync(true, true);
          return;
        }
        settleFrame = win.requestAnimationFrame(tick);
      };

      settleFrame = win.requestAnimationFrame(tick);
    };

    const onVvEvent = () => sync(true);
    const onFront = () => {
      if (win.document?.hidden || isHidden(win)) {
        cancelSettle();
        return;
      }
      cancelSettle();
      sync(true, true);
    };
    vv.addEventListener('resize', onVvEvent);
    vv.addEventListener('scroll', onVvEvent);
    orient.source.addEventListener(orient.event, startSettle);
    win.addEventListener('pageshow', onFront);
    win.document?.addEventListener('visibilitychange', onFront);
    sync(false);

    return {
      sync,
      dispose: () => {
        cancelSettle();
        vv.removeEventListener('resize', onVvEvent);
        vv.removeEventListener('scroll', onVvEvent);
        orient.source.removeEventListener(orient.event, startSettle);
        win.removeEventListener('pageshow', onFront);
        win.document?.removeEventListener('visibilitychange', onFront);
        vvState.shrunkForKeyboard = false;
        vvState.lastHeight = null;
        vvState.lastVvH = null;
        vvState.lastWidth = null;
        vvState.baseHeight = null;
        vvState.minKbdHeight = null;
        if (vvState.pinned) {
          vvState.pinned = false;
          clearPin(win, targetEl, pinClass, heightVar, topVar);
        }
      },
    };
  }

  function browserVersion(ua) {
    for (const [name, token] of [
      ['Edge', /Edg(?:A|iOS)?\/([\d.]+)/], ['Opera', /OPR\/([\d.]+)/],
      ['Firefox', /(?:Firefox|FxiOS)\/([\d.]+)/], ['Chrome', /(?:Chrome|CriOS)\/([\d.]+)/],
      ['Safari', /Version\/([\d.]+).*Safari\//],
    ]) {
      const match = token.exec(ua);
      if (match) return name + '/' + match[1];
    }
    return 'Unknown';
  }

  function watchTurns(options) {
    const { win, embedded, renderer } = options;
    const { source, event } = orientationSource(win);
    const pending = new Map();
    let oldWidth = win.innerWidth;
    let oldHeight = win.innerHeight;

    function start() {
      const active = renderer();
      if (!active || win.document.hidden || isHidden(win)) return;
      const record = { oldWidth, oldHeight, renderer: active, embedded: Number(embedded),
        browser: browserVersion(win.navigator.userAgent) };
      measureTurn(options, record, pending);
    }
    function cancelHidden() {
      if (win.document.hidden || isHidden(win)) pending.forEach((stop) => stop());
    }
    source.addEventListener(event, start);
    win.document.addEventListener('visibilitychange', cancelHidden);
    return {
      cancelHidden,
      resized() {
        oldWidth = win.innerWidth;
        oldHeight = win.innerHeight;
        for (const record of pending.keys()) {
          record.width ??= oldWidth;
          record.height ??= oldHeight;
        }
      },
      dispose() {
        pending.forEach((stop) => stop());
        source.removeEventListener(event, start);
        win.document.removeEventListener('visibilitychange', cancelHidden);
      },
    };
  }

  function measureTurn({ win, counts, renderer, report }, record, pending) {
    const before = { ...counts };
    const started = win.performance.now();
    let last = started;
    let gap = 0;
    let frame;
    let observer;
    let total = 0;
    const add = (entries) => {
      for (const entry of entries) total += entry.duration;
    };
    if (win.PerformanceObserver?.supportedEntryTypes?.includes('longtask')) {
      observer = new win.PerformanceObserver((list) => add(list.getEntries()));
      observer.observe({ entryTypes: ['longtask'] });
    }
    function stop() {
      win.cancelAnimationFrame(frame);
      observer?.disconnect();
      pending.delete(record);
    }
    function tick() {
      const now = win.performance.now();
      gap = Math.max(gap, now - last);
      last = now;
      if (now - started < 15000) {
        frame = win.requestAnimationFrame(tick);
        return;
      }
      if (observer) {
        add(observer.takeRecords());
        record.longTaskMs = Math.round(total);
      }
      stop();
      if (gap < 1000 || !renderer() || win.document.hidden || isHidden(win)) return;
      for (const key of Object.keys(before)) record[key] = counts[key] - before[key];
      record.width ??= win.innerWidth;
      record.height ??= win.innerHeight;
      report({ ...record, gapMs: Math.round(gap) });
    }
    pending.set(record, stop);
    frame = win.requestAnimationFrame(tick);
  }

  function observePane(win, paneHostEl, onWindowResize) {
    if (typeof win.ResizeObserver !== 'function' || !paneHostEl) return null;
    const observer = new win.ResizeObserver((entries) => {
      if (Array.isArray(entries) && entries.length > 0 && entries.every((ev) => (
        ev && ev.contentRect && window.DASH_TERM_UI.isHiddenViewport(ev.contentRect.width, ev.contentRect.height)
      ))) return;
      onWindowResize();
    });
    observer.observe(paneHostEl);
    return observer;
  }

  // Keeps the class `upright` on the shell while the screen is upright, for terminal.css. In the Board, this page is a
  // frame under the header, which can be wider than high on an upright phone, so the Board's own page is asked.
  function watchUpright(win, shellEl) {
    const upright = win.parent.matchMedia?.('(orientation: portrait)');
    if (!upright) return () => {};
    const mark = () => shellEl.classList.toggle('upright', upright.matches);
    mark();
    upright.addEventListener('change', mark);
    return () => upright.removeEventListener('change', mark);
  }

  function watchTerminalViewport(options) {
    const { win, shellEl, paneHostEl, embedded, onLayout, onFit, onVvResize, isKeyboardOpen, isExternalInputFocused, isBrowserKbdFocused, onKeyboardDismissed } = options;
    const turns = watchTurns(options);
    const stopUpright = watchUpright(win, shellEl);
    let timer;
    const scheduleFit = () => {
      win.clearTimeout(timer);
      timer = win.setTimeout(() => {
        if (isHidden(win)) return;
        turns.resized();
        onLayout();
        onFit();
      }, 150);
    };
    const vvWatcher = embedded
      ? { sync: () => {}, dispose: () => {} }
      : watchVisualViewport({
        win,
        targetEl: shellEl,
        heightVar: '--term-vvh',
        topVar: '--term-vv-top',
        pinClass: 'vv-pin',
        onHeightChange: scheduleFit,
        onVvResize,
        isKeyboardOpen,
        isExternalInputFocused,
        isBrowserKbdFocused,
        onKeyboardDismissed,
      });

    const onWindowResize = () => {
      if (isHidden(win)) return turns.cancelHidden();
      vvWatcher.sync(false);
      scheduleFit();
    };
    win.addEventListener('resize', onWindowResize);

    const resizeObs = observePane(win, paneHostEl, onWindowResize);

    return () => {
      turns.dispose();
      stopUpright();
      win.clearTimeout(timer);
      win.removeEventListener('resize', onWindowResize);
      vvWatcher.dispose();
      resizeObs?.disconnect?.();
    };
  }

  function isMouseWheelSeq(data) {
    if (typeof data !== 'string' || !data.startsWith('\x1b[')) return false;
    const body = data.slice(2);
    return /^<(?:64|65|66|67);\d+;\d+[Mm]$/.test(body)
      || /^M[`abc]..$/.test(body);
  }

  function readBoxPadding(win, el) {
    const cs = win && typeof win.getComputedStyle === 'function' ? win.getComputedStyle(el) : null;
    const px = (prop) => (cs && typeof cs.getPropertyValue === 'function' ? (Number.parseFloat(cs.getPropertyValue(prop)) || 0) : 0);
    return { top: px('padding-top'), right: px('padding-right'), bottom: px('padding-bottom'), left: px('padding-left') };
  }

  function cursorScrollTarget(metrics, box) {
    if (!metrics || !box) return null;
    const { col, row, cols, rows } = metrics;
    const clientW = Number(box.clientWidth) || 0;
    const clientH = Number(box.clientHeight) || 0;
    const scrollW = Number(box.scrollWidth) || 0;
    const scrollH = Number(box.scrollHeight) || 0;
    const curLeft = Number(box.scrollLeft) || 0;
    const padTop = Number(box.padTop) || 0;
    const padRight = Number(box.padRight) || 0;
    const padBottom = Number(box.padBottom) || 0;
    const padLeft = Number(box.padLeft) || 0;
    const maxTop = Math.max(0, scrollH - clientH);
    const maxLeft = Math.max(0, scrollW - clientW);
    const innerW = Math.max(0, scrollW - padLeft - padRight);
    const innerH = Math.max(0, scrollH - padTop - padBottom);
    const cellW = metrics.cellWidth > 0 ? metrics.cellWidth : (cols > 0 && innerW > 0 ? innerW / cols : 0);
    const cellH = metrics.cellHeight > 0 ? metrics.cellHeight : (rows > 0 && innerH > 0 ? innerH / rows : 0);
    let scrollTop = Number(box.scrollTop) || 0;
    let scrollLeft = curLeft;
    if (cellH > 0 && clientH > 0 && maxTop > 0) {
      const rowBottom = padTop + (row + 1) * cellH + padBottom;
      scrollTop = Math.min(maxTop, Math.max(0, Math.round(rowBottom - clientH)));
    } else if (maxTop === 0) {
      scrollTop = 0;
    }
    if (cellW > 0 && clientW > 0 && maxLeft > 0) {
      const colLeft = padLeft + col * cellW;
      const colRight = padLeft + (col + 1) * cellW + padRight;
      if (colLeft < curLeft + padLeft) {
        scrollLeft = Math.max(0, Math.round(colLeft - padLeft));
      } else if (colRight > curLeft + clientW) {
        scrollLeft = Math.min(maxLeft, Math.round(colRight - clientW));
      }
    } else if (maxLeft === 0) {
      scrollLeft = 0;
    }
    return { scrollTop, scrollLeft };
  }

  function writeCanvasScroll(entry, nextTop, nextLeft) {
    const el = entry && entry.canvas;
    if (!el) return false;
    let changed = false;
    entry.expectedScrollTop = nextTop;
    entry.expectedScrollLeft = nextLeft;
    if (el.scrollTop !== nextTop) {
      el.scrollTop = nextTop;
      changed = true;
    }
    if (el.scrollLeft !== nextLeft) {
      el.scrollLeft = nextLeft;
      changed = true;
    }
    // Re-read in case the browser clamped scrollTop or scrollLeft.
    entry.expectedScrollTop = el.scrollTop;
    entry.expectedScrollLeft = el.scrollLeft;
    return changed;
  }

  function revealEntryCursor(entry, win) {
    if (!entry || entry.disposed || !entry.adapter || !entry.canvas || entry.followPaused) return false;
    const metrics = typeof entry.adapter.getCursorMetrics === 'function' ? entry.adapter.getCursorMetrics() : null;
    if (!metrics) return false;
    if (!entry.passive && metrics.viewportY < metrics.baseY && typeof entry.adapter.scrollToBottom === 'function') {
      entry.programmaticTermScroll = true;
      try { entry.adapter.scrollToBottom(); } finally { entry.programmaticTermScroll = false; }
    }
    const el = entry.canvas;
    const pad = readBoxPadding(win, el);
    const target = cursorScrollTarget(metrics, {
      clientWidth: el.clientWidth,
      clientHeight: el.clientHeight,
      scrollWidth: el.scrollWidth,
      scrollHeight: el.scrollHeight,
      scrollTop: el.scrollTop,
      scrollLeft: el.scrollLeft,
      padTop: pad.top,
      padRight: pad.right,
      padBottom: pad.bottom,
      padLeft: pad.left,
    });
    if (!target) return false;
    return writeCanvasScroll(entry, target.scrollTop, target.scrollLeft);
  }

  function restoreEntryScroll(entry) {
    if (!entry || entry.disposed || !entry.canvas) return;
    entry.followPaused = false;
    if (entry.adapter && typeof entry.adapter.setFollowPaused === 'function') entry.adapter.setFollowPaused(false);
    if (!entry.passive && entry.adapter && typeof entry.adapter.scrollToBottom === 'function') {
      entry.programmaticTermScroll = true;
      try { entry.adapter.scrollToBottom(); } finally { entry.programmaticTermScroll = false; }
    }
    const el = entry.canvas;
    const maxTop = entry.passive ? Math.max(0, (Number(el.scrollHeight) || 0) - (Number(el.clientHeight) || 0)) : 0;
    const nextLeft = entry.passive ? (Number(el.scrollLeft) || 0) : 0;
    writeCanvasScroll(entry, maxTop, nextLeft);
    if (entry.adapter && typeof entry.adapter.refresh === 'function') entry.adapter.refresh();
  }

  function pauseCursorFollow(entry) {
    if (!entry || entry.disposed) return;
    entry.expectedScrollTop = null;
    entry.expectedScrollLeft = null;
    if (entry.followPaused) return;
    entry.followPaused = true;
    if (entry.adapter && typeof entry.adapter.setFollowPaused === 'function') entry.adapter.setFollowPaused(true);
  }

  function handleCanvasScroll(entry, isKeyboardOpen) {
    if (!entry || entry.disposed || !entry.canvas || !isKeyboardOpen) return false;
    const el = entry.canvas;
    const top = Number(el.scrollTop) || 0;
    const left = Number(el.scrollLeft) || 0;
    const expTop = entry.expectedScrollTop;
    const expLeft = entry.expectedScrollLeft;
    if (expTop !== null && expTop !== undefined && Math.abs(top - expTop) <= 1
        && (expLeft === null || expLeft === undefined || Math.abs(left - expLeft) <= 1)) {
      return false;
    }
    pauseCursorFollow(entry);
    return true;
  }

  function handleTermScroll(entry, isKeyboardOpen) {
    if (!entry || entry.disposed || !isKeyboardOpen || entry.programmaticTermScroll) return false;
    const metrics = entry.adapter && typeof entry.adapter.getCursorMetrics === 'function'
      ? entry.adapter.getCursorMetrics()
      : null;
    if (!metrics || !(metrics.viewportY < metrics.baseY)) return false;
    pauseCursorFollow(entry);
    return true;
  }

  function resumeCursorFollow(entry, isKeyboardOpen, win) {
    if (!entry || entry.disposed) return;
    entry.followPaused = false;
    if (entry.adapter && typeof entry.adapter.setFollowPaused === 'function') entry.adapter.setFollowPaused(false);
    if (isKeyboardOpen) revealEntryCursor(entry, win);
    else restoreEntryScroll(entry);
  }

  function syncEntryCursor(entry, isKeyboardOpen, win) {
    if (!entry || entry.disposed || !isKeyboardOpen) return false;
    return revealEntryCursor(entry, win);
  }

  function syncKeyboardChrome(ctx) {
    const { els, ui, actions } = ctx;
    const open = Boolean(ui && ui.keyboardOpen);
    if (els && els.shell && els.shell.classList) {
      els.shell.classList.toggle('keyboard-open', open);
    }
    if (els && els.sbar) els.sbar.hidden = open;
    if (ui.lastChromeKeyboardOpen === open) return;
    const hadPrev = ui.lastChromeKeyboardOpen !== undefined;
    ui.lastChromeKeyboardOpen = open;
    if (!hadPrev && !open) return;
    if (window.parent && window.parent !== window && typeof window.parent.postMessage === 'function') {
      window.parent.postMessage({ type: 'conveyor-term-keyboard-state', open }, window.location.origin);
    }
    if (actions && typeof actions.onKeyboardChromeChange === 'function') {
      actions.onKeyboardChromeChange(open, { deferFit: vvFitPending });
    }
  }

  window.DASH_TERM_VIEWPORT = Object.freeze({
    KEYBOARD_SHRINK_MIN_PX,
    watchVisualViewport,
    watchTerminalViewport,
    isMouseWheelSeq,
    cursorScrollTarget,
    revealEntryCursor,
    restoreEntryScroll,
    handleCanvasScroll,
    handleTermScroll,
    resumeCursorFollow,
    syncEntryCursor,
    syncKeyboardChrome,
  });
})();
