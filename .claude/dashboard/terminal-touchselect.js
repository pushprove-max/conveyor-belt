// SPDX-License-Identifier: Apache-2.0
// Touch word selection, drag handles, and floating Copy button for /terminal (#3947).
// Loaded on /terminal before parts/ct-term.js; stays out of index.html and the main Board bundle.
(() => {
  'use strict';

  const TOUCH_HOLD_MS = 350;
  const TOUCH_MOVE_CANCEL_PX = 8;
  const HANDLE_DOT_HALF = 7;
  const HANDLE_BOX_SIZE = 44;
  const COPY_GAP_PX = 8;
  const FALLBACK_BTN_W = 54;
  const FALLBACK_BTN_H = 26;

  function idxToCell(idx, cols) {
    return { row: Math.floor(idx / cols), col: idx % cols };
  }

  function isSpaceCell(line, col) {
    if (!line || typeof line.getCell !== 'function') return true;
    const cell = line.getCell(col);
    if (!cell) return true;
    if (typeof cell.getWidth === 'function' && cell.getWidth() === 0) return false;
    const ch = typeof cell.getChars === 'function' ? cell.getChars() : '';
    return ch === '' || /^\s+$/.test(ch);
  }

  function isSpaceCellAt(buffer, cols, idx) {
    return isSpaceCell(buffer.getLine(Math.floor(idx / cols)), idx % cols);
  }

  function logicalLineBounds(buffer, row) {
    let topRow = row;
    while (topRow > 0) {
      const cur = buffer.getLine(topRow);
      if (!cur || !cur.isWrapped) break;
      topRow -= 1;
    }
    let botRow = row;
    const maxLen = typeof buffer.length === 'number' ? buffer.length : Infinity;
    while (botRow + 1 < maxLen) {
      const next = buffer.getLine(botRow + 1);
      if (!next || !next.isWrapped) break;
      botRow += 1;
    }
    return { topRow, botRow };
  }

  function wordRangeAt(buffer, cols, cell) {
    const single = { row: cell.row, col: cell.col };
    if (!buffer || typeof buffer.getLine !== 'function' || !(cols > 0)) {
      return { start: single, end: { row: cell.row, col: cell.col } };
    }
    const line = buffer.getLine(cell.row);
    if (!line || isSpaceCell(line, cell.col)) {
      return { start: single, end: { row: cell.row, col: cell.col } };
    }
    const { topRow, botRow } = logicalLineBounds(buffer, cell.row);
    const minIdx = topRow * cols;
    const maxIdx = botRow * cols + cols - 1;
    const hitIdx = cell.row * cols + cell.col;
    let left = hitIdx;
    while (left > minIdx && !isSpaceCellAt(buffer, cols, left - 1)) left -= 1;
    let right = hitIdx;
    while (right < maxIdx && !isSpaceCellAt(buffer, cols, right + 1)) right += 1;
    return { start: idxToCell(left, cols), end: idxToCell(right, cols) };
  }

  function extendWordRange(wordStart, wordEnd, cur, cols) {
    const wStartIdx = wordStart.row * cols + wordStart.col;
    const wEndIdx = wordEnd.row * cols + wordEnd.col;
    const curIdx = cur.row * cols + cur.col;
    if (curIdx < wStartIdx) return { start: { row: cur.row, col: cur.col }, end: { row: wordEnd.row, col: wordEnd.col } };
    if (curIdx > wEndIdx) return { start: { row: wordStart.row, col: wordStart.col }, end: { row: cur.row, col: cur.col } };
    return { start: { row: wordStart.row, col: wordStart.col }, end: { row: wordEnd.row, col: wordEnd.col } };
  }

  function swapHandleRange(fixed, cur, dragging, cols) {
    const fixedIdx = fixed.row * cols + fixed.col;
    const curIdx = cur.row * cols + cur.col;
    if (curIdx <= fixedIdx) {
      return {
        start: { row: cur.row, col: cur.col },
        end: { row: fixed.row, col: fixed.col },
        dragging: dragging === 'end' ? 'start' : dragging,
      };
    }
    return {
      start: { row: fixed.row, col: fixed.col },
      end: { row: cur.row, col: cur.col },
      dragging: dragging === 'start' ? 'end' : dragging,
    };
  }

  function copyButtonPos(hostW, hostH, btnW, btnH, firstRowTop, lastRowBottom, centerX) {
    let top = firstRowTop - btnH - COPY_GAP_PX;
    if (top < 0) top = lastRowBottom + COPY_GAP_PX;
    if (top + btnH > hostH) top = Math.max(0, hostH - btnH);
    const left = Math.min(Math.max(0, centerX - btnW / 2), Math.max(0, hostW - btnW));
    return { left, top };
  }

  function selectCellRange(term, cols, start, cur) {
    if (!term || typeof term.select !== 'function') return;
    const startIdx = start.row * cols + start.col;
    const curIdx = cur.row * cols + cur.col;
    if (curIdx >= startIdx) term.select(start.col, start.row, curIdx - startIdx + 1);
    else term.select(cur.col, cur.row, startIdx - curIdx + 1);
  }

  function positionFromSelection(term, cols) {
    if (!term || typeof term.getSelectionPosition !== 'function') return null;
    const pos = term.getSelectionPosition();
    if (!pos || !pos.start || !pos.end) return null;
    const endRow = pos.end.x > 0 ? pos.end.y : pos.end.y - 1;
    const endCol = pos.end.x > 0 ? pos.end.x - 1 : Math.max(0, cols - 1);
    return { start: { row: pos.start.y, col: pos.start.x }, end: { row: endRow, col: endCol } };
  }

  function readViewportY(term) {
    const active = term && term.buffer && term.buffer.active;
    return active && typeof active.viewportY === 'number' ? active.viewportY : 0;
  }

  function clampHandleCenter(raw, maxSize) {
    const upper = Math.max(HANDLE_DOT_HALF, maxSize - HANDLE_DOT_HALF);
    return Math.min(upper, Math.max(HANDLE_DOT_HALF, raw));
  }

  function placeHandle(el, visible, rawX, rawY, hostW, hostH) {
    el.hidden = !visible;
    if (!visible) return;
    const cx = clampHandleCenter(rawX, hostW);
    const cy = clampHandleCenter(rawY + HANDLE_DOT_HALF, hostH);
    const half = HANDLE_BOX_SIZE / 2;
    el.style.left = `${cx - half}px`;
    el.style.top = `${cy - half}px`;
  }

  function makeButton(doc, cls, label, text) {
    const btn = doc.createElement('button');
    btn.type = 'button';
    btn.className = cls;
    btn.tabIndex = -1;
    if (label) btn.setAttribute('aria-label', label);
    if (text) btn.textContent = text;
    return btn;
  }

  function stopMouseFocus(ev) {
    if (ev && typeof ev.preventDefault === 'function') ev.preventDefault();
    if (ev && typeof ev.stopPropagation === 'function') ev.stopPropagation();
  }

  function readOverlayFrame(state, container, helpers) {
    const metrics = helpers.readTouchMetrics(state);
    if (!metrics) return null;
    const hostRect = container && typeof container.getBoundingClientRect === 'function'
      ? container.getBoundingClientRect() : metrics.rect;
    const hostW = hostRect.width > 0 ? hostRect.width : metrics.rect.width;
    const hostH = hostRect.height > 0 ? hostRect.height : metrics.rect.height;
    return {
      cell: metrics.cell,
      rect: metrics.rect,
      hostW,
      hostH,
      offX: metrics.rect.left - hostRect.left,
      offY: metrics.rect.top - hostRect.top,
    };
  }

  function copyCenterX(frame, state, start, end) {
    if (start.row === end.row) {
      return frame.offX + ((start.col + end.col + 1) / 2) * frame.cell.width;
    }
    return frame.offX + Math.max(0, state.cols * frame.cell.width) / 2;
  }

  function positionOverlay(ts, state, term, container, helpers) {
    if (!ts.active || !ts.start || !ts.end) {
      hideOverlay(ts);
      return;
    }
    const frame = readOverlayFrame(state, container, helpers);
    if (!frame) return;
    const vpY = readViewportY(term);
    const visTop = vpY;
    const visBot = vpY + state.rows - 1;
    const startVis = ts.start.row >= visTop && ts.start.row <= visBot;
    const endVis = ts.end.row >= visTop && ts.end.row <= visBot;
    if (!startVis && !endVis) {
      hideOverlay(ts);
      return;
    }
    ensureOverlay(ts, state.doc, container);
    ts.layer.hidden = false;
    placeHandle(
      ts.startHandle, startVis,
      frame.offX + ts.start.col * frame.cell.width,
      frame.offY + (ts.start.row - vpY + 1) * frame.cell.height,
      frame.hostW, frame.hostH,
    );
    placeHandle(
      ts.endHandle, endVis,
      frame.offX + (ts.end.col + 1) * frame.cell.width,
      frame.offY + (ts.end.row - vpY + 1) * frame.cell.height,
      frame.hostW, frame.hostH,
    );
    ts.copyBtn.hidden = ts.dragging;
    if (ts.dragging) return;
    const firstRowTop = frame.offY + Math.max(0, ts.start.row - vpY) * frame.cell.height;
    const lastRowBottom = frame.offY + (Math.min(state.rows - 1, ts.end.row - vpY) + 1) * frame.cell.height;
    const btnW = ts.copyBtn.offsetWidth || FALLBACK_BTN_W;
    const btnH = ts.copyBtn.offsetHeight || FALLBACK_BTN_H;
    const pos = copyButtonPos(frame.hostW, frame.hostH, btnW, btnH, firstRowTop, lastRowBottom, copyCenterX(frame, state, ts.start, ts.end));
    ts.copyBtn.style.left = `${pos.left}px`;
    ts.copyBtn.style.top = `${pos.top}px`;
  }

  function hideOverlay(ts) {
    if (!ts.layer) return;
    ts.layer.hidden = true;
    ts.startHandle.hidden = true;
    ts.endHandle.hidden = true;
    ts.copyBtn.hidden = true;
  }

  function clearOverlayState(ts) {
    ts.gen += 1;
    ts.active = false;
    ts.dragging = false;
    ts.dragEnd = null;
    ts.dragTouchId = null;
    ts.dragFixed = null;
    ts.start = null;
    ts.end = null;
    ts.wordStart = null;
    ts.wordEnd = null;
    hideOverlay(ts);
  }

  function applySelection(ts, state, term, start, end) {
    ts.start = { row: start.row, col: start.col };
    ts.end = { row: end.row, col: end.col };
    ts.inSelect = true;
    try {
      selectCellRange(term, state.cols, ts.start, ts.end);
    } finally {
      ts.inSelect = false;
    }
  }

  function ensureOverlay(ts, doc, container) {
    if (ts.layer) return;
    const layer = doc.createElement('div');
    layer.className = 'touch-sel-layer';
    layer.hidden = true;
    const startHandle = makeButton(doc, 'touch-sel-handle touch-sel-handle-start', 'Selection start handle', '');
    startHandle.dataset.handle = 'start';
    const endHandle = makeButton(doc, 'touch-sel-handle touch-sel-handle-end', 'Selection end handle', '');
    endHandle.dataset.handle = 'end';
    const copyBtn = makeButton(doc, 'btn btn-primary touch-sel-copy', 'Copy selected text', 'Copy');
    layer.append(startHandle, endHandle, copyBtn);
    container.appendChild(layer);
    ts.layer = layer;
    ts.startHandle = startHandle;
    ts.endHandle = endHandle;
    ts.copyBtn = copyBtn;
    ts.bindOverlay(startHandle, endHandle, copyBtn);
  }

  function createTouchSelState(bindOverlay) {
    return {
      gen: 0,
      active: false,
      inSelect: false,
      dragging: false,
      panX: false,
      dragEnd: null,
      dragTouchId: null,
      dragFixed: null,
      copying: false,
      preservingForNotice: false,
      start: null,
      end: null,
      wordStart: null,
      wordEnd: null,
      layer: null,
      startHandle: null,
      endHandle: null,
      copyBtn: null,
      subs: [],
      bindOverlay,
    };
  }

  function notifyHost(state, text, sticky) {
    if (typeof state.onNotice === 'function') state.onNotice(text, Boolean(sticky));
  }

  function shiftCell(cell, dRow) {
    if (!cell) return null;
    const row = cell.row + dRow;
    return row < 0 ? { row: 0, col: 0 } : { row, col: cell.col };
  }

  function snapshotSelection(ts, term) {
    const active = term && term.buffer && term.buffer.active;
    const meta = active && typeof active.length === 'number'
      && typeof active.baseY === 'number' && typeof active.cursorY === 'number'
      ? { length: active.length, baseY: active.baseY, cursorY: active.cursorY }
      : null;
    return {
      meta,
      start: shiftCell(ts.start, 0),
      end: shiftCell(ts.end, 0),
      wordStart: shiftCell(ts.wordStart, 0),
      wordEnd: shiftCell(ts.wordEnd, 0),
      dragFixed: shiftCell(ts.dragFixed, 0),
    };
  }

  function countResizeTrim(prevMeta, nextActive, prevRows, nextRows) {
    if (!prevMeta || !nextActive || typeof nextActive.length !== 'number' || !(prevRows > nextRows)) return 0;
    const dRows = prevRows - nextRows;
    const pops = Math.max(0, Math.min(
      dRows,
      prevMeta.length - (prevMeta.baseY + prevMeta.cursorY + 1),
      prevMeta.length - (nextRows + prevMeta.baseY),
    ));
    return Math.max(0, prevMeta.length - nextActive.length - pops);
  }

  function restoreAfterResize(ts, state, term, clearAll, saved, prevRows) {
    const nextActive = term && term.buffer && term.buffer.active;
    const trimmed = countResizeTrim(saved.meta, nextActive, prevRows, state.rows);
    const endRow = saved.end.row - trimmed;
    if (endRow < 0 || (nextActive && typeof nextActive.length === 'number' && endRow >= nextActive.length)) {
      clearAll();
      return false;
    }
    const nextStart = shiftCell(saved.start, -trimmed);
    const nextEnd = { row: endRow, col: saved.end.col };
    ts.wordStart = shiftCell(saved.wordStart, -trimmed);
    ts.wordEnd = shiftCell(saved.wordEnd, -trimmed);
    ts.dragFixed = shiftCell(saved.dragFixed, -trimmed);
    if (trimmed > 0 || (typeof term.hasSelection === 'function' && !term.hasSelection())) {
      applySelection(ts, state, term, nextStart, nextEnd);
    } else {
      ts.start = nextStart;
      ts.end = nextEnd;
    }
    return true;
  }

  function resizeWithSelection(ts, state, term, el, helpers, clearAll, colsChanged, prevRows, runResize) {
    if (!ts.active || !ts.preservingForNotice || colsChanged) {
      runResize();
      if (ts.active) clearAll();
      return;
    }
    if (!syncFromTerm(ts, state, term)) { runResize(); return; }
    if (!ts.start || !ts.end) { runResize(); clearAll(); return; }
    const saved = snapshotSelection(ts, term);
    const prevInSelect = ts.inSelect;
    ts.inSelect = true;
    try {
      runResize();
    } finally {
      ts.inSelect = prevInSelect;
    }
    if (state.disposed || !ts.active) return;
    if (restoreAfterResize(ts, state, term, clearAll, saved, prevRows)) {
      positionOverlay(ts, state, term, el, helpers);
    }
  }

  function preserveSelection(ts, fn) {
    const prev = ts.preservingForNotice;
    ts.preservingForNotice = true;
    try {
      return fn();
    } finally {
      ts.preservingForNotice = prev;
    }
  }

  function notifyCopyFail(ts, state, term, container, helpers, paste, gen) {
    preserveSelection(ts, () => notifyHost(state, paste.COPY_FAIL_NOTICE, true));
    if (!state.disposed && ts.gen === gen && ts.active) {
      positionOverlay(ts, state, term, container, helpers);
    }
  }

  function handleCopyClick(ts, state, term, container, helpers, clearAll, ev) {
    if (ev && typeof ev.stopPropagation === 'function') ev.stopPropagation();
    if (state.disposed || !ts.active || ts.copying) return;
    const text = term && typeof term.getSelection === 'function' ? term.getSelection() : '';
    if (!text) {
      clearAll();
      return;
    }
    const paste = state.win && state.win.DASH_TERM_PASTE;
    const gen = ts.gen;
    ts.copying = true;
    const onFail = () => {
      ts.copying = false;
      if (state.disposed || ts.gen !== gen || !ts.active) return;
      notifyCopyFail(ts, state, term, container, helpers, paste, gen);
    };
    Promise.resolve(paste.writeClipboardText(text)).then((copied) => {
      ts.copying = false;
      if (state.disposed || ts.gen !== gen || !ts.active) return;
      if (!copied) { notifyCopyFail(ts, state, term, container, helpers, paste, gen); return; }
      clearAll();
      notifyHost(state, paste.COPY_OK_NOTICE, false);
    }, onFail);
  }

  function shiftAnchors(ts, prevEnd, nextPos) {
    const dRow = prevEnd ? nextPos.end.row - prevEnd.row : 0;
    if (dRow === 0) return;
    if (ts.dragFixed) ts.dragFixed = shiftCell(ts.dragFixed, dRow);
    if (ts.wordStart) ts.wordStart = shiftCell(ts.wordStart, dRow);
    if (ts.wordEnd) ts.wordEnd = shiftCell(ts.wordEnd, dRow);
  }

  function syncFromTerm(ts, state, term) {
    if (typeof term.hasSelection === 'function' && !term.hasSelection()) {
      clearOverlayState(ts);
      return false;
    }
    const pos = positionFromSelection(term, state.cols);
    if (pos) {
      shiftAnchors(ts, ts.end, pos);
      ts.start = pos.start;
      ts.end = pos.end;
    }
    return true;
  }

  function bindHandleEvents(handle, side, ts, state, term, container, helpers) {
    const onDown = (ev) => {
      if (ev && typeof ev.preventDefault === 'function') ev.preventDefault();
      if (ev && typeof ev.stopPropagation === 'function') ev.stopPropagation();
      if (!ts.active || !ev || !ev.touches || ev.touches.length !== 1) return;
      if (!syncFromTerm(ts, state, term)) return;
      const t = ev.touches[0];
      ts.dragging = true;
      ts.dragEnd = side;
      ts.dragTouchId = t.identifier;
      ts.dragFixed = side === 'start'
        ? { row: ts.end.row, col: ts.end.col }
        : { row: ts.start.row, col: ts.start.col };
      positionOverlay(ts, state, term, container, helpers);
    };
    const onMove = (ev) => {
      if (ev && typeof ev.preventDefault === 'function') ev.preventDefault();
      if (ev && typeof ev.stopPropagation === 'function') ev.stopPropagation();
      if (!ts.dragging || !ts.active || ts.dragTouchId === null || !ev) return;
      const t = helpers.findTouchById(ev.touches, ts.dragTouchId);
      if (!t) {
        endHandleDrag(ts, state, term, container, helpers);
        return;
      }
      if (!syncFromTerm(ts, state, term)) return;
      const cur = helpers.touchCellAt(state, t);
      if (!cur || !ts.dragFixed) return;
      const next = swapHandleRange(ts.dragFixed, cur, ts.dragEnd, state.cols);
      ts.dragEnd = next.dragging;
      applySelection(ts, state, term, next.start, next.end);
      positionOverlay(ts, state, term, container, helpers);
    };
    const onUp = (ev) => {
      if (ev && typeof ev.preventDefault === 'function') ev.preventDefault();
      if (ev && typeof ev.stopPropagation === 'function') ev.stopPropagation();
      endHandleDrag(ts, state, term, container, helpers);
    };
    helpers.trackDomListener(state, handle, 'mousedown', stopMouseFocus, false);
    helpers.trackDomListener(state, handle, 'touchstart', onDown, { passive: false });
    helpers.trackDomListener(state, handle, 'touchmove', onMove, { passive: false });
    helpers.trackDomListener(state, handle, 'touchend', onUp, { passive: false });
    helpers.trackDomListener(state, handle, 'touchcancel', onUp, { passive: false });
  }

  function endHandleDrag(ts, state, term, container, helpers) {
    if (!ts.dragging) return;
    ts.dragging = false;
    ts.dragEnd = null;
    ts.dragTouchId = null;
    ts.dragFixed = null;
    if (ts.active) positionOverlay(ts, state, term, container, helpers);
  }

  function endHoldDrag(ts, state, term, container, helpers) {
    if (!ts.dragging || ts.dragTouchId !== null) return;
    ts.dragging = false;
    if (ts.active) positionOverlay(ts, state, term, container, helpers);
  }

  function installTermWatchers(ts, state, term, container, helpers) {
    const sync = () => {
      if (state.disposed || !ts.active || ts.inSelect) return;
      if (!syncFromTerm(ts, state, term)) return;
      positionOverlay(ts, state, term, container, helpers);
    };
    for (const hook of ['onScroll', 'onRender', 'onSelectionChange']) {
      if (typeof term[hook] !== 'function') continue;
      const sub = term[hook](sync);
      if (sub && typeof sub.dispose === 'function') ts.subs.push(sub);
    }
  }

  function startHoldSelection(ts, state, term, el, helpers, startX, startY) {
    const cell = helpers.touchCellAt(state, { clientX: startX, clientY: startY });
    if (!cell) return;
    const buffer = term && term.buffer && term.buffer.active;
    const range = wordRangeAt(buffer, state.cols, cell);
    state.touch.active = true;
    state.touch.tapClear = false;
    ts.gen += 1;
    ts.active = true;
    ts.dragging = false;
    ts.wordStart = range.start;
    ts.wordEnd = range.end;
    applySelection(ts, state, term, range.start, range.end);
    positionOverlay(ts, state, term, el, helpers);
  }

  function isWidePane(el) {
    if (!el || typeof el.closest !== 'function') return false;
    return Boolean(el.closest('.pane.is-wide'));
  }

  function handleTouchMove(ts, state, term, el, helpers, ev) {
    if (state.touch.id === null || !ev) return;
    const t = helpers.findTouchById(ev.touches, state.touch.id);
    if (!t) {
      ts.panX = false;
      helpers.resetTouchState(state);
      endHoldDrag(ts, state, term, el, helpers);
      return;
    }
    if (state.touch.active) {
      if (typeof ev.preventDefault === 'function') ev.preventDefault();
      if (!syncFromTerm(ts, state, term)) {
        helpers.resetTouchState(state);
        return;
      }
      const cur = helpers.touchCellAt(state, t);
      if (cur && ts.wordStart && ts.wordEnd) {
        ts.dragging = true;
        const next = extendWordRange(ts.wordStart, ts.wordEnd, cur, state.cols);
        applySelection(ts, state, term, next.start, next.end);
        positionOverlay(ts, state, term, el, helpers);
      }
      return;
    }
    if (ts.panX) return;
    if (!state.touch.scrolling) {
      const dx = t.clientX - state.touch.startX;
      const dy = t.clientY - state.touch.startY;
      if (Math.hypot(dx, dy) <= TOUCH_MOVE_CANCEL_PX) return;
      helpers.clearTouchTimer(state);
      state.touch.tapClear = false;
      if (isWidePane(el) && Math.abs(dx) > Math.abs(dy)) {
        ts.panX = true;
        return;
      }
      state.touch.scrolling = true;
    }
    if (typeof ev.preventDefault === 'function') ev.preventDefault();
    helpers.scrollByTouch(state, t);
  }

  function bindTermTouchListeners(ts, state, term, el, helpers, clearAll) {
    const target = (term && term.element) || el;
    const onStart = (ev) => {
      ts.panX = false;
      helpers.resetTouchState(state);
      endHoldDrag(ts, state, term, el, helpers);
      if (!ev || !ev.touches || ev.touches.length !== 1) return;
      const t = ev.touches[0];
      const { clientX: startX, clientY: startY, identifier } = t;
      Object.assign(state.touch, { id: identifier, startX, startY, lastScrollY: startY, tapClear: ts.active });
      state.touch.timer = state.win.setTimeout(() => {
        state.touch.timer = null;
        if (!state.disposed && state.touch.id === identifier) startHoldSelection(ts, state, term, el, helpers, startX, startY);
      }, TOUCH_HOLD_MS);
    };
    const onEnd = (ev) => {
      const wasTapClear = state.touch.tapClear;
      const wasHold = state.touch.active;
      ts.panX = false;
      helpers.resetTouchState(state);
      if (wasTapClear) {
        stopMouseFocus(ev);
        clearAll();
      } else if (wasHold) {
        stopMouseFocus(ev);
        endHoldDrag(ts, state, term, el, helpers);
      }
    };
    const onCancel = () => {
      ts.panX = false;
      helpers.resetTouchState(state);
      endHoldDrag(ts, state, term, el, helpers);
    };
    helpers.trackDomListener(state, target, 'touchstart', onStart, { passive: true });
    helpers.trackDomListener(state, target, 'touchmove', (ev) => handleTouchMove(ts, state, term, el, helpers, ev), { passive: false });
    helpers.trackDomListener(state, target, 'touchend', onEnd, { passive: false });
    helpers.trackDomListener(state, target, 'touchcancel', onCancel, { passive: true });
  }

  function installTouchSelection(state, term, el, helpers) {
    const clearAll = () => {
      const had = ts.active;
      clearOverlayState(ts);
      if (had && term && typeof term.clearSelection === 'function') term.clearSelection();
      return had;
    };
    const ts = createTouchSelState((startHandle, endHandle, copyBtn) => {
      bindHandleEvents(startHandle, 'start', ts, state, term, el, helpers);
      bindHandleEvents(endHandle, 'end', ts, state, term, el, helpers);
      helpers.trackDomListener(state, copyBtn, 'mousedown', stopMouseFocus, false);
      helpers.trackDomListener(state, copyBtn, 'touchstart', (ev) => ev.stopPropagation(), { passive: true });
      helpers.trackDomListener(state, copyBtn, 'touchend', (ev) => ev.stopPropagation(), { passive: true });
      helpers.trackDomListener(state, copyBtn, 'touchcancel', (ev) => ev.stopPropagation(), { passive: true });
      helpers.trackDomListener(state, copyBtn, 'click', (ev) => handleCopyClick(ts, state, term, el, helpers, clearAll, ev), false);
    });
    bindTermTouchListeners(ts, state, term, el, helpers, clearAll);
    installTermWatchers(ts, state, term, el, helpers);
    return {
      clear: clearAll,
      preserve: (fn) => preserveSelection(ts, fn),
      resize(colsChanged, prevRows, runResize) {
        resizeWithSelection(ts, state, term, el, helpers, clearAll, colsChanged, prevRows, runResize);
      },
      dispose() {
        clearOverlayState(ts);
        for (const sub of ts.subs.splice(0)) {
          if (sub && typeof sub.dispose === 'function') sub.dispose();
        }
        if (ts.layer && ts.layer.parentNode) ts.layer.parentNode.removeChild(ts.layer);
        ts.layer = null;
        ts.startHandle = null;
        ts.endHandle = null;
        ts.copyBtn = null;
      },
    };
  }

  window.DASH_TERM_TOUCHSELECT = Object.freeze({
    TOUCH_HOLD_MS,
    TOUCH_MOVE_CANCEL_PX,
    wordRangeAt,
    extendWordRange,
    swapHandleRange,
    copyButtonPos,
    selectCellRange,
    positionFromSelection,
    installTouchSelection,
  });
})();
