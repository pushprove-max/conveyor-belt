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
  // Shared release timestamp readers for Rules (parts/rules-produce.js) and the Board (parts/board-replies.js, board-cards.js, board-select.js).
  const heldIn = (rec) => (rec && typeof rec === 'object' && Array.isArray(rec.held) ? rec.held.map(String) : null);
  const hostNamed = (head, line) => {
    const m = new RegExp(`^conveyor: control ${head}((?: [1-9][0-9]{0,8})*): saved$`).exec(typeof line === 'string' ? line : '');
    return m ? m[1].split(' ').filter(Boolean) : null;
  };
  const RELEASED_AT = /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$/;
  const plainReleased = (line) => {
    const m = /^conveyor: control release --plain --at (\S+) /.exec(typeof line === 'string' ? line : '');
    const ns = m && RELEASED_AT.test(m[1]) ? hostNamed(`release --plain --at ${m[1]}`, line) : null;
    return ns && ns.length ? { at: m[1], ns } : null;
  };
  // The locked write time from the host's saved line (`conveyor: control <action> --at <time> <issues>: saved`) when it names n.
  // A direct reply puts the saved line before the JSON record (and `control now` can follow it with a release-tests notice);
  // nowbatch() can put a stderr warning before it.
  const releaseLineAt = (action, text, n) => {
    const lines = typeof text === 'string' ? text.split('\n').map((s) => s.trim()).filter(Boolean) : [];
    const atRe = new RegExp(`^conveyor: control ${action} --at (\\S+) `);
    const saved = lines.filter((s) => {
      const m = atRe.exec(s);
      return m ? RELEASED_AT.test(m[1]) && hostNamed(`${action} --at ${m[1]}`, s) !== null : hostNamed(action, s) !== null;
    }).pop() || '';
    const m = atRe.exec(saved);
    const ns = m && RELEASED_AT.test(m[1]) ? hostNamed(`${action} --at ${m[1]}`, saved) : null;
    return ns && ns.includes(String(n)) ? m[1] : null;
  };
  // When rec shows n released (string time or {at, sum}) and not held; else null (held again or unreadable time).
  const releasedAt = (rec, n) => {
    const key = String(n), held = heldIn(rec), r = rec && rec.released && typeof rec.released === 'object' ? rec.released[key] : null;
    const at = r && typeof r === 'object' ? r.at : r;
    return held && !held.includes(key) && typeof at === 'string' && RELEASED_AT.test(at) ? at : null;
  };
  // Strip any leading saved line(s) so JSON.parse receives only the trailing control record.
  const recordLine = (text) => {
    const s = typeof text === 'string' ? text.trim() : '', lines = s.split('\n');
    return lines.length > 1 && lines[lines.length - 1].trim().startsWith('{') ? lines[lines.length - 1].trim() : s;
  };
  Object.assign(window.DASH_APP.control, { heldIn, hostNamed, RELEASED_AT, plainReleased, releaseLineAt, releasedAt, recordLine });
  // A card's place in the control record's order: place() of parts/app-followups.js, which Pulse uses too.
  window.DASH_APP.control.place = window.DASH_FOLLOWUPS.place;
  // A control record one tab of the page was answered with goes to the page's other open tabs as well (BroadcastChannel),
  // where each panel hears it as one from another panel (control.answered): so a whole order starts from the newest pins,
  // and a Rules Undo checks against them rather than that tab's last snapshot. A Queue Undo sends the pins its original
  // action left as --was (pinsBack, board-rows.js). A message in any other shape is not heard. With no BroadcastChannel,
  // each tab hears only its own answers. A tab at another address of the Board (localhost or a loopback address) is of
  // another origin and hears none of them: there, the order names the pins it expects (--was), and the host refuses it
  // when its record holds others (pinsBack, board-rows.js; orderBack, rules-produce.js).
  const control = window.DASH_APP.control, mine = control.answered, Chan = window.BroadcastChannel;
  if (typeof Chan !== 'function') return;
  const chan = new Chan('conveyor-board-control');
  control.answered = (from, repo, rec, at, holds) => {
    mine(from, repo, rec, at, holds);
    try { chan.postMessage({ repo, rec, at: Number.isFinite(at) ? at : null, holds: holds === true }); } catch { /* a record that cannot be copied stays in this tab */ }
  };
  chan.onmessage = (e) => {
    const m = e && e.data;
    if (!m || typeof m !== 'object' || typeof m.repo !== 'string' || !m.repo || !m.rec || typeof m.rec !== 'object' || Array.isArray(m.rec)
      || typeof m.rec.mode !== 'string' || !(m.at === null || Number.isFinite(m.at)) || !(m.holds === undefined || typeof m.holds === 'boolean')) return;
    mine(null, m.repo, m.rec, m.at, m.holds === true);
  };
})();
