// SPDX-License-Identifier: Apache-2.0
// The top row's figures (index.html's #top-figs, styled in ct-shell.css): Needs you, Cost today and the feed's state.
// Each one is a single element of the page, which moves between the top row and the KPI row as the window's width
// changes, so the two rows can never show two different figures. At 1100px and less the Needs you pill (#pill-needs,
// parts/ct-shell.js) is the count, and the KPI row leaves out its Needs you tile. From 560px to 700px the Cost today
// tile and the feed's state (.kpi-strip-meta) go up into the top row, before the machine state. When the top row has
// no room for them, the feed's state goes back to the KPI row first, then the cost. parts/ct-shell.js calls place() at
// each draw and each tick (a feed's word that changes with no new data: Feed stopped), and start() at its start; a
// change of a text in the top row's figures (a cost's count as it moves) places them again at once.
(() => {
  'use strict';
  const byId = (id) => document.getElementById(id);
  let narrow = null;  // the shell's narrow(px) (parts/ct-shell.js), given to start()
  // The head's tile of key (app-feed.js app.headView), or null.
  const tileOf = (app, key) => { const t = app.headView.tiles.find((x) => x.spec.key === key); return t ? t.a : null; };
  // Tile a put back in the KPI row at its place in head.js's order. Gives true when it moved.
  function toStats(app, a) {
    const box = app.headView.box;
    if (!a || a.parentNode === box) return false;
    const all = app.headView.tiles.map((t) => t.a), next = all.slice(all.indexOf(a) + 1).find((x) => x.parentNode === box);
    box.insertBefore(a, next || null);
    return true;
  }
  function toRow(el, row, first) {
    if (!el || el.parentNode === row) return false;
    if (first) row.prepend(el); else row.append(el);
    return true;
  }
  // The top row fits: nothing goes past the end of its pills' box, and the machine state's word is not cut.
  function fits() {
    const right = document.querySelector('.topbar .top-right'), word = document.querySelector('#pill-pulse .pulse-word');
    return right.scrollWidth <= right.clientWidth && !(word && word.scrollWidth > word.clientWidth);
  }
  // The cost and the feed's state (meta) in row 1 (host) when up, else in the KPI row (strip). Gives true when one moved.
  function costAndFeed(app, up, cost, meta, host, strip) {
    let moved = false;
    if (up) {
      moved = toRow(cost, host, true) || moved;
      moved = toRow(meta, host, false) || moved;
      if (!fits()) moved = toRow(meta, strip, false) || moved;
      if (!fits()) moved = toStats(app, cost) || moved;
      return moved;
    }
    moved = toStats(app, cost) || moved;
    return toRow(meta, strip, false) || moved;
  }
  let was = null;
  function place(app) {
    const host = byId('top-figs'), strip = byId('kpi-strip'), meta = strip && document.querySelector('.kpi-strip-meta');
    if (!narrow || !host || !meta || !app.headView) return false;
    const needs = tileOf(app, 'needs'), cost = tileOf(app, 'today');
    let moved = false;
    if (needs && narrow(1100)) { if (needs.parentNode) { needs.remove(); moved = true; } } else moved = toStats(app, needs);
    const up = narrow(700) && !narrow(559), status = byId('status');
    // What the top row's room hangs on: the width and the texts in the row. The clock's seconds are left out.
    const at = byId('updated-at');
    const key = JSON.stringify([up, window.innerWidth, cost && cost.textContent, status && status.textContent, at && at.textContent, byId('pill-pulse').textContent, byId('pill-needs').textContent]);
    if (key !== was) { was = key; moved = costAndFeed(app, up, cost, meta, host, strip) || moved; }
    // The KPI row's tiles fit again, to the room the moved tiles left or took.
    if (moved) app.fitHead();
    return moved;
  }
  // The top row's clicks go through the shell's tile handlers, as the KPI row's do (before: capture, after: bubble), so
  // a press on the cost goes where the tile's press goes. A resize places the figures again, then placed() runs; so
  // does a change of a text in the top row's figures (a cost's count as it moves, a feed's word) when one moved.
  function start(app, { before, after, placed, narrow: shellNarrow }) {
    const host = byId('top-figs');
    if (!host) return;
    narrow = shellNarrow;
    host.addEventListener('click', before, true);
    host.addEventListener('click', after);
    window.addEventListener('resize', () => { place(app); placed(); });
    new window.MutationObserver(() => { if (place(app)) placed(); }).observe(host, { childList: true, subtree: true, characterData: true });
  }
  window.CT_TOP = { place, start };
})();
