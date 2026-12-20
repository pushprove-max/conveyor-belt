// SPDX-License-Identifier: Apache-2.0
// The Rules tab's lanes, in the Capacity set under Cards at once: each card at once is a lane, and a lane names the
// kinds of card it may start, in order (1 starts first); a lane with no kinds is open and runs every kind. Under the
// lanes, the queue now in pick order, with where each card would start. The rule is the engine's (laneplan(),
// conveyor/lib/cardlanes.sh, which pick() follows), worked out here from the snapshot's queue (queue.red, queue.cards
// and queue.order, each with its cardKind), the lanes the cards on the belt hold (lanesHeld) and how many cards are on
// it (building): no engine call. Each change sends `control lanes` at once, with its Undo.
// Part of panels/rules.js, which asks for it by name (DASH_APP.use) and gives it what it uses; boot.js loads it before
// the panels.
(() => {
  'use strict';
  // What this part uses of panels/rules.js, set when rules.js asks for the part (DASH_APP.part, at the end).
  let S, list, ctl, send, run, say, words, CAP0, button, choice, seg, plural, row, draw, on, SH;
  // The kinds, as the control record names them (LANEKINDS, conveyor/lib/control.sh), and their names. belt.js has the
  // names too, for its lane chip.
  const KINDS = [['issue', 'GitHub issues'], ['followup', 'Review follow-ups'], ['test', 'Test fixes'], ['red', 'Main-red fixes'],
    ['release', 'Release fixes'], ['hand', 'Hand branches'], ['heal', 'Self-heals']];
  const IDS = KINDS.map(([k]) => k), NAME = Object.fromEntries(KINDS);
  const SHOWN = 100;  // the most lanes shown and kept (LANESMAX, the cap's most): a lane past them is open
  const QUEUED = 25;  // the most queued cards the preview lists
  // The kind picked from the tray is kept in its holder's laneHeld: the Rules tab's in S, the Presets editor's in its
  // draft (lanesCtl's hold), so a kind picked in one never marks the lanes of the other, nor outlives the draft.
  // EDIT_HOLD: the editor's holder last drawn, which Escape clears too.
  let EDIT_HOLD = null;
  // The three starting shapes, for n cards at once. A lane a kind is the mockup's four lanes, cut to n or with open
  // lanes added.
  const SPLIT = [['issue'], ['followup'], ['test', 'red'], ['release', 'hand', 'heal']];
  const SHAPES = [
    ['open', 'All open', (n) => Array.from({ length: n }, () => [])],
    ['keep', 'One kept for test fixes', (n) => Array.from({ length: n }, (_, i) => (i === n - 1 ? ['test', 'red'] : []))],
    ['split', 'A lane a kind', (n) => Array.from({ length: n }, (_, i) => (SPLIT[i] || []).slice())],
  ];
  // The starting shape (a SHAPES item) the lanes are (lanesOf's: one a card at once, each of known kinds), else null.
  const shapeOf = (lanes) => SHAPES.find(([, , make]) => JSON.stringify(make(lanes.length)) === JSON.stringify(lanes)) || null;
  const kindOf = (x) => (x && IDS.includes(x.cardKind) ? x.cardKind : 'issue');
  // The lanes in force for n cards at once (at most SHOWN): the record's, each with its known kinds once, and open
  // lanes for those it does not list.
  function lanesOf(c, n) {
    const got = list(c && c.lanes);
    return Array.from({ length: Math.min(n, SHOWN) }, (_, i) => Array.from(new Set(list(got[i]).filter((k) => IDS.includes(k)))));
  }
  // Which lane each card of the queue (in pick order, each {kind}) would start on, the lanes in busy (indexes: those the
  // cards on the belt hold) not free: the pick's rule, a card at a time. A free lane starts the first of its kinds that is
  // queued (an open lane any kind; with lend, a lane none of whose kinds is queued any kind too); the first card a free
  // lane starts goes on the lane that names its kind, else an open one, else one that lends, the lowest first. Lanes
  // past those given (up to cap) are open; at 1 card at once the one lane is open. At most slots cards start (the cap
  // less the cards on the belt: slotsNow): a lane is free while the belt is at its cap when the cap was lowered under
  // the cards on it. Each card gets to: the lane's index, 'wait' (a lane runs its kind) or 'never'. wants(i): whether
  // lane i would start one of the cards left in the queue if a slot were free (laneNow's "the belt is full").
  function laneFlow(lanes, cap, lend, queue, busy, slots) {
    const at = (i) => (cap >= 2 && i < lanes.length && i < SHOWN ? lanes[i] : []);
    const free = new Set(Array.from({ length: Math.max(cap, 1) }, (_, i) => i).filter((i) => !busy.has(i)));
    const left = queue.slice(), to = new Map();
    while (to.size < slots) {
      const queued = new Set(left.map((x) => x.kind)), best = {};
      free.forEach((i) => {
        const ks = at(i), top = ks.find((k) => queued.has(k));
        const [rank, takes] = !ks.length ? [1, IDS] : top ? [0, [top]] : lend ? [2, IDS] : [0, []];
        takes.forEach((k) => { if (!best[k] || rank < best[k][0] || (rank === best[k][0] && i < best[k][1])) best[k] = [rank, i]; });
      });
      const n = left.findIndex((x) => best[x.kind]);
      if (n < 0) break;
      const [x] = left.splice(n, 1), i = best[x.kind][1];
      to.set(x, i); free.delete(i);
    }
    const all = Array.from({ length: Math.max(cap, 1) }, (_, i) => at(i));
    const runs = (k) => all.some((ks) => !ks.length || ks.includes(k)) || (lend && all.some((ks) => ks.length));
    const rest = new Set(left.map((x) => x.kind));
    const wants = (i) => rest.size > 0 && (!at(i).length || lend || at(i).some((k) => rest.has(k)));
    return { flow: queue.map((x) => ({ x, to: to.has(x) ? to.get(x) : runs(x.kind) ? 'wait' : 'never' })), none: IDS.filter((k) => !runs(k)), wants };
  }
  // The queue in pick order (pick(), conveyor/lib/pick.sh; nextUp() in parts/rules-produce.js draws the same order): the
  // ready cards with no GitHub issue go before the issues, but a pinned issue goes after the cards pinned before it.
  // The main-red fix cards (red) go ahead of them all. While the release limit is on, a card or issue it keeps off the
  // belt (release: the version it waits for) is not in it. The ready cards are Queue's (DASH_FOLLOWUPS.inPick,
  // parts/app-followups.js), not held.
  function queueNow() {
    const order = list((ctl() || {}).order);
    const pin = (i) => { const k = order.indexOf(i); return k < 0 ? Infinity : k; };
    const place = (x) => window.DASH_APP.control.place(order, x);
    const ready = window.DASH_FOLLOWUPS.inPick(S.d.cards, order, (x) => !x.held);
    const out = list(S.d.red).map((x) => ({ ...x, cardKind: 'red' }));
    let k = 0;
    const cardsTo = (lim) => { while (k < ready.length && (lim === null || place(ready[k]) < lim)) { out.push(ready[k]); k += 1; } };
    const issues = list(S.d.queue).filter((y) => !y.release);
    issues.forEach((y, i) => {
      if (pin(y.issue) !== Infinity) cardsTo(pin(y.issue));
      else if (i === 0 || pin(issues[i - 1].issue) !== Infinity) cardsTo(null);
      out.push(y);
    });
    cardsTo(null);
    return out.map((x) => ({ x, kind: kindOf(x) }));
  }
  // What a card is called in the preview: its issue and title, the title as the Board's text (a code span for text in
  // backticks).
  function cardName(x) {
    const h = S.ctx.h, T = window.DASH_APP.text, title = x.title || 'untitled', el = h('span', 'lanes-what');
    if (typeof x.issue === 'number' && x.issue > 0) el.append(h('span', 'lanes-num', `#${x.issue}`), ' ');
    el.append(T.fill(h('span', 'board-title'), title, S.d.repoUrl, new Set(T.pathsIn(title)), 'declined'));
    return el;
  }
  const dot = (k) => { const d = S.ctx.h('span', `lanes-dot lk-${k}`); d.setAttribute('aria-hidden', 'true'); return d; };
  // A lanes change, sent at once; Undo sends the lanes shown before it, and only while the record holds the lanes the
  // change left (lanesStill). Each sends only the lanes it changes, Card 1 first, null for each other (`lanes edit`): the
  // host keeps each other lane as its record holds it, past the lanes drawn too (tail: the lanes past Cards at once,
  // which come back when it is raised; `control lanes` keeps them, and so does an edit, so it is not sent). The lanes
  // drawn are a snapshot's, at most the cap shown, and the whole list sent dropped the rest: a Card 1 edit at cap 2
  // dropped Card 3's kinds, as did one sent after a `control lanes` the snapshot did not have yet.
  // An edit is longer than the whole list only by its nulls (`null` against `[]`), and an edit that changes every lane
  // has none: the longest edit, of 100 lanes of every kind, is that whole list, which fits the request. A starting
  // shape sends every lane drawn, none kept: it sets each lane, and a lane the snapshot shows as the shape has it may
  // hold other kinds on the host by now. It goes with `from` the record's lanes as the snapshot has them (held), so the
  // host changes nothing once a `control lanes` changed them since: else the shape would erase kinds the Board never
  // drew, and its Undo, made from the lanes drawn, could not put them back. Its Undo sends only the lanes it changed.
  const changed = (to, from) => JSON.stringify(to.map((l, i) => (JSON.stringify(l) === JSON.stringify(from[i]) ? null : l)));
  const sendLanes = (next, was, tail, held) => send('lanes', held ? ['edit', JSON.stringify(next), 'from', JSON.stringify(held)] : ['edit', changed(next, was)], null, ['lanes', ['edit', changed(was, next)]]);
  // The record's lanes past the n shown (up to SHOWN), each with its known kinds once; none past the last with kinds.
  function lanesPast(c, n) {
    const all = lanesOf(c, list(c && c.lanes).length), last = all.findLastIndex((l) => l.length > 0);
    return all.slice(n, last + 1);
  }
  // A kind given to lane i: before the kind at `before` of that lane, else last; taken off any place it had there.
  function placed(lanes, i, k, before) {
    const next = lanes.map((l) => l.slice()), l = next[i].filter((x) => x !== k), at = before == null ? -1 : l.indexOf(before);
    l.splice(at < 0 ? l.length : at, 0, k);
    next[i] = l;
    return next;
  }
  // A token in lane i, at place n: its number, its name, its up and down buttons and its ×. It takes a dragged kind
  // before it; dragged, it moves to where it is dropped. save: what makes each change (lanesView's), hold: the holder of
  // the kind picked from the tray.
  function laneToken(lanes, i, n, save, hold) {
    const h = S.ctx.h, l = lanes[i], k = l[n], t = h('span', `lanes-tok lk-${k}`);
    t.draggable = true; t.dataset.kind = k;
    t.append(h('span', 'lanes-rank', String(n + 1)), h('span', null, NAME[k]));
    const move = (to) => { const next = lanes.map((x) => x.slice()); next[i].splice(n, 1); next[i].splice(to, 0, k); save(next); };
    const up = button('↑', 'lanes-btn', `lane-${i + 1}-${k}-up`, `Move ${NAME[k]} up on Card ${i + 1}`, (e) => { e.stopPropagation(); move(n - 1); });
    const down = button('↓', 'lanes-btn', `lane-${i + 1}-${k}-down`, `Move ${NAME[k]} down on Card ${i + 1}`, (e) => { e.stopPropagation(); move(n + 1); });
    const x = button('×', 'lanes-btn', `lane-${i + 1}-${k}-off`, `Take ${NAME[k]} off Card ${i + 1}`, (e) => {
      e.stopPropagation(); save(lanes.map((y, j) => (j === i ? y.filter((z) => z !== k) : y.slice())));
    });
    up.disabled = n === 0; down.disabled = n === l.length - 1;
    t.append(up, down, x);
    // Kept across refreshes (parts/rules-place.js): dragstart and drop read the latest snapshot via on().
    on(t, 'dragstart', (e) => { e.stopPropagation(); e.dataTransfer.setData('text/plain', `${i}:${k}`); });
    t.addEventListener('dragover', (e) => e.preventDefault());
    on(t, 'drop', (e) => { e.preventDefault(); e.stopPropagation(); dropped(lanes, i, e.dataTransfer.getData('text/plain'), k, save, hold); });
    return t;
  }
  // A drop on lane i (before the kind `before`, else last): a kind from the tray ("<kind>"), or one moved from a lane
  // ("<lane>:<kind>"), which leaves the lane it was on. save and hold: as laneToken's.
  function dropped(lanes, i, data, before, save, hold) {
    const m = /^(?:(\d+):)?([a-z]+)$/.exec(String(data || ''));
    if (!m || !IDS.includes(m[2]) || m[2] === before) return;
    const from = m[1] == null ? null : Number(m[1]), base = from === null || from === i ? lanes : lanes.map((l, j) => (j === from ? l.filter((x) => x !== m[2]) : l));
    hold.laneHeld = null;
    save(placed(base, i, m[2], before));
  }
  // The tray: tap a kind, then a lane (Enter on each; Escape drops it), or drag it onto a lane. hold: the holder of the
  // kind picked, held: that kind.
  function laneTray(hold, held) {
    const h = S.ctx.h, tray = h('div', 'lanes-tray');
    tray.setAttribute('aria-label', 'Kinds of card');
    tray.append(h('span', 'board-label', 'Kinds'));
    KINDS.forEach(([k, name]) => {
      const t = choice(name, `lanes-kind-${k}`, held === k ? `${name}: now pick a lane` : `Pick ${name}, then a lane to give it`, held === k, () => { hold.laneHeld = held === k ? null : k; draw(); });
      t.classList.add('lanes-tok', `lk-${k}`); t.draggable = true;
      on(t, 'dragstart', (e) => e.dataTransfer.setData('text/plain', k));
      tray.append(t);
    });
    tray.append(h('span', 'rules-what', held ? `Now pick a lane to give it ${NAME[held]}.` : 'Drag a kind to a lane, or pick it, then a lane.'));
    return tray;
  }
  // The lanes view, for capNow cards at once (2 or more), under Cards at once. The whole queue goes through the lanes,
  // as the pick reads it (a card past the QUEUED listed can take a lane first), the lanes the belt holds (busy) not free.
  // A change keeps the record's lanes past capNow (tail), so raising Cards at once brings them back. With put (the
  // Presets editor's Lanes row: c holds the preset's lanes, hold its draft), a change is put(the lanes shown, then
  // tail) in place of a send: a preset with no cap keeps its lanes past the cap shown, and the editor's save cuts them
  // off a preset that holds a cap, as Apply refuses one that does. The row then has no choice of a lane that lends
  // itself: that is the editor's own row.
  function lanesView(c, capNow, put, hold) {
    const h = S.ctx.h, lanes = lanesOf(c, capNow), tail = lanesPast(c, lanes.length), lend = c.laneLend === true, box = h('div', 'lanes');
    const H = put ? hold : S, held = IDS.includes(H.laneHeld) ? H.laneHeld : null;
    if (put) EDIT_HOLD = hold;
    const save = put ? (next) => put(next.concat(tail)) :(next, from) => sendLanes(next, lanes, tail, from);
    const shape = shapeOf(lanes);
    box.append(h('span', 'board-from', 'Start from'), seg('Start from', ...SHAPES.map(([id, text, make]) => choice(text, `lanes-shape-${id}`, `Start from: ${text}`,
      !!shape && shape[0] === id, () => save(make(Math.min(capNow, SHOWN)), list(c.lanes))))));
    box.append(laneTray(H, held));
    const busy = busyNow(), slots = slotsNow(capNow, busy), { flow, none, wants } = laneFlow(lanes, capNow, lend, queueNow(), busy, slots);
    const grid = h('div', 'lanes-grid');
    lanes.forEach((l, i) => {
      const lane = h('div', 'lanes-lane'), top = h('div', 'lanes-top'), body = h('div', 'lanes-body'), now = h('div', 'lanes-now');
      top.append(h('span', 'lanes-name', `Card ${i + 1}`), h('span', 'rules-what', l.length ? plural(l.length, 'kind', 'kinds') : 'open'));
      if (l.length) l.forEach((_, n) => body.append(laneToken(lanes, i, n, save, H)));
      else body.append(h('div', 'lanes-open', 'Any kind: drop a kind here to narrow it'));
      lane.append(top, body, laneNow(now, flow, i, busy, slots, wants));
      lane.dataset.act = `lane-${i + 1}`;
      lane.setAttribute('aria-label', held ? `Card ${i + 1}: give it ${NAME[held]}` : `Card ${i + 1}`);
      if (held) { lane.tabIndex = 0; lane.setAttribute('role', 'button'); lane.classList.add('lanes-target'); }
      const give = () => { if (held) { H.laneHeld = null; save(placed(lanes, i, held, null)); } };
      // A lane is kept at a refresh (parts/rules-place.js): its press and its drop are its last draw's (on).
      on(lane, 'click', give);
      // Only a key on the lane itself: Enter on a token's button in it is that button's.
      on(lane, 'keydown', (e) => { if (e.target === e.currentTarget && held && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); give(); } });
      lane.addEventListener('dragover', (e) => e.preventDefault());
      on(lane, 'drop', (e) => { e.preventDefault(); dropped(lanes, i, e.dataTransfer.getData('text/plain'), null, save, H); });
      grid.append(lane);
    });
    box.append(grid);
    if (!put) box.append(h('span', 'board-label', 'A lane with nothing of its kinds queued'),
      seg('A lane with nothing of its kinds queued',
        choice('Stays free for them', 'lanes-lend-off', 'A lane with nothing of its kinds queued stays free for them', !lend, () => { if (lend) send('lanes', ['lend', 'off'], null, ['lanes', ['lend', 'on']]); }),
        choice('Lends itself to any card', 'lanes-lend-on', 'A lane with nothing of its kinds queued lends itself to any card', lend, () => { if (!lend) send('lanes', ['lend', 'on'], null, ['lanes', ['lend', 'off']]); })),
      h('span', 'rules-what', lend ? 'A lane lends itself to any card while nothing of its kinds is queued.' : 'A lane with kinds stays free until a card of its kinds is queued.'));
    box.append(queueView(flow, none));
    return box;
  }
  // The lanes the cards on the belt hold (lanesHeld, from 1), as indexes.
  const busyNow = () => new Set(list(S.d.lanesHeld).filter((n) => Number.isInteger(n) && n >= 1).map((n) => n - 1));
  // How many cards the pick may start now at cap cards at once: the cap less the cards on the belt counted against it
  // (building: a card in its land step that is not waiting is not counted, as in the loop's offcap(), though it keeps its lane in lanesHeld), as the pick
  // starts a card only below the cap; with no count in the snapshot, less the lanes held (busy).
  const slotsNow = (cap, busy) => Math.max(0, Math.max(cap, 1) - (Number.isInteger(S.d.building) ? S.d.building : busy.size));
  // The idle line of lane i when flow starts no card on it: it runs a card now (busy), else the belt is full (no slots,
  // though a card it would start is queued: laneFlow's wants), else nothing it runs is queued.
  const laneIdle = (i, busy, slots, wants) => (busy.has(i) ? 'it runs a card now' : !slots && wants(i) ? 'the belt is full: it waits for a card on the belt to end' : 'nothing it runs is queued');
  // Lane i's line (now, a .lanes-now): the card it would start now (laneFlow's flow), else laneIdle's reason.
  function laneNow(now, flow, i, busy, slots, wants) {
    const h = S.ctx.h, got = flow.find((f) => f.to === i);
    now.append(h('span', 'rules-what', 'would start now'));
    if (got) { const card = h('span', 'lanes-card'); card.append(dot(got.x.kind), cardName(got.x.x)); now.append(card); } else now.append(h('span', 'rules-what', laneIdle(i, busy, slots, wants)));
    return now;
  }
  // The queue's three parts, in this order, each its own list: [key, heading, count chip's words and tone, the cards'
  // test (a laneFlow item's to), each card's chip].
  const TIERS = [
    ['now', '1. Would start now', 'starts now', 'ok', (f) => typeof f.to === 'number', (f) => S.ctx.chip(`starts on Card ${f.to + 1}`, 'ok')],
    ['wait', '2. Waits for an open slot', 'waits for slot', 'info', (f) => f.to === 'wait', () => S.ctx.chip('waits for its lane', 'quiet')],
    ['never', '3. Stays in the queue (no lane runs its kind)', 'stays in queue', 'warn', (f) => f.to === 'never', () => S.ctx.chip('no lane runs it', 'warn')]];
  // "The queue now, through these lanes": a count of each part of the whole queue (flow, laneFlow's; Stays in the queue
  // only when it has a card), a warning for each kind no lane runs (or "Every kind has a lane"), then the first QUEUED
  // cards in pick order, each in its part's own list, with where it would start. A part none of whose cards is among
  // them lists its first card, so each part counted has its list.
  function queueView(flow, none) {
    const h = S.ctx.h, el = h('div', 'lanes-queue'), counts = h('div', 'lanes-counts');
    TIERS.forEach(([, , words, tone, of]) => { const n = flow.filter(of).length; if (n || tone !== 'warn') counts.append(S.ctx.chip(`${n} ${words}`, tone)); });
    el.append(h('h4', 'board-label', 'The queue now, through these lanes'), counts,
      h('span', 'rules-what', 'in pick order. A lane with kinds starts the first of its kinds, in its order, that has a card in the queue. A card starts on such a lane before an open lane, and on an open lane before a lane that lends itself.'));
    const alerts = h('div', 'lanes-alerts');
    if (none.length) none.forEach((k) => alerts.append(S.ctx.chip(`No lane runs ${NAME[k]}: they stay in the queue`, 'warn')));
    else alerts.append(S.ctx.chip('Every kind has a lane', 'ok'));
    el.append(alerts);
    if (!flow.length) { el.append(h('p', 'board-empty', 'Nothing is queued.')); return el; }
    const listed = flow.slice(0, QUEUED);
    TIERS.forEach(([key, title, , , of, chip]) => {
      const first = listed.filter(of), xs = first.length ? first : flow.filter(of).slice(0, 1), ol = h('ol', 'lanes-flow');
      if (!xs.length) return;
      ol.dataset.tier = key;
      xs.forEach((f) => {
        const li = h('li', 'lanes-q');
        if (typeof f.x.x.issue === 'number' && f.x.x.issue > 0) li.dataset.issue = String(f.x.x.issue);
        else if (typeof f.x.x.card === 'string' && f.x.x.card) li.dataset.card = f.x.x.card;
        li.append(dot(f.x.kind), h('span', 'lanes-kind', NAME[f.x.kind]), cardName(f.x.x), chip(f));
        ol.append(li);
      });
      const head = h('h5', 'board-label lanes-tier', title);
      head.dataset.tier = key;
      el.append(head, ol);
    });
    return el;
  }
  // The Lanes row's control: the lanes view at 2 or more cards at once; at 1 the one open lane and why, what it would
  // start now (or runs) and the queue through it. put: as lanesView's (the Presets editor's Lanes row), and hold its draft.
  function lanesCtl(c, capNow, put, hold) {
    const h = S.ctx.h;
    if (capNow >= 2) return lanesView(c, capNow, put, hold);
    const one = h('div', 'lanes-one'), lane = h('div', 'lanes-lane'), busy = busyNow(), slots = slotsNow(1, busy), { flow, none, wants } = laneFlow([[]], 1, false, queueNow(), busy, slots);
    lane.append(h('span', 'lanes-name', 'Card 1'), h('div', 'lanes-open', 'Any kind: the only lane'), laneNow(h('div', 'lanes-now'), flow, 0, busy, slots, wants));
    one.append(S.ctx.chip('Cards at once set to 1', 'quiet'), lane, h('span', 'rules-what', 'With one card at once there is one lane, and it runs every kind. The tray and the lanes show from 2 cards at once.'),
      queueView(flow, none));
    return one;
  }
  // The Lanes row, after Cards at once: the lanes in short (lanesShort), then the planner (lanesCtl). Only the Rules
  // panel's index shows the short form, in every view but Rules › Lanes (lanesIndex); the setup draws the row with no
  // index, so with the planner.
  function rulesLanes(el, c, capNow) {
    el.append(row('lanes', 'Lanes', 'What each card on the belt may run', lanesShort(c, capNow), lanesCtl(c, capNow)));
  }
  const SHORT = 6;  // the most lanes the short form names one by one
  // The lanes in short, with no page: the starting shape they are (else Custom) and each lane's kinds ("Card 1: 2
  // kinds · Card 2: open", the first SHORT, then how many more); at 1 card at once the one open lane.
  function lanesBrief(c, capNow) {
    const lanes = capNow >= 2 ? lanesOf(c, capNow) : [[]], shape = shapeOf(lanes);
    const each = lanes.slice(0, SHORT).map((l, i) => `Card ${i + 1}: ${l.length ? plural(l.length, 'kind', 'kinds') : 'open'}`);
    if (lanes.length > SHORT) each.push(`${lanes.length - SHORT} more`);
    return { shape: shape ? shape[1] : 'Custom', each: each.join(' · ') };
  }
  // The lanes in short (lanesBrief), hidden until lanesIndex shows it, and a link to Rules › Lanes.
  function lanesShort(c, capNow) {
    const h = S.ctx.h, el = h('div', 'lanes-short'), brief = lanesBrief(c, capNow);
    el.hidden = true;
    // The shape as a label, not a chip: the row's one chip is the planner's note at 1 card at once.
    el.append(h('span', 'board-label lanes-shape', brief.shape), h('span', 'rules-what', brief.each),
      button('Open the Lanes view', 'btn-quiet', 'lanes-open-view', 'Open Rules › Lanes, to give each lane its kinds', openView));
    return el;
  }
  // Rules › Lanes, from the link: the address's view, which the Rules views follow (rules-studio.js; in index.html also the
  // shell's own views, parts/ct-shell.js), then the focus on Cards at once, the view's first control. setTab pushes the
  // new address (address(), parts/app-tabs.js): Back gives the Rules view again.
  function openView() {
    S.ctx.setTab('rules', true, { view: 'lanes' });
    if (SH.paintViews) SH.paintViews();
    const to = document.querySelector('#panel-rules .rules-row[data-rule="cap"] button:not([disabled])');
    S.ctx.focusInto(to);
  }
  // Rules › Lanes (the address's ?view=lanes: parts/rules-studio.js): the Rules panel shows its Belt concurrency card
  // alone, Cards at once and the planner, whatever the search, the group picked or Modified from preset; in every other
  // view the Lanes row shows its short form in place of the planner. index() (parts/rules-rows.js) ends with it, at each
  // draw, search and group picked; rules-studio.js calls index() at a move into or out of Lanes. el: the panel's
  // .rules-side, as index() shows it.
  function lanesIndex(el) {
    const on = S.ctx.param('view') === 'lanes', lanes = el.querySelector('.rules-row[data-rule="lanes"]');
    if (!lanes) return el;
    const ctlBox = lanes.querySelector(':scope > .rules-ctl'), card = lanes.closest('.rules-group'), set = lanes.closest('.rules-set');
    ctlBox.querySelectorAll(':scope > .lanes-short').forEach((x) => { x.hidden = on; });
    ctlBox.querySelectorAll(':scope > .lanes, :scope > .lanes-one').forEach((x) => { x.hidden = !on; });
    el.querySelectorAll(':scope > .rules-hint, :scope > .rules-indexed > .rules-pick').forEach((x) => { x.hidden = on; });
    if (!on || !card || !set) return el;
    el.querySelectorAll('.rules-none').forEach((x) => { x.hidden = true; });
    el.querySelectorAll('.rules-set').forEach((x) => { x.hidden = x !== set; });
    set.querySelectorAll('.rules-group, .rules-split-grid').forEach((x) => { x.hidden = x !== card; });
    card.querySelectorAll('.rules-row').forEach((x) => { x.hidden = false; });
    return el;
  }
  // Cards at once set to `to` ('off': the default, CAP0) from `back`, the cap in force (rulesCap(), parts/rules-rows.js).
  // A lower cap drops the lanes past it (`control cap`), so its Undo puts the cap back and those lanes alone, null for
  // each lane kept, in one step (`cap <back> keep edit <lanes> from <lanes>`): a whole list sent beside its `from` list
  // went over the Board's control body limit (MAX_CONTROL_BODY, dashboard_server_base.py) at 100 lanes of every kind.
  // Bug: the cap and the lanes went as two steps, so when a save made since (another tab, `conveyor.sh`) refused one,
  // the other stayed saved; in one step the host saves both or nothing. The cap goes with keep: a `control lanes`
  // saved since can list lanes with kinds past `back`, and the host then refuses the cap rather than cut them.
  function capSend(c, back, to) {
    const was = list(c.lanes), keep = to === 'off' ? CAP0 : Number(to);
    const cut = was.length > keep ? ['edit', JSON.stringify(Array(keep).fill(null).concat(was.slice(keep)))] : [];
    return run([['cap', [to]]], words('cap', [to]), null, [['cap', [back, 'keep'].concat(cut)]]);
  }
  // An Undo that sends a list of lanes (a Lanes change's, or a lower cap's) stands only while the record holds the
  // lanes its change left: sent after `control lanes` changed them, it would overwrite those lanes. lanesLeft: those
  // lanes as text, from the host's answer rec (null: no answer read, so no Undo; undefined: the steps send no lanes).
  // lanesHeld: whether that Undo stands now. lanesStill: go when it stands, else a note on why it sends nothing.
  // lanesFrom: the steps with each lanes list sent as `lanes <list> from <those lanes>`, so the host changes nothing
  // when the lanes changed since, even when the Board has not read that change yet (`control lanes ... from`).
  // An edit's Undo keeps its form: `lanes edit <list> from <those lanes>` (`control lanes edit ... from`), and a lower
  // cap's too: `cap <n> keep edit <list> from <those lanes>` (capEdit; capSend()).
  const capEdit = (s) => Array.isArray(s) && s[0] === 'cap' && Array.isArray(s[1]) && s[1][2] === 'edit';
  // capOne: the Undo u (isUndo, panels/rules.js) as Last change here sends it. An older page's capSend() kept the
  // Undo of a lower cap as two steps, `cap <n> keep` then `lanes edit <list> [from <lanes>]`: sent so, the host saved the
  // cap and then refused the lanes once they changed since. That Undo becomes the one step capSend() now keeps; any
  // other Undo stays as it is.
  const capOne = (u) => (u.length === 2 && u[0][0] === 'cap' && u[0][1].length === 2 && u[0][1][1] === 'keep' && u[1][0] === 'lanes'
    && u[1][1][0] === 'edit' && (u[1][1].length === 2 || (u[1][1].length === 4 && u[1][1][2] === 'from'))
    ? [['cap', u[0][1].concat(u[1][1])]] : u);
  const isLanes = (s) => capEdit(s) || (Array.isArray(s) && s[0] === 'lanes' && Array.isArray(s[1]) && s[1][0] !== 'lend');
  const setsLanes = (u) => Array.isArray(u) && u.some(isLanes);
  const lanesText = (rec) => (rec && typeof rec === 'object' && Array.isArray(rec.lanes) ? JSON.stringify(rec.lanes) : null);
  const lanesLeft = (steps, rec) => (setsLanes(steps) ? lanesText(rec) : undefined);
  const lanesFrom = (steps, rec) => {
    const held = lanesLeft(steps, rec), head = (s) => s[1].slice(0, capEdit(s) ? 4 : s[1][0] === 'edit' ? 2 : 1);
    return typeof held === 'string' ? steps.map((s) => (isLanes(s) ? [s[0], head(s).concat(['from', held])] : s)) : steps;
  };
  const lanesHeld = (steps, held) => !setsLanes(steps) || (typeof held === 'string' && held === lanesText(ctl()));
  const lanesStill = (steps, held, go) => () => {
    if (lanesHeld(steps, held)) return go();
    say('Not undone: the lanes changed since that change. Its Undo would overwrite them.', null);
    return Promise.resolve(false);
  };
  // Escape drops a kind picked from the tray.
  document.addEventListener('keydown', (e) => {
    const holds = [S, EDIT_HOLD].filter((x) => x && x.laneHeld);
    if (e.key !== 'Escape' || !holds.length) return;
    holds.forEach((x) => { x.laneHeld = null; });
    draw();
  });
  window.DASH_APP.part('rules-lanes', function (shared) {
    ({ S, list, ctl, send, run, say, words, CAP0, button, choice, seg, plural, row, draw, on } = shared);
    SH = shared;  // its paintViews, set later by parts/rules-studio.js
    // lanesCtl and LANE_KINDS (the kinds' names): the Presets editor's Lanes row and its preview; lanesIndex: index();
    // laneFlow, slotsNow, laneIdle: dashboard-logic.rules-lanes.test.mjs.
    return { rulesLanes, lanesIndex, capSend, capEdit, capOne, lanesLeft, lanesFrom, lanesHeld, lanesStill, lanesCtl, lanesBrief, laneFlow, slotsNow, laneIdle, LANE_KINDS: KINDS };
  });
})();
