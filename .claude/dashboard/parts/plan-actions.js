// SPDX-License-Identifier: Apache-2.0
// Saved plan tools, confirmation dialog and live run status.
(() => {
  'use strict';
  const CT = () => window.CT_SHELL;
  // The settled spend of plan plus live in-flight planner spend, or null when settled spend is not priced.
  // Review live.usd already includes blind-reviewer spend from spend.jsonl, so only an in-flight planner turn adds live.usd.
  function spendAmount(plan) {
    if (!Number.isFinite(plan?.spent)) return null;
    const live = plan.live;
    if (plan.state === 'running' && live && typeof live === 'object' && live.kind !== 'review'
      && Number.isInteger(plan.run) && live.run === plan.run
      && Number.isFinite(live.usd) && live.usd > 0) return plan.spent + live.usd;
    return plan.spent;
  }
  // The plan spend of the plan in view (the mockup's M1562), from its plan list record's spent (with live in-flight
  // spend) and planusd (its cap): "$1.25 / $5.00"; "not priced" when spent is not a number, "no plan open" with none.
  function spendOf(ctx, plan, sep = ' / ') {
    if (!plan) return 'no plan open';
    const amount = spendAmount(plan);
    if (amount === null) return 'not priced';
    return ctx.money(amount) + (sep ? sep + ctx.money(plan.planusd) : '');
  }
  // Plain-English tooltip for the Plan spend cap, matching CT().planAtCap(plan).
  function spendTip(ctx, plan) {
    if (!plan) return '';
    const hasCap = Number.isFinite(plan.planusd) && plan.planusd > 0;
    if (CT().planAtCap(plan)) return `Plan budget cap (${ctx.money(plan.planusd)}) reached. New paid runs stop until you start a new plan.`;
    if (!hasCap) return 'Total spend on this plan. No budget cap is set.';
    const cap = ctx.money(plan.planusd);
    if (!Number.isFinite(plan.spent)) return `Plan spend is not priced yet. New paid runs stop when spend reaches the ${cap} cap.`;
    return `Plan budget cap (${cap}). New paid runs stop when spend reaches the cap. Late costs from a running turn can exceed it.`;
  }
  const BRIEF_PREVIEW_MAX = 140;
  function briefPreview(text, max = BRIEF_PREVIEW_MAX, textApi = window.DASH_APP?.text) {
    if (typeof text !== 'string') return '';
    const clean = text.replace(/\s+/g, ' ').trim();
    if (!clean) return '';
    const chars = Array.from(clean);
    if (chars.length <= max) return clean;
    const limit = Math.max(1, max - 1);
    const cutIdx = chars.slice(0, limit).join('').length;
    if (clean.includes('`')) {
      for (const m of clean.matchAll(textApi.CODE)) {
        if (m.index >= cutIdx) break;
        if (m.index + m[0].length > cutIdx) return `${clean.slice(0, m.index).trimEnd()}…`;
      }
    }
    return `${clean.slice(0, cutIdx).trimEnd()}…`;
  }
  function el(h, ctx, plan, api, dr, seat) {
    const sec = h('section', 'plan-tools'), row = h('div', 'plan-head');
    sec.append(row);
    if (!plan) {
      if (dr?.wait) {
        const spinner = h('span', 'plan-spinner');
        spinner.setAttribute('aria-hidden', 'true');
        sec.classList.add('plan-starting');
        sec.setAttribute('role', 'status');
        row.append(spinner, h('strong', 'plan-title', 'Starting plan…'));
        const preview = briefPreview(dr.waitBrief, BRIEF_PREVIEW_MAX, ctx.text);
        if (preview) sec.append(ctx.text.fill(h('p', 'board-from plan-start-brief'), preview, '', new Set(), 'reason'));
        return sec;
      }
      row.append(h('strong', 'plan-title', 'No plan open yet'));
      return sec;
    }
    row.append(ctx.text.fill(h('strong', 'plan-title'), titleOf(plan), '', new Set(), 'title'), h('span', 'chip chip-quiet plan-id-chip', plan.id));
    if (plan.issueNum) row.append(h('span', 'issue-pill', `Refining #${plan.issueNum}`));
    const recorded = api.seatWords(plan);
    if (recorded && !CT().planSameSeat(plan, seat)) {
      const seatChip = ctx.chip(recorded, 'info');
      seatChip.title = 'Planner seat used by this plan';
      row.append(seatChip);
    }
    window.PLAN_LIST.actions(row, api, plan);
    const spend = ctx.text.measure('Plan spend', spendOf(ctx, plan));
    const tip = spendTip(ctx, plan);
    if (tip) spend.title = tip;
    sec.append(spend);
    return sec;
  }
  const nameOf = (plan) => [plan.name, plan.title].find((v) => typeof v === 'string' && v.trim());
  const titleOf = (plan) => nameOf(plan) || `Plan ${plan.id}`;
  function unsentText(unsent) {
    if (!unsent?.length) return '';
    const ids = unsent.map((u) => u.id).join(', '), one = unsent.length === 1;
    return `This draft does not include your unsent ${one ? 'note' : 'notes'} on ${ids}. Cancel and click Apply or Send choices in Decisions first to send ${one ? 'it' : 'them'}.`;
  }
  function confirmDetail(h, ctx, repo, plan, a, file, api) {
    const fill = (tag, cls, text) => ctx.text.fill(h(tag, cls), text, '', new Set(), 'why');
    const detail = h('div', 'plan-bar');
    detail.append(h('strong', null, `Confirm (${a.words}):`), fill('span', 'plan-bar-what', a.label));
    if (a.body.message) detail.append(fill('div', 'why-block', a.body.message));
    const unsent = unsentText(a.unsent);
    if (unsent) detail.append(fill('div', 'why-block', unsent));
    if (a.act === 'resume') detail.append(h('span', null, 'Run the unanswered turn again. This costs money.'));
    if (file) detail.append(fill('div', 'why-block', `Project ${repo} · ${file.count}. All stay held. This writes to GitHub.`));
    else if (a.act !== 'update-issue') {
      const seat = a.reseat || plan;
      if (plan && !a.choices && api.seatWords(seat)) detail.append(h('span', null, api.seatWords(seat)));
      const cost = plan ? `${spendOf(ctx, plan, ' spent of ')}. Late costs can exceed the cap.` : 'Budget cap is the host’s default.';
      detail.append(h('span', null, `Final cost unknown. ${cost}`));
    }
    return detail;
  }
  function confirmation(h, ctx, repo, plan, dr, api) {
    const a = dr.armed;
    const file = a.act === 'file' && window.PLAN_FILE.gate(plan, window.PLAN_FILE.stateOf(dr, plan.id), a.body);
    const titles = { draft: a.title || 'Draft issues', file: file?.label, 'update-issue': 'Update GitHub Issue',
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
    const detail = confirmDetail(h, ctx, repo, plan, a, file, api);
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
  function progress(h, ctx, live, plan) {
    const line = h('span', 'plan-bar-what', CT().planRunLabel(live, plan));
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
  function barTone(dr) {
    if (!dr?.note) return null;
    const t = dr.note.tone;
    return t === 'ok' || t === 'bad' || t === 'warn' ? t : 'warn';
  }
  const barDismissible = (dr) => Boolean(dr?.note && !dr.busy);
  function barOffScreen(rect, viewportHeight) {
    if (!rect || !Number.isFinite(rect.top) || !Number.isFinite(rect.bottom)) return false;
    if (!Number.isFinite(viewportHeight) || viewportHeight <= 0) return false;
    return rect.top < 0 || rect.bottom > viewportHeight;
  }
  function barReason(h, ctx, plan) {
    if (plan?.run && plan.draftRun === plan.run && CT().planResumable(plan)) {
      return ctx.text.fill(h('strong', 'why-block'), `Draft · ${plan.reason || plan.state}`, '', new Set(), 'why');
    }
    if (plan?.reason && (plan.state === 'refused' || showMockupReason(plan))) {
      return ctx.text.fill(h('strong', 'why-block'), plan.reason, '', new Set(), 'why');
    }
    return null;
  }
  function noteRow(h, ctx, dr, api) {
    const row = h('div', 'plan-bar-row');
    row.setAttribute('role', dr.note.tone === 'bad' ? 'alert' : 'status');
    row.append(ctx.chip(dr.note.word, dr.note.tone), ctx.text.fill(h('span', 'plan-bar-what'), dr.note.text, '', new Set(), 'why'));
    if (barDismissible(dr) && typeof api.dismissNote === 'function') {
      const close = api.button(h, 'Close', 'btn btn-xs btn-quiet', 'plan-note-close', false, api.dismissNote);
      close.setAttribute('aria-label', 'Close notice');
      row.append(close);
    }
    return row;
  }
  function bar(h, ctx, dr, plan, repo, api) {
    const box = h('div', 'plan-bar');
    box.id = 'plan-bar';
    const tone = barTone(dr);
    if (tone) box.dataset.tone = tone;
    const { button, armOn } = api;
    const reason = barReason(h, ctx, plan);
    if (reason) box.append(reason);
    if (dr.armed && !dr.busy) box.append(confirmation(h, ctx, repo, plan, dr, api));
    const preflightRunning = Boolean(plan && dr.file?.[plan.id]?.running);
    if (dr.busy && !(dr.wait && !plan) && !preflightRunning) box.append(ctx.chip('Working…', 'info'));
    if (plan && CT().planAtCap(plan)) {
      box.append(h('strong', null, 'Run refused'), h('span', null, 'This plan reached its cap. Start a new plan with a new budget.'),
        button(h, 'New plan', 'btn', 'plan-at-cap', dr.busy, () => api.screen('list')));
    } else if (CT().planResumable(plan)) {
      box.append(button(h, 'Retry last turn', 'btn', `plan-rerun-${plan.id}`, dr.busy,
        () => armOn('resume', plan, `Run the last turn of plan ${plan.id} again`)));
    }
    if (dr.note) box.append(noteRow(h, ctx, dr, api));
    if (api.inFlight(plan)) window.PLAN_LIST.lockRun(box);
    box.hidden = !box.childElementCount;
    return box;
  }
  function banners(h, ctx, plan, dr, r, api) {
    return CT().planStops(plan).map((s) => {
      const row = h('div', 'run-banner plan-bar-run'), spinner = h('span', 'plan-spinner');
      spinner.setAttribute('aria-hidden', 'true');
      const live = plan.live, match = live && live.run === (live.kind === 'review' ? s.body.round : s.body.run);
      const text = match ? progress(h, ctx, live, plan) : h('span', 'plan-bar-what', `Plan ${plan.id}, ${s.what}, is running.`);
      if (match && !dr.open) text.prepend(ctx.text.fill(h('strong'), titleOf(plan), '', new Set(), 'title'), ' · ');
      const seat = [[plan.cli, plan.model].filter(Boolean).join(' / '), plan.effort ? `(${plan.effort})` : ''].filter(Boolean).join(' ');
      if (s.body.run && seat && !CT().planSameSeat(plan, api.seat)) text.append(' · ', seat);
      row.append(spinner, text);
      const off = Boolean(dr.busy || r.failed || r.readOnly);
      const refused = dr.refusedRetry?.[plan.id];
      if (dr.open === plan.id && CT().planRetryOnly(plan, s.body.run, refused ? { id: plan.id, run: refused } : null)) {
        row.append(api.button(h, 'Retry last turn', 'btn', 'plan-rerun-' + plan.id, off,
          () => api.armOn('resume', plan, 'Run the last turn of plan ' + plan.id + ' again')));
      } else row.append(api.button(h, 'Stop', 'btn btn-sm', s.id, off, () => api.stop(plan, s)));
      row.lastChild.setAttribute('aria-description', s.what + ' of ' + plan.id);
      return row;
    });
  }
  window.PLAN_ACTIONS = { banners, bar, barTone, barDismissible, barOffScreen, tick, el, nameOf, titleOf, spendAmount, spendOf, spendTip, briefPreview };
})();
