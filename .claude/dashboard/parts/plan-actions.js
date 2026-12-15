// SPDX-License-Identifier: Apache-2.0
// Saved plan tools, confirmation dialog and live run status.
(() => {
  'use strict';
  const CT = () => window.CT_SHELL;
  function reviewText({ round, bad, left }, saved) {
    if (bad || left) return 'Unreadable';
    if (!round) return 'No round';
    const count = window.PLAN_REVIEW.blockers(round);
    const status = round.state !== 'done' ? round.state[0].toUpperCase() + round.state.slice(1)
      : window.PLAN_REVIEW.staleOf(round, false, saved) ? 'Stale' : '';
    return status && !count ? status : `${status ? status + ' · ' : ''}${count} P0`;
  }
  // The plan spend of the plan in view (the mockup's M1562), from its plan list record's spent and planusd (its cap):
  // "$1.25 / $5.00"; "not priced" when spent is not a number, "no plan open" with no plan in view.
  function spendOf(ctx, plan, sep = ' / ') {
    if (!plan) return 'no plan open';
    if (!Number.isFinite(plan.spent)) return 'not priced';
    return ctx.money(plan.spent) + (sep ? sep + ctx.money(plan.planusd) : '');
  }
  function el(h, ctx, plan, api) {
    const sec = h('section', 'plan-tools'), row = h('div', 'plan-head');
    sec.append(row);
    if (!plan) {
      row.append(h('strong', 'plan-title', 'No plan open yet'));
      return sec;
    }
    row.append(ctx.text.fill(h('strong', 'plan-title'), titleOf(plan), '', new Set(), 'title'), ctx.chip(plan.id, 'quiet'));
    if (plan.issueNum) row.append(h('span', 'issue-pill', `Refining #${plan.issueNum}`));
    if (api.seatWords(plan)) row.append(ctx.chip(api.seatWords(plan), 'info'));
    window.PLAN_LIST.actions(row, api, plan);
    sec.append(ctx.text.measure('Plan spend', spendOf(ctx, plan)));
    return sec;
  }
  const nameOf = (plan) => [plan.name, plan.title].find((v) => typeof v === 'string' && v.trim());
  const titleOf = (plan) => nameOf(plan) || `Plan ${plan.id}`;
  function confirmation(h, ctx, repo, plan, dr, api) {
    const a = dr.armed;
    const file = a.act === 'file' && window.PLAN_FILE.gate(plan, window.PLAN_FILE.stateOf(dr, plan.id), a.body);
    const titles = { draft: 'Draft issues', file: file?.label, 'update-issue': 'Update GitHub Issue',
      start: 'Start plan', resume: 'Planner', step: a.title || (a.choices ? 'Send choices' : 'More options') };
    const dialog = h('dialog', 'modal-card plan-confirm'), head = h('div', 'plan-start-foot');
    dialog.setAttribute('aria-labelledby', 'plan-confirm-title');
    dialog.addEventListener('cancel', (event) => {
      event.preventDefault();
      api.disarm();
    });
    dialog.addEventListener('click', (event) => {
      if (event.target !== dialog) return;
      const { left, right, top, bottom } = dialog.getBoundingClientRect();
      if (event.clientX < left || event.clientX > right || event.clientY < top || event.clientY > bottom) api.disarm();
    });
    const title = h('h2', null, titles[a.act]);
    title.id = 'plan-confirm-title';
    head.append(title, api.button(h, 'Close', 'btn btn-quiet', 'plan-close', false, api.disarm));
    const fill = (tag, cls, text) => ctx.text.fill(h(tag, cls), text, '', new Set(), 'why');
    const detail = h('div', 'plan-bar');
    detail.append(h('strong', null, `Confirm (${a.words}):`), fill('span', 'plan-bar-what', a.label));
    if (a.body.message) detail.append(fill('div', 'why-block', a.body.message));
    if (a.act === 'resume') detail.append(h('span', null, 'Run the unanswered turn again. This costs money.'));
    if (file) detail.append(fill('div', 'why-block', `Project ${repo} · ${file.count}. All stay held. This writes to GitHub.`));
    else if (a.act !== 'update-issue') {
      if (plan && !a.choices && api.seatWords(plan)) detail.append(h('span', null, api.seatWords(plan)));
      const cost = plan ? `${spendOf(ctx, plan, ' spent of ')}. Late costs can exceed the cap.` : 'Budget cap is the host’s default.';
      detail.append(h('span', null, `Final cost unknown. ${cost}`));
    }
    const actions = h('div', 'plan-bar-row');
    actions.append(api.button(h, 'Cancel', 'btn', 'plan-cancel', false, api.disarm),
      api.button(h, file || a.act === 'update-issue' ? 'Confirm action' : 'Confirm and run', 'btn btn-primary', 'plan-confirm', false, api.confirm));
    dialog.append(head, fill('small', null, plan ? `${repo} · ${titleOf(plan)}` : repo), detail, actions);
    return dialog;
  }
  function tick(el, ctx) {
    const output = el.querySelector('#plan-output-age');
    for (const time of el.querySelectorAll('#plan-elapsed, #plan-review-elapsed')) {
      time.textContent = CT().planRunTime(ctx.now(), Date.parse(time.dateTime));
    }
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
        button(h, 'New plan', 'btn', 'plan-at-cap', dr.busy, () => api.screen('list')));
    } else if (CT().planResumable(plan)) box.append(retry());
    if (dr.note) {
      const row = h('div', 'plan-bar-row');
      row.append(ctx.chip(dr.note.word, dr.note.tone), ctx.text.fill(h('span', 'plan-bar-what'), dr.note.text, '', new Set(), 'why'));
      box.append(row);
    }
    if (api.inFlight(plan)) window.PLAN_LIST.lockRun(box);
    box.hidden = !box.childElementCount;
    return box;
  }
  function banners(h, ctx, plan, dr, r, api) {
    return CT().planStops(plan).map((s) => {
      const row = h('div', 'run-banner plan-bar-run'), spinner = h('span', 'plan-spinner');
      spinner.setAttribute('aria-hidden', 'true');
      const live = plan.live, match = live && live.run === (live.kind === 'review' ? s.body.round : s.body.run);
      const text = match ? progress(h, ctx, live) : h('span', 'plan-bar-what', `Plan ${plan.id}, ${s.what}, is running.`);
      if (match && !dr.open) text.prepend(ctx.text.fill(h('strong'), titleOf(plan), '', new Set(), 'title'), ' · ');
      if (s.body.run) text.append(' ', [plan.cli, plan.model].filter(Boolean).join(' / '), plan.effort ? ` (${plan.effort})` : '');
      row.append(spinner, text);
      const off = Boolean(dr.busy || r.failed || r.readOnly);
      if (dr.open === plan.id && CT().planRetryOnly(plan, s.body.run, dr.note?.refusedRetry)) {
        row.append(api.button(h, 'Retry last turn', 'btn', 'plan-rerun-' + plan.id, off,
          () => api.armOn('resume', plan, 'Run the last turn of plan ' + plan.id + ' again')));
      } else row.append(api.button(h, 'Stop', 'btn btn-sm', s.id, off, () => api.stop(plan, s)));
      row.lastChild.setAttribute('aria-description', s.what + ' of ' + plan.id);
      return row;
    });
  }
  window.PLAN_ACTIONS = { banners, bar, tick, el, nameOf, titleOf, spendOf, reviewText };
})();
