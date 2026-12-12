// SPDX-License-Identifier: Apache-2.0
// New plan uses the project's draft. Saved plans show the original brief.
// It loads before plan-page.js (panels/index.js DASH_PARTS), which reads window.PLAN_START at each draw.
(() => {
  'use strict';
  const CT = () => window.CT_SHELL;
  function modelOptions(ctx, repo, role, pm, clis) {
    return clis.flatMap((cli) => CT().planRoster(role, { cli }, pm).models.map((m) =>
      [cli + ' ' + m, `${cli[0].toUpperCase() + cli.slice(1)} · ${ctx.modelName(m, repo)}`]));
  }
  function plannerEl(h, ctx, dr, seat, id, { role, pm, view, select, paint }) {
    const box = h('div', 'plan-seat');
    box.append(h('strong', 'plan-seat-name', 'Planner'));
    if (!role || !seat) {
      box.append(h('span', 'board-from', 'The build machine names no models yet.'));
      return box;
    }
    const ro = CT().planRoster(role, seat, pm), opts = modelOptions(ctx, view.repo, role, pm, ro.clis);
    const value = seat.cli + ' ' + CT().bareModel(seat.cli, seat.model);
    if (!opts.some(([v]) => v === value)) opts.unshift(['', 'Pick a model']);
    const key = id ? 'chat' : 'planner';
    const model = select(h, `plan-${key}-model`, 'CLI and model', opts, value);
    const effort = select(h, `plan-${key}-effort`, 'Effort', ro.efforts.map((e) => [e, e]), seat.effort);
    const move = () => {
      const [cli, name] = model.value.split(' ');
      const next = CT().planSeatMove(role, { cli, model: name, effort: effort.value }, {}, pm);
      if (id) dr.reseat[id] = next;
      else dr.planner = next;
      dr.armed = null; dr.note = null; paint();
    };
    model.addEventListener('change', move);
    effort.addEventListener('change', move);
    box.append(model, effort);
    const price = seatPriceText(view.d, seat);
    if (price) box.firstChild.after(h('span', 'board-from plan-seat-price', price));
    return box;
  }
  // The record menu of source src (the mockup's Select record, M1773-1779): its list recs (the page's recsOf()), and a
  // pick that fills the brief with the record's (M1862-1865). A record picked that the list no longer has stays,
  // marked so; a list not read, or with nothing in it, says so in place of the menu.
  function recordEl(h, api, src, recs) {
    const { dr } = api;
    if (!recs) return [h('p', 'board-from plan-record-none', `The Board has not read the ${src[2]} list of this project yet.`)];
    if (!recs.length && !dr.record) return [h('p', 'board-from plan-record-none', `No ${src[2]} is listed for this project.`)];
    const lab = h('label', 'plan-label', 'Select record'), kept = dr.record && !recs.some((x) => x.id === dr.record);
    const s = api.select(h, 'plan-record', `${src[1]} record`, [['', 'Pick a record']].concat(recs.map((x) => [x.id, x.label]),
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
  function el(h, ctx, api) {
    const { dr, src } = api, card = h('section', 'plan-stage plan-start'), srcs = h('div', 'plan-sources');
    card.dataset.stage = '1';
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
    card.append(h('span', 'plan-label', 'Start from'), srcs);
    if (src[2]) card.append(...recordEl(h, api, src, api.recs));
    const lab = h('label', 'plan-label', 'What should change?'), brief = h('textarea', 'field plan-brief');
    lab.htmlFor = brief.id = 'plan-brief';
    brief.rows = 5; brief.maxLength = CT().PLAN_MESSAGE_MAX; brief.value = dr.brief;
    const count = h('small', 'board-from');
    const update = () => {
      const used = CT().planStartText(dr).length;
      count.textContent = `${used.toLocaleString('en-US')} / ${brief.maxLength.toLocaleString('en-US')} characters`;
    };
    update();
    brief.addEventListener('input', () => { dr.brief = brief.value; update(); api.edited(); });
    const foot = h('div', 'plan-start-foot'), capLab = h('label', 'plan-label', 'Plan cap in dollars'), cap = h('input', 'field plan-cap');
    capLab.htmlFor = 'plan-cap'; cap.type = 'text'; cap.id = 'plan-cap'; cap.inputMode = 'decimal'; cap.value = dr.cap; cap.placeholder = 'the host\'s default';
    // The chip follows the cap as it is typed, in place: the field keeps its caret.
    cap.addEventListener('input', () => {
      dr.cap = cap.value;
      const old = document.getElementById('plan-cap-chip');
      if (old) old.replaceWith(capChip(ctx, dr));
      api.edited();
    });
    foot.append(capLab, cap, capChip(ctx, dr), groundChip(ctx, api.ground));
    const actions = h('div', 'plan-start-foot'), usd = startUsd(api.plans);
    actions.append(api.button(h, 'Check & start', 'btn btn-primary', 'plan-start', dr.busy, api.start),
      h('small', 'board-from', usd === null ? 'No estimate' : `Estimated cost ${ctx.money(usd, true)}`),
      api.button(h, 'Discard draft', 'btn', 'plan-discard', dr.busy, api.discard));
    card.append(lab, brief, count, api.planner, foot,
      h('p', 'board-from', 'Claude may share usage with cards. Late costs can exceed the cap. Choose reviewers later.'),
      actions, groundSteps(h, ctx, api.ground));
    return card;
  }
  // The price per 1M tokens of a seat's model, as its tile on Model prices gives it (parts/rules-prices.js seatPrice,
  // from the project's prices d.prices): "$<in> / $<out> per 1M", or "No price (not listed)" when no row prices it;
  // null with no model picked or no prices read. The model is priced by the ID Start plan sends (trimmed, then
  // CT_SHELL.sentModel: an OpenCode model as opencode:<model>).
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
  window.PLAN_START = { el, plannerEl, modelOptions, original, fillBrief };
})();
