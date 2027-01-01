// SPDX-License-Identifier: Apache-2.0
// Snap & Annotate overlay for /terminal Virtual Browser: Box, Arrow, Pen, numbered Pins + editable
// notes tray, color swatches, Undo/Clear/Cancel, PNG flattening, upload via /api/terms/<id>/upload,
// and delivery to Chat composer (no auto-send) or Terminal input.
(() => {
  'use strict';

  const SWATCHES = Object.freeze([
    Object.freeze({ id: 'red', label: 'Red', color: '#ff5c5c' }),
    Object.freeze({ id: 'amber', label: 'Amber', color: '#f3c46c' }),
    Object.freeze({ id: 'blue', label: 'Blue', color: '#4c6ef5' }),
  ]);

  const SVG_NS = 'http://www.w3.org/2000/svg';

  function buildChatNote({ url, pins, isAnnot }) {
    const cleanUrl = typeof url === 'string' && url.trim() ? url.trim() : 'about:blank';
    const header = isAnnot ? `[Browser annotated snap: ${cleanUrl}]` : `[Browser snap: ${cleanUrl}]`;
    const list = Array.isArray(pins) ? pins : [];
    if (!list.length) return header;
    const lines = [header];
    for (const p of list) {
      const note = typeof p.note === 'string' ? p.note.trim() : '';
      lines.push(note ? `${p.num}. ${note}` : `${p.num}. (pin)`);
    }
    return lines.join('\n');
  }

  function safeFilename(url, isAnnot) {
    let slug = 'browser';
    try {
      const p = new URL(url || 'about:blank').pathname.replace(/[^a-z0-9]+/gi, '-').replace(/^-+|-+$/g, '').toLowerCase();
      if (p) slug = p.slice(0, 28);
    } catch { /* fallback slug */ }
    return `${slug}-${isAnnot ? 'annotated' : 'snap'}.png`;
  }

  function b64ToBlob(b64, mimeType) {
    const bin = window.atob(b64);
    const arr = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i += 1) arr[i] = bin.charCodeAt(i);
    return new window.Blob([arr], { type: mimeType || 'image/png' });
  }

  function canvasToPngBlob(canvas, hasCtx) {
    if (!hasCtx) {
      return Promise.reject(new Error('Could not encode PNG screenshot: canvas 2D context unavailable.'));
    }
    if (!canvas || typeof canvas.toBlob !== 'function') {
      return Promise.reject(new Error('Could not encode PNG screenshot: canvas toBlob unavailable.'));
    }
    return new Promise((resolve, reject) => {
      try {
        canvas.toBlob((blob) => {
          if (blob) resolve(blob);
          else reject(new Error('Could not encode PNG screenshot.'));
        }, 'image/png');
      } catch (err) {
        reject(err);
      }
    });
  }

  function drawAnnotationsOnContext(ctx2d, items, w, h) {
    if (!ctx2d) return;
    for (const item of items) {
      ctx2d.save();
      ctx2d.strokeStyle = item.color;
      ctx2d.fillStyle = item.color;
      ctx2d.lineWidth = 3;
      ctx2d.lineCap = 'round';
      ctx2d.lineJoin = 'round';
      if (item.tool === 'box') {
        const x = item.x1 * w;
        const y = item.y1 * h;
        const bw = (item.x2 - item.x1) * w;
        const bh = (item.y2 - item.y1) * h;
        ctx2d.globalAlpha = 0.14;
        ctx2d.fillRect(x, y, bw, bh);
        ctx2d.globalAlpha = 1;
        ctx2d.strokeRect(x, y, bw, bh);
      } else if (item.tool === 'arrow') {
        const x1 = item.x1 * w;
        const y1 = item.y1 * h;
        const x2 = item.x2 * w;
        const y2 = item.y2 * h;
        ctx2d.beginPath();
        ctx2d.moveTo(x1, y1);
        ctx2d.lineTo(x2, y2);
        ctx2d.stroke();
        const ang = Math.atan2(y2 - y1, x2 - x1);
        const head = 12;
        ctx2d.beginPath();
        ctx2d.moveTo(x2, y2);
        ctx2d.lineTo(x2 - head * Math.cos(ang - Math.PI / 6), y2 - head * Math.sin(ang - Math.PI / 6));
        ctx2d.lineTo(x2 - head * Math.cos(ang + Math.PI / 6), y2 - head * Math.sin(ang + Math.PI / 6));
        ctx2d.closePath();
        ctx2d.fill();
      } else if (item.tool === 'pen' && Array.isArray(item.points) && item.points.length > 1) {
        ctx2d.beginPath();
        ctx2d.moveTo(item.points[0].x * w, item.points[0].y * h);
        for (let i = 1; i < item.points.length; i += 1) {
          ctx2d.lineTo(item.points[i].x * w, item.points[i].y * h);
        }
        ctx2d.stroke();
      } else if (item.tool === 'pin') {
        const cx = item.x * w;
        const cy = item.y * h;
        ctx2d.beginPath();
        ctx2d.arc(cx, cy, 12, 0, Math.PI * 2);
        ctx2d.fill();
        ctx2d.fillStyle = '#ffffff';
        ctx2d.font = 'bold 12px system-ui, sans-serif';
        ctx2d.textAlign = 'center';
        ctx2d.textBaseline = 'middle';
        ctx2d.fillText(String(item.num), cx, cy);
      }
      ctx2d.restore();
    }
  }

  function flattenAnnotations(baseCanvas, items) {
    const w = (baseCanvas && baseCanvas.width) || 1280;
    const h = (baseCanvas && baseCanvas.height) || 800;
    const out = document.createElement('canvas');
    out.width = w;
    out.height = h;
    const ctx2d = typeof out.getContext === 'function' ? out.getContext('2d') : null;
    if (ctx2d) {
      try { if (baseCanvas) ctx2d.drawImage(baseCanvas, 0, 0, w, h); } catch { /* jsdom stub canvas */ }
      drawAnnotationsOnContext(ctx2d, items, w, h);
    }
    return canvasToPngBlob(out, Boolean(ctx2d));
  }

  async function uploadPngBlob(sessionId, blob, filename, fetchFn) {
    const res = await fetchFn(`/api/terms/${encodeURIComponent(sessionId)}/upload`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/octet-stream',
        'X-File-Name': filename,
      },
      body: blob,
    });
    if (!res || !res.ok) {
      const msg = res ? await res.text().catch(() => '') : '';
      throw new Error(msg || `Upload failed (${res ? res.status : 'network'})`);
    }
    const data = await res.json();
    const uploadApi = window.DASH_TERM_UPLOAD;
    if (!data || typeof data.path !== 'string' || !data.path) {
      throw new Error('Upload returned no saved path.');
    }
    if (uploadApi && typeof uploadApi.validateUploadPath === 'function') {
      data.path = uploadApi.validateUploadPath(data.path);
    }
    return data;
  }

  function createAnnotController(deps) {
    const { state, actions } = deps;

    function buildSvgEl(tag, attrs) {
      const el = document.createElementNS(SVG_NS, tag);
      for (const [k, v] of Object.entries(attrs || {})) el.setAttribute(k, String(v));
      return el;
    }

    function syncOverlayBox(b) {
      const svg = b.annotSvg;
      if (!svg || !b.canvas) return;
      const rect = typeof b.canvas.getBoundingClientRect === 'function' ? b.canvas.getBoundingClientRect() : null;
      if (!rect || !rect.width || !rect.height) return;
      const meta = b.renderer ? b.renderer.getMeta() : { deviceWidth: b.canvas.width || 1280, deviceHeight: b.canvas.height || 800 };
      const devW = Number(meta && meta.deviceWidth) || 1280;
      const devH = Number(meta && meta.deviceHeight) || 800;
      const scale = Math.min(rect.width / devW, rect.height / devH);
      const drawW = devW * scale;
      const drawH = devH * scale;
      svg.style.left = `${(rect.width - drawW) / 2}px`;
      svg.style.top = `${(rect.height - drawH) / 2}px`;
      svg.style.width = `${drawW}px`;
      svg.style.height = `${drawH}px`;
    }

    function renderOverlay(b) {
      const svg = b.annotSvg;
      if (!svg) return;
      syncOverlayBox(b);
      svg.textContent = '';
      svg.setAttribute('viewBox', '0 0 1000 1000');
      svg.setAttribute('preserveAspectRatio', 'none');
      for (const item of b.annotItems) {
        if (item.tool === 'box') {
          const x = Math.min(item.x1, item.x2) * 1000;
          const y = Math.min(item.y1, item.y2) * 1000;
          const w = Math.abs(item.x2 - item.x1) * 1000;
          const h = Math.abs(item.y2 - item.y1) * 1000;
          svg.append(buildSvgEl('rect', {
            x, y, width: w, height: h, stroke: item.color, 'stroke-width': 4,
            fill: item.color, 'fill-opacity': 0.14, rx: 4,
          }));
        } else if (item.tool === 'arrow') {
          svg.append(buildSvgEl('line', {
            x1: item.x1 * 1000, y1: item.y1 * 1000, x2: item.x2 * 1000, y2: item.y2 * 1000,
            stroke: item.color, 'stroke-width': 4, 'stroke-linecap': 'round',
          }));
        } else if (item.tool === 'pen' && item.points.length > 1) {
          const d = item.points.map((p, i) => `${i === 0 ? 'M' : 'L'}${p.x * 1000} ${p.y * 1000}`).join(' ');
          svg.append(buildSvgEl('path', {
            d, fill: 'none', stroke: item.color, 'stroke-width': 4,
            'stroke-linecap': 'round', 'stroke-linejoin': 'round',
          }));
        } else if (item.tool === 'pin') {
          const g = buildSvgEl('g', {});
          g.append(buildSvgEl('circle', { cx: item.x * 1000, cy: item.y * 1000, r: 16, fill: item.color }));
          const t = buildSvgEl('text', {
            x: item.x * 1000, y: item.y * 1000 + 5, fill: '#fff',
            'font-size': 18, 'font-weight': 'bold', 'text-anchor': 'middle',
          });
          t.textContent = String(item.num);
          g.append(t);
          svg.append(g);
        }
      }
      renderPinTray(b);
    }

    function renderPinTray(b) {
      const tray = b.pinTray;
      if (!tray) return;
      const pins = b.annotItems.filter((it) => it.tool === 'pin');
      tray.textContent = '';
      if (!b.annotating || !pins.length) {
        tray.hidden = true;
        return;
      }
      for (const p of pins) {
        const row = document.createElement('div');
        row.className = 'browser-pin-row';
        const badge = document.createElement('span');
        badge.className = 'browser-pin-badge';
        badge.style.background = p.color;
        badge.textContent = String(p.num);
        const inp = document.createElement('input');
        inp.type = 'text';
        inp.className = 'browser-inline-input browser-pin-input';
        inp.placeholder = `Note for pin ${p.num}…`;
        inp.value = p.note || '';
        inp.setAttribute('aria-label', `Note for pin ${p.num}`);
        inp.addEventListener('input', () => { p.note = inp.value; });
        row.append(badge, inp);
        tray.append(row);
      }
      tray.hidden = false;
    }

    function deliverToChat(entry, saved, url, pins, isAnnot) {
      if (!entry.chat || !entry.chat.composer) {
        deliverToTerminal(entry, saved);
        return;
      }
      const c = entry.chat.composer;
      const md = window.DASH_TERM_CHAT_MD;
      if (!Array.isArray(c.attachments)) c.attachments = [];
      if (!c.attachments.some((a) => a && a.path === saved.path)) {
        c.attachments.push({
          path: saved.path,
          name: saved.name || saved.path.split('/').pop() || 'browser-snap.png',
          type: 'image/png',
          size: saved.bytes || 0,
          thumbUrl: md && typeof md.fileImageHref === 'function' ? md.fileImageHref(entry.id, saved.path) : null,
        });
      }
      const note = buildChatNote({ url, pins, isAnnot });
      c.draftText = c.draftText ? `${c.draftText}\n${note}` : note;
      if (c.dom && c.dom.input) {
        if (typeof c.dom.input.setValue === 'function') c.dom.input.setValue(c.draftText);
        else c.dom.input.value = c.draftText;
      }
      if (actions.renderChatComposer) actions.renderChatComposer(entry);
      if (actions.showNotice) actions.showNotice('Attached browser screenshot to Chat draft.', entry.id);
    }

    function deliverToTerminal(entry, saved) {
      const uploadApi = window.DASH_TERM_UPLOAD;
      if (!uploadApi || typeof uploadApi.formatUploadPaths !== 'function') {
        throw new Error('Terminal upload path formatter is unavailable.');
      }
      const quoted = uploadApi.formatUploadPaths([saved.path]);
      if (entry.adapter && typeof entry.adapter.paste === 'function') {
        entry.adapter.paste(quoted);
      } else if (window.DASH_TERM_WS && typeof window.DASH_TERM_WS.sendWsJson === 'function') {
        window.DASH_TERM_WS.sendWsJson(entry, { type: 'userInput', data: quoted });
      }
      if (actions.showNotice) actions.showNotice(`Inserted screenshot path: ${saved.path}`, entry.id);
    }

    function captureBlob(b, requestSnap) {
      const fallbackPng = () => canvasToPngBlob(b.canvas, Boolean(b.canvas && typeof b.canvas.getContext === 'function' && b.canvas.getContext('2d')));
      return requestSnap().then(
        (res) => (res && res.data ? b64ToBlob(res.data, 'image/png') : fallbackPng()),
        () => fallbackPng(),
      );
    }

    async function doSnap(entry, b, requestSnap, target) {
      if (entry.disposed || state.tabs.get(entry.id) !== entry || !state.unlocked || state.unloading) return;
      const url = b.activeUrl || 'about:blank';
      const blob = await captureBlob(b, requestSnap);
      if (entry.disposed || state.tabs.get(entry.id) !== entry || !state.unlocked || state.unloading) return;
      const saved = await uploadPngBlob(entry.id, blob, safeFilename(url, false), window.fetch.bind(window));
      if (entry.disposed || state.tabs.get(entry.id) !== entry || !state.unlocked || state.unloading) return;
      const dest = target || (entry.viewMode === 'chat' ? 'chat' : 'terminal');
      if (dest === 'chat') deliverToChat(entry, saved, url, [], false);
      else deliverToTerminal(entry, saved);
    }

    async function commitAnnot(entry, b, dest) {
      if (entry.disposed || state.tabs.get(entry.id) !== entry || !state.unlocked || state.unloading) return;
      const url = b.activeUrl || 'about:blank';
      const pins = b.annotItems.filter((it) => it.tool === 'pin');
      const blob = await flattenAnnotations(b.canvas, b.annotItems);
      if (entry.disposed || state.tabs.get(entry.id) !== entry || !state.unlocked || state.unloading) return;
      const saved = await uploadPngBlob(entry.id, blob, safeFilename(url, true), window.fetch.bind(window));
      if (entry.disposed || state.tabs.get(entry.id) !== entry || !state.unlocked || state.unloading) return;
      exitAnnot(entry, b);
      if (dest === 'chat') deliverToChat(entry, saved, url, pins, true);
      else deliverToTerminal(entry, saved);
    }

    function enterAnnot(entry, b) {
      if (typeof b.resetZoom === 'function') b.resetZoom();
      b.annotating = true;
      b.annotItems = [];
      b.annotPinSeq = 0;
      b.setAnnotHidden(false);
      if (typeof actions.syncStreamState === 'function') actions.syncStreamState(entry);
      renderOverlay(b);
    }

    function exitAnnot(entry, b) {
      b.annotating = false;
      b.annotDraft = null;
      b.annotItems = [];
      b.setAnnotHidden(true);
      if (b.pinTray) { b.pinTray.hidden = true; b.pinTray.textContent = ''; }
      if (b.annotSvg) b.annotSvg.textContent = '';
      if (typeof actions.syncStreamState === 'function') actions.syncStreamState(entry);
    }

    function bindAnnotEvents(entry, b) {
      const normPt = (ev) => {
        const rect = typeof b.canvas.getBoundingClientRect === 'function'
          ? b.canvas.getBoundingClientRect()
          : { left: 0, top: 0, width: 1000, height: 1000 };
        const meta = b.renderer ? b.renderer.getMeta() : { deviceWidth: b.canvas.width || 1280, deviceHeight: b.canvas.height || 800 };
        const devW = Number(meta && meta.deviceWidth) || 1280;
        const devH = Number(meta && meta.deviceHeight) || 800;
        const inputApi = window.DASH_TERM_BROWSER_INPUT;
        if (inputApi && typeof inputApi.mapCanvasCoords === 'function') {
          // Marks belong to the captured picture, independent of the page zoom.
          const pt = inputApi.mapCanvasCoords(ev.clientX || 0, ev.clientY || 0, rect, {
            deviceWidth: devW, deviceHeight: devH,
          });
          return { x: pt.x / devW, y: pt.y / devH };
        }
        const w = rect.width || 1000;
        const h = rect.height || 1000;
        return {
          x: Math.max(0, Math.min(1, ((ev.clientX || 0) - rect.left) / w)),
          y: Math.max(0, Math.min(1, ((ev.clientY || 0) - rect.top) / h)),
        };
      };

      b.annotSvg.addEventListener('pointerdown', (ev) => {
        if (!b.annotating) return;
        const pt = normPt(ev);
        if (b.annotTool === 'pin') {
          b.annotPinSeq += 1;
          b.annotItems.push({ tool: 'pin', num: b.annotPinSeq, x: pt.x, y: pt.y, color: b.annotColor, note: '' });
          renderOverlay(b);
          return;
        }
        if (b.annotTool === 'pen') {
          b.annotDraft = { tool: 'pen', color: b.annotColor, points: [pt] };
        } else {
          b.annotDraft = { tool: b.annotTool, color: b.annotColor, x1: pt.x, y1: pt.y, x2: pt.x, y2: pt.y };
        }
        b.annotItems.push(b.annotDraft);
        renderOverlay(b);
      });
      b.annotSvg.addEventListener('pointermove', (ev) => {
        if (!b.annotating || !b.annotDraft) return;
        const pt = normPt(ev);
        if (b.annotDraft.tool === 'pen') b.annotDraft.points.push(pt);
        else { b.annotDraft.x2 = pt.x; b.annotDraft.y2 = pt.y; }
        renderOverlay(b);
      });
      b.annotSvg.addEventListener('pointerup', () => {
        b.annotDraft = null;
      });
    }

    return {
      doSnap,
      commitAnnot,
      enterAnnot,
      exitAnnot,
      renderOverlay,
      syncOverlayBox,
      bindAnnotEvents,
      undo: (b) => {
        if (!b.annotItems.length) return;
        b.annotItems.pop();
        renderOverlay(b);
      },
      clear: (b) => {
        b.annotItems = [];
        b.annotPinSeq = 0;
        renderOverlay(b);
      },
    };
  }

  window.DASH_TERM_BROWSER_ANNOT = Object.freeze({
    SWATCHES,
    buildChatNote,
    safeFilename,
    canvasToPngBlob,
    flattenAnnotations,
    uploadPngBlob,
    createAnnotController,
  });
})();
