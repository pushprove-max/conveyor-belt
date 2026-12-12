// SPDX-License-Identifier: Apache-2.0
// Plan's stage 1, Start plan (parts/plan-page.js draws it), as the mockup's M1758-1822 draws it: the 4 source cards,
// each with the count of its records (CT_SHELL.planSourceBadge), the record menu of the source picked, the brief, the
// Planner seat, the Judge seat with its Enabled box and the reviewer rows (the draft's one seat state, which Review
// plan shows too: PLAN_REVIEW.seatsOf), and the budget cap with its chip and the grounding chip, then Start plan, and
// last the 4 grounding steps (M1824-1832). The page keeps the draft and sends the start; this file draws them. Every text is set by textContent or .value.
// It loads before plan-page.js (panels/index.js DASH_PARTS), which reads window.PLAN_START at each draw.
(() => {
  'use strict';
  const CT = () => window.CT_SHELL;
  // The record menu of source src (the mockup's Select record, M1773-1779): its list recs (the page's recsOf()), and a
  // pick that fills the brief with the record's (M1862-1865). A record picked that the list no longer has stays,
  // marked so; a list not read, or with nothing in it, says so in place of the menu.
  function recordEl(h, api, src, recs) {
    const { dr } = api;
    if (!recs) return [h('p', 'board-from plan-record-none', `The Board has not read the ${src[2]} list of this project yet.`)];
    if (!recs.length && !dr.record) return [h('p', 'board-from plan-record-none', `No ${src[2]} is listed for this project.`)];
    const lab = h('label', 'plan-label', 'Select record'), kept = dr.record && !recs.some((x) => x.id === dr.record);
    const s = api.select(h, 'plan-record', `${src[1]} record`, [['', 'Choose a record…']].concat(recs.map((x) => [x.id, x.label]),
      kept ? [[dr.record, `${dr.record} (no longer listed)`]] : []), dr.record);
    lab.htmlFor = 'plan-record';
    s.addEventListener('change', () => {
      const rec = recs.find((x) => x.id === s.value);
      dr.record = s.value;
      if (rec) dr.brief = rec.brief;
      dr.armed = null; dr.note = null; api.paint();
    });
    return [lab, s];
  }
  // The Judge seat (M1806-1808): its "Enabled" box, the Judge's on/off of the draft's one seat state, then its seat
  // menus. The box is off while the build machine names no Judge models (no seat).
  function judgeEl(h, ctx, api) {
    const { dr } = api, sv = window.PLAN_REVIEW.seatsOf(dr), box = api.seatEl(h, ctx, 'judge', 'Judge'), lab = h('label', 'plan-judge-on'), on = h('input');
    on.type = 'checkbox'; on.id = 'plan-judge-on'; on.checked = sv.judge; on.disabled = !dr.judge;
    on.addEventListener('change', () => { sv.judge = on.checked; dr.armed = null; dr.note = null; api.paint(); });
    lab.append(on, ' Enabled');
    box.firstChild.after(lab);
    box.append(estEl(h, 'plan-start-est-judge', `Est. judge cost: ${window.PLAN_REVIEW.estWords(ctx, estOf(api).judge)}`));
    return box;
  }
  // The estimates of a review on the draft's seats (PLAN_REVIEW.estimate, on api.costs, a plan record of this host's
  // seat costs; null with no plan listed): the reviewers that are on and the Judge while it is enabled; combined, the
  // two added (null when either is).
  function estOf(api) {
    const R = window.PLAN_REVIEW, { dr } = api, sv = R.seatsOf(dr);
    const e = R.estimate(api.costs, sv.reviewers.filter((r) => r.on !== false).map((r) => r.seat), sv.judge && dr.judge ? dr.judge : null);
    return Object.assign(e, { combined: e.reviewers === null || e.judge === null ? null : e.reviewers + e.judge });
  }
  // An estimate's line of a seat panel (M1806, M1820).
  function estEl(h, id, text) {
    const s = h('span', 'board-from plan-start-est', text);
    s.id = id;
    return s;
  }
  // The reviewer rows (M1810-1822): the rows of the draft's one seat state, each as Review plan draws it
  // (PLAN_REVIEW.rowEl: its checkbox, seat menus and family chip against the Planner seat), and + Add reviewer up to
  // api.max. A row's lens is picked in Review plan.
  function reviewersEl(h, ctx, api) {
    const R = window.PLAN_REVIEW, { dr, max } = api, sv = R.seatsOf(dr), box = h('div', 'plan-seats plan-start-reviewers'), top = h('div', 'plan-seat');
    const rows = { dr, paint: api.paint, seatEl: (hh, c, key, name, holder, prop, role) => api.seatEl(hh, c, key, name, { holder, prop, role }) };
    const add = () => { if (R.editOf(rows)(() => R.addSeat(sv, max))) ctx.focusQuiet(document.getElementById(`plan-rv-on-${sv.reviewers.length}`)); };
    top.append(h('strong', 'plan-seat-name', `Adversarial reviewers (${sv.reviewers.filter((r) => r.on !== false).length} of ${max} max)`),
      api.button(h, '+ Add reviewer', 'btn', 'plan-start-add', sv.reviewers.length >= max, add));
    box.append(top);
    sv.reviewers.forEach((rv, i) => box.append(R.rowEl(h, ctx, rows, sv, i, dr.planner)));
    // After the rows: a row drawn gets its seat (rowEl), so the estimate is of the seats shown.
    const e = estOf(api), w = (v) => R.estWords(ctx, v);
    box.append(estEl(h, 'plan-start-est-reviewers', `Est. reviewers: ${w(e.reviewers)} · Combined with Judge: ${w(e.combined)}`));
    return box;
  }
  // The chip of the cap typed (M1792): "Budget cap: $<cap>", the host's default with none typed, or why it is no cap.
  function capChip(ctx, dr) {
    const c = CT().planCap(dr.cap);
    const el = c.error ? ctx.chip('Budget cap: not a number of dollars', 'bad') : ctx.chip(`Budget cap: ${c.usd === null ? 'the host\'s default' : CT().planCapText(c.usd)}`, 'info');
    el.id = 'plan-cap-chip';
    return el;
  }
  // The grounding chip (M1791) and the strip of its 4 steps under the start card (M1824-1832), from ground (the plan
  // in view's, CT_SHELL.planGround): steps 2 to 4 are always quiet, as the engine keeps no state of their own.
  function groundChip(ctx, ground) {
    const g = CT().planGround(ground), el = ctx.chip(`Grounding: ${g.state}`, g.tone);
    el.id = 'plan-ground-chip';
    return el;
  }
  function groundSteps(h, ctx, ground) {
    const row = h('div', 'plan-ground-steps'), step = CT().planGround(ground).step;
    CT().PLAN_GROUND_STEPS.forEach((label, i) => {
      if (i) row.append(h('span', 'board-from', '→'));
      row.append(ctx.chip(label, i ? 'quiet' : step));
    });
    return row;
  }
  // The estimate of Start plan (M1794): no plan exists before the start, so it is the mean of the runUsd of every plan
  // record in list (the plan list; each read as + More options reads it, PLAN_DEC.moreUsd: a number of 0 or more, else
  // none). null when no record has one, or list is not a list.
  function startUsd(list) {
    const u = (Array.isArray(list) ? list : []).map((p) => window.PLAN_DEC.moreUsd(null, p)).filter((v) => v !== null);
    return u.length ? u.reduce((a, v) => a + v, 0) / u.length : null;
  }
  // The text of Start plan: "Start plan (est. ~$x)", or "Start plan (no estimate)".
  function startText(ctx, list) {
    const u = startUsd(list);
    return `Start plan (${u === null ? 'no estimate' : `est. ${ctx.money(u, true)}`})`;
  }
  // Stage 1 drawn from api (plan-page.js's): {dr (the draft), src (its source, a PLAN_SOURCES entry), recs (its record
  // list, recsOf()), badges (each source's, in PLAN_SOURCES order), max (the most reviewer rows), plans (the plan list's
  // records, for Start plan's estimate: startUsd()), costs (a plan record,
  // for the host's seat costs, or null), ground (the plan in view's `ground`, undefined with none), seatEl(h, ctx, key,
  // name, at?) (a seat's menus), button, select (the page's controls), paint(), edited() (an edit of a text field: the
  // bar alone drawn again), start() (Start plan's click)}.
  function el(h, ctx, api) {
    const { dr, src } = api, card = h('section', 'plan-stage plan-start'), srcs = h('div', 'plan-sources');
    card.dataset.stage = '1';
    card.append(h('h3', 'board-head', 'Start plan'), h('p', 'board-from', 'Write what to build, or pick a record to plan from. Start plan makes a new plan. Use Saved plans to open a plan.'));
    srcs.setAttribute('role', 'group'); srcs.setAttribute('aria-label', 'Starting source');
    // Each source is a card with the count of its records (M1758-1770).
    CT().PLAN_SOURCES.forEach(([k, label], i) => {
      // A new source starts with no record: the last source's (an issue number) is no report or note.
      const b = api.button(h, '', 'btn plan-source', `plan-src-${k}`, false, () => {
        if (dr.source !== k) dr.record = '';
        dr.source = k; dr.armed = null; dr.note = null; api.paint();
      });
      b.append(h('strong', 'plan-source-name', label), ctx.chip(api.badges[i], 'quiet'));
      b.setAttribute('aria-pressed', String(k === src[0]));
      srcs.append(b);
    });
    card.append(h('span', 'plan-label', 'Starting source'), srcs);
    if (src[2]) card.append(...recordEl(h, api, src, api.recs));
    const lab = h('label', 'plan-label', 'Brief (needed to start)'), brief = h('textarea', 'field plan-brief');
    lab.htmlFor = 'plan-brief'; brief.id = 'plan-brief'; brief.rows = 4; brief.maxLength = CT().PLAN_MESSAGE_MAX; brief.value = dr.brief;
    brief.placeholder = 'What the plan is for';
    brief.addEventListener('input', () => { dr.brief = brief.value; api.edited(); });
    const seats = h('div', 'plan-start-seats'), own = h('div', 'plan-seats');
    own.append(api.seatEl(h, ctx, 'planner', 'Planner'), judgeEl(h, ctx, api));
    seats.append(own, reviewersEl(h, ctx, api));
    const foot = h('div', 'plan-start-foot'), capLab = h('label', 'plan-label', 'Budget cap ($)'), cap = h('input', 'field plan-cap');
    capLab.htmlFor = 'plan-cap'; cap.type = 'text'; cap.id = 'plan-cap'; cap.inputMode = 'decimal'; cap.value = dr.cap; cap.placeholder = 'the host\'s default';
    // The chip follows the cap as it is typed, in place: the field keeps its caret.
    cap.addEventListener('input', () => {
      dr.cap = cap.value;
      const old = document.getElementById('plan-cap-chip');
      if (old) old.replaceWith(capChip(ctx, dr));
      api.edited();
    });
    foot.append(h('span', 'board-from', 'The Planner seat runs the plan. The reviewers and the Judge are the seats of Review plan.'),
      capLab, cap, groundChip(ctx, api.ground), capChip(ctx, dr), api.button(h, startText(ctx, api.plans), 'btn btn-primary', 'plan-start', dr.busy, api.start));
    // The cap and Start plan come right after the brief, above the seats (M1789-1795); the grounding steps last.
    card.append(lab, brief, foot, seats, groundSteps(h, ctx, api.ground));
    return card;
  }
  // The price per 1M tokens of a seat's model, as its tile on Model prices gives it (parts/rules-prices.js seatPrice,
  // from the project's prices d.prices): "$<in> / $<out> per 1M", or "No price (not listed)" when no row prices it;
  // null with no model picked or no prices read. The model is priced by the ID Start plan sends (trimmed, then
  // CT_SHELL.sentModel: an OpenCode model as opencode:<model>). Bug: a name typed in Other… with a trailing space
  // missed its row. plan-page.js's seatEl draws it at the right of the Planner's name.
  function seatPriceText(d, seat) {
    const RP = window.RULES_PRICES, p = d && d.prices && typeof d.prices === 'object' ? d.prices : null;
    const model = typeof seat.model === 'string' ? seat.model.trim() : '';
    if (!RP || !p || !model) return null;
    const id = CT().sentModel(seat.cli, model);
    const P = RP.priceFacts(p, RP.pricesShown(d), {}, {}), { r } = RP.seatPrice(P, P.priceAs(id));
    return r ? `${RP.usd(r.input)} / ${RP.usd(r.output)} per 1M` : 'No price (not listed)';
  }
  function fillBrief(ctx, talk, box = document.getElementById('plan-original')) {
    const first = CT().planTalk(talk?.messages).find((m) => m.role === 'you');
    const text = first ? first.text : talk?.failed ? 'Could not read the original brief.' :
      talk?.messages ? 'No original brief was saved.' : 'Reading the original brief…';
    box.replaceChildren();
    ctx.text.fill(box, text, '', new Set(), 'why');
  }
  function original(h, ctx, plan, talk, button, chat, pick) {
    const card = h('section', 'plan-stage plan-start'), box = h('p'), actions = h('div', 'row');
    card.dataset.stage = '1';
    box.id = 'plan-original';
    box.className = 'why-full';
    fillBrief(ctx, talk, box);
    actions.append(button(h, 'Request a change', 'btn', 'plan-change', false, chat),
      button(h, 'See decisions', 'btn btn-primary', 'plan-see', false, () => pick(2)));
    card.append(h('h2', 'board-head', 'Original brief'), box,
      h('p', null, 'Keep the original. Send a change to the planner, then check the new draft.'), actions,
      groundChip(ctx, plan.ground), groundSteps(h, ctx, plan.ground));
    return card;
  }
  window.PLAN_START = { el, seatPriceText, startUsd, original, fillBrief };
})();
