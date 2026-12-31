// SPDX-License-Identifier: Apache-2.0
// Control answer handling for panels/board.js: records the control state a host reply brings, keeps answers for
// projects not currently shown, and subscribes to replies broadcast from other panels (such as Rules).
(() => {
  'use strict';
  window.DASH_APP.part('board-replies', function (shared) {
    const { S, issues, lanes, draw, clearWait, onMoved } = shared;
    // The record a control answer brought (ms: when the host had it, or null) stands as the one in force here, as long
    // as the Board's own answer does (render). Each card it moves into or out of Held came to its column then; the
    // others keep their time (a card the page did not draw before it takes the answer's time in lanes()). holds: the
    // answer is to Pause, Resume or Stop (S.ctlHolds: render holds only such an answer against a snapshot of another mode).
    function heard(rec, ms, holds, state = S) {
      const inHeld = () => new Set(issues(lanes(state).held).map((x) => x.issue));
      const was = inHeld();
      state.ctl = rec; state.ctlAt = ms; state.ctlHolds = holds === true;
      const now = inHeld(), when = ms ? new Date(ms).toISOString() : null;
      let changed = false;
      new Set([...was, ...now]).forEach((n) => { if (was.has(n) !== now.has(n)) { state.moved.set(n, when); changed = true; } });
      if (changed) onMoved();
    }
    // One the Rules panel was answered with is drawn as the Board's own for the project shown; one for another project is
    // kept for it (S.kept) until it is picked again (render). The line's Undo stays: an Undo of a change to the pins
    // works out what it sends from the newest pins when it is clicked (pinsBack).
    const keepFor = (repo, rec, ms, holds) => {
      const k = S.kept.get(repo);
      if (k && k.d) heard(rec, ms, holds, k);
      else S.kept.set(repo, { floor: null, ctl: rec, ctlAt: ms, ctlHolds: holds === true });
    };
    // One heard before the Board has a part (another tab's snapshot holds none) is kept too: render takes it at the first draw.
    const hear = (repo, rec, ms, holds) => {
      clearWait(repo);
      if (S.d && repo === S.d.repo) { heard(rec, ms, holds); draw(); }
      else keepFor(repo, rec, ms, holds);
    };
    // An ok answer of send(): the control record it brought, if any, stands here (here: its project is on screen) or is
    // kept for its project. Returns when the page's host had the answer (X-Answered-At: its clock, in whole seconds
    // rounded up), in ms, or null. A snapshot the collector began at or after it read the record, and the issues, after
    // this change.
    function answerRecord(action, to, said, r, here) {
      let rec = null;
      try { rec = JSON.parse(said); } catch { /* not a record: the answer is text */ }
      const at = Number(r.headers && typeof r.headers.get === 'function' ? r.headers.get('X-Answered-At') : NaN);
      const ms = Number.isFinite(at) && at > 0 ? at * 1000 : null;
      if (rec && typeof rec === 'object' && typeof rec.mode === 'string') {
        const holds = action === 'pause' || action === 'resume' || action === 'stop';
        if (here) heard(rec, ms, holds); else keepFor(to, rec, ms, holds);
        window.DASH_APP.control.answered(hear, to, rec, ms, holds);
      }
      return ms;
    }
    window.DASH_APP.control.hear(hear);
    window.DASH_APP.control.idle(clearWait);
    return { answerRecord, heard, keepFor, hear };
  });
})();
