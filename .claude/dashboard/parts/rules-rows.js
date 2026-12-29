// SPDX-License-Identifier: Apache-2.0
// The Rules panel: one row a rule (with the controls of a role and of an account), in groups (each part a card) with
// their index (a pill a group) and search. Part of panels/rules.js, which asks for it by name (DASH_APP.use) and gives it what it uses; boot.js loads
// it before the panels.
(() => {
  'use strict';
  // What this part uses of panels/rules.js, set when rules.js asks for the part (DASH_APP.part, at the end).
  let KIND, MODEL, KINDS_MAX, STANDING, ROWCOPY, SETS, KNOWN_KINDS, GUARDS, BUILDS, ROLES, OTHER, PART, S, ONB, OB,
    num, list, ctl, same, plural, pre, isArea, quietOk, depKnown, landNow, landKnown, PRMERGE, prNow, prKnown, pushCheckOn,
    draftOf, draftPut, draftDrop, say, send, button, choice, seg, pickList, stepper, row, wouldSkip, skipWords,
    fieldLabel, areaWould, arm, limitsLine, standingShown, pickShown, CAP0, draw, relength, rulesSuite, rulesMode, rulesNightly, rulesTestChecks, rulesTestStepOnly, rulesTestSkip, rulesSpine, rulesTestStep, presetMarks, rulesSerena, rulesPushBatch, rulesReviews, suiteSlots, run, judgeRare, rulesStart, rulesFollowupDepth, rulesHeals, rulesHealsModels,rulesDollars, rulesSplitLimits, rulesLanes, lanesIndex, capSend, findsModel, modelFind, rulesTracker, ensureTrackerLoaded, healsOf, cliOf;
  // Cached lower-cased search text per .rules-row (findText): reset on each rules() build so a retained row whose
  // content placed() updates never serves stale text, and dropped on an in-place effort menu refill.
  let findCache = new WeakMap();

  // ---- left: one row a rule ----
  // A role: its CLI (one of those installed on the loop's host, s.clis; the judge's the reviewer's too), then a model
  // from that CLI's list with the pack's models for it added, each once (a find field for over 50), then Other… for a name typed in (a
  // text box alone for a CLI with neither list), then an effort of those the CLI takes there. A model in force that
  // the list does not have is said to be "(not listed)". A pick sends nothing: the row says Unsaved, and Save sends
  // the CLI, model and effort as one action (Default clears the role); Cancel puts back what is in force. In the setup a
  // pick that leaves a whole role, or a model typed in and left, is saved at once.
  // A role the host cannot start (s.missing: its CLI gone) says so; a judge on the reviewer's CLI says it is of the
  // reviewer's family.
  // opts: optional { action: 'heals', step, defaults } for the five Self-heals step rows (rulesHealsModels).
  function modelCtl(name, key, s, opts = null) {
    const h = S.ctx.h, box = h('span', 'rules-model');
    const M = modelState(name, key, s, opts);
    const pick = cliPick(M), { model, field } = modelPick(M), effort = effortPick(M);
    modelButtons(M);
    modelMark(M);
    box.append(pick, model, ...(field ? [field] : []), effort, M.flag, M.save, M.cancel, M.was);
    if (M.missing) box.append(S.ctx.chip(`cannot start: ${M.missing}`, 'bad'));
    if (key === 'judge' && reviewerFamily(M.s)) box.append(h('span', 'board-from', 'same family as the reviewer'));
    return box;
  }
  const ownKey = (o, k) => Object.prototype.hasOwnProperty.call(o, k);
  // An OpenCode model is in force as opencode:<provider>/<model>; OpenCode lists it, and the record holds it, without the
  // mark. This, cliModels and ownEfforts are the roster Start plan's seats share (parts/ct-shell-rules.js, index.html loads it first).
  const bare = (c, m) => window.CT_SHELL.bareModel(c, m);
  const opt = (sel, value, text, on) => { const o = S.ctx.h('option', null, text); o.value = value; o.selected = on; sel.append(o); };
  // An installed CLI c (o: what it offers) offers its own models with the catalogue's models for it (s.models) after
  // them, each once; then Other… for a name typed in. One with neither list takes a typed name.
  const cliModels = (s, c, o) => window.CT_SHELL.roleModels(s, c, o);
  const modelTarget = (key, opts) => ({ action: (opts && opts.action) || (key === 'builder' ? 'model' : key), step: (opts && opts.step) || null });
  // The role key (name: its words) of modelCtl as one object M: the role in force (s, missing), what is picked here and
  // not yet saved (v, the draft, kept across redraws, tabs and reloads), and the CLI picked (cli, of) with its models.
  function modelState(name, key, s0, opts = null) {
    const { action, step } = modelTarget(key, opts);
    const { s, missing } = roleInForce(key, action, s0, opts);
    const clis = s.clis && typeof s.clis === 'object' ? s.clis : {};
    const setCli = s.modelFrom === 'control' && s.agent ? s.agent : '';
    const setModel = setCli ? bare(setCli, s.model) || '' : '', setEffort = setModel && s.effortFrom === 'control' && s.effort ? s.effort : '';
    const now = { cli: setCli, model: setModel, effort: setEffort, other: false };
    const d = draftOf(key) || now, v = keptDraft(d, d !== now && ownEfforts(s, d.cli, d.model.trim()));
    if (v !== d) draftPut(key, v);
    const cli = v.cli, of = cli && clis[cli] && typeof clis[cli] === 'object' ? clis[cli] : null;
    const listed = cliModels(s, cli, of), fallback = of && !Array.isArray(of.models) ? listed : [];
    return { name, key, action, step, s, missing, clis, setCli, setModel, setEffort, now, v, cli, of, listed, fallback, typed: typedModel(v, of, listed, fallback) };
  }
  // A kept draft's effort that its model no longer takes (own, an older model list) goes back to the default, as its menu shows, so Save never sends it.
  const keptDraft = (v, own) => (own && v.effort && !own.includes(v.effort) ? { ...v, effort: '' } : v);
  // Whether the model picked (v) is typed in: Other… picked, a model the CLI's list (listed) lacks, or a CLI (of) with
  // no list of its own and none in the catalogue (fallback).
  const typedModel = (v, of, listed, fallback) => !!of && (v.other || (v.model !== '' && !listed.includes(v.model)) || (!Array.isArray(of.models) && !fallback.length));
  // Effort and source for a Self-heals step (healsmodel(), conveyor/lib/healscheck.sh): opencode and antigravity run
  // with no default effort; claude and codex default to medium.
  const healsEffort = (cur, cli) => (cur.set && cur.effort ? { effort: cur.effort, effortFrom: 'control' }
    : { effort: cli === 'opencode' || cli === 'antigravity' ? null : 'medium', effortFrom: 'seed' });
  // Synthesizes a Self-heals step's in-force seat object from its backing modelSettings seat (s0), ctl().heals, and
  // d.healsModels (opts.defaults). Legacy cli-less entries resolve via cliOf(); an uninstalled saved cli reports missing.
  function healsRole(s0, opts) {
    const heals = S.ctl ? S.ctl.heals : (S.d.control || {}).heals;
    const cur = healsOf(heals, opts.defaults, opts.step), dflt = healsOf(null, opts.defaults, opts.step).model;
    const clis = s0 && s0.clis && typeof s0.clis === 'object' ? s0.clis : {};
    const cli = cur.set ? (cur.cli || cliOf(s0, cur.model) || '') : '';
    const effCli = cli || cliOf(s0, dflt) || '';
    const missing = cur.set && cli && !ownKey(clis, cli) ? `${cli} is not installed` : null;
    const s = Object.assign({}, s0, {
      agent: cli, model: cur.set ? cur.model : (dflt || null), modelFrom: cur.set ? 'control' : 'seed',
      ...healsEffort(cur, effCli), default: dflt || null, missing,
    });
    return { s, missing };
  }
  // On Default the host picks the light model's CLI. Antigravity runs without effort.
  const relnotesEffort = (cli) => cli && cli !== 'antigravity' ? 'low' : null;
  // The role s as in force, and why the host cannot start it (missing, from the snapshot). A record the host answered
  // with since the snapshot says what is set here (as the Board's). A role the host took since the snapshot is one it
  // can start.
  function roleInForce(key, action, s, opts = null) {
    if (opts && opts.step) return healsRole(s, opts);
    let missing = typeof s.missing === 'string' && s.missing ? s.missing : null;
    if (key === 'relnotes') {
      const { clis, models, modelEfforts } = s;
      s = heldRole(key, action, { clis, models, modelEfforts, default: 'light model' });
      if (s.effortFrom === 'seed') s.effort = relnotesEffort(s.agent);
      missing = s.agent && !ownKey(clis, s.agent) ? `${s.agent} is not installed` : null;
    } else if (S.ctl && ownKey(S.ctl, action)) {
      if (!same(S.ctl[action], (S.d.control || {})[action])) missing = null;
      s = heldRole(key, action, s);
    }
    return { s, missing };
  }
  // The role s as the record the host answered with sets it. The judge's role counts when it names its CLI (the
  // reviewer's too; one no longer installed is shown as set, and as unable to start) or, named by its model alone, a
  // model of its choices, as on the host; left at default it runs on s.default, which the snapshot names whatever is set.
  function heldRole(key, action, s) {
    const value = ctl()[action];
    const set = value && typeof value === 'object' ? value : null;
    const r = set && (key !== 'judge' || set.cli || list(s.choices).includes(set.model)) ? set : null;
    return Object.assign({}, s, {
      model: r ? r.model : (s.modelFrom === 'seed' ? s.model : (s.default || null)), modelFrom: r ? 'control' : 'seed',
      effort: r && r.effort ? r.effort : (s.effortFrom === 'seed' ? s.effort : null), effortFrom: r && r.effort ? 'control' : 'seed',
      agent: r && r.cli ? r.cli : s.agent,
    });
  }
  const modelUnsaved = (M) => { const d = draftOf(M.key); return !!d && (d.cli !== M.setCli || d.model.trim() !== M.setModel || d.effort !== M.setEffort); };
  // A change o to the draft of M's role: one that comes back to what is in force is no draft.
  function modelEdit(M, o, redraw) {
    const { key } = M;
    const d = Object.assign({}, draftOf(key) || M.now, o);
    if (d.cli === M.setCli && d.model.trim() === M.setModel && d.effort === M.setEffort && !(d.other && !d.model.trim())) draftDrop(key); else draftPut(key, d);
    // In the setup each choice is saved at once: a pick that leaves a whole role (the default, or a CLI with its model),
    // the one in force too while the role is not yet set there (Codex, then Default, before a model is picked).
    if (S.from === ONB && redraw && (!d.cli || d.model.trim()) && (draftOf(key) || !OB.set.has(key))) { draftPut(key, d); modelSaveNow(M); return; }
    if (redraw) draw(); else modelMark(M);
  }
  // A model typed in, in the setup, is saved when the field f is left (or Enter).
  const typedSave = (M, f) => f.addEventListener('change', () => { if (S.from === ONB && draftOf(M.key)) modelSaveNow(M); });
  // The CLI menu of M's role.
  function cliPick(M) {
    const { name, key, s, clis, cli, of, setCli, now } = M;
    const dflt = s.default || (s.modelFrom === 'seed' && s.model);
    const pick = S.ctx.h('select', 'field board-select');
    pick.dataset.act = `${key}-cli`; pick.setAttribute('aria-label', `${name} CLI`);
    opt(pick, '', dflt ? `Default (${dflt})` : 'Default', cli === '');
    Object.keys(clis).forEach((c) => opt(pick, c, c, c === cli));
    if (cli && !of) opt(pick, cli, `${cli} (not installed)`, true);
    // Another CLI starts with no model picked; the one in force, with its own.
    pick.addEventListener('change', () => modelEdit(M, pick.value === setCli ? now : { cli: pick.value, model: '', effort: '', other: false }, true));
    return pick;
  }
  // The model menu of M's role, or its field when the CLI lists no model, and the field of Other… (field, or null). A list of over 50 models is a find field (parts/rules-modelfind.js): a pick there is as the menu's, a text typed as Other…'s. In the setup a text typed there is saved when the focus leaves the field and its rows (leave), not at its change: that came before a click on a row, whose redraw took the row out. A focus that leaves is no event the setup marks its row from (OB.rule, panels/rules.js), so leave marks it: the row saved is set, and Next does not send the preset's model over it.
  function modelPick(M) {
    const h = S.ctx.h, { name, key, v, cli, of, listed, fallback, typed } = M, chosen = (m) => { const own = ownEfforts(M.s, cli, m); return { other: false, model: m, ...(own && !own.includes(v.effort) ? { effort: '' } : {}) }; };
    let model, field = null;
    if (of && findsModel(listed)) {
      model = modelFind({ cli, listed, value: v.model, act: `${key}-model`, label: `${name} model`, pick: (m) => modelEdit(M, chosen(m), true), type: (t) => { modelEdit(M, { model: t, other: false }, false); M.refill(t.trim()); }, leave: () => { if (S.from !== ONB || !draftOf(M.key)) return; const r = model.closest('.rules-row'); OB.rule = r ? r.dataset.rule : null; try { modelSaveNow(M); } finally { OB.rule = null; } } });
    } else if (of && !Array.isArray(of.models) && !fallback.length) {
      model = h('input', 'field rules-field');  // This CLI lists no models and the catalogue none for it: its model is typed in.
      model.type = 'text'; model.value = v.model; model.placeholder = `a ${cli} model`;
      model.addEventListener('input', () => { modelEdit(M, { model: model.value }, false); M.refill(model.value.trim()); });
      typedSave(M, model);
    } else {
      model = h('select', 'field board-select');
      if (!cli) opt(model, '', 'Default model', true);
      else {
        opt(model, '', 'Pick a model', !typed && v.model === '');
        listed.forEach((m) => opt(model, m, m, !typed && m === v.model));
        // A CLI no longer installed has no list: the model set for it is shown as it is.
        if (of) opt(model, OTHER, 'Other…', typed);
        else if (v.model) opt(model, v.model, `${v.model} (not listed)`, true);
      }
      model.disabled = !cli;
      model.addEventListener('change', () => modelEdit(M, model.value === OTHER ? { other: true, model: typed ? v.model : '' } : chosen(model.value), true));
      if (typed) {
        field = h('input', 'field rules-field');  // Other…: a name the list does not have, typed in beside it.
        field.type = 'text'; field.value = v.model; field.placeholder = `a ${cli} model`;
        field.dataset.act = `${key}-model-other`; field.setAttribute('aria-label', `${name} model, not listed`);
        field.addEventListener('input', () => { modelEdit(M, { model: field.value, other: true }, false); M.refill(field.value.trim()); });
        typedSave(M, field);
      }
    }
    model.dataset.act = `${key}-model`; model.setAttribute('aria-label', `${name} model`);
    return { model, field };
  }
  // The effort menu of M's role. ownEfforts: the efforts the Antigravity model m takes, from seat s's modelEfforts (modeleffs() of lib/paths.sh: agy refuses another), else null: its CLI's. A model picked that does not take the effort picked starts at the default effort. M.refill(m): the menu again for the model m typed in (Other…, no redraw while typed); an effort m does not take goes back to the default effort, so Save never sends it.
  const ownEfforts = (s, cli, m) => window.CT_SHELL.ownEfforts(s, cli, m);
  // The words of the Default effort option of role key's seat s with the CLI cli picked: the seeded effort it runs at,
  // or none for a CLI the host runs with no effort at default (seatnow(), conveyor/pylib/control/seats.py: an
  // Antigravity seat, an OpenCode builder; healsmodel(), conveyor/lib/healscheck.sh: a Self-heals step on opencode or antigravity).
  function effortDefault(s, key, cli) {
    const effort = key === 'relnotes' ? relnotesEffort(cli) : s.effortFrom === 'seed' && s.effort;
    const bareCli = cli === 'antigravity' || ((key === 'builder' || key.startsWith('heals-')) && cli === 'opencode');
    return effort && !bareCli ? `Default effort (${effort})` : 'Default effort';
  }
  function effortPick(M) {
    const { name, key, s, v, cli, of } = M, effort = S.ctx.h('select', 'field board-select');
    effort.dataset.act = `${key}-effort`; effort.setAttribute('aria-label', `${name} effort`);
    const fill = (m, now) => { effort.replaceChildren(); opt(effort, '', effortDefault(s, key, cli), now === ''); list(ownEfforts(s, cli, m) || (of ? of.efforts : s.efforts)).forEach((e) => opt(effort, e, e, e === now)); };
    fill(v.model.trim(), v.effort); effort.disabled = !cli;
    M.refill = (m) => { const own = ownEfforts(s, cli, m), drop = !!own && !own.includes(effort.value); if (drop && effort.value) modelEdit(M, { effort: '' }, false); fill(m, drop ? '' : effort.value); const r = effort.closest('.rules-row'); if (r) findCache.delete(r); };
    effort.addEventListener('change', () => modelEdit(M, { effort: effort.value }, true));
    return effort;
  }
  // Save sends M's role whole, as one action.
  function modelSaveNow(M) {
    const { name, key, action, step } = M;
    const d = draftOf(key);
    if (!d) return;
    const m = d.model.trim();
    if (d.cli && !m) { say(`Pick a model for ${name} first.`); return; }
    if (d.cli && !MODEL.test(m)) { say('A model is one word of letters, digits and . _ : / @ [ ] -, starting with a letter or a digit.'); return; }
    const tail = d.cli ? [d.cli, m].concat(d.effort ? [d.effort] : []) : ['default'];
    const args = step ? [step, ...tail] : tail;
    // Refused, the draft stays, still unsaved, with the host's refusal in the row. Saved, the line shows in this
    // panel (where), not the one clicked or typed in while the host answered.
    const repo = S.d.repo, where = S.from;
    send(action, args).then((ok) => {
      if (!ok) return;
      draftDrop(key, repo);
      if (repo !== S.d.repo) return;
      draw();
      say(`Saved: ${name} now ${d.cli ? `${m} · ${d.effort || 'default effort'}` : 'the default'}`, null, where);
    });
  }
  // Save and Cancel of M's role, which show only while it is unsaved (with its Unsaved mark, flag), and the model in force (was), added
  // to M. Cancel puts back what is in force. The model in force is "(not listed)" when its CLI, installed, offers a list without it (a
  // name typed in). The selects show it, so it is not said again beside them: it shows only while they show an unsaved change, or to
  // say it is not listed. It is the label "In force" and the measures CLI (when one is set), Model and Effort.
  function modelButtons(M) {
    const { name, key, s, clis } = M, T = S.ctx.text;
    M.flag = S.ctx.chip('Unsaved', 'warn');
    M.save = button('Save', 'btn-primary', `${key}-save`, `Save the CLI, model and effort for ${name}`, () => modelSaveNow(M));
    M.cancel = button('Cancel', 'btn-quiet', `${key}-cancel`, `Put the ${name} back as it is in force`, () => { draftDrop(key); draw(); });
    const inForce = s.agent && clis[s.agent] && typeof clis[s.agent] === 'object' ? cliModels(s, s.agent, clis[s.agent]) : null;
    M.unlisted = !!(inForce && inForce.length && s.model && !inForce.includes(bare(s.agent, s.model)));
    (M.was = S.ctx.h('span', 'fact-row rules-in-force')).append(S.ctx.h('span', 'board-label', 'In force'), ...(s.agent ? [T.measure('CLI', s.agent)] : []), T.measure('Model', `${s.model || 'not set'}${M.unlisted ? ' (not listed)' : ''}`), T.measure('Effort', s.effort || 'not set'));
  }
  function modelMark(M) { const on = modelUnsaved(M); [M.flag, M.save, M.cancel].forEach((x) => { x.hidden = !on; }); M.was.hidden = !on && !M.unlisted; }
  // The engine runs a judge on the reviewer's CLI as any other: the judge's row (s) says it is no second family. A role
  // the host took since the snapshot is known by its CLI alone. One cleared to the default, or set by its model alone,
  // runs on a CLI the snapshot does not yet name; so does a judge left at the default once the reviewer changes, as the
  // default judge is of another family than the reviewer's. Nothing is said until the snapshot names it.
  function reviewerFamily(s) {
    const moved = (k) => !!S.ctl && ownKey(S.ctl, k) && !same(S.ctl[k], (S.d.control || {})[k]);
    const rc = moved('reviewer') ? S.ctl.reviewer : undefined;
    const rv = rc !== undefined ? (rc && rc.cli) || null : ((S.d.modelSettings || {}).reviewer || {}).agent;
    const jc = moved('judge') ? S.ctl.judge : (S.d.control || {}).judge;
    const jSet = !!(jc && typeof jc === 'object' && jc.model);
    const jv = jSet && jc.cli ? jc.cli : (moved('judge') || (!jSet && moved('reviewer')) ? null : s.agent);
    return !!(jv && jv === rv);
  }
  // One of the host file's accounts, by name, or the default; the record's name is listed even when the host file no
  // longer lists it, so what is set is never shown as another. A pick sends `action`, or with put (the Presets editor's
  // row) is put(the name, null for the default). ACCOUNT_DFLT: what each record key's default is, in words.
  const ACCOUNT_DFLT = { account: "the build machine's own login", reviewAccount: 'the Card account' };
  function accountCtl(name, action, set, dflt, put) {
    const h = S.ctx.h, names = list(S.d.accounts).filter((x) => typeof x === 'string');
    const now = typeof set === 'string' ? set : '';
    if (!names.length && !now) return h('span', 'board-from', `The build machine has no other account, so cards use ${dflt}.`);
    const sel = h('select', 'field board-select');
    sel.dataset.act = action; sel.setAttribute('aria-label', name);
    const opt = (value, text) => { const o = h('option', null, text); o.value = value; o.selected = value === now; sel.append(o); };
    opt('', `Default (${dflt})`);
    names.concat(now && !names.includes(now) ? [now] : []).forEach((x) => opt(x, x));
    sel.addEventListener('change', () => (put ? put(sel.value || null) : send(action, sel.value ? [sel.value] : [])));
    return sel;
  }
  function rules() {
    findCache = new WeakMap();
    const h = S.ctx.h, d = S.d, c = ctl(), el = h('section', 'rules-side');
    el.append(h('h3', 'board-head', 'Rules'));
    // The machine answered (one it cannot reach gives the panel its error state), but the settings it holds do not
    // read: no restart repairs them, and no new card is picked until they are fixed there.
    if (!c) {
      el.append(h('p', 'warn-note', 'Conveyor could not read its settings on the build machine. You cannot see or change the rules here, and Conveyor picks no new card. Run Conveyor\'s control command on the build machine: it says what is wrong.'));
      return el;
    }
    const r = c.rules && typeof c.rules === 'object' ? c.rules : {};
    rulesBuild(el, r); rulesFollowupDepth(el, r); rulesNever(el, d, r); rulesCap(el, d, c); rulesQuiet(el, r); rulesGuard(el, d, c); rulesAtOnce(el, c); rulesMode(el, c); rulesSuite(el, c); rulesNightly(el, r); rulesTestChecks(el, r); rulesTestStepOnly(el, r); rulesTestSkip(el, r); rulesTestStep(el, c, r); rulesSpine(el); rulesSeats(el, d); rulesJudge(el, c, d);
    rulesAccounts(el, c); rulesSerena(el, r); rulesHealsModels(el, d, modelCtl); rulesGates(el, c, r); rulesLand(el, c); rulesCheck(el, c, r); rulesPushBatch(el, r); rulesLint(el, r); rulesSplit(el, r); rulesSplitLimits(el); rulesHeals(el, r); rulesDollars(el, r); rulesTestIssues(el, r);
    rulesPick(el, d, r); rulesReviews(el, r, c); rulesP3Fix(el, r); rulesCores(el); rulesStanding(el); nested(el, c, r); presetMarks(el); rulesIndexed(el);
    return el;
  }
  // The rows that act only through the rule of another row: [that row (by its rule), its rows, whether that rule is
  // off now (c: the control record; r: its rules), the note the rows show while it is].
  const DEPS = [
    ['split', ['split-donewhen', 'split-files', 'split-areas', 'split-chars'], (c, r) => r.split === 'off', 'Split large issues is Off: these limits apply once it is Shadow or On.'],
    ['judge', ['judge-always'], (c) => c.judgeOn !== true, 'The Judge is Off: these kinds apply once it is On.'],
    ['land-as', ['pr-merge'], (c) => landNow(c) !== 'pr', 'Send landed cards to is Main: there is no pull request to merge.'],
    ['suite-mode', ['atonce'], (c) => c.suiteMode === 'serial', 'Release suite mode is One by one: a release runs one test file at a time unless you pick In parallel for it. Run full test suite and Push landed in Push and tests still use this.'],
    ['testskip', ['teststep'], (c, r) => r.testskip === true, 'Run the Test step is Off: there is no Test step to skip.'],
  ];
  // Each such row sits under its rule's row (data-parent), dimmed while that rule is off (data-dim), with the note; its
  // controls stay on. The Split large issues limits are one grid (.rules-split-grid) with one note; another row shows
  // its note in its controls. Every row keeps its own rule (data-rule), so the index and the setup still find it.
  function nested(el, c, r) {
    const h = S.ctx.h;
    DEPS.forEach(([parent, keys, isOff, text]) => {
      const rows = keys.map((k) => el.querySelector(`:scope > .rules-row[data-rule="${k}"]`)).filter(Boolean), off = isOff(c, r);
      if (!rows.length) return;
      rows.forEach((x) => { x.dataset.parent = parent; if (off && keys.length === 1) x.dataset.dim = 'true'; });
      const note = off ? h('p', 'rules-dep-note', text) : null;
      if (keys.length === 1) { if (note) rows[0].querySelector('.rules-ctl').prepend(note); return; }
      const grid = h('div', 'rules-split-grid');
      grid.dataset.parent = parent;
      if (off) grid.dataset.dim = 'true';
      rows[0].before(grid);
      grid.append(...[note, ...rows].filter(Boolean));
    });
  }
  // The rows of the Rules panel (rules), a function each, in the panel's order: each appends its rows to el. d: the
  // snapshot's part; c: the control record; r: its rules.
  function rulesBuild(el, r) {
    const h = S.ctx.h;
    // Build: each choice, and what turning one off would skip, said before it is turned off. One that would skip queued
    // issues takes a second click: the first arms it, its button then naming the count.
    const would = BUILDS.filter(([k]) => r[k] !== false).map(([k, name]) => [name, wouldSkip(k)]).filter(([, k]) => k > 0);
    el.append(row('build', 'Build issues', 'which issues Conveyor may pick',
      seg('Build issues', ...BUILDS.map(([k, name]) => {
        const on = r[k] !== false, k2 = on ? wouldSkip(k) : 0, armed = k2 > 0 && S.armed === `rule-${k}`;
        const b = choice(armed ? `Turn ${name} off: skip ${k2}` : name, `rule-${k}`,
          armed ? `Confirm: turn ${name} off and skip ${plural(k2, 'queued issue', 'queued issues')}` : `Build ${name}: ${on ? 'on' : 'off'}${k2 ? `; turning it off would skip ${k2} queued` : ''}`, on, () => {
            if (k2 > 0 && !armed) { arm(`rule-${k}`); say(`${skipWords(name, k2)} Click again to turn it off.`); return; }
            S.armed = null;
            send('rules', [`${k}=${on ? 'off' : 'on'}`], null, ['rules', [`${k}=${on ? 'on' : 'off'}`]]);
          });
        if (armed) { b.classList.add('board-danger'); b.dataset.armed = ''; }
        return b;
      })),
      would.length ? h('p', 'rules-would', would.map(([name, k]) => skipWords(name, k)).join(' ')) : null));
  }
  // Never build's control: the labels (never), each removable, a field to add one, and what adding it would skip. st
  // holds the field's text (st.area: the Rules tab's S, the Presets editor's own), listId names the field's pick list.
  // add(a) and remove(a) make the change; add gives back (or resolves to) whether it was taken, which empties the field.
  function neverCtl(d, never, st, listId, add, remove) {
    const h = S.ctx.h, items = h('span', 'rules-list');
    never.forEach((a) => { const item = h('span', 'rules-item'); item.append(S.ctx.chip(a, 'warn'), button('Remove', 'btn-quiet', 'area-on', `Build ${a} again`, () => remove(a))); items.append(item); });
    if (!items.firstChild) items.append(h('span', 'board-from', 'none'));
    const field = h('input', 'field rules-field');
    field.type = 'text'; field.placeholder = `${pre() || ''}infra`; field.dataset.act = 'area-name';
    field.setAttribute('aria-label', 'An area label never to build'); field.value = st.area;
    // The area labels of the open, queued and held issues, not already never built, to pick from.
    const areas = new Set();
    list(d.open && d.open.issues).concat(list(d.queue), list(d.held), list(d.open && d.open.held))
      .forEach((x) => list(x && x.labels).concat(list(x && x.areas)).forEach((l) => { if (isArea(l) && !never.includes(l)) areas.add(l); }));
    const areaPick = pickList(listId, Array.from(areas).sort()), areaNote = h('p', 'rules-would');
    if (areaPick) field.setAttribute('list', areaPick.id);
    areaNote.dataset.would = 'area'; areaNote.setAttribute('aria-live', 'polite'); areaNote.textContent = areaWould(st.area, never);
    field.addEventListener('input', () => { st.area = field.value; areaNote.textContent = areaWould(st.area, never); });
    const go = () => {
      const a = fieldLabel(st.area);
      if (!a) { say(`An area label is letters, digits, dots, dashes, underscores or slashes, as ${pre() || ''}infra.`); return; }
      Promise.resolve(add(a)).then((ok) => { if (ok) { st.area = ''; draw(); } });
    };
    field.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); go(); } });
    const form = h('span', 'rules-add');
    form.append(...[field, areaPick, button('Add', 'btn-quiet', 'area-off', 'Never build the issues with this area label', go)].filter(Boolean));
    return [items, form, areaNote];
  }
  function rulesNever(el, d, r) {
    el.append(row('never', 'Never build', 'labels Conveyor skips', ...neverCtl(d, list(r.never), S, 'rules-areas',
      (a) => send('rules', [`${a}=off`], null, ['rules', [`${a}=on`]]), (a) => send('rules', [`${a}=on`], null, ['rules', [`${a}=off`]]))));
  }
  // Cards at once in force: the record's cap, else the one in force when the snapshot's cap came from the seed (d.cap),
  // else the seed's own, CAP0 (a record with no cap runs at it: capnow in control.sh). So the setup, which shows the
  // record with no cap until the rule is set, and a cap just cleared here, both step from a number. Also the summary
  // strip's Belt & lanes tile (rules-studio.js).
  const capOf = (d, c) => (num(c.cap) !== null ? num(c.cap) : ((d.control || {}).cap == null && num(d.cap) !== null ? num(d.cap) : CAP0));
  function rulesCap(el, d, c) {
    const h = S.ctx.h;
    const capSet = num(c.cap), capNow = capOf(d, c);
    const back = capSet !== null ? String(capSet) : 'off', capTo = (to) => capSend(c, back, to); // its Undo puts back the lanes it drops too
    const add = () => capTo(String(capNow + 1));
    const lane = button('+ Add lane', 'btn-primary', 'lanes-add', 'Add a lane by raising Cards at once', add);
    lane.disabled = capNow >= 100;
    lane.hidden = true;
    el.append(row('cap', ...ROWCOPY.cap,
      stepper('cards at once', String(capNow), () => capTo(String(capNow - 1)), add, capNow > 1, !lane.disabled),
      h('span', 'board-from', capSet !== null ? 'set here' : 'the default'),
      capSet !== null ? button('Default', 'btn-quiet', 'cap-off', 'Cards at once: back to the default', () => capTo('off')) : null, lane));
    rulesLanes(el, c, capNow); // the lanes (parts/rules-lanes.js)
  }
  function rulesQuiet(el, r) {
    const h = S.ctx.h, z = window.DASH_APP.schedule(), name = `Quiet hours (${z.abbr})`;
    const what = `Conveyor starts no new card during this window in ${z.id}. Cards in progress finish.`;
    const clock = { utc: (v) => v };
    if (!ownKey(r, 'quiet')) { el.append(row('quiet', name, what, newer(false))); return; }
    const repo = S.d.repo;
    if (r.quiet !== null && !quietOk(r.quiet)) {
      el.append(row('quiet', name, what, S.ctx.chip('Invalid quiet hours in the control record', 'bad')));
      return;
    }
    const cur = typeof r.quiet === 'string' && r.quiet ? r.quiet : '';
    const chip = cur ? S.ctx.chip(z.label(cur), 'warn') : S.ctx.chip('Off', 'quiet');
    const field = h('input', 'field rules-field');
    field.type = 'text'; field.placeholder = '22:00-06:00'; field.dataset.act = 'quiet-window';
    field.setAttribute('aria-label', name);
    const draft = S.quietDraft.get(repo);
    field.value = draft && draft.form === window.DASH_APP.form() ? draft.text
      : draft ? (quietOk(draft.utc) ? z.local(draft.utc) : draft.text) : cur && z.local(cur);
    field.addEventListener('input', () => {
      S.quietDraft.set(repo, { form: window.DASH_APP.form(), text: field.value, utc: z.range(field.value) });
    });
    const save = () => {
      const raw = field.value.trim(), val = raw === '' || raw === 'off' ? 'off' : z.range(raw);
      if (val !== 'off' && !quietOk(val)) {
        say(`Enter different start and end times in ${z.abbr}, such as 22:00-06:00, or off.`);
        return;
      }
      send('rules', [`quiet=${val === 'off' ? val : clock.utc(val)}`]).then((ok) => { if (ok) { S.quietDraft.delete(repo); draw(); } });
    };
    field.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); save(); } });
    const off = cur ? button('Off', 'btn-quiet', 'quiet-off', 'Turn off quiet hours', () => {
      send('rules', ['quiet=off']).then((ok) => { if (ok) { S.quietDraft.delete(repo); draw(); } });
    }) : null;
    const form = h('span', 'rules-add');
    form.append(field, button('Save', 'btn-quiet', 'quiet-save', `Save ${name}`, save), window.DASH_APP.zoneLink('Change timezone'));
    if (off) form.append(off);
    el.append(row('quiet', name, what, chip, form));
  }
  function rulesAtOnce(el, c) {
    const h = S.ctx.h, at = num(c.suiteAtOnce), slots = S.cores && typeof S.cores.slots === 'number' ? S.cores.slots : null;
    const to = (n) => () => send('atonce', [String(n)], null);
    // On a devbox or an ssh box the cap is that box's test slots, not this machine's.
    const far = suiteSlots(c);
    const note = far ? (far.n === null ? null : `Capped at the suite machine's slots: ${far.n} on the ${far.kind === 'devbox' ? 'devbox' : 'box'}.`)
      : at !== null && slots !== null && at > slots ? `Runs at ${slots}: the machine has ${slots} test slot${slots === 1 ? '' : 's'}.` : null;
    el.append(row('atonce', 'Test files at once', 'test files a parallel release suite runs together, and the slot limit for Run full test suite and Push landed',
      at === null ? newer(false) : stepper('test files at once', String(at), to(at - 1), to(at + 1), at > 1, at < 999),
      note ? h('span', 'board-from', note) : null));
  }
  function guard5hChoices(c) {
    return Array.from({ length: 101 }, (_, pct) => {
      const value = pct ? String(pct) : 'off';
      return { value, label: pct ? `${pct}%` : 'Off', selected: pct === (c.guard5h ?? 0), command: ['guard-5h', [value]] };
    });
  }
  function rulesGuard(el, d, c) {
    const h = S.ctx.h;
    // Pause at the weekly Claude limit: Off and three percents (and the one set, when it is another), beside the use now.
    const guard = num(c.guard);
    const pcts = GUARDS.concat(guard !== null && !GUARDS.includes(guard) ? [guard] : []).sort((a, b) => a - b);
    const lim = d.limit && num(d.limit.pct) !== null ? d.limit.pct : null;
    const reading = lim === null ? h('span', 'board-from', 'the Board does not know the use now') : S.ctx.text.measure('Used', `${Math.round(lim * 10) / 10}%`, '%');
    el.append(row('guard', 'Pause at the weekly Claude limit', 'Conveyor starts no new card when your weekly Claude use reaches this percent.',
      seg('Pause at the weekly Claude limit', choice('Off', 'guard-off', 'Pause when the weekly limit reaches: off', guard === null, () => { if (guard !== null) send('guard', ['off'], null, ['guard', [String(guard)]]); }),
      ...pcts.map((p) => choice(`${p}%`, `guard-${p}`, `Pause Conveyor when the weekly limit reaches ${p} percent`, guard === p, () => { if (guard !== p) send('guard', [String(p)], null, ['guard', [guard === null ? 'off' : String(guard)]]); }))),
      reading, lim === null ? null : S.ctx.text.limitAge(d.limit), guard === null ? S.ctx.chip('no guard set', 'warn') : null));
    const name = 'Pause at the 5-hour Claude limit', pick = h('select', 'field board-select');
    pick.dataset.act = 'guard-5h';
    pick.setAttribute('aria-label', name);
    const choices = guard5hChoices(c);
    choices.forEach((o) => opt(pick, o.value, o.label, o.selected));
    pick.addEventListener('change', () => send(...choices[pick.selectedIndex].command));
    el.append(row('guard5h', name, 'Conveyor starts no new card when your Claude use in the 5-hour window reaches this percent.', pick));
  }
  function rulesSeats(el, d) {
    const h = S.ctx.h;
    // Builder and Reviewer: CLI, model and effort.
    const m = d.modelSettings;
    el.append(row('builder', 'Builder', 'Builds the card and fixes findings.', m && m.builder ? modelCtl('Builder', 'builder', m.builder) : h('span', 'board-from', 'The build machine names no models yet.')));
    el.append(row('reviewer', 'Reviewer', 'Reviews each round of changes.', m && m.reviewer ? modelCtl('Reviewer', 'reviewer', m.reviewer) : h('span', 'board-from', 'The build machine names no models yet.')));
  }
  function rulesJudge(el, c, d) {
    const h = S.ctx.h, m = d.modelSettings;
    // Judge: on or off, its CLI, model and effort (every installed CLI, the reviewer's too; the default names the one
    // of another family it runs on when none is set), the levels it may decline a finding at as a rare case (judgeRare),
    // and the finding kinds it always accepts, each removable, with a field to add one. The kinds are sent whole.
    const judgeOn = c.judgeOn === true, kinds = list(c.judgeAlways).filter((k) => typeof k === 'string');
    const always = h('span', 'rules-list');
    always.dataset.list = 'judge-kinds';
    always.append(h('span', 'board-from', kinds.length ? 'always accepts' : 'always accepts no kind'));
    kinds.forEach((k) => {
      const item = h('span', 'rules-item');
      item.append(S.ctx.chip(k, 'info'), button('Remove', 'btn-quiet', 'judge-kind-remove', `Always accept ${k} findings no more`, () => send('judge', ['always'].concat(kinds.filter((x) => x !== k)))));
      always.append(item);
    });
    const kind = h('input', 'field rules-field');
    kind.type = 'text'; kind.placeholder = 'security'; kind.dataset.act = 'judge-kind';
    kind.setAttribute('aria-label', 'A finding kind the judge always accepts');
    kind.value = S.kind;
    kind.addEventListener('input', () => { S.kind = kind.value; });
    const kindPick = pickList('rules-kinds', KNOWN_KINDS.filter((k) => !kinds.includes(k)));
    if (kindPick) kind.setAttribute('list', kindPick.id);
    const addKind = () => {
      const k = S.kind.trim();
      if (!KIND.test(k)) { say('A finding kind is one word of letters, digits, dashes or underscores, as security.'); return; }
      if (kinds.includes(k)) { say(`The judge already always accepts ${k} findings.`); return; }
      if (kinds.length >= KINDS_MAX) { say(`The judge always accepts ${KINDS_MAX} kinds at most.`); return; }
      send('judge', ['always'].concat(kinds, [k])).then((ok) => { if (ok) { S.kind = ''; draw(); } });
    };
    kind.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); addKind(); } });
    const kindForm = h('span', 'rules-add');
    kindForm.append(...[kind, kindPick].filter(Boolean), button('Add', 'btn-quiet', 'judge-kind-add', 'Always accept the findings of this kind', addKind));
    el.append(row('judge', 'Judge', 'Decides which review findings count.',
      seg('Judge', choice('On', 'judge-on', 'Judge: on', judgeOn, () => { if (!judgeOn) send('judge', ['on'], null, ['judge', ['off']]); }),
        choice('Off', 'judge-off', 'Judge: off', !judgeOn, () => { if (judgeOn) send('judge', ['off'], null, ['judge', ['on']]); })),
      seg('Reviews with a P0 or P1 finding', ...['on', 'off'].map((v) => {
        const label = v === 'on' ? 'Skip P0/P1' : 'Judge P0/P1', active = c.judgeSkipP01 === (v === 'on');
        return choice(label, 'judge-skip-p01-' + v, label, active, () => {
          if (!active) send('judge', ['skip-p01', v]);
        });
      })),
      m && m.judge ? modelCtl('Judge', 'judge', m.judge) : h('span', 'board-from', 'The build machine names no model for the reviewer, so none for the judge.'), judgeRare(c)));
    el.append(row('judge-always', 'Findings the Judge always accepts','Finding kinds the Judge accepts every time.', always, kindForm));
    rulesRelnotes(el, c, m);
  }
  function rulesRelnotes(el, c, m) {
    const name = 'Release notes', enabled = c.rules?.relnotes;
    const known = typeof enabled === 'boolean' && ownKey(c, 'relnotes');
    const buttons = ['on', 'off'].map((word) => {
      const active = enabled === (word === 'on');
      const b = choice(word === 'on' ? 'On' : 'Off', `relnotes-${word}`, `${name}: ${word}`, active,
        () => { if (!active) send('rules', [`relnotes=${word}`]); });
      b.disabled = !known;
      return b;
    });
    el.append(row('relnotes', name, 'Write notes when a card lands. Skip split parts and review follow-ups.',
      seg(name, ...buttons), !known ? newer(known) : m?.builder?.clis ? modelCtl(name, 'relnotes', m.builder)
        : S.ctx.h('span', 'board-from', 'The build machine names no models yet.')));
  }
  function rulesAccounts(el, c) {
    // Card account: the Claude account of the host's accounts this project's cards use, and one for its reviews when the
    // reviewer is Claude. A change reaches the cards started after it; a card in flight keeps its own.
    el.append(row('account', 'Card account', 'Claude login for new cards. Running cards keep their current login.', accountCtl('Card account', 'account', c.account, ACCOUNT_DFLT.account)));
    el.append(row('review-account', 'Review account', 'Separate Claude login for reviews. Used only when the Reviewer runs on Claude.', accountCtl('Review account', 'review-account', c.reviewAccount, ACCOUNT_DFLT.reviewAccount)));

    // Your new issues start in, Collaborators' issues start in and Outside issues (rules-moves.js).
    rulesStart(el, c);
  }
  // Wait for the issues it depends on, Auto-push landed cards and Approve visible changes: the words under each name say what
  // it does, whichever choice is set; what Off means shows beside the switch only while Off is set. An engine that
  // does not know one (its record has no depGuard, rules.push or rules.visible) is sent neither choice.
  const offLine = (on, text) => (on ? null : S.ctx.h('span', 'board-from rules-off', `off: ${text}`));
  const newer = (known) => (known ? null : S.ctx.h('span', 'board-from', 'needs a newer Conveyor'));
  function rulesGates(el, c, r) {
    // Wait for the issues it depends on: On (a record without it reads as On) never picks an issue while one it depends on is open; Off
    // lets "Queue anyway" force one.
    const guardOn = c.depGuard !== false, knows = depKnown();
    const gOn = choice('On', 'dep-guard-on', 'Wait for the issues it depends on:on', guardOn, () => { if (!guardOn) send('dep-guard', ['on'], null, ['dep-guard', ['off']]); });
    const gOff = choice('Off', 'dep-guard-off', 'Wait for the issues it depends on:off', !guardOn, () => { if (guardOn) send('dep-guard', ['off'], null, ['dep-guard', ['on']]); });
    gOn.disabled = gOff.disabled = !knows;
    el.append(row('dep-guard', 'Wait for the issues it depends on', 'an issue waits while one it depends on is open',
      seg('Wait for the issues it depends on', gOn, gOff), knows ? offLine(guardOn, 'Conveyor can build a waiting issue all the same') : newer(knows)));

    // Auto-push landed cards: On pushes each card once it lands; Off (the default, control-defaults.json) lands only, and what landed waits for
    // Push landed on the Board.
    const pushOn = r.push !== false, pushKnown = typeof r.push === 'boolean', pushName = ROWCOPY.push[0];
    const pOn = choice('On', 'push-on', `${pushName}: on`, pushOn, () => { if (!pushOn) send('rules', ['push=on'], null, ['rules', ['push=off']]); });
    const pOff = choice('Off', 'push-off', `${pushName}: off`, !pushOn, () => { if (pushOn) send('rules', ['push=off'], null, ['rules', ['push=on']]); });
    pOn.disabled = pOff.disabled = !pushKnown;
    el.append(row('push', ...ROWCOPY.push,
      seg(pushName, pOn, pOff), pushKnown ? offLine(pushOn, 'land only: cards land on main, and Push landed on the Overview tab pushes them') : newer(pushKnown)));
  }
  function rulesLand(el, c) {
    const h = S.ctx.h;
    // Send landed cards to: Main pushes main to the default branch; Pull request pushes it to conveyor/landing and keeps one pull
    // request open into the default branch. The record's value, else the pack's (landNow).
    const land = landNow(c), landK = landKnown();
    const lMain = choice('Main', 'land-as-main', 'Send landed cards to:main', land === 'main', () => { if (land !== 'main') send('land-as', ['main'], null, ['land-as', ['pr']]); });
    const lPr = choice('Pull request', 'land-as-pr', 'Send landed cards to:one pull request', land === 'pr', () => { if (land !== 'pr') send('land-as', ['pr'], null, ['land-as', ['main']]); });
    lMain.disabled = lPr.disabled = !landK;
    el.append(row('land-as', 'Send landed cards to', 'where the push sends the cards that landed',
      seg('Send landed cards to', lMain, lPr), landK ? (land === 'pr' ? h('span', 'board-from', 'one pull request from conveyor/landing collects the cards; merge it to close their issues') : null) : newer(landK)));
    // Merge pull request: who merges that pull request. Button (the default): only you, with Merge the pull request on the Overview tab; Release:
    // the release merges it before it tags; Idle: Conveyor merges it when nothing is on the belt and nothing can be
    // picked, once the test files changed by its cards succeed. The record's value, else the pack's (prNow).
    const pm = prNow(c), pmK = prKnown();
    const pms = [['button', 'Button'], ['release', 'Release'], ['idle', 'Idle']].map(([v, t]) =>
      choice(t, `pr-merge-${v}`, `Merge pull request: ${PRMERGE[v]}`, pm === v, () => { if (pm !== v) send('pr-merge', [v], null, ['pr-merge', [pm]]); }));
    pms.forEach((b) => { b.disabled = !pmK; });
    el.append(row('pr-merge', 'Merge pull request', 'who merges the pull request of Send landed cards to',
      seg('Merge pull request', ...pms), pmK ? S.ctx.text.measure('Merged', PRMERGE[pm]) : newer(pmK)));
  }
  function rulesCheck(el, c, r) {
    // Test before a push: On (the default of a new pack) runs the test files changed by the landings since the last
    // push and those that failed in that push before each push, and a file that fails holds it; Off pushes with no test first, but not while Batch pushes after combined tests is On,
    // whose run still comes first (and the line says so). The pack's push.check sets it until a change here, which the control record keeps over the pack.
    const checkOn = pushCheckOn(c), checkKnown = typeof S.d.pushCheck === 'boolean';
    const cOn = choice('On', 'push-check-on', 'Test before a push: on', checkOn, () => { if (!checkOn) send('push-check', ['on']); });
    const cOff = choice('Off', 'push-check-off', 'Test before a push: off', !checkOn, () => { if (checkOn) send('push-check', ['off']); });
    cOn.disabled = cOff.disabled = !checkKnown;
    el.append(row('push-check', 'Test before a push', 'the test files changed by the landings and those that failed in the last push run before each push, and one that fails holds the push',
      seg('Test before a push', cOn, cOff), checkKnown ? offLine(checkOn, r.pushbatch === true ? 'Batch pushes after combined tests is On, so its tests still run before each push' : 'a push runs no test first') : newer(checkKnown)));
    // Off still holds the review to the issue's visible change and approval conditions.
    const yesOn = r.visible !== false, yesKnown = typeof r.visible === 'boolean';
    const yOn = choice('On', 'visible-on', 'Approve visible changes: on', yesOn, () => { if (!yesOn) send('rules', ['visible=on'], null, ['rules', ['visible=off']]); });
    const yOff = choice('Off', 'visible-off', 'Approve visible changes: off', !yesOn, () => { if (yesOn) send('rules', ['visible=off'], null, ['rules', ['visible=on']]); });
    yOn.disabled = yOff.disabled = !yesKnown;
    el.append(row('visible', 'Approve visible changes', 'a change customers or staff will see waits for your yes',
      seg('Approve visible changes', yOn, yOff), yesKnown ? offLine(yesOn, 'a change still waits for your yes if it differs from what the issue or your approval specifies') : newer(yesKnown)));
  }
  function rulesLint(el, r) {
    const h = S.ctx.h;
    // Lint check: On (the default) runs the pack's lint commands on each card's change at its review gate and at its
    // landing gate, where a pass that still stands is kept (lintgate(), lintstands(), conveyor/lib/lint.sh); Off runs none. The pack's commands (the snapshot's lintCommands) are listed
    // under it, read-only: the pack's lint field sets them. Each command and the files it reads are code, the files as a list of names (the first 3, then "N more"). An engine whose record has no rules.lint is sent neither choice.
    const lintOn = r.lint !== false, lintKnown = typeof r.lint === 'boolean';
    const lnOn = choice('On', 'lint-on', 'Lint check: on', lintOn, () => { if (!lintOn) send('rules', ['lint=on'], null, ['rules', ['lint=off']]); });
    const lnOff = choice('Off', 'lint-off', 'Lint check: off', !lintOn, () => { if (lintOn) send('rules', ['lint=off'], null, ['rules', ['lint=on']]); });
    lnOn.disabled = lnOff.disabled = !lintKnown;
    const lintCmds = Array.isArray(S.d.lintCommands) ? S.d.lintCommands.filter((x) => x && typeof x.run === 'string') : null;
    let lintList = null;
    if (lintCmds && lintCmds.length) {
      lintList = h('ul', 'rules-lint'); lintList.setAttribute('aria-label', "The pack's lint commands");
      lintCmds.forEach((x) => {
        // A list the user opened stays open at a redraw while its command and files are the same (S.lintOpen): its "N more" is clicked off the page, where it focuses nothing.
        const li = h('li'), files = S.ctx.text.names('file', list(x.files)), key = JSON.stringify([x.run, list(x.files)]), more = files.querySelector('.fact-more');
        if (more) { more.addEventListener('click', () => S.lintOpen.add(key)); if (S.lintOpen.has(key)) more.click(); }
        li.append(h('code', null, x.run), h('span', 'board-from', ' on '), files.childElementCount ? files : h('span', 'board-from', 'no files'));
        lintList.append(li); });
    } else if (lintCmds) lintList = h('span', 'board-from', 'the pack sets no lint command');
    el.append(row('lint', 'Lint check', "the pack's lint commands run on each card's change before its review, and before its landing unless the last pass still stands",
      seg('Lint check', lnOn, lnOff), lintKnown ? offLine(lintOn, 'no lint command runs, and cards land with no lint check') : newer(lintKnown), lintList));
    const on = r.willcheck !== false, title = ROWCOPY.willcheck[0];
    el.append(row('willcheck', ...ROWCOPY.willcheck, seg(title,
      choice('On', 'willcheck-on', `${title}: on`, on, () => { if (!on) send('rules', ['willcheck=on'], null, ['rules', ['willcheck=off']]); }),
      choice('Off', 'willcheck-off', `${title}: off`, !on, () => { if (on) send('rules', ['willcheck=off'], null, ['rules', ['willcheck=on']]); }))));
  }
  function rulesSplit(el, r) {
    const h = S.ctx.h;
    // Older engines omit unsupported rules. Keep those choices disabled.
    const key = 'split';
    const at = ['off', 'shadow', 'on'].includes(r[key]) ? r[key] : null;
    const name = ROWCOPY[key][0];
    const to = (v, label) => {
      const b = choice(label, `${key}-${v}`, `${name}: ${label.toLowerCase()}`, at === v, () => {
        if (at !== v) send('rules', [`${key}=${v}`], null, ['rules', [`${key}=${at}`]]);
      });
      b.disabled = at === null;
      return b;
    };
    el.append(row(key, ...ROWCOPY[key],
      seg(name, to('off', 'Off'), to('shadow', 'Shadow'), to('on', 'On')),
      at === null ? newer(false) : at === 'shadow' ? h('span', 'board-from rules-off', 'shadow: the verdict is recorded, and the issue is built whole')
        : at === 'off' ? offLine(false, 'no issue is checked') : null));
  }
  function rulesTestIssues(el, r) {
    // The Skip GitHub issues switches, in Automation & Foreman under Foreman acts without asking (#1330, #1346, #1347): On starts the card
    // of that kind at once with no GitHub issue, the record's rule for it false; Off (the default, the rule true) files a
    // GitHub issue for it. The last (held), Flaky-test issues start held, is On for rules.flakyheld true. An engine whose
    // record has no such rule is sent neither choice for it.
    [['testissues', 'tests', 'Tests page actions', 'an action on the Tests page starts its card at once, with no GitHub issue',
      'an action on the Tests page files a GitHub issue, and the belt builds that issue as a card'],
    ['foremanissues', 'foreman', 'Foreman orders', 'a change you order the Foreman to make starts its card with no GitHub issue, held until you say yes',
      'the Foreman files a GitHub issue for an order, held until you say yes'],
    ['followupissues', 'followup', 'Review follow-ups', 'a finding a card\'s review files as a follow-up starts its card at once, with no GitHub issue',
      'a review files each follow-up as a GitHub issue'],
    ['releaseissues', 'release', 'Release fix cards', 'the fix card for a red test file of a release suite starts with no GitHub issue; the suite starts again once each fix card has landed',
      'a release fix card is filed as a GitHub issue'],
    ['splitissues', 'split', 'Split parts', 'the parts of a split issue start as cards with no GitHub issue, under their umbrella issue',
      'a split files its parts as GitHub issues'],
    ['flakyheld', 'flaky', 'Flaky-test issues start held', 'a flaky-test issue that Conveyor files or opens again is held until you release it', 'the loop can pick a flaky-test issue that Conveyor files or opens again', true]].forEach(([rule, short, name, what, offWhat, held]) => {
      const on = r[rule] === !!held, known = typeof r[rule] === 'boolean', [y, n] = held ? ['on', 'off'] : ['off', 'on'], label = held ? name : `${name} with no GitHub issue`;
      const tOn = choice('On', `noissue-${short}-on`, `${label}: on`, on, () => { if (!on) send('rules', [`${rule}=${y}`], null, ['rules', [`${rule}=${n}`]]); });
      const tOff = choice('Off', `noissue-${short}-off`, `${label}: off`, !on, () => { if (on) send('rules', [`${rule}=${n}`], null, ['rules', [`${rule}=${y}`]]); });
      tOn.disabled = tOff.disabled = !known;
      el.append(row(rule, name, what, seg(name, tOn, tOff), known ? offLine(on, offWhat) : newer(known)));
    });
  }
  function rulesPick(el, d, r) {
    const h = S.ctx.h;
    // On uses the Judge’s seats. Off (the default) records no pick.
    // Send no change to an engine whose record has no rules.pick.
    const pickAt = ['off', 'on'].includes(r.pick) ? r.pick : null;
    const pickTo = (v, label) => {
      const b = choice(label, `pick-${v}`, `${ROWCOPY.pick[0]}: ${label.toLowerCase()}`, pickAt === v, () => { if (pickAt !== v) send('rules', [`pick=${v}`], null, ['rules', [`pick=${pickAt}`]]); });
      b.disabled = pickAt === null;
      return b;
    };
    // Each seat's pick list (the pack's pick.<seat>, pickShown()), under the switch while the setting is On:
    // see pickSeats. Efforts are in each model's own program (packPick.efforts; an OpenCode builder takes none); Any is
    // no bound on that side. A snapshot with no packPick shows none.
    const lists = pickShown(), ms = d.modelSettings && typeof d.modelSettings === 'object' ? d.modelSettings : {};
    const effs = d.packPick && typeof d.packPick === 'object' && d.packPick.efforts && typeof d.packPick.efforts === 'object' ? d.packPick.efforts : {};
    el.append(row('pick', ...ROWCOPY.pick,
      seg(ROWCOPY.pick[0], pickTo('off', 'Off'), pickTo('on', 'On')),
      pickAt === null ? newer(false) : pickAt === 'off' ? offLine(false, 'no pick is recorded')
        : h('span', 'board-from rules-off',
          'on: the card builds and is reviewed on the Judge\'s seats. A seat you set for a card always wins'),
      lists === null || pickAt === 'off' || pickAt === null ? null : pickSeats(lists, ms, effs)));
  }
  const rangeText = (g) => (g.min && g.max ? `${g.min} to ${g.max}` : g.min ? `${g.min} or higher` : g.max ? `${g.max} or lower` : 'any effort');
  // The models of the catalogue for seat k (ms: modelSettings), each once, {id, efforts}: the efforts of its own program
  // (effs; an OpenCode builder takes none), an Antigravity model's own when the seat names them (ownEfforts).
  function pickModels(k, ms, effs) {
    const modelsByCli = ms[k] && ms[k].models && typeof ms[k].models === 'object' ? ms[k].models : {}, models = [];
    Object.keys(modelsByCli).forEach((cli) => list(modelsByCli[cli]).forEach((m) => {
      const id = cli === 'opencode' ? `opencode:${m}` : m;
      if (typeof m === 'string' && m && !models.some((x) => x.id === id)) {
        models.push({ id, efforts: k === 'builder' && cli === 'opencode' ? [] : list(ownEfforts(ms[k], cli, m) || effs[cli]).filter((e) => typeof e === 'string' && e) });
      }
    }));
    return models;
  }
  // The three seats of Auto-pick models by card group side by side, with the one Save and Cancel under them. lists: the pack's pick
  // lists as shown. Unsaved changes stay in S.pickDraft over a redraw, and mark the box data-draft (the setup keeps no
  // row as shown with one: onbConfirm). Save sends only the seats that changed (`pick models`; clear when none is listed).
  function pickSeats(lists, ms, effs) {
    const h = S.ctx.h, box = h('div', 'rules-pick-box'), seats = h('div', 'rules-pick-seats'), foot = h('div', 'rules-pick-foot');
    const picks = ROLES.map((k) => pickSeat(k, lists, ms, effs, () => sync()));
    const flag = S.ctx.chip('Unsaved changes', 'warn');
    const save = button('Save', 'btn-primary', 'pick-save', 'Save the models the pick may give each seat', () => {
      // One batch for the seats that changed, each undone by its saved list; a refused seat keeps its draft.
      const mine = picks.filter((P) => P.changed());
      run(mine.map((P) => ['pick-models', P.words(P.cur, true)]), `Auto-pick models by card group: ${mine.map((P) => P.k).join(', ')}`,
        () => mine.forEach((P) => S.pickDraft.delete(P.dk)), mine.map((P) => ['pick-models', P.words(P.saved, false)]));
    });
    const cancel = button('Cancel', 'btn-quiet', 'pick-cancel', 'Put the models the pick may give each seat back as saved',
      () => { picks.forEach((P) => S.pickDraft.delete(P.dk)); draw(); });
    function sync() { const on = picks.some((P) => P.changed()); save.disabled = cancel.disabled = !on; flag.hidden = !on; box.dataset.draft = String(on); }
    sync();
    seats.append(...picks.map((P) => P.el));
    foot.append(save, cancel, flag);
    return box.append(seats, foot) || box;
  }
  // A list as one string, to tell whether a seat's list changed (the order of the models does not count).
  const pickKey = (o) => JSON.stringify(Object.keys(o).sort().map((id) => [id, (o[id] && o[id].min) || '', (o[id] && o[id].max) || '']));
  // Seat k's box in Auto-pick models by card group: its head, a table of the models the pick may give it, and an Add a model menu.
  // sync() tells the row a list changed. Returns the box (el), the list as picked (cur) and saved, its words, changed().
  function pickSeat(k, lists, ms, effs, sync) {
    const h = S.ctx.h, name = k[0].toUpperCase() + k.slice(1), one = h('div', 'rules-pick-seat'), saved = lists && lists[k] && typeof lists[k] === 'object' ? lists[k] : {};
    const models = pickModels(k, ms, effs);
    const dk = `${S.d.repo} ${k}`;
    one.dataset.seat = k;
    if (S.pickDraft.has(dk) && pickKey(S.pickDraft.get(dk)) === pickKey(saved)) S.pickDraft.delete(dk);  // saved as drafted
    const cur = JSON.parse(JSON.stringify(S.pickDraft.get(dk) || saved));
    const keep = () => { if (pickKey(cur) === pickKey(saved)) S.pickDraft.delete(dk); else S.pickDraft.set(dk, cur); sync(); };
    const head = h('div', 'rules-pick-head'), ids = Object.keys(saved);
    head.append(h('span', 'board-label', name), ' ', h('span', 'board-from rules-pick-now',
      ids.length ? ids.map((id) => `${id}: ${rangeText(saved[id] || {})}`).join('; ') : 'All models, any effort'));
    one.append(head);
    const listed = models.filter((x) => Object.prototype.hasOwnProperty.call(cur, x.id)), others = models.filter((x) => !listed.includes(x));
    if (listed.length) {
      const table = h('table', 'rules-pick-table'), top = h('tr'), body = h('tbody');
      ['Model', 'Lowest', 'Highest', 'Remove'].forEach((t) => { const c = h('th', null, t); c.scope = 'col'; top.append(c); });
      const thead = h('thead'); thead.append(top);
      listed.forEach((x) => body.append(pickModelRow(k, name, x, cur, keep)));
      table.append(thead, body); one.append(table);
    }
    if (others.length) {
      const add = h('select', 'field board-select');
      add.dataset.act = `pick-add-${k}`; add.setAttribute('aria-label', `${name}: add a model the pick may give`);
      [''].concat(others.map((x) => x.id)).forEach((id) => { const o = h('option', null, id || 'Add a model'); o.value = id; add.append(o); });
      add.addEventListener('change', () => {
        if (!add.value) return;
        const id = add.value, root = add.closest('.rules');  // from the menu: a refresh keeps it, not this draw's seat box (one)
        cur[id] = {}; keep(); draw();
        // The menu is gone when that was the last model to add: the focus goes to the new row's first control.
        pickFocus(root, `pick-add-${k}`, `pick-min-${k}-${id}`, `pick-remove-${k}-${id}`);
      });
      one.append(add);
    }
    // The command's words for a list: each model, with =<min>-<max> when it has a bound; clear for none.
    const words = (o, only) => {
      const ids = Object.keys(o).filter((id) => !only || models.some((x) => x.id === id));
      return ids.length ? [k].concat(ids.map((id) => { const g = o[id] || {}; return g.min || g.max ? `${id}=${g.min || ''}-${g.max || ''}` : id; })) : [k, 'clear'];
    };
    return { el: one, k, dk, cur, saved, words, changed: () => pickKey(cur) !== pickKey(saved) };
  }
  // After a redraw, the focus goes to the first of these controls (their actions) in the rules panel root that is on.
  function pickFocus(root, ...acts) {
    const to = root && acts.map((a) => root.querySelector(`[data-act="${a}"]`)).find((x) => x && !x.disabled);
    S.ctx.focusQuiet(to);
  }
  // The table row of model id of seat k (name: its words): its efforts and a Remove button. cur: the list; keep() keeps it.
  function pickModelRow(k, name, { id, efforts }, cur, keep) {
    const h = S.ctx.h, r = h('tr', 'rules-pick-model'), cell = (...kids) => { const c = h('td'); c.append(...kids); r.append(c); };
    r.dataset.model = id;
    cell(id);
    const g = cur[id] && typeof cur[id] === 'object' ? cur[id] : (cur[id] = {});
    ['min', 'max'].forEach((which) => {
      if (!efforts.length) { cell(); return; }
      const sel = h('select', 'field board-select');
      sel.dataset.act = `pick-${which}-${k}-${id}`; sel.setAttribute('aria-label', `${name}, ${id}: ${which === 'min' ? 'lowest' : 'highest'} effort`);
      // A saved bound the model does not take (max for Neon) shows as itself, not as Any, as Save still sends it.
      const gone = g[which] && !efforts.includes(g[which]) ? [g[which]] : []; [''].concat(efforts, gone).forEach((e) => { const o = h('option', null, gone.includes(e) ? `${e} (not taken)` : e || 'Any'); o.value = e; o.selected = e === (g[which] || ''); sel.append(o); });
      sel.addEventListener('change', () => { if (sel.value) g[which] = sel.value; else delete g[which]; keep(); });
      cell(sel);
    });
    cell(button('Remove', 'btn-quiet', `pick-remove-${k}-${id}`, `${name}: the pick may give ${id} no more`, (e) => {
      // The row is gone after the redraw: the focus goes to the Remove of the next row, else the one before, else Add.
      const root = e.currentTarget.closest('.rules'), rows = Array.from(r.parentNode.children, (x) => x.dataset.model), at = rows.indexOf(id);
      delete cur[id]; keep(); draw();
      pickFocus(root, ...[rows[at + 1], rows[at - 1]].filter(Boolean).map((m) => `pick-remove-${k}-${m}`), `pick-add-${k}`);
    }));
    return r;
  }
  function rulesP3Fix(el, r) {
    if (typeof r.p3fix !== 'boolean') return;
    const title = ROWCOPY.p3fix[0];
    el.append(row('p3fix', ...ROWCOPY.p3fix, seg(title,
      choice('On', 'p3fix-on', `${title}: on`, r.p3fix, () => { if (!r.p3fix) send('rules', ['p3fix=on']); }),
      choice('Off', 'p3fix-off', `${title}: off`, !r.p3fix, () => { if (r.p3fix) send('rules', ['p3fix=off']); }))));
  }
  // The snapshot gives the effective core IDs, not the host's number or list. Show the
  // current IDs separately so a count never masquerades as the saved setting.
  function coreSetting(count) {
    const h = S.ctx.h, box = h('span', 'rules-list'), input = h('input', 'field');
    input.type = 'number';
    input.min = '0';
    input.required = true;
    input.value = S.coreDraft ?? String(count);
    input.setAttribute('aria-label', 'Reserved cores for the host file');
    const show = (field) => {
      field.previousElementSibling.disabled = !field.validity.valid || field.valueAsNumber === 0;
      field.nextElementSibling.disabled = !field.validity.valid;
      field.closest('.rules-list').querySelector('code').textContent = field.validity.valid
        ? `"reserveCores": ${field.valueAsNumber}` : 'Enter a whole number of cores, zero or more.';
    };
    const change = (by) => (event) => {
      const field = event.currentTarget.closest('.rules-list').querySelector('input');
      if (by === 0) field.value = '0';
      else field.stepUp(by);
      field.dispatchEvent(new window.Event('input', { bubbles: true }));
    };
    const picker = stepper('reserved cores', input, change(-1), change(1), count > 0, true);
    picker.classList.add('rules-stepper');
    box.append(picker, button('Default', 'btn-quiet', 'cores-default', 'Show the default of zero cores', change(0)), h('code'));
    input.addEventListener('input', ({ currentTarget: field }) => {
      S.coreDraft = field.value === String(S.cores.reserved.length) ? null : field.value;
      show(field);
    });
    show(input);
    return box;
  }
  function rulesCores(el) {
    const h = S.ctx.h;
    // Reserved cores: the machine's (the host file's reserveCores), shown here and set in the host file, with the
    // line that says where the test limits are.
    const co = S.cores, slots = co && typeof co.slots === 'number' ? `${co.slots} test slot${co.slots === 1 ? '' : 's'}` : 'test slots not read';
    el.append(row('cores', 'Reserved cores', 'To keep the highest-numbered cores free, copy the setting into the host file. The Board only previews it. Default reserves none.',
      !co ? newer(false)
        : h('span', 'board-from rules-cores', co.unavailable ? `Not available on this machine: ${co.unavailable}`
          : co.reserved.length ? `Cores ${co.reserved.join(', ')} · ${slots} left` : `None · ${slots}`),
      co && !co.unavailable ? coreSetting(co.reserved.length) : null, limitsLine()));
  }
  function rulesStanding(el) {
    // Foreman acts without asking: one row a standing kind of routine yes, On or Off. Off (each kind's setting from setup)
    // sends each such step to you. A Conveyor whose snapshot has no standing is sent neither choice.
    const standingOn = standingShown();
    STANDING.forEach(([k, name, what]) => {
      const on = !!standingOn && standingOn.includes(k);
      const sOn = choice('On', `standing-${k}-on`, `${name} without asking: on`, on, () => { if (!on) send('standing', [k, 'on'], null, ['standing', [k, 'off']]); });
      const sOff = choice('Off', `standing-${k}-off`, `${name} without asking: off`, !on, () => { if (on) send('standing', [k, 'off'], null, ['standing', [k, 'on']]); });
      sOn.disabled = sOff.disabled = !standingOn;
      el.append(row(`standing-${k}`, name, what, seg(name, sOn, sOff), standingOn ? offLine(on, 'the Foreman asks you first') : newer(false)));
    });
  }
  function rulesIndexed(el) {
    const h = S.ctx.h;
    // The seven groups (SETS), each with its parts, a part's rows in a card under its own heading (a .rules-group); the index and the
    // search pick which show (index()). The setup takes the rows by their rule from here, so a row stays a .rules-row
    // of its own. A row in the Split large issues grid (nested()) goes with its grid, once.
    const byRule = new Map(Array.from(el.querySelectorAll(':scope > .rules-row, :scope > .rules-split-grid > .rules-row'), (x) => [x.dataset.rule, x]));
    const rowsOf = (keys) => Array.from(new Set(keys.filter((x) => byRule.has(x)).map((x) => byRule.get(x))
      .map((x) => (x.parentNode.matches('.rules-split-grid') ? x.parentNode : x))));
    // The address's rule (?rule=, from Needs you's View in Lanes: its row's group is picked) or group (?group=, a SETS key or 'tracker', from Rules › Self-heals or Health), read once; one of no group picks nothing.
    const want = S.ctx.param('rule'), group = S.ctx.param('group'), at = byRule.has(want) ? SETS.find((s) => s[3].some((x) => (Array.isArray(x) ? x.slice(2) : [x]).includes(want))) : SETS.find((s) => s[0] === group);
    if (want !== null || group !== null) {
      S.ctx.params({ rule: null, group: null });
      if (group === 'tracker' && !byRule.has(want)) { S.ruleSet = 'tracker'; S.ruleFind = ''; S.ruleModified = false; }
      else if (at) { S.ruleSet = at[0]; S.ruleFind = ''; S.ruleModified = false; }
    }
    const sets = rulesSets(h, rowsOf);
    const find = h('input', 'field rules-field rules-find');
    find.type = 'search'; find.placeholder = 'Search rules'; find.value = S.ruleFind; find.dataset.act = 'rules-find';
    find.setAttribute('aria-label', 'Search the rules by group, name, description, choice or key');
    // The panel on the page, not el: el is this draw's copy, which a later draw puts in place and leaves off the page.
    const shown = () => find.closest('.rules-side') || el;
    find.addEventListener('input', () => { S.ruleFind = find.value; index(shown()); relength(PART); });
    const mod = modifiedToggle(Array.from(byRule.values()), shown);
    // The groups as pills in a line (Issue tracker beside Queue & intake), each SETS pill with a dot while a rule of it differs from the preset in force (data-drift).
    const nav = h('nav', 'rules-index');
    nav.setAttribute('aria-label', 'Rule groups');
    const openTracker = () => {
      S.ruleSet = 'tracker'; S.ruleFind = ''; S.ruleModified = false; find.value = '';
      if (ensureTrackerLoaded && S.d && S.d.repo) ensureTrackerLoaded(S.d.repo);
      index(shown()); relength(PART);
    };
    const trackerPill = button('Issue tracker', 'btn-quiet rules-index-item', 'rules-set-tracker', 'Show the Issue tracker configuration', openTracker);
    nav.append(trackerPill, ...SETS.map(([k, name, , keys]) => {
      const n = keys.flatMap((x) => (Array.isArray(x) ? x.slice(2) : [x])).filter((x) => byRule.has(x) && byRule.get(x).dataset.drift === 'true').length;
      const b = button(name, 'btn-quiet rules-index-item', `rules-set-${k}`, `Show the ${name} rules${n ? `: ${plural(n, 'rule differs', 'rules differ')} from the preset in force` : ''}`, () => {
        S.ruleSet = k; S.ruleFind = ''; S.ruleModified = false; find.value = ''; index(shown()); relength(PART);
      });
      if (n) { const dot = h('span', 'rules-dot'); dot.setAttribute('aria-hidden', 'true'); b.append(dot); }
      return b;
    }));
    const pick = h('div', 'rules-pick');
    pick.append(find, mod, nav);
    // Search can point to the studio without reading the host's tracker settings on each keystroke.
    if (rulesTracker) pick.append(button('Open Issue tracker', 'btn-quiet', 'rules-find-tracker', null, openTracker));
    const both = h('div', 'rules-indexed');
    both.append(pick, sets);
    el.append(h('p', 'rules-hint', 'Choose a group or search for a rule to edit it in place.'), both);
  }
  // The seven groups (SETS) as sections, each part's rows in a .rules-card; rowsOf(keys) gives the rows (rulesIndexed).
  function rulesSets(h, rowsOf) {
    const sets = h('div', 'rules-sets');
    if (rulesTracker) sets.append(rulesTracker(h));
    SETS.forEach(([k, name, what, keys]) => {
      const set = h('section', 'rules-set');
      set.dataset.set = k;
      set.append(h('h4', 'rules-set-name', name), h('span', 'rules-set-count'), h('p', 'rules-set-what', what),
        ...(k === 'models' ? [h('p', 'rules-set-what', 'Save model changes per seat. Other rules save as you change them.')] : []),
        ...keys.flatMap((x) => {
          if (!Array.isArray(x)) return rowsOf([x]);
          const [g, gname, ...grows] = x, group = h('section', 'rules-group rules-card');
          group.dataset.group = g;
          group.append(h('h5', 'rules-group-name', gname), h('span', 'rules-group-count'), ...rowsOf(grows));
          return [group];
        }));
      sets.append(set);
    });
    const none = h('p', 'board-from rules-none');
    none.setAttribute('aria-live', 'polite');
    sets.append(none);
    return sets;
  }
  // Modified from preset: only the rows that differ from the preset in force (presetMarks marks them data-drift), in
  // every group; the count is of those rows. index() sets its pressed state, and turns it off while there is none, but
  // when it is on, so it can be turned off. shown() gives the panel on the page (rulesIndexed).
  function modifiedToggle(rows, shown) {
    const drifted = rows.filter((x) => x.dataset.drift === 'true').length;
    const mod = button(`Modified from preset (${drifted})`, 'btn-quiet rules-modified', 'rules-modified', `Show only the ${drifted} rules that differ from the preset in force`, () => {
      S.ruleModified = !S.ruleModified; index(shown()); relength(PART);
    });
    return mod;
  }
  // The words of row r that a search reads: its group's name, the heading of its part, its key, its name and help
  // (.rules-what), its choices (a segmented part, a menu item or a suggestion list's value, a box's label) and its own search words (data-find:
  // ROWFIND, rules-moves.js, and the Split large issues limits). Cached per row in findCache until the next rules() build.
  function findText(r, name) {
    const hit = findCache.get(r);
    if (hit && hit.name === name) return hit.text;
    const g = r.closest('.rules-group'), gname = g ? g.querySelector('.rules-group-name').textContent : '';
    const choices = Array.from(r.querySelectorAll('.rules-ctl .rules-tog, .rules-ctl option, .rules-ctl label'), (x) => x.textContent || x.value || '');
    const what = r.querySelector('.rules-key > .rules-what');
    const text = [name, gname, r.dataset.rule, r.querySelector('.board-label').textContent, what ? what.textContent : '',
      ...choices, r.dataset.find || ''].join('\n').toLowerCase();
    findCache.set(r, { name, text });
    return text;
  }
  // The Rules panel shows the group picked, or, with search text, each rule whose words (findText) hold it (any case),
  // and each group with such a rule; with Modified from preset on (S.ruleModified), only the rules that differ from the
  // preset in force (data-drift), in every group; with none, a line that says so. A group of rows, and the Split large
  // issues grid, with no rule shown is hidden too. The index marks the group picked while neither is in use.
  function index(el) {
    const q = S.ruleFind.trim().toLowerCase(), mod = !!S.ruleModified;
    let any = false;
    el.querySelectorAll('.rules-set').forEach((set) => {
      if (set.dataset.set === 'tracker') {
        set.hidden = q || mod ? true : S.ruleSet !== 'tracker';
        const hit = el.querySelector('[data-act="rules-find-tracker"]');
        hit.hidden = !q || mod || !set.dataset.find.includes(q);
        if (!set.hidden || !hit.hidden) any = true;
        return;
      }
      const name = set.querySelector('.rules-set-name').textContent;
      let hits = 0;
      set.querySelectorAll('.rules-row').forEach((r) => {
        const hit = (!q || findText(r, name).includes(q)) && (!mod || r.dataset.drift === 'true');
        r.hidden = !hit;
        if (hit) hits += 1;
      });
      set.querySelectorAll('.rules-split-grid, .rules-group').forEach((g) => { g.hidden = !Array.from(g.querySelectorAll('.rules-row')).some((r) => !r.hidden); });
      set.hidden = q || mod ? !hits : set.dataset.set !== S.ruleSet;
      if (!set.hidden) any = true;
    });
    const tb = el.querySelector('[data-act="rules-set-tracker"]');
    if (tb) tb.setAttribute('aria-pressed', String(!q && !mod && S.ruleSet === 'tracker'));
    SETS.forEach(([k]) => { const b = el.querySelector(`[data-act="rules-set-${k}"]`); if (b) b.setAttribute('aria-pressed', String(!q && !mod && k === S.ruleSet)); });
    const m = el.querySelector('[data-act="rules-modified"]');
    if (m) { m.setAttribute('aria-pressed', String(mod)); m.disabled = !mod && !el.querySelector('.rules-row[data-drift="true"]'); }
    const none = el.querySelector('.rules-none'), typed = S.ruleFind.trim();
    if (none) { none.hidden = any; none.textContent = any ? '' : !mod ? `No rule matches "${typed}".` : typed ? `No rule that differs from the preset in force matches "${typed}".` : 'No rule differs from the preset in force.'; }
    lanesIndex(el);  // then Rules › Lanes, or the Lanes row in short (parts/rules-lanes.js); then the heads' counts (the mockup's) of the rows shown: each card its rules, each group its rules, cards and project
    el.querySelectorAll('.rules-set').forEach((set) => {
      if (set.dataset.set === 'tracker') return;
      const gs = Array.from(set.querySelectorAll(':scope > .rules-group'));
      const c = setCounts(gs.map((g) => ({ shown: !g.hidden, rows: Array.from(g.querySelectorAll('.rules-row'), (r) => !r.hidden) })), S.d.repo);
      gs.forEach((g, i) => { g.querySelector(':scope > .rules-group-count').textContent = c.sections[i]; });
      set.querySelector(':scope > .rules-set-count').textContent = c.head;
    });
    return el;
  }
  // A card's head count: its rules shown (groups: the count of each section shown), its sections shown and the project.
  const setCount = (groups, repo) => [plural(groups.reduce((a, n) => a + n, 0), 'rule', 'rules'), plural(groups.length, 'section', 'sections'), repo].filter(Boolean).join(' · ');
  // Counts for a card of rules and each of its sections (index()): groups is [{ shown, rows }], each boolean in rows
  // whether that rule row is shown. Returns { sections: string[], head: string }.
  function setCounts(groups, repo) {
    const counts = groups.map((g) => g.rows.filter(Boolean).length);
    return { sections: counts.map(String), head: setCount(counts.filter((_, i) => groups[i].shown), repo) };
  }
  window.DASH_APP.part('rules-rows', function (shared) {
    ({ KIND, MODEL, KINDS_MAX, STANDING, ROWCOPY, SETS, KNOWN_KINDS, GUARDS, BUILDS, ROLES, OTHER, PART, S, ONB, OB,
      num, list, ctl, same, plural, pre, isArea, quietOk, depKnown, landNow, landKnown, PRMERGE, prNow, prKnown, pushCheckOn,
      draftOf, draftPut, draftDrop, say, send, button, choice, seg, pickList, stepper, row, wouldSkip, skipWords,
      fieldLabel, areaWould, arm, limitsLine, standingShown, pickShown, CAP0, draw,
      relength, rulesSuite, rulesMode, rulesNightly, rulesTestChecks, rulesTestStepOnly, rulesTestSkip, rulesSpine, rulesTestStep, presetMarks, rulesSerena, rulesPushBatch, rulesReviews, suiteSlots, run, judgeRare, rulesStart, rulesFollowupDepth, rulesHeals, rulesHealsModels,rulesDollars, rulesSplitLimits, rulesLanes, lanesIndex, capSend, findsModel, modelFind, rulesTracker, ensureTrackerLoaded, healsOf, cliOf } = shared);
    // capOf, roleInForce: the summary strip (rules-studio.js); pickModels: Copy from a project (rules-setup.js) copies
    // the models from the catalogue here; accountCtl and neverCtl: the Presets editor's rows (parts/rules-presets.js); effortDefault,
    // setCount and setCounts: data alone, for their unit tests (dashboard-logic.rules-rows.test.mjs).
    return { rules, index, pickModels, capOf, roleInForce, accountCtl, ACCOUNT_DFLT, neverCtl, effortDefault, setCount, setCounts, guard5hChoices };
  });
})();
