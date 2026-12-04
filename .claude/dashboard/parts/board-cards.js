// SPDX-License-Identifier: Apache-2.0
// The Board's cards, and each card's own builder, reviewer and judge. Part of panels/board.js, which asks for it
// by name (DASH_APP.use) and gives it what it uses; boot.js loads it before the panels.
(() => {
  'use strict';
  // What this part uses of panels/board.js, set when board.js asks for the part (DASH_APP.part, at the end).
  let S, DEPENDS_MAX, num, issues, ctl, waiting, forced, waitsOf, kinds, waitsOnly, labelsOf,
    unlabelable, PART, elOf, relength, say, send, hold, release, shift, button, arm, slicesOf, sliceState, unshaped,
    draw, guarded, sorted;

  // ---- the cards ----
  // Your hold put back by the pick after someone changed the issue's text since your release (the you reason's
  // changed: their login, edited() in lib/pick.sh), else null.
  const changedBy = (r) => (r && typeof r.changed === 'string' && r.changed ? r.changed : null);
  const changedText = (login) => `Changed by @${login} after your yes: read it again to build it`;
  // The hold a split puts on its umbrella when its slices are cards with no GitHub issue (sliceCards): the split's, not
  // the owner's, so it names the slice cards it still waits for (each not landed nor ended in the snapshot), a shut one as
  // shut; a landed one and one ended by a plain shut are not waited for (umbrellas()). null for any other issue.
  function splitHold(x) {
    const s = issues(x && x.sliceCards).filter((c) => c && typeof c.card === 'string');
    if (!s.length) return null;
    const w = s.filter((c) => c.state !== 'landed' && c.state !== 'ended').map((c) => (c.state === 'shut' ? `${c.card} (shut)` : c.card));
    // Each slice landed or was ended by a plain shut: the loop closes it at its next turn (umbrellas()).
    const done = `each slice landed${s.some((c) => c.state === 'ended') ? ' or was shut' : ''}; the loop closes it at its next turn`;
    return `Held as the umbrella of a split: ${w.length ? `waits for ${w.join(', ')}` : done}`;
  }
  function chipsOf(x) {
    // The four states an owner can change, each in one word everywhere: Held by you, Held by a label, Skipped by a rule
    // (a standing rule of Conveyor's own and one not picked for a reason named too), Waiting on #N.
    return issues(x.reasons).map((r) => ({
      you: splitHold(x) || (changedBy(r) ? changedText(changedBy(r)) : r.outside ?'Opened by someone outside the project: release it to build it' : 'Held by you'), label: `Held by a label: ${r.label}`, rule: `Skipped by a rule: ${r.rule}`, standing: `Skipped by a rule: ${r.rule || 'Conveyor\'s own'}`,
      waits: `Waiting on ${issues(r.waitsFor).map(S.ctx.depRef).join(', ')}`,
      // A split's umbrella the record does not hold (its hold failed, or a release before control release refused it) is held by its closed card: that chip names the slices.
      card: r.step === 'blocked' ? 'Card blocked (Needs you)' : (r.step === 'closed' && !kinds(x).includes('you') && splitHold(x))
        || (r.notPushed === true ? 'Landed, not pushed' : `Card ${r.step || 'open'}`),
      parent: 'Waits for its parent card to land', approve: 'Approve before build (Needs you)', other: 'Skipped by a rule',
    }[r.kind]));
  }
  // An umbrella is never picked: a release would clear the hold and build nothing, so it has no Queue. A card that
  // waits on another issue is not in the pick order: it can be held, not moved. One held only by that wait is in Held
  // and can still be held by you, so it is not picked once the issue it waits on closes. Under a sort (sorted(),
  // board-filters.js) the Queue does not show the pick order, so it moves a card only in Column order.
  const movesOf = (item, col) => ({ mine: col === 'held' && kinds(item).includes('you') && !slicesOf(item).length && !splitHold(item),
    ordered: col === 'queue' && !waiting(item) && !sorted('queue'), heldWait: col === 'held' && waitsOnly(item) });
  // Start now (`control now <issue>`, or `control now <card id>` for a card with no GitHub issue), on each card of Held
  // and Queue: Conveyor releases the card and builds it at the next pick, ahead of the order
  // and beyond the cap when no slot is free. It spends a card's cost, so it acts on the second click (guarded). Not on
  // a split's umbrella (never built itself) or a card that waits on an open issue it depends on, unless control force
  // sent it past them (the engine's own test, nowrefuse in lib/control.sh), nor once Depends on… added an issue, until
  // a snapshot shows what it waits on (depSaid): the engine refuses those, and its refusal of any other shows on the
  // panel's line. A card with no issue comes here as the Board's filter shapes it (shape): its card id in place of a number.
  const startable = (item) => !slicesOf(item).length && !splitHold(item) && (!waitsOf(item).length || item.forced === true)
    && !(S.depSaid.get(item.issue) || {}).adds;
  // How Start now names what it starts: an issue by #N, a card with no issue by its card id.
  const nowName = (n) => (/^[0-9]+$/.test(String(n)) ? `#${n}` : String(n));
  // Start now on an issue-less card's row (Held's and Queue's groups of them), or null where startable() says no.
  const startOn = (item) => (startable(item) ? startNow(item) : null);
  function startNow(item) {
    const n = String(item.issue), t = nowName(n);
    return guarded(`now:${S.d.repo}:${n}`, 'spend', 'Start now', `Click again to start ${t} now`, 'now',
      `Start ${t} now: Conveyor builds it at the next pick, beyond the cap when no slot is free`, () => send('now', [n]));
  }
  // What the next pick does: a record the host just answered with says it before the snapshot does (st); and who
  // stopped the picks, in one line with how to start them again, or null (why). The bar shows both. A record that
  // says run is held, as state() in lib/control.sh holds it, against the guard (the snapshot's reading) and the daily
  // dollar limit (90% of the record's rule dayusd, against the snapshot's spend of today), in that order.
  function runState(d, c) {
    const reading = d.guard ? d.guard.reading : null, day = c.rules ? c.rules.dayusd : null;
    if (num(c.guard) !== null && num(reading) !== null && reading >= c.guard) return 'paused by guard';
    if (num(day) !== null && day > 0 && num(d.todayUsd) !== null && d.todayUsd * 100 >= day * 90 - 1e-6) return 'paused by daily limit';
    return 'running';
  }
  function pickState() {
    const d = S.d, c = ctl(), mode = c ? c.mode : null;
    const st = S.ctl && mode !== (d.control || {}).mode ? (mode === 'run' ? runState(d, c) : { pause: 'paused', stop: 'stopped' }[mode]) : d.state;
    // The guard's hold in the engine's one line, health's guard.said (guardhold(), lib/control.sh), made a sentence:
    // it names the reading the guard must go above. It speaks of the guard it was read at (guard.at): once Rules saves
    // another guard, until the next snapshot, and when the snapshot has none, pausedSaid's line with the guard in force.
    const gs = st === 'paused by guard' && d.guard && typeof d.guard.said === 'string' && c && num(c.guard) !== null && c.guard === d.guard.at
      ? d.guard.said.trim() : '';
    if (gs) return { st, why: `${gs[0].toUpperCase()}${gs.slice(1)}${/[.!?]$/.test(gs) ? '' : '.'}` };
    return { st, why: S.ctx.pausedSaid(st, d.repo, c && num(c.guard) !== null ? c.guard : null, st === d.state ? d.reason : null,
      { spent: d.todayUsd, estimate: d.todayEstimate, limit: c && c.rules ? c.rules.dayusd : null, reading: d.guard ? d.guard.reading : null }) };
  }
  // Start now's line once the host took it: a loop that does not run, Pause all projects (the machine's state: it leaves
  // the project's own state as it was), a paused or stopped project, the weekly-limit guard and the daily dollar limit
  // still stop the pick, so the line says which ones stop it now.
  function nowSaid(n) {
    const all = S.ctx.machineState() === 'paused' ? S.ctx.pausedSaid('paused', null, null) : null;
    const t = nowName(n), stop = S.d.loop === false ? `Conveyor's loop does not run for ${S.d.repo}.` : [all, pickState().why].filter(Boolean).join(' ');
    return stop ? `${t} does not start yet. ${stop} Then ${t} starts at the next pick.`
      : `${t} starts at the next pick, beyond the cap when no slot is free. The Board shows it in about a minute.`;
  }
  // The card's keys, its drag and Queue act on the card as the last draw gave it (card.item): the Board keeps a card's
  // node through a refresh (rows(), parts/board-rows.js).
  function moves(card, item, col) {
    const h = S.ctx.h, acts = h('div', 'board-moves');
    const t = `#${item.issue}`, now = () => (acts.closest('.bcard') || card).item || item;
    card.item = item;
    const { mine, ordered, heldWait } = movesOf(item, col);
    if (mine) acts.append(button('Queue', 'btn-quiet', 'release', `Queue ${t}: release it from your hold`, () => release(now())));
    if (col === 'queue' || heldWait) acts.append(button('Hold', 'btn-quiet', 'hold', `Hold ${t}`, () => hold(item)));
    if (ordered) {
      acts.append(button('Move up', 'btn-quiet', 'up', `Move ${t} up`, () => shift(item, -1)),
        button('Move down', 'btn-quiet', 'down', `Move ${t} down`, () => shift(item, 1)));
    }
    const open = S.dep === item.issue;
    const dep = button('Depends on…', 'btn-quiet', 'depends', `Set the issues ${t} depends on`, () => { S.dep = open ? null : item.issue; S.depText = ''; draw(); });
    dep.setAttribute('aria-expanded', String(open));
    // Start now and Depends on… have no drag in their place, so they are on the card at every width, not in the moves
    // (app.css shows .board-moves at phone width only).
    if (startable(item)) card.append(startNow(item));
    const own = h('div', 'board-acts');
    own.append(dep);
    card.append(own, acts);
    if (open) card.append(depForm(item));
    card.tabIndex = 0;
    card.setAttribute('aria-label', `${t} ${item.title || ''}: ${col === 'held' ? `held (${chipsOf(item).join(', ')})${mine ? '; the right arrow queues it' : heldWait ?'; the left arrow holds it' : ''}` : ordered ? 'queued; the up and down arrows move it, the left arrow holds it' : waiting(item) ? 'waits for another issue; the left arrow holds it' : 'queued; the left arrow holds it'}`);
    // Only a key on the card itself moves it: an arrow in a control on the card (a seat's select, a field) is that control's.
    card.addEventListener('keydown', (e) => {
      if (e.target !== card) return;
      const it = card.item || item, m = movesOf(it, col);
      const fn = col === 'held' ? (m.mine ? { ArrowRight: () => release(it) }[e.key] : m.heldWait ? { ArrowLeft: () => hold(it) }[e.key] : null)
        : m.ordered ? { ArrowUp: () => shift(it, -1), ArrowDown: () => shift(it, 1), ArrowLeft: () => hold(it) }[e.key]
          : { ArrowLeft: () => hold(it) }[e.key];
      if (!fn) return;
      e.preventDefault(); fn();
    });
    card.setAttribute('draggable', 'true');
    card.addEventListener('dragstart', (e) => {
      S.dragging = { item: card.item || item, col }; card.classList.add('dragging');
      if (e.dataTransfer) { e.dataTransfer.effectAllowed = 'move'; e.dataTransfer.setData('text/plain', String(item.issue)); }
    });
    card.addEventListener('dragend', () => { S.dragging = null; card.classList.remove('dragging'); elOf(PART).querySelectorAll('.over').forEach((x) => x.classList.remove('over')); });
  }
  // "Depends on…": the issue's Depends on: line on GitHub, written by the host (POST control depends). The owner types
  // or picks open issues of the project to add, or removes one its Depends on: lines name (×; another repository's
  // owner/repo#N is listed, with no ×). The card says at once what it
  // now waits on, until a snapshot begun at or after the answer shows it (render).
  function depForm(item) {
    const h = S.ctx.h, t = `#${item.issue}`, box = h('div', 'board-deps');
    // The numbers its own Depends on: lines name (open.issues dependsOn), not what it waits on: waitsFor adds the open
    // follow-ups of a dependency and leaves out a closed one, and the host removes only a number the lines name.
    const open = issues(S.d.open && S.d.open.issues), own = open.find((x) => x && x.issue === item.issue);
    const titles = new Map(open.filter((x) => x && x.title).map((x) => [x.issue, x.title]));
    issues(own && own.dependsOn).filter((n) => num(n) !== null).forEach((n) => {
      const one = h('span', 'board-dep');
      one.append(button(`× #${n}`, 'btn-quiet', 'dep-remove', `Remove #${n} from the issues ${t} depends on`, () => depend(item, 'remove', [n])),
        h('span', 'board-dep-title', titles.get(n) || 'not open'));
      box.append(one);
    });
    // Another repository's ("owner/repo#N"): named, with no ×: the host removes only a number of this project.
    issues(own && own.dependsOn).filter((n) => typeof n === 'string').forEach((n) => {
      const one = h('span', 'board-dep');
      one.append(h('span', 'board-dep-ref', n), h('span', 'board-dep-title', 'in another repository'));
      box.append(one);
    });
    const f = h('input', 'field');
    f.type = 'text'; f.dataset.act = 'dep-input'; f.placeholder = 'Issue numbers: 7, 9';
    f.setAttribute('aria-label', `Open issues ${t} depends on`);
    f.value = S.depText;
    f.addEventListener('input', () => { S.depText = f.value; });
    const add = () => {
      const ns = Array.from(new Set((S.depText.match(/\d+/g) || []).map(Number))).filter((n) => n > 0);
      if (!ns.length) { say(`Type the number of an open issue ${t} depends on.`); return; }
      if (ns.includes(item.issue)) { say(`${t} cannot depend on itself.`); return; }
      if (ns.length > DEPENDS_MAX) { say(`At most ${DEPENDS_MAX} issues at once.`); return; }
      depend(item, 'add', ns);
    };
    // The card's own keys (arrows move it) are not the field's.
    f.addEventListener('keydown', (e) => { e.stopPropagation(); if (e.key === 'Enter') { e.preventDefault(); add(); } });
    // The project's other open issues, to pick from.
    const others = issues(S.d.open && S.d.open.issues).filter((x) => num(x.issue) !== null && x.issue !== item.issue);
    if (others.length) {
      const dl = h('datalist');
      dl.id = `board-deps-${item.issue}`;
      others.forEach((x) => { const o = h('option'); o.value = String(x.issue); o.label = `#${x.issue} ${x.title || ''}`.trim(); dl.append(o); });
      f.setAttribute('list', dl.id);
      box.append(dl);
    }
    box.append(f, button('Add', 'btn-quiet', 'dep-add', `Add these issues to the ones ${t} depends on`, add), S.ctx.depPicked(f, open, item.issue));
    return box;
  }
  function depend(item, how, ns) {
    const t = ns.map((n) => `#${n}`).join(', ');
    send('depends', [String(item.issue), how].concat(ns.map(String)), (at) => {
      S.depSaid.set(item.issue, { text: how === 'add' ? `Now waits on ${t}.` : `No longer depends on ${t}.`, at, adds: how === 'add' });
      S.dep = null; S.depText = '';
    });
  }
  // A link that opens the Rules tab, where a rule that skips an issue is changed.
  function rulesLink() {
    const a = S.ctx.h('a', 'board-rules-link', 'Rules');
    a.href = '?tab=rules&view=rules';  // the Rules view (parts/rules-studio.js), whichever view was picked before
    a.dataset.act = 'rules-open';
    a.addEventListener('click', (e) => {
      if (e.button || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return;  // a new tab or window opens it as a link
      e.preventDefault();
      S.ctx.params({ view: 'rules' });
      S.ctx.setTab('rules', true);
    });
    return a;
  }
  // "Waiting on #12, #15": each issue a link to it, so the card it waits on is one click away; another
  // repository's ("owner/repo#7") is said as that, as text. Each one the snapshot gives a state for (waitsOn) says
  // why it does not move: "Waiting on #12 (held)". One that is an umbrella waits on its slices, and says so:
  // "Waiting on #12 (its slices #20, #21)".
  function waitingChip(ns, url, on) {
    const c = S.ctx.chip('Waiting on ', 'quiet'), words = c.lastChild;
    const state = (n) => {
      const um = slicesOf(issues(S.d.open && S.d.open.held).find((x) => x && x.issue === n));
      if (um.length) return ` (its slices ${um.map((x) => `#${x}`).join(', ')})`;
      const w = issues(on).find((x) => x && x.issue === n); return w && typeof w.state === 'string' && w.state ? ` (${w.state})` : '';
    };
    ns.forEach((n, i) => {
      if (i) words.append(', ');
      if (typeof n === 'string') { words.append(n); return; }
      // The card's own issue address, its number swapped: issueLink takes only a GitHub issue address, else plain text.
      words.append(S.ctx.issueLink({ issue: n, url: typeof url === 'string' ? url.replace(/\/\d+$/, `/${n}`) : null }), state(n));
    });
    c.dataset.reason = 'waits';
    return c;
  }
  // What a card held by more than the owner offers: removing the label that holds it (confirmed once), or why it is not
  // queued from here.
  function heldWhy(card, item) {
    const h = S.ctx.h, t = `#${item.issue}`, labels = labelsOf(item);
    if (S.unlabeled.has(item.issue)) { card.classList.add('is-pending'); card.append(h('p', 'board-from board-sent', 'Label removed: the issue goes into the queue in about a minute.')); return; }
    if (unlabelable(item)) {
      const what = `${labels.length === 1 ? 'the label' : 'the labels'} ${labels.join(', ')}`;
      const armed = S.armed === `unlabel:${item.issue}`;
      const b = button(armed ? `Click again: remove ${what} from ${t} on GitHub` : `Remove ${what} and queue it`, armed ? 'board-danger' : 'btn-quiet', 'unlabel',
        armed ? `Confirm: remove ${what} from ${t} on GitHub and queue it` : `Remove ${what} from ${t} and queue it`, () => {
          if (!armed) { arm(`unlabel:${item.issue}`); return; }
          S.armed = false;
          send('unlabel', [String(item.issue)].concat(labels), () => { S.unlabeled.add(item.issue); });
        });
      b.setAttribute('aria-pressed', String(armed));
      if (armed) b.dataset.armed = '';
      card.append(b);
    } else if (kinds(item).includes('standing')) {
      const r = issues(item.reasons).find((x) => x.kind === 'standing');
      card.append(h('p', 'board-why', `Skipped by a rule of Conveyor's own (${(r && r.rule) || 'not named'}): you cannot queue it from the Board.`));
    } else if (kinds(item).includes('rule')) {
      // The rule is changed in Rules: the link opens that tab.
      const p = h('p', 'board-why', 'Skipped by a rule: change it in ');
      p.append(rulesLink(), ' to queue it.');
      card.append(p);
    }
  }
  // ---- a card's own builder, reviewer and judge ----
  // Settings: the card's (or queued issue's) builder, reviewer and judge, each its own (the control record's cards,
  // `conveyor.sh control card`) or the project's (modelSettings); one of its own is marked. Opened, each seat has a
  // model (Project's, or one the pack allows the seat) and an effort (Project's, or one that model's CLI takes); Save
  // sends one POST control card a changed seat. Pick for me asks the project's judge (POST control card <issue> pick):
  // its settings and a reason each are shown, and change nothing until Apply sends them; Discard drops them.
  const SEATS = [['builder', 'Builder'], ['reviewer', 'Reviewer'], ['judge', 'Judge']];
  const ownSeats = (n) => { const c = ctl(), o = c && c.cards && typeof c.cards === 'object' ? c.cards[String(n)] : null; return o && typeof o === 'object' ? o : {}; };
  const projSeat = (k) => { const m = S.d.modelSettings, s = m && typeof m === 'object' ? m[k] : null; return s && typeof s === 'object' ? s : null; };
  // The efforts a model's CLI takes in the seat: the CLI that the pack lists the model under (allowed).
  function effortsOf(k, model) {
    const s = projSeat(k);
    if (!s || !model) return [];
    const bare = model.replace(/^opencode:/, '');
    const cli = Object.keys(s.allowed || {}).find((c) => issues(s.allowed[c]).includes(bare));
    const e = cli && s.clis && s.clis[cli] ? s.clis[cli].efforts : null;
    return issues(e).filter((x) => typeof x === 'string');
  }
  // The effort a card's own seat with no effort of its own runs at, as the engine works it out (cardfit, lib/control.sh):
  // the project's, else medium when the model's CLI does not take it; none when the CLI takes none (an OpenCode builder).
  function ownEffort(k, model, pe) {
    const e = effortsOf(k, model);
    return !pe || !e.length ? null : e.includes(pe) ? pe : 'medium';
  }
  const seatText = (x) => `${S.ctx.modelName(x.model)}${x.effort ? ` at ${x.effort}` : ''}`;
  // Who set a seat the card runs on (seats.run's by, from the snapshot's seatsof()), as its row says it.
  const SEATBY = { card: 'this card', judge: "Judge's pick", trial: 'trial', promoted: 'promoted' };
  // One list of the seats the card runs on: a row a seat, its name as a label, the model and effort, and who chose it
  // (the owner's, "this card", always wins; then the seat the rule set, seats.run: the Judge's pick, a trial or a
  // promoted seat; else the project's). Under the row, a callout holds the Judge's reason for the seat and what a limit
  // clamped (seats.builder and the rest: its pick's asked), and, when the card does not run on the Judge's seat, which
  // one the Judge chose. A failed pick, or the guard, says why the card runs on the project's seats in a callout under
  // the list. here: the card is of the project shown, so its own and the project's seats are known; a card of another
  // project shows only the seats the rule set.
  function seatList(item, here) {
    const h = S.ctx.h, own = here ? ownSeats(item.issue) : {}, s = item.seats && typeof item.seats === 'object' ? item.seats : null;
    const run = s && s.run && typeof s.run === 'object' ? s.run : {};
    const list = h('div', 'board-seats-line');
    SEATS.forEach(([k, name]) => list.append(seatRow(k, name, here, own, run, s)));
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
  function seatRun(k, here, own, run) {
    const p = here ? projSeat(k) : null, o = ownSeat(own[k], p);
    // On a card of the project shown, the owner's seat is the control record's as it is now (own), not the pick's
    // record of it: a seat the owner cleared since runs on the project's.
    const q = !o && run[k] && typeof run[k].model === 'string' && SEATBY[run[k].by] && !(here && run[k].by === 'card') ? run[k] : null;
    const x = o ? { model: o.model, effort: o.effort || ownEffort(k, o.model, p && p.effort) }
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
  function seatRow(k, name, here, own, run, s) {
    const h = S.ctx.h, { o, x, by } = seatRun(k, here, own, run);
    const row = h('div', o ? 'board-seat is-own' : 'board-seat');
    row.dataset.seat = k;
    const line = h('p', 'board-seat-line');
    line.append(h('span', 'board-seat-name', name),
      h('span', 'board-seat-model', x ? seatNamed(x) : here ? 'not set' : ''),
      h('span', 'board-seat-by', by ? SEATBY[by] : "project's"));
    row.append(line);
    const why = judgeWhy(s, k, x, by);
    if (why.length) row.append(seatCallout('judge', 'Why the Judge chose it', why));
    return row;
  }
  function seats(el, item) {
    const h = S.ctx.h, n = item.issue, own = ownSeats(n), t = `#${n}`;
    const box = h('div', 'board-seats');
    const line = seatList(item, true);
    const open = S.seats && S.seats.issue === n;
    const b = button('Settings', 'btn-quiet', 'seats', `The builder, reviewer and judge of ${t}`, () => {
      // base: the seats as the form opened, so Save sends only a seat changed in the form, not one that changed since
      // (an Apply while the form is open).
      const at = () => Object.fromEntries(SEATS.map(([k]) => [k, { model: own[k] ? own[k].model : '', effort: own[k] && own[k].effort ? own[k].effort : '' }]));
      S.seats = open ? null : { issue: n, repo: S.d.repo, draft: at(), base: at() };
      drawn();
    });
    b.setAttribute('aria-expanded', String(!!open));
    const pk = S.picks.get(n);
    const ask = button('Pick for me', 'btn-quiet', 'seats-pick', `Ask the project's judge to pick the settings of ${t}`, () => pick(item));
    ask.disabled = !!(pk && pk.busy);
    const acts = h('div', 'board-acts');
    acts.append(b, ask);
    box.append(line, acts);
    if (open) box.append(seatsForm(item));
    if (pk) box.append(picked(item, pk));
    el.append(box);
  }
  function seatsForm(item) {
    const h = S.ctx.h, n = item.issue, d = S.seats.draft, f = h('div', 'board-seats-form');
    const s = item.seats && typeof item.seats === 'object' ? item.seats : null, run = s && s.run && typeof s.run === 'object' ? s.run : {};
    SEATS.forEach(([k, name]) => {
      const p = projSeat(k), row = h('div', 'board-seat-row');
      // What the seat runs on with no seat of the card's own: the seat the rule set (the Judge's pick, a trial or a
      // promoted one: seats.run), else the project's (seatRun with no own seat).
      const { x, by } = seatRun(k, true, {}, run), whose = by ? `${SEATBY[by].charAt(0).toUpperCase()}${SEATBY[by].slice(1)}` : 'Project\'s';
      row.dataset.seat = k;
      const m = h('select', null), e = h('select', null), eff = h('label', 'board-seat-effort'), same = h('span', 'board-seat-same', by ? 'the effort it names' : 'the project\'s effort');
      m.dataset.act = `seat-model-${k}`; e.dataset.act = `seat-effort-${k}`;
      m.setAttribute('aria-label', `${name} model of #${n}`); e.setAttribute('aria-label', `${name} effort of #${n}`);
      const opt = (v, text) => { const o = h('option', null, text); o.value = v; return o; };
      m.append(opt('', `${whose}: ${x && x.model ? seatText(x) : 'not set'}`), ...issues(p && p.choices).map((c) => opt(c, S.ctx.modelName(c))));
      m.value = d[k].model;
      // A saved model no longer in the allowed list matches no option: show the project's. The seat is marked stale
      // until the model menu changes, so Save does not read this as an edit and clear the saved setting; the base keeps
      // the saved model, so a later explicit choice of Project's still clears it.
      if (m.selectedIndex < 0) { m.value = ''; d[k].model = ''; d[k].stale = true; }
      m.title = m.options[m.selectedIndex].textContent;
      const fill = () => {
        e.replaceChildren(opt('', 'Project\'s effort'), ...effortsOf(k, d[k].model).map((x) => opt(x, x)));
        // With the project's model there is no effort to pick: say so, in place of a greyed menu with no reason.
        eff.hidden = !d[k].model; same.hidden = !!d[k].model;
        if (!effortsOf(k, d[k].model).includes(d[k].effort)) d[k].effort = '';
        e.value = d[k].effort;
      };
      fill();
      m.addEventListener('change', () => { d[k].model = m.value; d[k].stale = false; m.title = m.options[m.selectedIndex].textContent; fill(); });
      e.addEventListener('change', () => { d[k].effort = e.value; });
      eff.append(h('span', 'board-label', 'Effort'), e);
      row.append(h('span', 'board-label', name), m, eff, same);
      f.append(row);
    });
    f.append(button('Save', 'btn-quiet', 'seats-save', `Save the settings of #${n}`, () => {
      const was = S.seats.base;
      const changes = SEATS.map(([k]) => k).filter((k) => !d[k].stale && (d[k].model !== was[k].model ||(d[k].model && d[k].effort !== was[k].effort)))
        .map((k) => (d[k].model ? [String(n), k, d[k].model].concat(d[k].effort ? [d[k].effort] : []) : [String(n), k, 'clear']));
      if (!changes.length) { say('Nothing changed.'); return; }
      sendAll(changes, S.seats.repo).then((ok) => { if (ok) { S.seats = null; drawn(); } });
    }));
    return f;
  }
  // One POST control card after another to the project the settings were opened or picked in (repo), each once the
  // one before it was done; stops at the first refused.
  const sendAll = (list, repo) => list.reduce((p, args) => p.then((ok) => ok && send('card', args, undefined, repo)), Promise.resolve(true));
  // Pick for me: one judge call on the build machine, which can take minutes; the rest of the Board stays usable.
  // Its answer is kept only while that project is still shown: a project switch drops every pick (render()).
  function pick(item) {
    const n = item.issue, repo = S.d.repo, ask = { busy: true, repo };
    S.picks.set(n, ask);
    drawn();
    const keep = (v) => { if (S.picks.get(n) === ask) S.picks.set(n, { ...v, repo }); };
    S.ctx.post('control', { action: 'card', args: [String(n), 'pick'], repo }).then((r) => r.text().then((t) => {
      const said = String(t).trim();
      let x = null;
      try { x = JSON.parse(said); } catch { x = null; }
      const ok = r.ok && x && typeof x === 'object' && SEATS.every(([k]) => x[k] && typeof x[k].model === 'string' && typeof x[k].why === 'string');
      keep(ok ? { data: x } : { error: r.ok ? 'the judge gave no settings that the Board can read' : (said ? S.ctx.refusal(said) : `the build machine answered ${r.status}`) });
    })).catch(() => { keep({ error: 'the build machine did not answer. Make sure that it is on. Then try again' }); })
      .then(() => { if (S.d && S.d.repo === repo) drawn(); });
  }
  function picked(item, pk) {
    const h = S.ctx.h, n = item.issue, box = h('div', 'board-seats-picked');
    box.setAttribute('role', 'status');
    if (pk.busy) { box.append(h('p', 'board-from', 'Asking the judge…')); return box; }
    if (pk.error) {
      box.append(h('p', 'board-from', `Not picked: ${pk.error}.`), button('Close', 'btn-quiet', 'seats-discard', 'Close this line', () => { S.picks.delete(n); drawn(); }));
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
      sendAll(SEATS.map(([k]) => [String(n), k, x[k].model].concat(x[k].effort ? [x[k].effort] : [])), pk.repo).then((ok) => { if (ok) { S.picks.delete(n); drawn(); } });
    }), button('Discard', 'btn-quiet', 'seats-discard', 'Discard the picked settings', () => { S.picks.delete(n); drawn(); }));
    box.append(acts);
    return box;
  }

  function card(col, item) {
    const h = S.ctx.h, ctx = S.ctx, el = h('li', 'bcard');
    el.dataset.col = col; el.dataset.issue = String(item.issue);
    const head = h('div', 'row-main');
    head.append(ctx.issueLink(item));
    el.append(head, h('p', 'board-title', item.title || 'untitled'));
    waitingCard(el, col, item);
    cardFoot(el, item);
    return el;
  }
  // The tag of a queued row of a kind whose lanes all hold a card while lending is off (the snapshot's queue.laneBusy,
  // lanebusy() in conveyor/pylib/snapshot/snapbelt.py): "Waits for Card 1 to Card 4", lanes in a row as a range, others
  // as a list. null for a kind not in it, and for an item of another shape (its lanes not a list of lane numbers).
  function laneWait(kind) {
    const b = typeof kind === 'string' ? issues(S.d && S.d.laneBusy).find((x) => x && typeof x === 'object' && x.kind === kind) : null;
    const ln = b ? issues(b.lanes) : [];
    if (!ln.length || !ln.every((n) => Number.isInteger(n) && n > 0)) return null;
    const run = ln.length > 1 && ln.every((n, i) => i === 0 || n === ln[i - 1] + 1);
    return `Waits for ${run ? `Card ${ln[0]} to Card ${ln[ln.length - 1]}` : ln.map((n) => `Card ${n}`).join(', ')}`;
  }
  // The tags of a card in Held or Queue: its priority, a follow-up, a retry, and why it is held or what it waits on.
  function cardTags(col, item) {
    const ctx = S.ctx, tags = ctx.h('div', 'board-tags');
    if (item.priority) tags.append(ctx.chip(item.priority, item.priority === 'P0' || item.priority === 'P1' ? 'warn' : 'quiet'));
    if (item.followup) tags.append(ctx.chip('Follow-up', 'info'));
    if (item.retried) tags.append(ctx.chip('Retried', 'quiet'));
    if (col === 'held') chipsOf(item).forEach((t, i) => {
      const r = issues(item.reasons)[i];
      const c = r.kind === 'waits' ? waitingChip(issues(r.waitsFor), item.url) : ctx.chip(t, r.kind === 'you' ? 'warn' : 'quiet');
      c.dataset.reason = r.kind; tags.append(c);
    });
    else if (waiting(item)) tags.append(waitingChip(item.waitsFor, item.url, item.waitsOn));
    else if (forced(item)) tags.append(ctx.chip(`Forced past ${item.waitsFor.map(ctx.depRef).join(', ')}`, 'warn'));
    // Pinned in the order and still in the record's held list (Order first keeps a hold it cannot release): the engine skips it until it is queued.
    const c = ctl() || {}, is = (n) => String(n) === String(item.issue);
    if (Array.isArray(c.order) && Array.isArray(c.held) && c.order.some(is) && c.held.some(is)) tags.append(ctx.chip('Pinned, still held', 'warn'));
    if (col === 'queue') queueTags(tags, item);
    return tags;
  }
  // The tags only a Queue row gets: why the belt does not take it yet.
  function queueTags(tags, item) {
    const ctx = S.ctx;
    // Every lane that takes its kind holds a card: it waits for one of them to end.
    const lw = waiting(item) ? null : laneWait(item.cardKind);
    if (lw) tags.append(ctx.chip(lw, 'quiet'));
    // The machine holds this card back (its cap, its load or its free memory): why, with the reading.
    if (typeof item.room === 'string' && item.room) tags.append(ctx.chip(item.room, 'warn'));
    // The release limit keeps it off the belt until that release is out or stopped (the snapshot's release: its version).
    if (typeof item.release === 'string' && item.release) tags.append(ctx.chip(`Waits for release ${item.release}`, 'warn'));
  }
  // A split issue (the rule Split large issues On), or a parent of GitHub sub-issues, is held as the umbrella of its
  // slices until each one lands or is already done on main: never built itself, so it has no Queue; each slice with its state.
  function sliceList(el, item) {
    const h = S.ctx.h, um = slicesOf(item);
    if (!um.length) return;
    el.append(h('p', 'board-from board-umbrella', `Split into ${um.map((x) => `#${x}`).join(', ')}; closes when they land`));
    const ul = h('ul', 'board-slices'), raw = unshaped();
    um.forEach((n) => {
      // A slice being built names its step, as the umbrella's part does (parts/board-push.js parents()).
      const st = sliceState(n, raw), li = h('li', 'board-slice', `#${n} ${st.state === 'building' ? `building: ${st.step}` : st.state}`);
      li.dataset.slice = String(n); li.dataset.state = st.state;
      ul.append(li);
    });
    el.append(ul);
  }
  // A card in Held or Queue (card).
  function waitingCard(el, col, item) {
    const h = S.ctx.h, tags = cardTags(col, item);
    if (tags.firstChild) el.append(tags);
    if (num(item.next) !== null) el.append(h('p', 'board-from', item.next === 1 ? 'Next in the queue' : `#${item.next} in the queue`));
    sliceList(el, item);
    if (S.released.has(item.issue) && waitsOf(item).length && !(ctl() && issues(ctl().held).includes(item.issue))) {
      const n = h('p', 'board-from', `Released from hold. Still waits on ${waitsOf(item).map((x) => `#${x}`).join(', ')}.`);
      n.setAttribute('role', 'status');
      el.append(n);
    }
    if (S.depSaid.has(item.issue)) {
      const n = h('p', 'board-from board-deps-said', S.depSaid.get(item.issue).text);
      n.setAttribute('role', 'status');
      el.append(n);
    }
    if (col === 'held') heldWhy(el, item);
    moves(el, item, col);
    if (col === 'held') changeView(el, item);
  }
  // A card the pick held again after someone changed its text since your release (the snapshot's open.held changed:
  // {by, before, now}, lib/snapshot.sh): Show the change shows the text you said yes to beside the text now. The issues
  // whose change is open stay so across redraws.
  const changeOpen = new Set();
  function changeView(el, item) {
    const h = S.ctx.h, c = item.changed;
    if (!c || typeof c !== 'object' || typeof c.by !== 'string' || !c.by) return;
    const open = changeOpen.has(item.issue);
    const b = button(open ? 'Hide the change' : 'Show the change', 'btn-quiet', 'show-change', `#${item.issue}: the text at your yes beside the text now`,
      () => { if (changeOpen.has(item.issue)) changeOpen.delete(item.issue); else changeOpen.add(item.issue); draw(); });
    b.setAttribute('aria-expanded', String(open));
    // Its own row, not the card's .board-moves: the stylesheet shows those only at phone width, where they stand in
    // for dragging; nothing stands in for this button, so it shows at every width.
    const acts = h('div', 'board-acts');
    acts.append(b);
    el.append(acts);
    if (!open) return;
    const before = typeof c.before === 'string' ? c.before : 'Not kept: the text at your yes was not saved', now = typeof c.now === 'string' ? c.now : '';
    const box = h('div', 'rules-change');
    // v2.html (html.ct: its ct-shell.css draws .diff-split) draws the mockup's side-by-side diff (sideDiff,
    // parts/app-format.js): each line beside its line, a changed line marked, and who edited it on the side Now.
    if (document.documentElement.classList.contains('ct')) box.append(S.ctx.text.sideDiff('At your yes', before, `Now (edited by @${c.by})`, now));
    else {
      // Each side one row a line, with Copy for its raw text (textRows): no raw text block.
      const side = (label, text) => { const p = h('div', 'rules-change-side'); p.append(h('p', 'reason', label), S.ctx.textRows(text, 'seen', 'Copy the text')); return p; };
      box.append(side('At your yes', before), side('Now', now));
    }
    el.append(box);
  }
  // What a card has under its own lines (card): its seats. A main-red fix card has no issue to keep settings by. A
  // card of another project is not set from here: its seats are in that project's record.
  function cardFoot(el, item) {
    const mine = typeof item.repo !== 'string' || !item.repo || item.repo === S.d.repo;
    if (mine && num(item.issue) !== null && item.issue > 0) seats(el, item);
  }

  // ---- a card's own lines on the rows of On the belt, Needs you and Landed today ----
  // The cards being built, in review, that need the owner or that landed today have no column here: their rows are in
  // Overview's On the belt, Needs you and Landed today, and each such row shows the card's own lines under it (foot):
  // its Done-when check, stalls and split, and its seats; a card on the belt also says when it let another card land
  // first ("Waiting behind #N") and when it took a slot beyond the cap. A card of the project shown that has an issue
  // and has not landed has Settings and Pick for me, so a blocked card's are set before its Retry (its Retry is still
  // in Needs you: its settings are no answer); a row its panel says has no buttons (acts false: a retried card, a push
  // that fails) and any other card show the seats the rule Pick settings gave it, with no buttons. A card that landed
  // (in Landed today, or on the belt for its push or the close of its issue) has no step left to set.
  // The card is read from this part (unshaped: building, review, needs, landed; first in the panel's own columns), by
  // its project and card id; a card this part does not list (another project's, or an older card of the day) shows
  // none of them, and with every project shown (the Board asks for a project) no card shows them: this part then holds
  // the last project picked. A belt row then shows only "Waiting behind #N" and the slot beyond the cap, from its own
  // snapshot. Every panel that shows them (its redraw, by its id) is drawn again with the Board when one
  // of them changes (drawn). A control in the lines keeps the keyboard focus through that draw, and the line that says
  // what a change did shows under the card's own lines (say, by where: the card's row in that panel).
  const footers = new Map();
  let late = false;  // a row asked for its lines before this part had its data, or while every project was shown
  const drawn = () => { draw(); footers.forEach((f) => f()); };
  const FOOT_COLS = ['building', 'review', 'needs', 'landed'];
  const OWN_COLS = { belt: ['building', 'review'], needs: ['needs'], landed: ['landed'] };
  const FOCUSABLE = 'a[href], button, input, textarea, select, summary';
  const sigOf = (x) => `${x.tagName}|${x.dataset.act || ''}|${x.dataset.seat || ''}`;
  const sameIn = (box, x) => Array.from(box.querySelectorAll(FOCUSABLE)).filter((y) => sigOf(y) === sigOf(x));
  // The focused control of the lines drawn before (was), as [it, the nth of its kind (tag, data-act, seat) there], or null.
  const focusIn = (was, a) => (was && a && a !== was && was.contains(a) ? [a, sameIn(was, a).indexOf(a)] : null);
  function foot(li, panel, c, redraw, acts = true, own = null) {
    if (typeof redraw === 'function') footers.set(panel, redraw);
    const was = li.querySelector(':scope > .board-foot'), focus = focusIn(was, li.ownerDocument.activeElement);
    if (was) was.remove();
    if (!S.d || S.ctx.picking()) {
      late = true;
      // This part holds no card of the row (no data yet, or every project shown): a belt row still says from its own
      // snapshot (c) that it let another land first or took a slot beyond the cap, drawn with its panel's ctx (own):
      // a page opened at every project has never drawn this part.
      const ctx = own || S.ctx;
      if (panel === 'belt' && ctx && c && typeof c === 'object') put(li, beltNote(ctx.h('div', 'board-foot'), c, ctx), focus);
      return;
    }
    const got = footItem(panel, c);
    if (!got) return;
    const { k, item, repo, landed } = got, box = S.ctx.h('div', 'board-foot'), where = `foot:${panel}:${repo}:${c.card}`;
    // An action in the lines says what it did here (say), not in the Board panel clicked last.
    ['click', 'input', 'change', 'keydown'].forEach((t) => box.addEventListener(t, () => { S.from = where; }, true));
    doneWhen(box, item); stalls(box, item); splitNote(box, item);
    if (k === 'building' || k === 'review') beltNote(box, item, S.ctx);
    const mine = repo === S.d.repo;
    if (acts && !landed && mine && num(item.issue) !== null && item.issue > 0) { seats(box, item); box.append(footNote(where)); } else seatsNote(box, item, mine);
    put(li, box, focus);
  }
  // The lines (box) under the row li, when there are any, with the keyboard focus back on the control it was on (focus).
  function put(li, box, focus) {
    if (!box.firstChild) return;
    li.append(box);
    const to = focus ? sameIn(box, focus[0])[focus[1]] : null;
    if (to) to.focus({ preventScroll: true });
  }
  // The card c of a row in panel, as this part lists it: {k: its column, first in the panel's own, item, repo, landed:
  // it landed (in landed, or on the belt for its push or the close of its issue)}, else null.
  function footItem(panel, c) {
    if (!c || typeof c.card !== 'string' || !c.card) return null;
    const raw = unshaped(), repoOf = (x) => (typeof x.repo === 'string' && x.repo ? x.repo : S.d.repo), repo = repoOf(c);
    const all = FOOT_COLS.flatMap((col) => issues(raw[col]).filter((x) => x.card === c.card && repoOf(x) === repo).map((x) => [col, x]));
    const own = OWN_COLS[panel] || [];
    const [k, item] = all.find(([col]) => own.includes(col)) || all[0] || [];
    if (!k) return null;
    return { k, item, repo, landed: all.some(([col, x]) => col === 'landed' || x.step === 'push' || x.step === 'issue') };
  }
  // The line under a card's seats that says what a change made there did (say, by where).
  function footNote(where) {
    const note = S.ctx.h('p', 'board-note'), s = S.said;
    note.setAttribute('aria-live', 'polite');
    note.dataset.where = where;
    if (s && s.where === where && s.text) note.append(s.undo ? S.ctx.undoLine(s.text, s.undo) : s.text);
    return note;
  }
  // A card on the belt that let another land first: "Waiting behind #N", or behind the other card's name when that card
  // has no issue (the snapshot's gaveWay is then its name: a code span for text in backticks), and what it does
  // meanwhile on hover and tap; a main-red fix the loop started with the cap reached, or a card Start now started: the
  // slot beyond the cap it takes, and why. Gives el back.
  function beltNote(el, item, ctx) {
    const h = ctx.h, named = typeof item.gaveWay === 'string' && item.gaveWay.trim() !== '';
    if (named || num(item.gaveWay) !== null) {
      const p = h('p', 'board-from board-gaveway'), span = h('span', null, 'Waiting behind ');
      if (named) window.DASH_APP.text.fill(span, item.gaveWay, null, new Set(), 'declined');
      else span.append(`#${item.gaveWay}`);
      p.append(ctx.tip(span,
        `It let ${named ? item.gaveWay.replace(/`/g, '') : `#${item.gaveWay}`} land first. While it waits, it ${item.gaveWayFixing ? 'fixes its failed tests' : 'fits its change onto main'}.`));
      el.append(p);
    }
    // Start now on a card with no issue: the mark names it by its card id, as `control now <card id>` took it.
    const byId = item.beyond === 'control now' && !(num(item.issue) > 0) && typeof item.card === 'string' && item.card ? ` ${item.card}` : '';
    if (typeof item.beyond === 'string' && item.beyond) el.append(ctx.chip(`beyond the cap: ${item.beyond}${byId}`, 'warn'));
    return el;
  }
  // After each draw of this part: when what the rows' lines are drawn from changed (a card's check, step or time, its
  // stalls, split or seats, the control record's seats, the project's models, the project shown), or a row asked
  // before this part had its data, the panels that show them are drawn again, once the page's draw is done: their
  // own part can stay as it was while this one changes.
  let seen = null;
  function footChanged() {
    const raw = unshaped(), c = ctl();
    const now = JSON.stringify([S.d.repo, c && c.cards, S.d.modelSettings, FOOT_COLS.map((k) => issues(raw[k]).map((x) =>
      [x.repo, x.card, x.issue, x.waiting, x.doneWhen, x.step, x.stepAt, x.time, x.stalls, x.split, x.seats, x.gaveWay, x.gaveWayFixing, x.beyond]))]);
    if (now === seen && !late) return;
    seen = now; late = false;
    if (footers.size) Promise.resolve().then(() => footers.forEach((f) => f()));
  }
  // A card's last Done-when check (the engine's, of its session's reply: doneWhen {items, met, failed}): how many of the
  // issue's Done-when items are met, and, opened, each failed one and each item with its text, the builder's D<n> line
  // and the reviewer's answer where there is one. The items are not in the snapshot: they are read from the page
  // server (GET donewhen: `conveyor.sh history donewhen <card>` on the build machine) each time the owner opens the
  // line, and again while it is open when the card's check or step changes (its stamp: a review's answer leaves the
  // check's count as it was, but moves the card's step). The summary keeps the focus across the draw (data-act).
  // The line stays open by card, not by panel: a card that moves (On the belt to Landed today) keeps it open, and each
  // stamp is read and kept on its own. A card with no check shows nothing.
  function doneWhen(el, item) {
    const h = S.ctx.h, d = item.doneWhen;
    if (!d || typeof d !== 'object' || num(d.items) === null) return;
    const failed = issues(d.failed).filter((x) => typeof x === 'string'), line = `Done when: ${num(d.met) ?? 0} of ${d.items} met`;
    const card = typeof item.card === 'string' && item.card ? item.card : null;
    if (!failed.length && !card) { el.append(h('p', 'board-from board-donewhen', line)); return; }
    const det = h('details', 'board-donewhen');
    const sum = h('summary', null, failed.length ? `${line}, ${failed.length} failed` : line);
    sum.dataset.act = 'donewhen';
    det.append(sum);
    if (failed.length) {
      const ul = h('ul', 'board-donewhen-list');
      const T = window.DASH_APP.text, known = new Set(failed.flatMap(T.pathsIn));
      failed.forEach((x) => ul.append(T.fill(h('li', null), x, S.d.repoUrl, known, 'dw')));
      det.append(ul);
    }
    if (card) {
      const stamp = JSON.stringify([d, item.step, item.stepAt, item.time]), got = S.dw.get(JSON.stringify([card, stamp])), at = card;
      det.open = S.dwOpen.has(at);
      det.addEventListener('toggle', () => {
        if (det.open === S.dwOpen.has(at)) return;  // the draw's own open, not the owner's
        if (det.open) S.dwOpen.add(at); else S.dwOpen.delete(at);
        if (det.open) readDoneWhen(item, stamp, true);
        relength();
      });
      // An open line of a card with a newer check reads its items again, after this draw.
      if (det.open && !got) Promise.resolve().then(() => readDoneWhen(item, stamp));
      if (got && got.data) det.append(dwItems(got.data, failed));
      else if (got && got.error) det.append(h('p', 'board-from', `The items did not come: ${got.error}`));
      else if (got && got.busy) det.append(h('p', 'board-from', 'Reading the items…'));
    }
    el.append(det);
  }
  // again: the owner opened the line, so it is read even when this check's items were read before.
  function readDoneWhen(item, stamp, again) {
    const card = item.card, repo = typeof item.repo === 'string' && item.repo ? item.repo : S.d.repo, k = JSON.stringify([card, stamp]), was = S.dw.get(k);
    if (typeof repo !== 'string' || (was && (was.busy || (was.data && !again)))) return;
    const o = { busy: true, data: null, error: null };
    S.dw.set(k, o);
    drawn();
    window.fetch(`donewhen?repo=${encodeURIComponent(repo)}&card=${encodeURIComponent(card)}`)
      .then((r) => (r.ok ? r.json() : r.text().then((t) => Promise.reject(new Error(String(t).trim() || `the server answered ${r.status}`)))))
      .then((x) => { if (x && typeof x === 'object' && Array.isArray(x.items)) o.data = x; else o.error = 'the answer did not read'; },
        (e) => { o.error = e && e.message ? e.message : 'no answer'; })
      .then(() => { o.busy = false; if (S.dw.get(k) === o) drawn(); });
  }
  // Each item of a card's check as its own block (.dw-item, a .why-block): a `D<n>` chip and the item's text, then a
  // Builder row and, when the review gave one, a Reviewer row, each text drawn by the shared fill (code spans, a
  // sentence a line, file links). The builder's leading `D<n> met:` or `D<n> not met:` (in the form the engine's check
  // reads it, DONEWHEN in lib/donewhen.sh: a tag such as `[likely]` may stand before the colon, and stays in the text,
  // where fill draws it as its chip, after the pill) is a pill (Met, Not met). The block's rule is the check's result: dw-warn for an item the check failed (a line of
  // failed, the card's doneWhen.failed, that starts `D<n>:`) or the builder did not meet, dw-ok for one met, dw-none
  // with no such line. The reviewer's "holds" is the pill Evidence holds.
  function dwItems(data, failed) {
    const h = S.ctx.h, T = window.DASH_APP.text, list = issues(data.items).filter((x) => x && typeof x === 'object' && num(x.n) !== null);
    if (!list.length) return h('p', 'board-from', 'No item of this check is on record.');
    const str = (s) => (typeof s === 'string' ? s : ''), known = new Set(list.flatMap((x) => [x.text, x.builder, x.reviewer].flatMap(T.pathsIn)));
    const text = (s) => T.fill(h('div', 'dw-text'), s, S.d.repoUrl, known, 'dw');
    const row = T.dwRow;
    const ul = h('ul', 'board-donewhen-items');
    list.forEach((x) => {
      const said = str(x.builder), m = new RegExp(`^\\s*(?:[-*+]\\s+)?\`?D${x.n}\`?\\s+(met|not met)\\s*(\\[[^\\]]*\\]\\s*)?:\\s*`, 'i').exec(said);
      const met = m && m[1].toLowerCase() === 'met', bad = failed.some((f) => f.startsWith(`D${x.n}:`));
      const li = h('li', `why-block dw-item ${m ? (met && !bad ? 'dw-ok' : 'dw-warn') : 'dw-none'}`), head = h('div', 'dw-head');
      head.append(h('span', 'chip chip-quiet', `D${x.n}`), text(str(x.text)));
      const builder = said ? text(m ? `${m[2] ? `${m[2].trim()} ` : ''}${said.slice(m[0].length)}` : said) : h('div', 'dw-text board-from', `no D${x.n} line`);
      if (m) builder.prepend(S.ctx.chip(met ? 'Met' : 'Not met', met ? 'ok' : 'warn'));
      li.append(head, row('Builder', builder));
      const rv = str(x.reviewer);
      if (rv === 'holds') { const ok = h('div', 'dw-text'); ok.append(S.ctx.chip('Evidence holds', 'ok')); li.append(row('Reviewer', ok)); }
      else if (rv) li.append(row('Reviewer', text(rv)));
      ul.append(li);
    });
    return ul;
  }
  // How many times a build, fix or review of the card made no progress and the engine ended it (stalls). None shows nothing.
  function stalls(el, item) {
    const n = num(item.stalls);
    if (n) el.append(S.ctx.h('p', 'board-from board-stalls', `Stalled ${n === 1 ? 'once' : `${n} times`}: ended for no progress`));
  }
  // What the rule Split large issues made of the card's issue (split {result, slices, filed, cards}): with the rule On,
  // the follow-ups it was split into (issues filed, or cards with no issue under Split parts); in shadow, how many
  // slices the judge would have made. A kept issue shows nothing.
  function splitNote(el, item) {
    const s = item.split, n = num(s && s.slices);
    if (!s || s.result !== 'split') return;
    const f = issues(s.filed).filter((x) => num(x) !== null).map((x) => `#${x}`);
    const parts = f.length ? f : issues(s.cards).filter((x) => typeof x === 'string' && x);
    el.append(S.ctx.h('p', 'board-from board-split', parts.length ? `Split into ${parts.join(', ')}` : `Would have split into ${n}`));
  }
  // A card with no Settings (a landed one, or one of another project) that the rule Pick settings picked (seats, from
  // pickjudge(), lib/modelpick.sh) shows the same list of its seats (seatList(), above), with no buttons. A card the
  // rule did not pick shows nothing.
  function seatsNote(el, item, here) {
    if (!item.seats || typeof item.seats !== 'object') return;
    const box = S.ctx.h('div', 'board-seats');
    box.append(seatList(item, here));
    el.append(box);
  }
  window.DASH_APP.part('board-cards', function (shared) {
    ({ S, DEPENDS_MAX, num, issues, ctl, waiting, forced, waitsOf, kinds, waitsOnly, labelsOf,
      unlabelable, PART, elOf, relength, say, send, hold, release, shift, button, arm, slicesOf, sliceState, unshaped,
      draw, guarded, sorted } = shared);
    return { chipsOf, rulesLink, card, foot, footChanged, footNote, pickState, nowSaid, startOn, laneWait, seatsNote };
  });
})();
