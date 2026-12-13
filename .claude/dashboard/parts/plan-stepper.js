// SPDX-License-Identifier: Apache-2.0
// Plan's stepper across the top of the Plan page (parts/plan-page.js draws it): the plan's head, its stages met, and
// the 5 stage buttons (one row above 550px, then 3 and 2), each with the count line of its stage
// (countsOf).
// It loads before plan-page.js (panels/index.js DASH_PARTS), which reads window.PLAN_STEPPER at each draw.
(() => {
  'use strict';
  const CT = () => window.CT_SHELL;
  // The counts of plan's stage buttons (CT_SHELL.planStepLine), from its plan list record as each stage's part reads
  // it, and the open pins the lab shows (PLAN_MOCKUP.inView); null with no plan. A finding is open while the plan list
  // gives it no disposition (PLAN_REVIEW.dispOf). issues is null for a refused batch, whose count is not known (bug: its
  // button said 0 issues).
  function countsOf(plan, dr, ctx) {
    if (!plan) return null;
    const M = window.PLAN_MOCKUP, D = window.PLAN_DEC, dec = D.decisionsOf(plan).list, b = window.PLAN_FILE.batchOf(plan);
    const { v, open: pins } = M.inView(M.versionsOf(plan).list, M.stateOf(dr, plan)), review = window.PLAN_REVIEW.roundOf(plan), { round } = review;
    const found = round ? round.findings : [];
    return { spend: spendOf(ctx, plan, ''), decided: D.decidedOf(dec, D.revisitOf(plan)), decisions: dec.length, version: v ? v.name : '', pins: pins.length,
      review: reviewText(review, plan.saved), findings: found.length, open: found.filter((f) => !window.PLAN_REVIEW.dispOf(f)).length, held: window.PLAN_FILE.filingOf(plan, b.list.length).filing?.state === 'done',
      kind: plan.live?.kind, issues: b.refused ? null : b.list.length };
  }
  function reviewText({ round, bad, left }, saved) {
    if (bad || left) return 'Unreadable';
    if (!round) return 'No round';
    const count = window.PLAN_REVIEW.blockers(round);
    const status = round.state !== 'done' ? round.state[0].toUpperCase() + round.state.slice(1)
      : window.PLAN_REVIEW.staleOf(round, false, saved) ? 'Stale' : '';
    return status && !count ? status : `${status ? status + ' · ' : ''}${count} P0`;
  }
  const chatText = (line) => line ? 'Chat · draft' : 'Chat';
  function nav(h, api, repo, plan, dr, showChat) {
    const row = h('div', 'row');
    row.append(api.button(h, '← Saved plans', 'btn btn-quiet', 'plan-back', false, () => api.screen('list')));
    if (plan) row.append(h('strong', 'grow', repo), api.button(h, chatText(dr.lines[plan.id]), 'btn', 'plan-show-chat', false, showChat));
    return row;
  }
  const sections = ['', 'Brief', 'Decisions', 'Mockup', 'Review', 'Issues'];
  function missing(h, s) {
    const card = h('section', 'plan-stage');
    card.dataset.stage = String(s.n);
    card.append(h('h2', 'board-head', sections[s.n]), h('p', null, s.n === 5 ?
      'Draft the plan and its issues first.' : 'Choose an option for each decision first.'));
    return card;
  }
  // The plan spend of the plan in view (the mockup's M1562), from its plan list record's spent and planusd (its cap):
  // "$1.25 / $5.00"; "not priced" when spent is not a number, "no plan open" with no plan in view.
  function spendOf(ctx, plan, sep = ' / ') {
    if (!plan) return 'no plan open';
    if (!Number.isFinite(plan.spent)) return 'not priced';
    return ctx.money(plan.spent) + (sep ? sep + ctx.money(plan.planusd) : '');
  }
  // The stepper across the top (the mockup's M2326-2351): the head (the plan's title, or its id with no title, and the
  // chips of its id and planner; "No plan open yet" with none), "<n>/5 stages met" with its bar and the plan spend
  // (spendOf), then the 5 stage buttons
  // Saved sections can be inspected before their actions are available.
  // api: the page's button, seatWords and pick (the click of a stage button).
  function el(h, ctx, st, plan, r, dr, api) {
    const sec = h('section', 'plan-stepper'), top = h('div', 'plan-stepper-top'), row = h('div', 'plan-head');
    const met = h('div', 'plan-met'), bar = h('progress', 'plan-met-bar'), steps = h('nav', 'plan-steps'), c = countsOf(plan, dr, ctx);
    if (plan) {
      const seat = api.seatWords(plan);
      const title = titleOf(plan);
      row.append(ctx.text.fill(h('strong', 'plan-title'), title, '', new Set(), 'title'), ctx.chip(plan.id, 'quiet'));
      if (seat) row.append(ctx.chip(seat, 'info'));
      window.PLAN_LIST.actions(row, api, plan);
    } else row.append(h('strong', 'plan-title', 'No plan open yet'), ctx.chip('Start or resume a plan to open stages 2 to 5', 'warn'));
    if (r.failed) row.append(h('span', 'board-from', `The Board could not read the plans: ${r.failed}`));
    else if (!Array.isArray(r.list)) row.append(h('span', 'board-from', 'Reading the plans'));
    bar.max = st.stages.length; bar.value = st.met;
    met.append(h('span', 'board-from', `${st.met}/${st.stages.length} stages met`), bar, ctx.text.measure('Plan spend', spendOf(ctx, plan)));
    top.append(row, met);
    steps.setAttribute('aria-label', 'Plan sections');
    st.stages.forEach((s) => {
      const { num, line, count = line } = CT().planStepLine(s, st.at, c), name = h('span', 'plan-step-text');
      const b = api.button(h, '', `plan-step${s.done && s.n !== st.at ? ' plan-step-done' : ''}`, `plan-stage-${s.n}`, !plan && !s.open, () => api.pick(s.n));
      b.dataset.stage = String(s.n);
      if (s.n === st.at) b.setAttribute('aria-current', 'step');
      const label = plan ? sections[s.n] : s.name;
      b.setAttribute('aria-label', `${label} ${count}`);
      if (plan && s.n > 1) b.title = line;
      name.append(h('span', 'plan-step-name', label), ' ', h('span', 'plan-step-count', count));
      b.append(h('span', 'plan-step-num', num), name);
      steps.append(b);
    });
    sec.append(top, steps);
    return sec;
  }
  const nameOf = (plan) => [plan.name, plan.title].find((v) => typeof v === 'string' && v.trim());
  const titleOf = (plan) => nameOf(plan) || `Plan ${plan.id}`;
  function confirmation(h, ctx, repo, plan, dr, api) {
    const a = dr.armed;
    const file = a.act === 'file' ? window.PLAN_FILE.gate(plan, window.PLAN_FILE.stateOf(dr, plan.id), a.body) : null;
    const stop = a.act === 'stop', paid = !stop && a.act !== 'file';
    const titles = { start: 'Start plan', resume: 'Planner', stop: a.body.round ? 'Stop Review' : 'Stop Planner',
      step: a.chat ? 'Message' : 'More options', mockup: 'Mockup', draft: 'Draft', review: 'Review', file: file?.label };
    const dialog = h('dialog', 'modal-card plan-confirm'), head = h('div', 'plan-start-foot');
    dialog.setAttribute('aria-labelledby', 'plan-confirm-title');
    dialog.addEventListener('cancel', api.disarm);
    const title = h('h2', null, titles[a.act]);
    title.id = 'plan-confirm-title';
    head.append(title, api.button(h, 'Close', 'btn btn-quiet', 'plan-close', false, api.disarm));
    const fill = (tag, cls, text) => ctx.text.fill(h(tag, cls), text, '', new Set(), 'why');
    const detail = h('div', 'plan-bar');
    detail.append(h('strong', null, `Confirm (${a.words}):`), fill('span', 'plan-bar-what', a.label));
    if (file) detail.append(fill('div', 'why-block',
      `Project ${repo} · ${file.count}. All stay held. This writes to GitHub.`));
    if (a.body.message) detail.append(fill('div', 'why-block', a.body.message));
    if (a.act === 'resume') detail.append(h('span', null, 'Run the unanswered turn again. This costs money.'));
    if (stop) detail.append(h('span', null, `Costs already incurred stay. Plan spend is ${spendOf(ctx, plan)}.`));
    if (paid) {
      if (plan && !a.chat && a.act !== 'review' && api.seatWords(plan)) detail.append(h('span', null, api.seatWords(plan)));
      const cap = a.body.usd ? CT().planCapText(a.body.usd) : 'the host’s default';
      const cost = plan ? `${spendOf(ctx, plan, ' spent of ')}. Late costs can exceed the cap.` : `Budget cap is ${cap}.`;
      detail.append(h('span', null, `${a.act === 'review' ? 'Review seats can exceed the cap.' : 'Final cost unknown.'} ${cost}`));
    }
    const actions = h('div', 'plan-bar-row');
    actions.append(api.button(h, 'Cancel', 'btn', 'plan-cancel', false, api.disarm),
      api.button(h, paid ? 'Confirm and run' : 'Confirm action', 'btn btn-primary', 'plan-confirm', false, api.confirm));
    dialog.append(head, fill('small', null, plan ? `${repo} · ${titleOf(plan)}` : repo), detail, actions);
    return dialog;
  }
  function showConfirmation(el, ctx, was) {
    const dialog = el.querySelector('dialog.plan-confirm');
    if (!dialog?.isConnected) return false;
    if (dialog.showModal) dialog.showModal();
    else dialog.open = true;
    ctx.focusQuiet(dialog.querySelector('#' + (['plan-close', 'plan-cancel'].includes(was) ? was : 'plan-confirm')));
    return true;
  }
  function tick(el, ctx) {
    const time = el.querySelector('#plan-elapsed'), output = el.querySelector('#plan-output-age');
    if (time) time.textContent = CT().planRunTime(ctx.now(), Date.parse(time.dateTime));
    if (output) output.textContent = CT().planRunTime(ctx.now(), Date.parse(output.dateTime), true);
  }
  function progress(h, ctx, live) {
    const line = h('span', 'plan-bar-what', CT().planRunLabel(live));
    const start = ctx.parse(live.startedAt);
    if (start !== null) {
      const time = h('time');
      time.id = 'plan-elapsed'; time.dateTime = live.startedAt;
      line.append(` · started ${ctx.stamp(start, { seconds: true })} · `, time);
    }
    if (live.alive) {
      line.append(' · process alive');
      if (ctx.parse(live.lastOutputAt) !== null) {
        const output = h('time');
        output.id = 'plan-output-age'; output.dateTime = live.lastOutputAt;
        line.append(', last output ', output);
      }
    }
    if (live.alive === false) line.append(' · ', ctx.chip("the run's process is gone", 'warn'));
    if (Number.isFinite(live.usd)) line.append(` · ${ctx.money(live.usd)} so far`);
    tick(line, ctx);
    return line;
  }
  function showMockupReason(plan) {
    return plan.run && plan.mockupRun === plan.run && CT().planResumable(plan) && plan.cli !== 'codex';
  }
  function bar(h, ctx, dr, plan, repo, api) {
    const box = h('div', 'plan-bar');
    box.id = 'plan-bar';
    const { button, armOn } = api;
    if (plan?.run && plan.draftRun === plan.run && CT().planResumable(plan)) {
      box.append(ctx.text.fill(h('strong', 'why-block'), `Draft · ${plan.reason || plan.state}`, '', new Set(), 'why'));
    } else if (plan?.reason && (plan.state === 'refused' || showMockupReason(plan))) {
      box.append(ctx.text.fill(h('strong', 'why-block'), plan.reason, '', new Set(), 'why'));
    }
    if (dr.armed && !dr.busy) box.append(confirmation(h, ctx, repo, plan, dr, api));
    if (dr.busy) box.append(ctx.chip('Working…', 'info'));
    const retry = () => button(h, 'Retry last turn', 'btn', `plan-rerun-${plan.id}`, dr.busy,
      () => armOn('resume', plan, `Run the last turn of plan ${plan.id} again`));
    if (plan && CT().planAtCap(plan)) {
      box.append(h('strong', null, 'Run refused'), h('span', null, 'This plan reached its cap. Start a new plan with a new budget.'),
        button(h, 'New plan', 'btn', 'plan-at-cap', dr.busy, () => api.screen('new')));
    } else if (CT().planResumable(plan)) box.append(retry());
    if (CT().planCheckReview(plan)) box.append(button(h, 'Check reviewers', 'btn', 'plan-check-reviewers', false, () => api.pick(4)));
    CT().planStops(plan).forEach((s) => {
      const row = h('div', 'plan-bar-row plan-bar-run');
      const live = plan.live, match = live && live.run === (live.kind === 'review' ? s.body.round : s.body.run);
      row.append(ctx.chip('running', 'info'), match ? progress(h, ctx, live) : h('span', 'plan-bar-what', `Plan ${plan.id}, ${s.what}, is running.`));
      if (CT().planRetryOnly(plan, s.body.run, dr.note?.refusedRetry)) row.append(retry());
      else row.append(button(h, s.word, 'btn', s.id, dr.busy, () => armOn('stop', plan, `Stop plan ${plan.id}, ${s.what}`, s.body)));
      box.append(row);
    });
    if (dr.note) {
      const row = h('div', 'plan-bar-row');
      row.append(ctx.chip(dr.note.word, dr.note.tone), ctx.text.fill(h('span', 'plan-bar-what'), dr.note.text, '', new Set(), 'why'));
      box.append(row);
    }
    if (api.inFlight(plan)) window.PLAN_LIST.lockRun(box);
    box.hidden = !box.childElementCount;
    return box;
  }
  window.PLAN_STEPPER = { sections, bar, tick, showConfirmation, countsOf, el, nameOf, titleOf, spendOf, nav, missing, chatText, reviewText };
})();
