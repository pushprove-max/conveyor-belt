// SPDX-License-Identifier: Apache-2.0
// The live Factory Floor and its List share one snapshot, selection and inspector.
// Times use the selected zone.
// Its part: {repos, belt, queue: {next, held, waiting} | null, needs, landed, byRepo, deck: {host, state, used, cap}}
// (dashboard.sh), the snapshot's cards and nothing else. Nothing is simulated or estimated.
// Every word is this file's own HTML, made once and written in place, each at a fixed size, so a refresh moves nothing;
// the stage's height follows the number of lanes, or the window's room below it where that is taller (room()), and
// changes only when one of them does. The floor (belt3d-scene.js, three.js
// from vendor/three/) places these words over it; it is imported only once the panel is shown and draws only while the
// panel is in view and the page is, and something on the floor moves. With motion off nothing glides and the belts
// stand still. With no WebGL the panel says so in one line, under its header strip. window.DASH_BELT3D_SCENE stands in for the scene's module in the view test.
(function () {
  'use strict';
  const NAMES = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'];
  const STATES = ['done', 'now', 'skipped', 'failed', 'todo'];
  const KIND = { run: 'Running', blocked: 'Stuck', waiting: 'Waiting on a card', held: 'Held', queued: 'Queued', landed: 'Landed' };
  // landed counts the newest landed cards the snapshot keeps, not the day's count (Landed today): so "Just landed", as its bay.
  const HEAD = { run: 'Running', blocked: 'Stuck', waiting: 'Waiting', held: 'Held', queued: 'Queued', landed: 'Just landed' };
  const BAYS = [['queued', 'Queued'], ['waiting', 'Waiting on a card'], ['held', 'Held'], ['landed', 'Just landed']];
  // The chip tone of a card's state in the details, as its bay's colour (ct-floor.css .b3-c-*).
  const TONE = { run: 'info', blocked: 'bad', waiting: 'warn', held: 'quiet', queued: 'quiet', landed: 'ok' };
  const MARK = { done: '✓', now: '▶', skipped: '–', failed: '✕', todo: '' };
  const SIGN = { done: '✓', skipped: '–', failed: '✕' };
  const ORD = ['next up', '2nd in line', '3rd in line'];
  const SHOWN = 3;  // cards a bay shows
  const num = (v) => typeof v === 'number' && Number.isFinite(v);
  // What a card waits on: #N of its project (a number), or "owner/repo#N" of another repository (a string), as said.
  // Another repository's issue as the engine's farneeds writes it: "owner/repo#N", or "repo #N" of the same owner, read
  // by the Board's one reader of these forms (ctx.text.issueRef).
  const dep = (v) => (num(v) || typeof v === 'string') && view.ctx.text.issueRef(null, v) !== null;
  const ref = (n) => (typeof n === 'string' ? n : `#${n}`);
  const arr = (v) => (Array.isArray(v) ? v.filter((x) => x && typeof x === 'object') : []);
  const str = (v) => (typeof v === 'string' ? v : '');

  // One panel on the page: its elements and its scene live from one refresh to the next.
  const view = { root: null, stage: null, labels: null, sum: null, list: null, listSig: '', listRows: new Map(), counts: {}, steps: [], tip: null, tipParts: null, detail: null, nav: null, detailSig: '', note: null, heads: [], bayHeads: [],
    rows: [], rowOf: new Map(), laneCards: [], tags: new Map(), landedShown: [], badges: new Map(), order: new Map(), seq: 0, cards: [], byKey: new Map(), byIssue: new Map(), unread: new Set(), multi: false, lanes: -1, hover: null, pin: null,
    ctx: null, scene: null, loading: false, failed: false, raf: null, last: 0, still: false, seenAt: 0, resized: false, roomed: false, inView: true, filled: null, deck: null, ro: null };

  // ---- the cards: one flat list, each with its kind (run, blocked, queued, waiting, held, landed) ----
  // A card is known by its project and card id: two cards of one issue (a branch's cards are all issue 0, and an issue
  // landed today can have a new card) are two cards. An issue in the queue has no card yet and is known by its project
  // and issue; a card's `from` is that key, so a queued issue that is picked up glides from its bay to its lane.
  const keyOf = (c) => (c.card ? `${c.repo}:${c.card}` : `${c.repo}#${c.issue}`);
  function sixOf(track, at, kind, card, prev) {
    const t = track && Array.isArray(track.steps) && track.steps.length === 6 ? track.steps : null;
    if (t && t.every((s, i) => s && s.name === NAMES[i] && STATES.includes(s.state))) return t.map((s) => ({ name: s.name, state: s.state, ready: s.ready === true, sec: num(s.sec) ? s.sec : null, n: num(s.n) ? s.n : null, replyFix: str(s.replyFix), lintFix: str(s.lintFix) }));
    const nowState = kind === 'blocked' ? 'failed' : kind === 'run' ? 'now' : 'todo';
    return NAMES.map((name, i) => ({ name, state: window.DASH_APP.stepState(i, at, card, nowState, prev), sec: null, n: null }));
  }
  const counted = (o, a, b) => (o && num(o[a]) && num(o[b]) && o[b] > 0 ? o : null);
  // Where each recorded step is drawn among the six (the track's records, conveyor/jq/track.jq): the set-up and the
  // build, a review, a fix, a test run, the landing (its rebuild and follow-ups), the push and the close of the issue.
  const POS = [[/^(queued|picked|worktree|dependencies|brief|building)\b/, 0], [/^review\b/, 1], [/^fix\b/, 2], [/^tests\b/, 3], [/^(landing|rebuild|follow-ups)\b/, 4], [/^(push|pushed|issue)\b/, 5]];
  // A running card's steps as recorded, each step ended with its time, then the step it is in now. A fix the Done-when
  // check on a reply started (replyCheck) is drawn where the session it checks is (the build's on Build), so the
  // review after it is no step back from Fix.
  function trail(t, at) {
    const seq = arr(t && t.records).filter((r) => typeof r.at === 'string')
      .map((r) => { const p = POS.find(([re]) => re.test(str(r.name))); return { pos: p ? p[1] : null, time: Date.parse(r.at), reply: r.replyCheck === true }; }).filter((r) => r.pos !== null)
      .map((r, i, a) => (r.reply && i > 0 ? { pos: a[i - 1].pos, time: r.time } : { pos: r.pos, time: r.time }));
    return seq.concat({ pos: at, time: NaN });
  }
  // A review sent to Fix is rework too. Ignore repeated records within one step.
  function backOf(seq, at) {
    for (let j = seq.length - 1; j > 0; j -= 1) {
      const { pos: from, time } = seq[j - 1], to = seq[j].pos;
      if (from === to) continue;
      return at === to && (to < from || (from === 1 && to === 2)) ? { from, to, time } : null;
    }
    return null;
  }
  // The round of the step it is in: a review's or fix's count (as "Review 2" says), else how many times it came to it.
  function roundOf(seq, at, steps) {
    if ((at === 1 || at === 2) && num(steps[at].n)) return steps[at].n;
    return seq.filter((s, i) => s.pos === at && (i === 0 || seq[i - 1].pos !== at)).length;
  }
  // The landings of the part's landed rows: a split umbrella landed nothing (DASH_APP.splitUmbrella, as Landed today's
  // LANDING), so it is no landed card, and a floor with it alone is empty.
  const landings = (d) => arr(d.landed).filter((c) => !window.DASH_APP.splitUmbrella(c));
  function model(d) {
    const cards = [], seen = new Set();
    const add = (c) => { const k = keyOf(c); if (seen.has(k)) return; seen.add(k); cards.push(Object.assign(c, { key: k, from: c.card && num(c.issue) && c.issue > 0 ? `${c.repo}#${c.issue}` : null })); };
    const landed = landings(d), landedKeys = new Set(landed.map((c) => `${c.repo}:${c.card}`));
    const reviews = (v) => arr(v).map((r, i) => ({ round: num(r.round) ? r.round : i + 1, verdict: str(r.verdict), counts: r.counts && typeof r.counts === 'object' ? r.counts : null }));
    const base = (x, kind) => ({ repo: str(x.repo), card: str(x.card), issue: x.issue, name: str(x.name), title: str(x.title), url: x.url, kind, reviews: reviews(x.reviews), usd: num(x.usd) ? x.usd : null, estimate: x.estimate === true, testSkip: x.testSkip === true });
    arr(d.belt).forEach((x) => {
      // A card landed today is in the Just-landed bay; one landed on an earlier day, its push or the close of its issue
      // still to go through, keeps its lane.
      if (x.landed === true && landedKeys.has(`${x.repo}:${x.card}`)) return;
      const t = x.track && typeof x.track === 'object' ? x.track : null;
      const at = t && num(t.at) && t.at >= 0 && t.at < 6 ? t.at : window.DASH_APP.stepAt(x.step) ?? (x.landed === true ? 5 : 0);
      // The card it waits on by its issue, or a main-red fix card (issue 0) by its name (a string, said as it is).
      const w = x.waitsOn && typeof x.waitsOn === 'object' && num(x.waitsOn.issue) ? str(x.waitsOn.name) || x.waitsOn.issue : null;
      const steps = sixOf(t, at, 'run', x, x.card ? view.byKey.get(keyOf(x))?.steps : null), seq = trail(t, at);
      const preparingTest = at === 3 && steps[at].ready;
      add(Object.assign(base(x, 'run'), { at, steps, since: preparingTest ? NaN : Date.parse((t && t.since) || x.stepAt),
        tests: preparingTest ? null : counted(t && t.tests, 'done', 'of'), files: preparingTest ? null : counted(t && t.files, 'run', 'of'),
        waitsOn: x.step === 'waiting' ? w : null, turns: num(x.turns) ? x.turns : null, back: backOf(seq, at), round: roundOf(seq, at, steps) }));
    });
    arr(d.needs).forEach((x) => {
      const t = x.track && typeof x.track === 'object' ? x.track : null, six = t && Array.isArray(t.steps) ? t.steps : [];
      const failed = six.map((s) => s && s.state).lastIndexOf('failed'), ran = six.map((s) => s && s.state).filter((s) => s && s !== 'todo').length;
      const at = failed >= 0 ? failed : t && num(t.at) && t.at >= 0 && t.at < 6 ? t.at : Math.min(5, Math.max(0, ran - 1));
      // A card waiting for the owner's yes failed no step: with no track, none is drawn failed.
      add(Object.assign(base(x, 'blocked'), { at, steps: sixOf(t, at, x.kind === 'waiting' ? 'held' : 'blocked', x, x.card ? view.byKey.get(keyOf(x))?.steps : null), since: Date.parse(x.since), tests: counted(t && t.tests, 'done', 'of'), files: null,
        reason: str(x.reason) || 'no reason given', yes: x.kind === 'waiting' }));
    });
    const q = d.queue && typeof d.queue === 'object' ? d.queue : {};
    // A queue list that was not read (its issues were not listed) is unknown: its count is a dash, never 0.
    view.unread = new Set([['queued', q.next], ['waiting', q.waiting], ['held', q.held]].filter((x) => !Array.isArray(x[1])).map((x) => x[0]));
    arr(q.next).forEach((x) => add(Object.assign(base(x, 'queued'), { at: -1, steps: sixOf(null, -1, 'queued'), since: NaN })));
    arr(q.waiting).forEach((x) => add(Object.assign(base(x, 'waiting'), { at: -1, steps: sixOf(null, -1, 'waiting'), since: NaN, waitsFor: (Array.isArray(x.waitsFor) ? x.waitsFor : []).filter(dep) })));
    // A held issue stays in Held whatever it depends on; what it waits on is said on it there.
    arr(q.held).forEach((x) => add(Object.assign(base(x, 'held'), { at: -1, steps: sixOf(null, -1, 'held'), since: NaN, waitsFor: (Array.isArray(x.waitsFor) ? x.waitsFor : []).filter(dep) })));
    // A landed card's six steps are its track's, with their times: a step it skipped is skipped, a push still to go is todo.
    landed.forEach((x) => add(Object.assign(base(x, 'landed'), { at: 6, steps: sixOf(x.track && typeof x.track === 'object' ? x.track : null, 6, 'landed', x, x.card ? view.byKey.get(keyOf(x))?.steps : null), since: Date.parse(x.time) })));
    return cards;
  }
  const of = (kind) => view.cards.filter((c) => c.kind === kind);
  const tally = (kind) => (view.unread.has(kind) ? '—' : String(of(kind).length));

  // ---- what a card says ----
  const mins = (c) => Math.max(0, Math.floor((Date.now() - c.since) / 60000));
  const time = (c) => (Number.isNaN(c.since) ? '' : view.ctx.took(Math.max(0, (Date.now() - c.since) / 1000)));
  function stepName(c) {
    const s = c.steps[c.at];
    if (s?.ready) return window.DASH_TRACK_RULES.stepName(s);
    // The review gate's lint fix is on the step it checks, Build, Fix or Land; the landing gate's a Fix round (track.jq lintFix).
    return c.at === 0 && s && s.replyFix === 'now' ? 'Build · reply check fix' : c.at === 0 && s && s.lintFix === 'now' ? 'Build · lint fix'
      : c.at === 2 && s && s.lintFix === 'now' ? `Fix ${num(s.n) && s.n > 1 ? s.n : 1}: lint findings` : c.at === 4 && s && s.lintFix === 'now' ? 'Land · lint fix' : c.at === 1 && s && num(s.n) && s.n >= 1 ? `Review ${s.n}` : c.at === 2 && s && num(s.n) && s.n > 1 ? `Fix ${s.n}` : NAMES[c.at];
  }
  // A running card's test run, as far as it has got: the file that runs now, which of how many, and its time on it
  // (#433: the cases of the files that ended are no total, so they are not shown); else its cases, else its files.
  function progress(c) {
    if (c.kind !== 'run' || c.at !== 3) return null;
    const f = c.files, on = window.DASH_APP.currentFile(f);
    if (on) {
      const at = Date.parse(f.now.at), failed = c.tests && num(c.tests.failed) ? c.tests.failed : 0;
      const t = Number.isNaN(at) ? '' : `, ${view.ctx.took(Math.max(0, (Date.now() - at) / 1000))}`;
      // The lane has room for the file's name; the tooltip and the details have its whole path (`whole`).
      const line = (file) => `file ${on.number} of ${f.of}: ${file}${t}${failed ? `, ${failed} failed` : ''}`;
      return { text: line(on.file.split('/').pop() || on.file), whole: line(on.file), share: f.run / f.of, failed: failed > 0 };
    }
    if (c.tests) return { text: `Test ${c.tests.done}/${c.tests.of}${num(c.tests.failed) && c.tests.failed ? `, ${c.tests.failed} failed` : ''}`, share: c.tests.done / c.tests.of, failed: num(c.tests.failed) && c.tests.failed > 0 };
    if (c.files) return { text: `Test files ${c.files.run}/${c.files.of}`, share: c.files.run / c.files.of, failed: false };
    return null;
  }
  // A Test step on its second run or later: which run, and the time of all its runs (the earlier ones' seconds, the
  // step's sec, and this one's), apart from this run's time: " · 3rd run, 2 h 06 min in all". '' else.
  const nth = (n) => `${n}${[11, 12, 13].includes(n % 100) ? 'th' : ['th', 'st', 'nd', 'rd'][n % 10] || 'th'}`;
  const runs = (c, s) => (c.kind === 'run' && s.name === 'Test' && num(s.n) && s.n > 1 && !Number.isNaN(c.since)
    ? ` · ${nth(s.n)} run, ${view.ctx.took((num(s.sec) ? s.sec : 0) + Math.max(0, (Date.now() - c.since) / 1000))} in all` : '');
  // `short`: a test file's name only, as the lane has it; else its whole path, as the tooltip and the details have it.
  function status(c, short) {
    if (c.kind === 'run') {
      const p = progress(c);
      if (p) return short || !p.whole ? p.text : p.whole;
      if (c.waitsOn !== null && c.waitsOn !== undefined) return `Waits on ${ref(c.waitsOn)} to land`;
      return `${stepName(c)}${time(c) ? ` · ${time(c)}` : ''}`;
    }
    if (c.kind === 'blocked') return c.yes ? 'Waiting for your yes' : `Stuck at ${NAMES[c.at]}`;
    if (c.kind === 'held') return c.waitsFor.length ? `Held · waits on ${c.waitsFor.map(ref).join(', ')}` : 'Held';
    if (c.kind === 'waiting') return c.waitsFor.length ? `Waits on ${c.waitsFor.map(ref).join(', ')}` : 'Waits on a card';
    if (c.kind === 'queued') return 'Queued';
    if (Number.isNaN(c.since)) return 'Landed today';
    return mins(c) < 1 ? 'Landed just now' : `Landed ${time(c)} ago`;
  }
  const say = (c) => (c.kind === 'run' ? 'Running: ' : '') + status(c);
  // The state a chip of the details shows a card in, word and colour from the one kind: a card on the belt that waits
  // for another to land first is waiting; any other card its own kind.
  const shownKind = (c) => (c.kind === 'run' && c.waitsOn !== null && c.waitsOn !== undefined && !progress(c) ? 'waiting' : c.kind);
  // The state of a card that waits on others, as a chip of the details says it: its word alone (Waiting, Held), as the
  // cards it waits on are links in its line below (dep). null for any other card.
  const chipWord = (c) => (shownKind(c) !== c.kind ? HEAD.waiting : (c.kind === 'held' || c.kind === 'waiting') && c.waitsFor.length ? HEAD[c.kind] : null);
  // A running card that went back: the way it went (from, to), else null; its status's amber second line; its round,
  // past the first, else null.
  const backWay = (c) => (c.kind === 'run' && c.back ? c.back : null);
  // The deck clock and the step use the same zone.
  const deckTime = (ms, seconds) => `${view.ctx.stamp(ms, { seconds })} ${window.DASH_APP.timezone().abbr}`;
  const backLine = (b) => (b ? `↩ ${NAMES[b.from]} → ${NAMES[b.to]}${Number.isNaN(b.time) ? '' : ` at ${deckTime(b.time)}`}` : '');
  const roundShown = (c) => (c.kind === 'run' && num(c.round) && c.round > 1 ? c.round : null);
  // A card's number, or a main-red fix card's name (it has no issue): "Main is red (<commit>)".
  const no = (c) => c.name || `#${c.issue}`;
  const named = (c) => (view.multi ? `${c.repo} ${no(c)}` : no(c));
  // What a card waits on: the first card of that issue (on the belt, stuck, queued, then landed). n as ctx.text.issueRef
  // reads it: an issue of c's own project by its number, one of another repository by its address.
  const find = (c, n) => {
    const x = view.ctx.text.issueRef(c.url, n);
    if (!x) return null;
    return x.name ? (x.url && view.cards.find((d) => d.url === x.url)) || null : view.byIssue.get(`${c.repo}#${x.issue}`) || null;
  };
  const where = (d) => (d.kind === 'run' ? `now in ${d.steps[d.at].ready ? stepName(d) : NAMES[d.at]}` : KIND[d.kind].toLowerCase());
  function bayLine(c, i) {
    if (c.kind === 'queued') return ORD[i] || 'in line';
    if (c.kind === 'waiting') return c.waitsFor.length ? c.waitsFor.map((n) => { const d = find(c, n); return `waits on ${ref(n)}${d ? `, ${where(d)}` : ''}`; }).join('; ') : 'waits on a card';
    if (c.kind === 'held') return c.waitsFor.length ? `held on the Board, ${c.waitsFor.map((n) => `waits on ${ref(n)}`).join('; ')}` : 'held on the Board';
    return status(c);
  }

  // ---- writes that touch the page only when something changed ----
  const txt = (el, t) => view.ctx.setText(el, t);
  function cardText(el, text, c) {
    if (el.raw === text && el.source === c.url) return el;
    el.raw = text;
    el.source = c.url;
    el.replaceChildren();
    view.ctx.text.fill(el, text, view.ctx.text.repoOf(c), new Set(), 'title');
    return el;
  }
  const cls = (el, name) => { if (el.className !== name) el.className = name; };
  const attr = (el, k, v) => view.ctx.setAttr(el, k, v);
  // A bar filled to a share (0 to 1), by its transform, so its fill glides without laying the page out again.
  const fill = (el, share) => { const v = `scaleX(${Math.round(Math.min(1, Math.max(0, share)) * 1000) / 1000})`; if (el.style.transform !== v) el.style.transform = v; };

  // ---- the lanes: one a running card, then one a stuck card; a card keeps its place among them ----
  function rowEls(h) {
    const name = h('div', 'b3-lb b3-nm'), now = h('div', 'b3-lb b3-st'), l1 = h('div', 'b3-l1'), ret = h('div', 'b3-ret'), bar = h('div', 'b3-pbar'), why = h('div', 'b3-why');
    name.append(h('b'), h('span'));
    l1.append(h('i', 'b3-dot'), h('span'));
    bar.append(h('i'));
    now.append(l1, ret, bar, why);
    const marks = NAMES.map(() => h('div', 'b3-lb b3-mk'));
    // "← back to Review", over the stretch of belt a card went back along.
    const back = h('div', 'b3-lb b3-bk off');
    // Put on the page at its lane's place (drawRows).
    return { name, now, marks, back, text: l1.lastChild, ret, bar: bar.firstChild, why };
  }
  function lanes() {
    // A card new to the floor comes after those already there, in the snapshot's order.
    view.cards.forEach((c) => { if (!view.order.has(c.key)) view.order.set(c.key, view.seq += 1); });
    const rank = (c) => view.order.get(c.key);
    const run = of('run').sort((a, b) => rank(a) - rank(b)), stuck = of('blocked').sort((a, b) => rank(a) - rank(b));
    const live = new Set(view.cards.map((c) => c.key));
    view.order.forEach((_, k) => { if (!live.has(k)) view.order.delete(k); });
    return run.concat(stuck);
  }
  // In the page, the stage is never shorter than the window's room below its top (issue 449, app.css --b3-room): its
  // depth's height follows its width, so a window taller for its width than a desktop's (an iPad's) was left empty below
  // the floor with fewer than 4 lanes. The room is the window's height less the page above the stage, the panel below
  // the floor, and the grid's bottom padding, gap and one of its rows (app.js rounds a panel up to whole rows), so the
  // page never scrolls for it. Measured at each draw, and at the floor's next frame after a resize of the window (one
  // that changed more than its height), so the
  // page above settling after the first draw is followed at the next refresh, and a turn of the tablet or a resized
  // window at once. Full screen or filling the window the
  // stage fills the panel anyway, and the room is left as it was, to be measured again in the page.
  function room() {
    const s = view.stage, panel = view.root && view.root.closest('.panel'), grid = panel && panel.parentElement;
    if (!grid || !s.getClientRects().length || document.fullscreenElement === panel || view.filled === panel) return;
    const cs = window.getComputedStyle(grid), n = (v) => parseFloat(v) || 0;
    // The panel below the floor, part by part: not its bottom less the floor's, which takes in the few pixels app.js
    // grows it by to whole rows, themselves from the room, and so would change the room again at each frame.
    let under = n(window.getComputedStyle(view.root.parentElement).paddingBottom) + n(window.getComputedStyle(panel).borderBottomWidth);
    for (let e = view.root.parentElement.nextElementSibling; e; e = e.nextElementSibling) under += e.offsetHeight;
    const top = s.getBoundingClientRect().top + window.scrollY;
    const v = `${Math.max(0, Math.floor(document.documentElement.clientHeight - top - under - n(cs.paddingBottom) - n(cs.columnGap) - n(cs.gridAutoRows)))}px`;
    if (s.style.getPropertyValue('--b3-room') !== v) s.style.setProperty('--b3-room', v);
    view.roomed = true;
  }
  function drawRows(list) {
    const h = view.ctx.h, live = new Set(list.map((c) => c.key)), els = (r) => [r.name, r.now, ...r.marks, r.back];
    // A card's labels are its own (view.rowOf, by its key): a card that leaves takes only its own labels with it, and
    // the others keep theirs, their text changed in place.
    view.rowOf.forEach((r, k) => { if (!live.has(k)) { els(r).forEach((el) => el.remove()); view.rowOf.delete(k); } });
    view.rows = list.map((c) => { if (!view.rowOf.has(c.key)) view.rowOf.set(c.key, rowEls(h)); return view.rowOf.get(c.key); });
    // The labels stay in the lanes' order (a screen reader reads them so): a new lane's labels go in at its place, after
    // the lane before it (the first, before the next lane on the page), and only a kept lane out of place is moved.
    view.rows.forEach((r, i) => {
      const at = i ? view.rows[i - 1].back : null;
      if (r.name.isConnected && (!at || r.name.previousSibling === at)) return;
      if (at) { at.after(...els(r)); return; }
      const next = view.rows.find((x, j) => j > i && x.name.isConnected);
      if (next) next.name.before(...els(r)); else view.labels.append(...els(r));
    });
    // The stage is as deep as the floor (3.05 of its lengths a lane and 12.4 for the heads and the bays, belt3d-scene.js), set
    // only when the number of lanes changes.
    if (view.lanes !== list.length) { view.lanes = list.length; view.stage.style.setProperty('--b3-depth', String(3.05 * list.length + 12.4)); }
    room();
    list.forEach((c, i) => {
      const r = view.rows[i], stuck = c.kind === 'blocked', hot = c.key === view.hover || c.key === view.pin;
      cls(r.name, `b3-lb b3-nm${stuck ? ' bad' : ''}${hot ? ' hot' : ''}`);
      attr(r.name, 'data-issue', String(c.issue));
      txt(r.name.firstChild, no(c));
      cardText(r.name.lastChild, c.title || 'untitled', c);
      const p = progress(c);
      cls(r.now, `b3-lb b3-st${stuck ? ' bad' : ''}${p ? ' tests' : ''}${p && p.failed ? ' fail' : ''}`);
      txt(r.text, status(c, true));
      if (p) fill(r.bar, p.share);
      cardText(r.why, stuck ? c.reason : '', c);
      const b = backWay(c);
      txt(r.ret, backLine(b));
      cls(r.back, `b3-lb b3-bk${b ? '' : ' off'}`);
      txt(r.back, b ? `${b.to < b.from ? '←' : '↪'} back to ${NAMES[b.to]}` : '');
      c.steps.forEach((s, k) => { cls(r.marks[k], `b3-lb b3-mk ${s.state}`); txt(r.marks[k], SIGN[s.state] || ''); });
    });
  }
  // List mode includes the full queues, including cards beyond the three staging slots.
  // Whole minutes, so the list changes once a minute; an hour or more as hours and minutes.
  const minutes = (m) => (m < 60 ? `${m} min` : `${Math.floor(m / 60)} h ${String(m % 60).padStart(2, '0')} min`);
  // A card in its test run says how far it has got, as its lane on the floor does (progress(): the file that runs now).
  const said = (c) => { const p = c.kind === 'run' ? progress(c) : null; return p ? `${stepName(c)} · ${p.text}` : stepName(c); };
  function drawList(list) {
    const h = view.ctx.h;
    const rows = list.map((c) => ({
      key: `card:${c.key}`, cardKey: c.key, kind: c.back ? 'rework' : c.kind, url: c.url,
      steps: c.steps.map((s) => s.state),
      text: [no(c), c.title || 'untitled', c.kind === 'run' ? said(c) : status(c),
        num(c.since) && c.kind !== 'landed' ? minutes(mins(c)) : '', c.usd === null ? '' : view.ctx.money(c.usd, c.estimate), view.multi ? c.repo : ''],
    }));
    const shown = rows.length ? rows : [{ key: 'none', bad: false, text: null }];
    const sig = JSON.stringify(shown);
    if (view.listSig === sig) return;
    view.listSig = sig;
    view.listRows.clear();
    // A card's row is kept by its card (ctx.list): a refresh changes its words in place, and adds or takes out only the
    // rows of the cards that came or left.
    view.ctx.list(view.list, shown, (r) => r.key, (r) => {
      if (!r.text) return h('li', 'b3-row-none', 'No cards match.');
      const li = h('li', 'b3-row');
      li.tabIndex = 0;
      li.setAttribute('role', 'button');
      const select = () => pick(r.cardKey);
      li.addEventListener('click', select);
      li.addEventListener('keydown', (e) => {
        if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); select(); }
      });
      li.append(h('b'), h('span', 'b3-row-title'), h('span', 'b3-row-step'), h('span', 'b3-row-min'),
        h('span', 'usd'), h('small'), h('span', 'pips'), h('span', 'b3v-state'));
      li.children[6].append(...NAMES.map(() => h('i')));
      return li;
    }, (li, r) => {
      if (!r.text) return;
      cls(li, `b3-row k-${r.kind}`);
      r.steps.forEach((state, i) => cls(li.children[6].children[i], `s-${state}`));
      txt(li.children[7], r.kind === 'rework' ? 'Rework' : HEAD[r.kind]);
      r.text.forEach((t, i) => {
        if (i === 1) cardText(li.children[i], t, view.byKey.get(r.cardKey));
        else txt(li.children[i], t);
      });
      press(li, view.pin === r.cardKey);
      view.listRows.set(r.cardKey, { step: li.children[2], min: li.children[3] });
    });
  }
  // ---- the round badge a crate carries ("2", "3", …) once its card is past its first round in a step ----
  function drawBadges(list) {
    const shown = new Set();
    list.forEach((c) => {
      const n = roundShown(c);
      if (!n) return;
      shown.add(c.key);
      let el = view.badges.get(c.key);
      if (!el) { el = view.ctx.h('div', 'b3-lb b3-rd'); view.labels.append(el); view.badges.set(c.key, el); }
      cls(el, 'b3-lb b3-rd');
      txt(el, String(n));
    });
    view.badges.forEach((el, k) => { if (!shown.has(k)) { el.remove(); view.badges.delete(k); } });
  }
  // ---- the bays: the first three cards of each, and how many there are ----
  function bayTag(c) {
    let t = view.tags.get(c.key);
    if (!t) {
      const h = view.ctx.h, el = h('div', 'b3-lb b3-bc'), top = h('div', 'b3-t');
      top.append(h('b'), h('span'));
      el.append(top, h('div', 'b3-s'));
      view.labels.append(el);
      t = { el, no: top.firstChild, title: top.lastChild, sub: el.lastChild };
      view.tags.set(c.key, t);
    }
    return t;
  }
  function drawBays() {
    const inBay = new Map();
    view.landedShown = [];
    BAYS.forEach(([kind], j) => {
      const all = of(kind), list = all.filter(matches), head = view.bayHeads[j];
      txt(head.count, view.unread.has(kind) ? '—' : String(list.length));
      txt(head.more, list.length > SHOWN ? `${SHOWN} shown` : '');
      const selected = list.findIndex((c) => c.key === view.pin);
      for (let i = 0; i < Math.min(SHOWN, list.length); i += 1) {
        const c = list[i === SHOWN - 1 && selected >= SHOWN ? selected : i];
        inBay.set(c.key, { card: c, bay: j, slot: i, line: bayLine(c, all.indexOf(c)) });
        if (kind === 'landed' && !Number.isNaN(c.since)) view.landedShown.push(c);
      }
    });
    view.tags.forEach((t, k) => { if (!inBay.has(k)) { t.el.remove(); view.tags.delete(k); } });
    inBay.forEach((b, key) => {
      const c = b.card, t = bayTag(c), hot = key === view.hover || key === view.pin;
      cls(t.el, `b3-lb b3-bc${hot ? ' hot' : ''}`);
      attr(t.el, 'data-issue', String(c.issue));
      txt(t.no, no(c));
      cardText(t.title, c.title || 'untitled', c);
      txt(t.sub, b.line);
    });
    return inBay;
  }
  // Count the same lanes that a step filter selects.
  const atStep = (c, i) => (c.kind === 'run' || c.kind === 'blocked') && c.at === i;
  function drawSum() {
    Object.entries(view.counts).forEach(([k, el]) => {
      txt(el, k === 'all' ? String(view.cards.length) : k === 'rework' ? String(view.cards.filter(backWay).length) : tally(k));
      press(el.parentElement, view.filter === k);
    });
    view.steps.forEach((el, i) => {
      txt(el.lastChild, String(view.cards.filter((c) => atStep(c, i)).length));
      press(el, view.step === i);
    });
  }

  // ---- the deck behind the floor: its picture made once, its readouts written in place ----
  const SVG = 'http://www.w3.org/2000/svg';
  function svg(tag, attrs, parent) {
    const el = document.createElementNS(SVG, tag);
    Object.entries(attrs).forEach(([k, v]) => el.setAttribute(k, String(v)));
    if (parent) parent.append(el);
    return el;
  }
  function buildDeck(h) {
    const deck = h('div', 'b3-deck'), grid = h('div', 'b3-grid');
    deck.setAttribute('aria-hidden', 'true');
    grid.append(h('i'));
    // The core glow and the three rings, centred on the floor (app.css .b3-rings: the stage between its bands; their
    // colour is the stylesheet's).
    const pic = svg('svg', { class: 'b3-rings', viewBox: '0 0 1400 560', preserveAspectRatio: 'xMidYMid slice' });
    const core = svg('radialGradient', { id: 'b3-core' }, svg('defs', {}, pic));
    svg('stop', { offset: 0, 'stop-opacity': 0.45 }, core);
    svg('stop', { offset: 1, 'stop-opacity': 0 }, core);
    svg('circle', { cx: 700, cy: 280, r: 250, fill: 'url(#b3-core)' }, pic);
    const rings = svg('g', {}, pic);
    svg('circle', { class: 'b3-ring r1', cx: 700, cy: 280, r: 235, 'stroke-width': 2, 'stroke-dasharray': '4 10 60 10', opacity: 0.7 }, rings);
    svg('circle', { class: 'b3-ring r2', cx: 700, cy: 280, r: 200, 'stroke-width': 10, 'stroke-dasharray': '140 40 20 40', opacity: 0.25 }, rings);
    svg('circle', { class: 'b3-ring r1', cx: 700, cy: 280, r: 275, 'stroke-width': 1, 'stroke-dasharray': '2 6', opacity: 0.5 }, rings);
    deck.append(grid, pic);
    const hud = h('div', 'b3-hud'), ro = { host: h('div'), slots: h('div', 'free'), clock: h('div'), loop: h('div'), dot: h('span', 'on', '●'), word: h('span') };
    const corner = (k, ...lines) => { const el = h('div', `b3-ro ${k}`); el.append(...lines); return el; };
    ro.loop.append('LOOP ', ro.dot, ' ', ro.word);
    ['tl', 'tr', 'bl', 'br'].forEach((k) => hud.append(h('i', `b3-cn ${k}`)));
    hud.append(corner('tl', ro.host), corner('tr', ro.slots), corner('bl', ro.clock), corner('br', ro.loop));
    view.ro = ro;
    return [deck, hud];
  }
  function drawDeck() {
    const d = view.deck || {}, r = view.ro, state = str(d.state);
    txt(r.host, `CONVEYOR · ${(str(d.host) || '—').toUpperCase()}`);
    // The slots as the machine bar has them ("5 OF 13 IN USE"): the cards holding a machine slot (a card that only
    // waits holds none), of the slots in force, every project's (the page's project filter leaves the deck whole, as
    // the head). The "On the belt" tile counts the cards against the card cap instead, so its figure can differ.
    // The header strip's counts are not repeated here (issue 413).
    txt(r.slots, !num(d.used) ? 'SLOTS — IN USE' : `SLOTS ${d.used}${num(d.cap) ? ` OF ${d.cap}` : ''} IN USE`);
    txt(r.clock, deckTime(Date.now(), true));
    cls(r.dot, state === 'running' ? 'on' : 'off');
    txt(r.word, state === 'running' ? 'LIVE' : (state || '—').toUpperCase());
  }

  // ---- the tooltip and the details ----
  function drawTip(c) {
    const p = view.tipParts;
    cls(p.dot, `b3-dot-${c.kind}`);
    txt(p.no, named(c));
    const ttl = c.title || 'untitled';
    cardText(p.title, ttl, c);
    const line = `${say(c)}. Click for details.`;
    if (p.say.data !== line) p.say.data = line;
  }
  function syncHot() {
    view.laneCards.forEach((c, i) => {
      const r = view.rows[i], hot = c.key === view.hover || c.key === view.pin;
      if (r) cls(r.name, `b3-lb b3-nm${c.kind === 'blocked' ? ' bad' : ''}${hot ? ' hot' : ''}`);
      if (view.state && view.state.rows[i]) view.state.rows[i].hot = hot;
    });
    view.tags.forEach((t, key) => {
      cls(t.el, `b3-lb b3-bc${key === view.hover || key === view.pin ? ' hot' : ''}`);
    });
  }
  function tip(key, x, y) {
    const c = key ? view.byKey.get(key) : null, next = c ? key : null, el = view.tip;
    if (next !== view.hover) { view.hover = next; syncHot(); run(); }
    if (el.hidden !== !c) el.hidden = !c;
    if (!c) return;
    drawTip(c);
    const r = view.stage.getBoundingClientRect();
    const left = Math.round(Math.min(x - r.left + 14, r.width - el.offsetWidth - 10)), top2 = Math.round(Math.min(y - r.top + 18, r.height - el.offsetHeight - 10));
    const v = `translate(${Math.max(0, left)}px, ${Math.max(0, top2)}px)`;
    if (el.style.transform !== v) el.style.transform = v;
  }
  function pick(key) {
    if (view.pin && view.listRows.has(view.pin)) press(view.listRows.get(view.pin).step.parentNode, false);
    view.pin = key && view.byKey.has(key) ? key : null;
    if (view.pin && view.listRows.has(view.pin)) press(view.listRows.get(view.pin).step.parentNode, true);
    view.detail.scrollTop = 0;
    // Inspector navigation can select a card beyond the three shown in a bay.
    if (view.pin && !view.state.cards.some((c) => c.key === view.pin)) draw();
    details();
    syncHot();
    if (view.state) {
      view.state.open = view.pin !== null;
      view.state.selected = view.pin;
    }
    run();
  }
  function details() {
    const box = view.detail, c = view.pin ? view.byKey.get(view.pin) : null;
    // Closed, it is out of sight and inert: nothing in it takes the focus. The old text stays while it slides away.
    view.body.classList.toggle('open', Boolean(c));
    if (!c) { view.pin = null; box.classList.remove('open'); box.toggleAttribute('inert', true); return; }
    const ctx = view.ctx, h = ctx.h;
    // Each card it waits on as its line draws it (dep, below): a change of that card alone draws the details again.
    const on = [...(c.kind === 'run' && c.waitsOn !== null && c.waitsOn !== undefined ? [c.waitsOn] : []), ...(c.waitsFor || [])].map((n) => {
      const d = find(c, n);
      return d && [d.url, d.title, chipWord(d) || status(d), shownKind(d)];
    });
    const runAll = c.steps[3] && c.steps[3].state === 'now' ? runs(c, c.steps[3]) : '';
    const sig = JSON.stringify([c, ctx.hours(), view.multi, status(c), time(c), runAll, on]);
    box.classList.add('open');
    box.toggleAttribute('inert', false);
    if (sig === view.detailSig) return;
    view.detailSig = sig;
    const head = h('h2');
    head.append(ctx.issueLink(c));
    if (view.multi) head.append(h('span', 'b3-repo', c.repo));
    // A card that waits on others says its state alone (chipWord): the cards it waits on are links in its lines below (dep).
    const chip = h('p', `b3-chip b3-c-${shownKind(c)}`);
    chip.append(h('i'), chipWord(c) || say(c));
    const six = h('ol', 'b3-six');
    // A card of a project that skips the Test step (testSkip) lists no Test step, but a Test step that failed or is in
    // work stays: it is the step the card stopped in. (On the belt, a card whose Test step was skipped keeps it drawn.)
    c.steps.forEach((s, i) => {
      if (c.testSkip && i === 3 && s.state !== 'failed' && s.state !== 'now') return;
      const li = h('li', `s-${s.state}`), when = s.state === 'done' && num(s.sec) ? ctx.took(s.sec) : s.state === 'now' ? (time(c) ? `${time(c)} so far${runs(c, s)}` : '') : s.state === 'todo' ? '' : s.state;
      li.append(h('span', null, MARK[s.state]), i === c.at && c.kind === 'run' ? stepName(c) : i === 0 && s.state === 'done' && s.replyFix === 'done' ? 'Build · reply check fixed' : i === 0 && s.state === 'done' && s.lintFix === 'done' ? 'Build · lint fixed' : s.name, h('em', null, when));
      six.append(li);
    });
    ctx.patch(view.statusRow, [chip, view.focusCam]);
    const parts = [h('div', 'b3-eyebrow', KIND[c.kind]), head, cardText(h('p', 'b3-ttl'), c.title || 'untitled', c), view.statusRow];
    if (c.back) parts.push(h('p', 'why-block b3-return', backLine(c.back)));
    parts.push(h('h3', null, 'Pipeline'), six);
    const tests = c.tests, p = progress(c);
    if (p && c.files && c.files.now) {
      const pb = h('div', 'b3-pb'), bar = h('i');
      fill(bar, p.share);
      pb.append(bar);
      parts.push(h('h3', null, 'Tests'), pb, h('p', null, p.whole || p.text));
    } else if (tests) {
      // The Board's facts as parts (ctx.text): the share run as a measure with its bar, the failed count as a red tile.
      const row = h('p', 'fact-row');
      row.append(ctx.text.measure('Progress', tests.done, `${tests.of} run`), ctx.text.count(num(tests.failed) ? tests.failed : 0, 'failed', 'bad'));
      parts.push(h('h3', null, 'Tests'), row);
    } else if (c.files && c.kind === 'run') {
      const row = h('p', 'fact-row');
      row.append(ctx.text.measure('Progress', c.files.run, `${c.files.of} test files run`));
      parts.push(h('h3', null, 'Tests'), row);
    }
    if (c.reviews.length) {
      parts.push(h('h3', null, 'Reviews'));
      // A row a review: its state chip and a mark a severity count, the review parts (parts/belt-reviews.js parts()),
      // with no judge chips and no lists.
      const RV = window.DASH_APP.use('belt-reviews', {});
      c.reviews.forEach((r) => {
        const p = h('p', 'fact-row b3-review');
        p.append(...RV.parts(ctx, r, { zero: false, press: () => {} }).head);
        parts.push(p);
      });
    }
    if (c.kind === 'blocked') {
      const reason = h('div', 'why-block why');
      ctx.text.fill(reason, c.reason, ctx.text.repoOf(c), new Set(), 'why');
      parts.push(h('h3', null, c.yes ? 'Waiting for your yes' : 'Stuck because'), reason);
      if (num(c.since)) parts.push(h('p', null, `Since ${ctx.stamp(c.since, { date: true })} · ${time(c)}`));
    }
    // A card c waits on, as parts (ctx.text): its issue a link (the found card's address, else the one ctx.text.issueRef
    // makes from c's own), then, when the Board has that card (find), its title and its state a chip in the colour of
    // the state shown (shownKind). A list of them shows 3 and an "N more" button for the others (names), in one line.
    const dep = (n) => {
      const d = find(c, n), x = ctx.text.issueRef(c.url, n), to = d && typeof d.url === 'string' ? d.url : x && x.url, s = h('span', 'b3-dep');
      s.append(ctx.text.named('issue', ref(n), to || undefined), ...(d ? [...(d.title ? [cardText(h('span'), d.title, d)] : []), ctx.chip(chipWord(d) || status(d), TONE[shownKind(d)] || 'quiet')] : []));
      return s;
    };
    const deps = (...xs) => { const p = h('p', 'fact-row b3-deps'); p.append(...xs); return p; };
    const all = () => ctx.text.names(c.waitsFor, null, dep, `b3 ${c.repo}#${c.issue} waits`);
    if (c.kind === 'run' && c.waitsOn !== null && c.waitsOn !== undefined) parts.push(h('h3', null, 'Waiting on'), deps(dep(c.waitsOn), 'to land first'));
    if (c.kind === 'waiting') parts.push(h('h3', null, 'Waiting on'), deps(all()));
    // Releasing it is needed, not enough: an open issue it depends on, or a rule that skips it, still keeps it back.
    if (c.kind === 'held') parts.push(h('h3', null, 'Held'), h('p', null, 'Held on the Board. Conveyor does not pick it until someone releases it.'),
      ...(c.waitsFor.length ? [deps('Waits on', all())] : []));
    // Its cost a measure and, on the belt, its model turns in this step a count tile (ctx.text).
    if (c.usd !== null) {
      const meta = h('p', 'b3-meta fact-row');
      meta.append(ctx.text.measure('Cost so far', ctx.money(c.usd, c.estimate)), ...(c.kind === 'run' && num(c.turns) ? [ctx.text.count(c.turns, 'turns in this step')] : []));
      parts.push(meta);
    }
    // Drawn in place (ctx.patch): the text is redrawn as the card's time runs, and a node drawn anew lost what it held.
    // The × (already in the box) stays: one drawn anew between its press and its release lost the click (the browser
    // gives it to the element pressed, then gone), so the details did not close. A link kept keeps the keyboard focus.
    ctx.patch(box, [view.nav, ...parts, view.inspector.actions(c, ctx)]);
  }

  // ---- what the scene draws, as plain data and the elements it places ----
  function draw() {
    if (!view.ctx) return;
    if (view.pin && (!view.byKey.has(view.pin) || !matches(view.byKey.get(view.pin)))) view.pin = null;
    const list = lanes().filter(matches);
    view.laneCards = list;
    drawRows(list);
    drawList(list.concat(view.cards.filter((c) => (c.at < 0 || c.at === 6) && matches(c))));
    const inBay = drawBays();
    drawBadges(list);
    drawSum();
    drawDeck();
    details();
    if (view.hover && !view.tip.hidden) { const c = view.byKey.get(view.hover); if (c) drawTip(c); }
    const cards = [
      ...list.map((c, i) => ({ key: c.key, from: c.from, kind: c.kind, row: i, at: c.at, bay: null, slot: null, tag: null, badge: view.badges.get(c.key) || null })),
      ...Array.from(inBay.values(), ({ card: c, bay, slot }) => ({ key: c.key, from: c.from, kind: c.kind, row: null, at: c.at, bay, slot, tag: view.tags.get(c.key).el, badge: null })),
    ];
    view.state = {
      camera: view.camera, auto: view.auto, selected: view.pin,
      open: view.pin !== null, heads: view.heads, bays: view.bayHeads.map((b) => b.el),
      rows: list.map((c, i) => ({ key: c.key, stuck: c.kind === 'blocked', live: c.kind === 'run', hot: c.key === view.hover || c.key === view.pin, at: c.at,
        steps: c.steps.map((s) => s.state), name: view.rows[i].name, now: view.rows[i].now, marks: view.rows[i].marks,
        back: backWay(c) ? { from: c.back.from, to: c.back.to } : null, label: view.rows[i].back })),
      cards,
    };
  }

  // Each second without a snapshot change: update only elapsed labels, minute transitions, the deck clock, and any
  // open details or visible tooltip in place, with no drawRows(), room(), drawList() or drawBays() rebuild.
  function tickClock() {
    view.laneCards.forEach((c, i) => {
      if (c.kind === 'run') {
        const r = view.rows[i];
        if (r) txt(r.text, status(c, true));
      }
      const lr = view.listRows.get(c.key);
      if (!lr) return;
      if (c.kind === 'run' && c.at === 3 && c.files && window.DASH_APP.currentFile(c.files)) {
        const s = said(c);
        if (lr.step.textContent !== s) { txt(lr.step, s); view.listSig = ''; }
      }
      if (!Number.isNaN(c.since)) {
        const m = minutes(mins(c));
        if (lr.min.textContent !== m) { txt(lr.min, m); view.listSig = ''; }
      }
    });
    view.landedShown.forEach((c) => {
      const t = view.tags.get(c.key);
      if (t) txt(t.sub, status(c));
    });
    if (view.listMode) of('landed').forEach((c) => {
      const row = view.listRows.get(c.key);
      if (!row) return;
      txt(row.step, status(c));
    });
    if (view.ro) txt(view.ro.clock, deckTime(Date.now(), true));
    if (view.pin) details();
    if (view.hover && !view.tip.hidden) {
      const c = view.byKey.get(view.hover);
      if (c) drawTip(c);
    }
  }

  // ---- the frame loop: only while the panel is in view and the page is ----
  // A collapsed panel's body is hidden, but shown full screen, or filling the window, all the same (app.css
  // .panel:fullscreen, .panel.b3-fill).

  function visible() {
    const r = view.root, fs = document.fullscreenElement || view.filled, hid = r && r.closest('[hidden]');
    const shown = !hid || Boolean(fs && fs !== hid && fs.contains(hid) && hid.classList.contains('panel-body'));
    return Boolean(r && r.isConnected && shown && view.inView && document.visibilityState !== 'hidden' && !view.listMode);
  }
  // Once the scene says it has settled (every spring at rest, nothing pulsing) no frame is asked for (#569) until an
  // update, a resize, the pointer on another card, the details opening or closing, or the panel back in sight runs it again.
  function run(immediate = false) {
    if (view.raf !== null || !view.scene || !visible()) return;
    view.still = false;
    view.last = view.seenAt = Date.now();
    const frame = () => {
      view.raf = null;
      if (!visible() || !view.scene) return;  // stopped; a refresh, the clock or the panel back in view starts it again
      const t = Date.now(), dt = Math.min(0.05, Math.max(0, (t - view.last) / 1000));
      view.last = t;
      view.state.motion = view.ctx.motion();
      // A frame reads no layout unless the window was resized since the last frame: a read each frame laid the page
      // out 60 times a second and made a scroll stutter (#562).
      if (view.resized) { view.resized = false; room(); }
      try { view.still = view.scene.frame(view.state, dt) === true; }
      catch (e) { fail(`The floor stopped drawing: ${e.message}. Showing List.`); return; }
      // The scene's resize, in that frame, may have asked for the next one already.
      if (!view.still && view.raf === null) view.raf = window.requestAnimationFrame(frame);
    };
    if (immediate) frame();
    else view.raf = window.requestAnimationFrame(frame);
  }
  function webgl() {
    try { const c = document.createElement('canvas'); return Boolean(c.getContext('webgl2') || c.getContext('webgl')); } catch (e) { return false; }
  }
  function fail(text) {
    view.failed = true;
    view.note.textContent = text;
    view.note.hidden = false;
    view.three.disabled = true;
    view.focusCam.disabled = true;
    showMode(true);
  }
  // The scene's code (and three.js with it) is fetched the first time the panel is shown.
  function load() {
    if (view.scene || view.loading || view.failed || !visible()) return;
    if (!webgl()) { fail('WebGL is unavailable. The Board shows all cards in List.'); return; }
    view.loading = true;
    const mod = window.DASH_BELT3D_SCENE ? Promise.resolve(window.DASH_BELT3D_SCENE) : import(new URL('belt3d-scene.js', document.baseURI).href);
    mod.then((m) => {
      view.scene = m.createScene({ host: view.stage, labelsEl: view.labels, hover: tip, pick, wake: run });
      view.stage.addEventListener('webglcontextlost', (event) => {
        fail('WebGL lost the floor. Showing List.');
        event.target.addEventListener('webglcontextrestored', () => {
          view.failed = false;
          view.three.disabled = false;
          view.focusCam.disabled = false;
          view.note.hidden = true;
          if (!view.choseList) showMode(false);
        }, { once: true });
      }, true);
      view.loading = false;
      run(true);
    }).catch((e) => { view.loading = false; fail(`The Board could not draw the floor: ${String((e && e.message) || e)}`); });
  }
  function wake() { load(); if (visible() && !view.roomed && view.stage.getClientRects().length) view.resized = true; run(); }

  // Full screen sets the panel header aside. Its button stays in the strip.
  // Where that API is missing or refuses, the same button makes the panel fill the browser window instead (app.css
  // .b3-fill), the page behind it held still. The button, Esc or the browser's own way out bring it back; on the way
  // in and out, and on each resize of the window (a turn of the phone; not one of the height alone) while it fills it,
  // the floor is fitted anew.
  // A resize of the height alone (app.js heightOnlyWatch) does not fit the floor again: a canvas resized mid-scroll
  // shows black until its next frame.
  const heightOnlyWatch = () => window.DASH_APP.heightOnlyWatch();
  function fullTool(ctx, el) {
    const panel = el.closest('.panel'), bar = panel && panel.querySelector('.panel-tools');
    if (!bar) return;
    const api = document.fullscreenEnabled === true && typeof panel.requestFullscreen === 'function' && typeof document.exitFullscreen === 'function';
    const b = ctx.h('button', 'tool full');
    b.type = 'button';
    const show = () => {
      const on = document.fullscreenElement === panel || view.filled === panel, label = on ? 'Leave full screen' : 'Show Belt 3D full screen';
      b.setAttribute('aria-label', label); b.title = label;
      txt(b, on ? 'Exit' : 'Fullscreen');
      b.classList.add('b3v-btn');
      // Keep a way out of fullscreen in the header even if an error replaces the floor.
      const strip = el.contains(view.sum), home = strip ? view.sum : bar;
      panel.classList.toggle('b3-headless', on && strip);
      if (b.parentNode !== home) {
        const had = document.activeElement === b;
        if (strip) home.append(b); else home.prepend(b);
        if (had) ctx.focusQuiet(b);
      }
    };
    // The panel's body changed (an error, "empty", or the floor back): the button follows the strip.
    if (typeof window.MutationObserver === 'function') new window.MutationObserver(show).observe(el, { childList: true });
    const refit = () => { show(); room(); if (view.scene) view.scene.resize(); wake(); };
    // While it fills the window, the panel taken out of the page (another tab, or Back to one) or hidden puts it back,
    // or the page it leaves behind would be held still with no button to free it.
    const gone = typeof window.MutationObserver === 'function'
      ? new window.MutationObserver(() => { if (!panel.isConnected || panel.hidden) fill(false); }) : null;
    const fill = (on) => {
      if ((view.filled === panel) === on) return;
      view.filled = on ? panel : null;
      panel.classList.toggle('b3-fill', on);
      document.documentElement.classList.toggle('b3-filling', on);
      if (gone && on) {
        gone.observe(document.documentElement, { childList: true, subtree: true });
        gone.observe(panel, { attributes: true, attributeFilter: ['hidden'] });
      } else if (gone) gone.disconnect();
      refit();
    };
    b.addEventListener('click', () => {
      if (view.filled === panel) { fill(false); return; }
      if (!api) { fill(true); return; }
      if (document.fullscreenElement === panel) {
        const p = document.exitFullscreen();
        if (p && typeof p.catch === 'function') p.catch(() => {});
        return;
      }
      // Refused (no user gesture, or a frame that may not): the panel fills the window instead.
      let p;
      try { p = panel.requestFullscreen(); } catch (e) { fill(true); return; }
      if (p && typeof p.catch === 'function') p.catch(() => fill(true));
    });
    document.addEventListener('keydown', (e) => { if (e.key === 'Escape' && view.filled === panel) fill(false); });
    const heightOnly = heightOnlyWatch();
    window.addEventListener('resize', () => { if (!heightOnly() && view.filled === panel && view.scene) view.scene.resize(); });
    if (api) document.addEventListener('fullscreenchange', refit);
    show();
  }

  function matches(c) {
    if (view.query && !`${no(c)} ${c.title} ${c.repo}`.toLowerCase().includes(view.query)) return false;
    if (view.filter === 'rework' ? !backWay(c) : view.filter !== 'all' && c.kind !== view.filter) return false;
    return view.step < 0 || atStep(c, view.step);
  }
  function press(b, on) {
    b.classList.toggle('on', on);
    b.setAttribute('aria-pressed', String(on));
  }
  function setMode(list) {
    view.choseList = list;
    showMode(list);
  }
  // A failed draw can show List before webglcontextlost without changing the user's choice.
  function showMode(list) {
    view.listMode = list;
    view.stage.hidden = list;
    view.list.hidden = !list;
    if (list) tickClock();
    press(view.three, !list);
    press(view.flat, list);
    tip(null);
    if (!list) { draw(); view.resized = true; wake(); }
  }
  function controls(h) {
    const button = (name, fn, cls) => {
      const b = h('button', cls, name);
      b.type = 'button';
      b.addEventListener('click', fn);
      return b;
    };
    Object.assign(view, { filter: 'all', step: -1, query: '', camera: 'Command', auto: false });
    const refresh = () => {
      tip(null);
      draw();
      run();
    };
    view.sum = h('div', 'b3v-strip');
    const pills = h('div', 'b3v-pills');
    const filters = { all: 'All', run: HEAD.run, blocked: HEAD.blocked, rework: 'Rework', waiting: HEAD.waiting, held: HEAD.held, queued: HEAD.queued, landed: HEAD.landed };
    Object.entries(filters).forEach(([k, name]) => {
      const b = button('', () => { view.filter = k === view.filter ? 'all' : k; refresh(); }, `b3v-pill k-${k} b3-k-${k}`);
      view.counts[k] = h('b');
      b.append(h('i'), name, view.counts[k]);
      pills.append(b);
    });
    pills.append(h('span', 'b3v-rule'));
    view.steps = NAMES.map((n, i) => {
      const b = button(n, () => { view.step = view.step === i ? -1 : i; refresh(); }, 'b3v-pill step');
      b.append(h('b'));
      pills.append(b);
      return b;
    });
    const search = h('input', 'b3v-find');
    search.type = 'search';
    search.placeholder = 'Find a card';
    search.setAttribute('aria-label', search.placeholder);
    search.addEventListener('input', () => { view.query = search.value.trim().toLowerCase(); refresh(); });
    pills.append(search);
    const mode = h('div', 'b3v-seg');
    view.three = button('3D', () => setMode(false));
    view.flat = button('List', () => setMode(true));
    press(view.three, true);
    press(view.flat, false);
    mode.append(view.three, view.flat);
    view.sum.append(pills, mode);
    view.dock = h('div', 'b3v-dock');
    const inner = h('div', 'b3v-dock-in'), cams = h('div', 'b3v-seg');
    const change = (camera, auto) => {
      view.state.camera = view.camera = camera;
      view.state.auto = view.auto = auto;
      Array.from(cams.children).forEach((b) => press(b, b === orbit ? auto : b.textContent === camera));
      run();
    };
    for (const name of ['Command', 'Hero', 'Top', 'Focus']) {
      const b = button(name, () => {
        if (name === 'Focus' && !view.pin) pick(view.state.cards[0]?.key);
        change(name, false);
      });
      press(b, name === view.camera);
      cams.append(b);
    }
    const orbit = button('Auto-Orbit', () => change(view.camera, !view.auto));
    press(orbit, false);
    cams.append(orbit);
    inner.append(cams, button('Reset View', () => change('Command', false), 'b3v-btn'));
    view.dock.append(inner);
    view.inspector = window.DASH_APP.use('belt3d-actions', { view, named, matches, pick });
    view.nav = h('div', 'b3-nav');
    for (const [label, glyph, delta] of [['Previous card', '‹', -1], ['Next card', '›', 1], ['Close', '×', 0]]) {
      const b = button(glyph, () => delta ? view.inspector.move(delta) : pick(null), 'b3-close');
      b.setAttribute('aria-label', label);
      view.nav.append(b);
    }
    view.statusRow = h('div', 'b3-status-row');
    view.focusCam = button('Focus Cam', () => {
      if (view.listMode) setMode(false);
      change('Focus', false);
      view.stage.scrollIntoView({ block: 'nearest' });
    }, 'b3v-btn b3-focus');
  }

  function build(ctx) {
    const h = ctx.h, root = h('div', 'b3 b3v');
    view.stage = h('div', 'b3-stage');
    view.labels = h('div', 'b3-labels');
    controls(h);

    // The column heads over the lanes, and the bays' heads.
    view.heads = ['Card', ...NAMES, 'Right now'].map((n, i) => {
      const el = h('div', 'b3-lb b3-hd');
      if (i >= 1 && i <= 6) el.append(h('i', null, String(i)));
      el.append(n);
      return el;
    });
    view.bayHeads = BAYS.map(([kind, name]) => {
      const el = h('div', `b3-lb b3-bh b3-bh-${kind}`), count = h('b', null, '0'), more = h('em');
      el.append(name, count, more);
      return { el, count, more };
    });
    view.labels.append(...view.heads, ...view.bayHeads.map((b) => b.el));
    view.tip = h('div', 'b3-tip b3-glass');
    view.tip.hidden = true;
    const tipTop = h('div'), tipNo = h('b'), tipTitle = h('span');
    tipTop.append(tipNo, tipTitle);
    const tipSmall = h('small'), tipDot = h('i'), tipSay = document.createTextNode('');
    tipSmall.append(tipDot, tipSay);
    view.tip.append(tipTop, tipSmall);
    view.tipParts = { no: tipNo, title: tipTitle, dot: tipDot, say: tipSay };
    view.detail = h('aside', 'b3-detail b3-glass');
    view.detail.setAttribute('aria-live', 'polite');
    view.detail.toggleAttribute('inert', true);
    view.detail.append(view.nav);
    view.note = h('p', 'warn-note b3-note');
    view.stage.append(...buildDeck(h), view.labels, view.tip, view.dock);
    view.list = h('ol', 'b3-list');
    view.list.hidden = true;
    view.list.setAttribute('aria-label', 'Factory cards');
    view.body = h('div', 'b3-body');
    view.body.append(view.stage, view.list, view.detail);
    root.append(view.sum, view.note, view.body);
    view.note.hidden = true;
    view.root = root;
    if (typeof window.IntersectionObserver === 'function') {
      new window.IntersectionObserver((es) => { view.inView = es.some((e) => e.isIntersecting); wake(); }).observe(root);
    }
    document.addEventListener('visibilitychange', wake);
    const heightOnly = heightOnlyWatch();
    window.addEventListener('resize', () => { if (heightOnly()) return; view.resized = true; run(); });
  }

  window.DASH_APP.panel({
    id: 'belt3d',
    title: 'Belt 3D',
    size: 'full',
    tab: 'belt3d',  // a tab of its own, the only panel on it
    rows: 'all',  // one floor, its whole height
    projects: true,  // filtered to one project, its cards alone (the part's byRepo)
    isEmpty: (d) => [d.belt, d.needs].every((a) => !Array.isArray(a) || a.length === 0) && landings(d).length === 0
      // An unread queue is unknown, not empty: the floor is drawn, its counts a dash.
      && Boolean(d.queue && typeof d.queue === 'object') && [d.queue.next, d.queue.waiting, d.queue.held].every((a) => Array.isArray(a) && a.length === 0),
    empty(el, ctx) { el.append(ctx.state('empty', 'The floor is empty', 'No card is on the belt, stuck, queued, waiting, held or landed today.')); },
    error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read Belt 3D', message)); },
    // Each second: the times on the floor move on (words in place, nothing for the scene to move), and a panel that came
    // into view loads or starts its scene. A settled scene seen at the last tick asks for no frame (#569); one out of
    // sight since (collapsed, or its tab not shown, when no tick comes at all) draws again.
    tick() {
      if (view.ctx && view.root && view.root.isConnected) tickClock();
      load();
      const vis = visible();
      if (vis && !view.roomed && view.stage.getClientRects().length) view.resized = true;
      if (!view.still || Date.now() - view.seenAt > 1500) run();
      if (vis) view.seenAt = Date.now();
    },
    render(el, d, ctx) {
      view.ctx = ctx;
      if (!view.root) { build(ctx); fullTool(ctx, el); }
      if (el.firstChild !== view.root) el.replaceChildren(view.root);
      view.cards = model(d);
      if (!view.state) view.pin = (view.cards.find(backWay) || view.cards[0])?.key ?? null;
      view.deck = d.deck && typeof d.deck === 'object' ? d.deck : null;
      view.byKey = new Map(view.cards.map((c) => [c.key, c]));
      view.byIssue = new Map();
      view.cards.forEach((c) => { const k = `${c.repo}#${c.issue}`; if (!view.byIssue.has(k)) view.byIssue.set(k, c); });
      view.multi = Array.isArray(d.repos) && d.repos.length > 1;
      if (view.hover && !view.byKey.has(view.hover)) { view.hover = null; view.tip.hidden = true; }
      draw();
      wake();
    },
  });
}());
