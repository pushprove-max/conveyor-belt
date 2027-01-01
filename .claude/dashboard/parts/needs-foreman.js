// SPDX-License-Identifier: Apache-2.0
// A blocked card in Needs you (panels/needs.js), which the Foreman gets first: its question with the answers to choose
// from, the card while the Foreman has it, or the way to the Foreman when none has it. And the owner's answer once its
// step ran. The states, their words and the answers' order are rules of parts/needs-actions.js.
(() => {
  'use strict';
  const { answersOf, BLOCKED_SAYS, blockedState, foremanLink, byReview, answeredWhen, answerDid, foremanOf, foremanAt } = window.DASH_APP.needActions;
  const af = () => window.ACT_FEEDBACK;
  const openNeeds = () => window.CT_OVERLAYS?.showDock?.(true, 'all');
  const fillFor = (ctx, c) => (el, s) => ctx.text.fill(el, s, ctx.text.repoOf(c), new Set(), 'why-said');

  function itemHead(c, ctx, link, [says, tone]) {
    const head = ctx.h('div', 'row-main fm-head');
    head.append(link, ctx.chip(says, tone), fillFor(ctx, c)(ctx.h('h4', 'title'), c.title || 'untitled'));
    return head;
  }
  // The project, and what was done when: "asked by the Foreman 2 min ago".
  function metaLine(c, ctx, word, at) {
    const p = ctx.h('p', 'row-meta'), said = ctx.h('span', null, `${word} `);
    said.append(ctx.since(at, ' ago'));
    p.append(ctx.tag(c.repo), said);
    return p;
  }

  // The question, its answers and the field for the owner's own words. One press sends the answer, to the record that
  // keeps the question, with the since of the question shown: that record refuses an answer to an earlier one. Typed words
  // go as typed: the record sends them to the Foreman, also when they read as one of the answers.
  function questionPart(c, ctx, controlSaid) {
    const { h } = ctx, fill = fillFor(ctx, c), f = foremanOf(c), q = f.question, id = `${c.repo}:${c.card}@${f.since}`;
    const facts = h('dl', 'fm-facts');
    for (const [name, text] of [['What it does', q.does], ['What is wrong', q.wrong]]) {
      if (typeof text === 'string' && text.trim()) facts.append(h('dt', null, name), fill(h('dd'), text));
    }
    const ask = fill(h('p', 'fm-question'), q.question || f.note), box = h('div', 'fm-answers'), own = h('div', 'fm-own');
    // The card and the time of its question are in the markup, so a question put again in the same words is drawn anew
    // (ctx.renew), and the controls of this question are found after a redraw replaced them.
    box.dataset.asked = own.dataset.asked = id;
    const field = h('input', 'field'), typed = h('button', 'btn', 'Send'), controls = [field, typed];
    const keyOf = (slot) => `needs:foreman:${id}:${slot}`;
    const lock = (on) => controls.forEach((x) => { x.disabled = on; });
    const unlockShown = () => document.querySelectorAll('.fm-answers, .fm-own').forEach((part) => {
      if (part.dataset.asked === id) part.querySelectorAll('button, input').forEach((x) => { x.disabled = false; });
    });
    const send = (btn, text, slot) => {
      if (btn.disabled) return;
      if (!text) { ctx.focusInto(field); return; }
      controls.forEach((x) => { if (x !== btn && x.dataset.focus) af()?.clear(x.dataset.focus); });
      lock(true);
      const ctrl = af()?.start({ key: keyOf(slot), focus: btn.dataset.focus, btn, inline: true, repo: c.repo, page: 'Needs you', running: 'Answering', done: 'Answered', onShow: openNeeds });
      controlSaid(ctx, { repo: c.repo, action: 'answer-foreman', args: [c.card, f.since, text, ...(slot === 'own' ? ['--typed'] : [])] }).then((r) => {
        if (r.taken) ctx.keep('draft', id, '');
        const pickerOpen = r.ok && r.said.includes("; a session's picker could not be answered: ");
        if (r.ok && !pickerOpen) { ctrl?.ok({ doneText: 'Answered', note: `You answered: ${text}. Conveyor acts on it in about a minute.`, keepDisabled: true }); return; }
        if (!r.taken) unlockShown();
        ctrl?.fail({ reason: r.taken ? r.said : r.localError || `Not sent: ${r.said}`, taken: r.taken, takenTitle: 'Answered with warning' });
      });
    };
    answersOf(c).forEach((a, i) => {
      const b = h('button', `fm-answer${a.recommended === true ? ' rec' : ''}`), top = h('span', 'fm-answer-top');
      b.type = 'button'; b.dataset.focus = keyOf(i);
      top.append(ctx.text.fill(h('span'), a.label, null, new Set(), 'why-said'), ...(a.recommended === true ? [h('b', null, 'Recommended')] : []));
      b.append(top);
      if (typeof a.does === 'string' && a.does.trim()) b.append(ctx.text.fill(h('span', 'fm-answer-does'), a.does, null, new Set(), 'why-said'));
      b.addEventListener('click', () => send(b, a.label, i));
      box.append(b); controls.push(b);
    });
    field.type = 'text'; field.maxLength = 500; field.placeholder = 'Or type your own answer';
    field.setAttribute('aria-label', 'Your own answer');
    const was = ctx.kept('draft', id);
    field.value = typeof was === 'string' ? was : '';
    field.addEventListener('input', () => ctx.keep('draft', id, field.value));
    typed.type = 'button'; typed.dataset.focus = keyOf('own');
    typed.addEventListener('click', () => send(typed, field.value.trim(), 'own'));
    field.addEventListener('keydown', (e) => { if (e.key === 'Enter') send(typed, field.value.trim(), 'own'); });
    own.append(field, typed);
    controls.forEach((x) => { if (x.dataset.focus) af()?.apply(x, x.dataset.focus); });
    lock(controls.some((x) => { const s = x.dataset.focus && af()?.stateOf(x.dataset.focus); return s && (s.phase === 'run' || s.phase === 'ok' || s.taken); }));
    return [facts, ask, ...(typeof q.failed === 'string' && q.failed ? [fill(h('p', 'fm-failed'), q.failed)] : []), box, own];
  }

  // The one main button: to the Foreman's session when it runs, else to its start with this card. It is a link, so the
  // Terminal page's own rules decide (the session of this project's Foreman, or New terminal with the owner's CLI).
  function foremanButton(c, ctx, start) {
    const a = foremanLink(ctx.h('a', 'btn btn-ok fm-main', start ? 'Start the Foreman on this card' : 'Open the Foreman'), c.repo, c.card);
    a.setAttribute('role', 'button');
    a.addEventListener('keydown', (e) => { if (e.key === ' ') { e.preventDefault(); a.click(); } });
    return a;
  }

  // What the item says in place of a question: a note of the Foreman's, or who has the card.
  function sayPart(c, ctx, state) {
    const { h } = ctx, f = foremanOf(c), p = h('p', 'reason');
    if (f && f.waits !== true) {
      p.classList.add('foreman-note');
      fillFor(ctx, c)(p, `${state === 'asks' ? 'Waits for your answer' : 'Foreman'}: ${f.note}`).append(' · ', ctx.since(foremanAt(f), ' ago'));
      return p;
    }
    const review = byReview(c);
    if (state === 'has') { p.textContent = `Blocked${review ? ' by its review' : ''}. The Foreman is reading the findings. It fixes the card or asks you here.`; return p; }
    p.append(review ? 'The review stopped this card ' : 'This card stopped ', ctx.since(c.since, ' ago'), { none: ', and no Foreman session is running to look at it.', late: ', and the Foreman did not respond.' }[state] || '.');
    return p;
  }

  // blockedItem: the row of a blocked card. given: {link, lead: why it failed, for a card whose record does not say what
  // the Foreman needs (reasonOpen), why: the fold Why it blocked, acts: the nodes of the fold More}.
  function blockedItem(c, ctx, controlSaid, { link, lead, why, acts }) {
    const { h } = ctx, state = blockedState(c), li = h('li', 'row fm-item');
    li.append(itemHead(c, ctx, link, BLOCKED_SAYS[state]));
    if (state === 'question') {
      li.append(...questionPart(c, ctx, controlSaid), why, metaLine(c, ctx, 'asked by the Foreman', foremanAt(foremanOf(c))));
      return li;
    }
    li.append(sayPart(c, ctx, state), ...(lead ? [lead] : []));
    if (state !== 'has') {
      const start = state === 'none' || state === 'old';
      li.append(foremanButton(c, ctx, start), h('p', 'hint', start ? 'Opens a Foreman session with the card and its findings filled in. Its question then shows here.'
        : state === 'asks' ? 'Opens the Foreman session, where you can answer it.' : 'Opens the Foreman session. Its question then shows here.'));
    }
    const more = h('details', 'fm-more');
    more.open = state === 'none' || state === 'late'; // no Foreman looks at the card: its other actions show at once
    more.append(h('summary', null, 'More'), ...acts);
    li.append(why, more, metaLine(c, ctx, 'blocked', c.since));
    return li;
  }

  // doneItem: the owner's answer and what it did, for an hour.
  function doneItem(x, ctx, link) {
    const { h } = ctx, li = h('li', 'row fm-item'), did = h('ul', 'fm-did'), said = h('strong');
    said.append('You answered: ', ctx.text.fill(h('span'), x.answer, null, new Set(), 'why-said'), /[.!?…]\s*$/.test(x.answer) ? '' : '.');
    const p = h('p', 'reason'); p.append(said);
    did.append(...answerDid(x).map((s) => h('li', null, s)));
    const meta = metaLine(x, ctx, 'answered', x.at), time = meta.querySelector('time');
    time.dataset.answered = 'yes'; // the page's clock (tick(), parts/app-feed.js) keeps these words
    time.textContent = answeredWhen(Date.parse(x.at), ctx.now());
    li.append(itemHead(x, ctx, link, ['Done', 'ok']), p, did, meta);
    return li;
  }
  window.DASH_APP.part('needs-foreman', () => ({ blockedItem, doneItem }));
})();
