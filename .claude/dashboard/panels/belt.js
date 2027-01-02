// SPDX-License-Identifier: Apache-2.0
// On the belt: each card being built and where it is. Its part: {cards, cap, building (the loop's count now
// while a snapshot is behind the card records, else null), behind ([{repo, at}]: ctx.behind), pushes (each project's
// unpushed commits, suite, Landing PR and check run, for v2's Push column: dashboard_panels.sh), followups (each
// project's queued and held follow-ups, for v2's follow-up count: dashboard_panels.sh)}; a card is {repo, card,
// issue, title, url, parent, step, review, of, stepAt, landed, model, tokens, usd, reading, atEnd, live ({turns, lastOutputAt,
// action} | null), reviews, track, start, pickedAt, priorSec, earlier, totalSec, fromRecords, lane (the card at once it
// started on, 1 for Card 1, else null), cardKind (its kind: lib/cardlanes.sh), followup (a review follow-up, with or without a GitHub issue), testSkipped (its last test line was
// skipped: unless a Test run is in work again, its Test step stays drawn skipped and it waits to land)}, as `conveyor.sh snapshot` gives its
// belt (fromRecords: a card started since the kept snapshot, from the card records, with no track or cost yet). track is the six steps Build, Review, Fix,
// Test, Land, Push, each done, now, skipped, failed or todo with its measured seconds, the step in progress (at, label,
// since), reason (why Push failed), files and tests (a running test run's {run, of} and {done, of, failed}) and detail (every recorded step, shown on demand).
// Only what was measured is shown (no estimate of time from past cards): the time in the step, the
// time each finished step took, when the card was picked up and its overall time from then (a card resumed from a
// kept patch counts the earlier card's time and shows its first start). A card's row, and each step in it, is the
// same element from one refresh to the next, so only what changed is redrawn.
(function () {
  const BEAT_MS = 4000;  // the step in progress beats once in this long, with motion on
  // On Control Tower v2 (index.html: its overlay slot, parts/ct-overlays.js): the List | Stages toggle, the Card
  // Inspector and Live Activity (parts/belt-inspect.js). A row there has the Inspect button, and its own lines
  // (Done when, seats) are in its Inspector. A page with no v2 shell draws them under the row.
  const INSPECT = window.DASH_APP.use('belt-inspect', {});
  const { githubButton } = window.DASH_APP.use('release-actions');
  const v2 = INSPECT.v2;
  let view = 'list';  // v2's view of the belt: 'list' (the default) or 'stages'
  // The kinds of card a lane runs, by the id its picked line names (cardKind), as the Rules tab's lanes name them
  // (parts/rules-lanes.js).
  const LANE_KINDS = { issue: 'Issues', followup: 'Review follow-ups', test: 'Test fixes', red: 'Main-red fixes', release: 'Release fixes', hand: 'Hand branches', heal: 'Self-heals' };
  const num = (v) => typeof v === 'number' && Number.isFinite(v);
  const idleBelt = (d) => !(Array.isArray(d.behind) && d.behind.length) && !(num(d.building) && d.building > 0);
  const kindOf = (c) => (Object.prototype.hasOwnProperty.call(LANE_KINDS, c.cardKind) ? c.cardKind : 'issue');
  const kindLabel = (ctx, k, repo) => (k === 'issue' ? ctx.cap(window.DASH_TRACKER.issuePhrase(repo, null, true)) : LANE_KINDS[k]);
  // The lane card c started on ("Card 3", its picked line's), in its kind's colour (ct-board.css .lk-*), the kind named on
  // hover and to a screen reader: never the colour alone. The list row and a Stages card draw it.
  function laneChip(ctx, c) {
    const k = kindOf(c), label = kindLabel(ctx, k, c.repo), lc = ctx.chip(`Card ${c.lane}`, 'quiet');
    lc.classList.add('lane-chip', `lk-${k}`); lc.title = label; lc.setAttribute('aria-label', `Card ${c.lane}: ${label}`);
    return lc;
  }
  // A count of tokens: 950, 412k, 1.3M.
  const count = (n) => (n < 1000 ? `${n}` : n < 999500 ? `${Math.round(n / 1000)}k` : `${(n / 1e6).toFixed(1)}M`);
  function doing(c, ctx) {
    // A card waiting runs no step: what it waits for (BELT_RULES.waitWords), though its track names the landing it waits to begin.
    if (c.step === 'waiting') return ctx.cap(window.BELT_RULES.waitWords(c));
    if (c.step === 'github') return 'Waiting on GitHub';
    // The fix of a failed run on GitHub: its line (githubLine) says what failed.
    if (c.githubFix) return 'Fixing';
    // A fix is named by what started it (ctx.fixNow), never by the review it follows; its reason is the pill's hover.
    if (c.track && typeof c.track.label === 'string' && /^fix\b/.test(c.track.label)) { const f = ctx.fixNow(c.track); return f ? [f.name, f.why] : 'Fix'; }
    if (c.track && typeof c.track.label === 'string' && c.track.label) return ctx.cap(window.DASH_TRACKER.engineSaid(c.track.label, c.repo, c.track.reason));
    if (c.step === 'review') return `Review ${typeof c.review === 'number' ? c.review : ''}${c.of ? ` of ${c.of}` : ''}`.replace(/\s+/g, ' ').trim();
    return { push: 'Pushing', issue: 'Waiting for the issue to close', brief: 'Writing the brief', build: 'Building', fix: 'Fixing', tests: 'Running the changed tests', landing: 'Landing' }[c.step] || `Step: ${c.step}`;
  }
  const actionSaid = window.DASH_WORKER.words;
  // The seconds since a running step's last output, counting each second: "6 s since its last output".
  const quietText = (iso, ctx) => `${ctx.took(Math.max(0, Math.floor((Date.now() - Date.parse(iso)) / 1000)))} since its last output`;
  function quiet(iso, ctx) {
    const el = ctx.h('time', 'live-quiet');
    if (Number.isNaN(Date.parse(iso))) { el.textContent = 'last output time not read'; return el; }
    el.dateTime = iso; el.dataset.outputAt = iso;
    el.textContent = quietText(iso, ctx);
    return el;
  }
  // When the card was picked up, and its overall time from then to now (the earlier cards' seconds added: its tooltip
  // then says so, and the Card Inspector's Steps & Timeline shows those earlier attempts). List puts the start on the time chip's tooltip.
  function times(c, ctx, compact, since) {
    const h = ctx.h, box = h('span', 'card-times fact-row');
    const start = c.start || c.pickedAt;
    if (compact) {
      box.className = 'card-times chip chip-quiet';
      if (start) box.title = `Started ${ctx.when(start)}`;
      if (since) box.append('⏱ ', ctx.since(since, ''), ' · ');
    } else {
      if (!start) return box;
      box.append(ctx.text.measure('Started', ctx.when(start)));
    }
    let all = null;
    if (num(c.totalSec)) all = h('span', null, ctx.dur(c.totalSec));
    else if (c.pickedAt) all = ctx.since(c.pickedAt, '', num(c.priorSec) ? c.priorSec : 0);
    else box.append(h('span', null, 'overall time not read'));
    if (all) {
      const elapsed = ctx.earlierTip(all, c.earlier);
      if (compact) box.append('overall ', elapsed);
      else box.append(ctx.text.measure('Overall', elapsed));
    }
    return box;
  }
  // Whether card c (its track t) runs a step now, so its row says the time in this step: a step of its track in work,
  // or, with no track yet (a card read from the card records), a step begun. A track between steps, or a landed card
  // that waits for Push landed (no step in work), runs none.
  const runs = (c, t) => (t ? Array.isArray(t.steps) && t.steps.some((s) => s && s.state === 'now') : typeof c.stepAt === 'string' && c.stepAt !== '');
  // The pieces of a line in order, each [kind, value, make]: a piece whose kind and value are the ones shown stays that
  // node (its value is never compared as a node), and only a changed piece is drawn again (all of them when again). A
  // kept piece is never moved, so a focused link keeps its focus.
  function pieces(box, list, again) {
    const old = new Map(Array.from(box.children, (n) => [n.kind, n]));
    const nodes = list.map(([kind, value, make]) => {
      const key = JSON.stringify(value === undefined ? null : value), n = old.get(kind);
      if (n && n.key === key && !again) return n;
      const m = make(); m.kind = kind; m.key = key;
      if (n) n.replaceWith(m);
      return m;
    });
    // The pieces that left go first, so a kept piece is already in its place.
    Array.from(box.children).forEach((n) => { if (!nodes.includes(n)) n.remove(); });
    nodes.forEach((n, i) => { if (box.children[i] !== n) box.insertBefore(n, box.children[i] || null); });
  }

  // A card's buttons after its step track (docs/board.md, Tabs and panels: Card buttons), each sent on a second press (ctx.twice) through
  // POST /control with the card id alone (actions.json). Each is drawn only for a command the engine names in the
  // snapshot's acts, from that command's own check (actsnap(), lib/snapshot.sh), so no button is offered that its
  // command refuses: Skip tests, land (skip-tests <card> land) for land, Skip tests, fix (skip-tests <card> fix) for
  // fix, Land without it (github-checks skip <card>, an admin's alone) for github, and Stop, keep work (shut <card>) and
  // Start over (shut <card>, then retry --fresh) for shut.
  // The host's answer shows under them; a refused press gives the buttons back.
  const ACTS = {
    land: [['skip-tests-land', 'Skip tests, land', 'final', 'Click again: stop the tests of this card and land it']],
    fix: [['skip-tests-fix', 'Skip tests, fix', 'spend', 'Click again: stop the tests of this card and fix what failed, or block it if its fix rounds are used or the same failures repeat on the same base commit, main commit and staged tree']],
    github: [['skip-github', 'Land without it', 'final', 'Click again: stop the run on GitHub and land this card without it']],
    shut: [['stop-card', 'Stop, keep work', 'final', 'Click again: stop this card and keep its work'],
      ['start-over', 'Start over', 'final', 'Click again: stop this card, drop its work and build it again']],
  };
  const isAdmin = () => Boolean(window.DASH_APP.update?.isAdmin?.());
  const githubOf = (c) => window.BELT_RULES.githubLine(c, window.DASH_WORKER.current(c));
  // The line of card c's workflow on GitHub (g: githubOf()), its time counting on.
  function githubEl(ctx, c, g) {
    const el = ctx.text.fill(ctx.h('span', 'github-line'), g.before, ctx.text.repoOf(c), new Set(), 'title');
    if (g.since) el.append(' · ', ctx.since(g.since, ' so far'));
    if (g.after) el.append(` · ${g.after}`);
    return el;
  }
  // The step's pill of card c (what: doing()), as the row's meta line (passed and back null) and the Card Inspector's
  // summary draw it: "Waiting on #N (state)", a fix by what started it (its reason on hover), "Review 3 passed" before
  // the pill (passed: BELT_RULES.passedChip), or, back in Build after a landing conflict, "Back to Build" and its reason
  // in place of the pill (back: BELT_RULES.backChips; the Build step names the rebuild).
  function stepPill(ctx, c, what, passed, back) {
    const h = ctx.h;
    if (back) { const both = h('span', 'belt-now'); both.append(...back.map((x) => ctx.chip(...x))); return both; }
    const [step, why] = [].concat(what), pill = ctx.chip(step, c.githubFix ? 'warn' : c.track && c.track.reason ? 'bad' : 'info');
    if (why) ctx.tip(pill, why);
    if (!passed) return pill;
    const both = h('span', 'belt-now');
    both.append(ctx.chip(...passed), pill);
    return both;
  }
  // The live line of card c in the Card Inspector's summary: the step in progress, measured
  // (how long it has run, how far a running test run has got: its tests, else its files, ctx.testProgress), why a push
  // failed, and the running step's live fields, streamed as the session or review prints them: what it does now, its
  // model replies (turns; none for a test run, which runs no model), and how long since its last output. A press on
  // "now:" opens Live Activity with the card. The Inspector is an overlay that Live Activity takes the slot from: Esc
  // then gives the focus back to the Inspector's opener (CT_OVERLAYS.dialog with no from), never to the hidden "now:".
  function liveParts(ctx, c) {
    const h = ctx.h, t = c.track && typeof c.track === 'object' ? c.track : null;
    const since = (t && t.since) || c.stepAt;
    const parts = [ctx.since(since, ' in this step')];
    const prog = ctx.testProgress(t);
    if (prog) parts.push(h('span', 'test-progress', prog));
    // The reason in full, and on hover and tap too.
    if (t && t.reason) { const why = `Push failed: ${window.DASH_TRACKER.engineSaid(t.reason, c.repo)}`; parts.push(ctx.tip(h('span', 'failed', why), why)); }
    const live = window.DASH_WORKER.current(c);
    const actionEl = (a) => {
      const b = h('button', 'live-action', `now: ${actionSaid(a)}`);
      b.type = 'button';
      b.dataset.act = 'live-activity';
      b.title = a;
      b.addEventListener('click', () => INSPECT.activity(ctx, c, actionSaid(a), null, (from) => inspect(ctx, c, from)));
      return b;
    };
    if (live && typeof live.action === 'string' && live.action) parts.push(actionEl(live.action));
    parts.push(...activityFacts(ctx, c, live));
    return parts;
  }
  function activityFacts(ctx, c, live) {
    const parts = [], h = ctx.h;
    if (live && c.step !== 'tests' && num(live.turns) && live.turns > 0) parts.push(h('span', null, `${live.turns} model ${live.turns === 1 ? 'reply' : 'replies'}`));
    if (live && typeof live.lastOutputAt === 'string') parts.push(quiet(live.lastOutputAt, ctx));
    return parts;
  }
  // The Card Inspector's lines of card c under its title (parts/belt-inspect.js, summary): its step's pill with its
  // wait ("Waiting on #N"), "Review 3 passed" or "Back to Build" and its reason, then its live line in full.
  function inspectLines(ctx, c) {
    const h = ctx.h, step = h('div', 'insp-now'), line = h('p', 'insp-live');
    step.append(stepPill(ctx, c, doing(c, ctx), window.BELT_RULES.passedChip(c.track), window.BELT_RULES.backChips(c.track)));
    line.append(...liveParts(ctx, c));
    const g = githubOf(c);
    return [step, ...(g ? [githubEl(ctx, c, g)] : []), line];
  }
  // Keep the latest Card Inspector action box so a request finishing while another Inspector tab is open can still
  // re-enable siblings inside the detached cached S.actsBox (parts/belt-inspect.js).
  let inspectActsBox = null;
  function liveCardAct(focus) {
    const byFocus = (nodes) => Array.from(nodes).find((x) => x.dataset.focus === focus) || null;
    const btn = byFocus(document.querySelectorAll('.card-acts button[data-act]'))
      || (inspectActsBox ? byFocus(inspectActsBox.querySelectorAll('button[data-act]')) : null);
    const box = btn ? btn.closest('.card-acts') : null;
    const siblings = box ? Array.from(box.querySelectorAll('button[data-act]:not([data-act="inspect"])')).filter((x) => x !== btn) : [];
    return { btn, siblings };
  }
  // inspect: v2's Inspect button, put before the card's buttons (Inspect, Stop & keep), or null. A card with a run on
  // GitHub has Open on GitHub after Inspect.
  function cardActs(box, c, ctx, acts, inspect = null, surface = 'list') {
    if (surface === 'inspect') inspectActsBox = box;
    const h = ctx.h, af = window.ACT_FEEDBACK, entries = [];
    const all = acts.flatMap((a) => ACTS[a]).filter(([action]) => !inspect || action === 'stop-card' || action === 'skip-github');
    const gh = githubButton(h, githubOf(c)?.url);
    const lockedBy = all.find(([action]) => {
      const fbKey = `belt:${c.repo}:${c.card}:${action}`;
      const st = af?.stateOf?.(fbKey);
      return st && st.focus === `${fbKey}:${surface}` && (st.phase === 'run' || st.phase === 'ok' || (st.phase === 'bad' && st.taken));
    })?.[0] || null;
    for (const [action, label, tier, again] of all) {
      const fbKey = `belt:${c.repo}:${c.card}:${action}`;
      const focus = `${fbKey}:${surface}`;
      const b = h('button', 'btn', inspect && action === 'stop-card' ? 'Stop & keep' : label);
      b.type = 'button';
      b.dataset.act = action;
      b.dataset.focus = focus;
      const run = () => {
        const live = liveCardAct(focus);
        const [running, doneVerb] = af?.verbs(action) || ['Working', 'Done'];
        const ctrl = af?.start({ key: fbKey, focus, btn: live.btn, repo: c.repo, page: 'On the belt', dest: 'live', sub: 'active', multiRepo: true, running, done: doneVerb, onRetry: run });
        if (af && !ctrl) return;
        live.siblings.forEach((x) => { x.disabled = true; x.dataset.afLock = '1'; });
        window.DASH_APP.controlSaid(ctx, { action, args: [c.card], repo: c.repo }).then((r) => {
          if (r.ok) {
            ctrl?.ok({ doneText: doneVerb, detail: r.said || undefined, keepDisabled: true });
          } else {
            if (!r.taken) liveCardAct(focus).siblings.forEach((x) => { x.disabled = false; delete x.dataset.afLock; });
            ctrl?.fail({ reason: r.taken || r.localError ? r.said : `Not done: ${r.said}`, taken: r.taken, takenTitle: `${doneVerb} with warning` });
          }
        });
      };
      ctx.twice(b, tier, again, run);
      entries.push([action, fbKey, b]);
    }
    box.hidden = all.length === 0 && !inspect && !gh;
    box.replaceChildren(...(inspect ? [inspect] : []), ...(gh ? [gh] : []), ...entries.map(([, , b]) => b));
    // Apply feedback after inserting into box (so .af-why attaches) and before sibling locking (so paintButton keeps
    // the Try again handler for a previously refused sibling while another action holds the lock).
    for (const [action, fbKey, b] of entries) {
      af?.apply(b, fbKey);
      if (lockedBy && lockedBy !== action) { b.disabled = true; b.dataset.afLock = '1'; }
    }
  }
  // Only the commands this Board knows, each once (Object.hasOwn: not a name such as toString), of card c's acts, and
  // github for an admin alone: the server refuses another user's.
  const canOf = (c) => (Array.isArray(c.acts) ? [...new Set(c.acts)].filter((a) => typeof a === 'string' && Object.hasOwn(ACTS, a) && (a !== 'github' || isAdmin())) : []);
  // v2: card c's Card Inspector (parts/belt-inspect.js), at tab or the one it showed, with the card's buttons on
  // Seats & Actions and its step and live lines in its summary (inspectLines). from: the control pressed.
  const inspect = (ctx, c, from, tab = null) => INSPECT.open(ctx, c, { tab, from, acts: (box, x) => cardActs(box, x, ctx, canOf(x), null, 'inspect'), lines: (x) => inspectLines(ctx, x) });
  window.DASH_APP.beltCard = { doing, inspect };
  function inspectButton(ctx, li) {
    const b = ctx.h('button', 'btn btn-primary', 'Inspect');
    b.type = 'button';
    b.dataset.act = 'inspect';
    b.title = 'Open the Card Inspector: steps and timeline, reviews, Done when, seats and actions';
    b.addEventListener('click', () => { if (li.card) inspect(ctx, li.card, b); });
    return b;
  }
  // What a Stages card draws and does (parts/belt-inspect.js, stages): its Inspector, its lane chip, its time in the step
  // and its cost and tokens as the list row counts them, its `now:` line in words, and its Live Activity.
  const openActivity = (ctx, c, from) => INSPECT.activity(ctx, c, actionSaid(c.live.action), from, (f) => inspect(ctx, c, f));
  const stageUi = (ctx) => ({
    badges: (c) => stepBadges(ctx, c),
    open: (c, from) => inspect(ctx, c, from),
    lane: (c) => laneChip(ctx, c),
    said: actionSaid,
    live: (c, from) => openActivity(ctx, c, from),
    facts: (c) => {
      const t = c.track && typeof c.track === 'object' ? c.track : null, since = (t && t.since) || c.stepAt;
      const tok = c.tokens && num(c.tokens.claude) && num(c.tokens.codex) ? c.tokens.claude + c.tokens.codex : null;
      const cost = c.reading && num(c.usd) ? `${ctx.money(c.usd, c.estimate === true)}${tok !== null ? ` · ${count(tok)} tokens` : ''}` : 'no reading yet';
      return [since ? ctx.since(since, ' in this step') : ctx.h('span', null, 'time not read'), ctx.h('span', 'live-cost', cost)];
    },
  });
  function stepBadges(ctx, c) {
    const box = ctx.h('span', 'belt-models');
    for (const b of window.DASH_TRACK_RULES.modelSteps(c.track)) {
      const badges = ctx.metaPills(b, { usd: c.usd, done: c.done?.usd }, c.track.records || []);
      badges.prepend(ctx.h('span', 'ct-muted', b.name));
      box.append(badges);
    }
    box.hidden = !box.childNodes.length;
    return box;
  }
  const seats = window.DASH_APP.use('seat-menus', {});
  function usageStrip(ctx, d) {
    const DA = window.DASH_APP, h = ctx.h, machine = DA.partData('machine'), board = DA.partData('board'), health = DA.partData('health');
    const rows = window.BELT_RULES.usageRows(machine, board, health, d.cards, ctx.only(), seats);
    const strip = h('section', 'belt-limits'), grid = h('div', 'belt-usage-grid');
    const title = h('div', 'belt-usage-head');
    title.append(h('h3', null, 'LLM & CLI Usage Limits (All Project Seats)'));
    for (const [id, label] of [['rules', 'Guard limits →'], ['health', 'Quota health →']]) {
      const link = h('a', 'btn btn-quiet', label);
      link.href = ctx.panelHref(id);
      title.append(link);
    }
    const overview = h('div', 'belt-overview');
    const { totals, quotas, pick, split, landed, limits } = window.BELT_RULES.usageSummary(machine, ctx.only(), rows, d.cards);
    const tile = (label, value, detail) => {
      const box = ctx.text.measure(label, value);
      box.append(h('span', 'belt-sub', detail || 'Not reported'));
      overview.append(box);
      return box;
    };
    const state = totals?.state;
    tile('Loop status', state ? ctx.chip(DA.machineStateLabel(state), DA.machineTone(state)) : 'Not reported',
      pick ? `Latest pick here: ${ctx.when(pick)}` : 'No pick time reported');
    const used = activeCount(d);
    const slots = tile('Active slots', num(d.cap) ? `${used} / ${d.cap}` : used, split);
    if (Number.isInteger(d.cap) && d.cap > 0) {
      slots.querySelector('.fact-value').append(ctx.text.slotPips(d.cap, used));
    }
    const spend = num(totals?.todayUsd) ? ctx.money(totals.todayUsd, totals.todayEstimate > 0) : 'Not priced';
    const priced = tile('Today spend', spend, num(totals?.todayUsd) && `${landed ?? 'Count not reported'} landed · ${used} active`);
    const spendSplit = DA.costSplitText?.(totals?.todayParts, ctx);
    if (spendSplit) priced.title = spendSplit;
    if (totals?.todayLeftOut > 0) priced.lastChild.append(' ', ctx.chip(`${totals.todayLeftOut} unpriced`, 'warn'));
    const tone = rows.some((r) => r.status[1] === 'bad') ? 'bad' : rows.some((r) => r.status[1] === 'warn' || (r.readAt && DA.oldReading(r.readAt))) ? 'warn' : 'ok';
    tile('LLM / CLI quotas', rows.length ? ctx.chip(`${quotas} / ${rows.length} read`, tone) : 'Not reported', limits);
    const section = h('div', 'belt-usage-section');
    section.append(title, grid);
    strip.append(overview, section);
    if (!rows.length) grid.append(h('p', 'board-from', 'No project seat readings. Check the project models in Rules.'));
    if (!health || health.limitError) grid.append(h('p', 'board-from', health?.limitError || 'Health did not report usage limits.'));
    for (const r of rows) {
      const tile = h('article', 'belt-usage'), head = h('div', 'belt-usage-head');
      tile.dataset.cli = r.cli;
      head.append(h('strong', `chip cli-${r.cli}`, r.title), ...r.names.map((n) => h('span', 'chip chip-quiet', n)));
      const old = r.readAt && (DA.oldReading(r.readAt) || r.error);
      if (old && r.status[1] === 'bad') head.append(ctx.chip(...r.status));
      if (old) {
        head.append(ctx.chip('Old reading', 'warn'));
        if (!Number.isNaN(Date.parse(r.readAt))) {
          const age = h('span', 'ct-muted');
          age.append(ctx.since(r.readAt, ' ago'));
          head.append(age);
        }
      } else head.append(ctx.chip(...r.status));
      tile.append(head);
      function bar(label, { pct, mark, reset, hit, full }, value) {
        const line = h('div', 'belt-usage-line');
        const used = value || (num(pct) ? `${Math.round(pct)}%` : 'Not reported');
        const guard = num(mark) ? `Guard ${mark}%` : '';
        const reading = h('span', 'belt-reading');
        reading.append(h('strong', null, used));
        if (reset) reading.append(h('span', 'ct-muted', ` · Resets ${ctx.when(reset)}`));
        line.append(h('span', null, label), reading);
        const meter = DA.meter(pct, mark, hit || full ? 'bad' : old || !num(pct) ? 'warn' : 'ok', `${label} ${used} ${guard}`);
        if (guard) {
          const tick = meter.querySelector('.ct-meter-mark');
          tick.dataset.label = `${mark}%`;
          tick.title = guard;
        }
        tile.append(line, meter);
      }
      if (r.cli === 'api') {
        const cap = r.api?.limitUsd > 0 ? ctx.money(r.api.limitUsd) : 'No cap';
        bar('Weekly API cap', r.week, num(r.api?.spentUsd) ? `${ctx.money(r.api.spentUsd)} / ${cap}` : null);
      } else {
        if (r.week) bar('Weekly limit', r.week);
        if (r.five) bar('5-hour window', r.five);
      }
      if (r.message) {
        const message = h('div', 'belt-usage-line');
        ctx.text.fill(message, r.message, null, new Set(), 'title');
        tile.append(message);
      }
      const note = h('div', 'ct-muted');
      ctx.text.fill(note, [r.repo, r.account, ['codex', 'api'].includes(r.cli) && 'Board machine', r.error].filter(Boolean).join(' · '), null, new Set(), 'title');
      tile.append(note);
      grid.append(tile);
    }
    const toolbar = h('div', 'belt-usage-head');
    if (view === 'list') for (const p of window.BELT_RULES.pushBoxes(d.pushes)) {
      if (!p.unknown && !p.unpushed.length && d.pushes.some((x) => x?.repo === p.repo && Array.isArray(x.unpushed))) toolbar.append(ctx.tag(p.repo), ctx.chip('All pushed', 'ok'));
    }
    if (toolbar.childNodes.length) strip.append(toolbar);
    return strip;
  }
  // v2's List | Stages toggle, in the panel's heading: the view pressed shows at once.
  function viewToggle(ctx) {
    const box = ctx.h('span', 'seg belt-view');
    box.setAttribute('role', 'group');
    box.setAttribute('aria-label', 'On the Belt view');
    [['list', 'List'], ['stages', 'Stages']].forEach(([k, label]) => {
      const b = ctx.h('button', view === k ? 'active' : null, label);
      b.type = 'button';
      b.dataset.beltView = k;
      b.setAttribute('aria-pressed', String(view === k));
      b.addEventListener('click', () => { if (view !== k) { view = k; ctx.redraw(); } });
      box.append(b);
    });
    return box;
  }

  function pushRowActions(li, { b, push, track }, ctx) {
    const h = ctx.h, head = h('div', 'row-main'), meta = h('p', 'row-meta');
    li.classList.add('pb-actions');
    head.append(h('span', 'issue', 'Push'), h('span', 'title', push.head));
    meta.append(ctx.chip(push.tag, push.tone));
    if (push.actionsWait) {
      if (push.started) meta.append(ctx.text.measure('Since', ctx.clock(push.started)));
      if (push.retryAt) meta.append(ctx.text.measure('Next try', ctx.clock(push.retryAt)));
    } else {
      if (push.started) meta.append(ctx.text.measure('Started', ctx.clock(push.started)));
      if (push.actionsRun && push.actionsMachines) meta.append(ctx.text.measure('Machines', `${push.actionsMachines} on GitHub`));
      if (push.actionsFailed && typeof push.tookSec === 'number') {
        const m = Math.floor(push.tookSec / 60), s = Math.round(push.tookSec % 60);
        meta.append(ctx.text.measure('Took', m > 0 ? `${m}m ${s}s` : `${s}s`));
      }
    }
    meta.append(ctx.tag(b.repo));
    const parts = [head, meta];
    if (push.actionsRun && push.bar) {
      const mid = h('div', 'pb-mid');
      const bar = h('progress', 'pb-prog');
      bar.max = push.bar.chosen;
      bar.value = push.bar.done;
      bar.setAttribute('aria-label', push.bar.progress);
      mid.append(h('strong', null, push.bar.progress), bar);
      parts.push(mid);
    } else if (push.actionsFailed) {
      const mid = h('div', 'pb-mid');
      const total = push.chosenCount || push.failedFiles.length;
      const summary = `${push.failedFiles.length} of ${total} test files failed`;
      const bar = h('progress', 'pb-prog pb-prog-bad');
      bar.max = 100; bar.value = 100; bar.setAttribute('aria-label', summary);
      mid.append(h('strong', null, summary), bar);
      if (push.failedFiles.length) {
        const ul = h('ul', 'release-reasons');
        for (const file of push.failedFiles) {
          const item = h('li');
          item.append(h('code', 'why-code', file), ' failed again when it ran alone. A fix card starts.');
          ul.append(item);
        }
        mid.append(ul);
      }
      parts.push(mid);
    } else if (push.actionsWait) {
      const mid = h('div', 'pb-mid'), p = h('p', null);
      ctx.text.fill(p, `GitHub says: ${push.githubReason || 'no reason given'}. Nothing was pushed to main.`, ctx.text.repoOf(b), new Set(), 'text-sentence');
      mid.append(p);
      parts.push(mid);
    }
    const line = h('div', 'track-line'), steps = h('ol', 'track6'), acts = h('div', 'answer card-acts');
    ctx.drawTrack(steps, track);
    const af = window.ACT_FEEDBACK, fbEntries = [];
    const sendAct = (action, args, btn, fbKey) => {
      const [running, doneVerb] = af?.verbs(action, args) || ['Working', 'Done'];
      const ctrl = af?.start({ key: fbKey, focus: fbKey, btn, repo: b.repo, page: 'On the belt', dest: 'live', sub: 'active', multiRepo: true, running, done: doneVerb, onRetry: () => sendAct(action, args, btn, fbKey) });
      if (af && !ctrl) return;
      if (!af) btn.disabled = true;
      window.DASH_APP.controlSaid(ctx, { action, args, repo: b.repo }).then((r) => {
        if (r.ok) ctrl?.ok({ doneText: doneVerb, detail: r.said || undefined });
        else ctrl?.fail({ reason: r.taken || r.localError ? r.said : `Not done: ${r.said}`, taken: r.taken, takenTitle: `${doneVerb} with warning` });
      }).finally(() => { if (!af) btn.disabled = false; ctx.redraw(); });
    };
    const mkBtn = (label, cls, action, args) => {
      const fbKey = `belt:${b.repo}:push:${action}${args.length ? ':' + args.join(':') : ''}`;
      const btn = h('button', `btn ${cls}`, label);
      btn.type = 'button';
      btn.dataset.act = action;
      btn.dataset.focus = fbKey;
      btn.addEventListener('click', () => sendAct(action, args, btn, fbKey));
      fbEntries.push([fbKey, btn]);
      return btn;
    };
    if (push.actionsUrl) {
      const a = h('a', 'btn btn-quiet', 'Open on GitHub');
      a.href = push.actionsUrl; a.target = '_blank'; a.rel = 'noopener';
      acts.append(a);
    }
    if (push.actionsRun) {
      acts.append(mkBtn('Cancel push', 'btn-quiet', 'push-stop', []));
    }
    if (push.actionsWait) {
      acts.append(mkBtn('Try again', 'btn-primary', 'push-now', []));
      acts.append(mkBtn('Test on this machine this time', 'btn-quiet', 'push-now', ['--local']));
    } else {
      const offer = globalThis.DASH_PUSH_ANYWAY?.offer?.({ unpushed: b.unpushed, pushing: b.pushing, last: b.pushLast, error: b.pushError, fullTest: b.fullTest });
      if (offer) {
        const fbKey = `belt:${b.repo}:push:push-anyway`;
        const anyway = h('button', 'btn btn-final', 'Push anyway');
        anyway.type = 'button';
        anyway.dataset.act = 'push-anyway';
        anyway.dataset.focus = fbKey;
        anyway.addEventListener('click', () => {
          if (anyway.dataset.armed !== '1') {
            anyway.dataset.armed = '1';
            anyway.textContent = `Click again: ${offer.ask}`;
            return;
          }
          sendAct('push-anyway', [offer.at], anyway, fbKey);
        });
        fbEntries.push([fbKey, anyway]);
        acts.append(anyway);
      }
    }
    line.append(steps, acts);
    parts.push(line);
    if (!push.undivided) {
      const cards = push.current.length ? push.current : push.waiting;
      const fold = h('details', 'landed-build-details'), list = h('ul', 'pb-ul');
      fold.dataset.key = 'In this push'; fold.open = true;
      fold.append(h('summary', null, `In this push (${cards.length})`), list);
      for (const c of cards) {
        const row = h('li', 'pb-li'), title = h('span', 'title');
        ctx.text.fill(title, c.title || 'not known', ctx.text.repoOf(c), new Set(), 'title');
        row.append(h('span', 'num', ctx.clock(c.time)), ctx.issueLink(c), title,
          h('span', 'num row-cost', ctx.money(c.usd, c.estimate === true)));
        list.append(row);
      }
      parts.push(fold);
    }
    ctx.patch(li, parts);
    for (const [fbKey, btn] of fbEntries) af?.apply(btn, fbKey);
    window.ACT_FEEDBACK?.sync?.(li);
  }

  function pushRow(li, { b, push, waiting, track }, ctx) {
    if (push.actions) return pushRowActions(li, { b, push, track }, ctx);
    li.classList.remove('pb-actions');
    const h = ctx.h, head = h('div', 'row-main'), meta = h('p', 'row-meta');
    head.append(h('span', 'issue', waiting ? 'Next push' : 'Push'),
      h('span', 'title', waiting ? push.text : push.head));
    if (push.pr) {
      const label = h('span', null, push.text);
      meta.append(ctx.chip(push.tag, push.tone), push.url ? ctx.text.linkTo(label, push.url) : label);
      if (push.at) meta.append(ctx.clock(push.at));
      meta.append(ctx.tag(b.repo));
      return ctx.patch(li, [head, meta]);
    }
    const times = h('span', 'card-times fact-row');
    if (waiting) times.append(ctx.text.measure('Oldest landed', ctx.clock(push.waiting.at(-1).time)));
    else {
      times.append(ctx.text.measure('Started', ctx.clock(push.started)),
        ctx.text.measure('Commit', push.commit || 'not known'));
    }
    meta.append(times, ctx.chip(push.tag, push.tone));
    if (push.running) meta.append(ctx.since(push.at));
    meta.append(...window.UNITS.pushWarning(h, push));
    if (waiting) meta.append(ctx.text.measure(...push.facts[0]));
    else for (const value of push.text.split(' · ')) meta.append(h('span', null, value));
    meta.append(ctx.tag(b.repo));
    const parts = [head, meta];
    if (push.file) parts.push(window.UNITS.pushFile(h, push));
    if (push.bar) {
      const bar = h('progress', 'pb-prog');
      bar.max = push.bar.chosen;
      bar.value = push.bar.done;
      bar.setAttribute('aria-label', push.bar.progress);
      parts.push(bar);
    }
    const line = h('div', 'track-line'), steps = h('ol', 'track6'), acts = h('div', 'answer card-acts');
    ctx.drawTrack(steps, track);
    line.append(steps, acts);
    parts.push(line);
    if (waiting) {
      const [, now, ...notes] = window.DASH_APP.pushPair(b, ctx, ctx.redraw, 'belt:' + b.repo);
      acts.append(now);
      parts.push(...notes);
    } else {
      const open = h('button', 'btn btn-quiet', 'Open Push & Checks');
      open.type = 'button';
      open.addEventListener('click', () => INSPECT.pushLink(ctx, b.repo).click());
      acts.append(open);
    }
    if (!waiting && push.facts.length) {
      const facts = h('dl', 'pb-dl');
      for (const [label, value] of push.facts) {
        const dd = h('dd');
        if (window.UNITS.pushFileLabel(label)) dd.append(h('code', null, value));
        else ctx.text.fill(dd, value, ctx.text.repoOf(b), new Set(), 'text-sentence');
        facts.append(h('dt', null, label), dd);
      }
      parts.push(facts);
    }
    if (push.merge) {
      const row = h('p', 'row-meta');
      row.append(ctx.text.measure('To merge', window.UNITS.pushMerge(h, push.merge)));
      parts.push(row);
    }
    for (const [label, cards] of [['In this push', push.current], ['Waiting for the next push', push.waiting]]) {
      if (push.undivided) break;
      const fold = h('details', 'landed-build-details'), list = h('ul', 'pb-ul');
      fold.dataset.key = label;
      fold.open = true;
      fold.append(h('summary', null, label + ' (' + cards.length + ')'), list);
      for (const c of cards) {
        const row = h('li', 'pb-li'), title = h('span', 'title');
        ctx.text.fill(title, c.title || 'not known', ctx.text.repoOf(c), new Set(), 'title');
        row.append(h('span', 'num', ctx.clock(c.time)), ctx.issueLink(c), title,
          h('span', 'num row-cost', ctx.money(c.usd, c.estimate === true)));
        list.append(row);
      }
      parts.push(fold);
    }
    ctx.patch(li, parts);
    window.ACT_FEEDBACK?.sync?.(li);
  }

  // A snapshot behind the card records uses the loop's own count.
  const activeCount = (d) => num(d.building) ? d.building : d.cards.filter((c) => !c.landed && !c.offCap).length;
  function slotCount(d) {
    const n = activeCount(d);
    return num(d.cap) ? `${n} of ${d.cap}` : n;
  }
  const HELP = [
    'Each card goes through Build, Review and Land, and Test when its project runs it. One push then takes every landing that waits. With Run the Test step Off, Test shows only on a card whose tests failed, run now or were skipped. ▶ marks the step in work.',
    'The count is cards building, of the Cards at once limit in Rules. Fix N is fix round N.',
  ];
  function beltHeader(ctx, el, d) {
    const panel = el.parentElement, head = panel.querySelector(':scope > .panel-head');
    const old = panel.querySelector(':scope > .belt-limits'), strip = usageStrip(ctx, d);
    if (old) ctx.patch(old, Array.from(strip.childNodes));
    else head.before(strip);
    if (head.querySelector('.belt-help')) return;
    const help = ctx.h('button', 'btn btn-quiet belt-help', '?'), lines = ctx.h('div', 'belt-guide');
    help.type = 'button';
    help.setAttribute('aria-label', 'On the Belt help');
    help.setAttribute('aria-expanded', 'false');
    lines.hidden = true;
    for (const text of HELP) lines.append(ctx.h('p', 'help-line', text));
    help.addEventListener('click', () => {
      lines.hidden = !lines.hidden;
      help.setAttribute('aria-expanded', String(!lines.hidden));
    });
    head.append(help, lines);
  }
  window.DASH_APP.panel({
    id: 'belt',
    reads: ['machine', 'health', 'board'],
    title: 'On the belt',
    size: 'wide',
    tab: 'overview',
    order: 4,
    projects: true,  // filtered to one project, cap is that project's own (the part's byRepo)
    rows: 5,  // a card is four lines: five of them fill the panel's default length
    help: document.getElementById('overlay-bg') ? [] : HELP.map((line) => ['.panel-head', 'afterend', line]),
    // Every card on the belt counts against the cap, in any step and waiting or not, but one that lands or is parked on a decision (offCap)
    // or has landed and waits for its push or for its issue to close, as the Cards building tile of the head counts them
    // (head.js). While a project's snapshot is behind its card records, the count is the loop's own now (the part's building, from
    // loop.json: dashboard.sh), not the cards it shows.
    count: slotCount,
    // A belt shown from a snapshot behind the card records is never "empty": cards may have begun since. On v2 it is
    // never empty either: its count of the cap, the List | Stages toggle and the Push column show with no card too, and
    // the list has its own empty state (render).
    isEmpty: (d) => !v2() && d.cards.length === 0 && idleBelt(d),
    empty(el, ctx) { el.append(ctx.state('empty', 'The belt is empty', 'Conveyor builds no card now.')); },
    error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read the belt', message)); },
    // Each second, whether or not a new snapshot came: the time since a running step's last output counts on, and
    // the step in progress beats now and then (a short motion replayed by the clock, none under reduced motion).
    tick(el, ctx) {
      if (el.snapshotTimes) ctx.behind(el, window.BELT_RULES.ageLines(el.snapshotTimes, Date.now(), ctx.feed()));
      // Both the List and the open Inspector show time since the worker's last output.
      const insp = el.ownerDocument.getElementById('card-inspect');
      [el, insp].flatMap((root) => root ? Array.from(root.querySelectorAll('time[data-output-at]')) : []).forEach((n) => {
        const text = quietText(n.dataset.outputAt, ctx);
        if (n.textContent !== text) n.textContent = text;
      });
      // A step in progress grows on its card's timeline (in the open Inspector), its time counting on; nothing else on
      // the page moves.
      INSPECT.tick();
      if (!ctx.motion()) return;
      const t = Date.now();
      if (t - (el.beatAt || 0) < BEAT_MS) return;
      el.beatAt = t;
      // The beats restart with no forced layout (no read of offsetWidth): the class goes off from all now and comes
      // back on in a later frame. The frame's own style step must see the class off first, and frame callbacks run
      // before that step, so the class comes back in the frame after the next one.
      // The open Card Inspector's timeline (a belt card's every step) beats as the rows do.
      const chips = [el, insp].flatMap((x) => (x ? Array.from(x.querySelectorAll('.step6[data-state="now"] .step-chip, .tl-item[data-state="now"] .tl-bar')) : []));
      if (!chips.length) return;
      chips.forEach((c) => c.classList.remove('beat'));
      const on = () => chips.forEach((c) => c.classList.add('beat'));
      if (typeof window.requestAnimationFrame !== 'function') { on(); return; }
      window.requestAnimationFrame(() => window.requestAnimationFrame(on));
    },
    render(el, d, ctx) {
      const h = ctx.h;
      // After the count, the follow-ups: on v2, those queued and held in scope (followups, BELT_RULES.queuedFollowups);
      // else the follow-up cards on the belt (followup: with or without a GitHub issue), each once, but one that landed
      // and waits for its push or for its issue to close, as the count leaves it out: "2 follow-ups". None with none.
      const ct = v2(), was = el.ownerDocument.activeElement, toggled = Boolean(was && was.dataset && was.dataset.beltView);
      const fu = ct ? window.BELT_RULES.queuedFollowups(d.followups, d.cards)
        : new Set(d.cards.filter((c) => c && c.followup === true && !c.landed).map((c) => `${c.repo}:${c.card}`)).size;
      // On v2, the List | Stages toggle follows (viewToggle): the list or the Stages board shows (parts/belt-inspect.js).
      const toggle = ct ? viewToggle(ctx) : null;
      ctx.headActs(...(toggle ? [toggle] : []), ...(fu ? [ctx.chip(`${fu} ${fu === 1 ? 'follow-up' : 'follow-ups'}${ct ? ' queued or held' : ''}`, 'info')] : []));
      if (toggled && toggle) ctx.focusQuiet(toggle.querySelector(`[data-belt-view="${was.dataset.beltView}"]`));
      if (!el.firstChild) el.append(h('ul', 'rows belt'), h('div', 'belt-stages'), ctx.state('empty', 'The belt is empty', 'Conveyor builds no card now.'));
      const board = el.querySelector(':scope > .belt-stages'), idle = board.nextElementSibling;
      const list = el.querySelector(':scope > .belt');
      if (ct) beltHeader(ctx, el, d);
      list.hidden = ct && view === 'stages';
      board.hidden = !(ct && view === 'stages');
      const rows = ct && view === 'list' ? window.UNITS.beltRows(d) : d.cards;
      idle.hidden = !(ct && view === 'list' && rows.length === 0 && idleBelt(d));
      if (!board.hidden) INSPECT.stages(ctx, board, d.cards, d.pushes, stageUi(ctx));
      // A panel drawn whole (ctx.whole: a new time format, project or model name) keeps no row as it was.
      // Skip hidden list reconciliation while Stages view is active; toggling back to List triggers ctx.redraw() (ctx.whole).
      const again = ctx.whole;
      if (!list.hidden) ctx.list(list, rows, (c) => c.batchPush ? 'push:' + c.repo : `${c.repo}:${c.card}`, (item) => {
        if (item.batchPush) return h('li', 'row belt-card pb-card');
        const li = h('li', 'row belt-card');
        const line = h('div', 'track-line'), acts = h('div', 'answer card-acts');
        line.append(h('ol', 'track6'));
        li.append(h('div', 'row-main'), h('div', 'row-meta'), line);
        (ct ? li : line).append(acts);
        return li;
      }, (li, c) => {
        if (c.batchPush) return pushRow(li, c.batchPush, ctx);
        // A card whose part is as it was keeps its row as it is: one card's new figures redraw only that card.
        const can = canOf(c), json = JSON.stringify([c, can]);
        if (li.json === json && !again) return;
        li.json = json;
        li.card = c;
        const [head, meta, line] = li.children, track = line.firstChild, acts = ct ? li.children[3] : line.children[1];
        // Each part of the row is drawn again only when what it shows changed (its key, kept on the node).
        const redo = (node, key) => { const k = JSON.stringify(key); if (node.key === k && !again) return false; node.key = k; return true; };
        const what = doing(c, ctx);
        // Each piece of the head (the reference, the title, the parent, the lane) is drawn again only when what it shows
        // changed (pieces), never the issue link that may hold the focus. The title is the same node from one refresh to the next, its
        // text set in place only when the title changed (title.said), as a finding's title is drawn as its parts after
        // (textParts), so its text is not the title's.
        const said = c.title || 'untitled', heads = [];
        const titlePart = ['title', null, () => h('span', 'title')];
        if (ct) { const kl = kindLabel(ctx, kindOf(c), c.repo); heads.push(['kind', `${kindOf(c)}:${kl}`, () => ctx.chip(kl, 'info')]); }
        heads.push(['link', [c.issue, c.name, c.part, c.url], () => {
          const link = ctx.issueLink(c);
          if (!ct) return link;
          const tag = ctx.tag(c.repo);
          tag.append(link);
          return tag;
        }]);
        if (!ct) heads.push(titlePart);
        if (typeof c.parent === 'number' && c.parent > 0) heads.push(['parent', c.parent, () => h('span', 'parent', `↳ #${c.parent}`)]);
        // The lane it started on ("Card 3", its picked line's), in its kind's colour (ct-board.css .lk-*), the kind named
        // on hover and to a screen reader: never the colour alone.
        if (Number.isInteger(c.lane) && c.lane >= 1) heads.push(['lane', [c.lane, kindOf(c), kindLabel(ctx, kindOf(c), c.repo)], () => laneChip(ctx, c)]);
        if (ct) {
          const back = window.BELT_RULES.backChips(c.track);
          heads.push(['pill', [what, c.track?.reason, back, Boolean(c.githubFix)], () => stepPill(ctx, c, what, null, back)]);
          INSPECT.noteChips(ctx, c).forEach((chip, i) => heads.push([`note${i}`, chip.outerHTML, () => chip]));
          heads.push(titlePart);
        }
        pieces(head, heads, again);
        const title = head.querySelector('.title');
        // On v2 through the Board's shared text part (a code span for text in backticks), as the Inspector draws it.
        if (title.said !== said) {
          title.said = said;
          if (ct) { title.replaceChildren(); ctx.text.fill(title, said, ctx.text.repoOf(c), new Set(), 'title'); } else title.textContent = said;
        }
        // The dollars and the tokens (the builder's and the reviewer's together) are the finished steps and the running one so far; before
        // any token is read there is no figure, and when the running session's route reports no usage until it ends (atEnd), it says so.
        const tok = c.tokens && num(c.tokens.claude) && num(c.tokens.codex) ? c.tokens.claude + c.tokens.codex : null;
        // Keep dollars and tokens together as the cost changes.
        // The effort the step runs at beside its model, as the seat lines name it (board.js seatText()); none known, the model alone.
        // A card the snapshot reader added from the card records (fromRecords: in no full build yet) has no model or
        // cost yet: the next snapshot gives them. A step with no model says what it does (BELT_RULES.idleWords). A
        // card whose test was skipped (BELT_RULES.testSkippedNow) skipped its own tests (under teststep=solo, hidden tests still run).
        const t = c.track && typeof c.track === 'object' ? c.track : null;
        const skipped = window.BELT_RULES.testSkippedNow(c);
        const model = c.fromRecords === true ? 'new card: details come with the next snapshot' : (c.model ?`${ctx.modelName(c.model, c.repo)}${typeof c.effort === 'string' && c.effort ? ` at ${c.effort}` : ''}` : '') || window.BELT_RULES.idleWords(c);
        // Keep the cost and its token count in place as the step runs.
        const since = runs(c, t) && (t?.since || c.stepAt);
        const time = ['times', [c.start, c.pickedAt, c.totalSec, c.priorSec, c.earlier, since], () => times(c, ctx, ct, since)];
        const modelPart = ['model', [model, c.cli], () => ct && c.model
          ? h('span', `chip belt-model cli-${c.cli || seats.cliOf(null, c.model)}`, model) : h('span', null, model)];
        const metas = ct ? [modelPart, time] : [time, ['pill', [what, Boolean(t?.reason)], () => stepPill(ctx, c, what, null, null)]];
        if (!ct) {
          if (since) metas.push(['since', since, () => ctx.since(since, ' in this step')]);
          metas.push(['repo', c.repo, () => ctx.tag(c.repo)], modelPart);
        }
        const g = githubOf(c);
        if (g) metas.unshift(['github', g, () => githubEl(ctx, c, g)]);
        metas.push(['cost', [c.card, c.reading, c.atEnd], () => {
          const s = h('span', ct ? 'live-cost chip chip-quiet' : 'live-cost');
          if (c.reading) {
            const usd = h('span', 'num');
            s.append(ct ? usd : ctx.text.measure('Cost so far', usd), ctx.text.count('', 'tokens'));
          } else s.append(c.atEnd === true ? 'cost shown when the step ends' : 'no reading yet');
          return s;
        }]);
        const dw = window.BELT_RULES.doneCount(c.doneWhen);
        if (ct && dw) metas.push(['dw', dw, () => ctx.chip(`DW ${dw}`, c.doneWhen.met === c.doneWhen.items ? 'ok' : 'warn')]);
        pieces(meta, metas, again);
        const cost = meta.querySelector('.live-cost');
        if (c.reading) {
          const usdKey = JSON.stringify([c.usd, c.estimate === true]);
          if (cost.usdKey !== usdKey) {
            cost.usdKey = usdKey;
            ctx.number(`usd:${c.card}`, c.usd, (v) => ctx.money(v, c.estimate === true), cost.querySelector('.num'));
          }
          const tile = cost.lastChild, n = tok !== null ? count(tok) : '';
          tile.hidden = tok === null;
          if (tile.firstChild.textContent !== n) { tile.firstChild.textContent = n; tile.classList.toggle('fact-zero', tok === 0); }
        }
        // Its skipped Test step stays drawn as the track gives it, with the rule Skip the Test step on too.
        track.hidden = !ctx.track(track, t, skipped ? false : c.testSkip, ct && !c.landed, c.repo);
        if (ct) {
          let fold = line.querySelector('.belt-steps');
          const badges = stepBadges(ctx, c);
          if (badges.hidden) fold?.remove();
          else {
            if (!fold) {
              fold = h('details', 'belt-steps');
              fold.append(h('summary', null, 'Step models'));
              line.append(fold);
            }
            fold.querySelector('.belt-models')?.remove();
            fold.append(badges);
          }
          const progress = ctx.testProgress(t);
          line.querySelector('.test-progress')?.remove();
          if (progress) {
            const detail = ctx.text.fill(h('span', 'test-progress'), progress, ctx.text.repoOf(c), new Set(), 'title');
            if (num(t.files?.run) && t.files.of > 0) detail.append(window.DASH_APP.meter(100 * t.files.run / t.files.of, null, 'info', progress));
            line.append(detail);
          }
          const live = window.DASH_WORKER.current(c);
          let now = line.querySelector('.live-action');
          if (!live?.action) now?.remove();
          else {
            if (!now) {
              now = h('button', 'btn btn-quiet live-action');
              now.type = 'button';
              now.dataset.act = 'live-activity';
              now.addEventListener('click', () => openActivity(ctx, li.card, now));
              line.append(now);
            }
            now.replaceChildren();
            ctx.text.fill(now, `now: ${actionSaid(live.action)}`, ctx.text.repoOf(c), new Set(), 'title');
            for (const fact of activityFacts(ctx, c, live)) now.append(' · ', fact);
          }
        }
        // Keep the armed button through a refresh of the card's figures.
        if (redo(acts, [c.repo, c.card, ct, g?.url, ...can])) cardActs(acts, c, ctx, can, ct ? inspectButton(ctx, li) : null, 'list');
        // The card's own lines from the Board: its Done-when check, stalls, split and seats, "Waiting behind #N" and the
        // slot beyond the cap (panels/board.js, cardFoot), these two drawn from the row (c: gaveWay, gaveWayFixing,
        // beyond) with this panel's ctx while the Board holds no project (every project shown). On v2 they are in the
        // card's Inspector.
        if (!ct) window.DASH_APP.cardFoot?.(li, 'belt', c, ctx.redraw, true, ctx);
      });
      // The Inspector open on a card of the belt draws it again when it changed. (Show cannot change while it is open:
      // Show's popover takes the one overlay slot.)
      if (ct) INSPECT.refresh(ctx, d.cards);
      // Under the cards, each project whose snapshot is behind its card records (ctx.behind).
      el.snapshotTimes = { snapshots: d.snapshots, behind: d.behind };
      ctx.behind(el, window.BELT_RULES.ageLines(d, Date.now(), ctx.feed()));
    },
  });
}());
