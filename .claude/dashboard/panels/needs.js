// SPDX-License-Identifier: Apache-2.0
// Needs you: what waits on the owner, and the one place it is answered (the Overview's On the belt and Held and queued issues link here).
// Blocked cards with the reason, visible changes waiting for their yes, the cards whose build asks a decision, with a button an option (parts/needs-ask.js), and the open decisions, each with its project
// (repo) and answered here (POST answer, to the page's own host). A blocked card leads with why it failed, in one plain
// sentence and its first finding or failing test (ctx.failureShort), then its next step and its buttons; the rest of
// it is in one <details> under them (blockedRow). It has Retry and Close, each sent as POST /control retry or close on
// a second click (Retry costs a new build; Close cannot be undone, and says so), and Hold (POST /control unblock: one
// click with Undo, a release); a split part also Retry fresh and Change Done-when (blockedActions). A card whose reason has a fix Conveyor runs itself (FIXES) also has Fix, which says
// what it does. The line above its buttons names the step its kind of block takes (STEPS). One its host already gave back by a retry (retried, not held) shows "Retried, waiting for its
// turn", with no buttons. A blocked card the Foreman has (its note, foreman/note.sh) leaves the Needs you count and shows in its own "Foreman has it" group at the end, with the note and its age, "Why it blocked" folded, and its actions without Recommended; one that waits for the owner's answer stays under Blocked cards and counts. Its part:
// {cards: {waiting, blocked, asks} | null, cardsError, decisions | null, decisionsError, retrying, retried, kinds, entries,
// behind ([{repo, at}]: a project whose snapshot is behind its card records, whose waiting and blocked cards are then
// the ones its records hold blocked now: dashboard.sh; a card only the records hold has fromRecords true, and no track or
// reviews, and its row shows them in place once a snapshot gives the whole card)}. A group that was not read says so; it is never "nothing". A card
// comes with its reviews and its track, as `conveyor.sh snapshot` gives them: a blocked card is off the
// belt, so the step it failed at, with the seconds that step ran, is shown here on its steps (no Test with testSkip true, but a Test step that failed or is in work; a change of the rule shows in the kept row). There is no main
// session any more: an answer that is recorded is done, and nothing is listed as unsent. It stays on
// Overview whatever its cause. A card waiting for the owner's yes is answered here too: the reviewer's sentence,
// the files it changed, the project's own screenshots of that change when it kept some (parts/needs-shots.js), and Approve,
// Approve with a condition and Decline, each confirmed by a second click and sent
// as POST /control approve or decline, with the card's repository (the host acts on that record's issue). A
// follow-up that goes beyond its parent's yes says what goes beyond it. An issue whose section "What customers
// or staff will see" names a change waits here before it is built (cards.before: null when it was not read):
// the section's text and the same three actions; approved, it is picked in its turn; declined, it is held.
// A follow-up whose finding names a pipeline file (how cards are built, reviewed, fixed, tested, landed or pushed) is
// filed held and listed here (cards.pipeline). The owner can release, hold or close it. Older snapshots without
// triage keep Queue with Undo and the two-click Close.
// An issue whose Depends on: line names another repository's issue (owner/repo#N) that GitHub would not give (no
// access, not found) waits as if it were open, and is listed here (cards.farDeps) with the line and what gh said.
// An action the host took greys its entry in place, its buttons gone, saying what it waits for ("Retried, waiting for
// the loop"), until the entry leaves the panel in about a minute; a refusal puts the buttons back with the host's answer.
// A project whose whole test fails on main (tests: Conveyor runs it there after landings, not in each card) is
// listed with the issue filed for it, the failing cases and the commits it failed between, until a run of it succeeds.
// A project that follows the plugin's main and did not take its newest commit (engines: it failed its check, or lacks
// a hook the project runs) is listed with that commit and why, until a later commit is taken.
// A project whose test rules matched more test files in one run than one day's cap (testRules: the burst guard) filed
// none of them: one line says how many and the cap, until a later run of the rules files or stops below it.
// A project whose loop runs or offers models with no price (prices) has one line that counts them and links to the
// list of them in the Rules tab's Model prices, where adding each price clears it. Each kind of queued card no lane takes (unserved) has one line, its count and a link to Lanes.
// A landed card whose push fails and is tried again by the loop (retrying: each with the fix card building for it, if
// any) needs nothing of the owner: with nothing else here, the line under the tick says so, so a red "Failing" in
// Health is never beside a bare "Nothing needs you".
const beforeOf = (d) => (d.cards && Array.isArray(d.cards.before) ? d.cards.before : []);
const pipelineOf = (d) => (d.cards && Array.isArray(d.cards.pipeline) ? d.cards.pipeline : []);
const farDepsOf = (d) => (d.cards && Array.isArray(d.cards.farDeps) ? d.cards.farDeps : []);
// A reply of POST /control or /answer, read as {ok, status, said, taken}: said is the host's answer, trimmed; a reply whose body cannot be read is
// still its answer (its status says what happened). taken: the host did the action or recorded the answer, a 2xx, or a 5xx that
// ends "ruling NOT logged" (dashboard_server_handler.py: done, then its ruling log write failed). Any other 5xx may have done nothing.
const saidOf = (r) => r.text().then((t) => String(t).trim(), () => '').then((t) => ({ ok: r.ok, status: r.status, at: window.DASH_APP.answeredAt(r), said: t || `the build machine answered ${r.status}`,
  taken: r.ok || (r.status >= 500 && /ruling NOT logged$/.test(t)) }));
// POST /control <body>, read by saidOf.
const controlSaid = (ctx, body) => ctx.post('control', body).then(saidOf,
  (e) => ({ ok: false, taken: false, localError: e?.localError, said: e?.localError || window.DASH_APP.NO_ANSWER }));
window.DASH_APP.controlSaid = controlSaid;  // a card's buttons on the belt send through it too (panels/belt.js cardActs)
// The step a blocked card's next-step line names, by its kind of block (docs/board.md, Needs you), read from the first line
// of its reason: the rest of it is a review finding or test output, which can hold any words. A review, test or
// no-result block is fixed by Retry itself, as its new session gets the open finding or the failing tests; so is a
// landing conflict if a review remains. A block that needs the owner first says what to do, then
// Retry. Any other names its reason and what Retry does, and never asks the owner to wait for anything first.
const RETRY_FIXES = 'Retry: a new session gets the open finding (or the failing tests) and starts from the kept work.';
const STEPS = [
  [/^(the fix for |review \d+ ended without one clear verdict|the review ended without one clear verdict|review: .*NO-GO)/, RETRY_FIXES],
  [/^(tests: )?(the changed tests (failed again|gave no result)|the project's checks failed again|the Done-when check failed again)/, RETRY_FIXES],
  [/^its process ended without a result/, RETRY_FIXES],
  // A review that says main does not do what the issue asks, where the session said ALREADY-DONE: a review block too,
  // but that session made no change, so there is no kept work to start from. After the card's one rebuild the reason
  // names that second session (nochange(), lib/followups.sh).
  [/^the (session|second session, told the reviewer's findings,) made no change and said that main already fixes the issue\. The reviewer says/,"Retry: a new session gets the reviewer's finding and builds the issue."],
  // Retry does not wait for the conflict to clear: its new session brings the kept patch onto main as it is, unless the
  // issue's visible section changed since the review and the patch still does not apply (card.sh resumeplan(): then
  // the card is built from nothing; a patch that applies again is built on, then reviewed).
  [/^rebase onto main conflicts/, "Retry: a new session brings the kept change onto main as it is now. If the issue's section of what customers or staff will see changed since the review, and the kept change no longer applies to main, the new card builds the issue from nothing."],
  [/sign-in/i, 'Sign in again on the build machine, as the reason says. Then press Retry.'],
  [/\bis not installed\b|\bnot on PATH\b/, 'Install what the reason names on the build machine. Then press Retry.'],
  [/\bcannot run the model\b/, 'Set a model the account can run, on the Rules tab. Then press Retry.'],
  [/^worktree: the engine could not link the dependencies|\bmissing in the card's worktree\b/, "Make the project's dependencies reach the card's worktree, as the reason says. Then press Retry."],
  [/\bdepends on\b|\bdependency\b/i, 'Land, release or close the issue it depends on. Then press Retry.'],
  [/\b(decision|approval)\b/i, 'Answer the decision or approval that the reason names. Then press Retry.'],
  [/\bprice\b/i, "Add the model's price to the prices of the project pack. Then press Retry."],
];
const stepOf = (c, said) => {
  const head = typeof c.reason === 'string' ? c.reason.trim().split('\n')[0] : '';
  const kind = STEPS.find(([re]) => re.test(head));
  return kind ? kind[1] : `Blocked because: ${String(said).replace(/[.…]+$/, '')}. Retry starts a new card, from the kept work if there is any.`;
};
const { fixOf, target, isPart, hasFresh, foremanOf, foremanHas, retriedOf, givenOf, isGiven: cardGiven, foremanOwned, pushOwner } = window.DASH_APP.needActions;
const testsOf = (d) => (Array.isArray(d.tests) ? d.tests : []);
const enginesOf = (d) => (Array.isArray(d.engines) ? d.engines : []);
const testRulesOf = (d) => (Array.isArray(d.testRules) ? d.testRules : []);
const pricesOf = (d) => (Array.isArray(d.prices) ? d.prices.filter((x) => x && Array.isArray(x.models) && x.models.length) : []);
const unservedOf = (d) => (Array.isArray(d.unserved) ? d.unserved.filter((x) => x && typeof x.kind === 'string' && Number.isInteger(x.count) && x.count > 0) : []);
// The kinds of Needs you, in order (kinds: .claude/scripts/dashboard_needs.json, the list the Foreman watcher reads too), each
// a group here. A kind with a row of its own below reads its own part; any other (one added to the list later) shows
// its entries (entries[kind]), so no kind is on the list and missing here.
// The Foreman's note and retried helpers live in parts/needs-actions.js so head.js shares them.
const kindsOf = (d) => (Array.isArray(d.kinds) ? d.kinds.filter((k) => k && typeof k.kind === 'string' && typeof k.title === 'string') : []);
const OWN = { tests: testsOf, engines: enginesOf, testRules: testRulesOf, prices: pricesOf, unserved: unservedOf, before: beforeOf, pipeline: pipelineOf, farDeps: farDepsOf,
  heldCards: (d) => window.DASH_APP.heldCardsOf(d),
  waiting: (d) => (d.cards ? d.cards.waiting : []),
  blocked: (d) => { const g = givenOf(d); return (d.cards?.blocked || []).filter((x) => !x.push && !foremanOwned(x, g)); },
  foremanHas: (d) => { const g = givenOf(d); return (d.cards?.blocked || []).filter((x) => foremanOwned(x, g)); },
  pushes: (d) => { const g = givenOf(d); return (d.cards?.blocked || []).filter((x) => x.push && !foremanOwned(x, g)); },
  asks: (d) => window.DASH_APP.asksOf(d) };
// The held issues a collaborator or someone outside the project opened (cards.opened, dashboard_panels.sh): one item a project, "N issues from collaborators
// wait for your yes", with Read them and Later (the item leaves the panel until the issues waiting change; the top band still counts it). Read them walks
// through them one issue at a time, each with Queue #N (POST /control release of that one issue), Next and Stop. An address with walk
// opens it on one group: the address's walk (collaborator or outside), read once. An issue a label also holds (holds) stays out of the queue after its
// release, and the note says so. A walk-through is of the project Show showed when it began: a change of Show ends it, so it never releases one out of view.
const openedOf = (d) => (d.cards && Array.isArray(d.cards.opened) ? d.cards.opened.filter((x) => x && Number.isInteger(x.issue) && x.issue > 0 && typeof x.repo === 'string') : []);
const openedRepos = (d) => Array.from(new Set(openedOf(d).map((x) => x.repo))), shownNow = (ctx) => ctx.param('project') || '';
const laterKey = (d, r) => `${r}:${openedOf(d).filter((x) => x.repo === r).map((x) => x.issue).sort((a, b) => a - b).join(',')}`;
// The walk-through ({id: new for each, so a new one is drawn anew; items, i, note; show: the project Show showed}), the last part drawn, the items put off (laterKey).
let needsWalk = null, needsSeen = null, needsLater = new Set(), walkIds = 0; const newWalk = (ctx, items) => ({ id: ++walkIds, items, i: 0, note: '', show: shownNow(ctx) });
const openedShown = (d) => (needsWalk ? 1 : openedRepos(d).filter((r) => !needsLater.has(laterKey(d, r))).length);
// A change of Show on any tab (setProject, parts/app-tabs.js) or by Back and Forward (app.js's popstate) ends a walk-through of another project: a tab that does
// not draw Needs you would miss it, and the walk would come back once Show named its project again.
window.DASH_APP.showChanged = (repo) => { if (needsWalk && needsWalk.show !== (repo || '')) needsWalk = null; };
function needsOpened(el, d, ctx) {
  const h = ctx.h, all = openedOf(d), asked = ctx.param('walk'), xs = all.filter((x) => x.by && x.by.role === asked);
  needsSeen = d;
  if (asked === 'collaborator' || asked === 'outside') { ctx.params({ walk: null }); if (xs.length) needsWalk = newWalk(ctx, xs); }
  if (needsWalk && needsWalk.show !== shownNow(ctx)) needsWalk = null;
  let g = el.querySelector(':scope > [data-group="opened"]');
  if (!g) { g = h('section', 'group'); g.dataset.group = 'opened'; el.prepend(g); }
  const repos = openedRepos(d).filter((r) => !needsLater.has(laterKey(d, r)));
  const key = JSON.stringify([all, needsWalk && [needsWalk.id, needsWalk.i, needsWalk.note], repos]);
  if (g.dataset.key === key) return;
  g.dataset.key = key;
  g.hidden = !needsWalk && !repos.length;
  // A step of the walk-through draws this group alone: a page that counts the groups (index.html's dock) counts them again.
  const again = () => { needsOpened(el, needsSeen, ctx); window.DASH_APP.needsDrawn?.(); };
  const btn = (text, act, fn) => { const b = h('button', 'btn', text); b.type = 'button'; b.dataset.act = act; b.addEventListener('click', fn); return b; };
  const ul = h('ul', 'rows');
  g.replaceChildren(h('h3', 'group-title', 'Issues from others'), ul);
  if (needsWalk) { ul.append(needsWalkRow(ctx, btn, again, g)); return; }
  repos.forEach((r) => {
    const xs = all.filter((x) => x.repo === r), roles = new Set(xs.map((x) => x.by.role));
    const from = roles.size > 1 ? 'collaborators and outside' : roles.has('outside') ? 'outside' : 'collaborators';
    const li = h('li', 'row'), meta = h('p', 'row-meta'), acts = h('div', 'answer');
    meta.append(ctx.tag(r));
    acts.append(btn('Read them', 'walk-read', () => { needsWalk = newWalk(ctx, xs); again(); }),
      btn('Later', 'walk-later', () => { needsLater.add(laterKey(d, r)); again(); }));
    li.append(h('div', 'row-main', `${xs.length === 1 ? '1 issue' : `${xs.length} issues`} from ${from} ${xs.length === 1 ? 'waits' : 'wait'} for your yes`), meta, acts);
    ul.append(li);
  });
}
// The walk-through's one issue (needsWalk.i of its items), or its end, as one row.
function needsWalkRow(ctx, btn, again, g) {
  const h = ctx.h, w = needsWalk, x = w.items[w.i], li = h('li', 'row'), acts = h('div', 'answer'), note = h('p', 'answer-note', w.note);
  note.setAttribute('aria-live', 'polite'); const stop = btn(x ? 'Stop' : 'Done', 'walk-stop', () => { needsWalk = null; again(); });
  if (!x) { li.append(h('p', 'hint', `That was the last of the ${w.items.length === 1 ? 'issue' : `${w.items.length} issues`}.`), note, acts); acts.append(stop); return li; }
  const head = h('div', 'row-main'), meta = h('p', 'row-meta');
  head.append(ctx.issueLink(x), h('span', 'title', x.title || 'untitled'));
  meta.append(ctx.tag(x.repo), ctx.chip(/^P[0-3]$/.test(x.priority) ? x.priority : 'P3', 'quiet'), ...[ctx.submitter(x.by)].filter(Boolean),
    ...(typeof x.from === 'string' && x.from ? [ctx.chip(`from @${x.from}`, 'info')] : []));
  // The reply moves the walk on only while it still shows the issue it released (at): Next may have moved it already.
  // The labels that hold the issue are read at the reply, from the newest snapshot (needsSeen): one put on during the
  // walk-through is named too. Of an issue that snapshot no longer lists, the Board cannot tell its labels now, and says so.
  const at = w.i, done = () => {
    const now = openedOf(needsSeen).find((o) => o.repo === x.repo && o.issue === x.issue);
    if (!now) return `Released #${x.issue} from your hold. Needs you no longer lists it, so the Board cannot tell if a label keeps it out of the queue.`;
    const holds = Array.isArray(now.holds) ? now.holds.filter((l) => typeof l === 'string' && l) : [];
    return holds.length ? `Released #${x.issue} from your hold. ${holds.length === 1 ? `The label ${holds[0]} still keeps` : `The labels ${holds.join(', ')} still keep`} it out of the queue.` : `Queued #${x.issue}.`;
  };
  const queue = btn(`Queue #${x.issue}`, 'walk-queue', () => {
    queue.disabled = true;
    controlSaid(ctx, { action: 'release', args: [String(x.issue)], repo: x.repo })
      .then((r) => { if (needsWalk !== w) return; if (r.ok) { if (w.i === at) w.i += 1; w.note = done(); } else w.note = r.localError || `Not queued: ${r.said}`; g.dataset.key = ''; again(); });
  });
  acts.append(queue, btn('Next', 'walk-next', () => { w.i += 1; w.note = ''; again(); }), stop);
  li.append(h('p', 'hint', `Issue ${w.i + 1} of ${w.items.length}. Read it, then queue it or go to the next one.`), head, meta, acts, note);
  return li;
}
// Keep successful controls out of the next batch while the snapshot still lists their cards.
function drawBatch(el, ctx, controls) {
  let bar = el.querySelector('.batch-bar');
  if (!bar) {
    bar = ctx.h('div', 'batch-bar');
    bar.sent = new Set();
    // Reserve the recommendation before either the row or the batch can send it twice.
    bar.send = async (key, body) => {
      bar.sent.add(key);
      drawBatch(el, ctx, bar.controls);
      const result = await controlSaid(ctx, body);
      if (!result.taken) bar.sent.delete(key);
      if (bar.isConnected) drawBatch(el, ctx, bar.controls);
      return result;
    };
    const run = ctx.h('button', 'btn btn-sm');
    run.type = 'button';
    run.id = 'btn-run-safe';
    const note = ctx.h('span', 'hint');
    note.setAttribute('role', 'status');
    bar.append(run, note);
    el.prepend(bar);
    run.addEventListener('click', async () => {
      run.disabled = true;
      note.replaceChildren();
      for (const [key, body] of bar.controls) {
        if (!bar.isConnected) break;
        if (bar.sent.has(key) || !bar.controls.has(key)) continue;
        const result = await bar.send(key, body);
        if (!result.ok) ctx.text.fill(note, result.said);
      }
      run.disabled = false;
    });
  }
  bar.controls = controls;
  for (const key of bar.sent) if (!controls.has(key)) bar.sent.delete(key);
  bar.firstElementChild.textContent = `Run ${controls.size - bar.sent.size} Safe Recommended`;
  bar.hidden = controls.size === bar.sent.size;
  return bar;
}
const deckKinds = (d) => [...kindsOf(d), { kind: 'pushes', title: 'Push failures' }, { kind: 'foremanHas', title: 'Foreman has it' }];
const itemsOf = (d) => Object.fromEntries([...deckKinds(d).map(({ kind }) => [kind, Object.hasOwn(OWN, kind) ? OWN[kind](d)
  : (Array.isArray(d.entries?.[kind]) ? d.entries[kind].filter((x) => x && typeof x === 'object') : [])]), ['decisions', d.decisions || []]]);
const needsPanel = {
  id: 'needs',
  title: 'Needs you',
  size: 'wide', help: [['.behind', 'afterend', 'This list can be older than the belt. The Health panel shows the age of the data.']],  // app.js, panel(): under ctx.behind's lines
  tab: 'overview', order: 2,
  projects: true,
  // What stops the loop for the owner is never hidden: a browser that hid it would miss every block.
  alwaysShown: true,
  rows: 5, // the step of its blocked list (ctx.more)
  // The Overview tab counts stopped cards and one item per project with issues from others.
  attention: (d) => {
    const stopped = window.DASH_APP.stoppedOf(d);
    return stopped ? stopped.length + openedRepos(d).length : 0;
  },
  count(d) {
    return Object.values(this.counts(d)).reduce((n, size) => n + size, 0);
  },
  // Each group's count as count() sums them ({kind: n, decisions, opened}): index.html's Action Dock counts its filters
  // from them (parts/ct-shell-rules.js dockCounts).
  counts(d) {
    const g = givenOf(d);
    return { ...Object.fromEntries(Object.entries(itemsOf(d)).filter(([k]) => k !== 'foremanHas').map(([k, xs]) => [k, Array.isArray(xs) ? xs.filter((x) => !x.push || !pushOwner(x, g)).length : 0])), opened: openedShown(d) };
  },
  foremanCount(d) {
    return itemsOf(d).foremanHas.length;
  },
  // The same part drawn again: the walk-through still reads the address (its walk).
  same(el, d, ctx) { needsOpened(el, d, ctx); window.DASH_APP.needsDrawn?.(); if (window.CT_SHELL) window.DASH_APP.use('needs-autopilot', { ctx }); },
  // A list that was not read (cards.before null) is never "nothing".
  isEmpty(d) { return Boolean(d.cards && d.decisions && !d.decisionsError && d.cards.before !== null) && !itemsOf(d).pushes.length && !itemsOf(d).foremanHas.length && this.count(d) === 0; },
  // Drawn again while empty, in place (parts/app-feed.js drawBody): the fix cards opened with "N more" keep the focus.
  emptyInPlace: true,
  empty(el, ctx, d) {
    el.append(ctx.state('empty', 'Nothing needs you', 'Nothing blocks a card, and no test fails on main. No project refused a Conveyor update, and no visible change waits for your yes. No pipeline change waits for you, and no decision is open.'));
    // Each project whose snapshot is behind its card records (ctx.behind): its cards here are the records' own.
    ctx.behind(el, d && d.behind);
    // A push failing while the loop tries it again needs nothing of the owner, but is said under the tick: the one calm chip, the pushes as a count tile,
    // and each fix card's issue once a project (the first 3 and "N more", names()), a link when the failing push's issue gives its repository.
    const r = d && Array.isArray(d.retrying) ? d.retrying.filter((x) => x && typeof x === 'object') : [];
    if (r.length) {
      const seen = new Set(), fixes = r.filter((x) => Number.isInteger(x.fix) && x.fix > 0 && !seen.has(`${x.repo}#${x.fix}`) && seen.add(`${x.repo}#${x.fix}`));
      const fixItem = (x) => ({ issue: x.fix, ...(typeof x.fixKey === 'string' && x.fixKey ? { issueKey: x.fixKey } : {}), ...(Object.prototype.hasOwnProperty.call(x, 'fixUrl') ? { issueUrl: x.fixUrl } : {}) });
      const line = ctx.h('p', 'hint needs-retrying fact-row'), href = (i) => ctx.text.issueHref(fixItem(fixes[i]), ctx.text.repoOf(fixes[i])) || '';
      line.append(ctx.chip('Nothing needs you', 'ok'), ctx.text.count(r.length, `${r.length === 1 ? 'push fails' : 'pushes fail'}, tried again`, 'warn'), ...(fixes.length
        ? [ctx.h('span', 'fact-label', fixes.length === 1 ? 'Fix card' : 'Fix cards'), ctx.text.names('issue', fixes.map((x) => ctx.text.issueLabel(fixItem(x))), href), ctx.chip('on the belt', 'info')] : []));
      line.setAttribute('role', 'status');
      el.append(line);
    }
    window.DASH_APP.needsDrawn?.();
    if (window.CT_SHELL) window.DASH_APP.use('needs-autopilot', { ctx });
  },
  error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read Needs you', message)); },
  render(el, d, ctx) {
    const h = ctx.h;
    const groupOf = (key) => Array.from(el.children).find((g) => g.dataset.group === key);
    for (const { kind: key, title } of [...deckKinds(d), { kind: 'decisions', title: 'Open decisions' }]) {
      if (groupOf(key)) continue;
      const group = h('section', 'group'), decisions = groupOf('decisions'); group.dataset.group = key;
      group.append(h('h3', 'group-title', title), h('p', 'warn-note'), h('ul', 'rows'));
      const before = key === 'foremanHas' ? null : key === 'pushes' ? groupOf('shutDeps') || decisions : decisions;
      el.insertBefore(group, before || null);
    }
    // A blocked card its host already gave back (retried: the record's retried lines, read at once, before the
    // snapshot that drops the card) waits for its new card: it is drawn anew, with no buttons, until that snapshot.
    // One a Hold gave back (held: its issue held) waits for its release, not its turn, and is not shown as retried.
    const back = retriedOf(d);
    const retried = new Set(back.filter((x) => x.held !== true).map((x) => `${x.repo}\n${x.card}`));
    const given = givenOf(d);
    const isRetried = (c) => retried.has(`${c.repo}\n${c.card}`);
    // The retry and the Hold end the Foreman's note on the card (conveyor.sh foreman note), so a card given back shows
    // none, and is not grouped by the note, before the snapshot that drops it comes.
    const isGiven = (c) => cardGiven(given, c);
    const noteOf = (c) => (isGiven(c) ? null : foremanOf(c));
    const hasNote = (c) => !isGiven(c) && (foremanHas(c) || !!pushOwner(c));
    // A row held, or whose note changes, keeps its node, with the Undo of the Hold (a row drawn anew loses it): its note
    // and its chip are set in place (show).
    const foremanChip = () => ctx.chip('Foreman has it', 'info');
    // The blocked cards whose <details> (.block-more) the owner left open: a row whose key changes (its card retried)
    // is drawn anew, and opens it again (blockedRow). stepsOpen: the cards whose "Show the time of every step" the owner left open.
    // Read once per panel draw before the groups run, and again when Show more redraws the blocked list, so a fold
    // opened or closed since the draw stays as the owner left it.
    const openNow = () => [new Set(Array.from(el.querySelectorAll('li[data-card]'), (li) => (li.querySelector(':scope > details.block-more[open]') ? li.dataset.card : null)).filter(Boolean)),
      new Set(Array.from(el.querySelectorAll('details.track-detail[open]:not(.tl-earlier)[data-card]'), (x) => x.dataset.card))];
    let opened = new Set(), stepsOpen = new Set();
    const onMain = (c) => c.onMain === true && !isGiven(c);
    const keyOf = { tests:(x) => `tests:${x.repo}`, engines: (x) => `engine:${x.repo}@${x.commit}`, testRules: (x) => `testrules:${x.repo}@${x.time}`, prices: (x) => `prices:${x.repo}:${x.models.join(',')}`, unserved: (x) => `unserved:${x.repo}:${x.kind}`, before: (x) => `before:${x.repo}#${x.issue}`, pipeline: (x) => `pipeline:${x.repo}#${x.issue}`, farDeps: (x) => `fardep:${x.repo}#${x.issue}:${x.ref}`, waiting: (c) => `waiting:${c.card}`, blocked: (c) => onMain(c) ? `onMain:${c.repo}:${c.card}` : `blocked:${c.card}${isRetried(c) ? ':retried' : ''}`, decisions: (x) => `decision:${x.repo}:${x.id}@${x.askedAt}` };
    keyOf.pushes = (x) => `push:${x.repo}:${x.card}:${x.since}`;
    keyOf.foremanHas = (c) => (c.push ? keyOf.pushes(c) : `blocked:${c.card}`);
    keyOf.whole = (x) => `whole:${x.repo}#${x.issue}:${x.since}`;
    const items = itemsOf(d);
    const onlyForeman = Boolean(d.cards && d.decisions && !d.decisionsError && d.cards.before !== null)
      && this.count(d) === 0 && !items.pushes.length && !items.blocked.length && items.foremanHas.length > 0;
    let calm = el.querySelector(':scope > .foreman-only-empty');
    if (onlyForeman) {
      if (!calm) { calm = ctx.state('empty', 'Nothing needs you', 'The Foreman has the blocked cards below.'); calm.classList.add('foreman-only-empty'); el.prepend(calm); }
    } else if (calm) calm.remove();
    const bar = drawBatch(el, ctx, window.CT_SHELL.safeControls({ ...items, foremanHas: [] }, isGiven));
    const sendChoice = (ctx, body, row) => {
      if (!row) return controlSaid(ctx, body);
      const [key] = window.CT_SHELL.safeControls({ rows: [row] }, isGiven).keys();
      if (!bar.controls.has(key)) return controlSaid(ctx, body);
      if (bar.sent.has(key)) return { ok: false, taken: false, said: 'Already sent' };
      return bar.send(key, body);
    };
    // An entry of a kind with no row of its own (entryRow) keeps its row while its key stays; its new title and reason show in it (show).
    for (const key of Object.keys(items)) if (!Object.hasOwn(keyOf, key)) keyOf[key] = (x) => `${key}:${x.repo}#${x.issue}:${x.card}:${x.since}`;
    const isNew = new Set(ctx.fresh(Object.keys(items).flatMap((k) => items[k].map(keyOf[k]))));
    const errors = {
      before: d.cards && d.cards.before === null ? 'The Board could not read the issues that wait for your yes before their build: GitHub did not list the open issues.' : null,
      waiting: d.cards ? null : `The Board could not read the cards, so it shows none. ${ctx.retry}`,
      // What cannot be seen, and that it is read again (the decisions are read on this machine).
      decisions: d.decisions ? (d.decisionsError ? 'The Board could not read some open decisions, so this list can miss some. It reads them again in about a minute.' : null)
        : 'The Board could not read the open decisions, so it shows none. It reads them again in about a minute.',
    };
    // The reader's own reason (it names files and internal parts) on tap only.
    const why = { waiting: d.cards ? '' : d.cardsError, decisions: d.decisionsError };

    // A card with no issue and no name from the snapshot (a Tests page card, a land-branch card) is named by its card
    // id, as its actions name it; issueLink() alone would show "branch".
    const cardLink = (c) => {
      const unnamed = !(c.issue > 0) && !(typeof c.name === 'string' && c.name) && typeof c.card === 'string' && c.card;
      return ctx.issueLink(unnamed ? { ...c, name: `card ${c.card}` } : c);
    };
    const askPart = window.DASH_APP.use('needs-ask', {});
    const cardRow = (kind) => (c) => {
      if (kind === 'blocked' && onMain(c)) return opsCard(c, 'onMain');
      const li = h('li', 'row'), head = h('div', 'row-main');
      const again = kind === 'blocked' && !c.push && isRetried(c);
      head.append(cardLink(c), h('span', 'title', c.title || 'untitled'), kind === 'waiting' ? ctx.chip('Waiting for your yes', 'warn')
        : again ? ctx.chip('Retried, waiting for its turn', 'quiet') : kind === 'blocked' && hasNote(c) ? foremanChip() : ctx.chip('Blocked', 'bad'));
      const meta = h('p', 'row-meta');
      meta.append(ctx.tag(c.repo), ctx.since(c.since, ' ago'));
      // The card's issue as each hint names it: a new named() link a call (a node shows in one place only), "its issue" with none.
      const n = () => (c.issue > 0 ? ctx.text.named('issue', `#${c.issue}`, c.url || '') : 'its issue');
      if (kind === 'blocked') return blockedRow(c, li, head, meta, n, again);
      li.append(head, h('p', 'reason', `What customers or staff will see: ${c.sentence || 'the reviewer gave no sentence'}`));
      // A follow-up whose change goes beyond the yes of an issue above it says what goes beyond it, as its reviewer said.
      const b = kind === 'waiting' && c.beyond && typeof c.beyond === 'object' ? c.beyond : null;
      if (b && typeof b.what === 'string' && b.what.trim()) {
        const of = Number.isInteger(b.from) && b.from > 0 ? `the yes of #${b.from}` : "its parent's yes";
        li.append(h('p', 'reason beyond', `Goes beyond ${of}: ${b.what.trim()}`));
      }
      li.append(meta, ...history(c), yesActions(c));
      return li;
    };
    // A card's track and reviews: the step it stopped in (counted among the steps drawn) and how long it ran, its steps as ctx.track draws them (no
    // Test with testSkip, but a Test step that failed or is in work), every recorded step on demand (drawn on its first open, ctx.trackShell, from the kept row's card of the last draw, li.card; and again, open, while the owner has it open: a row drawn anew for its card keeps it open), and one line a finished review.
    const history = (c) => {
      const out = [], track = h('ol', 'track6');
      const steps = ctx.track(track, c.track, c.testSkip), at = steps ? steps.map((s) => s.state).lastIndexOf('failed') : -1;
      if (steps) {
        const sec = at >= 0 && typeof steps[at].sec === 'number' && Number.isFinite(steps[at].sec) ? ctx.took(steps[at].sec) : '';
        // Where it stopped: the failed step as a chip, then which step of how many and how long it ran as measures.
        if (at >= 0) { const p = h('p', 'stopped fact-row'); p.append(ctx.chip(`Failed at ${steps[at].name}`, 'bad'), ctx.text.measure('Step', at + 1, steps.length), ...(sec ? [ctx.text.measure('Ran for', sec)] : [])); out.push(p); }
        out.push(track, stepsOpen.has(c.card) ? Object.assign(ctx.trackDetail(c.track, c.card, null, c.earlier, ctx.text.repoOf(c), c.repo, undefined, c.testSkip), { open: true }) : ctx.trackShell(c.track, c.card, c.earlier, (det) => (det.closest('li') || {}).card || c));
      }
      const done = Array.isArray(c.reviews) ? c.reviews : [];
      if (done.length) {
        const reviews = h('ul', 'reviews');
        reviews.append(...done.map((r) => {
          const row = h('li', 'review'), f = ctx.findings(r);
          row.append(h('span', 'issue', `R${r.round}`), ctx.chip(r.verdict || 'no verdict', r.verdict === 'GO' ? 'ok' : 'warn'));
          if (f) row.append(h('span', null, f));
          return row;
        }));
        out.push(reviews);
      }
      return out;
    };
    // A blocked card is off the belt. Its row is what to act on, near enough to act without a scroll: why it failed in
    // one sentence, its first finding or first failing test (ctx.failureShort), the step its kind of block takes, what
    // Fix does when it has one, then its buttons. The rest is one click below, in one <details> (.block-more): the
    // whole explanation, what Retry does, its output (outputOf, drawn at each refresh), where it stopped, its track,
    // every step and its reviews. The row is kept through a redraw (ctx.list), so that <details> stays as the owner
    // left it; a row drawn anew for the same card (retried) opens it when the old one was open (opened). A push that keeps failing is not a card to retry (its card has landed): the loop pushes again by itself;
    // one that failed its check waits for main to move and, for a batch, for the matching holds to clear. The loop pushes only
    // while Push on landing is on (owed(), conveyor/lib/push.sh): the hint says both, as the row does not read the rule. Once its
    // fix card landed (c.fix.state; listed then only while the rule is off or no loop runs), it says Push now.
    const fixedFacts = (c) => {
      const facts = h('span', 'fact-row');
      facts.append(h('span', 'fact-label', 'The fix for'), ctx.text.named('test', String(c.check)), ctx.chip('on main', 'ok'));
      return facts;
    };
    const retryHint = (c, n, again) => {
      const landed = c.push && c.check && c.fix && typeof c.fix === 'object' && c.fix.state === 'landed';
      const does = h('p', 'hint retry-does');
      const batch = 'A batch waits for each fix card to close or land. A blocked card releases its hold if a later landing changes a failed test file or a file linked to it.';
      does.append(...(landed ? [fixedFacts(c), ` ${batch} Conveyor does not push it by itself while Auto-push landed cards is off or Conveyor is stopped. Use Push now.`]
        : [c.push && c.check ? ['Fix ', ctx.text.named('test', String(c.check)), ` on main. ${batch} Main must also move before Conveyor tries again. Conveyor retries automatically if Auto-push landed cards is on. If it is off, use Push now.`]
        : c.push ? 'Conveyor pushes again by itself when the cause has a fix. You do not need to retry.'
          : again ? [n(), ' is back in the queue. A new card builds it in its turn.'] : ['Retry puts ', n(), ' back in the queue, and a new card builds it in its turn.']].flat()));
      return does;
    };
    const blockedRow = (c, li, head, meta, n, again) => {
      const { lead, rest } = ctx.failureShort(c), acts = !c.push && !again && !isGiven(c);
      const does = retryHint(c, n, again);
      // The Foreman's note and its age, above why the card failed: "Foreman: <note>", or "Waits for your answer: <note>".
      const f = noteOf(c);
      li.classList.toggle('is-foreman', hasNote(c));
      li.append(head);
      if (f) {
        const p = h('p', `reason foreman-note${f.ask === true ? ' is-ask' : ''}`, f.ask === true ? `Waits for your answer: ${f.note}` : `Foreman: ${f.note}`);
        p.append(' · ', ctx.since(f.since, ' ago'));
        li.append(p);
      }
      li.append(lead);
      const triage = !again && !isGiven(c) && askPart.triageRow(c, 'blocked', ctx, sendChoice);
      if (triage) li.append(triage);
      const more = triage ? triage.querySelector('.block-more') : h('details', 'block-more');
      if (!triage) more.append(h('summary', null, 'The full reason and every step'));
      if (rest) more.append(rest);
      if (acts && (!triage || c.triage.recommended.action === 'review')) {
        const fix = fixOf(c);
        li.append(h('p', 'hint block-step', stepOf(c, ctx.failure(c).said)));
        if (fix) { const p = h('p', 'hint fix-does'); p.append(...fix[2](n)); li.append(p); }
        li.append(...blockedActs(c, fix));
        more.append(does);
      } else if (!triage) li.append(does);
      more.append(...history(c));
      more.hidden = more.children.length < 2;
      li.dataset.card = `${c.repo}\n${c.card}`;
      more.open = opened.has(li.dataset.card);
      li.append(more, meta);
      return li;
    };
    // A blocked card is retried (conveyor.sh retry: it costs a new build) or its issue closed (for good), here, through
    // POST /control with the card's repository, each on a second click. A main-red fix card has no issue (issue 0): it
    // is retried and shut by its card id, and named as the snapshot names it, "Main is red (<commit>)"; a split part as
    // its row names it, with its place (issueLabel: "Split part of #<n> (2 of 3)").
    const named = (c) => (c.issue === 0 ? (typeof c.name === 'string' && c.name ? ctx.text.issueLabel(c) : target(c)) : `#${c.issue}`);
    // A blocked card of an issue also has Fix, when its reason has one (fixOf: retry with the fix's arguments, on a
    // second click, as it costs a build), and Hold (unblock: its issue held, its card off the belt and its kept work
    // kept), one click with Undo (control release). A main-red fix card has no issue to hold. A split part (its name the
    // engine's label "Split part of #<n>") also has Retry fresh (retry <card id> --fresh: its kept work dropped) and Change Done-when (parts/needs-amend.js),
    // when the snapshot gave its place and it was not cut from a grown change, which the engine cannot amend (amendable()).
    // A part blocked on a sibling shut without landing (waitsOn) has no Retry fresh: `retry` of it retries the sibling,
    // so --fresh would drop the sibling's kept work, not the part's (lib/issues.sh retry(), partsib()). Only a row that
    // says it waits on none (waitsOn null) has it: a row with no waitsOn at all cannot tell, so it has no Retry fresh.
    const blockedActs = (c, fix, fresh = hasFresh(c)) => { const a = isPart(c) ? window.DASH_APP.use('needs-amend', {}) : null; return [blockedActions(c, fix, fresh), ...(a && a.amendable(c) ? [a.amendBox(c, named(c), ctx, hasFresh(c))] : [])]; };
    const blockedActions = (c, fix, fresh = hasFresh(c)) => issueActions(c, [['retry', 'Retry', 'spend', `Click again to retry ${named(c)}`, 'Retried'],
      ...(c.canLand === true ? [['land', 'Land it', 'spend', `Click again to land ${named(c)}. Open findings become released follow-ups.`, 'Queued to land', ['retry', '--land']]] : []),
      ...(fresh ? [['fresh', 'Retry fresh', 'spend', `Click again to retry ${named(c)} without its kept work`, 'Retried', ['retry', '--fresh']]] : []),
      ...(fix ? [['fix', 'Fix', 'spend', `Click again to fix ${named(c)}`, 'Fixed', ['retry', ...fix[1]]]] : []),
      ...(c.issue > 0 ? [['unblock', 'Hold', null, null, 'Held']] : [])]);
    // A pipeline change held for the owner is queued (control release), one click with Undo (control hold), or its
    // issue closed in the same way. It has no card, so the host's close shuts none.
    const pipelineActions = (x) => issueActions(x, [['release', 'Queue', null, null, 'Queued']]);
    // The first buttons (action, label, guard tier or null for one click, its second-click words, the word said once the
    // host took it, and the action and the arguments after the issue it posts, when not the action alone), then Close.
    // Once the host takes one, the entry is greyed in place and its buttons go, until it leaves the panel; a refusal
    // puts them back with the host's answer.
    function issueActions(c, acts) {
      const box = h('div', 'answer'), note = h('p', 'answer-note');
      note.setAttribute('aria-live', 'polite');
      const t = named(c), buttons = [];
      const all = [...acts, ['close', 'Close', 'final', `Click again: close ${t} for good. Conveyor never builds it`, 'Closed']];
      const row = () => box.closest('li');
      const busy = (on) => { buttons.forEach((b) => { b.disabled = on; b.hidden = on && row() && row().classList.contains('is-pending'); }); row()?.querySelectorAll(':scope > .triage').forEach((el) => el.querySelectorAll(askPart.actionControls).forEach((x) => { x.disabled = on; })); };
      const ask = (action, more = []) => {
        if (typeof c.repo !== 'string' || !c.repo) { note.textContent = `Not sent: the Board does not know which repository ${t} is in.`; return null; }
        if (row()) row().classList.add('is-sending');
        busy(true);
        note.textContent = 'Sending…';
        return controlSaid(ctx, { action, args: [target(c), ...more], repo: c.repo });
      };
      const refused = (r) => { if (row()) row().classList.remove('is-pending', 'is-sending'); busy(false); note.textContent = r.localError || `Not done: ${r.said}`; };
      const send = (post, word) => {
        const [action, ...more] = post, sent = ask(action, more);
        if (sent) sent.then((r) => {
          if (!r.ok) { refused(r); return; }
          if (row()) { row().classList.add('is-pending'); row().classList.remove('is-sending'); }
          busy(true);
          // The build machine's reply is shown only when the action failed. A queued one can be held again. A held
          // blocked card is released again: its card is off the belt, so it stays greyed, and its issue is built in
          // its turn from its kept work.
          const said = `${word}: ${t} leaves Needs you in about a minute.`;
          note.replaceChildren(action === 'release' ? ctx.undoLine(said, () => {
            const back = ask('hold');
            if (back) back.then((u) => { if (row()) row().classList.remove('is-sending'); if (!u.ok) { note.textContent = u.localError || `Not undone: ${u.said}`; return; } if (row()) row().classList.remove('is-pending'); busy(false); note.textContent = `Undone: the hold on ${t} is back.`; });
          }) : action === 'unblock' ? ctx.undoLine(said, () => {
            const back = ask('release');
            if (back) back.then((u) => { if (row()) row().classList.remove('is-sending'); busy(true); note.textContent = u.ok ? `Undone: ${t} is released. Conveyor builds it in its turn, from its kept work.` : u.localError || `Not undone: ${u.said}`; });
          }) : said);
        }, () => { if (row()) row().classList.remove('is-sending'); });
      };
      for (const [action, label, tier, again, word, post = [action]] of all) {
        const b = h('button', 'btn', label);
        b.type = 'button';
        b.dataset.act = action;
        if (action === 'land') {
          b.setAttribute('aria-keyshortcuts', 'l');
          box.addEventListener('keydown', (e) => {
            if (e.key === 'l' && !e.repeat && !e.ctrlKey && !e.metaKey && !e.altKey) b.click();
          });
        }
        if (tier) ctx.twice(b, tier, again, () => send(post, word));
        else b.addEventListener('click', () => send(post, word));
        buttons.push(b);
      }
      box.append(...buttons, note);
      return box;
    }
    // The owner answers a visible change here, in one click and a confirming one, through POST /control: Approve,
    // Approve with a condition, or Decline with why. The host's answer is shown and the entry greyed in place; a card
    // approved leaves this panel in about a minute, as it goes back to the belt.
    function filesOf(c) {
      const f = c.files && typeof c.files === 'object' ? c.files : {};
      const paths = Array.isArray(f.paths) ? f.paths.filter((p) => typeof p === 'string') : null;
      const count = typeof f.count === 'number' && Number.isFinite(f.count) ? f.count : paths ? paths.length : null;
      const box = h('div', 'yes-files');
      if (count === null) { box.append(h('p', 'row-meta', 'Files changed: not recorded')); return box; }
      const label = `${count} file${count === 1 ? '' : 's'} changed`;
      if (!paths || !paths.length) { box.append(h('p', 'row-meta', label)); return box; }
      const det = h('details', 'yes-paths'), list = h('ul', 'paths');
      det.append(h('summary', null, `${label}: show the list`));
      list.append(...paths.map((p) => h('li', null, p)));
      if (count > paths.length) list.append(h('li', 'row-meta', `and ${count - paths.length} more`));
      det.append(list);
      box.append(det);
      return box;
    }
    // A waiting card's screenshots, Before and After, above its Approve (parts/needs-shots.js).
    const shotsIn = (li, c) => window.DASH_APP.use('needs-shots', {}).shotsIn(li, c, ctx);
    // The whole test of a project, failing on main: the issue filed for it, the cases and the commits it failed between.
    const short = (s) => (typeof s === 'string' && s ? s.slice(0, 12) : null);
    const testsRow = (x) => {
      const li = h('li', 'row'), head = h('div', 'row-main');
      const cases = Array.isArray(x.cases) ? x.cases.filter((c) => typeof c === 'string' && c) : [];
      const filed = typeof x.issue === 'number' && x.issue > 0;
      if (filed) head.append(ctx.issueLink(x));
      head.append(h('span', 'title', 'The whole test fails on main'), ctx.chip('Tests failing', 'bad'));
      const meta = h('p', 'row-meta');
      meta.append(h('span', null, x.repo), ctx.since(x.since, ' ago'));
      const at = short(x.to) || 'a commit not recorded';
      const range = short(x.from) ? `Failed at ${at}. It last passed at ${short(x.from)}.` : `Failed at ${at}. The record shows no run that passed before it.`;
      // The failing cases: their count as a tile, then their names as code (the first 3, and "N more").
      const failing = h('p', `reason${cases.length ? ' fact-row' : ''}`, cases.length ? null : 'The run named no failing case.');
      if (cases.length) failing.append(ctx.text.count(cases.length, cases.length === 1 ? 'failing case' : 'failing cases', 'bad'), ctx.text.names('test', cases, null, `${x.repo} fails on main`));
      li.append(head, failing, h('p', 'reason', range));
      if (!filed) li.append(h('p', 'hint', 'Conveyor could not file an issue for it.'));
      li.append(meta, ctx.copyActs([x.repo, range, ...cases].join('\n'), 'Copy test failure'));
      return li;
    };
    // A commit of the plugin's main a following project did not take: the commit and why; the project stays on its engine.
    const engineRow = (x) => {
      const li = h('li', 'row'), head = h('div', 'row-main'), meta = h('p', 'row-meta');
      if (x.packNotice) {
        li.append(h('span', 'title', x.repo), ctx.text.fill(h('p', 'reason'), x.reason));
        return li;
      }
      head.append(h('span', 'title', `The project did not take Conveyor commit ${short(x.commit) || 'not recorded'}`), ctx.chip('Engine update refused', 'bad'));
      meta.append(h('span', null, x.repo), ctx.since(x.since, ' ago'));
      li.append(head, h('p', 'reason', typeof x.reason === 'string' && x.reason ? x.reason : 'Conveyor recorded no reason'),
        h('p', 'hint', 'The project stays on the Conveyor it has. It takes a later commit of the plugin’s main by itself when the check of that commit succeeds.'), meta);
      li.append(ctx.copyActs([x.repo, x.commit, x.reason].join('\n'), 'Copy update failure'));
      return li;
    };
    // A run of the test rules that matched more files than one day's cap: it filed none. One line, the counts.
    const testRuleRow = (x) => {
      const li = h('li', 'row'), head = h('div', 'row-main'), meta = h('p', 'row-meta');
      head.append(h('span', 'title', `The test rules matched ${x.matched} test files in one run, more than the ${x.cap} a day. Conveyor filed none of them.`), ctx.chip('Nothing filed', 'warn'));
      meta.append(h('span', null, x.repo), ctx.since(x.time, ' ago'));
      li.append(head, h('p', 'hint', 'See them with conveyor.sh testrules preview. Then change the rules, or raise perDay with conveyor.sh testrules guard perDay.'), meta);
      li.append(ctx.copyActs('conveyor.sh testrules preview', 'Copy preview command'));
      return li;
    };
    // A link to the Rules tab's panel id for the row's project. The Rules tab shows one project (?project= and ?repo=): the
    // link names this row's, and the click picks it in the head's picker (ctx.pickRepo, as Projects' "open its Board" does),
    // which draws every panel again, so the Rules tab drawn before for another project shows this one's. rule: the rule whose
    // group the Rules panel opens (?rule=, read once there: rules-rows.js), put in the address the jump opens.
    const rulesLink = (x, id, act, text, rule) => {
      // The Rules tab's view that shows the panel (?view=, parts/rules-studio.js): the Lanes row's planner shows only in Lanes.
      const view = id === 'rules-prices' ? 'prices' : rule === 'lanes' ? 'lanes' : 'rules';
      const a = h('a', 'needs-rules-link', text), set = { project: x.repo, repo: x.repo, view, ...(rule ? { rule } : {}) };
      a.href = ctx.panelHref(id, set); a.dataset.act = act;
      // The view and the rule go in the jump's new address alone (goTo's set): put in the address left, they named
      // Live Floor's Lanes view on Board v2, and its jump then landed on the first view of the panel, Rules. The project
      // goes there too: picked before the jump, it went in the address left, so Back kept it. pickRepo() after the jump
      // then reads the project's parts and says which project shows.
      a.addEventListener('click', (e) => {
        if (e.button || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return;
        e.preventDefault();
        ctx.goTo(id, set);
        ctx.pickRepo(x.repo);
      });
      return a;
    };
    // The models a project runs or offers with no price: one line, the count, and a link to the list in Model prices.
    const pricesRow = (x) => {
      const li = h('li', 'row'), head = h('div', 'row-main'), n = x.models.length;
      head.append(h('span', 'title', `${n} ${n === 1 ? 'model has' : 'models have'} no price, so the Board cannot show what ${n === 1 ? 'it costs' : 'they cost'}.`));
      const a = rulesLink(x, 'rules-prices', 'prices-see', 'View in Model prices'), meta = h('p', 'row-meta');
      a.title = x.models.join(', '); meta.append(ctx.tag(x.repo));
      li.append(head, h('p', 'hint', 'Add each price there.'), a, ctx.copyActs(x.models.join('\n'), 'Copy model names'), meta);
      return li;
    };
    // A kind of queued card that no lane takes while lanes do not lend themselves (queue.unserved of the snapshot): one
    // line a kind, with its count, and a link to Lanes on the Rules tab, where a lane can be given that kind.
    const unservedRow = (x) => {
      const li = h('li', 'row'), head = h('div', 'row-main'), meta = h('p', 'row-meta');
      head.append(h('span', 'title', `No lane takes ${x.kind} cards: ${x.count} queued.`), ctx.chip('No lane', 'warn'));
      meta.append(ctx.tag(x.repo));
      li.append(head, h('p', 'hint', 'Give a lane this kind, or let lanes lend themselves to any card.'), rulesLink(x, 'rules', 'lanes-see', 'View in Lanes', 'lanes'), ctx.copyActs(x.kind, 'Copy card kind'), meta);
      return li;
    };
    // An issue whose section names a change, waiting for the yes before it is built: the section as written.
    const beforeRow = (x) => {
      const li = h('li', 'row'), head = h('div', 'row-main'), meta = h('p', 'row-meta');
      head.append(ctx.issueLink(x), h('span', 'title', x.title || 'untitled'), ctx.chip('Approve before build', 'warn'));
      meta.append(ctx.tag(x.repo), ctx.since(x.since, ' ago'));
      const text = typeof x.section === 'string' && x.section.trim() ? x.section : 'the Board could not read the section';
      li.append(head, h('p', 'reason', 'What customers or staff will see, as the issue says:'), ctx.textRows(text, 'seen', 'Copy the section'), meta, yesActions(x, true));
      return li;
    };
    // A follow-up that changes a pipeline file, held until the owner releases it: what its fix costs every card.
    const pipelineRow = (x) => {
      if (x.triage && Number.isSafeInteger(x.issue) && x.issue > 0) return askPart.opsRow(x, ctx, sendChoice, 'pipeline');
      const li = h('li', 'row'), head = h('div', 'row-main');
      head.append(ctx.issueLink(x), h('span', 'title', x.title || 'untitled'), ctx.chip('Pipeline change: held', 'warn'));
      const meta = h('p', 'row-meta');
      meta.append(ctx.tag(x.repo), ctx.since(x.since, ' ago'));
      li.append(head, h('p', 'reason', `Cost to every card: ${x.cost || 'not assessed'}`),
        h('p', 'hint', `A follow-up${x.parent ? ` of #${x.parent}` : ''} that changes how Conveyor builds, reviews, fixes, tests, lands or pushes cards. Conveyor does not build it until you choose Queue.`), meta, pipelineActions(x));
      return li;
    };
    // An issue that depends on another repository's issue GitHub would not give: it waits, as if that one were open.
    const farDepRow = (x) => {
      const li = h('li', 'row'), head = h('div', 'row-main');
      head.append(ctx.issueLink(x), h('span', 'title', x.title || 'untitled'), ctx.chip(`Waits on ${x.ref || 'another repository'}`, 'warn'));
      const meta = h('p', 'row-meta');
      meta.append(ctx.tag(x.repo));
      li.append(head, ctx.textRows(x.line || 'the Depends on: line was not read', 'seen', 'Copy the line'), h('p', 'reason', `GitHub did not give its state: ${x.reason || 'no reason given'}`),
        h('p', 'hint', 'Conveyor does not build this issue until that issue can be read and is closed. Give gh access to that repository, or remove it from the line.'), meta);
      return li;
    };
    function yesActions(c, before = false) {
      const box = h('div', 'yes'), note = h('p', 'answer-note');
      note.setAttribute('aria-live', 'polite');
      // A card with no issue (issue 0) is named, and answered, by its card id: its line goes on the card.
      const card = !before && !(c.issue > 0), t = card ? `card ${c.card}` : `#${c.issue}`;
      const condition = h('input', 'field'), why = h('input', 'field');
      condition.type = 'text'; condition.maxLength = 300; condition.placeholder = 'Condition';
      condition.setAttribute('aria-label', `Condition for the yes to ${t}`);
      why.type = 'text'; why.maxLength = 300; why.placeholder = 'Why not';
      why.setAttribute('aria-label', `Why not, for ${t}`);
      // A condition or a reason typed and not yet sent is kept through a reload of the page, by the entry (as keyOf);
      // both are forgotten once the build machine takes an answer for the entry (send).
      const entry = before ? `before:${c.repo}#${c.issue}` : `waiting:${c.card}`;
      [['condition', condition], ['why', why]].forEach(([k, f]) => {
        const was = ctx.kept('draft', `${entry}:${k}`);
        if (typeof was === 'string') f.value = was;
        f.addEventListener('input', () => ctx.keep('draft', `${entry}:${k}`, f.value));
      });
      const acts = {
        approve: { label: 'Approve', ask: `Click again to approve ${t}`, field: null },
        condition: { label: 'Approve with this condition', ask: `Click again to approve ${t} with this condition`, field: condition },
        decline: { label: 'Decline', ask: `Click again to decline ${t}`, field: why },
      };
      let armed = null, busy = false;
      const buttons = {};
      const draw = () => {
        for (const [k, a] of Object.entries(acts)) {
          const b = buttons[k];
          b.textContent = armed === k ? a.ask : a.label;
          b.setAttribute('aria-pressed', String(armed === k));
          b.toggleAttribute('data-armed', armed === k);
          b.disabled = busy;
        }
        condition.disabled = busy; why.disabled = busy;
      };
      const said = (k) => { const f = acts[k].field; return f ? f.value.replace(/\s+/g, ' ').trim() : ''; };
      const send = (k) => {
        const text = said(k);
        const action = k === 'decline' ? 'decline' : 'approve';
        const args = [card ? String(c.card) : String(c.issue)].concat(text ? [text] : []);
        busy = true; armed = null; draw();
        note.textContent = 'Sending…';
        // The card's repository goes with its number: Needs you lists the cards of every record, and the host
        // acts on that record's issue, never main's issue of the same number.
        controlSaid(ctx, { action, args, repo: c.repo })
          .then((r) => {
            const li = box.closest('li');
            // The drafts go once the host did the action, its ruling logged or not (saidOf's taken).
            if (r.taken) { ctx.keep('draft', `${entry}:condition`, ''); ctx.keep('draft', `${entry}:why`, ''); }
            if (!r.ok) { if (li) li.classList.remove('is-pending'); busy = false; draw(); note.textContent = r.taken || r.localError ? r.said : `Not done: ${r.said}`; return; }
            // Taken: the entry is greyed in place and its buttons and fields go, until it leaves the panel.
            if (li) li.classList.add('is-pending');
            box.querySelectorAll('.answer').forEach((a) => { a.hidden = true; });
            // The build machine's reply is shown only when the action failed (above).
            const wait = `${t} leaves Needs you in about a minute`;
            if (before) {
              note.textContent = action === 'approve'
                ? `Approved${text ? ' with the condition' : ''}: ${wait}, and Conveyor builds it in its turn.`
                : `Declined${text ? ': your reason is on the issue' : ''}. ${wait}. It stays held, and Conveyor does not build it. To build it, queue it on the Board.`;
              return;
            }
            note.textContent = action === 'approve'
              ? `Approved${text ? ' with the condition' : ''}: ${wait} and returns to the belt.`
              : card ? `Declined${text ? ': your reason is on the card' : ''}. ${wait}. It is shut, and nothing of it lands.`
                : `Declined${text ? ': your reason is on the issue' : ''}. ${wait}. It stays off the belt, and Conveyor keeps its patch. To build it, queue it on the Board.`;
          });
      };
      const press = (k) => {
        if (busy) return;
        if (typeof c.repo !== 'string' || !c.repo) { note.textContent = `Not sent: the Board does not know which repository ${t} is in.`; return; }
        if (acts[k].field && !said(k)) {
          note.textContent = k === 'decline' ? 'Say why first.' : 'Type the condition first.';
          ctx.focusInto(acts[k].field);
          return;
        }
        if (armed !== k) {
          armed = k; draw();
          const then = before
            ? (k === 'decline' ? 'the reason goes on the issue, and the issue stays held' : 'the approval goes on the issue, and Conveyor builds the issue in its turn')
            : card ? (k === 'decline' ? 'the reason goes on the card and the card is shut' : 'the approval goes on the card and the card resumes from its kept patch')
              : (k === 'decline' ? 'the reason goes on the issue and the card stays held' : 'the approval goes on the issue and the card resumes from its kept patch');
          note.textContent = `${acts[k].ask}: ${then}.`;
          return;
        }
        send(k);
      };
      for (const k of Object.keys(acts)) {
        const b = h('button', k === 'approve' ? 'btn btn-primary' : 'btn');
        b.type = 'button';
        b.dataset.act = k;
        b.addEventListener('click', () => press(k));
        buttons[k] = b;
      }
      condition.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); press('condition'); } });
      why.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); press('decline'); } });
      // A change of the text asks again before it sends.
      condition.addEventListener('input', () => { if (armed === 'condition') { armed = null; draw(); } });
      why.addEventListener('input', () => { if (armed === 'decline') { armed = null; draw(); } });
      draw();
      const one = h('div', 'answer'), two = h('div', 'answer'), three = h('div', 'answer');
      one.append(buttons.approve);
      two.append(condition, buttons.condition);
      three.append(why, buttons.decline);
      if (!before) box.append(filesOf(c));
      box.append(one, two, three, note);
      return box;
    }
    // The name under which an answer typed and not yet sent is kept through a reload: its decision's. send forgets
    // it once the build machine takes the answer, or records it and then fails to log its ruling.
    const draftOf = (x) => `${x.repo}:${x.id}@${x.askedAt}`;
    // While an answer is sent, its options, field and Answer are disabled and Enter does nothing, so a second click
    // cannot send it again; they stay so once it is recorded, and come back, with the typed text, when it is not.
    // controls: the row's option buttons, field and Answer.
    const send = (x, text, note, controls) => {
      if (controls.some((b) => b.disabled)) return;
      if (!text) { note.textContent = 'Type an answer first, or pick one.'; return; }
      const lock = (on) => { controls.forEach((b) => { b.disabled = on; }); };
      lock(true);
      note.textContent = 'Sending…';
      // The record names the ledger the answer goes to: the server finds its path in the host file.
      ctx.post('answer', { id: x.id, answer: text, askedAt: x.askedAt, repo: x.repo })
        .then((r) => saidOf(r).then(({ ok, status, said, taken }) => {
          // A 5xx reply already says what was recorded; it is shown as the host wrote it. The draft goes once the host
          // recorded the answer (taken), with its ruling logged or not: the typed text stays in the field until a reload.
          // A 5xx that may have recorded nothing keeps it. The build machine's reply is shown only when the request
          // failed (non-2xx, including a 5xx whose answer was recorded).
          if (taken) ctx.keep('draft', draftOf(x), '');
          if (ok) return { ok: true, msg: 'Answered: it leaves Needs you in about a minute.' };
          return { ok: false, msg: status >= 500 ? said : `Not recorded: ${said}` };
        }), () => ({ ok: false, msg: `Not recorded: ${window.DASH_APP.NO_ANSWER}.` }))
        .then(({ ok, msg }) => {
          if (!ok) lock(false);
          if (ok && note.closest('.triage')) note.replaceChildren(ctx.chip('Handled', 'ok'));
          else note.textContent = msg;
        });
    };
    const decisionRow = (x) => {
      const li = h('li', 'row'), head = h('div', 'row-main');
      head.append(h('span', 'title', x.question), ctx.chip('Decision', 'info'));
      const meta = h('p', 'row-meta');
      // Each decision names its project: the Board reads the ledger of every record that names one.
      if (x.repo) meta.append(ctx.tag(x.repo));
      meta.append(h('span', null, x.id), ctx.since(x.askedAt, ' ago'));
      li.append(head, meta);
      const draft = draftOf(x), was = ctx.kept('draft', draft);
      const answer = typeof was === 'string' ? was : '';
      const triage = askPart.triageRow(x, 'decisions', ctx, sendChoice, !!answer);
      const form = triage?.querySelector('.answer') || h('div', 'answer');
      const note = triage?.querySelector('.answer-note') || h('p', 'answer-note');
      const field = triage?.querySelector('.field') || h('input', 'field');
      const typed = triage?.querySelector('.btn-primary') || h('button', 'btn btn-primary', 'Answer');
      const controls = triage ? [...triage.querySelectorAll(askPart.actionControls)] : [field, typed];
      if (!triage) {
        note.setAttribute('aria-live', 'polite');
        field.type = 'text'; field.maxLength = 500; field.placeholder = x.proposedDefault || 'Your answer';
      }
      field.setAttribute('aria-label', `Answer to ${x.id}`);
      // The answer typed and not yet sent is kept through a reload of the page, by the decision.
      field.value = answer;
      field.addEventListener('input', () => ctx.keep('draft', draft, field.value));
      let options = Array.isArray(x.options) ? x.options : [];
      if (!options.length && x.proposedDefault) options = [x.proposedDefault];
      if (triage && !['answer', 'review'].includes(x.triage.recommended.action)) options = [];
      // An option's text is one span (its sentences run on and wrap). Two answers that differ only in spaces must look apart: a code span keeps its padding, and a space at an end, which a button does not show, is drawn as ␣.
      const ends = (s) => (s ? [h('span', 'option-space', s.replace(/\s/g, '␣'))] : []), part = (o) => /^(\s*)([\s\S]*?)(\s*)$/.exec(o);
      options.forEach((o, i) => { // The default has a chip: a text mark can be another option's own text.
        const b = h('button', 'btn btn-option'), mine = o === x.proposedDefault, [, lead, mid, tail] = part(o), said = h('span', 'option-said');
        said.append(...ends(lead)); ctx.text.fill(said, mid, null, new Set(), 'why-said', true); said.append(...ends(tail)); b.append(said); b.type = 'button'; b.setAttribute('aria-label', `Option ${i + 1}: ${o}${mine ? ', the proposed default' : ''}`); if (mine) b.append(ctx.chip('Default', 'info'));
        b.addEventListener('click', () => send(x, o, note, controls)); form.append(b); controls.push(b);
      });
      typed.type = 'button';
      typed.addEventListener('click', () => send(x, field.value.trim(), note, controls));
      field.addEventListener('keydown', (e) => { if (e.key === 'Enter') send(x, field.value.trim(), note, controls); });
      if (triage) li.append(triage);
      else {
        form.append(field, typed);
        li.append(form, note);
      }
      return li;
    };
    // A blocked card's output, drawn at each refresh: a longer one replaces it, and "Show output" opened stays open.
    // Its findings' places open the lines its last review kept (the time of that review's record).
    // before: the output the row had before ctx.renew, which draws changed details anew
    // without it (a new Time): its "Show output" opened stays open.
    const outputOf = (li, c, before) => {
      const rv = c.track && Array.isArray(c.track.records) ? c.track.records.filter((s) => s && /^review \d/.test(s.name)).pop() : null;
      const more = li.querySelector(':scope > details.block-more');
      const was = more.querySelector(':scope > details.output') || before || null, out = ctx.output(c.tail, c.card, null, was, ctx.text.repoOf(c), c.repo, rv ? rv.at : null);
      // The same output (out is was) stays where it is: taken out and put back, it lost the focus in it.
      if (was && was !== out) was.remove();
      // After the explanation and what Retry does, before where it stopped.
      if (out && out.parentNode !== more) more.insertBefore(out, more.querySelector(':scope > .stopped, :scope > .track6, :scope > .track-detail, :scope > .reviews'));
      more.hidden = more.children.length < 2;
    };
    // An entry of a kind with no row of its own: its issue, title, reason, project and age, as the snapshot gives them.
    const entryRow = (x) => {
      const li = h('li', 'row'), head = h('div', 'row-main');
      if (Number.isInteger(x.issue) && x.issue > 0) head.append(ctx.issueLink(x));
      head.append(h('span', 'title', typeof x.title === 'string' && x.title ? x.title : 'untitled'));
      const meta = h('p', 'row-meta'); meta.append(ctx.tag(x.repo));
      if (x.since) meta.append(ctx.since(x.since, ' ago'));
      li.append(head);
      if (typeof x.reason === 'string' && x.reason) li.append(ctx.text.fill(h('p', 'reason'), x.reason, null, new Set(), 'why'));
      li.append(meta);
      return li;
    };
    const foremanRow = (c) => {
      const { lead, rest } = ctx.failureShort(c), li = h('li', c.push ? 'row is-foreman ops-item' : 'row is-foreman'), head = h('div', 'row-main'), f = noteOf(c);
      const fill = (el, s) => ctx.text.fill(el, s, ctx.text.repoOf(c), new Set(), 'why-said');
      if (c.push && c.fix?.state === 'blocked') li.tabIndex = 0;
      const wait = c.push ? askPart.pushWaitChip(c, ctx) : null;
      head.append(cardLink(c), fill(h('span', 'title'), c.title || 'untitled'), ...(wait ? [wait] : []), foremanChip());
      li.append(head);
      if (f) { const p = fill(h('p', 'reason foreman-note'), `Foreman: ${f.note}`); p.append(' · ', ctx.since(f.since, ' ago')); li.append(p); }
      const more = h('details', 'block-more'), custom = askPart.customRow(c, ctx, sendChoice), meta = h('p', 'row-meta');
      const actions = c.push || onMain(c) ? [custom] : [...blockedActs(c, fixOf(c), hasFresh(c) || (c.issue > 0 && !!c.triage && askPart.choices(c, 'blocked').some((a) => a.action === 'retry' && String(a.args[0]) === String(c.issue) && a.args.includes('--fresh')))), ...(custom ? [custom] : [])];
      more.append(h('summary', null, 'Why it blocked'), ...(c.push ? askPart.pushFailureRows(c, ctx, fill) : []), lead, ...(rest ? [rest] : []), ...history(c));
      li.dataset.card = `${c.repo}\n${c.card}`; more.open = opened.has(li.dataset.card);
      meta.append(ctx.tag(c.repo), ctx.since(c.since, ' ago'));
      li.append(more, ...actions, meta);
      return li;
    };
    const make = { tests: testsRow, engines: engineRow, testRules: testRuleRow, prices: pricesRow, unserved: unservedRow, before: beforeRow, pipeline: pipelineRow, farDeps: farDepRow, waiting: cardRow('waiting'), blocked: cardRow('blocked'), foremanHas: foremanRow, asks: (x) => askPart.askRow(x, ctx, cardLink(x), sendChoice), decisions: decisionRow };
    const opsCard = (x, kind) => {
      const li = askPart.opsRow(x, { ...ctx, cardLink }, sendChoice, kind);
      if (x.push && x.check && x.fix?.state !== 'blocked') li.querySelector('.diag-strip').append(retryHint(x));
      const more = h('details', 'block-more');
      more.append(h('summary', null, x.push ? 'Open the log' : 'Inspect diag & logs'), ...history(x));
      more.hidden = !x.tail && more.children.length < 2;
      li.dataset.card = `${x.repo}\n${x.card}`;
      more.open = opened.has(li.dataset.card);
      li.append(more);
      return li;
    };
    make.pushes = opsCard;
    make.pick = (x) => {
      const li = entryRow(x);
      li.append(ctx.copyActs([x.repo, x.title, x.reason].join('\n'), 'Copy pick settings'));
      return li;
    };
    for (const kind of ['stopped', 'nightly', 'heldCards']) make[kind] = (x) => askPart.opsRow(x, ctx, sendChoice, kind);
    make.whole = (x) => askPart.opsRow(x, ctx, sendChoice, 'whole');
    make.covered = (x) => {
      const li = h('li', 'row'), head = h('div', 'row-main'), meta = h('p', 'row-meta');
      const hint = h('p', 'hint'), acts = h('div', 'answer'), note = h('p', 'answer-note');
      note.setAttribute('aria-live', 'polite');
      head.append(cardLink(x), ctx.text.fill(h('span', 'title'), x.title));
      meta.append(ctx.tag(x.repo), ctx.chip(x.priority, 'quiet'));
      ctx.text.fill(hint, x.reason, x.repoUrl);
      const sha = h('code', 'why-code', x.sha.slice(0, 7));
      sha.title = x.sha;
      hint.append(' ', x.repoUrl ? ctx.text.linkTo(sha, `${x.repoUrl}/commit/${x.sha}`) : sha);
      const id = String(x.issue || x.card);
      for (const [label, action, args] of [['Build it anyway', 'release', [id]], ['Close as done', 'close', [id, x.sha]]]) {
        const button = h('button', 'btn', label);
        button.type = 'button';
        button.addEventListener('click', async () => {
          for (const b of acts.children) b.disabled = true;
          const r = await controlSaid(ctx, { repo: x.repo, action, args });
          ctx.text.fill(note, r.ok ? (action === 'release' ? 'Queued.' : 'Closed as done.') : r.said);
          for (const b of acts.children) b.disabled = r.taken;
        });
        acts.append(button);
      }
      li.append(head, meta, hint, acts, note);
      return li;
    };
    make.shutDeps = (x) => [x.issue, x.dependency].every((n) => Number.isSafeInteger(n) && n > 0)
      ? askPart.opsRow(x, ctx, sendChoice) : entryRow(x);
    for (const key of Object.keys(items)) if (!Object.hasOwn(make, key)) make[key] = entryRow;
    [opened, stepsOpen] = openNow();
    const moves = askPart.collectCardMoves(el, items, ['blocked', 'pushes', 'foremanHas'], ctx);
    for (const key of Object.keys(items)) {
      const g = el.querySelector(`[data-group="${key}"]`), warn = g.querySelector('.warn-note');
      warn.textContent = errors[key] || '';
      warn.hidden = !errors[key];
      ctx.tip(warn, errors[key] ? ctx.details(why[key]) : '');
      // The cards not read: their text names the restart, so it is next to it, kept through a redraw while they stay
      // unread (it shows what the host answered).
      const restart = g.querySelector(':scope > .restart-here');
      if (key === 'waiting' && errors.waiting) { if (!restart) warn.after(ctx.restartButton()); } else if (restart) restart.remove();
      g.hidden = items[key].length === 0 && !errors[key];
      // A new item draws the eye once: the mark goes with the next change of this panel's data.
      // A card's row whose key changes is drawn anew (a blocked card retried: keyOf), and list() removes the old row: the focus (a link, a field or a button) and a button clicked once (data-armed) go
      // to the same control in the new row, the nth of its tag, data-act and class there as in the old row. A button
      // armed for a time (twice(): Close, Retry) keeps the end of the first click's window (data-arm-end), not a new one.
      const rows = g.querySelector('.rows');
      const CONTROLS = 'a[href], button, input, textarea, select, summary';
      const sig = (x) => `${x.tagName}|${x.dataset.act || ''}|${x.className}`;
      const twin = (x, was, now) => {
        const same = (r) => Array.from(r.querySelectorAll(CONTROLS)).filter((y) => sig(y) === sig(x));
        return same(now)[same(was).indexOf(x)] || null;
      };
      const show = (xs) => {
        // The same card: a blocked row's card (data-card), else the row's key.
        const idOf = (n) => n.dataset.card || n.dataset.key;
        const recs = new Map(Array.from(rows.children).filter((n) => n.dataset.key).map((n) => [idOf(n), n]));
        const a = document.activeElement;
        // A kept row shows the row drawn anew from its new part, and stays the node it is (ctx.renew): its new title,
        // note, section or steps show in it, and its typed text and open folds stay.
        ctx.list(rows, xs, keyOf[key], (x) => {
          const isMove = key === 'blocked' || key === 'pushes' || key === 'foremanHas';
          const prev = isMove ? moves.moved.get(`${x.repo}\n${x.card}`) : null;
          if (prev) { moves.moved.delete(`${x.repo}\n${x.card}`); return prev; }
          return Object.assign(ctx.marked(make[key](x)), { fresh: true });
        }, (li, x) => {
          const before = li.querySelector(':scope > details.block-more > details.output');
          if (li.fresh) li.fresh = false;
          else { const fresh = make[key](x); askPart.renewRow(li, fresh, ctx, key === 'blocked' || key === 'foremanHas'); }
          li.card = x; ctx.toggle(li, 'is-new', isNew.has(keyOf[key](x)));
          const block = key === 'blocked' || key === 'pushes' || key === 'foremanHas';
          if (block) { ctx.toggle(li, 'is-foreman', hasNote(x)); outputOf(li, x, before); } else if (key === 'waiting') shotsIn(li, x);
          if (block || key === 'waiting') window.DASH_APP.cardFoot?.(li, 'needs', x, ctx.redraw, key === 'waiting' || (key === 'blocked' && !x.push && !isGiven(x)));  // seats, Done when (panels/board.js): no buttons where blockedRow has none
          if (key === 'blocked' || (key === 'foremanHas' && !x.push) || key === 'waiting') window.DASH_APP.use('belt-inspect', {}).diffIn?.(li, x, ctx);
        });
        recs.forEach((was, k) => {
          const now = was.isConnected ? null : Array.from(rows.children).find((n) => n.dataset.key && idOf(n) === k);
          if (!now) return;
          was.querySelectorAll('[data-armed]').forEach((b) => {
            const to = twin(b, was, now);
            if (!to || to.disabled || to.hasAttribute('data-armed')) return;
            if (b.dataset.armEnd) to.dataset.armEnd = b.dataset.armEnd;
            to.click();
          });
          const to = a && was.contains(a) ? twin(a, was, now) : null;
          if (to && !to.disabled) ctx.focusQuiet(to);
        });
      };
      if (key !== 'blocked') { show(items[key]); continue; }
      // The blocked cards, newest first (sorted by project, the newest first in each project), five at a time.
      const apart = ctx.sorted();
      const newest = items.blocked.slice().sort((a, b) => (apart && a.repo !== b.repo ? (a.repo < b.repo ? -1 : 1) : String(b.since || '').localeCompare(String(a.since || ''))));
      let drawn = false;
      const more = ctx.more('blocked', newest, (xs) => { if (drawn) [opened, stepsOpen] = openNow(); show(xs); }), old = g.querySelector('.show-more');
      drawn = true;
      if (old) old.replaceWith(more); else g.append(more);
    }
    moves.restore();
    needsOpened(el, d, ctx);
    // Under the groups, each project whose snapshot is behind its card records (ctx.behind).
    ctx.behind(el, d.behind);
    // index.html's Action Dock (parts/ct-shell.js) puts its count, filters and sections on the groups drawn now.
    window.DASH_APP.needsDrawn?.();
    if (window.CT_SHELL) window.DASH_APP.use('needs-autopilot', { ctx });
  },
};
window.DASH_APP.needsCount = (d) => needsPanel.count(d);
window.DASH_APP.panel(needsPanel);
