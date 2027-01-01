// SPDX-License-Identifier: Apache-2.0
// What the rules produce (Queue forecast) and the open issues' rows and filters (All open issues). Part of
// panels/rules.js, which asks for it by name (DASH_APP.use) and gives it what it uses; boot.js loads it before the panels.
(() => {
  'use strict';
  // What this part uses of panels/rules.js, set when rules.js asks for the part (DASH_APP.part, at the end).
  let RELEASE_MAX, DEPENDS_MAX, PART, S, num, list, ctl, plural, prio, isArea, areaName, depKnown, why,
    moveOf, moveNote, keptPhrase, say, run, send, guarded, button, IFILTERS, draw, relength;
  const ORDER_MAX = 500;  // the issues one order takes (dashboard_server.py)

  // ---- right: what the rules produce, as the snapshot says ----
  function stat(key, value, label, sub) {
    const h = S.ctx.h, el = h('div', 'rules-stat');
    el.dataset.figure = key;
    el.append(h('span', 'board-from', label), h('span', 'rules-big', value), h('span', 'board-from', sub));
    return el;
  }
  // A released issue takes the place pick gives it (as the Board's): follow-ups first, then priority, then the older.
  const rank = (x) => [x.followup ? 0 : 1, prio(x), typeof x.created === 'string' && x.created ? x.created : '~', num(x.issue) ?? Infinity];
  const ahead = (a, b) => { const p = rank(a), q = rank(b); for (let i = 0; i < p.length; i++) if (p[i] !== q[i]) return p[i] < q[i]; return false; };
  // The issues that wait on another card and nothing else: no hold, no label, no rule. One forced past its wait
  // (`control force`) is queued, not waiting.
  function waiters() {
    const d = S.d, c = ctl(), mine = new Set(c ? list(c.held) : []);
    const other = new Map(list(d.open && d.open.held).map((x) => [x.issue, list(x.reasons).some((r) => r && r.kind !== 'waits')]));
    const skipped = new Set(list(d.skipped).map((x) => x.issue));
    return list(d.waits).filter((x) => list(x.waitsFor).length && x.forced !== true && !mine.has(x.issue) && !skipped.has(x.issue) && !other.get(x.issue));
  }
  // A line under a row that can hold a rule's own text (a skip reason that quotes a Depends on: line): through the
  // shared text parts, so its text in backticks is a code span.
  const fromText = (t) => window.DASH_APP.text.fill(S.ctx.h('span', 'board-from'), t, null, new Set(), 'notes');
  // Every issue that waits on another card, also one held or skipped as well, each with what else keeps it (also: null
  // when nothing does). The waiting list and its count show these; Builds next and Queue anyway only the waiters.
  function waitingAll() {
    const d = S.d, c = ctl(), mine = new Set(c ? list(c.held) : []);
    const skip = new Map(list(d.skipped).map((x) => [x.issue, x.rule]));
    const manual = new Set(list(c?.handHeld));
    const origins = new Map(list(d.open?.held).map((x) => [x.issue, list(x.reasons).find((r) => r?.kind === 'you')]));
    const held = new Map(list(d.open && d.open.held).map((x) => [x.issue, list(x.reasons).find((r) => r && r.kind !== 'waits' && r.kind !== 'you')]));
    const also = (x) => {
      if (held.get(x.issue)?.kind === 'split') return 'also held by its split';
      if (mine.has(x.issue)) {
        const { holdTitles, holdOrigin } = window.DASH_REASONS;
        return `also ${holdTitles[holdOrigin(origins.get(x.issue), manual.has(x.issue))].toLowerCase()}`;
      }
      if (skip.has(x.issue)) return `also skipped: ${why(skip.get(x.issue))}`;
      const R = window.DASH_REASONS, r = held.get(x.issue);
      if (!r) return null;
      if (r.kind === 'label') return `also held by the label ${r.label}`;
      if (R.isNamedRule(r)) return r.kind === 'standing' ? 'also skipped by a standing rule' : `also skipped: ${why(r.rule)}`;
      if (r.kind === 'approve') return 'also waits for your yes before its build';
      if (r.kind === 'card') {
        const open = R.landedOpenCount(null, r);
        return open !== null ? `also ${R.landedOpenText(open).toLowerCase()}` : 'also held by its card';
      }
      if (r.kind === 'parent') return 'also waits for its parent card to land';
      return 'also held: reason not known';
    };
    return list(d.waits).filter((x) => list(x.waitsFor).length && x.forced !== true).map((x) => ({ x, also: also(x) }));
  }
  // The cards with no GitHub issue that wait to be picked (the snapshot's queue.cards, in record order; nextUp() puts
  // the pinned ones first);
  // none when their record was not read (produce() says so). Each is held, skipped by a rule, waiting on another card,
  // waiting for a release or ready. Ready is Queue's rule (DASH_FOLLOWUPS.ready, parts/app-followups.js), not held.
  const cards = () => list(S.d.cards);
  const heldCards = () => cards().filter((x) => x.held);
  const skippedCards = () => cards().filter((x) => x.rule);
  const waitingCards = () => cards().filter((x) => list(x.waitsFor).length);
  const readyCards = () => cards().filter((x) => !x.held && window.DASH_FOLLOWUPS.ready(x));
  const NEXT_ROWS = 5;  // the rows of Builds next; a longer run of these cards is one row
  // One card's row (cls), named by its kind, with what follows its title. A review follow-up's title is its finding,
  // so it is drawn as one: text in backticks as a code span.
  function cardRow(cls, x, ...more) {
    const h = S.ctx.h, li = h('li', cls), T = window.DASH_APP.text, title = x.title || 'untitled';
    li.dataset.card = String(x.card);
    li.append(S.ctx.issueLink({ name: x.kind }), T.fill(h('span', 'board-title'), title, S.d.repoUrl, new Set(T.pathsIn(title)), 'declined'), ...more);
    return li;
  }
  // The rows of a list's cards: a long run folds to one row with its count, which opens to every one.
  function folded(where, xs, row) {
    if (xs.length <= NEXT_ROWS) return xs.map(row);
    const h = S.ctx.h, li = h('li', 'rules-cards'), key = `cards:${where}`, open = S.open.has(key);
    const tog = h('button', 'rules-group-toggle');
    tog.type = 'button'; tog.dataset.act = `cards-${where}`;
    tog.setAttribute('aria-expanded', String(open));
    const words = `Cards with no ${window.DASH_TRACKER.issuePhrase(S.d?.repo)}`;
    tog.append(h('span', 'rules-caret', open ? '▾' : '▸'), h('span', 'rules-group-name', words), h('span', 'rules-group-count', String(xs.length)));
    tog.addEventListener('click', () => { if (open) S.open.delete(key); else S.open.add(key); draw(); relength(); });
    li.append(tog);
    if (open) {
      const ul = h('ul', 'rules-held-list');
      ul.setAttribute('aria-label', words);
      ul.append(...xs.map(row));
      li.append(ul);
    }
    return [li];
  }
  // Where an issue a card waits on is: its step on the belt (landed, while its push or close is still to come), blocked,
  // queued, waiting itself, held, else open.
  const STEPS = { brief: 'getting ready', build: 'building', review: 'in review', fix: 'fixing', lint: 'lint', fit: 'checking that the change still fits main', tests: 'testing', landing: 'landing',
    waiting: 'waiting on a card', push: 'pushing', issue: 'closing the issue' };
  function where(n) {
    const d = S.d, has = (l) => list(l).some((x) => x && x.issue === n);
    const b = list(d.beltSteps).find((x) => x && x.issue === n);
    if (b) return b.landed ? 'landed' : STEPS[b.step] || 'on the belt';
    if (has(d.blocked)) return 'blocked';
    if (has(d.queue)) return 'queued';
    if (has(d.waits)) return 'waiting';
    const o = list(d.open && d.open.held).find((x) => x && x.issue === n);
    if (o && list(o.reasons).some((r) => r && r.kind === 'card' && r.step === 'landed')) return 'landed';
    if (o || has(d.held)) return 'held';
    return 'open';
  }
  const ns = (l) => l.map(S.ctx.depRef);
  const joined = (l) => (l.length < 2 ? l.join('') : `${l.slice(0, -1).join(', ')} and ${l[l.length - 1]}`);
  // Queue anyway: on a second click (it costs a build that may be wasted), that one card may be picked while the
  // issues it waits on are open.
  function force(x) {
    const deps = ns(list(x.waitsFor));
    return guarded(`force:${x.issue}`, 'spend','Queue anyway', `Click again: build #${x.issue} before ${joined(deps)} ${deps.length === 1 ? 'lands' : 'land'}`,
      'force', `Queue #${x.issue} before the issues it waits on land`, () => send('force', [String(x.issue)]));
  }
  // Keep a separate inline draft on each waiting issue until the host writes its Depends on line.
  function depControls(li, x, opened, titles) {
    const h = S.ctx.h, t = `#${x.issue}`, box = h('span', 'rules-deps');
    // The numbers its own Depends on: lines name (open.issues dependsOn), not waitsFor: that adds the open follow-ups
    // of a dependency and leaves out a closed one, and the host removes only a number the lines name.
    const own = opened.find((y) => y && y.issue === x.issue);
    list(own && own.dependsOn).filter((n) => num(n) !== null).forEach((n) => {
      const one = h('span', 'board-dep');
      one.append(button(`× #${n}`, 'btn-quiet', 'dep-remove', `Remove #${n} from the issues ${t} depends on`, () => send('depends', [String(x.issue), 'remove', String(n)])),
        h('span', 'board-dep-title', titles.get(n) || 'not open'));
      box.append(one);
    });
    // Another repository's ("owner/repo#N"): named, with no ×: the host removes only a number of this project.
    list(own && own.dependsOn).filter((n) => typeof n === 'string').forEach((n) => {
      const one = h('span', 'board-dep');
      one.append(h('span', 'board-dep-ref', n), h('span', 'board-dep-title', 'in another repository'));
      box.append(one);
    });
    const f = h('input', 'field'), drafts = S.depDrafts;
    f.type = 'text';
    f.dataset.act = 'dep-input';
    f.placeholder = '+ Add dep #';
    f.setAttribute('aria-label', `Open issues ${t} depends on`);
    f.setAttribute('list', 'forecast-dependencies');
    f.value = drafts.get(x.issue) || '';
    f.addEventListener('input', () => { drafts.set(x.issue, f.value); });
    const add = () => {
      const typed = f.value, ns = window.DASH_APP.depNumbers(typed);
      if (!ns.length) { say(`Type the number of an open issue ${t} depends on.`); return; }
      if (ns.includes(x.issue)) { say(`${t} cannot depend on itself.`); return; }
      if (ns.length > DEPENDS_MAX) { say(`At most ${DEPENDS_MAX} issues at once.`); return; }
      send('depends', [String(x.issue), 'add'].concat(ns.map(String)), () => {
        if (drafts.get(x.issue) === typed) drafts.delete(x.issue);
      });
    };
    f.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); add(); } });
    box.append(f, button('Add', 'btn-quiet', 'dep-add', `Add these issues to the ones ${t} depends on`, add), S.ctx.depPicked(f, opened, x.issue));
    li.append(box);
  }
  // The waiting list: each waiting card with the issues it waits on and where each is, and what else holds or skips
  // it; with the guard off, Queue anyway on one nothing else keeps; and its dependencies, set here (depControls).
  function waitList(w) {
    const h = S.ctx.h, ul = h('ul', 'rules-waits'), c = ctl(), anyway = depKnown() && c.depGuard === false;
    ul.id = 'rules-waits';
    ul.setAttribute('aria-label', 'Waiting on another card');
    // What a card or an issue waits on: an issue of this project and where it is, an issue of another repository
    // (owner/repo#N, repo #N), or a card, by its id (an issue's `Depends on: <card id>` line names one too).
    const dep = (n) => (typeof n !== 'number' ? (n.includes('#') ? `${n} (another repository)` : `card ${n}`) : `#${n} (${where(n)})`);
    const opened = list(S.d.open?.issues), titles = new Map(opened.filter((y) => y && num(y.issue) !== null).map((y) => [y.issue, y.title]));
    const options = h('datalist');
    options.id = 'forecast-dependencies';
    titles.forEach((title, issue) => {
      const option = h('option');
      option.value = String(issue);
      option.label = `#${issue} ${title || ''}`.trim();
      options.append(option);
    });
    w.forEach(({ x, also }, i) => {
      const li = h('li', 'rules-wait');
      li.dataset.issue = String(x.issue);
      li.append(S.ctx.issueLink(x), h('span', 'board-title', x.title || 'untitled'),
        h('span', 'board-from', `waits on ${list(x.waitsFor).map(dep).join(', ')}`));
      if (also) li.append(fromText(also));
      else if (anyway) li.append(force(x));
      if (!i) li.append(options);
      depControls(li, x, opened, titles);
      ul.append(li);
    });
    // A card with no GitHub issue waits on issues, or on a card that has none, which it names by its id. A review
    // follow-up whose parent's Depends on: lines cannot be read waits on those lines (fromParent.unread), not on the
    // parent, which can be closed.
    const on = (x) => (n) => (x.fromParent && x.fromParent.unread === true && x.fromParent.parent === n
      ? `the Depends on: lines of #${n}, which Conveyor cannot read` : dep(n));
    ul.append(...folded('waiting', waitingCards(), (x) => cardRow('rules-wait', x,
      h('span', 'board-from', `waits on ${x.waitsFor.map(on(x)).join(', ')}`),
      ...list(x.dependsOn).map((id) => button(`× ${id}`, 'btn-quiet', 'dep-remove',
        `Remove ${id} from the cards ${x.card} depends on`, () => send('depends', [x.card, 'remove', id]))),
      ...(x.held ? [h('span', 'board-from', 'also held')] : []),
      ...(x.rule ? [fromText(`also skipped: ${why(x.rule)}`)] : []))));
    return ul;
  }
  function produce(all) {
    const h = S.ctx.h, d = S.d, f = d.forecast && typeof d.forecast === 'object' ? d.forecast : null, el = h('section', 'rules-side rules-produce');
    if (S.ctl) el.append(h('p', 'board-from', 'Changed here: this side shows it in about a minute.'));
    const unread = Array.isArray(d.cards) ? [] : [h('p', 'warn-note', `Conveyor could not read the cards with no ${window.DASH_TRACKER.issuePhrase(d.repo)}.`)];
    if (d.queue === null || d.queue === undefined) {
      el.append(h('p', 'warn-note', window.DASH_TRACKER.engineSaid(d.issuesError, d.repo) || `${window.DASH_TRACKER.trackerSubject(d.repo)} did not list the open issues.`), ...unread);
      if (cards().length) cardsAlone(el);
      return el;
    }
    const open = openIssues(), q = list(d.queue), sk = skippedIssues(open), w = waiters(), wa = waitingAll();
    const waiting = new Set(wa.map(({ x }) => x.issue));
    for (const id of S.depDrafts.keys()) if (!waiting.has(id)) S.depDrafts.delete(id);
    el.append(produceStats(all, q, sk, wa), ...unread);
    const split = h('div', 'queue-forecast'), plan = h('section'), limits = h('section'), skipped = h('section');
    nextUp(plan, q, w, open);
    forecastLines(el, f, q, plan);
    split.append(plan);
    if (S.waitsOpen && (wa.length || waitingCards().length)) {
      limits.append(h('h4', 'board-label', `Waiting on another card (${wa.length + waitingCards().length})`), waitList(wa));
    }
    if (limits.childElementCount) split.append(limits);
    skippedList(skipped, sk);
    if (skipped.childElementCount) split.append(skipped);
    el.append(split);
    return el;
  }
  // The issues skipped by a rule as All open issues shows them (openIssues(), state rule: a rule or standing rule that
  // names a rule), each with its rule; the snapshot's skipped list (only the issues pick would take but for the record)
  // when the open issues are not listed.
  function skippedIssues(all) {
    const sk = list(S.d.skipped);
    if (!all) return sk;
    const ruleName = S.ctx.text.ruleName;
    const rule = new Map(sk.map((x) => [x.issue, x.rule]));
    list(S.d.open.held).forEach((x) => {
      const r = list(x.reasons).find((y) => window.DASH_REASONS.isNamedRule(y, ruleName));
      if (r && !rule.has(x.issue)) rule.set(x.issue, r.rule);
    });
    return all.filter((x) => x.state === 'rule').map((x) => Object.assign({}, x, { rule: rule.get(x.issue) ?? null }));
  }
  // With the open issues not listed: what the cards with no GitHub issue alone give.
  function cardsAlone(el) {
    el.append(S.ctx.h('p', 'board-from', `The counts and lists here show only the cards with no ${window.DASH_TRACKER.issuePhrase(S.d?.repo)}.`), produceStats([], [], [], []));
    if (S.waitsOpen && waitingCards().length) el.append(waitList([]));
    if (readyCards().length) nextUp(el, [], []);
    skippedList(el, []);
  }
  // The counts of Queue forecast: ready (q), waiting on another card (wa), held (all) and skipped (sk), each
  // with the cards with no GitHub issue that are so.
  function produceStats(all, q, sk, wa) {
    const h = S.ctx.h, stats = h('div', 'rules-stats'), waiting = wa.length + waitingCards().length;
    const ready = q.length + readyCards().length;
    // The waiting count opens the list of the waiting cards.
    const ws = h('button', 'rules-stat rules-stat-open');
    ws.type = 'button'; ws.dataset.figure = 'waiting'; ws.dataset.act = 'waits-open';
    ws.setAttribute('aria-expanded', String(S.waitsOpen));
    // Only while the list is drawn (produce(), cardsAlone()): else the id names nothing in the page.
    if (S.waitsOpen && waiting) ws.setAttribute('aria-controls', 'rules-waits');
    const TR = window.DASH_TRACKER, ip = TR.issuePhrase(S.d?.repo), ips = TR.issuePhrase(S.d?.repo, null, true);
    const counts = (n, total) => plural(n, ip, ips) + (total > n ? ` · ${plural(total - n, 'card', 'cards')} with no ${ip}` : '');
    ws.append(h('span', 'board-from', 'Waiting on another card'), h('span', 'rules-big', String(waiting)), h('span', 'board-from', counts(wa.length, waiting)));
    ws.disabled = !waiting;
    ws.addEventListener('click', () => { S.waitsOpen = !S.waitsOpen; draw(); });
    const held = all.length + heldCards().length, skipped = sk.length + skippedCards().length;
    stats.append(stat('ready', String(ready), 'Ready to build', counts(q.length, ready)),
      stat('held', String(held), 'Held', counts(all.length, held)), ws,
      stat('skipped', String(skipped), 'Skipped by rules', counts(sk.length, skipped)));
    return stats;
  }
  // An issue's place in the pins (order), Infinity when it has none.
  const pinOf = (order) => (i) => { const k = order.indexOf(i); return k < 0 ? Infinity : k; };
  // Fold adjacent cards without changing the snapshot order. The next issue names each fold.
  function nextPlan(next, cards, order) {
    const plan = [];
    let group = [];
    for (const x of window.DASH_FOLLOWUPS.pickRows(next, cards, [], order)) {
      if (x.issue === undefined) group.push(x);
      else {
        if (group.length) plan.push({ cards: group, where: `next-${x.issue}` });
        group = [];
        plan.push({ issue: x });
      }
    }
    if (group.length) plan.push({ cards: group, where: 'next' });
    return plan;
  }
  window.DASH_PRODUCE_RULES = { nextPlan };
  // Builds next: the queue (q) in its order, with each issue that waits on another card (w) and the ready cards with no
  // GitHub issue, where pick would take them. A card that cannot start has no row: pick passes it over, and its row
  // would push the issue picked next out of the list (the waiting list shows what it waits on).
  function nextUp(el, q, w, open) {
    const h = S.ctx.h;
    const order = list((ctl() || {}).order);
    const next = q.slice(), pin = pinOf(order);
    // A pinned issue goes where its pin puts it (before each later pin and every unpinned issue); an unpinned one goes
    // among the unpinned by pick's rank.
    const before = (x, y) => { const a = pin(x.issue), b = pin(y.issue); return a !== b ? a < b : a === Infinity && ahead(x, y); };
    w.forEach((x) => { const at = next.findIndex((y) => before(x, y)); next.splice(at < 0 ? next.length : at, 0, x); });
    const byId = new Map(list(open).map((x) => [x.issue, x])), rows = [], shown = [];
    for (const p of nextPlan(next, readyCards(), order)) {
      if (rows.length >= NEXT_ROWS) break;
      if (p.cards) rows.push(...folded(p.where, p.cards, (x) => cardRow('rules-next', x, waitMarks(x))));
      else {
        const match = byId.get(p.issue.issue);
        if (match) shown.push(match);
        rows.push(nextRow(p.issue, match));
      }
    }
    el.append(h('h4', 'board-label', 'Builds next, in this order'));
    if (shown.length) el.append(issueActs(shown, shown, true));
    if (rows.length) {
      const flow = h('ol', 'rules-flow');
      flow.setAttribute('aria-label', 'What Conveyor picks next, in order');
      flow.append(...rows.slice(0, NEXT_ROWS));
      el.append(flow);
    } else el.append(h('p', 'board-empty', 'Nothing to build under these rules.'));
  }
  // A Builds next row's marks: ready, or what it waits on. One forced past its wait (`control force`) is picked all the
  // same: it says so, not "ready".
  function waitMarks(x) {
    const marks = S.ctx.h('span', 'rules-marks'), waits = list(x.waitsFor);
    if (waits.length) waits.forEach((n) => marks.append(S.ctx.chip(`${x.forced === true ? 'forced past' : 'waits on'} ${S.ctx.depRef(n)}`, 'warn')));
    else marks.append(S.ctx.chip('ready', 'ok'));
    return marks;
  }
  function nextRow(x, selectable) {
    const h = S.ctx.h, li = h('li', 'rules-next');
    li.dataset.issue = String(x.issue);
    if (selectable) li.append(pickBox(x, S.runway));
    li.append(S.ctx.issueLink(x), h('span', 'board-title', x.title || 'untitled'), waitMarks(x));
    if (S.d.forecast?.pausesAt === x.issue) li.prepend(S.ctx.chip('Pause before this issue', 'warn'));
    return li;
  }
  // The queue's forecast (f) in dollars, and the guard's warning (q: the queue).
  function forecastLines(el, f, q, plan) {
    const h = S.ctx.h;
    // The queue's dollars, as one line (no time). The snapshot prices the queued issues alone (f.cards): with ready
    // cards with no GitHub issue, the line says how many issues it prices and how many cards it does not.
    const usd = f ? num(f.usd) : null, nc = readyCards().length;
    const priced = usd !== null && nc ? ` for ${plural(num(f.cards) ?? q.length, 'issue', 'issues')}. Not priced: ${plural(nc, 'card', 'cards')} with no ${window.DASH_TRACKER.issuePhrase(S.d?.repo)}` : '';
    const fc = h('p', 'rules-forecast', usd === null ? 'Forecast for the queue: not known.' : `Forecast for the queue: about ${S.ctx.money(usd)}${priced}.`);
    fc.dataset.figure = 'usd';
    el.append(fc);

    // The guard's warning, only when the forecast says the guard pauses the loop before the queue ends.
    const at = f ? num(f.pausesAt) : null;
    if (at !== null) {
      const x = q.find((y) => y.issue === at);
      const warn = h('p', 'warn-note rules-warn');
      warn.setAttribute('role', 'status');
      window.DASH_APP.text.fill(warn, `Conveyor will pause when the weekly limit reaches ${num(f.guard) ?? '?'}%, before it picks #${at}${x && x.title ? ` ${x.title}` : ''}.`, null, new Set(), 'notes');
      const stop = plan.querySelector(`.rules-next[data-issue="${at}"]`);
      if (stop) {
        const line = h('li', 'queue-pause');
        line.append(warn);
        stop.before(line);
      } else el.append(warn); // The forecast can reach beyond the visible pick order.
    }
  }
  // The issues skipped by a rule (sk) and the cards with no GitHub issue a rule skips, each with the rule.
  function skippedList(el, sk) {
    const h = S.ctx.h, skc = skippedCards();
    if (sk.length || skc.length) {
      const edit = () => S.ctx.setTab('rules', true, { view: 'rules' });
      const head = h('h4', 'board-head', `Skipped by project rules (${sk.length + skc.length})`);
      head.append(button('Edit in Rules →', 'btn-quiet', 'skip-edit', 'Edit in Rules', edit));
      const ul = h('ul', 'rules-skipped');
      ul.setAttribute('aria-label', 'Skipped by a rule');
      sk.forEach((x) => {
        const li = h('li', 'rules-skip');
        li.dataset.issue = String(x.issue);
        li.append(S.ctx.issueLink(x), h('span', 'board-title', x.title || 'untitled'), fromText(why(x.rule)));
        li.append(button('Rule →', 'btn-quiet', 'skip-rule', 'Edit in Rules', edit));
        ul.append(li);
      });
      ul.append(...folded('skipped', skc, (x) => cardRow('rules-skip', x, fromText(why(x.rule)))));
      el.append(head, ul);
    }
  }

  // ---- under them all: every open issue of the project, with its state, to filter, sort, pick and manage ----
  // The state is the snapshot's: on the belt (building), blocked, held in the control record, held by a
  // label, skipped by a rule (or a standing rule that names a rule), waiting on an open issue, waiting for the yes
  // before its build, waiting for its parent card, already having a card, next up (the first NEXT in pick order),
  // queued, or an unknown reason. Each row says who opened it (Opened by). Filters
  // (Opened by too), the sort and its direction are kept in the
  // address with the project. Hold, Queue (a release), Order first and Retry act on the picked rows and name their count; hold
  // and release go RELEASE_MAX issues a request, retry one, as the host takes them.
  const NEXT = 5;
  const STATES = [['next', 'Builds next'], ['queued', 'Queued'], ['split', 'Split into parts'], ...Object.entries(window.DASH_REASONS.holdTitles),
    ['label', 'Held by a label'], ['waits', 'Waiting on another card'], ['building', 'Building'],
    ['blocked', 'Blocked'], ['rule', 'Skipped by a rule'], ['approve', 'Waits for your yes'], ['parent', 'Waits for its parent card to land'], ['card', 'Already has a card'], ['landed', 'Landed, not pushed'],
    ['landedOpen', window.DASH_REASONS.LANDED_OPEN_GROUP], ['other', window.DASH_REASONS.UNKNOWN_REASON]];
  const ISORTS = [['age', 'Age'], ['number', 'Issue #'], ['priority', 'Priority'], ['area', 'Area'], ['state', 'State'], ['opened', 'Opened by']];
  // Opened by (the snapshot's by.role): the filter's choices, and the sort's order (outside, collaborators, you, then
  // one the snapshot does not say it of).
  const IBY = [['', 'Anyone'], ['outside', 'Outside'], ['collaborator', 'Collaborators'], ['you', 'You']];
  const byRole = (x) => (x.by && IBY.some(([k]) => k && k === x.by.role) ? x.by.role : '');
  // The open issues' filters as the address holds them, with the Time and Date set in Customize (a time written in
  // the old form is drawn again), as one text (S.shown keeps the ones each panel shows).
  const filtersOf = (ctx) => JSON.stringify([...IFILTERS.map((k) => ctx.param(k) || ''), window.DASH_APP.form()]);
  const queueState = (why, at, released) => (why.length ? 'other' : at >= 0 ? (at < NEXT ? 'next' : 'queued') : released ? 'queued' : 'other');
  const issueStateOf = (issue, sets, why, k, card, cardOpen, at, you, hasRule, split, hasReasons) => {
    // Only a reason that names a rule is Skipped by a rule; an unknown reason shows Held: reason not known.
    if (k('split')) return 'split';
    if (sets.belt.has(issue)) return 'building';
    if (sets.blocked.has(issue)) return 'blocked';
    // Its card landed while push is off or is in a push: done, waiting for the push, not open work.
    if ((card && card.notPushed === true) || sets.landedBelt?.has(issue)) return 'landed';
    if (sets.mine.has(issue)) {
      if (split || sets.planHeld.has(issue)) return 'parents';
      return window.DASH_REASONS.holdOrigin(you, sets.handHeld.has(issue));
    }
    if (k('label')) return 'label';
    if (hasRule) return 'rule';
    if (k('waits')) return 'waits';
    // A card stopped and not among the blocked ones waits in Needs you for the owner's yes: nothing to retry.
    if (k('approve') || (card && card.step === 'blocked')) return 'approve';
    if (cardOpen !== null) return 'landedOpen';
    if (card || sets.closingBelt?.has(issue)) return 'card';
    if (k('parent')) return 'parent';
    // A release can clear the last reason before the queue refreshes.
    return queueState(why, at, hasReasons);
  };
  function openIssues() {
    const d = S.d, c = ctl();
    if (!d.open || !Array.isArray(d.open.issues)) return null;
    const held = new Map(list(d.open.held).map((x) => [x.issue, x]));
    const mine = new Set(c ? list(c.held) : list(d.open.held).filter((x) => list(x.reasons).some((r) => r && r.kind === 'you')).map((x) => x.issue));
    const q = list(d.queue).map((x) => x.issue), belt = new Set(list(d.onBelt)), blocked = new Set(list(d.blocked).map((x) => x.issue));
    const landedBelt = new Set(list(d.beltSteps).filter((x) => x && x.landed === true && x.step === 'push').map((x) => x.issue));
    const closingBelt = new Set(list(d.beltSteps).filter((x) => x && x.landed === true && x.step === 'issue').map((x) => x.issue));
    const splitting = new Set(list(d.splitting)), sets = { belt, landedBelt, closingBelt, blocked, mine, handHeld: new Set(list(c?.handHeld)), planHeld: new Set(list(c?.planHeld)) };
    const holdOf = (issue, you) => {
      const h0 = held.get(issue) || {};
      const split = splitting.has(issue) || list(h0.umbrella).some((n) => num(n) !== null) || list(h0.sliceCards).some((c) => c && typeof c.card === 'string');
      // A plain hold (plainHold, read by bulk() only) has no extra fields. Its you reason is
      // {kind: "you"} and nothing more: one opened by someone outside the project (outside), one held again after an
      // edit (changed), one of another shape and one the snapshot does not list yet stay held after Order first. It is
      // only the snapshot's word: bulk() releases one only when the host's last answer still holds it plainly.
      return { split, plainHold: mine.has(issue) && !split && !!you && Object.keys(you).every((key) => key === 'kind') };
    };
    const R = window.DASH_REASONS, ruleName = S.ctx.text.ruleName;
    return d.open.issues.filter((x) => x && num(x.issue) !== null).map((x) => {
      const h0 = held.get(x.issue) || {};
      const rs = list(h0.reasons), why = rs.filter((r) => !(r && r.kind === 'you')), k = (kind) => why.find((r) => r && r.kind === kind);
      const you = rs.find((r) => r && r.kind === 'you');
      const at = q.indexOf(x.issue), card = k('card'), cardOpen = R.landedOpenCount(h0) || R.landedOpenCount(null, card);
      const ruleHit = why.find((r) => R.isNamedRule(r, ruleName)), rule = ruleHit ? R.namedRule(ruleHit, ruleName) : null;
      const hold = holdOf(x.issue, you);
      const state = issueStateOf(x.issue, sets, why, k, card, cardOpen, at, you, Boolean(ruleHit), hold.split, Array.isArray(h0.reasons));
      const cardStep = state === 'card' ? (card && typeof card.step === 'string' && card.step ? card.step : closingBelt.has(x.issue) ? 'landed' : 'open') : null;
      // A split umbrella (as held(): its held entry names slices in umbrella or sliceCards; or its card, still on the
      // belt, has filed its slices and holds it before it closes: splitting) is held by the split: a release would
      // clear that hold and build nothing, so Queue leaves it out (split). holdOf() works out split and plainHold.
      return Object.assign({}, x, { state, rule: state === 'rule' ? rule : null, cardStep, landedOpen: state === 'landedOpen' ? cardOpen : null, mine: mine.has(x.issue), waiting: k('split')?.waiting, ...hold, waitsFor: state === 'waits' ? list(k('waits').waitsFor) : [], areas: list(x.labels).filter(isArea).sort() });
    });
  }
  const stateWord = (x) => (x.state === 'waits' ? `Waiting on ${x.waitsFor.map(S.ctx.depRef).join(', ')}`
    : x.state === 'landedOpen' ? window.DASH_REASONS.landedOpenText(x.landedOpen)
      : x.state === 'card' ? `Card ${x.cardStep || 'open'}`
        : (STATES.find(([k]) => k === x.state) || [null, window.DASH_REASONS.UNKNOWN_REASON])[1]);
  function issueChoice() {
    const p = S.ctx.param, sort = ISORTS.some(([k]) => k === p('isort')) ? p('isort') : 'age';
    const dir = p('idir') === 'desc' ? 'desc' : 'asc';
    const by = IBY.some(([k]) => k && k === p('iby')) ? p('iby') : '';
    return { q: p('iq') || '', state: p('istate') || '', pri: p('iprio') || '', area: p('iarea') || '', label: p('ilabel') || '', by, sort, dir };
  }
  function shownIssues(all) {
    const v = issueChoice(), q = v.q.trim().toLowerCase().replace(/^#/, '');
    const s = v.dir === 'desc' ? -1 : 1;
    // Ascending goes smallest to largest and Descending reverses the whole list. Missing opening time stays last in
    // Age (and in age tie-breaks) and missing area stays last in Area, in both directions.
    const byAge = (a, b) => {
      if (a.t === null || b.t === null) return a.t === b.t ? (b.x.issue - a.x.issue) * s : a.t === null ? 1 : -1;
      return a.t === b.t ? (b.x.issue - a.x.issue) * s : (b.t - a.t) * s;
    };
    const key = (x) => {
      if (v.sort === 'priority') return prio(x);
      if (v.sort === 'number') return x.issue;
      if (v.sort === 'area') return x.areas[0] || null;
      if (v.sort === 'opened') { const r = byRole(x); return r ? IBY.findIndex(([k]) => k === r) : IBY.length; }
      return STATES.findIndex(([k]) => k === x.state);
    };
    const cmp = (a, b) => {
      if (v.sort === 'age') return byAge(a, b);
      if (a.k === null || b.k === null) return a.k === b.k ? byAge(a, b) : a.k === null ? 1 : -1;
      return a.k === b.k ? byAge(a, b) : (a.k < b.k ? -1 : 1) * s;
    };
    return all.filter((x) => (!q || String(x.issue).includes(q) || String(x.title || '').toLowerCase().includes(q))
        && (!v.state || x.state === v.state) && (!v.pri || prio(x) === v.pri) && (!v.area || x.areas.includes(v.area)) && (!v.label || list(x.labels).includes(v.label))
        && (!v.by || byRole(x) === v.by))
      .map((x) => { const t = Date.parse(x.created || ''); return { x, k: v.sort === 'age' ? 0 : key(x), t: Number.isNaN(t) ? null : t }; })
      .sort(cmp).map((r) => r.x);
  }
  // The pinned order with these issues first, ahead of the pins already there.
  const pinnedFirst = (ns) => ns.concat(list((ctl() || {}).order).map(String).filter((n) => !ns.includes(n)));
  // The steps [action, <at most RELEASE_MAX of ns>] that act on ns, as the host takes them (hold, release, unpin).
  const batches = (action, ns) => {
    const out = [];
    for (let i = 0; i < ns.length; i += RELEASE_MAX) out.push([action, ns.slice(i, i + RELEASE_MAX)]);
    return out;
  };
  // The record's held issues as text, or null when the record has no held list it can read.
  const heldIn = (rec) => (rec && typeof rec === 'object' && Array.isArray(rec.held) ? rec.held.map(String) : null);
  // The issues the host's line `conveyor: control <head> <issues>: saved` names, or null for any other text.
  const hostNamed = (head, line) => {
    const m = new RegExp(`^conveyor: control ${head}((?: [1-9][0-9]{0,8})*): saved$`).exec(typeof line === 'string' ? line : '');
    return m ? m[1].split(' ').filter(Boolean) : null;
  };
  // A time of the record's released entries (`control release` writes it in whole seconds, UTC).
  const RELEASED_AT = /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$/;
  // What a `release --plain` released, from the host's line (`conveyor: control release --plain --at <time> <issues>:
  // saved`, control(), conveyor/lib/control.sh: only those it released under its lock, and the one time it dated them
  // with), as {at, ns}; null for any other text, such as the line of one that released none.
  const plainReleased = (line) => {
    const m = /^conveyor: control release --plain --at (\S+) /.exec(typeof line === 'string' ? line : '');
    const ns = m && RELEASED_AT.test(m[1]) ? hostNamed(`release --plain --at ${m[1]}`, line) : null;
    return ns && ns.length ? { at: m[1], ns } : null;
  };
  // When the record rec shows the issue n released (released.<n>: its time, or {at, sum} for an issue not the owner's,
  // conveyor/lib/control.sh) and not held; else null: held again, or with no time it can read.
  const releasedAt = (rec, n) => {
    const held = heldIn(rec), r = rec && rec.released && typeof rec.released === 'object' ? rec.released[n] : null;
    const at = r && typeof r === 'object' ? r.at : r;
    return held && !held.includes(n) && typeof at === 'string' && RELEASED_AT.test(at) ? at : null;
  };
  function stopOrder(action) {
    const message = `${action} stopped. The host accepted the last step, but the Board could not read which issues are held. Check the issue list before you continue.`;
    throw Object.assign(new Error(message), { localError: message });
  }
  // The batches of Order first's `release --plain` (bulk): frees(rec, left) sends those of left that rec still holds as
  // a plain hold, RELEASE_MAX at a time, each chosen from the answer to the one before. Its Undo (orderUndo) holds again
  // those the host's line names (plainReleased), not those its record no longer holds: an issue another tab queued
  // after the answer the batch was chosen from is skipped by the host, and that Queue stays. A line it cannot read
  // names none, so the Undo holds none of that batch again. Each one is held again with the one time the host's line
  // says the release dated them all with (kept as ['hold-back', [<time>, <issue>...]], sent as `hold --released
  // <time>`: orderBack), and the host holds again only those still
  // released at that time and not held, so a hold or a Queue from another tab since stays (orderBack). The time comes
  // from that line, not from the record read after the release: that read is a second call, and another tab can hold
  // and queue each issue of the batch before it, so the record shows that tab's time alone. One that read does not
  // show released at the line's time is left out. The release kept the lock until that second ended (control(),
  // conveyor/lib/control.sh), so a later release of one of them has a later time.
  function plainFrees(orderUndo) {
    let reheld = 0;  // the holds orderUndo has, ahead of its order-back
    const frees = (rec, left) => {
      const held = heldIn(rec);
      if (!held) stopOrder('Order first');
      const rel = rec.released && typeof rec.released === 'object' ? rec.released : {};
      const changed = (n) => rel[n] && typeof rel[n] === 'object' && rel[n].changed != null;
      const now = left.filter((n) => held.includes(n) && !changed(n)), first = now.slice(0, RELEASE_MAX);
      return first.length ? [['release', ['--plain'].concat(first), (res) => {
        const got = plainReleased(res.said);
        const back = got ? first.filter((n) => got.ns.includes(n) && releasedAt(res.rec, n) === got.at) : [];
        if (back.length) { orderUndo.splice(reheld, 0, ['hold-back', [got.at].concat(back)]); reheld += 1; }
        return frees(res.rec, now.slice(RELEASE_MAX));
      }]] : [];
    };
    return frees;
  }
  // Order first's words for its change (bulk): the head of the last change here that it leaves.
  const ORDER_WHAT = 'pinned first';
  // Whether undo, the Undo of the last change here what (steps isUndo, Rules, takes), is one of Order first an older
  // page saved: a hold in it is a ['hold', ...]. A plain ['hold', [<issue>...]] holds the issue again with no check of
  // a hold or a Queue another tab made since. A ['hold', ['--released', <time>, <issue>...]] can have the time of the
  // record read after the release, which can be another tab's later Queue of the issue, so the host would hold it again;
  // its shape does not say where its time came from, so none is kept. This page's Undo of Order first holds only with
  // ['hold-back', ...], its time from the host's line (plainFrees).
  const orderUndoOld = (what, undo) => (String(what).startsWith(`${ORDER_WHAT} `) || undo.some((s) => s[0] === 'order-back'))
    && undo.some((s) => s[0] === 'hold');
  function bulk(action, xs, selection = S.picked) {
    const ns = xs.map((x) => String(x.issue)), steps = [], orderUndo = [];
    const was = list((ctl() || {}).order).map(String), to = action === 'order' ? pinnedFirst(ns) : [];
    if (action === 'hold' || action === 'release') steps.push(...batches(action, ns));
    else if (action === 'retry') ns.forEach((n) => steps.push(['retry', [n]]));
    // Order first names the pins it was worked out from (--was), as the Board's orders do (panels/board.js send).
    // Then it releases each issue only you hold, RELEASE_MAX a request, after the pin, as a drag onto the queue does
    // (dropOnQueue, panels/board.js): the engine skips a held issue, pinned or not. Which ones comes from the host's
    // answer to the pin, not from the snapshot shown: an issue the snapshot shows as a plain hold (plainHold) is
    // released only when that record still holds it and has not held it again after an edit (released.<n>.changed).
    // Each later batch is chosen again from the answer to the batch before it, not split once (batches()): an issue
    // another tab released meanwhile is not sent, so its Undo does not hold it again. Each batch is `release --plain`: the host
    // checks the same again under its lock (control(), conveyor/lib/control.sh), so a hold set again after an edit
    // after that answer stays too. Any other hold stays, and its Undo holds again the ones each saved release released
    // (plainFrees).
    else {
      const frees = plainFrees(orderUndo);
      steps.push(['order', ['--was', JSON.stringify(was)].concat(to), (res) => frees(res.rec, xs.filter((x) => x.plainHold).map((x) => String(x.issue)))]);
    }
    // The line after Order first counts the issues the last record still holds.
    const told = action !== 'order' ? null : (rec) => {
      const held = heldIn(rec), still = ns.filter((n) => held.includes(n)).length;
      return still === 1 ? 'Done. 1 pinned issue is still held: Queue it to build it.'
        : still ? `Done. ${still} pinned issues are still held: Queue them to build them.` : null;
    };
    const said = { hold: 'held', release: 'queued', retry: 'retried', order: ORDER_WHAT }[action];
    // Hold and Queue undo each other, and Order first undoes as orderBack works it out when sent; a retry is not undone.
    // Order first moves only the issues after the pins it leaves in place at the top: one already there is not moved.
    // Its Undo holds again the issues it released, then puts the pins back; with none moved and none released there is
    // nothing to undo.
    let top = 0;
    while (top < to.length && to[top] === was[top]) top += 1;
    const moved = ns.filter((n) => to.indexOf(n) >= top);
    // orderUndo gets its holds as the host saves each release, before run() keeps it as the Undo: empty then, no Undo.
    if (moved.length) orderUndo.push(['order-back', [JSON.stringify(was), JSON.stringify(moved)]]);
    const back = action === 'hold' || action === 'release' ? steps.map(([a, args]) => [a === 'hold' ? 'release' : 'hold', args])
      : action === 'order' ? orderUndo : null;
    run(steps, `${said} ${plural(ns.length, 'issue', 'issues')}`, () => { selection.clear(); }, back, undefined, undefined, told);
  }
  // The Undo of Order first, ['order-back', [<the pins before it>, <the issues it moved>]], each a JSON list of
  // issue numbers or card ids, kept as the last change here: run() turns it into the steps to send from the newest pins
  // (DASH_APP.control.back), as the pins saved before it would drop a pin the Board set since. The order names the pins
  // it was worked out from (--was), so the host refuses it when its record holds others, such as a pin a tab at
  // another address of the Board set, which this tab never hears of: a pin another tab set that this page has not seen
  // yet stays. When none of its issues was pinned before, it
  // only unpins them, RELEASE_MAX at a time: an unpin keeps each pin set since, even one set in another browser tab
  // that this page has not seen yet, and the engine refuses an order with no issues. Any
  // other shape of it is refused, and nothing is sent: null. A kept whole order (['order', ...]) is the Undo an older
  // page saved: sent, it would drop each pin set since, so the last change here keeps it with no Undo (isUndo, Rules).
  // So is a hold an older page saved in the Undo of Order first (orderUndoOld, lastRead in Rules).
  // The newest pins are those of the project on screen: an
  // Undo for another project is refused before it comes here (undoAsk).
  // Its holds, ['hold-back', [<time>, <issue>...]] (plainFrees), are sent as `hold --released <time> <issue>...`: the
  // host holds again only those its record, under its lock, does not hold and shows released at that time, and its
  // line names those. Each one it leaves out (held or queued again since, in another tab) goes in notes, as the line
  // after the Undo. A hold-back of any other shape is refused, and so is a hold --released (an older page's Undo,
  // orderUndoOld): nothing is sent, null.
  // kept gets those issues too, for Last change here (keptWhat(), parts/rules-moves.js).
  function orderBack(steps, notes = [], kept = []) {
    const ids = (t) => { try { const v = JSON.parse(t); return Array.isArray(v) && v.every((n) => typeof n === 'string' && /^[\w.-]+$/.test(n)) ? v : null; } catch { return null; } };
    const out = [];
    for (const s of steps) {
      if (s[0] === 'hold' && s[1][0] === '--released') { say(`Not done: this Undo cannot be read: ${JSON.stringify(s)}.`); return null; }
      if (s[0] === 'hold-back') {
        const [t, ...ns] = s[1];
        if (!RELEASED_AT.test(t || '') || !ns.length || !ns.every((n) => /^[1-9][0-9]{0,8}$/.test(n))) { say(`Not done: this Undo cannot be read: ${JSON.stringify(s)}.`); return null; }
        out.push(['hold', ['--released', t].concat(ns), (res) => {
          const got = hostNamed(`hold --released ${t}`, res.said);
          if (!got) stopOrder('Undo');
          const stay = ns.filter((n) => !got.includes(n));
          if (stay.length) {
            const it = stay.length === 1 ? 'it' : 'them';
            kept.push(...stay);
            notes.push(`Done. ${keptPhrase(stay)}, so Undo did not change ${it}.`);
          }
          return null;
        }]);
        continue;
      }
      if (s[0] !== 'order-back') { out.push(s); continue; }
      const [was, ns] = Array.isArray(s[1]) && s[1].length === 2 ? s[1].map(ids) : [null, null];
      if (!was || !ns || !ns.length) { say(`Not done: this Undo cannot be read: ${JSON.stringify(s)}.`); return null; }
      const now = list((ctl() || {}).order).map(String);
      if (ns.some((n) => was.includes(n))) out.push(['order', ['--was', JSON.stringify(now)].concat(window.DASH_APP.control.back(was, ns, now))]);
      else out.push(...batches('unpin', ns));
    }
    return out;
  }
  function pickBox(x, selection) {
    const box = S.ctx.h('input');
    box.type = 'checkbox'; box.dataset.act = 'pick'; box.checked = selection.has(x.issue);
    box.setAttribute('aria-label', `Select #${x.issue}`);
    box.addEventListener('change', () => { if (box.checked) selection.add(x.issue); else selection.delete(x.issue); draw(); });
    return box;
  }
  function issueRow(x) {
    const h = S.ctx.h, li = h('li', 'rules-issue');
    li.dataset.issue = String(x.issue); li.dataset.state = x.state;
    const box = pickBox(x, S.picked);
    const t0 = Date.parse(x.created || '');
    const title = h('span', 'board-title'), labels = h('span', 'queue-labels'), reason = h('span', 'queue-labels');
    const ref = S.ctx.issueLink(x), priority = prio(x);
    ref.classList.add('sha-chip');
    title.title = x.title || 'untitled';
    title.append(ref, h('span', null, title.title));
    labels.append(S.ctx.chip(x.areas.length ? x.areas.map(areaName).join(', ') : 'no area', 'quiet'));
    const badge = S.ctx.chip(priority, priority === 'P3' ? 'quiet' : priority === 'P2' ? 'warn' : 'bad');
    badge.classList.add('rules-prio');
    li.append(box, title, badge, labels, reason);
    // Opened by: the submitter chip, else a word that the snapshot does not say who opened it.
    const who = h('span', 'board-from rules-by-col');
    who.append(S.ctx.submitter(x.by) || 'opened by: not known');
    li.append(who);
    list(x.labels).filter((l) => !isArea(l)).forEach((l) => labels.append(S.ctx.chip(l, 'quiet')));
    // The age moves with the Board's clock (since), as a refresh that changes only readAt draws no row again.
    const age = h('span', 'board-from rules-age', Number.isNaN(t0) ? 'age not known' : '');
    if (!Number.isNaN(t0)) age.append(S.ctx.since(x.created, ' old'));
    const tone = { blocked: 'bad', next: 'ok', queued: 'ok', building: 'info' }[x.state] || 'warn';
    const stateChip = S.ctx.chip(x.state === 'rule' ? 'Skipped by a rule: ' : stateWord(x), tone);
    if (x.state === 'rule') stateChip.lastChild.append(S.ctx.text.named('rule', x.rule));
    li.append(age);
    reason.append(stateChip);
    if (x.state === 'split' && x.waiting) reason.append(S.ctx.chip(`waits for ${plural(x.waiting, 'part', 'parts')}`, 'quiet'));
    // Pinned in the order and still in the record's held list: the engine skips it until it is queued.
    const c = ctl() || {}, is = (n) => String(n) === String(x.issue);
    if (list(c.order).some(is) && list(c.held).some(is)) reason.append(S.ctx.chip('Pinned, still held', 'warn'));
    const m = moveOf(x.issue);
    if (m) { if (!m.error) li.classList.add('is-pending'); reason.append(moveNote(m)); }
    return li;
  }
  function issueTools(all, v) {
    const h = S.ctx.h, labels = Array.from(new Set(all.flatMap((x) => list(x.labels)))).sort(), areas = labels.filter(isArea);
    const tools = h('div', 'rules-held-tools');
    const search = h('input', 'field rules-search');
    search.type = 'search'; search.placeholder = 'Search number or title'; search.dataset.act = 'iq'; search.value = v.q;
    search.setAttribute('aria-label', 'Search the open issues by number or title');
    search.addEventListener('input', () => {
      const was = filtersOf(S.ctx);
      S.ctx.params({ iq: search.value });
      S.shown.forEach((f, id) => { if (f === was) S.shown.set(id, filtersOf(S.ctx)); });
      // Drawn again in place: not el, which a later draw leaves off the page.
      draw(`${PART}-issues`);
      const again = document.querySelector('#rules-issues [data-act="iq"]');
      if (again && again !== document.activeElement) S.ctx.focusQuiet(again);
      relength();
    });
    const sel = (act, name, opts, cur) => {
      const s = h('select', 'field board-select');
      s.dataset.act = act; s.setAttribute('aria-label', name);
      opts.forEach(([value, text]) => { const o = h('option', null, text); o.value = value; o.selected = value === cur; s.append(o); });
      s.addEventListener('change', () => { S.ctx.params(act === 'isort' ? { isort: s.value, idir: null } : { [act]: s.value }); draw(); relength(); });
      return s;
    };
    tools.append(search,
      sel('istate', 'Filter the open issues by state', [['', 'Any state']].concat(STATES), v.state),
      sel('iprio', 'Filter the open issues by priority', [['', 'Any priority'], ['P0', 'P0'], ['P1', 'P1'], ['P2', 'P2'], ['P3', 'P3']], v.pri),
      sel('iarea', 'Filter the open issues by area', [['', 'Any area']].concat(areas.map((a) => [a, areaName(a)])), v.area),
      sel('ilabel', 'Filter the open issues by label', [['', 'Any label']].concat(labels.map((l) => [l, l])), v.label),
      window.DASH_APP.use('verify-ui', S.ctx).filterButtons('Opened by', [IBY[0], ...IBY.slice(1).reverse()], v.by, (iby) => {
        S.ctx.params({ iby });
        draw();
        relength();
      }),
      sel('isort', 'Sort the open issues by', ISORTS, v.sort),
      sel('idir', 'Sort direction', [['asc', 'Ascending'], ['desc', 'Descending']], v.dir));
    return tools;
  }
  // The picked rows (those still open) and what each action would take: its count is on its button.
  function issueActs(all, shown, forecast = false) {
    const selection = forecast ? S.runway : S.picked;
    const h = S.ctx.h, picked = all.filter((x) => selection.has(x.issue));
    if (picked.length !== selection.size) {
      selection.clear();
      picked.forEach((x) => selection.add(x.issue));
    }
    const ids = shown.map((x) => x.issue);
    const toolbar = window.DASH_APP.use('verify-ui', S.ctx).selToolbarEl(ids, selection, (next) => {
      selection.clear();
      next.forEach((id) => selection.add(id));
      draw();
    });
    const acts = h('div', 'rules-ask-acts rules-issue-acts');
    const allBox = h('input'), allLab = h('label', 'rules-check');
    allBox.type = 'checkbox'; allBox.dataset.act = 'pick-all';
    allBox.checked = shown.length > 0 && shown.every((x) => selection.has(x.issue));
    allBox.setAttribute('aria-label', `Select the ${plural(shown.length, 'issue', 'issues')} shown`);
    allBox.addEventListener('change', () => { shown.forEach((x) => { if (allBox.checked) selection.add(x.issue); else selection.delete(x.issue); }); draw(); });
    allLab.append(allBox, h('span', null, `${picked.length} selected`));
    acts.append(allLab);
    // mine covers every hold in the record, whatever state shows first (a blocked or building issue may be held too). A
    // split umbrella is never queued (openIssues, split), and `control release` keeps its hold (splitholds(), lib/control.sh).
    const group = {
      hold: picked.filter((x) => !x.mine), release: picked.filter((x) => x.mine && !x.split),
      order: picked.filter((x) => x.state !== 'building'), retry: picked.filter((x) => x.state === 'blocked'),
    };
    [['hold', 'Hold', 'Hold'], ['release', 'Queue', 'Queue'], ['order', 'Order first', 'Pin first in the order'], ['retry', 'Retry', 'Retry the blocked card of']].forEach(([a, word, say2]) => {
      const n = group[a].length, label = `${say2} ${plural(n, 'issue', 'issues')}`;
      // A retry costs a new build of each: a second click. The guard is keyed on the cards it retries, so a click armed
      // for one selection does not confirm another.
      if (forecast && a !== 'hold' && a !== 'order') return;
      const act = () => bulk(a, group[a], selection);
      const b = a === 'retry' ? guarded(`bulk-retry:${group.retry.map((x) => x.issue).join(',')}`, 'spend', `${word} ${n}`, `Click again to retry ${n}`, `bulk-${a}`, label, act)
        : button(`${word} ${n}`, a === 'release' ? 'btn-primary' : 'btn-quiet', `bulk-${a}`, label, act);
      // One order takes ORDER_MAX issues, the pins already there among them: a longer one is not offered.
      const over = a === 'order' && pinnedFirst(group.order.map((x) => String(x.issue))).length > ORDER_MAX;
      b.disabled = n === 0 || over;
      if (over) b.title = `One order takes ${ORDER_MAX} issues, the pins already there among them`;
      acts.append(b);
    });
    const block = h('div', 'queue-actions');
    block.append(toolbar, acts);
    return block;
  }
  function issuesSection() {
    const h = S.ctx.h, el = h('section', 'rules-issues'), all = openIssues();
    el.id = 'rules-issues';
    if (all === null) {
      el.append(h('h3', 'board-head', 'Open issues'), h('p', 'warn-note', window.DASH_TRACKER.engineSaid(S.d.issuesError, S.d.repo) || `${window.DASH_TRACKER.trackerSubject(S.d?.repo)} did not list the open issues.`));
      return el;
    }
    const shown = shownIssues(all);
    const summary = h('div', 'queue-summary');
    summary.append(h('h3', 'board-head', `Open issues · ${shown.length}`));
    if (all.length) summary.append(h('p', 'board-from help-line', 'Select issues. Hold stops them. Queue lets Conveyor pick them. Order first builds them first.'));
    el.append(summary);
    const v = issueChoice(), head = h('div', 'queue-columns');
    el.append(issueTools(all, v), issueActs(all, shown));
    head.append(h('span'));
    for (const [key, label] of [['number', 'Issue'], ['priority', 'Prio'], ['area', 'Area & labels'], ['state', 'State & reason'], ['opened', 'Opened by'], ['age', 'Age']]) {
      const arrow = v.sort === key ? (v.dir === 'asc' ? ' ↑' : ' ↓') : '';
      const sort = button(label + arrow, 'btn-quiet', `sort-${key}`, `Sort by ${label}`, () => {
        S.ctx.params({ isort: key, idir: v.sort === key && v.dir === 'asc' ? 'desc' : 'asc' });
        draw();
      });
      sort.dataset.local = '';
      head.append(sort);
    }
    el.append(head);
    const ul = h('ul', 'rules-issue-list');
    ul.setAttribute('aria-label', 'Open issues');
    shown.forEach((x) => ul.append(issueRow(x)));
    el.append(ul);
    if (!shown.length) el.append(h('p', 'board-empty', all.length ? 'No open issue matches.' : 'No open issue.'));
    return el;
  }
  window.DASH_APP.part('rules-produce', function (shared) {
    ({ RELEASE_MAX, DEPENDS_MAX, PART, S, num, list, ctl, plural, prio, isArea, areaName, depKnown, why,
      moveOf, moveNote, keptPhrase, say, run, send, guarded, button, IFILTERS, draw, relength } = shared);
    return { produce, waitingAll, where, STATES, ISORTS, IBY, filtersOf, openIssues, issueChoice, shownIssues, pinnedFirst,
      bulk, orderBack, orderUndoOld, issueRow, issuesSection };
  });
})();
