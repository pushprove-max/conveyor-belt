// SPDX-License-Identifier: Apache-2.0
// The Rules tab's moves and controls: the issues an action moved, a change in words and as the record would hold it,
// the controls a rule's row is drawn with, what a change would skip, and the held issues counted. Part of panels/rules.js,
// which asks for it by name (DASH_APP.use) and gives it what it uses; boot.js loads it before the panels.
(() => {
  'use strict';
  // What this part uses of panels/rules.js, set when rules.js asks for the part (DASH_APP.part, at the end).
  let AREA, STANDING, ROWCOPY, batchSize, BATCH_SIZES, batchEntries, ARM_MS, BUILDS, S, ONB, BAR, OB, num, list, ctl, plural, prio, pre, isArea,
    PRMERGE, undoOf, say, run, button, priceWords, splitShown, draw, HEALS;

  // ---- the issues an action here moved (Queue, Hold, a label removed, and their Undo) ----
  // By project and issue: {repo, issue, action ('release', 'hold' or 'unlabel'), labels (those unlabel removes), out (sent,
  // not answered yet), at (when the host answered, as post gives it; null: no time), error (why it did not move, in words)}.
  // A moved row shows as moved until a snapshot begun at or after the answer (with no time, the next one) shows the move;
  // an older snapshot does not bring it back. That first snapshot does not show the move, or the host refused it: the row
  // comes back with the error beside it, until a snapshot shows the move or it is moved again.
  const MOVES = { release: 'Not queued', hold: 'Not held', unlabel: 'Label not removed' };  // the start of each error
  const moveOf = (n) => S.moved.get(`${S.d.repo}#${n}`) || null;
  const pendingMove = (n) => { const m = moveOf(n); return m && !m.error ? m : null; };
  // The Undo of Order first's hold --released <time> <issue>... (orderBack) marks none, and drops the release mark
  // Order first left on each issue it names: the host leaves out each one held or queued again since, which a hold mark
  // would show as not held, and the issues it holds again would show that release as not queued, both false errors.
  function moveMark(repo, action, args, o) {
    if (action === 'hold' && list(args)[0] === '--released') {
      list(args).slice(2).forEach((n) => { const k = `${repo}#${Number(n)}`, m = S.moved.get(k); if (m && m.action === 'release') S.moved.delete(k); });
      return;
    }
    const a = list(args);
    (action === 'unlabel' ? a.slice(0, 1) : a).forEach((n) => S.moved.set(`${repo}#${Number(n)}`,
      Object.assign({ repo, issue: Number(n), action, labels: action === 'unlabel' ? a.slice(1) : [], out: false, at: null, rec: null, error: null }, o)));
  }
  // Why a snapshot begun after the host's answer does not show the move m. A release the host answered with a record
  // (rec) took: the host refuses one that does not, with its reason (post), so a later hold holds the issue again.
  function moveWhy(m) {
    if (m.action === 'release' && m.rec) {
      return 'the host released it, but a later hold holds it again (Hold on the Board or the command line, or a follow-up filed as held).';
    }
    return `the first update after the change still shows it ${m.action === 'hold' ? 'not held' : m.action === 'unlabel' ? 'with the label' : 'held'}.`;
  }
  // Whether the snapshot view shows the move m.
  function moveShown(view, m) {
    const rows = list(view.open && view.open.held).concat(list(view.held).map((x) => Object.assign({ reasons: [{ kind: 'you' }] }, x))).filter((x) => x && x.issue === m.issue);
    if (m.action === 'unlabel') return !rows.some((x) => list(x.reasons).some((r) => r && r.kind === 'label' && m.labels.includes(r.label)));
    const c = view.control && typeof view.control === 'object' ? view.control : null;
    const mine = c ? list(c.held).includes(m.issue) : rows.some((x) => list(x.reasons).some((r) => r && r.kind === 'you'));
    return m.action === 'hold' ? mine : !mine;
  }
  // When the snapshot of the project view began (ms), or null: the record's readAt, as the live feed's snapshot of it can
  // have begun before a change while the data around it is dated after (issue 288); else when the collector began.
  function readOf(view, ctx) {
    const at = view && typeof view.readAt === 'string' ? Date.parse(view.readAt) : NaN;
    if (Number.isFinite(at)) return at;
    return typeof ctx.updatedAt === 'function' ? ctx.updatedAt() : null;
  }
  // A new snapshot of the project view, begun at read: each move it is new enough to show is done, or failed.
  function moveJudge(view, read) {
    S.moved.forEach((m, k) => {
      if (m.repo !== view.repo || m.out) return;
      const shown = moveShown(view, m);
      if (m.error) { if (shown) S.moved.delete(k); return; }
      if (m.at !== null && (read === null || read < m.at)) return;
      if (shown) S.moved.delete(k);
      else m.error = `${MOVES[m.action]}: ${moveWhy(m)}`;
    });
  }
  // The words beside a moved row: while it waits for a snapshot, and when it failed.
  const moveNote = (m) => (m.error ? S.ctx.h('span', 'rules-refused', m.error)
    : S.ctx.h('span', 'board-from board-sent', m.action === 'unlabel' ? 'Label removed: it goes into the queue in about a minute.'
      : `${m.action === 'hold' ? 'Held' : 'Queued'}: this shows in about a minute.`));

  // A change in words, for the head.
  const own = (o, k) => Object.prototype.hasOwnProperty.call(o, k);
  // The words of each action's change (words), from its args a.
  const seatWords = (a, action) => `${action === 'model' ? 'builder' : action === 'relnotes' ? 'Release notes' : action} ${a[0] === 'default' ? 'back to the default' : a.join(' ')}`;
  const accountWords = (a, action) => `${action === 'account' ? 'card account' : 'review account'} ${a.length ? a[0] : 'back to the default'}`;
  const RULE_WORDS = { relnotes: 'Release notes', followups: 'Follow-ups', push: 'Auto-push landed cards', visible: 'Approve visible changes', lint: 'Lint check', failfast: "Stop a card's tests at the first failure", teststeponly: 'Run tests in the Test step only', testskip: 'Run the Test step', teststep: 'Skip Test step at 1 card at once', pushbatch: 'Batch pushes after combined tests', flakyheld: 'Flaky-test issues start held', split: 'Split large issues', pick: 'Auto-pick models by card group', healsdays: 'Self-heals expiry days', followupdepth: 'Follow-up depth', docsweeps: 'Auto-file docs sweeps', nightly: 'Nightly whole-suite test', cardusd: 'Card dollar limit', issueusd: 'Issue dollar limit', dayusd: 'Project daily dollar limit', reviewsmax: 'Most reviews per card', reviewsmin: 'Least reviews per card', minorstop: 'Minor findings end the reviews', quiet: 'Quiet hours' };
  // The five switches of Skip GitHub issues for (the record's rules.testissues, foremanissues, followupissues, releaseissues and
  // splitissues): each kind is On while its rule is off.
  const NOISSUE_WORDS = { testissues: 'Tests page actions', foremanissues: 'Foreman orders', followupissues: 'Review follow-ups', releaseissues: 'Release fix cards', splitissues: 'Split parts' };
  // The rules whose name says the other way round of their value: Run the Test step is On while testskip is off, and
  // Skip Test step at 1 card at once is On while teststep is solo. Their words name the switch as the Rules tab shows it.
  const FLIP = { testskip: { on: 'off', off: 'on' }, teststep: { solo: 'on', on: 'off' } };
  // When the run of Batch pushes after combined tests starts (rules.pushbatchwhen), and which tests it runs (rules.pushbatchtests).
  const BATCH_WORDS = {
    pushbatchwhen: (o) => `combined test run ${/^\d+$/.test(o) ? `after ${o} landings` : `at ${window.DASH_APP.schedule().label(o)}`}`,
    pushbatchtests: (o) => `combined test run on ${o === 'all' ? 'every test file' : 'changed, failed, and (for cards without an issue left to the push) linked test files'}`,
  };
  const HEALS_CLIS = new Set(['claude', 'codex', 'opencode', 'antigravity']);
  const healsWords = (a) => {
    if (a[1] === 'default') return `Self-heals ${a[0]}: the default model`;
    if (a.length >= 3 && HEALS_CLIS.has(a[1])) return `Self-heals ${a[0]}: ${a[1]} ${a[2]}${a[3] ? ` at ${a[3]}` : ''}`;
    return `Self-heals ${a[0]}: ${a.slice(1).join(' at ')}`;
  };
  const WORDS = {
    rules: (a) => a.map((x) => { const [k, o] = x.split('='); return isArea(k) ? `${o === 'off' ? 'never build' : 'build'} ${k}`
      : k === 'quiet' && o !== 'off' ? `${RULE_WORDS.quiet} ${window.DASH_APP.schedule().label(o)}`
      : own(BATCH_WORDS, k) ? BATCH_WORDS[k](o) : own(NOISSUE_WORDS, k) ? `${NOISSUE_WORDS[k]} with no ${window.DASH_TRACKER.issuePhrase(S.d?.repo)} ${o === 'off' ? 'on' : 'off'}` : `${own(RULE_WORDS, k) ? RULE_WORDS[k] : k} ${own(FLIP, k) && own(FLIP[k], o) ? FLIP[k][o] : o}`; }).join(', '),
    cap: (a) => (a[0] === 'off' ? 'at once: the default' : `at once ${a[0]}`),
    lanes: (a) => (a[0] === 'lend' ? `a lane with nothing of its kinds queued ${a[1] === 'on' ? 'lends itself to any card' : 'stays free for them'}` : 'lanes changed'),
    guard: (a) => (a[0] === 'off' ? 'pause at: off' : `pause at ${a[0]}%`),
    'guard-5h': (a) => (a[0] === 'off' ? '5-hour guard off' : `5-hour guard at ${a[0]}%`),
    'codex-guard': (a) => (a[0] === 'off' ? 'Codex weekly guard off' : `Codex weekly guard at ${a[0]}%`),
    'codex-guard-5h': (a) => (a[0] === 'off' ? 'Codex 5-hour guard off' : `Codex 5-hour guard at ${a[0]}%`),
    'account-policy': () => 'account policy saved',
    atonce: (a) => `test files at once: ${a[0]}`,
    'suite-mode': (a) => `release suite ${a[0] === 'parallel' ? 'in parallel' : 'one by one'}`,
    'fix-session': (a) => (a[0] === 'fresh' ? 'fixes start a new session' : 'fixes resume the build session'),
    'build-prompt': (a) => (a[0] === 'lean' ? 'builds start lean' : 'builds start with all card rules'),
    'suite-machine': (a) => `release suite on ${a[0] === 'ssh' ? `${a[1]} over ssh` : a[0] === 'devbox' ? 'a Namespace Devbox' : a[0] === 'actions' ? `GitHub Actions (${a[1] === '--machines' && a[2] ? a[2] : 12} machines)` : 'this machine'}`,
    model: seatWords,
    reviewer: seatWords,
    relnotes: seatWords,
    judge: (a) => {
      if (a[0] === 'on' || a[0] === 'off') return `judge ${a[0]}`;
      if (a[0] === 'always') return a.length > 1 ? `judge always accepts ${a.slice(1).join(', ')}` : 'judge always accepts no kind';
      return `judge ${a[0] === 'default' ? 'back to the default' : a.join(' ')}`;
    },
    account: accountWords,
    'review-account': accountWords,
    release: (a) => (a.length === 1 ? `queued #${a[0]}` : `queued ${a.length} issues`),
    unlabel: (a) => `removed ${a.slice(1).join(', ')} from #${a[0]} and queued it`,
    unpin: (a) => `unpinned #${a[0]}`,
    order: (a) => (a.length ? `pinned order ${a.map((n) => `#${n}`).join(', ')}` : 'no pinned order'),
    'order-back': () => 'pinned order as it was, with the pins set since',
    // The Undo of Order first's hold, [<time>, <issue>...] (plainFrees, parts/rules-produce.js).
    'hold-back': (a) => (a.length === 2 ? `held #${a[1]} again` : `held ${a.length - 1} issues again`),
    start: (a) => `new issues start in ${a[0] === 'held' ? 'Held' : 'the Queue'}`,
    'dep-guard': (a) => `dependency guard ${a[0]}`,
    'land-as': (a) => (a[0] === 'pr' ? 'land as one pull request' : 'land on main'),
    'pr-merge': (a) => `merge the pull request ${PRMERGE[a[0]] || a[0]}`,
    'push-check': (a) => `test before a push ${a[0]}`,
    'push-tests-on': (a) => `push tests run on ${a[0] === 'actions' ? 'GitHub Actions' : 'this machine'}`,
    'push-ci': (a) => `checks after a push ${a[0]}`,
    'card-checks': (a, action) => window.DASH_GITHUB_RULES.words(action, a), 'deploy-checks': (a, action) => window.DASH_GITHUB_RULES.words(action, a),
    'push-checks': (a, action) => window.DASH_GITHUB_RULES.words(action, a),
    onboarded: () => 'setup finished',
    force: (a) => `build #${a[0]} before the issues it waits on land`,
    depends: (a) => {
      const ref = (id) => (id.startsWith('c') ? id : `#${id}`);
      return `${ref(a[0])} ${a[1] === 'add' ? 'depends on' : 'no longer depends on'} ${a.slice(2).map(ref).join(', ')}`;
    },
    prices: (a) => priceWords(a),
    'pick-models': (a) => (a[1] === 'clear' ? `${a[0]}: all models, any effort` : `${a[0]}: ${a.slice(1).join(', ')}`),
    'split-limits': (a) => `split limit ${a.map((w) => w.replace('=', ': ')).join(', ')}`,
    standing: (a) => `${(STANDING.find(([k]) => k === a[0]) || [a[0], a[0]])[1]} without asking: ${a[1]}`,
    heals: healsWords,
  };
  // A change in words, for the head.
  function words(action, args) {
    const a = list(args);
    return own(WORDS, action) ? WORDS[action](a, action) : action;
  }
  // Issues that another save held or queued again after Order first, in words: shared by keptWhat() (Last change here)
  // and orderBack() (the Undo line, parts/rules-produce.js).
  const keptPhrase = (ns) => `${ns.map((n) => `#${n}`).join(', ')} ${ns.length === 1 ? 'was' : 'were'} held or queued again after Order first`;
  // The words of an Undo of Order first for Last change here once the host answered (run(), panels/rules.js): what,
  // those worked out before the answer; steps, the Undo's steps as sent to run(); kept, the issues the host did not
  // hold again (orderBack(), parts/rules-produce.js): each was held or queued again since, in another tab, and the
  // answer does not say which, so the words name both. An Undo that is one hold-back names only the issues held again.
  function keptWhat(what, steps, kept) {
    if (!kept.length) return what;
    const stayed = keptPhrase(kept);
    if (steps.length !== 1 || steps[0][0] !== 'hold-back') return `${what}; ${stayed}`;
    const [t, ...ns] = list(steps[0][1]), back = ns.filter((n) => !kept.includes(n));
    return back.length ? `${words('hold-back', [t, ...back])}; ${stayed}` : `held no issue again: ${stayed}`;
  }

  // What each action that is one setting changes in the record r (guessed), from its args a, and the row it is in.
  const seatGuess = (r, action, a) => {
    r[action] = a[0] === 'default' ? null : Object.assign({ cli: a[0], model: a[1] }, a[2] ? { effort: a[2] } : {});
    return [r, action === 'model' ? 'builder' : action];
  };
  // Suite-machine defaults from control-defaults.json via S.d.suiteDefaults (dashboard_panels.sh fills suiteDefaults
  // from control-defaults.json when a snapshot omits them). Shared with parts/rules-suite.js.
  const text = (v) => (typeof v === 'string' ? v : '');
  const suiteDefault = (k) => text(S.d && S.d.suiteDefaults && S.d.suiteDefaults[k]);
  const limitGuess = (r, action, a) => { r[action] = a[0] === 'off' ? null : Number(a[0]); return [r, action]; };
  function healsGuess(r, a) {
    const stepKey = a[0], meta = Array.isArray(HEALS) ? HEALS.find(([k]) => k === stepKey) : null;
    const rowKey = meta ? meta[3] : stepKey;
    if (typeof stepKey !== 'string' || !stepKey.includes('.')) return [r, rowKey];
    const [kind, step] = stepKey.split('.');
    const h = r.heals && typeof r.heals === 'object' ? { ...r.heals } : {};
    const part = h[kind] && typeof h[kind] === 'object' ? { ...h[kind] } : {};
    if (a[1] === 'default') delete part[step];
    else if (a.length >= 3 && HEALS_CLIS.has(a[1])) part[step] = { cli: a[1], model: a[2], effort: a[3] || null };
    else part[step] = { model: a[1], effort: a[2] || null };
    if (Object.keys(part).length) h[kind] = part; else delete h[kind];
    if (Object.keys(h).length) r.heals = h; else delete r.heals;
    return [r, rowKey];
  }
  const GUESS = {
    rules: (r, action, a) => rulesGuess(r, a),
    cap: limitGuess,
    // The lanes (parts/rules-lanes.js): `lanes <json>`, `lanes edit <json>` (null: a lane kept, as is each past it), each
    // with `from <json>` or not, or `lanes lend on|off`.
    lanes: (r, action, a) => {
      if (a[0] === 'lend') r.laneLend = a[1] === 'on';
      else if (a[0] === 'edit') { const e = JSON.parse(a[1]), got = list(r.lanes); r.lanes = Array.from({ length: Math.max(e.length, got.length) }, (_, i) => (i < e.length && e[i] !== null ? e[i] : got[i] || [])); }
      else r.lanes = JSON.parse(a[0]);
      return [r, 'lanes'];
    },
    guard: limitGuess,
    'guard-5h': (r, action, a) => limitGuess(r, 'guard5h', a),
    'codex-guard': (r, action, a) => limitGuess(r, 'codexGuard', a),
    'codex-guard-5h': (r, action, a) => limitGuess(r, 'codexGuard5h', a),
    atonce: (r, action, a) => { r.suiteAtOnce = Number(a[0]); return [r, action]; },
    'suite-mode': (r, action, a) => { r.suiteMode = a[0]; return [r, action]; },
    'fix-session': (r, action, a) => { r.fixSession = a[0]; return [r, action]; },
    'build-prompt': (r, action, a) => { r.buildPrompt = a[0]; return [r, action]; },
    'suite-machine': (r, action, a) => {
      const was = r.suiteMachine && typeof r.suiteMachine === 'object' ? r.suiteMachine : {};
      // An Undo of a devbox change sends the set-up time it had (--setup-at): the row drawn before the answer keeps it.
      const at = (k) => (a.includes(k) ? a[a.indexOf(k) + 1] : undefined);
      r.suiteMachine = a[0] === 'ssh' ? { kind: 'ssh', target: a[1], dir: at('--dir') || suiteDefault('dir') }
        : a[0] === 'actions' ? { kind: 'actions', machines: Number(at('--machines') || 12) }
        : a[0] === 'devbox' ? { kind: 'devbox', size: at('--size') || suiteDefault('size'), tag: was.kind === 'devbox' ? was.tag : undefined, idleStop: suiteDefault('idleStop'), box: at('--box'), setupAt: at('--setup-at') } : { kind: 'local' };
      return [r, 'suite'];
    },
    judge: (r, action, a) => {
      if (a[0] === 'on' || a[0] === 'off') { r.judgeOn = a[0] === 'on'; return [r, 'judge']; }
      if (a[0] === 'skip-p01') { r.judgeSkipP01 = a[1] === 'on'; return [r, 'judge']; }
      if (a[0] === 'always') { r.judgeAlways = a.slice(1); return [r, 'judge']; }
      if (a[0] === 'rare') { r.judgeRare = a[1] === 'none' ? [] : a.slice(1); return [r, 'judge']; }
      return seatGuess(r, action, a);
    },
    model: seatGuess,
    reviewer: seatGuess,
    relnotes: seatGuess,
    heals: (r, action, a) => healsGuess(r, a),
    account: (r, action, a) => { r.account = a[0] || null; return [r, 'account']; },
    'review-account': (r, action, a) => { r.reviewAccount = a[0] || null; return [r, 'review-account']; },
    start: (r, action, a) => { if (a[0] === 'collaborator') { r.startCollaborator = a[1]; return [r, 'start-collaborator']; } r.start = a[0]; return [r, 'start']; },
    'dep-guard': (r, action, a) => { r.depGuard = a[0] === 'on'; return [r, 'dep-guard']; },
    'land-as': (r, action, a) => { r.landAs = a[0] === 'default' ? null : a[0]; return [r, 'land-as']; },
    'pr-merge': (r, action, a) => { r.prMerge = a[0] === 'default' ? null : a[0]; return [r, 'pr-merge']; },
    'push-check': (r, action, a) => { r.pushCheck = a[0] === 'default' ? null : a[0] === 'on'; return [r, 'push-check']; },
    'push-tests-on': (r, action, a) => { r.pushTestsOn = a[0] === 'actions' ? 'actions' : 'local'; return [r, 'push-tests-on']; },
    'push-ci': (r, action, a) => { r.pushCi = a[0] === 'default' ? null : a[0] === 'on'; return [r, 'push-ci']; },
    'card-checks': (...x) => window.DASH_GITHUB_RULES.guess(...x), 'deploy-checks': (...x) => window.DASH_GITHUB_RULES.guess(...x), 'push-checks': (...x) => window.DASH_GITHUB_RULES.guess(...x),
    onboarded: (r, action, a) => { r.onboarded = { at: new Date(Date.now()).toISOString(), rules: a.slice() }; return [r, ONB]; },
  };
  // The rules changed by a `rules` action (guessed), and the row of the first.
  function rulesGuess(r, a) {
    const k = a.length ? String(a[0]).split('=')[0] : '';
    r.rules = r.rules && typeof r.rules === 'object' ? r.rules : {};
    a.forEach((x) => {
      const [key, o] = String(x).split('=');
      if (['split', 'pick'].includes(key)) { r.rules[key] = o; return; }
      if (['healsdays', 'batchsize', 'followupdepth', 'reviewsmax', 'reviewsmin'].includes(key)) { r.rules[key] = Number(o); return; } // the days an entry of the Self-heals list may go unfixed and unseen; Batch card size; the follow-up depth cap; the most and least reviews per card
      if (key === 'cardusd' || key === 'issueusd' || key === 'dayusd') { r.rules[key] = o === 'off' ? 0 : Number(o); return; } // dollars; the record keeps off as 0
      if (key === 'pushbatchwhen') { r.rules[key] = /^\d+$/.test(o) ? Number(o) : o; return; } // a number of landings, or a UTC time HH:MM
      if (key === 'pushbatchtests' || key === 'teststep') { r.rules[key] = o; return; } // linked or all; on or solo
      if (key === 'quiet') { r.rules[key] = o === 'off' ? null : o; return; }
      if (!isArea(key)) { r.rules[key] = o === 'on'; return; }
      const never = list(r.rules.never).filter((y) => y !== key);
      r.rules.never = o === 'off' ? never.concat([key]) : never;
    });
    return [r, own(BATCH_WORDS, k) ? 'pushbatch' : isArea(k) ? 'never' : ['push', 'visible', 'lint', 'willcheck', 'failfast', 'teststeponly', 'testskip', 'teststep', 'pushbatch', 'testissues', 'foremanissues', 'followupissues', 'releaseissues', 'splitissues', 'flakyheld', 'split', 'pick', 'healsdays', 'batchsize', 'followupdepth', 'relnotes', 'docsweeps', 'harmbatch', 'healbatch', 'nightly', 'cardusd', 'issueusd', 'dayusd', 'reviewsmax', 'reviewsmin', 'minorstop', 'p3fix', 'quiet'].includes(k) ? k : 'build'];
  }
  // A setting as the record would hold it once the host takes it, and the row it is in; null for an action that is
  // not one setting (release, order, unpin...): those show when the host answers.
  function guessed(c, action, a) {
    const r = JSON.parse(JSON.stringify(c));
    return own(GUESS, action) ? GUESS[action](r, action, a) : null;
  }

  // The tab's line: what was asked or done, with Undo after a change easily undone (undo sends its opposite). Each of
  // the tab's panels (PANELS) has its own: the line shows in the panel the action came from (where, by default S.from:
  // the panel last clicked or typed in), so a panel folded away never holds what another panel's action said, and
  // the other panels' lines are emptied.
  // The setup (ONB) has its own line, in its footer, and the Undo bar (BAR) its own, under its line Last change here.
  const tabLine = (where = S.from) => (where === ONB ? (OB.box && OB.box.querySelector('.rules-note'))
    : where === BAR ? document.querySelector('#rules-undo-bar > .rules-note') : S.at.has(where) ? S.at.get(where).el.querySelector('.rules-note') : null);
  function answeredAt(r) {
    const at = Number(r.headers && typeof r.headers.get === 'function' ? r.headers.get('X-Answered-At') : NaN);
    return Number.isFinite(at) && at > 0 ? at * 1000 : null;
  }
  window.DASH_APP.answeredAt = answeredAt;
  // One action to the page's host, for the project named: {ok, said, rec, at}. at: when the page's host had the
  // answer (X-Answered-At: its clock, in whole seconds rounded up), in ms, or null. setup: an action of the Setup box,
  // sent with setup: true, which the host refuses when it changes a rule the record confirmed before (setup_rules(),
  // dashboard_server_base.py). Order first's release --plain, and its Undo's hold --released, are answered with two
  // lines (dashboard_server_handler.py): the host's line, which names the issues it released or held, as said, then the record.
  // undoes: an Undo step's change it undoes, its steps of settings (undoRun, panels/rules.js); moved: the host refused it
  // as another save changed that setting since (412).
  function post(action, args, repo, setup, undoes) {
    return S.ctx.post('control', Object.assign({ action, args, repo }, setup ? { setup: true } : {}, undoes ? { undoes } : {})).then((r) => window.DASH_APP.textOrStatus(r).then((t) => {
      const lined = (action === 'release' && ['--plain', '--benefit'].includes(list(args)[0])) || (action === 'now' && !['--undo', '--batch'].includes(list(args)[0])) || (action === 'hold' && list(args)[0] === '--released');
      const whole = String(t).trim(), two = lined && r.ok ? whole.split('\n') : [];
      const [said, body] = two.length === 2 ? two : [whole, whole];
      let rec;
      try { rec = JSON.parse(body); } catch { rec = null; }
      return { ok: r.ok, moved: r.status === 412, said: said || `the host answered ${r.status}`, rec: rec && typeof rec === 'object' && typeof rec.mode === 'string' ? rec : null,
        at: answeredAt(r) };
    }));
  }
  // undo: the one [action, args] that undoes this change; without one, it is read from the record shown before it is
  // sent (undoOf).
  const send = (action, args, done, undo) => {
    const u = undo || undoOf(ctl(), action, list(args));
    return run([[action, args]], words(action, args), done, u ? [u] : null);
  };
  // An Undo that would turn a Build choice off asks first, as the switch does: the Build choices steps turn off that
  // would skip queued issues, each [name, count]; none: [].
  function undoSkips(steps) {
    const r = ((ctl() || {}).rules) || {}, out = [];
    steps.forEach(([action, args]) => {
      if (action !== 'rules') return;
      list(args).forEach((x) => {
        const [k, o] = String(x).split('='), b = BUILDS.find(([key]) => key === k), n = b && o === 'off' && r[k] !== false ? wouldSkip(k) : 0;
        if (n > 0) out.push([b[1], n]);
      });
    });
    return out;
  }
  const undoLabel = (skips) => `Undo: skip ${skips.reduce((t, [, k]) => t + k, 0)}`;
  // go sends the undo steps, at once unless they would skip queued issues: then the first click arms it, says what it
  // would skip and gives an Undo naming the count, and only a second within ARM_MS sends. repo, the project the steps
  // go to: what they would skip is read from the project shown, so one meant for another project is not sent.
  function undoAsk(steps, go, repo = S.d.repo) {
    if (repo !== S.d.repo) { say(`Not done: that Undo is for ${repo}; pick it to undo the change there.`, () => undoAsk(steps, go, repo)); return Promise.resolve(false); }
    const skips = undoSkips(steps), key = `undo:${JSON.stringify(steps)}`;
    if (!skips.length || S.armed === key) { if (skips.length) S.armed = null; return go(); }
    arm(key);
    say(`${skips.map(([name, k]) => skipWords(name, k)).join(' ')} Click Undo again to turn ${skips.map(([name]) => name).join(', ')} off.`, () => undoAsk(steps, go, repo));
    const b = tabLine() && tabLine().querySelector('[data-act="undo"]');
    // Its mark holds the key: draw() takes it off once S.armed is another or none (the note is not drawn again).
    if (b) { b.textContent = undoLabel(skips); b.classList.add('board-danger'); b.dataset.armed = key; }
    return Promise.resolve(false);
  }
  let FB_LAST_GO = null;
  // A change that costs money or time ('spend') or cannot be undone ('final') acts on a second click within ARM_MS: the
  // first turns the button to `ask` (its consequence, for a final one). key names it apart from every other.
  function guarded(key, tier, text, ask, act, label, go) {
    const on = S.armed === key;
    const b = button(on ? ask : text, tier === 'final' ? 'btn-final' : 'btn-cost', act, on ? ask : label, () => {
      if (S.armed !== key) { arm(key); return; }
      S.armed = null;
      FB_LAST_GO = go;
      try { go(); } finally { FB_LAST_GO = null; }
    });
    b.dataset.guard = tier;
    b.setAttribute('aria-pressed', String(on));
    if (on) b.dataset.armed = '';
    return b;
  }
  function choice(text, act, label, on, fn) {
    const b = button(text, 'rules-tog', act, label, fn);
    b.setAttribute('aria-pressed', String(on));
    return b;
  }
  // The choices of one rule as one segmented control: the pressed one is the value in force.
  function seg(label, ...choices) {
    const box = S.ctx.h('span', 'rules-seg');
    box.setAttribute('role', 'group'); box.setAttribute('aria-label', label);
    box.append(...choices);
    return box;
  }
  // The Judge row's "May decline as a rare case": the valid levels in order, those the record c holds, and the
  // `control judge` argument list (`rare <levels>` or `rare none`). Shared with panels/rules.js's Undo.
  const RARE_LEVELS = ['P2', 'P3'];
  const rareLevels = (c) => RARE_LEVELS.filter((p) => list(c.judgeRare).includes(p));
  const rareArgs = (levels) => ['rare'].concat(levels.length ? levels : ['none']);
  // Only P2 and P3 can be declined. P0 and P1 stay visible as a reminder.
  // A click sends the levels whole (control judge rare), or none when it leaves no level.
  function judgeRare(c) {
    const h = S.ctx.h, rare = rareLevels(c), box = h('span', 'rules-list');
    const protectedLevels = ['P0', 'P1'].map((p) => {
      const b = choice(p, `judge-rare-${p}`, `${p} findings always stay`, false, null);
      b.disabled = true;
      return b;
    });
    box.append(h('span', 'board-from', 'May decline as a rare case'), S.ctx.chip('P0 and P1 always stay', 'quiet'),
      seg('May decline as a rare case', ...protectedLevels, ...RARE_LEVELS.map((p) => choice(p, `judge-rare-${p}`, `May decline a ${p} finding as a rare case: ${rare.includes(p) ? 'on' : 'off'}`,
        rare.includes(p), () => send('judge', rareArgs(RARE_LEVELS.filter((x) => (x === p) !== rare.includes(x))), null, ['judge', rareArgs(rare)])))));
    return box;
  }
  // The values a field offers to pick from (its list), or null when there is none to offer. Its id is <id>-<n>, new at
  // each call: the setup draws the Rules tab's rows again beside the tab's own, and a field takes the first list in
  // the page with its list's id, so a shared id gave the setup's field the tab's list (or the tab's field the setup's).
  let pickSeq = 0;
  function pickList(id, values) {
    if (!values.length) return null;
    const dl = S.ctx.h('datalist');
    dl.id = `${id}-${++pickSeq}`;
    values.forEach((v) => { const o = S.ctx.h('option'); o.value = v; dl.append(o); });
    return dl;
  }
  function stepper(label, value, onDown, onUp, canDown, canUp, h = S.ctx.h) {
    const box = h('span', 'board-stepper');
    const btn = (glyph, name, fn, ok, act) => {
      const b = h('button', 'tool', glyph);
      b.type = 'button'; b.setAttribute('aria-label', `${name} ${label}`); b.dataset.act = act; b.disabled = !ok;
      b.addEventListener('click', fn);
      return b;
    };
    box.append(btn('−', 'Lower', onDown, canDown, `${label}-down`), typeof value === 'string' ? h('span', 'board-value', value) : value, btn('+', 'Raise', onUp, canUp, `${label}-up`));
    return box;
  }
  // Fields with their own Save button only change the draft. Rule rows commit on Enter or change.
  function steppedField(h, field, label, max, step, commit) {
    const read = (input) => whole(input.value, max);
    const valid = (input) => {
      input.setCustomValidity(read(input) === null ? `Enter a whole number from 1 to ${max}.` : '');
      return input.reportValidity();
    };
    // The panel keeps controls across snapshots. Dispatch and report validity on the live field.
    const move = (by) => (event) => {
      const input = event.currentTarget.parentNode.querySelector('input');
      if (input.value && !valid(input)) return;
      input.value = String(Math.min(max, Math.max(1, Number(input.value) + by)));
      input.dispatchEvent(new window.Event('input', { bubbles: true }));
      if (commit) commit(read(input));
    };
    const box = stepper(label, field, move(-step), move(step), true, true, h);
    box.classList.add('rules-stepper');
    const sync = (input) => {
      input.setCustomValidity('');
      input.previousElementSibling.disabled = input.disabled || !input.value || read(input) === 1;
      input.nextElementSibling.disabled = input.disabled || read(input) === max;
    };
    field.addEventListener('input', (e) => sync(e.currentTarget));
    sync(field);
    if (commit) {
      // A click after typing steps from that text. Do not send a blur change ahead of the click.
      box.addEventListener('mousedown', (e) => { if (e.target.closest('button')) e.preventDefault(); });
      const save = (e) => { if (valid(e.currentTarget)) commit(read(e.currentTarget)); };
      field.addEventListener('change', save);
      field.addEventListener('keydown', (e) => {
        if (e.key === 'Enter') { e.preventDefault(); save(e); }
      });
    }
    return box;
  }
  const RULE_MAX = { healsdays: 3650, batchsize: 20, pushbatchwhen: 100 };
  function ruleNumber(key, label, value, put, max = RULE_MAX[key], step = 1) {
    const h = S.ctx.h, field = h('input', 'field');
    field.inputMode = 'numeric';
    field.dataset.act = `number-${key}`;
    field.setAttribute('aria-label', label);
    field.value = value === null ? '' : String(value);
    field.defaultValue = field.value;
    field.dataset.repo = S.d.repo;
    const active = document.activeElement;
    if (active?.dataset.act === field.dataset.act && active.dataset.repo === field.dataset.repo && active.defaultValue === field.defaultValue) field.value = active.value;
    return steppedField(h, field, label, max, step, (n) => { if (n !== value) put(n); });
  }
  // The keys of control-defaults.json each row (by its rule) sets, a key of the record's rules as rules.<key>. The
  // setup asks a row only when the record has one of its keys (an older engine's record lacks a newer rule). A row
  // that sets no such key (Lanes, whose keys a record has only once set; the pack's Foreman acts without asking and Split
  // limits; the machine's Reserved cores) names none. row() puts them on the row it draws, as its data-keys. Each key of
  // control-defaults.json is on a row the Rules tab draws or in the setup's NOT_ASKED (rules-setup.js), which its test
  // checks.
  const R = (...ks) => ks.map((k) => `rules.${k}`);
  const ROWKEYS = {
    build: R('P0', 'P1', 'P2', 'P3', 'followups'), never: R('never'), cap: ['cap'], lanes: [], quiet: R('quiet'), guard: ['guard'], guard5h: ['guard5h'],
    atonce: ['suiteAtOnce'], 'suite-mode': ['suiteMode'], 'fix-session': ['fixSession'], suite: ['suiteMachine'], p3fix: R('p3fix'), failfast: R('failfast'), teststep: R('teststep'),
    teststeponly: R('teststeponly'), testskip: R('testskip'), cores: [], builder: ['model'], reviewer: ['reviewer'],
    judge: ['judge', 'judgeOn', 'judgeSkipP01', 'judgeRare'], 'judge-always': ['judgeAlways'], account: ['account'],
    relnotes: ['relnotes', 'rules.relnotes'],
    'review-account': ['reviewAccount'], 'codex-guard': ['codexGuard', 'codexGuard5h'], start: ['start'], 'start-collaborator': ['startCollaborator'], 'start-outside': [], 'dep-guard': ['depGuard'],
    split: R('split'), pick: R('pick'), healsdays: R('healsdays'), batchsize: R('batchsize'), followupdepth: R('followupdepth'), docsweeps: R('docsweeps'), harmbatch: R('harmbatch'), healbatch: R('healbatch'), nightly: R('nightly'), cardusd: R('cardusd'), issueusd: R('issueusd'), dayusd: R('dayusd'),
    push: R('push'), 'land-as': ['landAs'], 'pr-merge': ['prMerge'], 'push-check': ['pushCheck'], 'push-tests-on': ['pushTestsOn'], 'push-ci': ['pushCi', 'pushChecks'],
    'card-checks': ['cardChecksWorkflow'], 'card-checks-paths': ['cardChecksPaths'], 'card-checks-wait': ['cardChecksWait'], 'card-checks-repair': ['cardChecksRepair'], 'deploy-checks': ['deployChecksWorkflow'],
    pushbatch: R('pushbatch', 'pushbatchwhen', 'pushbatchtests'), lint: R('lint'), willcheck: R('willcheck'), visible: R('visible'),
    testissues: R('testissues'), foremanissues: R('foremanissues'), followupissues: R('followupissues'),
    releaseissues: R('releaseissues'), splitissues: R('splitissues'), flakyheld: R('flakyheld'),
  };
  // Rows whose record keys exist only once set (control-defaults.json has none, so ROWKEYS leaves them out for
  // data-keys): Lanes, the three review rows (REVIEW_ROWS) and Build prompt. Shared by rules-presets.js and rules-setup.js.
  const REVIEW_ROWS = ['reviewsmax', 'reviewsmin', 'minorstop'];
  const ROWKEYS_EXTRA = Object.assign({ lanes: ['lanes', 'laneLend'], 'build-prompt': ['buildPrompt'] },
    Object.fromEntries(REVIEW_ROWS.map((k) => [k, R(k)])));
  // The search words of a row (by its rule) that its name, help and choices do not say: row() puts them on the row it
  // draws, as its data-find, and Search rules reads them (index(), rules-rows.js).
  const ROWFIND = {
    cardusd: 'budget dollars cost spend', issueusd: 'budget dollars cost spend', dayusd: 'budget dollars cost spend', guard: 'budget usage claude', guard5h: 'guard usage claude five hour',
    'land-as': 'PR github branch', 'pr-merge': 'PR github', push: 'github', 'push-check': 'tests', 'push-tests-on': 'github actions tests push', 'push-ci': 'github actions ci remote checks', 'card-checks': 'github actions ci workflow', 'deploy-checks': 'github actions staging workflow', 'card-checks-repair': 'github ci', pushbatch: 'github tests',
    builder: 'claude codex opencode', reviewer: 'claude codex opencode', judge: 'claude codex opencode', account: 'claude login', 'review-account': 'claude login',
    'heals-check-first': 'claude codex opencode antigravity self-heals', 'heals-check-second': 'claude codex opencode antigravity self-heals',
    'heals-fix-fixer': 'claude codex opencode antigravity self-heals', 'heals-fix-judge': 'claude codex opencode antigravity self-heals',
    'heals-fix-second': 'claude codex opencode antigravity self-heals',
    cap: 'parallel concurrency', quiet: 'schedule hours utc window pause overnight', flakyheld: 'flaky', testissues: 'github', foremanissues: 'github', followupissues: 'github', releaseissues: 'github', splitissues: 'github',
  };
  // Shared by project rules, the preset editor and the machine settings.
  // brief: what shows under the name, the start of what; its first sentence, unless it is given.
  window.DASH_APP.ruleKey = function (ctx, key, label, what, brief = ctx.text.firstRaw(what)) {
    const h = ctx.h, head = h('div', 'rules-key');
    head.append(label, h('span', 'rules-what', brief));
    if (brief.length < what.length) {
      const help = h('details', 'rule-help'), ask = h('summary');
      ask.append(h('span', null, '?'));
      ask.setAttribute('aria-label', `More about ${label.textContent}`);
      help.dataset.group = `help:${key}`;
      help.append(ask, ctx.text.fill(h('div', 'rule-explanation'), what.slice(brief.length), null, new Set(), 'notes'));
      head.append(help);
    }
    return head;
  };
  // One rule: its name and what it does, then its control.
  function row(key, name, what, ...kids) {
    const h = S.ctx.h, el = h('div', 'rules-row'), ctlBox = h('div', 'rules-ctl');
    el.dataset.rule = key;
    if (ROWKEYS[key] && ROWKEYS[key].length) el.dataset.keys = ROWKEYS[key].join(' ');
    if (ROWFIND[key]) el.dataset.find = ROWFIND[key];
    const head = window.DASH_APP.ruleKey(S.ctx, `${S.d.repo}:${key}`, h('span', 'board-label', name), what);
    ctlBox.append(...kids.filter(Boolean));
    if (S.refused && S.refused.row === key) {
      const no = h('p', 'rules-refused', `Not saved: ${S.refused.text}`);
      no.setAttribute('role', 'alert');
      ctlBox.append(no);
    }
    el.append(head, ctlBox);
    return el;
  }

  // ---- what a change would skip, before it is made ----
  const queued = () => list(S.d.queue);
  function wouldSkip(key) {
    return queued().filter((x) => {
      if (key === 'followups') return x.followup === true;
      if (/^P[0-3]$/.test(key)) return x.followup !== true && prio(x) === key;
      return list(x.areas).includes(key);
    }).length;
  }
  const skipWords = (name, k) => `Turning ${name} off would skip ${k} of the ${plural(queued().length, 'queued issue', 'queued issues')}.`;
  // The label the field holds (text: the Rules tab's field, else the Presets editor's), as it would be sent; null when
  // it is not one. never: the labels already never built.
  const fieldLabel = (text = S.area) => { const v = text.trim(), p = pre(); if (!v || p === null) return null; const n = v.startsWith(p) ? v.slice(p.length) : v; return AREA.test(n) ? p + n : null; };
  function areaWould(text = S.area, never = list(((ctl() || {}).rules || {}).never)) {
    const a = fieldLabel(text), k = a && !never.includes(a) ? wouldSkip(a) : 0;
    return k > 0 ? `Never building ${a} would skip ${k} of the ${plural(queued().length, 'queued issue', 'queued issues')}.` : '';
  }
  // Each with holds (the labels that hold it), you (the record holds it) and how Queue frees it: release (only you),
  // unlabel (labels, and perhaps you, and nothing else) or null (something else holds it too: not from here).
  function held() {
    const d = S.d, c = ctl();
    const by = new Map();
    list(d.open && d.open.held).forEach((x) => by.set(x.issue, x));
    list(d.held).forEach((x) => { if (!by.has(x.issue)) by.set(x.issue, Object.assign({ reasons: [{ kind: 'you' }] }, x)); });
    const mine = new Set(c ? list(c.held) : Array.from(by.values()).filter((x) => list(x.reasons).some((r) => r && r.kind === 'you')).map((x) => x.issue));
    const out = [];
    by.forEach((x) => {
      const others = list(x.reasons).filter((r) => r && r.kind !== 'you');
      const holds = others.filter((r) => r.kind === 'label' && typeof r.label === 'string').map((r) => r.label);
      // The control record also holds split umbrellas.
      const you = mine.has(x.issue) && !list(x.reasons).some((r) => r && (r.kind === 'split' || (r.kind === 'you' && r.split)));
      // A row moved here stays, shown as moved, until a snapshot shows the move (moveJudge).
      if (!you && !holds.length && !pendingMove(x.issue)) return;
      const rest = others.filter((r) => r.kind !== 'label');
      // A split umbrella (its held entry's umbrella: its slices, or sliceCards: its slices that are cards with no GitHub
      // issue, whose umbrella is []) is never picked: the engine never drops its hold on a release (splitrefuse), so it has no
      // Queue here either (as on the Board's Held column, splitHold).
      const umbrella = list(x.umbrella).some((n) => num(n) !== null) || list(x.sliceCards).some((c) => c && typeof c.card === 'string');
      const how = umbrella ? null : holds.length ? (rest.length ? null : 'unlabel') : 'release';
      out.push(Object.assign({}, x, { holds, you, how, rest }));
    });
    // Within a group: the higher priority first, then the newer issue.
    return out.sort((a, b) => (prio(a) < prio(b) ? -1 : prio(a) > prio(b) ? 1 : (num(b.issue) || 0) - (num(a.issue) || 0)));
  }
  // A two-click control: n is the issue of a Queue that removes a label, or `rule-<key>` for a Build choice.
  function arm(n) {
    S.armed = n; draw();
    if (S.unarm) window.clearTimeout(S.unarm);
    S.unarm = window.setTimeout(() => { if (S.armed === n) { S.armed = null; draw(); } }, ARM_MS);
  }
  // Where new issues start, by who opened them (openedby, lib/paths.sh). Your new issues start in: Queue or Held (start;
  // a follow-up is queued, unless the filing mark holds it: lib/control.sh adopted()). Collaborators' issues start in:
  // Queue or Held (startCollaborator, `control start collaborator queue|held`; drawn disabled, "needs a newer
  // Conveyor", for a record without it). Outside issues: always Held, one pressed part that does nothing.
  function rulesStart(el, c) {
    const h = S.ctx.h, start = c.start === 'held' ? 'held' : 'queue';
    el.append(row('start', ...ROWCOPY.start,
      seg(ROWCOPY.start[0], choice('Queue', 'start-queue', 'Your new issues start in the Queue', start === 'queue', () => { if (start !== 'queue') send('start', ['queue'], null, ['start', ['held']]); }),
        choice('Held', 'start-held', 'Your new issues start in Held', start === 'held', () => { if (start !== 'held') send('start', ['held'], null, ['start', ['queue']]); }))));
    const known = c.startCollaborator === 'queue' || c.startCollaborator === 'held', co = c.startCollaborator === 'queue' ? 'queue' : 'held';
    const cq = choice('Queue', 'start-collaborator-queue', "Collaborators' issues start in the Queue", known && co === 'queue', () => { if (co !== 'queue') send('start', ['collaborator', 'queue'], null, ['start', ['collaborator', 'held']]); });
    const ch = choice('Held', 'start-collaborator-held', "Collaborators' issues start in Held", known && co === 'held', () => { if (co !== 'held') send('start', ['collaborator', 'held'], null, ['start', ['collaborator', 'queue']]); });
    cq.disabled = ch.disabled = !known;
    el.append(row('start-collaborator', "Collaborators' issues start in", 'An issue that a collaborator or a member of the organization opens.',
      seg("Collaborators' issues start in", cq, ch), known ? null : h('span', 'board-from', 'needs a newer Conveyor')));
    const always = h('button', 'rules-tog', 'Held');
    always.type = 'button'; always.dataset.act = 'start-outside-held';
    always.setAttribute('aria-pressed', 'true'); always.setAttribute('aria-disabled', 'true');
    always.setAttribute('aria-label', 'Outside issues start in Held, always');
    el.append(row('start-outside', 'Outside issues', 'An issue that someone outside the project opens always starts held. Read it in Needs you, then queue it.',
      seg('Outside issues', always)));
  }
  // Self-heals expiry: the days an entry of the Self-heals list may go unfixed, unfiled and unseen before it leaves the list
  // (the record's rules.healsdays, 1 to 3650): 7, 14, 30, 60 and 90 days, and the days in force when they are another (set
  // with the command), the days in force pressed. Clicking them sends nothing. A record without it is drawn disabled and
  // is sent none. Undo sends the days it had (undoOf). Under it, Auto-file docs sweeps (the record's rules.docsweeps):
  // On, the loop files a docs sweep card for an area of the Docs list (healssweep(), lib/heals.sh); Off, the default,
  // leaves that to File docs sweep card. A record without the rule is drawn disabled and is sent neither choice. Under
  // that, Batch card size (the record's rules.batchsize, 1 to 20; healsbatchmax(), lib/heals.sh), drawn as Self-heals
  // expiry: 1, 3, 5 and 10 entries, and the number in force when it is another. Under that, Auto-file harm batches (the
  // record's rules.harmbatch), drawn as Auto-file docs sweeps: On, the loop files a harm batch card for an
  // area of the Self-heals list with parked harm entries (healsharmbatch(), lib/healsharmbatch.sh); Off, the default, files none.
  // Under that, Auto-file self-heals batches (the record's rules.healbatch), drawn the same way: On, the loop files a
  // Self-heals batch card for an area with self-heals entries that are not harm entries (healsselfbatch(), lib/healsselfbatch.sh).
  // Both batch rows say the Batch card size in force (batchSize, panels/rules.js) as the most entries of their card.
  // Follow-up depth: the follow-up depth cap (the record's rules.followupdepth, 1 to 5; fudepthcap(), lib/paths.sh):
  // the card of an issue at that depth files no deeper follow-up. Buttons 1 to 5, the cap in force pressed; clicking it
  // sends nothing. A record without the rule (an older engine) is drawn at 3, the engine's default, disabled, and is
  // sent none. Undo sends the cap it had (undoOf).
  function rulesFollowupDepth(el, r) {
    const d = num(r.followupdepth), known = Number.isInteger(d) && d >= 1 && d <= 5, now = known ? d : 3;
    const name = 'Follow-up depth';
    el.append(row('followupdepth', name, 'levels of follow-up an issue can have: the card of a follow-up at this level files no new follow-up',
      seg(name, ...[1, 2, 3, 4, 5].map((n) => {
        const b = choice(String(n), `followupdepth-${n}`, `${name}: ${n}`, now === n, () => { if (known && d !== n) send('rules', [`followupdepth=${n}`]); });
        b.disabled = !known;
        return b;
      })), known ? null : S.ctx.h('span', 'board-from', 'needs a newer Conveyor')));
  }
  function rulesHeals(el, r) {
    const days = num(r.healsdays), known = days !== null;
    const all = [7, 14, 30, 60, 90].concat(known && ![7, 14, 30, 60, 90].includes(days) ? [days] : []).sort((a, b) => a - b);
    const name = 'Self-heals expiry';
    el.append(row('healsdays', name, 'days an entry of the Self-heals list can go unfixed and unseen before it leaves the list. A Real bug, or a parked cleanup entry that waits for a harm batch, does not expire',
      known ? ruleNumber('healsdays', name, days, (n) => send('rules', [`healsdays=${n}`])) : null,
      seg(name, ...all.map((n) => {
        const b = choice(`${n} days`, `healsdays-${n}`, `${name}: ${n} days`, days === n, () => { if (known && days !== n) send('rules', [`healsdays=${n}`]); });
        b.disabled = !known;
        return b;
      })), known ? null : S.ctx.h('span', 'board-from', 'needs a newer Conveyor')));
    const sw = 'Auto-file docs sweeps', swOn = r.docsweeps === true, swKnown = typeof r.docsweeps === 'boolean';
    const wOn = choice('On', 'docsweeps-on', `${sw}: on`, swOn, () => { if (swKnown && !swOn) send('rules', ['docsweeps=on']); });
    const wOff = choice('Off', 'docsweeps-off', `${sw}: off`, swKnown && !swOn, () => { if (swOn) send('rules', ['docsweeps=off']); });
    wOn.disabled = wOff.disabled = !swKnown;
    const swLine = !swKnown ? S.ctx.h('span', 'board-from', 'needs a newer Conveyor')
      : swOn ? null : S.ctx.h('span', 'board-from rules-off', 'off: the loop files none, and File docs sweep card on the Self-heals tab still files one');
    el.append(row('docsweeps', sw, 'the loop files docs sweep cards for each area of the Docs list with an open entry and no open sweep card, at most one sweep a day for each area',
      seg(sw, wOn, wOff), swLine));
    const size = num(r.batchsize), sizeKnown = size !== null, upTo = batchSize(r);
    const sizes = BATCH_SIZES.concat(sizeKnown && !BATCH_SIZES.includes(size) ? [size] : []).sort((a, b) => a - b);
    const [bs, bsWhat] = ROWCOPY.batchsize;
    el.append(row('batchsize', bs, bsWhat,
      sizeKnown ? ruleNumber('batchsize', bs, size, (n) => send('rules', [`batchsize=${n}`])) : null,
      seg(bs, ...sizes.map((n) => {
        const b = choice(batchEntries(n), `batchsize-${n}`, `${bs}: ${batchEntries(n)}`, size === n, () => { if (sizeKnown && size !== n) send('rules', [`batchsize=${n}`]); });
        b.disabled = !sizeKnown;
        return b;
      })), sizeKnown ? null : S.ctx.h('span', 'board-from', 'needs a newer Conveyor')));
    const [hb, hbWhat] = ROWCOPY.harmbatch, hbOn = r.harmbatch === true, hbKnown = typeof r.harmbatch === 'boolean';
    const hOn = choice('On', 'harmbatch-on', `${hb}: on`, hbOn, () => { if (hbKnown && !hbOn) send('rules', ['harmbatch=on'], null, ['rules', ['harmbatch=off']]); });
    const hOff = choice('Off', 'harmbatch-off', `${hb}: off`, hbKnown && !hbOn, () => { if (hbOn) send('rules', ['harmbatch=off'], null, ['rules', ['harmbatch=on']]); });
    hOn.disabled = hOff.disabled = !hbKnown;
    const hbLine = !hbKnown ? S.ctx.h('span', 'board-from', 'needs a newer Conveyor')
      : hbOn ? null : S.ctx.h('span', 'board-from rules-off', 'off: the loop files none, and Batch fix on the Self-heals tab still files one');
    el.append(row('harmbatch', hb, hbWhat(upTo),
      seg(hb, hOn, hOff), hbLine));
    const [sb, sbWhat] = ROWCOPY.healbatch, sbOn = r.healbatch === true, sbKnown = typeof r.healbatch === 'boolean';
    const sOn = choice('On', 'healbatch-on', `${sb}: on`, sbOn, () => { if (sbKnown && !sbOn) send('rules', ['healbatch=on'], null, ['rules', ['healbatch=off']]); });
    const sOff = choice('Off', 'healbatch-off', `${sb}: off`, sbKnown && !sbOn, () => { if (sbOn) send('rules', ['healbatch=off'], null, ['rules', ['healbatch=on']]); });
    sOn.disabled = sOff.disabled = !sbKnown;
    const sbLine = !sbKnown ? S.ctx.h('span', 'board-from', 'needs a newer Conveyor')
      : sbOn ? null : S.ctx.h('span', 'board-from rules-off', 'off: the loop files none, and Batch fix on the Self-heals tab still files one');
    el.append(row('healbatch', sb, sbWhat(upTo),
      seg(sb, sOn, sOff), sbLine));
  }
  // Self-heals: five individual rule rows (HEALS, parts/board-seats.js) using modelCtl() (parts/rules-rows.js),
  // matching Builder, Reviewer and Judge with CLI → Model → Effort menus, >50-model search, Other…, Antigravity
  // per-model efforts, Unsaved / Save / Cancel / In force, and Undo.
  function rulesHealsModels(el, d, modelCtl) {
    const h = S.ctx.h, ms = d.modelSettings;
    HEALS.forEach(([step, label, seat, rowKey, what]) => {
      const s = ms && typeof ms === 'object' ? ms[seat] : null;
      el.append(row(rowKey, label, what,
        s ? modelCtl(label, rowKey, s, { action: 'heals', step, defaults: d.healsModels })
          : h('span', 'board-from', 'The build machine names no models yet.')));
    });
  }
  // The dollar limits of a card, of an issue and of the project's day (the record's rules.cardusd, rules.issueusd and
  // rules.dayusd, 0 for off): Off and the row's presets, the limit in force when it is another (set with the command or
  // here), and Other. Other opens a field and Set in the row; Set sends a whole number of dollars from 1 to 100000, as
  // the host and `control rules` take it, and for any other value sends nothing and says the range. The field and its
  // text stay open across snapshots (USD_OTHER, by project and row) until a value is sent, or a preset or Off is clicked;
  // typed text marks the field a draft (data-draft), so the setup waits for it (onbDrafted). A record without a limit
  // gets no row for it.
  const USD_RANGE = 'a whole number of dollars from 1 to 100000';
  // A dollar limit typed: the whole number of dollars from 1 to 100000 it says, or null for any other text. The All
  // projects panel (panels/machine.js) checks its limit with it too (DASH_APP.usd, below).
  const whole = (t, max) => { const v = String(t).trim(); return /^[1-9]\d*$/.test(v) && Number(v) <= max ? Number(v) : null; };
  const USD_MAX = 100000;
  const usdWhole = (t) => whole(t, USD_MAX);
  const usdStepper = (h, field, name, step) => steppedField(h, field, name, USD_MAX, step);
  window.DASH_APP.usd = { whole: usdWhole, range: USD_RANGE, stepper: usdStepper };
  const USD_OTHER = new Map();  // by '<repo>|<row key>': {text: the field's text, bad: Set refused it}
  // Closes the Other of the Rules tab's dollar row key, as its preset or Off does: for the setup, which takes a click on
  // the pressed choice before the row's own click does (panels/rules.js). Whether one was open.
  const usdShut = (key) => USD_OTHER.delete(`${S.d.repo}|${key}`);
  const USD_STEPS = [5, 10, 20, 50, 100];  // the presets of the card and issue rows, here and in the Presets editor (rules-presets.js)
  const USD_ROWS = [['cardusd', 'Card dollar limit', 'dollars one card can spend before it stops with its work kept', USD_STEPS],
    ['issueusd', 'Issue dollar limit', 'dollars all cards of one issue can spend before the next card stops', USD_STEPS],
    ['dayusd', 'Project daily dollar limit', 'dollars this project can spend in a day across all of Conveyor\'s costs (cards, Foreman, lanes, plans, self-heals, research reviews, compare readings and test actions); at 90% no new card starts', [50, 100, 200, 500, 1000]]];
  // The controls of the dollar limit key, usd pressed (null: none), its Other open by id: [the choices, then with Other
  // open its field and Set and the note]. put(n) sends or sets n (0: off), and gives back (or resolves to) whether it
  // was taken: Set closes Other only then. drafts: where Other is kept open, by id (the Presets editor's own, so its
  // Other closes with the draft).
  function usdCtl(key, usd, id, put, drafts = USD_OTHER) {
    const h = S.ctx.h, [, name, , presets] = USD_ROWS.find(([k]) => k === key), all = [...presets], open = drafts.get(id) || null;
    if (usd && !all.includes(usd)) all.push(usd);
    const edit = () => { if (!open) { drafts.set(id, { text: '', bad: false }); draw(); } };
    const select = (n) => () => {
      if (drafts.delete(id)) draw();
      if (usd !== n) put(n);
    };
    const toggle = seg(name,
      choice('On', `usd-on-${key}`, `${name}: on`, !!usd, () => { if (!usd) edit(); }),
      choice('Off', `${key}-0`, `${name}: off`, usd === 0, select(0)));
    const choices = seg(name, ...all.sort((a, b) => a - b).map((n) =>
      choice(`$${n}`, `${key}-${n}`, `${name}: $${n}`, usd === n, select(n))),
    choice('Other', `usd-other-${key}`, `${name}: other`, !!open, edit));
    const step = key === 'dayusd' ? 10 : 5;
    if (!open) return [toggle, ruleNumber(key, name, usd || null, put, USD_MAX, step), choices];
    const form = h('span', 'rules-add rules-usd-other');
    const field = h('input', 'field rules-field');
    field.type = 'text'; field.inputMode = 'numeric'; field.placeholder = '1 to 100000'; field.value = open.text;
    field.dataset.act = `usd-field-${key}`; field.setAttribute('aria-label', `${name} in whole dollars`);
    const note = h('p', 'rules-would', open.bad ? USD_RANGE : '');
    note.dataset.would = key; note.setAttribute('aria-live', 'polite');
    const drafted = () => { form.dataset.draft = String(open.text.trim() !== ''); };
    drafted();
    field.addEventListener('input', () => { open.text = field.value; open.bad = false; note.textContent = ''; drafted(); });
    const set = () => {
      const v = field.value.trim();
      if (usdWhole(v) === null) { open.bad = true; note.textContent = USD_RANGE; return; }
      Promise.resolve(put(Number(v))).then((ok) => { if (ok && drafts.get(id) === open) { drafts.delete(id); draw(); } });
    };
    field.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); set(); } });
    form.append(usdStepper(h, field, name, step), button('Set', 'btn-quiet', `usd-set-${key}`, `Set the ${name.toLowerCase()}`, set));
    return [toggle, form, choices, note];
  }
  function rulesDollars(el, r) {
    USD_ROWS.forEach(([key, name, what]) => {
      const usd = num(r[key]);
      if (usd === null) return;
      el.append(row(key, name, what, ...usdCtl(key, usd, `${S.d.repo}|${key}`, (n) => send('rules', [`${key}=${n || 'off'}`]))));
    });
  }
  // The five limits of Split large issues (the pack's split.doneWhen, split.files, split.areas, split.chars and
  // split.partFiles, as splitShown has them: {n, from, default}), a row each under its switch, whatever the rule's
  // setting: with the rule On or Shadow, an issue that reaches one of the first four goes to the Judge (Off checks no
  // issue: splitcheck(), lib/slices.sh); partFiles only tells the Judge how many files a slice may change. Each
  // label but the first starts with the rule's name, and the first is "Split an issue at this many Done-when items"; each
  // row has the rule's name as its search words (data-find), so a search for Split large issues finds the five rows too (index()). The field shows the limit in force, and the row says whether the pack sets it or the default counts;
  // a limit the pack sets has Use default. A click sends `split-limits <limit>=<n>` (Use default: <limit>=default), its
  // Undo the value it replaced. A snapshot with no packSplit (an older engine) shows none, and one with no partFiles
  // the first four.
  const toJudge = (what) => `with the rule On or Shadow, an issue with this many ${what} or more goes to the Judge`;
  const SPLIT_LIMITS = [['doneWhen', 'Done-when items', toJudge('Done-when items')], ['files', 'Files named', toJudge('file paths')],
    ['areas', 'Areas named', toJudge('areas')], ['chars', 'Characters', toJudge('characters in its title and body')],
    ['partFiles', 'Files per slice', 'the Judge is told to keep each slice to this many files, tests included and documentation (*.md) left out']];
  function rulesSplitLimits(el) {
    const ps = splitShown(), h = S.ctx.h;
    if (!ps) return;
    SPLIT_LIMITS.forEach(([k, name, what]) => {
      const x = ps[k] && typeof ps[k] === 'object' ? ps[k] : null, n = x && num(x.n), dflt = !!x && x.from === 'default';
      if (!x || (n === null && !dflt)) return;
      const was = dflt ? `${k}=default` : `${k}=${n}`, label = k === 'doneWhen' ? 'Split an issue at this many Done-when items' : `Split large issues: ${name}`;
      const to = (v) => () => { if (v !== was) send('split-limits', [v], null, ['split-limits', [was]]); };
      const line = row(`split-${k.toLowerCase()}`, label, what,
        ruleNumber(`split-${k}`, label, n, (m) => to(`${k}=${m}`)(), 999999999, k === 'chars' ? 1000 : 1),
        h('span', 'board-from', dflt ? 'default' : 'set in the project files (.conveyor)'),
        dflt ? null : button('Use default', 'btn-quiet', `split-${k}-default`, `${label}: use the default`, to(`${k}=default`)));
      line.dataset.find = 'Split large issues';
      el.append(line);
    });
  }
  // ---- shared inline action feedback helper for Rules (ACT_FEEDBACK, parts/act-feedback.js) ----
  const FB_ACTIVE = new Map();  // key -> { find(root), repo, where }
  const escAttr = (v) => String(v).replace(/\\/g, '\\\\').replace(/"/g, '\\"');
  const FB_VERBS = [
    [/^(preset-apply|preset-change-)/, ['Applying', 'Applied']],
    [/^preset-putback/, ['Restoring', 'Restored']],
    [/^preset-delete/, ['Deleting', 'Deleted']],
    [/^preset-export/, ['Exporting', 'Exported']],
    [/^preset-import/, ['Importing', 'Imported']],
    [/^(area-off|judge-kind-add|dep-add|lanes-add)$/, ['Adding', 'Added']],
    [/^(area-on|judge-kind-remove|dep-remove|price-remove|price-fast-remove|price-unalias|price-oc-unalias|price-machine)$/, ['Removing', 'Removed']],
    [/^(cap-off|split-.*-default|price-reset|price-fast-reset|price-oc-back)$/, ['Resetting', 'Reset']],
    [/^quiet-off$/, ['Turning off', 'Turned off']],
    [/^force$/, ['Queueing', 'Queued']],
    [/^suite-check$/, ['Checking', 'Checked']],
    [/^suite-use-local$/, ['Switching', 'Switched']],
    [/^spine-save$/, ['Saving', 'Saved']],
    [/^(.*-save|quiet-save|price-save|price-add-save|pick-save|preset-save.*|suite-ssh-use|usd-set-.*|reviewsm(ax|in)-set|price-this|preset-overwrite)$/, ['Saving', 'Saved']],
  ];
  function fbVerbs(act, text) {
    if (act === 'onboard-next') return String(text || '').trim() === 'Finish' ? ['Finishing', 'Finished'] : ['Saving', 'Saved'];
    const hit = FB_VERBS.find(([re]) => re.test(act));
    return hit ? hit[1] : ['Saving', 'Saved'];
  }
  function fbCapture(e) {
    const t = e && e.target;
    if (!t || typeof t.closest !== 'function') return;
    if (e.type === 'keydown' && e.key !== 'Enter') return;
    S.fbTarget = t;
  }
  function fbScope(el, where) {
    const parts = [where];
    const find = (sel, attr) => {
      const n = el.closest(sel);
      return n ? [n, n.dataset[attr]] : null;
    };
    const row = find('.rules-row[data-rule]', 'rule');
    const seat = find('.rules-price-seat[data-seat]', 'seat');
    const model = find('[data-model]', 'model');
    const preCard = find('.pre-card[data-preset]', 'preset');
    const preDetail = find('.pre-detail[data-preset]', 'preset');
    const preset = preCard || preDetail || find('[data-preset]', 'preset');
    const presetSel = preCard ? '.pre-card' : preDetail ? '.pre-detail' : '';
    const issue = find('[data-issue]', 'issue');
    const mrepo = find('tr[data-repo]', 'repo');
    const filters = [];
    let rootEl = null;
    if (row && row[1]) { parts.push(`rule:${row[1]}`); filters.push(`[data-rule="${escAttr(row[1])}"]`); rootEl = row[0]; }
    if (seat && seat[1]) { parts.push(`seat:${seat[1]}`); filters.push(`.rules-price-seat[data-seat="${escAttr(seat[1])}"]`); rootEl = seat[0]; }
    if (model && model[1]) { parts.push(`model:${model[1]}`); filters.push(`[data-model="${escAttr(model[1])}"]`); rootEl = model[0]; }
    if (preset && preset[1]) { parts.push(`preset:${preset[1]}${presetSel ? `:${presetSel.slice(1)}` : ''}`); filters.push(`${presetSel}[data-preset="${escAttr(preset[1])}"]`); rootEl = preset[0]; }
    if (issue && issue[1]) { parts.push(`issue:${issue[1]}`); filters.push(`[data-issue="${escAttr(issue[1])}"]`); rootEl = issue[0]; }
    if (mrepo && mrepo[1]) { parts.push(`mrepo:${mrepo[1]}`); filters.push(`tr[data-repo="${escAttr(mrepo[1])}"]`); rootEl = mrepo[0]; }
    return {
      key: parts.join(':'),
      rootEl,
      rootOf: (root) => {
        let cur = root;
        for (const f of filters) {
          const next = cur && cur.matches?.(f) ? cur : cur && cur.querySelector ? cur.querySelector(f) : null;
          if (!next) return null;
          cur = next;
        }
        return cur;
      },
    };
  }
  function fbMeta(raw, repo, where) {
    if (!raw || typeof raw.closest !== 'function' || !repo) return null;
    if (raw.closest('.rules-note [data-act="undo"], .rules-last [data-act="undo"], [data-act="preset-undo"], [data-act="undo-bar"]')) return null;
    if (raw.closest('.lanes') && (raw.classList?.contains('lanes-grid') || raw.closest('.lanes-tok, .lanes-lane'))) {
      const rEl = raw.closest('.rules-row[data-rule]');
      const rk = rEl ? rEl.dataset.rule : 'lanes';
      const grid = raw.closest('.lanes').querySelector('.lanes-grid');
      if (!grid) return null;
      return {
        el: grid,
        key: `rules:${repo}:${where}:rule:${rk}:lanes-grid`,
        inline: true, running: 'Saving', done: 'Saved',
        find: (root) => root.querySelector(`.rules-row[data-rule="${escAttr(rk)}"] .lanes-grid`),
      };
    }
    const segEl = raw.closest('.rules-seg');
    if (segEl) {
      const lbl = segEl.getAttribute('aria-label') || '', sc = fbScope(segEl, where);
      const sel = `.rules-seg${lbl ? `[aria-label="${escAttr(lbl)}"]` : ''}`;
      const segs = sc.rootEl ? Array.from(sc.rootEl.querySelectorAll(sel)) : [];
      const idx = Math.max(0, segs.indexOf(segEl));
      return {
        el: segEl,
        key: `rules:${repo}:${sc.key}:seg:${lbl}${idx ? `:${idx}` : ''}`,
        inline: true, running: 'Saving', done: 'Saved',
        find: (root) => {
          const host = sc.rootOf(root);
          return host ? host.querySelectorAll(sel)[idx] || null : null;
        },
      };
    }
    const stepEl = raw.closest('.board-stepper');
    if (stepEl) {
      const sc = fbScope(stepEl, where), bAct = stepEl.querySelector('button[data-act]')?.dataset.act || '';
      return {
        el: stepEl,
        key: `rules:${repo}:${sc.key}:stepper:${bAct}`,
        inline: true, running: 'Saving', done: 'Saved',
        find: (root) => {
          const host = sc.rootOf(root);
          if (!host) return null;
          const all = Array.from(host.querySelectorAll('.board-stepper'));
          return bAct ? all.find((x) => x.querySelector(`button[data-act="${escAttr(bAct)}"]`)) || null : all[0] || null;
        },
      };
    }
    const selEl = raw.closest('select');
    if (selEl) {
      const act = selEl.dataset.act || '', sc = fbScope(selEl, where);
      return {
        el: selEl,
        key: `rules:${repo}:${sc.key}:select:${act}`,
        inline: true, running: 'Saving', done: 'Saved',
        find: (root) => {
          const host = sc.rootOf(root);
          return host && host.querySelector(act ? `select[data-act="${escAttr(act)}"]` : 'select');
        },
      };
    }
    let btn = raw.closest('button');
    if (!btn && raw.matches?.('input')) {
      const add = raw.closest('.rules-add');
      if (add) btn = add.querySelector('button[data-act]:not([data-act*="zone"])');
    }
    if (!btn || !btn.dataset.act) return null;
    const act = btn.dataset.act, sc = fbScope(btn, where);
    const byLabel = /^(area-on|judge-kind-remove|dep-remove)$/.test(act) ? (btn.getAttribute('aria-label') || '') : '';
    const [running, done] = fbVerbs(act, btn.textContent);
    return {
      el: btn,
      key: `rules:${repo}:${sc.key}:btn:${act}${byLabel ? `:${byLabel}` : ''}`,
      inline: act === 'onboard-next', running, done,
      find: (root) => {
        const host = sc.rootOf(root);
        if (!host) return null;
        const q = `button[data-act="${escAttr(act)}"]${byLabel ? `[aria-label="${escAttr(byLabel)}"]` : ''}`;
        return host.querySelector(q);
      },
    };
  }
  const fbPage = (where) => (where === 'rules-presets' ? 'Presets' : where === 'rules-prices' ? 'Model prices' : where === 'rules-issues' ? 'All Open Issues' : where === 'rules-produce' ? 'Queue forecast' : 'Rules');
  const fbDest = () => (typeof document !== 'undefined' && document.documentElement?.dataset?.ctDest) || 'rules';
  function fbStart(repo, where, raw) {
    const af = typeof window !== 'undefined' ? window.ACT_FEEDBACK : null;
    const viewRepo = S.d?.repo;
    if (!af || !raw || !viewRepo) return null;
    if (repo !== viewRepo && !(where === 'rules-presets' && raw.closest?.('tr[data-repo]')?.dataset.repo === repo)) return null;
    const meta = fbMeta(raw, viewRepo, where);
    if (!meta || !meta.el) return null;
    meta.el.dataset.focus = meta.key;
    FB_ACTIVE.set(meta.key, { find: meta.find, repo: viewRepo, where });
    const retryGo = FB_LAST_GO;
    const onRetry = retryGo ? () => {
      FB_LAST_GO = retryGo;
      try { return retryGo(); } finally { FB_LAST_GO = null; }
    } : null;
    const ctrl = af.start({
      key: meta.key, focus: meta.key, btn: meta.el, inline: meta.inline,
      repo: viewRepo, page: fbPage(where), dest: fbDest(), sub: '',
      running: meta.running, done: meta.done, onRetry, onDraw: () => draw(),
    });
    if (!ctrl) { FB_ACTIVE.delete(meta.key); return null; }
    return { ...ctrl, key: meta.key, inline: meta.inline };
  }
  function fbDirect(btn, key, repo, where, running, done, onRetry, onDraw) {
    const af = typeof window !== 'undefined' ? window.ACT_FEEDBACK : null;
    if (!af) return null;
    const live = btn && btn.isConnected ? btn : null;
    if (live) live.dataset.focus = key;
    return af.start({
      key, focus: key, btn: live, inline: false, repo, page: fbPage(where), dest: fbDest(), sub: '',
      running, done, onRetry: onRetry || null, onDraw: onDraw || (() => draw()),
    });
  }
  function fbPrune() {
    const af = typeof window !== 'undefined' ? window.ACT_FEEDBACK : null;
    if (!af) { FB_ACTIVE.clear(); return; }
    for (const k of Array.from(FB_ACTIVE.keys())) if (!af.isActive(k)) FB_ACTIVE.delete(k);
  }
  function fbStamp(root, repo, where) {
    if (!root || !repo) return;
    fbPrune();
    for (const [key, info] of FB_ACTIVE) {
      if (info.repo !== repo || (where && info.where !== where)) continue;
      const el = info.find(root);
      if (el) el.dataset.focus = key;
    }
  }
  function fbSync(root, repo, where) {
    if (!root) return;
    fbStamp(root, repo, where);
    window.ACT_FEEDBACK?.sync?.(root);
  }
  function fbClearMatch(repo, pred) {
    const af = typeof window !== 'undefined' ? window.ACT_FEEDBACK : null;
    if (!af) { return false; }
    let cleared = false;
    for (const [key, info] of Array.from(FB_ACTIVE)) {
      if (info.repo === repo && pred(key)) { af.clear(key); FB_ACTIVE.delete(key); cleared = true; }
    }
    return cleared;
  }

  window.DASH_APP.part('rules-moves', function (shared) {
    ({ AREA, STANDING, ROWCOPY, batchSize, BATCH_SIZES, batchEntries, ARM_MS, BUILDS, S, ONB, BAR, OB, num, list, ctl, plural, prio, pre, isArea,
      PRMERGE, undoOf, say, run, button, priceWords, splitShown, draw, HEALS } = shared);
    // The change's words name each row by its one name (ROWCOPY, panels/rules.js).
    ['willcheck', 'p3fix', 'batchsize', 'harmbatch', 'healbatch'].forEach((k) => { RULE_WORDS[k] = ROWCOPY[k][0]; });
    return { MOVES, moveOf, moveMark, readOf, moveJudge, moveNote, words, keptPhrase, keptWhat, guessed, tabLine, post, send, undoSkips,
      undoLabel, undoAsk, guarded, choice, seg, rareLevels, rareArgs, judgeRare, pickList, stepper, ROWKEYS, REVIEW_ROWS, ROWKEYS_EXTRA, row, wouldSkip, skipWords, fieldLabel, areaWould,
      held, arm, rulesStart, rulesFollowupDepth, rulesHeals, rulesHealsModels, rulesDollars, rulesSplitLimits, ruleNumber, RULE_MAX, usdCtl, usdShut, text, suiteDefault,
      fbCapture, fbStart, fbDirect, fbStamp, fbSync, fbClearMatch };
  });
})();
