// SPDX-License-Identifier: Apache-2.0
// Projects and Foremen: each project of the machine's one Conveyor in a section of its own, then each Foreman. Its
// part (dashboard.sh, machine): {host, state, cap, used, todayUsd, todayExact, repos, projects, foremen, foremenError}; the machine's
// own figures are the machine head's (head.js), on every tab.
// A project is {repo, state, reason, loop, mode, cap, guard (the weekly-limit guard's percent | null), used, needs, belt, queue, held, order, rules, models, landedToday,
// todayUsd, todayLeftOut (the steps that cost leaves out for having no price)}. Its section is its state line (its
// own state, its cards holding a slot of its own cap, landed today and its cost today), who paused it and why, its
// rules, its two models and its judge (off, or its model), and "Open its Board" and "Open its rules", which show that project's Overview and Rules. It has no list of cards and no
// control of its own: its cards are on Overview, and its one pause is Pause and stop there (panels/board.js).
// A Foreman is {projects, group, held, since, lastWakeAt, lastNoteAt, waiting}: a project's own, or one of a group with its
// projects named; whether a session holds the role (its mark, or its note on a blocked card) and since when, when it was
// last woken, when it last noted a blocked card (kept after the note ends), and what waits on it: the wakes not relayed
// yet and each card Needs you says it has ("Foreman has it"). A project with no Foreman says so. The machine head's filter shows one project's section and its Foreman only.
// A project, and a Foreman of one, that the all-projects daily dollar limit paused (LIMIT) has that limit's chip: a
// Foreman by its project's state, or by the machine's state while its project's snapshot still says running (limitedRepos).
// The same part draws All projects, first on the Rules tab (<PART>-all, below).
(function () {
  const PART = 'machine';
  const { MACHINE_LIMIT: LIMIT, machineStateLabel: stateLabel, machineTone } = window.DASH_APP;
  const num = (v) => typeof v === 'number' && Number.isFinite(v);
  // The share of the all-projects daily limit where no project starts a new card (machinedaywhy(),
  // conveyor/lib/records.sh): All projects' bar and Machine Pulse (parts/ct-shell.js) put their mark there.
  const PAUSE_AT = 0.9;
  // A control of one project, found again after a draw by its data-project (a " or \ in the name escaped).
  const ofProject = (repo) => `[data-project="${String(repo).replace(/["\\]/g, '\\$&')}"]`;
  // The projects whose Foreman has the all-projects limit's chip: its own snapshot says that pause, or the machine
  // state says it (dashboard_panels.sh, machine) and its own snapshot, older, still says running. Tested with no page
  // in dashboard-logic.machine.test.mjs.
  const limitedRepos = (d) => new Set((Array.isArray(d.projects) ? d.projects : [])
    .filter((p) => p && (p.state === LIMIT || (d.state === LIMIT && p.state === 'running'))).map((p) => p.repo));
  // The bar's pause colour: the machine state says the all-projects pause. After a Save (sent) the state is of the limit
  // before it, so the colour stays only while the figure the engine counts reaches the pause mark of the limit saved
  // (set): exact, today's dollars of the exact-priced spend across all of Conveyor's costs (the machine part's
  // todayExact from snap.cost.daySpent.usd, falling back to card-only cost.todayExact on older snapshots; dayspent(),
  // conveyor/lib/records.sh), never the figure drawn, which holds estimated spend too. With no exact
  // figure (an older snapshot), the snapshot's state.
  const meterOver = (state, sent, exact, set) => state === LIMIT
    && (!sent || !num(exact) || !num(set) || exact * 100 >= set * (PAUSE_AT * 100) - 1e-6);
  // Which Foreman terminal links show for a row: none while terminals are off or there are no projects;
  // one per project for a group of two or more; otherwise only the first project.
  const foremanLinks = (names, isGroup, terminalsOn) => {
    if (terminalsOn !== true || !Array.isArray(names) || !names.length) return [];
    const list = names.map(String);
    return isGroup && list.length > 1 ? list : [list[0]];
  };
  window.DASH_MACHINE_RULES = { limitedRepos, meterOver, foremanLinks, PAUSE_AT };

  // Its rules as the Board's facts (ctx.text): the priorities it builds and the labels it never builds as measures,
  // follow-ups on or off as a chip.
  function rulesSaid(r, ctx, compact = false) {
    const p = ctx.h('p', 'project-rules fact-row'), measure = ctx.text.measure;
    if (!r || typeof r !== 'object') { p.append(measure('Rules', 'not read')); return p; }
    const on = ['P0', 'P1', 'P2', 'P3'].filter((k) => r[k] !== false);
    const never = Array.isArray(r.never) ? r.never : [];
    if (compact) {
      p.append(...(on.length ? on : ['No priority']).map((k) => ctx.chip(k, 'quiet')));
      if (r.followups === false) p.append(ctx.chip('No follow-ups', 'quiet'));
      p.append(...never.map((label) => ctx.chip(`✕ ${label}`, 'bad')));
      return p;
    }
    p.append(measure('Rules: builds', on.length ? on.join(', ') : 'no priority'), r.followups === false ? ctx.chip('No follow-ups', 'quiet') : ctx.chip('Follow-ups', 'ok'));
    if (never.length) p.append(measure('Never', never.join(', ')));
    return p;
  }
  const modelOf = (s) => (s && s.model ? `${s.model}${s.effort ? ` · ${s.effort}` : ''}` : 'not read');
  // The review's judge: off, or on with its model in force.
  const judgeOf = (j) => (j && j.on === false ? 'off' : j && j.on === true ? modelOf(j) : 'not read');
  // The matrix uses model chips in place of the Projects panel's measures.
  function seats(m, ctx, compact = false) {
    const p = ctx.h('p', 'project-models fact-row');
    const measure = (name, value, seat) => {
      if (!compact) {
        const model = seat?.model ? ctx.metaPills({ parts: [seat] }) : value;
        return ctx.text.measure(name, name === 'Judge' && m.judge?.on === false ? ctx.chip('Off', 'quiet') : model);
      }
      const chip = ctx.chip(value, 'quiet');
      chip.title = `${name} · ${value}`;
      chip.setAttribute('aria-label', chip.title);
      if (seat?.model) chip.classList.add(window.DASH_APP.modelClass(seat.model));
      return chip;
    };
    if (!m || typeof m !== 'object') p.append(measure('Models', 'not read'));
    else p.append(measure('Builder', modelOf(m.builder), m.builder), measure('Reviewer', modelOf(m.reviewer), m.reviewer),
      measure('Judge', judgeOf(m.judge), m.judge?.on === true ? m.judge : null));
    return p;
  }

  const foremanHref = (repo) => `/terminal?open=foreman&repo=${encodeURIComponent(String(repo))}`;
  function openForemanLink(ctx, repo, groupNames) {
    const a = ctx.h('a', 'btn btn-quiet', groupNames ? `Open Foreman (${repo})` : 'Open Foreman');
    a.href = foremanHref(repo);
    a.dataset.act = 'open-foreman';
    a.dataset.repo = String(repo);
    if (groupNames) {
      a.dataset.projects = groupNames.join(' ');
      a.title = `Open group Foreman (${groupNames.join(', ')})`;
    }
    a.target = '_blank';
    a.rel = 'noopener';
    return a;
  }

  function projectSlots(p, ctx) {
    const slots = ctx.text.measure('Cards at once', num(p.used) ? String(p.used) : '—', num(p.cap) ? String(p.cap) : null);
    slots.classList.add('project-slots');
    return slots;
  }

  function landedToday(p, ctx) {
    return ctx.text.measure('Landed today', num(p.landedToday) ? String(p.landedToday) : '—');
  }

  function projectNotes(el, p, ctx) {
    const h = ctx.h;
    const why = ctx.pausedSaid(p.state, p.repo, p.guard, p.reason, { spent: p.todayUsd, estimate: p.todayEstimate, limit: p.rules ? p.rules.dayusd : null });
    if (why) el.append(ctx.text.fill(h('p', 'project-paused'), why, null, new Set(), 'paused'));
    if (p.reason) el.append(ctx.text.fill(h('p', 'reason'), p.reason, null, new Set(), 'paused'));
    if (p.mode !== 'run' && p.mode !== 'pause' && p.mode !== 'stop') el.append(h('p', 'unknown', `Conveyor could not read its settings on ${ctx.machine}, so it picks no new card. Run Conveyor's control command on ${ctx.machine}: it says what is wrong.`));
  }

  function project(p, ctx) {
    const h = ctx.h, li = h('li', 'project'), measure = ctx.text.measure;
    li.dataset.project = p.repo; li.dataset.state = String(p.state); li.dataset.key = `project:${p.repo}`;
    const head = h('div', 'project-head'), name = h('h3', 'project-name');
    name.append(ctx.tag(p.repo));
    const value = h('span', 'ct-row-wrap');
    if (Number.isInteger(p.cap) && p.cap > 0 && num(p.used)) value.append(ctx.text.slotPips(p.cap, p.used));
    value.append(`${num(p.used) ? p.used : '—'}/${num(p.cap) ? p.cap : '—'}`);
    const slots = measure('Cards at once', value);
    slots.classList.add('project-slots');
    const costEl = measure('Cost today', ctx.money(p.todayUsd, num(p.todayEstimate) && p.todayEstimate > 0));
    const costSplit = window.DASH_APP.costSplitText?.(p.todayParts, ctx);
    if (costSplit) costEl.title = costSplit;
    head.append(name, ctx.chip(p.state ? stateLabel(p.state) : 'State not read', machineTone(p.state)), slots,
      landedToday(p, ctx), costEl);
    const gapUnit = Array.isArray(p.todayParts) ? ['call has', 'calls have'] : ['step has', 'steps have'];
    if (num(p.todayLeftOut) && p.todayLeftOut > 0) head.append(ctx.chip(`${p.todayLeftOut} ${p.todayLeftOut === 1 ? gapUnit[0] : gapUnit[1]} no price`, 'warn'));
    li.append(head);
    projectNotes(li, p, ctx);
    // Its rules, its two models and its judge, one line each, so the projects compare side by side.
    li.append(rulesSaid(p.rules, ctx), seats(p.models, ctx));
    li.append(projectActs(p, ctx));
    return li;
  }

  function projectActs(p, ctx) {
    const h = ctx.h, acts = h('div', 'project-acts');
    const open = (label, act, tab) => {
      const b = h('button', 'btn btn-quiet', label);
      b.type = 'button'; b.dataset.act = act;
      // Its rules: the Rules tab's Rules view (?view=, parts/rules-studio.js), not the view picked before (Projects hides them).
      // The view goes in the new address alone (setTab's set): Back returns to this one as it was.
      b.addEventListener('click', () => { ctx.pickRepo(p.repo); ctx.setTab(tab, true, tab === 'rules' ? { view: 'rules' } : undefined); });
      return b;
    };
    const fmLinks = foremanLinks([p.repo], false, ctx.terminalsOn()).map((r) => openForemanLink(ctx, r));
    acts.append(open('Open its Board', 'open-board', 'overview'), open('Open its rules', 'open-rules', 'rules'), ...fmLinks);
    return acts;
  }

  function foremanActs(names, isGroup, ctx) {
    const targets = foremanLinks(names, isGroup, ctx.terminalsOn());
    if (!targets.length) return null;
    const acts = ctx.h('div', 'row-acts');
    const groupNames = targets.length > 1 ? targets : null;
    targets.forEach((r) => {
      const link = openForemanLink(ctx, r, groupNames);
      link.dataset.val = r;
      acts.append(link);
    });
    return acts;
  }

  function foreman(f, ctx, limited) {
    const h = ctx.h, li = h('li', 'foreman row'), names = (Array.isArray(f.projects) ? f.projects : []).map(String);
    li.dataset.projects = names.join(' '); li.dataset.held = String(f.held === true); li.dataset.key = `foreman:${names.join(' ')}`;
    const head = h('div', 'row-main');
    head.append(h('span', 'title', f.group ? `Foreman of the group ${names.join(', ')}` : `Foreman of ${names[0]}`));
    // Its project (one of its group) the all-projects limit paused: the limit's chip, as on the project's section.
    if (names.some((r) => limited.has(r))) head.append(ctx.chip(stateLabel(LIMIT), machineTone(LIMIT)));
    const meta = h('p', 'row-meta');
    if (f.held) {
      head.append(ctx.chip('A session holds the role', 'ok'));
      if (f.since) { const s = h('span', null, 'claimed '); s.append(ctx.since(f.since, ' ago')); meta.append(s); } else meta.append(h('span', null, 'claimed: time not read'));
    } else {
      head.append(ctx.chip('No Foreman', 'quiet'));
      meta.append(h('span', null, `No Claude session is its Foreman now: open one in ${names.join(', ')} to take the role.`));
    }
    // Its last wake and its newest note on a blocked card (kept after Needs you no longer shows it): "never woken yet"
    // only with neither.
    if (f.lastWakeAt) { const w = h('span', null, 'last woken '); w.append(ctx.since(f.lastWakeAt, ' ago')); meta.append(w); }
    if (f.lastNoteAt) { const w = h('span', null, 'last note '); w.append(ctx.since(f.lastNoteAt, ' ago')); meta.append(w); }
    if (!f.lastWakeAt && !f.lastNoteAt) meta.append(h('span', null, 'never woken yet'));
    const waiting = ctx.text.pendingWakes(f.delivery?.pendingSummary ?? f.waiting ?? []);
    const status = ctx.text.deliveryStatus(f.delivery, waiting);
    if (status) meta.append(ctx.chip(status.label, status.warn ? 'warn' : 'ok'));
    meta.append(h('span', null, waiting.length ? `${waiting.length} waiting on it` : 'nothing waiting on it'));
    li.append(head, meta);
    if (waiting.length) li.append(ctx.text.wakeList(waiting));
    const acts = foremanActs(names, f.group, ctx);
    if (acts) li.append(acts);
    return li;
  }

  function addProjectBtn(ctx) {
    const api = updApiOf();
    if (!api || !api.isAdmin()) return null;
    const b = ctx.h('button', 'btn btn-quiet', 'Add project');
    b.type = 'button'; b.dataset.act = 'add-project';
    b.addEventListener('click', () => {
      if (typeof window.DASH_APP.openAddProject === 'function') window.DASH_APP.openAddProject();
      else ctx.setTab('rules', true, { view: 'add-project' });
    });
    return b;
  }

  function render(el, d, ctx) {
    const h = ctx.h, doc = el.ownerDocument, at = doc.activeElement;
    const held = at && el.contains(at) && at.dataset.act ? [at.closest('[data-project]') && at.closest('[data-project]').dataset.project, at.dataset.act] : null;
    const projects = h('ul', 'projects');
    (d.projects || []).forEach((p) => projects.append(project(p, ctx)));
    // The Foremen heading is marked (data-shown) only while it has Foremen under it: its help line goes under it then.
    const header = h('div', 'ct-between'), actions = h('div', 'ct-row-wrap'), addBtn = addProjectBtn(ctx);
    if (addBtn) actions.append(addBtn);
    const limits = h('button', 'btn btn-quiet', 'All-projects limits →');
    limits.type = 'button';
    limits.dataset.act = 'open-limits';
    limits.addEventListener('click', () => ctx.setTab('rules', true, { view: 'projects' }));
    actions.append(limits);
    header.append(h('h3', 'group-title', `Projects on this machine (${projects.childElementCount})`), actions);
    const fhead = h('h3', 'group-title', 'Foremen');
    const projectBox = h('section', 'machine-section'), foremanBox = h('section', 'machine-section');
    projectBox.append(header, projects);
    foremanBox.append(fhead);
    const only = ctx.param('project'), repos = Array.isArray(d.repos) ? d.repos : [];
    foremanBox.append(foremen(d, ctx, fhead, repos.includes(only) ? only : null));
    // Keep each project's section and each Foreman's row across snapshots.
    ctx.patch(el, [projectBox, foremanBox]);
    if (held) { const again = el.querySelector(`.project${ofProject(held[0])} [data-act="${held[1]}"]`); ctx.focusQuiet(again); }
  }

  function foremen(d, ctx, fhead, only) {
    const h = ctx.h;
    if (!Array.isArray(d.foremen)) return ctx.unread('The Board could not read the Foremen, so it shows none. It reads them again in about a minute.', d.foremenError);
    const mine = only ? d.foremen.filter((f) => Array.isArray(f.projects) && f.projects.includes(only)) : d.foremen;
    const ul = h('ul', 'rows foremen'), limited = limitedRepos(d);
    mine.forEach((f) => ul.append(foreman(f, ctx, limited)));
    if (mine.length) fhead.dataset.shown = '';
    return mine.length ? ul : h('p', 'foot', `Nobody set up a project on ${ctx.machine}, so there is no Foreman to show.`);
  }

  window.DASH_APP.panel({
    id: PART,
    title: 'Projects and Foremen',
    size: 'full',
    tab: 'rules',
    order: 2,  // after the Rules panel
    closed: true,
    help: [['h3.group-title[data-shown]', 'beforeend', 'Per-project and grouped Foreman sessions.']],
    rows: 'all',
    rowSelector: '.projects > li, .foremen > li',
    projects: true,
    count: (d) => (Array.isArray(d.projects) ? d.projects.length : null),
    isEmpty: (d) => !Array.isArray(d.projects) || d.projects.length === 0,
    empty(el, ctx) {
      el.append(ctx.state('empty', `No project on ${ctx.machine}`, `Nobody set up Conveyor for a project there yet: add one on ${ctx.machine}, and it shows here.`));
      const addBtn = addProjectBtn(ctx);
      if (addBtn) el.append(addBtn);
    },
    error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read the projects', message)); },
    render,
  });

  // ---- All projects: the all-projects daily dollar limit, first on the Rules tab ----
  // Drawn from the same part: dayUsd (whole dollars, 0 for off), todayUsd, todayEstimate, used and each project's
  // todayUsd and rules.dayusd. Its rows: the limit (Off or On, a $ field and Save, which posts machine {action:
  // daylimit, usd: <1 to 100000 | off>}: `conveyor.sh machine daylimit`, in the host file), a bar of today's spend with
  // the mark where no project starts a new card (PAUSE_AT of the limit: machinedaywhy(), conveyor/lib/records.sh);
  // each project's own limit; and where the limit is kept. AP.draft: the choice not saved yet, kept over each draw;
  // AP.sent: the limit saved, shown until a part reads another limit than the one it was saved over (was); AP.read:
  // the limit the last part read (0 for off); AP.out: a Save sent and not answered yet, which keeps Save and Enter off.
  const AP = { draft: null, sent: null, note: '', read: 0, out: false };
  // Latest {d, ctx} passed to allProjects() per element, so handlers kept across in-place spend patches never redraw older data.
  const AP_LAST = new WeakMap();
  const projectsOf = (d) => (Array.isArray(d.projects) ? d.projects.filter((p) => p && typeof p === 'object') : []);
  const usdOf = (dr) => (dr.on ? window.DASH_APP.usd.whole(dr.value) : 'off');  // the Rules part's check (parts/rules-moves.js)
  function apRow(ctx, label, what, ...ctl) {
    const h = ctx.h, r = h('div', 'rules-row'), c = h('div', 'rules-ctl allp-ctl');
    const key = window.DASH_APP.ruleKey(ctx, label.textContent, label, what);
    const ask = key.querySelector('summary');
    if (ask) {
      ask.dataset.act = 'allp-help';
      ask.dataset.val = label.textContent;
    }
    c.append(...ctl.filter(Boolean));
    r.append(key, c);
    return r;
  }
  // Today's spend of every project against the limit in force (set, null for off).
  const spendSetOf = (d) => (AP.sent ? AP.sent.usd || null : num(d.dayUsd) && d.dayUsd > 0 ? d.dayUsd : null);
  function spendTextOf(d, ctx) {
    const spent = num(d.todayUsd) ? d.todayUsd : null, est = num(d.todayEstimate) && d.todayEstimate > 0;
    return spent === null ? 'not priced' : ctx.money(spent, est);
  }
  const projectSpendTextOf = (p, ctx) => (num(p.todayUsd) ? ctx.money(p.todayUsd, num(p.todayEstimate) && p.todayEstimate > 0) : 'not priced');
  function apSpend(d, set, ctx) {
    const h = ctx.h, spent = num(d.todayUsd) ? d.todayUsd : null;
    const said = spendTextOf(d, ctx);
    if (set === null) {
      const off = h('span', 'board-from num', `Off: no project waits for an all-projects limit. Today ${said}, every project.`);
      off.dataset.spend = 'off';
      return [shares(d, ctx), spendLegend(d, ctx), off];
    }
    const at = set * PAUSE_AT, pct = spent === null ? null : (spent / set) * 100;
    const meter = h('span', 'board-meter allp-meter'), track = h('span', 'meter'), fill = h('span', 'meter-fill'), mark = h('span', 'board-guard');
    fill.style.transform = `scaleX(${pct === null ? 0 : Math.min(100, pct) / 100})`;
    mark.style.left = `${PAUSE_AT * 100}%`;
    track.append(fill);
    fill.append(shares(d, ctx));
    meter.append(track, mark);
    // The warning colour once the engine paused the picks (the machine's state): the pause counts today's exact-priced
    // spend across all of Conveyor's costs (dayspent(), conveyor/lib/records.sh), while today's figure here holds
    // estimated spend too.
    // After a Save, only while that exact figure reaches the pause of the limit saved (meterOver).
    if (meterOver(d.state, AP.sent, d.todayExact, set)) meter.classList.add('over');
    meter.setAttribute('role', 'img');
    meter.setAttribute('aria-label', `Today ${said} of ${ctx.money(set)}, the pause at ${ctx.money(at)}`);
    // Its figures as measures (ctx.text), the meter above their one bar: it marks where the pause comes.
    const row = h('span', 'fact-row allp-figures'), measure = ctx.text.measure;
    const today = measure('Today', `${said} of ${ctx.money(set)}`);
    today.dataset.spend = 'today';
    const parts = [today];
    if (pct !== null) {
      const ofLimit = measure('Of the limit', `${Math.round(pct)}%`);
      ofLimit.dataset.spend = 'pct';
      parts.push(ofLimit);
    }
    parts.push(measure('The pause comes at', ctx.money(at)));
    row.append(...parts);
    return [meter, spendLegend(d, ctx), row];
  }
  function spendLegend(d, ctx) {
    const ul = ctx.h('ul', 'legend allp-legend');
    for (const p of projectsOf(d)) {
      const li = ctx.h('li');
      li.append(ctx.h('i', 'swatch'), `${p.repo} ${projectSpendTextOf(p, ctx)}`);
      if (p.todayLeftOut > 0) li.append(ctx.chip(`${p.todayLeftOut} unpriced`, 'warn'));
      ul.append(li);
    }
    return ul;
  }
  function shares(d, ctx) {
    const bar = ctx.h('span', 'allp-shares');
    for (const p of projectsOf(d)) {
      const part = ctx.h('span');
      part.title = `${p.repo} · ${projectSpendTextOf(p, ctx)}`;
      if (num(p.todayUsd) && num(d.todayUsd) && d.todayUsd > 0) part.style.width = `${100 * p.todayUsd / d.todayUsd}%`;
      bar.append(part);
    }
    return bar;
  }
  // Save sends the choice shown (cur: {on, value}); apLimit keeps Save and Enter off while it is the limit in force.
  function apSave(ctx, again, cur, saveBtn) {
    if (AP.out) return;
    const usd = usdOf(cur);
    if (usd === null) { window.ACT_FEEDBACK?.clear?.('machine-all:allp-save'); AP.note = `Not saved: the limit is ${window.DASH_APP.usd.range}.`; again(); return; }
    const was = AP.read, mine = AP.draft;  // the choice sent: one typed or picked while it is out stays shown after
    const same = () => AP.draft === null || (mine !== null && AP.draft.on === mine.on && AP.draft.value === mine.value);
    if (mine) AP.draft = { ...mine };
    AP.out = true; AP.note = '';
    const fb = window.ACT_FEEDBACK?.start?.({
      key: 'machine-all:allp-save', focus: 'machine-all:allp-save', btn: saveBtn,
      repo: '', page: 'All projects', dest: 'rules', sub: '',
      running: 'Saving', done: 'Saved', onRetry: () => apSave(ctx, again, AP.draft || cur, null), onDraw: again,
    });
    ctx.post('machine', { action: 'daylimit', usd }).then((r) => window.DASH_APP.textOrStatus(r).then((t) => (r.ok
      ? [`Saved: ${usd === 'off' ? 'the all-projects daily limit is off' : `the all-projects daily limit is ${ctx.money(usd)}`}. The head shows it in about a minute.`, true, false]
      : [`Not changed: ${String(t).trim() || `${ctx.answerer} answered ${r.status}`}`, false, false])),
    (e) => [e?.localError || `Not changed: ${ctx.answerer} did not answer. Check it is on, then try again.`, false, true]).then(([text, ok, lost]) => {
      AP.out = false;
      if (ok) {
        AP.note = text;
        AP.sent = { usd: usd === 'off' ? 0 : usd, was };
        if (same()) AP.draft = null;
        fb?.ok();
      } else if (lost) {
        AP.note = fb ? '' : text;
        fb?.lost({ msg: text });
      } else {
        AP.note = fb ? '' : text;
        fb?.fail({ reason: text });
      }
      again();
    });
  }
  function apLimit(d, ctx, again) {
    const h = ctx.h;
    const set = spendSetOf(d);
    const on = AP.draft ? AP.draft.on : set !== null, value = AP.draft ? AP.draft.value : set !== null ? String(set) : '';
    const draft = () => { AP.draft = AP.draft || { on, value }; return AP.draft; };
    // A change not saved: the choice differs from the limit in force (set, null for off), and no Save is out. With none, Save is off.
    const changed = () => !AP.out && !!AP.draft && (AP.draft.on !== (set !== null) || (AP.draft.on && String(AP.draft.value).trim() !== String(set)));
    const seg = h('div', 'rules-seg');
    seg.setAttribute('role', 'group'); seg.setAttribute('aria-label', 'All-projects daily dollar limit');
    [['Off', false], ['On', true]].forEach(([word, to]) => {
      const b = h('button', 'btn rules-tog', word);
      b.type = 'button'; b.dataset.act = `allp-${word.toLowerCase()}`; b.setAttribute('aria-pressed', String(on === to));
      b.addEventListener('click', () => { draft().on = to; again(); });
      seg.append(b);
    });
    const field = h('input', 'field rules-field allp-usd'), save = h('button', 'btn btn-primary', 'Save'), money = h('span', 'allp-money');
    field.id = 'allp-usd'; field.type = 'text'; field.inputMode = 'decimal'; field.value = value; field.disabled = !on; field.dataset.act = 'allp-usd';
    const amounts = [50, 80, 120, 200, 500].map((amount) => {
      const b = h('button', 'btn btn-sm', `$${amount}`);
      b.type = 'button';
      b.dataset.act = 'allp-amount';
      b.dataset.val = String(amount);
      b.disabled = !on;
      b.addEventListener('click', () => {
        field.value = b.dataset.val;
        field.dispatchEvent(new window.Event('input', { bubbles: true }));
      });
      return b;
    });
    const sync = () => {
      for (const b of amounts) {
        const selected = on && field.value === b.dataset.val;
        b.setAttribute('aria-pressed', String(selected));
        b.classList.toggle('btn-primary', selected);
        b.classList.toggle('btn-quiet', !selected);
      }
      save.disabled = !changed();
    };
    field.addEventListener('input', () => { draft().value = field.value; sync(); });
    // Enter and Save send the same way: only a change, with no Save out, and Save goes off until the answer.
    const send = () => { if (!changed()) return; save.disabled = true; apSave(ctx, again, AP.draft, save); };
    field.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); send(); } });
    money.append(h('span', 'board-from', '$'), window.DASH_APP.usd.stepper(h, field, 'All-projects daily limit', 10));
    save.type = 'button'; save.dataset.act = 'allp-save'; save.dataset.focus = 'machine-all:allp-save';
    sync();
    save.onclick = send;
    const line = h('div', 'allp-line'), label = h('label', 'board-label', 'All-projects daily dollar limit'), note = h('span', 'board-note', AP.note);
    line.append(seg, money, ...amounts, save);
    label.htmlFor = field.id; note.setAttribute('role', 'status');
    return apRow(ctx, label, 'Today\'s spend of every project on this machine across all of Conveyor\'s costs (cards, Foreman, lanes, plans, self-heals, research reviews, compare readings and test actions). At 90% no project starts a new card; cards running finish. Picking starts again at midnight or when you raise the limit.',
      ...apSpend(d, set, ctx), line, note);
  }
  const ownLimit = (p, ctx) => !num(p.rules?.dayusd) ? 'not read' : p.rules.dayusd > 0 ? ctx.money(p.rules.dayusd) : 'Off';
  function apOwn(d, ctx) {
    const h = ctx.h, table = h('table', 'metrics-table allp-own'), thead = h('thead'), head = h('tr'), body = h('tbody');
    ['Project', 'Spent today', 'Its own limit', 'Headroom', ''].forEach((t) => head.append(h('th', null, t)));
    thead.append(head);
    projectsOf(d).forEach((p) => {
      const tr = h('tr'), name = h('td'), act = h('td', 'num'), edit = h('button', 'btn btn-quiet', 'Edit project limit →');
      name.append(ctx.tag(p.repo));
      // The project's Rules view at its own limit's group (?rule=dayusd, rules-rows.js), as a new place in Back: goTo's
      // ask is for the address it opens alone, so Back gives All projects again. The project is picked after, as its
      // draw of every panel reads the ask on this same tab (goTo's setTab draws nothing for the tab in view).
      edit.type = 'button'; edit.dataset.act = 'allp-edit'; edit.dataset.project = p.repo; edit.setAttribute('aria-label', `Edit the own limit of ${p.repo}`);
      edit.addEventListener('click', () => { ctx.goTo('rules', { view: 'rules', rule: 'dayusd' }); ctx.pickRepo(p.repo); });
      act.append(edit);
      const spentTd = h('td', 'num', projectSpendTextOf(p, ctx));
      spentTd.dataset.spendRepo = p.repo;
      const pSplit = window.DASH_APP.costSplitText?.(p.todayParts, ctx);
      if (pSplit) spentTd.title = pSplit;
      tr.append(name, spentTd, h('td', 'num', ownLimit(p, ctx)), spendCell(p, ctx), act);
      body.append(tr);
    });
    table.append(thead, body);
    return apRow(ctx, h('span', 'board-label', 'Each project\'s own limit'), 'Set on each project\'s Rules panel. Whichever limit is reached first pauses.',
      body.firstChild ? table : h('span', 'board-from', `No project on ${ctx.machine} yet.`));
  }
  function spendCell(p, ctx, matrix = false) {
    const td = ctx.h('td', matrix ? 'num' : 'allp-room'), limit = p.rules?.dayusd;
    if (matrix) {
      td.append(projectSpendTextOf(p, ctx), ' / ', ownLimit(p, ctx));
      if (p.todayLeftOut > 0) td.append(' ', ctx.chip(`${p.todayLeftOut} unpriced`, 'warn'));
    }
    if (num(limit) && limit > 0 && num(p.todayUsd)) {
      const bar = ctx.h('progress');
      bar.max = limit;
      bar.value = p.todayUsd;
      bar.setAttribute('aria-label', `${p.repo} spent`);
      if (!matrix) td.append(ctx.money(Math.max(0, limit - p.todayUsd), p.todayEstimate > 0));
      if (p.todayUsd >= 0.8 * limit) bar.style.accentColor = 'var(--warn)';
      td.append(bar);
    } else if (!matrix) td.textContent = '—';
    return td;
  }
  function fleet(d, ctx) {
    const h = ctx.h, matrix = h('section', 'rules-box'), table = h('table', 'metrics-table allp-matrix');
    const projects = projectsOf(d), head = table.createTHead().insertRow(), body = table.createTBody();
    for (const label of ['Project & priorities', 'Slots', 'Today / limit', 'Seats', 'Status', 'Actions']) head.append(h('th', null, label));
    for (const p of projects) {
      const tr = body.insertRow();
      tr.dataset.key = `matrix:${p.repo}`;
      tr.insertCell().append(ctx.tag(p.repo), rulesSaid(p.rules, ctx, true));
      tr.insertCell().append(projectSlots(p, ctx), landedToday(p, ctx));
      tr.append(spendCell(p, ctx, true));
      tr.insertCell().append(seats(p.models, ctx, true));
      const state = tr.insertCell();
      state.append(ctx.chip(p.state ? stateLabel(p.state) : 'State not read', machineTone(p.state)));
      projectNotes(state, p, ctx);
      const acts = projectActs(p, ctx);
      for (const a of acts.children) a.dataset.project = p.repo;
      tr.insertCell().append(acts);
    }
    const title = h('div', 'ct-between'), add = addProjectBtn(ctx);
    title.append(h('h3', 'group-title', `Projects matrix (${projects.length})`));
    if (add) title.append(add);
    matrix.append(title, table);
    const box = h('section', 'rules-box'), heading = h('h3', 'group-title', 'Foremen & pending wakes');
    box.append(heading, foremen(d, ctx, heading));
    return [matrix, box];
  }
  // ---- Machine-wide Conveyor updates and version pin (Rules -> All projects) ----
  const UP = { winDraft: null, note: '', busy: false, sentPol: {} };
  const updApiOf = () => window.DASH_APP.update || null;
  const updRulesOf = () => window.UPDATE_RULES || null;

  function updPost(ctx, again, path, body, okMsg, onOk, fbSpec, onStart) {
    const api = updApiOf();
    if (!api || !api.isAdmin() || UP.busy) return;
    UP.busy = true;
    UP.note = '';
    const fb = fbSpec && fbSpec.btn && window.ACT_FEEDBACK?.start?.({
      key: fbSpec.key, focus: fbSpec.key, btn: fbSpec.btn, inline: Boolean(fbSpec.inline),
      repo: '', page: 'All projects', dest: 'rules', sub: '',
      running: fbSpec.running || 'Saving', done: fbSpec.done || 'Saved', onDraw: again,
    });
    const revert = typeof onStart === 'function' ? onStart() : null;
    again();
    api.postUpdate(path, body, okMsg, {
      quietToast: Boolean(fb),
      onResult: (res) => {
        UP.busy = false;
        if (res.ok) {
          UP.note = okMsg;
          if (onOk) onOk();
          fb?.ok();
        } else if (res.lost) {
          if (typeof revert === 'function') revert();
          UP.note = fb ? '' : 'Not saved. The Board server did not answer.';
          fb?.lost({ msg: res.error });
        } else {
          if (typeof revert === 'function') revert();
          UP.note = fb ? '' : res.error;
          fb?.fail({ reason: res.error });
        }
        again();
      },
    });
  }

  function updPolicyOf(R, cu) {
    const base = R.policyDetailsOf(cu);
    const out = { ...base };
    for (const [key, sent] of Object.entries(UP.sentPol)) out[key] = sent.value;
    const parts = out.windowUtc.split('-');
    if (parts.length === 2) { out.winStart = parts[0]; out.winEnd = parts[1]; }
    return out;
  }

  function updSeg(h, label, options, current, disabled, act, onPick) {
    const seg = h('div', 'rules-seg');
    seg.setAttribute('role', 'group');
    seg.setAttribute('aria-label', label);
    seg.dataset.focus = `machine-all:${act}`;
    options.forEach(([val, word]) => {
      const b = h('button', 'btn rules-tog', word);
      b.type = 'button';
      b.dataset.act = act;
      b.dataset.val = String(val);
      b.disabled = disabled;
      b.setAttribute('aria-pressed', String(current === val));
      b.addEventListener('click', () => onPick(val, seg));
      seg.append(b);
    });
    return seg;
  }

  function updWindowLine(h, ctx, pol, admin, again, sendPol) {
    const line = h('div', 'upd-rules-line upd-window');
    const z = window.DASH_APP.schedule(), form = window.DASH_APP.form();
    const draft = UP.winDraft || { start: z.local(pol.winStart), end: z.local(pol.winEnd), form };
    if (draft.form !== form) {
      if (draft.utcStart) draft.start = z.local(draft.utcStart);
      if (draft.utcEnd) draft.end = z.local(draft.utcEnd);
      draft.form = form;
    }
    const keepDraft = () => { UP.winDraft = UP.winDraft || { ...draft }; return UP.winDraft; };
    const sIn = h('input', 'field upd-win-in');
    sIn.id = 'upd-win-start';
    sIn.type = 'text';
    sIn.value = draft.start;
    sIn.disabled = !admin || UP.busy;
    sIn.dataset.act = 'upd-win-start';
    sIn.setAttribute('aria-label', `Window start ${z.abbr}`);
    const eIn = h('input', 'field upd-win-in');
    eIn.id = 'upd-win-end';
    eIn.type = 'text';
    eIn.value = draft.end;
    eIn.disabled = !admin || UP.busy;
    eIn.dataset.act = 'upd-win-end';
    eIn.setAttribute('aria-label', `Window end ${z.abbr}`);
    const save = h('button', 'btn btn-quiet btn-sm', 'Save window');
    save.type = 'button';
    save.dataset.act = 'upd-win-save';
    save.dataset.focus = 'machine-all:upd-win-save';
    const dirty = () => {
      const d = UP.winDraft;
      return Boolean(d && (d.utcStart !== pol.winStart || d.utcEnd !== pol.winEnd));
    };
    save.disabled = !admin || UP.busy || !dirty();
    const onType = () => {
      const d = keepDraft();
      d.start = sIn.value;
      d.end = eIn.value;
      d.utcStart = z.host(d.start);
      d.utcEnd = z.host(d.end);
      save.disabled = !admin || UP.busy || !dirty();
    };
    sIn.addEventListener('input', onType);
    eIn.addEventListener('input', onType);
    const submitWin = () => {
      const chk = updRulesOf().validateWindow(z.host(sIn.value), z.host(eIn.value), { utc: (v) => v });
      if (!chk.ok) { UP.note = `Not saved: ${chk.error}`; again(); return; }
      sendPol({ windowUtc: chk.windowUtc }, 'Saved quiet window.', () => { UP.winDraft = null; },
        { key: 'machine-all:upd-win-save', btn: save, inline: false, running: 'Saving', done: 'Saved' });
    };
    save.addEventListener('click', submitWin);
    [sIn, eIn].forEach((inp) => inp.addEventListener('keydown', (e) => { if (e.key === 'Enter' && !save.disabled) { e.preventDefault(); submitWin(); } }));
    const label = h('span', 'ct-muted upd-sub', 'Window (');
    label.append(window.DASH_APP.zoneLink(), ')');
    const info = h('span', 'ct-muted upd-sub upd-zone', 'Shown in your timezone: ');
    info.append(h('strong', null, z.id), ' ', h('span', 'ct-mono', `(${z.abbr} · ${window.DASH_APP.timezone().offset})`));
    if (z.abbr !== 'UTC') info.append(' · ', h('span', 'ct-mono', `${pol.windowUtc} UTC`), ' on host');
    info.append(' · ', window.DASH_APP.zoneLink('Change in Account & Security'));
    line.append(label, sIn, h('span', 'ct-muted', 'to'), eIn, save, info);
    return line;
  }

  function updPolicyRow(cu, R, ctx, admin, again) {
    const h = ctx.h, api = updApiOf(), pol = updPolicyOf(R, cu), off = !admin || UP.busy;
    const sendPol = (patch, msg, onOk, fbSpec) => {
      const entries = {};
      updPost(ctx, again, 'api/update/policy', patch, msg, () => {
        for (const [key, entry] of Object.entries(entries)) {
          if (UP.sentPol[key] === entry) entry.pending = false;
        }
        if (onOk) onOk();
      }, fbSpec, () => {
        const before = R.policyDetailsOf(cu), prev = {};
        for (const [key, value] of Object.entries(patch)) {
          if (Object.prototype.hasOwnProperty.call(UP.sentPol, key)) prev[key] = UP.sentPol[key];
          entries[key] = { value, was: before[key], msg, pending: true };
          UP.sentPol[key] = entries[key];
        }
        return () => {
          for (const key of Object.keys(patch)) {
            if (Object.prototype.hasOwnProperty.call(prev, key)) UP.sentPol[key] = prev[key];
            else delete UP.sentPol[key];
          }
        };
      });
    };
    const status = R.rulesStatusChipOf(cu);
    const chipNode = api && typeof api.chipEl === 'function' ? api.chipEl(status.label, status.tone, false) : ctx.chip(status.label, status.tone === 'purple' ? 'quiet' : status.tone);
    const modeLine = h('div', 'upd-rules-line');
    modeLine.append(updSeg(h, 'Conveyor update mode', [['auto', 'Auto-update'], ['notify', 'Notify only'], ['off', 'Off']], pol.mode, off, 'upd-mode',
      (v, seg) => sendPol({ mode: v }, `Saved update mode: ${v}.`, null, { key: 'machine-all:upd-mode', btn: seg, inline: true, running: 'Saving', done: 'Saved' })), chipNode);
    if (admin) {
      const chk = h('button', 'btn btn-quiet btn-sm', 'Check now');
      chk.type = 'button'; chk.dataset.act = 'upd-check'; chk.dataset.focus = 'machine-all:upd-check'; chk.disabled = UP.busy;
      chk.addEventListener('click', () => updPost(ctx, again, 'api/update/check', { force: true }, 'Checked for Conveyor updates.', null,
        { key: 'machine-all:upd-check', btn: chk, inline: false, running: 'Checking', done: 'Checked' }));
      const openV = h('button', 'btn btn-primary btn-sm', 'Versions, Pin & Rollback…');
      openV.type = 'button'; openV.dataset.act = 'upd-open-versions';
      openV.addEventListener('click', () => api && api.openModal && api.openModal('versions', openV));
      modeLine.append(chk, openV);
    }
    const items = [modeLine];
    if (status.error) items.push(ctx.text.fill(h('span', 'board-note'), status.error, null, new Set(), 'declined'));
    if (!admin) items.push(h('span', 'upd-admin-lock', 'Read-only: signed in as a member. An admin manages Conveyor updates.'));
    if (pol.mode !== 'off') {
      const chLine = h('div', 'upd-rules-line');
      chLine.append(h('span', 'upd-rules-label', 'Machine channel'), updSeg(h, 'Machine-wide release channel', [['releases', 'Stable releases'], ['main', 'Main']], pol.channel, off, 'upd-channel',
        (v, seg) => sendPol({ channel: v }, `Saved release channel: ${R.channelLabel(v)}.`, null, { key: 'machine-all:upd-channel', btn: seg, inline: true, running: 'Saving', done: 'Saved' })));
      items.push(chLine);
      if (pol.mode === 'auto') {
        const wLine = h('div', 'upd-rules-line');
        wLine.append(h('span', 'upd-rules-label', 'When to restart'), updSeg(h, 'Auto-update restart timing', [['idle', 'When idle'], ['window', 'Quiet window']], pol.when, off, 'upd-when',
          (v, seg) => sendPol({ when: v }, `Saved restart timing: ${v === 'window' ? 'Quiet window' : 'When idle'}.`, null, { key: 'machine-all:upd-when', btn: seg, inline: true, running: 'Saving', done: 'Saved' })));
        items.push(wLine);
        if (pol.when === 'window') items.push(updWindowLine(h, ctx, pol, admin, again, sendPol));
      }
      const ivLine = h('div', 'upd-rules-line');
      ivLine.append(h('span', 'upd-rules-label', 'Check interval'), updSeg(h, 'Check interval', R.UPDATE_INTERVALS, pol.checkMinutes, off, 'upd-every',
        (v, seg) => sendPol({ checkMinutes: v }, `Saved check interval: ${v} min.`, null, { key: 'machine-all:upd-every', btn: seg, inline: true, running: 'Saving', done: 'Saved' })));
      items.push(ivLine);
    }
    const note = ctx.text.fill(
      h('span', 'board-note'),
      UP.note || 'Saved in the host file. Applies to `conveyor-machine`, Board, `conveyor-term`, `~/.local/bin/conveyor`, and non-pinned projects.',
      null,
      new Set(),
      'declined',
    );
    note.setAttribute('role', 'status');
    items.push(note);
    return apRow(ctx, h('span', 'board-label', 'Conveyor updates'), 'Machine-wide update policy for services, CLI launcher, and non-pinned projects. Admin only.', ...items);
  }

  function updPinRow(cu, R, ctx, admin, again) {
    const h = ctx.h, api = updApiOf(), pin = R.pinOf(cu), run = R.runningOf(cu);
    const line = h('div', 'upd-rules-line');
    if (pin) {
      const chipNode = api && typeof api.chipEl === 'function' ? api.chipEl(`Pinned at ${pin.version}`, 'purple', false) : ctx.chip(`Pinned at ${pin.version}`, 'quiet');
      line.append(chipNode, h('span', 'ct-muted upd-sub', `Auto-update paused while pinned${pin.reason ? ` · ${pin.reason}` : ''}`));
      if (admin) {
        const unpin = h('button', 'btn btn-primary btn-sm', 'Unpin & resume');
        unpin.type = 'button'; unpin.dataset.act = 'upd-unpin'; unpin.dataset.focus = 'machine-all:upd-unpin'; unpin.disabled = UP.busy;
        unpin.addEventListener('click', () => updPost(ctx, again, 'api/update/unpin', {}, 'Removed machine-wide pin. Auto-update resumed.', null,
          { key: 'machine-all:upd-unpin', btn: unpin, inline: false, running: 'Unpinning', done: 'Unpinned' }));
        const chg = h('button', 'btn btn-quiet btn-sm', 'Rollback / Pin specific…');
        chg.type = 'button'; chg.dataset.act = 'upd-pin-open';
        chg.addEventListener('click', () => api && api.openModal && api.openModal('versions', chg));
        line.append(unpin, chg);
      }
    } else {
      line.append(h('span', 'ct-muted upd-sub', 'Not pinned (follows machine channel).'));
      if (admin) {
        const hasSha = R.validatePinSha(run.commit).ok;
        const pinCur = h('button', 'btn btn-quiet btn-sm', run.version ? `Pin at current (${run.version})` : 'Pin at current');
        pinCur.type = 'button'; pinCur.dataset.act = 'upd-pin-current'; pinCur.dataset.focus = 'machine-all:upd-pin-current'; pinCur.disabled = UP.busy || !hasSha;
        pinCur.addEventListener('click', () => updPost(ctx, again, 'api/update/pin',
          { target: R.validatePinSha(run.commit).sha, ...(run.version ? { version: run.version } : {}), mode: 'idle', reason: '' },
          `Pinned machine-wide at ${run.version || R.shortSha(run.commit)}.`, null,
          { key: 'machine-all:upd-pin-current', btn: pinCur, inline: false, running: 'Pinning', done: 'Pinned' }));
        const rb = h('button', 'btn btn-quiet btn-sm', 'Rollback / Pin specific…');
        rb.type = 'button'; rb.dataset.act = 'upd-pin-open';
        rb.addEventListener('click', () => api && api.openModal && api.openModal('versions', rb));
        line.append(pinCur, rb);
      }
    }
    const lock = !admin ? h('span', 'upd-admin-lock', 'Admin required to pin or unpin.') : null;
    return apRow(ctx, h('span', 'board-label', 'Machine version pin'), 'Lock this machine to one release or commit SHA. Pauses auto-update until unpinned.', line, lock);
  }

  function heldFocusOf(el) {
    const at = el.ownerDocument.activeElement;
    return at && el.contains(at) && at.dataset.act ? [at.dataset.act, at.dataset.project, at.dataset.val] : null;
  }

  function restoreFocus(el, ctx, held) {
    if (!held) return;
    const one = held[1] === undefined ? '' : ofProject(held[1]);
    const val = held[2] === undefined ? '' : `[data-val="${String(held[2]).replace(/["\\]/g, '\\$&')}"]`;
    ctx.focusQuiet(el.querySelector(`[data-act="${held[0]}"]${one}${val}`));
  }

  function allProjectsKey(d, ctx, cu, admin) {
    const rows = projectsOf(d).map((p) => [p.repo, p.rules && p.rules.dayusd]);
    const on = AP.draft ? AP.draft.on : spendSetOf(d) !== null;
    return JSON.stringify([d.dayUsd, d.state, num(d.todayUsd), rows, window.DASH_APP.form(),
      ctx.machine, on, AP.sent, AP.note, admin, UP.note, UP.busy, UP.sentPol, Boolean(UP.winDraft), cu]);
  }

  function patchAllProjectsSpend(el, d, ctx) {
    const set = spendSetOf(d), spent = num(d.todayUsd) ? d.todayUsd : null, said = spendTextOf(d, ctx);
    if (set === null) {
      const off = el.querySelector('[data-spend="off"]');
      if (off) ctx.setText(off, `Off: no project waits for an all-projects limit. Today ${said}, every project.`);
    } else {
      const at = set * PAUSE_AT, pct = spent === null ? null : (spent / set) * 100;
      const meter = el.querySelector('.allp-meter');
      if (meter) {
        const fill = meter.querySelector('.meter-fill'), next = `scaleX(${pct === null ? 0 : Math.min(100, pct) / 100})`;
        if (fill && fill.style.transform !== next) fill.style.transform = next;
        meter.classList.toggle('over', meterOver(d.state, AP.sent, d.todayExact, set));
        ctx.setAttr(meter, 'aria-label', `Today ${said} of ${ctx.money(set)}, the pause at ${ctx.money(at)}`);
      }
      const today = el.querySelector('[data-spend="today"] .fact-value');
      if (today) ctx.setText(today, `${said} of ${ctx.money(set)}`);
      const ofLimit = el.querySelector('[data-spend="pct"] .fact-value');
      if (ofLimit && pct !== null) ctx.setText(ofLimit, `${Math.round(pct)}%`);
    }
    el.querySelector('.allp-shares').replaceWith(shares(d, ctx));
    el.querySelector('.allp-legend').replaceWith(spendLegend(d, ctx));
    const byRepo = new Map(projectsOf(d).map((p) => [p.repo, p]));
    el.querySelectorAll('td[data-spend-repo]').forEach((td) => {
      const p = byRepo.get(td.dataset.spendRepo);
      ctx.setText(td, projectSpendTextOf(p, ctx));
      ctx.setAttr(td, 'title', window.DASH_APP.costSplitText?.(p?.todayParts, ctx) || null);
      td.parentNode.querySelector('.allp-room').replaceWith(spendCell(p, ctx));
    });
  }

  // Drawn again only when what it shows changed (each refresh draws every panel), so a limit being typed keeps its
  // field; a change made here (again) draws it at once. Live spend ticks patch text and meter in place.
  function allProjects(el, d, ctx, force) {
    // The control in focus, by its act, project (for project rows), and value (for segmented buttons).
    const h = ctx.h, held = heldFocusOf(el);
    const R = updRulesOf(), api = updApiOf(), admin = Boolean(api && api.isAdmin());
    const cu = d.conveyorUpdate && typeof d.conveyorUpdate === 'object' ? d.conveyorUpdate : null;
    // The limit saved stays shown until a part reads another limit than the one it was saved over.
    AP.read = num(d.dayUsd) ? d.dayUsd : 0;
    if (AP.sent && AP.read !== AP.sent.was) AP.sent = null;
    if (cu && R) {
      const incoming = R.policyDetailsOf(cu);
      for (const [key, sent] of Object.entries(UP.sentPol)) {
        if (sent.pending) continue;
        if (incoming[key] === sent.was && incoming[key] !== sent.value) continue;
        if (UP.note === sent.msg) UP.note = '';
        delete UP.sentPol[key];
      }
    }
    // Keep the latest snapshot for handlers wired during an earlier full draw.
    AP_LAST.set(el, { d, ctx });
    const key = allProjectsKey(d, ctx, cu, admin);
    if (!force && el.dataset.key === key && el.querySelector('.allp')) {
      patchAllProjectsSpend(el, d, ctx);
      ctx.patch(el.querySelector('.allp-fleet'), fleet(d, ctx));
      return;  // drawn, and not replaced since by an error or empty state
    }
    el.dataset.key = key;
    const again = () => {
      const last = AP_LAST.get(el);
      allProjects(el, last ? last.d : d, last ? last.ctx : ctx, true);
    };
    const box = h('div', 'allp'), pair = h('div', 'allp-pair'), guard = h('section', 'rules-box'), policy = h('section', 'rules-box');
    const path = h('p', 'board-from');
    path.append('The limit is in the host file on ', ctx.machine, '. The default path is ', h('code', null, '~/.config/conveyor/host.json'), '.');
    guard.append(apLimit(d, ctx, again), path);
    if (cu && R) policy.append(updPolicyRow(cu, R, ctx, admin, again), updPinRow(cu, R, ctx, admin, again));
    else policy.append(h('h3', 'group-title', 'Conveyor update policy'), h('p', 'unknown', 'The Board could not read the update policy.'));
    pair.append(guard, policy);
    const own = apOwn(d, ctx), bottom = h('div', 'allp-fleet');
    own.classList.add('rules-box');
    bottom.append(...fleet(d, ctx));
    box.append(pair, own, bottom);
    const open = new Set(Array.from(el.querySelectorAll('.rule-help[open]'), (fold) => fold.dataset.group));
    for (const fold of box.querySelectorAll('.rule-help')) fold.open = open.has(fold.dataset.group);
    el.replaceChildren(box);
    ctx.textParts(el);  // the build machine's answer in the note: a `name` in it as a code span
    window.ACT_FEEDBACK?.sync?.(el);
    restoreFocus(el, ctx, held);
  }

  window.DASH_APP.panel({
    id: `${PART}-all`,
    title: 'All projects',
    size: 'full',
    widths: ['full'],
    tab: 'rules',
    order: -1,  // first on the Rules tab, above Presets
    part: PART,
    projects: 'each',  // a row of each project, which the machine head's filter does not cut: the limit is every project's
    rows: 'all',
    rowSelector: '.allp .rules-row, .allp-matrix tbody tr, .foremen > li',
    isEmpty: () => false,
    empty(el, ctx) { el.append(ctx.state('empty', 'No machine settings', `Conveyor did not run on ${ctx.machine} yet.`)); },
    error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read the machine', message)); },
    render: allProjects,
  });
}());
