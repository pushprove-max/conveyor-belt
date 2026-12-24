// SPDX-License-Identifier: Apache-2.0
// Viewport resize, ResizeObserver, and visualViewport pinning shared by standalone /terminal and the Board shell (#3930).
(() => {
  'use strict';

  const KEYBOARD_SHRINK_MIN_PX = 100;
  const PINCH_ZOOM_MAX_SCALE = 1.01;

  function isHidden(win) {
    return window.DASH_TERM_UI.isHiddenViewport(win.innerWidth, win.innerHeight);
  }

  function clearPin(win, targetEl, pinClass, heightVar, topVar) {
    targetEl.classList.remove(pinClass);
    targetEl.style.removeProperty(heightVar);
    targetEl.style.removeProperty(topVar);
    if ((win.scrollY || win.scrollX) && typeof win.scrollTo === 'function') {
      win.scrollTo(0, 0);
    }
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

  function applyVvState(opts, state, m) {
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
    if (m.vvH < m.innerH - 1 || m.safeTop > 0) {
      targetEl.style.setProperty(heightVar, `${m.height}px`);
      targetEl.style.setProperty(topVar, `${m.safeTop}px`);
      targetEl.classList.add(pinClass);
      state.pinned = true;
      return;
    }
    if (state.pinned) {
      state.pinned = false;
      clearPin(win, targetEl, pinClass, heightVar, topVar);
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

  function watchVisualViewport(opts) {
    const { win, targetEl, heightVar, topVar, pinClass, onHeightChange } = opts;
    const vv = win && win.visualViewport;
    if (!vv || !targetEl) return { sync: () => {}, dispose: () => {} };
    const vvState = { shrunkForKeyboard: false, lastHeight: null, lastVvH: null, lastWidth: null, baseHeight: null, minKbdHeight: null, pinned: false };

    const sync = (notifyHeight = true) => {
      const m = readVvMetrics(win, vv);
      if (!m) return;
      applyVvState(opts, vvState, m);
      if (vvState.lastHeight !== m.height) {
        vvState.lastHeight = m.height;
        if (notifyHeight && typeof onHeightChange === 'function') onHeightChange();
      }
    };

    const onVvEvent = () => sync(true);
    vv.addEventListener('resize', onVvEvent);
    vv.addEventListener('scroll', onVvEvent);
    sync(false);

    return {
      sync,
      dispose: () => {
        vv.removeEventListener('resize', onVvEvent);
        vv.removeEventListener('scroll', onVvEvent);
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
    const orientation = win.screen.orientation;
    const source = orientation || win;
    const event = orientation ? 'change' : 'orientationchange';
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

  function watchTerminalViewport(options) {
    const { win, shellEl, paneHostEl, embedded, onLayout, onFit, isKeyboardOpen, isExternalInputFocused, onKeyboardDismissed } = options;
    const turns = watchTurns(options);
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
        isKeyboardOpen,
        isExternalInputFocused,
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
      win.clearTimeout(timer);
      win.removeEventListener('resize', onWindowResize);
      vvWatcher.dispose();
      resizeObs?.disconnect?.();
    };
  }

  window.DASH_TERM_VIEWPORT = Object.freeze({
    watchVisualViewport,
    watchTerminalViewport,
  });
})();
