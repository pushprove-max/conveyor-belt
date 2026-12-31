// SPDX-License-Identifier: Apache-2.0
// The Rules tab's setup of a repository not yet onboarded. Part of panels/rules.js, which asks for it by name
// (DASH_APP.use) and gives it what it uses; boot.js loads it before the panels.
(() => {
  'use strict';
  // What this part uses of panels/rules.js, set when rules.js asks for the part (DASH_APP.part, at the end).
  let BUILDS, SETS, partOf, S, ONB, OB, num, list, ctl, landNow, pushCheckOn, words, run, button, rules, CAP0, onbMake,
    lock, say, ROWKEYS, REVIEW_ROWS, ROWKEYS_EXTRA, undoOf, PRMERGE, standingShown, splitShown, pickShown, presetsShown, shownCopy, pickModels, ROLES, reviewsNow, countOf;
  let shared0;  // the shared parts themselves, for what a later part adds (leaveSetup: parts/rules-studio.js)

  // ---- the setup of a repository not yet onboarded ----
  // It asks every row the Rules tab draws (rules()) but those NOT_ASKED names. Its steps are the Rules groups (SETS of
  // panels/rules.js), in SETS's order, each with the rows of its parts by their rule, under
  // the part's heading (partOf); a row no group has (a rule added to the Rules tab later) is asked in a last step,
  // Other rules. At most 8 steps.
  const OTHER_STEP = 'Other rules';
  // The steps as [name, its rules], from SETS, in its order.
  const onbGroups = () => SETS.map(([, name, , parts]) => [name, parts.flatMap((x) => x.slice(2))]);
  // Each key of control-defaults.json that no Rules tab row sets (a row's data-keys: ROWKEYS, rules-moves.js), with why it is not asked;
  // and the rows not asked: cores and the five Self-heals rows. The pack's own setup
  // answers stay with /conveyor-belt:setup.
  const NOT_ASKED = {
    mode: 'the loop\'s state: run, pause or stop',
    pauseUntil: 'state: when a timed pause ends and the loop resumes',
    held: 'the queue\'s state: the issues held now',
    order: 'the queue\'s state: the issues pinned now',
    now: 'the queue\'s state: the issues control now puts on the belt at the next pick',
    cards: 'state: the seats set on one card',
    audits: 'set in Code Audits or with conveyor.sh control audits <scanner|default>',
    filing: 'state: set while a Foreman command files issues',
    forced: 'state: the issues let past their open dependencies',
    onboarded: 'the setup\'s own record',
    preset: 'state: the Rules preset in force, set by the preset bar; the rules it sets are asked by their own rows',
    released: 'state: when each issue was last released',
    signin: 'state: why the loop paused itself',
    startHeld: 'state: the spans in which new issues started held',
    startSeen: 'state: the issues Your new issues start in and Collaborators\' issues start in have had their say on',
    'start-outside': 'a row that sets nothing: an outside issue always starts held',
    testsFrom: 'state: the start of the test history, set on the Tests page',
    tests: 'the Tests seat, set on the Tests page',
    relnotes: 'set release notes for the project on the Rules tab after setup',
    fix: 'no row sets it: the card\'s builder repairs review findings unless the record names a seat of its own',
    testFix: 'no row sets it: the card\'s builder repairs failed tests unless the record names a seat of its own',
    cores: 'a row, not a key: the build machine\'s reserved cores, for every project', reviewstops: 'a row that sets nothing: why the last 50 cards stopped reviewing',
    'suite-setup': 'child row of Release suite runs on',
    'suite-machines': 'child row of Release suite runs on',
    'suite-workflow': 'child row of Release suite runs on',
    'suite-connection': 'child row of Release suite runs on',
    'rules.blockrun': 'no row sets it: conveyor.sh control rules blockrun=<0-100> sets how many cards blocked in a row pause the picks',
    'rules.p2followups':'no row sets it: conveyor.sh control rules p2followups=queue|hold|batch sets what Conveyor does with the follow-ups of a review with no P0 or P1 finding',
    codexGuard: 'no row sets it: conveyor.sh control codex-guard <1-100|off> sets the weekly Codex usage guard',
    codexGuard5h: 'no row sets it: conveyor.sh control codex-guard-5h <1-100|off> sets the five-hour Codex usage guard',
    judgeLight: 'no row sets it: conveyor.sh control judge light <model> [effort] sets the light judge, and default takes it off',
    defaults: 'Conveyor reads the model defaults from control-defaults.json outside the control record',
    'heals-check-first': 'each Self-heals step starts on its default model',
    'heals-check-second': 'each Self-heals step starts on its default model',
    'heals-fix-fixer': 'each Self-heals step starts on its default model',
    'heals-fix-judge': 'each Self-heals step starts on its default model',
    'heals-fix-second': 'each Self-heals step starts on its default model',
    pushCi: 'machine-local override for push.ci, set on Rules -> Landing & push when push.ci is configured',
    'push-ci': 'machine-local override for push.ci, set on Rules -> Landing & push when push.ci is configured',
    cardChecksWorkflow: 'no row sets it: conveyor.sh control card-checks workflow <path|clear> sets the card checks workflow path',
    cardChecksPaths: 'no row sets it: conveyor.sh control card-checks paths <path>...|clear limits card checks to matching paths',
    cardChecksWait: 'no row sets it: conveyor.sh control card-checks wait <1-20> sets how many cards wait on checks at once',
    cardChecksRepair: 'no row sets it: conveyor.sh control card-checks repair <on|off> turns automatic check repair on or off',
    deployChecksWorkflow: 'no row sets it: conveyor.sh control deploy-checks workflow <path|clear> sets the deployment test workflow path',
    pushChecks: 'no row sets it: conveyor.sh control push-checks <name>...|clear sets the checks to wait for after a push',
    account: 'managed inside Rules -> Models & AI -> Accounts with atomic Save',
    'review-account': 'managed inside Rules -> Models & AI -> Accounts with atomic Save',
    'codex-account': 'managed inside Rules -> Models & AI -> Accounts with atomic Save',
    'codex-guard': 'managed inside Rules -> Models & AI -> Accounts with atomic Save',
    'claude-guard-pool': 'managed inside Rules -> Models & AI -> Accounts with atomic Save',
  };
  const GUARD0 = 98;  // the guard of control-defaults.json
  const DEFAULT_OFF = new Set(['push', 'visible', 'flakyheld', 'docsweeps', 'harmbatch', 'healbatch', 'nightly', 'p3fix']);
  const own = (o, k) => !!o && typeof o === 'object' && Object.prototype.hasOwnProperty.call(o, k);
  // The record c has key k of control-defaults.json (rules.<key>: a key of its rules).
  const hasKey = (c, k) => (k.startsWith('rules.') ? own(c.rules, k.slice(6)) : own(c, k));
  // A rule the project's engine has: one whose switch is drawn disabled for an older engine (rules()) is not asked.
  function onbHas(k, c) {
    const r = c.rules && typeof c.rules === 'object' ? c.rules : {};
    if (DEFAULT_OFF.has(k)) return typeof r[k] === 'boolean';
    if (k === 'split') return ['off', 'shadow', 'on'].includes(r[k]);
    if (k === 'dep-guard') return typeof c.depGuard === 'boolean';
    if (k === 'push-check') return typeof S.d.pushCheck === 'boolean';
    return true;
  }
  // The rows the setup asks of the record c (the record in force), by their rule: each row the Rules tab draws but
  // one NOT_ASKED names and Always accept (asked with the Judge). A row that sets keys (its data-keys) is asked when one
  // of them is in the record, whatever its controls: an engine
  // whose record has none of them lacks the rule. A row that sets none is asked unless its controls are all drawn
  // disabled (for an older engine); with no control at all (Account, with no other account on the host) it is asked:
  // its default button still sets it. The draw is a probe (S.probe): a row starts no check of its own for it (the
  // Release suite's devbox check).
  function onbAsked(c) {
    let drawn;
    S.probe = true;
    try { drawn = Array.from(rules().querySelectorAll('.rules-row')); } finally { S.probe = false; }
    const asked = drawn.filter((row) => {
      const k = row.dataset.rule, ks = (row.dataset.keys || '').split(' ').filter(Boolean), ctls = Array.from(row.querySelectorAll('button, select, input'));
      return !own(NOT_ASKED, k) && k !== 'judge-always' && onbHas(k, c)
        && (ks.length ? ks.some((x) => hasKey(c, x)) : !ctls.length || ctls.some((x) => !x.disabled));
    }).map((row) => row.dataset.rule);
    // In the steps' order (onbGroups'), then the rows of Other rules as the Rules tab draws them.
    const named = onbGroups().flatMap(([, ks]) => ks), at = (k) => (named.includes(k) ? named.indexOf(k) : named.length);
    return asked.filter((k, i) => asked.indexOf(k) === i).sort((a, b) => at(a) - at(b));
  }
  // The rules the record c does not say were confirmed. An engine whose record has no onboarded key cannot save the
  // setup: it is never asked there.
  // The setup, the initial view and its count share one row probe during a synchronous paint.
  let probe;
  function onbTodo(c) {
    if (!own(c, 'onboarded')) return [];
    if (!probe || probe.record !== c || probe.view !== S.d) {
      probe = { record: c, view: S.d, asked: onbAsked(c) };
      window.queueMicrotask(() => { probe = null; });
    }
    const confirmed = list(c.onboarded && c.onboarded.rules);
    return probe.asked.filter((k) => !confirmed.includes(k));
  }
  // The steps of the rules asked (OB.keys): each of onbGroups with a rule asked, then Other rules with the rest.
  function onbSteps(keys = OB.keys) {
    const groups = onbGroups(), named = groups.flatMap(([, ks]) => ks), rest = keys.filter((k) => !named.includes(k));
    return groups.map(([name, ks]) => [name, ks.filter((k) => keys.includes(k))]).concat([[OTHER_STEP, rest]]).filter(([, ks]) => ks.length);
  }
  // The repository as owner/repo, from its GitHub/GHES address (repoUrl); else the project's name.
  const onbSlug = () => S.ctx.text.ownerRepo(S.d.repoUrl) || S.d.repo;
  // Each rule's default, in words; the changes that set it, sent as the Rules tab sends them, whatever the record holds
  // (none only for a Never build list that is empty already: no command sets it); and the record c with the rule at
  // its default (control-defaults.json: a record with no setting). A rule with
  // no default here (one added to the Rules tab later) has no words, nothing to send and the record as it is: the box
  // keeps it as shown.
  function onbDefault(k, c) {
    const r = c.rules && typeof c.rules === 'object' ? c.rules : {}, m = S.d.modelSettings || {};
    const at = (o, rules) => Object.assign({}, c, o, rules ? { rules: Object.assign({}, r, rules) } : {});
    const role = (key) => { const s = m[key] && typeof m[key] === 'object' ? m[key] : {}; return s.default || (s.modelFrom === 'seed' ? s.model : null) || 'the pack\'s model'; };
    return onbRuleDefault(k, r, at) || onbSettingDefault(k, at, role);
  }
  // onbDefault of a rule of the record's rules (r): What to build, Never build, Push on landing, Approve visible
  // changes, Flaky-test issues start held, Automatic docs sweeps, Harm batches, Self-heals batches, Split large issues,
  // Follow-up depth, the review rules; null for another. at: the record with that rule at its default.
  function onbRuleDefault(k, r, at) {
    if (k === 'build') return [BUILDS.map(([, n]) => n).join(', '), [['rules', BUILDS.map(([b]) => `${b}=on`)]], at({}, Object.fromEntries(BUILDS.map(([b]) => [b, true])))];
    if (k === 'never') {
      const n = list(r.never), steps = [];
      for (let i = 0; i < n.length; i += 10) steps.push(['rules', n.slice(i, i + 10).map((a) => `${a}=on`)]);
      return ['none', steps, at({}, { never: [] })];
    }
    if (DEFAULT_OFF.has(k)) return ['Off', [['rules', [`${k}=off`]]], at({}, { [k]: false })];
    // Split large issues: on, as control-defaults.json has it.
    if (k === 'split') return ['On', [['rules', ['split=on']]], at({}, { split: 'on' })];
    // Follow-up depth: 3, as control-defaults.json has it.
    if (k === 'followupdepth') return ['3', [['rules', ['followupdepth=3']]], at({}, { followupdepth: 3 })];
    // Quiet hours: off (null), as control-defaults.json has it.
    if (k === 'quiet') return ['Off', [['rules', ['quiet=off']]], at({}, { quiet: null })];
    // The review rules: the value in force (the record's, else the pack's, else 3, 1 and On), kept with nothing sent, as
    // no command puts a rule back to the pack's.
    if (REVIEW_ROWS.includes(k)) { const v = reviewsNow(r, S.d.packReviews); return [k === 'minorstop' ? (v.minorStop ? 'On' : 'Off') : String(k === 'reviewsmax' ? v.max : v.min), [], at({})]; }
    return null;
  }
  // onbDefault of a setting that is not one of the record's rules. role(key): a seat's default model, in words.
  function onbSettingDefault(k, at, role) {
    if (k === 'dep-guard') return ['On', [['dep-guard', ['on']]], at({ depGuard: true })];
    // Fix session: resume, as control-defaults.json has it.
    if (k === 'fix-session') return ['Resume', [['fix-session', ['resume']]], at({ fixSession: 'resume' })];
    // Build prompt: full, as a record without buildPrompt reads it (`control build-prompt`).
    if (k === 'build-prompt') return ['Full', [['build-prompt', ['full']]], at({ buildPrompt: 'full' })];
    // Land as and Test before a push: the pack's value, which a record with no setting takes. Each sends its default
    // (`land-as default`, `push-check default`), so the record names no setting and a later change to the pack's
    // push.landAs or push.check takes effect.
    if (k === 'land-as') return [landNow(null) === 'pr' ? 'Pull request' : 'Main', [['land-as', ['default']]], at({ landAs: null })];
    if (k === 'push-check') return [pushCheckOn(null) ? 'On' : 'Off', [['push-check', ['default']]], at({ pushCheck: null })];
    if (k === 'start') return ['Queue', [['start', ['queue']]], at({ start: 'queue' })];
    if (k === 'start-collaborator') return ['Held', [['start', ['collaborator', 'held']]], at({ startCollaborator: 'held' })];
    if (k === 'builder') return [role('builder'), [['model', ['default']]], at({ model: null })];
    if (k === 'reviewer') return [role('reviewer'), [['reviewer', ['default']]], at({ reviewer: null })];
    // The judge's default is on, on its default model, and always accepting no kind.
    if (k === 'judge') return [`On, ${role('judge')}, skip P0/P1`, [['judge', ['on']], ['judge', ['default']], ['judge', ['skip-p01', 'on']], ['judge', ['always']]], at({ judgeOn: true, judge: null, judgeSkipP01: true, judgeAlways: [] })];
    if (k === 'account') return ['the build machine\'s own login', [['account', []]], at({ account: null })];
    if (k === 'review-account') return ['the Account', [['review-account', []]], at({ reviewAccount: null })];
    if (k === 'cap') return [(S.d.control || {}).cap == null && num(S.d.cap) !== null ? String(S.d.cap) : String(CAP0), [['cap', ['off']]], at({ cap: null })];
    if (k === 'guard') return [`${GUARD0}%`, [['guard', [String(GUARD0)]]], at({ guard: GUARD0 })];
    return [null, [], at({})];
  }
  // ---- Step 0, Starting preset or project: another project's values, or a preset's, in place of the defaults ----
  // The rules whose value belongs to the build machine (its accounts, the suite machine it reaches): copied only from
  // a project on the same build machine (the part's host), never from a preset (onbPresetCopy).
  const HOSTBOUND = ['account', 'review-account', 'suite'];
  // The other projects of the part (not the one shown), each [repo, its part], that have a control record.
  function onbSources() {
    const part = (S.raw && S.raw[0]) || S.d, o = part.others && typeof part.others === 'object' ? part.others : {};
    const all = [[part.repo, part]].concat(Object.keys(o).map((r) => [r, o[r]]));
    return all.filter(([r, p], i) => typeof r === 'string' && r !== S.d.repo && all.findIndex(([x]) => x === r) === i
      && !!p && typeof p === 'object' && !!p.control && typeof p.control === 'object');
  }
  const onbFrom = () => (OB.from === null ? null : onbSources().find(([r]) => r === OB.from) || null);
  // The Rules presets of the machine (as the Presets panel shows them: presetsShown), and the one
  // picked on Step 0 (OB.preset, its id); null when none is, or it is no longer listed.
  const onbPresets = () => list((presetsShown() || {}).presets)
    .filter((p) => !!p && typeof p.id === 'string' && !!p.set && typeof p.set === 'object' && !Array.isArray(p.set));
  // The built-in preset a new project starts from (conveyor/lib/presets.json): the Factory defaults card on Step 0.
  const FACTORY = 'factory-default';
  const onbPreset = () => (OB.preset === null ? null : onbPresets().find((p) => p.id === OB.preset) || null);
  const presetName = (p) => (typeof p.name === 'string' && p.name ? p.name : p.id);
  // The name of what the rows start from (a project, or a preset), for the rows' and the confirm's words.
  const onbFromName = () => { const p = onbPreset(), f = onbFrom(); return p ? presetName(p) : f ? f[0] : null; };
  const sameHost = (p) => typeof p.host === 'string' && p.host === S.d.host;
  const same = (a, b) => JSON.stringify(a === undefined ? null : a) === JSON.stringify(b === undefined ? null : b);
  // Changes of the rules action, at most 10 a change, as the server takes them.
  const tens = (args) => { const out = []; for (let i = 0; i < args.length; i += 10) out.push(['rules', args.slice(i, i + 10)]); return out; };
  // The record c of the project whose part is p, with the values in force where it names none: Land as, Merge PR and
  // Test before a push from p's pack; lending of Lanes off when a record with lanes names none (`control lanes` writes
  // the lanes alone); and its Never build labels under this project's area prefix (the label's name after p's prefix),
  // so the engine here takes them. A key the record lacks (an older engine) stays out.
  function onbInForce(c, p) {
    const o = Object.assign({}, c, { rules: Object.assign({}, c.rules && typeof c.rules === 'object' ? c.rules : {}) });
    if (own(c, 'lanes') && typeof c.laneLend !== 'boolean') o.laneLend = false;
    if (own(c, 'landAs') && c.landAs !== 'main' && c.landAs !== 'pr') o.landAs = p.packLandAs === 'pr' ? 'pr' : 'main';
    if (own(c, 'prMerge') && !own(PRMERGE, c.prMerge)) o.prMerge = own(PRMERGE, p.packPrMerge) ? p.packPrMerge : 'button';
    if (own(c, 'pushCheck') && typeof c.pushCheck !== 'boolean') o.pushCheck = p.pushCheck !== false;
    const sp = p.areaPrefix, dp = S.d.areaPrefix;
    if (Array.isArray(o.rules.never) && typeof sp === 'string' && typeof dp === 'string' && sp !== dp) {
      o.rules.never = o.rules.never.filter((a) => typeof a === 'string' && a.startsWith(sp)).map((a) => dp + a.slice(sp.length));
    }
    return o;
  }
  // The keys of rule k in a record: its row's (ROWKEYS and ROWKEYS_EXTRA, rules-moves.js), and the Judge's with its
  // always-accepted kinds.
  const keysOf = (k) => ((ROWKEYS_EXTRA && ROWKEYS_EXTRA[k]) || (ROWKEYS && ROWKEYS[k]) || []).concat(k === 'judge' ? ROWKEYS['judge-always'] : []);
  // The rows whose Pack's setting a preset can choose: their record field is the row's one key (ROWKEYS).
  const PACK_ROWS = ['land-as', 'pr-merge'];
  const valOf = (o, x) => (x.startsWith('rules.') ? o.rules[x.slice(6)] : o[x]);
  // The changes that set rule k to its value in the record src (the record in force is c), as the Rules tab sends
  // them; null when a value is not one the rule's row sends (the rule then keeps its default).
  function onbCopySteps(k, src, c) {
    if (k === 'lanes') {
      if (src.lanes !== null && !Array.isArray(src.lanes)) return null;
      return [['lanes', [JSON.stringify(list(src.lanes))]], ['lanes', ['lend', src.laneLend ? 'on' : 'off']]];
    }
    const top = { cap: 'cap', guard: 'guard', guard5h: 'guard-5h', atonce: 'atonce', 'suite-mode': 'suite-mode', suite: 'suite-machine', builder: 'model',
      reviewer: 'reviewer', account: 'account', 'review-account': 'review-account', start: 'start', 'push-check': 'push-check', 'dep-guard': 'dep-guard',
      'fix-session': 'fix-session', 'build-prompt': 'build-prompt' };
    // undoOf gives the change that puts a record's value back: here, src's value. A seat that names no CLI (the
    // engine's seed, as control-defaults.json has it) is the default.
    const seat = (action) => undoOf(src, action, ['seat']) || [action, ['default']];
    if (k === 'builder' || k === 'reviewer') return [seat(top[k])];
    if (own(top, k)) { const u = undoOf(src, top[k], []); return u ? [u] : null; }
    if (k === 'start-collaborator') return src.startCollaborator === 'queue' || src.startCollaborator === 'held' ? [undoOf(src, 'start', ['collaborator'])] : null;
    // A preset's Pack's setting (null) sends default: the record then follows the pack's push.landAs or push.prMerge.
    if (PACK_ROWS.includes(k)) return [[k, [src[ROWKEYS[k][0]] ?? 'default']]];
    if (k === 'judge') {
      if (typeof src.judgeOn !== 'boolean') return null;
      return [['judge', [src.judgeOn ? 'on' : 'off']], seat('judge'), undoOf(src, 'judge', ['skip-p01']), undoOf(src, 'judge', ['rare']), undoOf(src, 'judge', ['always'])];
    }
    if (k === 'never') {
      const to = list(src.rules.never).filter((a) => typeof a === 'string'), now = list(c.rules && c.rules.never);
      return tens(to.filter((a) => !now.includes(a)).map((a) => `${a}=off`).concat(now.filter((a) => !to.includes(a)).map((a) => `${a}=on`)));
    }
    return onbCopyRules(k, src);
  }
  // onbCopySteps of a rule whose keys are all of the record's rules (rules.<key>); null for another.
  function onbCopyRules(k, src) {
    const ks = keysOf(k), args = [], alone = [];
    if (!ks.length || !ks.every((x) => x.startsWith('rules.'))) return null;
    for (const x of ks) {
      const y = x.slice(6), v = src.rules[y];
      if (typeof v === 'boolean') args.push(`${y}=${v ? 'on' : 'off'}`);
      // Self-heals expiry and the dollar limits go alone, as the server takes them; a dollar limit may be off (null).
      else if (y === 'healsdays') { if (!Number.isInteger(v)) return null; alone.push(['rules', [`${y}=${v}`]]); }
      else if (y === 'cardusd' || y === 'issueusd' || y === 'dayusd') { if (v !== null && !Number.isInteger(v)) return null; alone.push(['rules', [`${y}=${v || 'off'}`]]); }
      else if (typeof v === 'string' || Number.isInteger(v)) args.push(`${y}=${v}`);
      else return null;
    }
    return tens(args).concat(alone);
  }
  // Rule k as in the project picked on Step 0: [null, the changes that set it, the record c with the
  // rule at that value, the snapshot d with it], in onbDefault's shape. null (the rule keeps its default) when no
  // project is picked, when that project's record or snapshot lacks the rule (an older engine), or when it belongs to
  // the build machine (HOSTBOUND) and that project is on another one. A value this project holds already sends nothing:
  // the rule is set with no change (a change this user may not send, as Release suite runs on for a member, is not asked).
  // The keys are read in force (onbInForce): a record with lanes and no lending has Lanes. A copied Off with 1 card or
  // Skip the Test step On is null while Only the Test step runs tests is on here and the box does not ask it, and a
  // copied Only the Test step runs tests On while either of those is: the engine refuses each pair.
  // A preset picked in its place: onbPresetCopy.
  function onbCopy(k, c, d = S.d) {
    const pre = onbPreset();
    if (pre) return onbPresetCopy(k, pre, c, d);
    const from = onbFrom();
    return !from || (HOSTBOUND.includes(k) && !sameHost(from[1])) ? null : onbCopyFrom(k, from[1], c, d);
  }
  // Rule k as in the part p (a project's, with its control record), in onbCopy's shape, or null.
  function onbCopyFrom(k, p, c, d) {
    const snap = onbCopySnap(k, p, c, d);
    if (snap !== undefined) return snap;
    const out = onbCopyOf(k, onbInForce(p.control, p), c, d);
    return out && k === 'pick' ? onbCopyPick(out, p, d) : out;
  }
  const onbReviewOwn = (c) => onbSetUp(c) && OB.preset === null && OB.from === null;
  const atDefault = (k, c, dflt) => keysOf(k).every((x) => same(valOf(c, x), valOf(dflt, x)));
  // Review without a starter keeps the live record, even for a rule at its default. With a starter,
  // only Build prompt keeps a saved override in Review when the starter has no value for it.
  function onbOwn(k, c, d) {
    const me = ctl(), ob = me && me.onboarded;
    if (!me || !me.rules || typeof me.rules !== 'object') return null;
    if (onbReviewOwn(me)) return [null, [], c];
    if (k !== 'build-prompt' && ob != null && (typeof ob !== 'object' || Array.isArray(ob) || list(ob.rules).length)) return null;
    if (atDefault(k, me, onbDefault(k, me)[2])) return null;
    return onbCopyFrom(k, Object.assign({}, S.d, { control: me }), c, d);
  }
  // Rule k as in the preset p picked: each key of its row that p holds (p.set, the record's keys, its rules under
  // rules) at p's value, and the row's other keys at their default (onbDefault), read in force (onbInForce: a Pack's
  // setting, null, is the pack's value; Test before a push, Send landed cards to and Merge PR at null stay null, sent as
  // their default, so the record follows the pack). null (the rule keeps its default) when p holds no key of the row: a preset
  // holds no Foreman acts without asking kind and no Split limit (the snapshot's). A seat
  // whose CLI the build machine has not installed (its models' settings) is not held: the host keeps it, as the
  // Presets panel's diff says, and refuses it. Lanes and the build machine's rules (HOSTBOUND: its accounts, its suite
  // machine) are null whatever p holds: they belong to this project and its machine, and its Cards at once is copied alone.
  function onbPresetCopy(k, p, c, d) {
    if (k === 'lanes' || HOSTBOUND.includes(k)) return null;
    const set = p.set, r = set.rules && typeof set.rules === 'object' && !Array.isArray(set.rules) ? set.rules : {};
    const b = S.d.modelSettings && typeof S.d.modelSettings === 'object' ? S.d.modelSettings.builder : null;
    const clis = b && b.clis && typeof b.clis === 'object' ? b.clis : null;
    const far = (x) => ['model', 'reviewer', 'judge'].includes(x) && !!set[x] && typeof set[x] === 'object' && !!clis && !own(clis, set[x].cli);
    const held = (x) => (x.startsWith('rules.') ? own(r, x.slice(6)) : x !== 'rules' && own(set, x) && !far(x));
    const ks = keysOf(k), pair = onbPresetPair(k, r, c);
    if (pair === null || /^(standing|split)-/.test(k) || (pair === undefined && !ks.some(held))) return null;
    const base = onbDefault(k, c)[2], to = Object.assign({}, base, { rules: Object.assign({}, base.rules && typeof base.rules === 'object' ? base.rules : {}) });
    ks.filter(held).forEach((x) => { if (x.startsWith('rules.')) to.rules[x.slice(6)] = r[x.slice(6)]; else to[x] = set[x]; });
    if (pair !== undefined) to.rules[k] = pair;
    const src = onbInForce(to, S.d);
    // Test step and Only the Test step runs tests, when p holds one of them and not the other, are a pair p breaks:
    // the rule p does not hold is this project's own value here (onbDefault's record is c), and its own row sends the
    // value that goes with p's (onbPresetPair). So onbCopyOf's check of a pair the source picked on together reads that
    // value. Skip the Test step has no such row: this project's value stays, and the check keeps p's rule unoffered.
    // A test rule p holds is p's value here: its own row sends it (Skip the Test step On with p's Only the Test step
    // runs tests Off, which onbLead sends first), so the check does not read this project's value of it. Only a value
    // the engine takes (Test step on or solo, the others true or false) is p's: with another, this project's stays.
    ['teststep', 'teststeponly'].forEach((x) => { const v = x === k || own(r, x) ? undefined : onbPresetPair(x, r, c); if (v !== undefined && v !== null) src.rules[x] = v; });
    const ok = (x, v) => (x === 'teststep' ? v === 'on' || v === 'solo' : typeof v === 'boolean');
    ['teststep', 'teststeponly', 'testskip'].forEach((x) => { if (x !== k && own(r, x) && ok(x, r[x])) src.rules[x] = r[x]; });
    ['pushCheck', 'landAs', 'prMerge'].forEach((x) => { if (own(to, x) && to[x] === null) src[x] = null; });
    return onbCopyOf(k, src, c, d);
  }
  // The engine refuses Test step at Off with 1 card (solo) while Only the Test step runs tests is on (solobad in
  // lib/control.sh). A preset whose rules (r) hold one of the two and not the other sets the other (rule k) to the
  // value that goes with it, when its value in the record c does not: Test step 'on', or Only the Test step runs tests
  // false. null: the preset's On of Only the Test step runs tests is not offered, as the box does not ask Test step
  // (onbCopyOf does the same for solo). undefined: rule k as the preset holds it.
  function onbPresetPair(k, r, c) {
    // A rule of p's the user kept at this project's value (OB.set) is not p's: the pair is as saved, with nothing to make room for.
    const now = onbInForce(c, S.d).rules, has = (x) => own(r, x) && !OB.set.has(x);
    const only = has('teststeponly') && !own(r, 'teststep') && r.teststeponly === true && now.teststep === 'solo';
    const solo = has('teststep') && !own(r, 'teststeponly') && r.teststep === 'solo' && now.teststeponly === true;
    if (k === 'teststeponly' && only) return OB.keys.includes('teststep') && !OB.set.has('teststep') ? undefined : null;
    return k === 'teststep' && only ? 'on' : k === 'teststeponly' && solo ? false : undefined;
  }
  // Rule k at its value in the record src (a project's in force, or a preset's): onbCopy's shape, or null.
  function onbCopyOf(k, src, c, d) {
    const ks = keysOf(k);
    if (!ks.length || !ks.every((x) => hasKey(src, x))) return null;
    const steps = onbCopySteps(k, src, c);
    if (!steps) return null;
    const r0 = c.rules && typeof c.rules === 'object' ? c.rules : {}, r = Object.assign({}, r0), rec = Object.assign({}, c, { rules: r });
    ks.forEach((x) => { if (x.startsWith('rules.')) r[x.slice(6)] = src.rules[x.slice(6)]; else rec[x] = src[x]; });
    // A value the record holds already, in force or as it is (a null Test before a push), sends nothing.
    const now = onbInForce(c, S.d), held = (x) => same(valOf(rec, x), valOf(now, x)) || same(valOf(rec, x), valOf(Object.assign({}, c, { rules: r0 }), x));
    const out = [null, ks.every(held) ? [] : steps, rec, d];
    // A copied test rule the engine refuses with one that is on here and the box does not ask is not offered: a
    // copied solo or Skip the Test step On with Only the Test step runs tests on, or a copied Only the Test step runs
    // tests On with either on (ONB_PAIR; solobad and testskipbad in lib/control.sh). A rule confirmed before is not changed.
    // Neither of a pair the project picked holds on together (saved by an older engine) is offered when the box asks
    // both: Next would save the first and the engine would refuse the second.
    const asked = (x) => OB.keys.includes(x) && !OB.set.has(x), nowr = (now && now.rules) || {}, srcr = src.rules || {};
    if (ONB_ON[k] && ONB_ON[k](r) && ONB_PAIR[ONB_SEND[k]].some((x) => (ONB_ON[x](nowr) && !asked(x)) || (ONB_ON[x](srcr) && asked(x)))) return null;
    return out;
  }
  // onbCopy of Pick settings: its switch (out, as onbCopy has it), and each seat's list of models (packPick.lists,
  // pickShown()) as in the project p, with each model from the catalogue, each bound kept when
  // that model's program here takes it: `pick models` refuses another. A seat whose list is the same here sends
  // nothing. A snapshot with no lists (an older engine) copies the switch alone.
  function onbCopyPick(out, p, d) {
    const pp = p.packPick && typeof p.packPick === 'object' ? p.packPick : {}, from = pp.lists && typeof pp.lists === 'object' ? pp.lists : null;
    const shown = pickShown(d), mine = pickShown(), here = S.d.packPick && typeof S.d.packPick === 'object' ? S.d.packPick : {};
    if (!from || !shown || !mine) return out;
    const ms = S.d.modelSettings && typeof S.d.modelSettings === 'object' ? S.d.modelSettings : {};
    const effs = here.efforts && typeof here.efforts === 'object' ? here.efforts : {}, lists = Object.assign({}, shown), steps = [];
    const key = (o) => JSON.stringify(Object.keys(o).sort().map((id) => [id, (o[id] && o[id].min) || '', (o[id] && o[id].max) || '']));
    ROLES.forEach((k) => {
      const src = own(from, k) && from[k] && typeof from[k] === 'object' ? from[k] : {}, to = {};
      pickModels(k, ms, effs).filter((m) => own(src, m.id)).forEach((m) => {
        const g = src[m.id] && typeof src[m.id] === 'object' ? src[m.id] : {}, ok = (e) => typeof e === 'string' && m.efforts.includes(e);
        to[m.id] = Object.assign({}, ok(g.min) ? { min: g.min } : {}, ok(g.max) ? { max: g.max } : {});
      });
      const ids = Object.keys(to);
      if (ids.length) lists[k] = to; else delete lists[k];
      if (key(to) === key(mine[k] && typeof mine[k] === 'object' ? mine[k] : {})) return;
      steps.push(['pick-models', ids.length ? [k].concat(ids.map((id) => (to[id].min || to[id].max ? `${id}=${to[id].min || ''}-${to[id].max || ''}` : id))) : [k, 'clear']]);
    });
    return [null, out[1].concat(steps), out[2], shownCopy(d, { packPick: Object.assign({}, d.packPick, { lists }) })];
  }
  // onbCopy of a rule of the snapshot, not the record: a Foreman acts without asking kind (the part's standing), a limit of
  // Split large issues (its packSplit); undefined for another rule. The change is to what this project shows (S.d).
  function onbCopySnap(k, p, c, d) {
    const kind = /^standing-(.+)$/.exec(k), lim = /^split-(.+)$/.exec(k);
    if (kind) return onbCopyStanding(kind[1], p, c, d);
    return lim ? onbCopySplit(lim[1], p, c, d) : undefined;
  }
  // onbCopySnap of the standing kind k.
  function onbCopyStanding(k, p, c, d) {
    const now = standingShown(d), on = Array.isArray(p.standing) && p.standing.includes(k);
    if (!Array.isArray(p.standing) || !Array.isArray(now)) return null;
    const steps = list(standingShown()).includes(k) === on ? [] : [['standing', [k, on ? 'on' : 'off']]];
    return [null, steps, c, shownCopy(d, { standing: now.filter((x) => x !== k).concat(on ? [k] : []) })];
  }
  // onbCopySnap of the Split limit whose row is split-<low> (its name in lower case).
  function onbCopySplit(low, p, c, d) {
    const ps = p.packSplit && typeof p.packSplit === 'object' ? p.packSplit : null;
    const key = ps && Object.keys(ps).find((x) => x.toLowerCase() === low);
    if (!key || !splitShown(d)) return null;
    const x = ps[key], word = x && x.from === 'default' ? 'default' : x && Number.isInteger(x.n) ? String(x.n) : null;
    if (word === null) return null;
    const steps = same((splitShown() || {})[key], x) ? [] : [['split-limits', [`${key}=${word}`]]];
    return [null, steps, c, shownCopy(d, { packSplit: Object.assign({}, splitShown(d), { [key]: x }) })];
  }
  // The value the box shows and Next sets for rule k (in the record c, the snapshot d): the copied one, else the
  // record's own (onbOwn), else the default.
  const onbValue = (k, c, d) => onbCopy(k, c, d) || onbOwn(k, c, d) || onbDefault(k, c);
  // The changes a click on the row of rule k sends from the setup (steps), led by that rule's copied values while it is
  // not set: its row shows them, so a click on one choice keeps the others. A copied rule the click sets itself is left
  // out of the lead: a click on The Test step's On sends no copied Off with 1 card before it. Lanes leads with Cards at
  // once's too, which it sets (onbSet). The Test step at Off with 1 card leads with Only the Test step runs tests as
  // shown when that is Off: the engine refuses solo while it is on (onbOrder). In the same way, Skip the Test step On
  // leads with Only the Test step runs tests as shown when that is Off, and Only the Test step runs tests On leads with
  // Skip the Test step as shown when that is Off and The Test step as shown when that is On (ONB_PAIR). Lanes leads
  // with Cards at once only when Lanes is copied too (a project's lanes) and drawn at the copied count (onbLaneCap): a
  // copied Cards at once alone (a preset's: its lanes are not copied), or one that cuts a lane with kinds (a project's 2
  // with Card 3 at Test fixes), would cut the lanes shown, so Lanes keeps Cards at once at its value now. With no whole
  // list of lanes sent after it, the lead is `cap <n> keep`: the host refuses it if a lane saved since the snapshot
  // has kinds it would cut (onbNext does the same). The copied
  // changes themselves (onbConfirm) are not sent twice, and a default button (OB.plain) sends its default alone. A rule
  // the box does not ask (confirmed before) leads with nothing.
  // Of the test rules: whether rule k is at its value the engine takes with any other (ONB_OFF), and the rules a sent
  // change is refused with while they are not at that value (ONB_PAIR: SOLOBAD and TESTSKIPBAD, lib/control.sh).
  const ONB_OFF = { teststep: (r) => r.teststep !== 'solo', teststeponly: (r) => r.teststeponly === false, testskip: (r) => r.testskip === false };
  const ONB_PAIR = { 'teststep=solo': ['teststeponly'], 'testskip=on': ['teststeponly'], 'teststeponly=on': ['testskip', 'teststep'] };
  // Whether rule k is at the value of ONB_PAIR's change for it (ONB_SEND), the one the engine refuses with another.
  const ONB_ON = { teststep: (r) => r.teststep === 'solo', teststeponly: (r) => r.teststeponly === true, testskip: (r) => r.testskip === true };
  const ONB_SEND = { teststep: 'teststep=solo', teststeponly: 'teststeponly=on', testskip: 'testskip=on' };
  function onbLead(k, steps) {
    if (OB.plain) return steps;
    const c = ctl(), word = (a) => String(a).split('=')[0];
    const mine = new Set(steps.filter(([a]) => a === 'rules').flatMap(([, as]) => list(as).map(word)));
    // A seat's change (model, reviewer) sets its whole seat, so one of the row's own steps makes a copied one of it
    // useless; sent first, a copied value the host refuses (an OpenCode model with no provider) stops the row's own.
    const seats = new Set(steps.map(([a]) => a).filter((a) => a === 'model' || a === 'reviewer'));
    // In the same way, a seat's list of models (`pick-models <seat>`) or Lanes' lending (`lanes lend`) the row sends
    // itself replaces a copied one: sent first, the copied one is a write the row's own undoes at once.
    const slot = ([a, as]) => (a === 'pick-models' || (a === 'lanes' && list(as)[0] === 'lend') ? `${a} ${list(as)[0]}` : null);
    const slots = new Set(steps.map(slot).filter(Boolean));
    const lead = (x) => {
      const cp = OB.keys.includes(x) && !OB.set.has(x) && onbCopy(x, c);
      if (!cp || same(cp[1], steps)) return [];
      return cp[1].filter((s) => !seats.has(s[0]) && !slots.has(slot(s)))
        .map(([a, as]) => (a === 'rules' ? [a, as.filter((y) => !mine.has(word(y)))] : [a, as])).filter(([a, as]) => a !== 'rules' || as.length);
    };
    const ln = k === 'lanes' ? onbCopy('lanes', c) : null, its = lead(k);
    const whole = its.some(([a, as]) => a === 'lanes' && !['lend', 'edit'].includes(list(as)[0]));
    const cap = ln && onbLaneCap(['lanes'], (x) => OB.set.has(x), c, ln, ln[2]) ? lead('cap') : [];
    // That `cap <n> keep` cuts the record's lanes past n (open ones: keep refuses a cut of kinds), so a starting
    // shape's `from` (rules-lanes.js) names the lanes as it leaves them: the uncut list read as changed since.
    const n = whole ? null : cap.filter(([a]) => a === 'cap').map(([, as]) => (list(as)[0] === 'off' ? CAP0 : Number(list(as)[0])))[0];
    const from = ([a, as]) => (a === 'lanes' && Number.isInteger(n) && list(as)[0] === 'edit' && list(as)[2] === 'from'
      ? [a, [as[0], as[1], 'from', JSON.stringify(JSON.parse(as[3]).slice(0, n))]] : [a, as]);
    const out = cap.map(([a, as]) => (a === 'cap' && !whole ? [a, list(as).concat('keep')] : [a, as])).concat(its, steps.map(from));
    const sent = out.flatMap(([a, as]) => (a === 'rules' ? list(as) : []));
    const pre = [...new Set(sent.flatMap((s) => ONB_PAIR[s] || []))].filter((x) => x !== k && !mine.has(x) && OB.keys.includes(x) && !OB.set.has(x));
    return pre.flatMap((x) => { const cp = onbCopy(x, c); return cp && ONB_OFF[x](cp[2].rules) ? cp[1] : []; }).concat(out);
  }
  // ---- Step 0, Starting preset or project: the first step (a Review, which asks only the new rules, opens past it) ----
  // A starter no longer listed loses its pick. Review then shows this project's current values.
  function onbStale() {
    if (OB.from !== null && !onbSources().some(([r]) => r === OB.from)) OB.from = null;
    if (OB.preset !== null && !onbPresets().some((p) => p.id === OB.preset)) OB.preset = null;
  }
  // Its starter cards: Factory defaults (it picks the built-in preset Factory default, FACTORY; with that preset not
  // listed, onbStale leaves none picked), each other preset (what it does and its
  // summary chips, as the Presets panel's cards show them: presetHighlights, rules-presets.js) and each other project (on this build machine or another: HOSTBOUND
  // rules are copied only from this one). A card pressed picks it (OB.preset, OB.from: one at most) and sends nothing:
  // the rows of the next steps show its values, and Next (or a click) sets them.
  function onbStartDraw(body) {
    const review = onbSetUp(ctl());
    const h = S.ctx.h, fill = (cls, text) => window.DASH_APP.text.fill(h('span', cls), text, null, new Set(), 'notes');
    const card = (act, name, what, chips, on, pick) => {
      const b = button('', 'btn-quiet onboard-starter', act, `Start from ${name}`, () => {
        if (review && on) { OB.from = null; OB.preset = null; }
        else pick();
        onbDraw();
      });
      b.setAttribute('aria-pressed', String(on));
      const tags = h('span', 'onboard-starter-chips'), said = fill('onboard-starter-what', what);
      tags.append(...chips);
      // Its description, read with its name: what it does and each chip (by id, so the chips' words stay apart).
      [said, ...chips].forEach((x, i) => { x.id = `${act}-said-${i}`; });
      b.setAttribute('aria-describedby', [said, ...chips].map((x) => x.id).join(' '));
      b.append(fill('onboard-starter-name', name), said, tags);
      return b;
    };
    const pick = (from, preset) => () => { OB.from = from; OB.preset = preset; };
    const cards = h('div', 'onboard-starters');
    cards.setAttribute('role', 'group'); cards.setAttribute('aria-label', 'Starting preset or project');
    cards.append(card('onboard-start-default', 'Factory defaults', 'Each rule starts at the value Conveyor recommends for a new project.', [],
      OB.preset === FACTORY || (OB.from === null && OB.preset === null && !review), pick(null, FACTORY)),
      ...onbPresets().filter((p) => p.id !== FACTORY).map((p) => card(`onboard-start-preset-${p.id}`, presetName(p), typeof p.what === 'string' ? p.what : '',
        [S.ctx.chip('Preset', 'info')].concat(shared0.presetHighlights(p.set).map((t) => S.ctx.chip(t, 'quiet'))), OB.preset === p.id, pick(null, p.id))),
      ...onbSources().map(([r, p]) => card(`onboard-start-project-${r}`, r, sameHost(p)
        ? 'A project on this build machine: each of its rules is copied.'
        : 'A project on another build machine: its rules are copied, but its accounts and its suite machine keep the defaults.',
      [S.ctx.chip(sameHost(p) ? 'Same build machine' : 'Other build machine', sameHost(p) ? 'ok' : 'warn')], OB.from === r, pick(r, null))));
    body.replaceChildren(h('h3', 'board-head', 'Starting preset or project'),
      h('p', 'board-from', review ? 'Pick a preset or project. Click the selected card again to keep your current values.'
        : 'Pick where the rules start. Nothing is saved here: each next step shows the values picked, and Next sets them.'), cards);
    lock(body);
  }
  // A setup (not a Review) with no rule set yet opens on Step 0 when it has a preset or another project to start
  // from; else on the step it showed last, Step 0 one Back away from the first.
  const onbOpensAtStart = (setUp) => !setUp && !OB.set.size && (onbPresets().length > 0 || onbSources().length > 0);
  // The box's two columns, made once (onbMake, panels/rules.js): on the left the checklist rail (Step 0 and the steps,
  // each with its mark, and the bar of rules set), on the right the step shown (work: its body, line and buttons).
  function onbStudio(...work) {
    const h = S.ctx.h, studio = h('div', 'onboard-studio'), rail = h('nav', 'onboard-rail'), right = h('div', 'onboard-work');
    rail.setAttribute('aria-label', 'Setup steps');
    rail.append(h('ol', 'onboard-steps'), h('progress', 'onboard-bar'));
    right.append(...work);
    studio.append(rail, right);
    return studio;
  }
  // Back: the step before; from the first step, Step 0.
  function onbBack() {
    if (OB.step === 0) OB.start = true; else OB.step -= 1;
    onbDraw(); onbFocusStep();
  }
  // Rule k is set (run(), once the host saved a change on its row; or kept as shown). Lanes sets Cards at once too: the
  // Lanes row is drawn for the cards at once in force, and the default of Cards at once that Next sends (cap off) would
  // cut the lanes just set to the default's count.
  function onbSet(k) { OB.set.add(k); if (k === 'lanes') OB.set.add('cap'); }
  // The row shown (of rule k, else any of the step) with a change on screen not yet saved: a part of it marked
  // data-draft (the Release suite's ssh box, the models of Pick settings). Kept as shown, or passed by Next, its rule
  // would be set with the value saved, not the one on screen: both wait, and say so, until it is saved or cancelled.
  function onbDrafted(k) {
    const at = OB.box.querySelector(`.onboard-body .rules-row${k ? `[data-rule="${k}"]` : ''} [data-draft="true"]`), row = at && at.closest('.rules-row');
    if (row) say(`${row.querySelector('.board-label').textContent}: save or cancel the change on screen first.`, null, ONB);
    return !!row;
  }
  // Confirms rule k at the value shown, the copied one (onbCopy), the record's own (onbOwn) or its default, or at its
  // default (dflt: its "default:" button): its changes sent, from the setup; none to send (a rule kept as shown, or at
  // the value the record holds) sets it at once, unless its row shows a draft (onbDrafted). A rule kept as shown whose
  // lead (onbLead) still has changes, as Lanes with a copied Cards at once this project does not hold, sends that lead:
  // Lanes sets Cards at once too (onbSet).
  function onbConfirm(k, name, dflt) {
    const copy = dflt ? null : onbCopy(k, ctl()), own = dflt || copy ? null : onbOwn(k, ctl());
    const [, steps] = copy || own || onbDefault(k, ctl());
    if (!steps.length && (dflt || !onbLead(k, []).length)) { if (!onbDrafted(k)) { onbSet(k); onbDraw(); } return; }
    S.from = ONB; OB.rule = k; OB.plain = !!dflt;
    run(steps, copy ? `${name}: as in ${onbFromName()}` : own ? `${name}: as it is` : `${name}: the default`);
    OB.rule = null; OB.plain = false;
  }
  // Later shuts the setup for this visit and moves focus to the page heading.
  function onbClose(later) {
    OB.open = false;
    OB.box.hidden = true;
    if (later) { OB.later.add(OB.repo); onbToPanels(); }
  }
  // The first control of the step shown takes the focus.
  function onbFocusStep() {
    const first = OB.box.querySelector('.onboard-body button:not([disabled]), .onboard-body select:not([disabled]), .onboard-body input:not([disabled])');
    S.ctx.focusQuiet(first);
  }
  // The rules ks in the order Next sends them. The rules that start work (STARTS: Push on landing, Your issues start
  // in, Collaborators' issues start in) go last, so the rules that govern that work (Send landed cards to, the
  // dependency guard, Push after a combined test run, the split rules) are saved before it can start: Push on landing
  // saved on before Send landed cards to saved as Pull request could push to the default branch. Push on landing goes
  // first when it turns off: Send landed cards to saved as Main, or Push after a combined test run saved off, while
  // it is still on could push a landing held for a combined test run to the default branch. The two start rules go
  // last at Held too: each start command wakes the loop (control(), lib/control.sh), so sent before the dependency
  // guard is saved on, the woken pick could take an issue with an open dependency. Then, of The Test step, Only the
  // Test step runs tests and Skip the Test step, each that turns off (teststep on, the others off) goes first, in the
  // places of the three. The engine refuses teststeponly=on with teststep=solo or testskip=on after each change: a copy
  // of teststeponly on and testskip off into a project with testskip on is refused when teststeponly goes first.
  const STARTS = ['push', 'start', 'start-collaborator'];
  // Most and Least reviews per card go as one `rules` action, in the place of the first: the engine refuses an action
  // that leaves the stored Least over the stored Most (reviewsbad(), pylib/control/rules.py), so it checks the final
  // pair. Two actions in either order can be refused: the Least shown is capped at Most, not the Least stored.
  const onbReview = (x) => x.length === 2 && x[0] === 'rules' && list(x[1]).length > 0 && list(x[1]).every((a) => /^reviewsm(ax|in)=/.test(String(a)));
  function onbReviewsOne(all) {
    const i = all.findIndex(onbReview), args = all.filter(onbReview).flatMap((x) => list(x[1]));
    return all.flatMap((x, n) => (n === i ? [['rules', args]] : onbReview(x) ? [] : [x]));
  }
  function onbOrder(ks) {
    const v = ks.includes('push') && onbValue('push', ctl()), first = v && v[2].rules.push === false ? ['push'] : [];
    ks = first.concat(ks.filter((k) => !STARTS.includes(k)), ks.filter((k) => STARTS.includes(k) && !first.includes(k)));
    const slots = ks.filter((k) => ONB_OFF[k]);
    if (slots.length < 2) return ks;
    const off = slots.filter((k) => ONB_OFF[k](onbValue(k, ctl())[2].rules)), order = off.concat(slots.filter((k) => !off.includes(k)));
    let i = 0;
    return ks.map((k) => (ONB_OFF[k] ? order[i++] : k));
  }
  // Next on a step with Lanes and Cards at once both not set, and no Cards at once copied, sends the default of Cards
  // at once (cap off), which cuts the lanes past the default's count, while the Lanes row shows them at the value now.
  // A lane cut that has kinds would be lost (an open one loses nothing, listed or not): Next waits, and says so, until
  // Lanes is kept as shown (onbSet sets both). The box names only that way out: the Cards at once row shows the
  // default, so its default button, or a step of its stepper to a cap below a lane with kinds, cuts them too.
  // A Cards at once copied with no Lanes copied (a preset's: its lanes are not copied) cuts them the same way, at the copied count:
  // Next waits for it too. A Cards at once copied with its project's Lanes sends those lanes, and cuts nothing kept.
  function onbCut() {
    // A Cards at once the record holds (onbOwn) is kept as a copied one is: Next cuts a lane only below it.
    const c = ctl(), todo = onbSteps()[OB.step][1].filter((k) => !OB.set.has(k)), cc = onbCopy('cap', c), cp = cc || onbOwn('cap', c);
    if (!todo.includes('lanes') || !todo.includes('cap') || (cc && onbCopy('lanes', c))) return false;
    const v = cp ? num(cp[2].cap) : null, n = v === null ? Number(onbDefault('cap', c)[0]) : v;
    const what = cc ? `Cards at once as in ${onbFromName()}` : cp ? 'Cards at once as the record holds it' : 'the default of Cards at once';
    const cut = list(onbValue('lanes', c)[2].lanes).map((l, i) => (list(l).length ? `Card ${i + 1}` : null)).slice(n).filter(Boolean);
    if (cut.length) say(`Lanes: ${what}, ${n}, cuts the kinds of ${cut.join(', ')}. Click Keep this value on Lanes first.`, null, ONB);
    return cut.length > 0;
  }
  // Next (Finish on the last step): each rule of the step not set yet is first set to the value shown, the one copied
  // from a project or its default (onbValue), in one batch; the step moves on only once the host saved them all, and
  // not while a row of it shows a draft (onbDrafted) nor while Next would cut the lanes shown (onbCut). onbCut reads
  // the lanes of the snapshot, which can be older than the record: a `control lanes` saved since is not in it. So a
  // Cards at once sent with no list of lanes beside it goes as `cap <n> keep`, which the host refuses, on the record
  // it holds, when it would cut a lane with kinds; refused, the step stays and Lanes is not set.
  function onbNext() {
    // Step 0 sends nothing: its pick shows in the steps' rows.
    if (OB.start) { OB.start = false; onbDraw(); onbFocusStep(); return; }
    if (onbDrafted(null) || onbCut()) return;
    const steps = onbSteps(), [name, ks] = steps[OB.step], repo = S.d.repo;
    const todo = ks.filter((k) => !OB.set.has(k)), all = onbReviewsOne(onbOrder(todo).flatMap((k) => onbValue(k, ctl())[1]));
    const keep = !all.some(([a, v]) => a === 'lanes' && list(v)[0] !== 'lend');
    const sends = all.map((x) => (x[0] === 'cap' && keep ? [x[0], list(x[1]).concat('keep')].concat(x.slice(2)) : x));
    const copied = todo.some((k) => onbCopy(k, ctl()) || onbOwn(k, ctl()));
    // The step Next was pressed on: the next one is read from it, not from the step shown once the save returns.
    const from = OB.step;
    const go = () => {
      todo.forEach((k) => OB.set.add(k));
      // A step passed over from the rail is shown next, after the last: Finish confirms only rules sent or kept.
      const left = from < steps.length - 1 ? from + 1 : onbLeft(steps, from);
      if (left >= 0) { OB.step = left; onbDraw(); onbFocusStep(); return; }
      // Finish: the rules confirmed now and those confirmed before, sent as one action; once saved, the focus goes to
      // the first panel's heading (the setup is gone). It goes from the setup (S.from), with setup: true, whatever panel
      // was clicked while the step's changes were out.
      const c = ctl(), done = list(c && c.onboarded && c.onboarded.rules).filter((k) => typeof k === 'string' && !OB.keys.includes(k));
      S.from = ONB; OB.rule = null;
      run([['onboarded', done.concat(OB.keys)]], words('onboarded')).then((ok) => { if (ok && !OB.open) onbToPanels(); });
    };
    if (!sends.length) { go(); return; }
    S.from = ONB; OB.rule = null;
    run(sends, copied ? `${name}: the values shown` : `${name}: the defaults`).then((ok) => { if (ok && repo === OB.repo && repo === S.d.repo) go(); });
  }
  // The copied Cards at once the Lanes row is drawn at, or null for the cap in force. A copied cap that would cut a lane
  // with kinds of the lanes drawn (a preset's 2 with Card 3 given Test fixes) is not drawn: the row would hide that
  // lane, which a Lanes edit keeps (`lanes edit`, rules-lanes.js) and the copied cap would cut. Lanes is then drawn at
  // the cap in force, and Next still stays until the lanes are kept (onbCut).
  function onbLaneCap(keys, set, c, lanes, base) {
    const cap = keys.includes('lanes') && OB.keys.includes('cap') && !set('cap') ? onbCopy('cap', lanes ? lanes[2] : c) : null;
    if (!cap) return null;
    const n = num(cap[2].cap);
    return list(base && base.lanes).slice(n === null ? Number(onbDefault('cap', c)[0]) : n).some((l) => list(l).length > 0) ? null : cap;
  }
  // The step shown: Step 0's starter cards, or each rule's row as the Rules tab draws it, with its default; the rail,
  // the count and the buttons.
  function onbDraw() {
    const h = S.ctx.h, c = ctl(), steps = onbSteps(), dlg = OB.box;
    OB.spine = shared0.spineKey();  // the Card Spine its Testing & checks row shows (onbKeepAsked)
    OB.step = Math.max(0, Math.min(OB.step, steps.length - 1));
    const [, keys] = steps[OB.step]; onbStale();
    const a = OB.act, set = (k) => OB.set.has(k), n = onbHead(dlg, c, steps, set);
    if (OB.start) { onbStartDraw(dlg.querySelector('.onboard-body')); onbFoot(dlg, n, steps.length, a); return; }
    // Draw each unset row from the same record and snapshot values that Next will use.
    const keep = S.ctl, keepD = S.d;
    let shown = S.d;
    const drawn = OB.keys.filter((k) => !set(k) && k !== OB.out).reduce((x, k) => { const v = onbValue(k, x, shown); shown = v[3] || shown; return v[2]; }, c);
    // Lanes, though, is drawn from the record in force (with its copied lanes, for the copied Cards at once): a change
    // there sends the lanes it changes (`lanes edit`, rules-lanes.js) and the host keeps the others, but lanes drawn for
    // the default's cap would hide those past it. Both draws draw every row, the step's rows shown: a row's own check (the Release suite's devbox
    // login check) starts only when the step shown has its row at the machine in force (not one
    // copied, not confirmed yet); else the draws are a probe (S.probe), whose Check the box is off (rules-suite.js).
    const lanes = keys.includes('lanes') && !set('lanes') ? onbCopy('lanes', c) : null, suite = set('suite') ? null : onbCopy('suite', c);
    // A copied Cards at once with no copied lanes (a preset's: its lanes are not copied) is not drawn in: a click there keeps Cards at once at
    // its value now (onbLead), so lanes drawn for the copied count would hide the lanes past it, which stay.
    const base = lanes ? lanes[2] : keep, cap = lanes ? onbLaneCap(keys, set, c, lanes, base) : null;
    let rows, real;
    S.probe = !keys.includes('suite') || (!!suite && suite[1].length > 0);
    try {
      S.ctl = drawn; S.d = shown;
      rows = new Map(Array.from(rules().querySelectorAll('.rules-row'), (r) => [r.dataset.rule, r]));
      S.ctl = cap ? cap[2] : base; S.d = keepD;
      if (keys.includes('lanes')) real = rules().querySelector('.rules-row[data-rule="lanes"]');
    } finally { S.ctl = keep; S.d = keepD; S.probe = false; }
    if (keys.includes('lanes')) { if (real) rows.set('lanes', real); else rows.delete('lanes'); }
    const label = (k) => rows.get(k).querySelector('.board-label').textContent, from = onbFrom();
    const farLine = onbFar(keys, rows, label, from);
    let part = null;  // the heading of the part drawn last: a row of another part starts under its own heading
    dlg.querySelector('.onboard-body').replaceChildren(h('h3', 'board-head', steps[OB.step][0]), ...farLine, ...keys.filter((k) => rows.has(k)).map((k) => {
      const row = rows.get(k), [text, , dflt] = onbDefault(k, c), name = label(k), key = row.querySelector('.rules-key');
      const keep = onbReviewOwn(c);
      row.dataset.set = String(set(k));
      if (keep || text === null) key.append(button('Keep this value', 'btn-quiet onboard-default', `onboard-keep-${k}`, `${name}: keep this value`, () => onbConfirm(k, name)));
      if (text !== null && (!keep || !atDefault(k, c, dflt))) {
        key.append(button(`default: ${text}`, 'btn-quiet onboard-default', `onboard-default-${k}`, `${name}: the default, ${text}`, () => onbConfirm(k, name, true)));
      }
      key.append(set(k) ? S.ctx.chip('Set', 'ok') : h('span', 'board-from', onbCopy(k, c) ? `As in ${onbFromName()}: click a choice to change it` : 'Click a choice to set it'));
      // The Judge's setup rule sets its always-accepted kinds too (onbDefault): their row, drawn apart on the Rules
      // tab, comes with it, as part of that one rule.
      const always = k === 'judge' && rows.get('judge-always'), head = partOf(k), sub = head && head !== part ? [h('h5', 'rules-group-name', head)] : [];
      part = head;
      return sub.concat(always ? [row, always] : [row]);
    }).flat());
    lock(dlg.querySelector('.onboard-body'));
    shared0.fbSync?.(dlg, OB.repo, ONB);
    onbFoot(dlg, n, steps.length, a);
  }
  // The title, the checklist rail (Step 0, then the steps, each marked done once its rules are set, with how many of
  // its rules are set, and a button that shows it, as Back does: it sends nothing) and the bar of the step drawn; it
  // gives the count of rules set.
  function onbHead(dlg, c, steps, set) {
    const h = S.ctx.h;
    dlg.querySelector('.onboard-title').textContent = onbSetUp(c) ? `New rules for ${onbSlug()}` : `Set up Conveyor for ${onbSlug()}`;
    const start = h('li', `onboard-start-step${OB.start ? '' : ' onboard-done'}`);
    const first = button(`0. Starting preset or project: ${onbReviewOwn(c) ? 'None' : onbFromName() || 'Factory defaults'}`, 'btn-quiet onboard-source', 'onboard-step-0', null, () => {
      OB.step = 0;
      onbBack();
    });
    first.disabled = S.busy;
    start.append(first);
    if (OB.start) start.setAttribute('aria-current', 'step');
    dlg.querySelector('.onboard-steps').replaceChildren(start, ...steps.map(([name, ks], i) => {
      const li = h('li', ks.every(set) ? 'onboard-done' : null), go = button(`${i + 1}. ${name}`, 'onboard-step', `onboard-step-${i + 1}`, null, () => { OB.start = false; OB.step = i; onbDraw(); onbFocusStep(); });
      if (!OB.start && i === OB.step) go.setAttribute('aria-current', 'step');
      go.disabled = S.busy;  // no other step while a step's save is out, as Next and Back
      li.append(go, ' ', h('span', 'onboard-step-count', countOf(ks, set, 'set')));
      return li;
    }));
    const n = OB.keys.filter(set).length, bar = dlg.querySelector('.onboard-bar');
    bar.max = OB.keys.length; bar.value = n;
    bar.setAttribute('aria-label', OB.start ? `Step 0 of ${steps.length}: Starting preset or project` : `Step ${OB.step + 1} of ${steps.length}: ${steps[OB.step][0]}`);
    return n;
  }
  // Copied from a project on another build machine, the step's rules of that machine keep their defaults: one line says so.
  function onbFar(keys, rows, label, from) {
    const far = from && !sameHost(from[1]) ? keys.filter((k) => HOSTBOUND.includes(k) && rows.has(k)) : [];
    return far.length ? [S.ctx.h('p', 'board-from onboard-far', `${far.map(label).join(', ')}: the default, not copied. ${from[0]} is on another build machine.`)] : [];
  }
  // The first step, other than step at (the one shown), with a rule not set yet (one passed over from the rail), or -1.
  const onbLeft = (steps, at = OB.step) => steps.findIndex(([, ks], i) => i !== at && !ks.every((k) => OB.set.has(k)));
  // The count, the Back and Next (Finish) buttons, and the focus of the step drawn.
  function onbFoot(dlg, n, count, a) {
    dlg.querySelector('.onboard-count').textContent = `${n} of ${OB.keys.length} rules set`;
    // Step 0 is never the last: its Next shows the first step (a Review of one step too). The last step with a step
    // left not set has Next, which shows that step.
    const last = !OB.start && OB.step === count - 1 && onbLeft(onbSteps()) < 0, next = dlg.querySelector('[data-act="onboard-next"]');
    next.textContent = last ? 'Finish' : 'Next';
    next.setAttribute('aria-label', last ? 'Finish the setup' : 'Next step');
    next.disabled = S.busy;
    // Back is off while a step's save is out too: the answer shows the step after the one Next was pressed on (onbNext).
    dlg.querySelector('[data-act="onboard-back"]').disabled = OB.start || S.busy;
    // A focus in the setup stays there: on the control focused last, drawn again (a redraw that replaced it left the
    // focus on the page's body); while that one is off (a change out), on the title, and back on the control when it is
    // on again. A focus elsewhere in the page is not taken.
    const at = document.activeElement, mine = !!a && (!at || at === document.body || dlg.contains(at));
    const again = mine && dlg.querySelector(`[data-act="${a}"]`);
    if (again && !again.disabled) S.ctx.focusQuiet(again);
    else if (mine && !dlg.contains(at)) S.ctx.focusQuiet(dlg.querySelector('.onboard-title'));
  }
  // Finish and Later leave Setup before focusing the new view's visible heading.
  function onbToPanels() {
    if (shared0.leaveSetup) shared0.leaveSetup();
    S.ctx.focusQuiet(document.getElementById('page-title'));
  }
  // A project set up before (its record confirms at least one rule): rules added later are only counted on the line.
  const onbSetUp = (c) => list(c && c.onboarded && c.onboarded.rules).length > 0;
  // An open setup asks only the rules this record does not confirm (todo): a rule confirmed since it opened (a snapshot
  // read while the record named no rule confirmed opened it on every rule) is no longer asked, and Next does not send
  // it. With none left the setup shuts. The step shown stays (a step that lost all its rules gives way to the one after
  // it): its index counts only the steps before it that are left, so no step not yet sent is passed over. same: the
  // part is the one drawn (but its read time): with no asked rule gone and, when the step shown includes Card Spine,
  // the Card Spine the box was drawn with (OB.spine: a Tests part alone keeps the Rules part), the box is shown as
  // drawn, not drawn again (a redraw replaced the control in focus on each refresh of an idle Board).
  function onbKeepAsked(todo, same) {
    const cur = !OB.start ? onbSteps()[OB.step] : null;
    const spine = !cur || !cur[1].includes('spine') || OB.spine === shared0.spineKey();
    if (same && spine && OB.keys.every((k) => todo.includes(k))) { S.ctx.setHidden(OB.box, false); return; }
    const before = onbSteps().slice(0, OB.step).map(([name]) => name);
    OB.keys = OB.keys.filter((k) => todo.includes(k));
    if (!OB.keys.length) { onbClose(false); return; }
    OB.step = onbSteps().filter(([name]) => before.includes(name)).length;
    OB.box.hidden = false;
    onbDraw();
  }
  // The pick a setup opens with: a new project starts from Factory default (the Factory defaults card picked); a
  // Review (setUp) never starts from it.
  function onbStartPick(setUp) {
    if (!setUp && OB.from === null && OB.preset === null) OB.preset = FACTORY;
    else if (setUp && OB.preset === FACTORY) OB.preset = null;
  }
  // The line, while the project is not onboarded; the setup below it, unless Later shut it for this visit. Both are on
  // the Rules tab only, in the page above its panels: no other tab draws them, and neither opens a tab or takes the
  // focus by itself. ask: Set up (or Review) was pressed. A project set up before never gets the setup by itself: its
  // line counts the new rules and Review opens the setup on them (the owner, 2026-11-28). same: the part is the one
  // drawn but for its read time (onbKeepAsked).
  function drawOnboard(ask, same) {
    if (!S.ctx || !S.d) return;
    if (!OB.box) onbMake();
    // Another project: the box of the one before is shut (its controls would send to this one), then asked anew. A
    // project whose setup Later shut stays shut for the visit (OB.later keeps each one).
    if (OB.repo !== S.d.repo) {
      Object.assign(OB, { repo: S.d.repo, open: false, keys: [], set: new Set(), rule: null, out: null, step: 0, act: null, from: null, preset: null, start: false });
      OB.box.hidden = true;
    }
    // On the Rules tab only, where the rules are set; a tab switch draws the overlays, and so this, again.
    // Each head draw runs this: the line and the box are written only when they change (ctx.setHidden).
    if (window.DASH_APP.tab !== 'rules') { S.ctx.setHidden(OB.line, true); S.ctx.setHidden(OB.box, true); return; }
    const c = S.d.repo !== null ? ctl() : null, todo = c ? onbTodo(c) : [];
    S.ctx.setHidden(OB.line, !todo.length);
    if (!todo.length) { if (OB.open) onbClose(false); return; }
    const setUp = onbSetUp(c), open = OB.line.querySelector('button');
    S.ctx.setText(OB.line.querySelector('span'), setUp
      ? `${todo.length} new ${todo.length === 1 ? 'rule' : 'rules'} to review.` : 'Conveyor is not set up for this repository yet.');
    S.ctx.setText(open, setUp ? 'Review' : 'Set up');
    S.ctx.setAttr(open, 'aria-label', setUp ? 'Review the new rules' : 'Set up Conveyor for this repository');
    if (OB.open) { onbKeepAsked(todo, same); return; }
    if (OB.later.has(S.d.repo) || (setUp && !ask)) return;
    OB.keys = todo; OB.open = true; OB.box.hidden = false; OB.start = onbOpensAtStart(setUp);
    onbStartPick(setUp);
    onbDraw();
  }
  window.DASH_APP.part('rules-setup', function (shared) {
    if (shared && shared.S) {
      ({ BUILDS, SETS, partOf, S, ONB, OB, num, list, ctl, landNow, pushCheckOn, words, run, button, rules, CAP0, onbMake,
        lock, say, ROWKEYS, REVIEW_ROWS, ROWKEYS_EXTRA, undoOf, PRMERGE, standingShown, splitShown, pickShown, presetsShown, shownCopy, pickModels, ROLES, reviewsNow, countOf } = shared);
      shared0 = shared;
    }
    // NOT_ASKED too, which its test checks against control-defaults.json and the keys of the Rules tab's rows; onbCopySnap,
    // onbCopyPick and onbSlug for their test (dashboard-logic.rules-prices.test.mjs).
    return { onbSet, onbConfirm, onbClose, onbFocusStep, onbNext, onbBack, onbStudio, onbDraw, drawOnboard, onbLead, NOT_ASKED, onbTodo, onbSetUp, onbCopySnap, onbCopyPick, onbSlug, onbSteps };
  });
})();
