// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's Harm or self-heals control, under What is a self-heal? (parts/heals-page.js asks for it by name,
// DASH_APP.use). On index.html it is a button that opens the help dialog in the Board: a modal in the one overlay slot
// (parts/ct-overlays.js; Esc and Done close it and give the focus back to the button) that shows the rules of the list
// it opens from, as they are drawn then, and a link to the full rules in docs/cards.md. On index.html, which has no
// overlay slot, it is that link.
(() => {
  'use strict';
  let h, doc;
  // The dialog, made at its first open and kept in the slot; its body is drawn again at each open.
  let dialog = null;
  function open(list, from) {
    const OV = window.CT_OVERLAYS;
    if (!dialog) {
      dialog = h('div', 'modal-card sh-help');
      dialog.id = 'sh-help';
      dialog.setAttribute('role', 'dialog'); dialog.setAttribute('aria-modal', 'true'); dialog.setAttribute('aria-label', 'Harm or self-heals');
    }
    const head = h('header', 'sheet-head'), body = h('div', 'sheet-body'), foot = h('footer', 'sheet-foot'), more = h('p', 'sh-about-more');
    head.append(h('h2', null, 'Harm or self-heals'));
    more.append('The full rules: ', link('Harm or self-heals'), ' in docs/cards.md.');
    body.append(list.cloneNode(true), more);
    const done = h('button', 'btn btn-quiet', 'Done');
    done.type = 'button'; done.dataset.act = 'help-done';
    done.addEventListener('click', () => OV.close(true));
    foot.append(done);
    dialog.replaceChildren(head, body, foot);
    OV.dialog(dialog, 'modal', null, from);
  }
  const link = (text) => { const a = h('a', null, text); a.href = doc; a.target = '_blank'; a.rel = 'noopener'; return a; };
  // The control for the rules list list (a .sh-about-list).
  function control(list) {
    if (!window.CT_OVERLAYS) { const a = link('Harm or self-heals'); a.dataset.focus = 'about-link'; return a; }
    const b = h('button', 'btn btn-quiet', 'Harm or self-heals');
    b.type = 'button'; b.dataset.focus = 'about-link'; b.setAttribute('aria-haspopup', 'dialog');
    b.addEventListener('click', () => open(list, b));
    return b;
  }
  // doc: the address of docs/cards.md's Harm or self-heals section (CARDS_DOC, heals-page.js).
  window.DASH_APP.part('heals-help', (shared) => { ({ h, doc } = shared); return { control }; });
})();
