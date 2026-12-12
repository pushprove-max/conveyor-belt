// SPDX-License-Identifier: Apache-2.0
// Plan's stage 4, Draft & review (parts/plan-page.js draws it): the seats of the next review, 1 to the plan record's
// seatsMax reviewers (capOf), each with its own CLI, model, effort and lens, and the Judge apart from them, with the
// reviewers' and the Judge's cost estimates apart (estimate); Run review arms `plan review` on them in the page's bar
// (POST api/plans/<id>/review). The plan's latest review round (GET api/plans, which `plan list` fills from
// planround() in lib/planrun.sh), read whole or not at all (roundOf): each seat's status (completed, failed,
// rate-limited, skipped or running), the reviewers that returned, and each finding with its quotes and its consensus
// over assigned reviewers, Accept & mark stale, Decline with reason (an inline form that
// sends no decline without a reason), Defer, Reopen (of a recorded disposition), and links to the Decision (stage 2)
// and the Mockup pin (stage 3) its words name. Each disposition is recorded at its click with `plan decide` on that
// round (POST api/plans/<id>/decide), and the finding shows what the plan list then gives. An accept marks the review
// stale, as `plan decide` does. The seats and the open Decline form are kept in the project's draft, the form for its
// round only (roundFor). Every text is set by textContent, .value or the Board's text part.
// It loads before plan-page.js (panels/index.js DASH_PARTS), which reads window.PLAN_REVIEW at each draw.
(() => {
  'use strict';
  // The lenses, each [the word `plan review --seat` takes, its label].
  const LENSES = [['scope', 'Scope'], ['architecture', 'Architecture'], ['accessibility', 'Accessibility'], ['tests', 'Tests'],
    ['security', 'Security, CSP & privacy'], ['ux', 'UX & edge cases'], ['general', 'General']];
  const SEV = ['P0', 'P1', 'P2', 'P3'];
  const FILTERS = [['all', 'All'], ['open', 'Open'], ...SEV.map((s) => [s, s])];
  const WORDS = { accept: 'accepted', defer: 'deferred', decline: 'declined' };
  const obj = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null);
  const text = (v) => typeof v === 'string' && v.trim() !== '';
  const nat = (v, min) => Number.isInteger(v) && v >= min;
  const maybe = (v, ok) => v === undefined || v === null || ok(v);
  // The most reviewer seats a round of plan record p takes: its seatsMax, which `plan list` gives from PRVSEATS in
  // lib/planreview.sh (the Judge is not one of them); 0 when the record has no such whole number.
  const capOf = (p) => (obj(p) && nat(p.seatsMax, 1) ? p.seatsMax : 0);
  const byId = (id) => document.getElementById(id);
  const quiet = (id) => window.DASH_FOCUS.focusQuiet(byId(id));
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
    && maybe(f.disposition, (x) => obj(x) && Object.hasOwn(WORDS, x.state) && maybe(x.reason, (r) => typeof r === 'string'))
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
    return { round: { n: r.round, state: r.state, rev: r.key.planRev, stale: r.stale === true, staleWhy: typeof r.staleWhy === 'string' ? r.staleWhy : '', reason: typeof r.reason === 'string' ? r.reason : '', seats, findings, names: namesOf(r.decisionIds), shas: shasOf(r.manifest) },
      bad: '', left: (r.findings || []).length - findings.length };
  }
  // The word of a seat's status: ok is completed, and a failure whose reason names a rate limit (429) is rate-limited.
  const statusOf = (s) => (s.status === 'ok' ? 'completed' : s.status === 'failed' && /\b429\b|rate[ -]?limit/i.test(s.reason) ? 'rate-limited' : s.status);
  const TONE = { completed: 'ok', failed: 'bad', 'rate-limited': 'warn', skipped: 'quiet', running: 'info' };
  // Assigned reviewers and those that returned (ok), excluding the Judge.
  function returned(r) {
    const rev = r.seats.filter((s) => s.role === 'reviewer');
    return { of: rev.length, ok: rev.filter((s) => s.status === 'ok').length };
  }
  // The draft's Review seats: the reviewers
  // ({lens, seat: {cli, model, effort, other} or null until a drawing (rowEl, armOf with keep) fills it from the
  // Reviewer role, on: false for a row turned off}) and whether the Judge runs (the Judge's seat is the draft's judge).
  function seatsOf(dr) {
    if (!obj(dr.seats)) dr.seats = { reviewers: [{ lens: LENSES[0][0], seat: null, on: true }], judge: true };
    return dr.seats;
  }
  const liveOf = (sv) => sv.reviewers.filter((r) => r.on !== false);  // the rows a review runs
  // The draft's review of plan id: the round its Decline form is of (roundFor), the finding whose Decline form is open,
  // its reason typed, why it was not sent, and the filter. Its seats are the draft's (seatsOf).
  function stateOf(dr, id) {
    if (!obj(dr.rev)) dr.rev = {};
    if (!dr.rev[id]) dr.rev[id] = { round: null, declining: '', reason: '', why: '', filter: 'all' };
    return dr.rev[id];
  }
  // The draft's Decline form held to round n (null: no round): a new round numbers its findings from F1 again, so an
  // open Decline form of F1 of another round, and its reason, is dropped, not carried over.
  function roundFor(st, n) {
    if (st.round === n) return;
    Object.assign(st, { round: n, declining: '', reason: '', why: '' });
  }
  const addSeat = (st, max) => {
    if (st.reviewers.length >= max) return false;
    st.reviewers.push({ lens: LENSES[st.reviewers.length % LENSES.length][0], seat: null, on: true });
    return true;
  };
  const dropSeat = (st, k) => { if (st.reviewers.length <= 1 || k < 0 || k >= st.reviewers.length) return false; st.reviewers.splice(k, 1); return true; };
  // Finding f's disposition as the plan list gives it; null while it is open (`plan decide ... open` sets it to null).
  const dispOf = (f) => f.disposition || null;
  const blockers = (r) => r.findings.filter((f) => f.severity === 'P0'
    && (f.disposition?.state !== 'decline' || !text(f.disposition.reason))).length;
  function evidence(q, issues) {
    if (q.artifact !== 'decision/batch') return q.artifact || `${q.file}:${q.line}`;
    const matches = issues.filter((x) => x.body.includes(q.anchor) || x.title.includes(q.anchor));
    return matches.length === 1 ? matches[0].pos : q.artifact;
  }
  // The body of POST api/plans/<id>/decide for disposition how (accept, defer, decline or open) of finding f of round
  // r, {body: {finding, how, round, decided, reason?}}, or {cannot: why none is sent}. It names r's number and f's count
  // decided, so `plan decide --round --decided` (prvdecide(), lib/planreview.sh) refuses it once another round is the
  // latest (whose same id is another finding) or once another disposition of f was written since the Board read it. A
  // stale round takes none; a decline needs a reason with some text; a decided finding is opened (Reopen) before it
  // takes another, and only a decided one is opened. A round takes one accept: `plan decide` marks the round stale on
  // its first accept and then refuses any more.
  function decideOf(r, f, how, reason) {
    if (!r || r.stale) return { cannot: `Review round ${r ? r.n : ''} is stale: it takes no more dispositions.` };
    if (how === 'open' && !f.disposition) return { cannot: `${f.id} is open already.` };
    if (how !== 'open' && !Object.hasOwn(WORDS, how)) return { cannot: `No disposition ${how}.` };
    if (how !== 'open' && f.disposition) return { cannot: `${f.id} is ${WORDS[f.disposition.state]} already: Reopen it first.` };
    const other = how === 'accept' ? (r.findings || []).find((g) => g.id !== f.id && g.disposition && g.disposition.state === 'accept') : null;
    if (other) return { cannot: `${other.id} is accepted already: a round takes one accept, as an accept marks the review stale.` };
    const why = String(reason || '').trim();
    if (how === 'decline' && !why) return { cannot: 'Enter a reason to decline' };
    if (how === 'decline' && [...why].length > 20000) return { cannot: 'Use at most 20000 characters for the reason.' };
    return { body: Object.assign({ finding: f.id, how, round: r.n, decided: f.decided }, how === 'decline' ? { reason: why } : {}) };
  }
  // Why the review is stale, or '': the round's own, a done round that the plan record's saved (`plan list`'s, whose
  // review is true only while the round's artifactManifestSha is the plan's now, plansaved() in lib/planrun.sh, as the
  // filing gate prvgate() in lib/planreview.sh reads it) does not count (a decision or mockup changed; a turn of talk
  // alone, which raises planRev, does not), a finding accepted (the plan must change and be reviewed again, as `plan
  // decide` marks it), or a decision changed in stage 2.
  function staleOf(r, decStale, saved) {
    if (r && r.stale) return r.staleWhy || 'the plan changed since this review';
    if (r && r.state === 'done' && !(obj(saved) && saved.review === true)) return `the decisions or mockups changed after review round ${r.n}`;
    const acc = r ? r.findings.filter((f) => { const d = dispOf(f); return d && d.state === 'accept'; }) : [];
    if (acc.length) return `${acc.map((f) => f.id).join(', ')} accepted: change the plan, then review it again`;
    return decStale ? 'a decision changed since the last review' : '';
  }
  // The decisions (ids of the plan's) and pins (of the draft's Mockup lab) that finding f's words name: a decision by
  // its id as a whole word, or by a quote whose artifact is exactly `decision/<name>`, where names (decisionsOf's) maps
  // that name the decision was saved as to its id, and is required: a name is not its id; a pin as "pin #<n>".
  function linksOf(f, decIds, pins, names) {
    if (!names || typeof names.get !== 'function') throw new Error('linksOf: names must be decisionsOf\'s name map');
    const said = [f.title, f.detail, ...f.quotes.map((q) => q.anchor || q.text || '')].join('\n');
    const cited = new Set(f.quotes.map((q) => (typeof q.artifact === 'string' && q.artifact.startsWith('decision/') ? names.get(q.artifact.slice(9)) : undefined)));
    const esc = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    const decisions = decIds.filter((id) => cited.has(id)
      || new RegExp(`(^|[^A-Za-z0-9-])${esc(id)}($|[^A-Za-z0-9-])`).test(said));
    const nums = new Set(Array.from(said.matchAll(/\bpin #(\d+)\b/gi), (m) => Number(m[1])));
    return { decisions, pins: pins.filter((p) => nums.has(p.num)) };
  }
  // The pins a link may open: those on a version the plan has now (versions: parts/plan-mockup.js versionsOf's list,
  // each {name, digest}). A pin of a version saved over since is drawn on no version, so it gets no link.
  const livePins = (pins, versions) => { const on = new Set(versions.map((v) => v.digest)); return pins.filter((p) => on.has(p.digest)); };
  // The names a quote's artifact may link by (linksOf's names): round r's own (roundOf's names), each one's decision as
  // the round reviewed it, so a name saved again since still links that decision and a mockup saved since drops no link.
  // A round with none (from a host that gives no decisionIds): names, as saved now, only on a round of the plan's
  // planRev now (rev), as an artifact saved since raised the planRev and a name may name another decision now.
  const liveNames = (names, r, rev) => (r && r.names ? r.names : r && r.rev === rev ? names : new Map());
  // The cost of one review seat ({cli, model, effort}) on plan record p's host: the mean of its seatUsd line (`plan
  // list`, planseatusd() in lib/planrun.sh) of that CLI, model and effort, else of that CLI and model at any effort
  // (each line by its count of seats); null when the host has reviewed on neither. Both models are compared as sent
  // (CT_SHELL.sentModel()): the ledger keeps an OpenCode model as opencode:<provider>/<model>, a draft seat bare.
  function seatUsd(p, s) {
    const all = obj(p) && Array.isArray(p.seatUsd) ? p.seatUsd.filter((x) => obj(x) && typeof x.usd === 'number' && x.usd >= 0 && nat(x.n, 1)) : [];
    const sent = window.CT_SHELL.sentModel, m = s ? sent(s.cli, s.model) : null;
    const same = s ? all.filter((x) => x.cli === s.cli && sent(x.cli, x.model) === m) : [], exact = same.find((x) => x.effort === s.effort);
    if (exact) return exact.usd;
    const n = same.reduce((a, x) => a + x.n, 0);
    return n ? same.reduce((a, x) => a + x.usd * x.n, 0) / n : null;
  }
  // The words of estimate v (one of estimate()'s): about its dollars (ctx.money), or "no estimate" when it is null.
  function estWords(ctx, v) {
    return v === null ? 'no estimate' : ctx.money(v, true);
  }
  // The estimates of the next round, each a dollar figure or null: reviewers (the sum of seats, each seatUsd's; null when
  // one has none) and judge (the Judge seat's; 0 with no Judge).
  function estimate(p, seats, judge) {
    const each = seats.map((s) => seatUsd(p, s));
    return { reviewers: each.includes(null) ? null : each.reduce((a, x) => a + x, 0), judge: judge ? seatUsd(p, judge) : 0 };
  }
  // The confirmation gives no total when a seat has no estimate.
  function reviewUsd(est) {
    return est.reviewers === null || est.judge === null ? null : est.reviewers + est.judge;
  }
  // The body of POST api/plans/<id>/review: each reviewer that is on (liveOf) with its seat (seats, in that order) and
  // lens a --seat, the Judge's seat (null: none) the --judge; an OpenCode model as opencode:<provider>/<model>
  // (CT_SHELL.sentModel(), parts/ct-shell-rules.js).
  function reviewBody(st, seats, judge) {
    const one = (s) => ({ cli: s.cli, model: window.CT_SHELL.sentModel(s.cli, s.model), effort: s.effort });
    return Object.assign({ seats: liveOf(st).map((r, i) => Object.assign(one(seats[i]), { lens: r.lens })) }, judge ? { judge: one(judge) } : {});
  }
  const btn = (h, label, cls, id, fn, off = false) => {
    const b = h('button', cls, label);
    b.type = 'button'; b.id = id; b.disabled = off;
    b.addEventListener('click', fn);
    return b;
  };
  // saved.decision is the host's nonempty, all-picked check. Talk can raise planRev without changing batchFresh.
  function draftWhy(p) {
    if (!window.CT_SHELL.planSaved(p).decision) return 'Save each decision first.';
    if (p.filing) return 'Filing has started.';
    if (window.CT_SHELL.planBusy([p])) return 'Wait for the run to finish.';
    return '';
  }
  function reviewWhy(p) {
    return draftWhy(p) || (p.batchFresh === true ? '' : 'Save a current draft to enable review.');
  }
  function draftStatus(p) {
    const count = window.PLAN_FILE.batchOf(p).list.length;
    if (!count) return p.batch != null ? 'Draft unavailable' : 'No draft yet';
    return `${p.batchFresh === true ? 'Current' : 'Outdated'} draft · ${count} issues`;
  }
  // Draw the draft and latest round before the seats for the next review.
  function el(h, ctx, api) {
    const sec = h('section', 'plan-stage plan-review'), st = stateOf(api.dr, api.plan.id), got = roundOf(api.plan), r = got.round;
    roundFor(st, r ? r.n : null);
    const D = window.PLAN_DEC, decStale = D.stateOf(api.dr, api.plan.id).stale, why = staleOf(r, decStale, api.plan.saved);
    sec.dataset.stage = '4';
    const p = api.plan, has = p.batch != null, blocked = draftWhy(p);
    sec.append(h('h2', 'board-head', 'Draft & review'));
    if (!window.CT_SHELL.planSaved(p).decision) sec.append(h('p', 'board-from', blocked),
      btn(h, 'Open decisions', 'btn', 'plan-rv-picks', () => api.pick(2)));
    const row = h('div', 'plan-start-foot'), actions = h('div', 'plan-bar-row');
    if (has) actions.append(btn(h, 'Read & edit', 'btn', 'plan-rv-read', () => api.pick(5)));
    actions.append(btn(h, has ? 'Draft again' : 'Draft issues', 'btn btn-cost', 'plan-rv-draft', () => api.draft(p),
      api.busy || Boolean(blocked) || window.CT_SHELL.planAtCap(p)));
    row.append(h('strong', null, draftStatus(p)), actions);
    sec.append(row);
    const finish = () => {
      sec.append(seatsEl(h, ctx, api, seatsOf(api.dr)));
      return sec;
    };
    if (got.bad) sec.append(h('p', 'board-from', `The latest review round could not be read: ${got.bad}.`));
    if (!r) return finish();
    const round = roundEl(h, ctx, r, why, got.left);
    if (r.state === 'failed' || r.seats.some((s) => s.status === 'failed')) {
      round.append(btn(h, 'Check reviewers', 'btn', 'plan-rv-check', () => {
        st.expanded = true;
        api.paint();
        quiet('plan-rv-setup');
      }));
    }
    if (has) round.firstChild.append(btn(h, 'Check issues →', 'btn', 'plan-rv-issues', () => api.pick(5)));
    sec.append(round);
    if (r.state !== 'done') return finish();
    if (got.left) sec.append(h('p', 'board-from', `${got.left} finding${got.left === 1 ? '' : 's'} of the round could not be read, so ${got.left === 1 ? 'it is' : 'they are'} not shown.`));
    const M = window.PLAN_MOCKUP, n = returned(r), decs = D.decisionsOf(api.plan), decIds = decs.list.map((d) => d.id);
    const pins = livePins(M.stateOf(api.dr, api.plan).pins, M.versionsOf(api.plan).list);
    const g = h('div', 'rules-seg');
    g.setAttribute('role', 'group'); g.setAttribute('aria-label', 'Findings shown');
    FILTERS.forEach(([k, label]) => {
      const b = btn(h, label, 'btn rules-tog', `plan-rv-filter-${k}`, () => { st.filter = k; api.paint(); });
      b.setAttribute('aria-pressed', String(st.filter === k));
      g.append(b);
    });
    sec.append(g);
    const shown = r.findings.filter((f) => st.filter === 'all' || (st.filter === 'open' ? !dispOf(f) : f.severity === st.filter));
    if (!r.findings.length) sec.append(h('p', 'board-from', 'The round has no findings.'));
    else if (!shown.length) sec.append(h('p', 'board-from', 'No finding is of this filter.'));
    const issues = window.PLAN_FILE.batchOf(p).list;
    shown.forEach((f) => sec.append(findingEl(h, ctx, api, st, r, f, n, linksOf(f, decIds, pins, liveNames(decs.names, r, p.planRev)), issues)));
    return finish();
  }
  // Why Review plan cannot be armed on the draft's seats st (seatsOf), the cap max (capOf), the seats rvs of the
  // reviewers that are on and the Judge's jd (each api.seat's), or ''.
  function cannotOf(st, max, rvs, jd) {
    if (!max) return 'The plan list gives no reviewer cap, so the Board cannot arm a review.';
    if (st.reviewers.length > max) return `A review takes at most ${max} reviewers: remove ${st.reviewers.length - max}.`;
    if (!rvs.length) return 'Each reviewer is off: turn one on.';
    if (rvs.includes(null)) return 'The build machine names no models for the Reviewer role yet.';
    const k = rvs.findIndex((s) => s.cannot);
    if (k >= 0) return `Reviewer ${st.reviewers.indexOf(liveOf(st)[k]) + 1} cannot start: ${rvs[k].cannot}`;
    return st.judge && jd && jd.cannot ? `The Judge seat cannot start: ${jd.cannot}` : '';
  }
  // The next round as Review plan arms it, from api {plan, dr, seat} (el's) and the draft's seats (seatsOf): its cap
  // max (capOf), the seats rvs of the reviewers that are on and the Judge's jd (each api.seat's), the Judge's seat judge
  // (null: none), why it cannot be armed (cannotOf, or ''), and the review's body (reviewBody; null when it cannot) and
  // label. A reviewer with no seat yet starts on its Rules role's (api.seat). Only a drawing of the seats (keep, and
  // rowEl) gives the reviewer that seat to keep: the chat's /review arms on a copy, so a /review armed (and cancelled)
  // before the seats were drawn does not fix the reviewer on a seat. The stage's Review plan and the chat's /review
  // (plan-page.js) both arm what this gives.
  function armOf(api, keep = false) {
    const st = seatsOf(api.dr), max = capOf(api.plan), live = liveOf(st);
    const holder = (r) => (r.seat || keep ? r : { seat: null });
    const rvs = live.map((r) => api.seat(holder(r), 'seat', 'reviewer')), jd = api.seat(api.dr, 'judge', 'judge');
    const judge = st.judge && jd ? jd.seat : null, cannot = cannotOf(st, max, rvs, jd), n = live.length;
    return { max, rvs, jd, judge, cannot, body: cannot ? null : reviewBody(st, rvs.map((s) => s.seat), judge),
      label: `Run plan review on plan ${api.plan.id} with ${n} reviewer${n === 1 ? '' : 's'}${judge ? ' and the Judge' : ''}` };
  }
  // An edit of the draft's seats by fn (false: it changed nothing): the action armed in the bar is dropped and the page
  // drawn again, as an edit of a Start plan seat does: Confirm and run never sends seats that are no longer shown.
  const editOf = (api) => (fn) => { if (fn() === false) return false; api.dr.armed = null; api.dr.note = null; api.paint(); return true; };
  // Compare the seat's model family with the planner's.
  function rowEl(h, ctx, api, st, i, planner) {
    const rv = st.reviewers[i], row = api.seatEl(h, ctx, `rv${i + 1}`, `Reviewer ${i + 1}`, rv, 'seat', 'reviewer');
    const f = window.CT_SHELL.planFamily(planner, rv.seat), chip = ctx.chip(f.text, f.tone);
    chip.classList.add('plan-rv-family');
    const card = h('div', 'bcard plan-rv-row'), head = h('div', 'plan-start-foot');
    head.append(row.firstChild);
    card.append(head, row, chip);
    return card;
  }
  function seatsEl(h, ctx, api, st) {
    const box = h('div', 'plan-seats'), { max, rvs, jd, judge, cannot } = armOf(api, true);
    const est = rvs.includes(null) ? { reviewers: null, judge: null } : estimate(api.plan, rvs.map((s) => s.seat), judge);
    const edit = editOf(api);
    const n = rvs.length, money = (v) => estWords(ctx, v), details = h('details'), setup = h('div', 'plan-seats');
    const state = stateOf(api.dr, api.plan.id);
    details.open = state.expanded ?? !api.plan.round;
    const summary = h('summary', null, `Next review · ${n} seat${n === 1 ? '' : 's'}${judge ? ' + Judge' : ''}`);
    summary.id = 'plan-rv-setup';
    summary.addEventListener('click', () => { state.expanded = !details.open; });
    details.append(summary, setup);
    box.append(details);
    st.reviewers.forEach((rv, i) => {
      const row = rowEl(h, ctx, api, st, i, api.plan), s = h('select', 'field board-select');
      s.id = `plan-rv-lens-${i + 1}`; s.setAttribute('aria-label', `Reviewer ${i + 1} lens`);
      LENSES.forEach(([k, label]) => { const o = h('option', null, label); o.value = k; o.selected = k === rv.lens; s.append(o); });
      s.addEventListener('change', () => edit(() => { rv.lens = s.value; }));
      row.firstChild.append(s, btn(h, 'Remove', 'btn btn-quiet', `plan-rv-del-${i + 1}`, () => { if (edit(() => dropSeat(st, i))) quiet('plan-rv-add'); }, st.reviewers.length <= 1));
      setup.append(row);
    });
    setup.append(btn(h, '+ Add reviewer', 'btn', 'plan-rv-add', () => {
      if (edit(() => addSeat(st, max))) quiet(`plan-rv-lens-${st.reviewers.length}`);
    }, st.reviewers.length >= max));
    const lab = h('label', 'plan-seat-name'), on = h('input'), jrow = h('div', 'plan-seat');
    on.type = 'checkbox'; on.id = 'plan-rv-judge'; on.checked = Boolean(judge); on.disabled = !jd;
    on.addEventListener('change', () => edit(() => { st.judge = on.checked; }));
    lab.append(on, ' Judge after reviewers');
    jrow.append(lab);
    setup.append(jrow);
    if (judge) setup.append(api.seatEl(h, ctx, 'rvjudge', 'Judge', api.dr, 'judge', 'judge'));
    const cost = h('div', 'plan-bar-row'), a = h('small', null, `Reviewers ${money(est.reviewers)}`), b = h('small', null, `Judge ${judge ? money(est.judge) : 'off'}`);
    a.id = 'plan-rv-est-reviewers'; b.id = 'plan-rv-est-judge';
    cost.append(a, ' · ', b);
    const run = h('div', 'plan-start-foot'), why = reviewWhy(api.plan) || cannot;
    run.append(cost, btn(h, 'Run review', 'btn btn-cost', 'plan-rv-run', () => {
      const x = armOf(api);
      if (!x.cannot) api.review(x);
    }, api.busy || Boolean(why)));
    box.append(run);
    if (why) box.append(h('small', 'board-from', why));
    return box;
  }
  const seatWords = (s) => [s.cli, s.model, s.effort].filter(Boolean).join(' · ');
  // The latest round: its number, state, the reviewers that returned, whether it is stale, and each seat's status.
  function roundEl(h, ctx, r, why, left) {
    const box = h('div', 'plan-seats plan-rv-round'), top = h('div', 'plan-seat'), n = returned(r);
    const ret = ctx.chip(`${n.ok} of ${n.of} reviewer${n.of === 1 ? '' : 's'} returned`, n.ok === n.of ? 'ok' : 'warn');
    ret.id = 'plan-rv-returned';
    const count = blockers(r), failed = r.seats.some((s) => s.status === 'failed');
    const status = r.state !== 'done' ? r.state : why ? 'stale' : left ? 'unreadable' : count || failed ? 'blocked' : 'complete';
    top.append(h('strong', null, `Round ${r.n} · `), ctx.chip(status, ROUND_TONE[status] || (status === 'complete' ? 'ok' : 'warn')), ret);
    box.append(top);
    if (r.state === 'done' && !left) {
      top.append(ctx.chip(`${count} blocking P0 · ${r.findings.filter((f) => !dispOf(f)).length} open`, count ? 'bad' : 'quiet'));
      if (count && !why) box.append(h('p', 'board-from', 'A P0 blocks filing even when deferred. Decline it with a reason or accept it and review the revised plan.'));
    }
    if (failed) box.append(h('p', 'board-from', 'A failed seat blocks filing. Check the seats and run another review.'));
    if (why) box.append(ctx.text.fill(h('p', 'board-from plan-rv-stale'), `Review stale: ${why}.`, '', new Set(), 'why'));
    if (r.state === 'failed' && r.reason) box.append(ctx.text.fill(h('p', 'board-from'), `The round failed: ${r.reason}`, '', new Set(), 'why'));
    r.seats.forEach((s) => {
      const row = h('div', 'plan-seat'), word = statusOf(s);
      row.dataset.seat = String(s.seat);
      row.append(h('span', 'plan-seat-name', s.role === 'judge' ? 'Judge' : `Reviewer · ${s.lens}`), h('span', 'board-from', seatWords(s)), ctx.chip(word, TONE[word]));
      if (s.reason) row.append(ctx.text.fill(h('span', 'board-from'), s.reason, '', new Set(), 'why'));
      box.append(row);
    });
    return box;
  }
  // A quote as a line of the finding: the file and line, or the artifact, as a code span, then the quoted words and
  // their match.
  const quoteLine = (q) => `${q.file ? `\`${q.file}:${q.line}\` ${q.text}` : `\`${q.artifact}\` ${q.anchor}`}${q.match ? ` (${q.match})` : ''}`;
  const quoteTone = (match) => match === 'verified' ? 'ok' : match === 'none' ? 'quiet' : 'warn';
  // Finding f of round r with its quotes, assigned and returned reviewers, Judge's verdict,
  // recorded disposition with Reopen, or Accept, Decline with reason and Defer (none
  // on a stale round, which `plan decide` refuses: a recorded disposition has no Reopen there), and its links. Each of
  // them records its disposition at the click (decideOn).
  function findingEl(h, ctx, api, st, r, f, n, links, issues) {
    const card = h('div', 'plan-rv-finding'), top = h('div', 'plan-seat'), d = dispOf(f), i = r.findings.indexOf(f);
    card.dataset.finding = f.id;
    top.append(ctx.chip(f.severity, f.severity === 'P0' ? 'bad' : f.severity === 'P1' ? 'warn' : 'info'), h('strong', null, f.id),
      ctx.chip(`${f.raised ?? 1} of ${n.of} assigned raised this · ${n.ok} returned`, 'info'));
    if (!d) top.append(ctx.chip('Open', 'quiet'));
    if (f.quoteMatch) top.append(ctx.chip(`quote: ${f.quoteMatch}`, quoteTone(f.quoteMatch)));
    if (f.verdict) top.append(ctx.chip(`Judge: ${f.verdict}`, 'info'));
    card.append(top, ctx.text.findingCard(`[${f.severity}] ${f.title}${f.detail ? ` ${f.detail}` : ''}`, null, new Set(), 'plan-rv'));
    f.quotes.forEach((q, k) => {
      const fold = h('details');
      fold.append(h('summary', null, `Evidence · ${evidence(q, issues)}`),
        ctx.text.fill(h('p', 'board-from plan-rv-quote'), quoteLine(q), '', new Set(), 'why'));
      if (issues.length) fold.append(btn(h, 'See issues', 'btn btn-quiet', `plan-rv-see-${i}-${k}`, () => api.pick(5)));
      card.append(fold);
    });
    if (f.judgeWhy) card.append(ctx.text.fill(h('p', 'board-from'), `Judge: ${f.judgeWhy}`, '', new Set(), 'why'));
    const row = h('div', 'plan-dec-btns');
    if (!r.stale && st.declining === f.id && !d) card.append(declineEl(h, api, st, r, f, i));
    else if (d) {
      row.append(ctx.chip(WORDS[d.state], d.state === 'accept' ? 'ok' : 'quiet'));
      if (d.reason) row.append(ctx.text.fill(h('span', 'board-from plan-rv-reason'), d.reason, '', new Set(), 'why'));
      if (!r.stale) row.append(btn(h, 'Reopen', 'btn btn-quiet', `plan-rv-reopen-${i}`, () => decideOn(api, r, f, 'open', `plan-rv-accept-${i}`), Boolean(api.busy)));
    } else if (!r.stale) {
      const no = decideOf(r, f, 'accept').cannot || '', acc = btn(h, 'Accept & mark stale', 'btn', `plan-rv-accept-${i}`, () => decideOn(api, r, f, 'accept', `plan-rv-reopen-${i}`), Boolean(api.busy) || Boolean(no));
      if (no) acc.title = no;
      row.append(acc,
        btn(h, 'Decline with reason', 'btn', `plan-rv-decline-${i}`, () => { st.declining = f.id; st.reason = ''; st.why = ''; api.paint(); quiet('plan-rv-reason'); }, Boolean(api.busy)),
        btn(h, 'Defer', 'btn', `plan-rv-defer-${i}`, () => decideOn(api, r, f, 'defer', `plan-rv-reopen-${i}`), Boolean(api.busy)));
    }
    links.decisions.forEach((id, k) => row.append(btn(h, `Open ${id}`, 'btn btn-quiet plan-rv-link', `plan-rv-dec-${i}-${k}`, () => api.decision(id))));
    links.pins.forEach((p) => row.append(btn(h, `Open Pin #${p.num}`, 'btn btn-quiet plan-rv-link', `plan-rv-pin-${i}-${p.num}`, () => api.pin(p))));
    card.append(row);
    return card;
  }
  // Disposition how of finding f of round r recorded at the click (api.decide, decideOf's body), with done(true once
  // the host recorded it) before the stage is drawn again, and the focus on the button of id next after it. None is
  // sent while the page is busy (each disposition button is off then) or when decideOf refuses it, which returns why
  // ('' when sent).
  function decideOn(api, r, f, how, next, reason = '', done = () => {}) {
    const got = decideOf(r, f, how, reason);
    if (got.cannot || api.busy) return got.cannot || 'The Board is still sending an action: wait for its answer.';
    api.decide(got.body, (ok) => { done(ok); return () => quiet(next); });
    return '';
  }
  // The inline Decline form of finding f of round r: its reason, Record decline (refused with no reason: "Enter a
  // reason to decline") and Close. The form closes once the host recorded the decline; on a refusal it stays. While
  // the page is busy (a decline sent and not answered) Close and Escape do nothing: the form would close on a decline
  // the host still records.
  function declineEl(h, api, st, r, f, i) {
    const box = h('div', 'mock-composer'), t = h('input', 'field');
    box.id = 'plan-rv-decline-form';
    t.type = 'text'; t.id = 'plan-rv-reason'; t.value = st.reason; t.placeholder = 'Recorded reason (required)';
    t.setAttribute('aria-label', `Why ${f.id} is declined`);
    t.addEventListener('input', () => { st.reason = t.value; });
    const cancel = () => { if (api.busy) return; st.declining = ''; st.why = ''; api.paint(); quiet(`plan-rv-decline-${i}`); };
    const save = () => {
      st.why = decideOn(api, r, f, 'decline', `plan-rv-reopen-${i}`, st.reason, (ok) => { if (ok && st.declining === f.id) Object.assign(st, { declining: '', reason: '' }); });
      if (st.why) { api.paint(); quiet('plan-rv-reason'); }
    };
    t.addEventListener('keydown', (e) => { if (e.key === 'Escape') { e.preventDefault(); cancel(); } else if (e.key === 'Enter') { e.preventDefault(); save(); } });
    box.append(h('strong', null, `Decline ${f.id}`), t);
    if (st.why) box.append(h('p', 'board-from mock-why', st.why));
    const row = h('div', 'plan-dec-btns');
    row.append(btn(h, 'Close', 'btn btn-quiet', 'plan-rv-decline-cancel', cancel, Boolean(api.busy)), btn(h, 'Record decline', 'btn btn-primary', 'plan-rv-decline-save', save, Boolean(api.busy)));
    box.append(row);
    return box;
  }
  window.PLAN_REVIEW = { capOf, LENSES, roundOf, statusOf, returned, seatsOf, stateOf, roundFor, addSeat, dropSeat, editOf, rowEl, dispOf, decideOf, staleOf, linksOf, livePins, liveNames,
    blockers, evidence, seatUsd, estimate, reviewUsd, estWords, reviewBody, armOf, draftWhy, reviewWhy, el };
})();
