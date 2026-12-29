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
// sessions is every session on this machine ({todayUsd, todayComplete, weekUsd, unpricedRequests}).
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
function replayBox(r, ctx) {
  const h = ctx.h, box = h('div', 'replay'), x = r.last, s = REPLAY.get(r.repo) || {};
  REPLAY.set(r.repo, s);
  box.dataset.repo = r.repo; box.dataset.key = `replay:${r.repo}`;
  const head = h('h3', 'group-title');
  head.append(h('span', null, 'Judge replay '), ctx.tag(r.repo));
  box.append(head);
  if (x && typeof x === 'object') {
    // Its last replay's facts as parts (ctx.text): the model, its effort and when as measures, the findings it agreed
    // on as a measure with its bar, the reviews and those with no answer as count tiles, and the two costs as measures.
    // Why a review was left out stays a sentence.
    const T = ctx.text, last = h('p', 'foot replay-last fact-row');
    last.append(T.measure('Model', ctx.modelName(x.model)), ...(x.effort ? [T.measure('Effort', x.effort)] : []), T.measure('Ran', ctx.when(x.time)),
      T.measure('Agreed with the recorded judge', x.agree, `${x.findings} findings`), T.count(x.reviews, 'reviews'),
      ...(x.unanswered ? [T.count(x.unanswered, 'got no answer', 'warn')] : []), T.measure('Cost', replayCost(ctx, x.usd)),
      T.measure('The recorded judge cost, on the same reviews', replayCost(ctx, x.recordedUsd)));
    box.append(last);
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
  } else box.append(h('p', 'foot replay-last', 'No replay has run.'));
  const j = r.judge && typeof r.judge === 'object' ? r.judge : null;
  const choices = j && Array.isArray(j.choices) ? j.choices.filter((m) => typeof m === 'string') : [];
  if (!choices.length) { box.append(h('p', 'foot', 'No judge model is available, so no replay can run.')); return box; }
  if (!choices.includes(s.model)) s.model = choices[0];
  const efforts = replayEfforts(j, s.model);
  if (!efforts.includes(s.effort)) s.effort = efforts.includes('medium') ? 'medium' : efforts[0] || '';
  const opt = (v, text) => { const o = h('option', null, text); o.value = v; return o; };
  const m = h('select', null), e = h('select', null);
  m.dataset.act = 'replay-model'; e.dataset.act = 'replay-effort';
  m.setAttribute('aria-label', `The model of the replay judge of ${r.repo}`); e.setAttribute('aria-label', `The effort of the replay judge of ${r.repo}`);
  m.append(...choices.map((c) => opt(c, ctx.modelName(c))));
  e.append(...efforts.map((c) => opt(c, c)));
  m.value = s.model; e.value = s.effort; e.hidden = !efforts.length;
  m.addEventListener('change', () => { s.model = m.value; s.estimate = null; ctx.redraw(); });
  e.addEventListener('change', () => { s.effort = e.value; s.estimate = null; ctx.redraw(); });
  const args = () => [s.model].concat(s.effort ? [s.effort] : []);
  const btn = (text, act) => { const b = h('button', 'btn btn-quiet', text); b.type = 'button'; b.dataset.act = act; b.disabled = !!s.busy; return b; };
  const ask = (more, done) => {
    s.busy = true; s.said = 'Asking the build machine…'; ctx.redraw();
    ctx.post('control', { action: 'replay', args: args().concat(more), repo: r.repo })
      .then((res) => window.DASH_APP.textOrStatus(res).then((t) => done(res.ok, String(t).trim())), (e) => done(false, window.DASH_APP.NO_ANSWER, e?.localError))
      .then(() => { s.busy = false; ctx.redraw(); });
  };
  const est = btn('Estimate the cost', 'replay-estimate');
  est.addEventListener('click', () => ask(['--estimate'], (ok, t) => {
    let y = null;
    try { y = JSON.parse(t); } catch (err) { y = null; }
    s.estimate = ok && y && typeof y === 'object' && typeof y.reviews === 'number' ? y : null;
    s.said = s.estimate ? '' : `No estimate: ${t || 'the build machine gave none'}`;
  }));
  const acts = h('div', 'board-acts');
  acts.append(m, e, est);
  box.append(acts);
  if (s.estimate && s.estimate.model === s.model && (s.estimate.effort || '') === (s.effort || '')) {
    const y = s.estimate;
    box.append(h('p', 'foot replay-estimate', `About ${replayCost(ctx, y.usd)} to replay ${y.findings} findings of ${y.reviews} reviews: the token use of the recorded judge, at the price of this model. The recorded judge cost ${replayCost(ctx, y.recordedUsd)}.`
      + (y.skipped ? ` ${y.skipped === 1 ? '1 review is left out: it has' : `${y.skipped} reviews are left out: they have`} no diff, or not the diff that ${y.skipped === 1 ? 'its' : 'their'} judge read.` : '')));
    const run = btn('Run the replay', 'replay-run');
    ctx.twice(run, 'spend', 'Click again to run the replay', () => ask([], (ok, t, error) => {
      s.estimate = null;
      s.said = ok ? 'The replay started. Its result shows here when it ends.' : error || `Not started: ${t || 'the build machine gave no reason'}`;
    }));
    box.append(window.DASH_APP.update.adminOnly(run));
  }
  const note = h('p', 'answer-note', s.said || '');
  note.setAttribute('aria-live', 'polite');
  box.append(note);
  return box;
}
function sessionWarnings(outside) {
  const warnings = [];
  if (outside.Lanes?.unmetered) warnings.push('The Board cannot read usage for OpenCode or Antigravity research lanes.');
  if (outside.Foreman?.partial) warnings.push('The Board could not read all Claude or Codex sessions. The figures include only the sessions it read.');
  return warnings;
}

function sessionCosts(cards, sessions) {
  const groups = Object.entries(sessions.outside);
  const card = { tokens: cards?.todayTokens, usd: cards?.todayLeftOut > 0 ? null : cards?.todayUsd, estimate: cards?.todayEstimate > 0 };
  const rows = [['Cards only', card], ...groups];
  const total = (key, parts) => parts.length && parts.every(r => Number.isFinite(r?.[key]))
    ? parts.reduce((sum, r) => sum + r[key], 0) : null;
  for (const name of ['Plans', 'Self-heals', 'Research reviews', 'Compare readings']) {
    const parts = sessions.buildCosts.map(cost => cost?.[name]);
    rows.push([name, { tokens: total('tokens', parts), usd: total('usd', parts), missing: !parts.length || parts.some(r => !r) }]);
  }
  const parts = rows.map(([, r]) => r);
  return [...rows, ['Cards and outside sessions', {
    tokens: total('tokens', parts), usd: total('usd', parts), estimate: parts.some(r => r.estimate),
  }]];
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
  help: [['.panel-head', 'afterend', 'Dollars at list prices. ~ marks an estimate.']],  // app.js, panel()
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
    return !d.sessions?.outside && !d.costAlerts?.length && none(d.cards) && Boolean(d.cards.perCard) && d.cards.perCard.length === 0 && none(d.sessions);
  },
  empty(el, ctx) { el.append(ctx.state('empty', 'No spend in the last 7 days', 'Card costs show here as soon as a card runs.')); },
  error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read Cost', message)); },
  render(el, d, ctx) {
    const h = ctx.h, out = [];
    for (const alert of d.costAlerts || []) {
      const row = h('p', 'why-block');
      ctx.text.fill(row, `${alert.title} · ${alert.card} · ${alert.reason}`);
      out.push(row);
    }
    // est: how many of the figure's priced steps are priced as an estimate (the figure then has `~`).
    const figure = (key, label, value, est) => {
      const f = h('div', 'figure');
      f.dataset.figure = key;
      f.append(ctx.number(key, value, (v) => ctx.money(v, est > 0)), h('span', 'figure-label', label));
      return f;
    };
    const sessions = h('p', 'foot session-spend');
    if (d.cards) {
      const c = d.cards, figures = h('div', 'figures');
      figures.append(figure('today', 'Cost of cards today', c.todayUsd, c.todayEstimate), figure('week', 'Cost of cards, last 7 days', c.weekUsd, c.weekEstimate),
        figure('per', 'Cost per landed card (7 days)', c.perLandedUsd, c.perLandedEstimate));
      out.push(figures);
      if (d.sessions) out.push(sessions);
      const summary = h('div', 'cost-summary');
      out.push(summary);
      // The landings of the 7 days: the line's leading words as its label, a green count tile for each count of reviews.
      const after = Object.entries(c.landedAfter || {}).filter(([, n]) => n > 0)
        .map(([k, n]) => ctx.text.count(n, `after ${k === 'more' ? 'more than 3' : k} ${k === '1' ? 'review' : 'reviews'}`, 'ok'));
      const landed = h('p', after.length ? 'foot fact-row landed-after' : 'foot', after.length ? null : 'No card landed in the last 7 days.');
      if (after.length) landed.append(h('span', 'stat-label', 'Landed in the last 7 days'), ...after);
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
        // The sentence says why; the steps left out of each figure follow it as warning count tiles.
        const left = [['today', c.todayLeftOut], ['in 7 days', c.weekLeftOut], ['per landed card', c.perLandedLeftOut]]
          .filter(([, n]) => n > 0).map(([k, n]) => ctx.text.count(n, k, 'warn'));
        const unpriced = h('section', 'cost-unpriced');
        unpriced.append(h('h3', 'group-title', 'Unpriced steps'), ctx.chip(`${c.unpricedSteps} left out of totals`, 'warn'));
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
        const tbl = el.querySelector(':scope > table.per-card') || (() => {
          const t = h('table', 'per-card metrics-table'), top = h('tr'), thead = h('thead');
          COLS.forEach((x) => top.append(h('th', null, x)));
          thead.append(top); t.append(thead, h('tbody'));
          return t;
        })();
        const body = tbl.tBodies[0];
        const chips = { 'on the belt': ['On the belt', 'info'], landed: ['Landed', 'quiet'], closed: ['Already fixed', 'quiet'], blocked: ['Blocked', 'warn'], retried: ['Retried', 'quiet'] };
        const fill = (tr, x) => {
          const json = JSON.stringify(x);
          if (tr.json === json && !ctx.whole) return;
          tr.json = json;
          const cell = (i, ...v) => { const td = h('td', i > 1 ? 'num' : null); td.dataset.label = COLS[i]; td.append(...v); return td; };
          const card = h('div', 'row-main');
          card.append(ctx.tag(x.repo), ctx.issueLink(x), h('span', 'title', x.title || 'untitled'));
          const chip = chips[x.state] || [String(x.state || 'Unknown'), 'quiet'];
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
        out.push(h('h3', 'group-title', 'Per card, last 7 days'), tbl, ctx.more('per-card', byCost, (xs) => ctx.list(body, xs, (x) => `${x.repo}/${x.card}`, () => h('tr', 'row'), fill),
          undefined, el.querySelector(':scope > .show-more[data-list="cost:per-card"]')));
      }
      // The rule Pick settings: one row a group and builder choice, of every card it picked. The spend is every step of
      // those cards and of the earlier blocked, stopped and retried cards of their issues, over the cards that landed; one step with no price makes it unknown.
      if (Array.isArray(c.picks) && c.picks.length) {
        const t = h('table', 'tests-table picks'), head = h('tr');
        ['Project', 'Group', 'Builder', 'Cards', 'Spend per landed card', 'Landed with no retry', 'Review rounds per landed card', 'Still open']
          .forEach((x) => head.append(h('th', null, x)));
        t.append(head);
        const share = (n, of) => (of > 0 ? `${Math.round((n / of) * 100)}%` : 'none landed');
        c.picks.forEach((x) => {
          const tr = h('tr');
          // Keyed by its project, group and builder: the panel is drawn in place (ctx.patch), each row the node it is.
          tr.dataset.group = x.group; tr.dataset.key = `pick:${x.repo}|${x.group}|${x.model}|${x.effort || ''}`;
          const spend = x.usd === null ? 'unknown: a step has no price' : x.landed > 0 ? ctx.money(x.usd / x.landed, x.estimate > 0) : 'none landed';
          [x.repo, x.group, `${ctx.modelName(x.model)}${x.effort ? ` ${x.effort}` : ''}`, String(x.cards), spend, share(x.firstTry, x.landed),
            x.landed > 0 ? (x.reviews / x.landed).toFixed(2) : 'none landed', String(x.open)].forEach((v) => tr.append(h('td', null, v)));
          t.append(tr);
        });
        const wrap = h('div', 'tests-scroll'); // one column wide: the table scrolls across
        wrap.append(t);
        out.push(h('h3', 'group-title', 'Cost by card group and builder model'), wrap);
      }
      if (Array.isArray(c.replays)) c.replays.forEach((r) => { if (r && typeof r.repo === 'string') out.push(replayBox(r, ctx)); });
    } else out.push(ctx.unread(`The Board could not read the card costs, so it shows none. ${ctx.retry}`, d.cardsError), ctx.restartButton());
    if (d.sessions) {
      const s = d.sessions, p = sessions;
      if (s.outside) {
        const table = h('table', 'tests-table'), head = h('tr');
        for (const name of ['Today', 'Tokens', 'Cost']) head.append(h('th', null, name));
        table.append(head);
        const costs = sessionCosts(d.cards, s);
        for (const [name, row] of costs) {
          const tr = h('tr');
          tr.append(h('th', null, name), h('td', null, Number.isFinite(row.tokens) ? row.tokens.toLocaleString() : 'unknown'),
            h('td', null, Number.isFinite(row.usd) ? ctx.money(row.usd, row.estimate) : 'no price'));
          table.append(tr);
        }
        out.push(h('h3', 'group-title', 'Cards and sessions outside cards'), table);
        if (costs.some(([, row]) => row.missing)) out.push(h('p', 'warn-note', 'The build snapshots lack some costs for sessions outside cards.'));
        for (const warning of sessionWarnings(s.outside)) out.push(h('p', 'warn-note', warning));
      }
      p.append(h('span', null, 'Every session on this machine: '), ctx.number('s-today', s.todayUsd, ctx.money),
        h('span', null, s.todayComplete ? ' today, ' : ' today (the Board did not read every request), '), ctx.number('s-week', s.weekUsd, ctx.money),
        h('span', null, s.unpricedRequests > 0 ? ' this limit week (partial, some requests have no price).' : ' this limit week.'));
      if (!d.cards) out.push(p);
    } else out.push(ctx.unread('The Board could not read the cost of every session on this machine. It reads it again in about a minute.', d.sessionsError));
    // The per-card table and its Show more box stay in the panel, and what is around them is drawn in place (#1940,
    // ctx.patch): a row keeps its node and its focus, a figure its node unless it counts to a new value.
    ctx.patch(el, out);
  },
});
