// SPDX-License-Identifier: Apache-2.0
// A card whose build session asked the owner a decision, on Needs you (panels/needs.js, which asks for it by name:
// DASH_APP.use; its cards.asks, the snapshot's needsYou.asks): its question, then one button for each option, in order.
// A click sends POST /control decide <card> <the option's number, from 1> --asked <when the question was asked>, as
// `conveyor.sh decide` takes it, and the card's build session goes on with that option, unless the card's dollar
// limits are spent, which blocks it (sentNote). While it is sent and once it is taken, the buttons are disabled and
// the row is greyed until the card leaves Needs you; a refusal gives them back with the host's answer.
(() => {
  'use strict';
  // The row of card x; link: the card's link, as Needs you draws it for its other cards; sent: Needs you's POST
  // /control, read as {ok, said} (controlSaid, panels/needs.js).
  function askRow(x, ctx, link, sent) {
    const h = ctx.h, li = h('li', 'row'), head = h('div', 'row-main');
    head.append(link, h('span', 'title', x.title || 'untitled'), ctx.chip('Asks you', 'warn'));
    const meta = h('p', 'row-meta');
    meta.append(ctx.tag(x.repo), ctx.since(x.since, ' ago'));
    const ask = h('div', 'reason why-block');
    ask.append(h('strong', 'why-label', 'Its question'), ctx.text.fill(h('div', 'why-text'), x.question, x.repoUrl || null, new Set(), 'why'));
    const form = h('div', 'answer'), note = h('p', 'answer-note');
    note.setAttribute('aria-live', 'polite');
    const buttons = x.options.map((o, i) => {
      const b = ctx.text.fill(h('button', 'btn btn-option'), o, null, new Set(), 'why');
      b.type = 'button'; b.dataset.option = String(i + 1);
      b.setAttribute('aria-label', `Option ${i + 1}: ${o}`);
      return b;
    });
    const lock = (on) => { buttons.forEach((b) => { b.disabled = on; }); };
    buttons.forEach((b, i) => b.addEventListener('click', () => {
      if (b.disabled) return;
      lock(true);
      note.textContent = 'Sending…';
      // The time the shown question was asked goes with its option: the host refuses it when the card asks another
      // question now, or waits on none (answered, shut or blocked), so a stale button never answers what it does not show.
      sent(ctx, { action: 'decide', args: [x.card, String(i + 1), '--asked', x.since], repo: x.repo })
        .then((r) => {
          if (!r.ok) { lock(false); note.replaceChildren(); ctx.text.fill(note, `Not done: ${r.said}`, null, new Set(), 'why'); return; }
          li.classList.add('is-pending');
          note.textContent = sentNote(i);
        });
    }));
    form.append(...buttons);
    li.append(head, meta, ask, form, note);
    return li;
  }
  // What the row says once the host took option i (from 0): the answer is written, but the card can still block, as
  // its dollar limits block it once the session that asked has spent them (askowner(), lib/decision.sh).
  function sentNote(i) {
    return `Sent option ${i + 1}. The card goes on with it, unless its dollar limit is spent: then it blocks. The Board shows which in about a minute.`;
  }
  window.DASH_APP.part('needs-ask', () => ({ askRow, sentNote }));
})();
