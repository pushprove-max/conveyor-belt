// SPDX-License-Identifier: Apache-2.0
// Cost: today and the last 7 days, per card and in total, at list prices. Its part: {cards | null, cardsError,
// sessions | null, sessionsError}. cards is {todayUsd, weekUsd, perLandedUsd, landedAfter, firstGo (the share of the
// reviewed landings of the 7 days whose first review was GO, null with none), firstGoCount (how many of them were,
// null with none), firstGoOf (how many), unpricedSteps, perCard: [each
// card worked on in the 7 days, landed, blocked or still on the belt, with its todayUsd and weekUsd; a restarted card is
// one row with runs, its dollars every run's] | null when the
// host gave no such rows, todayLeftOut, weekLeftOut, perLandedLeftOut, todayEstimate, weekEstimate, perLandedEstimate
// (the priced steps of each figure priced as an estimate: the figure, and a card row's, then has `~`; a pick row's
// estimate the same), unpriced: [{repo, card, issue, step, time, why}],
// picks: [the rule Pick settings' cards, one row a group and builder choice: {repo, group, model, effort, cards, landed,
// usd (null when a step has no price), firstTry, reviews, open}] | null, replays: [each project whose engine
// runs the judge replay study: {repo, repoUrl (its repository's https address, else null), last: its last replay (null
// when none ran; each of its differ with url, its issue's address, else null), judge: its judge seat's settings}]};
// sessions counts requests on the Board machine ({machine, todayRequests, todayUsd, todayComplete, weekUsd, unpricedRequests}).
// The three card figures are the priced steps' dollars,
// and the steps they leave out are listed with why; a host from before that gives null for a figure with an
// unpriced step, shown as "not priced". A card's own sum with an unpriced step in it is null, never a part sum.
// Why a step has no price, in words: Claude Code's name for a message it wrote itself, with no model run
// ("<synthetic>"), is said as that.
const unpricedWhy = (why) => (typeof why === 'string' && why ? why.replace(/<synthetic>/g, 'none (a message Claude Code wrote itself)') : 'no reason given');
// The judge replay study, beside the pick table: a project's last replay (how often the replay judge agreed with the
// recorded rulings, each finding where it differs, its cost against the recorded judge's), and Estimate, then Run, on
// one of the models the project's judge seat takes. Estimate asks the build machine for the cost and calls no model;
// Run costs money, so it takes a second click (ctx.twice). What was picked, the estimate and the answer stay through
// a redraw (REPLAY, by project).
const REPLAY = new Map();
const replayCost = (ctx, v) => (typeof v === 'number' ? ctx.money(v) : 'unknown: a call has no price');
function replayEfforts(j, model) {
  const bare = String(model).replace(/^opencode:/, '');
  const models = j.models && typeof j.models === 'object' ? j.models : {};
  const cli = Object.keys(models).find((k) => Array.isArray(models[k]) && models[k].includes(bare));
  const e = cli && j.clis && j.clis[cli] ? j.clis[cli].efforts : null;
  return Array.isArray(e) ? e.filter((x) => typeof x === 'string') : [];
}
function replayFigures(x) {
  const priced = Number.isFinite(x.usd) && Number.isFinite(x.recordedUsd);
  return {
    agreement: x.findings > 0 && Number.isInteger(x.agree) ? Math.round(100 * x.agree / x.findings) : null,
    change: priced && x.recordedUsd > 0 ? Math.round(100 * (x.usd - x.recordedUsd) / x.recordedUsd) : null,
    scale: priced ? Math.max(x.usd, x.recordedUsd) : 0,
  };
}
function replayBox(r, ctx) {
  const h = ctx.h, box = h('div', 'replay'), x = r.last, s = REPLAY.get(r.repo) || {};
  REPLAY.set(r.repo, s);
  box.dataset.repo = r.repo; box.dataset.key = `replay:${r.repo}`;
  const head = h('h3', 'group-title');
  const title = h('span', null, 'Judge replay ');
  title.append(ctx.tag(r.repo));
  head.append(title);
  const controls = h('div', 'replay-controls');
  box.append(head, controls);
  if (x && typeof x === 'object') {
    const { agreement, change, scale } = replayFigures(x);
    head.append(h('span', 'tile-sub', `Last run: ${[ctx.modelName(x.model), x.effort, ctx.when(x.time), `${x.reviews} reviews`].filter(Boolean).join(' · ')}`));
    const results = h('div', 'replay-results'), match = h('div', 'replay-match'), prices = h('div', 'replay-prices');
    if (agreement !== null) {
      const ring = h('span', 'replay-ring');
      ring.style.setProperty('--agreement', agreement + '%');
      match.append(ring);
    }
    const detail = h('div');
    detail.append(h('strong', null, agreement === null ? 'No agreement figure' : `${agreement}% agreement (${x.agree} / ${x.findings} rulings)`),
      h('div', 'tile-sub', `${x.unanswered} unanswered · ${x.skipped} reviews left out`));
    match.append(detail);
    const title = h('div', 'ct-between');
    title.append(h('strong', null, 'Replay cost'));
    if (change !== null) title.append(ctx.chip(`${change > 0 ? '+' : ''}${change}%`, change > 0 ? 'warn' : 'ok'));
    prices.append(title);
    for (const [label, usd] of [['Recorded', x.recordedUsd], ['Replay', x.usd]]) {
      const row = h('div', 'replay-price');
      row.append(h('span', null, label));
      if (scale) row.append(ctx.text.factBar(usd / scale, replayCost(ctx, usd)));
      row.append(h('strong', 'ct-mono', replayCost(ctx, usd)));
      prices.append(row);
    }
    results.append(match, prices);
    box.append(results);
    // Why reviews were left out: the engine's reason, in the Board's reason block (data-by code, as a reason the
    // engine gives).
    if (x.skipped) {
      const why = ctx.text.judgeWhy('Left out', `${x.skipped === 1 ? '1 review was left out: it had' : `${x.skipped} reviews were left out: they had`} no diff, or not the diff that ${x.skipped === 1 ? 'its' : 'their'} judge read.`, null, new Set());
      why.classList.add('replay-skipped');
      why.dataset.by = 'code';
      box.append(why);
    }
    if (Array.isArray(x.differ) && x.differ.length) {
      const ul = h('ul', 'rows compact replay-differ');
      x.differ.forEach((d) => {
        // A finding where the two differ: its issue as a link chip (to its url, the snapshot's), then each ruling as a
        // chip under its judge's name; the replay judge's reason stays a sentence, in the Board's reason block.
        const li = h('li', 'row'), main = h('div', 'row-main'), meta = h('p', 'row-meta fact-row');
        main.append(ctx.text.named('issue', `#${d.issue}`, d.url), ctx.text.fill(h('span', 'replay-finding'), String(d.finding), null, new Set(), 'replay'));
        meta.append(h('span', 'stat-label', 'The recorded judge'), ctx.chip(String(d.recorded), 'quiet'), h('span', 'stat-label', 'The replay'), ctx.chip(String(d.replay), 'info'));
        li.append(main, meta);
        if (typeof d.reason === 'string' && d.reason.trim()) li.append(ctx.text.judgeWhy('The replay judge\'s reason', d.reason, r.repoUrl, new Set()));
        ul.append(li);
      });
      box.append(ul);
    }
  } else head.append(h('span', 'tile-sub', 'No replay has run.'));
  const j = r.judge && typeof r.judge === 'object' ? r.judge : null;
  const choices = j && Array.isArray(j.choices) ? j.choices.filter((m) => typeof m === 'string') : [];
  if (!choices.length) { controls.append(h('p', 'foot', 'No judge model is available, so no replay can run.')); return box; }
  if (!choices.includes(s.model)) s.model = choices[0];
  const efforts = replayEfforts(j, s.model);
  if (!efforts.includes(s.effort)) s.effort = efforts.includes('medium') ? 'medium' : efforts[0] || '';
  const opt = (v, text) => { const o = h('option', null, text); o.value = v; return o; };
  const m = h('select', 'field board-select'), e = h('select', 'field board-select');
  m.dataset.act = 'replay-model'; e.dataset.act = 'replay-effort';
  m.setAttribute('aria-label', `The model of the replay judge of ${r.repo}`); e.setAttribute('aria-label', `The effort of the replay judge of ${r.repo}`);
  m.append(...choices.map((c) => opt(c, `Replay judge: ${ctx.modelName(c)}`)));
  e.append(...efforts.map((c) => opt(c, `Effort: ${c}`)));
  m.value = s.model; e.value = s.effort; e.hidden = !efforts.length;
  m.addEventListener('change', () => { s.model = m.value; s.estimate = null; ctx.redraw(); });
  e.addEventListener('change', () => { s.effort = e.value; s.estimate = null; ctx.redraw(); });
  const args = () => [s.model].concat(s.effort ? [s.effort] : []);
  const btn = (text, act) => { const b = h('button', 'btn btn-quiet', text); b.type = 'button'; b.dataset.act = act; b.disabled = !!s.busy; return b; };
  const ask = (more, done, fbSpec) => {
    const af = window.ACT_FEEDBACK;
    const [running, doneText] = af ? af.verbs('replay', more) : ['', ''];
    const fb = fbSpec && af ? af.start({
      key: fbSpec.focus, focus: fbSpec.focus, btn: fbSpec.btn && fbSpec.btn.isConnected ? fbSpec.btn : null,
      repo: r.repo, page: 'Cost', dest: 'telemetry', sub: 'cost', multiRepo: true,
      running, done: doneText, showToast: Boolean(fbSpec.showToast),
      onDraw: ctx.redraw, onRetry: () => ask(more, done, { ...fbSpec, btn: null }),
    }) : null;
    s.busy = true; s.said = ''; ctx.redraw();
    ctx.post('control', { action: 'replay', args: args().concat(more), repo: r.repo })
      .then((res) => window.DASH_APP.textOrStatus(res).then((t) => done(res.ok, String(t).trim(), undefined, fb)), (e) => done(false, window.DASH_APP.NO_ANSWER, e?.localError, fb))
      .then(() => { s.busy = false; ctx.redraw(); });
  };
  const estKey = `cost:replay-estimate:${r.repo}`, runKey = `cost:replay-run:${r.repo}`;
  const est = btn('Estimate the cost', 'replay-estimate');
  est.dataset.focus = estKey;
  est.addEventListener('click', () => ask(['--estimate'], (ok, t, error, fb) => {
    let y = null;
    try { y = JSON.parse(t); } catch (err) { y = null; }
    s.estimate = ok && y && typeof y === 'object' && typeof y.reviews === 'number' ? y : null;
    if (s.estimate) { s.said = ''; fb?.ok({ doneText: 'Estimated' }); }
    else {
      const msg = error || `No estimate: ${t || 'the build machine gave none'}`;
      s.said = window.ACT_FEEDBACK ? '' : msg;
      fb?.fail({ reason: msg });
    }
  }, { focus: estKey, btn: est }));
  const acts = h('div', 'board-acts');
  acts.append(m, e, est);
  controls.append(acts);
  if (s.estimate && s.estimate.model === s.model && (s.estimate.effort || '') === (s.effort || '')) {
    const y = s.estimate;
    controls.append(h('p', 'foot replay-estimate', `About ${replayCost(ctx, y.usd)} to replay ${y.findings} findings of ${y.reviews} reviews: the token use of the recorded judge, at the price of this model. The recorded judge cost ${replayCost(ctx, y.recordedUsd)}.`
      + (y.skipped ? ` ${y.skipped === 1 ? '1 review is left out: it has' : `${y.skipped} reviews are left out: they have`} no diff, or not the diff that ${y.skipped === 1 ? 'its' : 'their'} judge read.` : '')));
    const run = btn('Run the replay', 'replay-run');
    run.dataset.focus = runKey;
    ctx.twice(run, 'spend', 'Click again to run the replay', () => ask([], (ok, t, error, fb) => {
      s.estimate = null;
      if (ok) {
        const msg = 'The replay started. Its result shows here when it ends.';
        s.said = '';
        fb?.ok({ doneText: 'Started', detail: msg, showToast: true });
      } else {
        const msg = error || `Not started: ${t || 'the build machine gave no reason'}`;
        s.said = window.ACT_FEEDBACK ? '' : msg;
        fb?.fail({ reason: msg });
      }
    }, { focus: runKey, btn: run, showToast: true }));
    acts.append(window.DASH_APP.update.adminOnly(run));
  }
  if (s.said) {
    const note = h('p', 'answer-note', s.said);
    note.setAttribute('aria-live', 'polite');
    controls.append(note);
  }
  return box;
}
function sessionWarnings(outside, weekOutside) {
  const warnings = [];
  if (outside?.Lanes?.partial || weekOutside?.Lanes?.partial) {
    warnings.push('The Board could not read all lane sessions. The figures include only the sessions it read.');
  }
  if (outside?.Foreman?.partial || weekOutside?.Foreman?.partial) {
    warnings.push('The Board could not read all Claude or Codex sessions. The figures include only the sessions it read.');
  }
  return warnings;
}

const HOST_COST_KINDS = ['Plans', 'Self-heals', 'Research reviews', 'Compare readings', 'Test actions'];
function sumKind(items) {
  let tok = 0, tokN = 0, tokMissing = false, usd = 0, usdN = 0, leftOut = 0, est = false, partial = false, missing = false;
  for (const r of items) {
    if (!r || typeof r !== 'object') { missing = true; partial = true; continue; }
    if (Number.isFinite(r.tokens)) { tok += r.tokens; tokN += 1; }
    else { tokMissing = true; }
    const lo = Number.isFinite(r.leftOut) && r.leftOut > 0 ? r.leftOut : 0;
    if (Number.isFinite(r.usd)) { usd += r.usd; usdN += 1; }
    else if (!lo && !r.missing) { leftOut += 1; }
    leftOut += lo;
    if (r.estimate) est = true;
    if (r.partial) partial = true;
  }
  return {
    tokens: tokN || !(missing || tokMissing) ? tok : null,
    usd: usdN || !(leftOut || missing) ? usd : null,
    estimate: est,
    leftOut,
    partial,
    missing,
  };
}

function sessionCosts(cards, sessions, only) {
  const byRepo = only ? sessions.totals?.byRepo?.[only] : null;
  const pickTot = (win) => (only ? byRepo?.[win] : sessions.totals?.[win]) || null;
  const buildFromTotals = (t, w) => {
    const wMap = new Map((w?.parts || []).map((p) => [p.name, p]));
    const rows = (t.parts || []).map((p) => [p.name === 'Cards' ? 'Cards only' : p.name, {
      tokens: p.tokens, usd: p.usd, estimate: Boolean(p.estimate), leftOut: p.leftOut || 0,
      partial: Boolean(p.partial), missing: Boolean(p.missing),
      week: wMap.has(p.name) ? {
        tokens: wMap.get(p.name).tokens, usd: wMap.get(p.name).usd, estimate: Boolean(wMap.get(p.name).estimate),
        leftOut: wMap.get(p.name).leftOut || 0, partial: Boolean(wMap.get(p.name).partial), missing: Boolean(wMap.get(p.name).missing),
      } : null,
    }]);
    rows.push(['Cards and outside sessions', {
      tokens: t.tokens, usd: t.usd, estimate: Boolean(t.estimate), leftOut: t.leftOut || 0,
      partial: Boolean(t.partial), missing: false,
      week: w ? {
        tokens: w.tokens, usd: w.usd, estimate: Boolean(w.estimate),
        leftOut: w.leftOut || 0, partial: Boolean(w.partial), missing: false,
      } : null,
    }]);
    return rows;
  };
  const totT = pickTot('today'), totW = pickTot('week');
  if (totT) return buildFromTotals(totT, totW);

  const outsideT = (only ? sessions.outsideByRepo?.[only]?.today : sessions.outside) || {};
  const outsideW = (only ? sessions.outsideByRepo?.[only]?.week : sessions.outsideWeek) || null;
  const cardT = {
    tokens: cards?.todayTokens, usd: cards?.todayUsd, estimate: cards?.todayEstimate > 0,
    leftOut: Number.isFinite(cards?.todayLeftOut) ? cards.todayLeftOut : 0, partial: false, missing: false,
    week: outsideW ? {
      tokens: cards?.weekTokens, usd: cards?.weekUsd, estimate: cards?.weekEstimate > 0,
      leftOut: Number.isFinite(cards?.weekLeftOut) ? cards.weekLeftOut : 0, partial: false, missing: false,
    } : null,
  };
  const rows = [['Cards only', cardT]];
  for (const [name, row] of Object.entries(outsideT)) {
    const t = sumKind([row]);
    rows.push([name, { ...t, week: outsideW ? sumKind([outsideW[name]]) : null }]);
  }
  const bcT = only ? [sessions.buildCostsByRepo?.[only]?.today] : (sessions.buildCosts || []);
  const bcW = only ? [sessions.buildCostsByRepo?.[only]?.week] : (sessions.buildCostsWeek || []);
  for (const name of HOST_COST_KINDS) {
    const t = sumKind(bcT.map((c) => c?.[name]));
    rows.push([name, { ...t, week: outsideW ? sumKind(bcW.map((c) => c?.[name])) : null }]);
  }
  const allT = sumKind(rows.map(([, r]) => r));
  const allW = outsideW ? sumKind(rows.map(([, r]) => r.week)) : null;
  return [...rows, ['Cards and outside sessions', { ...allT, week: allW }]];
}
function sessionToday(s) {
  if (!Number.isInteger(s.todayRequests) || s.todayRequests < 0) return 'The Board could not read today’s request count.';
  if (!s.todayRequests) return s.todayComplete ? '' : 'The Board could not read every request today.';
  return s.machine ? `Every session on ${s.machine} today` : 'Session cost today (machine name missing)';
}
function costChip(state) {
  const chips = { 'on the belt': ['On the belt', 'info'], landed: ['Landed', 'ok'], closed: ['Already fixed', 'quiet'], blocked: ['Blocked', 'bad'], retried: ['Retried', 'warn'] };
  return Object.hasOwn(chips, state) ? chips[state] : [String(state || 'Unknown'), 'quiet'];
}
function noRetryShare({ landed, firstTry }) {
  if (!landed) return null;
  return [`${Math.round(100 * firstTry / landed)}%`, firstTry === landed ? 'ok' : firstTry ? 'info' : 'warn'];
}
window.DASH_APP.panel({
  id: 'cost',
  title: 'Cost',
  // One column wide, so on a wide screen it fills the right column under Lanes, which ended a third of the way down
  // the page with the left column running on.
  size: 'small',
  tab: 'overview',
  order: 10,
  closed: true,
  help: [['[data-figure="week"]', 'beforeend', 'Dollars at list prices. ~ marks an estimate.']],
  projects: true,  // filtered to one project, its cards and its own figures (cards' byRepo); the sessions stay the machine's
  // The figures always show; the rows are the lists under them (the steps not priced, the cost per card).
  rows: 5, // the step of its per-card table (ctx.more)
  rowSelector: '.rows > li, .per-card > tbody > tr', // a row: a step not priced, or a card of the per-card table
  // The live part holds the newest card rows and unpriced steps the snapshot keeps; the others of the same day come
  // from the history.
  older(d, o) {
    if (!d.cards || !o.cards || o.cards.day !== d.cards.day) return d;
    const joined = window.DASH_APP.joined;
    return Object.assign({}, d, { cards: Object.assign({}, d.cards, {
      perCard: joined(d.cards.perCard, o.cards.perCard, (x) => `${x.repo}/${x.card}`),
      unpriced: joined(d.cards.unpriced, o.cards.unpriced, (x) => `${x.repo}/${x.card}/${x.step}/${x.time}`),
    }) });
  },
  isEmpty(d) {
    // Empty only when both readings came back and both say nothing was spent: a reading that failed is said, by
    // render, never passed off as "no spend".
    const none = (s) => Boolean(s) && s.todayUsd === 0 && s.weekUsd === 0;
    return !d.sessions?.outside && none(d.cards) && Boolean(d.cards.perCard) && d.cards.perCard.length === 0 && none(d.sessions)
      && !sessionToday(d.sessions);
  },
  empty(el, ctx) { el.append(ctx.state('empty', 'No spend in the last 7 days', 'Card costs show here as soon as a card runs.')); },
  error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read Cost', message)); },
  render(el, d, ctx) {
    const h = ctx.h, out = [];
    // est: how many of the figure's priced steps are priced as an estimate (the figure then has `~`).
    const figure = (key, label, value, est, title) => {
      const f = h('div', 'figure');
      f.dataset.figure = key;
      if (title) f.title = title;
      f.append(ctx.number(key, value, (v) => ctx.money(v, est > 0)), h('span', 'figure-label', label));
      return f;
    };
    const only = typeof ctx.only === 'function' ? ctx.only() : null;
    const totScope = d.sessions?.totals ? (only ? d.sessions.totals.byRepo?.[only] : d.sessions.totals) : null;
    const splitOf = (tot) => tot && window.DASH_APP.costSplitText ? window.DASH_APP.costSplitText(tot.parts, ctx) : null;
    const today = h('div', 'tile-sub session-spend'), week = h('div', 'tile-sub');
    if (d.sessions) {
      const s = d.sessions, label = sessionToday(s);
      if (label) today.append(label);
      if (s.todayRequests > 0) today.append(': ', ctx.money(s.todayUsd), s.todayComplete ? '' : ' (the Board did not read every request)');
      week.append(`Limit week: ${ctx.money(s.weekUsd)}`, s.unpricedRequests > 0 ? ' (partial, some requests have no price)' : '');
    }
    if (d.cards) {
      const c = d.cards, figures = h('div', 'figures');
      const tTot = totScope?.today || null, wTot = totScope?.week || null;
      const daily = figure('today', tTot ? 'Cost today' : 'Cost of cards today',
        tTot ? tTot.usd : c.todayUsd, tTot ? tTot.estimate : c.todayEstimate, splitOf(tTot));
      const weekly = figure('week', wTot ? 'Cost, last 7 days' : 'Cost of cards, last 7 days',
        wTot ? wTot.usd : c.weekUsd, wTot ? wTot.estimate : c.weekEstimate, splitOf(wTot));
      const per = figure('per', 'Cost per landed card (7 days)', c.perLandedUsd, c.perLandedEstimate);
      if (today.hasChildNodes()) daily.append(today);
      if (week.hasChildNodes()) weekly.append(week);
      figures.append(daily, weekly, per);
      out.push(figures);
      const summary = h('div', 'cost-summary');
      out.push(summary);
      const counts = Object.entries(c.landedAfter || {});
      if (counts.length) per.append(h('span', 'tile-sub', `${counts.reduce((sum, [, n]) => sum + n, 0)} landed`
        + (c.perLandedLeftOut ? ` · ${c.perLandedLeftOut} unpriced ${c.perLandedLeftOut === 1 ? 'step' : 'steps'} left out` : '')));
      const after = counts.filter(([, n]) => n > 0)
        .map(([k, n]) => ctx.text.count(n, k === 'more' ? 'More than 3 reviews' : `After ${k} ${k === '1' ? 'review' : 'reviews'}`,
          { 1: 'ok', 2: 'info', 3: 'warn' }[k]));
      const landed = h('p', after.length ? 'foot fact-row landed-after' : 'foot', after.length ? null : 'No card landed in the last 7 days.');
      if (after.length) landed.append(h('span', 'stat-label', 'Landed in the last 7 days (by review count)'), ...after);
      summary.append(landed);
      // firstGoCount: how many of the reviewed landings (firstGoOf of them) had a first review of GO; not shown with none.
      // The percent is from the whole count, never from the share firstGo, which is to 3 places (125 of 1004 is 0.125,
      // which is 13%, not the 12% of the count), and in whole numbers: 0.145 * 100 is below 14.5 in floating point,
      // where 29 * 100 / 200 is 14.5.
      if (Number.isInteger(c.firstGoCount) && c.firstGoOf > 0) {
        const p = h('div', 'figure');
        p.dataset.figure = 'firstGo';
        p.append(h('span', 'figure-label', 'First review GO'),
          h('span', 'num', `${Math.round((c.firstGoCount * 100) / c.firstGoOf)}%`),
          h('span', 'tile-sub', `of ${c.firstGoOf} reviewed ${c.firstGoOf === 1 ? 'card' : 'cards'} that landed in the last 7 days.`));
        figures.append(p);
      }
      if (c.unpricedSteps && Array.isArray(c.unpriced)) {
        // The figures are the priced steps' dollars; the steps left out are named, each with why.
        const left = [['Today', c.todayLeftOut], ['In 7 days', c.weekLeftOut], ['Per landed card', c.perLandedLeftOut]]
          .filter(([, n]) => Number.isInteger(n)).map(([k, n]) => ctx.chip(`${k}: ${n}`, n ? 'warn' : 'quiet'));
        const unpriced = h('section', 'cost-unpriced');
        const heading = h('h3', 'group-title', 'Unpriced steps (left out of totals)');
        heading.append(ctx.chip(`${c.unpricedSteps} in 7 days`, 'warn'));
        unpriced.append(heading);
        if (left.length) { const row = h('p', 'fact-row unpriced-left'); row.append(...left); unpriced.append(row); }
        const ul = h('ul', 'rows compact');
        ul.dataset.key = 'unpriced';
        c.unpriced.forEach((x) => {
          const li = h('li', 'row'), head = h('div', 'row-main');
          li.dataset.key = `${x.repo}/${x.card}/${x.step}/${x.time}`;
          head.append(ctx.tag(x.repo), ctx.issueLink(x), h('span', 'title', `${x.step} at ${ctx.when(x.time)}`), h('span', 'unknown', unpricedWhy(x.why)));
          li.append(head);
          ul.append(li);
        });
        unpriced.append(ul);
        summary.append(unpriced);
      } else if (c.unpricedSteps) out.push(h('p', 'warn-note', `${c.unpricedSteps} ${c.unpricedSteps === 1 ? 'step has' : 'steps have'} no price, so the Board does not show a total that includes one.`));
      if (!c.perCard) out.push(h('p', 'warn-note', `${ctx.machine === 'the build machine' ? 'The build machine' : 'Conveyor'} did not give costs per card.`));
      else if (c.perCard.length) {
        // The rows are kept by project and card (ctx.list): a new part keeps the row of each card it still has, with its
        // focus, and draws again only a card that changed (every card when the panel is drawn whole, ctx.whole).
        // A table, a row a card: the card, its status, its runs (every card's count, 1 too), its dollars today and in
        // the 7 days.
        const COLS = ['Card', 'Status', 'Runs', 'Today', '7 days'];
        const section = el.querySelector('.card-costs') || h('section', 'cost-section card-costs');
        const tbl = section.querySelector('table.per-card') || (() => {
          const t = h('table', 'per-card metrics-table'), top = h('tr'), thead = h('thead');
          COLS.forEach((x) => top.append(h('th', null, x)));
          thead.append(top); t.append(thead, h('tbody'));
          return t;
        })();
        const body = tbl.tBodies[0];
        const fill = (tr, x) => {
          const json = JSON.stringify(x);
          if (tr.json === json && !ctx.whole) return;
          tr.json = json;
          const cell = (i, ...v) => { const td = h('td', i > 1 ? 'num' : null); td.dataset.label = COLS[i]; td.append(...v); return td; };
          const card = h('div', 'row-main');
          card.append(ctx.tag(x.repo), ctx.issueLink(x), h('span', 'title', x.title || 'untitled'));
          const chip = costChip(x.state);
          // A restarted card is one row: its dollars are every run's.
          const runs = typeof x.runs === 'number' && Number.isFinite(x.runs) ? String(x.runs) : '—';
          const runsCell = cell(2, runs);
          if (runs === '—') runsCell.classList.add('unknown');
          // In place (#1940, ctx.patch): the row's cells, title and link stay the nodes they are, with the new text.
          ctx.patch(tr, [cell(0, card), cell(1, ctx.chip(chip[0], chip[1])), runsCell,
            cell(3, ctx.money(x.todayUsd, x.todayEstimate > 0)), cell(4, ctx.money(x.weekUsd, x.weekEstimate > 0))]);
        };
        // The costliest in the 7 days first; one not priced last. Sorted by project, the costliest first in each project.
        const usd = (x) => (typeof x.weekUsd === 'number' && Number.isFinite(x.weekUsd) ? x.weekUsd : -Infinity);
        const apart = ctx.sorted();
        const byCost = c.perCard.slice().sort((a, b) => (apart && a.repo !== b.repo ? (a.repo < b.repo ? -1 : 1) : usd(b) - usd(a)));
        const heading = h('h3', 'group-title', 'Per card, last 7 days (costliest first)');
        const shown = section.querySelector('.tile-sub') || h('span', 'tile-sub');
        const more = ctx.more('per-card', byCost, (xs) => {
          ctx.setText(shown, `Showing ${xs.length} of ${byCost.length}`);
          ctx.list(body, xs, (x) => `${x.repo}/${x.card}`, () => h('tr', 'row'), fill);
        }, undefined, section.querySelector('.show-more[data-list="cost:per-card"]'));
        if (!section.childElementCount) {
          heading.append(shown);
          section.append(heading, tbl, more);
        }
        out.push(section);
      }
      // The rule Pick settings: one row a group and builder choice, of every card it picked. The spend is every step of
      // those cards and of the earlier blocked, stopped and retried cards of their issues, over the cards that landed; one step with no price makes it unknown.
      if (Array.isArray(c.picks) && c.picks.length) {
        const t = h('table', 'tests-table picks'), head = h('tr');
        ['Project', 'Group', 'Builder & effort', 'Cards', 'Still open', 'Spend per landed card', 'Landed with no retry', 'Rounds']
          .forEach((x) => head.append(h('th', null, x)));
        t.append(head);
        const { cliOf } = window.DASH_APP.use('seat-menus');
        c.picks.forEach((x) => {
          const tr = h('tr');
          // Keyed by its project, group and builder: the panel is drawn in place (ctx.patch), each row the node it is.
          tr.dataset.group = x.group; tr.dataset.key = `pick:${x.repo}|${x.group}|${x.model}|${x.effort || ''}`;
          const spend = x.usd === null ? 'unknown: a step has no price' : x.landed > 0 ? ctx.money(x.usd / x.landed, x.estimate > 0) : 'none landed';
          const model = x.model ? ctx.metaPills({ parts: [{ model: x.model, effort: x.effort, cli: cliOf(null, x.model) }] }) : ctx.modelName(x.model);
          const rate = noRetryShare(x);
          const share = rate ? ctx.chip(...rate) : 'none landed';
          [x.repo, x.group, model, x.cards, x.open, spend, share, x.landed > 0 ? (x.reviews / x.landed).toFixed(1) : 'none landed']
            .forEach((v, i) => { const td = h('td', i >= 3 ? 'num' : null); td.append(v); tr.append(td); });
          t.append(tr);
        });
        const wrap = h('div', 'tests-scroll'); // one column wide: the table scrolls across
        wrap.append(t);
        const section = h('section', 'cost-section'), heading = h('h3', 'group-title', 'Cost by card group and builder model');
        heading.append(h('span', 'tile-sub', 'Last 7 days'));
        section.append(heading, wrap);
        out.push(section);
      }
      if (Array.isArray(c.replays)) c.replays.forEach((r) => { if (r && typeof r.repo === 'string') out.push(replayBox(r, ctx)); });
    } else out.push(ctx.unread(`The Board could not read the card costs, so it shows none. ${ctx.retry}`, d.cardsError), ctx.restartButton());
    if (d.sessions) {
      const s = d.sessions;
      if (!d.cards) {
        if (today.hasChildNodes()) out.push(today);
        week.dataset.figure = 'week';
        out.push(week);
      }
      if (s.outside) {
        const costs = sessionCosts(d.cards, s, only);
        const hasWeek = costs.some(([, row]) => Boolean(row.week));
        const table = h('table', 'tests-table'), head = h('tr');
        const cols = hasWeek ? ['Kind', 'Today tokens', 'Today cost', '7 days tokens', '7 days cost'] : ['Today', 'Tokens', 'Cost'];
        for (const name of cols) head.append(h('th', null, name));
        table.append(head);
        const costCell = (row) => {
          const td = h('td');
          td.append(Number.isFinite(row.usd) ? ctx.money(row.usd, row.estimate) : 'no price');
          if (row.leftOut > 0) td.append(' ', ctx.chip(`${row.leftOut} no price`, 'warn'));
          return td;
        };
        for (const [name, row] of costs) {
          const tr = h('tr');
          tr.append(h('th', null, name), h('td', null, Number.isFinite(row.tokens) ? row.tokens.toLocaleString() : 'unknown'), costCell(row));
          if (hasWeek) {
            const w = row.week || {};
            tr.append(h('td', null, Number.isFinite(w.tokens) ? w.tokens.toLocaleString() : 'unknown'), costCell(w));
          }
          table.append(tr);
        }
        out.push(h('h3', 'group-title', 'Cards and sessions outside cards'), table);
        if (costs.some(([, row]) => row.missing || row.week?.missing)) out.push(h('p', 'warn-note', 'The build snapshots lack some costs for sessions outside cards.'));
        for (const warning of sessionWarnings(s.outside, s.outsideWeek)) out.push(h('p', 'warn-note', warning));
      }
    } else out.push(ctx.unread('The Board could not read the cost of every session on this machine. It reads it again in about a minute.', d.sessionsError));
    // The per-card table and its Show more box stay in the panel, and what is around them is drawn in place (#1940,
    // ctx.patch): a row keeps its node and its focus, a figure its node unless it counts to a new value.
    ctx.patch(el, out);
    window.ACT_FEEDBACK?.sync?.(el);
  },
});
