// SPDX-License-Identifier: Apache-2.0
// Control answer handling for panels/board.js: records the control state a host reply brings, keeps answers for
// projects not currently shown, and subscribes to replies broadcast from other panels (such as Rules).
(() => {
  'use strict';
  window.DASH_APP.part('board-replies', function (shared) {
    const { S, issues, ctl, waitsOf, send, say, place, lanes, draw, clearWait, onMoved } = shared;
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
    // kept for it (S.kept) until it is picked again (render). The line's Undo stays: a Queue Undo checks the pins the
    // original action left (pinsBack); a Rules Undo works out its order from the newest pins when clicked (orderBack).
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
      try { rec = JSON.parse(window.DASH_APP.control.recordLine(said)); } catch { /* not a record: the answer is text */ }
      const at = Number(r.headers && typeof r.headers.get === 'function' ? r.headers.get('X-Answered-At') : NaN);
      const ms = Number.isFinite(at) && at > 0 ? at * 1000 : null;
      if (rec && typeof rec === 'object' && typeof rec.mode === 'string') {
        const holds = action === 'pause' || action === 'resume' || action === 'stop';
        if (here) heard(rec, ms, holds); else keepFor(to, rec, ms, holds);
        window.DASH_APP.control.answered(hear, to, rec, ms, holds);
      }
      return ms;
    }
    // Shared ACT_FEEDBACK wiring for panels/board.js send() and Health's pushPair buttons.
    let lastBtn = null;
    const captureBtn = (b) => { lastBtn = b; };
    const takeBtn = () => { const b = lastBtn; lastBtn = null; return b; };
    function fbFocus(action, args, to, where, btn, opts) {
      if (opts && opts.focus) return opts.focus;
      if (btn && btn.dataset && btn.dataset.focus) return btn.dataset.focus;
      const act = (btn && btn.dataset && btn.dataset.act) || action;
      const id = Array.isArray(args) && args.length ? args.slice(0, 2).join(':') : '';
      return `board:${where}:${to}:${act}${id ? `:${id}` : ''}`;
    }
    function fbPlace(where) {
      const w = String(where || '');
      if (w === 'board-loop') return { page: 'On the Belt', dest: 'live', sub: 'active' };
      if (w === 'board-push') return { page: 'Push & Checks', dest: 'live', sub: 'push', multiRepo: true };
      if (w.startsWith('health:push:belt:')) return { page: 'On the Belt', dest: 'live', sub: 'active', multiRepo: true };
      if (w.startsWith('health:')) return { page: 'Health', dest: 'telemetry', sub: 'health', multiRepo: true };
      if (w.startsWith('foot:belt:')) return { page: 'On the Belt', dest: 'live', sub: 'active', multiRepo: true };
      if (w.startsWith('foot:landed:')) return { page: 'Landed Today', dest: 'live', sub: 'landed', multiRepo: true };
      if (w.startsWith('foot:needs:')) return { page: 'Needs you', dest: '', sub: '', multiRepo: true, onShow: () => window.CT_OVERLAYS?.showDock?.(true, 'all') };
      if (w.startsWith('foot:inspect:')) {
        const ds = typeof document !== 'undefined' ? document.documentElement.dataset : {};
        return { page: 'Card Inspector', dest: ds.ctDest || '', sub: ds.ctSub || '', multiRepo: true };
      }
      return { page: 'Queue', dest: 'queue', sub: 'board' };
    }
    function fbStart(action, args, to, where, opts, onRetry) {
      const af = window.ACT_FEEDBACK, btn = (opts && opts.btn) || takeBtn();
      if (!af) return null;
      const focus = fbFocus(action, args, to, where, btn, opts);
      const key = (opts && opts.key) || focus;
      if (btn && btn.dataset && !btn.dataset.focus) btn.dataset.focus = focus;
      const [defRun, defDone] = af.verbs(action, args);
      const running = (opts && opts.running) || defRun;
      const done = (opts && opts.done) || defDone;
      const place = fbPlace(where);
      const retryOpts = { ...(opts || {}), btn: null, key, focus };
      const handle = af.start({
        key,
        focus,
        btn: btn && btn.isConnected ? btn : null,
        repo: to,
        page: place.page,
        dest: place.dest,
        sub: place.sub,
        multiRepo: Boolean(place.multiRepo),
        onShow: place.onShow,
        running,
        done,
        showToast: Boolean(opts && opts.showToast),
        onDraw: () => { draw(); if (opts && typeof opts.onDraw === 'function') opts.onDraw(); },
        onRetry: typeof onRetry === 'function' ? () => onRetry(retryOpts) : null,
      });
      return handle ? { handle, done } : null;
    }
    function fbDone(fb, { ok, msg, undo, to, lost }) {
      if (!fb) return;
      if (ok) {
        fb.handle.ok({
          doneText: fb.done,
          detail: msg,
          doneAction: undo ? { label: 'Undo', run: () => undo(to) } : null,
          showToast: Boolean(undo || fb.done === 'Started'),
        });
      } else if (lost) {
        fb.handle.lost({ msg });
      } else {
        fb.handle.fail({ reason: msg });
      }
    }
    function fbSync(root) {
      if (root) window.ACT_FEEDBACK?.sync?.(root);
    }
    // Hold and Queue undo each other.
    function hold(item) { const n = String(item.issue); send('hold', [n], null, null, (r) => send('release', [n], null, r)); }
    const { releasedAt, releaseLineAt, recordLine } = window.DASH_APP.control;
    // Released before a queued card: its place in the order is set while it is still held, and only then is it
    // released, so a loop that picks between the two never takes it ahead of where it was put. Both name the project
    // the card was moved in, whichever is picked while the first is out.
    // A card released while an issue it depends on is open says so beside it at once (S.released), for as long as it
    // still waits, in the project it was released in: another project picked forgets it.
    function release(item, before) {
      const n = String(item.issue), wasHeld = Boolean(ctl() && issues(ctl().held).includes(item.issue));
      const isBenefit = !wasHeld && shared.benefitOnly(item);
      let relAt = null, orderBack = null;
      const capture = (text) => { relAt = releaseLineAt('release', text, n); return recordLine(text); };
      const done = () => { if (waitsOf(item).length) S.released.add(item.issue); };
      // A benefit-only issue was not in held: Undo removes only its released entry if still at relAt, never adding a hold.
      // After a drag onto Queue, restore the prior pins once the release Undo succeeds.
      const undo = (r) => {
        const rel = wasHeld ? send('hold', [n], null, r)
          : relAt ? send('release', ['--undo', relAt, n], null, r)
            : (say(`Not done: Undo has no release time for #${n}.`), Promise.resolve(false));
        return rel.then((ok) => (ok && orderBack ? orderBack(r) : ok));
      };
      const args = isBenefit ? ['--benefit', n] : [n];
      if (!before) { send('release', args, done, null, undo, undefined, undefined, { batchRecord: capture }); return; }
      const repo = S.d.repo;
      place(item, before, (b) => { orderBack = b; }).then((ok) => { if (ok) send('release', args, done, repo, undo, undefined, undefined, { batchRecord: capture }); });
    }
    window.DASH_APP.control.hear(hear);
    window.DASH_APP.control.idle(clearWait);
    return { answerRecord, heard, keepFor, hear, hold, release, releasedAt, releaseLineAt, recordLine, captureBtn, takeBtn, fbPlace, fbStart, fbDone, fbSync };
  });
})();
