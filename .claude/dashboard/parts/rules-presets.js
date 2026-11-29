// SPDX-License-Identifier: Apache-2.0
// The Rules tab's presets (the owner approved the mockup of #1818): a Rules preset is a named set of rule values that
// changes many of a project's rules in one write, with one Undo (`conveyor.sh preset`, conveyor/lib/preset.sh). One
// list serves every project on the machine: the built-ins come with Conveyor, yours are in presets.json beside the host
// file. The snapshot gives the list (its part's presets: `preset list`), and each project's control record its preset
// in force ({id, version, at, set: the values it applied, was}).
// - The preset bar, above the rules (presetBar): the preset to preview, the one in force here, how many of its rules
//   this project changed since (or that a new version is ready), Put back the preset, and the saves.
// - A rule row whose value differs from the preset in force says what the preset has, with Put back (presetMarks).
// - Presets: every preset, a card each, with Preview, Edit (yours) or Duplicate (a built-in), and Export; Import and
//   New preset in its heading.
// - Preview: each rule the preset would change, its value now and after, a box to skip it, the four figures, Also
//   apply to (each other project, with its count of changes: its own write and its own Undo), Apply and Copy the command.
//   A seat whose CLI the build machine lacks is kept: Apply leaves it as it is.
// - The preset editor: name, what it is for, and each rule with the Board's own control and an In preset box; saves a
//   new version of yours, or a new preset. A built-in is never edited: Duplicate makes your copy.
// - Presets on this machine: each project, its preset, and whether its rules still match.
// A change goes through the tab's run() (its line says what was done, with Undo); a read (an export, an import) asks
// the host directly and changes nothing.
(() => {
  'use strict';
  // What this part uses of panels/rules.js and the parts before it, set when rules.js asks for the part.
  let S, list, same, plural, button, choice, seg, stepper, run, draw, say, guarded, OVERLAP, OTHER;
  // shown: the preset previewed (null: the one in force here, else Solo); skip: the rules of the preview not to apply;
  // also: the other projects to apply it to; edit: the preset open in the editor ({id, name, what, from, version, set,
  // on: the rules in it, builtin}), or null; open: the projects of Presets on this machine whose changed rules show;
  // other: the editor's seats with Other… picked; mark: sets the editor's Save on or off from the draft as typed.
  const P = { shown: null, skip: new Set(), also: new Set(), edit: null, open: new Set(), cmd: null, skipped: null, other: new Set(), mark: () => {} };
  const SEATS = ['model', 'reviewer', 'judge', 'tests'];
  // The rules a preset can set, as lib/preset.sh's PRESETRULES (under the record's rules) and PRESETTOP.
  const UNDER = new Set(['P0', 'P1', 'P2', 'P3', 'followups', 'push', 'visible', 'lint', 'failfast', 'teststeponly', 'testskip', 'teststep', 'pushbatch',
    'pushbatchwhen', 'pushbatchtests', 'split', 'pick', 'cardusd', 'issueusd', 'healsdays', 'testissues', 'foremanissues', 'followupissues', 'releaseissues', 'splitissues']);
  const ON = [[true, 'On'], [false, 'Off']], PACK = "Pack's setting";
  // Each rule: its key, name, what it does, its group in the editor, and its choices ([value, words]: the Rules tab's,
  // with the value set when it is another); a number the Rules tab steps ({step: [lowest, highest], from: the value
  // stepped from when none is set, off: the words of null}), a seat (seat), the judge's levels (levels) or kinds
  // (kinds) have a control of their own, and Combined run is due a UTC time of day too, as on the Rules tab.
  const G = { cap: 'Capacity and tests', pick: 'Picking', land: 'Landing and push', models: 'Models', noissue: 'Cards with no GitHub issue' };
  const RULES = [
    ['cap', 'Cards at once', 'The most cards on the belt at one time.', 'cap', { step: [1, 100], from: 6, off: 'Off' }],
    ['guard', 'Pause at the weekly Claude limit','The usage at which no new card starts.', 'cap', [[null, 'Off'], [90, '90%'], [95, '95%'], [98, '98%']]],
    ['suiteAtOnce', 'Test files at once', 'In a parallel release suite.', 'cap', { step: [1, 999], from: 2 }],
    ['suiteMode', 'Release suite mode', 'One by one or in parallel.', 'cap', [['serial', 'One by one'], ['parallel', 'In parallel']]],
    ['teststep', 'Test step', "The step that runs a card's test files before it lands.", 'cap', [['on', 'On'], ['solo', 'Off with 1 card']]],
    ['failfast', "Stop a card's tests at the first failure", 'The Test step ends at its first failed case.', 'cap', ON],
    ['teststeponly', 'Only the Test step runs tests', 'A build or fix session runs no test command.', 'cap', ON],
    ['testskip', 'Skip the Test step', "A card's Test step runs no tests.", 'cap', ON],
    ['P0', 'Build P0 issues', 'P0 issues are picked.', 'pick', ON], ['P1', 'Build P1 issues', 'P1 issues are picked.', 'pick', ON],
    ['P2', 'Build P2 issues', 'P2 issues are picked.', 'pick', ON], ['P3', 'Build P3 issues', 'P3 issues are picked.', 'pick', ON],
    ['followups', 'Build follow-ups', 'Follow-up issues are picked.', 'pick', ON],
    ['start', 'Your issues start in', 'Queue or Held.', 'pick', [['queue', 'Queue'], ['held', 'Held']]],
    ['depGuard', 'Wait for the issues it depends on','An issue waits for the issues it depends on.', 'pick', ON],
    ['split', 'Split large issues', 'A large issue becomes 2 or 3 slices.', 'pick', [['off', 'Off'], ['shadow', 'Shadow'], ['on', 'On']]],
    ['pick', 'Settings by card group',"The judge picks each card's group and builder.", 'pick', [['off', 'Off'], ['shadow', 'Shadow'], ['on', 'On']]],
    ['cardusd', 'Card dollar limit', 'The most one card can spend.', 'pick', [[0, 'Off'], [5, '$5'], [10, '$10'], [20, '$20'], [50, '$50'], [100, '$100']]],
    ['issueusd', 'Issue dollar limit', 'The most all cards of one issue can spend.', 'pick', [[0, 'Off'], [5, '$5'], [10, '$10'], [20, '$20'], [50, '$50'], [100, '$100']]],
    ['healsdays', 'Self-heals expiry', 'The days an unfixed, unseen entry stays on the Self-heals list.', 'pick', [[7, '7 days'], [14, '14 days'], [30, '30 days'], [60, '60 days'], [90, '90 days']]],
    ['push', 'Push on landing', 'The loop pushes each landing.', 'land', ON],
    ['landAs', 'Send landed cards to','Main, or one pull request.', 'land', [['main', 'Main'], ['pr', 'Pull request'], [null, PACK]]],
    ['prMerge', 'Merge PR', 'Who merges the pull request.', 'land', [['button', 'Button'], ['release', 'Release'], ['idle', 'Idle'], [null, PACK]]],
    ['pushCheck', 'Test before a push', 'The linked test files run on main before a push.', 'land', [[true, 'On'], [false, 'Off'], [null, PACK]]],
    ['pushbatch', 'Push after a combined test run', 'Landings wait and are pushed together.', 'land', ON],
    ['pushbatchwhen', 'Combined run is due', 'After this many landings, or at a UTC time of day.', 'land', [[2, '2 landings'], [3, '3 landings'], [5, '5 landings'], [10, '10 landings']]],
    ['pushbatchtests', 'Combined run tests', 'The linked test files, or all of them.', 'land', [['linked', 'Linked'], ['all', 'All']]],
    ['lint', 'Lint check', 'Lint runs before each review and at landing.', 'land', ON],
    ['visible', 'Approve visible changes', 'A visible change waits for your yes.', 'land', ON],
    ['model', 'Builder', 'The CLI, model and effort that build each card.', 'models', 'seat'],
    ['reviewer', 'Reviewer', 'The CLI, model and effort that review each card.', 'models', 'seat'],
    ['judge', 'Judge seat', 'The CLI, model and effort of the judge.', 'models', 'seat'],
    ['tests', 'Tests seat', "The CLI, model and effort of the Tests page's actions.", 'models', 'seat'],
    ['judgeOn', 'Judge', 'A judge reads each review finding.', 'models', ON],
    ['judgeRare', 'May decline as a rare case', 'The levels at which the judge may decline a finding.', 'models', 'levels'],
    ['judgeAlways', 'Findings the Judge always accepts','The finding kinds the judge always accepts.', 'models', 'kinds'],
    ['testissues', 'Tests page actions file an issue', 'A Tests page action files a GitHub issue for its card.', 'noissue', ON],
    ['foremanissues', 'Foreman orders file an issue', 'A Foreman order files a GitHub issue for its card.', 'noissue', ON],
    ['followupissues', 'Review follow-ups file an issue', 'A review follow-up files a GitHub issue for its card.', 'noissue', ON],
    ['releaseissues', 'Release fix cards file an issue', 'A release fix card files a GitHub issue for its card.', 'noissue', ON],
    ['splitissues', 'Split parts file an issue', 'A split part files a GitHub issue for its card.', 'noissue', ON],
  ];
  const RULE = new Map(RULES.map((x) => [x[0], x]));
  // The Rules panel's rows (their data-rule) and the preset rules each shows.
  const ROWS = { cap: ['cap'], guard: ['guard'], atonce: ['suiteAtOnce'], 'suite-mode': ['suiteMode'], teststep: ['teststep'], failfast: ['failfast'],
    teststeponly: ['teststeponly'], testskip: ['testskip'], build: ['P0', 'P1', 'P2', 'P3', 'followups'], start: ['start'], 'dep-guard': ['depGuard'],
    split: ['split'], pick: ['pick'], cardusd: ['cardusd'], issueusd: ['issueusd'], healsdays: ['healsdays'], push: ['push'], 'land-as': ['landAs'],
    'pr-merge': ['prMerge'], 'push-check': ['pushCheck'], pushbatch: ['pushbatch', 'pushbatchwhen', 'pushbatchtests'], lint: ['lint'], visible: ['visible'],
    builder: ['model'], reviewer: ['reviewer'], judge: ['judge', 'judgeOn', 'judgeRare'], 'judge-always': ['judgeAlways'],
    testissues: ['testissues'], foremanissues: ['foremanissues'], followupissues: ['followupissues'], releaseissues: ['releaseissues'], splitissues: ['splitissues'] };

  const path = (k) => (UNDER.has(k) ? ['rules', k] : [k]);
  const at = (rec, k) => { const p = path(k); const o = p.length === 2 ? ((rec || {}).rules || {}) : (rec || {}); return o[p[p.length - 1]] === undefined ? null : o[p[p.length - 1]]; };
  // A set as [[key, value]], in RULES' order; a key this Board does not know comes last.
  const flat = (set) => { const s = set && typeof set === 'object' ? set : {}, r = s.rules && typeof s.rules === 'object' ? s.rules : {};
    const all = Object.entries(s).filter(([k]) => k !== 'rules').concat(Object.entries(r)), rank = (k) => (RULE.has(k) ? RULES.indexOf(RULE.get(k)) : 999);
    return all.sort((a, b) => rank(a[0]) - rank(b[0])); };
  const toSet = (pairs) => pairs.reduce((s, [k, v]) => { if (UNDER.has(k)) { s.rules = s.rules || {}; s.rules[k] = v; } else s[k] = v; return s; }, {});
  const nameOf = (k) => (RULE.has(k) ? RULE.get(k)[1] : k);
  // A value in words, as its row's choice says it; a value no choice names, in the words of its rule (SAID).
  const usd = (v) => (v === 0 ? 'Off' : `$${v}`);
  const SAID = { guard: (v) => `${v}%`, cardusd: usd, issueusd: usd, healsdays: (v) => `${v} days`,
    pushbatchwhen: (v) => (typeof v === 'number' ? `${v} landings` : `at ${v} UTC`) };
  const seatSaid = (v) => (v && typeof v === 'object' ? [v.cli, v.model, v.effort].filter(Boolean).join(' ') : 'Default');
  function fmt(k, v) {
    const r = RULE.get(k), ch = r && Array.isArray(r[4]) ? r[4].find(([x]) => same(x, v)) : null;
    if (ch) return ch[1];
    if (r && r[4] === 'seat') return seatSaid(v);
    if (Array.isArray(v)) return v.length ? v.join(' ') : 'none';
    if (v === null) return k === 'cap' || k === 'guard' ? 'Off' : PACK;
    if (SAID[k]) return SAID[k](v);
    if (typeof v === 'boolean') return v ? 'On' : 'Off';
    return String(v);
  }

  // ---- the list, the projects and what each has in force ----
  const book = () => (S.d && S.d.presets && typeof S.d.presets === 'object' ? S.d.presets : null);
  const presets = () => list((book() || {}).presets).filter((p) => p && typeof p.id === 'string' && p.set && typeof p.set === 'object');
  const byId = (id) => presets().find((p) => p.id === id) || null;
  // Every project on the machine: [repo, its control record], the one shown first (its record as this tab shows it).
  // The part holds them all (its own record and each of others'), whichever project is shown.
  function projects() {
    const part = (S.raw && S.raw[0]) || S.d, o = part.others && typeof part.others === 'object' ? part.others : {};
    const recOf = (r, v) => (r === S.d.repo ? ctlNow() : v && v.control && typeof v.control === 'object' ? v.control : null);
    const all = [[part.repo, recOf(part.repo, part)]].concat(Object.keys(o).map((r) => [r, recOf(r, o[r])]));
    const seen = new Set(), out = [[S.d.repo, ctlNow()]];
    seen.add(S.d.repo);
    all.forEach(([r, rec]) => { if (typeof r === 'string' && !seen.has(r)) { seen.add(r); out.push([r, rec]); } });
    return out.filter(([r]) => typeof r === 'string');
  }
  const ctlNow = () => S.ctl || (S.d.control && typeof S.d.control === 'object' ? S.d.control : null);
  // The CLIs the build machine has installed, from the models' settings; null when the snapshot does not say.
  function installed() {
    const s = S.d.modelSettings && typeof S.d.modelSettings === 'object' ? S.d.modelSettings.builder : null;
    return s && s.clis && typeof s.clis === 'object' ? new Set(Object.keys(s.clis)) : null;
  }
  // What a preset would change in a record: [{key, now, after, kept}], and the rules already the same. kept: why Apply
  // leaves a change as it is, as the host's diff says (presetdiff(), lib/preset.sh): a seat whose CLI is not installed,
  // or the change that would leave teststep solo with teststeponly on, given the rules <skips> leaves as they are.
  // Whether a rule's value now is the preset's, by content: a stored seat reads back {model, effort, cli} while the
  // preset holds {cli, model, effort}, and same() compares JSON text, in which the order of the keys counts.
  const keyed = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? Object.fromEntries(Object.keys(v).sort().map((k) => [k, keyed(v[k])])) : v);
  const alike = (a, b) => same(keyed(a), keyed(b));
  const SOLOKEPT = 'kept: refused, teststep=solo with teststeponly=on is refused: with no Test step, the sessions must run the tests';
  function diff(rec, p, skips = new Set()) {
    const has = installed(), changes = [], sameKeys = [];
    flat(p.set).forEach(([k, v]) => {
      const now = at(rec, k);
      if (alike(now, v)) { sameKeys.push(k); return; }
      const kept = SEATS.includes(k) && v && has && !has.has(v.cli) ? 'kept: the CLI is not installed' : null;
      changes.push({ key: k, now, after: v, kept });
    });
    const after = (k) => { const x = changes.find((y) => y.key === k && !y.kept && !skips.has(k)); return x ? x.after : at(rec, k); };
    if (after('teststep') === 'solo' && after('teststeponly') === true) {
      changes.forEach((x) => { if (!x.kept && !skips.has(x.key) && ((x.key === 'teststep' && x.after === 'solo') || (x.key === 'teststeponly' && x.after === true))) x.kept = SOLOKEPT; });
    }
    return { changes, same: sameKeys };
  }
  // A project's preset in force: {p (null: none of that id now), field, set: the values it applied (the field's set,
  // not a newer version's), changed: the rules of that set it no longer has, ready: a newer version's number}; null
  // with none applied.
  function inForce(rec) {
    const f = rec && rec.preset && typeof rec.preset === 'object' ? rec.preset : null;
    if (!f) return null;
    const p = byId(f.id), set = f.set && typeof f.set === 'object' ? f.set : {};
    return { p, field: f, set, changed: p ? flat(set).filter(([k, v]) => !alike(at(rec, k), v)).map(([k]) => k) : [], ready: p && p.version > f.version ? p.version : null };
  }
  const usedBy = (id) => projects().filter(([, rec]) => rec && rec.preset && rec.preset.id === id).map(([r]) => r);

  // ---- the changes: each is one `preset` action of the tab's run(), with Undo ----
  // Apply <p> to <repo>: every change of its preview but those skipped (and the kept ones, which the host keeps too),
  // at the version previewed: the host refuses it when a save since made a newer one.
  const applyArgs = (p, skips) => ['apply', p.id, '--version', String(p.version)].concat(...skips.map((k) => ['--skip', k]));
  // Its Undo is of this write alone: `preset undo --at <the time the host wrote it>`, from the record it answered with,
  // which the host refuses once another apply came since (a shell's, another Board's). With no time in the answer the
  // Undo names none either, and the host refuses it, so it never undoes another apply.
  const changeTo = (steps, repo, what) => {
    const undo = ['undo', '--at', ''];
    const one = steps.map(([a, args]) => [a, args, (res) => { const t = res && res.rec && res.rec.preset && res.rec.preset.at; undo[2] = typeof t === 'string' ? t : ''; }]);
    return run(one, what, null, [['preset', undo]], repo === S.d.repo ? undefined : repo);
  };
  const applyTo = (p, skips, repo, what) => changeTo([['preset', applyArgs(p, skips)]], repo, what);
  // Put back <keys> of the preset in force in <repo> (none: every rule) to the values it applied, never a newer version's.
  function putBack(f, keys, repo = S.d.repo) {
    const what = keys.length === 1 ? `put ${nameOf(keys[0])} back to ${f.p.name}'s ${fmt(keys[0], at(f.set, keys[0]))}` : `put back the preset ${f.p.name}`;
    return changeTo([['preset', ['putback'].concat(keys)]], repo, repo === S.d.repo ? what : `${what} in ${repo}`);
  }
  // The editor, open on preset p (null: a new one): yours to save as its next version, or with opts.copy (a built-in
  // too) a new preset, from opts.from, named opts.name; opts.skipped, the rules an import left out.
  function openEdit(p, opts = {}) {
    const pairs = flat(p ? p.set : {}).filter(([k]) => RULE.has(k)), mine = !!p && !opts.copy && !p.builtin;
    P.edit = { id: mine ? p.id : null, name: opts.name || (p ? p.name : 'New preset'), what: (p && p.what) || '',
      from: (mine ? p.from : opts.from) || null, version: mine ? p.version : 0,
      set: Object.fromEntries(pairs), on: new Set(pairs.map(([k]) => k)), builtin: false };
    P.skipped = opts.skipped || null;
    P.other.clear();
    draw();
    const el = document.getElementById('panel-rules-preset-edit');
    if (el && el.scrollIntoView) el.scrollIntoView({ block: 'start' });
  }
  // This project's rules now, as a set of every rule a preset can hold (a seat only when its CLI is named).
  function rulesNow(rec, keys) {
    return toSet(RULES.map(([k]) => k).filter((k) => !keys || keys.includes(k)).filter((k) => !SEATS.includes(k) || (at(rec, k) && typeof at(rec, k).cli === 'string'))
      .filter((k) => UNDER.has(k) ? rec && rec.rules && k in rec.rules : rec && k in rec).map((k) => [k, at(rec, k)]));
  }
  // A read of the host that changes nothing (an export, an import): the answer's text, or null with the reason said.
  function ask(args) {
    return S.ctx.post('control', { action: 'preset', args, repo: S.d.repo }).then((r) => r.text().then((t) => {
      if (r.ok) return String(t).trim();
      say(`Not done: ${S.ctx.refusal(String(t).trim())}`); return null;
    }), () => { say('Not done: the host did not answer.'); return null; });
  }
  function exportIt(id, label) {
    return ask(id ? ['export', id] : ['export']).then((text) => {
      if (text === null) return;
      const name = `${id || 'these-rules'}.conveyor-preset.json`;
      if (window.URL && typeof window.URL.createObjectURL === 'function') {
        const a = S.ctx.h('a'); a.href = window.URL.createObjectURL(new window.Blob([text], { type: 'application/json' })); a.download = name;
        document.body.append(a); a.click(); a.remove();
      }
      say(`Exported ${label} as ${name}. It holds no account, no path and no issue number.`);
    });
  }
  function importIt(file) {
    return file.text().then((text) => ask(['import', text])).then((text) => {
      if (text === null) return;
      let o;
      try { o = JSON.parse(text); } catch { o = null; }
      if (!o || !o.preset) { say('Not done: the host gave no preset for the file.'); return; }
      openEdit({ id: null, name: o.preset.name, what: o.preset.what, from: o.preset.from, version: 0, set: o.preset.set, builtin: false },
        { copy: true, from: o.preset.from, skipped: list(o.skipped) });
      say('The preset is in the editor. Nothing is saved or applied until you save it.');
    });
  }

  // ---- the preset bar and the marks on the rows ----
  function presetBar() {
    const h = S.ctx.h, b = h('div', 'pre-bar'), rec = ctlNow(), f = inForce(rec), all = presets();
    b.dataset.act = 'preset-bar';
    if (!book()) { b.append(h('span', 'board-label', 'Preset'), h('span', 'board-from', 'This Conveyor gives no presets: update it on the build machine.')); return b; }
    const shownId = P.shown && byId(P.shown) ? P.shown : f && f.p ? f.p.id : (all[0] || {}).id;
    const sel = h('select', 'field');
    sel.dataset.act = 'preset-pick'; sel.setAttribute('aria-label', 'Preset to preview');
    all.forEach((p) => { const o = h('option', null, p.name + (p.builtin ? '' : ' (yours)')); o.value = p.id; o.selected = p.id === shownId; sel.append(o); });
    sel.addEventListener('change', () => { P.shown = sel.value; P.skip.clear(); draw(); });
    b.append(h('span', 'board-label', 'Preset'), sel);
    b.append(f && f.p ? h('span', 'pre-name', `In force: ${f.p.name}`) : h('span', 'board-from', 'no preset in force'));
    if (f && f.p) {
      b.append(f.changed.length ? h('span', 'chip chip-warn', `${plural(f.changed.length, 'rule', 'rules')} changed since`)
        : h('span', 'chip chip-ok', 'as the preset'));
      if (f.ready) b.append(h('span', 'chip chip-info', `version ${f.ready} is ready`));
    }
    b.append(h('span', 'pre-grow'));
    if (f && f.p && f.changed.length) {
      b.append(button('Put back the preset', '', 'preset-putback', `Put back every rule of ${f.p.name}`, () => putBack(f, f.changed)));
      b.append(f.p.builtin ? button('Save as a new preset', 'btn-quiet', 'preset-save-new', 'Save these rules as a new preset',
        () => openEdit({ name: f.p.name, what: f.p.what, set: withChanges(f, rec) }, { copy: true, from: f.p.id }))
        : button(`Save the changes to ${f.p.name}`, 'btn-quiet', 'preset-save-changes', `Save the changes to ${f.p.name} as its next version`, () => saveChanges(f, rec)));
    } else b.append(button('Save these rules as a preset', 'btn-quiet', 'preset-save-rules', 'Save these rules as a preset', () => openEdit({ set: rulesNow(rec), name: 'New preset' }, { copy: true, name: 'New preset' })));
    return b;
  }
  // The newest version of the preset in force (f) with each rule this project changed since its apply (f.changed) at
  // this project's value: a rule the project did not change keeps the newest version's value, never the one applied.
  // A seat reset to Default since is null here (rulesNow leaves it out, as it names no CLI), so the new version holds it.
  function withChanges(f, rec) {
    const reset = f.changed.filter((k) => SEATS.includes(k) && at(rec, k) === null).map((k) => [k, null]);
    const now = Object.fromEntries(flat(rulesNow(rec, f.changed)).concat(reset)), pairs = flat(f.p.set), keys = new Set(pairs.map(([k]) => k));
    return toSet(pairs.map(([k, v]) => [k, k in now ? now[k] : v]).concat(f.changed.filter((k) => !keys.has(k) && k in now).map((k) => [k, now[k]])));
  }
  // Save the changes to a preset of yours: its newest version with this project's changes since (withChanges), as its next version.
  function saveChanges(f, rec) {
    const p = f.p;
    return run([['preset', ['save', p.name, '--id', p.id, '--set', JSON.stringify(withChanges(f, rec))]]], `saved the changes to ${p.name} as version ${p.version + 1}`, null, null);
  }
  // The mark on each row whose value differs from the preset in force: what the preset has, and Put back.
  function presetMarks(el) {
    const f = inForce(ctlNow());
    if (!f || !f.p || !f.changed.length) return;
    el.querySelectorAll('.rules-row[data-rule]').forEach((r) => {
      const keys = (ROWS[r.dataset.rule] || []).filter((k) => f.changed.includes(k)), box = r.querySelector('.rules-ctl');
      if (!keys.length || !box) return;
      const got = Object.fromEntries(flat(f.set));
      box.append(S.ctx.h('span', 'chip chip-warn', `${f.p.name} has ${keys.map((k) => (keys.length > 1 ? `${nameOf(k)} ${fmt(k, got[k])}` : fmt(k, got[k]))).join(', ')}`),
        button('Put back', 'btn-undo', `preset-putback-${r.dataset.rule}`, `Put ${keys.map(nameOf).join(', ')} back to ${f.p.name}`, () => putBack(f, keys)));
    });
  }
  // The index's first item: Presets, with their count, which shows the Presets panel.
  function presetIndexItem() {
    if (!book()) return [];
    const b = button('Presets ', 'btn-quiet rules-index-item', 'rules-set-presets', 'Show the presets', () => {
      const el = document.getElementById('panel-rules-presets');
      S.ctx.expand('rules-presets');
      if (el && el.scrollIntoView) el.scrollIntoView({ block: 'start' });
    });
    b.append(S.ctx.h('span', 'chip chip-info', String(presets().length)));
    return [b];
  }

  // ---- Presets: one card a preset ----
  function presetsSection() {
    const h = S.ctx.h, el = h('section', 'pre-list'), bk = book(), f = inForce(ctlNow()), shownId = P.shown || (f && f.p ? f.p.id : null);
    const pick = h('input'); pick.type = 'file'; pick.accept = 'application/json,.json'; pick.hidden = true; pick.dataset.act = 'preset-import-file';
    pick.addEventListener('change', () => { if (pick.files && pick.files[0]) importIt(pick.files[0]); });
    const acts = [button('Import', 'btn-quiet', 'preset-import', 'Import a preset from a file', () => pick.click()),
      button('New preset', '', 'preset-new', 'Make a new preset', () => openEdit(null))];
    el.append(pick);
    if (!bk) { el.append(h('p', 'board-from', 'This Conveyor gives no presets: update it on the build machine.')); return [el, []]; }
    el.append(h('p', 'rules-hint', 'One list for every project on this machine. Built-in presets come with Conveyor and a release updates them. To change one, duplicate it.'));
    if (bk.unread) el.append(h('p', 'warn-note', bk.unread));
    list(bk.skipped).forEach((s) => el.append(h('p', 'board-from', `Skipped in ${s.id || 'a preset'}: ${s.key ? `${s.key}: ` : ''}${s.why}`)));
    const cards = h('div', 'pre-cards');
    presets().forEach((p) => {
      const c = h('div', 'pre-card'), head = h('div', 'pre-card-head'), facts = h('div', 'pre-facts'), a = h('div', 'pre-acts'), n = flat(p.set).length, used = usedBy(p.id).length;
      c.dataset.preset = p.id; c.setAttribute('aria-current', String(p.id === shownId));
      head.append(h('strong', null, p.name), h('span', `chip ${p.builtin ? 'chip-quiet' : 'chip-info'}`, p.builtin ? 'Built-in' : 'Yours'));
      if (f && f.p && f.p.id === p.id) head.append(h('span', 'chip chip-ok', 'In force here'));
      facts.append(h('span', 'board-from', `${plural(n, 'rule', 'rules')}${used ? ` · ${plural(used, 'project', 'projects')}` : ''}`));
      ['cap', 'teststep', 'push', 'start'].forEach((k) => { const v = at(p.set, k); if (v !== null && (k === 'cap' || !(k === 'teststep' && v === 'on'))) facts.append(h('span', 'chip chip-quiet', `${nameOf(k)}: ${fmt(k, v)}`)); });
      a.append(button('Preview', '', `preset-preview-${p.id}`, `Preview ${p.name}`, () => { P.shown = p.id; P.skip.clear(); draw(); }),
        p.builtin ? button('Duplicate', 'btn-quiet', `preset-duplicate-${p.id}`, `Duplicate ${p.name}`, () => openEdit(p, { copy: true, from: p.id }))
          : button('Edit', 'btn-quiet', `preset-edit-${p.id}`, `Edit ${p.name}`, () => openEdit(p)),
        button('Export', 'btn-quiet', `preset-export-${p.id}`, `Export ${p.name}`, () => exportIt(p.id, p.name)));
      c.append(head, h('span', 'rules-what', p.what || ''), facts, a);
      cards.append(c);
    });
    el.append(cards);
    return [el, acts];
  }

  // ---- Preview: what the preset would change here ----
  function previewSection() {
    const h = S.ctx.h, el = h('section', 'pre-preview'), rec = ctlNow(), f = inForce(rec), p = byId(P.shown) || (f && f.p) || presets()[0];
    if (!p || !rec) { el.append(h('p', 'board-from', book() ? 'Choose a preset to preview it.' : 'This Conveyor gives no presets: update it on the build machine.')); return [el, null]; }
    const d = diff(rec, p, P.skip), on = d.changes.filter((x) => !x.kept && !P.skip.has(x.key)), skipped = d.changes.filter((x) => !x.kept && P.skip.has(x.key));
    el.dataset.preset = p.id;
    el.append(h('p', 'board-from', `against ${S.d.repo} now`), h('p', 'rules-hint', p.what || ''));
    const stats = h('div', 'rules-stats');
    [[on.length, 'rules change'], [d.same.length, 'already the same'], [RULES.length - flat(p.set).length, 'not in the preset: left as is'], [skipped.length, 'you skip']].forEach(([n, w]) => {
      const s = h('div', 'rules-stat'); s.append(h('span', 'rules-big', String(n)), h('span', 'board-from', w)); stats.append(s);
    });
    el.append(stats);
    const tbl = h('table', 'pre-table'), head = h('tr'), body = h('tbody');
    ['Apply', 'Rule', 'Now', '', 'After', 'What changes'].forEach((t) => head.append(h('th', null, t)));
    const thead = h('thead'); thead.append(head); tbl.append(thead, body);
    d.changes.forEach((x) => {
      const tr = h('tr'), td = (kid) => { const c = h('td'); c.append(kid); tr.append(c); return c; }, box = h('input');
      tr.dataset.rule = x.key; tr.dataset.skip = String(!!x.kept || P.skip.has(x.key));
      box.type = 'checkbox'; box.checked = !x.kept && !P.skip.has(x.key); box.disabled = !!x.kept; box.dataset.act = `preset-row-${x.key}`;
      box.setAttribute('aria-label', `Apply ${nameOf(x.key)}`);
      box.addEventListener('change', () => { if (box.checked) P.skip.delete(x.key); else P.skip.add(x.key); draw(); });
      td(box); td(h('strong', null, nameOf(x.key))); td(h('span', 'chip chip-quiet', fmt(x.key, x.now))); td(h('span', 'pre-arrow', '→'));
      td(x.kept ? h('span', 'chip chip-warn', x.kept) : h('span', 'chip chip-info', fmt(x.key, x.after)));
      td(h('span', 'rules-what', RULE.has(x.key) ? RULE.get(x.key)[2] : ''));
      body.append(tr);
    });
    if (!d.changes.length) { const tr = h('tr'), c = h('td', null, 'No rule changes. This project already has every value of the preset.'); c.colSpan = 6; tr.append(c); body.append(tr); }
    const scroll = h('div', 'pre-scroll'); scroll.append(tbl); el.append(scroll);
    // What the Test step will do after it: with teststep solo, the overlap note while Cards at once is above 1. The test
    // before a push is said only while Test before a push is On after it (not a row cleared, nor the pack's setting).
    const after = (k) => { const x = on.find((y) => y.key === k); return x ? x.after : at(rec, k); };
    const solo = "After this, a card has no Test step, but the fix card of a red main keeps its own. A card lands on its session's own test runs";
    const warn = after('teststep') === 'solo' ? (after('cap') === 1 ? `${solo}${after('pushCheck') === true ? ', and the linked test files run on main before a push.' : '.'}` : `After this, ${OVERLAP}`) : '';
    el.append(h('p', 'rules-would', warn), h('p', 'rules-what', `Already the same: ${d.same.map(nameOf).join(', ') || 'none'}.`));
    el.append(alsoRow(p));
    // Every rule of the preset cleared, not only those that change here: Also apply to counts each as skipped in the
    // other projects (a row cleared on another project's preview, or one the same here since), so it is skipped there too.
    const skips = flat(p.set).map(([k]) => k).filter((k) => P.skip.has(k));
    const ctl2 = h('div', 'rules-ctl'), cmd = `conveyor.sh preset apply ${applyArgs(p, skips).slice(1).join(' ')}`;
    const go = button(on.length ? `Apply ${plural(on.length, 'change', 'changes')} to ${S.d.repo}` : `Set ${p.name} as the preset in force`, 'btn-primary', 'preset-apply', `Apply ${p.name} to ${S.d.repo}`, () => applyAll(p, skips));
    const copy = button('Copy the command', 'btn-quiet', 'preset-copy', 'Copy the preset apply command', () => {
      P.cmd = cmd;
      if (navigator.clipboard && navigator.clipboard.writeText) navigator.clipboard.writeText(cmd).catch(() => {});
      say(`The command: ${cmd}`);
    });
    ctl2.append(go, copy, h('span', 'board-from', "Cards on the belt keep the step they are in. The new rules hold from each card's next step."));
    el.append(ctl2);
    return [el, `Preview: ${p.name}`];
  }
  // Also apply to: each other project, with how many rules it would change.
  function alsoRow(p) {
    const h = S.ctx.h, r = h('div', 'rules-row'), key = h('div', 'rules-key'), box = h('div', 'rules-ctl');
    key.append(h('span', 'board-label', 'Also apply to'), h('span', 'rules-what', 'The other projects on this machine. Each gets its own write and its own Undo.'));
    const others = projects().slice(1).filter(([, rec]) => rec);
    if (!others.length) box.append(h('span', 'board-from', 'no other project on this machine'));
    else box.append(seg('Also apply to', ...others.map(([repo, rec]) => {
      const n = diff(rec, p, P.skip).changes.filter((x) => !x.kept && !P.skip.has(x.key)).length; // the rows cleared are skipped there too
      return choice(`${repo} · ${n ? plural(n, 'change', 'changes') : 'no change'}`, `preset-also-${repo}`, `Also apply to ${repo}`, P.also.has(repo), () => {
        if (P.also.has(repo)) P.also.delete(repo); else P.also.add(repo); draw();
      });
    })));
    r.append(key, box);
    return r;
  }
  // The other projects first, each its own write and Undo, then this one, whose Undo the line shows. This one is the
  // project on screen at the press: a project picked while the others' writes are out is not written to.
  function applyAll(p, skips) {
    const here = S.d.repo, repos = projects().slice(1).map(([r]) => r).filter((r) => P.also.has(r) && r !== here);
    const n = diff(ctlNow(), p, new Set(skips)).changes.filter((x) => !x.kept && !skips.includes(x.key)).length;
    let chain = Promise.resolve(true);
    repos.forEach((r) => { chain = chain.then((ok) => (ok ? applyTo(p, skips, r, `applied ${p.name} to ${r}`) : false)); });
    return chain.then((ok) => {
      if (!ok) return false;
      P.also.clear(); P.skip.clear();
      return applyTo(p, skips, here, `applied ${p.name} (${plural(n, 'rule', 'rules')})`);
    });
  }

  // ---- the editor ----
  // A rule's choices, as the Rules tab's, with the value <cur> set when it is another; Combined run is due a UTC time too.
  function editChoices(k, name, kind, cur, inP, put) {
    const h = S.ctx.h, all = typeof cur === 'number' && !kind.some(([v]) => same(v, cur)) ? kind.concat([[cur, fmt(k, cur)]]) : kind;
    const sorted = all.slice().sort((a, b) => (a[0] === null ? -1 : b[0] === null ? 1 : typeof a[0] === 'number' && typeof b[0] === 'number' ? a[0] - b[0] : 0));
    const out = [seg(name, ...sorted.map(([v, w]) => choice(w, `preset-set-${k}-${w}`, `${name}: ${w}`, inP && same(cur, v), () => put(v))))];
    if (k !== 'pushbatchwhen') return out;
    const t = h('input', 'field'), l = h('label', 'rules-suite-field');
    t.type = 'time'; t.value = typeof cur === 'string' ? cur : ''; t.dataset.act = 'preset-set-pushbatchwhen-at'; t.setAttribute('aria-label', `${name}: at a UTC time of day`);
    t.addEventListener('change', () => { if (/^([01]\d|2[0-3]):[0-5]\d$/.test(t.value)) put(t.value); });
    l.append(h('span', 'board-from', 'At (UTC)'), ' ', t);
    return out.concat([l]);
  }
  // A number the Rules tab steps (Cards at once, Test files at once), from <cur> or the kind's from, and its Off.
  function editStepper(k, name, kind, cur, inP, put) {
    const [lo, hi] = kind.step, v = typeof cur === 'number' ? cur : null, from = v === null ? kind.from : v;
    const shown = !inP ? String(from) : v !== null ? String(v) : fmt(k, null);
    const out = [stepper(name, shown, () => put(Math.max(lo, from - 1)), () => put(Math.min(hi, from + 1)), from > lo, from < hi)];
    return kind.off ? out.concat([seg(name, choice(kind.off, `preset-set-${k}-${kind.off}`, `${name}: ${kind.off}`, inP && cur === null, () => put(null)))]) : out;
  }
  // A seat (k: model, reviewer, judge or tests) with the Rules row's choices: a CLI the build machine has installed that
  // can run that seat (its modelSettings clis; the Tests seat takes the reviewer's), a
  // model of that CLI's list with the pack's models for it after them, or Other… typed in (a field alone for a CLI with
  // neither list), and an effort of those that CLI takes there (an OpenCode builder none). Default leaves the seat at
  // the seed's (null). v: {cli, model, effort}, or null. A model typed in is kept as it is typed (no redraw), so Save
  // (P.mark) knows it at once.
  const SEATOF = { model: 'builder', reviewer: 'reviewer', judge: 'judge', tests: 'reviewer' };
  const obj = (x) => (x && typeof x === 'object' ? x : null);
  // What the seat k offers with v picked: {clis, cur, of: the CLI picked as installed, listed: its models, typed}; null
  // when the build machine names no models.
  function seatOffer(k, v) {
    const ms = obj(S.d.modelSettings) || {}, s = ms[SEATOF[k]] || ms.reviewer, clis = obj(s && s.clis);
    if (!clis) return null;
    const o = obj(v) || {}, cur = { cli: o.cli || '', model: o.model || '', effort: o.effort || null }, of = cur.cli ? obj(clis[cur.cli]) : null;
    const listed = Array.from(new Set(list(of && of.models).concat(list((obj(s.allowed) || {})[cur.cli])).filter((m) => typeof m === 'string' && m)));
    return { clis, cur, of, listed, typed: !!of && (!listed.length || P.other.has(k) || (cur.model !== '' && !listed.includes(cur.model))) };
  }
  const seatSel = (k, name, part) => { const x = S.ctx.h('select', 'field board-select'); x.dataset.act = `preset-seat-${k}-${part}`; x.setAttribute('aria-label', `${name} ${part}`); return x; };
  const seatOpt = (x, value, text, on) => { const o = S.ctx.h('option', null, text); o.value = value; o.selected = on; x.append(o); };
  function editSeat(k, name, v, put) {
    const f = seatOffer(k, v);
    if (!f) return [S.ctx.h('span', 'board-from', 'The build machine names no models yet.')];
    const { clis, cur, of } = f, cli = seatSel(k, name, 'cli');
    seatOpt(cli, '', 'Default', !cur.cli);
    Object.keys(clis).forEach((c) => seatOpt(cli, c, c, c === cur.cli));
    if (cur.cli && !of) seatOpt(cli, cur.cli, `${cur.cli} (not installed)`, true);
    cli.addEventListener('change', () => { P.other.delete(k); put(cli.value ? { cli: cli.value, model: '', effort: null } : null); });
    return [cli, ...seatModel(k, name, f, put), seatEffort(k, name, f, put)];
  }
  // The model menu of a seat (none for a CLI with no list: its field alone), and the field of a model typed in.
  function seatModel(k, name, { cur, of, listed, typed }, put) {
    const out = [];
    if (!of || listed.length) {
      const model = seatSel(k, name, 'model');
      if (!cur.cli) seatOpt(model, '', 'Default model', true);
      else {
        seatOpt(model, '', 'Pick a model', !typed && cur.model === '');
        listed.forEach((m) => seatOpt(model, m, m, !typed && m === cur.model));
        if (of) seatOpt(model, OTHER, 'Other…', typed);
        else if (cur.model) seatOpt(model, cur.model, `${cur.model} (not listed)`, true);
      }
      model.disabled = !cur.cli;
      model.addEventListener('change', () => { if (model.value === OTHER) P.other.add(k); else P.other.delete(k); put({ ...cur, model: model.value === OTHER ? '' : model.value }); });
      out.push(model);
    }
    if (typed) {
      const t = S.ctx.h('input', 'field rules-field');
      t.type = 'text'; t.value = cur.model; t.placeholder = `a ${cur.cli} model`; t.dataset.act = `preset-seat-${k}-typed`; t.setAttribute('aria-label', `${name} model, typed in`);
      t.addEventListener('input', () => { P.edit.set[k] = { ...cur, model: t.value.trim() }; P.edit.on.add(k); P.mark(); });
      out.push(t);
    }
    return out;
  }
  // The effort menu of a seat: the efforts its CLI takes there.
  function seatEffort(k, name, { cur, of }, put) {
    const eff = seatSel(k, name, 'effort'), all = list(of && of.efforts);
    seatOpt(eff, '', 'Default effort', !cur.effort);
    all.forEach((x) => seatOpt(eff, x, x, x === cur.effort));
    eff.disabled = !cur.cli || !all.length;
    eff.addEventListener('change', () => put({ ...cur, model: (obj(P.edit.set[k]) || cur).model || cur.model, effort: eff.value || null }));
    return eff;
  }
  function editRow(k) {
    const h = S.ctx.h, e = P.edit, [, name, , , kind] = RULE.get(k), inP = e.on.has(k), r = h('div', `rules-row${inP ? '' : ' pre-row-off'}`), key = h('div', 'rules-key'), box = h('div', 'rules-ctl');
    r.dataset.rule = k;
    key.append(h('span', 'board-label', name), h('code', 'rules-what', k));
    const lab = h('label', 'pre-inset'), cb = h('input');
    cb.type = 'checkbox'; cb.checked = inP; cb.dataset.act = `preset-in-${k}`; cb.setAttribute('aria-label', `${name} in the preset`);
    cb.addEventListener('change', () => { if (cb.checked) { e.on.add(k); if (!(k in e.set)) e.set[k] = at(ctlNow(), k); } else e.on.delete(k); draw(); });
    lab.append(cb, ' In preset');
    box.append(lab);
    const put = (v) => { e.set[k] = v; e.on.add(k); draw(); };
    if (Array.isArray(kind)) box.append(...editChoices(k, name, kind, e.set[k], inP, put));
    else if (kind && kind.step) box.append(...editStepper(k, name, kind, e.set[k], inP, put));
    else if (kind === 'seat') box.append(...editSeat(k, name, inP ? e.set[k] : null, put));
    else if (kind === 'levels') {
      const lv = list(e.set[k]);
      box.append(seg(name, ...['P0', 'P1', 'P2', 'P3'].map((x) => choice(x, `preset-set-${k}-${x}`, `${name}: ${x}`, inP && lv.includes(x), () => put(lv.includes(x) ? lv.filter((y) => y !== x) : lv.concat([x]).sort())))));
    } else {
      const t = h('input', 'field'); t.value = list(e.set[k]).join(' '); t.placeholder = 'kinds, one space apart'; t.dataset.act = `preset-set-${k}`; t.setAttribute('aria-label', name);
      t.addEventListener('change', () => put(t.value.split(/\s+/).filter(Boolean)));
      box.append(t);
    }
    if (!inP) box.append(h('span', 'board-from', k === 'model' ? "left as the project has it. A project whose machine lacks a seat's CLI keeps its own seat, and the preview says so." : 'left as the project has it'));
    r.append(key, box);
    return r;
  }
  function editSection() {
    const h = S.ctx.h, el = h('section', 'pre-edit-wrap'), e = P.edit;
    if (!e) { el.append(h('p', 'board-from', 'Choose Edit or Duplicate on a preset, New preset, or Save these rules as a preset, and the preset opens here.')); return [el, [], null]; }
    const src = e.from ? byId(e.from) : null, used = e.id ? usedBy(e.id) : [], grid = h('div', 'pre-edit'), main = h('div'), side = h('aside', 'pre-side');
    const form = h('div', 'pre-form'), field = (label, v, act, fn) => { const l = h('label'), i = h('input', 'field'); i.value = v; i.dataset.act = act; i.setAttribute('aria-label', label);
      i.addEventListener('input', () => fn(i.value)); l.append(h('span', 'board-label', label), i); return l; };
    form.append(field('Name', e.name, 'preset-name', (v) => { e.name = v; P.mark(); }), field('What it is for', e.what, 'preset-what', (v) => { e.what = v; }));
    main.append(h('p', 'board-from', [e.id ? 'yours' : 'not saved yet', src ? `copy of ${src.name}` : null, e.version ? `version ${e.version}` : null, used.length ? `used by ${used.join(', ')}` : null].filter(Boolean).join(' · ')), form);
    if (P.skipped && P.skipped.length) main.append(h('p', 'warn-note', `Skipped in the file: ${P.skipped.map((s) => `${s.key}: ${s.why}`).join('; ')}`));
    main.append(h('p', 'rules-hint', 'Each rule is in the preset or not. A rule that is not in the preset stays as the project has it.'));
    Object.entries(G).forEach(([g, gname]) => {
      const grp = h('section', 'rules-group'); grp.append(h('h5', 'rules-group-name', gname), ...RULES.filter((x) => x[3] === g).map(([k]) => editRow(k))); main.append(grp);
    });
    // The set at the press: a seat's model typed in since the last draw counts.
    const setNow = () => toSet(Array.from(e.on).filter((k) => RULE.has(k)).map((k) => [k, e.set[k] === undefined ? null : e.set[k]]));
    const save = (asNew) => run([['preset', ['save', e.name.trim(), '--what', e.what.trim(), '--from', e.from || '', '--set', JSON.stringify(setNow())].concat(e.id && !asNew ? ['--id', e.id] : [])]],
      `saved the preset ${e.name.trim()}`, () => { P.edit = null; P.skipped = null; }, null);
    const acts = h('div', 'rules-ctl'), saves = [];
    // Save is on with a name, and each seat in the preset with a CLI has its model: set as it is typed, with no redraw.
    const hint = h('span', 'board-from');
    P.mark = () => {
      const seat = SEATS.find((k) => e.on.has(k) && e.set[k] && typeof e.set[k] === 'object' && !String(e.set[k].model || '').trim());
      saves.forEach((b) => { b.disabled = !e.name.trim() || !!seat; });
      hint.textContent = !e.name.trim() ? 'Give the preset a name.' : seat ? `Pick the ${nameOf(seat)}'s model.` : '';
    };
    saves.push(button(e.id ? `Save as version ${e.version + 1}` : 'Save', 'btn-primary', 'preset-save', 'Save the preset', () => save(false)));
    if (e.id) saves.push(button('Save as a new preset', '', 'preset-save-copy', 'Save as a new preset', () => save(true)));
    acts.append(...saves, hint);
    P.mark();
    acts.append(button('Discard changes', 'btn-quiet', 'preset-discard', 'Discard the changes', () => { P.edit = null; P.skipped = null; draw(); }));
    main.append(acts, h('p', 'rules-would', `A save changes no project.${used.length ? ` ${used.join(' and ')} then show "version ${e.version + 1} is ready" with a preview of the difference.` : ''}`));
    const ub = h('div'), ut = h('table', 'pre-table'), utb = h('tbody');
    used.forEach((r) => { const rec = (projects().find(([x]) => x === r) || [])[1], f = inForce(rec), tr = h('tr'), a = h('td', null, r), b = h('td');
      b.append(f && f.changed.length ? h('span', 'chip chip-warn', `${plural(f.changed.length, 'rule', 'rules')} changed`) : h('span', 'chip chip-ok', 'as the preset')); tr.append(a, b); utb.append(tr); });
    ut.append(utb); ub.append(h('span', 'board-label', 'Used by'), used.length ? ut : h('p', 'board-from', 'no project'));
    // No raw JSON block: the file holds the rules above, and Copy gives it as it is at the press, a name typed since included.
    const fb = h('div'), file = () => JSON.stringify({ conveyorPreset: 1, id: e.id || '(made from the name)', name: e.name, from: e.from, version: e.version + 1, set: setNow() }, null, 2);
    fb.append(h('span', 'board-label', 'The file'), S.ctx.copyActs(file, 'Copy the file'), h('p', 'rules-what', 'Kept in presets.json beside the host file. It holds no account, no path and no issue number, so it is safe to share.'));
    side.append(ub, fb);
    grid.append(main, side); el.append(grid);
    const head = [h('span', 'chip chip-info', 'Yours')];
    if (e.id) {
      head.push(button('Export', 'btn-quiet', 'preset-edit-export', `Export ${e.name}`, () => exportIt(e.id, e.name)),
        button('Duplicate', 'btn-quiet', 'preset-edit-duplicate', `Duplicate ${e.name}`, () => openEdit(byId(e.id), { copy: true, from: e.id })),
        guarded(`preset-delete:${e.id}`, 'final', 'Delete', `Click again to delete ${e.name}`, 'preset-delete', `Delete ${e.name}`,
          () => run([['preset', ['delete', e.id]]], `deleted the preset ${e.name}`, () => { P.edit = null; }, null)));
    }
    return [el, head, `${e.id ? 'Edit preset' : 'New preset'}: ${e.name || 'no name'}`];
  }

  // ---- Presets on this machine ----
  function projectsSection() {
    const h = S.ctx.h, el = h('section', 'pre-projects'), all = projects(), tbl = h('table', 'pre-table'), body = h('tbody'), head = h('tr');
    ['Project', 'Preset', 'State', 'Cards at once', 'Test step', 'Applied', ''].forEach((t) => head.append(h('th', null, t)));
    const thead = h('thead'); thead.append(head); tbl.append(thead, body);
    all.forEach(([repo, rec]) => body.append(...projectRows(repo, rec)));
    const scroll = h('div', 'pre-scroll'); scroll.append(tbl); el.append(scroll);
    return [el, plural(all.length, 'project', 'projects')];
  }
  // A project's state against its preset: own rules, the rules changed since, a newer version, or as the preset.
  function stateChip(rec, f) {
    const h = S.ctx.h;
    if (!rec) return h('span', 'board-from', 'not read');
    if (!f || !f.p) return h('span', 'chip chip-quiet', 'own rules');
    if (f.changed.length) return h('span', 'chip chip-warn', `${plural(f.changed.length, 'rule', 'rules')} changed`);
    return f.ready ? h('span', 'chip chip-info', `version ${f.ready} is ready`) : h('span', 'chip chip-ok', 'as the preset');
  }
  // The Test step a project runs now: Off only with teststep solo at Cards at once 1.
  function stepSaid(rec) {
    const cap = rec.cap === undefined ? null : rec.cap;
    if (!rec.rules || rec.rules.teststep !== 'solo') return 'On';
    return cap === 1 ? 'Off' : `On (${cap === null ? 'cap off' : `${cap} cards`})`;
  }
  // The row's action: Show the changed rules and Put back the preset; Change preset; or Save its rules as a preset.
  function projectActs(repo, rec, f) {
    if (f && f.p && f.changed.length) {
      return [button(`Show the ${f.changed.length}`, 'btn-undo', `preset-show-${repo}`, `Show the rules ${repo} changed`, () => { if (P.open.has(repo)) P.open.delete(repo); else P.open.add(repo); draw(); }),
        button('Put back the preset', 'btn-undo', `preset-putback-${repo}`, `Put back every rule of ${f.p.name} in ${repo}`,
          () => putBack(f, f.changed, repo))];
    }
    if (f && f.p) {
      return [button('Change preset', 'btn-undo', `preset-change-${repo}`, `Preview a preset for ${repo}`, () => {
        // Another project's row puts that project on screen (the head's picker, which draws every panel again), so the
        // preview and its Apply are that project's alone; Also apply to is left as the owner set it.
        if (repo !== S.d.repo) S.ctx.pickRepo(repo); else draw();
        const pv = document.getElementById('panel-rules-preview');
        if (pv && pv.scrollIntoView) pv.scrollIntoView({ block: 'start' });
      })];
    }
    return rec ? [button('Save its rules as a preset', 'btn-undo', `preset-saverules-${repo}`, `Save the rules of ${repo} as a preset`,
      () => openEdit({ set: rulesNow(rec), name: `${repo} rules` }, { copy: true, name: `${repo} rules` }))] : [];
  }
  function projectRows(repo, rec) {
    const h = S.ctx.h, f = inForce(rec), tr = h('tr'), td = (...kids) => { const c = h('td'); c.append(...kids); tr.append(c); return c; };
    tr.dataset.repo = repo;
    td(h('strong', null, repo));
    td(f && f.p ? f.p.name : h('span', 'board-from', 'no preset'));
    td(stateChip(rec, f));
    td(!rec ? '' : rec.cap === null || rec.cap === undefined ? 'Off' : String(rec.cap));
    td(rec ? stepSaid(rec) : '');
    td(f && typeof f.field.at === 'string' ? S.ctx.when(f.field.at) : '');
    td(...projectActs(repo, rec, f));
    if (!(f && f.p && P.open.has(repo))) return [tr];
    const more = h('tr'), c = h('td'), got = Object.fromEntries(flat(f.set));
    c.colSpan = 7;
    c.append(h('span', 'board-from', f.changed.map((k) => `${nameOf(k)}: ${fmt(k, at(rec, k))}, ${f.p.name} has ${fmt(k, got[k])}`).join('; ')));
    more.append(c);
    return [tr, more];
  }

  window.DASH_APP.part('rules-presets', function (shared) {
    ({ S, list, same, plural, button, choice, seg, stepper, run, draw, say, guarded, OVERLAP, OTHER } = shared);
    return { presetBar, presetMarks, presetIndexItem, presetsSection, previewSection, editSection, projectsSection,
      exportRules: () => exportIt(null, 'these rules') };
  });
})();
