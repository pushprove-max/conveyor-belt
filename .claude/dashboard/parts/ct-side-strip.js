// SPDX-License-Identifier: Apache-2.0
// The side strip of a closed iPhone Duo (#4836): the installed Board gets a wide right inset for its full height, but
// the system draws only in the strip's top corner. The page sets data-side-strip on its root element, its stylesheet
// then drops the right inset (ct-shell.css, terminal.css, units.css), and this file gives it back to each row that
// starts beside the corner. index.html measures the insets; terminal.html and pulse.html, in their frames, ask the page
// that holds them, as the keyboard makes a frame wider than high and a frame does not know its place on the screen.
(() => {
  'use strict';

  const MIN_RIGHT_PX = 60;
  // What can be beside the corner: the page's rows, then the panels over them.
  const ROOTS = '.alert-strip, .kpi-strip, .subribbon, #main-col, .b3-fill, .action-dock, .ct-pop, .drawer, .modal-card, dialog[open], .toast-stack, '
    + '.tbar, #panes, #pulse-pane, .ov-bg > *';
  // Rows that stay whole: what they hold scrolls, or is a page or a picture of its own.
  const WHOLE = '.chat-stream-wrap, .history-body, .pulse-frame-host, .pane-page-host, .browser-stage';
  const CONTROL = 'a, button, input, select, textarea, summary, img, table';

  const isSideStrip = ({ width, height, left, right }) => height > width && right >= MIN_RIGHT_PX && left === 0;

  // What a frame at box gets of its parent's strip: the corner's height below the frame's top, the right inset when the
  // frame goes under the strip, and the bottom inset when it ends at the bottom of the screen.
  const frameStrip = (strip, box, view) => strip && {
    right: box.right > view.width - strip.right ? strip.right : 0,
    bottom: box.bottom >= view.height - 1 ? strip.bottom : 0,
    clear: Math.max(0, strip.clear - box.top),
  };

  window.CT_SIDE_STRIP_RULES = Object.freeze({ isSideStrip, frameStrip });

  const root = document.documentElement;
  const isBoard = root.classList.contains('ct');
  if ((!isBoard && !window.frameElement) || typeof window.ResizeObserver !== 'function') return;

  const px = (v) => Number.parseFloat(v) || 0;
  const probe = document.createElement('div');
  probe.style.cssText = 'position: fixed; inset: 0; visibility: hidden; pointer-events: none;'
    + 'padding: 0 env(safe-area-inset-right) env(safe-area-inset-bottom) env(safe-area-inset-left)';
  root.append(probe);

  let strip = null, view = null, frame = null;
  let marks = new Map(); // element -> what it was given: { prop, by, own }

  function boardStrip() {
    const cs = window.getComputedStyle(probe);
    const right = px(cs.paddingRight);
    if (!isSideStrip({ ...view, left: px(cs.paddingLeft), right })) return null;
    const pinned = root.matches('.term-vv-pin, .term-kbd-open');
    return {
      right,
      bottom: pinned ? 0 : px(cs.paddingBottom),
      // The keyboard can scroll the screen down the page.
      clear: px(window.getComputedStyle(root).getPropertyValue('--side-strip-clear')) + px(root.style.getPropertyValue('--ct-term-vv-top')),
    };
  }

  function heldStrip() {
    const el = window.frameElement, holder = window.parent;
    return el && frameStrip(holder.CT_SIDE_STRIP?.strip(), el.getBoundingClientRect(), { width: holder.innerWidth, height: holder.innerHeight });
  }

  // An element's top with each scroller round it at its start.
  function topOf(el, rect) {
    let top = rect.top;
    for (let at = el; at && window.getComputedStyle(at).position !== 'fixed'; at = at.parentElement) top += at.parentElement?.scrollTop || 0;
    return top;
  }

  // Whether el's children are rows, one under the other.
  function stacks(el, cs) {
    const shown = [...el.children].filter((c) => c.getClientRects().length);
    if (!shown.length || [...el.childNodes].some((n) => n.nodeType === 3 && n.data.trim())) return false;
    if (cs.display.endsWith('flex')) return shown.length === 1 || cs.flexDirection.startsWith('column');
    if (cs.display.endsWith('grid')) return !cs.gridTemplateColumns.includes(' ');
    return !shown.some((c) => window.getComputedStyle(c).display.startsWith('inline'));
  }

  // Whether what el holds scrolls inside it, so that each of its rows can move.
  const scrolls = (el, cs) => /auto|scroll/.test(cs.overflowY) && el.scrollHeight > el.clientHeight;

  function give(next, el, prop, by, own) {
    next.set(el, { prop, by, own });
    const old = marks.get(el);
    // A write of the same value would call the observer again, without end.
    if (old?.prop === prop && old.by === by && old.own === own) return;
    const value = { 'max-width': `min(${own}, calc(100% - ${by}px))`, 'border-top': `${by}px solid transparent` }[prop] ?? `${own + by}px`;
    el.style.setProperty(prop, value, 'important');
  }

  // Gives el the room it needs beside the corner, or, when it reaches below the corner, each of its rows. holder is the
  // right edge of the box round el; one of ROOTS has none, and its rows are always asked, as a panel keeps its width.
  function fit(next, el, holder) {
    const rect = el.getBoundingClientRect(), edge = view.width - strip.right;
    const old = marks.get(el);
    const was = (prop) => (old?.prop === prop ? old.by : 0);
    const right = was('max-width') ? holder : rect.right + was('margin-right');
    if (!rect.height || right <= edge) return;
    const top = topOf(el, rect) - was('margin-top');
    if (top >= strip.clear || top + rect.height <= 0) return;
    const cs = window.getComputedStyle(el);
    if (el.matches('.gcanvas')) return give(next, el, 'margin-top', strip.clear - top, 0);
    // A row of figures scrolls sideways under its padding, not under its border.
    if (el.matches('.kpi-strip')) return give(next, el, 'border-right-width', right - edge, 0);
    // The buttons at the end of the Terminal's first row: a margin moves them left, where a width would not.
    if (el.matches('.tbar-right')) return give(next, el, 'margin-right', right - edge, 0);
    // What scrolls starts below the corner: a border over it keeps its place and cuts its rows off there, so none of them
    // needs the inset. It keeps the border when its text gets shorter, as it could else come and go without end. One that
    // is for the most part beside the corner has no room for that, and is one row.
    const moves = scrolls(el, cs), below = top + rect.height - strip.clear;
    if ((moves || was('border-top')) && below > strip.clear - top && !el.matches(WHOLE)) {
      return give(next, el, 'border-top', strip.clear - top, 0);
    }
    // The Terminal's header wraps to two rows, and an alert above it can push only the second one below the corner.
    const rows = stacks(el, cs) || (el.matches('.tbar') && cs.flexWrap === 'wrap');
    if ((holder === undefined || top + rect.height > strip.clear) && !el.matches(WHOLE) && !moves && rows) {
      const inner = right - px(cs.borderRightWidth) - px(cs.paddingRight);
      for (const child of el.children) fit(next, child, inner);
      return;
    }
    // A row as wide as its box keeps its background to the edge; a control or a row in a margin gets narrower.
    if (holder === undefined || (right >= holder - 1 && !el.matches(CONTROL) && px(cs.paddingRight) > 0)) {
      return give(next, el, 'padding-right', right - edge, px(cs.paddingRight) - was('padding-right'));
    }
    const own = old?.prop === 'max-width' ? old.own : cs.maxWidth;
    return give(next, el, 'max-width', holder - edge, own === 'none' ? '100%' : own);
  }

  function place() {
    const next = new Map();
    if (strip?.right && strip.clear > 0) for (const el of document.querySelectorAll(ROOTS)) fit(next, el);
    for (const [el, { prop }] of marks) if (next.get(el)?.prop !== prop) el.style.removeProperty(prop);
    marks = next;
    for (const el of document.querySelectorAll('#term-frame, .pulse-iframe')) el.contentDocument?.defaultView?.CT_SIDE_STRIP?.sync();
  }

  const changes = new window.MutationObserver(() => { frame ??= window.requestAnimationFrame(sync); });

  function sync() {
    if (frame !== null) window.cancelAnimationFrame(frame);
    frame = null;
    view = { width: probe.clientWidth, height: probe.clientHeight };
    const had = strip;
    strip = isBoard ? boardStrip() : heldStrip();
    if (!strip && !had) return;
    root.toggleAttribute('data-side-strip', Boolean(strip));
    if (strip) root.style.setProperty('--side-strip-bottom', `${strip.bottom}px`);
    else root.style.removeProperty('--side-strip-bottom');
    place();
    if (strip && !had) changes.observe(root, { subtree: true, childList: true, attributes: true, attributeFilter: ['class', 'hidden', 'open', 'style'] });
    else if (!strip) changes.disconnect();
  }

  window.CT_SIDE_STRIP = Object.freeze({ strip: () => strip, sync });
  sync();
  new window.ResizeObserver(sync).observe(probe);
})();
