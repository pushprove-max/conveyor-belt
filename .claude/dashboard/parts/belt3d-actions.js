// SPDX-License-Identifier: Apache-2.0
// The Factory Floor inspector keeps its action buttons through clock ticks and snapshot updates.
window.DASH_APP.part('belt3d-actions', (shared) => {
  'use strict';
  const { view, named, matches, pick } = shared;
  function move(delta) {
    const cards = view.cards.filter(matches);
    const index = cards.findIndex((c) => c.key === view.pin);
    pick(cards[(index + delta + cards.length) % cards.length].key);
  }

  function actions(c, ctx) {
    const key = JSON.stringify([c.key, c.kind, c.yes, c.issue]);
    if (view.actions?.dataset.key === key) return view.actions;
    const h = ctx.h, af = window.ACT_FEEDBACK, box = h('div', 'answer b3-actions');
    box.dataset.key = key;
    view.actions = box;
    const send = (action, label) => {
      const fbKey = `belt3d:${c.key}:${action}`;
      const b = h('button', 'b3v-btn', label);
      b.type = 'button';
      b.dataset.focus = fbKey;
      ctx.twice(b, 'spend', `Click again to ${label.toLowerCase()} ${named(c)}`, async () => {
        const [running, doneVerb] = af?.verbs(action) || ['Working', 'Done'];
        const buttons = box.querySelectorAll('button');
        buttons.forEach((x) => { if (x !== b) x.disabled = true; });
        const ctrl = af?.start({ key: fbKey, focus: fbKey, btn: b, repo: c.repo, page: '3D View', dest: 'belt3d', multiRepo: true, running, done: doneVerb });
        const args = [window.DASH_APP.needActions.target(c)];
        const r = await window.DASH_APP.controlSaid(ctx, { action, args, repo: c.repo });
        if (r.ok) {
          ctrl?.ok({ doneText: doneVerb, detail: r.said || undefined, keepDisabled: true });
        } else {
          if (!r.taken) buttons.forEach((x) => { x.disabled = false; });
          ctrl?.fail({ reason: r.taken || r.localError ? r.said : `Not done: ${r.said}`, taken: r.taken, takenTitle: `${doneVerb} with warning` });
        }
      });
      box.append(b);
      af?.apply(b, fbKey);
    };
    if (c.repo && (c.issue > 0 || (c.issue === 0 && c.card && c.card !== 'push'))) {
      if (c.kind === 'blocked') {
        if (c.yes) send('approve', 'Approve');
        else {
          send('retry', 'Retry');
          if (c.issue > 0) send('unblock', 'Hold');
        }
      } else if (c.kind === 'held') send('release', 'Release');
      else if (c.kind === 'queued' || c.kind === 'waiting') send('hold', 'Hold');
    }
    const [id, label] = { run: ['belt', 'On the belt'], landed: ['landed', 'Landed today'], blocked: ['needs', 'Needs you'] }[c.kind] || ['board', 'Queue'];
    const go = h('button', 'b3v-btn', `Open ${label} →`);
    go.type = 'button';
    go.addEventListener('click', () => ctx.goTo(id));
    box.append(go);
    return box;
  }
  return { actions, move };
});
