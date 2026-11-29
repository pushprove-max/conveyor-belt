// SPDX-License-Identifier: Apache-2.0
// The pins that undo a change to the pins (DASH_APP.control.back), for the Undo of the Board (pinsBack, board-rows.js)
// and of Rules (orderBack, rules-produce.js). Part of app.js; boot.js loads it before the panels.
(() => {
  'use strict';
  // The pins that undo a change to the pins was that pinned or moved the pins moved, from the newest pins now: a pin
  // another panel set since stays, one the change pinned goes, and one it moved goes back after the pin before it in
  // was (else before the pin after it, else where the moved pins are now).
  function back(was, moved, now) {
    const out = now.filter((n) => !moved.includes(n)), slot = Math.max(0, now.findIndex((n) => moved.includes(n))), at = (n) => out.includes(n);
    was.forEach((n, k) => {
      if (!moved.includes(n)) return;
      const p = was.slice(0, k).filter(at).pop(), s = was.slice(k + 1).find(at);
      out.splice(p !== undefined ? out.indexOf(p) + 1 : s !== undefined ? out.indexOf(s) : slot, 0, n);
    });
    return out;
  }
  window.DASH_APP.control.back = back;
})();
