// SPDX-License-Identifier: Apache-2.0
// Plan's stage 2, Decisions (parts/plan-page.js draws it): the plan's decisions in the .onboard-rail checklist, and
// the one in view beside it, with its 2 to 4 option cards (a click, or Alt+1 to Alt+4 by e.code in plan-page.js,
// picks one), its comparison table, a field for a change to the option picked, + More options and Next decision. A
// pick or a change is kept in the project's draft, and marks the last review stale, until Send choices stores each
// new pick on the plan (`plan pick`, stores()) and sends them to the planner as a turn. The decisions are the plan record's decisions (GET api/plans: `plan list` gives each decision
// the plan saved, read as JSON, null when it is not, plandecisions() of lib/planrun.sh), each read whole or left out
// (decisionsOf). Every text is set by textContent or .value. It loads before plan-page.js (panels/index.js
// DASH_PARTS), which reads window.PLAN_DEC at each draw.
(() => {
  'use strict';
  const LETTERS = ['A', 'B', 'C', 'D'];
  const obj = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null);
  const text = (v) => (typeof v === 'string' && v.trim() ? v : null);
  const opt = (v) => (v === undefined || v === null || v === '' ? '' : v);
  // One decision of the record, or null unless it has all of this shape: {id, title, summary?, options: 2 to 4 of
  // {id, name, summary?, pros?, cons?, visual?} with ids A, B, C, D in that order (Alt+n and "Option X" pick the same
  // card), comparison?: rows of [label, one cell an option], recommended? and chosen?: an option's id}.
  function decisionOf(d) {
    if (!obj(d) || !text(d.id) || !text(d.title) || !Array.isArray(d.options) || d.options.length < 2 || d.options.length > 4) return null;
    const options = d.options.map((o, i) => (obj(o) && o.id === LETTERS[i] && text(o.name)
      && ['summary', 'pros', 'cons', 'visual'].every((k) => typeof opt(o[k]) === 'string')
      ? { id: o.id, name: o.name, summary: opt(o.summary), pros: opt(o.pros), cons: opt(o.cons), visual: opt(o.visual) } : null));
    const cmp = d.comparison === undefined ? [] : d.comparison, n = options.length;
    if (options.includes(null) || typeof opt(d.summary) !== 'string') return null;
    if (!Array.isArray(cmp) || !cmp.every((r) => Array.isArray(r) && r.length === n + 1 && r.every((c) => typeof c === 'string'))) return null;
    const ids = options.map((o) => o.id), rec = opt(d.recommended), chosen = opt(d.chosen);
    if ((rec && !ids.includes(rec)) || (chosen && !ids.includes(chosen))) return null;
    return { id: d.id, title: d.title, summary: opt(d.summary), options, comparison: cmp, recommended: rec, chosen };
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
  // The draft's state of plan id: {active (the decision in view), picks and custom (by decision id), stale}.
  function stateOf(dr, id) {
    if (!obj(dr.dec)) dr.dec = {};
    if (!dr.dec[id]) dr.dec[id] = { active: '', picks: {}, custom: {}, stale: false };
    return dr.dec[id];
  }
  // A pick or change is read only as the draft's own: a decision id such as `constructor` names an inherited function.
  const chosenOf = (st, d) => (Object.hasOwn(st.picks, d.id) && st.picks[d.id]) || d.chosen;
  const customOf = (st, d) => (Object.hasOwn(st.custom, d.id) && st.custom[d.id]) || '';
  // The decision in view: the one st names, else the first.
  const activeOf = (st, list) => list.find((d) => d.id === st.active) || list[0] || null;
  // Option o of decision d picked: true when that changed the pick (the last review is stale then).
  function pick(st, d, o) {
    if (!d.options.some((x) => x.id === o) || chosenOf(st, d) === o) return false;
    st.picks[d.id] = o; st.active = d.id; st.stale = true;
    return true;
  }
  // The change to decision d's option set to s: true when it changed (the last review is stale then).
  function custom(st, d, s) {
    if (customOf(st, d) === s) return false;
    st.custom[d.id] = s; st.stale = true;
    return true;
  }
  // The picks Send choices stores with `plan pick` before its turn: each decision of list whose pick in the draft is
  // not the chosen the plan saved, as {id, name, option}; name is the name the decision was saved as (names, of
  // decisionsOf), or null when the plan record gives none.
  function stores(st, list, names) {
    const nameOf = new Map(Array.from(names, ([n, id]) => [id, n]));
    return list.filter((d) => Object.hasOwn(st.picks, d.id) && st.picks[d.id] && st.picks[d.id] !== d.chosen)
      .map((d) => ({ id: d.id, name: nameOf.get(d.id) || null, option: st.picks[d.id] }));
  }
  // The plan saved option o of decision id (Send choices stored it, or it was the saved chosen already). The one rule:
  // the plan record p the Board shows (null: none) gives what the plan saved, and the draft holds only the picks the
  // plan has not saved. So it gives p again with o chosen in decision id (a copy: p is not changed; p itself when p
  // has no such decision), for the Board to show until the plan list is read again, and the draft's pick of id goes
  // when it is o. A pick made while o was in flight (another option) stays, to be stored; a pick of the option the plan
  // had before is a change from o, so it is kept too; and a choice stored later (`plan pick` from the CLI) shows once
  // the list is read again, with no old pick to hide it or to be stored over it.
  function stored(st, p, id, o) {
    if (Object.hasOwn(st.picks, id) && st.picks[id] === o) delete st.picks[id];
    const has = (d) => decisionOf(d) && d.id === id;
    if (!obj(p) || !Array.isArray(p.decisions) || !p.decisions.some(has)) return p;
    return { ...p, decisions: p.decisions.map((d) => (has(d) ? { ...d, chosen: o } : d)) };
  }
  // The planner's message of the choices made, a line a decided decision; '' when none is.
  function choices(st, list) {
    return list.filter((d) => chosenOf(st, d)).map((d) => {
      const c = customOf(st, d).trim();
      return `${d.id} (${d.title}): Option ${chosenOf(st, d)}${c ? `, changed: ${c}` : ''}`;
    }).join('\n');
  }
  function rail(h, st, list, d, api) {
    const nav = h('nav', 'onboard-rail plan-dec-rail'), ol = h('ol', 'onboard-steps');
    nav.setAttribute('aria-label', 'Decisions');
    list.forEach((x, i) => {
      const c = chosenOf(st, x), li = h('li', c ? 'onboard-done' : null), b = h('button', 'onboard-step', `${c ? '✓' : '○'} ${x.id} · ${x.title}`);
      b.type = 'button'; b.id = `plan-dec-${i + 1}`;
      if (x === d) b.setAttribute('aria-current', 'step');
      b.addEventListener('click', () => api.go(x.id));
      li.append(b, ' ', h('span', 'onboard-step-count', c || 'open'));
      ol.append(li);
    });
    nav.append(h('strong', null, `Decisions (${list.filter((x) => chosenOf(st, x)).length}/${list.length} decided)`), ol);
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
  function card(h, ctx, st, d, o, i, api) {
    const on = chosenOf(st, d) === o.id, b = h('button', `opt-card${on ? ' chosen' : ''}`), top = h('span', 'opt-head');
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
  function table(h, st, d) {
    const t = h('table', 'cmp-table'), head = h('tr'), body = h('tbody'), c = chosenOf(st, d), thead = h('thead');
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
  // Stage 2 drawn from api: {plan, dr, busy, run(name), pick(decision, option), custom(decision, text), go(decision),
  // send()} (plan-page.js's).
  function el(h, ctx, api) {
    const sec = h('section', 'plan-stage plan-decisions'), { list, bad } = decisionsOf(api.plan), st = stateOf(api.dr, api.plan.id);
    sec.dataset.stage = '2';
    sec.append(h('h3', 'board-head', '2. Decisions'));
    if (bad) sec.append(h('p', 'board-from', `${bad} decision${bad === 1 ? '' : 's'} of the plan could not be read, so ${bad === 1 ? 'it is' : 'they are'} not shown.`));
    const d = activeOf(st, list);
    if (!d) { sec.append(h('p', 'board-from', 'The plan has no decisions to show yet. Ask the planner in the chat below.')); return sec; }
    const main = h('div', 'plan-dec-main'), line = h('div', 'onboard-line'), grid = h('div', 'options-grid');
    line.append(h('strong', null, `${d.id}: ${d.title}`));
    if (st.stale) line.append(ctx.chip('Review stale: a decision changed since the last review', 'warn'));
    main.append(line);
    if (d.summary) main.append(ctx.text.fill(h('p', 'board-from'), d.summary, '', new Set(), 'why'));
    grid.setAttribute('role', 'group'); grid.setAttribute('aria-label', `Options of ${d.id}`);
    d.options.forEach((o, i) => grid.append(card(h, ctx, st, d, o, i, api)));
    main.append(grid);
    if (d.comparison.length) main.append(table(h, st, d));
    const lab = h('label', 'plan-label', 'Change to the option picked'), f = h('input', 'field plan-dec-custom');
    lab.htmlFor = 'plan-dec-custom'; f.id = 'plan-dec-custom'; f.type = 'text'; f.value = customOf(st, d);
    f.placeholder = 'For example: keep the old name';
    f.addEventListener('input', () => api.custom(d.id, f.value));
    const foot = h('div', 'plan-start-foot'), btns = h('div', 'plan-dec-btns'), at = list.indexOf(d), last = at === list.length - 1;
    const more = h('button', 'btn', '+ More options'), next = h('button', 'btn btn-primary', last ? 'Send choices' : 'Next decision');
    more.type = 'button'; more.id = 'plan-more'; more.disabled = api.busy;
    more.addEventListener('click', () => api.run('more'));
    next.type = 'button'; next.id = 'plan-dec-next'; next.disabled = last && (api.busy || !choices(st, list));
    next.addEventListener('click', () => (last ? api.send() : api.go(list[at + 1].id)));
    btns.append(more, next);
    foot.append(ctx.text.fill(h('span', 'board-from'), 'Or type `Option B` or `more options` in the chat below.', '', new Set(), 'why'), btns);
    main.append(lab, f, foot);
    const box = h('div', 'plan-dec-layout');
    box.append(rail(h, st, list, d, api), main);
    sec.append(box);
    return sec;
  }
  window.PLAN_DEC = { LETTERS, decisionsOf, stateOf, activeOf, chosenOf, pick, custom, stores, stored, choices, el };
})();
