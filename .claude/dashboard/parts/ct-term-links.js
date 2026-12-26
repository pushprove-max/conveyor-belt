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
    return { text: link.text, id, start: link.range.start };
  }

  function sameLink(term, link, current) {
    if (!current || current.text !== link.text) return false;
    if (link.id && current.id === link.id) return true;
    if (current.start.y === link.start.y) return current.start.x === link.start.x;
    // After a redraw, the new ID must span both rows if the pointer crossed a wrap.
    return link.id && current.id && current.id === urlId(term, link.start);
  }

  function install(state, term, listen, openSafeLink, focusAdapter) {
    const screen = term._core.screenElement;
    if (!screen) return;
    // xterm keeps the first overlapping range. Its service clears the list on disposal.
    term._core._linkProviderService.linkProviders.unshift({
      provideLinks: (row, reply) => reply(cutLinks(term, row)),
    });
    const links = term._core._linkifier.value;
    let held;
    let replay;

    state.disposables.push(term.onRender(() => {
      if (!links._isMouseOut && links._lastMouseEvent) refresh(term, links._lastMouseEvent);
    }));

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
          openSafeLink(state, down, link.text);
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
    listen(state, state.doc, 'mousemove', follow, true);
    listen(state, state.doc, 'mouseup', follow, true);
    listen(state, state.win, 'blur', () => { held = null; });
  }

  window.CT_TERM_LINKS = { install };
})();
