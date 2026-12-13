// SPDX-License-Identifier: Apache-2.0
// New plan uses the project's draft and the Planner menus shared with saved plans.
// It loads before plan-page.js (panels/index.js DASH_PARTS), which reads window.PLAN_START at each draw.
(() => {
  'use strict';
  const CT = () => window.CT_SHELL;
  function plannerEl(h, ctx, dr, seat, id, { role, view, select, paint }) {
    const box = h('div', 'inline-seat-bar');
    box.setAttribute('aria-label', 'Planner CLI, model, and effort');
    box.append(h('strong', 'plan-seat-name', 'Planner:'));
    const ro = CT().planRoster(role, seat);
    const move = (change) => {
      const next = CT().planSeatMove(role, seat, change);
      if (id) dr.reseat[id] = next;
      else dr.planner = next;
      dr.armed = null; dr.note = null; paint();
    };
    const menu = (key, label, options, value) => {
      const opts = options.map((v) => [v, key === 'model' ? ctx.modelName(v, view.repo) : v]);
      if (!options.includes(value)) opts.unshift(['', 'Pick a ' + label]);
      const field = select(h, 'plan-planner-' + key, 'Planner ' + label, opts, value);
      field.disabled = !options.length;
      field.addEventListener('change', () => move({ [key]: field.value }));
      box.append(field);
    };
    if (seat?.cli) box.append(h('span', 'cli-tag cli-' + seat.cli, seat.cli));
    menu('cli', 'CLI', ro.clis, seat?.cli);
    menu('model', 'model', ro.models, CT().bareModel(seat?.cli, seat?.model));
    menu('effort', 'effort', ro.efforts, seat?.effort);
    if (!seat) return box;
    const price = seatPriceText(view.d, seat);
    if (price && dr.screen === 'new') box.append(h('span', 'board-from plan-seat-price', price));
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
    const actions = h('div', 'plan-start-foot'), usd = startUsd(api.plans);
    actions.append(api.button(h, 'Check & start', 'btn btn-primary', 'plan-start', dr.busy, api.start),
      h('small', 'board-from', usd === null ? 'No estimate' : `Estimated cost ${ctx.money(usd, true)}`),
      api.button(h, 'Discard draft', 'btn', 'plan-discard', dr.busy, api.discard));
    card.append(lab, brief, count, groundChip(ctx, api.ground),
      h('p', 'board-from', 'Claude may share usage with cards. Late costs can exceed the cap.'),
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
  window.PLAN_START = { el, plannerEl };
})();
