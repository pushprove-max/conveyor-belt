// SPDX-License-Identifier: Apache-2.0
// Optional review uses one general reviewer. Read the host's latest round, including older multi-seat reviews.
// It loads before plan-page.js (panels/index.js DASH_PARTS), which reads window.PLAN_REVIEW at each draw.
(() => {
  'use strict';
  const SEV = ['P0', 'P1', 'P2', 'P3'];
  const WORDS = { accept: 'accepted', defer: 'deferred', decline: 'declined' };
  const ACCEPT_TAIL = 'was accepted: the plan must change and be reviewed again';  // matches PRVSTALEACCEPT in lib/planreview.sh
  const DECIDE_MAX = 200;  // matches prvdecide() in lib/planreview.sh
  const obj = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null);
  const text = (v) => typeof v === 'string' && v.trim() !== '';
  const nat = (v, min) => Number.isInteger(v) && v >= min;
  const maybe = (v, ok) => v === undefined || v === null || ok(v);
  // The most reviewer seats a round of plan record p takes: its seatsMax, which `plan list` gives from PRVSEATS in
  // lib/planreview.sh (the Judge is not one of them); 0 when the record has no such whole number.
  const capOf = (p) => (obj(p) && nat(p.seatsMax, 1) ? p.seatsMax : 0);
  // One seat of a round, or null unless it has all of this shape (lib/planreview.sh round.json): {seat, role
  // (reviewer or judge), cli, model, effort, lens (a reviewer's), status (running, ok, failed or skipped), reason?}.
  function seatOf(s) {
    if (!obj(s) || !nat(s.seat, 1) || !['reviewer', 'judge'].includes(s.role) || !['cli', 'model', 'effort'].every((k) => typeof s[k] === 'string')) return null;
    if (!['running', 'ok', 'failed', 'skipped'].includes(s.status) || !maybe(s.reason, (r) => typeof r === 'string') || !maybe(s.lens, text)) return null;
    if (s.role === 'reviewer' && !text(s.lens)) return null;
    return { seat: s.seat, role: s.role, cli: s.cli, model: s.model, effort: s.effort, lens: s.lens || '', status: s.status, reason: s.reason || '' };
  }
  // One quote of a finding, or null: a line of the project {file, line, text} or words of an artifact {artifact, anchor},
  // each with its match? (prvquotes()).
  function quoteOf(q) {
    if (!obj(q) || !maybe(q.match, (m) => typeof m === 'string')) return null;
    if (text(q.file) && nat(q.line, 1) && maybe(q.text, (t) => typeof t === 'string')) return { file: q.file, line: q.line, text: q.text || '', match: q.match || '' };
    return text(q.artifact) && text(q.anchor) ? { artifact: q.artifact, anchor: q.anchor, match: q.match || '' } : null;
  }
  // One finding of a round, or null unless it has all of this shape: {id, seat, severity (P0 to P3), title, detail?,
  // quotes? (each quoteOf's), quoteMatch?, verdict?, judgeWhy?, consensus? {raised, of}, disposition? {state (accept,
  // defer or decline), reason?}, decided? (the count of dispositions `plan decide` wrote on it: 0 when there is none)}.
  // Whether finding f's consensus, disposition and decided, each optional, have findingOf's shape.
  const recordOk = (f) => maybe(f.consensus, (c) => obj(c) && nat(c.raised, 0) && nat(c.of, 0))
    && maybe(f.disposition, (x) => obj(x) && text(x.state) && Object.hasOwn(WORDS, x.state) && maybe(x.reason, (r) => typeof r === 'string'))
    && maybe(f.decided, (k) => nat(k, 0));
  function findingOf(f) {
    if (!obj(f) || !text(f.id) || !nat(f.seat, 1) || !SEV.includes(f.severity) || !text(f.title)) return null;
    if (!['detail', 'quoteMatch', 'verdict', 'judgeWhy'].every((k) => maybe(f[k], (v) => typeof v === 'string'))) return null;
    const quotes = (f.quotes === undefined || f.quotes === null ? [] : Array.isArray(f.quotes) ? f.quotes : [null]).map(quoteOf);
    if (quotes.includes(null) || !recordOk(f)) return null;
    const d = f.disposition;
    return { id: f.id, seat: f.seat, severity: f.severity, title: f.title, detail: f.detail || '', quotes, quoteMatch: f.quoteMatch || '', verdict: f.verdict || '',
      judgeWhy: f.judgeWhy || '', raised: f.consensus ? f.consensus.raised : null, disposition: d ? { state: d.state, reason: d.reason || '' } : null, decided: f.decided || 0 };
  }
  // The latest review round of plan record p: {round (null when there is none), bad (why it could not be read, or ''),
  // left (the findings left out, not read whole)}. A round is read only when it, and each of its seats, has the shape.
  // A round's decisionIds (`plan list`, planround() in lib/planrun.sh: each name its packet saved a decision as, to
  // that decision's id, as the round reviewed it) as a Map, the names of a text id alone; null when it is no object.
  const namesOf = (ids) => (obj(ids) ? new Map(Object.entries(ids).filter(([, id]) => text(id))) : null);
  // A round's manifest (`plan list`, planround(): {artifact, sha256} of each artifact it reviewed) as a Map of each
  // decision's name to its sha256, the entries of another shape left out; null when it is no list.
  const shasOf = (m) => (Array.isArray(m) ? new Map(m.filter((x) => obj(x) && text(x.artifact) && x.artifact.startsWith('decision/') && text(x.sha256))
    .map((x) => [x.artifact.slice(9), x.sha256])) : null);
  // The states a round can be in (round.json, lib/planreview.sh), each with the tone of its chip: a round that plan
  // stop ended is stopped.
  const ROUND_TONE = { running: 'info', done: 'ok', failed: 'bad', stopped: 'warn' };
  function roundOf(p) {
    const r = obj(p) ? p.round : null;
    if (r === undefined || r === null) return { round: null, bad: '', left: 0 };
    const no = (why) => ({ round: null, bad: why, left: 0 });
    if (!obj(r) || !nat(r.round, 1) || !Object.hasOwn(ROUND_TONE, r.state)) return no('it has no round number or state of the shape the Board reads');
    if (!obj(r.key) || !nat(r.key.planRev, 0)) return no(`round ${r.round} has no planRev in its key`);
    if (!Array.isArray(r.seats) || !Array.isArray(r.findings === undefined ? [] : r.findings)) return no(`round ${r.round} has no list of seats or findings`);
    const seats = r.seats.map(seatOf);
    if (seats.includes(null)) return no(`seat ${seats.indexOf(null) + 1} of round ${r.round} is not of the shape the Board reads`);
    const seen = new Set(), findings = [];
    (r.findings || []).forEach((f) => { const x = findingOf(f); if (x && !seen.has(x.id)) { seen.add(x.id); findings.push(x); } });
    if (r.previousP0 !== undefined && !nat(r.previousP0, 0)) return no(`round ${r.round} has an invalid P0 count`);
    return { round: { n: r.round, state: window.CT_SHELL.planReviewState(r), previousP0: r.previousP0, rev: r.key.planRev, stale: r.stale === true, staleBy: r.staleBy === undefined ? null : r.staleBy, staleWhy: typeof r.staleWhy === 'string' ? r.staleWhy : '', reason: typeof r.reason === 'string' ? r.reason : '', seats, findings, names: namesOf(r.decisionIds), shas: shasOf(r.manifest) },
      bad: '', left: (r.findings || []).length - findings.length };
  }
  // Whether round r is stale only because a finding was accepted (including legacy rounds with no staleBy).
  const staleByAccept = (r) => Boolean(r && r.stale === true && (r.staleBy === 'accept'
    || ((r.staleBy === null || r.staleBy === undefined) && typeof r.staleWhy === 'string' && r.staleWhy.endsWith(ACCEPT_TAIL))));
  // Whether round r still accepts finding dispositions (done, no unsent decision edits, and not stale by a change).
  const canDecide = (r, decStale, saved) => Boolean(r && r.state === 'done' && !decStale
    && (r.stale ? staleByAccept(r) : obj(saved) && saved.review === true));
  const selKey = (planId, roundN) => `${planId}:${roundN}`;
  function pruneSel(dr, planId, round) {
    const set = dr?.reviewSel?.[selKey(planId, round.n)];
    if (!set || round.state !== 'done') return set || new Set();
    const open = new Set(round.findings.filter((f) => !dispOf(f)).map((f) => f.id));
    for (const id of Array.from(set)) if (!open.has(id)) set.delete(id);
    return set;
  }
  function setSel(dr, planId, roundN, ids) {
    dr.reviewSel ??= {};
    const key = selKey(planId, roundN);
    if (!ids.length) delete dr.reviewSel[key];
    else dr.reviewSel[key] = new Set(ids);
  }
  function toggleSel(dr, planId, roundN, id, on) {
    dr.reviewSel ??= {};
    const key = selKey(planId, roundN);
    const set = dr.reviewSel[key] || (dr.reviewSel[key] = new Set());
    if (on) set.add(id); else set.delete(id);
    if (!set.size) delete dr.reviewSel[key];
  }
  function selectionOf(selMap, planId, round) {
    const openIds = round ? round.findings.filter((f) => !dispOf(f)).map((f) => f.id) : [];
    const saved = selMap?.[selKey(planId, round?.n)];
    const ids = saved ? openIds.filter((id) => saved.has(id)) : [];
    return { openIds, ids, count: ids.length, all: openIds.length > 0 && ids.length === openIds.length,
      partial: ids.length > 0 && ids.length < openIds.length };
  }
  // Finding f's disposition as the plan list gives it; null while it is open (`plan decide ... open` sets it to null).
  const dispOf = (f) => f.disposition || null;
  function evidence(q, issues) {
    if (q.artifact !== 'decision/batch') return q.artifact || `${q.file}:${q.line}`;
    const matches = issues.filter((x) => x.body.includes(q.anchor) || x.title.includes(q.anchor));
    return matches.length === 1 ? matches[0].pos : q.artifact;
  }
  // The body of POST api/plans/<id>/decide for disposition how (accept, defer, decline or open) of finding f of round
  // r, {body: {finding, how, round, decided, reason?}}, or {cannot: why none is sent}. It names r's number and f's count
  // decided, so `plan decide --round --decided` (prvdecide(), lib/planreview.sh) refuses it once another round is the
  // latest (whose same id is another finding) or once another disposition of f was written since the Board read it.
  // A round stale by a change (or non-done) takes none; a round stale only by an accept still does. A decline needs a
  // reason with some text; a decided finding is opened (Reopen) before it takes another, and only a decided one is opened.
  function decideCheck(r, how, reason) {
    if (!r || (r.state !== undefined && r.state !== 'done')) return { cannot: `Review round ${r ? r.n : ''} is not done: it takes no dispositions.` };
    if (r.stale && !staleByAccept(r)) return { cannot: `Review round ${r.n} is stale: it takes no more dispositions.` };
    if (how !== 'open' && !Object.hasOwn(WORDS, how)) return { cannot: `No disposition ${how}.` };
    const why = String(reason || '').trim();
    if (how === 'decline' && !why) return { cannot: 'Enter a reason to decline' };
    if (how === 'decline' && [...why].length > 20000) return { cannot: 'Use at most 20000 characters for the reason.' };
    return { why };
  }
  function decideFindingCheck(f, how) {
    if (how === 'open' && !f.disposition) return { cannot: `${f.id} is open already.` };
    if (how !== 'open' && f.disposition) return { cannot: `${f.id} is ${WORDS[f.disposition.state]} already: Reopen it first.` };
    return null;
  }
  function decideOf(r, f, how, reason) {
    const base = decideCheck(r, how, reason);
    if (base.cannot) return base;
    const bad = decideFindingCheck(f, how);
    if (bad) return bad;
    return { body: Object.assign({ finding: f.id, how, round: r.n, decided: f.decided }, how === 'decline' ? { reason: base.why } : {}) };
  }
  function decideBatchOf(r, findings, how) {
    const base = decideCheck(r, how);
    if (base.cannot) return base;
    if (!Array.isArray(findings) || !findings.length) return { cannot: 'Select at least one finding.' };
    if (findings.length > DECIDE_MAX) return { cannot: `Select at most ${DECIDE_MAX} findings at once.` };
    for (const f of findings) {
      const bad = decideFindingCheck(f, how);
      if (bad) return bad;
    }
    return { body: { findings: findings.map((f) => ({ finding: f.id, decided: f.decided })), how, round: r.n } };
  }
  // A changed artifact clears saved.review in plansaved(). Staleness alone does not block filing.
  function staleOf(r, decStale, saved) {
    if (!r) return '';
    if (r.stale) return r.staleWhy || 'the plan changed since this review';
    if (r.state === 'done' && !(obj(saved) && saved.review === true)) return `the decisions or mockups changed after review round ${r.n}`;
    const acc = r.findings.filter((f) => { const d = dispOf(f); return d && d.state === 'accept'; });
    if (acc.length) return `${acc.map((f) => f.id).join(', ')} accepted: change the plan, then review it again`;
    return r.state === 'done' && decStale ? 'a decision changed since the last review' : '';
  }
  // Link a decision by whole ID or by the saved name in a quote's artifact.
  function linksOf(f, decIds, names) {
    if (!names || typeof names.get !== 'function') throw new Error('linksOf: names must be decisionsOf\'s name map');
    const said = [f.title, f.detail, ...f.quotes.map((q) => q.anchor || q.text || '')].join('\n');
    const cited = new Set(f.quotes.map((q) => (typeof q.artifact === 'string' && q.artifact.startsWith('decision/') ? names.get(q.artifact.slice(9)) : undefined)));
    const esc = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    const decisions = decIds.filter((id) => cited.has(id)
      || new RegExp(`(^|[^A-Za-z0-9-])${esc(id)}($|[^A-Za-z0-9-])`).test(said));
    return { decisions };
  }
  // The names a quote's artifact may link by (linksOf's names): round r's own (roundOf's names), each one's decision as
  // the round reviewed it, so a name saved again since still links that decision and a mockup saved since drops no link.
  // A round with none (from a host that gives no decisionIds): names, as saved now, only on a round of the plan's
  // planRev now (rev), as an artifact saved since raised the planRev and a name may name another decision now.
  const liveNames = (names, r, rev) => (r && r.names ? r.names : r && r.rev === rev ? names : new Map());
  function reviewerOf(role, planner) {
    const ct = window.CT_SHELL, seats = [];
    for (const cli of ct.planRoster(role, {}).clis) {
      for (const model of ct.planRoster(role, { cli }).models) {
        const seat = ct.planSeatMove(role, { cli, model }, {});
        if (!ct.planSeatSent(seat, role, 'Reviewer', 'review').error) seats.push(seat);
      }
    }
    const others = seats.filter((s) => s.cli !== planner.cli);
    const different = (s) => ct.planFamily(planner, s).tone === 'ok';
    return others.find(different) || seats.find(different) || others[0] || seats[0] || {};
  }
  function tasksOf(f, issues) {
    const refs = new Set(f.quotes.filter((q) => q.artifact === 'decision/batch' && q.anchor).map((q) => evidence(q, issues)));
    return issues.filter((x) => refs.has(x.pos)).map((x) => 'task-' + x.at);
  }
  // saved.decision is the host's nonempty, all-picked check. Talk can raise planRev without changing batchFresh.
  function draftWhy(p) {
    const ct = window.CT_SHELL;
    if (!ct.planSaved(p).decision) return 'Save each decision first.';
    if (p.filing) return 'Filing has started.';
    if (ct.planBusy([p])) return 'Wait for the run to finish.';
    if (ct.planResumable(p) && !ct.planRunResumable(p, p.draftRun)) return 'Retry the unanswered turn first.';
    return '';
  }
  function reviewWhy(p) {
    return draftWhy(p) || (p.batchFresh === true ? '' : 'Save a current draft to enable review.');
  }
  function reviewDrawerWhy(p) {
    return roundOf(p).round ? '' : reviewWhy(p);
  }
  function draftAction(p, busy, count, filing) {
    const primary = !filing && (!count || p.batchFresh !== true);
    const label = !primary ? 'Re-draft' : p.batch == null ? 'Draft plan & issues' : 'Re-draft plan & issues';
    const why = draftWhy(p) || (window.CT_SHELL.planAtCap(p) ? 'This plan reached its cap.' : busy ? 'Wait for the current action.' : '');
    return { primary, label, why };
  }
  function draftButton(h, ctx, api, draft) {
    const btn = api.button(h, draft.label, draft.primary ? 'btn btn-ok' : 'btn btn-quiet', 'plan-rv-draft',
      Boolean(draft.why), () => api.draft(api.plan));
    btn.dataset.focus = `plan:${api.repo}:${api.plan.id}:draft`;
    btn.append(' ', window.PLAN_START.costHintEl(h, ctx, api.plan, api.seat, 'draft'));
    return btn;
  }
  function el(h, ctx, api) {
    const { plan, dr, role } = api, ct = window.CT_SHELL;
    const box = h('aside', 'drawer plan-review'), head = h('div', 'plan-review-head'), title = h('div');
    title.append(h('div', 'eyebrow', 'Optional second opinion'), h('h2', null, 'Review plan with another model'));
    head.append(title, api.button(h, 'Close', 'btn btn-sm', 'plan-review-close', false, api.dismiss));
    const menus = h('div', 'drawer-selects');
    box.append(head, h('p', 'board-from', `Pick any CLI, model, and effort to inspect the plan for gaps before filing or updating the ${window.DASH_TRACKER.issuePhrase(api.repo)}. Totally optional.`), menus);
    dr.reviewSeats ??= {};
    const seat = dr.reviewSeats[plan.id] || reviewerOf(role, api.seat);
    const roster = ct.planRoster(role, seat);
    const menu = (key, name, values, value = seat[key]) => {
      const label = h('label', 'field-lbl', name);
      const opts = values.map((v) => [v, v]);
      if (!values.includes(value)) opts.unshift(['', 'Pick ' + name]);
      const field = api.select(h, 'r-' + key, 'Reviewer ' + name, opts, value);
      field.disabled = !values.length;
      field.addEventListener('change', () => {
        dr.reviewSeats[plan.id] = ct.planSeatMove(role, seat, { [key]: field.value });
        api.paint();
      });
      label.append(field);
      menus.append(label);
      return field;
    };
    const locked = ct.planEffortLock(seat, roster.efforts);
    menu('cli', 'CLI', roster.clis);
    menu('model', 'Model', roster.models);
    const effortField = menu('effort', 'Effort', roster.efforts, locked ? locked.effort : seat.effort);
    if (locked) {
      effortField.disabled = true;
      effortField.title = locked.title;
    }
    const price = window.PLAN_START.formatPricePerMillion(api.d, seat);
    if (price) {
      const tag = h('div', 'board-from plan-seat-price', price);
      tag.title = 'Input / output price per 1M tokens';
      box.append(tag);
    }
    const sent = ct.planSeatSent(seat, role, 'Reviewer', 'review');
    const blocked = reviewWhy(plan) || sent.error || (!capOf(plan) && 'No reviewer seats available.');
    const runBtn = api.button(h, 'Run optional review', 'btn btn-primary', 'btn-run-rev', api.busy || Boolean(blocked) || ct.planAtCap(plan),
      () => api.review({ rev: plan.planRev, seats: [{ ...sent.seat, lens: 'general' }] }, runBtn));
    runBtn.dataset.focus = `plan:${api.repo}:${plan.id}:review`;
    runBtn.append(' ', window.PLAN_START.costHintEl(h, ctx, plan, seat, 'review'));
    box.append(runBtn);
    if (blocked) box.append(h('div', 'board-from', blocked));
    const fill = (node, value) => ctx.text.fill(node, value, '', new Set(), 'why');
    if (dr.note?.tone === 'bad') box.append(fill(h('div', 'why-block'), dr.note.text));
    box.append(resultsEl(h, ctx, api, fill));
    return box;
  }
  function severityEl(h, severity) {
    const badge = h('span', 'sh-p sev', { P0: 'P0 · Blocker', P1: 'P1 · High' }[severity] || severity);
    if (severity === 'P0' || severity === 'P1') badge.classList.add('is-high');
    if (severity === 'P2') badge.classList.add('is-warn');
    return badge;
  }
  function summaryOf(round, left, stale) {
    const parts = [`Review round ${round.n} ${round.state}`];
    if (round.state === 'done') {
      const total = round.findings.length, open = round.findings.filter((f) => !dispOf(f)).length;
      parts.push(left ? 'Unread findings: ' + left : `${total} finding${total === 1 ? '' : 's'} (${open} open)`);
      if (stale) parts.push('Stale');
    }
    return parts.join(' · ');
  }
  function statusEl(h, ctx, api, button) {
    const { plan, dr } = api, { round, bad, left } = roundOf(plan);
    if (!round) return bad ? ctx.chip(bad, 'bad') : null;
    const stale = staleOf(round, window.PLAN_DEC.stateOf(dr, plan.id).stale, plan.saved);
    const summary = summaryOf(round, left, stale);
    button.append(' · ' + summary);
    const row = h('div', 'plan-bar-row plan-review-status');
    const warn = round.state === 'done' && (stale || left);
    row.append(ctx.chip(summary, warn ? 'warn' : ROUND_TONE[round.state]));
    const seats = round.seats.filter((s) => s.role === 'reviewer').map((s) => s.cli + ' · ' + s.model);
    if (seats.length) row.append(ctx.text.fill(h('span', 'board-from'), [...new Set(seats)].join(', '), '', new Set(), 'why'));
    if (round.reason) row.append(ctx.text.fill(h('span', 'why-block'), round.reason, '', new Set(), 'why'));
    if (round.state === 'running') {
      const live = plan.live;
      if (live?.kind === 'review' && live.run === round.n && ctx.parse(live.startedAt) !== null) {
        const time = h('time');
        time.id = 'plan-review-elapsed';
        time.dateTime = live.startedAt;
        row.append(time);
        window.PLAN_ACTIONS.tick(row, ctx);
      }
      const stop = window.CT_SHELL.planStops(plan).find((s) => s.body.round === round.n);
      if (stop) row.append(api.stop(plan, stop, 'plan-review-stop', stop.word));
    } else row.append(api.button(h, 'Open review', 'btn btn-sm', 'plan-review-open', false, api.review));
    return row;
  }
  function addTaskLinks(h, ctx, api, card, ids) {
    if (!ids.length) return;
    const links = h('div', 'plan-bar-row');
    for (const id of ids) {
      const link = h('a', null, 'Task ' + id.slice('task-'.length));
      link.href = '#' + id;
      link.addEventListener('click', (event) => {
        event.preventDefault();
        api.dismiss();
        ctx.focusInto(document.getElementById(id));
      });
      links.append(link);
    }
    card.append(links);
    const mark = (on) => ids.forEach((id) => document.getElementById(id)?.classList.toggle('highlighted', on));
    card.addEventListener('mouseenter', () => mark(true));
    card.addEventListener('mouseleave', () => mark(card.contains(document.activeElement)));
    card.addEventListener('focusin', () => mark(true));
    card.addEventListener('focusout', (event) => mark(card.contains(event.relatedTarget) || card.matches(':hover')));
  }
  function findingCardEl(h, ctx, api, fill, round, decidable, selSet, issues, f) {
    const card = h('div', 'finding'), top = h('div', 'plan-review-head'), lead = h('div', 'plan-review-lead');
    card.dataset.finding = f.id;
    if (decidable && !f.disposition) {
      const cb = h('input', 'plan-review-check');
      cb.type = 'checkbox';
      cb.id = 'select-' + f.id;
      cb.setAttribute('aria-label', 'Select ' + f.title);
      cb.checked = selSet.has(f.id);
      cb.disabled = Boolean(api.busy);
      cb.addEventListener('change', () => {
        toggleSel(api.dr, api.plan.id, round.n, f.id, cb.checked);
        api.paint();
      });
      lead.append(cb);
    }
    lead.append(fill(h('strong'), f.title));
    top.append(lead, severityEl(h, f.severity));
    const detail = window.PLAN_MD.el(h, f.detail);
    detail.classList.add('board-from');
    card.append(top, detail);
    addTaskLinks(h, ctx, api, card, tasksOf(f, issues));
    if (f.disposition) {
      const state = { accept: 'Accepted', decline: 'Dismissed', defer: 'Deferred' }[f.disposition.state];
      card.classList.add(state.toLowerCase());
      card.append(ctx.chip(state, f.disposition.state === 'accept' ? 'ok' : 'quiet'));
    }
    if (decidable) {
      const actions = h('div', 'plan-bar-row');
      const action = (label, how, cls) => {
        const { body } = decideOf(round, f, how, 'Dismissed in Plan');
        const focus = `plan:${api.repo}:${api.plan.id}:decide:${how}:${f.id}`;
        const btn = api.button(h, label, 'btn btn-sm' + cls, how + '-' + f.id, api.busy || !body,
          () => api.decide(body, { btn, how, focus }));
        btn.dataset.focus = focus;
        return btn;
      };
      if (f.disposition) actions.append(action('Reopen', 'open', ''));
      else actions.append(action('Accept finding', 'accept', ' btn-primary'), action('Dismiss', 'decline', ''));
      card.append(actions);
    }
    return card;
  }
  function bulkBarEl(h, api, round, open, sel) {
    const bar = h('div', 'plan-bar-row plan-review-bulk');
    const label = h('label', 'plan-review-select-all');
    const all = h('input', 'plan-review-check');
    all.type = 'checkbox';
    all.id = 'plan-review-select-all';
    all.checked = sel.all;
    all.indeterminate = sel.partial;
    all.disabled = Boolean(api.busy);
    all.addEventListener('change', () => {
      setSel(api.dr, api.plan.id, round.n, all.checked ? sel.openIds : []);
      api.paint();
    });
    label.append(all, 'Select all');
    const count = h('span', 'board-from plan-review-count', `${sel.count} of ${open.length} selected`);
    const picked = open.filter((f) => sel.ids.includes(f.id));
    const selReq = decideBatchOf(round, picked, 'accept');
    const allReq = decideBatchOf(round, open, 'accept');
    const selFocus = `plan:${api.repo}:${api.plan.id}:decide:bulk-selected`;
    const selBtn = api.button(h, `Accept selected (${sel.count})`, 'btn btn-sm btn-primary', 'plan-review-accept-selected',
      api.busy || !selReq.body, () => api.decide(selReq.body, { btn: selBtn, how: 'accept', focus: selFocus, items: picked.map((f) => f.id) }));
    selBtn.dataset.focus = selFocus;
    const allFocus = `plan:${api.repo}:${api.plan.id}:decide:bulk-all`;
    const allBtn = api.button(h, `Accept all ${open.length} open`, 'btn btn-sm', 'plan-review-accept-all',
      api.busy || !allReq.body, () => api.decide(allReq.body, { btn: allBtn, how: 'accept', focus: allFocus, items: open.map((f) => f.id) }));
    allBtn.dataset.focus = allFocus;
    bar.append(label, count, selBtn, allBtn);
    return bar;
  }
  function redraftRowEl(h, ctx, api, fill, draft, open) {
    const { plan } = api;
    const drawer = open !== undefined;
    const id = drawer ? 'plan-review-redraft' : 'plan-unapplied';
    const row = h('div', 'plan-bar-row ' + id);
    const n = plan.unappliedCount;
    const findings = `${n} accepted finding${n === 1 ? '' : 's'}`;
    if (!drawer) row.append(fill(h('strong'), `${findings} ${n === 1 ? 'is' : 'are'} not in the draft yet.`));
    const label = drawer ? 'Re-draft with ' + findings : 'Re-draft plan';
    const btn = api.button(h, label, 'btn btn-sm btn-ok', id, Boolean(draft.why), () => {
      if (drawer) api.dismiss();
      api.draft(plan);
    });
    btn.dataset.focus = `plan:${api.repo}:${plan.id}:draft:${drawer ? 'redraft' : 'unapplied'}`;
    btn.append(' ', window.PLAN_START.costHintEl(h, ctx, plan, api.seat, 'draft'));
    row.append(btn);
    if (draft.why) row.append(fill(h('small', 'board-from'), draft.why));
    if (open > 0) row.append(fill(h('span', 'board-from'), `${open} still open. A re-draft ends this round, so decide on them first.`));
    return row;
  }
  function stickyControlsEl(h, ctx, api, fill, round, rows) {
    const { showRedraft, showBulk, open, issues } = rows;
    if (!showRedraft && !showBulk) return null;
    const sticky = h('div', 'plan-review-sticky');
    if (showRedraft) sticky.append(redraftRowEl(h, ctx, api, fill, draftAction(api.plan, api.busy, issues.length, api.plan.filing), open.length));
    if (showBulk) sticky.append(bulkBarEl(h, api, round, open, selectionOf(api.dr.reviewSel, api.plan.id, round)));
    return sticky;
  }
  function reviewMeta(round) {
    const reviewers = round.seats.filter((s) => s.role === 'reviewer');
    const answered = reviewers.filter((s) => s.status === 'ok');
    const parts = [];
    if (round.state !== 'done') parts.push('Review ' + round.state);
    if (reviewers.length && ['done', 'failed'].includes(round.state)) {
      parts.push(`${answered.length} of ${reviewers.length} reviewer${reviewers.length === 1 ? '' : 's'} answered`);
    }
    if (round.state === 'done') {
      if (answered.length) parts.push('Reviewed by ' + answered.map((s) => s.cli + ' · ' + s.model + ' (' + s.effort + ')').join(', '));
      const count = round.findings.length;
      parts.push(count + (count === 1 ? ' finding' : ' findings'));
    }
    return parts.join(' · ');
  }
  function reviewWarnings({ previousP0, seats }) {
    const warnings = [];
    if (previousP0) warnings.push(`${previousP0} open P0 finding${previousP0 === 1 ? '' : 's'} from the last completed round still block${previousP0 === 1 ? 's' : ''} filing.`);
    for (const s of seats) {
      if (s.status !== 'failed' && s.status !== 'skipped') continue;
      const label = s.role === 'judge' ? 'Judge' : `Reviewer ${s.seat} (${s.lens})`;
      warnings.push(`${label} ${s.status}${s.reason ? ': ' + s.reason : ''}`);
    }
    return warnings;
  }
  function resultsEl(h, ctx, api, fill) {
    const { plan, dr } = api;
    const results = h('div');
    results.id = 'drawer-results';
    const { round, bad, left } = roundOf(plan);
    if (!round) {
      results.append(h('div', bad ? 'board-from' : 'board-from review-empty', bad || 'Run an optional review to see findings here.'));
      return results;
    }
    const decStale = window.PLAN_DEC.stateOf(dr, plan.id).stale;
    const why = staleOf(round, decStale, plan.saved);
    const decidable = canDecide(round, decStale, plan.saved);
    const meta = fill(h('div', 'board-from'), reviewMeta(round));
    meta.id = 'drawer-meta';
    results.append(meta);
    for (const warning of reviewWarnings(round)) results.append(fill(h('div', 'why-block'), warning));
    if (round.reason || why) results.append(fill(h('div', 'why-block'), round.reason || why));
    if (left) results.append(h('div', 'board-from', 'Unread findings: ' + left));
    const open = round.findings.filter((f) => !dispOf(f));
    const accepted = round.findings.filter((f) => dispOf(f)?.state === 'accept');
    const issues = window.PLAN_FILE.batchOf(plan).list;
    const showRedraft = round.state === 'done' && staleByAccept(round) && plan.unappliedCount > 0;
    if (decidable && open.length && !accepted.length) {
      results.append(fill(h('div', 'board-from plan-review-hint'), 'Accept finding records your decision. Then click Re-draft here to put it in the plan.'));
    }
    const selSet = pruneSel(dr, plan.id, round);
    const sticky = stickyControlsEl(h, ctx, api, fill, round, {
      showRedraft, showBulk: Boolean(decidable && open.length), open, issues,
    });
    if (sticky) results.append(sticky);
    const cards = h('div');
    cards.id = 'drawer-findings';
    const ordered = round.findings.slice().sort((a, b) => SEV.indexOf(a.severity) - SEV.indexOf(b.severity));
    cards.append(...ordered.map((f) => findingCardEl(h, ctx, api, fill, round, decidable, selSet, issues, f)));
    results.append(cards);
    return results;
  }
  window.PLAN_REVIEW = { capOf, roundOf, staleByAccept, canDecide, selKey, selectionOf, dispOf, decideOf, decideBatchOf, staleOf, linksOf, liveNames, evidence,
    reviewerOf, tasksOf, draftWhy, reviewWhy, reviewDrawerWhy, draftAction, draftButton, summaryOf, statusEl, redraftRowEl, el };
})();
