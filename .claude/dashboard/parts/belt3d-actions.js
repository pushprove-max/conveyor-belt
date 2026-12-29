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
    const h = ctx.h, box = h('div', 'answer b3-actions'), note = h('p', 'answer-note');
    box.dataset.key = key;
    view.actions = box;
    note.setAttribute('aria-live', 'polite');
    const send = (action, label) => {
      const b = h('button', 'b3v-btn', label);
      b.type = 'button';
      ctx.twice(b, 'spend', `Click again to ${label.toLowerCase()} ${named(c)}`, async () => {
        const buttons = box.querySelectorAll('button');
        buttons.forEach((x) => { x.disabled = true; });
        note.textContent = 'Sending…';
        const args = [window.DASH_APP.needActions.target(c)];
        const r = await window.DASH_APP.controlSaid(ctx, { action, args, repo: c.repo });
        note.replaceChildren();
        ctx.text.fill(note, r.ok ? r.said : `Not done: ${r.said}`, null, new Set(), 'answer');
        if (!r.taken) buttons.forEach((x) => { x.disabled = false; });
      });
      box.append(b);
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
    box.append(go, note);
    return box;
  }
  return { actions, move };
});
