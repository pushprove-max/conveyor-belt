// SPDX-License-Identifier: Apache-2.0
// The order that undoes a change to the pins, checked against the pins it was worked out from (DASH_APP.control.back), for the Undo of the Board (pinsBack, board-rows.js)
// and of Rules (orderBack, rules-produce.js), and the control records the page's other tabs were answered with. Part of app.js; boot.js loads it before the panels.
(() => {
  'use strict';
  // The pins that undo a change to the pins was that pinned or moved the pins moved, from the newest pins now: a pin
  // another panel set since stays, one the change pinned goes, and one it moved goes back after the pin before it in
  // was (else before the pin after it, else where the moved pins are now). It is the issues of a `control order`; the
  // caller sends them after --was <now, as a JSON list>: the host refuses the order when its pins are not now, so a pin
  // another tab set that this page has not seen yet is never dropped.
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
  // A card's place in the control record's order (order: `control order`'s pins): the first place of its pins (its
  // id, its parent issue and that issue's umbrellas: the snapshot's queue.cards), else of its id; Infinity when none
  // is placed. Pick takes the placed cards first, lowest first, and the rest in record order (testpick(),
  // conveyor/lib/testaction.sh).
  function place(order, x) {
    const at = (p) => { const k = order.indexOf(p); return k < 0 ? Infinity : k; };
    return Math.min(...(Array.isArray(x.pins) && x.pins.length ? x.pins : [x.card]).map(at));
  }
  window.DASH_APP.control.place = place;
  // A control record one tab of the page was answered with goes to the page's other open tabs as well (BroadcastChannel),
  // where each panel hears it as one from another panel (control.answered): so an Undo there that sends a whole order
  // checks it against the newest pins, not against those of that tab's last snapshot, and a whole order starts from
  // them. A message in any other shape is not heard. With no BroadcastChannel, each tab hears only its own answers.
  // A tab at another address of the Board (localhost or a loopback address) is of another origin and hears none of
  // them: there, the Undo's order names the pins it was worked out from (--was), and the host refuses it when its
  // record holds others (pinsBack, board-rows.js; orderBack, rules-produce.js).
  const control = window.DASH_APP.control, mine = control.answered, Chan = window.BroadcastChannel;
  if (typeof Chan !== 'function') return;
  const chan = new Chan('conveyor-board-control');
  control.answered = (from, repo, rec, at) => {
    mine(from, repo, rec, at);
    try { chan.postMessage({ repo, rec, at: Number.isFinite(at) ? at : null }); } catch { /* a record that cannot be copied stays in this tab */ }
  };
  chan.onmessage = (e) => {
    const m = e && e.data;
    if (!m || typeof m !== 'object' || typeof m.repo !== 'string' || !m.repo || !m.rec || typeof m.rec !== 'object' || Array.isArray(m.rec)
      || typeof m.rec.mode !== 'string' || !(m.at === null || Number.isFinite(m.at))) return;
    mine(null, m.repo, m.rec, m.at);
  };
})();
