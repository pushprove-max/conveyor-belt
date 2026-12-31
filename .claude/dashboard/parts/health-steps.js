// SPDX-License-Identifier: Apache-2.0
// The buttons a Health row (panels/health.js, which asks for it by name: DASH_APP.use) puts in its Next step when an
// action of POST /control (control_ok(), .claude/scripts/dashboard_server_control.py) already takes that step: Record
// test times; and what a Last push row says to do with its Push landed and Push now (DASH_APP.pushPair,
// parts/board-push.js). Each button sends its action on a click, then draws Health again with the answer (said), which
// its row shows. A row gets a button only when its data fixes the whole effect of the action sent. So a Dependency
// cycles row gets none: a cycle is a set of issues that reach each other, through follow-ups too, so it does not say
// which issue's Depends on: line names which (`depends <a> remove <b>` needs that line). Nor does a row that says to
// lower cards at once: `cap` takes a new cap, not "one lower", so a cap read before a change made elsewhere could raise it.
(() => {
  'use strict';
  const SAID = new Map(), BUSY = new Set(), DONE = new Map();
  // Shared ACT_FEEDBACK start helper for Health panel actions (panels/health.js and parts/health-clis.js).
  function startFb(ctx, { key, focus = key, btn = null, repo = '', sub = 'health', action, args, running, done, showToast = false, onRetry = null }) {
    const af = window.ACT_FEEDBACK;
    if (!af) return null;
    const [defRun, defDone] = action ? af.verbs(action, args) : ['', ''];
    return af.start({
      key, focus, btn: btn && btn.isConnected ? btn : null, repo,
      page: 'Health', dest: 'telemetry', sub, multiRepo: true,
      running: running || defRun, done: done || defDone, showToast,
      onDraw: ctx.redraw, onRetry,
    }) || null;
  }
  // The host's answer to the last click of Record test times for repo, or null.
  const timesSaid = (repo) => SAID.get(repo) || null;
  // The Record test times button for repo: sends `test-settings record-times` on a click, then draws Health again with
  // the answer (timesSaid). plan: the serialized plan the row is drawn for; after a success the button stays greyed
  // while it is drawn for the same plan, so a second press does not send the step done and replace Done with its
  // refusal. A Health read with another plan makes it work again.
  function recordTimesButton(ctx, repo, plan) {
    const key = `health:record-times:${repo}`, af = window.ACT_FEEDBACK;
    const b = ctx.h('button', 'btn btn-quiet', 'Record test times');
    b.type = 'button'; b.dataset.act = 'record-times'; b.dataset.focus = key;
    if (DONE.get(repo) !== plan && af?.stateOf(key)?.phase === 'ok') af.clear(key);
    b.disabled = BUSY.has(repo) || DONE.get(repo) === plan;
    const run = (btn) => {
      if (BUSY.has(repo) || DONE.get(repo) === plan) return;
      BUSY.add(repo); b.disabled = true; SAID.delete(repo); DONE.delete(repo);
      const fb = startFb(ctx, { key, btn, repo, action: 'test-settings', args: ['record-times'], onRetry: () => run(null) });
      ctx.post('control', { action: 'test-settings', args: ['record-times'], repo })
        .then((r) => window.DASH_APP.textOrStatus(r).then((t) => [r.ok, String(t).trim() || `the Board answered ${r.status}`]))
        .catch((e) => [false, 'the Board did not answer', e?.localError])
        .then(([ok, s, error]) => {
          BUSY.delete(repo);
          const msg = ok ? `Done: ${s}` : error || `Not recorded:${ctx.refusal(s).replace(/\.$/, '')}.`;
          if (ok) DONE.set(repo, plan);
          SAID.set(repo, msg);
          if (ok) fb?.ok({ doneText: 'Recorded', detail: msg, keepDisabled: true });
          else fb?.fail({ reason: msg });
          ctx.redraw();
        });
    };
    b.addEventListener('click', () => run(b));
    return b;
  }
  // What a Last push row's Next step says to do with its pair (DASH_APP.pushPair): click the buttons that can work now,
  // or wait for the reason the row shows beside them; null with no pair (the Board part did not load).
  const PUSH_NAMES = { 'push-landed': 'Push landed', 'push-now': 'Push now' };
  function pushHow(pair) {
    if (!Array.isArray(pair)) return null;
    const on = pair.filter((b) => b && b.dataset && b.dataset.guard && !b.disabled && PUSH_NAMES[b.dataset.act]).map((b) => PUSH_NAMES[b.dataset.act]);
    return on.length ? `click ${on.join(' or ')}, then click again` : 'use Push landed or Push now when the row no longer says why they cannot work';
  }
  window.DASH_APP.part('health-steps', () => ({ timesSaid, recordTimesButton, pushHow, startFb }));
})();
