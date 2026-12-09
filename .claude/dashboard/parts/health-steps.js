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
  // The host's answer to the last click of a button of key (a row's own name), or null.
  const said = (key) => SAID.get(key) || null;
  // A button that sends action with args for repo; key names its row, where the answer shows; while its post is out,
  // each button of key is greyed. no: the words that start a refusal; on success the row shows the host's answer.
  // of: the data the action acts on, as a string (Record test times: the plan); after a success each button of key
  // stays greyed while it is drawn for the same of, so a second press does not send the step done and replace Done
  // with its refusal. A Health read with other data makes it work again.
  function stepButton(ctx, key, text, act, action, args, repo, no = 'Not done', of = null) {
    const b = ctx.h('button', 'btn btn-quiet', text);
    b.type = 'button'; b.dataset.act = act; b.disabled = BUSY.has(key) || (of !== null && DONE.get(key) === of);
    b.addEventListener('click', () => {
      if (BUSY.has(key) || (of !== null && DONE.get(key) === of)) return;
      BUSY.add(key); b.disabled = true; SAID.delete(key); DONE.delete(key);
      ctx.post('control', { action, args, repo })
        .then((r) => r.text().then((t) => [r.ok, String(t).trim() || `the Board answered ${r.status}`]))
        .catch(() => [false, 'the Board did not answer'])
        .then(([ok, s]) => {
          BUSY.delete(key);
          if (ok && of !== null) DONE.set(key, of);
          SAID.set(key, ok ? `Done: ${s}` : `${no}:${ctx.refusal(s).replace(/\.$/, '')}.`);
          ctx.redraw();
        });
    });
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
  window.DASH_APP.part('health-steps', () => ({ said, stepButton, pushHow }));
})();
