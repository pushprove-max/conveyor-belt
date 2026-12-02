// SPDX-License-Identifier: Apache-2.0
// Projects and Foremen: each project of the machine's one Conveyor in a section of its own, then each Foreman. Its
// part (dashboard.sh, machine): {host, state, cap, used, todayUsd, repos, projects, foremen, foremenError}; the machine's
// own figures are the machine head's (head.js), on every tab.
// A project is {repo, state, reason, loop, mode, cap, guard (the weekly-limit guard's percent | null), used, needs, belt, queue, held, order, rules, models, landedToday,
// todayUsd, todayLeftOut (the steps that cost leaves out for having no price)}. Its section is its state line (its
// own state, its cards holding a slot of its own cap, landed today and its cost today), who paused it and why, its
// rules, its two models and its judge (off, or its model), and "Open its Board" and "Open its rules", which show that project's Overview and Rules. It has no list of cards and no
// control of its own: its cards are on Overview, and its one pause is Pause and stop there (panels/board.js).
// A Foreman is {projects, group, held, since, lastWakeAt, waiting}: a project's own, or one of a group with its
// projects named; whether a session holds the role and since when, when it was last woken, and the wakes waiting on
// it. A project with no Foreman says so. The machine head's filter shows one project's section and its Foreman only.
(function () {
  const STATE = { running: 'ok', paused: 'warn', stopped: 'bad', 'paused by guard': 'warn', 'paused by daily limit': 'warn', 'control record unreadable': 'bad' };
  // A state is said in the Board's words: its record's name for an unread record is not one of them.
  const cap1 = (s) => (s === 'control record unreadable' ? 'Settings not read' : s.charAt(0).toUpperCase() + s.slice(1));
  const num = (v) => typeof v === 'number' && Number.isFinite(v);

  function rulesSaid(r) {
    if (!r || typeof r !== 'object') return 'Rules: not read';
    const on = ['P0', 'P1', 'P2', 'P3'].filter((k) => r[k] !== false);
    const never = Array.isArray(r.never) ? r.never : [];
    return `Rules: builds ${on.length ? on.join(', ') : 'no priority'}${r.followups === false ? ', no follow-ups' : ', follow-ups'}${never.length ? `; never ${never.join(', ')}` : ''}`;
  }
  const modelOf = (s) => (s && s.model ? `${s.model}${s.effort ? ` · ${s.effort}` : ''}` : 'not read');
  // The review's judge: off, or on with its model in force.
  const judgeOf = (j) => (j && j.on === false ? 'judge off' : `judge ${j && j.on === true ? modelOf(j) : 'not read'}`);

  function project(p, ctx) {
    const h = ctx.h, li = h('li', 'project');
    li.dataset.project = p.repo; li.dataset.state = String(p.state); li.dataset.key = `project:${p.repo}`;
    const head = h('div', 'project-head'), name = h('h3', 'project-name');
    name.append(ctx.tag(p.repo));
    const slots = h('span', 'project-slots', `${num(p.used) ? p.used : '—'}${num(p.cap) ? ` of ${p.cap}` : ''} cards at once`);
    head.append(name, ctx.chip(p.state ? cap1(p.state) : 'State not read', STATE[p.state] || 'warn'), slots,
      h('span', null, `${p.landedToday} landed today`), h('span', 'num', `${ctx.money(p.todayUsd, num(p.todayEstimate) && p.todayEstimate > 0)} today${num(p.todayLeftOut) && p.todayLeftOut > 0 ? ` (${p.todayLeftOut} ${p.todayLeftOut === 1 ? 'step has' : 'steps have'} no price)` : ''}`));
    li.append(head);
    // Paused or stopped: who did it and how to start it again, in one line.
    const why = ctx.pausedSaid(p.state, p.repo, p.guard, p.reason, { spent: p.todayUsd, estimate: p.todayEstimate, limit: p.rules ? p.rules.dayusd : null });
    if (why) li.append(h('p', 'project-paused', why));
    if (p.reason) li.append(h('p', 'reason', p.reason));
    // Its rules, its two models and its judge, one line each, so the projects compare side by side.
    li.append(h('p', 'project-rules', rulesSaid(p.rules)));
    li.append(h('p', 'project-models', p.models ? `Builder ${modelOf(p.models.builder)}; reviewer ${modelOf(p.models.reviewer)}; ${judgeOf(p.models.judge)}` : 'Models: not read'));
    // A record not read (no mode): what that stops, and what to try.
    if (p.mode !== 'run' && p.mode !== 'pause' && p.mode !== 'stop') li.append(h('p', 'unknown', `Conveyor could not read its settings on ${ctx.machine}, so it picks no new card. Run Conveyor's control command on ${ctx.machine}: it says what is wrong.`));
    const acts = h('div', 'project-acts');
    const open = (label, act, tab) => {
      const b = h('button', 'btn btn-quiet', label);
      b.type = 'button'; b.dataset.act = act;
      // Its rules: the Rules tab's Rules view (?view=, parts/rules-studio.js), not the view picked before (Projects hides them).
      b.addEventListener('click', () => { if (tab === 'rules') ctx.params({ view: 'rules' }); ctx.pickRepo(p.repo); ctx.setTab(tab, true); });
      return b;
    };
    acts.append(open('Open its Board', 'open-board', 'overview'), open('Open its rules', 'open-rules', 'rules'));
    li.append(acts);
    return li;
  }

  function foreman(f, ctx) {
    const h = ctx.h, li = h('li', 'foreman row'), names = (Array.isArray(f.projects) ? f.projects : []).map(String);
    li.dataset.projects = names.join(' '); li.dataset.held = String(f.held === true); li.dataset.key = `foreman:${names.join(' ')}`;
    const head = h('div', 'row-main');
    head.append(h('span', 'title', f.group ? `Foreman of the group ${names.join(', ')}` : `Foreman of ${names[0]}`));
    names.forEach((r) => head.append(ctx.tag(r)));
    const meta = h('p', 'row-meta');
    if (f.held) {
      head.append(ctx.chip('A session holds the role', 'ok'));
      if (f.since) { const s = h('span', null, 'claimed '); s.append(ctx.since(f.since, ' ago')); meta.append(s); } else meta.append(h('span', null, 'claimed: time not read'));
    } else {
      head.append(ctx.chip('No Foreman', 'quiet'));
      meta.append(h('span', null, `No Claude session is its Foreman now: open one in ${names.join(', ')} to take the role.`));
    }
    if (f.lastWakeAt) { const w = h('span', null, 'last woken '); w.append(ctx.since(f.lastWakeAt, ' ago')); meta.append(w); } else meta.append(h('span', null, 'never woken yet'));
    const waiting = Array.isArray(f.waiting) ? f.waiting : [];
    meta.append(h('span', null, waiting.length ? `${waiting.length} waiting on it` : 'nothing waiting on it'));
    li.append(head, meta);
    if (waiting.length) {
      const ul = h('ul', 'foreman-waiting');
      // A line is keyed by its text (a second one the same by its count): the row is drawn in place (ctx.patch).
      const seen = new Map();
      waiting.forEach((t) => {
        const li = h('li', null, t), n = seen.get(t) || 0;
        seen.set(t, n + 1);
        li.dataset.key = n ? `wait:${t}#${n}` : `wait:${t}`;
        ul.append(li);
      });
      li.append(ul);
    }
    return li;
  }

  function render(el, d, ctx) {
    const h = ctx.h, doc = el.ownerDocument, at = doc.activeElement;
    const held = at && el.contains(at) && at.dataset.act ? [at.closest('[data-project]') && at.closest('[data-project]').dataset.project, at.dataset.act] : null;
    const projects = h('ul', 'projects');
    (d.projects || []).forEach((p) => projects.append(project(p, ctx)));
    // The Foremen heading is marked (data-shown) only while it has Foremen under it: its help line goes under it then.
    const fhead = h('h3', 'group-title', 'Foremen'), out = [projects, fhead];
    if (!Array.isArray(d.foremen)) out.push(ctx.unread('The Board could not read the Foremen, so it shows none. It reads them again in about a minute.', d.foremenError));
    else {
      // Filtered to one project, its Foreman only (its own, or its group's).
      const only = ctx.param('project'), repos = Array.isArray(d.repos) ? d.repos : [];
      const mine = only && repos.includes(only) ? d.foremen.filter((f) => Array.isArray(f.projects) && f.projects.includes(only)) : d.foremen;
      const ul = h('ul', 'rows foremen');
      mine.forEach((f) => ul.append(foreman(f, ctx)));
      if (mine.length) fhead.dataset.shown = '';
      out.push(mine.length ? ul : h('p', 'foot',`Nobody set up a project on ${ctx.machine}, so there is no Foreman to show.`));
    }
    // Drawn in place (#1940): each project's section and each Foreman's row (by its projects) stays the node it is,
    // with its new text; a button drawn otherwise comes anew, with the focus it had.
    ctx.patch(el, out);
    if (held) { const again = el.querySelector(`.project[data-project="${String(held[0]).replace(/["\\]/g, '\\$&')}"] [data-act="${held[1]}"]`); if (again) again.focus({ preventScroll: true }); }
  }

  window.DASH_APP.panel({
    id: 'machine',
    title: 'Projects and Foremen',
    size: 'full',
    tab: 'rules',
    order: 2,  // after the Rules panel
    closed: true,
    help: [['h3.group-title[data-shown]', 'afterend', 'A Foreman is a Claude Code session that watches one project and brings you what needs you.']],  // app.js, panel()
    rows: 'all',
    rowSelector: '.projects > li, .foremen > li',
    projects: true,
    count: (d) => (Array.isArray(d.projects) ? d.projects.length : null),
    isEmpty: (d) => !Array.isArray(d.projects) || d.projects.length === 0,
    empty(el, ctx) { el.append(ctx.state('empty', `No project on ${ctx.machine}`, `Nobody set up Conveyor for a project there yet: add one on ${ctx.machine}, and it shows here.`)); },
    error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read the projects', message)); },
    render,
  });
}());
