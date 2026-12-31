// SPDX-License-Identifier: Apache-2.0
// The head line's tiles: seven figures between the name and the "Live" mark, each over a short label, each a
// link to the panel that holds its detail. Every figure is read from the panels' parts the page already has (data.js
// or the live feed): nothing is collected for them. A figure that is not there is a dash, never 0.
// A tile states the panel it opens and, unless it always shows, `drop`: when the bar is too narrow, the tile with the
// lowest drop goes first. read(part, ctx) gives {value (a number, or null: a dash), fmt, sub (the small text after
// the figure), tone (ok, warn: the small text in the warning colour, or bad), left (a figure that leaves something out: a mark, its words on hover, to a screen
// reader and under the figure at a tap), said (words for the hover and a screen reader only), dash (why a figure that
// was read is a dash, under it at a tap; without it a dash says it was not read)}. app.js draws the tiles,
// counts their figures and fits them to the bar. Only Needs you has a colour (red above zero), and Needs you is never
// dropped, so red always means "act" and is always in view.
(function () {
  'use strict';
  const n = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
  const plural = (k, one, many) => `${k} ${k === 1 ? one : many}`;
  // A cost figure with steps left out for want of a price says so: never a bare low figure. A cost that was read and is
  // null was not priced (the price table could not be run), or, per landed card, no card landed in the 7 days
  // (snapshot.sh, perLanded): its dash says which, not that it was not read.
  // A figure that holds steps priced as an estimate (estimate: how many) has `~` and says so on hover.
  function cost(c, figure, leftOut, estimate, ctx) {
    if (!c) return { value: null };
    const left = n(c[leftOut]) !== null ? c[leftOut] : n(c.unpricedSteps) || 0;
    const est = n(c[estimate]) || 0;
    const landed = c.landedAfter && typeof c.landedAfter === 'object' ? Object.values(c.landedAfter).reduce((s, v) => s + (n(v) || 0), 0) : null;
    return { value: n(c[figure]), fmt: (v) => ctx.money(v, est > 0), left: left > 0 ? `${plural(left, 'step has', 'steps have')} no price` : null,
      said: est > 0 ? `${plural(est, 'step is', 'steps are')} an estimate` : null,
      dash: figure === 'perLandedUsd' && landed === 0 ? 'No card landed in 7 days' : 'Not priced' };
  }
  const costSplitText = (parts, ctx) => window.DASH_APP.costSplitText?.(parts, ctx) ?? null;
  function totalCost(costPart, windowKey, ctx) {
    const tot = costPart && costPart.sessions && costPart.sessions.totals && costPart.sessions.totals[windowKey];
    if (tot && typeof tot === 'object') {
      const left = n(tot.leftOut) || 0;
      const est = n(tot.estimate) || 0;
      const split = costSplitText(tot.parts, ctx);
      const notes = [est > 0 ? `${plural(est, 'item is', 'items are')} an estimate` : null, split].filter(Boolean).join('; ');
      return {
        value: n(tot.usd),
        fmt: (v) => ctx.money(v, est > 0),
        left: left > 0 ? `${plural(left, 'call has', 'calls have')} no price` : (tot.partial ? 'Some sessions could not be read' : null),
        said: notes || null,
        dash: 'Not priced',
      };
    }
    const c = costPart && costPart.cards;
    return windowKey === 'today' ? cost(c, 'todayUsd', 'todayLeftOut', 'todayEstimate', ctx) : cost(c, 'weekUsd', 'weekLeftOut', 'weekEstimate', ctx);
  }
  // its state, the slots in use across all projects of the slots in force ("7 of 10", the figure Belt 3D's deck gives:
  // dashboard_panels.sh, slots; the "Cards building" tile counts against the card cap instead), today's cost across projects, and
  // the one control that pauses or resumes the whole machine, "Pause all projects" (POST machine: it names no project
  // and changes no project's own record), and when paused who paused it and how to resume. With more than one project, the filter that shows one project only on every list (the one
  // project picker: the Board and the Rules show the project it picks), and the
  // sort that keeps each project's rows together. It is drawn again only when what it shows changed, so the control
  // keeps the focus; what the host answered stays until the state it changed is read.
  // With the all-projects daily dollar limit on (the host file's dayUsd: the part's dayUsd, 0 for off), the cost
  // names it; once it pauses the picks (the part's state LIMIT), the head has its chip, a link to the All projects
  // panel (ALL, panels/machine.js) and the line that says what waits and until when.
  const LIMIT = 'paused by all-projects daily limit', ALL = 'machine-all';
  // A state's chip: [its words, its tone, its full words for the hover when the words are short]. The limit's chip is
  // short, so the head's row keeps one line in Machine Pulse at a desktop width (ct-shell.css).
  const STATE = { running: ['Running', 'ok'], paused: ['Paused', 'warn'], stopped: ['Stopped', 'bad'], 'not read': ['Not read', 'warn'],
    [LIMIT]: ['Paused by limit', 'warn', 'Paused by the all-projects daily limit'] };
  // The line of a machine the all-projects limit paused (machinedaywhy(), conveyor/lib/records.sh). Its spend is named
  // only when no step of today is priced as an estimate: the limit counts no estimated step (as pausedSaid() in app.js).
  function limitSaid(d, ctx) {
    const k = n(d.used), spent = n(d.todayUsd) !== null && d.todayEstimate === 0 ? `, ${ctx.money(d.todayUsd)},` : '';
    const running = k === null ? 'The cards running finish.' : k === 0 ? 'No card is running.' : k === 1 ? 'The 1 card running finishes.' : `The ${k} cards running finish.`;
    return `Paused: today's spend of every project${spent} reached 90% of the${n(d.dayUsd) > 0 ? ` ${ctx.money(d.dayUsd)}` : ''} all-projects daily limit. ${running} No project starts a new card until midnight, or until you raise or turn off the limit on the Rules tab.`;
  }
  // Matches snapshot/hostcli.py reset_time(): UTC with optional fractional seconds and Z or +00:00.
  const PAUSE_UTC = /^([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(\.[0-9]+)?(?:Z|\+00:00)$/;
  const parseUtcParts = (iso) => {
    if (typeof iso !== 'string') return null;
    const m = PAUSE_UTC.exec(iso);
    if (!m) return null;
    const ms = Date.parse(`${m[1]}Z`);
    if (!Number.isFinite(ms) || new Date(ms).toISOString() !== `${m[1]}.000Z`) return null;
    const frac = m[2] || '';
    return { ms, frac, value: ms + (frac ? Number(frac) * 1000 : 0) };
  };
  const parseUtc = (iso) => {
    const p = parseUtcParts(iso);
    return p ? p.value : NaN;
  };
  // Canonical YYYY-MM-DDTHH:MM:SSZ for control/machine pause --until (rounds any nonzero fraction up a second).
  const toPauseUtc = (p) => new Date(p.ms + (p.frac && /[1-9]/.test(p.frac) ? 1000 : 0)).toISOString().replace(/\.000Z$/, 'Z');
  const resumeText = (iso, nowMs = Date.now()) => {
    const target = parseUtc(iso);
    if (!Number.isFinite(target)) return null;
    const left = target - nowMs;
    if (left <= 0) return 'Resuming…';
    return `Resumes in ${window.DASH_APP.ago(left)}`;
  };
  const timedPauseOptions = (resetIso, nowMs = Date.now()) => {
    const opts = [
      { label: '1 hour', args: ['--for', '1h'] },
      { label: '2 hours', args: ['--for', '2h'] },
      { label: '4 hours', args: ['--for', '4h'] },
    ];
    const rp = parseUtcParts(resetIso);
    if (rp && Number.isFinite(rp.value) && rp.value > nowMs) opts.push({ label: 'Until next 5h reset', args: ['--until', toPauseUtc(rp)] });
    return opts;
  };
  const timedPauseSelect = (h, act, label, resetIso, onPick) => {
    const sel = h('select', 'field board-select pause-timed');
    sel.dataset.act = act;
    sel.setAttribute('aria-label', label);
    const blank = h('option', null, act === 'pause-timed' ? 'Timed pause…' : 'For…');
    blank.value = '';
    sel.append(blank);
    const opts = timedPauseOptions(resetIso);
    opts.forEach((o, i) => {
      const el = h('option', null, o.label);
      el.value = String(i);
      sel.append(el);
    });
    sel.addEventListener('change', () => {
      const idx = sel.value === '' ? -1 : Number(sel.value);
      sel.value = '';
      if (idx >= 0 && opts[idx]) onPick(opts[idx].args.slice());
    });
    return sel;
  };
  const timedPauseChip = (h, ctx, iso, nowMs = Date.now()) => {
    const target = parseUtc(iso);
    const text = resumeText(iso, nowMs);
    if (!text) return null;
    const c = ctx.chip(text, 'warn');
    c.classList.add('pause-resume-chip');
    c.dataset.pauseUntil = iso;
    c.title = `Paused until ${window.DASH_APP.stamp(target, { date: true })}`;
    return c;
  };
  const timedPauseTick = (root, nowMs = Date.now()) => {
    if (!root || typeof root.querySelectorAll !== 'function') return;
    root.querySelectorAll('[data-pause-until]').forEach((el) => {
      const text = resumeText(el.dataset.pauseUntil, nowMs);
      if (text && el.textContent !== text) el.textContent = text;
    });
  };
  window.DASH_APP.timedPause = { resumeText, options: timedPauseOptions, select: timedPauseSelect, chip: timedPauseChip, tick: timedPauseTick };

  const MACHINE_KEY = 'machine-toggle';
  let sent = null;  // the machine control sent last: {state: the state it was sent in, undo, to: the state the host took it to, or null, pauseUntil?}
  let lastMachine = null;
  const machineRedraw = () => {
    if (!lastMachine) return;
    lastMachine.el.dataset.key = '';
    machine(lastMachine.el, lastMachine.d, lastMachine.ctx);
  };
  // Pause and resume undo each other: one click, and the shared feedback message carries the host fact and Undo.
  // Progress shows at the pressed control (or the shared toast when hidden), and a pause that takes effect later
  // reports Started while the existing head view tracks the state.
  function sendMachine(act, back, onDone, args, opts = {}) {
    if (!lastMachine) return false;
    const af = window.ACT_FEEDBACK;
    if (af?.isRunning(MACHINE_KEY)) return false;
    const { d, ctx } = lastMachine;
    const margs = act === 'pause' && Array.isArray(args) && args.length ? args : null;
    const focus = opts.focus || `machine-${act}`;
    const btn = opts.btn || null;
    const doneWord = act === 'pause' ? (d.state === 'paused' ? 'Paused' : 'Started') : 'Resumed';
    // A refused or unanswered change leaves the machine as the host last took it: that state stays (to).
    const was = (sent && sent.state === d.state && sent.to) || null;
    const wasUntil = sent && sent.state === d.state ? sent.pauseUntil : undefined;
    const onShow = typeof opts.onShow === 'function'
      ? opts.onShow
      : (window.CT_OVERLAYS?.showPulse ? () => window.CT_OVERLAYS.showPulse() : null);
    const handle = af?.start({
      key: MACHINE_KEY,
      focus,
      btn,
      page: 'Machine Pulse',
      running: act === 'pause' ? 'Pausing' : 'Resuming',
      done: doneWord,
      onShow,
      onDraw: machineRedraw,
      onRetry: () => sendMachine(act, back, onDone, args, { ...opts, btn: null }),
    });
    const body = margs ? { action: act, args: margs } : { action: act };
    ctx.post('machine', body).then((r) => window.DASH_APP.textOrStatus(r).then((t) => {
      if (!r.ok) return [`Not changed: ${String(t).trim() || `${ctx.answerer} answered ${r.status}`}`, null, null, false, undefined];
      const match = act === 'pause' ? /paused until ([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z)/.exec(t) : null;
      const pu = match ? match[1] : null;
      const puMs = pu ? parseUtc(pu) : NaN;
      const msg = act === 'pause'
        ? `${Number.isFinite(puMs) ? `Paused every project until ${window.DASH_APP.stamp(puMs, { date: true })}` : 'Paused every project'}. The head shows it in about a minute.`
        : 'Resumed every project. The head shows it in about a minute.';
      return [msg, back ? null : act === 'pause' ? 'resume' : 'pause', act === 'pause' ? 'paused' : 'running', true, pu];
    }),
    (e) => [e?.localError || `Not changed: ${ctx.answerer} did not answer. Check it is on, then try again.`, null, null, false, undefined]).then(([text, undo, to, ok, pu]) => {
      if (ok) {
        sent = { state: d.state, undo, to: to || was, pauseUntil: pu };
        if (handle) {
          handle.ok({
            doneText: doneWord,
            detail: text,
            doneAction: undo ? { label: 'Undo', run: () => sendMachine(undo, true) } : null,
            showToast: true,
          });
        } else {
          machineRedraw();
        }
      } else {
        sent = was ? { state: d.state, undo: null, to: was, pauseUntil: wasUntil } : null;
        if (handle) handle.fail({ reason: text });
        else machineRedraw();
      }
      if (typeof onDone === 'function') onDone(text, undo, ok);
    });
    return true;
  }
  function machine(el, d, ctx) {
    const prevState = lastMachine?.d?.state;
    lastMachine = { el, d, ctx };
    const h = ctx.h, repos = Array.isArray(d.repos) ? d.repos.filter((r) => typeof r === 'string') : [];
    const af = window.ACT_FEEDBACK;
    const stateChanged = Boolean((sent && sent.state !== d.state) || (prevState !== undefined && prevState !== d.state));
    if (sent && sent.state !== d.state) sent = null;
    if (stateChanged && af?.stateOf(MACHINE_KEY)?.phase === 'bad') af.clear(MACHINE_KEY);
    const bp = window.DASH_APP.partData && window.DASH_APP.partData('board');
    const reset = (bp && bp.guard && typeof bp.guard.fiveHourResetsAt === 'string' && bp.guard.fiveHourResetsAt) || null;
    const pauseUntil = sent && sent.state === d.state && sent.pauseUntil !== undefined
      ? sent.pauseUntil
      : (d.state === 'paused' && typeof d.pauseUntil === 'string' && d.pauseUntil ? d.pauseUntil : null);
    // "Build machine" only when one is set up; on one machine Conveyor runs on this one (#112).
    const where = ctx.answerer === 'the build machine' ? 'Build machine' : 'This machine';
    const key = JSON.stringify([d.host, where, d.state, pauseUntil, reset, d.cap, d.used, d.todayUsd, d.todayLeftOut, d.todayEstimate, d.todayParts, d.dayUsd, repos, ctx.project(), ctx.sorted(), Boolean(sent && sent.undo)]);
    if (el.dataset.key === key) {
      const b = el.querySelector('[data-act="machine-pause"], [data-act="machine-resume"]');
      const sel = el.querySelector('[data-act="machine-pause-timed"]');
      if (b) af?.apply(b, MACHINE_KEY);
      if (sel) af?.apply(sel, MACHINE_KEY);
      return;
    }
    const held = el.contains(el.ownerDocument.activeElement) ? el.ownerDocument.activeElement.dataset.act : null;
    el.dataset.key = key;
    el.dataset.state = String(d.state);
    const [word, tone, full] = STATE[d.state] || ['State not read', 'warn'];
    const state = () => { const c = ctx.chip(word, tone); if (full) c.title = full; return c; };
    // The Board's facts as parts (ctx.text, parts/app-facts.js): the machine's name, the slots and today's cost each a
    // measure, with its share bar when it has a limit; the state a chip; steps with no price a chip of their own. The
    // labels are short, so the row stays one line in Machine Pulse at a desktop width (ct-shell.css); each figure's
    // full words are its hover.
    const measure = ctx.text.measure, used = n(d.used) === null ? '—' : String(d.used), cap = n(d.cap) !== null ? String(d.cap) : null;
    const name = d.host ? measure(where, d.host) : h('span', null, where);
    name.classList.add('machine-name');
    // Slots, never "cards building": the Cards building tile counts cards against the card cap, a landing card not
    // among them, so the same words over a different figure read as two counts of one thing.
    const slots = measure('Slots', used, cap);
    slots.classList.add('machine-slots');
    // The figure in words, for this hover and Machine Pulse's pill (parts/ct-shell.js).
    slots.title = slots.dataset.said = cap !== null ? `${used} of ${cap} machine slots in use` : `${used} machine slots in use, no limit for the machine`;
    const limit = n(d.dayUsd) > 0 ? ctx.money(d.dayUsd) : null;
    const spent = n(d.todayUsd) === null ? 'not priced' : ctx.money(d.todayUsd, n(d.todayEstimate) > 0);
    const cost = measure('Cost today', spent, limit);
    cost.classList.add('machine-cost');
    const split = costSplitText(d.todayParts, ctx);
    cost.title = `Today's cost of every project: ${spent}${limit ? ` of the ${limit} all-projects limit` : ''}${split ? `. ${split}` : ''}`;
    const gapUnit = Array.isArray(d.todayParts) ? ['call has', 'calls have'] : ['step has', 'steps have'];
    const gap = () => (n(d.todayLeftOut) > 0 ? [ctx.chip(`${plural(d.todayLeftOut, gapUnit[0], gapUnit[1])} no price`, 'warn')] : []);
    const parts = [name, state(), ...(pauseUntil ? [timedPauseChip(h, ctx, pauseUntil)].filter(Boolean) : []), slots, cost, ...gap()];
    let ctlBtn = null, ctlSel = null;
    if ((d.state === 'paused' || d.state === 'running' || d.state === 'stopped' || d.state === LIMIT) && !(sent && sent.undo)) {
      const act = d.state === 'paused' ? 'resume' : 'pause';
      // Named by its scope, so it is not taken for one project's pause or the Board's.
      const b = h('button', 'btn', act === 'pause' ? 'Pause all projects' : 'Resume all projects');
      b.type = 'button'; b.dataset.act = `machine-${act}`; b.dataset.focus = `machine-${act}`;
      b.title = act === 'pause' ? 'No project starts a new card; cards running finish. No project\'s own pause or cap changes.' : 'Each project picks again as its own record says.';
      b.onclick = () => { sendMachine(act, false, null, null, { btn: b, focus: `machine-${act}` }); };
      ctlBtn = b;
      // What it does, printed at phone width (ct-base.css, .phone-note), where no hover text shows.
      parts.push(b);
      if (act === 'pause') {
        const sel = timedPauseSelect(h, 'machine-pause-timed', 'Pause all projects for a set time', reset, (args) => sendMachine('pause', false, null, args, { btn: sel, focus: 'machine-pause-timed' }));
        sel.dataset.focus = 'machine-pause-timed';
        ctlSel = sel;
        parts.push(sel);
      }
      parts.push(h('span', 'phone-note', b.title));
    }
    // Paused: who paused it and how to start it again, in one line. By the all-projects limit, a link to where it is
    // set first: on the Board it opens that panel (a click with a key held opens it as a link, as a tile does).
    if (d.state === LIMIT) {
      const raise = h('a', 'machine-raise', 'Raise or turn off the limit');
      // The Rules tab's Projects view, the one view All projects shows in (parts/rules-studio.js).
      raise.href = ctx.panelHref(ALL).replace('#', '&view=projects#'); raise.dataset.act = 'machine-raise';
      raise.addEventListener('click', (e) => { if (!(e.button || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) && ctx.goTo(ALL)) e.preventDefault(); });
      parts.push(raise);
    }
    const why = d.state === LIMIT ? limitSaid(d, ctx) : ctx.pausedSaid(d.state, null, null);
    if (why) parts.push(h('span', 'machine-paused', why));
    if (repos.length > 1) {
      const pick = h('label', 'machine-filter'), sel = h('select', 'field'), all = h('option', null, 'All projects');
      sel.dataset.act = 'project';
      all.value = ''; sel.append(all);
      repos.forEach((r) => { const o = h('option', null, r); o.value = r; sel.append(o); });
      sel.value = ctx.project() || '';
      sel.addEventListener('change', () => ctx.setProject(sel.value || null));
      pick.append(h('span', 'board-label', 'Show'), sel);
      const sort = h('label', 'machine-sort'), box = h('input');
      box.type = 'checkbox'; box.dataset.act = 'psort'; box.checked = ctx.sorted();
      box.addEventListener('change', () => ctx.setProjectSort(box.checked));
      sort.append(box, h('span', null, 'Sort by project'));
      parts.push(pick, sort);
    }
    el.replaceChildren(...parts);
    if (ctlBtn) af?.apply(ctlBtn, MACHINE_KEY);
    if (ctlSel) af?.apply(ctlSel, MACHINE_KEY);
    if (held) { const again = el.querySelector(`[data-act="${held}"]`); ctx.focusQuiet(again); }
  }
  // The cards of Needs you's part d that ask: each with a card id, a question, when it asked and 2 to 4 options, all
  // text; an entry of any other shape is left out. The Needs you tile counts them here, and the Needs you panel lists
  // and counts them with it (panels/needs.js): this file loads on every page, a panel file only where panels are drawn.
  const asksOf = (d) => (d.cards && Array.isArray(d.cards.asks) ? d.cards.asks.filter((x) => x && typeof x.card === 'string' && typeof x.question === 'string' && typeof x.since === 'string'
    && Array.isArray(x.options) && x.options.length >= 2 && x.options.length <= 4 && x.options.every((o) => typeof o === 'string')) : []);
  window.DASH_APP.asksOf = asksOf;
  const heldCardsOf = (d) => (Array.isArray(d.entries?.heldCards) ? d.entries.heldCards.filter((x) => x && typeof x.card === 'string' && x.card) : []);
  window.DASH_APP.heldCardsOf = heldCardsOf;
  const stoppedOf = (d) => {
    const c = d?.cards;
    if (!Array.isArray(c?.waiting) || !Array.isArray(c.blocked)) return null;
    const covered = Array.isArray(d.entries?.covered) ? d.entries.covered.filter((x) => x && typeof x === 'object') : [];
    const { pushOwner, givenOf, foremanOwned } = window.DASH_APP.needActions;
    const given = givenOf(d);
    return c.waiting.concat(c.blocked.filter((x) => !foremanOwned(x, given) && (!x.push || !pushOwner(x, given))), asksOf(d), heldCardsOf(d), covered);
  };
  window.DASH_APP.stoppedOf = stoppedOf;
  window.DASH_APP.head({
    label: 'At a glance',
    // set(read): the state the host took the machine to, while the state read is still the one it was sent in, or null
    // (machineState in parts/app-tabs.js): the panels see a pause the host took before the snapshot shows it.
    machine: {
      part: 'machine',
      draw: machine,
      key: MACHINE_KEY,
      set: (read) => (sent && sent.to && sent.state === read ? sent.to : null),
      send: (act, back, onDone, args, opts) => sendMachine(act, back, onDone, args, opts),
    },
    tiles: [
      // With the all-projects daily limit on (the machine part's dayUsd), "of $<limit>" after the figure, in the warning
      // colour once that limit paused the picks.
      { key: 'today', label: 'Cost today', panel: 'cost',
        read: (part, ctx) => {
          const r = totalCost(part('cost'), 'today', ctx), m = part('machine');
          return m && n(m.dayUsd) > 0 ? Object.assign(r, { sub: `of ${ctx.money(m.dayUsd)}`, tone: m.state === LIMIT ? 'warn' : null }) : r;
        } },
      { key: 'week', label: 'Cost, 7 days', panel: 'cost', drop: 1,
        read: (part, ctx) => totalCost(part('cost'), 'week', ctx) },
      { key: 'per', label: 'Cost per landed card', panel: 'cost', drop: 2,
        read: (part, ctx) => cost(part('cost') && part('cost').cards, 'perLandedUsd', 'perLandedLeftOut', 'perLandedEstimate', ctx) },
      // Cards on the belt of the card cap (the Belt part's cap: dashboard_panels.sh, cardcap), in any step and waiting
      // or not; a card that lands (offCap), or has landed and waits for its push, does not count against the card cap
      // (belt.js), though a landing card still holds a machine slot.
      { key: 'belt', label: 'Cards building', panel: 'belt', drop: 5,
        read: (part) => {
          const b = part('belt');
          const all = b && Array.isArray(b.cards) ? b.cards.filter((c) => !(c && (c.landed || c.offCap))).length : null;
          // The loop's own count while a snapshot is behind the card records (the part's building), as belt.js counts.
          const cards = all !== null && n(b.building) !== null ? b.building : all;
          return { value: cards, sub: cards !== null && n(b.cap) !== null ? `of ${b.cap}` : null };
        } },
      // Issues ready to be picked, then those held: by the owner, by a label or by a rule, as the Board splits the open
      // issues, summed over every project on the host (the record the Board steers, when one is, and each of its
      // others, or compact openSplits on scoped SSE events); without a project's split (GitHub did not list its
      // issues), a dash. So too while a project of its list is neither held nor in openSplits: a sum of fewer projects
      // is no count. It links to Held and queued issues.
      { key: 'queued', label: 'Waiting to build', panel: 'board', drop: 4,
        read: (part) => {
          const board = part('board');
          const by = board && board.openSplits && typeof board.openSplits === 'object' ? board.openSplits : null;
          const repos = board && Array.isArray(board.repos) ? board.repos : [];
          const has = (r) => r === board.repo || Object.prototype.hasOwnProperty.call(board.others || {}, r)
            || Boolean(by && Object.prototype.hasOwnProperty.call(by, r));
          if (board && repos.some((r) => !has(r))) return { value: null, sub: null };
          const splitOf = (r) => {
            if (r === board.repo) return (board.open && board.open.split) || {};
            if (by && Object.prototype.hasOwnProperty.call(by, r)) return by[r] || {};
            return (board.others && board.others[r] && board.others[r].open && board.others[r].open.split) || {};
          };
          const splits = !board ? [] : repos.length ? repos.map(splitOf)
            : [board.repo ? board : null].concat(Object.values(board.others || {})).filter(Boolean).map((r) => (r && r.open && r.open.split) || {});
          const sum = (f) => (splits.length && splits.every((s) => f(s) !== null) ? splits.reduce((k, s) => k + f(s), 0) : null);
          const queued = sum((s) => n(s.queued));
          const held = sum((s) => (n(s.you) !== null && n(s.labelOrRule) !== null ? s.you + s.labelOrRule : null));
          return { value: queued, sub: queued !== null && held !== null ? `· ${held} held` : null };
        } },
      // The day's landings, every card of the day but a split's umbrella (the part's count: the snapshots' landedCount,
      // dashboard_panels.sh), not its cards, which
      // hold only the newest each snapshot keeps; a dash when a record did not give its count.
      { key: 'landed', label: 'Landed today', panel: 'landed', drop: 3,
        read: (part) => { const l = part('landed'); return { value: l ? n(l.count) : null }; } },
      // Cards stopped for the owner: held, waiting for their yes, blocked, or asking a decision (cards.asks, read as the
      // Needs you panel reads it: asksOf, above). When none wait, count the other open items in the dock. With more than
      // one project on the host, each project's count follows, so a block in the project not on screen is seen.
      { key: 'needs', label: 'Needs you', panel: 'needs',
        read: (part) => {
          const c = part('needs') && part('needs').cards;
          // With one item a project of the held issues a collaborator or someone outside opened (cards.opened), as
          // the Needs you panel shows them.
          const asks = c && Array.isArray(c.opened) ? Array.from(new Set(c.opened.filter((x) => x && typeof x.repo === 'string').map((x) => x.repo))) : [];
          const stopped = stoppedOf(part('needs'));
          const cards = stopped === null ? null : stopped.length;
          const k = cards === null ? null : cards + asks.length;
          if (k === 0 && window.DASH_APP.needsCount) {
            const open = window.DASH_APP.needsCount(part('needs'));
            if (open) return { value: open, tone: 'bad', said: plural(open, 'item needs you', 'items need you') };
          }
          const repos = part('board') && Array.isArray(part('board').repos) ? part('board').repos : [];
          const per = k !== null && repos.length > 1 ? repos.map((r) => `${r} ${stopped.filter((x) => x && x.repo === r).length + (asks.includes(r) ? 1 : 0)}`).join(' · ') : null;
          const said = [cards ? `${plural(cards, 'card is', 'cards are')} stopped for you` : '', asks.length ? 'issues opened by others wait for your yes' : ''].filter(Boolean).join(', and ');
          return { value: k, tone: k === null ? null : k > 0 ? 'bad' : 'ok', sub: per ? `· ${per}` : null,
            said: k > 0 ? `${said}${per ? ` (${per})` : ''}` : null };
        } },
    ],
  });
}());
