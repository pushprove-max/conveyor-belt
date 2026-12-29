// SPDX-License-Identifier: Apache-2.0
// Automatic and manual reloads when the heartbeat reports a new Board version.
(() => {
  'use strict';
  let app, asks, byId, doc, panels;
  // A page left open picks up a newer copy of itself only when the owner loses nothing by it (busy(): no focused field,
  // no typed text, no two-click button or question that waits for its second click, no request in flight but the
  // uncounted open.json read, which the new copy does again) and is not mid-read (readingBusy(): scrolled down,
  // touching/scrolling, or viewing an open overlay or dialog). Until then the head says "New version. Reload" by the
  // status mark; the page reloads once it is idle (looked at on each tick and keystroke) or hidden, but never while a
  // panel holds it (holdReload: a text the browser did not store for a reload). Its Reload click waits only on busy()
  // and holds (the click took the focus off a field), never on readingBusy(), and the note says so while busy().
  let newer = false, reloading = false;
  // A field the owner typed in, by its panel, label and place among the panel's fields of that label (a box that
  // can close names its project): a panel draws a field again (with its draft) as a new element in the same place. It holds
  // the reload while it has text, or always if it edits saved text (data-edit: the Release notes box; cleared is an edit).
  // data-edit holds the id of the box's open, part of its name: a box closed and opened again is not the one typed in.
  // A password is kept as typed, spaces too (the server takes one of only spaces).
  const typed = new Set(), kept = (f) => (f.type === 'password' ? f.value !== '' : f.value.trim() !== '') || f.dataset.edit !== undefined;
  const TEXT = ['text', 'search', 'email', 'url', 'tel', 'password', 'number'];
  const textField = (el) => el.tagName === 'TEXTAREA' || (el.tagName === 'INPUT' && TEXT.includes(el.type));
  const fieldName = (f) => `${f.tagName}\n${f.getAttribute('aria-label') || f.name || f.placeholder || ''}\n${f.dataset.edit || ''}`;
  const fieldKey = (f) => {
    const p = f.closest('[data-panel]'), name = fieldName(f);
    const same = p ? Array.from(p.querySelectorAll('input, textarea')).filter((x) => fieldName(x) === name) : [f];
    return `${p ? p.dataset.panel : ''}\n${name}\n${same.indexOf(f)}`;
  };
  // In the page, and in the panels of the other tabs (out of the page, with what the owner left in them).
  const everywhere = (sel) => [doc, ...Array.from(panels.values(), (p) => p.el).filter((el) => el && !el.isConnected)]
    .flatMap((root) => Array.from(root.querySelectorAll(sel)));
  // A caller reads an answer's body in the then() of the answer, before the next event or timer, where busy() runs: an
  // answer whose body no read has started by then is done.
  function inFlight() {
    asks.forEach((a) => { if (a.answered && a.reading === 0) asks.delete(a); });
    return asks.size > 0;
  }
  function hasDraft(fields) {
    return Array.from(fields).some((f) => kept(f) && typed.has(fieldKey(f)));
  }
  function busy() {
    const a = doc.activeElement;
    if (a && a.matches('input, textarea, select')) return true;
    if (hasDraft(everywhere('input, textarea'))) return true;
    // Each two-click button while it waits for its second click, and each question open for a confirm, has data-armed.
    // One in a collapsed panel (the Rules note's Undo: panels/rules.js keeps its mark there) holds nothing: no click reaches it.
    if (everywhere('[data-armed]').some((b) => !b.closest('[data-collapsed="true"]'))) return true;
    return inFlight();
  }
  function reload() { reloading = true; window.location.reload(); }
  // Each key a panel holds the reload by (ctx.holdReload): a text the page alone holds, as the browser did not store it
  // for a reload (no panel sets a hold now). It holds the reload while the page is hidden too; a Reload click
  // then says that a reload loses those texts, and a second click (sure) loads it: the owner, who may have copied them,
  // chooses. Bug: the hold stayed after the owner copied every text, and Reload never loaded the new version. A busy
  // click replaces the warning, so it clears sure. Bug: a later single click reloaded with no warning shown.
  const holds = new Set();
  let sure = false;
  function holdReload(key, on) {
    if (on) holds.add(key); else if (holds.delete(key)) newView();
  }
  function readingBusy() {
    if ((window.scrollY || 0) > 0) return true;
    const deck = doc.querySelector('.needs-deck-canvas');
    if (deck && deck.scrollTop > 0) return true;
    if (app.scrolling?.()) return true;
    return Boolean(doc.querySelector('#overlay-bg:not([hidden]), dialog[open]'));
  }
  // Only the panel that triggered the reload can end its run of failures.
  // A sibling may draw successfully before the failed panel gets its data.
  const retryKey = 'board.drawReload';
  let retried = null;
  function drawSucceeded(id) {
    if (retried === id) retried = null;
  }
  function markRetry(id) {
    try {
      window.sessionStorage.setItem(retryKey, id);
      return true;
    } catch (error) {
      window.console.error('Cannot save the Board reload attempt in session storage', error);
      retried = true;
      return false;
    }
  }
  function newView(view) {
    if (typeof view === 'string') {
      if (app.view === null) app.view = view;
      else if (view !== app.view) newer = true;
    }
    if (!newer || reloading) return;
    if (!holds.size) {
      const [failed] = everywhere('[data-draw-error]');
      if (failed ? !retried && !busy() && markRetry(failed.dataset.drawError) : doc.hidden || (!busy() && !readingBusy())) {
        reload();
        return;
      }
    }
    const note = byId('new-view');
    if (note.hidden) { note.hidden = false; app.fitHead(); }
  }
  function watchView() {
    try {
      retried = window.sessionStorage.getItem(retryKey);
      if (retried) window.sessionStorage.removeItem(retryKey);
    } catch (error) {
      window.console.error('Cannot check the Board reload attempt in session storage', error);
      retried = true;
    }
    byId('reload').addEventListener('click', () => {
      const t = byId('new-view').firstChild;
      if (busy()) { sure = false; t.textContent = 'New version. It loads once you finish. '; }
      else if (holds.size && !sure) { sure = true; t.textContent = 'New version. A reload loses the texts this browser tab could not store. Click Reload again to load it. '; }
      else { reload(); return; }
      app.say(t.textContent);
    });
    // Before the field's own handler, which may draw it again as a new element out of its panel.
    doc.addEventListener('input', (e) => { if (textField(e.target) && kept(e.target)) typed.add(fieldKey(e.target)); newView(); }, true);
    doc.addEventListener('visibilitychange', newView);
  }
  window.DASH_APP.core((given) => {
    app = given;
    ({ asks, byId, doc, panels } = app);
    return { newView, watchView, holdReload, hasDraft, drawSucceeded };
  });
})();
