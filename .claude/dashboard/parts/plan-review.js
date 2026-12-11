// SPDX-License-Identifier: Apache-2.0
// Plan's stage 4, Review plan (parts/plan-page.js draws it): the seats of the next review, 1 to the plan record's
// seatsMax reviewers (capOf), each with its own CLI, model, effort and lens, and the Judge apart from them, with the
// reviewers' and the Judge's cost estimates apart (estimate); Review plan arms `plan review` on them in the page's bar
// (POST api/plans/<id>/review). Then the plan's latest review round (GET api/plans, which `plan list` fills from
// planround() in lib/planrun.sh), read whole or not at all (roundOf): each seat's status (completed, failed,
// rate-limited, skipped or running), the reviewers that returned, and each finding with its quotes and its consensus
// over the reviewers that returned (not over every seat), Accept into plan, Decline with reason (an inline form that
// keeps no decline without a reason), Defer, Reopen (of a recorded disposition too), and links to the Decision (stage
// 2) and the Mockup pin (stage 3) its words name. An accept marks the review stale, as `plan decide` does. The seats
// and the dispositions are kept in the project's draft, the dispositions for that round only (roundFor), until Send
// dispositions records each with `plan decide` on that round (POST api/plans/<id>/decide). Every text is set by
// textContent, .value or the Board's text part.
// It loads before plan-page.js (panels/index.js DASH_PARTS), which reads window.PLAN_REVIEW at each draw.
(() => {
  'use strict';
  // The lenses, each [the word `plan review --seat` takes, its label].
  const LENSES = [['architecture', 'Architecture & coupling'], ['security', 'Security, CSP & privacy'], ['ux', 'UX & edge cases'],
    ['scope', 'Scope & belt fit'], ['general', 'General']];
  const SEV = ['P0', 'P1', 'P2', 'P3'];
  const FILTERS = [['all', 'All'], ['open', 'Open'], ['P0', 'P0'], ['P1', 'P1']];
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
  function roundOf(p) {
    const r = obj(p) ? p.round : null;
    if (r === undefined || r === null) return { round: null, bad: '', left: 0 };
    const no = (why) => ({ round: null, bad: why, left: 0 });
    if (!obj(r) || !nat(r.round, 1) || !['running', 'done', 'failed'].includes(r.state)) return no('it has no round number or state of the shape the Board reads');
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
  // The reviewers of round r, and those that returned (ok): the denominator of each finding's consensus.
  function returned(r) {
    const rev = r.seats.filter((s) => s.role === 'reviewer');
    return { of: rev.length, ok: rev.filter((s) => s.status === 'ok').length };
  }
  // The draft's one seat state, which Start plan and Review plan both draw (the mockup's M1801-1822): the reviewers
  // ({lens, seat: {cli, model, effort, other} or null until a drawing (rowEl, armOf with keep) fills it from the
  // Reviewer role, on: false for a row turned off}) and whether the Judge runs (the Judge's seat is the draft's judge).
  function seatsOf(dr) {
    if (!obj(dr.seats)) dr.seats = { reviewers: [{ lens: LENSES[0][0], seat: null, on: true }], judge: true };
    return dr.seats;
  }
  const liveOf = (sv) => sv.reviewers.filter((r) => r.on !== false);  // the rows a review runs
  // The draft's review of plan id: the round the dispositions are of (roundFor), the dispositions made and not sent (by
  // finding id: {state, reason, over: the finding's write it was made over, writeOf}), the finding whose Decline form
  // is open, its reason typed, why it was not kept, and the filter. Its seats are the draft's (seatsOf).
  function stateOf(dr, id) {
    if (!obj(dr.rev)) dr.rev = {};
    if (!dr.rev[id]) dr.rev[id] = { round: null, disp: {}, declining: '', reason: '', why: '', filter: 'all' };
    return dr.rev[id];
  }
  // The draft's dispositions held to round n (null: no round): a new round numbers its findings from F1 again, so what
  // was done to F1 of another round (a disposition, an open Decline form, its reason) is dropped, not carried over.
  function roundFor(st, n) {
    if (st.round === n) return;
    Object.assign(st, { round: n, disp: {}, declining: '', reason: '', why: '' });
  }
  const addSeat = (st, max) => {
    if (st.reviewers.length >= max) return false;
    st.reviewers.push({ lens: LENSES[st.reviewers.length % LENSES.length][0], seat: null, on: true });
    return true;
  };
  const dropSeat = (st, k) => { if (st.reviewers.length <= 1 || k < 0 || k >= st.reviewers.length) return false; st.reviewers.splice(k, 1); return true; };
  // The write of finding f as the Board read it: its count of dispositions written (decided) with the disposition it
  // holds; undefined for a finding no one has decided yet. A draft keeps the one it was made over (over).
  const writeOf = (f) => (f.decided || f.disposition ? JSON.stringify([f.decided || 0, f.disposition && f.disposition.state, f.disposition && f.disposition.reason]) : undefined);
  // The draft's own disposition of finding f, not sent yet, or null: it counts only while f is still at the write it
  // was made over, so a draft never shows over, or replaces, a disposition another tab wrote since (the same one
  // written again included, which only decided tells apart). Send dispositions gives f.decided to `plan decide
  // --decided`, which refuses it on the same rule when the Board's read is old.
  const unsentOf = (st, f) => { const x = st.disp[f.id]; return x && x.over === writeOf(f) ? x : null; };
  // Finding f's disposition: the draft's, else the record's; null while it is open (reopened and not sent too).
  const dispOf = (st, f) => { const d = unsentOf(st, f) || f.disposition; return d && d.state !== 'open' ? d : null; };
  // The id of the finding of round r other than f that the draft or the record holds accepted, or '': `plan decide`
  // marks the round stale on its first accept (prvdecide(), lib/planreview.sh) and then refuses any more, so a round
  // takes one accept.
  const acceptOf = (st, r, f) => ((r ? r.findings : []).find((g) => g.id !== f.id && (dispOf(st, g) || {}).state === 'accept') || { id: '' }).id;
  // Disposition how (accept, defer, decline or open) of finding f of round r in the draft; a decline needs a reason
  // with some text, and an accept no other finding of r accepted (acceptOf). Returns why it was not kept, or ''. Open
  // drops the draft's own; of a recorded disposition, it keeps an open to send (`plan decide ... open`), after which
  // another disposition may replace the recorded one. None is kept while Send dispositions runs (sending: the page's
  // busy): an accept it sends marks the round stale, so a mark made meanwhile could not be sent.
  function dispose(st, f, how, reason, r, sending) {
    if (sending) return `Send dispositions is running: mark ${f.id} once it ends.`;
    if (how === 'open') {
      if (f.disposition) st.disp[f.id] = { state: 'open', reason: '', over: writeOf(f) }; else delete st.disp[f.id];
      return '';
    }
    if (!Object.hasOwn(WORDS, how)) return `No disposition ${how}.`;
    if (f.disposition && !unsentOf(st, f)) return `${f.id} is ${WORDS[f.disposition.state]} already: Reopen it first.`;
    const why = String(reason || '').trim();
    if (how === 'decline' && !why) return `Write the reason first: ${f.id} is declined only with a recorded reason.`;
    const other = how === 'accept' ? acceptOf(st, r, f) : '';
    if (other) return `${other} is accepted already: a round takes one accept, as an accept marks the review stale. Reopen ${other} first.`;
    st.disp[f.id] = { state: how, reason: how === 'decline' ? why : '', over: writeOf(f) };
    return '';
  }
  // Why the review is stale, or '': the round's own, a done round that the plan record's saved (`plan list`'s, whose
  // review is true only while the round's artifactManifestSha is the plan's now, plansaved() in lib/planrun.sh, as the
  // filing gate prvgate() in lib/planreview.sh reads it) does not count (a decision or mockup changed; a turn of talk
  // alone, which raises planRev, does not), a finding accepted on the Board (the plan must change and be reviewed
  // again, as `plan decide` marks it), or a decision changed in stage 2.
  function staleOf(st, r, decStale, saved) {
    if (r && r.stale) return r.staleWhy || 'the plan changed since this review';
    if (r && r.state === 'done' && !(obj(saved) && saved.review === true)) return `the decisions or mockups changed after review round ${r.n}`;
    const acc = r ? r.findings.filter((f) => { const d = dispOf(st, f); return d && d.state === 'accept'; }) : [];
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
  // The body of POST api/plans/<id>/review: each reviewer that is on (liveOf) with its seat (seats, in that order) and
  // lens a --seat, the Judge's seat (null: none) the --judge; an OpenCode model as opencode:<provider>/<model>
  // (CT_SHELL.sentModel(), parts/ct-shell-rules.js).
  function reviewBody(st, seats, judge) {
    const one = (s) => ({ cli: s.cli, model: window.CT_SHELL.sentModel(s.cli, s.model), effort: s.effort });
    return Object.assign({ seats: liveOf(st).map((r, i) => Object.assign(one(seats[i]), { lens: r.lens })) }, judge ? { judge: one(judge) } : {});
  }
  // The dispositions of round r made on the Board and not recorded, each {id, how, round, decided, reason?} for `plan
  // decide` (round: r's number, so `plan decide` refuses it once another round is the latest, whose same id is another
  // finding; decided: the finding's count the draft was made over, unsentOf, so `plan decide` refuses it once another
  // disposition was written since): the reopens, declines and defers first, then the accepts, as an accept marks the
  // round stale and `plan decide` then takes no more. An open of a finding the record holds open is nothing to send.
  function dispositions(st, r) {
    const out = (r ? r.findings : []).map((f) => [f, unsentOf(st, f)]).filter(([f, d]) => d && (d.state !== 'open' || f.disposition)).map(([f, d]) =>
      Object.assign({ id: f.id, how: d.state, round: r.n, decided: f.decided }, d.state === 'decline' ? { reason: d.reason } : {}));
    return out.filter((d) => d.how !== 'accept').concat(out.filter((d) => d.how === 'accept'));
  }
  const btn = (h, label, cls, id, fn, off = false) => {
    const b = h('button', cls, label);
    b.type = 'button'; b.id = id; b.disabled = off;
    b.addEventListener('click', fn);
    return b;
  };
  // Stage 4 drawn from api: {plan, dr, busy, seat(holder, prop, role) (the page's seatFor: {seat, cannot} or null when
  // the Rules role names no models), seatEl(h, ctx, key, name, holder, prop, role) (its seat menus), paint(),
  // review(body, label) (`plan review` armed in the bar), send(list, done) (each disposition recorded, then done(ids
  // recorded)), decision(id), pin(pin) (a move to stage 2 or 3)} (plan-page.js's).
  function el(h, ctx, api) {
    const sec = h('section', 'plan-stage plan-review'), st = stateOf(api.dr, api.plan.id), got = roundOf(api.plan), r = got.round;
    roundFor(st, r ? r.n : null);
    const D = window.PLAN_DEC, decStale = D.stateOf(api.dr, api.plan.id).stale, why = staleOf(st, r, decStale, api.plan.saved);
    sec.dataset.stage = '4';
    sec.append(h('h3', 'board-head', '4. Review plan'), h('p', 'board-from', 'Blind read-only reviewers, each with a lens, then a Judge who is not one of them.'));
    sec.append(seatsEl(h, ctx, api, seatsOf(api.dr)));
    if (got.bad) sec.append(h('p', 'board-from', `The latest review round could not be read: ${got.bad}.`));
    if (!r) { if (!got.bad) sec.append(h('p', 'board-from', 'The plan has no review yet. Pick the seats above and press Review plan.')); return sec; }
    sec.append(roundEl(h, ctx, r, why));
    if (r.state !== 'done') return sec;
    if (got.left) sec.append(h('p', 'board-from', `${got.left} finding${got.left === 1 ? '' : 's'} of the round could not be read, so ${got.left === 1 ? 'it is' : 'they are'} not shown.`));
    const M = window.PLAN_MOCKUP, n = returned(r), decs = D.decisionsOf(api.plan), decIds = decs.list.map((d) => d.id);
    const pins = livePins(M.stateOf(api.dr, api.plan.id).pins, M.versionsOf(api.plan).list);
    const g = h('div', 'rules-seg');
    g.setAttribute('role', 'group'); g.setAttribute('aria-label', 'Findings shown');
    FILTERS.forEach(([k, label]) => {
      const b = btn(h, k === 'all' ? `${label} (${r.findings.length})` : label, 'btn rules-tog', `plan-rv-filter-${k}`, () => { st.filter = k; api.paint(); });
      b.setAttribute('aria-pressed', String(st.filter === k));
      g.append(b);
    });
    sec.append(g);
    const shown = r.findings.filter((f) => st.filter === 'all' || (st.filter === 'open' ? !dispOf(st, f) : f.severity === st.filter));
    if (!r.findings.length) sec.append(h('p', 'board-from', 'The round has no findings.'));
    else if (!shown.length) sec.append(h('p', 'board-from', 'No finding is of this filter.'));
    shown.forEach((f) => sec.append(findingEl(h, ctx, api, st, r, f, n, linksOf(f, decIds, pins, liveNames(decs.names, r, api.plan.planRev)))));
    const list = dispositions(st, r), foot = h('div', 'plan-start-foot');
    foot.append(h('span', 'board-from', r.stale ? `The round is stale, so it takes no more dispositions: ${r.staleWhy || 'review the plan again'}.`
      : 'Send dispositions records each one on the plan with plan decide: the filing gate reads the declines and their reasons. Accepts go last, as an accept marks the review stale.'),
    btn(h, 'Send dispositions', 'btn btn-primary', 'plan-rv-send', () => api.send(list, (ids) => ids.forEach((id) => delete st.disp[id])), api.busy || !list.length || r.stale));
    sec.append(foot);
    return sec;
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
  // Reviewer row i of the draft's seats st (seatsOf), as Start plan and Review plan both draw it (M1810-1818): its
  // checkbox (on), its seat menus (api.seatEl, which gives the row its seat) and its family chip against the seat of
  // planner (CT_SHELL.planFamily).
  function rowEl(h, ctx, api, st, i, planner) {
    const rv = st.reviewers[i], on = h('input'), row = api.seatEl(h, ctx, `rv${i + 1}`, `Reviewer ${i + 1}`, rv, 'seat', 'reviewer');
    on.type = 'checkbox'; on.id = `plan-rv-on-${i + 1}`; on.checked = rv.on !== false; on.setAttribute('aria-label', `Reviewer ${i + 1} on`);
    on.addEventListener('change', () => editOf(api)(() => { rv.on = on.checked; }));
    const f = window.CT_SHELL.planFamily(planner, rv.seat), chip = ctx.chip(f.text, f.tone);
    chip.classList.add('plan-rv-family');
    row.classList.add('plan-rv-row');
    row.prepend(on);
    row.append(chip);
    return row;
  }
  // The next round's seats: each reviewer's checkbox, CLI, model, effort, family and lens (+ Add reviewer up to the
  // plan's cap, capOf, Remove down to 1), the Judge's, the two estimates apart, and Review plan.
  function seatsEl(h, ctx, api, st) {
    const box = h('div', 'plan-seats'), { max, rvs, jd, judge, cannot } = armOf(api, true);
    const est = rvs.includes(null) ? { reviewers: null, judge: null } : estimate(api.plan, rvs.map((s) => s.seat), judge);
    const edit = editOf(api);
    const top = h('div', 'plan-seat'), of = `${st.reviewers.length}/${max || '?'}`;
    top.append(h('strong', 'plan-seat-name', `Reviewers (${of})`),
      btn(h, `+ Add reviewer (${of})`, 'btn', 'plan-rv-add', () => { if (edit(() => addSeat(st, max))) quiet(`plan-rv-lens-${st.reviewers.length}`); }, st.reviewers.length >= max));
    box.append(top);
    st.reviewers.forEach((rv, i) => {
      const row = rowEl(h, ctx, api, st, i, api.plan), s = h('select', 'field board-select');
      s.id = `plan-rv-lens-${i + 1}`; s.setAttribute('aria-label', `Reviewer ${i + 1} lens`);
      LENSES.forEach(([k, label]) => { const o = h('option', null, label); o.value = k; o.selected = k === rv.lens; s.append(o); });
      s.addEventListener('change', () => edit(() => { rv.lens = s.value; }));
      row.append(s, btn(h, 'Remove', 'btn btn-quiet', `plan-rv-del-${i + 1}`, () => { if (edit(() => dropSeat(st, i))) quiet('plan-rv-add'); }, st.reviewers.length <= 1));
      box.append(row);
    });
    const lab = h('label', 'plan-seat-name'), on = h('input'), jrow = h('div', 'plan-seat');
    on.type = 'checkbox'; on.id = 'plan-rv-judge'; on.checked = Boolean(judge); on.disabled = !jd;
    on.addEventListener('change', () => edit(() => { st.judge = on.checked; }));
    lab.append(on, ' Judge');
    jrow.append(lab, h('span', 'board-from', 'Not one of the reviewers: it reads their findings with no seat named.'));
    box.append(jrow);
    if (judge) box.append(api.seatEl(h, ctx, 'rvjudge', 'Judge', api.dr, 'judge', 'judge'));
    const money = (v) => estWords(ctx, v);
    const cost = h('div', 'plan-seat'), a = h('span', 'chip chip-info', `Reviewers ${money(est.reviewers)}`), b = h('span', 'chip chip-info', `Judge ${money(est.judge)}`);
    a.id = 'plan-rv-est-reviewers'; b.id = 'plan-rv-est-judge';
    cost.append(a, b, h('span', 'board-from', est.reviewers === null || est.judge === null
      ? 'A seat on a CLI and model this host has not reviewed on yet has no estimate.' : 'Each seat at what a review seat on its CLI, model and effort has cost on this host.'));
    box.append(cost);
    const run = h('div', 'plan-start-foot');
    run.append(h('span', 'board-from', cannot || 'Review plan arms the review in the bar above; Confirm and run starts it.'),
      btn(h, 'Review plan', 'btn btn-primary', 'plan-rv-run', () => { const a = armOf(api); if (!a.cannot) api.review(a); }, api.busy || Boolean(cannot)));
    box.append(run);
    return box;
  }
  const seatWords = (s) => [s.cli, s.model, s.effort].filter(Boolean).join(' · ');
  // The latest round: its number, state, the reviewers that returned, whether it is stale, and each seat's status.
  function roundEl(h, ctx, r, why) {
    const box = h('div', 'plan-seats plan-rv-round'), top = h('div', 'plan-seat'), n = returned(r);
    const ret = ctx.chip(`${n.ok} of ${n.of} reviewer${n.of === 1 ? '' : 's'} returned`, n.ok === n.of ? 'ok' : 'warn');
    ret.id = 'plan-rv-returned';
    top.append(h('strong', null, `Review round ${r.n}`), ctx.chip(r.state, r.state === 'done' ? 'ok' : r.state === 'failed' ? 'bad' : 'info'), ret,
      ctx.chip(why ? 'Review stale' : 'Current rev', why ? 'warn' : 'ok'));
    box.append(top);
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
  // Finding f of round r as the Board's finding card, with its quotes, its consensus over the n.ok reviewers that
  // returned, the Judge's verdict, its disposition (recorded, or made here and not sent) with Reopen, or Accept, Decline
  // with reason and Defer (none on a stale round, which `plan decide` refuses: a recorded disposition has no Reopen
  // there), and its links.
  function findingEl(h, ctx, api, st, r, f, n, links) {
    const card = h('div', 'plan-rv-finding'), top = h('div', 'plan-seat'), d = dispOf(st, f), mine = unsentOf(st, f), i = r.findings.indexOf(f);
    card.dataset.finding = f.id;
    top.append(ctx.chip(f.severity, f.severity === 'P0' ? 'bad' : f.severity === 'P1' ? 'warn' : 'info'), h('strong', null, f.id),
      ctx.chip(`${f.raised === null ? 1 : f.raised} of ${n.ok} returned`, 'info'));
    if (f.quoteMatch) top.append(ctx.chip(`quote: ${f.quoteMatch}`, f.quoteMatch === 'verified' ? 'ok' : f.quoteMatch === 'none' ? 'quiet' : 'warn'));
    if (f.verdict) top.append(ctx.chip(`Judge: ${f.verdict}`, 'info'));
    card.append(top, ctx.text.findingCard(`[${f.severity}] ${f.title}${f.detail ? ` ${f.detail}` : ''}`, null, new Set(), 'plan-rv'));
    f.quotes.forEach((q) => card.append(ctx.text.fill(h('p', 'board-from plan-rv-quote'), quoteLine(q), '', new Set(), 'why')));
    if (f.judgeWhy) card.append(ctx.text.fill(h('p', 'board-from'), `Judge: ${f.judgeWhy}`, '', new Set(), 'why'));
    const row = h('div', 'plan-dec-btns');
    if (st.declining === f.id && !d) card.append(declineEl(h, api, st, f, i));
    else if (d) {
      row.append(ctx.chip(mine ? `${WORDS[d.state]}, not sent` : WORDS[d.state], d.state === 'accept' ? 'ok' : 'quiet'));
      if (d.reason) row.append(ctx.text.fill(h('span', 'board-from plan-rv-reason'), d.reason, '', new Set(), 'why'));
      if (mine || !r.stale) row.append(btn(h, 'Reopen', 'btn btn-quiet', `plan-rv-reopen-${i}`, () => { dispose(st, f, 'open', '', r, api.busy); api.paint(); quiet(`plan-rv-accept-${i}`); }, Boolean(api.busy)));
    } else {
      if (mine) row.append(ctx.chip('reopened, not sent', 'quiet'));
      if (!r.stale) {
        row.append(acceptBtn(h, api, st, r, f, i),
          btn(h, 'Decline with reason', 'btn', `plan-rv-decline-${i}`, () => { st.declining = f.id; st.reason = ''; st.why = ''; api.paint(); quiet('plan-rv-reason'); }, Boolean(api.busy)),
          btn(h, 'Defer', 'btn', `plan-rv-defer-${i}`, () => { dispose(st, f, 'defer', '', r, api.busy); api.paint(); quiet(`plan-rv-reopen-${i}`); }, Boolean(api.busy)));
      }
    }
    links.decisions.forEach((id, k) => row.append(btn(h, `Open ${id}`, 'btn btn-quiet plan-rv-link', `plan-rv-dec-${i}-${k}`, () => api.decision(id))));
    links.pins.forEach((p) => row.append(btn(h, `Open Pin #${p.num}`, 'btn btn-quiet plan-rv-link', `plan-rv-pin-${i}-${p.num}`, () => api.pin(p))));
    card.append(row);
    return card;
  }
  // Accept into plan of finding f (the i-th of round r): off, with why in its title, while another finding of r is
  // accepted (acceptOf), as a round takes one accept; off too while Send dispositions runs (api.busy), as each
  // disposition button is: an accept it sends marks the round stale, and one made meanwhile could not be sent.
  function acceptBtn(h, api, st, r, f, i) {
    const other = acceptOf(st, r, f), acc = btn(h, 'Accept into plan', 'btn', `plan-rv-accept-${i}`, () => { dispose(st, f, 'accept', '', r, api.busy); api.paint(); quiet(`plan-rv-reopen-${i}`); }, Boolean(other) || Boolean(api.busy));
    if (other) acc.title = `${other} is accepted: a round takes one accept, as an accept marks the review stale.`;
    return acc;
  }
  // The inline Decline form of finding f: its reason, Record decline (refused with no reason) and Cancel.
  function declineEl(h, api, st, f, i) {
    const box = h('div', 'mock-composer'), t = h('input', 'field');
    box.id = 'plan-rv-decline-form';
    t.type = 'text'; t.id = 'plan-rv-reason'; t.value = st.reason; t.placeholder = 'Recorded reason (needed)';
    t.setAttribute('aria-label', `Why ${f.id} is declined`);
    t.addEventListener('input', () => { st.reason = t.value; });
    const cancel = () => { st.declining = ''; st.why = ''; api.paint(); quiet(`plan-rv-decline-${i}`); };
    const save = () => {
      st.why = dispose(st, f, 'decline', st.reason, null, api.busy);
      if (!st.why) { st.declining = ''; st.reason = ''; api.paint(); quiet(`plan-rv-reopen-${i}`); return; }
      api.paint(); quiet('plan-rv-reason');
    };
    t.addEventListener('keydown', (e) => { if (e.key === 'Escape') { e.preventDefault(); cancel(); } else if (e.key === 'Enter') { e.preventDefault(); save(); } });
    box.append(t);
    if (st.why) box.append(h('p', 'board-from mock-why', st.why));
    const row = h('div', 'plan-dec-btns');
    row.append(btn(h, 'Cancel', 'btn btn-quiet', 'plan-rv-decline-cancel', cancel), btn(h, 'Record decline', 'btn btn-primary', 'plan-rv-decline-save', save, Boolean(api.busy)));
    box.append(row);
    return box;
  }
  window.PLAN_REVIEW = { capOf, LENSES, roundOf, statusOf, returned, seatsOf, stateOf, roundFor, addSeat, dropSeat, editOf, rowEl, dispOf, acceptOf, dispose, staleOf, linksOf, livePins, liveNames,
    seatUsd, estimate, estWords, reviewBody, armOf, dispositions, el };
})();
