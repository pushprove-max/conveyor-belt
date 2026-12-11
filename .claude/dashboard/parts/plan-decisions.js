// SPDX-License-Identifier: Apache-2.0
// Plan's stage 2, Decisions (parts/plan-page.js draws it): the plan's decisions in the .onboard-rail checklist (a row
// marked revisit while an accepted finding names it: revisitOf()), and the one in view beside it, with its category
// chip, Open Mockup lab when the plan has a mockup version, its 2 to 4 option cards (a click, or Alt+1 to Alt+4 by
// e.code in plan-page.js, sends it to the engine at once, as `plan pick`: pickOf()), its comparison table, a field for
// a change to the option picked, + More options (with the mean cost of a run: moreUsd()) and Next decision. The
// option chosen is the plan record's alone: the page keeps no pick of its own. A change is kept in the project's draft, and it and a pick the engine stored mark the last review stale; Send
// choices sends the choices and changes to the planner as a turn. The decisions are the plan record's decisions (GET api/plans: `plan list` gives each decision
// the plan saved, read as JSON, null when it is not, plandecisions() of lib/planrun.sh), each read whole or left out
// (decisionsOf). Every text is set by textContent or .value. It loads before plan-page.js (panels/index.js
// DASH_PARTS), which reads window.PLAN_DEC at each draw.
(() => {
  'use strict';
  const LETTERS = ['A', 'B', 'C', 'D'];
  const obj = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null);
  const text = (v) => (typeof v === 'string' && v.trim() ? v : null);
  const opt = (v) => (v === undefined || v === null || v === '' ? '' : v);
  // One decision of the record, or null unless it has all of this shape: {id, title, summary?, category?, options: 2
  // to 4 of {id, name, summary?, pros?, cons?, visual?} with ids A, B, C, D in that order (Alt+n and "Option X" pick
  // the same card), comparison?: rows of [label, one cell an option], recommended? and chosen?: an option's id}.
  function decisionOf(d) {
    if (!obj(d) || !text(d.id) || !text(d.title) || !Array.isArray(d.options) || d.options.length < 2 || d.options.length > 4) return null;
    if (typeof opt(d.category) !== 'string') return null;
    const options = d.options.map((o, i) => (obj(o) && o.id === LETTERS[i] && text(o.name)
      && ['summary', 'pros', 'cons', 'visual'].every((k) => typeof opt(o[k]) === 'string')
      ? { id: o.id, name: o.name, summary: opt(o.summary), pros: opt(o.pros), cons: opt(o.cons), visual: opt(o.visual) } : null));
    const cmp = d.comparison === undefined ? [] : d.comparison, n = options.length;
    if (options.includes(null) || typeof opt(d.summary) !== 'string') return null;
    if (!Array.isArray(cmp) || !cmp.every((r) => Array.isArray(r) && r.length === n + 1 && r.every((c) => typeof c === 'string'))) return null;
    const ids = options.map((o) => o.id), rec = opt(d.recommended), chosen = opt(d.chosen);
    if ((rec && !ids.includes(rec)) || (chosen && !ids.includes(chosen))) return null;
    return { id: d.id, title: d.title, summary: opt(d.summary), category: (text(d.category) || '').trim(), options, comparison: cmp, recommended: rec, chosen };
  }
  // The decisions of plan record p: list, those read whole (a second one of an id is left out), bad, the count left
  // out, and names, a Map of the name each one in list was saved as (p.decisionNames, in the order of p.decisions) to
  // its id; empty when p.decisionNames is no list of texts as long as p.decisions.
  function decisionsOf(p) {
    const raw = obj(p) && Array.isArray(p.decisions) ? p.decisions : [], seen = new Set(), list = [], names = new Map();
    const saved = obj(p) && Array.isArray(p.decisionNames) && p.decisionNames.length === raw.length && p.decisionNames.every(text) ? p.decisionNames : null;
    raw.forEach((d, i) => {
      const x = decisionOf(d);
      if (!x || seen.has(x.id)) return;
      seen.add(x.id); list.push(x);
      if (saved) names.set(saved[i], x.id);
    });
    return { list, bad: raw.length - list.length, names };
  }
  // The draft's state of plan id: {active (the decision in view), custom (by decision id), stale}.
  function stateOf(dr, id) {
    if (!obj(dr.dec)) dr.dec = {};
    if (!dr.dec[id]) dr.dec[id] = { active: '', custom: {}, stale: false };
    return dr.dec[id];
  }
  // A change is read only as the draft's own: a decision id such as `constructor` names an inherited function.
  const customOf = (st, d) => (Object.hasOwn(st.custom, d.id) && st.custom[d.id]) || '';
  // The decision in view: the one st names, else the first.
  const activeOf = (st, list) => list.find((d) => d.id === st.active) || list[0] || null;
  // The pick of option o of decision id on plan record p, as the pick route takes it (POST api/plans/<id>/pick):
  // {body: {decision (the name it was saved as), option, rev (the planRev shown)}}; {none: true} when o is the option
  // p has chosen (the page reads the list again before it trusts that: decide() in plan-page.js); {cannot: why} when p
  // has no such decision or option, or gives no saved name of it.
  function pickOf(p, id, o) {
    const { list, names } = decisionsOf(p), d = list.find((x) => x.id === id), name = Array.from(names).find(([, x]) => x === id);
    if (!d) return { cannot: `The plan has no decision ${id}.` };
    if (!d.options.some((x) => x.id === o)) return { cannot: `${d.id} has no Option ${o}.` };
    if (d.chosen === o) return { none: true };
    if (!name || !Number.isInteger(p.planRev)) return { cannot: `The plan list gives no saved name or planRev of ${d.id}, so the Board cannot store its pick. Pick it with \`conveyor.sh plan pick\`.` };
    return { body: { decision: name[0], option: o, rev: p.planRev } };
  }
  // The change to decision d's option set to s: true when it changed (the last review is stale then).
  function custom(st, d, s) {
    if (customOf(st, d) === s) return false;
    st.custom[d.id] = s; st.stale = true;
    return true;
  }
  // The planner's message of the choices the plan saved, a line a decided decision, with the change typed to it; ''
  // when none is decided.
  function choices(st, list) {
    return list.filter((d) => d.chosen).map((d) => {
      const c = customOf(st, d).trim();
      return `${d.id} (${d.title}): Option ${d.chosen}${c ? `, changed: ${c}` : ''}`;
    }).join('\n');
  }
  // The ids of the decisions of plan record p in revisit: each one an accepted finding of its newest round names
  // (PLAN_REVIEW.linksOf, by the round's names as liveNames gives them), while its text is the one the round reviewed:
  // its sha256 now (p.decisionShas, in the order of p.decisionNames: `plan list`, plandecisions() of lib/planrun.sh)
  // is the one the round's manifest gives its name. Empty with no round, no manifest or no shas of the record's shape.
  function revisitOf(p) {
    const R = window.PLAN_REVIEW, r = R.roundOf(p).round, { list, names } = decisionsOf(p), out = new Set();
    const shas = Array.isArray(p.decisionShas) && names.size && p.decisionShas.length === p.decisionNames.length && p.decisionShas.every(text) ? p.decisionShas : null;
    if (!r || !r.shas || !shas) return out;
    const nameOf = new Map(Array.from(names, ([n, id]) => [id, n])), ids = list.map((d) => d.id), live = R.liveNames(names, r, p.planRev);
    r.findings.filter((f) => f.disposition && f.disposition.state === 'accept').forEach((f) => R.linksOf(f, ids, [], live).decisions.forEach((id) => {
      const n = nameOf.get(id);
      if (n !== undefined && r.shas.get(n) === shas[p.decisionNames.indexOf(n)]) out.add(id);
    }));
    return out;
  }
  // The cost + More options shows, the mean usd of the plan's runs so far: plan record p's runUsd (`plan list`,
  // planrunusd() of lib/planrun.sh: of its spend ledger's priced run lines, a run that saved no answer too; null with
  // none). A record with no runUsd (an older engine's) takes it from messages, the plan's saved talk: of its planner
  // lines (each run's answer, planline()), those with a usd of 0 or more. null when none has one.
  function moreUsd(messages, p) {
    const usd = (x) => typeof x === 'number' && Number.isFinite(x) && x >= 0;
    if (obj(p) && Object.hasOwn(p, 'runUsd')) return usd(p.runUsd) ? p.runUsd : null;
    const u = (Array.isArray(messages) ? messages : []).filter((m) => obj(m) && m.role === 'assistant' && usd(m.usd));
    return u.length ? u.reduce((a, m) => a + m.usd, 0) / u.length : null;
  }
  // The text of + More options, with that cost, to 2 decimals (ctx.money), when a run has one.
  const moreText = (ctx, messages, p) => { const u = moreUsd(messages, p); return `+ More options${u === null ? '' : ` (${ctx.money(u, true)})`}`; };
  // The count of list's decisions that are decided: an option chosen and not in revisit (again, revisitOf()), as the
  // rail's head and the stage button (countsOf in plan-stepper.js) give it.
  const decidedOf = (list, again) => list.filter((x) => x.chosen && !again.has(x.id)).length;
  // The rail: a row a decision, a button of "<mark> <id> · <its category, else its title>" and, at its right edge,
  // "revisit", the option chosen or "open"; the mark is ! for revisit (revisitOf), a tick for a choice and a ring for
  // open (the rail's CSS draws no mark of its own).
  function rail(h, ctx, list, d, api, again) {
    const nav = h('nav', 'onboard-rail plan-dec-rail'), ol = h('ol', 'onboard-steps');
    nav.setAttribute('aria-label', 'Decisions');
    list.forEach((x, i) => {
      const c = x.chosen, r = again.has(x.id), li = h('li', c && !r ? 'onboard-done' : null);
      const b = h('button', 'onboard-step plan-dec-row'), what = h('span', null, `${r ? '!' : c ? '✓' : '○'} ${x.id} · `);
      ctx.text.fill(what, x.category || x.title, '', new Set(), 'title');
      b.type = 'button'; b.id = `plan-dec-${i + 1}`;
      if (x === d) b.setAttribute('aria-current', 'step');
      b.addEventListener('click', () => api.go(x.id));
      // The space between is the row's text alone: the flex row draws no space of white text.
      b.append(what, ' ', h('span', 'onboard-step-count', r ? 'revisit' : c || 'open'));
      li.append(b);
      ol.append(li);
    });
    nav.append(h('strong', null, `Decisions (${decidedOf(list, again)}/${list.length} decided)`), ol);
    return nav;
  }
  // The small picture of an option's layout (its visual: split, table or swim; any other, or none, a grid of 4), as
  // the approved walkthrough draws one in each card. It is made of empty blocks: it shows no text.
  const MINI = {
    split: [['mini-pane', ['mini-bar mini-bad', 'mini-bar mini-info mini-on', 'mini-bar mini-ok']], ['mini-pane', ['mini-bar mini-head mini-w65', 'mini-fill']]],
    table: [['mini-bar mini-head'], ['mini-bar mini-ok'], ['mini-bar mini-bad'], ['mini-bar']],
    swim: [['mini-lane', ['mini-tag', 'mini-pill mini-ok mini-w45', 'mini-pill mini-bad mini-w22']], ['mini-lane', ['mini-tag', 'mini-pill mini-info mini-w65']]],
    grid: [['mini-pane'], ['mini-pane'], ['mini-pane'], ['mini-pane']],
  };
  function preview(h, visual) {
    const kind = Object.hasOwn(MINI, visual) ? visual : 'grid', box = h('span', 'opt-preview'), in1 = h('span', `mini mini-${kind}`);
    box.dataset.visual = kind; box.setAttribute('aria-hidden', 'true');
    MINI[kind].forEach(([cls, kids]) => { const x = h('span', cls); (kids || []).forEach((k) => x.append(h('span', k))); in1.append(x); });
    box.append(in1);
    return box;
  }
  function card(h, ctx, d, o, i, api) {
    const on = d.chosen === o.id, b = h('button', `opt-card${on ? ' chosen' : ''}`), top = h('span', 'opt-head');
    b.type = 'button'; b.id = `plan-opt-${o.id}`; b.dataset.opt = o.id;
    b.setAttribute('aria-pressed', String(on));
    top.append(h('span', 'opt-letter', o.id), h('strong', null, o.name));
    if (d.recommended === o.id) top.append(ctx.chip('Recommended', 'warn'));
    if (on) top.append(ctx.chip('Chosen', 'ok'));
    b.append(top, preview(h, o.visual));
    if (o.summary) b.append(ctx.text.fill(h('span', 'opt-what'), o.summary, '', new Set(), 'why'));
    if (o.pros) b.append(ctx.text.fill(h('span', 'opt-pro'), `Pros: ${o.pros}`, '', new Set(), 'why'));
    if (o.cons) b.append(ctx.text.fill(h('span', 'opt-con'), `Cons: ${o.cons}`, '', new Set(), 'why'));
    b.append(h('span', 'opt-key', `Shortcut: Alt+${i + 1}`));
    b.addEventListener('click', () => api.pick(d.id, o.id));
    return b;
  }
  function table(h, d) {
    const t = h('table', 'cmp-table'), head = h('tr'), body = h('tbody'), c = d.chosen, thead = h('thead');
    head.append(h('th', null, 'Comparison'), ...d.options.map((o) => h('th', o.id === c ? 'chosen-cell' : null, `${o.id}: ${o.name}`)));
    thead.append(head);
    d.comparison.forEach((r) => {
      const tr = h('tr'), th = h('th', null, r[0]);
      th.scope = 'row';
      tr.append(th, ...r.slice(1).map((x, i) => h('td', d.options[i].id === c ? 'chosen-cell' : null, x)));
      body.append(tr);
    });
    t.append(thead, body);
    return t;
  }
  // Stage 2 drawn from api: {plan, dr, busy, talk (the plan's saved talk lines, or null), labOpen (stage 3 is open),
  // run(name), pick(decision, option): sent to the engine, custom(decision, text), go(decision), stage(n): stage n
  // opened, send()} (plan-page.js's).
  function el(h, ctx, api) {
    const sec = h('section', 'plan-stage plan-decisions'), { list, bad } = decisionsOf(api.plan), st = stateOf(api.dr, api.plan.id);
    sec.dataset.stage = '2';
    sec.append(h('h3', 'board-head', '2. Decisions'));
    if (bad) sec.append(h('p', 'board-from', `${bad} decision${bad === 1 ? '' : 's'} of the plan could not be read, so ${bad === 1 ? 'it is' : 'they are'} not shown.`));
    const d = activeOf(st, list);
    if (!d) { sec.append(h('p', 'board-from', 'The plan has no decisions to show yet. Ask the planner in the chat below.')); return sec; }
    const main = h('div', 'plan-dec-main'), line = h('div', 'onboard-line'), grid = h('div', 'options-grid');
    if (d.category) { const cat = ctx.chip('', 'info'); ctx.text.fill(cat.lastChild, d.category, '', new Set(), 'title'); line.append(cat); }
    line.append(h('strong', null, `${d.id}: ${d.title}`));
    if (st.stale) line.append(ctx.chip('Review stale: a decision changed since the last review', 'warn'));
    if (window.PLAN_MOCKUP.versionsOf(api.plan).list.length) {
      // Live, as the stepper's stage 3 is, while the plan lists a mockup version (CT_SHELL.planStages), even with a
      // decision that has no pick.
      const go = h('button', 'btn', 'Open Mockup lab');
      go.type = 'button'; go.id = 'plan-dec-lab'; go.disabled = !api.labOpen;
      if (!api.labOpen) go.title = 'Pick an option of each decision to open the Mockup lab.';
      go.addEventListener('click', () => api.stage(3));
      line.append(go);
    }
    main.append(line);
    if (d.summary) main.append(ctx.text.fill(h('p', 'board-from'), d.summary, '', new Set(), 'why'));
    grid.setAttribute('role', 'group'); grid.setAttribute('aria-label', `Options of ${d.id}`);
    d.options.forEach((o, i) => grid.append(card(h, ctx, d, o, i, api)));
    main.append(grid);
    if (d.comparison.length) main.append(table(h, d));
    const lab = h('label', 'plan-label', 'Change to the option picked'), f = h('input', 'field plan-dec-custom');
    lab.htmlFor = 'plan-dec-custom'; f.id = 'plan-dec-custom'; f.type = 'text'; f.value = customOf(st, d);
    f.placeholder = 'For example: keep the old name';
    f.addEventListener('input', () => api.custom(d.id, f.value));
    const foot = h('div', 'plan-start-foot'), btns = h('div', 'plan-dec-btns'), at = list.indexOf(d), last = at === list.length - 1;
    const more = h('button', 'btn', moreText(ctx, api.talk, api.plan)), next = h('button', 'btn btn-primary', last ? 'Send choices' : 'Next decision');
    more.type = 'button'; more.id = 'plan-more'; more.disabled = api.busy;
    more.addEventListener('click', () => api.run('more'));
    next.type = 'button'; next.id = 'plan-dec-next'; next.disabled = last && (api.busy || !choices(st, list));
    next.addEventListener('click', () => (last ? api.send() : api.go(list[at + 1].id)));
    btns.append(more, next);
    foot.append(ctx.text.fill(h('span', 'board-from'), 'Or type `Option B` or `more options` in the chat below.', '', new Set(), 'why'), btns);
    main.append(lab, f, foot);
    const box = h('div', 'plan-dec-layout');
    box.append(rail(h, ctx, list, d, api, revisitOf(api.plan)), main);
    sec.append(box);
    return sec;
  }
  window.PLAN_DEC = { LETTERS, decisionsOf, stateOf, activeOf, pickOf, custom, choices, revisitOf, moreUsd, moreText, decidedOf, el };
})();
