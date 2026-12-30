// SPDX-License-Identifier: Apache-2.0
// Metrics: what Conveyor measured, each Conveyor on a tab of its own. Its part: {records: [{repo, today, week, prev,
// days, slots, rates, projection, toReset, guardWindows, reviewerRates}], limitProjection, limitHistory, compare (today, week and prev each the snapshot's totals, of today, the 7 days and the 7 days before those;
// days the 7 days oldest first; slots today's by hour; each null from a host whose snapshot has none), cards:
// [{repo, card, issue, title, url, state, at, metrics}] | null}. A record with metrics.rates (its rates, projection and
// toReset, with the part's limitProjection and limitHistory) shows the sections by running hour of the period picked
// in the head, 24 hours or 7 days (7 days at first; parts/metrics-rates.js). One from an engine with no rates shows
// headline tiles (each with its 7 days as a sparkline and the change on the 7 days before) and charts drawn as inline
// SVG. Under either: every figure in a table one click away (All numbers), the side-by-side table, guard windows, the Reviewers
// table (reviewerRates: what the judge did with each reviewer model's findings in 30 days), then the table of its
// recent cards five at a time. A card's row opens (click) to its step timeline. A reading that was not taken shows as "—",
// never as 0 and never as "missing".
(function () {
  const NONE = '—';
  const num = (v) => typeof v === 'number' && Number.isFinite(v);
  const int = (v) => (num(v) ? Math.round(v).toLocaleString('en-US') : NONE);
  const pct = (v) => (num(v) ? `${Math.round(v * 1000) / 10}%` : NONE);
  // A rate (cards per running hour) with two decimals; shared with parts/metrics-rates.js through its kit.
  const rate = (v) => (num(v) ? v.toFixed(2) : NONE);
  // Recent cards and reviewer model labels (parts/metrics-rates.js, window.DASH_METRICS_RULES).
  const { modelSaid, builderSaid, leadSaid, runsOf, safety, avg } = window.DASH_METRICS_RULES;
  const tokens = (v) => (!num(v) ? NONE : v >= 1e6 ? `${(v / 1e6).toFixed(1)}M` : v >= 1e3 ? `${Math.round(v / 1e3)}k` : String(v));
  const open = new Set();  // the cards whose detail is open: a redraw keeps them open
  let picked = null;       // the Conveyor whose tab is open, by repo
  let allOpen = false;     // whether All numbers is open: a redraw keeps it so
  // The SVG builder and the sparkline of the Metrics tiles, shared with the Health panel (parts/metrics-spark.js).
  const { s, spark: sparkSvg } = window.DASH_APP.use('metrics-spark');
  const tip = (text) => s('title', null, text);
  const chart = (label, w, hgt) => s('svg', { viewBox: `0 0 ${w} ${hgt}`, role: 'img', 'aria-label': label, class: 'chart-svg' });
  const DAY = (d) => new Date(`${d}T12:00:00Z`).toLocaleDateString('en-US', { weekday: 'short', timeZone: 'UTC' });
  // The tip of the first-review rate (firstReviewPass reads firstReviewOwn, conveyor/jq/metrics.jq).
  const FIRST_TIP = 'A first review counts as passed when the judge accepted none of its findings.';
  // Why cards were blocked ({reason: count}): a segment a reason, the most first; at most five segments, the last
  // "other": the snapshot's own "other" reason and the reasons past the fourth together, never two buckets that sound
  // the same ("other 24" beside "the rest 29", issue 413).
  function blockSegs(blocks) {
    const all = Object.entries(blocks && typeof blocks === 'object' ? blocks : {}).filter(([, n]) => num(n) && n > 0).sort((a, b) => b[1] - a[1]);
    const named = all.filter(([k]) => k !== 'other'), cut = named.length + (named.length < all.length ? 1 : 0) > 5 ? 4 : named.length;
    const other = all.filter(([k]) => k === 'other').concat(named.slice(cut)).reduce((a, [, n]) => a + n, 0);
    return other ? [...named.slice(0, cut), ['other', other]] : named;
  }
  // The colour of a state word's chip, as the Board's facts draw a state: landed or passed ok, failed or blocked bad;
  // any other state the colour other.
  const stateTone = (word, other) => (/^(landed|ok|passed)$/.test(word) ? 'ok' : /^(fail|failed|blocked|error)$/.test(word) ? 'bad' : other);
  // Heat rows and daily buckets cover the same host days. Only the buckets give the instant a day began.
  function hourLabel(ctx, rates, hour, row) {
    const bucket = rates?.d7?.buckets?.at(row ?? -1), start = Date.parse(bucket?.start);
    if (!Number.isFinite(start)) return `${ctx.stamp(hour * 3600000, { zone: 'UTC' })} (host)`;
    return ctx.stamp(start + hour * 3600000, { date: row !== undefined });
  }
  const rates = window.DASH_APP.use('metrics-rates', { hourLabel, s, spark: sparkSvg, tip, chart, num, NONE, pct, rate, tokens, DAY, FIRST_TIP, blockSegs, stateTone });
  let period = 'd7';       // the period of the sections by running hour: 'd7' (open at first) or 'h24'; a redraw keeps it
  window.DASH_APP.panel({
    id: 'metrics',
    title: 'Metrics',
    // Its help lines (app.js, panel()): the 90th of the cycle tile (none while it has too few cards), the times of
    // Recent cards, and the chart of why cards stopped.
    help: [['[data-tile="cycle"] .tile-sub:not(.unknown)', 'afterend', '90th: 9 of 10 cards were faster than this.'],
      ['h3.recent-title', 'afterend', 'lead: issue opened to landed. cycle: card picked to landed. — means no data.'],
      ['figure[data-chart="blocks"]:not([data-none]) figcaption.group-title', 'afterend', 'A blocked card stopped before it landed. It waits in the panel Needs you.']],
    size: 'wide',
    tab: 'overview',
    order: 9,
    phoneFolded: true,  // a report: on a phone it starts as its heading (issue 413)
    projects: true,  // filtered to one project, its measurements alone, and its row beside the machine's in the side-by-side table
    // The tiles and charts always show; the rows are the recent cards under them.
    rows: 5, // the step of its lists of cards (ctx.more)
    rowSelector: '.recent-cards > tbody > tr', // a row: a card of the Recent cards table
    // With no recent cards (none, or a snapshot with no measurements per card) it has no rows: its sections are never
    // counted as rows and cut at the panel's length.
    rowsOnly: true,
    // The live part holds the newest cards the snapshot keeps; the others of the 7 days come from the history, with
    // the machine's time to land, a median over every one of them.
    older: (d, o) => Object.assign({}, d, {
      cards: window.DASH_APP.joined(d.cards, o.cards, (c) => `${c.repo}/${c.card}`),
      compare: d.compare && o.compare && o.compare.machine
        ? Object.assign({}, d.compare, { machine: Object.assign({}, d.compare.machine, { leadSec: o.compare.machine.leadSec }) }) : d.compare,
    }),
    isEmpty: (d) => Array.isArray(d.cards) && d.cards.length === 0 && (d.records || []).every((r) => !r.week || r.week.cards === 0),
    // Neither has the period switch of the sections by running hour in the head.
    empty(el, ctx) { ctx.headActs(); el.append(ctx.state('empty', 'Nothing measured in the last 7 days', 'Measurements show here when a card runs.')); },
    error(el, message, ctx) { ctx.headActs(); el.append(ctx.state('error', 'The Board could not read Metrics', message)); },
    render: function draw(el, d, ctx) {
      const h = ctx.h, out = [];
      const sec = (v) => (num(v) ? ctx.dur(v) : NONE);
      // The Board's facts as parts (ctx.text, parts/app-facts.js): a measure (M), a count tile (N), a row of them
      // that wraps (facts) and a row's leading words (lead).
      const M = ctx.text.measure, N = ctx.text.count, lead = (s) => h('span', 'stat-label', s);
      const facts = (...kids) => { const r = h('span', 'fact-row'); r.append(...kids.filter(Boolean)); return r; };
      // A measure, or a count tile, with no reading is dimmed as "—" is everywhere else (.unknown).
      const dimM = (label, v) => { const x = M(label, v); if (String(v).includes(NONE)) x.classList.add('unknown'); return x; };
      const dimN = (v, word) => { const x = N(int(v), word); if (!num(v)) x.classList.add('unknown'); return x; };
      // A median and its 90th percentile as two measures; null with no median.
      const spread = (x) => (x && num(x.p50) ? [M('Median', ctx.dur(x.p50)), M('90th', ctx.dur(x.p90))] : null);
      // est: the figure holds a step priced as an estimate (a count of them, or true): it has `~`.
      const money = (v, est) => (num(v) ? ctx.money(v, Boolean(est)) : NONE);
      // Why a card waited in the queue (the seconds under each cause the loop's samples named for its issue),
      // and the card whose landing turned main red.
      const waitAndBreak = (m) => {
        const why = m.waitWhy && typeof m.waitWhy === 'object' ? Object.entries(m.waitWhy).filter(([, v]) => num(v)) : [];
        const got = [];
        if (why.length) got.push(facts(lead('waited on'), ...why.map(([k, v]) => M(k, sec(v)))));
        if (typeof m.brokeMain === 'string' && m.brokeMain) got.push(ctx.chip(`main broken by ${m.brokeMain}`, 'warn'));
        return got;
      };
      // "—" and why, wherever a value does not exist yet.
      const none = (why) => { const p = h('p', 'metric-none'); p.append(h('span', 'none-value', NONE), h('span', 'unknown', why || 'not enough cards yet')); return p; };
      // Dollars are those of the priced steps: a figure that leaves steps out says how many (each card's timeline says why).
      const left = (n) => (num(n) && n > 0 ? ` (${n} ${n === 1 ? 'step' : 'steps'} not priced, left out)` : '');
      // The steps a measure leaves out (why: "not priced", or "with usage not read": tokens are those of the steps whose
      // usage was read, never 0 for one that was not) as a warning count tile after it; null with none. A measure's
      // value holds its figure alone.
      const outTile = (n, why) => (num(n) && n > 0 ? N(n, `${n === 1 ? 'step' : 'steps'} ${why}, left out`, 'warn') : null);
      // A card's or a step's findings (counts by level) as a count tile a level under the label "Findings"; "none"
      // with none, "—" with no counts.
      const findingTiles = (counts) => {
        if (!counts || typeof counts !== 'object') return dimM('Findings', NONE);
        const got = ctx.text.findingCounts({ counts });
        return got.length ? facts(lead('Findings'), ...got.map(([n, k]) => N(n, k))) : M('Findings', 'none');
      };
      // Why cards were blocked: a count tile a reason, or "none".
      const blocks = (t) => {
        const e = Object.entries((t && t.blocks) || {});
        return e.length ? e.map(([k, n]) => N(n, k)) : [h('span', null, 'none')];
      };
      // A figure's dollars and tokens as measures, each with the steps it leaves out as a count tile.
      const spent = (v) => [M('Cost', money(v.usd, v.estimate)), outTile(v.leftOut, 'not priced'), M('Tokens', tokens(v.tokens)), outTile(v.tokensLeftOut, 'with usage not read')];
      // A row a model: its name as the row's label, its dollars and its tokens as measures.
      const byModel = (t) => {
        const m = Object.entries((t && t.perLanded && t.perLanded.byModel) || {});
        if (!m.length) return NONE;
        const all = h('div', 'metric-models');
        m.forEach(([k, v]) => all.append(facts(lead(ctx.modelName(k)), ...(v.checks
          ? [N(avg(v.checks), 'Safety checks'), M('Cost', v.usd === null ? 'no price' : money(v.usd)), M('Tokens', tokens(v.tokens))]
          : spent(v)))));
        return all;
      };
      // A row of All numbers: its label, how its value is drawn (a string, or a node with its facts as parts) and its tip.
      // A cell that holds one plain value stays a string.
      const ROWS = [
        ['Cards ended', (t) => (t ? facts(N(t.cards, 'cards ended'), N(t.landed, 'landed', 'ok'), N(t.blocked, 'blocked', 'bad')) : NONE)],
        ['Lead time (opened to landed)', (t) => { const s = spread(t && t.leadSec); return s ? facts(...s) : NONE; }],
        ['Cycle time (picked to landed)', (t) => { const s = spread(t && t.cycleSec); return s ? facts(...s) : NONE; }],
        ['Passed first review', (t) => pct(t && t.firstReviewPass), FIRST_TIP],
        ['Findings per card', (t) => (t && avg(t.findingsPerCard) !== null ? avg(t.findingsPerCard) : NONE)],
        ['Follow-up rate', (t) => pct(t && t.followupRate)],
        ['Block rate', (t) => (t && num(t.blockRate) ? facts(M('Block rate', pct(t.blockRate), '%'), ...blocks(t)) : NONE)],
        ['Rebuild rate', (t) => pct(t && t.rebuildRate)],
        // Each test failure's verdict (card, main, slow or flaky) and the time its cases took to run on main.
        ['Test failures', (t) => {
          const f = t && t.testFailures;
          return f ? facts(N(f.card, 'the card\'s (to fix)', 'bad'), N(f.main, 'failing on main too', 'bad'), N(f.slow, 'ran out of time', 'warn'), N(f.flaky, 'flaky', 'warn'), M('Running them on main', sec(f.mainSec))) : NONE;
        }],
        ['Per landed card', (t) => (t && t.perLanded ? facts(...spent(t.perLanded)) : NONE)],
        ['Per landed card, by model', (t) => byModel(t)],
        ['Waiting on the owner', (t) => sec(t && t.waitMaxSec)],
        ['Weekly limit per card', (t) => (t && num(t.limitPerCard) ? `${t.limitPerCard} pts` : NONE)],
        ['Cards at once', (t) => (t && t.loop ? facts(M('Of the most, on average', pct(t.loop.utilisation), num(t.loop.utilisation) ? '%' : null),M('At most', t.loop.slotsMax)) : NONE)],
        ['Idle, held back', (t) => (t && t.loop ? facts(M('With room for a card while paused', sec(t.loop.heldSec)), M('With no card and issues queued', sec(t.loop.idleSec))) : NONE)],
        ['Pushes', (t) => (t && t.pushes ? facts(N(t.pushes.ok, 'pushed', 'ok'), ...(spread(t.pushes.sec) || [M('Median', NONE)]), N(t.pushes.failed, 'failed', 'bad')) : NONE)],
        [ctx.machine === 'the build machine' ? 'Build machine' : 'This machine', (t) => (t && t.host ? facts(M('Load at most', num(t.host.loadMax) ? t.host.loadMax : NONE),
          M('Disk free at least', num(t.host.diskFreeMinKb) ? `${Math.round(t.host.diskFreeMinKb / 1048576)} GB` : NONE),
          M('Memory used at most', num(t.host.memUsedMaxKb) ? `${Math.round(t.host.memUsedMaxKb / 104857.6) / 10} GB` : NONE)) : NONE)],
      ];

      // A 7-day sparkline: a line through the days that have a value, broken over those that do not; the last value dotted.
      const spark = (vals, label, fmt) => sparkSvg(vals, { 'aria-label': `${label}, last 7 days: ${vals.map((v) => (num(v) ? fmt(v) : NONE)).join(', ')}` });
      // The change on the 7 days before: an arrow, the word and the size, coloured by whether it is better.
      function delta(now, before, better, fmt) {
        if (!num(now) || !num(before)) return h('p', 'delta unknown', `${NONE} vs previous 7 days`);
        const diff = now - before;
        if (diff === 0) return h('p', 'delta', '= same as previous 7 days');
        const up = diff > 0, good = up === (better === 'up');
        return h('p', `delta ${good ? 'good' : 'bad'}`, `${up ? '▲ up' : '▼ down'} ${fmt(Math.abs(diff))} vs previous 7 days`);
      }
      function tile(key, label, value, sub, sp, dl) {
        const t = h('div', 'figure metric-tile');
        t.dataset.tile = key;
        t.append(h('span', 'figure-label', label));
        if (value === null) t.append(h('span', 'num unknown', NONE), h('span', 'unknown tile-sub', 'not enough cards yet'));
        else t.append(h('span', 'num', value), ...(sub ? [h('span', 'tile-sub', sub)] : []));
        if (sp) t.append(sp);
        t.append(dl);
        return t;
      }
      function figure(key, title, body) {
        const f = h('figure', 'chart');
        f.dataset.chart = key;
        f.append(h('figcaption', 'group-title', title), ...[].concat(body));
        // A chart with nothing to draw (none(), or one line that says why) is marked: it gets no help line.
        const xs = [].concat(body);
        if (xs.length === 1 && xs[0].matches('.metric-none, .unknown')) f.dataset.none = '';
        return f;
      }
      function legend(items) {
        const ul = h('ul', 'legend');
        items.forEach(([cls, text]) => { const li = h('li'); const sw = h('span', `swatch ${cls}`); sw.setAttribute('aria-hidden', 'true'); li.append(sw, h('span', null, text)); ul.append(li); });
        return ul;
      }

      function tiles(r) {
        const w = r.week || {}, p = r.prev || {}, t = r.today || {}, days = Array.isArray(r.days) ? r.days : [];
        const col = (k) => days.map((x) => x && x[k]);
        const box = h('div', 'figures metric-tiles');
        const cyc = w.cycleSec && num(w.cycleSec.p50) ? w.cycleSec : null;
        const usd = w.perLanded && num(w.perLanded.usd) ? w.perLanded : null;
        // A cost with unpriced steps is only part of the cost: no change is drawn from it, in either period.
        const pts = (v) => `${Math.round(v * 1000) / 10} pts`;
        // The 7 days before ended no card: there is no earlier week, and a whole week is no rise on it (issue 413: "up
        // 326 vs previous 7 days" on a new Conveyor). A previous week not read at all stays "—".
        const first = r.prev && typeof r.prev === 'object' && p.cards === 0;
        const change = (...a) => (first ? h('p', 'delta unknown', 'no earlier week to compare') : delta(...a));
        box.append(
          tile('landed', 'Landed, today / 7 days', num(w.landed) ? `${num(t.landed) ? t.landed : NONE} / ${w.landed}` : null, null,
            spark(col('landed'), 'Landed', String), change(w.landed, p.landed, 'up', String)),
          tile('cycle', 'Card picked to landed (median)', cyc ? ctx.dur(cyc.p50) : null, cyc ? `90th: ${ctx.dur(cyc.p90)}` : null,
            spark(col('cycleSec'), 'Cycle time', ctx.dur), change(cyc && cyc.p50, p.cycleSec && p.cycleSec.p50, 'down', ctx.dur)),
          ctx.tip(tile('go', 'Passed first review', num(w.firstReviewPass) ? pct(w.firstReviewPass) : null, null,
            spark(col('firstReviewPass'), 'Passed first review', pct), change(w.firstReviewPass, p.firstReviewPass, 'up', pts)), FIRST_TIP),
          // An estimate is no exact cost either: it has `~`, and no change is drawn from it (as the days' perLandedUsd).
          tile('cost', 'Cost per landed card', usd ? ctx.money(usd.usd, usd.estimate > 0) : null, usd && usd.leftOut > 0 ? left(usd.leftOut).trim() : null,
            spark(col('perLandedUsd'), 'Cost per landed card', ctx.money), change(usd && !(usd.leftOut > 0) && !(usd.estimate > 0) ? usd.usd : null,
              p.perLanded && !(p.perLanded.leftOut > 0) && !(p.perLanded.estimate > 0) ? p.perLanded.usd : null, 'down', ctx.money)));
        return box;
      }

      // Landed and blocked cards each of the 7 days, stacked: landed at the baseline, blocked on top.
      function perDay(r) {
        const days = Array.isArray(r.days) ? r.days.filter((x) => x && typeof x.day === 'string') : [];
        if (!days.length || days.every((x) => !num(x.landed) && !num(x.blocked))) return figure('days', 'Landed and blocked, per day', none());
        // top leaves room over the tallest bar for its count.
        const W = 280, H = 120, base = 96, top = 22, bw = 22, step = W / days.length;
        const most = Math.max(1, ...days.map((x) => (x.landed || 0) + (x.blocked || 0)));
        const yh = (n) => (n * (base - top)) / most;
        // A day ("2026-11-18") in the Board's Date (Customize); one that is not a date is shown as it came.
        const dayDate = (d) => { const t = Date.parse(`${d}T12:00:00Z`); return Number.isNaN(t) ? d : ctx.stamp(t, { date: true, time: false, zone: 'UTC' }); };
        const svg = chart(`Landed and blocked per day: ${days.map((x) => `${DAY(x.day)} ${x.landed || 0} landed, ${x.blocked || 0} blocked`).join('; ')}`, W, H);
        svg.append(s('line', { x1: 0, x2: W, y1: base, y2: base, class: 'axis' }));
        days.forEach((x, i) => {
          const cx = i * step + step / 2, l = x.landed || 0, b = x.blocked || 0, g = s('g', { class: 'bar' });
          g.append(tip(`${dayDate(x.day)}: ${l} landed, ${b} blocked`));
          g.append(s('rect', { x: cx - step / 2, y: top, width: step, height: base - top, class: 'hit' }));
          if (l) g.append(s('rect', { x: cx - bw / 2, y: base - yh(l), width: bw, height: yh(l), rx: 3, class: 'fill-landed' }));
          if (b) g.append(s('rect', { x: cx - bw / 2, y: base - yh(l) - yh(b) - (l ? 2 : 0), width: bw, height: yh(b), rx: 3, class: 'fill-blocked' }));
          // The counts over the bar (issue 413: a bar had no number on it): the landed, then "+" the blocked in their colour.
          const n = s('text', { x: cx, y: base - yh(l) - yh(b) - (l && b ? 2 : 0) - 4, class: 'tick value count', 'text-anchor': 'middle' }, s('tspan', null, String(l)));
          if (b) n.append(s('tspan', { class: 'fill-blocked' }, ` +${b}`));
          g.append(n, s('text', { x: cx, y: H - 8, class: 'tick', 'text-anchor': 'middle' }, DAY(x.day)));
          svg.append(g);
        });
        return figure('days', 'Landed and blocked, per day', [svg, legend([['fill-landed', 'Landed'], ['fill-blocked', 'Blocked']])]);
      }
      // Why cards were blocked in the 7 days: one bar, a segment a reason (blockSegs).
      function reasons(r) {
        const w = r.week;
        if (!w || !num(w.blocked)) return figure('blocks', 'Why cards stopped, 7 days', none());
        const segs = blockSegs(w.blocks);
        if (!segs.length) return figure('blocks', 'Why cards stopped, 7 days', h('p', 'unknown', 'No card blocked in the last 7 days.'));
        const total = segs.reduce((a, [, n]) => a + n, 0), W = 300, H = 18, gap = 2;
        const svg = chart(`Why cards stopped:${segs.map(([k, n]) => `${n} ${k}`).join(', ')}`, W, H);
        let x = 0;
        const room = W - gap * (segs.length - 1);
        segs.forEach(([k, n], i) => {
          const sw = (n * room) / total;
          svg.append(s('rect', { x: x.toFixed(1), y: 0, width: sw.toFixed(1), height: H, rx: 3, class: `fill-s${i + 1}` }, tip(`${k}: ${n}`)));
          x += sw + gap;
        });
        return figure('blocks', 'Why cards stopped, 7 days', [svg, legend(segs.map(([k, n], i) => [`fill-s${i + 1}`, `${k} ${n}`]))]);
      }
      // How long the landed cards of the 7 days took, picked to landed, in six equal bins.
      function histogram(cards) {
        const v = cards.filter((c) => (c.state === 'landed' || c.state === 'closed') && c.metrics && num(c.metrics.cycleSec)).map((c) => c.metrics.cycleSec);
        if (v.length < 2) return figure('cycle', 'Cycle time, landed cards', none());
        const lo = Math.min(...v), hi = Math.max(...v), n = hi === lo ? 1 : 6, wd = (hi - lo) / n || 1;
        const bins = Array.from({ length: n }, () => 0);
        v.forEach((x) => { bins[Math.min(n - 1, Math.floor((x - lo) / wd))] += 1; });
        const W = 280, H = 110, base = 86, top = 20, step = W / n, most = Math.max(...bins);
        const svg = chart(`Cycle time of ${v.length} landed cards, ${ctx.dur(lo)} to ${ctx.dur(hi)}: ${bins.join(', ')} cards in six equal bins`, W, H);
        svg.append(s('line', { x1: 0, x2: W, y1: base, y2: base, class: 'axis' }));
        bins.forEach((k, i) => {
          const bh = (k * (base - top)) / most, a = lo + i * wd, b = n === 1 ? hi : a + wd;
          const g = s('g', { class: 'bar' }, tip(`${ctx.dur(a)} to ${ctx.dur(b)}: ${k} ${k === 1 ? 'card' : 'cards'}`));
          g.append(s('rect', { x: i * step, y: top, width: step, height: base - top, class: 'hit' }));
          // Each bar's count of cards over it (issue 413).
          if (k) g.append(s('rect', { x: i * step + 1, y: base - bh, width: step - 2, height: bh, rx: 3, class: 'fill-s1' }),
            s('text', { x: i * step + step / 2, y: base - bh - 4, class: 'tick value count', 'text-anchor': 'middle' }, String(k)));
          svg.append(g);
        });
        svg.append(s('text', { x: 0, y: H - 6, class: 'tick' }, ctx.dur(lo)), s('text', { x: W, y: H - 6, class: 'tick', 'text-anchor': 'end' }, ctx.dur(hi)));
        return figure('cycle', 'Cycle time, landed cards', svg);
      }
      // What a landed card cost, by the model that ran it, the costliest first.
      function models(r) {
        const m = Object.entries((r.week && r.week.perLanded && r.week.perLanded.byModel) || {}).filter(([, x]) => x && num(x.usd)).sort((a, b) => b[1].usd - a[1].usd)
          .map(([k, x]) => [ctx.modelName(k), x]);
        if (!m.length) return figure('models', 'Cost per landed card, by model', none());
        const W = 300, row = 22, H = m.length * row, x0 = 140, room = 100, most = Math.max(...m.map(([, x]) => x.usd)) || 1;
        const svg = chart(`Cost per landed card by model: ${m.map(([k, x]) => `${k} ${ctx.money(x.usd, x.estimate > 0)}`).join(', ')}`, W, H);
        m.forEach(([k, x], i) => {
          const y = i * row, bw = Math.max(2, (x.usd * room) / most), g = s('g', { class: 'bar' }, tip(`${k}: ${ctx.money(x.usd, x.estimate > 0)} a landed card${left(x.leftOut)}`));
          g.append(s('text', { x: x0 - 6, y: y + 15, class: 'tick', 'text-anchor': 'end' }, k.length > 22 ? `${k.slice(0, 21)}…` : k));
          g.append(s('rect', { x: x0, y: y + 4, width: bw, height: row - 8, rx: 3, class: 'fill-s1' }));
          g.append(s('text', { x: x0 + bw + 6, y: y + 15, class: 'tick value' }, ctx.money(x.usd, x.estimate > 0)));
          svg.append(g);
        });
        return figure('models', 'Cost per landed card, by model', svg);
      }
      // The slots in use today, by hour: the mean of each hour's samples, against the most allowed.
      function slots(r) {
        const v = (Array.isArray(r.slots) ? r.slots : []).filter((x) => x && num(x.hour) && num(x.slots));
        if (v.length < 2) return figure('slots', 'Cards at once today', none('not enough samples yet'));
        const cap = Math.max(1, ...v.map((x) => (num(x.cap) ? x.cap : 0)), ...v.map((x) => x.slots));
        const W = 280, H = 110, base = 86, top = 8, x = (hr) => 4 + (hr * (W - 8)) / 23, y = (n) => base - (n * (base - top)) / cap;
        const line = v.map((p, i) => `${i ? 'L' : 'M'}${x(p.hour).toFixed(1)} ${y(p.slots).toFixed(1)}`).join('');
        const svg = chart(`Cards at once today, by hour, of ${cap}: ${v.map((p) => `${hourLabel(ctx, r.rates, p.hour)} ${p.slots}`).join(', ')}`, W, H);
        svg.append(s('line', { x1: 0, x2: W, y1: base, y2: base, class: 'axis' }), s('line', { x1: 0, x2: W, y1: top, y2: top, class: 'grid' }));
        svg.append(s('path', { d: `${line}L${x(v[v.length - 1].hour).toFixed(1)} ${base}L${x(v[0].hour).toFixed(1)} ${base}Z`, class: 'area' }), s('path', { d: line, class: 'area-line' }));
        v.forEach((p) => svg.append(s('rect', { x: x(p.hour) - 5, y: top, width: 10, height: base - top, class: 'hit' }, tip(`${hourLabel(ctx, r.rates, p.hour)}: ${p.slots} of ${num(p.cap) ? p.cap : cap} cards at once`))));
        svg.append(s('text', { x: 0, y: H - 6, class: 'tick' }, hourLabel(ctx, r.rates, 0)), s('text', { x: W / 2, y: H - 6, class: 'tick', 'text-anchor': 'middle' }, hourLabel(ctx, r.rates, 12)),
          s('text', { x: W, y: H - 6, class: 'tick', 'text-anchor': 'end' }, hourLabel(ctx, r.rates, 23)), s('text', { x: W, y: top - 1, class: 'tick', 'text-anchor': 'end' }, `${cap} cards`));
        return figure('slots', 'Cards at once today', svg);
      }
      function table(r) {
        const t = h('table', 'metrics-table');
        const head = h('tr');
        head.append(h('th', null, 'Metric'), h('th', null, 'Today'), h('th', null, 'Last 7 days'));
        const thead = h('thead'); thead.append(head);
        const body = h('tbody');
        ROWS.forEach(([label, f, tip]) => {
          const tr = h('tr');
          const th = h('th', null, label);
          if (tip) ctx.tip(th, tip);
          // A plain value is the cell's text; a row of facts is put in it.
          const td = (v) => { const c = h('td', v === NONE ? 'unknown' : null); c.append(v); return c; };
          tr.append(th, td(f(r.today)), td(f(r.week)));
          body.append(tr);
        });
        t.append(thead, body);
        const det = h('details', 'metrics-all');
        det.open = allOpen;
        det.addEventListener('toggle', () => { allOpen = det.open; ctx.relength(); });
        det.append(h('summary', null, `All numbers (${ROWS.length} metrics · Today vs Last 7 days)`), t);
        return det;
      }

      // Reviewers: a row for each reviewer model and effort (the record's reviewerRates, the snapshot's, of the review
      // lines of the last 30 days, most reviews first): its reviews,
      // findings, what the judge accepted, declined and found outside the change, the declined share and the declined
      // findings by kind. Keyed by its key (ctx.patch).
      function reviewers(r) {
        const t = h('table', 'metrics-table metrics-reviewers'), thead = h('thead'), body = h('tbody'), top = h('tr');
        const COLS = ['Reviewer', 'Reviews', 'Findings', 'Accepted', 'Declined', 'Outside', 'Declined share', 'Declined by kind'];
        t.append(h('caption', 'group-title', 'Reviewers (30 days)'));
        COLS.forEach((x, i) => top.append(h('th', i > 0 && i < 7 ? 'r' : null, x)));
        thead.append(top);
        const list = r.reviewerRates.filter((x) => x && typeof x === 'object' && typeof x.key === 'string');
        if (!list.length) {
          const tr = h('tr'), td = h('td', 'unknown', 'The judge ruled on no reviews in the last 30 days.');
          td.colSpan = COLS.length; tr.dataset.key = 'none'; tr.append(td); body.append(tr);
        }
        list.forEach((x) => {
          const tr = h('tr'), name = h('th', null, modelSaid(ctx.modelName, x));
          tr.dataset.key = `reviewer:${x.key}`;
          const kinds = Object.entries(x.byKind && typeof x.byKind === 'object' ? x.byKind : {}).sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]));
          const cell = (v, i, cls) => { const c = h('td', [cls, v === NONE ? 'unknown' : null].filter(Boolean).join(' ') || null); c.append(v); c.dataset.label = COLS[i]; return c; };
          // Declined by kind: a count tile a kind, most first.
          tr.append(name, ...[x.reviews, x.findings, x.accepted, x.declined, x.outside].map((v, i) => cell(num(v) ? String(v) : NONE, i + 1, 'r')),
            cell(num(x.declinedPct) ? `${x.declinedPct}%` : NONE, 6, 'r'), cell(kinds.length ? facts(...kinds.map(([k, n]) => N(n, k))) : NONE, 7, 'rr-kinds'));
          body.append(tr);
        });
        t.append(thead, body);
        return t;
      }

      // Each project and the machine, side by side (compare: {projects, machine}: the 7 days' cards landed and blocked,
      // the share of first reviews that passed, median time from an issue's opening to its landing, cost, which says how
      // many steps it leaves out for having no price (usdLeftOut), cost per landed card, running hours, and cards and
      // cost per running hour; the last row is the machine's over every project).
      // The projects are the ones the page shows, in its order (the machine head's filter and sort); a machine with
      // one project has that project beside the machine. A figure not measured is a dash.
      const cmp = d.compare && typeof d.compare === 'object' ? d.compare : {};
      const rows = (Array.isArray(cmp.projects) ? cmp.projects.filter((r) => r && typeof r === 'object') : []).map((r) => Object.assign({}, r, { project: String(r.repo) }));
      let side = null;
      if (rows.length && cmp.machine && typeof cmp.machine === 'object') {
        rows.push(Object.assign({}, cmp.machine, { project: null }));
        const t = h('table', 'metrics-table metrics-compare'), thead = h('thead'), body = h('tbody'), top = h('tr');
        t.append(h('caption', 'group-title', 'Last 7 days, side by side'));
        // The columns of the mockup's table, then the median time to land.
        ['Project', 'Landed', 'Blocked', '1st-GO %', 'Cost', 'Per landed', 'Run h', 'Cards / run h', 'Cost / run h', 'Issue opened to landed (median)']
          .forEach((x) => top.append(h('th', null, x)));
        thead.append(top);
        rows.forEach((r) => {
          const tr = h('tr'), name = h('th');
          // Keyed by its project (the machine's row by none): the panel is drawn in place (ctx.patch).
          tr.dataset.project = r.project === null ? '' : String(r.project); tr.dataset.key = r.project === null ? 'machine' : `project:${r.project}`;
          if (r.project === null) name.textContent = ctx.machine === 'the build machine' ? 'Build machine' : 'This machine'; else name.append(ctx.tag(r.project));
          const cell = (v) => h('td', v === NONE ? 'unknown' : null, v);
          const whole = (v) => (num(v) ? String(v) : NONE), usd = (v) => money(v, r.usdEstimate > 0);
          tr.append(name, cell(whole(r.landed)), cell(whole(r.blocked)), cell(pct(r.firstGo)), cell(num(r.usd) ? `${usd(r.usd)}${left(r.usdLeftOut)}` : NONE),
            cell(money(r.perLandedUsd, r.perLandedEstimate > 0)), cell(whole(r.runHours)), cell(rate(r.cardsPerRunH)), cell(usd(r.usdPerRunH)), cell(sec(r.leadSec)));
          body.append(tr);
        });
        t.append(thead, body);
        // Its ten columns are wider than a phone: the table scrolls across in its box, never cut at the panel's edge.
        side = h('div', 'metrics-scroll');
        side.append(t);
      }
      const recs = d.records || [];
      const rec = recs.find((r) => r.repo === picked) || recs[0];
      // A record with the sums by running hour shows the sections (parts/metrics-rates.js) and, under them, All numbers
      // and the side-by-side table; one with none has the side-by-side table first, as before.
      const byHour = Boolean(rec && (rec.today || rec.week) && rates.has(rec));
      if (side && !byHour) out.push(side);
      if (recs.length > 1) {
        const bar = h('div', 'metrics-tabs');
        bar.setAttribute('role', 'tablist');
        bar.setAttribute('aria-label', 'Conveyor');
        // The redraw keeps a tab drawn the same (with this draw's handler) and puts in a changed one; the focus goes to
        // the tab of the Conveyor picked.
        const pick = (repo) => {
          picked = repo; draw(el, d, ctx); ctx.relength();
          const again = [...el.querySelectorAll('.metrics-tab')].find((x) => x.dataset.repo === repo);
          ctx.focusQuiet(again);
        };
        recs.forEach((r, i) => {
          const b = h('button', 'metrics-tab', r.repo);
          b.type = 'button';
          b.setAttribute('role', 'tab');
          b.setAttribute('aria-selected', String(r === rec));
          b.tabIndex = r === rec ? 0 : -1;
          b.dataset.repo = r.repo;
          b.addEventListener('click', () => pick(r.repo));
          b.addEventListener('keydown', (e) => {
            const to = { ArrowRight: i + 1, ArrowLeft: i - 1, Home: 0, End: recs.length - 1 }[e.key];
            if (to === undefined) return;
            e.preventDefault();
            pick(recs[(to + recs.length) % recs.length].repo);
          });
          bar.append(b);
        });
        out.push(bar);
      }
      // With more than one Conveyor, the cards are those of the one whose tab is open.
      const mine = Array.isArray(d.cards) ? d.cards.filter((c) => recs.length < 2 || c.repo === rec.repo) : null;
      // The period switch is in the head while the record shown has the sums by running hour.
      if (byHour) {
        ctx.headActs(...rates.head(rec, period, (k) => {
          period = k; draw(el, d, ctx); ctx.relength();
          // The tab stays where it was in the head: the focus moves to it with no scroll.
          const again = [...el.closest('.panel').querySelectorAll('.metrics-period .metrics-tab')].find((x) => x.dataset.period === k);
          ctx.focusQuiet(again);
        }, ctx));
      } else ctx.headActs();
      if (rec && !rec.today && !rec.week) out.push(h('p', 'warn-note', `${rec.repo}: this host's Conveyor gives no measurements yet.`));
      else if (byHour) out.push(...rates.sections(rec, recs, d, ctx, period), table(rec), ...(side ? [side] : []));
      else if (rec) {
        const charts = h('div', 'metric-charts');
        charts.append(perDay(rec), reasons(rec), histogram(mine || []), models(rec), slots(rec));
        out.push(tiles(rec), charts, table(rec));
      }
      const windows = window.DASH_METRICS_RULES.guardRows(rec?.guardWindows, ctx.stamp, sec, pct);
      if (windows.length) {
        const scroll = h('div', 'metrics-scroll');
        scroll.append(rates.table(['Account', 'Reset', '5-hour peak', 'Weekly peak', 'Guard wait', 'Holds', 'Keep-warm pings', 'Cold cache'], windows, h));
        out.push(h('h3', 'group-title', 'Five-hour guard windows'), scroll);
      }
      // Reviewers, under the figures: none from a snapshot without reviewerRates.
      if (rec && (rec.today || rec.week) && Array.isArray(rec.reviewerRates)) out.push(reviewers(rec));
      if (!mine) out.push(h('p', 'warn-note', `${ctx.machine === 'the build machine' ? 'The build machine' : 'Conveyor'} did not give measurements per card.`));
      else if (mine.length) {
        // The table and its Show more box stay in the panel (kept), and each row kept shows its card as drawn now
        // (ctx.patchRow): its node, its title and an open step timeline stay. A row a card: the card (it opens to its
        // figures and step timeline), its outcome, its builder, its dollars, its lead time and run time, and its reviews
        // and fixes.
        const COLS = ['Card', 'Outcome', 'Builder', 'Spend', 'Lead / Run', 'Reviews / Fixes'];
        const tbl = el.querySelector(':scope > table.recent-cards') || (() => {
          const t = h('table', 'recent-cards metrics-table'), top = h('tr'), thead = h('thead');
          COLS.forEach((x) => top.append(h('th', null, x)));
          thead.append(top); t.append(thead, h('tbody'));
          return t;
        })();
        const body = tbl.tBodies[0];
        // A row's figures as measures under their labels and its counts as count tiles.
        const figures = (m) => [dimM('Lead', sec(m.leadSec)), dimM('Cycle', sec(m.cycleSec)), dimM('Queued', sec(m.queueSec)), dimM('Waiting for room', sec(m.slotSec)),
          dimM('Building', sec(m.buildSec)), dimM('In review', sec(m.reviewSec)), dimM('Fixing', sec(m.fixSec)), dimM('In tests', sec(m.testSec)), dimM('Landing', sec(m.landSec)),
          dimM('Landed to pushed', sec(m.pushSec)), dimM('Waiting on the owner', sec(m.waitMaxSec)),
          // The diff's files, lines added and lines removed, each a part under the row's label "Diff".
          m.diff ? facts(lead('Diff'), dimN(m.diff.files, 'files'), dimM('Added', num(m.diff.added) ? `+${m.diff.added}` : NONE),
            dimM('Removed', num(m.diff.removed) ? `−${m.diff.removed}` : NONE)) : dimM('Diff', NONE),
          dimM('Weekly limit', m.limit && num(m.limit.used) ? `${m.limit.used} pts` : NONE), dimM('Tokens', tokens(m.tokens)),
          dimN(m.reviews, 'reviews'), dimN(m.fixes, 'fixes'), dimN(m.testRuns, 'test runs'), findingTiles(m.findings),
          dimN(m.rebuilds, 'rebuilds'), dimN(m.retries, 'retries'), dimM('Depth', int(m.depth)), dimN(m.followups, 'follow-ups')];
        // A step line's dollars, with how they were priced, or why it is not priced.
        const stepCost = (st) => (num(st.usd) ? `${ctx.money(st.usd, Boolean(st.estimate))}${st.override === true ? ' (priced from your override)' : ''}${st.estimate ? ` (an estimate: ${st.estimate})` : ''}` : `not priced: ${st.unpriced || 'no reason given'}`);
        const safetyFacts = (steps) => safety(steps).map((p) => p.missing ? ctx.chip('Safety checks not counted', 'warn')
          : facts(lead('Safety checks'), N(p.checks, 'checks'), M('Model', ctx.modelName(p.model)),
            M('Input', tokens(p.input)), M('From cache', tokens(p.read)), M('Output', tokens(p.output)),
            M('Cost', p.usd === null ? 'no price' : money(p.usd))));
        // A step line's session's own account: a reading it did not give is "—"; for a review, Metrics leaves out API
        // seconds, refusals, cache hits (even though REVIEWREAD records cacheHit) and models.
        const stepStats = (st) => {
          if (!st.stats || typeof st.stats !== 'object') return [];
          const ss = st.stats, isReview = st.step === 'review', parts = [];
          const tools = ss.tools && typeof ss.tools === 'object' ? Object.entries(ss.tools).filter(([, v]) => num(v)) : null;
          parts.push(M('Model replies', int(ss.turns)));
          if (!isReview) parts.push(M('API', sec(ss.apiSec)));
          // Each tool's calls a count tile under the label "Tool calls".
          parts.push(tools && tools.length ? facts(lead('Tool calls'), ...tools.map(([k, v]) => N(v, k))) : M('Tool calls', tools === null ? NONE : 'none'));
          if (!isReview) parts.push(N(int(ss.refused), 'refused'), M('Cache hits', pct(ss.cacheHit), num(ss.cacheHit) ? '%' : null), M('Ran', Array.isArray(ss.models) ? ss.models.map(ctx.modelName).join(', ') || 'none' : NONE));
          return parts;
        };
        const row = (c) => {
          const m = c.metrics || {}, key = `${c.repo}/${c.card}`;
          const tr = h('tr', 'row');
          const det = h('details', 'card-detail');
          det.open = open.has(key);
          det.addEventListener('toggle', () => { if (det.open) open.add(key); else open.delete(key); });
          const sum = h('summary', 'row-main');
          sum.append(ctx.tag(c.repo), ctx.issueLink(c), h('span', 'title', c.title || 'untitled'));
          const cell = (i, ...v) => { const td = h('td'); td.dataset.label = COLS[i]; td.append(...v); if (td.textContent === NONE) td.classList.add('unknown'); return td; };
          const cells = [cell(1, ctx.chip(c.state || 'unknown', c.state === 'blocked' ? 'warn' : 'quiet')),
            cell(2, builderSaid(m, ctx.modelName, NONE)), cell(3, money(m.usd, m.estimate === true)),
            cell(4, leadSaid(m, sec, NONE)), cell(5, `${int(m.reviews)} / ${int(m.fixes)}`)];
          const meta = h('p', 'row-meta');
          meta.append(...figures(m), ...safetyFacts(m.timeline), ...waitAndBreak(m));
          // A restarted card's figures above are those of every run of its issue; its own are "this run".
          const rr = runsOf(m, { sec, money, tokens });
          if (rr) {
            meta.append(N(rr.runs, 'runs'), dimM('In all', rr.inAll), facts(lead('this run'), dimM('Cost', rr.cost), dimM('Run', rr.run),
              dimM('Building', rr.build), dimM('In review', rr.review), dimM('Fixing', rr.fix), dimM('In tests', rr.test), dimM('Tokens', rr.tokens),
              dimN(rr.reviews, 'reviews'), dimN(rr.fixes, 'fixes'), dimN(rr.testRuns, 'test runs')));
          }
          if (m.blockClass) meta.append(ctx.chip(`blocked: ${m.blockClass}`, 'warn'));
          if (num(m.unpriced) && m.unpriced > 0) meta.append(ctx.chip(`${m.unpriced} ${m.unpriced === 1 ? 'step' : 'steps'} not priced`, 'warn'));
          // A step line is keyed by its step and its count among the steps of that name (review, review#1): the row is
          // drawn in place (ctx.patchRow), so a line stays the node of its step.
          const steps = h('ol', 'timeline'), seen = new Map();
          (Array.isArray(m.timeline) ? m.timeline : []).forEach((st) => {
            const t = h('li', 'fact-row'), n = seen.get(st.step) || 0;
            seen.set(st.step, n + 1);
            t.dataset.key = n ? `step:${st.step}#${n}` : `step:${st.step}`;
            // The step as the line's label, then its result as a chip: a review's verdict in words ("changes asked"),
            // never its code, green for passed; a failed or blocked result red, any other result but ok as a warning
            // (stateTone). Then its facts as parts.
            const review = st.step === 'review' && /^(NO-)?GO$/.test(st.result);
            const said = review ? ctx.chip(ctx.verdictSaid(st.result), st.result === 'GO' ? 'ok' : 'warn')
              : st.result && st.result !== 'ok' ? ctx.chip(String(st.result), stateTone(String(st.result), 'warn')) : null;
            const parts = [lead(st.step), said, M('Time', sec(st.sec)), M('Tokens', tokens(st.tokens)),
              M('Cost', stepCost(st))].filter(Boolean);
            // Its model and its effort, each a measure.
            if (st.model) parts.push(M('Model', ctx.modelName(st.model)), ...(st.effort ? [M('Effort', st.effort)] : []));
            // The route of a Claude session when a proxy is set (route): through the proxy, or on the subscription login.
            if (st.route === 'proxy') parts.push(ctx.chip('through the API proxy', 'quiet'));
            else if (st.route === 'subscription') parts.push(ctx.chip('on the subscription login', 'quiet'));
            if (st.counts) parts.push(findingTiles(st.counts));
            if (st.tests) {
              // The tests passed of all as a measure with its bar, then the failed and skipped as count tiles.
              const k = (v) => (num(v) ? v : NONE);
              parts.push(M('Tests passed', k(st.tests.passed), k(st.tests.total)), N(k(st.tests.failed), 'failed', 'bad'), N(k(st.tests.skipped), 'skipped'), M('Files', k(st.tests.files)));
            }
            t.append(...parts, ...stepStats(st), ...safetyFacts([st]));
            steps.append(t);
          });
          if (!steps.children.length) steps.append(h('li', 'unknown', 'no step finished yet'));
          det.append(sum, meta, steps);
          tr.append(cell(0, det), ...cells);
          return tr;
        };
        // The newest first, across every record (each record gives its own newest first). Each Conveyor's tab keeps
        // its own paging, so a tab opens at five whatever was asked of another.
        const newest = mine.slice().sort((a, b) => String(b.at || '').localeCompare(String(a.at || '')));
        const listKey = recs.length > 1 ? `cards:${rec.repo}` : 'cards';
        const fresh = (c) => Object.assign(row(c), { fresh: true });
        const rows = (cs) => ctx.list(body, cs, (c) => `${c.repo}/${c.card}`, fresh, (tr, c) => { if (tr.fresh) tr.fresh = false; else ctx.patchRow(tr, row(c)); });
        out.push(h('h3', 'group-title recent-title', 'Recent cards'), tbl, ctx.more(listKey, newest, rows, undefined, el.querySelector(`:scope > .show-more[data-list="metrics:${listKey}"]`)));
      }
      // Drawn in place (#1940, ctx.patch): the tiles, charts and tables show their new figures in the nodes they are, and
      // All numbers and a card's open timeline stay open.
      ctx.patch(el, out);
    },
  });
}());
