// SPDX-License-Identifier: Apache-2.0
// A card's own builder, reviewer and judge on the Board, of the project steered or of another one. Part of
// panels/board.js, which asks for it by name (DASH_APP.use) and gives it what it uses; boot.js loads it before the
// panels. parts/board-cards.js draws them under a card (seats, seatsNote) for the project projectOf() gives. Its second
// part, seat-menus, holds no state: the row of a seat's menus (seatMenus) and the Self-heals steps (HEALS, healsOf), which
// the Rules tab's Self-heals rows (parts/rules-moves.js) and the Self-heals tab (parts/heals-page.js) use too.
(() => {
  'use strict';
  // What this part uses of panels/board.js, set when board.js asks for the part (DASH_APP.part, at the end). later:
  // the Board's shared names, read when called: drawn is of parts/board-cards.js, a later part.
  let S, num, issues, ctl, say, send, button, later;
  const drawn = () => later.drawn();

  // ---- a seat's row of menus, of data alone: the part seat-menus gives it to other panels too ----
  const listOf = (v) => (Array.isArray(v) ? v : []);
  // The efforts model's CLI takes in seat s (a seat of modelSettings): the CLI that the pack lists the model under
  // (allowed); none with no seat or no model.
  function seatEfforts(s, model) {
    if (!s || !model) return [];
    const cli = cliOf(s, model), e = cli && s.clis && s.clis[cli] ? s.clis[cli].efforts : null;
    return listOf(e).filter((x) => typeof x === 'string');
  }
  const cliOf = (s, model) => Object.keys((s && s.allowed) || {}).find((c) => listOf(s.allowed[c]).includes(model.replace(/^opencode:/, ''))) || null;
  // One seat's row (key): its name, a model menu (first: the entry of no model of its own, value '') of the models
  // choices, each as modelName names it, and an effort menu (effortFirst, then efforts(model)) shown only while a model
  // is picked, with same in its place. d: {model, effort}, the row's choice, which a change sets; a model no longer in
  // choices shows as the first entry and marks d stale until the model menu changes. change(what), when given, is
  // called after a change of the model or the effort menu. act and aria name the menus (data-act, aria-label).
  function seatMenus(h, { key, act, name, aria, first, choices, modelName, efforts, effortFirst, same, d, change }) {
    const row = h('div', 'board-seat-row');
    row.dataset.seat = key;
    const m = h('select', null), e = h('select', null), eff = h('label', 'board-seat-effort'), quiet = h('span', 'board-seat-same', same);
    m.dataset.act = `${act}-model-${key}`; e.dataset.act = `${act}-effort-${key}`;
    m.setAttribute('aria-label', aria('model')); e.setAttribute('aria-label', aria('effort'));
    const opt = (v, text) => { const o = h('option', null, text); o.value = v; return o; };
    m.append(opt('', first), ...choices.map((c) => opt(c, modelName(c))));
    m.value = d.model;
    if (m.selectedIndex < 0) { m.value = ''; d.model = ''; d.stale = true; }
    m.title = m.options[m.selectedIndex].textContent;
    const fill = () => {
      e.replaceChildren(opt('', effortFirst), ...efforts(d.model).map((x) => opt(x, x)));
      // With no model of its own there is no effort to pick: say so, in place of a greyed menu with no reason.
      eff.hidden = !d.model; quiet.hidden = !!d.model;
      if (!efforts(d.model).includes(d.effort)) d.effort = '';
      e.value = d.effort;
    };
    fill();
    m.addEventListener('change', () => { d.model = m.value; d.stale = false; m.title = m.options[m.selectedIndex].textContent; fill(); if (change) change('model'); });
    e.addEventListener('change', () => { d.effort = e.value; if (change) change('effort'); });
    eff.append(h('span', 'board-label', 'Effort'), e);
    row.append(h('span', 'board-label', name), m, eff, quiet);
    return row;
  }
  // The five steps of the Self-heals buttons (`conveyor.sh control heals <key>`): [key, row name, the seat of
  // modelSettings whose models it takes]. A step that only reads takes the reviewer's, one that changes files the builder's.
  const HEALS = [['check.first', 'Check: first reader', 'reviewer'], ['check.second', 'Check: second reader', 'reviewer'],
    ['fix.fixer', 'Fix: fixer', 'builder'], ['fix.judge', 'Fix: judge', 'reviewer'], ['fix.second', 'Fix: larger model', 'builder']];
  const healsChoices = (s) => listOf(s && s.choices).filter((c) => typeof c === 'string' && cliOf(s, c));
  // The model step key runs on: {model, effort, set}. set: the control record's heals (heals) names a model for it
  // that the pack still allows the step's seat (ms: modelSettings, or its reviewer and builder; with none given, any
  // model), as healsmodel() (lib/healscheck.sh) passes over one it no longer allows; else the model is the step's
  // default (defaults: the snapshot's selfheals.stepModels; null when it has none).
  function healsOf(heals, defaults, key, ms) {
    const [g, k] = key.split('.'), grp = heals && typeof heals === 'object' ? heals[g] : null, o = grp && typeof grp === 'object' ? grp[k] : null;
    const seat = (HEALS.find(([x]) => x === key) || [])[2], allowed = (m) => !ms || healsChoices(ms[seat]).includes(m);
    if (o && typeof o === 'object' && typeof o.model === 'string' && o.model && allowed(o.model)) return { model: o.model, effort: typeof o.effort === 'string' && o.effort ? o.effort : null, set: true };
    return { model: defaults && typeof defaults === 'object' && typeof defaults[key] === 'string' ? defaults[key] : null, effort: null, set: false };
  }
  // Whether every step of run g (check or fix) runs on its default model at the default effort (medium, or none named),
  // as healsOf reads it: the Board's estimates are for those alone. A step set to its default model is at the default.
  const healsAtDefault = (heals, defaults, g, ms) => HEALS.every(([key]) => {
    const x = healsOf(heals, defaults, key, ms);
    return !key.startsWith(`${g}.`) || !x.set || (x.model === healsOf(null, defaults, key).model && (x.effort === null || x.effort === 'medium'));
  });
  window.DASH_APP.part('seat-menus', () => ({ seatMenus, seatEfforts, HEALS, healsChoices, healsOf, healsAtDefault }));

  // Settings: the card's (or queued issue's) builder, reviewer and judge, each its own (the control record's cards,
  // `conveyor.sh control card`) or the project's (modelSettings); one of its own is marked. Opened, each seat has a
  // model (Project's, or one the pack allows the seat) and an effort (Project's, or one that model's CLI takes); Save
  // sends one POST control card a changed seat. Pick for me asks the project's judge (POST control card <issue> pick):
  // its settings and a reason each are shown, and change nothing until Apply sends them; Discard drops them.
  // Each of them acts on the card's own project (P, projectOf()), the one steered or another: Settings and Pick for me
  // are kept by that project and issue (seatKey), and each change goes to that project.
  const SEATS = [['builder', 'Builder'], ['reviewer', 'Reviewer'], ['judge', 'Judge']];
  // The Board part of project repo as the page holds it: the whole part (S.raw[0]: the host's main project), or one of
  // its others (askProject asks for it on a live feed); null when it holds none.
  function partOf(repo) {
    const whole = S.raw && S.raw[0] && typeof S.raw[0] === 'object' ? S.raw[0] : S.d;
    if (typeof repo === 'string' && repo && whole.repo === repo) return whole;
    const o = whole.others && typeof whole.others === 'object' && Object.hasOwn(whole.others, repo) ? whole.others[repo] : null;
    return o && typeof o === 'object' ? o : null;
  }
  // The control record of another project (d: its part): the last answer sent to that project (S.kept, until a
  // snapshot read at or after that answer), else its part's.
  function ctlOf(repo, d) {
    const k = S.kept.get(repo), read = typeof d.readAt === 'string' ? Date.parse(d.readAt) : NaN;
    const kept = k && k.ctl && typeof k.ctl === 'object' && !(num(k.ctlAt) !== null && Number.isFinite(read) && read >= k.ctlAt) ? k.ctl : null;
    return kept || (d.control && typeof d.control === 'object' ? d.control : null);
  }
  // The project of a card's own lines, P = {repo, d: its Board part, ctl: its control record | null}: the project
  // steered (S.d and ctl()), else another project's part (partOf, ctlOf); null when the page holds no part of repo.
  function projectOf(repo) {
    if (!S.d) return null;
    if (repo === S.d.repo) return { repo, d: S.d, ctl: ctl() };
    const d = partOf(repo);
    return d ? { repo, d, ctl: ctlOf(repo, d) } : null;
  }
  const seatKey = (P, n) => `${P.repo}#${n}`;
  const ownSeats = (n, P) => { const c = P.ctl, o = c && c.cards && typeof c.cards === 'object' ? c.cards[String(n)] : null; return o && typeof o === 'object' ? o : {}; };
  const projSeat = (k, P) => { const m = P.d.modelSettings, s = m && typeof m === 'object' ? m[k] : null; return s && typeof s === 'object' ? s : null; };
  const effortsOf = (k, model, P) => seatEfforts(projSeat(k, P), model);
  // The effort a card's own seat with no effort of its own runs at, as the engine works it out (cardfit, lib/control.sh):
  // the project's, else medium when the model's CLI does not take it; none when the CLI takes none (an OpenCode builder).
  function ownEffort(k, model, pe, P) {
    const e = effortsOf(k, model, P);
    return !pe || !e.length ? null : e.includes(pe) ? pe : 'medium';
  }
  const seatText = (x) => `${S.ctx.modelName(x.model)}${x.effort ? ` at ${x.effort}` : ''}`;
  // Who set a seat the card runs on (seats.run's by, from the snapshot's seatsof()), as its row says it.
  const SEATBY = { card: 'this card', judge: "Judge's pick" };
  // One list of the seats the card runs on: a row a seat, its name as a label, the model and effort, and who chose it
  // (the owner's setting wins, then the Judge's pick, then the project's seat). A callout holds the Judge's reason and what a limit
  // clamped (seats.builder and the rest: its pick's asked), and, when the card does not run on the Judge's seat, which
  // one the Judge chose. A failed pick, or the guard, says why the card runs on the project's seats in a callout under
  // the list. P: the card's project (projectOf()), so its own and the project's seats are known; with none (a project
  // the page holds no part of), only the seats the rule set.
  function seatList(item, P) {
    const h = S.ctx.h, own = P ? ownSeats(item.issue, P) : {}, s = item.seats && typeof item.seats === 'object' ? item.seats : null;
    const run = s && s.run && typeof s.run === 'object' ? s.run : {};
    const list = h('div', 'board-seats-line');
    SEATS.forEach(([k, name]) => list.append(seatRow(k, name, P, own, run, s)));
    const back = s && typeof s === 'object' ? (typeof s.failed === 'string' ? `The Judge's pick failed: ${s.failed}` : typeof s.guard === 'string' ? s.guard : null) : null;
    if (back) list.append(seatCallout('code', "Why the card runs on the project's seats", [back]));
    return list;
  }
  const seatStr = (v) => (typeof v === 'string' && v ? v : null);
  const seatNamed = (x) => `${S.ctx.modelName(x.model)}${seatStr(x.effort) ? ` · ${x.effort}` : ''}`;
  function seatCallout(by, label, lines) {
    const h = S.ctx.h, box = h('div', 'why-block board-seat-why');
    box.dataset.by = by;
    box.append(h('strong', 'why-label', label));
    lines.forEach((t) => box.append(h('span', 'why-line', t)));
    return box;
  }
  // The card's own seat o, or null when it has none or its model is not one the pack allows the seat (p: the project's
  // seat): the engine passes over such a seat (percard, lib/control.sh), and the form marks it stale.
  function ownSeat(o, p) {
    const mine = o && typeof o.model === 'string' ? o : null;
    return mine && !(p && Array.isArray(p.choices) && !p.choices.includes(mine.model)) ? mine : null;
  }
  // The seat k a card runs on (seatList): o, the owner's own seat, or null; x, its model and effort, or null; by, who
  // chose it (SEATBY), or null for the project's. own: the card's own seats; run: the seats the rule set.
  function seatRun(k, P, own, run) {
    const p = P ? projSeat(k, P) : null, o = ownSeat(own[k], p);
    // On a card of a project the page holds (P), the owner's seat is the control record's as it is now (own), not the
    // pick's record of it: a seat the owner cleared since runs on the project's.
    const q = !o && run[k] && typeof run[k].model === 'string' && SEATBY[run[k].by] && !(P && run[k].by === 'card') ? run[k] : null;
    const x = o ? { model: o.model, effort: o.effort || ownEffort(k, o.model, p && p.effort, P) }
      : q ? { model: q.model, effort: seatStr(q.effort) } : p && p.model ? p : null;
    return { o, x, by: o ? 'card' : q ? q.by : null };
  }
  // The Judge's answer for seat k (s: the card's seats), as the lines of its callout (a clamp with no model: the pack
  // allowed it none, so the project's stands); the card does not run on it only when it is another model or effort
  // than the row's (x, chosen by `by`).
  function judgeWhy(s, k, x, by) {
    const a = s && s[k] && typeof s[k] === 'object' ? s[k] : null, am = a && seatStr(a.model) ? a : null;
    const other = am && by !== 'judge' && !(x && x.model === am.model && seatStr(x.effort) === seatStr(am.effort));
    return a ? [].concat(other ? [`The Judge chose ${seatNamed(am)}; the card does not run on it${s.mode === 'shadow' ? ', as the rule Auto-pick models by card group is in Shadow' : ''}.`] : [],
      seatStr(a.why) ? [a.why] : am ? ['no reason given'] : [], seatStr(a.clamp) ? [`Clamped: ${a.clamp}`] : []) : [];
  }
  // The row of seat k (its name) in seatList.
  function seatRow(k, name, P, own, run, s) {
    const h = S.ctx.h, { o, x, by } = seatRun(k, P, own, run);
    const row = h('div', o ? 'board-seat is-own' : 'board-seat');
    row.dataset.seat = k;
    const line = h('p', 'board-seat-line');
    line.append(h('span', 'board-seat-name', name),
      h('span', 'board-seat-model', x ? seatNamed(x) : P ? 'not set' : ''),
      h('span', 'board-seat-by', by ? SEATBY[by] : "project's"));
    row.append(line);
    const why = judgeWhy(s, k, x, by);
    if (why.length) row.append(seatCallout('judge', 'Why the Judge chose it', why));
    return row;
  }
  // Compact label for a card's model seats on Queue Studio rows: Custom models, Judge's pick, or Project models.
  function seatSummary(item, P) {
    const own = P ? ownSeats(item.issue, P) : {}, s = item.seats && typeof item.seats === 'object' ? item.seats : null;
    const run = s && s.run && typeof s.run === 'object' ? s.run : {};
    const bys = SEATS.map(([k]) => seatRun(k, P, own, run).by);
    if (bys.includes('card')) return 'Custom models';
    if (bys.includes('judge')) return "Judge's pick";
    return 'Project models';
  }
  // bare: the line alone, with no button or form (Select is on, parts/board-select.js).
  // opts: optional { editLabel, saveLabel } so the Issue Inspector can show Edit / Save changes.
  function seats(el, item, P, bare, opts = {}) {
    const h = S.ctx.h, n = item.issue, own = ownSeats(n, P), t = `#${n}`, key = seatKey(P, n);
    const box = h('div', 'board-seats');
    const line = seatList(item, P);
    if (bare) { box.append(line); el.append(box); return; }
    const open = S.seats && S.seats.issue === n && S.seats.repo === P.repo;
    const b = button(opts.editLabel || 'Settings', 'btn-quiet', 'seats', `The builder, reviewer and judge of ${t}`, () => {
      // base: the seats as the form opened, so Save sends only a seat changed in the form, not one that changed since
      // (an Apply while the form is open).
      const at = () => Object.fromEntries(SEATS.map(([k]) => [k, { model: own[k] ? own[k].model : '', effort: own[k] && own[k].effort ? own[k].effort : '' }]));
      S.seats = open ? null : { issue: n, repo: P.repo, draft: at(), base: at() };
      drawn();
    });
    b.setAttribute('aria-expanded', String(!!open));
    const pk = S.picks.get(key);
    const ask = button('Pick for me', 'btn-quiet', 'seats-pick', `Ask the project's judge to pick the settings of ${t}`, () => pick(item, P));
    ask.disabled = !!(pk && pk.busy);
    const acts = h('div', 'board-acts');
    acts.append(b, ask);
    box.append(line, acts);
    if (open) box.append(seatsForm(item, P, opts));
    if (pk) box.append(picked(item, pk, key));
    el.append(box);
  }
  function seatsForm(item, P, opts = {}) {
    const h = S.ctx.h, n = item.issue, d = S.seats.draft, f = h('div', 'board-seats-form');
    const s = item.seats && typeof item.seats === 'object' ? item.seats : null, run = s && s.run && typeof s.run === 'object' ? s.run : {};
    SEATS.forEach(([k, name]) => {
      const p = projSeat(k, P);
      // With no seat of the card's own, use the Judge's pick or the project's seat.
      const { x, by } = seatRun(k, P, {}, run), whose = by ? `${SEATBY[by].charAt(0).toUpperCase()}${SEATBY[by].slice(1)}` : 'Project\'s';
      // A saved model no longer in the allowed list is marked stale (seatMenus) until the model menu changes, so Save
      // does not read it as an edit and clear the saved setting; the base keeps the saved model, so a later explicit
      // choice of Project's still clears it.
      f.append(seatMenus(h, { key: k, act: 'seat', name, aria: (w) => `${name} ${w} of #${n}`, first: `${whose}: ${x && x.model ? seatText(x) : 'not set'}`,
        choices: issues(p && p.choices), modelName: S.ctx.modelName, efforts: (m) => effortsOf(k, m, P), effortFirst: 'Project\'s effort',
        same: by ? 'the effort it names' : 'the project\'s effort', d: d[k] }));
    });
    f.append(button(opts.saveLabel || 'Save', 'btn-quiet', 'seats-save', `Save the settings of #${n}`, () => {
      const was = S.seats.base;
      const changes = SEATS.map(([k]) => k).filter((k) => !d[k].stale && (d[k].model !== was[k].model ||(d[k].model && d[k].effort !== was[k].effort)))
        .map((k) => (d[k].model ? [String(n), k, d[k].model].concat(d[k].effort ? [d[k].effort] : []) : [String(n), k, 'clear']));
      if (!changes.length) { say('Nothing changed.'); return; }
      sendAll(changes, S.seats.repo).then((ok) => { if (ok) { S.seats = null; drawn(); } });
    }));
    return f;
  }
  // One POST control card after another to the project the settings were opened or picked in (repo), each once the
  // one before it was done; stops at the first refused. Each answers in the panel the Save or Apply was pressed in, not
  // in one clicked while an earlier send was out.
  const sendAll = (list, repo) => {
    const from = S.from;
    return list.reduce((p, args) => p.then((ok) => ok && send('card', args, undefined, repo, undefined, undefined, from)), Promise.resolve(true));
  };
  // Pick for me: one judge call on the build machine, which can take minutes; the rest of the Board stays usable.
  // Its answer is kept, by the card's project and issue, only while the project steered is still the same: a switch
  // drops every pick (render()).
  function pick(item, P) {
    const n = item.issue, repo = P.repo, key = seatKey(P, n), ask = { busy: true, repo };
    S.picks.set(key, ask);
    drawn();
    const keep = (v) => { if (S.picks.get(key) === ask) S.picks.set(key, { ...v, repo }); };
    S.ctx.post('control', { action: 'card', args: [String(n), 'pick'], repo }).then((r) => r.text().then((t) => {
      const said = String(t).trim();
      let x = null;
      try { x = JSON.parse(said); } catch { x = null; }
      const ok = r.ok && x && typeof x === 'object' && SEATS.every(([k]) => x[k] && typeof x[k].model === 'string' && typeof x[k].why === 'string');
      keep(ok ? { data: x } : { error: r.ok ? 'the judge gave no settings that the Board can read' : (said ? S.ctx.refusal(said) : `the build machine answered ${r.status}`) });
    })).catch(() => { keep({ error: window.DASH_APP.NO_ANSWER }); })
      .then(() => { if (S.picks.has(key)) drawn(); });
  }
  // key: the pick's (seatKey).
  function picked(item, pk, key) {
    const h = S.ctx.h, n = item.issue, box = h('div', 'board-seats-picked');
    box.setAttribute('role', 'status');
    if (pk.busy) { box.append(h('p', 'board-from', 'Asking the judge…')); return box; }
    if (pk.error) {
      box.append(h('p', 'board-from', `Not picked: ${pk.error}.`), button('Close', 'btn-quiet', 'seats-discard', 'Close this line', () => { S.picks.delete(key); drawn(); }));
      return box;
    }
    const x = pk.data;
    box.append(h('p', 'board-label', 'The judge picked these. Nothing changed yet.'));
    SEATS.forEach(([k, name]) => {
      const p = h('p', 'board-seat-pick', `${name}: ${seatText(x[k])}. ${x[k].why}`);
      p.dataset.seat = k;
      box.append(p);
    });
    const acts = h('div', 'board-acts');
    acts.append(button('Apply', 'btn-quiet', 'seats-apply', `Apply the picked settings to #${n}`, () => {
      sendAll(SEATS.map(([k]) => [String(n), k, x[k].model].concat(x[k].effort ? [x[k].effort] : [])), pk.repo).then((ok) => { if (ok) { S.picks.delete(key); drawn(); } });
    }), button('Discard', 'btn-quiet', 'seats-discard', 'Discard the picked settings', () => { S.picks.delete(key); drawn(); }));
    box.append(acts);
    return box;
  }
  // A card with no Settings (a landed one, or one of a project the page holds no part of) that the rule Pick settings
  // picked (seats, from pickjudge(), lib/modelpick.sh) shows the same list of its seats (seatList(), above; P: its
  // project, projectOf(), or null), with no buttons. A card the rule did not pick shows nothing.
  function seatsNote(el, item, P) {
    if (!item.seats || typeof item.seats !== 'object') return;
    const box = S.ctx.h('div', 'board-seats');
    box.append(seatList(item, P));
    el.append(box);
  }
  window.DASH_APP.part('board-seats', function (shared) {
    ({ S, num, issues, ctl, say, send, button } = shared);
    later = shared;
    return { partOf, projectOf, seats, seatsNote, seatSummary };
  });
})();
