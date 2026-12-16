// SPDX-License-Identifier: Apache-2.0
// The Rules part (the owner chose R1's rules and their effect). Its one part is drawn as the panels of PANELS: Presets,
// Rules and Model prices on the Rules tab, each thing set once; All open issues and Queue forecast on
// the Overview, each at its place there (order).
// Rules (the owner chose mockup B, indexed settings, #861): under the head, a search box and an index of seven groups (SETS) as pills, the group picked under them, each in parts (cards) under a heading
// of their own; with search text, every rule that matches, by group (index()). One row a rule, each with what it does and its control; a choice of two or more is one segmented control (seg). The
// rows, each in the group and part SETS gives it: the Reviews part's Most and Least reviews per card, Minor findings end the reviews, Why the last 50 cards stopped reviewing; the Card seats part's Builder, then Build prompt (Full or Lean) and Fix session (Resume or Fresh) (parts/rules-suite.js), then Reviewer (Builder and Reviewer: CLI, model and effort), Judge (on or off, CLI, model and effort), Findings the Judge always accepts (the finding kinds the
// judge always accepts, with the kinds the review prompt names to pick from), Card account, Review account, Serena (the card sessions that start with Serena, a checkbox a role, with what the build machine
// found: parts/rules-suite.js), the Self-heals part's one row of five (the model and effort of each step of Check which are fixed and Fix comments: parts/rules-moves.js). Cards at once, Pause at the weekly Claude limit (Off, 90%, 95%, 98%, beside the weekly limit's use), Test files at once (a stepper for the record's suiteAtOnce, 1 to
// 999; a note when it is above the machine's test slots, which it runs at; "needs a newer Conveyor" for a record without it), Release suite mode (the record's suiteMode: One by one or In parallel,
// what a release takes when its press names no mode; "needs a newer Conveyor" for a record without it), Release suite runs on (the record's suiteMachine: This machine, a Namespace Devbox or a Linux
// box over ssh, with Check the box; parts/rules-suite.js), Stop a card's tests at the first failure (the record's rules.failfast: On or Off; parts/rules-suite.js), Run tests in the Test step only (the
// record's rules.teststeponly: On or Off; parts/rules-suite.js), Run the Test step (the record's rules.testskip: On is testskip off, Off is testskip on;
// parts/rules-suite.js), Card Spine (the pack's test.cardSpine, from the Tests part; parts/rules-spine.js), Mutation checks (the record's rules.mutwhen and, when not Off, rules.mutmin; no row for a record without them; parts/rules-suite.js), Reserved cores (shown, not set here: the
// machine's reserveCores, the cores it keeps and the test slots left, or why the machine cannot keep cores; with "Test limits are on the Tests page.", #520), Build issues (P0, P1, P2, P3,
// Follow-ups), Never build (the labels, each removable, and a field to add one, with the area labels of the open issues to pick from), Your new issues start in and Collaborators' issues start in (Queue
// or Held), Outside issues (Held), Wait for the issues it depends on (On or Off; drawn disabled, "needs a newer engine", for a project whose control record has no depGuard), Split large issues (Off,
// Shadow or On; disabled the same way for a record with no rules.split; under it, a row for each of its four limits in force, for a snapshot with packSplit), Auto-pick models by card group (Off, Shadow or
// On; disabled the same way for a record with no rules.pick; and each seat's allowed models, each with a checkbox and its lowest and highest effort, and Save, for a snapshot with packPick),
// Self-heals expiry (days), Auto-file docs sweeps (On or Off), Card, Issue and Project daily dollar limit (Off, dollars or Other; no row for a record without the limit). Auto-push landed cards (On or Off;
// disabled the same way for a record with no rules.push), Send landed cards to (Main or Pull request, the record's landAs or else the pack's; disabled the same way for a record with no landAs), Merge
// pull request (Button, Release or Idle, the record's prMerge or else the pack's; disabled the same way for a record with no prMerge), Test before a push (On or Off: the record's pushCheck, else the pack's
// push.check; disabled the same way for a snapshot with no pushCheck), Batch pushes after combined tests (On or Off: the record's rules.pushbatch, with when its run starts and which tests it runs,
// rules.pushbatchwhen and pushbatchtests; parts/rules-suite.js), Approve visible changes (On or Off; disabled the same way for a record with no rules.visible), one row a standing kind of routine yes
// the Foreman takes without asking (the pack's auto.standing: Requested fix, Review follow-up, Release check, Fixed block, Auto-retry review findings, each On or Off; disabled the same way for a snapshot with no
// standing), then Skip GitHub issues for: Tests page actions (On or Off: On, a Tests page action starts its card with no GitHub issue, the record's rules.testissues false, #1330; disabled the same
// way for a record with no rules.testissues). The order of the issues is set in Held
// and queued issues (panels/board.js), not here.
// A switch's words under its name say what it does, whichever choice is set; what Off means shows beside it only
// while Off is set. Push landed and Run full test suite are actions, not rules: they are in Push and tests, on the Overview tab.
// No issue is listed among the rules. A change is saved at once (a Builder, Reviewer or Judge CLI, model and effort
// when its Save is pressed: modelCtl); the head says so and shows the last change made here for this project, with
// Undo, which sends the setting's value from before it. A setting changed here shows its
// new value while it is out, and the record the host answers with until a snapshot begun at or after the answer that
// no longer holds the old value; a refused one shows the old value again, with the refusal in its row. Turning a
// Build choice off, or a Never build label about to be added, says first how many queued issues it would skip; a
// Build choice that would skip any takes a second click, its button naming the count, and so does an Undo (the head's
// or the line's) that would turn one off.
// Queue forecast (on Overview), read from the snapshot alone: four counts (ready to build, waiting on another card, held by you, skipped by a
// rule; waiting counts and opens the list of the waiting cards, held or skipped ones too, each with the issues it
// waits on and where each is, what else holds or skips it, and, on one nothing else keeps, with the
// dependency guard Off a "Queue anyway" that acts on a second click, sending force; each row removes a dependency (×) or adds
// one, sending depends), Builds next, in this order (the next five in pick order, each
// ready or "waits on #N"), the queue's dollar forecast as one line,
// the guard's warning when the forecast says it pauses the loop before the queue ends, and the skipped issues. The
// waiting cards with no GitHub issue (cards) are counted and listed with the issues, each named by its kind: the ready
// ones in Builds next where pick takes them, the others in the waiting and skipped lists, the held ones counted (they are
// listed in the Held column of Held and queued issues); more than five in one list fold to one row with their count. A title's text in backticks is a code span.
// When their record was not read, one line says so. When GitHub did not list the open issues, they show all the same.
// Model prices: the built-in prices and the pack's prices, added models and aliases, one tile a seat and one line
// each other model, each changed in its tile or line here (pricesSection). A row that Queue, Hold or their Undo moved in All open issues shows as
// moved until a snapshot made after the change shows it (moveJudge). Every change is POST control; the record the host
// answers with shows at once, and Queue forecast waits for the next snapshot: this file never computes the queue.
// The guard rule, as everywhere on the Board: a change easily undone (a switch, a cap, a pin, Queue, Hold) acts on one
// click and the line that says it was done has Undo; one that costs money or time (Retry, Queue anyway) or
// cannot be undone (removing a label) acts on a second click, as does a Build choice that would skip queued issues.
// No browser dialog.
// Open issues: every open issue of the project, each with its state, filtered, sorted, picked and managed (issuesSection).
// With more than one project on the host the machine head's Show picks the one shown, as on the Board, and the
// Rules panel's heading names it ("Rules: sample"); every change names it.
// The setup (onboard: its steps the groups of SETS, drawOnboard), on the Rules tab only (drawn by DASH_APP.overlay, before #grid): while the project's control
// record has onboarded null, or a list without a rule the setup asks (each Rules row its engine has), a line above the panels:
// with Set up for a project not set up yet, whose setup opens by itself in the page below it; with Review for a project
// set up before, whose setup opens only when Review is pressed (drawOnboard, rules-setup.js). The setup shows, in
// steps, each rule's row as the Rules panel draws it, until it is set with the value of the preset or project picked on
// Step 0 selected (onbCopy), else (none picked, or one that does not set that rule), for a record that names no rule
// set (Build prompt: any record), its value now (onbOwn), else its default (onbValue, rules-setup.js), with a "default: <value>" button. A rule is set once the host saved a choice of it (the default selected too, which sends
// the default); Next sets each rule of its step not set yet to the value its row shows
// (onbValue, rules-setup.js); Later shuts it for this visit; Finish sends `onboarded` with the keys
// confirmed, those confirmed before too. A record with no onboarded key (an older engine, which cannot save it) is never asked.
// Its part (dashboard.sh, rules): {repo (null: no record is on the host's main), repoUrl, state, control, cap, guard,
// modelSettings, areaPrefix, packPick, limit, held, queue (each with areas), skipped, waits, cards, issuesError, building, onBelt, beltSteps, splitting,
// blocked, forecast, prices, standing, open (with issues: every open issue), repos, others}.
(function () {
  'use strict';
  const AREA = /^[A-Za-z0-9._/-]{1,60}$/;  // the name after the pack's area prefix, as dashboard_server.py's RULE takes it
  const KIND = /^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$/;  // a finding kind the judge always accepts, as dashboard_server.py's KIND takes it
  const MODEL = /^[A-Za-z0-9][A-Za-z0-9._:/@[\]-]{0,191}$/;  // a role's model, as dashboard_server.py's MODEL takes it
  const KINDS_MAX = 20;   // the kinds one `judge always` takes (dashboard_server.py)
  const RELEASE_MAX = 50; // the issues one release takes (dashboard_server.py)
  const DEPENDS_MAX = 20; // the issues one depends takes (dashboard_server.py)
  // The standing kinds of routine yes (the pack's auto.standing, conveyor/lib/standing.sh): key, name, what it does.
  const STANDING = [
    ['asked-fix', 'Requested fix', 'The Foreman files the fix you ask for and queues it at once.'],
    ['review-followup', 'Review follow-up', 'The Foreman queues a follow-up if it only finishes or corrects a card you approved.'],
    ['release-check', 'Release check', 'The Foreman files fix cards for a failed check in a release you asked for. It groups failed test files by area, then continues the release.'],
    ['fixed-block', 'Fixed block', 'A card blocked by a cause that a landed fix removed waits on that fix and is tried again.'],
    ['review-retry', 'Auto-retry review findings', 'Land cards and turn review findings into follow-ups instead of blocking. Retry older review-blocked cards once without waking the Foreman.'],
  ];
  const DRAWER_STANDING = [
    ...STANDING,
    ['first-test-retry', 'Retry failed tests', 'The first time tests block a card, the Foreman retries it once.'],
    ['shut-on-main', 'Close cards already on main', 'The Foreman closes a card when its change is already on main.'],
    ['push-retry', 'Retry a failed push', 'If a push fails and a retry is safe, the Foreman retries once per commit.'],
  ];
  // The name and what it does of each rule the Rules tab and the Presets editor both show in full, by its row's data-rule: the one source of both.
  const ROWCOPY = { 'suite-mode': ['Release suite mode', 'Default way a release runs its test files unless you pick another mode when starting the release.'], teststep: ['Skip Test step at 1 card at once', 'Skip the Test step while Cards at once is 1, because no two cards can overlap. Runs again automatically above 1.'], teststeponly: ['Run tests in the Test step only', 'Stop build and fix sessions from running test commands. Sessions read the last Test step output instead.'], start: ['Your new issues start in', 'Choose if issues you open enter the queue right away or wait in Held. Follow-ups still enter the queue unless a Foreman command is filing them.'], pick: ['Auto-pick models by card group', 'Let the Judge choose Builder, Reviewer and Judge models for each card group from your allowed lists. A seat set on a single card always wins.'], reviewsmax: ['Most reviews per card', 'A card gets at most this many reviews: a choice, or any whole number from 1 to 50 in Custom. Default 3.'], reviewsmin: ['Least reviews per card', 'A card with findings gets at least this many reviews: until then, minor findings do not end the reviews, and the card fixes them and is reviewed again. A clean review always ends the reviews. Default 1.'], minorstop: ['Minor findings end the reviews', 'On: once the card has had Least reviews per card, a review that finds only P2 or P3 problems ends the reviews. The card lands, and each finding becomes a follow-up card. Off: the card fixes them in the same card and is reviewed again, up to the most reviews.'], reviewstops: ['Why the last 50 cards stopped reviewing', "Which rule ended the reviews of each of the last 50 cards, from this project's review records."],
    batchsize: ['Batch card size', 'The most entries one batch card or docs sweep card holds.'],
    // What each batch rule does says the Batch card size in force, n (batchSize).
    harmbatch: ['Auto-file harm batches', (n) => `The loop files a harm batch card of up to ${n} parked harm entries for each area of the Self-heals list with no open harm batch card.`],
    healbatch: ['Auto-file self-heals batches', (n) => `The loop files a Self-heals batch card of up to ${n} self-heals entries for each area of the Self-heals list with no open Self-heals batch card.`],
    'fix-session': ['Fix session', "A review fix or a test fix resumes the card's build session, or starts a new session with the same prompt."],
    cap: ['Cards at once', 'cards on the belt at once, in any step; a card that lands or pushes does not count'],
    push: ['Auto-push landed cards', 'Conveyor pushes each card when it lands, or the cards together after their combined test run when Batch pushes after combined tests is On'],
    split: ['Split large issues', 'the Judge reads a large issue before its build and says whether to build it as 2 or 3 follow-ups'] };
  // Batch card size in force, of the record's rules r: rules.batchsize, a whole number from 1 to 20, else 10, as
  // healsbatchmax() (lib/heals.sh) reads it.
  const batchSize = (r) => { const n = r && typeof r === 'object' ? r.batchsize : null; return Number.isInteger(n) && n >= 1 && n <= 20 ? n : 10; };
  // The fixed choices of Batch card size, on the Rules tab and in the Presets editor, and the words of each.
  const BATCH_SIZES = [1, 3, 5, 10], batchEntries = (n) => plural(n, 'entry', 'entries');
  // The seven groups of the Rules panel, the setup's steps (rules-setup.js) and the Presets editor (rules-presets.js), in
  // the index's order: key, name, what it holds, and its parts, each [key, heading, then its rows (by their rule)].
  const SETS = [
    ['queue', 'Queue & intake', 'Choose which issues enter the belt and where they start.', [['filter', 'Issue filtering', 'build', 'never', 'dep-guard', 'followupdepth'],
      ['start', 'Where new issues start', 'start', 'start-collaborator', 'start-outside', 'flakyheld'], ['split', 'Large issue splitting', 'split', 'split-donewhen', 'split-files', 'split-areas', 'split-chars']]],
    ['models', 'Models & AI', 'Three roles work on each card: Builder, Reviewer and Judge.', [['reviews', 'Reviews', 'reviewsmax', 'reviewsmin', 'minorstop', 'reviewstops'], ['seats', 'Card seats', 'builder', 'build-prompt', 'fix-session', 'reviewer', 'judge', 'judge-always'],
      ['routing', 'Automatic model routing', 'pick'], ['accounts', 'Accounts & code search', 'account', 'review-account', 'serena'], ['healsmodels', 'Self-heals', 'heals-models']]],
    ['belt', 'Belt & lanes', 'How many cards run at the same time, and on which cores.', [['concurrency', 'Belt concurrency', 'cap', 'lanes'], ['host', 'Host resources', 'cores']]],
    ['testing', 'Testing & checks', 'Choose the checks of each card and of a release.', [['checks', 'Card checks', 'lint', 'testskip', 'teststep', 'spine', 'teststeponly', 'failfast'],
      ['mutation', 'Mutation testing', 'mutation'], ['suite', 'Release test suite', 'suite-mode', 'atonce', 'suite', 'nightly']]],
    ['landing', 'Landing & push', 'Decide how finished cards reach the repository.', [['publish', 'Approvals & publishing', 'visible', 'push', 'land-as', 'pr-merge'],
      ['prepush', 'Pre-push verification', 'push-check', 'pushbatch']]],
    ['spend', 'Spend & limits', 'Set how much the belt can use and spend.', [['usage', 'Usage & dollar guards', 'guard', 'guard5h', 'cardusd', 'issueusd', 'dayusd']]],
    ['automation', 'Automation & Foreman', 'Choose what the Foreman and the belt do without asking.', [['standing', 'Foreman acts without asking & Skip GitHub issues', ...STANDING.map(([k]) => `standing-${k}`),
      'testissues', 'foremanissues', 'followupissues', 'releaseissues', 'splitissues'], ['heals', 'Self-heals & maintenance', 'healsdays', 'docsweeps', 'batchsize', 'harmbatch', 'healbatch']]],
  ];
  // The heading of the part of SETS that holds the row of the rule k, or null (no group has it).
  const partOf = (k) => { const p = SETS.flatMap((s) => s[3]).find((x) => x.slice(2).includes(k)); return p ? p[1] : null; };
  const ORDER_MAX = 500;  // the issues one order takes (dashboard_server.py)
  const ARM_MS = 5000;    // a Queue that removes a label, or a Build choice that skips queued issues, waits this long for its second click
  // The finding kinds offered to pick from: those the review prompt names (its P0 level: security, data; its three
  // angles: bypass, behaviour, tests). Any other word KIND takes can still be typed.
  const KNOWN_KINDS = ['security', 'data', 'bypass', 'behaviour', 'tests'];
  const GUARDS = [90, 95, 98];
  const BUILDS = [['P0', 'P0'], ['P1', 'P1'], ['P2', 'P2'], ['P3', 'P3'], ['followups', 'Follow-ups']];  // the Build choices: key, name
  const LAST_KEY = 'conveyor-board-rules-last';  // the last change made here, in this browser
  const DRAFT_KEY = 'conveyor-board-rules-drafts';  // the roles picked here and not yet saved, by project, in this browser
  const ROLES = ['builder', 'reviewer', 'judge'];
  const OTHER = '*other';  // the model list's Other…: a name it does not list, typed in (no model starts with *: MODEL)
  // The part, and the ids of the panels drawn from it (PANELS): Rules is the part's own id.
  const PART = 'rules';
  const S = { d: null, ctl: null, ctlAt: null, was: {}, guessed: false, floor: null, read: null, turned: false, refused: null,
    kept: new Map(), at: new Map(), from: PART, heard: new WeakSet(), raw: null, ctx: null, out: new Set(), area: '', kind: '', keep: null,
    open: new Set(), armed: null, unarm: null, moved: new Map(), picked: new Set(), waitsOpen: false, dep: null, depText: '',
    drafts: null, priceEdit: null, priceAdd: null, priceFind: '', priceSaved: new Map(), priceThis: new Map(), priceOpen: new Set(),
    standingSaved: new Map(), pickSaved: new Map(), splitSaved: new Map(), presetsSaved: new Map(), pickDraft: new Map(), cores: null, bare: null, bareFor: null, idle: null, shown: new Map(),
    ruleSet: 'models', ruleFind: '', ruleModified: false, choosing: null, probe: false, lintOpen: new Set(),
    // out: the projects a batch of run() is out for; busy: one is out for the project on screen (none drawn yet: for
    // any), so its controls are off while another project's stay on.
    get busy() { return this.d ? this.out.has(this.d.repo) : this.out.size > 0; } };
  // choosing: the overlay's ctx.picking, kept from its last draw: true while the tab in view shows the project choice.
  // S.ctx.picking() cannot say it: a panel's own ctx says so for that panel, whichever tab is in view. probe: true while the setup draws the rows only to read them (onbAsked, parts/rules-setup.js), or a machine not saved (onbDraw).
  // The setup of a repository not yet onboarded (drawOnboard()): its box and the line above the panels, once made; open;
  // later (the projects whose setup Later shut for this visit); repo, the project it is for; keys, the rules it asks for, worked out
  // when it opens; set, the rules whose choice the host saved; rule, the rule of the row a box event is on (run());
  // out, the rule whose change is out; step, the step shown (start: Step 0 is shown in its place); act, the control of the
  // box focused last, focused again when a redraw replaced it; from, the project picked on Step 0, Starting preset or
  // project; preset, the id of the preset picked there (from and preset: one at most); plain, a default button sends.
  const ONB = 'onboard', BAR = 'undo-bar';  // BAR: the Undo bar (rules-studio.js) as S.from, whose own line says the answer
  const OB = { box: null, line: null, open: false, later: new Set(), repo: null, keys: [], set: new Set(), rule: null, out: null, step: 0, start: false, act: null, from: null, preset: null, plain: false };
  // cores: the machine's cores kept for the user as
  // the snapshot says ({reserved, slots, unavailable}; null: an engine that does not say).
  // drafts: each project's roles picked here and not yet saved (draftOf), as DRAFT_KEY keeps them. Model prices
  // (pricesSection): priceEdit, the price open in Change this price as typed, and its place (at); priceAdd, the Add
  // model form as typed; priceFind, the Find a model typed; priceSaved, each project's pack prices as the changes saved
  // here left them, by repo, until a snapshot read after them (savedShown); priceThis, the model picked for each ID's
  // This is…; priceOpen, the fold of the other models (rest) and each line (line:<id>) opened. standingSaved, pickSaved and splitSaved, by repo too: the pack's standing kinds, its pick lists of Pick
  // settings and its limits of Split large issues, as a change saved here left them, until a snapshot read after it (savedShown);
  // presetsSaved, one entry for the machine (each project reads one presets file), under the repo it was saved in: its presets as a preset saved or deleted here left them, as long (presetsSavedFor);
  // pickDraft, each project's seat's models checked and ranges picked, not yet saved ("<repo> <seat>": {<model>: {min, max}}).
  // The Rules panel's index (index()), kept for this page only: ruleSet, the group picked (SETS); ruleFind, the search
  // typed; ruleModified, the filter Modified from preset on. lintOpen: each lint command (its command and files) whose "N more" files the user opened, drawn open until they change.

  const num = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
  const list = (v) => (Array.isArray(v) ? v : []);
  const ctl = () => S.ctl || (S.d.control && typeof S.d.control === 'object' ? S.d.control : null);
  const same = (a, b) => JSON.stringify(a === undefined ? null : a) === JSON.stringify(b === undefined ? null : b);
  const plural = (k, one, many) => `${k} ${k === 1 ? one : many}`;
  const prio = (x) => (/^P[0-3]$/.test(x && x.priority) ? x.priority : 'P3');
  // The pack's area prefix, as the snapshot gives it; null from one without it: then no area is read or sent.
  const pre = () => (typeof S.d.areaPrefix === 'string' && S.d.areaPrefix ? S.d.areaPrefix : null);
  const isArea = (k) => typeof k === 'string' && pre() !== null && k.startsWith(pre());
  // An area label's name: the prefix cut off, then the colon or slash after it, which a prefix such as "area" does
  // not hold (prefix "area", label "area:web": "web").
  const areaName = (k) => k.slice(pre().length).replace(/^[:/]/, '');
  // Whether the project's engine knows the dependency guard and `control force`: its control record names depGuard
  // (the engine fills in every field it knows). An older pinned engine is never sent either.
  const depKnown = () => { const c = ctl(); return !!c && typeof c.depGuard === 'boolean'; };
  // Land as in force: the record's landAs, else the pack's push.landAs (packLandAs), else main. Known when the record
  // names landAs (null too: the pack's); an older engine is never sent `land-as`.
  const landNow = (c) => (c && (c.landAs === 'main' || c.landAs === 'pr') ? c.landAs : (S.d.packLandAs === 'pr' ? 'pr' : 'main'));
  const landKnown = () => { const c = ctl(); return !!c && Object.prototype.hasOwnProperty.call(c, 'landAs'); };
  // Merge PR in force: the record's prMerge, else the pack's push.prMerge (packPrMerge), else button. Known as Land as is.
  const PRMERGE = { button: 'with the Merge button', release: 'at the release', idle: 'when Conveyor is idle' };
  const prNow = (c) => (c && PRMERGE[c.prMerge] ? c.prMerge : (PRMERGE[S.d.packPrMerge] ? S.d.packPrMerge : 'button'));
  const prKnown = () => { const c = ctl(); return !!c && Object.prototype.hasOwnProperty.call(c, 'prMerge'); };
  // Whether the run before a push runs (pushcheck(), conveyor/lib/pushrun.sh): the record's pushCheck when it sets one,
  // else the pack's push.check as the snapshot gives it; on when neither says.
  const pushCheckOn = (c) => (c && typeof c.pushCheck === 'boolean' ? c.pushCheck : S.d.pushCheck !== false);
  // The rule that skips an issue, in words.
  function why(rule) {
    if (rule === 'follow-ups') return 'follow-ups are off';
    if (/^P[0-3]$/.test(rule)) return `${rule} is off`;
    if (isArea(rule)) return `Conveyor never builds ${rule}`;
    return String(rule || 'a rule');
  }

  // ---- the last change made here, one a project: what, when, the project, and the steps that undo it (null: none) ----
  // Kept by project, so a change to one (a preset applied to several, each its own write) keeps the last change of
  // each other one, with its Undo.
  const isStep = (u) => Array.isArray(u) && u.length === 2 && typeof u[0] === 'string' && Array.isArray(u[1]) && u[1].every((x) => typeof x === 'string');
  const isUndo = (u) => Array.isArray(u) && u.length > 0 && u.every(isStep) && !u.some((s) => s[0] === 'order');  // orderBack
  function lastAll() {
    try { const v = JSON.parse(window.localStorage.getItem(LAST_KEY)); return v && typeof v === 'object' && !Array.isArray(v) ? v : {}; } catch { return {}; }
  }
  function lastRead(repo = S.d.repo) {
    const v = Object.prototype.hasOwnProperty.call(lastAll(), repo) ? lastAll()[repo] : null;
    if (!(v && typeof v.what === 'string' && typeof v.at === 'string' && v.repo === repo)) return null;
    // One kept with no steps of its change (of: one an older page saved) has no Undo: sent, it would not be checked.
    // An Undo of Order first an older page saved, with a hold step (orderUndoOld): kept with no Undo. One of a lower
    // cap an older page saved as two steps goes as one (capOne, parts/rules-lanes.js).
    const undo = isUndo(v.undo) && !orderUndoOld(v.what, v.undo) && Array.isArray(v.of) && v.of.every(isStep) ? capOne(v.undo) : null;
    return Object.assign({}, v, { undo, of: undo ? v.of : null });
  }
  const lastPut = (all) => { try { window.localStorage.setItem(LAST_KEY, JSON.stringify(all)); } catch { /* it then shows for no later visit */ } };
  // lanes: those an Undo that sends a whole lane list was made for (lanesLeft); else undefined. of: the change's steps
  // of settings (undoesOf), which its Undo sends with each step (undoRun); rec: the host answered it with its record.
  // Gives the change's time (at), its key.
  const lastWrite = (what, undo, repo, lanes, of, rec) => { const all = lastAll(), at = new Date(Date.now()).toISOString(); all[repo] = { what, at, repo, undo, lanes, of, rec }; lastPut(all); return at; };
  // The rules that hold a word, a number or a list (as rulesGuess in rules-moves.js keeps them): each the value of the
  // `control rules` command that puts back the record's value v, or null when v is none the command takes.
  const word = (ok) => (v) => (ok.includes(v) ? v : null);
  // The value of `control rules serena=<roles>`: the roles joined with commas, off for none (parts/rules-suite.js, rules-setup.js).
  const serenaArg = (roles) => roles.join(',') || 'off';
  const WORD_BACK = {
    split: word(['off', 'shadow', 'on']), pick: word(['off', 'shadow', 'on']), mutwhen: word(['off', 'test', 'build', 'both']), pushbatchtests: word(['linked', 'all']),
    mutmin: (v) => (num(v) === null ? null : String(v)),
    pushbatchwhen: (v) => (Number.isInteger(v) ? String(v) : typeof v === 'string' && /^\d\d:\d\d$/.test(v) ? v : null),
    serena: (v) => (Array.isArray(v) && v.every((x) => typeof x === 'string') ? serenaArg(v) : null),
  };
  const own = (o, k) => Object.prototype.hasOwnProperty.call(o, k);
  // The change that puts a setting back as the record c held it before the change [action, args]; null for an action
  // that is not one setting (release, order, unpin...), a role the record names by its model alone, or a rule whose
  // value the record does not hold (WORD_BACK).
  function undoOf(c, action, a) {
    if (!c) return null;
    const r = c.rules && typeof c.rules === 'object' ? c.rules : {};
    if (action === 'rules') { if (a.some((x) => /^(reviewsmax|reviewsmin|minorstop)=/.test(String(x)) && (r[String(x).split('=')[0]] ?? null) === null)) return null; // a review rule the record names none of is the pack's: no command puts that back
      if (a.some((x) => { const k = String(x).split('=')[0]; return own(WORD_BACK, k) && WORD_BACK[k](r[k]) === null; })) return null; // a rule with a word, a number or a list that the record does not hold: no value to put back
      return ['rules', a.map((x) => { const k = String(x).split('=')[0]; if (own(WORD_BACK, k)) return `${k}=${WORD_BACK[k](r[k])}`; if (k === 'reviewsmax' || k === 'reviewsmin') return `${k}=${r[k]}`; if (k === 'healsdays') return `${k}=${num(r.healsdays) === null ? 30 : r.healsdays}`; if (k === 'followupdepth') return `${k}=${num(r.followupdepth) === null ? 3 : r.followupdepth}`; if (k === 'batchsize') return `${k}=${batchSize(r)}`; if (k === 'cardusd' || k === 'issueusd' || k === 'dayusd') return `${k}=${r[k] || 'off'}`; if (k === 'teststep') return `${k}=${r[k] === 'solo' ? 'solo' : 'on'}`; return `${k}=${isArea(k) ? (list(r.never).includes(k) ? 'off' : 'on') : r[k] === false ? 'off' : 'on'}`; })];
    }
    if (action === 'atonce') return num(c.suiteAtOnce) === null ? null : ['atonce', [String(c.suiteAtOnce)]];
    if (action === 'suite-mode') return ['suite-mode', [c.suiteMode === 'parallel' ? 'parallel' : 'serial']]; if (action === 'fix-session') return c.fixSession === 'resume' || c.fixSession === 'fresh' ? ['fix-session', [c.fixSession]] : null; if (action === 'build-prompt') return ['build-prompt', [c.buildPrompt === 'lean' ? 'lean' : 'full']];
    if (action === 'suite-machine') return ['suite-machine', suite.undoArgs(c)];
    if (action === 'cap' || action === 'guard' || action === 'guard-5h') {
      const value = c[action === 'guard-5h' ? 'guard5h' : action];
      return [action, [num(value) === null ? 'off' : String(value)]];
    }
    if (action === 'judge' && (a[0] === 'on' || a[0] === 'off')) return ['judge', [c.judgeOn === true ? 'on' : 'off']];
    if (action === 'judge' && a[0] === 'always') return ['judge', ['always'].concat(list(c.judgeAlways).filter((k) => typeof k === 'string'))];
    if (action === 'judge' && a[0] === 'rare') return ['judge', rareArgs(rareLevels(c))];
    if (action === 'model' || action === 'reviewer' || action === 'judge') {
      const s = c[action] && typeof c[action] === 'object' ? c[action] : null;
      if (!s) return [action, ['default']];
      return typeof s.cli === 'string' && typeof s.model === 'string' ? [action, [s.cli, s.model].concat(typeof s.effort === 'string' && s.effort ? [s.effort] : [])] : null;
    }
    if (action === 'account') return ['account', typeof c.account === 'string' && c.account ? [c.account] : []];
    if (action === 'review-account') return ['review-account', typeof c.reviewAccount === 'string' && c.reviewAccount ? [c.reviewAccount] : []];
    if (action === 'start') return a[0] === 'collaborator' ? ['start', ['collaborator', c.startCollaborator === 'queue' ? 'queue' : 'held']] : ['start', [c.start === 'held' ? 'held' : 'queue']];
    if (action === 'push-check') return ['push-check', [typeof c.pushCheck === 'boolean' ? (c.pushCheck ? 'on' : 'off') : 'default']];
    if (action === 'dep-guard') return ['dep-guard', [c.depGuard === false ? 'off' : 'on']];
    return null;
  }
  // ---- the roles picked here and not yet saved ----
  // By project, then role: {cli, model, effort, other: Other… picked}. Kept in this browser, so leaving the tab or a
  // reload loses none and sends none; one that does not read is dropped.
  function drafts() {
    if (S.drafts) return S.drafts;
    let all = null;
    try { all = JSON.parse(window.localStorage.getItem(DRAFT_KEY)); } catch (e) { all = null; }
    S.drafts = {};
    if (all && typeof all === 'object' && !Array.isArray(all)) {
      Object.keys(all).forEach((repo) => {
        const one = all[repo] && typeof all[repo] === 'object' ? all[repo] : {};
        ROLES.forEach((k) => {
          const d = one[k];
          if (d && typeof d === 'object' && ['cli', 'model', 'effort'].every((f) => typeof d[f] === 'string')) {
            (S.drafts[repo] = S.drafts[repo] || {})[k] = { cli: d.cli, model: d.model, effort: d.effort, other: d.other === true };
          }
        });
      });
    }
    return S.drafts;
  }
  function draftsKeep() {
    try { window.localStorage.setItem(DRAFT_KEY, JSON.stringify(S.drafts)); } catch (e) { /* kept for this visit alone */ }
  }
  const draftOf = (key) => { const one = drafts()[S.d.repo]; return one && one[key] ? one[key] : null; };
  const draftPut = (key, d) => { const all = drafts(); (all[S.d.repo] = all[S.d.repo] || {})[key] = d; draftsKeep(); };
  const draftDrop = (key, repo = S.d.repo) => {
    const all = drafts(), one = all[repo];
    if (!one || !one[key]) return;
    delete one[key];
    if (!Object.keys(one).length) delete all[repo];
    draftsKeep();
  };
  // S.said: the text and the Undo the line shows, its panel and the project it is about (repo: by default the one on
  // screen), which a refused change keeps (wait). A line about another project (an answer, a refusal or a failure that
  // came after another project was picked) does not replace the line of the project on screen while that line has an
  // Undo or a batch of that project is out (busy), as the Board's say().
  function say(text, undo, where = S.from, repo = S.d && S.d.repo) {
    if (S.d && repo !== S.d.repo && S.said && S.said.repo === S.d.repo && (S.said.undo || S.busy)) return;
    S.said = { text, undo: undo || null, where, repo };
    [...S.at, [BAR, { el: document.getElementById('rules-undo-bar') }]].forEach(([id, { el }]) => { const n = el && el.querySelector('.rules-note'); if (n && id !== where) n.replaceChildren(); });
    const n = tabLine(where);
    if (n) n.replaceChildren(undo ? S.ctx.undoLine(text, undo) : text);
  }
  const wait = () => {
    const u = S.said && S.said.where === S.from ? S.said.undo : null;
    say('Wait: the build machine did not answer the last change yet.', u, S.from, u ? S.said.repo : undefined);
    return Promise.resolve(false);
  };
  // Keeps an answered record for repo (the shown project or another, creating its S.kept entry if not yet opened in
  // this tab). When an answer has no time, records the snapshot's replaced keys in was so switching to repo before the
  // next snapshot keeps the answer.
  const keptOf = (repo) => {
    if (!S.kept.has(repo)) S.kept.set(repo, { ctl: null, ctlAt: null, was: {}, guessed: false, floor: null, refused: null });
    return S.kept.get(repo);
  };
  const snapCtl = (repo) => {
    const part = (S.raw && S.raw[0]) || S.d;
    const v = part && (repo === part.repo ? part : part.others && part.others[repo]);
    return v && v.control && typeof v.control === 'object' ? v.control : null;
  };
  const keepRec = (repo, rec, at) => {
    const dst = S.d && repo === S.d.repo ? S : keptOf(repo), ts = Number.isFinite(at) ? at : null;
    if (ts === null) {
      const prev = dst.ctl || snapCtl(repo);
      if (prev && typeof prev === 'object') {
        new Set(Object.keys(prev).concat(Object.keys(rec))).forEach((k) => {
          if (!same(prev[k], rec[k]) && !(k in dst.was)) dst.was[k] = prev[k];
        });
        Object.keys(dst.was).forEach((k) => { if (same(rec[k], dst.was[k])) delete dst.was[k]; });
      }
    }
    Object.assign(dst, { ctl: rec, ctlAt: ts });
  };
  // A record the Board was answered with stands as this panel's own answer (render), in its project's state, unless a
  // guess of this panel is out. One that moved a pin takes an Undo sending a whole order off the note and Last change here.
  const hear = (repo, rec, at) => {
    if (window.DASH_APP.control.stale(S.said && S.said.undo, repo, rec)) say(S.said.text, null, S.said.where, S.said.repo);
    const all = lastAll(); if (all[repo] && all[repo].undo && window.DASH_APP.control.stale(all[repo], repo, rec)) { all[repo] = Object.assign({}, all[repo], { undo: null }); lastPut(all); }
    const dst = S.d && (repo === S.d.repo ? S : S.kept.get(repo));
    if (!S.d || (dst && dst.guessed)) return;
    keepRec(repo, rec, at);
    if (repo === S.d.repo) draw();
  };
  window.DASH_APP.control.hear(hear);
  // Actions to the page's host, one after another and one batch at a time for each project (as the Board's): while
  // they are out (S.out) that project's controls are off. The first one refused stops the rest. what: the change in words, for the head. Every one names
  // the project on screen when they were asked for; an answer that comes after another project was picked is not shown.
  // A step is [action, args], or [action, args, saved]: saved(res) is called with the host's answer (post()) once the
  // host saved that step, whatever the later steps' answers and whichever project is on screen then; the steps it returns, if any, are sent next (Order first: the releases its answer allows). undo: the steps that undo these, for Undo on the line that says they were done (null: none), kept with them as the
  // last change here. to: the project they are for when it is not the one on screen: an Undo pressed after another
  // project was picked goes to the project the change was made in, never to the one picked since. A whole order is
  // built from the pins shown: while a change from the Board to the same project is out, it and an unpin wait (DASH_APP.control). again: the Undo the line keeps when the host refuses a step (an Undo refused as the pins changed since, to click again). told(rec): the line when all are done, from the host's last record (null: none), in place of the forecast one when it gives one (Order first: how many pins are still held).
  function run(steps, what, done, undo, to, again, told) {
    const notes = [], kept = [], asked = steps;  // an Undo of Order first: which issues its holds skipped because another save held or queued them again (orderBack), the line when all are done
    if (!(steps = orderBack(steps, notes, kept))) return Promise.resolve(false);  // an Undo of Order first, from the newest pins
    const repo = to || S.d.repo;
    if (S.out.has(repo) || (steps.some((x) => x[0] === 'order' || x[0] === 'unpin') && window.DASH_APP.control.out(repo))) return wait();  // refused: its Wait keeps the Undo that line had, as nothing was undone
    // Its answer shows in the panel it was asked from, whatever panel is clicked while it is out; asked from the setup, each action goes with setup: true (post()).
    const where = S.from, tell = (text, u) => say(text, u, where, repo), post = (a, as, r, check) => postTo(a, as, r, where === ONB, check && check.of);
    // From the setup: the rule of the row acted on (OB.rule) is set once the host saved each of these changes; a choice
    // there is the rule confirmed, and it has no Undo (its row may show the default rather than the value in force).
    // A rule not yet set whose row shows the values copied from a project sends those first, less one the row's own
    // steps replace: a seat (model, reviewer), a seat's list of models or Lanes' lending (onbLead).
    const rule = where === ONB ? OB.rule : null;
    if (where === ONB) { undo = null; if (rule) steps = onbLead(rule, steps); }
    if (rule) OB.out = rule;  // a batch for another project out meanwhile leaves it, and frees only its own (free)
    S.out.add(repo); S.refused = null; window.DASH_APP.control.sending(1, repo); draw();
    tell('Sending…');
    // The project's snapshot the change was sent from, and when it was read: what a value saved here is laid over when
    // its answer comes after another project was picked.
    const sentFrom = repo === S.d.repo ? { d: S.d, read: S.read } : null;
    let i = 0, left = null;  // left: the last record the host answered with (lanesFrom, lanesLeft, lastWrite, told)
    // A step the host refused stops the rest. A step of an Undo refused as another save changed its setting since (412:
    // check, undoRun) has no Undo on the line, and Last change here loses that Undo when it is still that change's (undoGone).
    const refused = (res, check) => {
      const of = steps.length > 1 ? ` (${i - 1} of ${steps.length} sent)` : '';
      if (!(res.moved && check)) { tell(`Not done: ${S.ctx.refusal(res.said)}${of}`, again || null); return false; }
      undoGone(repo, check.at);
      tell(`Not undone: another save changed this rule since. Undo would overwrite that save.${of}`);
      return false;
    };
    const next = () => {
      if (i >= steps.length) return Promise.resolve(true);
      const [action, args, saved, check] = steps[i];
      i += 1;
      // A setting shows its new value while it is out; refused, or unanswered, the value shown before it comes back and
      // stands until a snapshot begun at or after the refusal (with no time, the next one), not one that arrived while
      // it was out. An answer that comes after another project was picked goes to that project's kept state (render).
      // A value drawn from the snapshot as well as the record (the seed's cap) comes back with the snapshot then shown.
      // Only the project on screen is guessed: ctl() is its record, not another project's.
      const was = { shown: ctl(), at: S.ctlAt, d: S.d }, guess = was.shown && repo === S.d.repo ? guessed(was.shown, action, list(args)) : null;
      if (guess) { S.ctl = guess[0]; S.guessed = true; draw(); }
      const put = (o) => { if (repo === S.d.repo) Object.assign(S, o); else if (S.kept.has(repo)) Object.assign(S.kept.get(repo), o); };
      const back = (text, at) => {
        if (guess && repo === S.d.repo) S.d = was.d;
        put(guess ? { guessed: false, ctl: was.shown, ctlAt: at !== null ? at : was.at, refused: { row: guess[1], text } } : { guessed: false });
      };
      // An issue it moves shows as moved while it is out (moveMark).
      const moves = (o) => { if (MOVES[action]) moveMark(repo, action, args, o); };
      if (MOVES[action]) { moves({ out: true }); draw(); }
      return post(action, args, repo, check).then((res) => {
        moves(res.ok ? { at: res.at, rec: res.rec } : { error: `${MOVES[action]}: ${S.ctx.refusal(res.said)}` });
        if (!res.ok) { back(res.said, res.at); return refused(res, check); }
        put({ guessed: false });
        const more = saved ? saved(res) : null; if (Array.isArray(more)) steps.splice(i, 0, ...more);  // sent next
        // A model price saved shows at once (pricesSection), its Undo's too. It stands until a snapshot begun at or
        // after the answer (savedShown): the pack is not an input of the snapshot, so one kept from before the change
        // is served for a while after it. It is kept for its project (by repo), whichever project is on screen when
        // the answer comes: picked again with a snapshot read before the answer, that project shows it.
        const [view, viewRead] = repo === S.d.repo ? [S.d, S.read] : sentFrom ? [sentFrom.d, sentFrom.read] : [null, null];
        if (action === 'prices' && view) S.priceSaved.set(repo, { repo, for: view.prices, at: res.at, over: applied(pricesShown(view, viewRead), list(args)) });
        // A standing kind saved shows at once too, as long.
        if (action === 'standing' && view) saveStanding(view, viewRead, list(args), res.at);
        // A seat's pick list saved shows at once too, as long (`pick models`: set or clear one seat's; each model's
        // word is <model>[=<min>-<max>], either bound empty for none).
        if (action === 'pick-models' && view) {
          const [k, ...ws] = list(args).map(String), over = Object.assign({}, pickShown(view, viewRead));
          if (ws[0] === 'clear') delete over[k];
          else {
            over[k] = {};
            ws.forEach((w) => {
              const at = w.indexOf('='), [mn, mx] = at < 0 ? ['', ''] : w.slice(at + 1).split('-');
              over[k][at < 0 ? w : w.slice(0, at)] = Object.assign({}, mn ? { min: mn } : {}, mx ? { max: mx } : {});
            });
          }
          S.pickSaved.set(repo, { repo, for: view.packPick, at: res.at, over });
        }
        if (action === 'split-limits' && view) splitSave(repo, view, viewRead, args, res.at);
        // A preset saved or deleted shows in the Presets list and its counts at once too, as long (presetsShown).
        const book = action === 'preset' && view ? presetsAfter(presetsShown(view, viewRead), list(args), res.said) : null;
        if (book) { S.presetsSaved.clear(); S.presetsSaved.set(repo, { repo, for: view.presets, at: res.at, over: book }); }
        // The values the change replaced, kept from before the first change no snapshot has read yet: a snapshot that
        // still holds one did not read it, when the answer has no time (render). A setting the record holds at its old value again waits for nothing.
        const at = repo === S.d.repo ? S : S.kept.get(repo), now = res.rec || (guess && guess[0]);
        if (guess && at) {
          new Set(Object.keys(was.shown).concat(Object.keys(guess[0]))).forEach((k) => {
            if (!same(was.shown[k], guess[0][k]) && !same(was.shown[k], now[k]) && !(k in at.was)) at.was[k] = was.shown[k];
          });
          Object.keys(at.was).forEach((k) => { if (same(now[k], at.was[k])) delete at.was[k]; });
        }
        // The host's record, else the guess: it stands until a snapshot begun at or after the answer (render).
        if (res.rec) keepRec(repo, res.rec, res.at);
        else if (guess) put({ ctlAt: null });
        if (res.rec) { left = res.rec; window.DASH_APP.control.answered(hear, repo, res.rec, res.at); }
        return next();
      }, (e) => { moves({ error: `${MOVES[action]}: the host did not answer.` }); back('the host did not answer', null); throw e; });
    };
    const free = (ok) => { S.out.delete(repo); if (OB.out === rule) OB.out = null; window.DASH_APP.control.sending(-1, repo); draw(); return ok; };
    return next().then((ok) => {
      if (ok) {
        if (rule && repo === OB.repo) onbSet(rule);
        what = keptWhat(what, asked, kept);  // an issue the host did not hold again is not named as held again
        undo = lanesFrom(undo, left); const held = lanesLeft(undo, left), of = undoesOf(steps), at = lastWrite(what, undo || null, repo, held, of, !!left);
        const u = undo && undo.length && repo === S.d.repo ? () => undoAsk(undo, lanesStill(undo, held, () => undoRun(undo, what, repo, u, of, at, !!left)), repo) : null;
        if (done && repo === S.d.repo) done();
        tell((told && told(left)) || notes.join(' ') || 'Done. Queue forecast updates in about a minute.', u);  // u: kept by a refused Undo (again)
      }
      return free(ok);
    }, () => { tell('Not done: the host did not answer.'); return free(false); });
  }

  // A split limit saved shows at once too, as long as a model price (run): `split-limits <limit>=<n | default>`; one set
  // to default shows the schema's default that the snapshot gave with it (packSplit's default).
  function splitSave(repo, view, viewRead, args, at) {
    const over = Object.assign({}, splitShown(view, viewRead));
    list(args).forEach((w) => {
      const [k, v] = String(w).split('='), d = over[k] && typeof over[k] === 'object' ? num(over[k].default) : null;
      over[k] = v === 'default' ? { n: d, from: 'default', default: d } : { n: Number(v), from: 'pack', default: d };
    });
    S.splitSaved.set(repo, { repo, for: view.packSplit, at, over });
  }

  function button(text, cls, act, label, fn) {
    const b = S.ctx.h('button', `btn ${cls || ''}`.trim(), text);
    b.type = 'button'; b.dataset.act = act; b.setAttribute('aria-label', label || text);
    b.addEventListener('click', fn);
    return b;
  }

  // ---- the open issues (All open issues) ----
  // The name of the held issues, held by you (the control record) or by a label, in Queue forecast's count: the two of
  // the Board's four "not being built" states they are (the other two, Skipped by a rule and Waiting on another card,
  // are counted apart).
  const HELD = 'Held by you or a label';
  const IFILTERS = ['iq', 'istate', 'iprio', 'iarea', 'ilabel', 'iby', 'isort', 'idir'];
  function issuesSection() {
    const h = S.ctx.h, el = h('section', 'rules-issues'), all = openIssues();
    el.id = 'rules-issues';
    if (all === null) {
      el.append(h('h3', 'board-head', 'Open issues'), h('p', 'warn-note', S.d.issuesError || 'GitHub did not list the open issues.'));
      return el;
    }
    el.append(h('h3', 'board-head', `Open issues · ${all.length}`));
    const v = issueChoice(), labels = Array.from(new Set(all.flatMap((x) => list(x.labels)))).sort(), areas = labels.filter(isArea);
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
      sel('ilabel', 'Filter the open issues by label', [['', 'Any label']].concat(labels.map((l) => [l, l])), v.label), sel('iby', 'Filter the open issues by who opened them', IBY, v.by),
      sel('isort', 'Sort the open issues by', ISORTS, v.sort),
      sel('idir', 'Sort direction', [['asc', 'Ascending'], ['desc', 'Descending']], v.dir));
    el.append(tools);

    // The picked rows (those still open) and what each action would take: its count is on its button.
    const shown = shownIssues(all), picked = all.filter((x) => S.picked.has(x.issue));
    const acts = h('div', 'rules-ask-acts rules-issue-acts');
    const allBox = h('input'), allLab = h('label', 'rules-check');
    allBox.type = 'checkbox'; allBox.dataset.act = 'pick-all';
    allBox.checked = shown.length > 0 && shown.every((x) => S.picked.has(x.issue));
    allBox.setAttribute('aria-label', `Select the ${plural(shown.length, 'issue', 'issues')} shown`);
    allBox.addEventListener('change', () => { shown.forEach((x) => { if (allBox.checked) S.picked.add(x.issue); else S.picked.delete(x.issue); }); draw(); });
    allLab.append(allBox, h('span', null, `Select all shown (${shown.length})`));
    acts.append(allLab, h('span', 'board-from', `${picked.length} selected`), ...(all.length ? [h('p', 'board-from help-line', 'Select issues. Hold stops them. Queue lets Conveyor pick them. Order first builds them first.')] : []));  // help: open issues only
    // Held by you is the record's hold, whatever state shows first (a blocked or building issue may be held too). A
    // split umbrella is never queued (openIssues, split), and `control release` keeps its hold (splitholds(), lib/control.sh).
    const group = {
      hold: picked.filter((x) => !x.mine), release: picked.filter((x) => x.mine && !x.split),
      order: picked.filter((x) => x.state !== 'building'), retry: picked.filter((x) => x.state === 'blocked'),
    };
    [['hold', 'Hold', 'Hold'], ['release', 'Queue', 'Queue'], ['order', 'Order first', 'Pin first in the order'], ['retry', 'Retry', 'Retry the blocked card of']].forEach(([a, word, say2]) => {
      const n = group[a].length, label = `${say2} ${plural(n, 'issue', 'issues')}`;
      // A retry costs a new build of each: a second click. The guard is keyed on the cards it retries, so a click armed
      // for one selection does not confirm another.
      const b = a === 'retry' ? guarded(`bulk-retry:${group.retry.map((x) => x.issue).join(',')}`, 'spend',`${word} ${n}`, `Click again to retry ${n}`, `bulk-${a}`, label, () => bulk(a, group[a]))
        : button(`${word} ${n}`, 'btn-quiet', `bulk-${a}`, label, () => bulk(a, group[a]));
      // One order takes ORDER_MAX issues, the pins already there among them: a longer one is not offered.
      const over = a === 'order' && pinnedFirst(group.order.map((x) => String(x.issue))).length > ORDER_MAX;
      b.disabled = n === 0 || over;
      if (over) b.title = `One order takes ${ORDER_MAX} issues, the pins already there among them`;
      acts.append(b);
    });
    el.append(acts);
    const ul = h('ul', 'rules-issue-list');
    ul.setAttribute('aria-label', 'Open issues');
    shown.forEach((x) => ul.append(issueRow(x)));
    el.append(ul);
    if (!shown.length) el.append(h('p', 'board-empty', all.length ? 'No open issue matches.' : 'No open issue.'));
    return el;
  }

  // Where the Machine section was (#462): one line. The test limits are on the Tests page (#520).
  function limitsLine() {
    const p = S.ctx.h('p', 'rules-limits', 'Test limits are on the ');
    const a = S.ctx.h('a', null, 'Tests page');
    a.href = 'index.html?tab=tests'; a.dataset.act = 'tests-page';
    a.addEventListener('click', (e) => { if (e.button || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return; e.preventDefault(); S.ctx.setTab('tests', true); });
    p.append(a, '.');
    return p;
  }

  // The head: changes save at once, and the last change made here for this project, always shown, with Undo when it
  // has one (its undo puts back the value it replaced; one setting's undo is itself the next last change, with its own).
  function head() {
    const p = S.ctx.h('div', 'rules-top');
    p.append(S.ctx.h('span', null, 'The Board saves a rule when you change it. It saves the Builder, Reviewer and Judge models when you press Save.'), lastLine());
    return p;
  }
  // The line Last change here (head(), and the Presets panel's above its list), its Undo the control act. The Undo of
  // one setting is that setting's change (with its own Undo); of a preset write, or of many steps, "undid: <what>" (undoRun). One
  // that sends a whole lane list (lanesHeld) shows only while the lanes are those its change left (none kept: no Undo).
  // One that sends a whole order is never kept (lastRead).
  function lastLine(act = 'undo') {
    const h = S.ctx.h, last = lastRead(), mine = last && last.repo === S.d.repo ? last : null;
    const line = h('p', 'rules-last');
    line.append(window.DASH_APP.text.fill(h('span', 'rules-last-what'), mine ? `Last change here: ${mine.what}, ${S.ctx.when(mine.at)}` : 'Last change here: none yet', null, new Set(), 'notes'));
    if (mine && mine.undo && ctl() && lanesHeld(mine.undo, mine.lanes)) {
      const u = mine.undo, armed = S.armed === `undo:${JSON.stringify(u)}` ? undoSkips(u) : [];
      const b = button(armed.length ? undoLabel(armed) : 'Undo', 'btn-quiet', act, `Undo the last change here: ${mine.what}`,
        () => undoAsk(u, lanesStill(u, mine.lanes, () => undoRun(u, mine.what, mine.repo, undefined, mine.of, mine.at, mine.rec === true)), mine.repo));
      if (armed.length) { b.classList.add('board-danger'); b.dataset.armed = ''; }
      line.append(b);
    }
    return line;
  }
  // An Undo's steps u sent, from the line Last change here or from the line that says the change u undoes (what) was
  // done: the Undo of one setting is that setting's change, with its own Undo read from the record shown (as send's),
  // so the value undone can be put back; of a preset write, of many steps, or of a lower cap with the lanes it cut
  // (capEdit, parts/rules-lanes.js: a cap read back alone would not cut them again), "undid: <what>", with none. repo: the
  // project of the change (undoAsk sends it only while that project shows); again: the Undo a refused one keeps.
  // of: the change's steps of settings (undoesOf); at: its time in Last change here (lastWrite). Each step of a setting
  // goes with them (undoes, post()), and the engine, under the lock of its write, refuses it when that change, made
  // again now, would leave another value where the step writes (undokept(), lib/control.sh): a save made since (another
  // tab, a command) is kept, and the Board says so (run). An Undo with a step of `rules`, of a change the host answered
  // with its record (answered), reads the record of its project first, and one that record already shows moved
  // (rulesMoved) sends nothing and names the value now.
  function undoRun(u, what, repo, again, of, at, answered) {
    const where = S.from, to = repo || S.d.repo, check = of && of.length ? { of, at } : null;
    const steps = u.map((s) => (check && UNDO_CHECKED.has(s[0]) ? [s[0], s[1], s[2], check] : s));
    // rec: the record the Undo's own Undo is read from (undoOf): the one read first, else the one shown.
    const send = (rec) => {
      if (u.length !== 1 || u[0][0] === 'preset' || capEdit(u[0])) return run(steps, `undid: ${what}`, null, null, to, again);
      const [action, args] = u[0], back = undoOf(rec, action, list(args));
      return run(steps, words(action, args), null, back ? [back] : null, to, again);
    };
    const ruled = check && answered ? u.filter((s) => s[0] === 'rules') : [];
    if (!ruled.length) return send(ctl());
    if (S.out.has(to)) return wait();
    const no = (text, keep) => { say(`Not undone: ${text}`, keep ? again || null : null, where, to); return false; };
    return postTo('record', [], to).then((res) => {
      if (!res.rec) return no(`the Board could not read the rules again: ${S.ctx.refusal(res.said)}`, true);
      const x = rulesMoved(res.rec, ruled, of);
      if (!x) return send(res.rec);
      undoGone(to, at); draw();
      const now = undoOf(res.rec, 'rules', [x]);
      return no(`another save changed this rule since${now ? ` (now ${words(...now)})` : ''}. Undo would overwrite that save.`, false);
    }, () => no('the host did not answer.', true));
  }
  // The first rule k=v of the `rules` steps ruled of an Undo that the record rec shows moved since the change: one the
  // Undo would change whose value in rec is not the one the change's steps of (made again on rec) leave, as undokept()
  // checks it; a Never build label by whether the list holds it. Null when none.
  function rulesMoved(rec, ruled, of) {
    const left = of.filter((s) => s[0] === 'rules').reduce((r, s) => guessed(r, 'rules', list(s[1]))[0], rec);
    const at = (c, k) => (isArea(k) ? list(c.rules && c.rules.never).includes(k) : (c.rules || {})[k]);
    return ruled.flatMap((s) => list(s[1])).find((x) => {
      const k = String(x).split('=')[0];
      return !same(at(guessed(rec, 'rules', [x])[0], k), at(rec, k)) && !same(at(left, k), at(rec, k));
    }) || null;
  }
  // The actions of a setting whose Undo the engine checks (as UNDOACTS, lib/control.sh, and UNDO_ACTIONS,
  // dashboard_server_base.py), and the steps of them among a change's steps, each [action, args], as its Undo sends them.
  // A lanes step goes without its `from <lanes>` (lanesFrom, parts/rules-lanes.js): made again now, over the lanes it
  // already saved, that guard would fail and the engine would refuse every Undo of it.
  const UNDO_CHECKED = new Set(['rules', 'cap', 'lanes', 'guard', 'guard-5h', 'atonce', 'suite-mode', 'fix-session', 'build-prompt', 'suite-machine', 'judge', 'model',
    'reviewer', 'account', 'review-account', 'start', 'dep-guard', 'land-as', 'pr-merge', 'push-check', 'standing', 'split-limits', 'pick-models']);
  const unguarded = (action, as) => (action === 'lanes' && as.indexOf('from') > 0 ? as.slice(0, as.indexOf('from')) : as);
  const undoesOf = (steps) => steps.filter((s) => UNDO_CHECKED.has(s[0])).map((s) => [s[0], unguarded(s[0], list(s[1]).map(String))]);
  // Last change here of project repo loses its Undo when it is still the change of time at, whose Undo the engine refused
  // as another save changed its setting since: a later change's Undo, made since in this browser, stays.
  const undoGone = (repo, at) => {
    const all = lastAll();
    if (all[repo] && at && all[repo].at === at) { all[repo] = Object.assign({}, all[repo], { undo: null }); lastPut(all); }
  };
  const CAP0 = 6;  // the cap of control-defaults.json (CAP0 in paths.sh)
  // The line and the setup, made once, each in the page above the panels (before #grid): the line, then the setup.
  // Set up (or Review) moves the focus to the setup's title.
  function onbMake() {
    const h = S.ctx.h;
    OB.line = h('p', 'onboard-line');
    OB.line.id = 'onboard-line';
    OB.line.append(h('span', null, 'Conveyor is not set up for this repository yet.'),
      button('Set up', 'btn-primary', 'onboard-open', 'Set up Conveyor for this repository', () => {
        OB.later.delete(OB.repo); drawOnboard(true);
        if (OB.open) S.ctx.focusQuiet(OB.box.querySelector('.onboard-title'));
      }));
    const grid = document.getElementById('grid');
    OB.box = h('section', 'onboard');
    OB.box.id = 'onboard';
    const dlg = OB.box, title = h('h2', 'onboard-title'), note = h('p', 'board-note rules-note');
    dlg.setAttribute('aria-labelledby', 'onboard-title');
    title.id = 'onboard-title'; title.tabIndex = -1;
    note.setAttribute('aria-live', 'polite');
    const foot = h('div', 'onboard-foot');
    foot.append(h('span', 'onboard-count'), h('p', 'board-from help-line', 'Each rule shows the value of the preset or project picked on Step 0. With none, or for a rule that it does not set, a rule shows its value now when no rule is set yet (Build prompt shows its value now even when rules are set), else its default. Press the default to keep the default.'), button('Set up later', 'btn-quiet', 'onboard-later', 'Set up later: close the setup for this visit', () => onbClose(true)),
      button('Back', 'btn-quiet', 'onboard-back', 'Back to the step before', () => onbBack()),
      button('Next', 'btn-primary', 'onboard-next', 'Next step', onbNext));
    dlg.append(title, onbStudio(h('div', 'onboard-body'), note, foot));  // the rail on the left, the step on the right (rules-setup.js)
    OB.box.hidden = true;
    if (grid) grid.before(OB.line, OB.box); else document.body.append(OB.line, OB.box);
    // Every action here says what it did on the box's own line, and a change it sends is on the rule of its row
    // (OB.rule): the rule is set only when the host saved it (run()), so a check that sends nothing, a first click
    // that asks again, a draft or a refusal does not set it.
    // The Always accept row is part of the Judge's rule (onbDefault sets the kinds with it): a change there sets the
    // Judge, so Next does not send the Judge's defaults over the kinds just added.
    ['click', 'input', 'change', 'keydown', 'drop'].forEach((t) => {
      dlg.addEventListener(t, (e) => {
        S.from = ONB;
        const row = e.target.closest && e.target.closest('.rules-row'), k = row ? row.dataset.rule : null;
        OB.rule = k === 'judge-always' ? 'judge' : k;
      }, true);
      dlg.addEventListener(t, () => { OB.rule = null; });
    });
    // The control focused last, focused again when a redraw replaced it (onbDraw).
    dlg.addEventListener('focusin', (e) => { if (e.target.dataset && e.target.dataset.act) OB.act = e.target.dataset.act; });
    // A click on the choice shown selected of a rule not yet set, its default (or the value copied from a project),
    // sends that value: the Rules tab's control sends nothing for the value in force. A selected Build choice (each is, at the default) keeps the
    // default too, rather than turning that choice off: once the rule is set, a click toggles it as on the Rules tab.
    // The Judge's rare-case levels are not part of its default: a pressed level is the record's, and a click takes it out. Nor is a kind picked in the Lanes tray a choice: pressed, it waits for a lane, and a click drops the pick. A dollar row's preset or Off closes its Other and its error first (usdShut), as on the Rules tab, so no draft is left. Nor is a dollar row's open Other a value: pressed, it holds the draft, and a click keeps it.
    const body = dlg.querySelector('.onboard-body');
    body.addEventListener('click', (e) => {
      const b = e.target.closest && e.target.closest('.rules-tog[aria-pressed="true"]:not([data-act^="judge-rare-"]):not([data-act^="lanes-kind-"]):not([data-act^="usd-other-"])'), row = b && b.closest('.rules-row');
      if (!row || b.disabled || OB.set.has(row.dataset.rule)) return;
      e.stopPropagation();
      const k = row.dataset.rule, name = row.querySelector('.board-label').textContent; if (usdShut(k)) onbDraw(); onbConfirm(k, name);
    }, true);
    // A control that sends nothing (a first click that asks again) is drawn again; not a pick list, an input or a label
    // (a list closes when it is replaced; a radio's or a box's change fires after the click, and not once it is replaced).
    body.addEventListener('click', (e) => {
      if (!(e.target.closest && e.target.closest('select, input, label')) && OB.open) onbDraw();
    });
  }

  // Controls that change nothing (the searches, the grouping, the rules' index, the issue filters and picks, and showing
  // more) stay on while a change is out.
  const STILL = new Set(['list-more', 'list-all', 'pick', 'pick-all', 'rules-find', 'rules-modified']
    .concat(IFILTERS, SETS.map(([k]) => `rules-set-${k}`)));
  // Ends each draw of a Rules panel and the setup: its long texts as parts (ctx.textParts); while a change is out, controls off.
  const lock = (root) => { S.ctx.textParts(root); if (S.busy) root.querySelectorAll('button, input, select').forEach((b) => { if (!STILL.has(b.dataset.act)) b.disabled = true; }); };
  // The panels drawn from the one Rules part, in their default order: [id, title, width, its sections, its count,
  // where it is: {tab, order, closed} (the Rules tab when it has none: panel() in app.js)]. Each has its own line
  // (.rules-note: say) under its sections.
  // Presets (parts/rules-presets.js) is the tab's first panel, above Rules (redesign B, #1885).
  const PANELS = [
    [`${PART}-presets`, 'Presets', 'full', () => [presetsPanel()],
      (d) => { const b = presetsShown(d); return b && Array.isArray(b.presets) ? b.presets.length : null; }, { order: 0 }],
    [PART, 'Rules', 'full', () => [head(), index(rules())], undefined, { order: 1 }],
    [`${PART}-produce`, 'Queue forecast', 'small', (all) => [produce(all)], undefined, { tab: 'overview', order: 14, closed: true }],
    [`${PART}-prices`, 'Model prices', 'full', () => [pricesSection()]],
    [`${PART}-issues`, 'All open issues', 'full', () => [issuesSection()], undefined, { tab: 'overview', order: 7, closed: true }],
  ];
  // An Undo on a note line armed by undoAsk whose arming ended (timed out, or another armed): the page's reload waits
  // on each [data-armed] outside a collapsed panel (busy() in app-feed.js).
  function disarmOld() {
    [...Array.from(S.at.values(), (p) => p.el), OB.box, document.getElementById('rules-undo-bar')].forEach((el) => {
      if (el) el.querySelectorAll('.rules-note [data-act="undo"][data-armed]').forEach((b) => {
        if (b.dataset.armed !== S.armed) { delete b.dataset.armed; b.classList.remove('board-danger'); b.textContent = 'Undo'; }
      });
    });
  }
  // Draws the tab's panels (only: the one panel with that id), each in the place the page gave it (S.at); a collapsed one when it opens (ctx.later; S.shown forgets it: render).
  // A collapsed one keeps no [data-armed] (a two-click button waiting, as the page's reload does: busy()): no draw
  // takes it off when its arming ends, and no click can confirm it there. Its draw on open arms it again if S.armed still names it.
  // The Undo on its note line is the one kept: the note is not drawn again on open, and disarmOld, which reads every
  // panel, collapsed or not, puts back its label and takes its mark off once its arming ends. Its mark holds no reload
  // while the panel is collapsed (busy() in app-feed.js skips [data-collapsed="true"]).
  function draw(only) {
    // Show at every project: a panel shows the project choice (its own ctx says so; S.ctx may be the setup's), and no
    // draw (a reply that came back, the suite machine's check) puts a project over it. The setup is drawn all the same.
    const folded = (id, el) => { S.shown.delete(id); el.querySelectorAll('[data-armed]').forEach((b) => { if (!b.matches('.rules-note [data-act="undo"]')) delete b.dataset.armed; }); return false; };
    const h = S.ctx.h, at = Array.from(S.at).filter(([id, p]) => (!only || id === only) && !p.ctx.picking() && (!p.ctx.later() || folded(id, p.el)));
    disarmOld();
    // No record on the host's main, and another to pick (under Show in the machine head): nothing until one is picked.
    if (S.d.repo === null) {
      at.forEach(([, p]) => p.el.replaceChildren(S.ctx.state('empty', 'No rules to show', 'Conveyor did not run on this project on the build machine yet, so it has no rules. Pick a project under Show, above the tabs.')));
      drawOnboard();
      return;
    }
    // The setup above the Rules panels is drawn from the same record (a change sent from it or from a panel shows in both).
    // Not while the tab in view shows the project choice: a reply that came back after a switch to it (key 4) opened
    // the setup over the choice.
    if (!only && !(S.choosing && S.choosing())) drawOnboard();
    // The focus a control had comes back to the control with the same action (on the same issue, in the same group,
    // in the same panel), if it is still there. While a change is out its control is off and cannot take the focus: it
    // is kept, and given back when the controls are on again.
    const a = document.activeElement && document.activeElement.dataset ? document.activeElement : null;
    const from = a ? Array.from(S.at).find(([, p]) => p.el.contains(a)) : null;
    const item = from && a.closest('[data-issue]'), grp = from && a.closest('[data-group]');
    const keep = (from && a.dataset.act ? { panel: from[0], act: a.dataset.act, issue: item ? item.dataset.issue : null, group: grp ? grp.dataset.group : null } : null) || S.keep;
    S.keep = null;
    const all = held();
    at.forEach(([id, { el, ctx }]) => {
      if (!el.querySelector('.rules')) {
        const note = h('p', 'board-note rules-note');
        note.setAttribute('aria-live', 'polite');
        el.replaceChildren(h('div', 'rules'), note);
      }
      // Queue forecast and the Presets list scroll inside (ct-shell.css): a snapshot or a redraw keeps their place.
      const tops = ['.rules-produce', '.pre-tscroll'].map((sel) => { const was = el.querySelector(sel); return [sel, was ? was.scrollTop : 0]; });
      // Its sections are put in place (parts/rules-place.js): a kept row stays the node it is, with its new text.
      placed(el.querySelector('.rules'), () => PANELS.find((x) => x[0] === id)[3](all), lock, ctx);
      tops.forEach(([sel, top]) => { const out = el.querySelector(sel); if (out) out.scrollTop = top; });
      S.shown.set(id, filtersOf(S.ctx));
    });
    refocus(at, keep, from); if (shared.paintViews) shared.paintViews();  // then the tab's views, counts and preset (parts/rules-studio.js)
  }
  // The control that had the focus (keep) has it again, if it is still in a panel drawn now (at); one in a panel
  // not drawn now (from is empty) is kept for later. Its action is matched as text: a Card Spine box's names its file.
  function refocus(at, keep, from) {
    const to = keep && at.find(([id]) => id === keep.panel);
    if (to) {
      const el = to[1].el;
      const scope = keep.group !== null && keep.group !== undefined ? Array.from(el.querySelectorAll('[data-group]')).find((g) => g.dataset.group === keep.group) : el;
      let again = (!scope ? [] : keep.issue ? Array.from(scope.querySelectorAll(`[data-issue="${keep.issue}"]`)) : [scope]).flatMap((r) => Array.from(r.querySelectorAll('[data-act]'))).find((x) => x.dataset.act === keep.act) || null;
      // Save and Cancel of Pick settings are off once nothing is left to save: the focus goes to the setting's switch.
      if (scope && (!again || again.disabled) && /^pick-(save|cancel)$/.test(keep.act)) again = scope.querySelector('[data-rule="pick"] [aria-pressed="true"]');
      if (again && !again.disabled) S.ctx.focusQuiet(again);
      else if (S.busy && again) S.keep = keep;
    } else if (keep && !from) S.keep = keep;  // kept for a panel not drawn now
  }
  // Each of the tab's panels (only: the one panel with that id, as draw) works its length out again: rows came or went
  // (a group opened, a search typed). Each one measured has its cut worked out anew (clip(), parts/app-layout.js).
  const relength = (only) => S.at.forEach((p, id) => { if (!only || only === id) p.ctx.relength(); });
  // What the parts of this file hold (parts/rules-*.js; boot.js loads them before the panels): each is given what
  // it uses from here and from the parts before it, and gives back what the others use. A kept lane's handlers use on.
  const { placed, on } = window.DASH_APP.use('rules-place'), shared = { on, AREA, KIND, MODEL, KINDS_MAX, RELEASE_MAX, DEPENDS_MAX, STANDING, ROWCOPY, batchSize, BATCH_SIZES, batchEntries, SETS, partOf, ARM_MS,
    KNOWN_KINDS, GUARDS, BUILDS, ROLES, OTHER, S, ONB, BAR, OB, num, list, ctl, same, plural, prio, pre,
    isArea, areaName, depKnown, landNow, landKnown, PRMERGE, prNow, prKnown, pushCheckOn, why, undoOf, serenaArg, draftOf,
    draftPut, draftDrop, say, run, button, lastRead, lastLine, HELD, IFILTERS, limitsLine, CAP0, onbMake, lock, draw, relength, PANELS, placed };
  Object.assign(shared, window.DASH_APP.use('rules-prices', shared), window.DASH_APP.use('seat-menus'));  // seat-menus: of parts/board-seats.js, with no state
  Object.assign(shared, window.DASH_APP.use('rules-moves', shared));
  const suite = window.DASH_APP.use('rules-suite', shared);
  Object.assign(shared, suite, window.DASH_APP.use('rules-spine', shared));
  Object.assign(shared, window.DASH_APP.use('rules-lanes', shared), window.DASH_APP.use('rules-modelfind', shared));
  Object.assign(shared, window.DASH_APP.use('rules-presets', shared));
  Object.assign(shared, window.DASH_APP.use('rules-rows', shared));
  Object.assign(shared, window.DASH_APP.use('rules-produce', shared));
  Object.assign(shared, window.DASH_APP.use('rules-setup', shared));
  const { MOVES, moveMark, readOf, moveJudge, guessed, tabLine, post: postTo, words, keptWhat, undoSkips, undoLabel, undoAsk, guarded, rareLevels, rareArgs,
    held, rules, index, produce, STATES, ISORTS, IBY, filtersOf, openIssues, issueChoice, shownIssues,
    pinnedFirst, bulk, orderBack, orderUndoOld, issueRow, savedShown, standingShown, pickShown, splitShown, pricesShown, presetsSavedFor, presetsShown, presetsAfter, applied, pricesSection,
    onbSet, onbConfirm, onbClose, onbNext, onbBack, onbStudio, onbDraw, drawOnboard, onbLead,
    presetsPanel, presetHeard, capEdit, capOne, lanesLeft, lanesFrom, lanesHeld, lanesStill, usdShut, spineKey } = shared;

  function saveStanding(view, read, [kind, value], at) {
    const over = list(standingShown(view, read)).filter((x) => x !== kind);
    if (value === 'on') over.push(kind);
    S.standingSaved.set(view.repo, { repo: view.repo, for: view.standing, at, over });
  }
  window.DASH_APP.part('drawer-standing', ({ ctx, board, standing }) => {
    const view = { repo: board?.repo, standing }, read = readOf(board, ctx);
    return {
      standing: standingShown(view, read),
      kinds: DRAWER_STANDING,
      showSaved: (saved, value) => savedShown(saved, value, view, read),
      save(args, at) {
        saveStanding(view, read, args, at);
        if (S.d?.repo === view.repo) draw();
      },
    };
  });
  // The part as text without the readAt of each project's view (the part's own and each of others'), worked out once a part, then the Tests part's Card Spine (spineKey, rules-spine.js).
  const noRead = (p) => (p && typeof p === 'object' && !Array.isArray(p) ? Object.assign({}, p, { readAt: undefined }) : p);
  function bareOf(d) {
    if (S.bareFor && S.bareFor[0] === d) return S.bareFor[1];
    const o = d && d.others && typeof d.others === 'object' ? Object.fromEntries(Object.entries(d.others).map(([k, v]) => [k, noRead(v)])) : undefined;
    const key = JSON.stringify(Object.assign(noRead(d) || {}, o ? { others: o } : {})) + spineKey();
    S.bareFor = [d, key];
    return key;
  }

  // A new snapshot is the record and what it produces. It replaces the record the host answered with once the
  // collector began it at or after the answer (both times are the page host's clock); one begun before it would show
  // the old value, however late it arrives (Judge On would show Off again), and is turned away while the answer stands
  // and after: the answer's time stays the floor. A snapshot begun at or after a timed answer replaces it, even when it
  // holds a value a setting changed here replaced (the command set it again since). An answer with no time is replaced
  // by the next snapshot that holds no value a setting changed here replaced (S.was): one that holds one is taken as
  // read before the change. A change still out is replaced by none. The part holds every project on the host: the one the address picks is drawn; another picked
  // starts with nothing selected, open or asked. A project's changes, answers and refusals are kept while another is
  // drawn; one whose answer a snapshot has replaced keeps that snapshot's record until one begun at or after the
  // answer, so picking it again does not show an older snapshot's value.
  // Every panel of the tab is drawn from the same part: the first of them to get a snapshot takes it and draws them
  // all; the others, given the same snapshot for the same project, draw only themselves.
  const render = (id) => (el, d, ctx) => {
    // This panel shows S.d already, with the filters the address holds now (Back or Forward can bring others), and no ?rule= or ?group= to read.
    const drawn = S.at.has(id) && S.at.get(id).el === el && !!el.querySelector('.rules') && S.shown.get(id) === filtersOf(ctx) && !ctx.param('rule') && !ctx.param('group');
    S.at.set(id, { el, ctx });
    // The panel acted in last (S.from), for the line that says what the action did (say): heard before the control's own handler.
    if (!S.heard.has(el)) { S.heard.add(el); ['click', 'input', 'change', 'keydown', 'drop'].forEach((t) => el.addEventListener(t, () => { S.from = id; }, true)); }
    take(d, ctx, id, drawn);
  };
  // True while a value saved here for the project shown (savedShown) still waits on a snapshot read after it.
  const savedWaits = () => !!S.d && !!(savedShown(S.standingSaved.get(S.d.repo), S.d.standing) || savedShown(S.priceSaved.get(S.d.repo), S.d.prices)
      || savedShown(S.pickSaved.get(S.d.repo), S.d.packPick) || savedShown(S.splitSaved.get(S.d.repo), S.d.packSplit)
      || !!presetsSavedFor());
  // A value saved here (savedWaits) or another project's answer in Presets (presetHeard) that the snapshot d still
  // waits on: a snapshot read before it must not draw over it.
  function waits(d, ctx) {
    return !!S.d && (savedWaits() || presetHeard(d, ctx));
  }
  // A snapshot d, from the panel id (drawn: it shows S.d already), or from the setup above the Rules panels (id null).
  function take(d, ctx, id, drawn) {
    const view = ctx.project(d), read = readOf(view, ctx);
    if (S.raw && S.raw[0] === d && S.raw[1] === read && S.raw[2] === view.repo) {
      // A panel that shows a part with the same content (S.idle: the part that drew nothing, with the Card Spine then
      // shown, and the Spine each panel drew since) draws nothing either; a Tests part alone that brings a new Spine or
      // run time draws it (spineKey), and a later one that brings back the Spine before it draws it again.
      const spine = spineKey(), idle = S.idle && S.idle[0] === d ? S.idle : null;
      if (drawn && idle && (idle[2].has(id) ? idle[2].get(id) : idle[1]) === spine) return;
      if (idle) idle[2].set(id, spine);
      draw(id || undefined); return;
    }
    // A part that differs from the one drawn only in when its records were read (readAt, new on every refresh) draws
    // nothing while no change, turned-away snapshot, moved row, saved value or answer (waits) waits on that time:
    // drawing it again replaced an open select (Group by) for the same content (issue 294). It is still the part drawn (S.raw).
    const key = bareOf(d), saved = waits(d, ctx);
    if (drawn && S.d && S.bare === key && view.repo === S.d.repo && !(S.ctl || S.turned || S.moved.size || saved)) {
      S.raw = [d, read, view.repo]; S.d = view; S.read = read; S.ctx = ctx;
      S.idle = [d, spineKey(), new Map()];
      suite.suiteAgain(ctl());
      return;
    }
    S.idle = null;
    S.bare = key;
    S.raw = [d, read, view.repo];
    // The machine's cores kept, whichever project is drawn (only the part's top names them); null from an older engine.
    S.cores = d && d.cores && typeof d.cores === 'object' && Array.isArray(d.cores.reserved) ? d.cores : null;
    if (S.d && view.repo !== S.d.repo) {
      S.picked.clear(); S.open.clear(); S.armed = null; S.turned = false; S.dep = null;
      const pin = !S.ctl && S.floor !== null ? ctl() : null;
      S.kept.set(S.d.repo, { ctl: pin || S.ctl, ctlAt: pin ? S.floor : S.ctlAt, was: S.was, guessed: S.guessed, floor: S.floor, refused: S.refused });
      Object.assign(S, { ctl: null, ctlAt: null, was: {}, guessed: false, floor: null, refused: null }, S.kept.get(view.repo));
      S.kept.delete(view.repo);
    }
    S.ctx = ctx; S.read = read;
    if (S.d && !S.ctl && S.floor !== null && read !== null && read < S.floor) { S.turned = true; draw(); return; }
    const rec = view.control && typeof view.control === 'object' ? view.control : {};
    // A snapshot begun at or after the answer read the record after the change: a replaced value it holds was set
    // again since (by the command), and is shown. With no time for the answer, one that holds a replaced value is
    // taken as read before the change.
    const fresh = S.ctlAt === null ? !Object.keys(S.was).some((k) => same(rec[k], S.was[k])) : read !== null && read >= S.ctlAt;
    if (S.ctl && !S.guessed && fresh) {
      if (S.ctlAt !== null) S.floor = S.ctlAt;
      S.ctl = null; S.ctlAt = null; S.was = {};
    }
    S.d = view; S.turned = false;
    moveJudge(view, read);
    draw();
  }

  PANELS.forEach(([id, title, size, , count, at]) => window.DASH_APP.panel({
    id,
    title,
    size,
    count,
    tab: (at && at.tab) || 'rules',
    order: at && at.order,
    closed: !!(at && at.closed),
    part: PART, reads: id === PART ? ['tests'] : undefined,  // its Card Spine row shows the Tests part's (parts/rules-spine.js)
    // Rules takes the grid's whole width: beside another panel its label columns left a rule's help a word a line
    // (#1038); Presets too, its list and the preset picked side by side. A kept layout's other width is read as full.
    widths: id === PART || id === `${PART}-presets` ? ['full'] : undefined,
    // Presets was below Rules, beside the panels it replaced: a layout kept then still names them, and Presets moves up.
    movedFrom: id === `${PART}-presets` ? [`${PART}-preview`, `${PART}-preset-edit`, `${PART}-preset-projects`] : undefined,
    rows: 'all',
    // Its rows: each rule, the figures, the next issues and each group of rules (so its length can be set).
    rowSelector: '.rules-row, .rules-stats, .rules-next, .rules-group',
    isEmpty: (d) => d.repo === null && !(Array.isArray(d.repos) && d.repos.length),
    empty(el, ctx) { el.append(ctx.state('empty', 'No rules to show', 'Conveyor did not run on this project on the build machine yet, so it has no rules. Start Conveyor there, and they show here.')); },
    error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read the rules', message)); },
    render: render(id),
    // The Rules tab's mark: 1 while the project in view is not set up (its record has onboarded null, or one that
    // confirms no rule); a record with no onboarded key (an older engine) is never asked.
    attention: id === PART ? (d) => {
      const c = (S.ctx ? S.ctx.project(d) : d).control;
      return c && typeof c === 'object' && Object.prototype.hasOwnProperty.call(c, 'onboarded') && !list(c.onboarded && c.onboarded.rules).length ? 1 : 0;
    } : undefined,
    // A part equal to the one drawn last, in a snapshot begun at another time, is weighed like any other while an
    // answer is shown or a snapshot was turned away (as the Board's).
    same(el, d, ctx) {
      const read = readOf(ctx.project(d), ctx);
      if ((S.ctl || S.turned || S.moved.size) && read !== S.read) render(id)(el, d, ctx);
    },
  }));
  // The setup, drawn on each draw of the head whichever tab is shown (drawOnboard shows it on the Rules tab only): the part the Rules tab drew already, or a copy of it (same read, same content), is not taken again. A part not read hides it.
  window.DASH_APP.overlay({
    part: PART,
    draw(d, ctx) {
      // With the project choice shown (no ?project= and more than one project), the project left in ?repo= is not
      // the one in view: no setup opens over the choice.
      S.choosing = ctx.picking;
      if (!d || ctx.picking()) { if (OB.box) { OB.open = false; ctx.setHidden(OB.box, true); ctx.setHidden(OB.line, true); } return; }
      // The part drawn, or a copy of it (#1972: taken, it drew every Rules panel again), draws the setup and checks the suite machine again (a login made in a terminal turns Check on); another project of it (Show since) is taken, as drawn: a part new only in its read time draws no Rules panel (take), as a collapsed one, not drawn (app-feed.js, draw()), may not have taken it first.
      if (S.raw && S.raw[2] === ctx.project(d).repo && (S.raw[0] === d || (S.raw[1] === readOf(ctx.project(d), ctx) && bareOf(d) === S.bare))) { drawOnboard(false, true); suite.suiteAgain(ctl()); return; }
      take(d, ctx, null, true);
    },
  });
  window.DASH_APP.use('rules-studio', shared);  // the tab's views, an overlay after the setup's: each draw reads the project it took (parts/rules-studio.js)
}());
