// SPDX-License-Identifier: Apache-2.0
// Fix eligibility and split-part targeting shared by Needs you (panels/needs.js), /pulse (parts/units-actions.js)
// and Pulse (hooks/actions.ts parseFixes), and what Needs you counts, shared with head.js and /terminal.
(() => {
  'use strict';
  // The block reasons with a fix Conveyor can run itself (docs/board.md, Needs you, which lists each): the reason's
  // start, the arguments the fix adds to retry after the issue, and what it does (its parts; n() is the issue as a new link). Each here is a kept patch that cannot
  // be used (card(), lib/card.sh): the issue is built again from nothing. A landing conflict has no Fix of its own: Retry already brings
  // the kept patch onto main in one session. A reason not here has no fix Conveyor can run, and shows no Fix. The Pulse pane reads this block in this form (hooks/actions.ts parseFixes).
const FIXES = [
  [/^(worktree: the kept patch of card \S+ could not be taken out of the worktree|review [0-9]+: the engine could not compare the port with the kept patch)/,
    ['--fresh'], (n) => ['Fix builds ', n(), ' again from nothing, without its kept work, which Conveyor cannot use. That work moves to kept-dropped/ in the state folder.']],
];
  const fixOf = (c) => (c.issue > 0 && typeof c.reason === 'string' ? FIXES.find(([re]) => re.test(c.reason)) || null : null);
  const target = (c) => (c.issue === 0 && typeof c.card === 'string' && c.card ? c.card : String(c.issue));
  const isPart = (c) => c.issue === 0 && window.DASH_APP.text.splitPart(c.name);
  const hasFresh = (c) => isPart(c) && c.waitsOn === null;
  // The Foreman's note on a blocked card (foreman/note.sh): a non-empty note while its session lives.
  // foremanHas: the Foreman works on the card (a note that is not a question to the owner).
  const foremanOf = (c) => (c && c.foreman && typeof c.foreman === 'object' && typeof c.foreman.note === 'string' && c.foreman.note.trim() ? c.foreman : null);
  // The time to show for it. The since of a question is what its answer sends back, which can be no clock time
  // (foremanwhy(), conveyor/lib/foremanfirst.sh). A note, and a question of a host with an older Conveyor, have since alone.
  const foremanAt = (f) => f.askedAt ?? f.since;
  const foremanHas = (c) => { const f = foremanOf(c); return !!f && f.ask !== true; };
  const retriedOf = (d) => (Array.isArray(d?.retried) ? d.retried : []).filter((x) => x && typeof x.card === 'string');
  const givenOf = (d) => new Set(retriedOf(d).map((x) => `${x.repo}\n${x.card}`));
  const isGiven = (given, c) => given.has(`${c.repo}\n${c.card}`);
  // A blocked card (including a failed push row) belongs to Foreman has it while it has a work note and was not given back.
  const foremanOwned = (c, given) => !isGiven(given, c) && foremanHas(c);
  // The answers of the Foreman's question on a card (foreman.question, conveyor/lib/foremanfirst.sh), the recommended
  // one first; none for a note that only says it waits for the owner, or a question of any other shape.
  const answersOf = (c) => {
    const q = foremanOf(c)?.question, xs = q && typeof q === 'object' && Array.isArray(q.answers) ? q.answers : [];
    if (xs.length < 2 || xs.length > 4 || !xs.every((a) => a && typeof a.label === 'string' && a.label.trim())) return [];
    return [...xs.filter((a) => a.recommended === true), ...xs.filter((a) => a.recommended !== true)];
  };
  // The state of a blocked card that was not given back, and the words and the tone each view shows for it (Needs you
  // here, and /pulse; the Pulse pane has the same words, hooks/sources.ts). question: the Foreman asks, with answers;
  // asks: it waits for the owner, with none; has: it works on the card; late: it did not respond; none: none runs;
  // old: a record of an older Conveyor, which does not say who has the card.
  const BLOCKED_SAYS = Object.freeze({ question: ['Waits for your answer', 'warn'], asks: ['Waits for your answer', 'warn'], has: ['Foreman has it', 'info'],
    late: ['No response from the Foreman', 'bad'], none: ['Foreman not running', 'bad'], old: ['Blocked', 'bad'] });
  const blockedState = (c) => {
    const f = foremanOf(c);
    if (f) return f.ask !== true ? 'has' : answersOf(c).length ? 'question' : 'asks';
    return c?.foremanWhy === 'the Foreman did not respond' ? 'late' : c?.foremanWhy === 'no Foreman runs' ? 'none' : 'old';
  };
  // Whether an item shows its block reason at once, not in its fold: its record has no question data to show in its place.
  const reasonOpen = (c) => ['asks', 'old'].includes(blockedState(c));
  // The link a to a project's Foreman on the Terminal page, for a card when one is given: that page opens the session of
  // the Foreman that runs, or New terminal. In the Board it opens the Terminal tab (parts/ct-shell-term.js).
  function foremanLink(a, repo, card = '') {
    a.href = `/terminal?open=foreman&repo=${encodeURIComponent(String(repo))}${card ? `&card=${encodeURIComponent(card)}` : ''}`;
    a.dataset.act = 'open-foreman';
    a.dataset.repo = String(repo);
    a.target = '_blank';
    a.rel = 'noopener';
    return a;
  }
  // Whether the card's review stopped it: read from the first line of its reason.
  const BY_REVIEW = /^(the fix for |review \d+ ended without one clear verdict|the review ended without one clear verdict|review: .*NO-GO)/;
  const byReview = (c) => typeof c.reason === 'string' && BY_REVIEW.test(c.reason.trim().split('\n')[0]);
  // A card whose question, with its answers, waits under Questions from the Foreman: a note that asks with no answers is a
  // blocked card. A push that failed, and a card already on main, keep their own rows.
  const foremanAsking = (c, given) => !c.push && c.onMain !== true && !isGiven(given, c) && blockedState(c) === 'question';
  // The owner's answers of the last hour (cards.answered) and what each did, a line for each part of it.
  const DONE_MS = 3600000;
  const answeredOf = (d, now = Date.now()) => (Array.isArray(d.cards?.answered) ? d.cards.answered
    .filter((x) => x && typeof x.card === 'string' && typeof x.answer === 'string' && now - Date.parse(x.at) < DONE_MS) : []);
  const DID = { retry: ['Card started again from its kept work'], fresh: ['Card started again from nothing'],
    land: ['Kept work goes to land', 'Open findings become follow-up cards'], stop: ['Card stopped, its work kept'] };
  // answeredWhen: when an answer given at (ms) was given, and when it leaves the list, as the clock reads now (ms).
  const answeredWhen = (at, now) => {
    const ago = Math.max(0, Math.floor((now - at) / 60000)), left = Math.max(1, Math.ceil((at + DONE_MS - now) / 60000));
    return `${ago ? `${ago} min ago` : 'just now'} · leaves this list in ${left < 60 ? `${left} min` : '1 hour'}`;
  };
  // adds: what the Foreman said the answer's instruction is; with no word of it, the line names neither.
  // session: the Foreman's session reported the end of its question; with no report it can still be open there.
  const ADDS = { limit: 'Limit', requirement: 'Requirement' };
  const answerDid = (x) => [...(x.instruction === true ? [`${Object.hasOwn(ADDS, x.adds) ? ADDS[x.adds] : 'Instruction'} added to the card`] : []), ...(Object.hasOwn(DID, x.step) ? DID[x.step] : []),
    x.session === true ? 'Question closed in the Foreman session too' : 'Question closed'];
  // Cover the interval between POST acceptance and the next shared panel.
  const sending = new Map();
  const pushKey = (repo, card) => repo + '/' + card;
  function sentPush(repo, card) {
    sending.set(pushKey(repo, card), new Date().toISOString());
  }
  function pushSince(c, given) {
    if (!c.push || c.fix?.state !== 'blocked') return null;
    const key = pushKey(c.repo, c.fix.card);
    const note = given && isGiven(given, c) ? null : c.foreman;
    const local = sending.get(key);
    if (local && [c.pushAskedAt, c.pushAnsweredAt, note?.since].some(at => Date.parse(at) >= Date.parse(local))) {
      sending.delete(key);
    }
    const sent = sending.get(key) || c.pushAskedAt;
    if (note?.ask) return null;
    const answered = note && (!sent || Date.parse(note.since) >= Date.parse(sent));
    return (answered ? note.since : sent) || null;
  }
  function pushOwner(c, given) {
    const since = pushSince(c, given);
    return since ? 'With the Foreman since ' + window.DASH_APP.text.clock(since) : null;
  }
  // What Needs you counts in its part d: shared by the head's tile (head.js), the panel (panels/needs.js) and the badge
  // of the standalone Terminal page (terminal-alert.js), so all three show one count.
  // The cards that ask: each with a card id, a question, when it asked and 2 to 4 options, all text; an entry of any
  // other shape is left out.
  const asksOf = (d) => (d.cards && Array.isArray(d.cards.asks) ? d.cards.asks.filter((x) => x && typeof x.card === 'string' && typeof x.question === 'string' && typeof x.since === 'string'
    && Array.isArray(x.options) && x.options.length >= 2 && x.options.length <= 4 && x.options.every((o) => typeof o === 'string')) : []);
  const heldCardsOf = (d) => (Array.isArray(d.entries?.heldCards) ? d.entries.heldCards.filter((x) => x && typeof x.card === 'string' && x.card) : []);
  const stoppedOf = (d) => {
    const c = d?.cards;
    if (!Array.isArray(c?.waiting) || !Array.isArray(c.blocked)) return null;
    const covered = Array.isArray(d.entries?.covered) ? d.entries.covered.filter((x) => x && typeof x === 'object') : [];
    const given = givenOf(d);
    return c.waiting.concat(c.blocked.filter((x) => !foremanOwned(x, given) && !pushSince(x, given)), asksOf(d), heldCardsOf(d), covered);
  };
  const beforeOf = (d) => (d.cards && Array.isArray(d.cards.before) ? d.cards.before : []);
  const pipelineOf = (d) => (d.cards && Array.isArray(d.cards.pipeline) ? d.cards.pipeline : []);
  const farDepsOf = (d) => (d.cards && Array.isArray(d.cards.farDeps) ? d.cards.farDeps : []);
  const testsOf = (d) => (Array.isArray(d.tests) ? d.tests : []);
  const enginesOf = (d) => (Array.isArray(d.engines) ? d.engines : []);
  const testRulesOf = (d) => (Array.isArray(d.testRules) ? d.testRules : []);
  const pricesOf = (d) => (Array.isArray(d.prices) ? d.prices.filter((x) => x && Array.isArray(x.models) && x.models.length) : []);
  const unservedOf = (d) => (Array.isArray(d.unserved) ? d.unserved.filter((x) => x && typeof x.kind === 'string' && Number.isInteger(x.count) && x.count > 0) : []);
  // The kinds of Needs you, in order (kinds: .claude/scripts/dashboard_needs.json, the list the Foreman watcher reads too), each
  // a group of the panel. A kind with a row of its own below reads its own part; any other (one added to the list later)
  // shows its entries (entries[kind]), so no kind is on the list and missing here.
  const kindsOf = (d) => (Array.isArray(d.kinds) ? d.kinds.filter((k) => k && typeof k.kind === 'string' && typeof k.title === 'string') : []);
  // The full suite of Push landed runs before its push starts, so the row c of the failed push before it is still shown.
  // A press then stops that suite, so pushActions() reads the offer of suiteRow, the suite's own row (pushRuns), not of the
  // failed push. It is read only there, as /terminal counts these rows without parts/push-anyway.js.
  const withRun = (c, cards) => {
    const suiteRow = c.push && cards?.pushRuns?.find((x) => x.repo === c.repo && x.fullTest?.running?.how === 'push');
    return suiteRow ? { ...c, suiteRow } : c;
  };
  const OWN = { tests: testsOf, engines: enginesOf, testRules: testRulesOf, prices: pricesOf, unserved: unservedOf, before: beforeOf, pipeline: pipelineOf, farDeps: farDepsOf,
    heldCards: heldCardsOf,
    waiting: (d) => (d.cards ? d.cards.waiting : []),
    blocked: (d) => { const g = givenOf(d); return (d.cards?.blocked || []).filter((x) => !x.push && !foremanOwned(x, g) && !foremanAsking(x, g)); },
    foremanAsks: (d) => { const g = givenOf(d); return (d.cards?.blocked || []).filter((x) => foremanAsking(x, g)); },
    foremanDone: (d) => answeredOf(d),
    foremanHas: (d) => { const g = givenOf(d); return (d.cards?.blocked || []).filter((x) => foremanOwned(x, g)).map((x) => withRun(x, d.cards)); },
    pushes: (d) => { const g = givenOf(d); return (d.cards?.blocked || []).filter((x) => x.push && !foremanOwned(x, g)).map((x) => withRun(x, d.cards)); },
    // A push (or the full suite of Push landed) that runs, while Push anyway can stop it, and one that failed and waits
    // for nothing of the owner: ask is what the second press of Push anyway does, at the commit it pushes.
    pushRuns: (d) => (d.cards?.pushRuns || []).map((x) => {
      const runs = x.pushing || x.fullTest?.running?.how === 'push';
      return { ...x, ...globalThis.DASH_PUSH_ANYWAY.offer(x),
        title: `Push of ${x.landed} landed ${x.landed === 1 ? 'commit' : 'commits'} ${runs ? 'in progress' : 'failed'}`,
        reason: runs ? 'Push anyway stops this push and its tests, then pushes what landed with no tests.' : 'Push anyway pushes what landed now, with no tests.' };
    }).filter((x) => x.ask),
    asks: asksOf };
  const deckKinds = (d) => [{ kind: 'foremanAsks', title: 'Questions from the Foreman' }, ...kindsOf(d), { kind: 'pushes', title: 'Push failures' }, { kind: 'pushRuns', title: 'Pushes not finished' }, { kind: 'foremanDone', title: 'Answered' }, { kind: 'foremanHas', title: 'Foreman has it' }];
  // The groups that wait for nothing of the owner: shown, and in no count. A count does not read them, as /terminal counts
  // without parts/push-anyway.js.
  const UNCOUNTED = ['foremanDone', 'foremanHas', 'pushRuns'];
  // The ledger's row of a question shown with its card is the same question: it is not listed again as an open decision.
  const decisionsOf = (d) => {
    const shown = new Set(OWN.foremanAsks(d).map((c) => `${c.repo}\nblocked-${c.card}`));
    return (d.decisions || []).filter((x) => !shown.has(`${x.repo}\n${x.id}`));
  };
  const itemsOf = (d, skip = []) => Object.fromEntries([...deckKinds(d).filter(({ kind }) => !skip.includes(kind)).map(({ kind }) => [kind, Object.hasOwn(OWN, kind) ? OWN[kind](d)
    : (Array.isArray(d.entries?.[kind]) ? d.entries[kind].filter((x) => x && typeof x === 'object') : [])]), ['decisions', decisionsOf(d)]]);
  const openedOf = (d) => (d.cards && Array.isArray(d.cards.opened) ? d.cards.opened.filter((x) => x && Number.isInteger(x.issue) && x.issue > 0 && typeof x.repo === 'string') : []);
  const openedRepos = (d) => Array.from(new Set(openedOf(d).map((x) => x.repo)));
  // Each group's count ({kind: n, decisions, opened}), but those of UNCOUNTED.
  const countsOf = (d) => {
    const g = givenOf(d);
    return { ...Object.fromEntries(Object.entries(itemsOf(d, UNCOUNTED)).map(([k, xs]) => [k, Array.isArray(xs) ? xs.filter((x) => !pushSince(x, g)).length : 0])), opened: openedRepos(d).length };
  };
  const sumOf = (counts) => Object.values(counts).reduce((n, size) => n + size, 0);
  // The projects with held issues a collaborator or someone outside opened: one item a project.
  const othersOf = (d) => (Array.isArray(d?.cards?.opened) ? Array.from(new Set(d.cards.opened.filter((x) => x && typeof x.repo === 'string').map((x) => x.repo))) : []);
  // The Needs you count: the cards stopped for the owner and the projects with issues from others; with none of these,
  // every other open item (countAll). null when the cards were not read.
  const needsTotal = (d, countAll = (x) => sumOf(countsOf(x))) => {
    const stopped = stoppedOf(d);
    return stopped === null ? null : stopped.length + othersOf(d).length || countAll(d);
  };
  // What of d was not read, each as a reason: with any, a count of 0 is not "nothing", and a count can miss items.
  const unreadOf = (d) => [
    !d.cards && (d.cardsError || 'the cards were not read'),
    d.cards?.before === null && 'the issues that wait for a yes before their build were not read',
    (!d.decisions || d.decisionsError) && (d.decisionsError || 'the open decisions were not read'),
  ].filter(Boolean);
  function pushFailures(c) {
    const files = c.failedChecks || [];
    const last = new Map();
    let file = files.length === 1 ? files[0] : null;
    for (const line of (c.excerpt || '').split('\n')) {
      if (line.startsWith('== ')) file = line.slice(3);
      else if (file && window.DASH_APP.text.FAILLINE.test(line)) last.set(file, line);
    }
    return files.map(name => [name, last.get(name) || 'No failure line in the log excerpt']);
  }
  // The actions of a failed push's row: [id, name, key, args], and what the second press of Push anyway does.
  function pushActions(c) {
    // With no landed commit known (an older engine's row), there is none to confirm.
    const press = c.suiteRow ? globalThis.DASH_PUSH_ANYWAY.offer(c.suiteRow)
      : c.landedAt ? { at: c.landedAt, ask: globalThis.DASH_PUSH_ANYWAY.ask(c.landed, c.failedChecks, c.timedOut !== true) } : null;
    const anyway = press ? [['push-anyway', 'Push anyway', 'w', [press.at], press.ask]] : [];
    if (c.fix?.state !== 'blocked') return [['push-now', 'Push now', 'n', []], ...anyway];
    return [['retry', 'Retry the fix', 'r', [c.fix.card]], ['retry-fresh', 'Start the fix over', 'f', [c.fix.card]],
      ['ask-push', 'Ask the Foreman', 'a', [c.fix.card]], ...anyway];
  }
  function poolAlertRow(alert, ctx, isAdmin) {
    const h = ctx.h;
    const box = h('div', 'banner-bad needs-pool-alert');
    box.dataset.poolAlert = alert.cli;
    box.setAttribute('role', 'alert');
    const title = h('div', 'needs-pool-alert-head');
    title.append(h('strong', null, `${alert.cliName} pool has no usable account on ${alert.hostLabel}: `), h('span', null, `${alert.summary}.`));
    if (alert.earliestRecovery) {
      title.append(' ', h('span', 'needs-pool-recovery', `Earliest recovery: ${alert.earliestRecovery}.`));
    }
    if (alert.runningClis.length) {
      title.append(' ', h('span', null, `${alert.runningClis.join(', ')} cards continue running.`));
    }
    box.append(title);
    const acts = h('div', 'needs-pool-acts');
    if (isAdmin && window.CT_CLI_SIGNIN?.open) {
      const openFromNeeds = (intent, account, from) => {
        const healthClis = window.DASH_APP.use?.('health-clis', {});
        const healthData = window.DASH_APP.partData?.('health');
        window.CT_CLI_SIGNIN.open({
          cli: alert.cli,
          intent,
          account,
          hostName: alert.hostLabel,
          existingNames: healthClis.existingNames ? healthClis.existingNames(healthData) : {},
          from,
          onSuccess: () => {
            healthClis.clearAcctCache?.();
            window.DASH_APP.refresh?.();
          },
        });
      };
      const signBtn = h('button', 'btn btn-primary', alert.canAddBackup ? `Sign in to ${alert.cliName} (${alert.signInAccount})` : `Sign in to ${alert.cliName}`);
      signBtn.type = 'button';
      signBtn.dataset.act = `needs-signin-${alert.cli}`;
      signBtn.addEventListener('click', () => openFromNeeds('reauth', alert.signInAccount, signBtn));
      acts.append(signBtn);
      if (alert.canAddBackup) {
        const addBtn = h('button', 'btn', `+ Add backup ${alert.cliName} account`);
        addBtn.type = 'button';
        addBtn.dataset.act = `needs-add-backup-${alert.cli}`;
        addBtn.addEventListener('click', () => openFromNeeds('add', null, addBtn));
        acts.append(addBtn);
      }
    }
    const link = h('a', 'btn btn-quiet', 'View all CLI accounts');
    link.href = 'index.html?tab=overview&view=health';
    link.dataset.act = `needs-view-accounts-${alert.cli}`;
    link.addEventListener('click', (e) => {
      if (e.button || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return;
      e.preventDefault();
      if (typeof ctx.goTo === 'function') ctx.goTo('health', { view: 'health' });
      else if (typeof ctx.setTab === 'function') ctx.setTab('overview', true, { view: 'health' });
    });
    acts.append(link);
    box.append(acts);
    return box;
  }
  // The standalone Terminal page has no app.js, and reads only the count.
  window.DASH_APP ||= {};
  window.DASH_APP.stoppedOf = stoppedOf;
  window.DASH_APP.needActions = { FIXES, fixOf, target, isPart, hasFresh, foremanOf, foremanAt, foremanHas, retriedOf, givenOf, isGiven, foremanOwned, answersOf, BLOCKED_SAYS, blockedState, reasonOpen, foremanLink, BY_REVIEW, byReview, answeredOf, answeredWhen, answerDid, sentPush, pushOwner, pushActions, pushFailures, poolAlertRow,
    stoppedOf, withRun, deckKinds, itemsOf, openedOf, openedRepos, countsOf, sumOf, othersOf, needsTotal, unreadOf };
})();
