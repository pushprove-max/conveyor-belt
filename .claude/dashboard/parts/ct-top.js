// SPDX-License-Identifier: Apache-2.0
// The top row's figures (index.html's #top-figs, styled in ct-shell.css): Needs you, Cost today and the feed's state.
// Each one is a single element of the page, which moves between the top row and the KPI row as the window's width
// changes, so the two rows can never show two different figures. At 1100px and less the Needs you pill (#pill-needs,
// parts/ct-shell.js) is the count, and the KPI row leaves out its Needs you tile. From 560px to 700px the Cost today
// tile and the feed's state (.kpi-strip-meta) go up into the top row, before the project picker and the machine state.
// The project picker (#pill-scope) is in the top row, but under 560px, where it goes to the KPI row's end. When the top
// row has no room, the picker's name is cut down to 90px first (ct-shell.css), then the feed's state goes back to the
// KPI row, then the cost. parts/ct-shell.js calls place() at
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
  // The top row fits: nothing goes past either end of its pills' box, and the machine state's word is not cut. The
  // pills are at the box's right end at 700px and less (ct-shell.css), so a row with no room goes past its left edge,
  // which scrollWidth does not count; a part not drawn (no width) is left out.
  function fits() {
    const right = document.querySelector('.topbar .top-right'), word = document.querySelector('#pill-pulse .pulse-word');
    const left = right.getBoundingClientRect().left;
    const pastLeft = Array.from(right.children).some((el) => { const r = el.getBoundingClientRect(); return r.width > 0 && r.left < left - 0.5; });
    return !pastLeft && right.scrollWidth <= right.clientWidth && !(word && word.scrollWidth > word.clientWidth);
  }
  let was = null, dockWas = null, dockEnd = null;
  function alertSig(alerts) {
    if (!alerts) return null;
    if (alerts.hidden) return [true];
    const box = byId('ct-alerts'), banner = byId('banner'), rs = byId('restart'), fresh = byId('new-view'), note = byId('restart-note');
    return [false, alerts.childElementCount, box && [box.hidden, box.childElementCount], banner && banner.hidden, rs && rs.hidden, fresh && fresh.hidden, note && note.hidden, alerts.textContent];
  }
  function dockStateKey(key) {
    return JSON.stringify([key, document.documentElement.dataset.density || '', alertSig(byId('alert-strip'))]);
  }
  // Under 560px the project picker is at the KPI row's end, and the Needs you dock is over the page (ct-shell.css):
  // the dock starts under the KPI row while that row is in view (--ct-kpi-end, the row's bottom in the window), so the
  // picker stays in view and can be pressed with the dock open. Over 559px or while the dock is hidden no rule reads
  // it, so no box is read and unchanged values are not written.
  function dockTop() {
    if (!narrow || !narrow(559)) return;
    const dock = byId('action-dock'), strip = byId('kpi-strip');
    if (!dock || dock.hidden || !strip) return;
    if (was !== null) dockWas = dockStateKey(was);
    const next = `${Math.max(0, Math.round(strip.getBoundingClientRect().bottom))}px`;
    if (next === dockEnd) return;
    dockEnd = next;
    document.documentElement.style.setProperty('--ct-kpi-end', next);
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
  // The project picker at the KPI row's end (strip) under 560px, else in the top row before the machine state. Gives
  // true when it moved.
  function placeScope(strip) {
    const b = byId('pill-scope'), pulse = byId('pill-pulse');
    if (!b || !pulse) return false;
    if (narrow(559)) {
      if (b.parentNode === strip && !b.nextElementSibling) return false;
      strip.append(b);
      return true;
    }
    if (b.nextElementSibling === pulse) return false;
    pulse.before(b);
    return true;
  }
  // What the top row's room hangs on: the width and the texts in the row. The clock's seconds are left out.
  function roomKey(up, cost) {
    const status = byId('status'), at = byId('updated-at'), scope = byId('pill-scope');
    return JSON.stringify([up, window.innerWidth, cost && cost.textContent, status && status.textContent, at && at.textContent, byId('pill-pulse').textContent, byId('pill-needs').textContent, scope && [scope.hidden, scope.textContent]]);
  }
  // The KPI row's bottom moves with what the row holds (moved, or a text or the width in key), the Density (the tiles'
  // padding, app-layout.js), the alert strip over it (#alert-strip: its lines and which of them show, a restart's note
  // too) and the scroll (start): a draw that changed none of them reads no box (a Tests event on Live Floor), and
  // over 559px or with a hidden dock it skips dockStateKey and resets dockWas so entering phone width or reopening recomputes cleanly.
  function dockAfter(key, moved) {
    if (!narrow || !narrow(559)) { dockWas = null; return; }
    const dock = byId('action-dock');
    if (!dock || dock.hidden) { dockWas = null; return; }
    const dockKey = dockStateKey(key);
    if (moved || dockKey !== dockWas) { dockWas = dockKey; dockTop(); }
  }
  function place(app) {
    const host = byId('top-figs'), strip = byId('kpi-strip'), meta = strip && document.querySelector('.kpi-strip-meta');
    if (!narrow || !host || !meta || !app.headView) return false;
    const needs = tileOf(app, 'needs'), cost = tileOf(app, 'today');
    let moved = false;
    if (needs && narrow(1100)) { if (needs.parentNode) { needs.remove(); moved = true; } } else moved = toStats(app, needs);
    const up = narrow(700) && !narrow(559);
    // The picker first, so the row's room is measured with it where it goes (its name moves the room too); and again
    // after, to stay at the KPI row's end when the feed's state went back there.
    moved = placeScope(strip) || moved;
    const key = roomKey(up, cost);
    if (key !== was) { was = key; moved = costAndFeed(app, up, cost, meta, host, strip) || moved; }
    moved = placeScope(strip) || moved;
    // The KPI row's tiles fit again, to the room the moved tiles left or took.
    if (moved) app.fitHead();
    dockAfter(key, moved);
    return moved;
  }
  // The top row's clicks go through the shell's tile handlers, as the KPI row's do (before: capture, after: bubble), so
  // a press on the cost goes where the tile's press goes. A resize of the width places the figures again, then placed()
  // runs; so does a change of a text in the top row's figures (a cost's count as it moves, a feed's word) when one moved.
  function start(app, { before, after, placed, narrow: shellNarrow }) {
    const host = byId('top-figs');
    if (!host) return;
    narrow = shellNarrow;
    host.addEventListener('click', before, true);
    host.addEventListener('click', after);
    // A resize of the height alone (a phone's address bar as the reader scrolls, issue 1929) is left alone, as app.js
    // watchResize leaves it: the figures' places hang on the width, and the KPI row's bottom does not move.
    const heightOnly = window.DASH_APP.heightOnlyWatch();
    window.addEventListener('resize', () => { if (!heightOnly()) { place(app); placed(); } });
    window.addEventListener('scroll', dockTop, { passive: true });
    new window.MutationObserver(() => { if (place(app)) placed(); }).observe(host, { childList: true, subtree: true, characterData: true });
  }
  window.CT_TOP = { place, start, dockTop };
})();
