// SPDX-License-Identifier: Apache-2.0
// The Board's two ways to put the keyboard on an element, the one file that calls an element's own focus() (the lint,
// eslint.config.js, refuses it in every other Board file). index.html and login.html load it before their other
// files; a panel and the machine head get both on their ctx (app.js, parts/app-feed.js), and a file with no ctx in
// reach calls them on window.DASH_FOCUS.
// focusQuiet(el): the page stays where it is, for a draw, a redraw or a refresh, which must not make the page jump.
// focusInto(el): the page scrolls to el, for a move the user asked for (a jump to a row, a link to a section).
// focusWindow(): brings the browser window forward when a browser notification is clicked.
// Each does nothing when missing or blocked.
(function () {
  'use strict';
  const can = (el) => Boolean(el) && typeof el.focus === 'function';
  window.DASH_FOCUS = Object.freeze({
    focusQuiet(el) { if (can(el)) el.focus({ preventScroll: true }); },
    focusInto(el) { if (can(el)) el.focus(); },
    focusWindow() { try { if (can(window)) window.focus(); } catch { /* focus can be blocked */ } },
  });
}());
