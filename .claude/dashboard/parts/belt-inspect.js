// SPDX-License-Identifier: Apache-2.0
// On the belt's views on Control Tower v2 (panels/belt.js, which asks for this part by name: DASH_APP.use): the Stages
// board (a column a step, with the Push terminus), the Card Inspector (a drawer with five tabs) and the Live Activity
// modal of a card's `now:` line. Each takes the one overlay slot of parts/ct-overlays.js (window.CT_OVERLAYS). The
// Inspector draws the card's whole detail, which the belt row leaves out (its live line, reviews and notes): Steps & Timeline is
// the card's step track and its timeline (ctx.track, ctx.trackDetail: the Lint command folds, the failing Test file
// folds with Expected, Got and Timed out, and a test step's wait · run split), Reviews is a fold a review
// (parts/belt-reviews.js) over the judge's chips, each of which opens its findings, Diff loads the card's unified patch
// from GET /diff on demand (shared with Needs you's Inspect diff fold), Done when is the card's check, and Seats & Actions is its
// seats (Judge's reason, Clamped:, Shadow and guard, Pick for me and Apply) and its buttons
// (DASH_APP.cardFoot, panels/board.js). The rules (columns, tabs, counts) are parts/belt-rules.js's.
(() => {
  'use strict';
  const R = () => window.BELT_RULES;
  const num = (v) => typeof v === 'number' && Number.isFinite(v);
  const keyOf = (c) => `${c.repo}:${c.card}`;
  const refOf = (c) => (num(c.issue) && c.issue > 0 ? `#${c.issue}` : (typeof c.name === 'string' && c.name) || c.card);
  // The Inspector: its drawer (el), the card it shows (key, card: its project and card id, which a retry's new card
  // lists among its earlier attempts: R().sameCard), its tab, the ctx of the panel that opened it and
  // what draws the card's buttons there (acts), and the buttons drawn (actsBox, for actsKey); sumSig/tabsSig/tabSig:
  // the last drawn signatures of the summary, tab strip and active tab so volatile ticks patch only what changed; dwShut: the owner closed the card's Done-when line;
  // dwFresh: the Done when tab is not drawn yet since the Inspector opened or its tab changed (own(): it reads again
  // items whose read failed); judge: the open filter and its step by review round, forgotten when the Inspector closes.
  // lines(c): the card's step and live lines for its summary (panels/belt.js), or null (Landed today's cards).
  const S = { el: null, key: null, card: null, tab: 'steps', ctx: null, acts: null, lines: null, actsBox: null, actsKey: null, sumSig: null, tabsSig: null, tabSig: null, gone: false, dwShut: false, dwFresh: true, judge: new Map() };
  const DIFFS = new Map();  // In-flight and last-read GET /diff state keyed by [repo, card], shared by Inspector and Needs you folds
  const diffKey = (repo, card) => JSON.stringify([repo, card]);
  let live = null;  // the Live Activity modal

  // ---- the Stages board ----
  // The cards (cards: the belt's) in a column a step, and the Push terminus: a box a project in scope (pushes: the belt
  // part's, R().pushBoxes). ui: what panels/belt.js gives, open(card, from) (its Inspector), lane(card) (the lane chip
  // in its kind's colour), facts(card) (its time in the step and its cost and tokens), said(action) (a `now:` line's
  // words) and live(card, from) (its Live Activity). The columns, cards and boxes stay the same nodes from one draw to
  // the next (ctx.list, by key), so a focused control, and the control an overlay was opened from, stay in the page. A
  // card that moves to another column is the same node there (made: the cards drawn before, by key), so the Inspector
  // opened from its Inspect gives the focus back to it.
  function stages(ctx, box, cards, pushes, ui) {
    const h = ctx.h, cols = R().columns(cards), boxes = R().pushBoxes(pushes);
    const made = new Map(Array.from(box.querySelectorAll('.stage-col:not(.stage-push) > .stage-cards > .pcard'), (el) => [el.dataset.key, el]));
    if (box.children.length !== cols.length) box.replaceChildren(...cols.map(({ name }) => {
      const col = h('section', name === 'Push' ? 'stage-col stage-push' : 'stage-col'), head = h('div', 'stage-head');
      col.dataset.stage = name;
      head.append(h('span', null, name), h('span', 'stage-n'));
      col.append(head, h('div', 'stage-cards'), h('p', 'stage-idle', name === 'Push' ? 'No project in scope.' : 'Idle'));
      return col;
    }));
    cols.forEach(({ name, cards: cs }, i) => {
      const col = box.children[i], [head, list, idle] = col.children, push = name === 'Push';
      // The Push column counts the landed commits origin lacks, of every project in scope; another, its cards.
      const n = !push ? cs.length : boxes.some(b => b.unknown) ? '?' : boxes.reduce((t, b) => t + b.unpushed.length, 0);
      head.lastChild.textContent = String(n);
      col.setAttribute('aria-label', push ? `Push: ${n} unpushed` : `${name}: ${n} ${n === 1 ? 'card' : 'cards'}`);
      if (push) ctx.list(list, boxes, (b) => b.repo, (b) => pushBox(ctx, b.repo), (el, b) => drawPushBox(ctx, el, b));
      else ctx.list(list, cs, keyOf, (c) => made.get(keyOf(c)) || stageCard(ctx, ui), (el, c) => drawStageCard(ctx, el, c, ui));
      idle.hidden = list.children.length > 0;
    });
  }
  // One card of a column, made once: its Inspect and `now:` buttons stay the same nodes (drawStageCard fills the rest).
  // A press anywhere on the card but a control or a chip with a tooltip (data-tip: the tap opens it) opens its Inspector,
  // as Inspect does.
  function stageCard(ctx, ui) {
    const h = ctx.h, el = h('div', 'pcard'), go = h('button', 'btn btn-quiet pcard-go', 'Inspect'), now = h('button', 'btn btn-quiet live-action');
    Object.assign(go, { type: 'button' });
    Object.assign(now, { type: 'button', title: 'Open Live Activity: the raw command or action' });
    go.dataset.act = 'inspect';
    now.dataset.act = 'live-activity';
    go.addEventListener('click', () => ui.open(el.card, go));
    now.addEventListener('click', () => ui.live(el.card, now));
    el.addEventListener('click', (e) => { if (!e.target.closest('button, a, [data-tip]')) ui.open(el.card, go); });
    const acts = h('span', 'pcard-acts');
    acts.append(go, now);
    el.append(h('span', 'pcard-top'), h('span', 'pcard-chips'), h('span', 'pcard-title'), h('span', 'pcard-model'), h('span', 'pcard-facts'), acts);
    return el;
  }
  // A card's project, reference, lane and chips, title, model and effort, time and cost, and its `now:` line; drawn
  // again only when the card changed.
  function drawStageCard(ctx, el, c, ui) {
    el.card = c;
    const json = JSON.stringify(c);
    if (el.json === json && !ctx.whole) return;
    el.json = json;
    const h = ctx.h, [top, chips, title, model, facts, acts] = el.children, [go, now] = acts.children;
    top.replaceChildren(ctx.tag(c.repo), h('span', 'pcard-ref', refOf(c)));
    chips.replaceChildren(...(Number.isInteger(c.lane) && c.lane >= 1 ? [ui.lane(c)] : []), ...noteChips(ctx, c));
    title.replaceChildren();
    ctx.text.fill(title, typeof c.title === 'string' && c.title ? c.title : 'untitled', ctx.text.repoOf(c), new Set(), 'title');
    const effort = typeof c.effort === 'string' && c.effort ? ` · ${c.effort}` : '';
    model.textContent = c.model ? `${ctx.modelName(c.model, c.repo)}${effort}` : 'no AI model in this step';
    model.append(ui.badges(c));
    facts.replaceChildren(...ui.facts(c));
    go.title = `Open the Card Inspector of ${refOf(c)}`;
    const action = window.DASH_WORKER.current(c)?.action;
    now.title = action || '';
    now.hidden = !action;
    now.textContent = action ? `now: ${ui.said(action)}` : '';
  }
  // A box of the Push column, made once, for project repo: a press anywhere on it but its link opens Push & Checks.
  function pushBox(ctx, repo) {
    const h = ctx.h, el = h('div', 'pcard pcard-push'), link = pushLink(ctx, repo);
    el.dataset.repo = repo;
    el.addEventListener('click', (e) => { if (!e.target.closest('a')) link.click(); });
    el.append(h('span', 'pcard-top'), h('span', 'pcard-refs'), h('span', 'pcard-last'), h('span', 'pcard-chips'), h('div', 'pcard-run'), link);
    return el;
  }
  // The project's unpushed commits (each card's reference and short sha) or "All pushed" with its last push time (as
  // Health shows it: "Last push 38m ago", or "No push recorded"), its suite, its Landing PR and its check run's lanes
  // done of all.
  function drawPushBox(ctx, el, b) {
    const json = JSON.stringify(b);
    if (el.json === json && !ctx.whole) return;
    el.json = json;
    const h = ctx.h, [top, refs, last, chips, run] = el.children, n = b.unpushed.length;
    top.replaceChildren(ctx.tag(b.repo), ctx.chip(b.unknown || (n ? `${n} unpushed` : 'All pushed'), b.unknown || n ? 'warn' : 'ok'));
    refs.replaceChildren(...b.unpushed.flatMap((u, i) => [...(i ? [h('span', null, ', ')] : []), h('span', 'pcard-ref', u.ref), ...(u.sha ? [' ', h('code', null, u.sha)] : [])]));
    refs.hidden = !n;
    // The time ticks by itself (ctx.since), so an unchanged box is not drawn again for it.
    last.replaceChildren(...(n ? [] : b.lastPushAt ? ['Last push ', ctx.since(b.lastPushAt, ' ago')] : ['No push recorded']));
    last.hidden = Boolean(n || b.unknown);
    chips.replaceChildren(...(b.suite ? [ctx.chip(b.suite[0], b.suite[1])] : []), ...(b.pr !== null ? [ctx.chip(`PR #${b.pr}`, 'info')] : []));
    run.hidden = !b.run;
    if (!b.run) { run.replaceChildren(); return; }
    const head = h('span', 'pcard-run-head'), meter = h('div', 'ct-meter'), fill = h('div', `ct-meter-fill${b.run.failed ? ' bad' : ''}`);
    head.append(h('span', null, b.run.name), h('span', 'pcard-ref', `${b.run.done}/${b.run.all}`));
    meter.setAttribute('role', 'img');
    meter.setAttribute('aria-label', `${b.run.done} of ${b.run.all} lanes done${b.run.failed ? `, ${b.run.failed} failed` : ''}`);
    fill.style.width = `${Math.round((b.run.done / Math.max(1, b.run.all)) * 100)}%`;
    meter.append(fill);
    run.replaceChildren(head, meter);
  }
  // A link to Live Floor's Push & Checks for project repo: the shell's address of that view, with the project it
  // steers (?repo=) set to repo, opened in place (the page reads the address again at popstate: parts/ct-shell.js).
  function pushLink(ctx, repo) {
    const a = ctx.h('a', 'pcard-link', 'Push & Checks'), CT = window.CT_SHELL;
    if (!CT) return a;
    const u = new URL(CT.addressOf(window.location.href, 'live', 'push'));
    u.searchParams.set('repo', repo);
    a.href = u.toString();
    a.addEventListener('click', (e) => {
      if (e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
      e.preventDefault();
      window.history.pushState(null, '', a.href);
      window.dispatchEvent(new window.PopStateEvent('popstate'));
    });
    return a;
  }
  // A card's chips the Inspector's summary and a stage card show: stalls, the card it waits behind, its slot beyond the cap
  // (beyondCap) and its split (splitNote).
  function noteChips(ctx, c) {
    const out = [], n = num(c.stalls) ? c.stalls : 0, beyond = R().beyondText(c), split = R().splitText(c.split);
    if (n > 0) out.push(ctx.chip(`Stalled ${n === 1 ? 'once' : `${n} times`}`, 'warn'));
    if ((typeof c.gaveWay === 'string' && c.gaveWay.trim()) || num(c.gaveWay)) out.push(gaveWay(ctx, c));
    if (beyond) out.push(mark(ctx.chip(beyond, 'info'), 'beyond'));
    if (split) out.push(mark(ctx.chip(split, 'info'), 'split'));
    return out;
  }
  const mark = (el, note) => { el.dataset.note = note; return el; };
  // "Waiting behind #N" (or the other card's name, a code span for text in backticks), and what the card does while it
  // waits on hover and tap (R().gaveWayTip).
  function gaveWay(ctx, c) {
    const chip = mark(ctx.chip('Waiting behind ', 'warn'), 'gaveway'), words = chip.lastChild;
    if (typeof c.gaveWay === 'string') ctx.text.fill(words, c.gaveWay, null, new Set(), 'declined');
    else words.append(`#${c.gaveWay}`);
    return ctx.tip(chip, R().gaveWayTip(c));
  }

  // ---- the Card Inspector ----
  // The drawer, made once, in #overlay-bg (index.html): its head names the card, then the card's summary, the four tabs
  // and the tab's panel.
  function drawer(ctx) {
    if (S.el) return S.el;
    const h = ctx.h, el = h('div', 'drawer wide card-inspect'), head = h('header', 'sheet-head'), body = h('div', 'sheet-body');
    el.id = 'card-inspect';
    el.hidden = true;
    el.setAttribute('role', 'dialog');
    el.setAttribute('aria-modal', 'true');
    el.setAttribute('aria-labelledby', 'card-inspect-title');
    const title = h('h2', null, 'Card Inspector');
    title.id = 'card-inspect-title';
    const close = h('button', 'btn btn-quiet', 'Close');
    close.type = 'button';
    close.dataset.closeOverlay = '';
    head.append(title, close);
    const tabs = h('div', 'sub-tabs insp-tabs'), panel = h('div', 'insp-body');
    tabs.setAttribute('role', 'tablist');
    tabs.setAttribute('aria-label', 'Card Inspector');
    panel.setAttribute('role', 'tabpanel');
    panel.id = 'card-inspect-panel';
    tabs.addEventListener('click', (e) => { const b = e.target.closest('[data-tab]'); if (b) pick(b.dataset.tab); });
    tabs.addEventListener('keydown', onTabKey);
    body.append(h('div', 'insp-card'), tabs, panel);
    el.append(head, body, h('footer', 'sheet-foot'));
    (document.getElementById('overlay-bg') || document.body).append(el);
    S.el = el;
    return el;
  }
  // The Inspector of card c, opened at tab (or the tab it showed for that card, else Steps & Timeline). from: the
  // control pressed, where Esc gives the focus back; acts(box, c): draws the card's buttons in box (panels/belt.js);
  // lines(c): the nodes its summary shows under the title (panels/belt.js: the step's pill with its wait or "Back to
  // Build", and the live line in full). belt false: a card that is not on the belt (Landed today's), which a draw of the
  // belt leaves as it is and a draw of Landed today draws again (refresh).
  function open(ctx, c, { tab = null, from = null, acts = null, lines = null, belt = true } = {}) {
    const OV = window.CT_OVERLAYS;
    if (!OV || !c || typeof c !== 'object') return;
    const k = keyOf(c);
    const el = drawer(ctx);
    // Another card: its own tab and blocks, none kept from the card shown before.
    if (S.key !== k) { S.tab = 'steps'; S.dwShut = false; el.querySelector('.insp-body').dataset.tab = ''; }
    // Opened again after a close (or on another card): no judge list open, and the Reviews blocks drawn new.
    if (S.key !== k || !shown()) { S.judge = new Map(); if (el.querySelector('.insp-body').dataset.tab === 'reviews') el.querySelector('.insp-body').dataset.tab = ''; }
    if (tab && R().tabs(c).some(([t]) => t === tab)) S.tab = tab;
    Object.assign(S, { key: k, card: c, ctx, acts, lines, sumSig: null, tabsSig: null, tabSig: null, gone: false, belt, dwFresh: true });
    draw();
    OV.dialog(el, 'drawer', el.querySelector('.insp-tabs [aria-selected="true"]'), from);
  }
  const shown = () => Boolean(S.el && !S.el.hidden && window.CT_OVERLAYS && window.CT_OVERLAYS.shows(S.el));
  // Each draw of the belt (belt true) or of Landed today (belt false, its cards as its Inspect opens them): the Inspector
  // open on a card of that list draws that card again when it changed; a card that left the belt keeps what was drawn
  // and says so. A landed card not in the list (one page of it) keeps what was drawn. A retry starts a new card id: the
  // Inspector follows the card whose earlier attempts hold the card it shows, on the same tab, and its timeline keeps
  // what was open (the old timeline is that attempt's line now: trackDetail).
  function refresh(ctx, cards, belt = true) {
    if (!shown() || S.belt !== belt) return;
    const c = R().sameCard(cards, S.card);
    if (!c) { if (belt && !S.gone) { S.gone = true; draw(); } return; }
    if (keyOf(c) !== S.key) S.judge.clear();
    Object.assign(S, { gone: false, key: keyOf(c), card: c });
    S.ctx = ctx;
    draw();
  }
  function pick(tab) {
    if (tab === S.tab) return;
    const was = S.tab;
    S.tab = tab;
    if ((was === 'donewhen' || was === 'seats') && tab !== 'donewhen' && tab !== 'seats') window.DASH_APP.pruneStale?.();
    S.tabSig = null;
    S.dwFresh = true;
    draw();
    const b = S.el.querySelector(`.insp-tabs [data-tab="${tab}"]`);
    S.ctx.focusQuiet(b);
  }
  // The arrow keys, Home and End move between the tabs, as a tab list's keys do.
  function onTabKey(e) {
    const all = Array.from(S.el.querySelectorAll('.insp-tabs [data-tab]')), at = all.indexOf(e.target);
    if (at < 0) return;
    const to = { ArrowRight: at + 1, ArrowLeft: at - 1, Home: 0, End: all.length - 1 }[e.key];
    if (to === undefined) return;
    e.preventDefault();
    pick(all[(to + all.length) % all.length].dataset.tab);
  }
  // Summary signature (header, .insp-card, footer): includes volatile live/cost/token fields so .insp-card patches in
  // place as SSE ticks arrive without triggering unchanged tab redraws.
  function summarySig(c) {
    return JSON.stringify([
      c.repo, c.card, c.issue, c.name, c.part, c.url, c.repoUrl, c.parent, c.lane, c.landed, c.title,
      c.stalls, c.gaveWay, c.gaveWayFixing, c.beyond, c.split,
      c.step, c.review, c.of, c.stepAt, c.waitsOn, c.track, c.live,
      c.model, c.effort, c.usd, c.reading, c.estimate, c.tokens,
      S.gone, Boolean(S.lines),
    ]);
  }
  // What the buttons of card c depend on: its commands, the link to its run on GitHub, and whether an admin looks.
  const actsKeyOf = (c) => JSON.stringify([c.repo, c.card, c.acts, R().githubLine(c, window.DASH_WORKER.current(c))?.url, window.DASH_APP.update?.isAdmin?.()]);
  // Active-tab signature: keyed only on the card fields that tab actually renders (excluding volatile tokens/usd/live
  // on donewhen and seats so live SSE ticks never detach open <select> menus or Done-when checklists).
  function tabSig(c) {
    if (S.tab === 'donewhen') return JSON.stringify([S.tab, S.gone, c.repo, c.card, c.landed, c.doneWhen, c.step, c.stepAt, c.time]);
    if (S.tab === 'seats') return JSON.stringify([S.tab, S.gone, Boolean(S.acts), actsKeyOf(c), c.issue, c.landed, c.stalls, c.split, c.seats, c.gaveWay, c.gaveWayFixing, c.beyond]);
    if (S.tab === 'reviews') return JSON.stringify([S.tab, c.repo, c.card, c.url, c.repoUrl, c.landed, c.reviews, c.track, c.earlier]);
    if (S.tab === 'diff') return JSON.stringify([S.tab, S.gone, c.repo, c.card, c.step, c.stepAt, c.landed]);
    return JSON.stringify([S.tab, c.repo, c.card, c.url, c.repoUrl, c.track, c.reviews, c.landed, c.earlier, c.testSkip, c.usd, c.done && c.done.usd, c.tokens, c.done && c.done.tokens, c.reading]);
  }
  function drawSummary(ctx, c, el, card) {
    const head = el.querySelector('#card-inspect-title'), headText = `Card Inspector: ${refOf(c)} (${c.repo})`;
    if (head.textContent !== headText) head.textContent = headText;
    // The summary's focused control (its `now:` on a live update) is found again after the draw, as in the tab's panel;
    // one the draw removed (no command reported) gives the focus to the selected tab, below.
    const keepTop = window.DASH_APP.use('belt-reviews', {}).place(card);
    const hadTop = card.contains(document.activeElement);
    const out = summary(ctx, c);
    if (typeof ctx.patch === 'function') ctx.patch(card, out);
    else card.replaceChildren(...out);
    keepTop();
    const foot = el.querySelector('.sheet-foot');
    const footText = `${c.card}${c.model ? ` · ${ctx.modelName(c.model, c.repo)}${c.effort ? ` · ${c.effort}` : ''}` : ''}`;
    if (!foot.firstChild || foot.firstChild.textContent !== footText) foot.replaceChildren(ctx.h('span', 'ct-mono ct-muted', footText));
    return hadTop;
  }
  // The tabs stay the same buttons (a focused one keeps the focus); only their labels and which is selected change.
  function drawTabs(ctx, tabs, want) {
    if (tabs.children.length !== want.length) tabs.replaceChildren(...want.map(([k]) => {
      const b = ctx.h('button', 'sub-tab');
      b.type = 'button';
      b.dataset.tab = k;
      b.setAttribute('role', 'tab');
      b.setAttribute('aria-controls', 'card-inspect-panel');
      return b;
    }));
    want.forEach(([k, label], i) => {
      const b = tabs.children[i];
      b.dataset.tab = k;
      if (b.textContent !== label) b.textContent = label;
      b.classList.toggle('active', k === S.tab);
      b.tabIndex = k === S.tab ? 0 : -1;
      b.setAttribute('aria-selected', String(k === S.tab));
    });
  }
  function drawTabPanel(ctx, c, panel) {
    // A landed card whose details are not read (panels/landed.js): only its Diff has a read of its own.
    if (c.unreadNote && S.tab !== 'diff') {
      panel.replaceChildren(ctx.h('p', 'board-from', c.unreadNote));
      panel.dataset.tab = '';
      return;
    }
    // Reviews keeps each review's block (its folds, Reviewed lines among them, stay open): drawReviews.
    // Steps & Timeline patches its track and timeline in place (ctx.patch), so step transitions keep the container.
    if (S.tab === 'reviews') drawReviews(ctx, c, panel);
    else if (S.tab === 'steps') {
      const live = panel.dataset.tab === 'steps' ? panel.querySelector(':scope > details.track-detail') : null;
      const inPlace = Boolean(live && live.dataset.card === c.card);
      if (panel.dataset.tab !== 'steps') panel.replaceChildren();
      const RV = window.DASH_APP.use('belt-reviews', {}), keep = RV.place(panel), back = stepPlace(ctx, panel);
      if (inPlace) panel.querySelectorAll('.step-findings').forEach((box) => {
        const active = S.judge.get(box.r.round);
        if (active?.step === box.step && box.querySelector('details.finding-lines')) active.linesOpen = RV.linesOpen(box);
      });
      const out = steps(ctx, c, inPlace);
      if (inPlace) ctx.patch(panel, out); else panel.replaceChildren(...out);
      timelineFilters(ctx, c, panel);
      keep(); back();
    }
    else { const keep = window.DASH_APP.use('belt-reviews', {}).place(panel), back = stepPlace(ctx, panel); panel.replaceChildren(...tabBody(ctx, c)); if (S.tab === 'seats') window.ACT_FEEDBACK?.sync?.(panel); keep(); back(); }
    panel.dataset.tab = S.tab;
  }
  // The Inspector drawn for S.card, the keyboard's place in its panel kept: each part (summary, tab strip, active tab)
  // draws again only when its own signature changed.
  function draw() {
    const c = S.card, ctx = S.ctx, el = S.el, want = R().tabs(c);
    const sumSig = summarySig(c), tabsSig = JSON.stringify([want, S.tab]), tSig = tabSig(c) + (c.unreadNote || '') + window.DASH_APP.form();
    if (sumSig === S.sumSig && tabsSig === S.tabsSig && tSig === S.tabSig) return;
    const card = el.querySelector('.insp-card'), tabs = el.querySelector('.insp-tabs');
    let hadTop = false;
    if (sumSig !== S.sumSig) { S.sumSig = sumSig; hadTop = drawSummary(ctx, c, el, card); }
    if (tabsSig !== S.tabsSig) { S.tabsSig = tabsSig; drawTabs(ctx, tabs, want); }
    // The Inspector's first focus when it opens (open: OV.dialog), so the keyboard stays in the Inspector.
    if (hadTop && !card.contains(document.activeElement)) { const sel = tabs.querySelector('[aria-selected="true"]'); ctx.focusQuiet(sel); }
    if (tSig !== S.tabSig) { S.tabSig = tSig; drawTabPanel(ctx, c, el.querySelector('.insp-body')); }
  }
  // A step's bar or a lint command's name that holds the keyboard keeps it when the timeline is drawn again, as place()
  // keeps a link, a button or a fold's summary: the same one by its place among its kind. A lint command's tip stays as
  // it was (ctx.focusKeeper: the focus opens it, so one that was shut is shut again).
  function stepPlace(ctx, panel) {
    const at = document.activeElement, kind = at && panel.contains(at) ? ['.tl-item', '.lint-cmd-word'].find((k) => at.matches(k)) : null;
    if (!kind) return () => {};
    const i = Array.from(panel.querySelectorAll(kind)).indexOf(at), put = ctx.focusKeeper();
    return () => { const back = panel.querySelectorAll(kind)[i]; if (back) put(back); };
  }
  // The card's summary above the tabs: its project, reference, parent, lane, step and chips (its stalls, the card it
  // waits behind, its slot beyond the cap, its split), then its title, then the lines the panel that opened it gives
  // (S.lines: a belt card's step pill and its live line in full).
  function summary(ctx, c) {
    const h = ctx.h, top = h('div', 'insp-top'), stage = R().stageOf(c);
    top.append(ctx.tag(c.repo), ctx.issueLink(c));
    if (num(c.parent) && c.parent > 0) top.append(h('span', 'parent', `↳ #${c.parent}`));
    if (Number.isInteger(c.lane) && c.lane >= 1) top.append(ctx.chip(`Card ${c.lane}`, 'quiet'));
    top.append(ctx.chip(c.landed === true ? 'Landed' : stage, c.track && c.track.reason ? 'bad' : 'info'), ...noteChips(ctx, c));
    const title = ctx.text.fill(h('p', 'insp-title'), typeof c.title === 'string' && c.title ? c.title : 'untitled', ctx.text.repoOf(c), new Set(), 'title');
    const out = [top, title, ...(S.lines ? S.lines(c) : [])];
    if (S.gone) out.push(h('p', 'board-from insp-gone', 'This card left the belt. What shows here is as it was then.'));
    return out;
  }
  function tabBody(ctx, c) {
    if (S.tab === 'donewhen' || S.tab === 'seats') return own(ctx, c, S.tab);
    if (S.tab === 'diff') return [diffView(ctx, c.repo, c.card, true, S.tabSig, c)];
    return steps(ctx, c);
  }
  // Steps & Timeline: the step track, then every recorded step open (its lint and test folds, wait · run).
  // patching: the panel is patched in place, so pass was only across a retry (different card id); same-card refreshes
  // let ctx.patch morph the live timeline without detaching kept inner nodes.
  function steps(ctx, c, patching = false) {
    const h = ctx.h, t = c.track && typeof c.track === 'object' ? c.track : null, ol = h('ol', 'track6');
    const live = S.el.querySelector('.insp-body > details.track-detail');
    const was = patching && live && live.dataset.card === c.card ? null : live;
    const shownTrack = ctx.track(ol, t, c.testSkip, false, c.repo);
    const det = ctx.trackDetail(t, c.card, was, c.earlier, ctx.text.repoOf(c), c.repo, undefined, c.testSkip, { usd: c.usd, done: c.done && c.done.usd, tokens: c.tokens, doneTokens: c.done && c.done.tokens, reading: c.reading });
    det.open = true;
    const out = shownTrack ? [ol, det] : [det];
    if (!t) out.unshift(h('p', 'board-from', 'No step of this card is on record yet.'));
    return out;
  }
  function filters(box, judge) {
    const { ctx, r } = box, row = judgeRow(ctx, judge);
    const levels = ctx.text.findingCounts(r);
    if (!levels.length && !judge.length) return;
    if (!judge.length) row.replaceChildren();
    row.prepend(...[...levels, [null, 'All']].map(([n, level]) => {
      const b = ctx.h('button', n ? 'declined-level insp-sev' : 'chip chip-quiet', n ? `${n} ${level}` : level);
      b.type = 'button';
      b.dataset.level = level;
      b.dataset.sort = n ? level : 'all';
      b.addEventListener('click', () => toggleFilter(box, level));
      return b;
    }));
    box.append(row, ctx.h('div', 'insp-judge-at'));
  }
  function toggleFilter(box, label) {
    const round = box.r.round, was = S.judge.get(round);
    if (was?.label === label && (!box.step || was.step === box.step)) S.judge.delete(round);
    else S.judge.set(round, { label, step: box.step || 'review' });
    if (!box.step) showJudge(box, true);
    else box.closest('.timeline').querySelectorAll('.step-findings').forEach((other) => {
      if (other.r.round === round) showJudge(other, true);
    });
  }
  function timelineFilters(ctx, c, panel) {
    const RV = window.DASH_APP.use('belt-reviews', {}), reviews = Array.isArray(c.reviews) ? c.reviews : [];
    panel.querySelectorAll(':scope > .track-detail > .timeline > [data-review-round]').forEach((li) => {
      const r = reviews.find((x) => x?.round === Number(li.dataset.reviewRound));
      if (!r) return;
      const box = ctx.h('div', 'step-findings');
      Object.assign(box, { ctx, c, r, count: reviews.length, step: li.dataset.reviewStep });
      const { judge } = RV.parts(ctx, r, { zero: false, press: (label) => toggleFilter(box, label) });
      filters(box, judge);
      if (!box.childNodes.length) return;
      li.querySelectorAll('.tl-review .insp-sev').forEach((e) => e.remove());
      li.append(box);
      showJudge(box, false);
    });
  }
  // Reviews: a block a finished review, the latest last: its fold, whose line is row 1 (the review chip and the
  // findings that came back; opened, each finding with its Reviewer, Judge and Fix rows and Reviewed lines),
  // then row 2, the severity filters and judge chips (all four counts, a zero too: judgeRow), the list of the
  // chip open, and why the fix loop ended on it. The judge's text line ("judge: 2 accepted, ...") is not drawn here:
  // its chips say it. A block stays the same node while its review is as it was (ctx.list, as Landed's review
  // lines): a new token count redraws no open fold or list; a kept fold learns the card's count of reviews and whether
  // it runs (RV.sync), and an open list is drawn again when that count or the card's follow-ups changed.
  function drawReviews(ctx, c, panel) {
    const h = ctx.h, RV = window.DASH_APP.use('belt-reviews', {}), all = Array.isArray(c.reviews) ? c.reviews.filter((r) => r && typeof r === 'object') : [];
    if (panel.dataset.tab !== 'reviews') panel.replaceChildren();
    // A block's key is the review as it draws it: fixed (track.jq, false to true once its fix starts) is drawn by no
    // part of it, so a fix that starts keeps the block.
    const items = all.map((r, i) => ({ r, i, key: `${i}:${JSON.stringify({ ...r, fixed: undefined })}` }));
    const facts = (box) => { Object.assign(box, { ctx, c, count: all.length }); return JSON.stringify([all.length, [...ctx.filedOf(c.track, c.earlier)]]); };
    ctx.list(panel, items, (x) => x.key, ({ r }) => {
      const box = h('section', 'insp-review'), e = ctx.loopEnd(r);
      Object.assign(box, { r, ctx });
      const { head, judge } = RV.parts(ctx, r, { zero: true, press: (label) => toggleFilter(box, label) });
      box.append(RV.fold(ctx, c, r, all.length, !c.landed, head.filter((e) => !e.matches('.insp-sev'))));
      filters(box, judge);
      if (e) box.append(h('p', 'loop-end insp-loop-end', e));
      box.facts = facts(box);
      showJudge(box, true);
      return box;
    }, (box) => {
      RV.sync(box.firstChild, all.length, !c.landed, c);
      const was = box.facts;
      box.facts = facts(box);
      if (was !== box.facts) showJudge(box, false);
    });
    if (!all.length) panel.append(h('p', 'board-from', 'No review of this card has finished yet.'));
    // Above the reviews while one has judge chips: what the judge does (the row of On the belt shows no review). A help
    // line (data-help), so ctx.list keeps it where it is.
    const help = panel.querySelector(':scope > .insp-judge-help'), judged = Boolean(panel.querySelector(':scope > .insp-review > .insp-judge .board-label'));
    if (judged && !help) {
      const p = h('p', 'board-from help-line insp-judge-help', 'The judge decides which review findings the builder must fix.');
      p.dataset.help = 'inspect';
      panel.prepend(p);
    } else if (!judged && help) help.remove();
  }
  // Row 2 of a review: "Judge" and its four chips (RV.parts with zero: a chip with 0 is dim and no button). A press on a
  // chip with a count opens its list under the row, and closes it on a second press; a press on another chip of the
  // review opens that one in its place.
  function judgeRow(ctx, chips) {
    const row = ctx.h('div', 'insp-judge');
    row.append(ctx.h('span', 'board-label', 'Judge'), ...chips);
    return row;
  }
  // A review's judge chips and list as S.judge holds them (the label of its open chip, by review). again: a read of
  // the findings that failed is asked again (a press, a new block), not when the read it waits for ends.
  function showJudge(box, again) {
    const at = box.querySelector(':scope > .insp-judge-at');
    if (!at) return;
    const active = S.judge.get(box.r.round), open = active && (!box.step || active.step === box.step) && active.label;
    const J = open && (R().JUDGE[open] || { sort: open === 'All' ? 'all' : open, head: `${open} findings` });
    box.querySelectorAll(':scope > .insp-judge > button[data-sort]').forEach((b) => b.setAttribute('aria-expanded', String(Boolean(J) && b.dataset.sort === J.sort)));
    if (!J) { at.replaceChildren(); return; }
    const RV = window.DASH_APP.use('belt-reviews', {});
    const list = RV.sorted(box.ctx, box.c, box.r, box.count, J, again, () => showJudge(box, false), Boolean(box.step || !R().JUDGE[open]));
    if (box.step) {
      const go = box.ctx.h('button', 'btn btn-quiet', 'Open in Reviews tab →');
      go.type = 'button';
      go.addEventListener('click', () => {
        pick('reviews');
        const review = Array.from(S.el.querySelectorAll('.insp-review')).find((el) => el.r.round === box.r.round);
        const button = review?.querySelector('[aria-expanded="true"][data-sort]');
        if (button) box.ctx.focusInto(button);
      });
      RV.restoreLines(list, active.linesOpen);
      list.append(go);
    }
    RV.put(at, list);
  }
  // Done when and Seats & Actions: the card's own lines from the Board (DASH_APP.cardFoot) cut between the two tabs:
  // its Done-when check on Done when; its seats, stalls, split, slot and the note of a change on Seats & Actions,
  // with the card's buttons (acts). A card that left the belt (S.gone) shows its lines with no button: none of them
  // can act on it now. A card of a project the steered one is not has them too, from that project's part: while the
  // page reads that part, both tabs say so (.board-reading). On Done when the check's line is open, and its items read,
  // until the owner closes it while the Inspector is on this card (S.dwShut); on the Board's rows it keeps its own state.
  // Its first draw of a view (S.dwFresh) reads again items whose read failed, a read of the Board's rows too.
  // The Done when tab's fold for cardFoot (null on another tab); S.dwFresh is cleared in own() only once .board-donewhen
  // is drawn, so waiting for another project's Board part (.board-reading) does not spend the retry before the fold exists.
  function dwFold(tab) {
    if (tab !== 'donewhen') return null;
    return { open: () => !S.dwShut, set: (o) => { S.dwShut = !o; }, fresh: S.dwFresh };
  }
  function own(ctx, c, tab) {
    const h = ctx.h, holder = h('div');
    const fold = dwFold(tab);
    if (window.DASH_APP.cardFoot) window.DASH_APP.cardFoot(holder, 'inspect', c, () => { if (S.tab === 'donewhen' || S.tab === 'seats') { S.tabSig = null; if (shown()) draw(); } }, !c.landed && !S.gone, ctx, fold);
    const foot = holder.querySelector(':scope > .board-foot'), dw = foot && foot.querySelector(':scope > .board-donewhen');
    const reading = foot && foot.querySelector(':scope > .board-reading');
    if (tab === 'donewhen') {
      if (dw) { S.dwFresh = false; return [dw]; }
      const d = R().doneCount(c.doneWhen);
      return [h('p', 'board-from', d ? `Done when: ${d.replace('/', ' of ')} met.` : 'No Done-when check of this card is on record yet.'), ...(reading ? [reading] : [])];
    }
    if (dw) dw.remove();
    // The lines stay in their .board-foot: it tells the Board which card a seat action came from, and its .board-note
    // is the line the Board says the answer on (panels/board.js, say()).
    const out = foot ? [foot] : [];
    if (!reading && (!foot || !foot.querySelector('.board-seats'))) out.push(h('p', 'board-from', "The seats show when the Board shows this card's project."));
    if (S.gone) {
      S.actsBox = null;
      S.actsKey = null;
      out.forEach((n) => { if (n.querySelectorAll) n.querySelectorAll('button').forEach((b) => b.remove()); });
      return out;
    }
    // The buttons are drawn again only when which of them apply changed, so one armed by its first press stays armed
    // through a snapshot that redraws the tab.
    const k = actsKeyOf(c);
    if (!S.actsBox || S.actsKey !== k) {
      S.actsBox = h('div', 'answer card-acts');
      S.actsKey = k;
      if (S.acts) S.acts(S.actsBox, c);
    }
    if (S.actsBox.querySelector('button')) out.push(S.actsBox);
    return out;
  }
  // Each second: an open timeline's step in progress counts on.
  function tick() {
    if (shown()) S.el.querySelectorAll('.track-detail[open]').forEach((det) => { if (det.retime) det.retime(); });
  }

  // ---- Live Activity ----
  // A card's `now:` line in full: its title, what it does now in words (said), the raw command or action in a
  // terminal box, and a button to its Inspector (inspect(from)).
  function activity(ctx, c, said, from, inspect) {
    const OV = window.CT_OVERLAYS, h = ctx.h, raw = c && c.live && typeof c.live.action === 'string' ? c.live.action : '';
    if (!OV || !raw) return;
    if (!live) {
      live = h('div', 'modal-card wide live-activity');
      live.id = 'live-activity';
      live.setAttribute('role', 'dialog');
      live.setAttribute('aria-modal', 'true');
      live.setAttribute('aria-labelledby', 'live-activity-title');
      (document.getElementById('overlay-bg') || document.body).append(live);
    }
    const head = h('header', 'sheet-head'), title = h('h2', null, `Live Activity: ${refOf(c)} (${c.repo})`), close = h('button', 'btn btn-quiet', 'Close');
    title.id = 'live-activity-title';
    close.type = 'button';
    close.dataset.closeOverlay = '';
    head.append(title, close);
    const sum = h('div', 'why-block live-summary');
    sum.append(h('strong', 'why-label', 'Live Activity & Session Pulse'), ctx.text.fill(h('span', 'why-line'), `now: ${said}`, ctx.text.repoOf(c), new Set(), 'title'));
    if (num(c.live.turns)) sum.append(ctx.chip(`${c.live.turns} model replies`, 'quiet'));
    if (c.live.lastOutputAt) sum.append(ctx.since(c.live.lastOutputAt, ' since last output'));
    const body = h('div', 'sheet-body');
    body.append(ctx.text.fill(h('p', 'insp-title'), typeof c.title === 'string' && c.title ? c.title : 'untitled', null, new Set(), 'title'), sum,
      ctx.text.termBox(raw, { title: 'Raw command or action', card: c.card }));
    const go = h('button', 'btn btn-primary', 'Open Card Inspector →'), foot = h('footer', 'sheet-foot');
    go.type = 'button';
    go.dataset.act = 'open-inspector';
    go.addEventListener('click', () => inspect(from));
    foot.append(go);
    live.replaceChildren(head, body, foot);
    OV.dialog(live, 'modal', close, from);
  }
  // ---- card diff (shared by Card Inspector's Diff tab and Needs you's Inspect diff fold) ----
  const hasCardId = (repo, card) => typeof repo === 'string' && repo !== '' && typeof card === 'string' && card !== '';
  // Folds can join any in-flight read. A new Inspector signature needs a fresh patch.
  function readDiff(box, sig) {
    const k = box.dataset.diffKey, was = DIFFS.get(k);
    if (was && was.busy && (!sig || sig === was.sig)) { paintDiff(box); return; }
    const o = { sig, busy: true, meta: null, error: null, shown: new Set() };
    DIFFS.set(k, o);
    new Set([box, ...document.querySelectorAll('.diff-view')]).forEach((el) => {
      if (el.ctx && el.dataset.diffKey === k) paintDiff(el);
    });
    const q = `diff?repo=${encodeURIComponent(box.dataset.repo)}&card=${encodeURIComponent(box.dataset.card)}`;
    window.fetch(q)
      .then((r) => (r.ok ? r.json() : r.text().then((t) => Promise.reject(new Error(String(t).trim() || `the server answered ${r.status}`)))))
      .then((x) => {
        const meta = R().diffMeta(x);
        if (meta) o.meta = meta;
        else o.error = 'the answer did not read';
      }, (e) => { o.error = e && e.message ? e.message : 'no answer'; })
      .then(() => {
        const shown = o.shown;
        o.busy = false;
        o.shown = null;
        if (DIFFS.get(k) !== o) return;
        shown.forEach((el) => { if (el.ctx && el.dataset.diffKey === k) paintDiff(el); });
      });
  }
  function paintDiff(box) {
    const ctx = box.ctx, h = ctx.h, k = box.dataset.diffKey, got = DIFFS.get(k);
    if (got && got.busy && got.shown) got.shown.add(box);
    if (!got || got.busy) { box.replaceChildren(h('p', 'board-from', 'Reading the diff…')); return; }
    if (got.error) { box.replaceChildren(h('p', 'board-from', `The diff did not come: ${got.error}`)); return; }
    const m = got.meta, head = h('div', 'diff-summary');
    head.append(ctx.chip(m.label, m.tone));
    if (m.source === 'none' && !m.diff) {
      box.replaceChildren(head, h('p', 'board-from', 'No diff is available for this card.'));
      return;
    }
    const stat = h('span', 'diff-stat');
    stat.append(h('span', 'diff-stat-files', `${m.fileCount} ${m.fileCount === 1 ? 'file' : 'files'}`), ' · ',
      h('span', 'diff-stat-add', `+${m.added}`), ' / ', h('span', 'diff-stat-del', `-${m.removed}`));
    head.append(stat);
    const out = [head];
    if (m.truncated) out.push(h('p', 'diff-truncated why-block', `Diff truncated: showing the first part of ${R().diffBytes(m.totalBytes)} total.`));
    let filesList = null;
    if (m.fileCount) {
      const ul = h('ul', 'diff-files');
      ul.append(...m.files.map((f) => {
        const li = h('li', 'diff-file'), s = h('span', 'diff-stat');
        s.append(h('span', 'diff-stat-add', `+${f.added}`), ' / ', h('span', 'diff-stat-del', `-${f.removed}`));
        li.append(h('code', 'diff-file-path', f.path), s);
        return li;
      }));
      filesList = ul;
      out.push(ul);
    }
    const card = box.card || { repo: box.dataset.repo, card: box.dataset.card };
    const DN = window.DASH_APP.use('diff-notes', null);
    if (m.diff && DN && typeof DN.mount === 'function') {
      const host = h('div', 'dn-host');
      const fold = box.closest('details.diff-fold');
      const row = fold ? fold.closest('li') : null;
      const approveBtn = () => row?.querySelector(':scope > .yes [data-act="approve"]');
      const declineBtn = () => row?.querySelector(':scope > .yes [data-act="decline"]');
      DN.mount(host, ctx, m, card, {
        filesList,
        onReload: () => readDiff(box),
        onApprove: approveBtn() ? () => approveBtn()?.click() : null,
        onDecline: declineBtn() ? () => declineBtn()?.click() : null,
      });
      out.push(host);
    } else {
      out.push(m.diff ? ctx.text.unifiedDiff(m.diff, 'Patch diff') : h('p', 'board-from', 'No text diff for this card.'));
    }
    box.replaceChildren(...out);
  }
  // Diff view container for the Card Inspector's Diff tab (load: true fetches immediately when opened).
  function diffView(ctx, repo, card, load = true, sig, cardObj = null) {
    const box = ctx.h('div', 'diff-view');
    if (!hasCardId(repo, card)) {
      box.append(ctx.h('p', 'board-from', 'No diff is available for this card.'));
      return box;
    }
    box.ctx = ctx;
    box.card = cardObj && typeof cardObj === 'object' ? cardObj : { repo, card };
    box.dataset.repo = repo;
    box.dataset.card = card;
    box.dataset.diffKey = diffKey(repo, card);
    if (load) readDiff(box, sig);
    return box;
  }
  // Collapsed <details> fold for Needs you rows: fetches /diff only when the operator opens it.
  function diffFold(ctx, c, label = 'Inspect diff') {
    const h = ctx.h, det = h('details', 'diff-fold'), sum = h('summary', null, label);
    const view = diffView(ctx, c.repo, c.card, false, undefined, c);
    det.ctx = ctx;
    det.card = c;
    det.dataset.repo = c.repo;
    det.dataset.card = c.card;
    det.append(sum, view);
    let wasOpen = false;
    det.addEventListener('toggle', () => {
      const open = det.open;
      if (open === wasOpen) return;
      wasOpen = open;
      if (open) readDiff(view);
    });
    return det;
  }
  // Insert or retain a Needs you row's collapsed diff fold (label: its name) outside ctx.renew()'s made nodes (as shotsIn does).
  function diffIn(li, c, ctx, label) {
    const old = li.querySelector(':scope > details.diff-fold');
    if (!c || !hasCardId(c.repo, c.card)) { if (old) old.remove(); return; }
    if (old && old.dataset.repo === c.repo && old.dataset.card === c.card) {
      old.ctx = ctx;
      old.card = c;
      const v = old.querySelector(':scope > .diff-view');
      if (v) { v.ctx = ctx; v.card = c; }
      return;
    }
    if (old) old.remove();
    const det = diffFold(ctx, c, label), before = li.querySelector(':scope > .fm-more, :scope > .yes, :scope > .row-meta');
    if (before) before.before(det);
    else li.append(det);
  }

  // Whether the page is Control Tower v2 (index.html: its overlay slot, parts/ct-overlays.js), where the Inspector opens.
  const v2 = () => Boolean(window.CT_OVERLAYS && document.getElementById('overlay-bg'));
  window.DASH_APP.watchParts?.(() => (shown() && (S.tab === 'donewhen' || S.tab === 'seats') && S.card && typeof S.card.repo === 'string' && S.card.repo ? [['overview', S.card.repo]] : []));
  window.DASH_APP.part('belt-inspect', () => ({ stages, pushLink, noteChips, open, refresh, tick, activity, diffView, diffFold, diffIn, v2 }));
})();
