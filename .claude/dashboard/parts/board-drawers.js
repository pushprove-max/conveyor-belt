// SPDX-License-Identifier: Apache-2.0
// The drawers of an umbrella's parts on index.html (the Queue's Umbrellas view): a part being built, a blocked part and a
// landed part each have Show its card, which opens its card in a drawer at the right (CT_OVERLAYS.dialog,
// parts/ct-overlays.js) from the Board's own columns: the snapshot's building, review, blocked and landed cards. Esc
// or Close shuts it and gives the focus back to Show its card. A page with no drawers (index.html) has no such button.
// Loaded before parts/board-push.js, whose parents() adds the button to each such part.
(() => {
  'use strict';
  // SHARED: the Board's shared names, read when a drawer opens: seatsNote and projectOf are of parts/board-seats.js, a later part.
  let S, num, send, SHARED;
  // By the part's state: the drawer's title word, the panel its foot button opens (ctx.goTo), that button's words and
  // the note before it (null: none).
  const KINDS = {
    building: ['Card', 'belt', 'Open on Live Floor', 'On the belt now'],
    blocked: ['Blocked', 'needs', 'Open Needs you', null],
    landed: ['Landed', 'landed', 'Open Landed Today', null],
  };
  // A term and its value in the drawer's facts (a text or a node); a value not read is left out.
  function fact(dl, term, value) {
    if (value === null || value === undefined || value === '') return;
    dl.append(S.ctx.h('dt', null, term), S.ctx.h('dd', null, value));
  }
  const when = (t) => (typeof t === 'string' && t ? S.ctx.when(t) : null);
  // A landed card's chip, as Landed today says it: an umbrella split again is not built, a closed one already fixed.
  const landedChip = (c) => (S.ctx.splitNotBuilt(c) ? S.ctx.chip('Split, not built', 'quiet')
    : c.step === 'closed' ? S.ctx.chip('Already fixed', 'quiet') : S.ctx.chip('Landed', 'ok'));
  // The chip and the facts of the part's card (c) in state p.state: its step, cost and times.
  function facts(p, c) {
    const h = S.ctx.h, dl = h('dl', 'board-drawer-facts'), usd = num(c.usd) === null ? null : S.ctx.money(c.usd, c.estimate === true);
    let chip;
    if (p.state === 'building') {
      chip = S.ctx.chip(p.step, 'info');
      fact(dl, 'Step', p.step);
      fact(dl, 'Started', when(c.pickedAt));
      fact(dl, 'At this step since', when(c.stepAt));
    } else if (p.state === 'blocked') {
      chip = S.ctx.chip('Blocked', 'bad');
      fact(dl, 'Since', when(c.since));
    } else {
      chip = landedChip(c);
      // When it landed and its overall time from the first pick-up (tookSec), as Landed today shows them.
      const took = num(c.tookSec) === null ? '' : S.ctx.dur(c.tookSec);
      fact(dl, 'Started', when(c.start));
      fact(dl, 'Landed', typeof c.time === 'string' ? `${S.ctx.clock(c.time)}${took ? ` (${took} overall)` : ''}` : null);
      fact(dl, 'Reviews', num(c.reviews) === null ? null : String(c.reviews));
    }
    fact(dl, 'Cost', usd);
    return [chip, dl];
  }
  // A blocked card's failed step (its track's last failed step: DASH_TRACK_RULES.lastFailed, parts/app-track.js) or
  // null, its reason in a why block and its command output (tail), each through the Board's text parts (text in
  // backticks shows as code).
  function failedStep(c) {
    const at = window.DASH_TRACK_RULES.lastFailed(c.track);
    return at >= 0 ? c.track.steps[at].name : null;
  }
  function blockedBody(body, c) {
    const h = S.ctx.h;
    if (typeof c.reason === 'string' && c.reason.trim()) {
      const why = h('div', 'reason why-block');
      why.append(h('strong', 'why-label', 'Failure'), window.DASH_APP.text.fill(h('div', 'why-text'), c.reason.trim(), null, new Set(), 'why'));
      body.append(why);
    }
    if (typeof c.tail === 'string' && c.tail.trim()) body.append(S.ctx.text.termBox(c.tail, { title: 'Command output', card: typeof c.card === 'string' ? c.card : '' }));
  }
  const targetOf = (c) => {
    if (!c) return null;
    if (num(c.issue) !== null && c.issue > 0) return { isIssue: true, id: String(c.issue), ref: `#${c.issue}` };
    if (typeof c.card === 'string' && c.card) return { isIssue: false, id: c.card, ref: c.card };
    return null;
  };
  // The drawer of part p (partState, parts/board-push.js: state, step, card), opened from the button `from`.
  function open(p, from) {
    const h = S.ctx.h, c = p.card, t = targetOf(c), [word, panel, go, note] = KINDS[p.state];
    // The project the part is of, kept as the drawer opens: Retry goes to it even when Back has shown another since.
    const repo = typeof c.repo === 'string' && c.repo ? c.repo : S.d.repo;
    const el = h('div', 'drawer board-drawer');
    el.setAttribute('role', 'dialog'); el.setAttribute('aria-modal', 'true');
    el.dataset.state = p.state;
    if (t.isIssue) el.dataset.issue = t.id; else el.dataset.card = t.id;
    const head = h('header', 'sheet-head'), close = h('button', 'btn btn-quiet', 'Close');
    close.type = 'button'; close.dataset.closeOverlay = '';
    const title = `${word} ${t.ref} — ${repo}`;
    el.setAttribute('aria-label', title);
    head.append(h('h2', null, title), close);
    const body = h('div', 'sheet-body'), [chip, dl] = facts(p, c), row = h('div', 'board-drawer-row');
    const step = p.state === 'blocked' ? failedStep(c) : null;
    const refEl = h('span', 'issue');
    if (t.isIssue) refEl.textContent = step ? `${t.ref} · ${step}` : t.ref;
    else refEl.append(S.ctx.text.named('card', t.id), ...(step ? [` · ${step}`] : []));
    row.append(S.ctx.tag(repo), chip, refEl);
    body.append(row, window.DASH_APP.text.fill(h('p', 'board-drawer-title'), c.title || 'untitled', null, new Set(), 'title'));
    if (p.state === 'blocked') blockedBody(body, c);
    if (dl.firstChild) body.append(dl);
    // The seats a card being built runs on, as its Board card lists them (seatsNote, parts/board-seats.js).
    if (p.state === 'building') SHARED.seatsNote(body, c, repo === S.d.repo ? SHARED.projectOf(repo) : null);
    const foot = h('footer', 'sheet-foot');
    if (note) foot.append(h('span', 'board-from', note));
    const jump = h('button', 'btn btn-primary', go);
    jump.type = 'button'; jump.dataset.act = `drawer-${panel}`;
    jump.addEventListener('click', () => { window.CT_OVERLAYS.close(false); S.ctx.goTo(panel); });
    foot.append(jump);
    // A retry costs a new build: a second click (ctx.twice), as on Needs you.
    if (p.state === 'blocked') {
      const retry = h('button', 'btn', `Retry ${t.ref}`);
      retry.type = 'button'; retry.dataset.act = 'drawer-retry';
      S.ctx.twice(retry, 'spend', `Click again to retry ${t.ref}`, () => { window.CT_OVERLAYS.close(true); send('retry', [t.id], null, repo); });
      foot.append(retry);
    }
    el.append(head, body, foot);
    // The drawer of a part opened before, now closed, leaves the page: one stays at a time.
    document.querySelectorAll('#overlay-bg > .board-drawer').forEach((x) => { if (x.hidden) x.remove(); });
    window.CT_OVERLAYS.dialog(el, 'drawer', null, from);
  }
  // Show its card for part p, or null: on a page with no drawers, or for a part with no card in those columns.
  function drawerButton(p) {
    if (!window.CT_OVERLAYS || !KINDS[p.state] || !targetOf(p.card)) return null;
    if (!['building', 'review', 'needs', 'landed'].includes(p.col)) return null;
    const b = S.ctx.h('button', 'btn btn-quiet board-part-card', 'Show its card');
    b.type = 'button'; b.dataset.act = 'part-drawer';
    b.addEventListener('click', () => open(p, b));
    return b;
  }
  window.DASH_APP.part('board-drawers', function (shared) {
    SHARED = shared;
    ({ S, num, send } = shared);
    return { drawerButton };
  });
})();
