// SPDX-License-Identifier: Apache-2.0
// The Rules tab's setup of a repository not yet onboarded. Part of panels/rules.js, which asks for it by name
// (DASH_APP.use) and gives it what it uses; boot.js loads it before the panels.
(() => {
  'use strict';
  // What this part uses of panels/rules.js, set when rules.js asks for the part (DASH_APP.part, at the end).
  let BUILDS, S, ONB, OB, num, list, ctl, landNow, pushCheckOn, words, run, button, held, rules, CAP0, onbMake,
    lock, say;

  // ---- the setup of a repository not yet onboarded ----
  // It asks every row the Rules tab draws (rules()) but those NOT_ASKED names, each in its step here by its rule; a
  // row no step names (a rule added to the Rules tab later) is asked in a last step, Other rules. At most 7 steps.
  const ONBOARD = [
    ['What to build', ['build', 'never', 'split', 'split-donewhen', 'split-files', 'split-areas', 'split-chars', 'pick', 'healsdays']],
    ['Landing', ['land-as', 'push', 'pr-merge', 'push-check', 'pushbatch', 'lint', 'dep-guard', 'start']],
    ['Models', ['builder', 'reviewer', 'judge', 'account', 'review-account', 'serena']],
    ['Limits', ['cap', 'lanes', 'guard', 'atonce', 'suite-mode', 'suite', 'failfast', 'teststep', 'teststeponly', 'testskip', 'cardusd', 'issueusd']],
    ['Your yes', ['visible', 'standing-asked-fix', 'standing-review-followup', 'standing-release-check', 'standing-fixed-block',
      'standing-review-retry', 'testissues', 'foremanissues', 'followupissues', 'releaseissues', 'splitissues', 'flakyheld']],
  ];
  const OTHER_STEP = 'Other rules';
  // Each key of control-defaults.json that no Rules tab row sets (a row's data-keys: ROWKEYS, rules-moves.js), with why it is not asked;
  // and the rows not asked: held and order (the queue's live state), by their key, and cores. The pack's own setup
  // answers stay with /conveyor-belt:setup.
  const NOT_ASKED = {
    mode: 'the loop\'s state: run, pause or stop',
    held: 'the queue\'s state: the issues held now',
    order: 'the queue\'s state: the issues pinned now',
    cards: 'state: the seats set on one card',
    filing: 'state: set while a Foreman command files issues',
    forced: 'state: the issues let past their open dependencies',
    onboarded: 'the setup\'s own record',
    preset: 'state: the Rules preset in force, set by the preset bar; the rules it sets are asked by their own rows',
    pickBack: 'state: why Pick settings was turned back',
    picks: 'state: the trial and promotion decisions of Pick settings',
    released: 'state: when each issue was last released',
    signin: 'state: why the loop paused itself',
    startHeld: 'state: the spans in which new issues started held',
    startSeen: 'state: the issues New issues start in has had its say on',
    testsFrom: 'state: the start of the test history, set on the Tests page',
    tests: 'the Tests seat, set on the Tests page',
    fix: 'no row sets it: the card\'s builder repairs review findings unless the record names a seat of its own',
    testFix: 'no row sets it: the card\'s builder repairs failed tests unless the record names a seat of its own',
    cores: 'a row, not a key: the build machine\'s reserved cores, for every project',
  };
  const GUARD0 = 98;  // the guard of control-defaults.json
  const own = (o, k) => !!o && typeof o === 'object' && Object.prototype.hasOwnProperty.call(o, k);
  // The record c has key k of control-defaults.json (rules.<key>: a key of its rules).
  const hasKey = (c, k) => (k.startsWith('rules.') ? own(c.rules, k.slice(6)) : own(c, k));
  // A rule the project's engine has: one whose switch is drawn disabled for an older engine (rules()) is not asked.
  function onbHas(k, c) {
    const r = c.rules && typeof c.rules === 'object' ? c.rules : {};
    if (k === 'push' || k === 'visible' || k === 'flakyheld') return typeof r[k] === 'boolean';
    if (k === 'split') return ['off', 'shadow', 'on'].includes(r.split);
    if (k === 'dep-guard') return typeof c.depGuard === 'boolean';
    if (k === 'push-check') return typeof S.d.pushCheck === 'boolean';
    return true;
  }
  // The rows the setup asks of the record c (the record in force), by their rule: each row the Rules tab draws but
  // one NOT_ASKED names and Always accept (asked with the Judge). A row that sets keys (its data-keys) is asked when one
  // of them is in the record, whatever its controls (Serena, drawn off while it is not installed, is asked): an engine
  // whose record has none of them lacks the rule. A row that sets none is asked unless its controls are all drawn
  // disabled (for an older engine); with no control at all (Account, with no other account on the host) it is asked:
  // its default button still sets it. The draw is a probe (S.probe): a row starts no check of its own for it (the
  // Release suite's devbox check).
  function onbAsked(c) {
    let drawn;
    S.probe = true;
    try { drawn = Array.from(rules(held()).querySelectorAll('.rules-row')); } finally { S.probe = false; }
    const asked = drawn.filter((row) => {
      const k = row.dataset.rule, ks = (row.dataset.keys || '').split(' ').filter(Boolean), ctls = Array.from(row.querySelectorAll('button, select, input'));
      return !own(NOT_ASKED, k) && k !== 'judge-always' && onbHas(k, c)
        && (ks.length ? ks.some((x) => hasKey(c, x)) : !ctls.length || ctls.some((x) => !x.disabled));
    }).map((row) => row.dataset.rule);
    // In the steps' order (ONBOARD's), then the rows of Other rules as the Rules tab draws them.
    const named = ONBOARD.flatMap(([, ks]) => ks), at = (k) => (named.includes(k) ? named.indexOf(k) : named.length);
    return asked.filter((k, i) => asked.indexOf(k) === i).sort((a, b) => at(a) - at(b));
  }
  // The rules the record c does not say were confirmed. An engine whose record has no onboarded key cannot save the
  // setup: it is never asked there.
  const onbTodo = (c) => (own(c, 'onboarded') ? onbAsked(c).filter((k) => !list(c.onboarded && c.onboarded.rules).includes(k)) : []);
  // The steps of the rules asked (OB.keys): each of ONBOARD with a rule asked, then Other rules with the rest.
  function onbSteps() {
    const named = ONBOARD.flatMap(([, ks]) => ks), rest = OB.keys.filter((k) => !named.includes(k));
    return ONBOARD.map(([name, ks]) => [name, ks.filter((k) => OB.keys.includes(k))]).concat([[OTHER_STEP, rest]]).filter(([, ks]) => ks.length);
  }
  // The repository as owner/repo, from its GitHub address (repoUrl); else the project's name.
  function onbSlug() {
    const x = /^https:\/\/github\.com\/([^/]+\/[^/]+)$/.exec(typeof S.d.repoUrl === 'string' ? S.d.repoUrl : '');
    return x ? x[1] : S.d.repo;
  }
  // Each rule's default, in words; the changes that set it, sent as the Rules tab sends them, whatever the record holds
  // (none only for a Never build list that is empty already: no command sets it); and the record c with the rule at
  // its default, as the box shows it until it is set (control-defaults.json: a record with no setting). A rule with
  // no default here (one added to the Rules tab later) has no words, nothing to send and the record as it is: the box
  // keeps it as shown.
  function onbDefault(k, c) {
    const r = c.rules && typeof c.rules === 'object' ? c.rules : {}, m = S.d.modelSettings || {};
    const at = (o, rules) => Object.assign({}, c, o, rules ? { rules: Object.assign({}, r, rules) } : {});
    const role = (key) => { const s = m[key] && typeof m[key] === 'object' ? m[key] : {}; return s.default || (s.modelFrom === 'seed' ? s.model : null) || 'the pack\'s model'; };
    return onbRuleDefault(k, r, at) || onbSettingDefault(k, at, role);
  }
  // onbDefault of a rule of the record's rules (r): What to build, Never build, Push on landing, Approve visible
  // changes, Flaky-test issues start held, Split large issues; null for another. at: the record with that rule at its default.
  function onbRuleDefault(k, r, at) {
    if (k === 'build') return [BUILDS.map(([, n]) => n).join(', '), [['rules', BUILDS.map(([b]) => `${b}=on`)]], at({}, Object.fromEntries(BUILDS.map(([b]) => [b, true])))];
    if (k === 'never') {
      const n = list(r.never), steps = [];
      for (let i = 0; i < n.length; i += 10) steps.push(['rules', n.slice(i, i + 10).map((a) => `${a}=on`)]);
      return ['none', steps, at({}, { never: [] })];
    }
    if (k === 'push' || k === 'visible' || k === 'flakyheld') return ['Off', [['rules', [`${k}=off`]]], at({}, { [k]: false })];
    // Split large issues: on, as control-defaults.json has it.
    if (k === 'split') return ['On', [['rules', ['split=on']]], at({}, { split: 'on' })];
    return null;
  }
  // onbDefault of a setting that is not one of the record's rules. role(key): a seat's default model, in words.
  function onbSettingDefault(k, at, role) {
    if (k === 'dep-guard') return ['On', [['dep-guard', ['on']]], at({ depGuard: true })];
    // Land as and Test before a push: the pack's value, which a record with no setting takes.
    if (k === 'land-as') { const v = landNow(null); return [v === 'pr' ? 'Pull request' : 'Main', [['land-as', [v]]], at({ landAs: null })]; }
    if (k === 'push-check') { const v = pushCheckOn(null); return [v ? 'On' : 'Off', [['push-check', [v ? 'on' : 'off']]], at({ pushCheck: null })]; }
    if (k === 'start') return ['Queue', [['start', ['queue']]], at({ start: 'queue' })];
    if (k === 'builder') return [role('builder'), [['model', ['default']]], at({ model: null })];
    if (k === 'reviewer') return [role('reviewer'), [['reviewer', ['default']]], at({ reviewer: null })];
    // The judge's default is on, on its default model, and always accepting no kind.
    if (k === 'judge') return [`On, ${role('judge')}`, [['judge', ['on']], ['judge', ['default']], ['judge', ['always']]], at({ judgeOn: true, judge: null, judgeAlways: [] })];
    if (k === 'account') return ['the build machine\'s own login', [['account', []]], at({ account: null })];
    if (k === 'review-account') return ['the Account', [['review-account', []]], at({ reviewAccount: null })];
    if (k === 'cap') return [(S.d.control || {}).cap == null && num(S.d.cap) !== null ? String(S.d.cap) : String(CAP0), [['cap', ['off']]], at({ cap: null })];
    if (k === 'guard') return [`${GUARD0}%`, [['guard', [String(GUARD0)]]], at({ guard: GUARD0 })];
    return [null, [], at({})];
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
  // Confirms rule k at its default: its changes sent, from the setup; none to send (a rule kept as shown) sets it at
  // once, unless its row shows a draft (onbDrafted).
  function onbConfirm(k, name) {
    const [, steps] = onbDefault(k, ctl());
    if (!steps.length) { if (!onbDrafted(k)) { onbSet(k); onbDraw(); } return; }
    S.from = ONB; OB.rule = k;
    run(steps, `${name}: the default`);
    OB.rule = null;
  }
  const onbFocusable = () => Array.from(OB.box.querySelectorAll('.onboard button, .onboard select, .onboard input')).filter((x) => !x.disabled && !x.hidden);
  function onbClose(later) {
    if (later) OB.later = true;
    OB.open = false;
    OB.box.hidden = true;
    // The focus goes back where it was before the box opened, else to Set up while it shows.
    const to = OB.back && OB.back.isConnected && OB.back !== document.body ? OB.back : !OB.line.hidden ? OB.line.querySelector('button') : null;
    if (to) to.focus({ preventScroll: true });
  }
  // The first control of the step shown takes the focus.
  function onbFocusStep() {
    const first = OB.box.querySelector('.onboard-body button:not([disabled]), .onboard-body select:not([disabled]), .onboard-body input:not([disabled])');
    if (first) first.focus({ preventScroll: true });
  }
  // Next (Finish on the last step): each rule of the step not set yet is first set to its default, as its "default:"
  // button sets it, in one batch; the step moves on only once the host saved them all, and not while a row of it shows
  // a draft (onbDrafted).
  function onbNext() {
    if (onbDrafted(null)) return;
    const steps = onbSteps(), [name, ks] = steps[OB.step], repo = S.d.repo;
    const todo = ks.filter((k) => !OB.set.has(k)), sends = todo.flatMap((k) => onbDefault(k, ctl())[1]);
    const go = () => {
      todo.forEach((k) => OB.set.add(k));
      if (OB.step < steps.length - 1) { OB.step += 1; onbDraw(); onbFocusStep(); return; }
      // Finish: the rules confirmed now and those confirmed before, sent as one action.
      const c = ctl(), done = list(c && c.onboarded && c.onboarded.rules).filter((k) => typeof k === 'string' && !OB.keys.includes(k));
      run([['onboarded', done.concat(OB.keys)]], words('onboarded'));
    };
    if (!sends.length) { go(); return; }
    S.from = ONB; OB.rule = null;
    run(sends, `${name}: the defaults`).then((ok) => { if (ok && repo === OB.repo && repo === S.d.repo) go(); });
  }
  // The step shown: each rule's row as the Rules tab draws it, with its default; the steps, the count and the buttons.
  function onbDraw() {
    const h = S.ctx.h, c = ctl(), steps = onbSteps(), dlg = OB.box.querySelector('.onboard');
    OB.step = Math.max(0, Math.min(OB.step, steps.length - 1));
    const [, keys] = steps[OB.step];
    const a = OB.act;
    dlg.querySelector('.onboard-title').textContent = onbSetUp(c) ? `New rules for ${onbSlug()}` : `Set up Conveyor for ${onbSlug()}`;
    const set = (k) => OB.set.has(k);
    dlg.querySelector('.onboard-steps').replaceChildren(...steps.map(([name, ks], i) => {
      const li = h('li', `onboard-step${ks.every(set) ? ' onboard-done' : ''}`, `${i + 1}. ${name}`);
      if (i === OB.step) li.setAttribute('aria-current', 'step');
      return li;
    }));
    const n = OB.keys.filter(set).length, bar = dlg.querySelector('.onboard-bar');
    bar.max = OB.keys.length; bar.value = n;
    bar.setAttribute('aria-label', `Step ${OB.step + 1} of ${steps.length}: ${steps[OB.step][0]}`);
    // A rule not yet set (nor out) shows its default selected, not the value in force: the rows are drawn from the
    // record with each such rule at its default.
    const keep = S.ctl;
    S.ctl = OB.keys.filter((k) => !set(k) && k !== OB.out).reduce((x, k) => onbDefault(k, x)[2], c);
    // Lanes, though, is drawn from the record in force: a change there sends the whole list of lanes, for the cards at
    // once drawn, and lanes drawn for the default's cap would drop those past it. Both draws draw every row, the step's
    // rows shown: a row's own check (the Release suite's devbox check, which can lease a devbox) starts only when the
    // step shown has its row; else the draws are a probe (S.probe).
    let rows, real;
    S.probe = !keys.includes('suite');
    try {
      rows = new Map(Array.from(rules(held()).querySelectorAll('.rules-row'), (r) => [r.dataset.rule, r]));
      S.ctl = keep;
      if (keys.includes('lanes')) real = rules(held()).querySelector('.rules-row[data-rule="lanes"]');
    } finally { S.ctl = keep; S.probe = false; }
    if (keys.includes('lanes')) { if (real) rows.set('lanes', real); else rows.delete('lanes'); }
    dlg.querySelector('.onboard-body').replaceChildren(h('h3', 'board-head', steps[OB.step][0]), ...keys.filter((k) => rows.has(k)).map((k) => {
      const row = rows.get(k), [text] = onbDefault(k, c), name = row.querySelector('.board-label').textContent;
      row.dataset.set = String(set(k));
      row.querySelector('.rules-key').append(text === null
        ? button('keep as shown', 'btn-quiet onboard-default', `onboard-keep-${k}`, `${name}: keep it as shown`, () => onbConfirm(k, name))
        : button(`default: ${text}`, 'btn-quiet onboard-default', `onboard-default-${k}`, `${name}: the default, ${text}`, () => onbConfirm(k, name)),
        set(k) ? S.ctx.chip('Set', 'ok') : h('span', 'board-from', 'Click a choice to set it'));
      // The Judge's setup rule sets its always-accepted kinds too (onbDefault): their row, drawn apart on the Rules
      // tab, comes with it, as part of that one rule.
      const always = k === 'judge' && rows.get('judge-always');
      return always ? [row, always] : [row];
    }).flat());
    lock(dlg.querySelector('.onboard-body'));
    onbFoot(dlg, n, steps.length, a);
  }
  // The count, the Back and Next (Finish) buttons, and the focus of the step drawn.
  function onbFoot(dlg, n, count, a) {
    dlg.querySelector('.onboard-count').textContent = `${n} of ${OB.keys.length} rules set`;
    const last = OB.step === count - 1, next = dlg.querySelector('[data-act="onboard-next"]');
    next.textContent = last ? 'Finish' : 'Next';
    next.setAttribute('aria-label', last ? 'Finish the setup' : 'Next step');
    next.disabled = S.busy;
    dlg.querySelector('[data-act="onboard-back"]').disabled = OB.step === 0;
    // The focus stays in the box: on the control focused last, drawn again; while that one is off (a change out), on
    // the box itself, so Escape and Tab still work, and back on the control when it is on again.
    const again = a && dlg.querySelector(`[data-act="${a}"]`);
    if (again && !again.disabled) again.focus({ preventScroll: true });
    else if (!dlg.contains(document.activeElement)) dlg.focus({ preventScroll: true });
  }
  // A project set up before (its record confirms at least one rule): rules added later are only listed on the line.
  const onbSetUp = (c) => list(c && c.onboarded && c.onboarded.rules).length > 0;
  // The line, while the project is not onboarded; the box over it, unless Later shut it for this visit. ask: Set up (or
  // Review) was pressed. A project set up before never gets the box by itself: its line names the new rules and Review
  // opens the box on them (the owner, 2026-11-28).
  function drawOnboard(ask) {
    if (!S.ctx || !S.d) return;
    if (!OB.box) onbMake();
    // Another project: the box of the one before is shut (its controls would send to this one), then asked anew.
    if (OB.repo !== S.d.repo) {
      Object.assign(OB, { repo: S.d.repo, open: false, later: false, keys: [], set: new Set(), rule: null, out: null, step: 0, act: null });
      OB.box.hidden = true;
    }
    const c = S.d.repo !== null ? ctl() : null, todo = c ? onbTodo(c) : [];
    OB.line.hidden = !todo.length;
    if (!todo.length) { if (OB.open) onbClose(false); return; }
    const setUp = onbSetUp(c), open = OB.line.querySelector('button');
    OB.line.querySelector('span').textContent = setUp
      ? `${todo.length} new ${todo.length === 1 ? 'rule' : 'rules'} to review.` : 'Conveyor is not set up for this repository yet.';
    open.textContent = setUp ? 'Review' : 'Set up';
    open.setAttribute('aria-label', setUp ? 'Review the new rules' : 'Set up Conveyor for this repository');
    if (OB.open) { onbDraw(); return; }
    if (OB.later || (setUp && !ask)) return;
    OB.keys = todo; OB.open = true; OB.box.hidden = false;
    OB.back = ask ? OB.line.querySelector('button') : document.activeElement;
    onbDraw();
    onbFocusStep();
  }
  window.DASH_APP.part('rules-setup', function (shared) {
    ({ BUILDS, S, ONB, OB, num, list, ctl, landNow, pushCheckOn, words, run, button, held, rules, CAP0, onbMake,
      lock, say } = shared);
    // NOT_ASKED too, which its test checks against control-defaults.json and the keys of the Rules tab's rows.
    return { onbSet, onbConfirm, onbFocusable, onbClose, onbFocusStep, onbNext, onbDraw, drawOnboard, NOT_ASKED };
  });
})();
