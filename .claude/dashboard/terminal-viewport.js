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

  function applyVvState(opts, state, m) {
    const { win, targetEl, heightVar, topVar, pinClass, onKeyboardDismissed, isKeyboardOpen } = opts;
    const kbdOpen = Boolean(isKeyboardOpen && isKeyboardOpen());
    if (!kbdOpen) {
      state.lastWidth = m.innerW;
      state.baseHeight = Math.max(m.innerH, m.vvH);
      state.shrunkForKeyboard = false;
      state.minKbdHeight = null;
    } else if (state.lastWidth !== m.innerW) {
      state.lastWidth = m.innerW;
      state.baseHeight = null;
      state.shrunkForKeyboard = false;
      state.minKbdHeight = m.vvH;
    } else if (state.baseHeight !== null) {
      if (state.baseHeight - m.vvH >= KEYBOARD_SHRINK_MIN_PX) state.shrunkForKeyboard = true;
    } else if (m.vvH < state.minKbdHeight) {
      state.minKbdHeight = m.vvH;
    }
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
      state.baseHeight = Math.max(m.innerH, m.vvH);
      if (typeof onKeyboardDismissed === 'function') onKeyboardDismissed();
    }
  }

  function watchVisualViewport(opts) {
    const { win, targetEl, heightVar, topVar, pinClass, onHeightChange } = opts;
    const vv = win && win.visualViewport;
    if (!vv || !targetEl) return { sync: () => {}, dispose: () => {} };
    const vvState = { shrunkForKeyboard: false, lastHeight: null, lastWidth: null, baseHeight: null, minKbdHeight: null, pinned: false };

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

  function watchTerminalViewport(opts) {
    const { win, shellEl, paneHostEl, embedded, onLayout, onFit, isKeyboardOpen, onKeyboardDismissed } = opts;
    const vvWatcher = embedded
      ? { sync: () => {}, dispose: () => {} }
      : watchVisualViewport({
        win,
        targetEl: shellEl,
        heightVar: '--term-vvh',
        topVar: '--term-vv-top',
        pinClass: 'vv-pin',
        onHeightChange: onFit,
        isKeyboardOpen,
        onKeyboardDismissed,
      });

    const onWindowResize = () => {
      if (isHidden(win)) return;
      onLayout();
      vvWatcher.sync(false);
      onFit();
    };
    win.addEventListener('resize', onWindowResize);

    let resizeObs = null;
    if (typeof win.ResizeObserver === 'function' && paneHostEl) {
      resizeObs = new win.ResizeObserver((entries) => {
        if (Array.isArray(entries) && entries.length > 0 && entries.every((ev) => (
          ev && ev.contentRect && window.DASH_TERM_UI.isHiddenViewport(ev.contentRect.width, ev.contentRect.height)
        ))) return;
        onFit();
      });
      resizeObs.observe(paneHostEl);
    }

    return () => {
      win.removeEventListener('resize', onWindowResize);
      vvWatcher.dispose();
      if (resizeObs && typeof resizeObs.disconnect === 'function') resizeObs.disconnect();
      resizeObs = null;
    };
  }

  window.DASH_TERM_VIEWPORT = Object.freeze({
    watchVisualViewport,
    watchTerminalViewport,
  });
})();
