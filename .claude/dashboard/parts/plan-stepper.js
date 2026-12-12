// SPDX-License-Identifier: Apache-2.0
// Plan's stepper across the top of the Plan page (parts/plan-page.js draws it): the plan's head, its stages met, and
// the 5 stage buttons (one row on a wide page, 2 columns at 900px and below), each with the count line of its stage
// (countsOf).
// It loads before plan-page.js (panels/index.js DASH_PARTS), which reads window.PLAN_STEPPER at each draw.
(() => {
  'use strict';
  const CT = () => window.CT_SHELL;
  // The counts of plan's stage buttons (CT_SHELL.planStepLine), from its plan list record as each stage's part reads
  // it, and the open pins the lab shows (PLAN_MOCKUP.inView); null with no plan. A finding is open while the plan list
  // gives it no disposition (PLAN_REVIEW.dispOf). issues is null for a refused batch, whose count is not known (bug: its
  // button said 0 issues).
  function countsOf(plan, dr) {
    if (!plan) return null;
    const M = window.PLAN_MOCKUP, D = window.PLAN_DEC, dec = D.decisionsOf(plan).list, b = window.PLAN_FILE.batchOf(plan);
    const { v, open: pins } = M.inView(M.versionsOf(plan).list, M.stateOf(dr, plan)), round = window.PLAN_REVIEW.roundOf(plan).round;
    const found = round ? round.findings : [];
    return { decided: D.decidedOf(dec, D.revisitOf(plan)), decisions: dec.length, version: v ? v.name : '', pins: pins.length,
      findings: found.length, open: found.filter((f) => !window.PLAN_REVIEW.dispOf(f)).length, issues: b.refused ? null : b.list.length };
  }
  // The plan spend of the plan in view (the mockup's M1562), from its plan list record's spent and planusd (its cap):
  // "$1.25 / $5.00"; "not priced" when spent is not a number, "no plan open" with no plan in view.
  function spendOf(ctx, plan, sep = ' / ') {
    if (!plan) return 'no plan open';
    return Number.isFinite(plan.spent) ? `${ctx.money(plan.spent)}${sep}${ctx.money(plan.planusd)}` : 'not priced';
  }
  // The stepper across the top (the mockup's M2326-2351): the head (the plan's title, or its id with no title, and the
  // chips of its id and planner; "No plan open yet" with none), "<n>/5 stages met" with its bar and the plan spend
  // (spendOf), then the 5 stage buttons
  // (one row, or 2 columns at 900px and below), each with its number or tick, its name and its count line. A shut stage's button is disabled.
  // api: the page's button, seatWords and pick (the click of a stage button).
  function el(h, ctx, st, plan, r, dr, api) {
    const sec = h('section', 'plan-stepper'), top = h('div', 'plan-stepper-top'), row = h('div', 'plan-head');
    const met = h('div', 'plan-met'), bar = h('progress', 'plan-met-bar'), steps = h('nav', 'plan-steps'), c = countsOf(plan, dr);
    if (plan) {
      const seat = api.seatWords(plan);
      const title = titleOf(plan);
      row.append(ctx.text.fill(h('strong', 'plan-title'), title, '', new Set(), 'title'), ctx.chip(plan.id, 'quiet'));
      if (seat) row.append(ctx.chip(seat, 'info'));
    } else row.append(h('strong', 'plan-title', 'No plan open yet'), ctx.chip('Start or resume a plan to open stages 2 to 5', 'warn'));
    if (r.failed) row.append(h('span', 'board-from', `The Board could not read the plans: ${r.failed}`));
    else if (!Array.isArray(r.list)) row.append(h('span', 'board-from', 'Reading the plans'));
    bar.max = st.stages.length; bar.value = st.met;
    met.append(h('span', 'board-from', `${st.met}/${st.stages.length} stages met`), bar, ctx.text.measure('Plan spend', spendOf(ctx, plan)));
    top.append(row, met);
    steps.setAttribute('aria-label', 'Plan stages');
    st.stages.forEach((s) => {
      const { num, line } = CT().planStepLine(s, st.at, c), name = h('span', 'plan-step-text');
      const b = api.button(h, '', `plan-step${s.done && s.n !== st.at ? ' plan-step-done' : ''}`, `plan-stage-${s.n}`, !s.open, () => api.pick(s.n));
      b.dataset.stage = String(s.n);
      if (s.n === st.at) b.setAttribute('aria-current', 'step');
      name.append(h('span', 'plan-step-name', s.name), h('span', 'plan-step-count', line));
      b.append(h('span', 'plan-step-num', num), name);
      steps.append(b);
    });
    sec.append(top, steps);
    return sec;
  }
  const titleOf = (plan) => typeof plan.title === 'string' && plan.title.trim() ? plan.title : `Plan ${plan.id}`;
  window.PLAN_STEPPER = { countsOf, el, titleOf, spendOf };
})();
