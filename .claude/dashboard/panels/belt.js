// SPDX-License-Identifier: Apache-2.0
// On the belt: each card being built and where it is. Its part: {cards, cap, building (the loop's count now
// while a snapshot is behind the card records, else null), behind ([{repo, at}]: ctx.behind)}; a card is {repo, card,
// issue, title, url, parent, step, review, of, stepAt, landed, model, tokens, usd, reading, atEnd, live ({turns, lastOutputAt,
// action} | null), reviews, track, start, pickedAt, priorSec, earlier, totalSec, fromRecords, lane (the card at once it
// started on, 1 for Card 1, else null), cardKind (its kind: lib/cardlanes.sh), followup (a review follow-up, with or without a GitHub issue), testSkipped (its last test line was
// skipped: unless a Test run is in work again, its Test step stays drawn skipped and it waits to land)}, as `conveyor.sh snapshot` gives its
// belt (fromRecords: a card started since the kept snapshot, from the card records, with no track or cost yet). track is the six steps Build, Review, Fix,
// Test, Land, Push, each done, now, skipped, failed or todo with its measured seconds, the step in progress (at, label,
// since), reason (why Push failed), files and tests (a running test run's {run, of} and {done, of, failed}) and detail (every recorded step, shown on demand).
// Only what was measured is shown (no estimate of time from past cards): the time in the step, the
// time each finished step took, when the card was picked up and its overall time from then (a card resumed from a
// kept patch counts the earlier card's time and shows its first start). A card's row, and each step in it, is the
// same element from one refresh to the next, so only what changed is redrawn.
(function () {
  const BEAT_MS = 4000;  // the step in progress beats once in this long, with motion on
  const REVIEWS = window.DASH_APP.use('belt-reviews', {});  // a review line's fold (parts/belt-reviews.js)
  // The kinds of card a lane runs, by the id its picked line names (cardKind), as the Rules tab's lanes name them
  // (parts/rules-lanes.js).
  const LANE_KINDS = { issue: 'GitHub issues', followup: 'Review follow-ups', test: 'Test fixes', red: 'Main-red fixes', release: 'Release fixes', hand: 'Hand branches', heal: 'Self-heals' };
  const num = (v) => typeof v === 'number' && Number.isFinite(v);
  // A count of tokens: 950, 412k, 1.3M.
  const count = (n) => (n < 1000 ? `${n}` : n < 999500 ? `${Math.round(n / 1000)}k` : `${(n / 1e6).toFixed(1)}M`);
  function doing(c, ctx) {
    // A card waiting on a same-file card runs no step: its track still names the landing it waits to begin.
    if (c.step === 'waiting') {
      const w = c.waitsOn && typeof c.waitsOn === 'object' ? c.waitsOn : {};
      return `Waiting on ${typeof w.name === 'string' && w.name ? w.name : num(w.issue) ? `#${w.issue}` : 'a card'}${w.state ? ` (${w.state})` : ''}`;
    }
    // A fix is named by what started it (ctx.fixNow), never by the review it follows; its reason is the pill's hover.
    if (c.track && typeof c.track.label === 'string' && /^fix\b/.test(c.track.label)) { const f = ctx.fixNow(c.track); return f ? [f.name, f.why] : 'Fix'; }
    if (c.track && typeof c.track.label === 'string' && c.track.label) return ctx.cap(c.track.label);
    if (c.step === 'review') return `Review ${typeof c.review === 'number' ? c.review : ''}${c.of ? ` of ${c.of}` : ''}`.replace(/\s+/g, ' ').trim();
    return { push: 'Pushing', issue: 'Waiting for the issue to close', brief: 'Writing the brief', build: 'Building', fix: 'Fixing', tests: 'Running the changed tests', landing: 'Landing' }[c.step] || `Step: ${c.step}`;
  }
  // A session's action as the stream gives it (lib/session.sh: "Bash: i=0; while …", "Edit: app.js", a Codex review's
  // "command: npm test", an OpenCode "bash: …", or a word, "writing", "thinking") in words: the tool's kind of work,
  // never the command or path itself (that is on tap). A tool called with nothing named ("Bash") is said the same way;
  // another tool by its name; a word, as it is.
  const ACTIONS = [[/^(bash|command)$/i, 'running a command'], [/^(read|grep|glob|ls|list)$/i, 'reading the code'],
    [/^(edit|multiedit|write|notebookedit|patch)$/i, 'changing the code'], [/^(webfetch|websearch)$/i, 'looking something up'],
    [/^(task|agent)$/i, 'handing part of the work to a helper']];
  function actionSaid(a) {
    const tool = /^([A-Za-z_]+)(:|$)/.exec(a), m = tool && ACTIONS.find(([re]) => re.test(tool[1]));
    if (m) return m[1];
    return tool && tool[2] === ':' ? `using ${tool[1]}` : a;
  }
  // The seconds since a running step's last output, counting each second: "6 s since its last output".
  const quietText = (iso, ctx) => `${ctx.took(Math.max(0, Math.floor((Date.now() - Date.parse(iso)) / 1000)))} since its last output`;
  function quiet(iso, ctx) {
    const el = ctx.h('time', 'live-quiet');
    if (Number.isNaN(Date.parse(iso))) { el.textContent = 'last output time not read'; return el; }
    el.dateTime = iso; el.dataset.outputAt = iso;
    el.textContent = quietText(iso, ctx);
    return el;
  }
  // When the card was picked up, and its overall time from then to now (the earlier cards' seconds added: its tooltip
  // then says so, and "Show the time of every step" shows those earlier attempts).
  function times(c, ctx) {
    const h = ctx.h, box = h('span', 'card-times');
    const start = c.start || c.pickedAt;
    if (!start) return box;
    box.append(h('span', null, `started ${ctx.when(start)}`), h('span', null, ' · '));
    let all = null;
    if (num(c.totalSec)) all = h('span', null, `${ctx.dur(c.totalSec)} overall`);
    else if (c.pickedAt) all = ctx.since(c.pickedAt, ' overall', num(c.priorSec) ? c.priorSec : 0);
    else box.append(h('span', null, 'overall time not read'));
    if (all) box.append(ctx.earlierTip(all, c.earlier));
    return box;
  }
  // The pieces of a line in order, each [kind, value, make]: a piece whose kind and value are the ones shown stays that
  // node (its value is never compared as a node), and only a changed piece is drawn again (all of them when again). A
  // kept piece is never moved, so a focused link keeps its focus.
  function pieces(box, list, again) {
    const old = new Map(Array.from(box.children, (n) => [n.kind, n]));
    const nodes = list.map(([kind, value, make]) => {
      const key = JSON.stringify(value === undefined ? null : value), n = old.get(kind);
      if (n && n.key === key && !again) return n;
      const m = make(); m.kind = kind; m.key = key;
      if (n) n.replaceWith(m);
      return m;
    });
    // The pieces that left go first, so a kept piece is already in its place.
    Array.from(box.children).forEach((n) => { if (!nodes.includes(n)) n.remove(); });
    nodes.forEach((n, i) => { if (box.children[i] !== n) box.insertBefore(n, box.children[i] || null); });
  }

  // A card's buttons under its step track (docs/board.md, Tabs and panels: Card buttons), each sent on a second press (ctx.twice) through
  // POST /control with the card id alone (actions.json). Each is drawn only for a command the engine names in the
  // snapshot's acts, from that command's own check (actsnap(), lib/snapshot.sh), so no button is offered that its
  // command refuses: Skip tests, land (skip-tests <card> land) for land, Skip tests, fix (skip-tests <card> fix) for
  // fix, and Stop, keep work (shut <card>) and Start over (shut <card>, then retry --fresh) for shut.
  // The host's answer shows under them; a refused press gives the buttons back.
  const ACTS = {
    land: [['skip-tests-land', 'Skip tests, land', 'final', 'Click again: stop the tests of this card and land it']],
    fix: [['skip-tests-fix', 'Skip tests, fix', 'spend', 'Click again: stop the tests of this card and fix what failed']],
    shut: [['stop-card', 'Stop, keep work', 'final', 'Click again: stop this card and keep its work'],
      ['start-over', 'Start over', 'final', 'Click again: stop this card, drop its work and build it again']],
  };
  function cardActs(box, c, ctx, acts) {
    const h = ctx.h, note = h('p', 'answer-note'), buttons = [];
    note.setAttribute('aria-live', 'polite');
    const all = acts.flatMap((a) => ACTS[a]);
    const busy = (on) => buttons.forEach((b) => { b.disabled = on; });
    for (const [action, label, tier, again] of all) {
      const b = h('button', 'btn', label);
      b.type = 'button';
      b.dataset.act = action;
      ctx.twice(b, tier, again, () => {
        busy(true);
        note.textContent = 'Sending…';
        window.DASH_APP.controlSaid(ctx, { action, args: [c.card], repo: c.repo }).then((r) => {
          if (!r.ok) busy(false);
          // The host's reply can name a command in backticks: drawn as a code span (ctx.text.fill), with no links.
          note.replaceChildren();
          ctx.text.fill(note, r.ok ? r.said : `Not done: ${r.said}`, null, new Set(), 'answer');
        });
      });
      buttons.push(b);
    }
    box.hidden = all.length === 0;
    box.replaceChildren(...buttons, note);
  }

  // Every recorded step and its time, on demand: its steps and earlier attempts are drawn only while it is open
  // (ctx.trackDetail); closed, it is its summary alone (ctx.trackShell), holding what was drawn when it was last open
  // (held), so it opens again with the same output boxes, earlier attempts and set-up open. It stays open or closed
  // through a redraw, and the keyboard's place in it stays where it was. The focus is put back without scrolling: a
  // focus that scrolls its element into view moved the page and the panel under the reader at each redraw. was: the
  // "Show the time of every step" of the row's earlier card id, for a row that has none yet.
  function every(li, c, ctx, was) {
    const more = li.querySelector(':scope > .more'), cur = more.firstChild || was;
    // The places the keyboard can be: a fold, a step's bar, a lint command's name (its tip is open on the new name only if it was open).
    const keys = 'summary, .tl-item, .lint-cmd-word';
    const at = more.firstChild ? Array.from(more.firstChild.querySelectorAll(keys)).indexOf(li.ownerDocument.activeElement) : -1;
    const keep = ctx.focusKeeper();
    const t = c.track && typeof c.track === 'object' ? c.track : null;
    const drawn = cur && cur.querySelector(':scope > ol.timeline') ? cur : (cur && cur.held) || null;
    let det;
    if (cur && cur.open) { det = ctx.trackDetail(t, c.card, drawn || cur, c.earlier, ctx.text.repoOf(c), c.repo, undefined, c.testSkip); det.open = true; }
    else { det = ctx.trackShell(t, c.card, c.earlier); det.held = drawn; }
    more.replaceChildren(det);
    const back = at >= 0 ? det.querySelectorAll(keys)[at] : null;
    if (back && back.classList.contains('lint-cmd-word')) keep(back);
    else if (back) back.focus({ preventScroll: true });
  }

  window.DASH_APP.panel({
    id: 'belt',
    title: 'On the belt',
    size: 'wide',
    tab: 'overview',
    order: 4,
    projects: true,  // filtered to one project, cap is that project's own (the part's byRepo)
    rows: 5,  // a card is four lines: five of them fill the panel's default length
    // Its help lines (app.js, panel()): the steps, the count and the judge, each under the part it explains.
    help: [['.panel-head', 'afterend', 'Each card goes through Build, Review, Test, Land and Push. A project with Run the Test step Off has no Test. ▶ marks the step in work.'],
      ['.panel-head', 'afterend', 'The count is cards building, of the Cards at once limit in Rules. Fix N is fix round N.'],
      ['.judged', 'afterend', 'The judge decides which review findings the builder must fix.']],
    // Every card on the belt counts against the cap, in any step and waiting or not, but one that lands (offCap)
    // or has landed and waits for its push or for its issue to close, as the Cards building tile of the head counts them
    // (head.js). While a project's snapshot is behind its card records, the count is the loop's own now (the part's building, from
    // loop.json: dashboard.sh), not the cards it shows.
    count: (d) => {
      const all = d.cards.filter((c) => !c.landed && !c.offCap).length;
      const n = num(d.building) ? d.building : all;
      return typeof d.cap === 'number' ? `${n} of ${d.cap}` : n;
    },
    // A belt shown from a snapshot behind the card records is never "empty": cards may have begun since.
    isEmpty: (d) => d.cards.length === 0 && !(Array.isArray(d.behind) && d.behind.length),
    empty(el, ctx) { el.append(ctx.state('empty', 'The belt is empty', 'Conveyor builds no card now.')); },
    error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read the belt', message)); },
    // Each second, whether or not a new snapshot came: the time since a running step's last output counts on, and
    // the step in progress beats now and then (a short motion replayed by the clock, none under reduced motion).
    tick(el, ctx) {
      el.querySelectorAll('time[data-output-at]').forEach((n) => {
        const text = quietText(n.dataset.outputAt, ctx);
        if (n.textContent !== text) n.textContent = text;
      });
      // A step in progress grows on its card's timeline, its time counting on; nothing else on the page moves. A
      // closed timeline is not retimed.
      el.querySelectorAll('.track-detail[open]').forEach((det) => { if (det.retime) det.retime(); });
      if (!ctx.motion()) return;
      const t = Date.now();
      if (t - (el.beatAt || 0) < BEAT_MS) return;
      el.beatAt = t;
      // The beats restart with no forced layout (no read of offsetWidth): the class goes off from all now and comes
      // back on in a later frame. The frame's own style step must see the class off first, and frame callbacks run
      // before that step, so the class comes back in the frame after the next one.
      const chips = Array.from(el.querySelectorAll('.step6[data-state="now"] .step-chip, .tl-item[data-state="now"] .tl-bar'));
      if (!chips.length) return;
      chips.forEach((c) => c.classList.remove('beat'));
      const on = () => chips.forEach((c) => c.classList.add('beat'));
      if (typeof window.requestAnimationFrame !== 'function') { on(); return; }
      window.requestAnimationFrame(() => window.requestAnimationFrame(on));
    },
    render(el, d, ctx) {
      const h = ctx.h;
      // After the count, the follow-up cards on the belt (followup: with or without a GitHub issue), each once, but one
      // that landed and waits for its push or for its issue to close, as the count leaves it out: "2 follow-ups". None
      // with none.
      const fu = new Set(d.cards.filter((c) => c && c.followup === true && !c.landed).map((c) => `${c.repo}:${c.card}`)).size;
      ctx.headActs(...(fu ? [ctx.chip(`${fu} ${fu === 1 ? 'follow-up' : 'follow-ups'}`, 'info')] : []));
      if (!el.firstChild) el.append(h('ul', 'rows belt'));
      // A panel drawn whole (ctx.whole: a new time format, project or model name) keeps no row as it was.
      const again = ctx.whole;
      ctx.list(el.firstChild, d.cards, (c) => `${c.repo}:${c.card}`, () => {
        const li = h('li', 'row belt-card'), more = h('div', 'more');
        li.append(h('div', 'row-main'), h('p', 'row-meta'), h('ol', 'track6'), h('div', 'answer card-acts'), h('p', 'track-now'), h('ul', 'reviews'), more);
        // "Show the time of every step" draws its steps when it opens, and drops them when it closes. toggle does not bubble: it is
        // caught on its way down, and only for "Show the time of every step" itself, never a fold inside it.
        more.addEventListener('toggle', (e) => {
          const det = e.target;
          if (det.parentNode === more && det.open !== Boolean(det.querySelector(':scope > ol.timeline')) && li.card) every(li, li.card, ctx, null);
        }, true);
        return li;
      }, (li, c) => {
        // A card whose part is as it was keeps its row as it is: one card's new figures redraw only that card.
        const json = JSON.stringify(c);
        if (li.json === json && !again) return;
        li.json = json;
        li.card = c;
        const [head, meta, track, acts, now, reviews, more] = li.children;
        // Each part of the row is drawn again only when what it shows changed (its key, kept on the node).
        const redo = (node, key) => { const k = JSON.stringify(key); if (node.key === k && !again) return false; node.key = k; return true; };
        const what = doing(c, ctx);
        // Each piece of the head is drawn again only when what it shows changed (pieces): a new step redraws its pill,
        // never the issue link that may hold the focus. The title is the same node from one refresh to the next, its
        // text set in place only when the title changed (title.said), as a finding's title is drawn as its parts after
        // (textParts), so its text is not the title's.
        const said = c.title || 'untitled', heads = [['link', [c.issue, c.name, c.part, c.url], () => ctx.issueLink(c)], ['title', null, () => h('span', 'title')]];
        if (typeof c.parent === 'number' && c.parent > 0) heads.push(['parent', c.parent, () => h('span', 'parent', `↳ #${c.parent}`)]);
        // The lane it started on ("Card 3", its picked line's), in its kind's colour (app.css .lk-*), the kind named
        // on hover and to a screen reader: never the colour alone.
        if (Number.isInteger(c.lane) && c.lane >= 1) {
          const k = Object.prototype.hasOwnProperty.call(LANE_KINDS, c.cardKind) ? c.cardKind : 'issue';
          heads.push(['lane', [c.lane, k], () => {
            const lc = ctx.chip(`Card ${c.lane}`, 'quiet');
            lc.classList.add('lane-chip', `lk-${k}`); lc.title = LANE_KINDS[k]; lc.setAttribute('aria-label', `Card ${c.lane}: ${LANE_KINDS[k]}`);
            return lc;
          }]);
        }
        heads.push(['times', [c.start, c.pickedAt, c.totalSec, c.priorSec, c.earlier], () => times(c, ctx)]);
        heads.push(['pill', [what, Boolean(c.track && c.track.reason)], () => {
          const [step, why] = [].concat(what), pill = ctx.chip(step, c.track && c.track.reason ? 'bad' : 'info');
          if (why) ctx.tip(pill, why);
          return pill;
        }]);
        pieces(head, heads, again);
        const title = head.children[1];
        if (title.said !== said) { title.said = said; title.textContent = said; }
        // The dollars and the tokens (the builder's and the reviewer's together) are the finished steps and the running one so far; before
        // any token is read there is no figure, and when the running session's route reports no usage until it ends (atEnd), it says so.
        const tok = c.tokens && num(c.tokens.claude) && num(c.tokens.codex) ? c.tokens.claude + c.tokens.codex : null;
        // One unwrapped piece of the meta row, dollars and tokens together a held width (app.css, .live-cost): it counts on as refreshes come.
        // A proof run that waits for a test slot (its live action, testrun.sh) runs no tests yet.
        const slotWait = c.step === 'proof' && c.live && typeof c.live.action === 'string' && c.live.action.startsWith('waiting for a test slot');
        // The effort the step runs at beside its model, as the seat lines name it (board.js seatText()); none known, the model alone.
        // A card the snapshot reader added from the card records (fromRecords: in no full build yet) has no model or
        // cost yet: the next snapshot gives them.
        // A card whose last test line was skipped (testSkipped: the rule Skip the Test step, or Test step at Off with 1
        // card, teststep=solo, with the card alone on the belt) ran no test: it waits to land, in Test or Landing. A Test step in work (now: a
        // run after that skip, as when main moved and the rule changed) runs its tests, and says so.
        const t = c.track && typeof c.track === 'object' ? c.track : null;
        const testNow = !!(t && Array.isArray(t.steps) && t.steps[3] && t.steps[3].state === 'now');
        const skipped = c.testSkipped === true && !testNow;
        const model = c.fromRecords === true ? 'new card: details come with the next snapshot' : (c.model ?`${ctx.modelName(c.model)}${typeof c.effort === 'string' && c.effort ? ` at ${c.effort}` : ''}` : '') || (slotWait ? 'waiting for a test slot' : skipped && (c.step === 'tests' || c.step === 'landing') ? 'waiting to land' : c.step === 'tests' || c.step === 'proof' ? 'running tests' : 'no AI model in this step');
        if (redo(meta, [c.repo, model])) meta.replaceChildren(ctx.tag(c.repo), h('span', null, model), h('span', 'live-cost'));
        // The cost is the same node from one change to the next: the dollars are drawn again only when they changed (so
        // they count on from the figure shown), the tokens' text is set in place.
        const cost = meta.lastChild;
        if (redo(cost, [c.card, c.reading, c.atEnd, c.usd, c.estimate === true])) {
          if (c.reading) cost.replaceChildren(ctx.number(`usd:${c.card}`, c.usd, (v) => ctx.money(v, c.estimate === true)), h('span'));
          else cost.replaceChildren(c.atEnd === true ? 'cost shown when the step ends' : 'no reading yet');
        }
        if (c.reading) {
          const text = tok !== null ? ` · ${count(tok)} tokens so far` : typeof c.usd === 'number' ? ' so far' : '';
          if (cost.lastChild.textContent !== text) cost.lastChild.textContent = text;
        }
        // Its Test step that ran no test stays drawn, skipped as the track gives it, with the rule Skip the Test step on too.
        track.hidden = !ctx.track(track, t, skipped ? false : c.testSkip);
        // The card's buttons under its track (cardActs), drawn again only when which of them apply changed, so a button
        // armed by its first press stays armed through a refresh of the card's figures.
        // Only the commands this Board knows, each once (Object.hasOwn: not a name such as toString).
        const can = Array.isArray(c.acts) ? [...new Set(c.acts)].filter((a) => typeof a === 'string' && Object.hasOwn(ACTS, a)) : [];
        if (redo(acts, [c.repo, c.card, ...can])) cardActs(acts, c, ctx, can);
        // The step in progress, measured: how long it has run, how far a running test run has got (its tests, else
        // its files: ctx.testProgress), why a push failed.
        // Each piece is its kind, what it shows and how to draw it. A piece whose kind and value are the ones shown stays
        // that node (never compared as a node: an open popover marks its item), so a tapped live action or push error
        // keeps its popover open through a token update.
        const since = (t && t.since) || c.stepAt;
        const parts = [['since', since, () => ctx.since(since, ' in this step')]];
        const prog = ctx.testProgress(t);
        if (prog) parts.push(['prog', prog, () => h('span', 'test-progress', prog)]);
        // The line is one line high (app.css, .track-now): a text cut to fit there carries its full text as its title,
        // and a tap opens it (a phone shows no title).
        const full = (cls, text) => ctx.tip(h('span', cls, text), text);
        if (t && t.reason) parts.push(['failed', t.reason, () => full('failed', `Push failed: ${t.reason}`)]);
        // The running step's live fields, streamed as the session or review prints them: what it does now,
        // its model replies (turns; none for a test run, which runs no model), and how long since its last output.
        const live = c.live && typeof c.live === 'object' ? c.live : null;
        // What it does now, in words ("now: running a command"); the command or file itself on hover and tap. A button,
        // so the keyboard reaches it: Enter opens the same words a tap does.
        const actionEl = (a) => { const b = h('button', 'live-action', `now: ${actionSaid(a)}`); b.type = 'button'; return ctx.tip(b, a); };
        if (live && typeof live.action === 'string' && live.action) parts.push(['action', live.action, () => actionEl(live.action)]);
        if (live && c.step !== 'tests' && num(live.turns) && live.turns > 0) parts.push(['turns', live.turns, () => h('span', null, `${live.turns} model ${live.turns === 1 ? 'reply' : 'replies'}`)]);
        if (live && typeof live.lastOutputAt === 'string') parts.push(['quiet', live.lastOutputAt, () => quiet(live.lastOutputAt, ctx)]);
        pieces(now, parts, again);
        // One line a finished review: its round, its verdict, its findings by level (the verdict alone when none were counted).
        // Each line is kept by its review (ctx.list): a review that comes adds its line, and the earlier lines stay.
        const done = (Array.isArray(c.reviews) ? c.reviews : []).map((r, i) => ({ r, key: `${i}:${JSON.stringify(r)}` }));
        reviews.hidden = done.length === 0;
        if (again) reviews.replaceChildren();
        // Each line is a fold that opens to the review's findings (parts/belt-reviews.js); a kept one learns the card's
        // count of reviews, so an open one reads again once a new review came.
        ctx.list(reviews, done, (x) => x.key, ({ r }) => {
          const row = h('li', 'review'), f = ctx.findings(r), line = [ctx.reviewChip(r)];
          if (f) line.push(h('span', null, f));
          // The findings that came back after their fix rounds (ctx.survived).
          const s = ctx.survived(r);
          if (s) line.push(h('span', 'survived', s));
          // Why the fix loop ended on this review (ctx.loopEnd).
          const e = ctx.loopEnd(r);
          if (e) line.push(h('span', 'loop-end', e));
          // What the judge made of it (ctx.judged).
          const j = ctx.judged(r, c.card);
          if (j) line.push(j);
          row.append(REVIEWS.fold(ctx, c, r, done.length, !c.landed, line));
          return row;
        }, (row) => REVIEWS.sync(row.firstChild, done.length, !c.landed, c));
        // A retried card has a new card id, so its row is new: until it has drawn once, what was open is taken from
        // the row of its latest earlier card id still shown ("Show the time of every step" and its earlier attempts stay open).
        let was = null;
        if (!more.firstChild && Array.isArray(c.earlier)) {
          const rows = Array.from(el.firstChild.children);
          const prev = c.earlier.slice().reverse().map((e) => e && rows.find((r) => r !== li && r.dataset.key === `${c.repo}:${e.card}`)).find(Boolean);
          was = prev ? prev.querySelector(':scope > .more > details.track-detail') : null;
        }
        // A drawn "Show the time of every step" stays the node it is: closed, it is its summary alone, so only whether it
        // shows changes; open, it is drawn again only when the card's steps changed (every keeps what was open in it).
        const steps = redo(more, [t, c.card, c.earlier, c.repo]), cur = more.firstChild;
        if (!cur) every(li, c, ctx, was);
        else if (cur.open) { if (steps) every(li, c, ctx, null); }
        else { const shown = !ctx.trackShell(t, c.card, c.earlier).hidden; if (cur.hidden === shown) cur.hidden = !shown; }
        // The card's own lines from the Board: its Done-when check, stalls, split and seats, "Waiting behind #N" and the
        // slot beyond the cap (panels/board.js, cardFoot), these two drawn from the row (c: gaveWay, gaveWayFixing,
        // beyond) with this panel's ctx while the Board holds no project (every project shown).
        window.DASH_APP.cardFoot?.(li, 'belt', c, ctx.redraw, true, ctx);
      });
      // Under the cards, each project whose snapshot is behind its card records (ctx.behind).
      ctx.behind(el, d.behind);
    },
  });
}());
