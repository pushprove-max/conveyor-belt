// SPDX-License-Identifier: Apache-2.0
// The Board's cards, and each card's own lines (its seats: parts/board-seats.js). Part of panels/board.js, which asks for it
// by name (DASH_APP.use) and gives it what it uses; boot.js loads it before the panels.
(() => {
  'use strict';
  // What this part uses of panels/board.js, set when board.js asks for the part (DASH_APP.part, at the end).
  let S, relSuiteOn, DEPENDS_MAX, num, issues, ctl, waiting, forced, waitsOf, kinds, waitsOnly, labelsOf, holdGroup, groupTitle,
    unlabelable, PART, elOf, relength, say, send, hold, release, releaseLineAt, recordLine, shift, button, arm, slicesOf, sliceState, partChip, unshaped,
    ownCols, projectOf, seats, seatsNote, seatSummary, draw, guarded, sorted, selKey, selBox, facts, areaName, openBy;

  // ---- the cards ----
  const changedText = (login) => `Changed by @${login} after your yes: read it again to build it`;
  // The hold a split puts on its umbrella when its slices are cards with no GitHub issue (sliceCards): the split's, not
  // the owner's, so it names the slice cards it still waits for (each not landed nor ended in the snapshot), a shut one as
  // shut; a landed one and one ended by a plain shut are not waited for (umbrellas()). null for any other issue.
  // splitWaits gives it as {w, done}: w the slice cards waited for ({card, shut}), done the words when there is none;
  // splitHold as its words.
  function splitWaits(x) {
    const s = issues(x && x.sliceCards).filter((c) => c && typeof c.card === 'string');
    if (!s.length) return null;
    const w = s.filter((c) => c.state !== 'landed' && c.state !== 'ended').map((c) => ({ card: c.card, shut: c.state === 'shut' }));
    return { w, lead: `${SPLIT_HELD}: waits for ${w.length} part${w.length === 1 ? '' : 's'}`, done: `each slice landed${s.some((c) => c.state === 'ended') ? ' or was shut' : ''}` };
  }
  const SPLIT_HELD = 'Split into parts';
  function splitHold(x) {
    const s = splitWaits(x);
    return s && (s.w.length ? `${s.lead} (${s.w.map((c) => (c.shut ? `${c.card} (shut)` : c.card)).join(', ')})` : `${SPLIT_HELD}: ${s.done}`);
  }
  // Neutral metadata badge with no ICONS.quiet minus-bar glyph; status tones (ok, warn, bad, info) keep S.ctx.chip().
  function metaChip(word, tone) {
    if (['ok', 'warn', 'bad', 'info'].includes(tone)) return S.ctx.chip(word, tone);
    const el = S.ctx.h('span', 'chip chip-quiet');
    el.append(S.ctx.h('span', null, word));
    return el;
  }
  // Compact split chip for Queue Studio list rows: readable part count without raw slice card IDs.
  function splitCompactChip(x, tone = 'info') {
    const s = splitWaits(x);
    return metaChip(s.w.length ? `Split · ${s.w.length} part${s.w.length === 1 ? '' : 's'}` : 'Split · done', tone);
  }
  // splitHold drawn as a chip (tone): each slice card it waits for a card chip, 3 and an "N more" button for the others.
  function splitChip(x, tone) {
    const ctx = S.ctx, s = splitWaits(x), c = ctx.chip(s.w.length ? s.lead : SPLIT_HELD, tone);
    if (!s.w.length) { c.lastChild.append(': ', s.done); return c; }
    const one = (w) => { const el = ctx.h('span', null); el.append(ctx.text.named('card', w.card), w.shut ? ' (shut)' : ''); return el; };
    c.lastChild.append(' (', ctx.text.names(s.w, null, one, `${x.url} split`), ')');
    return c;
  }
  const parentTag = 'Parent: closes when its parts land';
  function chipsOf(x) {
    const R = window.DASH_REASONS, ruleName = S.ctx.text.ruleName;
    const hold = holdGroup(x);
    return issues(x.reasons).map((r) => {
      if (!r || typeof r !== 'object') return R.UNKNOWN_REASON;
      const rule = R.namedRule(r, ruleName), open = R.landedOpenCount(x, r);
      const map = {
        split: splitHold(x),
        you: hold === 'parents' ? parentTag : hold === 'changed' ? changedText(r.changed)
          : hold === 'new' && r.outside ? 'Opened by someone outside the project: release it to build it' : hold && groupTitle(hold),
        label: `Held by a label: ${r.label}`,
        rule: rule ? `Skipped by a rule: ${rule}` : R.UNKNOWN_REASON,
        standing: rule ? `Skipped by a rule: ${rule}` : R.UNKNOWN_REASON,
        waits: `Waiting on ${issues(r.waitsFor).map(S.ctx.depRef).join(', ')}`,
        // A split's umbrella the record does not hold (its hold failed, or a release before control release refused it) is held by its closed card: that chip names the slices.
        card: r.step === 'blocked' ? 'Card blocked (Needs you)' : (r.step === 'closed' && !kinds(x).includes('you') && splitHold(x))
          || (r.notPushed === true ? 'Landed, not pushed' : open !== null ? R.landedOpenText(open) : `Card ${r.step || 'open'}`),
        parent: 'Waits for its parent card to land',
        approve: 'Approve before build (Needs you)',
        other: R.UNKNOWN_REASON,
      };
      return Object.hasOwn(map, r.kind) ? map[r.kind] : R.UNKNOWN_REASON;
    });
  }
  // An umbrella is never picked: the engine never drops its hold on a release (splitrefuse, lib/control.sh), so it has no Queue. A card that
  // waits on another issue is not in the pick order: it can be held, not moved. One held only by that wait is in Held
  // and can still be held by you, so it is not picked once the issue it waits on closes. Under a sort (sorted(),
  // board-filters.js) the Queue does not show the pick order, so it moves a card only in Column order.
  const benefitOnly = (item) => {
    const rs = issues(item.reasons), isSt = (r) => window.DASH_REASONS.isStanding(r, S.ctx && S.ctx.text && S.ctx.text.ruleName);
    return rs.length > 0 && rs.every(isSt) && !slicesOf(item).length && !splitHold(item);
  };
  const movesOf = (item, col) => {
    const rs = issues(item.reasons);
    const mine = col === 'held' && (rs.some((r) => r.kind === 'you') || benefitOnly(item)) && !slicesOf(item).length && !splitHold(item);
    return { mine, ordered: col === 'queue' && !waiting(item) && !sorted('queue'), heldWait: col === 'held' && waitsOnly(item) };
  };
  // Start now (`control now <issue>`, or `control now <card id>` for a card with no GitHub issue), on each card of Held
  // and Queue: Conveyor releases the card and builds it at the first pick with room for it, ahead of the order,
  // under the cap or beyond it (nowSaid). It spends a card's cost, so it acts on the second click (guarded). Not on
  // a split's umbrella (never built itself) or a card that waits on an open issue it depends on, unless control force
  // sent it past them (the engine's own test, nowrefuse in lib/control.sh), nor once Depends on… added an issue, until
  // a snapshot shows what it waits on (depSaid): the engine refuses those, and its refusal of any other shows on the
  // panel's line. A card with no issue comes here as the Board's filter shapes it (shape): its card id in place of a number.
  const startable = (item) => !slicesOf(item).length && !splitHold(item) && (!waitsOf(item).length || item.forced === true)
    && !(S.depSaid.get(item.issue) || {}).adds;
  // How Start now names what it starts: an issue by #N, a card with no issue by its card id.
  const nowName = (n) => (/^[0-9]+$/.test(String(n)) ? `#${n}` : String(n));
  // The same status replaces Start now in the row and the inspector, including cards without an issue.
  function startingText(since, now) {
    const at = Date.parse(since);
    return Number.isFinite(at) ? `Waiting for a pick, asked ${Math.max(0, Math.floor((now - at) / 1000))} s ago` : 'Waiting for a pick, request time unknown';
  }
  function startingChip(issue) {
    const run = S.d.releaseRun;
    if (relSuiteOn(run) && run.version) return S.ctx.chip(`Waits for the release tests of ${run.version}`, 'info');
    const since = ctl().nowSince?.[issue];
    const chip = S.ctx.chip(startingText(since, Date.now()), 'info');
    if (since) chip.lastElementChild.dataset.askedAt = since;
    return chip;
  }
  function startOn(item) {
    if (issues(ctl()?.now).includes(item.issue)) return startingChip(item.issue);
    return startable(item) ? startNow(item) : null;
  }
  function startNow(item) {
    const n = String(item.issue), t = nowName(n);
    const label = `Start ${t} now: Conveyor builds it at the first pick with room for it, under the cap or beyond it`;
    if (benefitOnly(item)) {
      let relAt = null;
      const capture = (text) => { relAt = releaseLineAt('now', text, n); return recordLine(text); };
      const undo = (r) => {
        if (!relAt) { say(`Not done: Undo has no release time for ${t}.`); return; }
        send('now', ['--undo', relAt, n], null, r);
      };
      return button('Start now', 'btn-primary', 'now', label, () => send('now', [n], null, null, undo, undefined, undefined, { batchRecord: capture }));
    }
    return guarded(`now:${S.d.repo}:${n}`, 'spend', 'Start now', `Click again to start ${t} now`, 'now', label, () => send('now', [n]));
  }
  // What the next pick does: a record the host just answered with says it before the snapshot does (st); and who
  // stopped the picks, in one line with how to start them again, or null (why). The bar shows both. A record that
  // says run before the snapshot does is in the state the engine gives a record of mode run (the snapshot's
  // runState: statenow() in pylib/snapshot/healthin.py, with the picker's own guard, disk and daily-limit checks and
  // spend). That state holds only for the guard and daily limit of the snapshot's record: when the record (c) sets
  // another guard or daily limit (Rules saved one before the Run), or the snapshot has no runState, the Board cannot
  // know what the next pick does, and the state is resuming until the next snapshot, never a guess of running or paused.
  // The snapshot's record has both limits (ctl() merges lib/control-defaults.json); a limit it does not name is not
  // one the engine judged, so only the limits it names are compared.
  const RESUMING = 'Conveyor checks the weekly-limit guard and the daily limit at the next pick. The Board shows what it found in about a minute.';
  function runState(d, c) {
    const s = d.control && typeof d.control === 'object' ? d.control : {}, rules = (r) => (r.rules && typeof r.rules === 'object' ? r.rules : {});
    const moved = ('guard' in s && num(c.guard) !== num(s.guard)) || ('dayusd' in rules(s) && num(rules(c).dayusd) !== num(rules(s).dayusd));
    return typeof d.runState === 'string' && d.runState && !moved ? d.runState : 'resuming';
  }
  // The state of the record the host just answered with (c), or the snapshot's (d.state) when it says no other mode.
  function recordState(d, c) {
    const mode = c ? c.mode : null;
    return S.ctl && mode !== (d.control || {}).mode ? (mode === 'run' ? runState(d, c) : { pause: 'paused', stop: 'stopped' }[mode]) : d.state;
  }
  // The guard's hold in the engine's one line, health's guard.said (guardhold(), lib/control.sh), made a sentence:
  // it names the reading the guard must go above. It speaks of the guard it was read at (guard.at): when g has
  // another guard, or the snapshot has none, '' (pausedSaid's line with g's guard).
  function guardSaid(st, d, g) {
    const gs = st === 'paused by guard' && d.guard && typeof d.guard.said === 'string' && g && num(g.guard) !== null && g.guard === d.guard.at
      ? d.guard.said.trim() : '';
    return gs ? `${gs[0].toUpperCase()}${gs.slice(1)}${/[.!?]$/.test(gs) ? '' : '.'}` : '';
  }
  // The record the bar's state is read with: the answer's when its mode is not the snapshot's (own: the state is the
  // answer's), else the snapshot's own, as its state, spend and reading are of that record, not of an answer that came
  // after it. The pause line (pickState) and the weekly meter (board.js bar) both speak of its guard and limit.
  function stateRecord() {
    const d = S.d, c = ctl(), own = Boolean(S.ctl) && (c ? c.mode : null) !== (d.control || {}).mode;
    return { own, c, g: own ? c : (d.control && typeof d.control === 'object' ? d.control : null) };
  }
  function pickState() {
    const d = S.d, { c, g } = stateRecord(), st = recordState(d, c);
    if (st === 'resuming') return { st, why: RESUMING };
    const gs = guardSaid(st, d, g);
    if (gs) return { st, why: gs };
    return { st, why: S.ctx.pausedSaid(st, d.repo, g && num(g.guard) !== null ? g.guard : null, st === d.state ? d.reason : null,
      { spent: d.todayUsd, estimate: d.todayEstimate, limit: g && g.rules ? g.rules.dayusd : null, reading: d.guard ? d.guard.reading : null }) };
  }
  // Start now's line once the host took it: a loop that does not run, Pause all projects (the machine's state: it leaves
  // the project's own state as it was), a paused or stopped project, the weekly-limit guard and the daily dollar limit
  // still stop the pick, so the line says which ones stop it now. The pick starts it under the cap when a slot is free,
  // else beyond the cap while fewer than nowMax Start now cards run there (the snapshot's nowMax, NOWMAX in
  // lib/control.sh: nowroom()). The Board cannot know which pick that is, nor whether the next pick runs (a cap Rules
  // saved, a card that ends or still pushes, a project that resumes), so the line names that rule and never promises a
  // pick. Only when the picks run and the belt shows nowMax Start now cards beyond the cap (a card that landed and still
  // pushes has no beyond, so the count is never too high) does it say what frees room for the issue.
  function nowSaid(n) {
    const all = S.ctx.machineState() === 'paused' ? S.ctx.pausedSaid('paused', null, null) : null, ps = pickState(), t = nowName(n);
    const most = num(S.d.nowMax) !== null ? `while fewer than ${S.d.nowMax} Start now cards run there` : 'while Conveyor has one free for Start now';
    const go = `${t} starts at the first pick with room for it: a free slot under the cap, else a slot beyond the cap ${most}. The Board shows its card when it starts.`;
    const stop = S.d.loop === false ? `Conveyor's loop does not run for ${S.d.repo}.` : [all, ps.st === 'resuming' ? null : ps.why].filter(Boolean).join(' ');
    if (stop) return `${t} does not start yet. ${stop} Then ${go}`;
    if (ps.st === 'resuming') return `${ps.why} ${go}`;
    const own = ownCols(S.d), beyond = own.building.concat(own.review).filter((x) => x && x.beyond === 'control now').length;
    if (num(S.d.nowMax) === null || beyond < S.d.nowMax) return go;
    return `${t} starts ahead of the queue, in the order you asked for Start now, when a pick has room for it. ${beyond} Start now cards already run beyond the cap, the most`
      + ' Conveyor runs there. Room is a free slot under Cards at once (fewer running cards than Cards at once, as after you'
      + ' raise Cards at once or enough cards end), or a slot beyond the cap after one of those Start now cards ends.'
      + ' The Board shows its card when it starts.';
  }
  // The card's keys, its drag and phone move buttons act on the card as the last draw gave it (card.item): the Board
  // keeps a card's node through a refresh (rows(), parts/board-rows.js). Inspector-only controls (Depends on…,
  // Edit/Pick for me, Show the change, Remove the label) live in parts/board-inspector.js.
  function moves(card, item, col) {
    const h = S.ctx.h, acts = h('div', 'board-moves');
    const t = `#${item.issue}`, now = () => (acts.closest('.bcard') || card).item || item;
    card.item = item;
    const { mine, ordered, heldWait } = movesOf(item, col);
    const fk = (a) => `bcard:${S.d.repo}:${col}:${item.issue}:${a}`;
    const mk = (text, act, label, fn) => { const b = button(text, 'btn-quiet', act, label, fn); b.dataset.focus = fk(act); return b; };
    if (mine) acts.append(mk('Queue', 'release', `Queue ${t}: release the hold`, () => release(now())));
    if (col === 'queue' || heldWait) acts.append(mk('Hold', 'hold', `Hold ${t}`, () => hold(item)));
    if (ordered) {
      acts.append(mk('Move up', 'up', `Move ${t} up`, () => shift(item, -1)),
        mk('Move down', 'down', `Move ${t} down`, () => shift(item, 1)));
    }
    const sn = startOn(item);
    if (sn?.dataset.act === 'now') {
      sn.dataset.focus = fk('now');
      sn.classList.add('btn-primary');
      acts.append(sn);
    } else if (sn) card.append(sn);
    card.append(acts);
    card.tabIndex = 0;
    card.setAttribute('aria-label', `${t} ${item.title || ''}: ${col === 'held' ? `held (${chipsOf(item).join(', ')})${mine ? '; the right arrow queues it' : heldWait ?'; the left arrow holds it' : ''}` : ordered ? 'queued; the up and down arrows move it, the left arrow holds it' : waiting(item) ? 'waits for another issue; the left arrow holds it' : 'queued; the left arrow holds it'}; Enter opens the inspector`);
    // Only a key on the card itself moves it: an arrow in a control on the card (a select, a field) is that control's.
    card.addEventListener('keydown', (e) => {
      if (e.target !== card) return;
      const it = card.item || item, m = movesOf(it, col);
      const fn = col === 'held' ? (m.mine ? { ArrowRight: () => release(it) }[e.key] : m.heldWait ? { ArrowLeft: () => hold(it) }[e.key] : null)
        : m.ordered ? { ArrowUp: () => shift(it, -1), ArrowDown: () => shift(it, 1), ArrowLeft: () => hold(it) }[e.key]
          : { ArrowLeft: () => hold(it) }[e.key];
      if (!fn) return;
      e.preventDefault(); fn();
    });
    // Non-draggable controls (buttons, inputs) dispatch dragstart with e.target set to the draggable card <li>,
    // so track the press target on pointerdown/mousedown and clear it on pointer release or dragend.
    const NO_DRAG = 'a, button, input, select, summary, .sel-box';
    let noDrag = false;
    const markPress = (e) => { noDrag = Boolean(e.target && e.target.closest && e.target.closest(NO_DRAG)); };
    const clearPress = () => { noDrag = false; };
    card.addEventListener('pointerdown', markPress);
    card.addEventListener('mousedown', markPress);
    card.addEventListener('pointerup', clearPress);
    card.addEventListener('mouseup', clearPress);
    card.setAttribute('draggable', 'true');
    card.addEventListener('dragstart', (e) => {
      if (noDrag || (e.target && e.target.closest && e.target.closest(NO_DRAG))) { e.preventDefault(); return; }
      S.dragging = { item: card.item || item, col }; card.classList.add('dragging');
      if (e.dataTransfer) { e.dataTransfer.effectAllowed = 'move'; e.dataTransfer.setData('text/plain', String(item.issue)); }
    });
    card.addEventListener('dragend', () => { noDrag = false; S.dragging = null; card.classList.remove('dragging'); elOf(PART).querySelectorAll('.over').forEach((x) => x.classList.remove('over')); });
  }
  // Effective dependsOn list for item: snapshot's open.issues dependsOn with any pending S.depSaid ops applied until
  // retire(read) clears them when a snapshot read at or after X-Answered-At arrives.
  function dependsOnOf(item) {
    const open = issues(S.d.open && S.d.open.issues), own = open.find((x) => x && x.issue === item.issue);
    let out = issues(item.card === item.issue ? item.dependsOn : own && own.dependsOn).slice();
    const said = S.depSaid.get(item.issue);
    if (!said || !Array.isArray(said.ops)) return out;
    for (const op of said.ops) {
      if (op.how === 'add') op.ns.forEach((n) => { if (!out.includes(n)) out.push(n); });
      else if (op.how === 'remove') out = out.filter((x) => !op.ns.includes(x));
    }
    return out;
  }
  // Renders an issue's current dependencies (open.issues dependsOn with pending S.depSaid ops) into box. Returns the count.
  function depList(box, item) {
    const h = S.ctx.h, t = `#${item.issue}`;
    const open = issues(S.d.open && S.d.open.issues);
    const titles = new Map(open.filter((x) => x && x.title).map((x) => [x.issue, x.title]));
    const deps = dependsOnOf(item);
    deps.filter((n) => item.card === item.issue || num(n) !== null).forEach((n) => {
      const one = h('span', 'board-dep');
      one.dataset.dep = String(n);
      const ref = S.ctx.depRef(n);
      const rm = button(`× ${ref}`, 'btn-quiet', 'dep-remove', `Remove ${ref} from the dependencies of ${item.card || t}`, () => depend(item, 'remove', [n]));
      rm.dataset.focus = `dep-remove:${S.d.repo}:${item.issue}:${n}`;
      one.append(rm);
      if (item.card !== item.issue) one.append(h('span', 'board-dep-title', titles.get(n) || 'not open'));
      box.append(one);
    });
    // Another repository's ("owner/repo#N"): named, with no ×: the host removes only a number of this project.
    deps.filter((n) => item.card !== item.issue && typeof n === 'string').forEach((n) => {
      const one = h('span', 'board-dep');
      one.dataset.dep = n;
      one.append(h('span', 'board-dep-ref', n), h('span', 'board-dep-title', 'in another repository'));
      box.append(one);
    });
    return deps.length;
  }
  // "Depends on…": the issue's Depends on: line on GitHub, written by the host (POST control depends). The owner types
  // or picks open issues of the project to add. The card says at once what it now waits on, until a snapshot begun at
  // or after the answer shows it (render).
  function depForm(item) {
    const h = S.ctx.h, t = `#${item.issue}`, box = h('div', 'board-deps');
    const open = issues(S.d.open && S.d.open.issues);
    const f = h('input', 'field');
    f.type = 'text'; f.dataset.act = 'dep-input'; f.placeholder = 'Issue numbers: 7, 9';
    f.setAttribute('aria-label', `Open issues ${t} depends on`);
    f.value = S.depText;
    f.addEventListener('input', () => { S.depText = f.value; });
    const add = () => {
      const ns = depNumbers(S.depText);
      if (!ns.length) { say(`Type the number of an open issue ${t} depends on.`); return; }
      if (ns.includes(item.issue)) { say(`${t} cannot depend on itself.`); return; }
      if (ns.length > DEPENDS_MAX) { say(`At most ${DEPENDS_MAX} issues at once.`); return; }
      depend(item, 'add', ns, undefined, { btn: addBtn, focus: `dep-add:${S.d.repo}:${item.issue}` });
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
    const addBtn = button('Add', 'btn-quiet', 'dep-add', `Add these issues to the ones ${t} depends on`, add);
    addBtn.dataset.focus = `dep-add:${S.d.repo}:${item.issue}`;
    box.append(f, addBtn, S.ctx.depPicked(f, open, item.issue));
    return box;
  }
  // The issue numbers typed in a Depends on… field, each once (Inspector, Select bar and Queue Forecast).
  const depNumbers = (text) => Array.from(new Set((String(text).match(/\d+/g) || []).map(Number))).filter((n) => n > 0);
  window.DASH_APP.depNumbers = depNumbers;
  // repo: the project it is sent to, else the one on screen (send).
  function depend(item, how, ns, repo, opts) {
    const t = ns.map(S.ctx.depRef).join(', ');
    return send('depends', [String(item.issue), how].concat(ns.map(String)), (at) => {
      const prev = S.depSaid.get(item.issue);
      const ops = (prev && Array.isArray(prev.ops) ? prev.ops : []).concat([{ how, ns }]);
      const pendingAdds = new Set();
      for (const op of ops) {
        if (op.how === 'add') op.ns.forEach((n) => pendingAdds.add(n));
        else if (op.how === 'remove') op.ns.forEach((n) => pendingAdds.delete(n));
      }
      const adds = pendingAdds.size > 0;
      S.depSaid.set(item.issue, { text: how === 'add' ? `Now waits on ${t}.` : `No longer depends on ${t}.`, at, adds, ops });
      S.dep = null; S.depText = '';
    }, repo, undefined, undefined, undefined, opts);
  }
  // A link that opens the Rules tab, where a rule that skips an issue is changed.
  function rulesLink() {
    const a = S.ctx.h('a', 'board-rules-link', 'Rules');
    a.href = '?tab=rules&view=rules';  // the Rules view (parts/rules-studio.js), whichever view was picked before
    a.dataset.act = 'rules-open';
    a.addEventListener('click', (e) => {
      if (e.button || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return;  // a new tab or window opens it as a link
      e.preventDefault();
      S.ctx.setTab('rules', true, { view: 'rules' });  // in the new address alone: Back returns to this one as it was
    });
    return a;
  }
  // "Waiting on #12, #15": each issue a link to it, so the card it waits on is one click away; another
  // repository's ("owner/repo#7") is said as that, a link to it too (refOf). Each one the snapshot gives a state for
  // (waitsOn) says why it does not move, as a chip: "Waiting on #12 held". The snapshot's "waiting for a yes"
  // (snapshot/cards.py depstate) is one warn chip. A state that names what it waits for ("waiting for #5, o/r#2, c…-0")
  // is a warn "waiting for" chip, each issue in it a link, a card a card's name and an issue it cannot read its text
  // (waitName). One that is an
  // umbrella waits on its slices, and says so: "Waiting on #12 (its slices #20, #21)". Drawn as parts: the state a warn "Waiting" chip, then " on " and
  // the issues, 3 of them and an "N more" button for the others (app-facts.js names, each list in its place on the card).
  const WAIT_YES = 'waiting for a yes';
  // What a name in "waiting for <names>" is, given what issueRef (parts/app-facts.js) made of it: 'issue' when it read an
  // issue; else 'text' when the name ends in "#N" (an issue reference it cannot read, such as "tools #0": no card id has
  // a "#"), drawn as its text; else 'card' when it is one word, as a card id is; else null: no name. A state with a name
  // that is no name ("waiting for a fresh issue list") is words, a chip of its own, never a card.
  const waitName = (r, ref) => (ref ? 'issue' : /#[0-9]+$/.test(String(r)) ? 'text' : /^\S+$/.test(String(r)) ? 'card' : null);
  function waitingChip(ns, url, on, compact = false) {
    const ctx = S.ctx, c = ctx.h('span', 'fact-row board-wait');
    const link = refOf(url);
    if (compact) {
      c.append(ctx.chip('Waiting', 'warn'), ' on ', ctx.text.names(issues(ns), null, (n) => link(n), `${url} waits`));
      c.dataset.reason = 'waits';
      return c;
    }
    const state = (n) => {
      const um = slicesOf(issues(S.d.open && S.d.open.held).find((x) => x && x.issue === n));
      if (um.length) return [' (its slices ', ctx.text.names(um, null, link, `${url} waits: slices of ${n}`), ')'];
      const w = issues(on).find((x) => x && x.issue === n), st = w && typeof w.state === 'string' ? w.state : '';
      if (st === WAIT_YES) return [' ', ctx.chip(st, 'warn')];
      const m = /^waiting for (.+)$/.exec(st), rs = m ? m[1].split(', ') : [];
      const ks = rs.map((r) => waitName(r, ctx.text.issueRef(url, r)));
      if (m) {
        if (!ks.includes(null)) {
          const ref = (r) => { const k = ks[rs.indexOf(r)]; return k === 'issue' ? link(r) : k === 'card' ? ctx.text.named('card', r) : r; };
          return [' ', ctx.chip('waiting for', 'warn'), ' ', ctx.text.names(rs, null, ref, `${url} waits: ${n} waits for`)];
        }
        return [' ', ctx.chip(st, 'warn')];
      }
      return st ? [' ', partChip({ state: st })] : [];
    };
    const one = (n) => {
      const s = ctx.h('span', 'board-wait-on');
      s.append(link(n), ...(typeof n === 'number' ? state(n) : []));
      return s;
    };
    c.append(ctx.chip('Waiting', 'warn'), ' on ', ctx.text.names(issues(ns), null, one, `${url} waits`));
    c.dataset.reason = 'waits';
    return c;
  }
  function unlabeledNotice(el) {
    el.classList.add('is-pending');
    el.append(S.ctx.h('p', 'board-from board-sent', 'Label removed: the issue goes into the queue in about a minute.'));
  }
  // Pending release/dependency status notices for an issue (shared by list rows and the Issue Inspector).
  function statusNotices(el, item, scope) {
    const h = S.ctx.h;
    if (S.released.has(item.issue) && waitsOf(item).length && !(ctl() && issues(ctl().held).includes(item.issue))) {
      const n = h('p', 'board-from');
      n.append('Released from hold. Still waits on ', S.ctx.text.names(waitsOf(item), null, refOf(item.url), `${item.url} ${scope}`), '.');
      n.setAttribute('role', 'status');
      el.append(n);
    }
    if (S.depSaid.has(item.issue)) {
      const n = h('p', 'board-from board-deps-said', S.depSaid.get(item.issue).text);
      n.setAttribute('role', 'status');
      el.append(n);
    }
  }
  // What a card held by more than the owner offers: removing the label that holds it (confirmed once), or why it is not
  // queued from here.
  function heldWhy(card, item) {
    const h = S.ctx.h, t = `#${item.issue}`, labels = labelsOf(item);
    if (S.unlabeled.has(item.issue)) { unlabeledNotice(card); return; }
    if (unlabelable(item)) {
      const what = `${labels.length === 1 ? 'the label' : 'the labels'} ${labels.join(', ')}`;
      const armed = S.armed === `unlabel:${item.issue}`;
      const b = button(armed ? `Click again: remove ${what} from ${t} on GitHub` : `Remove ${what} and queue it`, armed ? 'board-danger' : 'btn-quiet', 'unlabel',
        armed ? `Confirm: remove ${what} from ${t} on GitHub and queue it` : `Remove ${what} from ${t} and queue it`, () => {
          if (!armed) { arm(`unlabel:${item.issue}`); return; }
          S.armed = false;
          b.textContent = `Remove ${what} and queue it`;
          b.className = 'btn btn-quiet';
          b.setAttribute('aria-label', `Remove ${what} from ${t} and queue it`);
          b.setAttribute('aria-pressed', 'false');
          delete b.dataset.armed;
          send('unlabel', [String(item.issue)].concat(labels), () => { S.unlabeled.add(item.issue); });
        });
      b.dataset.focus = `unlabel:${S.d.repo}:${item.issue}`;
      b.setAttribute('aria-pressed', String(armed));
      if (armed) b.dataset.armed = '';
      card.append(b);
    } else if (issues(item.reasons).some((x) => x && x.kind === 'rule' && window.DASH_REASONS.isNamedRule(x, S.ctx.text.ruleName))) {
      // The rule is changed in Rules: the link opens that tab.
      const p = h('p', 'board-why', 'Skipped by a rule: change it in ');
      p.append(rulesLink(), ' to queue it.');
      card.append(p);
    }
  }
  // ---- a card's own builder, reviewer and judge: parts/board-seats.js (projectOf, seats, seatsNote) ----

  function issueCards(col, items) {
    const by = openBy();
    return items.map((item) => card(col, item, facts(item, by)));
  }
  function card(col, item, { pri, areas }) {
    const h = S.ctx.h, ctx = S.ctx, el = h('li', 'bcard'), sel = selKey(item);
    el.dataset.col = col; el.dataset.issue = String(item.issue);
    const selected = S.selected === item.issue;
    if (selected) el.classList.add('is-selected');
    if (selected && S.expanded === item.issue) el.setAttribute('aria-current', 'true');
    const head = h('div', 'row-main bcard-top'), body = h('div', 'queue-body'), ref = ctx.issueLink(item);
    ref.classList.add('sha-chip');
    head.append(...selBox(el, sel, `#${item.issue}`));
    if (col === 'queue' && num(item.next) !== null) head.append(h('span', 'chip chip-info', `#${item.next}`));
    head.append(body);
    body.append(ref);
    if (pri) body.append(metaChip(pri, col === 'queue' ? 'warn' : 'quiet'));
    areas.forEach((area) => body.append(metaChip(areaName(area), 'quiet')));
    const tags = cardTags(col, item);
    if (!tags.childElementCount) tags.append(metaChip(col === 'queue' ? 'Queued' : 'Held', col === 'queue' ? 'ok' : 'warn'));
    body.append(tags, h('span', 'board-title', item.title || 'untitled'));
    el.append(head);
    waitingCard(el, col, item, tags);
    return el;
  }
  // The tag of a queued row of a kind whose lanes all hold a card while lending is off (the snapshot's queue.laneBusy,
  // lanebusy() in conveyor/pylib/snapshot/snapbelt.py): "Waits for Card 1 to Card 4", lanes in a row as a range, others
  // as a list. null for a kind not in it, and for an item of another shape (its lanes not a list of lane numbers).
  // laneNames gives its lanes' names ([first, last] for a range) and run; laneChip draws it with each lane as code.
  function laneNames(kind) {
    const b = typeof kind === 'string' ? issues(S.d && S.d.laneBusy).find((x) => x && typeof x === 'object' && x.kind === kind) : null;
    const ln = b ? issues(b.lanes) : [];
    if (!ln.length || !ln.every((n) => Number.isInteger(n) && n > 0)) return null;
    const run = ln.length > 1 && ln.every((n, i) => i === 0 || n === ln[i - 1] + 1);
    return { run, names: (run ? [ln[0], ln[ln.length - 1]] : ln).map((n) => `Card ${n}`) };
  }
  function laneWait(kind) {
    const l = laneNames(kind);
    return l && `Waits for ${l.names.join(l.run ? ' to ' : ', ')}`;
  }
  function laneChip(kind, compact = false) {
    const l = laneNames(kind), named = S.ctx.text.named;
    if (!l) return null;
    const c = compact ? metaChip('Waits for ', 'quiet') : S.ctx.chip('Waits for ', 'quiet');
    l.names.forEach((n, i) => c.lastChild.append(i ? (l.run ? ' to ' : ', ') : '', named('lane', n)));
    return c;
  }
  // The chip of a Held card's reason r (its words t, chipsOf): a split's hold names its slice cards as card chips in the
  // Inspector (splitChip) or as a compact part count on list rows (splitCompactChip); a rule's skip names its rule as code.
  function heldChip(item, r, t, compact = false) {
    const R = window.DASH_REASONS, kind = r && r.kind, tone = compact || kind === 'you' ? 'warn' : 'quiet';
    if ((kind === 'split' || kind === 'you' || kind === 'card') && t === splitHold(item)) {
      return compact ? splitCompactChip(item, 'info') : splitChip(item, tone);
    }
    const mk = compact ? metaChip : S.ctx.chip;
    const rule = R.isNamedRule(r, S.ctx.text.ruleName) ? R.namedRule(r, S.ctx.text.ruleName) : '';
    if (!rule) return mk(t, tone);
    const c = mk('Skipped by a rule: ', tone);
    c.lastChild.append(S.ctx.text.named('rule', rule));
    return c;
  }
  // Queue status tags shared by compact list rows and the Issue Inspector: wait/forced/pinned chips plus queueTags().
  function queueStatusTags(tags, item, compact) {
    const ctx = S.ctx;
    if (waiting(item)) tags.append(waitingChip(item.waitsFor, item.url, item.waitsOn, compact));
    else if (forced(item)) tags.append(ctx.chip(`Forced past ${item.waitsFor.map(ctx.depRef).join(', ')}`, 'warn'));
    // Pinned in the order and still in the record's held list (Order first keeps a hold it cannot release): the engine skips it until it is queued.
    const c = ctl() || {}, is = (n) => String(n) === String(item.issue);
    if (Array.isArray(c.order) && Array.isArray(c.held) && c.order.some(is) && c.held.some(is)) tags.append(ctx.chip('Pinned, still held', 'warn'));
    queueTags(tags, item, compact);
  }
  // Compact tags of a list row in Held or Queue: follow-up, retry, and why it is held or what it waits on.
  function cardTags(col, item) {
    const ctx = S.ctx, tags = ctx.h('div', 'board-tags');
    if (item.justAdded) tags.append(metaChip('just added', 'quiet'));
    if (item.followup) tags.append(ctx.chip('Follow-up', 'info'));
    if (item.retried) tags.append(metaChip('Retried', 'quiet'));
    if (col === 'held') chipsOf(item).forEach((t, i) => {
      const r = issues(item.reasons)[i];
      const c = r && r.kind === 'waits' ? waitingChip(issues(r.waitsFor), item.url, item.waitsOn, true) : heldChip(item, r, t, true);
      c.dataset.reason = r && typeof r.kind === 'string' && r.kind ? r.kind : 'other'; tags.append(c);
    });
    else queueStatusTags(tags, item, true);
    return tags;
  }
  // The tags only a Queue row gets: why the belt does not take it yet.
  function queueTags(tags, item, compact = false) {
    const ctx = S.ctx;
    // Every lane that takes its kind holds a card: it waits for one of them to end.
    const lw = waiting(item) ? null : laneChip(item.cardKind, compact);
    if (lw) tags.append(lw);
    // The machine holds this card back (its cap, its load or its free memory): why, with the reading.
    if (typeof item.room === 'string' && item.room) tags.append(ctx.chip(item.room, 'warn'));
    // The release limit keeps it off the belt until that release is out or stopped (the snapshot's release: its version).
    if (typeof item.release === 'string' && item.release) tags.append(ctx.chip(`Waits for release ${item.release}`, 'warn'));
  }
  // A split issue (the rule Split large issues On), or a parent of GitHub sub-issues, is held as the umbrella of its
  // slices until each one lands or is already done on main: never built itself, so it has no Queue; each slice with its state.
  function sliceList(el, item) {
    const h = S.ctx.h, um = slicesOf(item), link = refOf(item.url);
    if (!um.length) return;
    const p = h('p', 'board-from board-umbrella');
    p.append('Split into ', S.ctx.text.names(um, null, link, `${item.url} slices`), '; closes when they land');
    el.append(p);
    const ul = h('ul', 'board-slices'), raw = unshaped();
    um.forEach((n) => {
      // A slice being built names its step, as the umbrella's part does (parts/board-push.js parents()): its state chip.
      const st = sliceState(n, raw, item.issue), li = h('li', 'board-slice');
      li.append(link(n), ' ', partChip(st));
      li.dataset.slice = String(n); li.dataset.state = st.state;
      ul.append(li);
    });
    el.append(ul);
  }
  // An issue a card names, as a link to it from the card's own issue address url (parts/app-facts.js issueRef reads its
  // forms). issueLink opens the inline drawer for a local project's #N issue, else links to its issue address or renders
  // plain text; any other r is its text.
  const refOf = (url) => (r) => { const x = S.ctx.text.issueRef(url, r); return x ? S.ctx.issueLink(x.url || x.name ? x : { ...x, repo: S.d.repo }) : String(r); };
  // Compact row body in Held or Queue (card). Row drag, arrow keys and phone move buttons stay active with checkboxes.
  function waitingCard(el, col, item, tags) {
    const h = S.ctx.h;
    const isSplit = Boolean(splitHold(item) || slicesOf(item).length);
    const mine = typeof item.repo !== 'string' || !item.repo || item.repo === S.d.repo;
    if (isSplit) {
      if (!kinds(item).includes('you')) tags.append(metaChip(parentTag, 'info'));
    } else if (mine && num(item.issue) !== null && item.issue > 0) {
      tags.append(h('span', 'board-seat-summary', seatSummary(item, projectOf(S.d.repo))));
    }
    if (col === 'held' && S.unlabeled.has(item.issue)) unlabeledNotice(el);
    statusNotices(el, item, 'released');
    moves(el, item, col);
  }
  // A card the pick held again after someone changed its text since your release (the snapshot's open.held changed:
  // {by, before, now}, lib/snapshot.sh): Show the change shows the text you said yes to and the text now, side by side,
  // or one above the other on a narrow screen. The issues whose change is open stay so across redraws.
  const changeOpen = new Set();
  function changeView(el, item) {
    const h = S.ctx.h, c = item.changed;
    if (!c || typeof c !== 'object' || typeof c.by !== 'string' || !c.by) return;
    const open = changeOpen.has(item.issue);
    const b = button(open ? 'Hide the change' : 'Show the change', 'btn-quiet', 'show-change', `#${item.issue}: the text at your yes and the text now`,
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
    // index.html (html.ct: its ct-shell.css draws .diff-split) draws the mockup's side-by-side diff (sideDiff,
    // parts/app-format.js): each line beside its line, a changed line marked, and who edited it on the side Now.
    if (document.documentElement.classList.contains('ct')) box.append(S.ctx.text.sideDiff('At your yes', before, `Now (edited by @${c.by})`, now));
    else {
      // Each side one row a line, with Copy for its raw text (textRows): no raw text block.
      const side = (label, text) => { const p = h('div', 'rules-change-side'); p.append(h('p', 'reason', label), S.ctx.textRows(text, 'seen', 'Copy the text')); return p; };
      box.append(side('At your yes', before), side('Now', now));
    }
    el.append(box);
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
  // The card is read from this part (ownCols: building, review, needs, landed; cached per P.d in a WeakMap card index,
  // first in the panel's own columns), by its project and card id; a card this part does not list (another project's, or
  // an older card of the day) shows none of them, but a landed one (a Landed today row, or its Inspector) shows them
  // from its own row, as rowFoot does: the part keeps only the day's newest landings. The Card Inspector (panel inspect)
  // shows them for a card of any project: one of another project is read from that project's part (projectOf; on a live
  // feed the page asks for it, ctx.askProject, and says so until it comes), and its Settings, Pick for me and Apply act
  // on that project. With every project shown (the Board asks for a project) this part holds the last project picked, so
  // the lines come from the row's own snapshot: a belt row shows only "Waiting behind #N" and the slot beyond the cap; a
  // Landed today row its Done-when check, stalls, split and seats, with no buttons. Each panel that shows them (its
  // redraw, by its id) is drawn again when its own scope changes (footChanged) or on a Board seat/check action (drawn).
  // A control in the lines keeps the keyboard focus through that draw, and the line that says what a change did shows
  // under the card's own lines (say, by where: the card's row in that panel).
  const footers = new Map();
  const late = new Set();  // panels whose row asked before this part had its data, while picking, or while reading a project
  const drawn = () => { draw(); footers.forEach((f) => f()); };
  const FOOT_COLS = ['building', 'review', 'needs', 'landed'];
  const OWN_COLS = { belt: ['building', 'review'], needs: ['needs'], landed: ['landed'] };
  const FOOT_SCOPES = { belt: ['building', 'review', 'landed'], needs: ['needs'], landed: ['landed'], inspect: FOOT_COLS };
  const footCache = new WeakMap();
  const FOCUSABLE = 'a[href], button, input, textarea, select, summary';
  const sigOf = (x) => `${x.tagName}|${x.dataset.act || ''}|${x.dataset.seat || ''}`;
  const sameIn = (box, x) => Array.from(box.querySelectorAll(FOCUSABLE)).filter((y) => sigOf(y) === sigOf(x));
  // The focused control of the lines drawn before (was), as [it, the nth of its kind (tag, data-act, seat) there], or null.
  const focusIn = (was, a) => (was && a && a !== was && was.contains(a) ? [a, sameIn(was, a).indexOf(a)] : null);
  // fold: the open state of the Done-when line where the panel keeps its own (doneWhen), else null.
  function foot(li, panel, c, redraw, acts = true, own = null, fold = null) {
    if (typeof redraw === 'function') footers.set(panel, redraw);
    const was = li.querySelector(':scope > .board-foot'), focus = focusIn(was, li.ownerDocument.activeElement);
    if (was) was.remove();
    footLines(li, panel, c, acts, own, fold, focus);
    const nowFoot = li.querySelector(':scope > .board-foot');
    keepTip(was, nowFoot);
    if (nowFoot) window.ACT_FEEDBACK?.sync?.(nowFoot);
  }
  // An item of the lines drawn before (was) whose tip is open (its aria-describedby: openTip, parts/app-tabs.js) takes
  // the place of its copy in the lines drawn now (box), when the two are drawn the same: the tip stays open, as tick()
  // (parts/app-feed.js) closes a tip whose item left the page. A copy with other words or another tip is left as drawn.
  function keepTip(was, box) {
    const a = was && box ? was.querySelector('[data-tip][aria-describedby]') : null;
    if (!a) return;
    const b = box.querySelectorAll('[data-tip]')[Array.from(was.querySelectorAll('[data-tip]')).indexOf(a)], plain = a.cloneNode(true);
    plain.removeAttribute('aria-describedby');
    if (b && plain.isEqualNode(b)) b.replaceWith(a);
  }
  // foot's lines of the row li, with the old lines already taken out (focus: the control the focus was on there).
  function footLines(li, panel, c, acts, own, fold, focus) {
    // The Inspector of a landed card has the lines of its Landed today row (as below, when the part lists no such card).
    const asRow = panel === 'inspect' && c && c.landed === true ? 'landed' : panel;
    if (!S.d || S.ctx.picking()) { late.add(panel); rowFoot(li, asRow, c, own || S.ctx, focus, fold); return; }
    // The Inspector reads a card of another project from that project's part; every other panel from this one.
    const of = cardRepo(c), P = projectOf(panel === 'inspect' ? of : S.d.repo);
    if (!P) { reading(li, panel, of, focus); return; }
    const got = footItem(panel, c, P);
    if (!got) {
      // A landed card past the part's newest landings: its own row carries its Done-when check, stalls, split and seats.
      if (asRow === 'landed') rowFoot(li, 'landed', c, S.ctx, focus, fold);
      return;
    }
    const { k, item, repo, landed } = got, box = S.ctx.h('div', 'board-foot'), where = `foot:${panel}:${repo}:${c.card}`;
    // An action in the lines says what it did here (say), not in the Board panel clicked last.
    ['click', 'input', 'change', 'keydown'].forEach((t) => box.addEventListener(t, () => { S.from = where; }, true));
    doneWhen(box, item, P, fold); stalls(box, item); splitNote(box, item);
    if (k ==='building' || k === 'review') beltNote(box, item, S.ctx);
    footSeats(box, item, repo === P.repo ? P : null, acts && !landed, where);
    put(li, box, focus);
  }
  // A row's lines while this part holds no card of the row (no data yet, or every project shown), from the row's own
  // snapshot (c), drawn with its panel's ctx (a page opened at every project has never drawn this part). A belt row
  // still says that it let another land first or took a slot beyond the cap. A Landed today row has its own Done-when
  // check, stalls, split and seats (the collector's landed row), with no buttons (a landed card has no step left to
  // set) and no project's file links. fold: as foot's.
  function rowFoot(li, panel, c, ctx, focus, fold = null) {
    if (!ctx || !c || typeof c !== 'object') return;
    if (panel === 'belt') put(li, beltNote(ctx.h('div', 'board-foot'), c, ctx), focus);
    if (panel !== 'landed') return;
    if (!S.ctx) S.ctx = ctx;  // a page opened at every project has never drawn this part
    const box = ctx.h('div', 'board-foot');
    doneWhen(box, c, null, fold); stalls(box, c); splitNote(box, c); seatsNote(box, c, null);
    put(li, box, focus);
  }
  // The project a row's card c names, else the one steered.
  const cardRepo = (c) => (c && typeof c === 'object' && typeof c.repo === 'string' && c.repo ? c.repo : S.d.repo);
  // A card's seats under its lines: with Settings and Pick for me (and the line that says what they did) on a card of
  // its project's part (P) with an issue that can act (ok), else the seats alone.
  function footSeats(box, item, P, ok, where) {
    if (ok && P && num(item.issue) !== null && item.issue > 0) { seats(box, item, P); box.append(footNote(where)); } else seatsNote(box, item, P);
  }
  // A row of panel whose project (of) has no part on the page: it is asked for (''), or why its ask failed is said; the
  // panel is drawn again when the ask ends, and with the Board (late). With nothing to wait for, no lines.
  function reading(li, panel, of, focus) {
    const why = typeof S.ctx.askProject === 'function' ? S.ctx.askProject(of, () => { const f = footers.get(panel); if (f) f(); }) : null;
    if (why === null) return;
    late.add(panel);
    const box = S.ctx.h('div', 'board-foot');
    box.append(S.ctx.h('p', 'board-from board-reading', why ? `The Board data of ${of} did not come: ${why}` : `Reading the Board data of ${of}…`));
    put(li, box, focus);
  }
  // The lines (box) under the row li, when there are any, with the keyboard focus back on the control it was on (focus).
  function put(li, box, focus) {
    if (!box.firstChild) return;
    li.append(box);
    const to = focus ? sameIn(box, focus[0])[focus[1]] : null;
    S.ctx.focusQuiet(to);
  }
  // Cached ownCols(P.d) and multi-entry card index ("<repo>\n<card>" -> [[col, item], ...]) per project part P.d so
  // footItem() resolves cards in O(1) without calling lanes() or unshaped().
  const footRepoOf = (x, fallback) => (typeof x.repo === 'string' && x.repo ? x.repo : fallback);
  function footColsOf(P) {
    const hit = footCache.get(P.d);
    if (hit && hit.repo === P.repo) return hit;
    const raw = ownCols(P.d), index = new Map();
    for (const col of FOOT_COLS) {
      for (const x of raw[col]) {
        if (!x || typeof x.card !== 'string' || !x.card) continue;
        const r = footRepoOf(x, P.repo);
        const key = `${r ?? ''}\n${x.card}`;
        let list = index.get(key);
        if (!list) { list = []; index.set(key, list); }
        list.push([col, x]);
      }
    }
    const entry = { repo: P.repo, raw, index };
    footCache.set(P.d, entry);
    return entry;
  }
  // The card c of a row in panel, as its project's part (P) lists it: {k: its column, first in the panel's own, item,
  // repo, landed: it landed (in landed, or on the belt for its push or the close of its issue)}, else null.
  function footItem(panel, c, P) {
    if (!c || typeof c.card !== 'string' || !c.card) return null;
    const repo = footRepoOf(c, P.repo);
    const all = footColsOf(P).index.get(`${repo ?? ''}\n${c.card}`);
    if (!all) return null;
    const own = OWN_COLS[panel] || [];
    const [k, item] = all.find(([col]) => own.includes(col)) || all[0];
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
    const tip = window.BELT_RULES.gaveWayTip(item);  // the hover's words (parts/belt-rules.js); null: it waits behind none
    if (tip) {
      const p = h('p', 'board-from board-gaveway'), span = h('span', null, 'Waiting behind ');
      if (named) window.DASH_APP.text.fill(span, item.gaveWay, null, new Set(), 'declined');
      else span.append(`#${item.gaveWay}`);
      p.append(ctx.tip(span, tip));
      el.append(p);
    }
    // Start now on a card with no issue: the mark names it by its card id (BELT_RULES.beyondText, parts/belt-rules.js).
    const beyond = window.BELT_RULES.beyondText(item);
    if (beyond) el.append(ctx.chip(beyond, 'warn'));
    return el;
  }
  // After each draw of this part: when what a consumer panel's scope is drawn from changed (its columns' check, step,
  // time, stalls, split, seats or belt notes; the control record's seats; the project's models; the project shown —
  // steered project for belt/needs/landed, every loaded project for inspect), or that panel asked before its data was
  // ready (late), only the affected panels are drawn again once the page's draw is done.
  const seen = new Map();
  const footRowSig = (x) => (x && typeof x === 'object'
    ? [x.repo, x.card, x.issue, x.waiting, x.doneWhen, x.step, x.stepAt, x.time, x.stalls, x.split, x.seats, x.gaveWay, x.gaveWayFixing, x.beyond]
    : null);
  function footChanged() {
    const whole = S.raw && S.raw[0] && typeof S.raw[0] === 'object' ? S.raw[0] : S.d;
    const repos = [...new Set([S.d.repo, whole.repo, ...Object.keys(whole.others && typeof whole.others === 'object' ? whole.others : {})])];
    const projs = new Map();
    for (const r of repos) {
      const P = projectOf(r);
      if (!P) continue;
      const { raw } = footColsOf(P);
      projs.set(r, { P, cols: Object.fromEntries(FOOT_COLS.map((k) => [k, raw[k].map(footRowSig)])) });
    }
    const projPart = (e, cols) => [e.P.repo, e.P.ctl && e.P.ctl.cards, e.P.d.modelSettings, cols.map((k) => e.cols[k])];
    const steered = projs.get(S.d.repo);
    const sigs = new Map([
      ['belt', JSON.stringify([S.d.repo, projPart(steered, FOOT_SCOPES.belt)])],
      ['needs', JSON.stringify([S.d.repo, projPart(steered, FOOT_SCOPES.needs)])],
      ['landed', JSON.stringify([S.d.repo, projPart(steered, FOOT_SCOPES.landed)])],
      ['inspect', JSON.stringify([S.d.repo, Array.from(projs.values(), (e) => projPart(e, FOOT_SCOPES.inspect))])],
    ]);
    const dirty = [];
    for (const panel of footers.keys()) {
      const sig = sigs.get(panel) || sigs.get('inspect');
      if (sig !== seen.get(panel) || late.has(panel)) {
        seen.set(panel, sig);
        late.delete(panel);
        dirty.push(panel);
      }
    }
    for (const [scope, sig] of sigs) {
      if (!footers.has(scope)) { seen.set(scope, sig); late.delete(scope); }
    }
    if (dirty.length) Promise.resolve().then(() => dirty.forEach((panel) => footers.get(panel)()));
  }
  // A card's last Done-when check (the engine's, of its session's reply: doneWhen {items, met, failed}): how many of the
  // issue's Done-when items are met, and, opened, each failed one and each item with its text, the builder's D<n> line
  // and the reviewer's answer where there is one. The items are not in the snapshot: they are read from the page
  // server (GET donewhen: `conveyor.sh history donewhen <card>` on the build machine) each time the owner opens the
  // line, and again while it is open when the card's check or step changes (its stamp: a review's answer leaves the
  // check's count as it was, but moves the card's step). The summary keeps the focus across the draw (data-act).
  // On the Board's rows the line stays open by card, not by panel: a card that moves (On the belt to Landed today) keeps
  // it open. A panel that keeps its own open state (the Card Inspector: fold) opens and closes it apart from the rows.
  // Each stamp is read and kept on its own. A card with no check shows nothing.
  // The check's failed lines (failed), as a list, with url's file links (null: none).
  function dwFailed(failed, url) {
    const h = S.ctx.h, ul = h('ul', 'board-donewhen-list');
    const T = window.DASH_APP.text, known = new Set(failed.flatMap(T.pathsIn));
    failed.forEach((x) => ul.append(T.fill(h('li', null), x, url, known, 'dw')));
    return ul;
  }
  // P: the card's project (its file links), or null (no links). fold: { open(), set(open), fresh }, the line's open
  // state where a panel keeps its own (the Card Inspector: open until the owner closes it there; fresh: true on the
  // first draw of a view); else the Board's, by card (S.dwOpen: closed until the owner opens it).
  function doneWhen(el, item, P, fold = null) {
    const h = S.ctx.h, d = item.doneWhen, url = P ? P.d.repoUrl : null;
    if (!d || typeof d !== 'object' || num(d.items) === null) return;
    const failed = issues(d.failed).filter((x) => typeof x === 'string'), line = `Done when: ${num(d.met) ?? 0} of ${d.items} met`;
    const card = typeof item.card === 'string' && item.card ? item.card : null;
    if (!failed.length && !card) { el.append(h('p', 'board-from board-donewhen', line)); return; }
    const det = h('details', 'board-donewhen');
    const sum = h('summary', null, failed.length ? `${line}, ${failed.length} failed` : line);
    sum.dataset.act = 'donewhen';
    det.append(sum);
    if (failed.length) det.append(dwFailed(failed, url));
    if (card) dwOpenLine(det, item, card, fold, failed, url);
    el.append(det);
  }
  // The open state, its toggle and the items' read of a card's line (det), by doneWhen's fold.
  function dwOpenLine(det, item, card, fold, failed, url) {
    const stamp = JSON.stringify([item.doneWhen, item.step, item.stepAt, item.time]), got = S.dw.get(JSON.stringify([card, stamp]));
    const keep = fold || { open: () => S.dwOpen.has(card), set: (o) => { if (o) S.dwOpen.add(card); else S.dwOpen.delete(card); } };
    det.open = keep.open();
    // The open this line last showed (shown): the toggle of the draw's own open finds the line as it was drawn, also
    // when it comes after a later draw took the line off the page and the owner's close was kept, so it opens nothing.
    let shown = det.open;
    det.addEventListener('toggle', () => {
      const was = shown;
      shown = det.open;
      if (det.open === was || det.open === keep.open()) return;  // the draw's own open, not the owner's
      keep.set(det.open);
      if (det.open) readDoneWhen(item, stamp, true);
      // A line a redraw took off the page before its toggle came: the line drawn in its place shows the owner's open.
      if (!det.isConnected) drawn();
      relength();
    });
    // An open line of a card with a newer check reads its items again, after this draw; a panel's line on its first
    // draw of a view (fold.fresh) reads again items whose read failed, as the owner's open does.
    const again = Boolean(fold && fold.fresh && got && got.error);
    if (det.open && (!got || again)) Promise.resolve().then(() => readDoneWhen(item, stamp, again));
    if (got) dwGot(det, got, failed, url);
  }
  // The read of a card's items (got: busy, data or error) in its open line (det).
  function dwGot(det, got, failed, url) {
    const h = S.ctx.h;
    if (got.data) det.append(dwItems(got.data, failed, url));
    else if (got.error) det.append(h('p', 'board-from', `The items did not come: ${got.error}`));
    else if (got.busy) det.append(h('p', 'board-from', 'Reading the items…'));
  }
  // again: the owner opened the line, so it is read even when this check's items were read before.
  function readDoneWhen(item, stamp, again) {
    const card = item.card, repo = typeof item.repo === 'string' && item.repo ? item.repo : S.d && S.d.repo, k = JSON.stringify([card, stamp]), was = S.dw.get(k);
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
  function dwItems(data, failed, url) {
    const h = S.ctx.h, T = window.DASH_APP.text, list = issues(data.items).filter((x) => x && typeof x === 'object' && num(x.n) !== null);
    if (!list.length) return h('p', 'board-from', 'No item of this check is on record.');
    const str = (s) => (typeof s === 'string' ? s : ''), known = new Set(list.flatMap((x) => [x.text, x.builder, x.reviewer].flatMap(T.pathsIn)));
    const text = (s) => T.fill(h('div', 'dw-text'), s, url, known, 'dw');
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
    if (!n) return;
    // Its state a warn chip; why it ended stays words.
    const p = S.ctx.h('p', 'board-from board-stalls');
    p.append(S.ctx.chip(`Stalled ${n === 1 ? 'once' : `${n} times`}`, 'warn'), ': ended for no progress');
    el.append(p);
  }
  // What the rule Split large issues made of the card's issue (split {result, slices, filed, cards}): with the rule On,
  // the follow-ups it was split into (issues filed, or cards with no issue under Split parts); in shadow, how many
  // slices the judge would have made (BELT_RULES.splitText, parts/belt-rules.js). A kept issue, or a shadow split with
  // no slice count, shows nothing.
  function splitNote(el, item) {
    const t = window.BELT_RULES.splitText(item.split);
    if (t) el.append(S.ctx.h('p', 'board-from board-split', t));
  }
  window.DASH_APP.part('board-cards', function (shared) {
    ({ S, relSuiteOn, DEPENDS_MAX, num, issues, ctl, waiting, forced, waitsOf, kinds, waitsOnly, labelsOf, holdGroup, groupTitle,
      unlabelable, PART, elOf, relength, say, send, hold, release, releaseLineAt, recordLine, shift, button, arm, slicesOf, sliceState, partChip, unshaped,
      ownCols, projectOf, seats, seatsNote, seatSummary, draw, guarded, sorted, selKey, selBox, facts, areaName, openBy } = shared);
    return { chipsOf, splitChip, splitWaits, splitHold, sliceList, heldWhy, depList, depForm, dependsOnOf, changeView,
      queueStatusTags, statusNotices, metaChip, heldChip, refOf, rulesLink, issueCards, foot, footItem, footChanged, footNote, pickState, stateRecord, nowSaid,
      startOn, startingText, startingChip, nowName, laneWait, drawn, startable, benefitOnly, movesOf, depend, depNumbers, waitingChip };
  });
})();
