// SPDX-License-Identifier: Apache-2.0
// Frame decoder (createImageBitmap with Safari fallback), immediate mouse/key/clipboard input bridge,
// agent cursor/ripple overlay, and inline JS dialog / HTTP 401 auth / native picker bridges.
(() => {
  'use strict';

  const NATIVE_PICKER_TYPES = new Set(['date', 'time', 'datetime-local', 'month', 'week', 'color']);
  const MOD_ALT = 1;
  const MOD_CTRL = 2;
  const MOD_META = 4;
  const MOD_SHIFT = 8;

  function isMacPlatform(win) {
    return Boolean(window.CT_TERM_PREFS && window.CT_TERM_PREFS.isMacPlatform(win));
  }

  function decodeFramePacket(data) {
    if (!data) return null;
    const bytes = data instanceof Uint8Array
      ? data
      : (data instanceof ArrayBuffer ? new Uint8Array(data) : null);
    if (!bytes || bytes.byteLength < 4) return null;
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const metaLen = view.getUint32(0, false);
    if (metaLen === 0 || 4 + metaLen >= bytes.byteLength) return null;
    let meta;
    try {
      const text = new window.TextDecoder('utf-8').decode(bytes.subarray(4, 4 + metaLen));
      meta = JSON.parse(text);
    } catch {
      return null;
    }
    const jpegBytes = bytes.subarray(4 + metaLen);
    return { meta: meta && typeof meta === 'object' ? meta : {}, jpegBytes };
  }

  function pictureBox(rect, meta) {
    const devW = Number(meta && meta.deviceWidth) || 1280;
    const devH = Number(meta && meta.deviceHeight) || 800;
    const w = rect && rect.width > 0 ? rect.width : devW;
    const h = rect && rect.height > 0 ? rect.height : devH;
    const scale = Math.min(w / devW, h / devH);
    const drawW = devW * scale;
    const drawH = devH * scale;
    const offX = (rect ? rect.left : 0) + (w - drawW) / 2;
    const offY = (rect ? rect.top : 0) + (h - drawH) / 2;
    return { devW, devH, scale, offX, offY };
  }

  function pageScale(meta) {
    const value = meta?.pageScaleFactor;
    return Number.isFinite(value) && value > 0 ? value : 1;
  }

  function mapCanvasCoords(clientX, clientY, rect, meta) {
    const { devW, devH, scale, offX, offY } = pictureBox(rect, meta);
    const zoom = pageScale(meta);
    const x = Math.max(0, Math.min(devW, (clientX - offX) / scale)) / zoom;
    const y = Math.max(0, Math.min(devH, (clientY - offY) / scale)) / zoom;
    return { x: Math.round(x * 10) / 10, y: Math.round(y * 10) / 10 };
  }

  function overlayPercent(canvas, meta, x, y) {
    const rect = canvas.getBoundingClientRect();
    const stage = canvas.parentElement.getBoundingClientRect();
    const box = pictureBox(rect, meta);
    const scale = box.scale * pageScale(meta);
    return {
      left: (box.offX - stage.left + x * scale) / (stage.width || box.devW) * 100,
      top: (box.offY - stage.top + y * scale) / (stage.height || box.devH) * 100,
    };
  }

  function keyModifiers(ev, isMac) {
    let mod = 0;
    if (ev.altKey) mod |= MOD_ALT;
    if (ev.shiftKey) mod |= MOD_SHIFT;
    // Map Cmd (metaKey) to Ctrl on Linux Chromium so Cmd+A/C/V/Z behave naturally.
    if (ev.ctrlKey || (isMac && ev.metaKey)) mod |= MOD_CTRL;
    else if (ev.metaKey) mod |= MOD_META;
    return mod;
  }

  function isFocusEscapeKey(ev) {
    if (!ev) return false;
    return Boolean(window.DASH_TERM_CHROME && window.DASH_TERM_CHROME.focusEscapeKey(ev));
  }

  function mapKeyEvent(ev, isMac) {
    if (!ev || isFocusEscapeKey(ev)) return null;
    const modifiers = keyModifiers(ev, isMac);
    const isChar = typeof ev.key === 'string' && ev.key.length === 1 && !(modifiers & (MOD_CTRL | MOD_ALT | MOD_META));
    return {
      type: 'key',
      event: ev.type === 'keyup' ? 'up' : 'down',
      key: ev.key || '',
      code: ev.code || '',
      text: isChar ? ev.key : '',
      modifiers,
      keyCode: Number(ev.keyCode || ev.which || 0),
    };
  }

  function createBrowserRenderer(canvas, cursorEl, rippleEl, onAck) {
    let decodeSeq = 0;
    let paintedSeq = 0;
    let lastMeta = { deviceWidth: 1280, deviceHeight: 800, pageScaleFactor: 1 };
    let rippleTimer = null;
    let hasFrame = false;

    function paintSource(src, meta, seq) {
      if (seq <= paintedSeq) return;
      const nextMeta = {
        deviceWidth: Number(meta.deviceWidth) || src.width || lastMeta.deviceWidth,
        deviceHeight: Number(meta.deviceHeight) || src.height || lastMeta.deviceHeight,
        pageScaleFactor: pageScale(meta),
        targetId: meta.targetId,
      };
      if (canvas.width !== nextMeta.deviceWidth) canvas.width = nextMeta.deviceWidth;
      if (canvas.height !== nextMeta.deviceHeight) canvas.height = nextMeta.deviceHeight;
      const ctx2d = typeof canvas.getContext === 'function' ? canvas.getContext('2d') : null;
      if (ctx2d && typeof ctx2d.drawImage === 'function') {
        ctx2d.drawImage(src, 0, 0, canvas.width, canvas.height);
        paintedSeq = seq;
        lastMeta = nextMeta;
        hasFrame = true;
      }
    }

    function handlePacket(raw) {
      const parsed = decodeFramePacket(raw);
      if (!parsed) {
        if (typeof onAck === 'function') onAck(1);
        return;
      }
      const seq = (decodeSeq += 1);
      const { meta, jpegBytes } = parsed;
      const blob = new window.Blob([jpegBytes], { type: 'image/jpeg' });

      const finish = (src, cleanup) => {
        try {
          paintSource(src, meta, seq);
        } finally {
          if (cleanup) cleanup();
          if (typeof onAck === 'function') onAck(1);
        }
      };

      if (typeof window.createImageBitmap === 'function') {
        window.createImageBitmap(blob).then(
          (bitmap) => finish(bitmap, () => { if (bitmap && typeof bitmap.close === 'function') bitmap.close(); }),
          () => { if (typeof onAck === 'function') onAck(1); },
        );
        return;
      }
      // Fallback for environments without createImageBitmap (e.g. older Safari).
      const urlApi = window.URL;
      if (urlApi && typeof urlApi.createObjectURL === 'function' && typeof window.Image === 'function') {
        const objUrl = urlApi.createObjectURL(blob);
        const img = new window.Image();
        img.onload = () => finish(img, () => urlApi.revokeObjectURL(objUrl));
        img.onerror = () => {
          urlApi.revokeObjectURL(objUrl);
          if (typeof onAck === 'function') onAck(1);
        };
        img.src = objUrl;
        return;
      }
      lastMeta = {
        deviceWidth: Number(meta.deviceWidth) || lastMeta.deviceWidth,
        deviceHeight: Number(meta.deviceHeight) || lastMeta.deviceHeight,
        pageScaleFactor: pageScale(meta),
        targetId: meta.targetId,
      };
      hasFrame = true;
      if (typeof onAck === 'function') onAck(1);
    }

    function showAgentCursor(x, y, clicked) {
      if (!cursorEl) return;
      const { left, top } = overlayPercent(canvas, lastMeta, x, y);
      const pctX = Math.max(0, Math.min(100, left));
      const pctY = Math.max(0, Math.min(100, top));
      cursorEl.style.left = `${pctX}%`;
      cursorEl.style.top = `${pctY}%`;
      cursorEl.hidden = false;
      if (clicked && rippleEl) {
        rippleEl.style.left = `${pctX}%`;
        rippleEl.style.top = `${pctY}%`;
        rippleEl.hidden = false;
        if (rippleTimer) window.clearTimeout(rippleTimer);
        rippleTimer = window.setTimeout(() => {
          rippleEl.hidden = true;
          rippleTimer = null;
        }, 420);
      }
    }

    return {
      handlePacket,
      showAgentCursor,
      getMeta: () => lastMeta,
      hasFrame: () => hasFrame,
      dispose: () => {
        paintedSeq = ++decodeSeq;
        if (rippleTimer) {
          window.clearTimeout(rippleTimer);
          rippleTimer = null;
        }
      },
    };
  }

  function cancelSelect(b, ev) {
    b.pressId = (b.pressId || 0) + 1;
    if (!b.nativePicker.querySelector('select')) return;
    if (ev && ev.target === b.canvas && ev.pointerType !== 'touch') {
      // A click dismissing the menu must not also activate the page underneath.
      ev.preventDefault();
      ev.stopPropagation();
      b.dismissButton = ev.button;
    }
    renderNativePicker(b, null);
  }

  function renderNativePicker(b, info, send) {
    const host = b.nativePicker;
    if (!host) return;
    host.textContent = '';
    host.style.transform = '';
    if (!info || !info.nativeInput) {
      host.hidden = true;
      return;
    }
    const meta = b.renderer ? b.renderer.getMeta() : { deviceWidth: 1280, deviceHeight: 800 };
    const { left, top } = overlayPercent(b.canvas, meta, Number(info.x) || 0, Number(info.y) || 0);
    const leftPct = Math.max(2, Math.min(72, left));
    const topPct = Math.max(2, Math.min(78, top));
    host.style.left = `${leftPct}%`;
    host.style.top = `${topPct}%`;

    const bid = Number(info.backendDOMNodeId) || 0;
    const close = () => {
      host.hidden = true;
      host.textContent = '';
      if (window.DASH_FOCUS && typeof window.DASH_FOCUS.focusQuiet === 'function') window.DASH_FOCUS.focusQuiet(b.canvas);
    };

    if (info.kind === 'select') {
      if (info.disabled || !info.options.length) {
        host.hidden = true;
        return;
      }
      // Anchor the same fraction of the menu and stage, even after a dock resize.
      host.style.transform = `translate(-${leftPct}%, -${topPct}%)`;
      const sel = document.createElement('select');
      // A list box needs no transient user activation after the viewer round trip.
      sel.size = Math.max(2, Math.min(10, info.options.length));
      sel.className = 'browser-inline-input';
      sel.setAttribute('aria-label', 'Page select menu');
      for (const opt of info.options) {
        const o = document.createElement('option');
        o.value = String(opt.value ?? '');
        o.textContent = String(opt.label ?? opt.value ?? '');
        o.selected = opt.selected;
        if (opt.disabled) o.disabled = true;
        sel.append(o);
      }
      const commit = () => {
        const index = sel.selectedIndex;
        const option = info.options[index];
        if (!host.contains(sel) || !option || option.disabled) return;
        if (!option.selected) send({
          type: 'nativeSelect', backendDOMNodeId: bid, value: option.value, index,
          targetId: info.targetId, pressId: info.pressId,
        });
        close();
      };
      // Native list boxes fire change during arrow navigation. Wait for confirmation.
      let navigating = false;
      sel.addEventListener('pointerdown', () => { navigating = false; });
      sel.addEventListener('change', () => { if (!navigating) commit(); });
      sel.addEventListener('keydown', (ev) => {
        ev.stopPropagation();
        navigating = true;
        if (ev.key === 'Escape' || ev.key === 'Enter') {
          ev.preventDefault();
          if (ev.key === 'Escape') close();
          else commit();
        }
      });
      sel.addEventListener('blur', () => {
        if (host.contains(sel)) {
          host.hidden = true;
          sel.remove();
        }
      });
      host.append(sel);
      host.hidden = false;
      if (window.DASH_FOCUS && typeof window.DASH_FOCUS.focusQuiet === 'function') window.DASH_FOCUS.focusQuiet(sel);
      sel.selectedOptions[0]?.scrollIntoView?.({ block: 'nearest' });
      return;
    }

    if (NATIVE_PICKER_TYPES.has(info.kind)) {
      const inp = document.createElement('input');
      inp.type = info.kind;
      inp.className = 'browser-inline-input';
      inp.value = String(info.value ?? '');
      const apply = document.createElement('button');
      apply.type = 'button';
      apply.className = 'browser-btn browser-btn-p';
      apply.textContent = 'Set';
      const submit = () => {
        send({ type: 'nativeSelect', backendDOMNodeId: bid, value: inp.value,
          targetId: info.targetId, pressId: info.pressId });
        close();
      };
      apply.addEventListener('click', submit);
      inp.addEventListener('keydown', (ev) => {
        if (ev.key === 'Enter') { ev.preventDefault(); submit(); }
        else if (ev.key === 'Escape') { ev.preventDefault(); ev.stopPropagation(); close(); }
      });
      host.append(inp, apply);
      host.hidden = false;
      if (window.DASH_FOCUS && typeof window.DASH_FOCUS.focusQuiet === 'function') window.DASH_FOCUS.focusQuiet(inp);
      return;
    }
    host.hidden = true;
  }

  function renderDialogBar(b, msg) {
    if (!b.dialogBar) return;
    if (!msg || !msg.open) {
      b.dialogBar.hidden = true;
      b.dialogType = null;
      return;
    }
    b.dialogType = msg.dialogType || 'alert';
    const host = (() => {
      try { return new URL(msg.url || 'about:blank').host || msg.url; } catch { return msg.url || 'Page'; }
    })();
    b.dialogText.textContent = `${host} says: ${msg.message || ''}`;
    b.dialogInput.hidden = b.dialogType !== 'prompt';
    b.dialogInput.value = msg.defaultPrompt || '';
    b.dialogCancel.hidden = b.dialogType === 'alert';
    b.dialogBar.hidden = false;
  }

  function renderAuthBar(b, msg) {
    if (!b.authBar) return;
    if (!msg || !msg.open) {
      b.authBar.hidden = true;
      b.authPass.value = '';
      return;
    }
    const host = (() => {
      try { return new URL(msg.url || 'about:blank').host || msg.url; } catch { return msg.url || 'Site'; }
    })();
    b.authText.textContent = `${host} requires sign-in`;
    b.authBar.hidden = false;
  }

  function bindBrowserInput(b, send, markActive) {
    const isMac = isMacPlatform(window);
    const btnName = (button) => (button === 1 ? 'middle' : (button === 2 ? 'right' : 'left'));
    const coords = (ev) => mapCanvasCoords(
      ev.clientX, ev.clientY,
      typeof b.canvas.getBoundingClientRect === 'function' ? b.canvas.getBoundingClientRect() : null,
      b.renderer ? b.renderer.getMeta() : null,
    );
    // At most one move for each animation frame, the newest; a press or release sends it first.
    // It waits on `b`, so that a change of the browser tab can drop it (terminal-browser.js).
    let moveFrame = null;
    const sendWaitingMove = () => {
      if (!b.waitingMove) return;
      const move = b.waitingMove;
      b.waitingMove = null;
      send(move);
    };

    b.canvas.addEventListener('pointerdown', (ev) => {
      if (b.annotating || ev.pointerType === 'touch') return;
      b.dismissButton = null;
      sendWaitingMove();
      markActive();
      if (window.DASH_FOCUS && typeof window.DASH_FOCUS.focusQuiet === 'function') window.DASH_FOCUS.focusQuiet(b.canvas);
      const pt = coords(ev);
      send({
        type: 'mouse', event: 'down', x: pt.x, y: pt.y,
        button: btnName(ev.button), clickCount: ev.detail >= 2 ? 2 : 1,
        modifiers: keyModifiers(ev, isMac),
      });
    });
    b.canvas.addEventListener('pointermove', (ev) => {
      if (b.annotating || ev.pointerType === 'touch') return;
      const pt = coords(ev);
      b.waitingMove = {
        // The tab of the picture on display: the service drops the move when another tab is active by then.
        type: 'mouse', event: 'move', targetId: b.renderer ? b.renderer.getMeta().targetId : undefined, x: pt.x, y: pt.y,
        buttons: ev.buttons || 0, modifiers: keyModifiers(ev, isMac),
      };
      if (moveFrame !== null) return;
      moveFrame = window.requestAnimationFrame(() => {
        moveFrame = null;
        sendWaitingMove();
      });
    });
    b.canvas.addEventListener('pointerup', (ev) => {
      if (b.annotating || ev.pointerType === 'touch') return;
      if (b.dismissButton === ev.button) {
        b.dismissButton = null;
        return;
      }
      sendWaitingMove();
      const pt = coords(ev);
      send({
        type: 'mouse', event: 'up', x: pt.x, y: pt.y,
        button: btnName(ev.button), clickCount: 1,
        modifiers: keyModifiers(ev, isMac),
      });
    });
    b.canvas.addEventListener('wheel', (ev) => {
      if (b.annotating) return;
      ev.preventDefault();
      markActive();
      const pt = coords(ev);
      send({
        type: 'mouse', event: 'wheel', x: pt.x, y: pt.y,
        deltaX: ev.deltaX || 0, deltaY: ev.deltaY || 0,
        modifiers: keyModifiers(ev, isMac),
      });
    }, { passive: false });
    b.canvas.addEventListener('contextmenu', (ev) => {
      if (!b.annotating) ev.preventDefault();
    });

    const onKey = (ev) => {
      if (b.annotating) return;
      if (isFocusEscapeKey(ev)) return; // Let terminal-chrome handle F6 / Ctrl+Shift+Esc.
      const mod = keyModifiers(ev, isMac);
      const low = typeof ev.key === 'string' ? ev.key.toLowerCase() : '';
      // Let native paste event handle Cmd/Ctrl+V inside browser without leaking into xterm.
      if (ev.type === 'keydown' && (mod & MOD_CTRL) && !ev.shiftKey && !ev.altKey && low === 'v') {
        ev.stopPropagation();
        return;
      }
      // Bridge Cmd/Ctrl+C selection from headless Chromium into the user's clipboard.
      if (ev.type === 'keydown' && (mod & MOD_CTRL) && !ev.shiftKey && !ev.altKey && low === 'c') {
        send({ type: 'copy' });
      }
      const mapped = mapKeyEvent(ev, isMac);
      if (!mapped) return;
      ev.preventDefault();
      ev.stopPropagation();
      markActive();
      send(mapped);
    };
    b.canvas.addEventListener('keydown', onKey);
    b.canvas.addEventListener('keyup', onKey);
    b.canvas.addEventListener('paste', (ev) => {
      ev.preventDefault();
      ev.stopPropagation();
      const text = ev.clipboardData && typeof ev.clipboardData.getData === 'function'
        ? ev.clipboardData.getData('text/plain')
        : '';
      if (text) send({ type: 'insertText', text });
    });
  }

  window.DASH_TERM_BROWSER_INPUT = Object.freeze({
    isMacPlatform,
    decodeFramePacket,
    mapCanvasCoords,
    keyModifiers,
    isFocusEscapeKey,
    mapKeyEvent,
    createBrowserRenderer,
    cancelSelect,
    renderNativePicker,
    renderDialogBar,
    renderAuthBar,
    bindBrowserInput,
  });
})();
