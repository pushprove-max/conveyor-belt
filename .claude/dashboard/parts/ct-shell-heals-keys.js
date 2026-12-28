// SPDX-License-Identifier: Apache-2.0
window.CT_HEALS_KEY = (e) => {
  'use strict';
  const pane = document.querySelector('#panel-selfheals .sh-pane:not([hidden])');
  if (e.key === '/') {
    e.preventDefault();
    const field = pane?.querySelector('input[type="search"]');
    if (field && !field.closest('[hidden]')) DASH_FOCUS.focusInto(field);
    return;
  }
  if (pane?.dataset.view !== 'entries') return;
  const rows = Array.from(pane.querySelectorAll('.sh-entries-work:not([hidden]) .sh-open'));
  const at = rows.findIndex((row) => row.hasAttribute('aria-current'));
  const next = rows[e.key === 'j' ? at + 1 : at < 0 ? rows.length - 1 : at - 1];
  if (next) {
    e.preventDefault();
    DASH_FOCUS.focusInto(next);
    next.click();
  }
};
