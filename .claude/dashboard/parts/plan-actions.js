// SPDX-License-Identifier: Apache-2.0
// Saved plan tools, confirmation dialog and live run status.
(() => {
  'use strict';
  const CT = () => window.CT_SHELL, DT = () => window.DASH_TRACKER;
  // The settled spend of plan plus live in-flight planner spend (CT_SHELL.planSpendAmount, shared with Saved Plan cards).
  const spendAmount = (plan) => CT().planSpendAmount(plan);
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
    if (CT().planAtCap(plan)) return `Plan budget cap (${ctx.money(plan.planusd)}) reached. Raise the cost limit to continue, or start a new plan.`;
    if (!hasCap) return 'Total spend on this plan. No budget cap is set.';
    const cap = ctx.money(plan.planusd);
    if (!Number.isFinite(plan.spent)) return `Plan spend is not priced yet. New paid runs stop when spend reaches the ${cap} cap.`;
    return `Plan budget cap (${cap}). New paid runs stop when spend reaches the cap. You can raise the limit to continue. Late costs from a running turn can exceed it.`;
  }
  const BUDGET_USD_RE = /^(0|[1-9][0-9]{0,5})(\.[0-9]{1,6})?$/;
  const BUDGET_ADDS = [5, 10, 25];
  const roundUsd = (n) => Math.round(n * 1e6) / 1e6;
  const budgetBusy = (plan) => Boolean(plan && (CT().planBusy([plan]) || (plan.filing && plan.filing.state !== 'done')));
  function budgetDefault(plan, isContinue) {
    const spent = spendAmount(plan);
    const base = Number.isFinite(spent) ? spent : 0;
    if (isContinue) return String(Math.ceil(base) + 5);
    if (Number.isFinite(plan?.planusd) && plan.planusd > 0) return String(roundUsd(plan.planusd));
    return String(Math.ceil(base) + 5);
  }
  function parseBudgetUsd(raw, spent, requireAboveSpent, money = (n) => `$${n.toFixed(2)}`) {
    const text = String(raw ?? '').trim();
    if (!BUDGET_USD_RE.test(text)) {
      return { error: 'Enter a dollar amount between $0.01 and $999,999.99 (up to 6 decimal places).' };
    }
    const usd = Number(text);
    if (!Number.isFinite(usd) || usd < 0.01 || usd > 999999.999999) {
      return { error: 'Enter a dollar amount between $0.01 and $999,999.99 (up to 6 decimal places).' };
    }
    if (requireAboveSpent && Number.isFinite(spent) && usd <= spent) {
      return { error: `Enter a limit above the current spend (${money(spent)}).` };
    }
    return { usd };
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
  // True when hostRepos is a loaded host list that no longer contains repo.
  const hostMissing = (repo, hostRepos) => Boolean(repo && Array.isArray(hostRepos) && !hostRepos.includes(repo));
  // Other projects available on this Board for moving a plan.
  const otherProjects = (repo, hostRepos) => (Array.isArray(hostRepos) ? hostRepos.filter((r) => typeof r === 'string' && r && r !== repo) : []);
  // Whether Move to… is enabled for plan, with a plain-English reason when disabled.
  function moveState(plan, repo, hostRepos, opts = {}) {
    const targets = otherProjects(repo, hostRepos);
    const missing = hostMissing(repo, hostRepos);
    const filed = Boolean(plan && (CT().planSaved(plan).filed || (plan.filing && (plan.filing.state === 'done'
      || (Array.isArray(plan.filing.issues) && plan.filing.issues.some((x) => x?.state === 'filed'))))));
    const unfinished = Boolean(plan?.filing && plan.filing.state !== 'done');
    const running = Boolean(opts.inFlight || plan?.live || CT().planBusy([plan]));
    if (missing) return { disabled: true, title: 'This project is no longer on this Board.', targets };
    if (running) return { disabled: true, title: 'This plan is running.', targets };
    if (filed) return { disabled: true, title: 'Cannot move a plan that has filed issues.', targets };
    if (unfinished) return { disabled: true, title: 'Finish or stop the filing before moving this plan.', targets };
    if (opts.locked) return { disabled: true, title: 'Cannot move this plan right now.', targets };
    if (!targets.length) return { disabled: true, title: 'No other projects on this Board.', targets };
    return { disabled: false, title: 'Move this plan to another project', targets };
  }
  // The plan header's project chip: its folder's project name, marked when absent from the host file's repo list.
  function projectChip(repo, hostRepos) {
    const name = typeof repo === 'string' ? repo.trim() : '';
    if (!name) return null;
    const missing = hostMissing(name, hostRepos);
    return { text: missing ? `${name} (not on this Board)` : name, missing };
  }
  // Pick the project, rules and host list for Plan; keep an open plan visible read-only if its project leaves the host file.
  function resolveView(prev, data, global, choice, opts = {}) {
    const steering = Boolean(opts.steering);
    const hostRepos = Array.isArray(data?.repos) ? data.repos : null;
    const keep = !choice && Boolean(prev && opts.sameEl && prev.repo && prev.d && opts.hasOpenPlan && hostMissing(prev.repo, hostRepos));
    const local = steering ? null : (choice || (prev?.global === global && prev.repo));
    const picked = global ? CT().planProject(data, global, local) : { repos: [], repo: '', d: null };
    const repo = keep ? prev.repo : picked.repo;
    const d = keep ? prev.d : picked.d;
    const repos = picked.repos;
    const localPicker = CT().planShowLocalPicker(repos, steering);
    return { repo, d, repos, hostRepos, localPicker, missingHost: hostMissing(repo, hostRepos), keep };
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
        row.append(spinner, h('strong', 'plan-title', dr.waitSaved ? 'Opening plan…' : 'Starting plan…'));
        const preview = briefPreview(dr.waitBrief, BRIEF_PREVIEW_MAX, ctx.text);
        if (preview) sec.append(ctx.text.fill(h('p', 'board-from plan-start-brief'), preview, '', new Set(), 'reason'));
        return sec;
      }
      row.append(h('strong', 'plan-title', 'No plan open yet'));
      return sec;
    }
    row.append(h('span', 'subbar-crumb-label', plan.archivedAt ? 'Archived:' : 'Open:'));
    const title = h('h2', 'plan-title');
    title.id = 'plan-subbar-target';
    row.append(ctx.text.fill(title, titleOf(plan), '', new Set(), 'title'));
    const proj = projectChip(api?.repo, api?.hostRepos);
    if (proj) {
      const chip = h('span', `chip ${proj.missing ? 'chip-warn' : 'chip-quiet'} plan-project-chip`, proj.text);
      chip.title = proj.missing ? 'This project is no longer in the host file.' : 'Project this plan belongs to';
      row.append(chip);
    }
    row.append(h('span', 'chip chip-quiet plan-id-chip', plan.id));
    if (window.PLAN_SPEC.seeded(plan)) row.append(h('span', 'board-from', `rev ${plan.planRev}`), ctx.chip('Spec imported', 'info'));
    if (plan.issueNum) row.append(h('span', 'issue-pill', `Refining ${DT().issueKeyOf(plan.issueKey, plan.issueNum)}`));
    const recorded = api.seatWords(plan);
    if (recorded && !CT().planSameSeat(plan, seat)) {
      const seatChip = ctx.chip(recorded, 'info');
      seatChip.title = 'Planner seat used by this plan';
      row.append(seatChip);
    }
    window.PLAN_LIST.actions(row, api, plan, h, ctx, dr);
    const spend = ctx.text.measure('Plan spend', spendOf(ctx, plan));
    const tip = spendTip(ctx, plan);
    if (tip) spend.title = tip;
    const busyRun = Boolean(api.inFlight(plan) || budgetBusy(plan));
    const editOff = Boolean(api.locked || busyRun);
    const editBtn = api.button(h, 'Edit limit', 'btn btn-xs btn-quiet plan-budget-edit', 'plan-budget-edit', editOff,
      () => api.openBudget(plan, 'edit', 'plan-budget-edit'));
    editBtn.title = editOff ? (busyRun ? 'This plan is running.' : 'Cannot edit the cost limit right now.')
      : 'Edit this plan’s cost limit';
    sec.append(spend, editBtn);
    return sec;
  }
  const nameOf = (plan) => [plan.name, plan.title].find((v) => typeof v === 'string' && v.trim());
  const titleOf = (plan) => nameOf(plan) || `Plan ${plan.id}`;
  function unsentText(unsent) {
    if (!unsent?.length) return '';
    const ids = unsent.map((u) => u.id).join(', '), one = unsent.length === 1;
    return `This draft does not include your unsent ${one ? 'note' : 'notes'} on ${ids}. Cancel and use Customize then Send note or Send choices in Decisions first to send ${one ? 'it' : 'them'}.`;
  }
  function confirmDetail(h, ctx, repo, plan, a, file, api) {
    const fill = (tag, cls, text) => ctx.text.fill(h(tag, cls), text, '', new Set(), 'why');
    const detail = h('div', 'plan-bar');
    detail.append(h('strong', null, `Confirm (${a.words}):`), fill('span', 'plan-bar-what', a.label));
    if (a.body.message) detail.append(fill('div', 'why-block', a.body.message));
    const unsent = unsentText(a.unsent);
    if (unsent) detail.append(fill('div', 'why-block', unsent));
    if (a.act === 'resume') detail.append(h('span', null, 'Run the unanswered turn again. This costs money.'));
    if (file) {
      const after = a.body?.queue === true
        ? (plan?.batch?.length > 1
          ? 'The parent stays held; eligible children are released after filing.'
          : 'Released after filing when live benefit is stated.')
        : 'All stay held.';
      detail.append(fill('div', 'why-block', `Project ${repo} · ${file.count}. ${after} This writes to ${window.PLAN_FILE.trackerOf(repo, plan?.filing).name}.`));
    }
    else if (a.act !== 'update-issue') {
      const seat = a.reseat || plan;
      if (plan && !a.choices && api.seatWords(seat)) detail.append(h('span', null, api.seatWords(seat)));
      const cost = plan ? `${spendOf(ctx, plan, ' spent of ')}. Late costs can exceed the cap.` : 'Budget cap is the host’s default.';
      detail.append(h('span', null, `Final cost unknown. ${cost}`));
    }
    return detail;
  }
  // Escape and a click outside the dialog's box call close(), which draws the page without it.
  function bindDismiss(dialog, close) {
    dialog.addEventListener('cancel', (event) => {
      event.preventDefault();
      close();
    });
    dialog.addEventListener('click', (event) => {
      if (event.target !== dialog) return;
      const { left, right, top, bottom } = dialog.getBoundingClientRect();
      if (event.clientX < left || event.clientX > right || event.clientY < top || event.clientY > bottom) close();
    });
  }
  function confirmation(h, ctx, repo, plan, dr, api) {
    const a = dr.armed;
    const file = a.act === 'file' && window.PLAN_FILE.gate(plan, window.PLAN_FILE.stateOf(dr, plan.id), a.body);
    const titles = { draft: a.title || 'Draft issues', file: a.body?.queue === true && !plan?.filing ? file?.queueLabel : file?.label,
      'update-issue': a.act === 'update-issue' && `Update ${DT().planIssue(plan, repo).w.issue}`,
      start: 'Start plan', resume: 'Planner', step: a.title || (a.choices ? 'Send choices' : 'More options') };
    const dialog = h('dialog', 'modal-card plan-confirm'), head = h('div', 'plan-start-foot');
    dialog.setAttribute('aria-labelledby', 'plan-confirm-title');
    bindDismiss(dialog, api.disarm);
    const title = h('h2', null, titles[a.act]);
    title.id = 'plan-confirm-title';
    head.append(title, api.button(h, 'Close', 'btn btn-quiet', 'plan-close', false, api.disarm));
    const fill = (tag, cls, text) => ctx.text.fill(h(tag, cls), text, '', new Set(), 'why');
    const detail = confirmDetail(h, ctx, repo, plan, a, file, api);
    const actions = h('div', 'plan-bar-row');
    actions.append(api.button(h, 'Cancel', 'btn', 'plan-cancel', false, api.disarm),
      api.button(h, file || a.act === 'update-issue' ? 'Confirm action' : 'Confirm and run', 'btn btn-primary', 'plan-confirm', false, api.confirm));
    dialog.append(head, fill('small', null, plan ? `${repo} · ${titleOf(plan)}` : a.repo || repo), detail, actions);
    return dialog;
  }
  const issueNumber = (url) => /^https:\/\/[\w.-]+(?::\d+)?\/[\w.-]+\/[\w.-]+\/issues\/([1-9]\d*)$/.exec(url)?.[1];
  // The link of a filed issue of filing. The Board opens the issue itself, by the project's name repo, for a Local Markdown
  // filing alone: a project that moved to Local Markdown since has another issue of the same number.
  function appendIssueLink(h, row, j, ctx, filing, repo) {
    if (j?.state === 'filed' && j.ready && j.key) row.append(ctx.issueLink({ issue: j.number, issueKey: j.key, issueUrl: j.url, repo: filing.tracker === 'local' ? repo : undefined }));
    else if (j?.state === 'filed' && j.ready && issueNumber(j.url) === String(j.number)) {
      const link = h('a', 'btn btn-quiet', `View #${j.number}`);
      link.href = j.url;
      link.target = '_blank';
      link.rel = 'noopener noreferrer';
      row.append(link);
    }
  }
  function filingStatus(h, ctx, row, st, ps, filing, repo) {
    row.append(ctx.chip(ps.pill, ps.tone));
    if (ps.state === 'filing') {
      // The journal has no start time. Count from dispatch or the first live read.
      st.filingStarted ??= ctx.now();
      const time = h('time', null, CT().planRunTime(ctx.now(), st.filingStarted));
      time.id = 'plan-file-elapsed';
      time.dateTime = new Date(st.filingStarted).toISOString();
      row.append(' · ', time);
    } else delete st.filingStarted;
    if (ps.state !== 'filed') return false;
    for (const j of filing.issues) appendIssueLink(h, row, j, ctx, filing, repo);
    const queue = h('a', 'btn', 'Open Queue →');
    queue.href = CT().addressOf(window.location.href, 'queue', 'board');
    row.append(queue);
    return true;
  }
  function tick(el, ctx) {
    const output = el.querySelector('#plan-output-age');
    for (const time of el.querySelectorAll('#plan-elapsed, #plan-review-elapsed, #plan-file-elapsed')) {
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
    return CT().planRunResumable(plan, plan.mockupRun) && plan.cli !== 'codex';
  }
  function barTone(dr) {
    if (!dr?.note) return dr?.busy ? 'info' : null;
    const t = dr.note.tone;
    return t === 'ok' || t === 'bad' || t === 'info' ? t : 'warn';
  }
  const barDismissible = (dr) => Boolean(dr?.note && !dr.busy);
  function barOffScreen(rect, viewportHeight) {
    if (!rect || !Number.isFinite(rect.top) || !Number.isFinite(rect.bottom)) return false;
    if (!Number.isFinite(viewportHeight) || viewportHeight <= 0) return false;
    return rect.top < 0 || rect.bottom > viewportHeight;
  }
  function barReason(h, ctx, plan) {
    if (plan?.recoverable || plan?.recoveryError || plan?.draftAnswered) return null;
    if (CT().planRunResumable(plan, plan?.draftRun)) {
      return ctx.text.fill(h('strong', 'why-block'), `Draft · ${plan.reason || plan.state}`, '', new Set(), 'why');
    }
    if (plan?.reason && (plan.state === 'refused' || showMockupReason(plan))) {
      return ctx.text.fill(h('strong', 'why-block'), plan.reason, '', new Set(), 'why');
    }
    return null;
  }
  function dropArm(dr, text, visible = dr) {
    if (!dr.armed) return;
    text ||= `The Board did not send “${dr.armed.label}”.`;
    // Keep the bar's answer, which may show nowhere else on the page.
    const note = visible.note;
    visible.note = note ? { ...note, text: `${text} ${note.text}` } : { word: 'Not sent', tone: 'warn', text };
    dr.armed = null;
  }
  function noteRow(h, ctx, dr, api) {
    const row = h('div', 'plan-bar-row');
    row.setAttribute('role', dr.note.tone === 'bad' ? 'alert' : 'status');
    row.append(ctx.chip(dr.note.word, dr.note.tone), ctx.text.fill(h('span', 'plan-bar-what'), dr.note.text, '', new Set(), 'why'));
    if (barDismissible(dr)) {
      const close = api.button(h, 'Close', 'btn btn-xs btn-quiet', 'plan-note-close', false, api.dismissNote);
      close.setAttribute('aria-label', 'Close notice');
      row.append(close);
    }
    return row;
  }
  function resumeArm(plan, dr, role, label, body = {}, more = {}) {
    const nextBody = { ...body, rev: plan.planRev };
    const nextMore = { ...more, retryRun: CT().planDeadRun(plan) };
    const reseat = nextMore.reseat ?? dr.reseat[plan.id];
    if (reseat && !nextBody.seat) {
      const got = CT().planSeatSent(reseat, role, 'Planner', 'retry');
      if (got.error) return { error: got.error };
      nextBody.seat = got.seat;
      nextMore.reseat = reseat;
    }
    return { act: 'resume', label, body: nextBody, more: nextMore };
  }
  function draftArm(p, dr, role, message) {
    const reseat = dr.reseat[p.id];
    const got = CT().planDraftBody(p, reseat, role, message);
    if (got.error) return { error: got.error };
    const D = window.PLAN_DEC;
    const unsent = D.unsentCustom(D.stateOf(dr, p.id), D.decisionsOf(p).list);
    const newest = window.PLAN_FILE.versionsOf(p).list.at(-1);
    const inputs = `${p.spec ? 'the attached spec, ' : ''}saved picks, ${newest ? 'newest mockup ' + newest.name : 'no mockup'} and chat`;
    const warning = p.batch != null ? ' This replaces the existing draft.' : '';
    const resumeDraft = CT().planRunResumable(p, p.draftRun) && showRetry(p) && !got.body.message;
    const revise = Boolean(got.body.message && p.batch != null);  // the first draft of a seeded plan can have notes too
    const label = resumeDraft
      ? `Resume the unanswered draft of plan ${p.id}.${warning} No estimate. No review will start.`
      : revise
        ? `Revise the draft of plan ${p.id}.${warning} No estimate. No review will start.`
        : `Draft the issues of plan ${p.id} from ${inputs}.${warning} No estimate. No review will start.`;
    return {
      act: resumeDraft ? 'resume' : 'draft',
      label,
      body: got.body,
      more: {
        title: revise ? 'Revise plan' : undefined,
        reseat, unsent, hadReview: D.staleKind(p) === 'review',
      },
    };
  }
  function showRetry(plan) {
    return CT().planResumable(plan) && !plan.draftAnswered && !plan.recoverable && !(plan.recoveryError && plan.batch);
  }
  function retryButton(h, ctx, plan, off, api, dr, repo) {
    const reseat = dr.reseat[plan.id];
    const retry = api.button(h, 'Retry last turn', 'btn', `plan-rerun-${plan.id}`, off,
      () => api.armOn('resume', plan, `Run the last turn of plan ${plan.id} again`, {}, reseat ? { reseat } : {}));
    retry.dataset.focus = `plan:${repo}:${plan.id}:resume`;
    retry.append(' ', window.PLAN_START.costHintEl(h, ctx, plan, reseat || plan));
    return retry;
  }
  function noteShowsReason(dr, plan) {
    return Boolean(plan?.reason && typeof dr?.note?.text === 'string' && dr.note.text.includes(plan.reason));
  }
  function atCapBar(h, ctx, dr, plan, api) {
    const busyRun = Boolean(api.inFlight(plan) || budgetBusy(plan));
    const contOff = Boolean(dr.busy || api.locked || busyRun);
    const spent = spendOf(ctx, plan, ' spent of ');
    const row = h('div', 'plan-bar-row');
    row.append(
      api.button(h, 'Raise limit & continue', 'btn btn-primary', 'plan-budget-continue', contOff,
        () => api.openBudget(plan, 'continue', 'plan-budget-continue')),
      api.button(h, 'New plan', 'btn', 'plan-at-cap', dr.busy, () => api.screen('list')));
    return [
      h('strong', null, 'Cost limit reached'),
      h('span', null, `${spent}. Raise the cost limit to continue this plan, or start a new plan.`),
      row,
    ];
  }
  const OPPOSITE_ACT = { archive: 'unarchive', unarchive: 'archive', delete: 'restore', restore: 'delete' };
  const PLAN_VERBS = {
    rename: ['Saving', 'Saved'],
    copy: ['Duplicating', 'Duplicated'],
    move: ['Moving', 'Moved'],
    delete: ['Moving to Trash', 'Moved to Trash'],
    restore: ['Restoring', 'Restored'],
    archive: ['Archiving', 'Archived'],
    unarchive: ['Unarchiving', 'Unarchived'],
    purge: ['Deleting', 'Deleted'],
    'empty-trash': ['Deleting', 'Deleted'],
    start: ['Starting', 'Started'],
    review: ['Starting review', 'Review started'],
    stop: ['Stopping', 'Stopped'],
    preflight: ['Checking', 'Preflight passed'],
    file: ['Filing', 'Filed'],
    pick: ['Picking', 'Picked'],
    'pick-clear': ['Clearing', 'Cleared'],
    'pick-recommended': ['Picking', 'Picked'],
    decide: ['Recording', 'Recorded'],
    'decide-accept': ['Accepting', 'Accepted'],
    'decide-decline': ['Dismissing', 'Dismissed'],
    'decide-open': ['Reopening', 'Reopened'],
    draft: ['Starting draft', 'Draft started'],
    resume: ['Retrying', 'Started'],
    step: ['Sending', 'Sent'],
    'update-issue': ['Updating', 'Updated'],
    recover: ['Recovering', 'Recovered'],
    resend: ['Asking', 'Asked'],
    repair: ['Starting fix', 'Fix started'],
    choice: ['Saving', 'Saved'],
    seed: ['Saving', 'Saved'],
    spec: ['Updating', 'Updated'],
    'spec-sync': ['Syncing', 'Synced'],
  };
  const stopKey = (repo, planId, body) => `plan:${repo}:${planId}:stop:${body?.round ? `r${body.round}` : `n${body?.run ?? ''}`}`;
  const fileFbKey = (repo, planId) => `plan:${repo}:${planId}:file`;
  const fileCtrls = new Map();
  const syncingFile = new Set();
  function startFb(repo, planId, act, btn, opts = {}) {
    const af = typeof window !== 'undefined' ? window.ACT_FEEDBACK : null;
    if (!af) return null;
    const key = opts.key || `plan:${repo}:${planId}:${act}`;
    const focus = opts.focus || key;
    const [defRun, defDone] = PLAN_VERBS[act] || ['Saving', 'Saved'];
    const el = btn && btn.isConnected ? btn : null;
    if (el && !opts.keepFocus) el.dataset.focus = focus;
    if (!el && !opts.allowNoBtn) return null;
    const ctrl = af.start({
      key,
      focus,
      btn: el,
      inline: Boolean(opts.inline),
      kind: opts.kind || 'button',
      repo,
      page: 'Plan',
      dest: (typeof document !== 'undefined' && document.documentElement?.dataset?.ctDest) || 'plan',
      sub: '',
      running: opts.running || defRun,
      done: opts.done || defDone,
      items: opts.items || [],
      itemNoun: opts.itemNoun,
      itemWords: opts.itemWords,
      realCountOnly: Boolean(opts.realCountOnly),
      hasRows: Boolean(opts.hasRows),
      readItem: opts.readItem || null,
      onRetry: null,
      onDraw: opts.onDraw || null,
    });
    if (ctrl && key === fileFbKey(repo, planId)) fileCtrls.set(key, ctrl);
    return ctrl;
  }
  function filingItemsOf(plan, repo) {
    const pf = typeof window !== 'undefined' ? window.PLAN_FILE : null;
    if (!pf || !plan) return { items: [], hasRows: false, readItem: null, list: [], filing: null, error: '' };
    const b = pf.batchOf(plan), f = pf.filingOf(plan, b.list.length);
    if (!b.list.length || b.refused || f.error) {
      return { items: [], hasRows: false, readItem: null, list: b.list, filing: f.filing, error: f.error };
    }
    const items = b.list.map((x) => String(x.at));
    const readItem = (k) => {
      const ps = typeof window !== 'undefined' ? window.PLAN_STATE : null;
      const list = repo && ps?.readOf ? ps.readOf(repo)?.list : null;
      const cur = Array.isArray(list) ? list.find((x) => x && x.id === plan.id) : null;
      const src = cur ? pf.filingOf(cur, b.list.length).filing : (Array.isArray(list) ? null : f.filing);
      const j = src?.issues?.[Number(k) - 1];
      return j?.state === 'filed' && j.number ? { state: 'filed', ref: DT().issueKeyOf(j.key, j.number), url: j.url || '' } : null;
    };
    return { items, hasRows: true, readItem, list: b.list, filing: f.filing, error: '' };
  }
  function fileOutcomes(filing) {
    const outcomes = {};
    if (!filing || !Array.isArray(filing.issues)) return outcomes;
    const w = window.PLAN_FILE.trackerOf('', filing);
    for (const j of filing.issues) {
      const k = String(j.at);
      if (j.state === 'filed') outcomes[k] = { state: 'filed', ref: j.number ? DT().issueKeyOf(j.key, j.number) : '', url: j.url || '' };
      else if (j.state === 'ambiguous') outcomes[k] = { state: 'not-filed', reason: `${w.name} did not return an issue ${w.ref}. Check ${w.name} before continuing.` };
      else if (j.state === 'unfiled') outcomes[k] = { state: 'not-filed', reason: filing.reason || 'Not created.' };
      else outcomes[k] = { state: 'not-sent' };
    }
    return outcomes;
  }
  function filingRefsOf(filing) {
    const refs = {};
    let filedCount = 0, currentKey = null;
    for (const j of filing?.issues || []) {
      if (j.state === 'filed') {
        filedCount += 1;
        if (j.number) refs[String(j.at)] = { ref: DT().issueKeyOf(j.key, j.number), url: j.url || '' };
      } else if (currentKey === null) currentKey = String(j.at);
    }
    return { refs, filedCount, currentKey };
  }
  function syncFilingFb(repo, plan, dr, onDraw) {
    const af = typeof window !== 'undefined' ? window.ACT_FEEDBACK : null;
    if (!af || !plan) return false;
    const key = fileFbKey(repo, plan.id);
    if (syncingFile.has(key)) return af.isRunning(key);
    syncingFile.add(key);
    try {
      const info = filingItemsOf(plan, repo), { filing, error, items, hasRows, readItem } = info;
      const live = Boolean(dr?.filingPending === plan.id || (filing?.state === 'filing' && !filing.ended));
      let ctrl = fileCtrls.get(key) || null;
      if (!af.isRunning(key)) {
        if (!live) { fileCtrls.delete(key); return false; }
        const btn = typeof document !== 'undefined' ? document.getElementById('plan-file') : null;
        ctrl = startFb(repo, plan.id, 'file', btn, {
          key, focus: key, allowNoBtn: true, items, hasRows,
          itemNoun: ['issue', 'issues'], realCountOnly: true, readItem, onDraw,
        });
      }
      if (!ctrl) return live;
      if (filing && !error) {
        const { refs, filedCount, currentKey } = filingRefsOf(filing);
        if (filing.state === 'done') {
          const n = items.length || filedCount;
          fileCtrls.delete(key);
          ctrl.ok({ count: n || undefined, refs, doneText: n ? `${n} ${n === 1 ? 'issue' : 'issues'} filed` : 'Filed', detail: 'All issues filed.' });
          return false;
        }
        if (filing.state === 'stopped' || filing.ended) {
          fileCtrls.delete(key);
          ctrl.fail({ reason: filing.reason || 'Filing stopped.', refs, outcomes: hasRows ? fileOutcomes(filing) : undefined });
          return false;
        }
        if (hasRows) ctrl.progress({ completed: filedCount, refs, currentKey });
      }
      return live;
    } finally {
      syncingFile.delete(key);
    }
  }
  function clearFileCtrl(repo, planId) { fileCtrls.delete(fileFbKey(repo, planId)); }
  function sendFbTarget(a, postRepo, btn) {
    if (btn && btn.isConnected) return { btn, focus: btn.dataset.focus };
    const doc = typeof document !== 'undefined' ? document : null;
    if (!doc) return { btn: null, focus: undefined };
    const idMap = {
      start: 'plan-start',
      review: 'btn-run-rev',
      file: a.body?.queue === true ? 'plan-file-queue' : 'plan-file',
      draft: 'plan-rv-draft',
      'update-issue': 'btn-update-issue',
      recover: 'plan-recover',
      resend: 'plan-resend',
    };
    const fromEl = a.from ? doc.getElementById(a.from) : null;
    const id = a.act === 'resume' ? `plan-rerun-${a.id}` : idMap[a.act];
    const el = fromEl || (id ? doc.getElementById(id) : null);
    return { btn: el, focus: el?.dataset?.focus || (a.act === 'start' ? `plan:${postRepo}:start` : undefined) };
  }
  function startSendFb(a, postRepo, plan, btn, onDraw) {
    const key = a.act === 'stop' ? stopKey(postRepo, a.id, a.body)
      : a.act === 'file' ? fileFbKey(postRepo, a.id)
      : `plan:${postRepo}:${a.id || 'new'}:${a.act}`;
    const target = sendFbTarget(a, postRepo, btn);
    const isQueue = a.act === 'file' && a.body?.queue === true && !plan?.filing;
    const focus = a.act === 'stop' ? key
      : a.act === 'file' ? (isQueue ? `${fileFbKey(postRepo, a.id)}-queue` : fileFbKey(postRepo, a.id))
      : (target.focus || key);
    const fOpts = a.act === 'file' ? filingItemsOf(plan, postRepo) : null;
    return startFb(postRepo, a.id || 'new', a.act, target.btn, {
      key,
      focus,
      keepFocus: Boolean(target.btn?.dataset?.focus),
      allowNoBtn: true,
      items: fOpts?.items || [],
      hasRows: Boolean(fOpts?.hasRows),
      itemNoun: fOpts ? ['issue', 'issues'] : undefined,
      realCountOnly: Boolean(fOpts),
      readItem: fOpts?.readItem || null,
      onDraw,
    });
  }
  function finishSendFb(fb, a, postRepo, latest, dr, note, ok, lost, onDraw) {
    if (!fb) return;
    if (a.act === 'file') {
      const { filing, error } = filingItemsOf(latest, postRepo);
      if (filing && !error && (ok || filing.state === 'done' || filing.state === 'stopped' || filing.ended)) {
        syncFilingFb(postRepo, latest, dr, onDraw);
        return;
      }
      clearFileCtrl(postRepo, a.id);
    }
    if (!ok) {
      if (lost) fb.lost({ msg: note?.text });
      else fb.fail({ reason: note?.text || 'The request failed.' });
      return;
    }
    fb.ok({ doneText: PLAN_VERBS[a.act]?.[1] || 'Done', detail: note?.text || 'Done.' });
  }
  function bar(h, ctx, dr, plan, repo, api) {
    const box = h('div', 'plan-bar');
    box.id = 'plan-bar';
    const tone = barTone(dr);
    if (tone) box.dataset.tone = tone;
    const reason = noteShowsReason(dr, plan) ? null : barReason(h, ctx, plan);
    if (reason) box.append(reason);
    if (dr.armed && !dr.busy) box.append(confirmation(h, ctx, repo, plan, dr, api));
    if (CT().planAtCap(plan)) {
      box.append(...atCapBar(h, ctx, dr, plan, api));
    } else if (showRetry(plan)) {
      box.append(retryButton(h, ctx, plan, dr.busy, api, dr, repo));
    }
    if (dr.note) box.append(noteRow(h, ctx, dr, api));
    if (api.inFlight(plan)) window.PLAN_LIST.lockRun(box);
    box.hidden = !box.childElementCount;
    return box;
  }
  const MAX_LIVE_EVENTS = 50;
  function keepEvents(dr, live, mine) {
    if (!dr || !live || !Array.isArray(mine) || !mine.length) return false;
    dr.liveEvents ||= {};
    const cur = dr.liveEvents[live.id];
    const bucket = cur && cur.run === live.run ? cur : { run: live.run, items: [] };
    let changed = false;
    for (const e of mine) {
      if (!e || typeof e !== 'object') continue;
      if (e.kind !== 'start' && e.kind !== 'saved' && e.kind !== 'note') continue;
      bucket.items.push(e);
      changed = true;
    }
    if (bucket.items.length > MAX_LIVE_EVENTS) bucket.items.splice(0, bucket.items.length - MAX_LIVE_EVENTS);
    dr.liveEvents[live.id] = bucket;
    return changed;
  }
  function started(dr, live, mine) {
    const start = mine.filter((e) => e.kind === 'start').pop();
    if (!dr.shared) dr.shared = {};
    const was = (dr.shared[live.id] || {}).on === true;
    if (start) dr.shared[live.id] = { run: live.run, on: start.sharedAccount === true };
    return was;
  }
  // Clear a live log handle (and any error note owned by it) without disturbing cursor, ran, or liveEvents.
  function dropLive(dr, live = dr?.live) {
    if (!dr || !live || dr.live !== live) return false;
    dr.live = null;
    live.ac.abort();
    if (live.timer != null) window.clearTimeout(live.timer);
    if (dr.note?.forLog === live) dr.note = null;
    return true;
  }
  const ACTIVITY_TONE = { start: 'info', saved: 'ok', note: 'warn', activity: 'quiet' };
  function activityEl(h, ctx, plan, live, dr) {
    const isReview = live.kind === 'review';
    const bucket = !isReview ? dr.liveEvents?.[plan.id] : null;
    const events = isReview
      ? (Array.isArray(plan.round?.seats) ? plan.round.seats : [])
        .filter((seat) => seat && typeof seat === 'object')
        .map((seat) => ({
          kind: 'start',
          time: live.startedAt || '',
          cli: seat.cli,
          model: seat.model,
          effort: seat.effort,
          lens: seat.lens,
          role: seat.role,
        }))
      : (bucket && bucket.run === live.run ? bucket.items : []);
    const items = CT().planActivityItems(live, events);
    const details = h('details', 'plan-activity');
    details.open = Boolean(dr.activityOpen?.[plan.id]);
    details.addEventListener('toggle', () => { (dr.activityOpen ||= {})[plan.id] = details.open; });
    const summary = h('summary', 'plan-activity-toggle', items.length ? `Activity (${items.length})` : 'Activity');
    const body = h('div', 'plan-activity-body');
    if (!items.length) {
      body.append(h('p', 'plan-activity-empty', isReview ? 'Waiting for reviewer activity…' : 'Waiting for planner activity…'));
    } else {
      const list = h('ul', 'plan-activity-list');
      list.dataset.activityKey = `${plan.id}:${live.kind || 'run'}:${live.run}`;
      for (const item of items) {
        const li = h('li', 'plan-activity-item');
        li.append(ctx.chip(item.label, ACTIVITY_TONE[item.kind] || 'quiet'),
          ctx.text.fill(h('span', 'plan-activity-detail'), item.detail, '', new Set(), 'why'));
        const at = item.time ? ctx.parse(item.time) : null;
        if (at !== null) {
          const t = h('time', 'plan-activity-time', ctx.stamp(at, { seconds: true }));
          t.dateTime = item.time;
          li.append(t);
        }
        list.append(li);
      }
      body.append(list);
    }
    details.append(summary, body);
    return details;
  }
  function notifyToggleEl(h, dr, s, api) {
    const label = h('label', 'plan-notify-toggle');
    const input = h('input');
    input.type = 'checkbox';
    input.id = s.body.round ? 'plan-notify-review-toggle' : 'plan-notify-toggle';
    input.checked = Boolean(dr.notifyWhenDone);
    input.addEventListener('change', () => api.toggleNotify(input.checked));
    label.append(input, ' Notify when done');
    return label;
  }
  function discardDialog(h, dr, runDiscard, button, paint, ctx) {
    const info = CT().planDraftState(dr);
    const dialog = h('dialog', 'modal-card plan-confirm'), head = h('div', 'plan-start-foot');
    const heading = h('h2', null, 'Discard draft');
    heading.id = 'plan-discard-heading';
    dialog.setAttribute('aria-labelledby', heading.id);
    const close = () => {
      dr.discardConfirm = false;
      paint();
      ctx.focusQuiet(document.getElementById('plan-discard') || document.getElementById('plan-brief'));
    };
    bindDismiss(dialog, close);
    const parts = [];
    if (info.hasBrief || info.hasIdea) parts.push('the plan brief');
    parts.push(...CT().planImportHeld(dr));
    if (info.hasIssue) parts.push(`issue ${dr.record}`);
    if (info.shotCount) parts.push(`${info.shotCount} screenshot${info.shotCount === 1 ? '' : 's'}`);
    const what = parts.length > 1 ? `${parts.slice(0, -1).join(', ')} and ${parts.at(-1)}` : parts[0] || 'this draft';
    const actions = h('div', 'plan-name-actions');
    actions.append(button(h, 'Cancel', 'btn', 'plan-cancel', false, close),
      button(h, 'Discard draft', 'btn btn-final', 'plan-discard-confirm', false, runDiscard));
    head.append(heading, button(h, 'Close', 'btn btn-quiet', 'plan-close', false, close));
    dialog.append(head, h('div', 'plan-bar plan-delete-info',
      `Clear ${what}. Your Planner selection and loaded ${DT().issuePhrase(dr.targetRepo, undefined, true)} stay intact.`), actions);
    return dialog;
  }
  function bannerText(h, ctx, plan, dr, s, match) {
    const live = plan.live;
    const text = match ? progress(h, ctx, live, plan) : h('span', 'plan-bar-what', `Plan ${plan.id}, ${s.what}, is running.`);
    if (match && !dr.open) text.prepend(ctx.text.fill(h('strong'), titleOf(plan), '', new Set(), 'title'), ' · ');
    const summary = match ? CT().planActivitySummary(live) : '';
    if (summary) text.append(' · ', ctx.text.fill(h('span', 'plan-activity-inline'), summary, '', new Set(), 'why'));
    return text;
  }
  function stopButton({ ctx, repo, missingHost }, dr, r, button, send) {
    return (plan, s, id = s.id, word = 'Stop') => {
      const key = stopKey(repo, plan.id, s.body);
      const off = Boolean(dr.busy || r.readOnly || missingHost);
      const btn = button(ctx.h, word, 'btn btn-sm', id, off,
        () => send(repo, { act: 'stop', id: plan.id, body: { ...s.body, rev: plan.planRev } }, undefined, undefined, btn));
      btn.dataset.focus = key;
      return btn;
    };
  }
  function bannerAction(h, ctx, plan, dr, r, s, api) {
    const off = Boolean(dr.busy || r.failed || r.readOnly);
    const refused = dr.refusedRetry?.[plan.id];
    const actBtn = dr.open === plan.id && CT().planRetryOnly(plan, s.body.run, refused ? { id: plan.id, run: refused } : null)
      ? retryButton(h, ctx, plan, off, api, dr, api.repo)
      : api.stop(plan, s);
    actBtn.setAttribute('aria-description', s.what + ' of ' + plan.id);
    return actBtn;
  }
  function banners(h, ctx, plan, dr, r, api) {
    return CT().planStops(plan).map((s) => {
      const row = h('div', 'run-banner plan-bar-run'), spinner = h('span', 'plan-spinner');
      spinner.setAttribute('aria-hidden', 'true');
      const live = plan.live, match = live && live.run === (live.kind === 'review' ? s.body.round : s.body.run);
      const text = bannerText(h, ctx, plan, dr, s, match);
      row.append(spinner, text, bannerAction(h, ctx, plan, dr, r, s, api));
      if (match && typeof api.toggleNotify === 'function') row.append(notifyToggleEl(h, dr, s, api));
      if (match) row.append(activityEl(h, ctx, plan, live, dr));
      return row;
    });
  }
  function openBudget(host, plan, mode, from) {
    const { dr, r, paint } = host;
    if (!plan || dr.busy || r.failed || r.readOnly || budgetBusy(plan) || plan.live) return;
    const isContinue = mode === 'continue' || CT().planAtCap(plan);
    dr.budgetDialog = {
      id: plan.id,
      mode: isContinue ? 'continue' : 'edit',
      from: from || 'plan-budget-edit',
      value: budgetDefault(plan, isContinue),
      saving: false,
      error: '',
    };
    paint();
    host.ctx.focusQuiet(document.getElementById('plan-budget-input'));
  }
  const budgetFbKey = (repo, planId) => `plan:${repo}:${planId}:budget`;
  function closeBudget(host) {
    const { repo, dr, paint, ctx } = host;
    const from = dr.budgetDialog?.from, id = dr.budgetDialog?.id;
    const phase = id && window.ACT_FEEDBACK?.stateOf?.(budgetFbKey(repo, id))?.phase;
    if (phase === 'bad' || phase === 'lost') {
      window.ACT_FEEDBACK.clear(budgetFbKey(repo, id));
    }
    dr.budgetDialog = null;
    paint();
    ctx.focusQuiet(document.getElementById(from) || document.getElementById('plan-budget-edit'));
  }
  function finishBudget(host, plan, state, usd, isContinue) {
    const { ctx, repo, dr, r, planOf, roleOf, send } = host;
    const updated = planOf(repo), limitText = ctx.money(usd);
    if (isContinue && r.failed) {
      dr.budgetDialog = null;
      dr.note = { word: 'updated', tone: 'warn', text: `Cost limit updated to ${limitText}, but could not refresh the plan list to resume. Reload and check the plan.` };
      return false;
    }
    if (!isContinue || !updated || !CT().planResumable(updated)) {
      dr.budgetDialog = null;
      dr.note = { word: 'updated', tone: 'ok', text: `Plan cost limit updated to ${limitText}.` };
      return false;
    }
    if (CT().planAtCap(updated)) {
      dr.budgetDialog = null;
      dr.note = { word: 'updated', tone: 'warn', text: `Cost limit updated to ${limitText}, but spend is still at or above the limit. Raise it further to continue.` };
      return false;
    }
    const got = resumeArm(updated, dr, roleOf(), 'Raise limit & continue', {}, {});
    dr.budgetDialog = null;
    if (got.error) {
      dr.note = { word: 'error', tone: 'bad', text: `Cost limit updated to ${limitText}, but could not resume: ${got.error}` };
      return false;
    }
    dr.busy = false;
    send(repo, { act: 'resume', id: updated.id, body: got.body, ...got.more });
    return true;
  }
  const isBudgetContinue = (state, plan) => state.mode === 'continue' || CT().planAtCap(plan);
  const budgetCanSubmit = (host, plan, state) => Boolean(state && state.id === plan.id && !state.saving && !host.dr.busy && !host.r.failed && !host.r.readOnly);
  // Send act of plan with fields. A refusal throws with the server's words and status.
  async function postPlan(ctx, repo, plan, act, fields) {
    const res = await ctx.post(`api/plans/${encodeURIComponent(plan.id)}/${act}`, { repo, rev: plan.planRev, ...fields });
    if (res.ok) return res;
    const text = String(await res.text() || '').trim() || `The server answered ${res.status}.`;
    throw Object.assign(new Error(text), { status: res.status });
  }
  async function submitBudget(host, plan, raw) {
    const { ctx, repo, dr, reread, paint, redraw } = host, state = dr.budgetDialog;
    if (!budgetCanSubmit(host, plan, state)) return;
    const isContinue = isBudgetContinue(state, plan);
    state.value = String(raw ?? '');
    const parsed = parseBudgetUsd(raw, spendAmount(plan), isContinue, ctx.money);
    if (parsed.error) {
      window.ACT_FEEDBACK?.clear?.(budgetFbKey(repo, plan.id));
      state.error = parsed.error; paint();
      return ctx.focusQuiet(document.getElementById('plan-budget-input'));
    }
    const af = typeof window !== 'undefined' ? window.ACT_FEEDBACK : null;
    const key = budgetFbKey(repo, plan.id);
    const saveBtn = document.getElementById('plan-budget-save');
    if (saveBtn) saveBtn.dataset.focus = key;
    const fb = af && saveBtn ? af.start({
      key,
      focus: key,
      btn: saveBtn,
      inline: false,
      repo,
      page: 'Plan',
      dest: (typeof document !== 'undefined' && document.documentElement?.dataset?.ctDest) || 'plan',
      sub: '',
      running: isContinue ? 'Raising' : 'Saving',
      done: isContinue ? 'Limit raised' : 'Limit saved',
      onRetry: null,
      onDraw: () => (host.redrawFb || redraw)(repo),
    }) : null;
    state.saving = true; state.error = ''; dr.busy = true;
    paint();
    let handedOff = false;
    try {
      await postPlan(ctx, repo, plan, 'budget', { usd: parsed.usd });
      await reread(repo);
      if (dr.budgetDialog !== state) return;
      handedOff = finishBudget(host, plan, state, parsed.usd, isContinue);
      if (!handedOff) {
        dr.busy = false;
        redraw(repo);
      }
      fb?.ok({
        doneText: isContinue ? 'Limit raised' : 'Limit saved',
        detail: handedOff ? `Cost limit updated to ${ctx.money(parsed.usd)}. Resuming plan.` : (dr.note?.text || `Plan cost limit updated to ${ctx.money(parsed.usd)}.`),
      });
    } catch (err) {
      const lost = window.PLAN_LIST.isLostReply(err);
      if (lost) await reread(repo);
      const msg = err?.message || 'The Board lost the reply.';
      if (dr.budgetDialog === state) {
        state.saving = false;
        state.error = fb ? '' : msg;
      }
      if (lost) fb?.lost({ msg });
      else fb?.fail({ reason: msg });
    } finally {
      if (!handedOff) {
        dr.busy = false; redraw(repo);
        if (dr.budgetDialog === state && (state.error || af?.stateOf?.(key)?.phase === 'bad' || af?.stateOf?.(key)?.phase === 'lost')) {
          ctx.focusQuiet(document.getElementById('plan-budget-input'));
        }
      }
    }
  }
  function budgetInfoBox(h, ctx, api, plan, dr, spent, hasCap, isContinue) {
    const info = h('div', 'plan-bar plan-name-info');
    info.append(h('span', null, `Current spend: ${spent === null ? 'not priced' : ctx.money(spent)} · Current limit: ${hasCap ? ctx.money(plan.planusd) : 'none'}`));
    if (isContinue && CT().planResumable(plan)) {
      const seat = api.seatWords(dr.reseat[plan.id] || plan);
      info.append(h('span', null, `Confirming saves the new limit and resumes the unanswered turn${seat ? ` on ${seat}` : ''}. This costs money.`));
    }
    return info;
  }
  function budgetAddsRow(h, ctx, api, dialog, input, state, plan, spent, hasCap, off) {
    const adds = h('div', 'plan-bar-row plan-budget-adds');
    for (const delta of BUDGET_ADDS) {
      adds.append(api.button(h, `+$${delta}`, 'btn btn-xs', `plan-budget-add-${delta}`, off, () => {
        const rawCur = input.value.trim(), cur = Number(rawCur);
        const fallback = Number.isFinite(spent) ? spent : (hasCap ? plan.planusd : 0);
        const base = rawCur !== '' && Number.isFinite(cur) && cur >= 0 ? cur : fallback;
        const next = String(roundUsd(base + delta));
        input.value = next; state.value = next; state.error = '';
        dialog.querySelector('[role="alert"]')?.replaceChildren();
        ctx.focusQuiet(input);
      }));
    }
    return adds;
  }
  function budgetDialog(h, ctx, repo, plan, dr, api) {
    const state = dr.budgetDialog, isContinue = state.mode === 'continue' || CT().planAtCap(plan);
    const saving = Boolean(state.saving), off = Boolean(saving || api.locked);
    const dialog = h('dialog', 'modal-card plan-confirm'), head = h('div', 'plan-start-foot');
    const heading = h('h2', null, isContinue ? "Raise this plan's cost limit and continue?" : 'Edit cost limit');
    dialog.id = 'plan-budget-dialog'; heading.id = 'plan-budget-heading';
    dialog.setAttribute('aria-labelledby', heading.id);
    const close = () => { if (!saving) api.closeBudget(); };
    bindDismiss(dialog, close);
    const spent = spendAmount(plan), hasCap = Number.isFinite(plan.planusd) && plan.planusd > 0;
    const label = h('label', 'plan-name', 'New cost limit (USD)'), input = h('input', 'field');
    input.id = 'plan-budget-input'; input.type = 'number'; input.step = '0.5'; input.min = '0.01';
    input.value = state.value ?? budgetDefault(plan, isContinue); input.disabled = off;
    input.addEventListener('input', () => { state.value = input.value; });
    label.append(input);
    const error = h('div'); error.setAttribute('role', 'alert');
    if (state.error) ctx.text.fill(error, state.error, '', new Set(), 'reason');
    const submit = () => api.submitBudget(plan, input.value);
    input.addEventListener('keydown', (event) => { if (event.key === 'Enter') { event.preventDefault(); if (!off) submit(); } });
    const actions = h('div', 'plan-name-actions');
    const saveBtn = api.button(h, isContinue ? 'Raise limit & continue' : 'Save limit', 'btn btn-primary', 'plan-budget-save', off, submit);
    const fbKey = budgetFbKey(repo, plan.id);
    saveBtn.dataset.focus = fbKey;
    actions.append(api.button(h, 'Cancel', 'btn', 'plan-cancel', saving, close), saveBtn);
    head.append(heading, api.button(h, 'Close', 'btn btn-quiet', 'plan-close', saving, close));
    dialog.append(head, ctx.text.fill(h('small', null), `${repo} · ${titleOf(plan)}`, '', new Set(), 'title'),
      budgetInfoBox(h, ctx, api, plan, dr, spent, hasCap, isContinue), label,
      budgetAddsRow(h, ctx, api, dialog, input, state, plan, spent, hasCap, off), actions, error);
    return dialog;
  }
  window.PLAN_ACTIONS = { bindDismiss, postPlan, banners, stopButton, bar, barTone, barDismissible, barOffScreen, issueNumber, appendIssueLink, filingStatus, tick, el, nameOf, titleOf, hostMissing, projectChip, otherProjects, moveState, resolveView, spendAmount, spendOf, spendTip, budgetDefault, parseBudgetUsd, budgetDialog, openBudget, closeBudget, submitBudget, briefPreview, keepEvents, started, dropLive, dropArm, discardDialog, resumeArm, draftArm, OPPOSITE_ACT, PLAN_VERBS, stopKey, fileFbKey, startFb, filingItemsOf, fileOutcomes, syncFilingFb, clearFileCtrl, startSendFb, finishSendFb };
})();
