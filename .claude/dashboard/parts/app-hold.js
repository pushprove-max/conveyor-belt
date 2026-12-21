// SPDX-License-Identifier: Apache-2.0
// The hold while the owner scrolls: a draw or a new layout while the page scrolls moves what the owner reads. Until
// SCROLL_MS pass with no scroll, a feed snapshot or a data.js read (the newest: app-feed.js, apply), the Health panel
// drawn again as the feed opens or closes (feedChanged), a panel event of the live feed (the newest of each panel), a panel drawn
// again from a /history reply (app-tabs.js) or a /work reply (ctx.redraw, app.js) wait (hold), and so does
// arrangeSoon() (holdArrange, app-layout.js); then each waiting draw runs, and arrange() runs once. A click or a key
// press that does not scroll the page (scrollsPage) is the owner's own action: it ends the hold at once (release), so what it opens is drawn with the newest
// parts. Part of app.js, which hands it `app` (its names, and its state through getters and setters) as it loads
// (DASH_APP.core); boot.js loads it before the panels.
(() => {
  'use strict';
  // What this part uses of app.js and of its other parts, each bound as it loads (app.bind, at the end).
  let app, arrange, doc, now;
  const bindNames = () => ({ arrange, doc, now } = app);
  const SCROLL_MS = 400;
  const held = new Map();
  let scrolledAt = null, timer = null, releasing = false, arrangeHeld = false, touching = false;
  const scrolling = () => touching || (scrolledAt !== null && now() - scrolledAt < SCROLL_MS);
  // A key press the browser scrolls the page with is part of the scroll, not the owner's action: Page Down held down
  // would otherwise draw at each repeat. In a field the key moves the caret, so it is an action there. A checkbox or a
  // radio button is no such field: the page scrolls. Space on a button, a checkbox or a radio button is a click as
  // well, which ends the hold.
  const SCROLL_KEYS = new Set(['PageUp', 'PageDown', 'Home', 'End', 'ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight', ' ']);
  const FIELDS = 'input:not([type="checkbox"]):not([type="radio"]), textarea, select, [contenteditable]';
  const scrollsPage = (e) => SCROLL_KEYS.has(e.key) && !e.defaultPrevented
    && !(e.target && typeof e.target.closest === 'function' && e.target.closest(FIELDS));
  // Runs fn now, or, while the page scrolls, when the hold ends: the last fn given for key, in place of an earlier one.
  function hold(key, fn) {
    if (releasing || (!scrolling() && !held.size && !arrangeHeld)) { fn(); return; }
    held.delete(key);
    held.set(key, fn);
    // The scroll ended but its timer has not run yet: what waits is drawn now, before this newer draw and never after it.
    if (scrolling()) holdSoon(); else release();
  }
  // Each waiting draw whose key starts with prefix is dropped: a newer draw of all of them came (a feed snapshot).
  function dropHeld(prefix) {
    Array.from(held.keys()).forEach((k) => { if (k.startsWith(prefix)) held.delete(k); });
  }
  // True when arrangeSoon() is to wait for the end of the hold, which then runs arrange() once.
  function holdArrange() {
    if (!releasing && !scrolling()) return false;
    arrangeHeld = true;
    if (!releasing) holdSoon();
    return true;
  }
  function holdSoon() {
    if (timer !== null || touching) return;
    const left = scrolledAt === null ? SCROLL_MS : Math.max(0, SCROLL_MS - (now() - scrolledAt));
    timer = window.setTimeout(holdDone, left);
  }
  // A scroll after the timer was set moves the end of the hold.
  function holdDone() {
    timer = null;
    if (scrolling()) holdSoon(); else release();
  }
  function release() {
    scrolledAt = null;
    touching = false;
    if (timer !== null) { window.clearTimeout(timer); timer = null; }
    if (!held.size && !arrangeHeld) return;
    const fns = Array.from(held.values());
    held.clear();
    releasing = true;
    try { fns.forEach((fn) => fn()); } finally { releasing = false; }
    arrangeHeld = false;
    arrange();
  }
  // Last, so that every name above is set before app.js reads what this part gives back.
  window.DASH_APP.core((given) => {
    app = given;
    app.bind(bindNames);
    const onScroll = () => { if (!releasing) scrolledAt = now(); };
    const onTouch = () => { touching = true; scrolledAt = now(); };
    const onTouchEnd = (e) => {
      touching = Boolean(e && e.type === 'touchend' && e.touches && e.touches.length > 0);
      scrolledAt = now();
      if (!touching && (held.size || arrangeHeld)) holdSoon();
    };
    window.addEventListener('scroll', onScroll, { passive: true });
    doc.addEventListener('scroll', onScroll, { capture: true, passive: true });
    window.addEventListener('touchstart', onTouch, { capture: true, passive: true });
    window.addEventListener('touchmove', onTouch, { capture: true, passive: true });
    window.addEventListener('touchend', onTouchEnd, { capture: true, passive: true });
    window.addEventListener('touchcancel', onTouchEnd, { capture: true, passive: true });
    // Before the control's own handler, which then draws with what the hold kept.
    doc.addEventListener('click', release, true);
    doc.addEventListener('keydown', (e) => { if (!scrollsPage(e)) release(); }, true);
    // A control that takes a scroll key (the length grip: app.js, lengthKey) says so with preventDefault, after the above.
    window.addEventListener('keydown', (e) => { if (e.defaultPrevented) release(); });
    return { hold, dropHeld, holdArrange, scrolling };
  });
})();
