// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';

  // xterm 6 caches both the mouse cell and the providers' answers for its row.
  // Both bundled providers answer synchronously, including after a viewport change.
  function refresh(term, ev) {
    const links = term._core._linkifier.value;
    links._lastBufferCell = undefined;
    links._activeLine = -1;
    links._handleMouseMove(ev);
    const link = links._currentLink?.link;
    if (!link || !links._lastBufferCell) return;
    const { x, y } = links._lastBufferCell;
    // OSC 8 ranges cover one row each, but wrapped cells share the same ID.
    const id = term.buffer.active.getLine(y - 1).getCell(x - 1).extended.urlId;
    return { text: link.text, id, start: link.range.start };
  }

  function install(state, term, listen, openSafeLink, focusAdapter) {
    const screen = term._core.screenElement;
    if (!screen) return;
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
      // Redrawing an anonymous OSC 8 link gives it a new xterm ID.
      if (current && current.text === link.text &&
          ((link.id && current.id === link.id) ||
           (current.start.x === link.start.x && current.start.y === link.start.y))) {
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
