// SPDX-License-Identifier: Apache-2.0
// The Board (the owner chose the O2 mockup): the loop on the host's main checkout, steered from here. A
// control bar (the loop's state, and when paused who paused it and how to resume; "Pause after current" or
// "Resume <project>"; "Stop now and requeue N cards" with a second click; the weekly limit meter
// with the guard's mark; cards at once, the guard, the models and the judge are set on the Rules tab; today's landed
// count and cost are the machine head's tiles), then Push landed, Push now and Run full test suite with what they act
// on (pushTest), over Up Next and the Held groups (on a phone, Held closed to its heading and count
// until tapped). The cards being built, in review, that need the owner or that landed today are in Overview's On the
// belt, Needs you and Landed today, not in a column here. A card is dragged between Held and Queue, or onto a
// queued card to go before it; at phone width each card has Hold, Queue, Move up and
// Move down (the keyboard: arrow keys on a card). Each of these, and Pause after current and Resume <project>, acts on one click
// and the line that says it was done has Undo, which sends the opposite change. Stop now, which cannot be undone, acts
// on a second click that names what it ends. Every change is one
// POST control to the page's own host, which runs it on the Conveyor host; the record the host answers with is shown
// at once, and the loop's own state replaces it in about a minute. Cards glide to their new place when the board
// changes; never under reduced motion.
// Every open issue is on the Board. One that is not queued is in Held
// with why, one chip a reason: the origin of a control hold, the label that holds it back, the rule that skips
// it, a standing rule of the loop, an issue it waits on, a card of it, a parent not landed yet. The four an owner
// changes have one name each, everywhere (issue 415): Held by you, Held by a label, Skipped by a rule (a standing rule
// that names a rule too) and Waiting on #N; "Why an issue is held, and how to free it", in the ? Why held popover, says where each is changed.
// Held is grouped by
// reason, with a count a group (filtered by the one row over the columns); a group opens and closes, and a long one
// starts closed. A card held only by you is released as before. One held by a label is not queued by a drag: it
// offers "Remove the label and queue it" (naming the label), asks once to confirm, then removes the label on GitHub
// and releases it (POST control unlabel). One a standing rule excludes, with no label to remove, says so and is not
// queued from here; one a rule skips links to Rules. A card that waits on an open issue it depends on carries
// "Waiting on #N", each issue a link; one released while it
// still waits says so beside it at once ("Released from hold. Still waits on #N."), as the dependency guard keeps it
// unpicked. Every card in Held and Queue has "Depends on…": the owner types or picks open issues of the project it
// then depends on, each shown with its title as it is picked, or removes one its Depends on: lines name (×, its title
// beside it); the host writes the issue's `Depends on: #N` line (POST control depends), and the card says "Now waits
// on #N." until the next snapshot shows it. A cycle the host refuses is said as "#12 cannot wait on #15: #15 already
// waits on #12".
// Every card in Held and Queue shows its builder, reviewer and judge, each its own, the
// Judge's pick or the project's, and has Settings and Pick for me (seats(), parts/board-seats.js). The rows of
// Overview's On the belt, Needs you and Landed today show a card's own lines from this part (DASH_APP.cardFoot: its
// Done-when check, stalls, split and seats, and on the belt "Waiting behind #N" and the slot beyond the cap, foot() in
// parts/board-cards.js): a blocked card's seats are set before its Retry.
// The head filters open issues by queue, hold origin, label or rule, and work on the belt (counted()).
// Under it, each open parent issue is one row of its parts (parents(), parts/board-push.js).
// Its part (dashboard.sh, board): {repo (null: no record is on the host's main), state, reason (why it picks nothing | null), loop, control, cap, guard,
// modelSettings, limit, held, queue (room on the one the machine holds back: why, as "waiting for a machine slot: ..."), skipped, waits (issues waiting on another, with waitsFor), issuesError,
// building, review, waiting, blocked, landed (the day's newest; each with batch: the cards it landed with, itself among them | null;
// each card with seats: the seats the rule Pick settings gave it | null),
// today ({landed, usd, estimate}: every card of the day, counted and its usd added up, null when one has none;
// estimate true when a step of them is priced as an estimate, as a card's own estimate: its dollars then have `~`), open ({count, split, held: each with its reasons, umbrellas: each open parent with its parts} | null),
// unpushed (the landed cards origin lacks | null), fullTest (command, why, running, last | null), and checkRuns
// (only when a pack names checks.progress: each record's {repo, error}, or its run with repo, counts, done, all and leftSec;
// with repo null too, when the Board shows those runs under "No loop to steer"), areaPrefix, repos (every project on
// the host) and others ({repo: the same part} of every other project; none in the live feed's snapshot: askParts)}. With more than one project the machine head's
// Show picks the one shown (?project=, with ?repo=; with Show at every project the Board asks for a project), and
// names it; every change names it. One row filters every column by number or title,
// priority, area and label and sorts it by priority, number or time in the column, the choices but the text kept in the
// address too; a column the filter empties says so, with Clear.
// Its one part is drawn as three panels of the Overview tab (PANELS), each at its place there (order): Pause and stop
// (the control bar), Push and tests (pushTest and the check runs), and Held and queued issues (the follow-up split,
// filters, bulk actions and issue lists). Each panel has its own line, saying what an action in it did (say).
(function () {
  'use strict';
  const ARM_MS = 5000;  // Stop now, Remove the label, Push landed, Push now, Run full test suite and Push anyway wait this long for their second click
  const LONG = 8;       // a Held group longer than this starts closed
  const PAGE = 100;     // a column shows this many cards, then more on a click (the owner's figure for the Board)
  const STATES = {
    running: ['Running', 'ok'], paused: ['Paused', 'warn'], 'paused by guard': ['Paused by guard', 'warn'], 'paused by daily limit': ['Paused by daily limit', 'warn'],
    stopped: ['Stopped', 'bad'], 'control record unreadable': ['Settings not read', 'bad'], resuming: ['Resuming', 'quiet'],
  };
  const COLS = [['queue', 'Up Next, Build Order'], ['held', 'Held Back']];
  const STEP = { brief: 'getting ready', build: 'building', fix: 'fixing', tests: 'testing', landing: 'landing', push: 'pushing', issue: 'closing the issue' };
  // Held groups in display order. A hold's origin takes priority over other reasons (groupOf()).
  // approve: it waits for the owner's yes before its build, answered in Needs you.
  const KINDS = ['parents', 'new', 'you', 'changed', 'held', 'label', 'rule', 'standing', 'approve', 'card', 'parent', 'waits', 'other', 'landedOpen'];
  const S = { d: null, ctl: null, kept: new Map(), at: new Map(), shown: new Set(), from: 'board', heard: new WeakSet(), raw: null, ctx: null, armed: false, unarm: null, dragging: null, out: new Set(), keep: null, ctlAt: null, ctlHolds: false, issuesNow: null, moved: new Map(), floor: null, read: null, turned: false, lanesOpen: {}, lanesShown: {},
    groups: new Map(), filter: { text: '' }, text: null, unlabeled: new Set(), released: new Set(),
    dep: null, depText: '', depSaid: new Map(), selected: null, expanded: null, idle: null, bare: null, bareFor: null,  // render: the part that drew nothing, and the last part's text without readAt
    seats: null, picks: new Map(),  // the card whose Settings is open ({issue, draft}), and each card's Pick for me ({busy}, {data} or {error})
    dw: new Map(), dwOpen: new Set(),  // a card's Done-when items by card and check stamp ({busy, data, error}), and the cards whose line is open
    partsOpen: new Set(), casesOpen: new Set(),  // open parents; suite folds changed from their initial state
    merged: new Map(), count: null,  // the pull request a Merge GitHub took in each project (repo -> {number, at: its answer's time or null}), off the page (mergeCtl); the count pressed in the Status chip (statusChip())
    // out: the projects an action of this panel file is out for (send()); busy: one is out for the project on screen
    // (none drawn yet: for any), so its controls are off while another project's stay on.
    get busy() { return this.d ? this.out.has(this.d.repo) : this.out.size > 0; } };
  const CTL_HOLD_MS = 180000;  // an answer to Pause, Resume or Stop shows at most this long while no snapshot has its mode

  const num = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
  // A card waiting on a same-file card: that card's issue and where it is (blocked, queued, its step on the belt).
  const waitsOn = (w) => (w && typeof w === 'object' ? `waiting on ${typeof w.name === 'string' && w.name ? w.name : num(w.issue) !== null ? `#${w.issue}` : 'a card'}${w.state ? ` (${w.state})` : ''}` : 'waiting');
  const issues = (list) => (Array.isArray(list) ? list : []);

  // The control record in force here: the one the host last answered with, else the snapshot's.
  const ctl = () => S.ctl || (S.d.control && typeof S.d.control === 'object' ? S.d.control : null);
  // The mode a snapshot's own control record says (d: the snapshot's part), or null.
  const modeOf = (d) => (d && d.control && typeof d.control === 'object' && typeof d.control.mode === 'string' ? d.control.mode : null);
  // A card released since the snapshot, and not put in the order, takes the place pick gives it: follow-ups
  // first, then by priority, then the older issue by the host's createdAt (pick's oldest first; an issue moved from
  // another repo keeps its date, so its number does not stand for its age). One with no date goes after the dated ones.
  const rank = (x) => [x.followup ? 0 : 1, /^P[0-3]$/.test(x.priority) ? x.priority : 'P3',
    typeof x.created === 'string' && x.created ? x.created : '~', num(x.issue) ?? Infinity];
  const ahead = (a, b) => { const p = rank(a), q = rank(b); for (let i = 0; i < p.length; i++) if (p[i] !== q[i]) return p[i] < q[i]; return false; };
  // An issue that waits on an open issue it depends on is not in the pick order either: it goes after the
  // queue as "Waiting on #N". One forced past its wait (`control force`, the dependency guard off) is queued,
  // tagged "Forced past #N".
  const waiting = (x) => Array.isArray(x.waitsFor) && x.waitsFor.length > 0 && x.forced !== true;
  const forced = (x) => Array.isArray(x.waitsFor) && x.waitsFor.length > 0 && x.forced === true;
  // The open issues a card waits on, as its Held reason or the snapshot's waits name them.
  const waitsOf = (x) => { const r = issues(x.reasons).find((y) => y && y.kind === 'waits'); return issues(r ? r.waitsFor : x.waitsFor); };
  // Why an issue is held: the snapshot's reasons, with "you" as the record in force says (a hold or release answered
  // since the snapshot moves the card at once) and the rule that skips it. The snapshot's own "you" is kept as it
  // came: outside says someone outside the project opened the issue.
  function reasonsOf(x, mine) {
    // Keep unknown string kinds so Held Back shows them as Held: reason not known instead of dropping the hold.
    const base = issues(x.reasons).filter((r) => r && typeof r.kind === 'string' && r.kind && r.kind !== 'you');
    if (x.rule && !base.some((r) => r.kind === 'rule')) base.push({ kind: 'rule', rule: x.rule });
    if (base.some((r) => r.kind === 'split')) return issues(x.reasons);
    const you = issues(x.reasons).find((r) => r && r.kind === 'you') || { kind: 'you' };
    return mine.has(x.issue) ? [you].concat(base) : base;
  }
  // Search needs both held lists. Queue also merges the other columns before it applies control answers.
  function heldIssues(d, others = []) {
    const by = new Map();
    issues(d.open?.held).concat(issues(d.held), others).forEach((x) => {
      if (x) by.set(x.issue, Object.assign({}, by.get(x.issue), x));
    });
    return by;
  }
  window.DASH_APP.heldIssues = heldIssues;
  // Held, Queue and Waits as the record says. A card is in Held while anything holds it; the snapshot may list one
  // under several parts, and it is shown once. One a control answer moved between Held and Queue since the snapshot
  // came to its column when the host answered that move (S.moved; none when not known), even one moved back: not when
  // the snapshot saw it in a column, nor when a later answer moved another card.
  function lanesOf({ d, ctl: c, ctlAt, moved, issuesNow: nowLine }) {
    if (!d.queue || !d.held) return { held: d.held ? d.held.map((x) => Object.assign({ reasons: [{ kind: 'you' }] }, x)) : null, queue: d.queue || null, waits: [] };
    const by = heldIssues(d, d.queue.concat(issues(d.waits), issues(d.skipped)));
    const own = new Set(issues(d.held).map((x) => x.issue).concat(issues((d.control || {}).held))), mine = c ? new Set(issues(c.held)) : new Set(own);
    applyIssuesNow(d, by, mine, c, ctlAt, nowLine);
    const all = Array.from(by.values());
    all.forEach((x) => { x.reasons = reasonsOf(x, mine); });
    const free = all.filter((x) => !x.reasons.length);
    const waits = free.filter(waiting);
    const queued = new Set(d.queue.map((x) => x.issue));
    const order = issues((c || d.control || {}).order);
    const queue = free.filter((x) => !waiting(x) && queued.has(x.issue));
    free.filter((x) => !waiting(x) && !queued.has(x.issue)).forEach((x) => insertQueued(queue, x, order, ahead));
    const pinned = order.map((n) => queue.find((x) => x.issue === n)).filter(Boolean);
    // A card the answer in force puts in another column than the snapshot's own record does, with no time a seen answer
    // gave it (one the page never drew before that answer: queued since its last drawing, or held from another tab),
    // came to its column when the host had that answer (S.ctlAt; none when not known), never at its old snapshot time.
    const at = ctlAt ? new Date(ctlAt).toISOString() : null;
    const movedAt = (x) => (moved.has(x.issue) ? moved.get(x.issue) : c && (x.reasons.length > 0) !== (reasonsOf(x, own).length > 0) ? at : undefined);
    const came = (x) => { const t = movedAt(x); return t === undefined ? x : Object.assign({}, x, { since: t }); };
    return { held: all.filter((x) => x.reasons.length).map(came), queue: pinned.concat(queue.filter((x) => !order.includes(x.issue))).map(came), waits };
  }
  // Memoized by the inputs that affect S's lanes so cards() helpers and filter typing share one classification.
  let movedVer = 0, lanesCache = null;
  function lanes(state = S) {
    if (state !== S) return lanesOf(state);
    const { d, ctl: c, ctlAt, moved, issuesNow: nowLine } = S;
    if (lanesCache && lanesCache.d === d && lanesCache.ctl === c && lanesCache.ctlAt === ctlAt && lanesCache.moved === moved && lanesCache.movedVer === movedVer && lanesCache.issuesNow === nowLine) return lanesCache.out;
    const out = lanesOf(S);
    lanesCache = { d, ctl: c, ctlAt, moved, movedVer, issuesNow: nowLine, out };
    return out;
  }
  // A pinned card id (`control order`) names a card with no GitHub issue, so it is in no lane: the Queue shows it as its
  // id, as text, while that card is queued and the filter keeps it (pinLive). In Column order the Queue leads with its ready pinned issues (lanes(); a pinned issue that waits comes
  // after the ones not pinned): the card ids go among that lead at their places in the record's order, as pick() takes
  // them. Under a sort (sorted(), board-filters.js) the issues keep the sort and the card ids lead. Not dragged: Move up
  // and Move down swap it with the card id or lead issue drawn above or below it, and Unpin takes this one id out of the
  // order on the host, under its lock; Undo of each puts the ids it moved back (pinsBack). rows: the cards drawn for xs
  // (or the empty note, which a pin replaces). A pin's buttons read the order and the newest draw's lead (pinDrawn) when clicked: a kept pin (rows()) keeps its buttons.
  let pinDrawn = new Map();
  function withPins(xs, rows) {
    const h = S.ctx.h, order = issues((ctl() || {}).order), ids = pinIds();
    if (!ids.length) return rows;
    const end = xs.findIndex((x) => !order.includes(x.issue) || waiting(x)), top = sorted('queue') ? 0 : end < 0 ? xs.length : end;
    const drawn = pinDrawn = new Map(xs.slice(0, top).map((x, i) => [x.issue, rows[i]]));
    const shown = (o, d = drawn) => o.filter((n, i) => (typeof n === 'string' ? pinLive(n) : d.has(n)) && o.indexOf(n) === i);
    const now = () => issues((ctl() || {}).order), back = (was, moved) => (r) => pinsBack(was.map(String), moved, r);
    const move = (id, by) => {
      const o = now().slice(), was = o.slice(), at = shown(o, pinDrawn), k = at.indexOf(id), i = o.indexOf(id), j = o.indexOf(at[k + by]);
      if (k < 0 || j < 0) return;
      [o[i], o[j]] = [o[j], o[i]];
      send('order', ['--was', JSON.stringify(was.map(String))].concat(o.map(String)), null, null, back(was, [id, String(at[k + by])]));
    };
    const seq = shown(order), pins = new Map(ids.map((id) => {
      // board-acts, not board-moves: ct-board.css hides board-moves above phone width, and a pin has no drag in its place.
      const k = seq.indexOf(id), li = h('li', 'board-pin'), acts = h('div', 'board-acts'), sel = selKey({ card: id });
      li.dataset.card = id;
      acts.append(...[k > 0 ? button('Move up', 'btn-quiet', 'pin-up', `Move ${id} up in the pinned order`, () => move(id, -1)) : null,
        k < seq.length - 1 ? button('Move down', 'btn-quiet', 'pin-down', `Move ${id} down in the pinned order`, () => move(id, 1)) : null,
        button('Unpin', 'btn-quiet', 'unpin', `Unpin ${id}: pick takes it in its own order`, () => send('unpin', [id], null, null, back(now(), [id])))].filter(Boolean));
      const head = h('div', 'row-main bcard-top bcard-top-wrap');
      head.append(...selBox(li, sel, id), h('code', null, id), h('p', 'board-title', 'Pinned card with no GitHub issue'));
      li.append(head, acts);
      return [id, li];
    }));
    const placed = seq.map((n) => pins.get(n) || drawn.get(n)); return xs.length ? placed.concat(rows.slice(top)) : placed;
  }
  const kinds = (x) => issues(x.reasons).map((r) => r.kind);
  // Its card landed while push is off and is not pushed yet: done, waiting for the push, not held back.
  const notPushed = (x) => issues(x && x.reasons).some((r) => r && r.kind === 'card' && r.notPushed === true);
  const onlyMine = (x) => kinds(x).length > 0 && kinds(x).every((k) => k === 'you');
  // In Held only because it waits on another issue: nobody holds it back.
  const waitsOnly = (x) => kinds(x).length > 0 && kinds(x).every((k) => k === 'waits');
  const labelsOf = (x) => issues(x.reasons).filter((r) => r.kind === 'label').map((r) => r.label);
  // Removing its labels queues it: nothing holds it but labels (and you, which the removal releases too).
  const unlabelable = (x) => labelsOf(x).length > 0 && kinds(x).every((k) => k === 'label' || k === 'you');

  // The part, and the ids of the tab's panels drawn from it (PANELS): Board is the part's own id.
  const PART = 'board', LOOP = `${PART}-loop`, PUSH = `${PART}-push`;
  // The place and the page's ctx of one of the tab's panels (PANELS), once the page has drawn it.
  const elOf = (id) => (S.at.has(id) ? S.at.get(id).el : null);
  const cx = (id) => (S.at.has(id) ? S.at.get(id).ctx : S.ctx);
  // Each of the tab's panels (or only the one panel redrawn) works its length out again: rows came or went (a group opened, a card moved).
  const relength = (only) => {
    if (only) { const p = S.at.get(only); if (p) p.ctx.relength(); return; }
    S.at.forEach((p) => p.ctx.relength());
  };
  // The board's line: what was asked or done, with Undo after a change easily undone (undo sends its opposite). Each of
  // the tab's panels has its own (in Board, over the columns): the line shows in the panel the action came from (where,
  // by default S.from: the panel last clicked, typed or dropped in), so a panel folded away never holds what another
  // panel's action said, and the other panels' lines are emptied. A card's own lines on a row of On the belt, Needs
  // you or Landed today (foot, parts/board-cards.js) have a line of their own too (where: foot:<panel>:<repo>:<card>),
  // which those lines draw again from S.said each time they are drawn.
  // S.said: the text, the Undo the line shows and its panel, which a refused change keeps (wait). A line with no Undo
  // (the build machine's own reply among them) is drawn by the Board's shared text part: a code span with no backticks.
  // A line already made of parts (the selection's result, parts/board-select.js) goes in as it is.
  // repo: the project the line is about (by default the one on screen). A line about another project (an answer, a
  // refusal or a failure that came after another project was picked) does not replace the line of the project on
  // screen while that line has an Undo or a change of that project is out (busy).
  function drawNotes() {
    S.at.forEach(({ el }, id) => {
      const n = el.querySelector('.board-note');
      if (n) n.replaceChildren(...saidParts(id));
    });
    document.querySelectorAll('.board-foot > .board-note').forEach((n) => n.replaceChildren(...saidParts(n.dataset.where)));
  }
  function say(text, undo, where = S.from, repo = S.d && S.d.repo) {
    if (S.d && repo !== S.d.repo && S.said && S.said.repo === S.d.repo && (S.said.undo || S.busy)) return;
    S.said = { text, undo: undo || null, where, repo };
    drawNotes();
  }
  // A change refused while another is out: its Wait keeps the Undo that line had, as nothing was undone.
  const { wait, clearWait } = window.DASH_APP.waitLine(S, say, drawNotes);
  // The parts of the line of the panel with that id: S.said when it is that panel's, else none.
  function saidParts(id) {
    const s = S.said;
    if (!s || s.where !== id) return [];
    return [s.undo ? S.ctx.undoLine(s.text, s.undo) : typeof s.text === 'string' ? window.DASH_APP.text.fill(document.createElement('span'), s.text, null, new Set(), 'notes') : s.text];
  }
  // A panel's line (id: the panel's), with what an action there said last (S.said): a panel built again after its
  // loading state keeps an answer that came while it loaded.
  const noteLine = (id) => { const n = S.ctx.h('p', 'board-note'); n.setAttribute('aria-live', 'polite'); n.append(...saidParts(id)); return n; };
  const doneText = (action, said, args, here) => (action === 'merge-pr' && said ? said : action === 'now' && here ? nowSaid(args[0]) : 'Done. The Board shows it in about a minute.');  // an ok action's line: a Merge shows the build machine's own reply (merged, or merged already), Start now what still stops it in the project on screen (nowSaid)
  // One action to the page's host. A control action's answer is the record as it now stands. One at a time for each
  // project: while an action is out for it (S.out), its controls are off and no other is sent to it, so a second click
  // cannot resend what the first sent (two raises of the cap from the same number would be one raise). undo: what Undo on the line sends, once done;
  // it is called with the project this change went to, and sends to that one even after another project is picked.
  // A whole order is built from the pins shown and names them (--was): the host refuses it when it holds others, such
  // as a pin set elsewhere that this page has not shown yet. While a change from Rules to the same project is out, it waits, as that answer can move a pin (DASH_APP.control). An unpin waits too: an order out from the pins before it would pin again
  // what it unpins, if the host saved the unpin first. again: the Undo the line keeps when the host refuses this one
  // (an Undo refused as the pins changed since, which can be clicked again once the newest pins are shown). from: the
  // panel whose line says the answer, for a send that follows another one (sendAll); by default the panel acted in last.
  function send(action, args, done, repo, undo, again, from) {
    // Every action names the project it is for: the one on screen when it was asked for, or the card's own (Needs
    // you). An answer that comes after another project was picked is that project's record: it is not shown.
    const to = repo || S.d.repo;
    if (S.out.has(to) || ((action === 'order' || action === 'unpin') && window.DASH_APP.control.out(to))) return wait(to);
    // Its answer shows in the panel it was asked from, whatever panel is clicked while it is out.
    const where = from || S.from, tell = (text, u) => say(text, u, where, to);
    // A refusal that comes after another project was picked names the project it is for, as the line shows over that one.
    const notDone = () => (S.d && to !== S.d.repo ? `Not done for ${to}: ` : 'Not done: ');
    S.out.add(to); window.DASH_APP.control.sending(1, to); draw();
    tell('Sending…');
    const free = (ok) => { S.out.delete(to); window.DASH_APP.control.sending(-1, to); draw(); return ok; };
    return S.ctx.post('control', { action, args, repo: to }).then((r) => window.DASH_APP.textOrStatus(r).then((t) => {
      const said = String(t).trim();
      if (!r.ok) { tell(`${notDone()}${said ? S.ctx.refusal(said) : `the build machine answered ${r.status}`}`, again || null); return false; }
      const here = !!S.d && to === S.d.repo;  // no S.d: sent from Health before any Board panel was drawn
      const ms = answerRecord(action, to, said, r, here);
      tell(doneText(action, said, args, here), here && undo ? () => undo(to) : null);
      if (done && here) done(ms);
      return true;
    })).then(free, (e) => { tell(e?.localError || `${notDone()}${window.DASH_APP.NO_ANSWER}.`); return free(false); });
  }
  // An ok answer of send(): the control record it brought, if any, stands here (here: its project is on screen) or is
  // kept for its project. Returns when the page's host had the answer (X-Answered-At: its clock, in whole seconds
  // rounded up), in ms, or null. A snapshot the collector began at or after it read the record, and the issues, after
  // this change.
  function answerRecord(action, to, said, r, here) {
    let rec = null;
    try { rec = JSON.parse(said); } catch { /* not a record: the answer is text */ }
    const at = Number(r.headers && typeof r.headers.get === 'function' ? r.headers.get('X-Answered-At') : NaN);
    const ms = Number.isFinite(at) && at > 0 ? at * 1000 : null;
    if (rec && typeof rec === 'object' && typeof rec.mode === 'string') {
      const holds = action === 'pause' || action === 'resume' || action === 'stop';
      if (here) heard(rec, ms, holds); else keepFor(to, rec, ms, holds);
      window.DASH_APP.control.answered(hear, to, rec, ms, holds);
    }
    return ms;
  }

  // The record a control answer brought (ms: when the host had it, or null) stands as the one in force here, as long
  // as the Board's own answer does (render). Each card it moves into or out of Held came to its column then; the
  // others keep their time (a card the page did not draw before it takes the answer's time in lanes()). holds: the
  // answer is to Pause, Resume or Stop (S.ctlHolds: render holds only such an answer against a snapshot of another mode).
  function heard(rec, ms, holds, state = S) {
    const inHeld = () => new Set(issues(lanes(state).held).map((x) => x.issue));
    const was = inHeld();
    state.ctl = rec; state.ctlAt = ms; state.ctlHolds = holds === true;
    const now = inHeld(), when = ms ? new Date(ms).toISOString() : null;
    let changed = false;
    new Set([...was, ...now]).forEach((n) => { if (was.has(n) !== now.has(n)) { state.moved.set(n, when); changed = true; } });
    if (changed) movedVer += 1;
  }
  // One the Rules panel was answered with is drawn as the Board's own for the project shown; one for another project is kept for it (S.kept) until it is picked again (render). The line's Undo stays: an Undo of a change to the pins works out what it sends from the newest pins when it is clicked (pinsBack).
  const keepFor = (repo, rec, ms, holds) => {
    const k = S.kept.get(repo);
    if (k && k.d) heard(rec, ms, holds, k);
    else S.kept.set(repo, { floor: null, ctl: rec, ctlAt: ms, ctlHolds: holds === true });
  };
  // One heard before the Board has a part (another tab's snapshot holds none) is kept too: render takes it at the first draw.
  const hear = (repo, rec, ms, holds) => { clearWait(repo); if (S.d && repo === S.d.repo) { heard(rec, ms, holds); draw(); } else keepFor(repo, rec, ms, holds); };
  window.DASH_APP.control.hear(hear);
  window.DASH_APP.control.idle(clearWait);

  // ---- moving cards between Held and Queue ----
  // Hold and Queue undo each other.
  function hold(item) { const n = String(item.issue); send('hold', [n], null, null, (r) => send('release', [n], null, r)); }
  // Released before a queued card: its place in the order is set while it is still held, and only then is it
  // released, so a loop that picks between the two never takes it ahead of where it was put. Both name the project
  // the card was moved in, whichever is picked while the first is out.
  // A card released while an issue it depends on is open says so beside it at once (S.released), for as long as it
  // still waits, in the project it was released in: another project picked forgets it.
  function release(item, before) {
    const n = String(item.issue), done = () => { if (waitsOf(item).length) S.released.add(item.issue); };
    const undo = (r) => send('hold', [n], null, r);
    if (!before) { send('release', [n], done, null, undo); return; }
    const repo = S.d.repo;
    place(item, before).then((ok) => { if (ok) send('release', [n], done, repo, undo); });
  }
  // A held card dropped on the queue: released when only the owner holds it. A label, a rule or a standing rule is not
  // undone by a drag: the card says what to do instead.
  function dropOnQueue(item, before) {
    const t = `#${item.issue}`, um = slicesOf(item);
    if (um.length) { say(`${t} is not built itself: it closes when ${um.map((n) => `#${n}`).join(', ')} land. Queue those instead.`); return; }
    if (onlyMine(item)) { release(item, before); return; }
    if (unlabelable(item)) say(`A label holds ${t} (${labelsOf(item).join(', ')}): use "Remove the label and queue it" in the Issue Inspector.`);
    else if (kinds(item).includes('standing')) say(`A rule of Conveyor's own skips ${t}: you cannot queue it from the Board.`);
    else if (kinds(item).includes('rule')) say(`A rule skips ${t}. To queue it, change the rule in Rules.`);
    else say(`Other holds also keep ${t} held: ${chipsOf(item).join(', ')}.`);
  }
  // The issue goes before `before` in the queue: the order sent is the queue up to it, and every issue the record
  // already put first, so nothing that was ordered loses its place. A pin on an open issue that is not queued (held,
  // as Order first in All open issues can pin one) and a pin above every open issue (filed after the snapshot's list
  // was read, so not in the queue yet) are kept too, as the engine keeps them, and so is a pinned card id
  // (`control order`), which is in no issue queue: it goes after every pin the
  // record had above it and before every pin the record had below it, so it moves past none of them. The issue moved does
  // not set that place, as it can now be anywhere; but when it was above the newer pin and still is in that place, the
  // newer pin stays after it.
  function place(item, before) {
    const q = lanes().queue || [];
    const rest = q.filter((x) => x.issue !== item.issue);
    const at = before ? rest.findIndex((x) => x.issue === before.issue) : rest.length;
    if (at < 0) return Promise.resolve(false);
    rest.splice(at, 0, item);
    const pinned = issues((ctl() || {}).order);
    const last = Math.max(at, ...rest.map((x, i) => (pinned.includes(x.issue) ? i : -1)));
    // The pins before the move: Undo puts back the pins it moved, pinned or unpinned as they were in it (pinsBack).
    const was = pinned.map(String);
    const listed = S.d.open && Array.isArray(S.d.open.issues) ? S.d.open.issues.map((x) => x && x.issue) : null;
    const heldNow = new Set(issues(lanes().held).map((x) => x.issue));
    const open = (n) => heldNow.has(n) || (listed && (listed.includes(n) || n > Math.max(0, ...listed)));
    // The issue moved is placed by the move itself, never kept as a pin of its own as well.
    const fresh = pinned.filter((n) => n !== item.issue && (typeof n === 'string' || (open(n) && !q.some((x) => x.issue === n)))).map(String);
    const out = rest.slice(0, last + 1).map((x) => String(x.issue));
    const moved = String(item.issue), wasAt = was.indexOf(moved);
    const kept = (m) => m !== moved && out.includes(m), placeOf = (m) => out.indexOf(m);
    for (const n of fresh) {
      const k = was.indexOf(n), i = out.indexOf(moved);
      const lo = Math.max(-1, ...was.slice(0, k).filter(kept).map(placeOf)) + 1;
      const hi = Math.min(out.length, ...was.slice(k + 1).filter(kept).map(placeOf));
      out.splice(wasAt >= 0 && wasAt < k && i >= lo && i < hi ? i + 1 : lo, 0, n);
    }
    // Undo puts back the issue moved and each pin this dropped (a held issue is in no queue), and unpins those this
    // pinned, in the newest pins (pinsBack).
    const changed = out.filter((n) => n === moved || !was.includes(n)).concat(was.filter((n) => !out.includes(n)));
    const back = (r) => pinsBack(was, changed, r);
    return send('order', ['--was', JSON.stringify(was)].concat(out), null, null, back);
  }
  function shift(item, by) {
    const q = lanes().queue || [], i = q.findIndex((x) => x.issue === item.issue), to = i + by;
    if (sorted('queue') || i < 0 || to < 0 || to >= q.length) return;
    place(item, by < 0 ? q[to] : q[to + 1] || null);
  }

  // ---- the control bar ----
  function button(text, cls, act, label, fn) {
    const b = S.ctx.h('button', `btn ${cls || ''}`.trim(), text);
    b.type = 'button'; b.dataset.act = act; b.setAttribute('aria-label', label || text);
    b.addEventListener('click', fn);
    return b;
  }
  function projectState(d, h) {
    // What the next pick does, and who stopped the picks (why: in one line, with how to start them again), as Start now says it too.
    const { st, why } = pickState();
    const [said, tone] = STATES[st] || [window.DASH_APP.stateLabel(String(st || 'not read')), 'quiet'];
    // A loop paused while a check run goes is paused for it.
    const word = st === 'paused' && running() ? `Paused for ${running().name}` : said;
    const state = h('div', 'board-state');
    state.dataset.state = st || '';
    const chip = S.ctx.chip(word, tone);
    state.append(h('span', 'board-label', 'This project'), chip);
    const c = ctl();
    if (c && c.mode === 'pause' && typeof c.pauseUntil === 'string' && c.pauseUntil && window.DASH_APP.timedPause) {
      const rc = window.DASH_APP.timedPause.chip(h, S.ctx, c.pauseUntil);
      if (rc) state.append(rc);
    }
    if (d.loop === false) state.append(S.ctx.chip('Not running on the build machine', 'quiet'));
    // The commit the running loop started on, so a loop left on old code is seen: on the state's hover and tap, never
    // as a code on the bar.
    else if (d.commit) S.ctx.tip(chip, `${word}: Conveyor started on its code of commit ${d.commit.slice(0, 7)}`);
    if (st === d.state && d.reason) state.append(h('span', 'board-from', d.reason));
    if (why) state.append(S.ctx.text.fill(h('span', 'board-paused'), why, null, new Set(), 'paused'));
    return state;
  }
  function bar() {
    const d = S.d, h = S.ctx.h, c = ctl();
    const mode = c ? c.mode : null;
    const el = h('div', 'board-bar');
    el.append(projectState(d, h));
    // Each control names the project it acts on, and Stop now its cost: how many cards in progress it sends back to
    // the queue (the snapshot's building and review cards). A card the engine's stop leaves running (stays, from the server: landed, filing
    // its follow-ups, the slices of a split or landing, or filed them) is not counted.
    const acts = h('div', 'board-acts'), repo = d.repo;
    const ends = (x) => x.stays !== true;
    const live = issues(d.building).filter(ends).length + issues(d.review).filter(ends).length;
    const cost = `${live} ${live === 1 ? 'card' : 'cards'}`;
    // Pause and Resume undo each other; Stop now cannot be undone (the work in progress is lost): its second click says so.
    if (mode === 'run') {
      acts.append(button('Pause after current', 'btn-quiet', 'pause', `Pause ${repo} after current: the cards in progress finish, and Conveyor picks nothing new`, () => send('pause', [], null, null, (r) => send('resume', [], null, r))));
      const reset = d.guard && typeof d.guard.fiveHourResetsAt === 'string' ? d.guard.fiveHourResetsAt : null;
      if (window.DASH_APP.timedPause) acts.append(window.DASH_APP.timedPause.select(h, 'pause-timed', `Pause ${repo} for a set time`, reset, (args) => send('pause', args, null, null, (r) => send('resume', [], null, r))));
    }
    // Its Undo is read when clicked: a kept Resume (rows()) is the same button when paused and when stopped.
    else acts.append(button(`Resume ${repo}`, 'btn-primary', 'resume', `Resume ${repo}: Conveyor picks again`, () => send('resume', [], null, null, (ctl() || {}).mode === 'pause' ? (r) => send('pause', [], null, r) : null)));
    const armed = S.armed === 'stop';
    const stop = button(armed ? `Click again: stop and requeue ${cost}` : `Stop now and requeue ${cost}`, 'btn-final', 'stop', armed ? `Click again to stop now and send ${cost} back to the queue` : `Stop now: the ${cost} in progress end and go back to the queue`, () => {
      // Read when clicked: a kept Stop now (rows()) is the node of the draw before its first click.
      if (S.armed !== 'stop') { arm('stop'); return; }
      S.armed = false; draw(); send('stop', []);
    });
    stop.disabled = mode === 'stop';
    stop.setAttribute('aria-pressed', String(armed));
    if (armed) stop.dataset.armed = '';
    acts.append(stop);
    el.append(acts);
    // What the two controls do, printed under them at phone width (ct-base.css, .phone-note), where no hover text shows.
    // Stopped, Stop now is disabled, so the note says nothing of it.
    el.append(h('p', 'phone-note', `${mode === 'run' ? 'Pause after current: the cards in progress finish, and Conveyor picks nothing new.' : `Resume ${repo}: Conveyor picks again.`}${mode === 'stop' ? '' : ' Stop now: the cards in progress end and go back to the queue.'}`));
    el.append(weeklyLimit(d, h));
    return el;
  }
  function weeklyLimit(d, h) {
    // The weekly limit with the guard's mark on it (the guard is set on the Rules tab): the guard of the record the
    // state above was read with (stateRecord), so the pause line and the meter never name two guards.
    const g = stateRecord().g, guard = g && num(g.guard) !== null ? g.guard : null;
    const DA = window.DASH_APP, R = window.BELT_RULES;
    const rows = R && R.weeklyMeters ? R.weeklyMeters(DA.partData('machine'), d, DA.partData('health'), DA.partData('belt')?.cards, d.repo, DA.use('seat-menus', {})) : [];
    const list = rows.length ? rows : [{ cli: 'claude', label: 'Claude weekly limit used', shortLabel: 'Claude', pct: d.limit && num(d.limit.pct) !== null ? Math.round(d.limit.pct) : null, rawPct: d.limit && num(d.limit.pct) !== null ? d.limit.pct : null, readAt: d.limit?.readAt || null, guard }];
    const wrap = h('div', 'board-limits');
    wrap.dataset.key = 'limits';
    const claudeCount = list.filter((r) => r.cli === 'claude').length;
    for (const r of list) {
      const hasWeek = num(r.pct) !== null, hasFive = !hasWeek && num(r.fiveHourPct) !== null, rGuard = r.cli === 'claude' ? (r.guard ?? (claudeCount === 1 ? guard : null)) : null;
      const pct = hasWeek ? r.pct : hasFive ? r.fiveHourPct : null, rawPct = hasWeek ? (r.rawPct ?? pct) : pct, lim = h('div', 'board-ctl');
      lim.dataset.key = `limit:${r.cli}`;
      lim.dataset.figure = r.cli === 'claude' ? 'limit' : `limit-${r.cli}`;
      const meter = h('span', 'board-meter');
      meter.setAttribute('role', 'img');
      meter.setAttribute('aria-label', `${pct === null ? `${r.shortLabel} weekly limit not read` : `${Math.round(pct)} percent of the ${r.shortLabel} ${hasFive ? 'five-hour' : 'weekly'} limit used`}${hasWeek && rGuard !== null ? `, Conveyor pauses when the weekly limit reaches ${rGuard} percent` : ', no automatic pause set'}`);
      const track = h('span', 'meter'), fill = h('span', 'meter-fill');
      fill.style.transform = `scaleX(${pct === null ? 0 : Math.max(0, Math.min(100, pct)) / 100})`;
      track.append(fill); meter.append(track);
      if (hasWeek && rawPct !== null && rGuard !== null && rawPct >= rGuard) meter.classList.add('over');
      if (hasWeek && rGuard !== null) { const mark = h('span', 'board-guard'); mark.style.left = `${rGuard}%`; meter.append(mark); }
      lim.append(h('span', 'board-label', r.label), meter, h('span', 'board-value', hasWeek ? `${Math.round(pct)}%` : hasFive ? `${Math.round(pct)}% (5h)` : 'not read'));
      const useLimitState = r.cli === 'claude' && d.limit && (claudeCount === 1 || !r.readAt || r.readAt === d.limit.readAt);
      const baseState = useLimitState ? d.limit.state : null;
      const state = baseState === 'stale-held' || baseState === 'backoff' ? baseState : (r.error ? 'stale' : baseState || null);
      const age = pct === null
        ? (r.error ? h('span', 'board-from', r.error) : null)
        : S.ctx.text.limitAge(r.cli === 'claude' && !r.readAt ? d.limit : { readAt: r.readAt, state, error: r.error || null });
      if (age) lim.append(age);
      if (r.cli === 'claude' && rGuard === null) lim.append(h('span', 'board-from', 'no automatic pause set'));
      else if (r.cli === 'claude' && d.guard && d.guard.missing) lim.append(h('span', 'board-from', 'no reading on the build machine: nothing pauses for the limit'));
      wrap.append(lim);
    }
    return wrap;
  }
  // A two-step control (Stop now, Remove the label): the first click arms it, the second acts; it forgets the first
  // after ms (Close issue on the Queue page's bar waits longer: guarded() in parts/board-push.js). One arming at a time:
  // a first click that takes it from another control (Health's pair) draws Health again too, as that one's timer ends here.
  function arm(what, ms = ARM_MS) {
    const was = S.armed;
    S.armed = what; draw();
    if (was && was !== what) shared.armRedraw();
    if (S.unarm) window.clearTimeout(S.unarm);
    S.unarm = window.setTimeout(() => { if (S.armed === what) { S.armed = false; draw(); shared.armRedraw(); } }, ms);
  }
  // The check runs (each record's pack's checks.progress, as its snapshot gives it, with its repo): while one runs
  // and for an hour after it ends (the snapshot drops it after that), its name, commit, elapsed time, lanes done of
  // all, the counts, the time left once the host estimates it, the failed lanes, the running lanes with how long each
  // has run, and every lane in a list that shows LANES at a time. The record's repo names a run of a record the
  // Board does not steer. Nothing without one. The times that count on are in [data-from]: tick() moves them.
  const LANES = 5;
  const runs = () => issues(S.d.checkRuns).filter((r) => r && typeof r === 'object');
  const running = () => runs().find((r) => r.repo === S.d.repo && !r.error && r.ended == null) || null;
  const at = (iso) => { const t = typeof iso === 'string' ? Date.parse(iso) : NaN; return Number.isNaN(t) ? null : t; };
  // A time from iso to now that tick() keeps counting.
  function counting(iso) {
    const el = S.ctx.h('span', 'board-took', S.ctx.took((Date.now() - at(iso)) / 1000));
    el.dataset.from = iso;
    return el;
  }
  function checkTiles() { return runs().map(checkTile); }
  // more: the host has other projects, picked under Show in the machine head.
  const noLoop = (ctx, more) => ctx.state('empty', 'Nothing to steer here', `Conveyor did not run on this project on the build machine yet, so there is nothing to steer.${more ? ' Pick a project under Show, above the tabs.' : ' Start Conveyor there, and its cards show here.'}`);
  function checkTile(r) {
    const h = S.ctx.h, key = String(r.repo);
    const tile = h('section', 'board-checkrun');
    tile.dataset.figure = 'checkrun';
    tile.dataset.repo = key;
    tile.setAttribute('aria-label', 'Check run');
    const label = r.repo === S.d.repo ? 'Check run' : `Check run, ${r.repo}`;
    if (r.error) { tile.append(h('span', 'board-label', label), h('span', 'warn-note', String(r.error))); return tile; }
    const lanes = issues(r.lanes);
    const start = at(r.started), end = r.ended == null ? null : at(r.ended);
    const head = h('div', 'board-check-head');
    head.append(h('span', 'board-label', label), h('span', 'board-value', String(r.name || '')), h('code', null, String(r.sha || '').slice(0, 7)),
      start === null ? h('span', null, '') : r.ended == null ? counting(r.started) : h('span', null, end === null ? '' : S.ctx.took((end - start) / 1000)));
    // Its result once it ended: fail, the other result, or none.
    if (r.ended != null) head.append(S.ctx.chip(...(r.result === 'fail' ? ['Failed', 'bad'] : r.result ? ['Passed', 'ok'] : ['Ended', 'quiet'])));
    if (num(r.leftSec) !== null && r.ended == null) head.append(h('span', 'push-sub', `~${S.ctx.took(r.leftSec)} left`));
    const view = window.DASH_APP.use('board-push-view', { S, num });
    tile.append(head, ...view.progress(r));
    appendLanes(tile, key, lanes, view.laneChip);
    return tile;
  }
  function appendLanes(tile, key, lanes, laneChip) {
    const h = S.ctx.h, lane = (l) => S.ctx.text.named('lane', String(l.name));
    const failed = lanes.filter((l) => l && l.state === 'failed');
    if (failed.length) {
      const p = h('p', 'board-check-failed', 'Failed: ');
      failed.forEach((l, i) => p.append(...(i ? [', '] : []), lane(l)));
      tile.append(p);
    }
    // A running lane's name, then how long it has run, counting on.
    const ran = (l) => (at(l.started) === null ? [lane(l)] : [lane(l), ' (', counting(l.started), ')']);
    const run = lanes.filter((l) => l && l.state === 'running');
    if (run.length) {
      const p = h('p', 'board-check-running', 'Running: ');
      run.forEach((l, i) => p.append(...(i ? [', '] : []), ...ran(l)));
      tile.append(p);
    }
    const det = h('details', 'board-check-lanes'), ul = h('ul', 'board-check-list');
    det.append(h('summary', null, `Every lane (${lanes.length})`), ul);
    det.open = S.lanesOpen[key] !== false;
    det.addEventListener('toggle', () => { S.lanesOpen[key] = det.open; relength(); });
    // Show all keeps 'all', not a count: its button, kept in place (board-rows.js), shows every lane of a later run too.
    const shown = S.lanesShown[key] === 'all' ? lanes.length : S.lanesShown[key] || LANES;
    ul.append(...lanes.slice(0, shown).map((l) => {
      const li = h('li');
      li.append(lane(l));
      li.dataset.lane = String(l.name);  // its key in place (board-rows.js), so a refresh keeps each lane's own row
      if (l.state === 'running') { if (at(l.started) !== null) li.append(counting(l.started)); }
      else if (num(l.sec) !== null) li.append(h('span', 'push-sub', S.ctx.took(l.sec)));
      li.append(laneChip(l.state));
      return li;
    }));
    if (lanes.length > shown) {
      det.append(button('Show more', 'btn-quiet', 'lanes-more', `Show ${LANES} more lanes`, () => { S.lanesShown[key] = (S.lanesShown[key] || LANES) + LANES; draw(); }),
        button(`Show all (${lanes.length})`, 'btn-quiet', 'lanes-all', `Show all ${lanes.length} lanes`, () => { S.lanesShown[key] = 'all'; draw(); }));
    }
    tile.append(det);
  }
  // Held, grouped by reason: a count a group, open and closed by the owner (a long one starts closed). got: the held
  // cards the filter keeps; all: every held card; cards: the held cards with no GitHub issue (heldCardsOf).
  // was: the column's Show more as drawn before, kept (ctx.more).
  function drawHeld(col, got, all, cards, was) {
    const h = S.ctx.h, box = col.querySelector('.board-groups');
    // The filter searches every held card; the matches, group by group, are then shown PAGE at a time.
    const order = (a, b) => groupRank(groupOf(a)) - groupRank(groupOf(b)) || groupOf(a).localeCompare(groupOf(b));
    const shown = got.slice().sort(order);
    const count = (list) => { const m = new Map(); list.forEach((x) => { const k = groupOf(x); m.set(k, (m.get(k) || 0) + 1); }); return m; };
    const matches = count(shown), total = count(all);
    // Each group, its cards and the column's note are put in place (rows()).
    const paint = (part) => {
      const groups = new Map();
      part.forEach((x) => { const k = groupOf(x); groups.set(k, (groups.get(k) || []).concat([x])); });
      const dets = Array.from(groups.keys()).map((k) => {
        const list = groups.get(k), det = h('details', 'board-group'), sum = h('summary', 'board-group-head');
        det.dataset.group = k;
        const n = matches.get(k), of = total.get(k);
        sum.append(h('span', null, groupTitle(k)), h('span', 'panel-count', n === of ? String(n) : `${n} of ${of}`));
        const ul = h('ul', 'board-cards');
        ul.setAttribute('aria-label', groupTitle(k));
        ul.append(...withInspector(issueCards('held', list)));
        selAll(sum, ul.children); det.append(sum, ...(groupHelp(k) ? [h('p', 'board-from help-line', groupHelp(k))] : []), ul);
        det.open = S.groups.has(k) ? S.groups.get(k) : of <= LONG;
        det.addEventListener('toggle', () => { S.groups.set(k, det.open); relength(); });
        return det;
      });
      const none = !all.length && !cards.all.length ? h('p', 'board-empty', EMPTY.held) : !shown.length && !cards.shown.length ? unmatched('p', UNMATCHED.held) : null;
      rows(box, (none ? [none] : dets).concat([heldCards(cards)].filter(Boolean)));
      lock(box);
    };
    return cx(PART).more('held', shown, paint, PAGE, was);
  }
  // "Why an issue is held, and how to free it", shown in the ? Why held popover: the reasons an issue is not
  // being built, each with where it is changed, then its help line: the rules that skip issues.
  function meanings() {
    const h = S.ctx.h, box = h('div', 'board-meanings'), dl = h('dl', null);
    box.append(h('h4', 'board-meanings-title', 'Why an issue is held, and how to free it'));
    const item = (term, ...said) => { const dd = h('dd', null); dd.append(...said); dl.append(h('dt', null, term), dd); };
    item(groupTitle('parents'), 'Conveyor closes the parent when its parts land.');
    item(groupTitle('new'), 'Release the issue to let Conveyor build it.');
    item(groupTitle('you'), 'You held it. Release it here: Release hold in the Issue Inspector, or drag it to Up Next.');
    item(groupTitle('changed'), 'Someone changed the issue after you released it. Read it again before you release it.');
    item(groupTitle('held'), 'The record does not say who held it.');
    item('Held by a label', 'A label on the issue holds it. Remove the label here: "Remove the label and queue it" in the Issue Inspector.');
    item('Skipped by a rule', 'A rule skips it. Change the rule in ', rulesLink(), '.');
    item('Waiting on #N', 'It waits for that card. Conveyor picks it when that card closes. Follow the link to see that card.');
    box.append(dl, h('p', 'board-from help-line', 'Rules that skip issues: Build issues and Never build, on the Rules page.'));
    box.append(h('p', 'foot', 'Click an issue to inspect it. Drag a card between Held Back and Up Next, or, in Column order, onto a queued card to put it before that card. On a card, the arrow keys do the same.'));
    return box;
  }
  function column(key, title) {
    const h = S.ctx.h, col = h('section', 'board-col');
    col.dataset.col = key;
    const head = h('h3', 'board-head', title);
    head.id = `board-col-${key}`;
    const count = h('span', 'panel-count');
    head.append(count);
    // On a phone (ct-floor.css) Held is its heading and count until tapped open; wider, the button is not shown and the
    // column is always open.
    if (key === 'held') {
      const fold = h('button', 'board-fold', 'Show');
      fold.type = 'button'; fold.dataset.act = `fold-${key}`;
      fold.setAttribute('aria-expanded', 'false');
      fold.setAttribute('aria-label', `Show ${title}`);
      fold.addEventListener('click', () => {
        const on = !col.classList.contains('open');
        col.classList.toggle('open', on);
        fold.textContent = on ? 'Hide' : 'Show';
        fold.setAttribute('aria-expanded', String(on));
        fold.setAttribute('aria-label', `${on ? 'Hide' : 'Show'} ${title}`);
        relength();
      });
      head.append(fold);
    }
    const note = h('p', 'warn-note');
    note.hidden = true;
    col.append(head, note);
    if (key === 'held') col.append(h('div', 'board-groups'));
    else {
      const list = h('ul', 'board-cards');
      list.setAttribute('aria-labelledby', head.id);
      col.append(list, h('div', 'board-followups'));  // the queued follow-up cards with no issue (followGroups)
    }
    if (key === 'held' || key === 'queue') bindDrops(col, key);
    return col;
  }
  function bindDrops(col, key) {
    col.addEventListener('dragover', (e) => {
      if (!S.dragging) return;
      // A sorted Queue gives a card of its own no place (drop, below): it takes no such drop.
      if (key === 'queue' && S.dragging.col === 'queue' && sorted('queue')) return;
      e.preventDefault();
      if (!col.classList.contains('over')) { elOf(PART).querySelectorAll('.over').forEach((x) => x.classList.remove('over')); col.classList.add('over'); }
    });
    col.addEventListener('dragleave', (e) => { if (!col.contains(e.relatedTarget)) col.classList.remove('over'); });
    col.addEventListener('drop', (e) => {
      const drag = S.dragging;
      if (!drag) return;
      e.preventDefault();
      col.classList.remove('over');
      S.dragging = null;
      const on = e.target && e.target.closest ? e.target.closest('.bcard') : null;
      const target = on && on.dataset.col === 'queue' && Number(on.dataset.issue) !== drag.item.issue ? (lanes().queue || []).find((x) => String(x.issue) === on.dataset.issue) : null;
      if (key === 'held' && drag.col === 'queue') hold(drag.item);
      else if (key === 'queue' && drag.col === 'held') dropOnQueue(drag.item, sorted('queue') ? null : target);
      else if (key === 'queue' && drag.col === 'queue' && target && !waiting(drag.item) && !sorted('queue')) place(drag.item, target);
    });
  }

  // Draws the bar and the issue lists. A card that is still on the board, in another column or at another place in
  // its column, glides from where it was to where it is now (transform only), and keeps the keyboard focus; a card new
  // to the board comes in with `enter`.
  // Ends each draw of the Board's rows (a filter, a page, a timer): their long texts as parts (ctx.textParts), and while
  // a change is out the card controls off.
  const lock = (root) => { S.ctx.textParts(root); busyOff(root, '.bcard button, .board-pin button, .board-inspector button, .board-inspector select'); };
  // The Overview's panels drawn from the one Board part: [id, title, place in the Overview's default order].
  const PANELS = [[LOOP, 'Pause and stop', 1], [PUSH, 'Push & Checks', 8], [PART, 'Held and queued issues', 6]];
  // Draws the tab's panels (only: the one panel with that id), each in the place the page gave it (S.at). A draw from
  // render (rendered) does not work the lengths out: the page runs arrange() after it draws a part, which cuts every
  // panel once; relength() here would measure each panel's rows a second time.
  function draw(only, rendered) {
    const fit = () => { if (!rendered) relength(only); };
    if (!S.d || S.ctx.picking()) return;  // No S.d: no Board panel drawn yet (Health's push buttons, healthPair, arm and send all the same). Show at every project: the page shows the project choice, a timer or a reply draws no project over it
    const h = S.ctx.h, motion = S.ctx.motion(), drawnIds = [], at = (id) => {
      const p = !only || only === id ? S.at.get(id) : null;
      if (p && !p.ctx.later()) { drawnIds.push(id); return p.el; }
      if (!only || only === id) S.shown.delete(id);
      return null;
    };
    const top = at(LOOP), pushes = at(PUSH), el = at(PART), by = { [LOOP]: top, [PUSH]: pushes, [PART]: el };
    // No record steered, and another record's check run to show: the empty Board, then the runs (in Push landed and
    // full test suite); another project on the host is picked in the machine head.
    // A panel is drawn anew only when its state changes (no project, or a project: the skeleton below); its rows are put in place (rows()).
    if (S.d.repo === null) {
      [top, pushes, el].forEach((x) => { if (x && drawnAs(x, noLoop(S.ctx, issues(S.d.repos).length > 1)) && x === pushes) x.append(h('div', 'board-check')); });
      if (pushes) rows(pushes.querySelector(':scope > .board-check'), checkTiles());
      drawnIds.forEach((id) => S.shown.add(id));
      fit();
      return;
    }
    const { keep, from } = takeFocus();
    if (top) {
      if (!top.querySelector('.board-top')) top.replaceChildren(h('div', 'board-top'), noteLine(LOOP));
      rows(top.querySelector('.board-top'), [bar()]);
    }
    if (pushes) {
      if (!pushes.querySelector('.board-pushes')) pushes.replaceChildren(h('div', 'board-pushes'), noteLine(PUSH), h('div', 'board-check'));
      rows(pushes.querySelector('.board-pushes'), pushTests(S.raw && S.raw[0], window.DASH_APP.tab === 'overview' && !pushes.closest('[data-ct-off]')));
      const shown = new Set(Array.from(pushes.querySelectorAll('.board-push .board-checkrun'), (tile) => tile.dataset.repo));
      rows(pushes.querySelector('.board-check'), runs().filter((r) => !shown.has(r.repo)).map(checkTile));
    }
    [top, pushes].forEach((x) => { if (x) busyOff(x, '.board-top button, .board-top select, .board-pushes button'); });
    if (el) cards(el, motion);
    drawnIds.forEach((id) => S.shown.add(id));
    const to = keep && by[keep.panel];
    if (to) {
      const again = focusTarget(to, keep);
      if (again && !again.disabled) S.ctx.focusQuiet(again);
      else if (S.busy) S.keep = keep;
    } else if (keep && !from) S.keep = keep;  // kept for a panel not drawn now
    fit();
  }
  function takeFocus() {
    const a = document.activeElement, from = a ? Array.from(S.at).find(([, p]) => p.el.contains(a)) : null;
    // The focus a pending action took (its control was off) comes back when the controls do.
    const keep = (from ? { panel: from[0], issue: a.closest('.bcard') && a.closest('.bcard').dataset.issue, col: a.closest('.bcard') && a.closest('.bcard').dataset.col, act: a.dataset.act || null, card: a.classList.contains('bcard'), filter: a.dataset.filter || null,
      parent: a.closest('.board-parent') && a.closest('.board-parent').dataset.issue, part: a.closest('.board-part') && a.closest('.board-part').dataset.part, link: a.matches('.board-parent > summary a.issue'), node: a } : null) || S.keep;
    S.keep = null;
    return { keep, from };
  }
  function focusTarget(to, keep) {
    // The card in the column the focus was in, else (it moved) the card where it is now.
    const c = keep.issue ? (keep.col && to.querySelector(`.bcard[data-col="${keep.col}"][data-issue="${keep.issue}"]`)) || to.querySelector(`.bcard[data-issue="${keep.issue}"]`) : null;
    // In a parent's row: its part's link (by the part), else the summary's issue link, else its summary; a part of
    // the row that changed is drawn anew.
    const row = keep.parent ? to.querySelector(`.board-parent[data-issue="${keep.parent}"]`) : null;
    const inRow = row && (keep.part ? row.querySelector(`.board-part[data-part="${keep.part}"] [data-act="${keep.act}"]`) : row.querySelector(keep.link ? ':scope > summary a.issue' : ':scope > summary'));
    // A control the draw kept (rows()) takes the focus back itself: the lookups below find the first control of its
    // kind, which is another pin's Move up or the other column's Show more.
    const kept = keep.node && keep.node.isConnected && to.contains(keep.node) ? keep.node : null;
    return kept || (keep.parent ? inRow : keep.filter ? to.querySelector(`[data-filter="${keep.filter}"]`) : keep.card ? c : (keep.act ? (c || to).querySelector(`[data-act="${keep.act}"]`) : null));
  }
  function mountBoard(el) {
    const h = S.ctx.h;
    const board = h('div', 'board board-studio'), listPane = h('div', 'board-studio-list');
    COLS.forEach(([k, t]) => listPane.append(column(k, t)));
    bindInspector(listPane);
    board.append(listPane);
    const view = h('div', 'board-view board-viewbar board-chipbar');
    el.replaceChildren(h('div', 'board-counts'), view, h('div', 'board-parents'), noteLine(PART), board);
  }
  // One list with the selected issue's inspector immediately below its row.
  function cards(el, motion) {
    if (!el.querySelector('.board')) mountBoard(el);
    const before = boxes(el, motion), fu = followups();
    ensureSelected(el);
    rows(el.querySelector('.board-counts'), [followSplit(fu), ...queueActions(), splitNote()].filter(Boolean).concat(countLine()));
    rows(el.querySelector('.board-view'), [...viewParts(), ...chipParts()]);
    const pa = el.querySelector('.board-parents'), pf = parents(), count = countPressed();  // a count pressed (parts/board-push.js): no parent's row, no group built
    // But on Umbrellas (ct-shell.js names the view in view on the root), whose parents' rows are what it shows.
    pa.hidden = pf.hidden || (!!count && document.documentElement.dataset.ctSub !== 'umbrellas');
    rows(pa, Array.from(pf.children));
    const raw = unshaped(), filled = el.querySelector('.board').dataset.filled === '1';
    COLS.forEach(([k]) => {
      const col = el.querySelector(`.board-col[data-col="${k}"]`), note = col.querySelector('.warn-note');
      const got = shape(k, raw[k]); col.hidden = !colShown(k, got);
      note.hidden = got !== null;
      S.ctx.setText(note, got === null ? (S.d.issuesError || 'GitHub did not list the open issues.') : '');
      // A column shows its first PAGE cards, then "Show PAGE more" and "Show all (N)";
      // its count is every card, "N of M" when the filter hides some.
      // The Show more drawn before is kept, with its buttons, and shows this draw's cards (ctx.more).
      let more = null;
      const cards = k === 'held' ? heldCardsOf() : { all: [], shown: [] }, old = col.querySelector(':scope > .show-more');
      if (k === 'held') {
        if (got === null) rows(col.querySelector('.board-groups'), [heldCards(cards)].filter(Boolean)); else more = drawHeld(col, got, raw.held, cards, old);
      } else {
        // The Queue, the one column but Held.
        const list = col.querySelector('.board-cards');
        // "Nothing queued", but not over a card with no GitHub issue to build next (soon); filtered, "no match" when no group shows.
        const fg = followGroups(fu), listed = (raw[k] || []).length + fu.soon.length;
        const none = () => (fg.length ? null : filtering() && listed ? unmatched('li', UNMATCHED[k]) : queueEmpty(raw.held));
        more = cx(PART).more(k, got || [], (xs) => {
          const items = xs.length || got === null ? issueCards(k, xs) : [none()].filter(Boolean);
          rows(list, withInspector(withPins(xs, items)));
          lock(list);
          selAll(col.querySelector('.board-head'), list.children);
        }, PAGE, old);
        rows(col.querySelector(':scope > .board-followups'), fg); one(col.querySelector('.board-head'), col.querySelector('.board-head > .chip'), queueChip(fu));
      }
      // The group of issues built and waiting for a deploy, under Queue: kept in place too, with Show more over it.
      one(col, col.querySelector(':scope > .board-built'), k === 'queue' && !count ? built() : null);
      if (old && old !== more) old.remove();
      if (more && more !== old) col.insertBefore(more, col.querySelector(':scope > .board-followups, :scope > .board-built'));
      // Held counts its held cards with no GitHub issue too; Queue its pinned card ids (pinCount).
      const pins = k === 'queue' ? pinCount() : { shown: 0, all: 0 }, n = (got || []).length + cards.shown.length + pins.shown, of = (raw[k] || []).length + cards.all.length + pins.all;
      S.ctx.setText(col.querySelector('.board-head .panel-count'), n === of ? String(n) : `${n} of ${of}`);
    });
    drawInspector();
    el.querySelector('.board').dataset.filled = '1'; selDrawn(el);  // the selection and its bar (parts/board-select.js)
    lock(el);
    const drawer = document.querySelector('#overlay-bg > .board-inspector-drawer');
    if (drawer && !drawer.hidden) busyOff(drawer, '.board-inspector button, .board-inspector select');
    glide(el, before, filled && motion);
  }

  // A new snapshot is the loop as it stands: it replaces the answers sent, and the record the host answered with
  // once that snapshot was begun at or after the answer and, for an answer to Pause, Resume or Stop, has its mode or
  // comes CTL_HOLD_MS after it (both times are the page host's clock): the record's own
  // readAt (readOf), as the live feed can date the page after a record it read before the change; with none, when the
  // collector began. A part that differs from the one drawn only in readAt draws nothing while no answer, turned-away
  // snapshot, merge or dependency waits on that time: drawing it again closed an open select. One begun before it would take back the change, however late it arrives: a cap raised 3 to 4 would show 3
  // again, and the next raise would send 4. An answer that came with no time is replaced by the next snapshot.
  // Once a snapshot has replaced that answer, the answer's time stays the floor: a snapshot begun before it that
  // arrives later still would bring the old record back, so the Board keeps what it shows and redraws it.
  // The part holds every project on the host: the one the address picks is drawn. Another project picked keeps the last one's control answer,
  // move times, floor and last drawing (S.kept) until it is picked again. Every panel of the tab is drawn from
  // the same part: the first of them to get a snapshot takes it and draws them all; the others, given the same snapshot for the same project, draw only themselves.
  const readOf = (view, ctx) => { const at = view && typeof view.readAt === 'string' ? Date.parse(view.readAt) : NaN; return Number.isFinite(at) ? at : (typeof ctx.updatedAt === 'function' ? ctx.updatedAt() : null); };
  const noRead = (p) => (p && typeof p === 'object' && !Array.isArray(p) ? Object.assign({}, p, { readAt: undefined }) : p);
  // Kept for the same part, or one with the same rev (ctx.rev(): the same text, so the text is not made again).
  const bareOf = (d, rev) => { if (!S.bareFor || (S.bareFor[0] !== d && (rev === null || S.bareFor[2] !== rev))) S.bareFor = [d, JSON.stringify(Object.assign(noRead(d) || {}, d && d.others && typeof d.others === 'object' ? { others: Object.fromEntries(Object.entries(d.others).map(([k, v]) => [k, noRead(v)])) } : {})), rev]; return S.bareFor[1]; };
  // The control answer shown (S.ctl) gives way to snapshot d, read at read (render says when).
  const answerGone = (d, read) => {
    if (S.ctlAt === null) return true;
    if (read === null || read < S.ctlAt) return false;
    return !S.ctlHolds || modeOf(d) === S.ctl.mode || Date.now() - S.ctlAt >= CTL_HOLD_MS;
  };
  // The panel acted in last (S.from), for the line that says what the action did (say): heard before the control's own handler.
  const listen = (id, el, ctx) => {
    if (S.heard.has(el)) return;
    S.heard.add(el); ['click', 'input', 'change', 'keydown', 'drop'].forEach((t) => el.addEventListener(t, () => { S.from = id; }, true));
    if (id === PUSH) drawnWhenShown(el, ctx);
  };
  // Another project picked (render): the one shown is kept (S.kept) and the one picked takes back what was kept for it.
  const switchTo = (repo) => {
    const k = S.kept.get(repo) || { ctl: null, ctlAt: null, floor: null, d: null, said: null, issuesNow: null };
    S.kept.delete(repo);
    S.kept.set(S.d.repo, { ctl: S.ctl, ctlAt: S.ctlAt, ctlHolds: S.ctlHolds, floor: S.floor, d: S.d, moved: S.moved, issuesNow: S.issuesNow,
      said: S.said && S.said.repo === S.d.repo ? S.said : null });
    S.d = k.d || null; S.ctl = k.ctl; S.ctlAt = k.ctlAt; S.ctlHolds = k.ctlHolds === true; S.floor = k.floor; S.issuesNow = k.issuesNow || null;
    S.moved = k.moved || new Map(); S.said = (S.said && S.said.repo === repo ? S.said : k.said) || null;
    S.turned = false; S.unlabeled.clear(); S.groups.clear(); S.released.clear(); S.armed = false; S.dep = null; S.depSaid.clear(); S.selected = null; S.expanded = null; S.seats = null; S.picks.clear();
    closeDrawer();
    drawNotes();
  };
  // The first draw (no S.d yet) takes the record heard for its project before it (hear), which then stands as the
  // Board's own answer until a snapshot replaces it (render).
  const firstKept = (repo) => {
    const k = S.kept.get(repo);
    if (!k || !k.ctl) return;
    S.kept.delete(repo); S.ctl = k.ctl; S.ctlAt = k.ctlAt; S.ctlHolds = k.ctlHolds === true;
  };
  // The answers the latest snapshot makes old (render).
  const retire = (read) => {
    // A dependency answered shows on the card until a snapshot begun at or after the answer (with no time, the next).
    S.depSaid.forEach((v, k) => { if (v.at === null || (read !== null && read >= v.at)) S.depSaid.delete(k); });
    // Each project has its own read time. A missing record says nothing about its pull request.
    for (const repo of S.merged.keys()) {
      const part = shared.partOf(repo);
      if (part) mergeFree(S.merged, repo, part.landingPr, readOf(part, S.ctx));
    }
  };
  // A part that differs from the one already held only in readAt (key: its text with no readAt) while nothing waits on that time (takePart).
  const idleOn = (view, key) => Boolean(S.d && S.bare === key && view.repo === S.d.repo && !(S.ctl || S.turned || S.merged.size || S.depSaid.size || S.issuesNow));
  // A snapshot begun before the floor (the last answer's time) with no answer out (render).
  const turnedAway = (read) => S.d && !S.ctl && S.floor !== null && read !== null && read < S.floor;
  // Updates S.d from part d without drawing DOM (shared by render() and folded() so cardFoot stays current while
  // every Board panel is hidden under data-ct-off or collapsed). Forced whole redraws (ctx.whole, e.g. redrawParts()
  // after a same-rev GET /part merge) bypass the rev-keyed bareOf cache and idleOn short-circuit; folded() runs from
  // defer() where ctx.rev() and ctx.whole are stale from the panel's last visible draw, so it passes isFolded.
  function takePart(d, ctx, drawn, isFolded) {
    const view = ctx.project(d), read = readOf(view, ctx);
    if (S.raw && S.raw[0] === d && S.raw[1] === read && S.raw[2] === view.repo) return { same: true, idle: drawn && S.idle === d };
    const whole = !isFolded && ctx.whole;
    const rev = isFolded || whole ? null : (typeof ctx.rev === 'function' ? ctx.rev() : null);
    const key = `${bareOf(d, rev)}\n${agedMark(view, read, ctx, d)}`;
    S.raw = [d, read, view.repo]; S.ctx = ctx; S.read = read;
    if (!whole && idleOn(view, key)) { S.idle = d; return { same: true, idle: drawn }; }
    S.idle = null; S.bare = key; S.shown.clear();
    if (S.d && view.repo !== S.d.repo) switchTo(view.repo);
    else if (!S.d) firstKept(view.repo);
    d = view;
    retire(read);
    if (turnedAway(read)) { S.turned = true; return { same: false, turned: true }; }
    // An answer to Pause, Resume or Stop (S.ctlHolds) shows until a snapshot begun at or after it
    // has its mode, or, after CTL_HOLD_MS, until one begun at or after it (a change made elsewhere). A part with no
    // readAt is read at the page's time, which the live feed can date after a record snapshot begun before the change:
    // such a read, with the old mode, does not bring that mode back (#1865). A pin keeps the mode, so only the record's
    // readAt keeps a pin from such a read. Any other answer (a Hold, a Queue, an order) gives way to the first snapshot
    // begun at or after it, whatever mode either says: a pause or resume made on the build machine meanwhile shows at once.
    if (S.ctl && answerGone(d, read)) { if (S.ctlAt !== null) S.floor = S.ctlAt; S.ctl = null; S.ctlAt = null; S.moved.clear(); movedVer += 1; S.unlabeled.clear(); }
    S.issuesNow = syncIssuesNow(S.issuesNow, d, read);
    S.d = d; S.turned = false;
    return { same: false, turned: false };
  }
  const render = (id) => (el, d, ctx) => {
    const drawn = !ctx.whole && S.shown.has(id) && S.at.has(id) && S.at.get(id).el === el && el.childElementCount > 0;  // it shows S.d already
    S.at.set(id, { el, ctx });
    listen(id, el, ctx);
    const got = takePart(d, ctx, drawn, false);
    if (got.same) { if (!got.idle) draw(id, true); return; }
    draw(undefined, true);
    if (!got.turned) footChanged();
  };
  const folded = (id) => (d, ctx) => {
    S.shown.delete(id);
    const got = takePart(d, ctx, false, true);
    if (!got.same && !got.turned) footChanged();
  };
  // What the parts of this file hold (parts/board-*.js; boot.js loads them before the panels): each is given what
  // it uses from here and from the parts before it, and gives back what the others use.
  const shared = { STEP, KINDS, S, DEPENDS_MAX: window.DASH_APP.DEPENDS_MAX, num, waitsOn, issues, ctl, waiting, forced, waitsOf, lanes, kinds,
    notPushed, waitsOnly, labelsOf, unlabelable, PART, elOf, relength, say, send, hold, release, shift, button, arm,
    draw, LONG, readOf, meanings, checkTile };
  ['board-rows', 'board-select', 'board-filters', 'board-drawers', 'board-push', 'board-seats', 'board-cards', 'board-inspector', 'board-followups'].forEach((p) => Object.assign(shared, window.DASH_APP.use(p, shared)));
  const { pushTests, drawnWhenShown, mergeFree, agedMark, splitNote, colShown, countLine, countPressed, slicesOf, parents, chipsOf, rulesLink, issueCards, foot, footChanged, filtering, sorted, shape, queueActions, viewParts, chipParts,
    EMPTY, UNMATCHED, queueEmpty, unshaped, groupOf, groupTitle, groupHelp, groupRank, unmatched, heldCardsOf, heldCards, built,
    rows, one, drawnAs, busyOff, boxes, glide, pinsBack, followups, queueChip, followSplit, followGroups, pinLive, pinIds, pinCount, pickState, stateRecord, nowSaid, selKey, selBox, selAll, selDrawn,
    withInspector, ensureSelected, drawInspector, bindInspector, closeDrawer, syncIssuesNow, applyIssuesNow, insertQueued } = shared;
  // A row of On the belt, Needs you or Landed today (li, its panel's id, its card c, that panel's redraw, and acts:
  // false for a row with no buttons of its own) gets the card's own lines from this part (foot).
  window.DASH_APP.cardFoot = foot;
  window.DASH_APP.watchParts?.(() => {
    const pushes = elOf(PUSH), whole = window.DASH_APP.partData('board');
    if (window.DASH_APP.tab !== 'overview' || !pushes || !pushes.isConnected || pushes.closest('[data-ct-off]') || !S.ctx || S.ctx.picking() || !whole || !whole.repo) return [];
    const only = S.ctx.param('project');
    const repos = Array.isArray(whole.repos) ? whole.repos.filter((r) => typeof r === 'string' && r) : [];
    if ((only && repos.includes(only)) || repos.length < 2) return [];
    return repos.filter((r) => r !== whole.repo).map((r) => ['overview', r]);
  });

  PANELS.forEach(([id, title, order]) => window.DASH_APP.panel({
    id,
    title,
    order,
    size: 'full',
    tab: 'overview',
    part: PART,
    reads: id === LOOP ? ['machine', 'health', 'belt'] : undefined,
    rows: 'all',     // its own columns; a long Held group starts closed
    rowSelector: '.bcard',
    // The Overview says when the loop is paused, or the guard has paused it: the pause is in Pause and stop, which
    // counts it, once.
    attention: id === LOOP ? (d) => (d.state === 'paused' || d.state === 'paused by guard' ? 1 : 0) : undefined,
    isEmpty: (d) => d.repo === null && !(Array.isArray(d.checkRuns) && d.checkRuns.length) && !(Array.isArray(d.repos) && d.repos.length),
    empty(el, ctx) { el.append(noLoop(ctx)); },
    error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read the Board panel', message)); },
    render: render(id),
    folded: folded(id),
    // A part equal to the one drawn last, in a snapshot begun at another time (app.js draws no part twice), is weighed
    // like any other when an answer is still shown or a snapshot was turned away: cap 4 answered, a cap-3
    // snapshot begun before it, then a fresh one equal to that after cap was set back to 3 elsewhere shows 3, and the
    // next raise sends 4. The same snapshot read again changes nothing. So is one while a merged pull request is held
    // off (S.merged): one begun at or after the merge's answer that no longer lists it ends the hold.
    same(el, d, ctx) {
      const read = readOf(ctx.project(d), ctx);
      if ((S.ctl || S.turned || S.merged.size || S.issuesNow) && read !== S.read) render(id)(el, d, ctx);
    },
    // Each second, whether or not a new snapshot came: a running check run's elapsed time and its running lanes'
    // times count on (a snapshot equal to the last one is not drawn again).
    tick(el, ctx) {
      if (el.closest('[data-ct-off]')) return;
      el.querySelectorAll('.board-checkrun [data-from]').forEach((n) => {
        const text = ctx.took((Date.now() - Date.parse(n.dataset.from)) / 1000);
        if (n.textContent !== text) n.textContent = text;
      });
    },
  }));
}());
