// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';

  // OSC 8 ranges cover one row each, but wrapped cells share the same ID.
  function urlId(term, { x, y }) {
    const buffer = term.buffer.active;
    if (y <= buffer.viewportY || y > buffer.viewportY + term.rows) return;
    return buffer.getLine(y - 1)?.getCell(x - 1)?.extended.urlId;
  }

  function continues(cell, anchor) {
    return cell.getChars().trim() && cell.getUnderlineStyle() === anchor.getUnderlineStyle()
      && cell.getFgColorMode() === anchor.getFgColorMode() && cell.getFgColor() === anchor.getFgColor()
      && cell.getBgColorMode() === anchor.getBgColorMode() && cell.getBgColor() === anchor.getBgColor();
  }

  // tmux can close OSC 8 at a style reset after just the first letter.
  function cutLinks(term, row) {
    const buffer = term.buffer.active;
    const top = buffer.viewportY + 1;
    const bottom = buffer.viewportY + term.rows;
    if (row < top || row > bottom) return [];
    let first = row;
    while (first > top) {
      const cell = buffer.getLine(first - 1).getCell(0);
      if (cell.extended.urlId || !cell.getUnderlineStyle()) break;
      first--;
    }
    const found = [];
    let run;
    for (let y = first; y <= bottom; y++) {
      const line = buffer.getLine(y - 1);
      if (!line.isWrapped && run?.range.end.x !== term.cols) run = null;
      if (y > row && !run) break;
      const length = line._line.getTrimmedLength();
      if (!length) run = null;
      for (let x = 1; x <= length;) {
        const cell = line.getCell(x - 1);
        const id = cell.extended.urlId;
        const width = cell.getWidth() || 1;
        if (id && cell.getUnderlineStyle()) {
          if (y > row) return found;
          if (run?.id !== id) {
            // xterm masks the stored underline with a dotted one while urlId is set.
            cell.extended = cell.extended.clone();
            cell.extended.urlId = 0;
            run = { id, anchor: cell, range: { start: { x, y } } };
          }
        } else if (!id && run && continues(cell, run.anchor)) {
          if (!run.link && y >= row) {
            const text = term._core._oscLinkService.getLinkData(run.id)?.uri;
            if (text) {
              run.link = { text, range: run.range, activate: term.options.linkHandler.activate };
              found.push(run.link);
            }
          }
        } else {
          run = null;
          if (y > row) return found;
        }
        x += width;
        if (run) run.range.end = { x: x - 1, y };
      }
    }
    return found;
  }

  // Brackets within a component belong to its name. Brackets spanning a slash
  // separate the path from surrounding prose or a Markdown label.
  function* filePaths(token) {
    let start = 0;
    const boundaries = /\[[^/\]]*\]+|\([^/)]*\)|\{[^/}]*\}|(?<internal>[,;]|(?<=[\p{L}\p{N}])["'](?=[\p{L}\p{N}]))|[()[\]{}<>|`"']|$/gu;
    for (const end of token.matchAll(boundaries)) {
      if (end[0].length > 1) continue;
      const value = token.slice(start, end.index).replace(/[.,:!?…]+$/, '');
      const match = /^([^:]*\/[^/:]+\.[\p{L}\p{N}_-]+)(?::(\d+)(?:-\d+)?|#L(\d+)(?:-L?\d+)?)?(?=$|:|\((\d+),\d+\)$)/u.exec(value);
      if (match) {
        const rawLine = match[2] || match[3] || match[4] || '';
        const parsedLine = rawLine ? parseInt(rawLine, 10) : 0;
        const line = Number.isInteger(parsedLine) && parsedLine > 0 ? parsedLine : null;
        yield { index: start, text: match[0], filePath: match[1], line };
      } else if (end.groups.internal) {
        // A separator inside an unfinished name belongs to that name.
        continue;
      }
      start = end.index + 1;
    }
  }

  // WebLinksAddon requires a URL. Map plain paths back to cells across soft wraps.
  function fileLinks(term, row, activate) {
    const buffer = term.buffer.active;
    let first = row - 1;
    while (first > 0 && buffer.getLine(first)?.isWrapped) first--;
    const cells = [];
    let text = '';
    for (let y = first; y < buffer.length; y++) {
      const line = buffer.getLine(y);
      if (y !== first && !line.isWrapped) break;
      for (let x = 0; x < term.cols; x++) {
        const cell = line.getCell(x);
        if (!cell.getWidth()) continue;
        // An OSC cell invalidates the whole token, including a cut link's tail.
        const chars = cell.extended.urlId ? '\0' : cell.getChars() || ' ';
        text += chars;
        for (let i = 0; i < chars.length; i++) cells.push({ x: x + 1, y: y + 1 });
      }
    }
    const found = [];
    for (const token of text.matchAll(/\S+/g)) {
      if (/\0|(?:^|[^\w.])(?:https?|file):/i.test(token[0])) continue;
      for (const { index, text, filePath, line } of filePaths(token[0])) {
        const offset = token.index + index;
        const start = cells[offset];
        const end = cells[offset + text.length - 1];
        if (start.y <= row && end.y >= row) {
          found.push({ text, filePath, line, range: { start, end }, activate: ev => activate(ev, filePath, line) });
        }
      }
    }
    return found;
  }

  // xterm 6 caches both the mouse cell and the providers' answers for its row.
  // All providers answer synchronously, including after a viewport change.
  function refresh(term, ev) {
    const links = term._core._linkifier.value;
    links._lastBufferCell = undefined;
    links._activeLine = -1;
    links._handleMouseMove(ev);
    const link = links._currentLink?.link;
    if (!link || !links._lastBufferCell) return;
    const id = urlId(term, link.range.start);
    return { text: link.text, filePath: link.filePath, line: link.line || null, id, start: link.range.start };
  }

  function sameLink(term, link, current) {
    if (!current || current.text !== link.text || current.filePath !== link.filePath || current.line !== link.line) return false;
    if (link.id && current.id === link.id) return true;
    if (current.start.y === link.start.y) return current.start.x === link.start.x;
    // After a redraw, the new ID must span both rows if the pointer crossed a wrap.
    return link.id && current.id && current.id === urlId(term, link.start);
  }

  function resolveLinkInfo(state, link, safeLinkUrl, terminalFileUrl) {
    if (!link) return null;
    if (link.filePath) {
      const href = terminalFileUrl ? terminalFileUrl(state.sessionId, link.filePath, link.line) : null;
      const dest = link.line ? `${link.filePath}:${link.line}` : link.filePath;
      const hint = link.line ? `Click to open at line ${link.line} · Right-click to copy` : 'Click to open · Right-click to copy';
      return { dest, copyText: dest, tip: `${dest} · ${hint}`, href };
    }
    const href = safeLinkUrl ? safeLinkUrl(link.text, state) : null;
    if (!href) return null;
    const dest = link.text;
    return { dest, copyText: dest, tip: `${dest} · Click to open · Right-click to copy`, href };
  }

  function createTooltip(state) {
    if (!state.doc || !state.doc.createElement) return null;
    const el = state.doc.createElement('div');
    el.className = 'term-link-tip';
    el.setAttribute('role', 'tooltip');
    el.hidden = true;
    if (state.doc.body) state.doc.body.appendChild(el);
    return el;
  }

  function showTooltip(tip, win, text, clientX, clientY) {
    if (!tip) return;
    tip.textContent = text;
    tip.hidden = false;
    const winW = (win && win.innerWidth) || 1280;
    const winH = (win && win.innerHeight) || 720;
    const rect = typeof tip.getBoundingClientRect === 'function' ? tip.getBoundingClientRect() : { width: 260, height: 24 };
    const left = Math.max(8, Math.min(clientX + 12, winW - (rect.width || 260) - 8));
    const top = clientY + 18 + (rect.height || 24) <= winH - 8
      ? clientY + 18
      : Math.max(8, clientY - (rect.height || 24) - 8);
    tip.style.left = `${left}px`;
    tip.style.top = `${top}px`;
  }

  function hideTooltip(tip) {
    if (tip && !tip.hidden) tip.hidden = true;
  }

  function scanVisibleLinks(state, term, safeLinkUrl, linkUrlRegex) {
    if (state.disposed) return;
    const page = state.win?.DASH_TERM_PAGE;
    if (!page || typeof page.probeUrl !== 'function') return;
    const buffer = term?.buffer?.active;
    if (!buffer || typeof buffer.getLine !== 'function') return;
    const bufLen = Number(buffer.length) || 0;
    const viewTop = Math.max(0, Number(buffer.viewportY) || 0);
    const viewBottom = Math.min(bufLen, viewTop + (Number(term.rows) || 0));
    if (viewBottom <= viewTop) return;
    const regex = linkUrlRegex
      ? new RegExp(linkUrlRegex.source, linkUrlRegex.flags.includes('g') ? linkUrlRegex.flags : `${linkUrlRegex.flags}g`)
      : null;
    const oscService = term._core?._oscLinkService;
    const hasOsc = Boolean(oscService && typeof oscService.getLinkData === 'function');
    const seenOrigins = new Set();
    const seenIds = new Set();
    const winOrigin = state.win?.location?.origin;
    const maybeProbe = (raw) => {
      if (!raw || !/^https:\/\//i.test(raw)) return;
      const href = safeLinkUrl ? safeLinkUrl(raw, state) : null;
      if (!href) return;
      let origin;
      try { origin = new state.win.URL(href).origin; } catch { return; }
      if (origin === winOrigin || seenOrigins.has(origin)) return;
      seenOrigins.add(origin);
      page.probeUrl(href, state.sessionId);
    };
    const cols = Number(term.cols) || 0;
    let y = viewTop;
    // Walk back to the start of a soft-wrapped line entering the top of the viewport.
    while (regex && y > 0 && buffer.getLine(y)?.isWrapped) y--;
    while (y < viewBottom) {
      let text = '';
      while (y < bufLen) {
        const line = buffer.getLine(y);
        if (!line) { y++; break; }
        const nextWrapped = y + 1 < bufLen && Boolean(buffer.getLine(y + 1)?.isWrapped);
        if (regex && typeof line.translateToString === 'function') {
          text += line.translateToString(!nextWrapped);
        }
        if (hasOsc && y >= viewTop && y < viewBottom && typeof line.getCell === 'function') {
          for (let x = 0; x < cols; x++) {
            const id = line.getCell(x)?.extended?.urlId;
            if (!id || seenIds.has(id)) continue;
            seenIds.add(id);
            maybeProbe(oscService.getLinkData(id)?.uri);
          }
        }
        y++;
        if (!nextWrapped) break;
      }
      if (regex && text && /https:\/\//i.test(text)) {
        for (const m of text.matchAll(regex)) maybeProbe(m[0]);
      }
    }
  }

  function install(state, term, listen, openSafeLink, focusAdapter, safeLinkUrl, terminalFileUrl, linkUrlRegex) {
    const screen = term._core.screenElement;
    if (!screen) return;
    // xterm keeps the first overlapping range. Its service clears the list on disposal.
    term._core._linkProviderService.linkProviders.unshift({
      provideLinks: (row, reply) => reply(cutLinks(term, row)),
    });
    term._core._linkProviderService.linkProviders.push({
      provideLinks: (row, reply) => reply(fileLinks(term, row, (ev, path, line) => openSafeLink(state, ev, null, path, line))),
    });
    const links = term._core._linkifier.value;
    const tip = createTooltip(state);
    let held;
    let replay;
    let probeTimer = null;

    const clearProbeTimer = () => {
      if (probeTimer !== null) {
        if (typeof state.win?.clearTimeout === 'function') state.win.clearTimeout(probeTimer);
        probeTimer = null;
      }
    };
    const scheduleProbeVisible = () => {
      if (state.disposed || probeTimer !== null) return;
      if (typeof state.win?.DASH_TERM_PAGE?.probeUrl !== 'function') return;
      if (typeof state.win?.setTimeout !== 'function') return;
      probeTimer = state.win.setTimeout(() => {
        probeTimer = null;
        scanVisibleLinks(state, term, safeLinkUrl, linkUrlRegex);
      }, 0);
    };

    state.getLinkAtEvent = (ev) => {
      if (state.disposed || !ev) return null;
      return resolveLinkInfo(state, refresh(term, ev), safeLinkUrl, terminalFileUrl);
    };

    state.disposables.push({
      dispose() {
        clearProbeTimer();
        state.getLinkAtEvent = null;
        if (tip && tip.parentNode) tip.parentNode.removeChild(tip);
      },
    });

    state.disposables.push(term.onRender(() => {
      if (!links._isMouseOut && links._lastMouseEvent) {
        const cur = refresh(term, links._lastMouseEvent);
        if (!cur) hideTooltip(tip);
      }
      scheduleProbeVisible();
    }));
    if (typeof term.onScroll === 'function') {
      state.disposables.push(term.onScroll(scheduleProbeVisible));
    }
    scheduleProbeVisible();

    listen(state, screen, 'mousemove', (ev) => {
      if (held || ev.buttons || ev.sourceCapabilities?.firesTouchEvents) { hideTooltip(tip); return; }
      const info = resolveLinkInfo(state, refresh(term, ev), safeLinkUrl, terminalFileUrl);
      if (info && info.href) state.win?.DASH_TERM_PAGE?.probeUrl?.(info.href, state.sessionId);
      if (info) showTooltip(tip, state.win, info.tip, Number(ev.clientX) || 0, Number(ev.clientY) || 0);
      else hideTooltip(tip);
    });
    listen(state, screen, 'mouseleave', () => hideTooltip(tip));

    listen(state, screen, 'mousedown', (ev) => {
      if (ev === replay || ev.button !== 0 || ev.sourceCapabilities?.firesTouchEvents) return;
      held = null;
      if (ev.shiftKey || term._core._selectionService.shouldForceSelection(ev)) return;
      const link = refresh(term, ev);
      if (!link) return;
      held = { down: ev, link };
      ev.stopImmediatePropagation();
      ev.preventDefault();
      term.clearSelection();
      focusAdapter(state);
    }, true);

    function follow(ev) {
      if (!held || (ev.type === 'mouseup' && ev.button !== 0)) return;
      const { down, link } = held;
      const current = screen.contains(ev.target) && refresh(term, ev);
      if (sameLink(term, link, current)) {
        ev.stopImmediatePropagation();
        if (ev.type === 'mouseup') {
          held = null;
          openSafeLink(state, down, link.text, link.filePath, link.line);
        }
        return;
      }
      // Let xterm register its document drag listeners before this event bubbles.
      held = null;
      replay = new state.win.MouseEvent('mousedown', down);
      // Output can replace the original row element between press and drag.
      screen.dispatchEvent(replay);
      replay = null;
    }
    // Capture on document so ancestor right-button blockers cannot leave the tooltip visible.
    listen(state, state.doc, 'mousedown', () => hideTooltip(tip), true);
    listen(state, state.doc, 'mousemove', follow, true);
    listen(state, state.doc, 'mouseup', follow, true);
    listen(state, state.win, 'blur', () => { held = null; hideTooltip(tip); });
  }

  window.CT_TERM_LINKS = { install, filePaths };
})();
