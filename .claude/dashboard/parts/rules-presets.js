// SPDX-License-Identifier: Apache-2.0
// The Rules tab's presets (the owner approved the mockup of #1818): a Rules preset is a named set of rule values that
// changes many of a project's rules in one write, with one Undo (`conveyor.sh preset`, conveyor/lib/preset.sh). One
// list serves every project on the machine: the built-ins come with Conveyor, yours are in presets.json beside the host
// file. The snapshot gives the list (its part's presets: `preset list`), and each project's control record its preset
// in force ({id, version, at, set: the values it applied, was}).
// One panel, Presets, the first of the Rules tab (redesign B, #1885: presetsPanel), holds them all:
// - The line Preset in use: the preset in force here, how many of its rules this project changed since, Put back the
//   preset, and Save its rules as a preset, Overwrite a preset of yours with them, Export these rules, Import and New preset.
// - The list, on the left: Find, All / Built-in / Saved, and a card for each preset (its kind, Active when in use here,
//   what it does in full, up to 4 summary chips of its rules, its changes against the rules now, the projects that use
//   it, Delete on yours). A press on a card picks it; a press on its Delete does not.
// - The preset picked, on the right (it stays in view on a wide screen as the cards scroll: ct-board.css): each rule it
//   would change, by group, its value now and with the preset, a box to skip it, Apply (Also apply to: each other
//   project its own write and its own Undo), Edit and Delete or Duplicate to edit, Export, Copy the command, Used by. A
//   seat whose CLI the build machine lacks (fix and testFix too) and an account the host file does not list are kept:
//   Apply leaves them as they are. The Lanes row names each lane with kinds that Apply drops.
// - The preset editor, on the right in place of the preset picked: name, what it is for, and each rule with the
//   Board's own control and an In preset box; of yours, how many rules changed and Save as version <n+1>; else saves a
//   new preset; Discard changes saves nothing. A built-in is never edited: Duplicate to edit makes your copy.
// - Presets on this machine, under them: each project and the preset it uses (Custom rules with none), with Change preset.
// - A rule row whose value differs from the preset in force says what the preset has, with Put back (presetMarks).
// A change goes through the tab's run() (its line, above the list, says what was done, with Undo); a read (an export,
// an import) asks the host directly and changes nothing.
(() => {
  'use strict';
  // What this part uses of panels/rules.js and the parts before it, set when rules.js asks for the part; SH: all they
  // give, read at a draw (accountCtl and neverCtl are of rules-rows.js, asked for after this part).
  let S, SETS, partOf, list, same, plural, button, choice, seg, stepper, run, draw, say, guarded, relength, lastRead, lastLine, OVERLAP, TESTSKIPBAD, SOLOBAD, OTHER, CAP0,
    LANE_KINDS, lanesCtl, SUITE_KINDS, presetMachine, presetMachineBad, usdCtl, presetsShown, readOf, fbStart, fbDirect, fbClearMatch, SH;
  // id: the preset picked (null: none); q: the words of Find; f: the list's choice (all, built or saved); skip: the
  // rules of the preset picked not to apply; also: Also apply to as checked ({on: the project on screen then, to: the
  // projects it named}) or null, dropped once another project is shown or the other projects change; edit: the preset
  // open in the editor ({id, name, what, from, version, set, on: the rules in it, builtin, was: the rules of the version
  // opened, for yours, else null; keep: the settings it holds that have no row, unshown(); and the draft of its controls:
  // area, the text of Never build's field; other, the seats with Other… picked; usd, a dollar limit's Other open; laneHeld,
  // the kind picked from the Lanes tray}), or null, so a draft ends with its editor; mark: sets the editor's Save on or off
  // from the draft as typed; to: the preset chosen for each project in Presets on this machine ({repo: id}); over: the preset of yours chosen in Overwrite (its id; null: none).
  const P = { id: null, q: '', f: 'all', skip: new Set(), also: null, edit: null, skipped: null, mark: () => {}, to: {}, over: null };
  // Each project's last change sent from this panel, in words, kept in this browser as the line Last change here is,
  // so a reload keeps the line above the list: {repo: what}. A value that does not read is dropped.
  const SENT_KEY = 'conveyor-board-presets-sent';
  const sentAll = () => { try { const v = JSON.parse(window.localStorage.getItem(SENT_KEY)); return v && typeof v === 'object' && !Array.isArray(v) ? v : {}; } catch { return {}; } };
  const sentOf = (repo) => { const all = sentAll(); return Object.prototype.hasOwnProperty.call(all, repo) && typeof all[repo] === 'string' ? all[repo] : null; };
  const ID = 'rules-presets';
  const SEATS = ['model', 'reviewer', 'judge', 'tests'];
  // The rules a preset can set, as lib/preset.sh's PRESETRULES (under the record's rules) and PRESETTOP.
  const UNDER = new Set(['P0', 'P1', 'P2', 'P3', 'followups', 'push', 'visible', 'lint', 'failfast', 'teststeponly', 'testskip', 'teststep', 'pushbatch',
    'pushbatchwhen', 'pushbatchtests', 'split', 'pick', 'cardusd', 'issueusd', 'dayusd', 'healsdays', 'batchsize', 'testissues', 'foremanissues', 'followupissues', 'releaseissues', 'splitissues',
    'blockrun', 'followupdepth', 'docsweeps', 'harmbatch', 'healbatch', 'flakyheld', 'never', 'reviewsmax', 'reviewsmin', 'minorstop']);
  // The fix seats: a seat as the others, but one that names a model alone is kept by a save (presetrules(), lib/preset.sh).
  const FIXSEATS = ['fix', 'testFix'], ANYSEAT = SEATS.concat(FIXSEATS);
  const ON = [[true, 'On'], [false, 'Off']], PACK = "Pack's setting";
  // Each rule: its key, name, what it does (a function of the Batch card size in force for a batch rule; null for a rule whose Rules row has them in ROWCOPY, panels/rules.js, filled from there when
  // rules.js asks for the part), its group in the editor (a key of SETS, read by groupOf() for a rule no row shows), and its choices ([value, words], or
  // [value, words, the data-act word it had before the words changed]: the Rules tab's, with the value set when it is another); a number the Rules tab steps ({step: [lowest, highest], from: the value
  // stepped from when none is set, off: the words of null}), a seat (seat), the judge's levels (levels), kinds (kinds),
  // area labels (labels), the lanes (lanes), an account (account), the suite machine (machine)
  // or a dollar limit (usd) have a control of their own (of those, labels, lanes, account, machine and usd are
  // the Rules tab's own), and Combined run is due a UTC time of day too, as on the Rules tab.
  // A rule with no row on the Rules tab (the fix seats, Blocked cards in a row) has its name from the docs, in the
  // group of what it sets.
  const RULES = [
    ['cap', null, null, 'belt', { step: [1, 100], from: 6, off: 'Off' }], ['lanes', 'Lanes', 'What each card on the belt may run.', 'belt', 'lanes'],
    ['laneLend', 'A lane with nothing of its kinds queued', 'A lane with kinds stays free until a card of its kinds is queued, or lends itself to any card.', 'belt', [[false, 'Stays free for them'], [true, 'Lends itself to any card']]],
    ['guard', 'Pause at the weekly Claude limit','The usage at which no new card starts.', 'spend', [[null, 'Off'], [90, '90%'], [95, '95%'], [98, '98%']]],
    ['suiteAtOnce', 'Test files at once', 'Test files a parallel release suite runs together, and the slot limit for Run full test suite and Push landed.', 'testing', { step: [1, 999], from: 2 }], ['suiteMode', null, null, 'testing', [['serial', 'One by one'], ['parallel', 'In parallel']]],
    ['suiteMachine', 'Release suite runs on', "The machine a release's full suite runs on.", 'testing', 'machine'],
    ['failfast', "Stop a card's tests at the first failure", 'The Test step ends at its first failed case, except while main is red, for main-red fix cards, after GO, or after a last review with no P0 or P1.', 'testing', ON], ['teststeponly', null, null, 'testing', ON],
    // The record keeps rules.testskip (true skips the step), shown the other way round, as on the Rules tab.
    ['testskip', 'Run the Test step', "A card's Test step runs the tests of its change.", 'testing', [[false, 'On', 'Off'], [true, 'Off', 'On']]],
    ['P0', 'Build P0 issues', 'P0 issues are picked.', 'queue', ON], ['P1', 'Build P1 issues', 'P1 issues are picked.', 'queue', ON], ['P2', 'Build P2 issues', 'P2 issues are picked.', 'queue', ON], ['P3', 'Build P3 issues', 'P3 issues are picked.', 'queue', ON],
    ['followups', 'Build follow-ups', 'Follow-up issues are picked.', 'queue', ON], ['never', 'Never build', 'Area labels Conveyor skips: an issue with one of them is not picked.', 'queue', 'labels'],
    ['followupdepth', 'Follow-up depth', 'Levels of follow-up an issue can have: the card of a follow-up at this level files no new follow-up.', 'queue', [[1, '1'], [2, '2'], [3, '3'], [4, '4'], [5, '5']]],
    ['blockrun', 'Blocked cards in a row', 'How many cards in a row can end blocked before the loop starts no new card. 0 turns the pause off.', 'queue', { step: [0, 100], from: 3 }],
    ['start', null, null, 'queue', [['queue', 'Queue'], ['held', 'Held']]], ['startCollaborator', "Collaborators' issues start in", 'An issue that a collaborator or a member of the organization opens.', 'queue', [['queue', 'Queue'], ['held', 'Held']]],
    ['flakyheld', 'Flaky-test issues start held', 'A flaky-test issue that Conveyor files is held until you release it.', 'queue', ON], ['depGuard', 'Wait for the issues it depends on','An issue waits for the issues it depends on.', 'queue', ON],
    ['split', null, null, 'queue', [['off', 'Off'], ['shadow', 'Shadow'], ['on', 'On']]],
    ['pick', null, null, 'models', [['off', 'Off'], ['on', 'On']]], ['cardusd', 'Card dollar limit', 'The most one card can spend.', 'spend', 'usd'],
    ['issueusd', 'Issue dollar limit', 'The most all cards of one issue can spend.', 'spend', 'usd'], ['dayusd', 'Project daily dollar limit', 'The most this project can spend in a day across all of Conveyor\'s costs (cards, Foreman, lanes, plans, self-heals, research reviews, compare readings and test actions). At 90% of it no new card starts.', 'spend', 'usd'],
    ['healsdays', 'Self-heals expiry', 'The days an unfixed, unseen entry stays on the Self-heals list. A Real bug, or a parked cleanup entry that waits for a harm batch, does not expire.', 'automation', [[7, '7 days'], [14, '14 days'], [30, '30 days'], [60, '60 days'], [90, '90 days']]],
    ['docsweeps', 'Auto-file docs sweeps', 'The loop files docs sweep cards for each area of the Docs list with an open entry and no open sweep card, at most one sweep a day for each area.', 'automation', ON],
    // The choices of Batch card size are the Rules tab's own (BATCH_SIZES, panels/rules.js), filled when rules.js asks for the part.
    ['batchsize', null, null, 'automation', []], ['harmbatch', null, null, 'automation', ON], ['healbatch', null, null, 'automation', ON],
    ['push', null, null, 'landing', ON], ['landAs', 'Send landed cards to','Main, or one pull request.', 'landing', [['main', 'Main'], ['pr', 'Pull request'], [null, PACK]]],
    ['prMerge', 'Merge pull request', 'Who merges the pull request.', 'landing', [['button', 'Button'], ['release', 'Release'], ['idle', 'Idle'], [null, PACK]]], ['pushCheck', 'Test before a push', 'Changed, failed, and (for cards without an issue left to the push) linked test files run on main before a push.', 'landing', [[true, 'On'], [false, 'Off'], [null, PACK]]],
    ['pushbatch', 'Batch pushes after combined tests', 'Landings wait and are pushed together.', 'landing', ON], ['pushbatchwhen', 'Combined run is due', 'After this many landings, or at a local time of day.', 'landing', [[2, '2 landings'], [3, '3 landings'], [5, '5 landings'], [10, '10 landings']]],
    ['pushbatchtests', 'Combined run tests', 'Changed and failed test files (plus linked tests for cards without an issue left to the push), or all of them.', 'landing', [['linked', 'Changed'], ['all', 'All']]], ['lint', 'Lint check', 'Lint runs before each review and at landing.', 'testing', ON],
    ['visible', 'Approve visible changes', 'A visible change waits for your yes.', 'landing', ON], ['model', 'Builder', 'The CLI, model and effort that build each card.', 'models', 'seat'], ['reviewer', 'Reviewer', 'The CLI, model and effort that review each card.', 'models', 'seat'],
    ['judge', 'Judge seat', 'The CLI, model and effort of the judge.', 'models', 'seat'], ['tests', 'Tests seat', "The CLI, model and effort of the Tests page's actions.", 'models', 'seat'],
    ['fix', 'Fix seat', "The CLI, model and effort that fix a card's review findings. Default: the card's builder.", 'models', 'seat'], ['testFix', 'Test fix seat', "The CLI, model and effort that fix a card's failed tests. Default: the card's builder.", 'models', 'seat'],
    ['account', 'Card account', 'Claude login for new cards. Running cards keep their current login.', 'models', 'account'], ['reviewAccount', 'Review account', 'Separate Claude login for reviews. Used only when the Reviewer runs on Claude.', 'models', 'account'],
    ['judgeSkipP01', 'Skip P0/P1', 'Keep all findings when a review has a P0 or P1.', 'models', ON],
    ['judgeOn', 'Judge', 'A judge checks review findings.', 'models', ON], ['judgeRare', 'May decline as a rare case', 'The levels at which the judge may decline a finding.', 'models', 'levels'], ['judgeAlways', 'Findings the Judge always accepts','The finding kinds the judge always accepts.', 'models', 'kinds'],
    ['testissues', 'Tests page actions file an issue', () => `A Tests page action files ${window.DASH_TRACKER.aIssue(S.d?.repo)} for its card.`, 'automation', ON], ['foremanissues', 'Foreman orders file an issue', () => `A Foreman order files ${window.DASH_TRACKER.aIssue(S.d?.repo)} for its card.`, 'automation', ON],
    ['followupissues', 'Review follow-ups file an issue', () => `A review follow-up files ${window.DASH_TRACKER.aIssue(S.d?.repo)} for its card.`, 'automation', ON], ['releaseissues', 'Release fix cards file an issue', () => `A release fix card files ${window.DASH_TRACKER.aIssue(S.d?.repo)} for its card.`, 'automation', ON],
    ['splitissues', 'Split parts file an issue', () => `A split part files ${window.DASH_TRACKER.aIssue(S.d?.repo)} for its card.`, 'automation', ON], ['reviewsmax', null, null, 'models', { step: [1, 50], from: 3, off: PACK }], ['reviewsmin', null, null, 'models', { step: [1, 50], from: 1, off: PACK }], ['minorstop', null, null, 'models', [[true, 'On'], [false, 'Off'], [null, PACK]]], ['fixSession', null, null, 'models', [['resume', 'Resume'], ['fresh', 'Fresh']]],
  ];
  const RULE = new Map(RULES.map((x) => [x[0], x]));
  // The Rules panel's rows (their data-rule) and the preset rules each shows: {row: [key]}, made from the Rules tab's
  // ROWKEYS and ROWKEYS_EXTRA (rules-moves.js) when rules.js asks for the part.
  let ROWS = {};
  // The preset rule k in the editor's groups (SETS): its row (rowOf); its group (groupOf), the one whose parts hold that
  // row, or for a rule no row shows (the Tests and fix seats, Blocked cards in a row) its own in RULES, where it takes
  // the Builder's row (a seat: SEATS, FIXSEATS) or the first row of its group's first part; and placeOf, [the part's heading (partOf, of that row), the row's place in SETS].
  const rowOf = (k) => Object.keys(ROWS).find((r) => ROWS[r].includes(k)) || null;
  const groupOf = (k) => { const s = SETS.find((x) => x[3].some((p) => p.slice(2).includes(rowOf(k)))); return s ? s[0] : RULE.get(k)[3]; };
  function placeOf(k) {
    const rows = SETS.flatMap((s) => s[3].flatMap((p) => p.slice(2))), set = SETS.find((s) => s[0] === groupOf(k)), row = rowOf(k) || (ANYSEAT.includes(k) ? 'builder' : set ? set[3][0][2] : null);
    return row ? [partOf(row), rows.indexOf(row)] : [null, -1];
  }
  // The elements (el) of the rules of keys ks in group g, in the order of SETS, with a part's heading (head) before the
  // first rule of each part.
  function byPart(g, ks, el, head) {
    let part = null;
    return ks.filter((k) => RULE.has(k) && groupOf(k) === g).sort((a, b) => placeOf(a)[1] - placeOf(b)[1]).flatMap((k) => {
      const [name] = placeOf(k), sub = name && name !== part ? [head(name)] : [];
      part = name;
      return sub.concat([el(k)]);
    });
  }

  const path = (k) => (UNDER.has(k) ? ['rules', k] : [k]);
  const at = (rec, k) => { const p = path(k); const o = p.length === 2 ? ((rec || {}).rules || {}) : (rec || {}); return o[p[p.length - 1]] === undefined ? null : o[p[p.length - 1]]; };
  // A set as [[key, value]], in RULES' order; a key this Board does not know comes last.
  const flat = (set) => { const s = set && typeof set === 'object' ? set : {}, r = s.rules && typeof s.rules === 'object' ? s.rules : {};
    const all = Object.entries(s).filter(([k]) => k !== 'rules').concat(Object.entries(r)), rank = (k) => (RULE.has(k) ? RULES.indexOf(RULE.get(k)) : 999);
    return all.sort((a, b) => rank(a[0]) - rank(b[0])); };
  const toSet = (pairs) => pairs.reduce((s, [k, v]) => { if (UNDER.has(k)) { s.rules = s.rules || {}; s.rules[k] = v; } else s[k] = v; return s; }, {});
  // The part of a set with no row in the editor (settings `preset save` keeps that RULES lacks), in the set's own shape; and a set with that part put back, so an edit or an import keeps each as it is.
  const unshown = (set) => { const s = set && typeof set === 'object' ? set : {}, r = s.rules && typeof s.rules === 'object' ? s.rules : {};
    const top = Object.entries(s).filter(([k]) => k !== 'rules' && !RULE.has(k)), under = Object.entries(r).filter(([k]) => !RULE.has(k));
    return Object.assign(Object.fromEntries(top), under.length ? { rules: Object.fromEntries(under) } : {}); };
  const withUnshown = (set, keep) => (keep.rules ? { ...set, ...keep, rules: { ...(set.rules || {}), ...keep.rules } } : { ...set, ...keep });
  const nameOf = (k) => (RULE.has(k) ? RULE.get(k)[1] : k);
  // A value in words, as its row's choice says it; a value no choice names, in the words of its rule (SAID).
  const usd = (v) => (v === 0 ? 'Off' : `$${v}`);
  // The name of a value of a list of [value, name] (a lane's kind), else the value.
  const nameIn = (all, x) => { if (all === LANE_KINDS && x === 'issue') return window.DASH_APP.text.cap(window.DASH_TRACKER.issuePhrase(S.d?.repo, null, true)); const y = list(all).find(([k]) => k === x); return y ? y[1] : String(x); };
  // The lanes as the Rules tab names them: Card 1 is the first lane, a lane with no kinds is open.
  const lanesSaid = (v) => { const ls = list(v).map((l) => list(l));
    return ls.every((l) => !l.length) ? 'All open' : ls.map((l, i) => `Card ${i + 1}: ${l.length ? l.map((x) => nameIn(LANE_KINDS, x)).join(', ') : 'open'}`).join('; '); };
  // The suite machine, by its kind's name on the Rules tab, with its size and box, or its ssh target and folder.
  function machineSaid(v) {
    const m = v && typeof v === 'object' ? v : { kind: 'local' }, name = nameIn(SUITE_KINDS, m.kind), str = (x) => (typeof x === 'string' && x ? x : null);
    if (m.kind === 'actions') return `${name} (${Number.isInteger(m.machines) ? m.machines : 12} machines)`;
    if (m.kind === 'devbox') return [name, str(m.size), str(m.box) ? `box ${m.box}` : null].filter(Boolean).join(', ');
    if (m.kind === 'ssh') return `${name}: ${str(m.target) || 'no address'}${str(m.dir) ? ` in ${m.dir}` : ''}`;
    return m.kind === 'local' ? name : JSON.stringify(v);
  }
  const SAID = { guard: (v) => `${v}%`, cardusd: usd, issueusd: usd, dayusd: usd, healsdays: (v) => `${v} days`, batchsize: (v) => SH.batchEntries(v),
    pushbatchwhen: (v) => (typeof v === 'number' ? `${v} landings` : `at ${window.DASH_APP.schedule().local(v)} ${window.DASH_APP.timezone().abbr}`),
    blockrun: (v) => (v === 0 ? 'Off' : plural(v, 'card', 'cards')), lanes: lanesSaid };
  // The words of a rule a record or a preset does not set, where they are not the pack's setting.
  const NONE = { lanes: 'All open', laneLend: 'Stays free for them', account: 'Default', reviewAccount: 'Default', never: 'none' };
  const seatSaid = (v) => (v && typeof v === 'object' ? [v.cli, v.model, v.effort].filter(Boolean).join(' ') : 'Default');
  function fmt(k, v) {
    const r = RULE.get(k), ch = r && Array.isArray(r[4]) ? r[4].find(([x]) => same(x, v)) : null;
    if (ch) return ch[1];
    if (r && r[4] === 'seat') return seatSaid(v);
    if (k === 'suiteMachine') return machineSaid(v);
    if (v === null) return Object.prototype.hasOwnProperty.call(NONE, k) ? NONE[k] : k === 'cap' || k === 'guard' ? 'Off' : PACK;
    if (SAID[k]) return SAID[k](v);
    if (Array.isArray(v)) return v.length ? v.join(' ') : 'none';
    if (typeof v === 'boolean') return v ? 'On' : 'Off';
    return String(v);
  }
  // ---- the list, the projects and what each has in force ----
  // The presets as shown: a save or a delete here shows at once (presetsShown, parts/rules-prices.js).
  const book = () => presetsShown();
  const presets = () => list((book() || {}).presets).filter((p) => p && typeof p.id === 'string' && p.set && typeof p.set === 'object');
  const byId = (id) => presets().find((p) => p.id === id) || null;
  // Every project on the machine: [repo, its control record], the one shown first (its record as this tab shows it).
  // The part holds them all (its own record and each of others'), whichever project is shown. Another project's record
  // is the one the host last answered with (heard()) while the snapshot still holds the record it was answered over.
  const partNow = () => (S.raw && S.raw[0]) || S.d;
  const othersOf = (part) => (part.others && typeof part.others === 'object' ? part.others : {});
  const viewOf = (part, r) => { if (!part) return null; const v = r === part.repo ? part : othersOf(part)[r]; return v && typeof v === 'object' ? v : null; };
  const snapRec = (part, r) => { const v = viewOf(part, r); return v && v.control && typeof v.control === 'object' ? v.control : null; };
  function projects() {
    const part = partNow(), o = othersOf(part);
    const recOf = (r) => (r === S.d.repo ? ctlNow() : heardOver(r, part, S.ctx));
    const all = [[part.repo, recOf(part.repo)]].concat(Object.keys(o).map((r) => [r, recOf(r)]));
    const seen = new Set([S.d.repo]), out = [[S.d.repo, ctlNow()]];
    all.forEach(([r, rec]) => { if (typeof r === 'string' && !seen.has(r)) { seen.add(r); out.push([r, rec]); } });
    return out.filter(([r]) => typeof r === 'string');
  }
  const ctlNow = () => S.ctl || (S.d.control && typeof S.d.control === 'object' ? S.d.control : null);
  // The records the host answered with (a Change preset, its Undo, a save from another panel): HEARD, {repo: {rec,
  // at: the answer's time, over: the snapshot's record of it then}}. When both the answer and the snapshot have a read
  // time (readOf()), a snapshot read before the answer keeps the answer even if its record differs from over (an
  // earlier CLI change or an earlier apply in flight), and one read at or after the answer drops it (a later CLI
  // preset undo then shows). Without both times, a snapshot with another record than over drops it.
  const HEARD = new Map();
  function heard(repo, rec, at) {
    if (!S.d || !rec || typeof rec !== 'object') return;
    const ts = Number.isFinite(at) ? at : null, over = snapRec(partNow(), repo);
    if (ts === null && same(rec, over)) { HEARD.delete(repo); return; }
    HEARD.set(repo, { rec, at: ts, over });
  }
  // Project r's record as part (a snapshot, read as ctx says) and HEARD show it.
  function heardOver(r, part, ctx) {
    const x = HEARD.get(r), snap = snapRec(part, r), read = ctx ? readOf(viewOf(part, r), ctx) : null;
    const stale = x && (x.at !== null && Number.isFinite(read) ? read < x.at : same(x.over, snap));
    if (stale) return x.rec;
    HEARD.delete(r);
    return snap;
  }
  // Whether an answer waited when the snapshot part came (take() in panels/rules.js then draws the panel: the row shows
  // the answer, or the record of a snapshot that drops it); drops each answer part makes old.
  function presetHeard(part, ctx) { const had = HEARD.size > 0; Array.from(HEARD.keys()).forEach((r) => heardOver(r, part, ctx)); return had; }
  // The CLIs the build machine has installed, from the models' settings; null when the snapshot does not say.
  function installed() {
    const s = S.d.modelSettings && typeof S.d.modelSettings === 'object' ? S.d.modelSettings.builder : null;
    return s && s.clis && typeof s.clis === 'object' ? new Set(Object.keys(s.clis)) : null;
  }
  // The names of the host file's accounts; null when the snapshot does not say.
  const hostAccounts = () => (Array.isArray(S.d.accounts) ? S.d.accounts.filter((x) => typeof x === 'string') : null);
  // The seats whose CLI Apply checks: the Rules tab's (SEATS) and the fix and testFix seats, which have no Rules tab row. A fix
  // seat that names a model alone (no CLI) is the builder's CLI, so never kept.
  const CLISEATS = ANYSEAT;
  // Why Apply keeps the change of rule k to v as it is, or null: a seat whose CLI is not installed (has) or an account the
  // host file does not list (names), as presetdiff() (lib/preset.sh) says. A null has or names keeps nothing.
  function keptWhy(k, v, has, names) {
    if (CLISEATS.includes(k)) return v && typeof v === 'object' && typeof v.cli === 'string' && has && !has.has(v.cli) ? 'kept: the CLI is not installed' : null;
    if (k === 'account' || k === 'reviewAccount') return typeof v === 'string' && names && !names.includes(v) ? 'kept: the host file lists no such account' : null;
    return null;
  }
  // The lanes Apply drops: each lane of the record (now) past the preset's lanes (after) that names kinds, as
  // [{lane: its Card number (lane 1 is Card 1), kinds}], as presetdiff()'s removed.
  const dropped = (now, after) => list(now).map((kinds, i) => ({ lane: i + 1, kinds }))
    .filter((x) => x.lane > list(after).length && !(Array.isArray(x.kinds) && !x.kinds.length)).map((x) => ({ lane: x.lane, kinds: list(x.kinds).map(String) }));
  // What a preset would change in a record: [{key, now, after, kept, removed (lanes alone)}], and the rules already the
  // same. kept: why Apply leaves a change as it is, as the host's diff says (presetdiff(), lib/preset.sh): a seat whose
  // CLI is not installed, an account the host file does not list, or the change that would leave teststep solo or
  // testskip on with teststeponly on, given the rules <skips> leaves as they are. With host (the preset picked, in this
  // project), a suite machine change is kept as the host's own diff says (hostKept): whether Apply writes it hangs on
  // what the snapshot does not hold (a member's apply, the devbox command, the account's boxes).
  // Whether a rule's value now is the preset's, by content: a stored seat reads back {model, effort, cli} while the
  // preset holds {cli, model, effort}, and same() compares JSON text, in which the order of the keys counts.
  const keyed = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? Object.fromEntries(Object.keys(v).sort().map((k) => [k, keyed(v[k])])) : v);
  const alike = (a, b) => same(keyed(a), keyed(b));
  function diff(rec, p, skips = new Set(), host = false) {
    const has = installed(), names = hostAccounts(), changes = [], sameKeys = [];
    flat(p.set).forEach(([k, v]) => {
      const now = at(rec, k);
      if (alike(now, v)) { sameKeys.push(k); return; }
      const kept = k === 'suiteMachine' && host ? hostKept(rec, p) : keptWhy(k, v, has, names);
      changes.push(Object.assign({ key: k, now, after: v, kept }, k === 'lanes' ? { removed: dropped(now, v) } : {}));
    });
    const after = (k) => { const x = changes.find((y) => y.key === k && !y.kept && !skips.has(k)); return x ? x.after : at(rec, k); };
    [['teststep', 'solo', `kept: refused, ${SOLOBAD}`], ['testskip', true, `kept: refused, ${TESTSKIPBAD}`]].forEach(([k, v, why]) => {
      if (after(k) !== v || after('teststeponly') !== true) return;
      changes.forEach((x) => { if (!x.kept && !skips.has(x.key) && ((x.key === k && x.after === v) || (x.key === 'teststeponly' && x.after === true))) x.kept = why; });
    });
    return { changes, same: sameKeys };
  }
  // Why Apply keeps the suite machine change of preset p in the record rec of the project shown, as the host's
  // `preset diff` answers (presetdiff(), lib/preset.sh), asked once for each project, preset version and suite machine
  // now. Apply waits for the answer. Keep failures through redraws until the panel opens or the preset is picked.
  const ASKING = 'asking the host whether Apply writes it';
  const UNREAD = 'kept: the host did not say what Apply does';
  const HOSTDIFF = { key: null, kept: null };
  function retryPreset() {
    if (HOSTDIFF.kept !== UNREAD || !P.id || P.edit) return;
    HOSTDIFF.key = null;
    draw(ID, false);
  }
  function hostKept(rec, p) {
    const key = JSON.stringify([S.d.repo, p.id, p.version, at(rec, 'suiteMachine')]);
    if (HOSTDIFF.key === key) return HOSTDIFF.kept;
    Object.assign(HOSTDIFF, { key, kept: ASKING });
    const answer = (kept) => {
      if (HOSTDIFF.key !== key) return;
      HOSTDIFF.kept = kept;
      draw();
    };
    S.ctx.post('control', { action: 'preset', args: ['diff', p.id], repo: S.d.repo }).then(async (r) => {
      if (!r.ok) return UNREAD;
      const { changes } = JSON.parse(await r.text());
      if (!Array.isArray(changes) || !changes.every((x) => x && typeof x.key === 'string')) return UNREAD;
      const x = changes.find((y) => y.key === 'suiteMachine');
      if (!x) return 'kept: the host has it so already';
      return x.kept === null || typeof x.kept === 'string' ? x.kept : UNREAD;
    }).then(answer, () => answer(UNREAD));
    return HOSTDIFF.kept;
  }
  // A project's preset in force: {p (null: none of that id now), field, set: the values it applied (the field's set,
  // not a newer version's), changed: the rules of that set it no longer has, ready: a newer version's number}; null
  // with none applied. A preset no longer in the list is still in force: Put back needs only the field's set.
  function inForce(rec) {
    const f = rec && rec.preset && typeof rec.preset === 'object' ? rec.preset : null;
    if (!f) return null;
    const p = byId(f.id), set = f.set && typeof f.set === 'object' ? f.set : {};
    // Older applied presets can still name rules that Put back can no longer set.
    const changed = flat(set).filter(([k, v]) => (UNDER.has(k) || Object.hasOwn(set, k)) && !alike(at(rec, k), v)).map(([k]) => k);
    return { p, field: f, set, changed, ready: p && p.version > f.version ? p.version : null };
  }
  // The name of the preset in force: its id when it is no longer in the list.
  const named = (f) => (f.p ? f.p.name : typeof f.field.id === 'string' && f.field.id ? f.field.id : 'the preset');
  // What the line Preset in use says of a preset in force that the list no longer has: the list's own words for its id
  // (here.note of `preset list`: a built-in preset that a release deleted), else that it is no longer in the list.
  // It reads view d's own snapshot, not the list as shown: a save keeps the list of the project it was made in, with
  // the here of that project (presetsShown, parts/rules-prices.js).
  const goneSaid = (d, id) => { const bk = d && d.presets && typeof d.presets === 'object' ? d.presets : null;
    const x = bk && bk.here && typeof bk.here === 'object' ? bk.here : null;
    return x && x.id === id && typeof x.note === 'string' && x.note ? x.note : 'no longer in the list'; };
  const usedBy = (id) => projects().filter(([, rec]) => rec && rec.preset && rec.preset.id === id).map(([r]) => r);
  // Text for the projects that use a preset: with Show at one project, omit other projects' names while counting them.
  function usedText(u, only, empty = 'no project') {
    if (!only) return u.length ? u.join(', ') : empty;
    const here = u.includes(only) ? [only] : [], rest = u.length - here.length;
    if (rest > 0) here.push(plural(rest, 'other project', 'other projects'));
    return here.length ? here.join(', ') : empty;
  }
  // Delete of a preset of yours, on its card, its side and in the editor (at): a second click, asked with how many projects use it, sends it; it closes the preset if open.
  const deleteBtn = (p, at) => { const n = usedBy(p.id).length, repo = S.d.repo, b = guarded(`preset-delete:${at}:${p.id}`, 'final', 'Delete', `Click again to delete ${p.name}: ${n ? `${plural(n, 'project uses', 'projects use')} it` : 'no project uses it'}`,
    at === 'edit' ? 'preset-delete' : `preset-delete-${at}-${p.id}`, `Delete ${p.name}`, () => run([['preset', ['delete', p.id], () => { sent(`deleted the preset ${p.name}`, repo); }]], `deleted the preset ${p.name}`, () => { if (P.id === p.id) P.id = null; if (P.edit && P.edit.id === p.id) P.edit = null; }, null));
    if (at === 'card') b.addEventListener('click', (ev) => ev.stopPropagation()); return b; };  // on a card, a press on it does not pick the card

  // ---- the changes: each is one `preset` action of the tab's run(), with Undo ----
  // Apply <p> to <repo>: every change of its preview but those skipped (and the kept ones, which the host keeps too), at the version previewed: the host refuses it when a save since made a newer one.
  const applyArgs = (p, skips) => ['apply', p.id, '--version', String(p.version)].concat(...skips.map((k) => ['--skip', k]));
  // Its Undo is of this write alone: `preset undo --at <the time the host wrote it>`, from the record it answered with, which the host refuses once
  // another apply came since (a shell's, another Board's). With no time in the answer the Undo names none either, and the host refuses it, so it never undoes another apply.
  // A change sent from this panel, kept by the project it was sent for once the host saved it (a step's saved: run()), so the line above the list
  // shows it (presetsPanel()): a refused one leaves the last change's line and its Undo, and one answered after another project was picked keeps that one's.
  const sent = (what, repo) => {
    const all = Object.assign(sentAll(), { [repo]: what });
    try { window.localStorage.setItem(SENT_KEY, JSON.stringify(all)); } catch { /* the line then shows for this visit's draws alone */ }
  };
  const changeTo = (steps, repo, what, extFb) => {
    const undo = ['undo', '--at', ''];
    const one = steps.map(([a, args]) => [a, args, (res) => { const t = res && res.rec && res.rec.preset && res.rec.preset.at; undo[2] = typeof t === 'string' ? t : ''; sent(what, repo); }]);
    return run(one, what, null, [['preset', undo]], repo === S.d.repo ? undefined : repo, undefined, undefined, extFb);
  };
  const applyTo = (p, skips, repo, what, extFb) => changeTo([['preset', applyArgs(p, skips)]], repo, what, extFb);
  // Put back <keys> of the preset in force in <repo> (none: every rule) to the values it applied, never a newer version's.
  function putBack(f, keys, repo = S.d.repo) {
    const what = keys.length === 1 ? `put ${nameOf(keys[0])} back to ${named(f)}'s ${fmt(keys[0], at(f.set, keys[0]))}` : `put back the preset ${named(f)}`;
    return changeTo([['preset', ['putback'].concat(keys)]], repo, repo === S.d.repo ? what : `${what} in ${repo}`);
  }
  // The editor, open on preset p (null: a new one): yours to save as its next version, or with opts.copy (a built-in too) a new preset, from opts.from, named opts.name; opts.skipped, the rules an import left out.
  function openEdit(p, opts = {}) {
    const pairs = flat(p ? p.set : {}).filter(([k]) => RULE.has(k)), mine = !!p && !opts.copy && !p.builtin;
    P.edit = { id: mine ? p.id : null, name: opts.name || (p ? p.name : 'New preset'), what: (p && p.what) || '',
      from: (mine ? p.from : opts.from) || null, version: mine ? p.version : 0,
      set: Object.fromEntries(pairs), on: new Set(pairs.map(([k]) => k)), builtin: false, was: mine ? Object.fromEntries(pairs) : null, keep: unshown(p ? p.set : {}),
      area: '', other: new Set(), usd: new Map(), laneHeld: null };
    P.skipped = opts.skipped || null;
    draw();
    const el = document.querySelector(`#panel-${ID} .pre-detail`);  // at its top: the draw keeps the pane and its scroll place (rules-place.js)
    if (el) { el.scrollTop = 0; if (el.scrollIntoView) el.scrollIntoView({ block: 'start' }); }
  }
  // This project's rules now, as a set of every rule a preset can hold (a seat only when its CLI is named; a fix seat as it is, a model alone too, as `preset save` copies it).
  function rulesNow(rec) {
    return toSet(RULES.map(([k]) => k).filter((k) => !SEATS.includes(k) || (at(rec, k) && typeof at(rec, k).cli === 'string'))
      .filter((k) => UNDER.has(k) ? rec && rec.rules && k in rec.rules : rec && k in rec).map((k) => [k, at(rec, k)]));
  }
  // A read of the host that changes nothing (an export, an import): the answer's text, or null with the reason said.
  function ask(args, fb) {
    return S.ctx.post('control', { action: 'preset', args, repo: S.d.repo }).then((r) => r.text().then((t) => {
      if (r.ok) return String(t).trim();
      const msg = `Not done: ${S.ctx.refusal(String(t).trim())}`;
      if (fb) fb.fail({ reason: msg });
      else say(msg);
      return null;
    })).catch(() => {
      const msg = 'Cannot read the answer from the host.';
      if (fb) fb.lost({ msg });
      else say(msg);
      return null;
    });
  }
  function exportIt(id, label, btn) {
    const repo = S.d.repo, fk = `rules:${repo}:preset-export:${id || 'current'}`;
    const fb = btn && fbDirect ? fbDirect(btn, fk, repo, 'rules-presets', 'Exporting', 'Exported', () => exportIt(id, label, btn)) : null;
    return ask(id ? ['export', id] : ['export'], fb).then((text) => {
      if (text === null) return;
      fb?.ok();
      const name = `${id || 'these-rules'}.conveyor-preset.json`;
      if (window.URL && typeof window.URL.createObjectURL === 'function') {
        const a = S.ctx.h('a'); a.href = window.URL.createObjectURL(new window.Blob([text], { type: 'application/json' })); a.download = name;
        document.body.append(a); a.click(); a.remove();
      }
      say(`Exported ${label} as ${name}. It holds no issue number, but it can name accounts and the machine that runs the release suite: check them before you share it.`);
    });
  }
  function importIt(file, btn) {
    const repo = S.d.repo, fk = `rules:${repo}:preset-import`;
    const fb = btn && fbDirect ? fbDirect(btn, fk, repo, 'rules-presets', 'Importing', 'Imported') : null;
    return file.text().then((text) => ask(['import', text], fb)).then((text) => {
      if (text === null) return;
      let o;
      try { o = JSON.parse(text); } catch { o = null; }
      if (!o || !o.preset) {
        const msg = 'Not done: the host gave no preset for the file.';
        if (fb) fb.fail({ reason: msg });
        else say(msg);
        return;
      }
      fb?.ok();
      openEdit({ id: null, name: o.preset.name, what: o.preset.what, from: o.preset.from, version: 0, set: o.preset.set, builtin: false },
        { copy: true, from: o.preset.from, skipped: list(o.skipped) });
      say('The preset is in the editor. Nothing is saved or applied until you save it.');
    });
  }

  // ---- the marks on the rows ----
  // The mark on each row whose value differs from the preset in force: what the preset has, and Put back. The row is
  // marked data-drift, which the filter Modified from preset reads (rules-rows.js).
  function presetMarks(el) {
    const f = inForce(ctlNow());
    if (!f || !f.changed.length) return;
    el.querySelectorAll('.rules-row[data-rule]').forEach((r) => {
      const keys = (ROWS[r.dataset.rule] || []).filter((k) => f.changed.includes(k)), box = r.querySelector('.rules-ctl');
      if (!keys.length || !box) return;
      r.dataset.drift = 'true';
      const got = Object.fromEntries(flat(f.set));
      box.append(S.ctx.h('span', 'chip chip-warn', `${named(f)} has ${keys.map((k) => (keys.length > 1 ? `${nameOf(k)} ${fmt(k, got[k])}` : fmt(k, got[k]))).join(', ')}`),
        button('Put back', 'btn-undo', `preset-putback-${r.dataset.rule}`, `Put ${keys.map(nameOf).join(', ')} back to ${named(f)}`, () => putBack(f, keys)));
    });
  }
  // The preset in force for the Rules tab's views (parts/rules-studio.js): its name, and how many rows of the Rules panel differ from it (the rows presetMarks marks); null when none is in force.
  function presetNow() {
    const f = inForce(ctlNow());
    return f ? { name: named(f), version: f.field.version, ready: f.ready, drift: Object.values(ROWS).filter((ks) => ks.some((k) => f.changed.includes(k))).length } : null;
  }
  // ---- Presets: one panel above the rules (redesign B, #1885) ----
  // The panel: the line Preset in use, then the list and the preset picked side by side (one under the other on a tablet or a phone: ct-board.css). With no presets in the snapshot (an older Conveyor) it says so.
  function presetsPanel() {
    const h = S.ctx.h, el = h('section', 'pre-area'), bk = book(), rec = ctlNow(), left = h('div', 'pre-listbox'), two = h('div', 'pre-two');
    // The panel's own line (what an action here did, with its Undo: say()) is moved above the list; it is the same element on every draw, so its text
    // and Undo stay. With no presets it stays in the panel, under the words. Once above the list it stays there: the draw puts the list in place around it (parts/rules-place.js).
    const note = S.at.has(ID) ? S.at.get(ID).el.querySelector('.rules-note') : null;
    if (!bk) { el.append(h('p', 'board-from', 'This Conveyor gives no presets: update it on the build machine.')); if (note) el.append(note); return el; }
    if (note && !note.parentElement.matches('.pre-listbox')) left.append(note);
    // Also apply to is of the project on screen when it was checked: on another project's view it is dropped.
    if (P.also && P.also.on !== S.d.repo) P.also = null;
    // After a change sent from here, or the Undo of one, the line Last change here says what it was, with its Undo.
    const last = lastRead(), mine = sentOf(S.d.repo);
    if (last && mine !== null && (last.what === mine || last.what === `undid: ${mine}`)) left.append(lastLine('preset-undo'));
    // A file not read says so; no file yet (unread null: presetsmine(), lib/preset.sh; a snapshot an older engine kept: its line) or none saved, a plain line.
    const unread = bk.unread === `${bk.file} cannot be read: there is no such file yet, so only the built-in presets are listed` ? null : bk.unread; if (unread) left.append(h('p', 'warn-note', unread)); else if (list(bk.presets).length && list(bk.presets).every((p) => p && p.builtin)) left.append(h('p', 'board-from pre-none-saved', 'No saved presets yet.'));
    list(bk.skipped).forEach((s) => left.append(h('p', 'board-from', `Skipped in ${s.id || 'a preset'}: ${s.key ? `${s.key}: ` : ''}${s.why}`)));
    left.append(...presetList(rec));
    two.append(left, picked(rec));
    el.append(inUseLine(rec, inForce(rec)), two, onMachine());
    return el;
  }
  // Presets on this machine: each project (this one first), the preset its control record names (Custom rules with none; Not read when the snapshot has no
  // record of it), and Change preset: the preset chosen in its menu (P.to, so a draw keeps the choice), applied as Apply does with no rule skipped, one write and one Undo for that project.
  function onMachine() {
    const h = S.ctx.h, sec = h('section', 'pre-machine'), tbl = h('table', 'pre-table pre-projects'), thead = h('thead'), head = h('tr'), body = h('tbody'), all = ordered();
    ['Project', 'Preset in Force', 'Rule Drift', 'Change Preset'].forEach((t) => head.append(h('th', null, t)));
    thead.append(head); tbl.append(thead, body);
    const only = S.ctx.only();
    (only ? projects().filter(([r]) => r === only) : projects()).forEach(([repo, rec]) => {
      const tr = h('tr'), f = inForce(rec), cur = h('td'), ch = h('td', 'pre-change');
      tr.dataset.repo = repo;
      cur.append(!rec ? h('span', 'board-from', 'Not read') : f ? S.ctx.chip(named(f), 'info') : S.ctx.chip('Custom rules', 'quiet'));
      if (rec && all.length) {
        const id = all.some((p) => p.id === P.to[repo]) ? P.to[repo] : f && f.p ? f.p.id : all[0].id, sel = h('select', 'field board-select');
        sel.dataset.act = `preset-to-${repo}`; sel.setAttribute('aria-label', `The preset for ${repo}`);
        all.forEach((p) => seatOpt(sel, p.id, p.name, p.id === id));
        sel.addEventListener('change', () => {
          P.to[repo] = sel.value;
          const pat = `:btn:preset-change-${repo}`;
          if (fbClearMatch?.(S.d.repo, (k) => k.includes(pat) && window.ACT_FEEDBACK?.stateOf?.(k)?.phase !== 'run')) draw();
        });
        ch.append(sel, ' ', button('Change preset', '', `preset-change-${repo}`, `Apply the preset chosen to ${repo}`, () => {
          const p = byId(P.to[repo] || id);
          return p ? applyTo(p, [], repo, repo === S.d.repo ? `applied ${p.name}` : `applied ${p.name} to ${repo}`) : false;
        }));
      }
      const drift = h('td');
      if (!f) drift.append(h('span', 'board-from', rec ? 'No preset pinned' : 'Not read'));
      else if (f.changed.length) drift.append(S.ctx.chip(`${plural(f.changed.length, 'rule', 'rules')} modified`, 'warn'));
      else drift.append(S.ctx.chip('Matches preset', 'ok'));
      tr.append(h('td', null, repo), cur, drift, ch);
      body.append(tr);
    });
    const scroll = h('div', 'pre-tscroll'); scroll.append(tbl);
    sec.append(h('h5', 'rules-group-name', 'Presets on this machine'), scroll);
    return sec;
  }
  // The line Preset in use: its chip (None with none; one no longer in the list by its id, said so: goneSaid()), what this project has, Put back with rules changed since,
  // and the actions that start from the rules now or from nothing. Overwrite (overwrite(), with a preset of yours) saves the rules now over the one chosen (P.over)
  // as its next version: `preset save <name> --id <id> --version <n>`, no --set, which the host refuses after a save since. A built-in is not in its menu: the host refuses one.
  // Overwrite's box is last, where a phone draws it on a line of its own (ct-board.css), so the keyboard reaches it last too.
  function inUseLine(rec, f) {
    const h = S.ctx.h, b = h('div', 'pre-bar'), repo = S.d.repo, on = !!f;
    b.append(h('span', 'board-label', 'Preset in use'), on ? S.ctx.chip(named(f), 'info') : S.ctx.chip('None', 'quiet'));
    if (on && !f.p) b.append(S.ctx.chip(goneSaid(S.d, f.field.id), 'warn'));
    if (on && f.ready) b.append(S.ctx.chip(`version ${f.ready} is ready`, 'info'));
    b.append(h('span', 'board-from pre-grow', !on ? `${repo} has its own rules. Pick a preset in the list to see what it changes.`
      : f.changed.length ? `${plural(f.changed.length, 'rule', 'rules')} changed since it was applied.` : `${repo} has this preset's rules.`));
    if (on && f.changed.length) b.append(button('Put back the preset', '', 'preset-putback', `Put back every rule of ${named(f)}`, () => putBack(f, f.changed)));
    const pick = h('input'), mine = ordered().filter((p) => !p.builtin); pick.type = 'file'; pick.accept = 'application/json,.json'; pick.hidden = true; pick.dataset.act = 'preset-import-file';
    const impBtn = button('Import', 'btn-quiet', 'preset-import', 'Import a preset from a file', () => pick.click());
    impBtn.dataset.focus = `rules:${repo}:preset-import`;
    const expCur = button('Export these rules', 'btn-quiet', 'preset-export-rules', null, () => exportIt(null, 'the current rules', expCur));
    expCur.dataset.focus = `rules:${repo}:preset-export:current`;
    pick.addEventListener('change', () => { if (pick.files && pick.files[0]) importIt(pick.files[0], impBtn); });
    b.append(button('Save as new preset', 'btn-quiet', 'preset-save-rules', null, () => openEdit({ set: rulesNow(rec), name: 'New preset' }, { copy: true, name: 'New preset' })),
      expCur, impBtn,
      button('New preset', 'btn-quiet', 'preset-new', 'Make a new preset', () => openEdit(null)), ...(mine.length ? [overwrite(mine, repo)] : []), pick);
    return b;
  }
  function overwrite(mine, repo) {
    const h = S.ctx.h, box = h('span', 'pre-over'), sel = h('select', 'field board-select'), p = mine.find((x) => x.id === P.over) || null;
    sel.dataset.act = 'preset-over-pick'; sel.setAttribute('aria-label', `The preset of yours to overwrite with ${repo}'s rules`); sel.addEventListener('change', () => { fbClearMatch?.(repo, (k) => k.includes(':btn:preset-overwrite')); P.over = sel.value || null; draw(); });
    [{ id: '', name: 'Choose a preset of yours' }, ...mine].forEach((x) => seatOpt(sel, x.id, x.name, x.id === (p ? p.id : '')));
    const b = guarded(`preset-over:${p ? p.id : ''}`, 'final', 'Overwrite', p ? `Click again to replace the rules of ${p.name} with ${repo}'s rules` : '', 'preset-overwrite', p ? `Save ${repo}'s rules over ${p.name}` : 'Choose a preset of yours first',
      () => { const what = `saved ${repo}'s rules over ${p.name} as version ${p.version + 1}`; return run([['preset', ['save', p.name, '--id', p.id, '--version', String(p.version)], () => { sent(what, repo); }]], what, null, null); });  // kept as sent once saved, for the project it was sent from
    b.disabled = !p; box.append(sel, b); return box; }
  // The list: the built-ins in the snapshot's order, then yours by name. Find matches the name and what it does, in any case.
  const SHOW = [['all', 'All', () => true], ['built', 'Built-in', (p) => !!p.builtin], ['saved', 'Saved', (p) => !p.builtin]];
  function ordered() {
    const all = presets();
    return all.filter((p) => p.builtin).concat(all.filter((p) => !p.builtin).sort((a, b) => String(a.name).localeCompare(String(b.name))));
  }
  const kindOf = (p) => (p.builtin ? 'Built-in' : 'Saved');
  const countChip = (rec, p) => { const n = diff(rec, p).changes.length; return n ? S.ctx.chip(plural(n, 'change', 'changes'), 'info') : S.ctx.chip('Same as now', 'ok'); };
  // A card's summary chips: what the preset sets of these rules, in this order, the first 4 that it sets. A value
  // that says nothing at a glance (no card limit, a dollar limit Off, the pack's setting) gives no chip.
  const HIGHLIGHT = [['cap', (v) => (typeof v === 'number' ? plural(v, 'card', 'cards') : null)], ['start', (v) => (v === 'held' || v === 'queue' ? `Start: ${fmt('start', v)}` : null)],
    ['landAs', (v) => (v === 'pr' ? 'Target: PR' : v === 'main' ? 'Target: Main' : null)], ['cardusd', (v) => (typeof v === 'number' && v > 0 ? `${usd(v)}/card` : null)], ['issueusd', (v) => (typeof v === 'number' && v > 0 ? `${usd(v)}/issue` : null)],
    ['push', (v) => (typeof v === 'boolean' ? `Auto-push ${v ? 'on' : 'off'}` : null)], ['testskip', (v) => (v === true ? 'No Test step' : null)], ['split', (v) => (v === 'on' || v === 'shadow' ? `Split: ${fmt('split', v)}` : null)]];
  const highlights = (set) => HIGHLIGHT.map(([k, said]) => said(at(set, k))).filter(Boolean).slice(0, 4);
  function presetList(rec) {
    const h = S.ctx.h, all = ordered(), tools = h('div', 'pre-tools'), find = h('input', 'field pre-find'), count = h('span', 'board-from pre-count');
    find.type = 'search'; find.placeholder = 'Find a preset'; find.value = P.q; find.dataset.act = 'preset-find'; find.setAttribute('aria-label', 'Find a preset');
    tools.append(find, seg('Show the presets', ...SHOW.map(([k, w, of]) => choice(`${w} (${all.filter(of).length})`, `preset-show-${k}`, `Show ${w === 'All' ? 'all presets' : `the ${w} presets`}`, P.f === k, () => { P.f = k; draw(); }))), count);
    const cards = h('div', 'pre-cards'), f = inForce(rec), inUse = f ? f.field.id : null, empty = (text) => h('p', 'board-from pre-empty', text);
    // As Find is typed in, the panel is drawn again in place (parts/rules-place.js): the field keeps its focus and its
    // caret. Not this draw's list, which a later draw leaves off the page.
    const fill = () => {
      const q = P.q.trim().toLowerCase(), of = (SHOW.find(([k]) => k === P.f) || SHOW[0])[2];
      const shown = all.filter(of).filter((p) => !q || `${p.name} ${p.what || ''}`.toLowerCase().includes(q));
      cards.replaceChildren(...shown.map((p) => presetCard(rec, p, p.id === inUse)));
      if (!all.length) cards.append(empty('No presets yet.'));
      else if (!shown.length) cards.append(empty('No preset has these words. Clear Find, or pick All.'));
      count.textContent = `${shown.length} of ${all.length}`;
    };
    find.addEventListener('input', () => { P.q = find.value; draw(ID, false); relength(ID); }); fill();  // only Presets' rows change; views false skips paintViews()
    const scroll = h('div', 'pre-tscroll'); scroll.append(cards); return [tools, scroll];
  }
  // One preset of the list, as a card: its name (the button that picks it, as does a press anywhere on the card), its
  // kind, Active when in use here, what it does in full, summary chips, changes against now, and who uses it.
  function presetCard(rec, p, active) {
    const h = S.ctx.h, card = h('div', 'pre-card'), on = P.id === p.id, u = usedBy(p.id), head = h('div', 'pre-chead'), hl = h('div', 'pre-hl'), foot = h('div', 'pre-cfoot');
    const pick = () => {
      if (P.id === p.id && !P.edit) return retryPreset();
      if (HOSTDIFF.kept === UNREAD) HOSTDIFF.key = null;
      P.id = p.id; P.skip.clear(); P.also = null; P.edit = null; P.skipped = null; draw();
    };
    const b = button(p.name, 'pre-pick', `preset-pick-${p.id}`, `Pick ${p.name}`, (e) => { e.stopPropagation(); pick(); });
    b.setAttribute('aria-pressed', String(on)); card.dataset.preset = p.id; card.dataset.on = String(on); card.addEventListener('click', pick);
    head.append(b, S.ctx.chip(`v${p.version}`, 'quiet'), S.ctx.chip(kindOf(p), p.builtin ? 'info' : 'quiet'));
    if (active) head.append(S.ctx.chip('Active here', 'ok'));
    head.append(countChip(rec, p));
    if (!p.builtin) head.append(deleteBtn(p, 'card'));
    for (const key of ANYSEAT) {
      const seat = at(p.set, key);
      if (seat?.model) {
        const chip = S.ctx.chip(S.ctx.modelName(seat.model), 'quiet');
        chip.title = `${nameOf(key)} · ${seatSaid(seat)}`;
        if (seat.cli) chip.classList.add(`cli-${seat.cli}`);
        hl.append(chip);
      }
    }
    hl.append(...highlights(p.set).map((t) => S.ctx.chip(t, 'quiet')));
    const used = h('span', u.length ? 'pre-used' : 'board-from pre-used', usedText(u, S.ctx.only())); used.title = `Used by ${used.textContent}`;
    foot.append(hl, h('span', 'board-label', 'Used by'), used);
    card.append(head, window.DASH_APP.text.fill(h('p', 'pre-sum'), p.what || '', null, new Set(), 'notes'), foot);
    return card;
  }
  // The right side: the editor while one is open, the preset picked, or what to do with none picked.
  function picked(rec) {
    const h = S.ctx.h, el = h('div', 'pre-detail'), p = P.id ? byId(P.id) : null;
    el.dataset.empty = String(!p && !P.edit);
    if (P.edit) { el.append(...editor()); return el; }
    if (!p) {
      el.append(h('h3', 'pre-title', 'No preset picked'), h('p', 'pre-what', 'Pick a preset in the list. This side then shows each rule it changes, as now → with the preset, and Apply, Edit and Export.'),
        h('p', 'board-from', 'Nothing changes until you press Apply.'));
      return el;
    }
    const d = diff(rec, p, P.skip, true), on = d.changes.filter((x) => !x.kept && !P.skip.has(x.key)), top = h('div', 'pre-dhead');
    el.dataset.preset = p.id;
    top.append(h('h3', 'pre-title', p.name), h('span', 'board-from', kindOf(p)), countChip(rec, p), button('Close', 'btn-quiet pre-close', 'preset-close', `Close ${p.name}`, () => { P.id = null; P.skip.clear(); draw(); }));
    const out = RULES.length - flat(p.set).filter(([k]) => RULE.has(k)).length, n = d.same.length;
    el.append(top, window.DASH_APP.text.fill(h('p', 'pre-what'), p.what || '', null, new Set(), 'notes'), diffTable(d),
      h('p', 'board-from', `${plural(n, 'rule', 'rules')} of the preset already ${n === 1 ? 'has' : 'have'} its value. ${plural(out, 'rule', 'rules')} not in the preset ${out === 1 ? 'stays as it is' : 'stay as they are'}.`));
    // What the Test step will do after it: with teststep solo, the overlap note while Cards at once is above 1. The test
    // before a push is said only while Test before a push is On after it (not a row cleared, nor the pack's setting).
    const after = (k) => { const x = on.find((y) => y.key === k); return x ? x.after : at(rec, k); };
    const solo = "After this, a card has no Test step, but the fix card of a red main keeps its own. A card lands on its session's own test runs";
    if (after('teststep') === 'solo') el.append(h('p', 'rules-would', after('cap') === 1 ? `${solo}${after('pushCheck') === true ? ', and changed, failed, and (for cards without an issue left to the push) linked test files run on main before a push.' : '.'}` : `After this, ${OVERLAP}`));
    el.append(applyActs(p, on.length, d), usedLine(p));
    return el;
  }
  // The rules the preset changes here, in the editor's groups: Apply (a box: cleared, the rule is skipped), the rule,
  // its value now, an arrow, and its value with the preset (and, when Apply keeps it as it is, why).
  function diffTable(d) {
    const h = S.ctx.h;
    if (!d.changes.length) { const r = h('p', 'pre-none'); r.append(S.ctx.chip('Same as now', 'ok'), ' ', h('span', 'board-from', 'This project already has every value of the preset.')); return r; }
    const tbl = h('table', 'pre-table pre-diff'), thead = h('thead'), head = h('tr'), body = h('tbody');
    ['Apply', 'Rule', 'Now', '', 'With the preset'].forEach((t) => head.append(h('th', null, t)));
    thead.append(head); tbl.append(thead, body);
    // A heading row: a group's (pre-group) or a part's in it (pre-group pre-part).
    const title = (t, cls) => { const gr = h('tr', cls), th = h('th', null, t); th.colSpan = 5; gr.append(th); return gr; };
    const byKey = new Map(d.changes.map((x) => [x.key, x])), other = d.changes.filter((x) => !RULE.has(x.key));
    SETS.forEach(([g, gname]) => {
      const rows = byPart(g, d.changes.map((x) => x.key), (k) => diffRow(byKey.get(k)), (t) => title(t, 'pre-group pre-part'));
      if (rows.length) body.append(title(gname, 'pre-group'), ...rows);
    });
    if (other.length) body.append(title('Other rules', 'pre-group'), ...other.map(diffRow));
    function diffRow(x) {
      const tr = h('tr'), td = (cls, ...kids) => { const c = h('td', cls); c.append(...kids); tr.append(c); }, box = h('input');
      tr.dataset.rule = x.key; tr.dataset.skip = String(!!x.kept || P.skip.has(x.key));
      box.type = 'checkbox'; box.checked = !x.kept && !P.skip.has(x.key); box.disabled = !!x.kept; box.dataset.act = `preset-row-${x.key}`;
      box.setAttribute('aria-label', `Apply ${nameOf(x.key)}`);
      box.addEventListener('change', () => { if (box.checked) P.skip.delete(x.key); else P.skip.add(x.key); draw(); });
      const hit = h('label', 'pre-hit'); hit.append(box);
      td('pre-check', hit); td('pre-rule', h('strong', null, nameOf(x.key))); td('pre-now', fmt(x.key, x.now)); td('pre-arrow', '→');
      const drops = list(x.removed).map((r) => `Card ${r.lane}: ${r.kinds.map((k) => nameIn(LANE_KINDS, k)).join(', ')}`);
      td('pre-after', h('strong', null, fmt(x.key, x.after)), ...(x.kept ? [' ', S.ctx.chip(x.kept, 'warn')] : []),
        ...(x.kept ? [] : drops.flatMap((d) => [' ', S.ctx.chip(`removes ${d}`, 'warn')])));
      return tr;
    }
    const scroll = h('div', 'pre-scroll'); scroll.append(tbl);
    return scroll;
  }
  // Apply, Also apply to, Edit (yours) or Duplicate to edit (a built-in), Export and Copy the command. Every rule of the
  // preset cleared counts, not only those that change here: a row cleared on another project's view, or one the same
  // here since, is skipped in each project Apply writes (all); a suite machine change the preview d keeps (hostKept),
  // here alone (skips): each other project's apply asks its own host.
  function applyActs(p, n, d) {
    const h = S.ctx.h, acts = h('div', 'pre-acts'), repo = S.d.repo, others = projects().slice(1).filter(([, rec]) => rec).map(([r]) => r), keys = flat(p.set).map(([k]) => k);
    const all = keys.filter((k) => P.skip.has(k)), skips = keys.filter((k) => all.includes(k) || (k === 'suiteMachine' && d.changes.some((x) => x.key === k && x.kept))), cmd = `conveyor.sh preset apply ${applyArgs(p, skips).slice(1).join(' ')}`;
    const apply = button(n ? `Apply ${plural(n, 'change', 'changes')} to ${repo}` : `Set ${p.name} as the preset in use`, 'btn-primary', 'preset-apply', `Apply ${p.name} to ${repo}`, () => applyAll(p, skips, all, n));
    apply.disabled = d.changes.some((x) => x.key === 'suiteMachine' && x.kept === ASKING);
    acts.append(apply);
    // A box checked while other projects were named is dropped once they change: Apply writes only those it named.
    if (P.also && !same(P.also.to, others)) P.also = null;
    if (others.length) {
      const l = h('label', 'pre-also'), cb = h('input');
      cb.type = 'checkbox'; cb.checked = !!P.also && P.also.on === repo; cb.dataset.act = 'preset-also'; cb.setAttribute('aria-label', `Also apply ${p.name} to ${others.join(', ')}`);
      cb.addEventListener('change', () => { P.also = cb.checked ? { on: repo, to: others } : null; });
      l.append(cb, h('span', null, `Also apply to ${others.join(', ')}`));
      acts.append(l);
    }
    const expBtn = button('Export', 'btn-quiet', `preset-export-${p.id}`, `Export ${p.name}`, () => exportIt(p.id, p.name, expBtn));
    expBtn.dataset.focus = `rules:${repo}:preset-export:${p.id}`;
    acts.append(...(p.builtin ? [button('Duplicate to edit', '', `preset-duplicate-${p.id}`, `Duplicate ${p.name} to edit it`, () => openEdit(p, { copy: true, from: p.id }))]
      : [button('Edit', '', `preset-edit-${p.id}`, `Edit ${p.name}`, () => openEdit(p)), deleteBtn(p, 'side')]),
    expBtn,
    button('Copy the command', 'btn-quiet', 'preset-copy', 'Copy the preset apply command', () => {
      if (navigator.clipboard && navigator.clipboard.writeText) navigator.clipboard.writeText(cmd).catch(() => {});
      say(`The command: ${cmd}`);
    }));
    return acts;
  }
  // Used by: the projects on this machine that have the preset applied.
  function usedLine(p) {
    const h = S.ctx.h, r = h('p', 'pre-usedby'), u = usedBy(p.id);
    r.append(h('span', 'board-label', 'Used by'), ' ', u.length ? h('span', null, usedText(u, S.ctx.only())) : h('span', 'board-from', 'no project on this machine'));
    return r;
  }
  // The other projects first (Also apply to, with all), each its own write and Undo, then this one (skips), whose Undo the
  // line shows: the project on screen at the press, so one picked while the others' writes are out is not written to.
  function applyAll(p, skips, all, n) {
    // Only the projects named when the box was checked, and only on the project on screen then: a box checked on
    // another project's view writes nothing.
    const here = S.d.repo, to = P.also && P.also.on === here ? P.also.to : [];
    const repos = projects().slice(1).filter(([r, rec]) => rec && r !== here && to.includes(r)).map(([r]) => r);
    const liveApply = repos.length ? document.querySelector(`#panel-${ID} button[data-act="preset-apply"]`) : null;
    const batch = repos.length && fbStart ? fbStart(here, ID, liveApply) : null;
    const stepFb = batch ? { ...batch, ok: () => draw() } : undefined;
    let chain = Promise.resolve(true);
    repos.forEach((r) => { chain = chain.then((ok) => (ok ? applyTo(p, all, r, `applied ${p.name} to ${r}`, stepFb) : false)); });
    return chain.then((ok) => {
      if (!ok) {
        if (batch && window.ACT_FEEDBACK?.stateOf?.(batch.key)?.phase === 'run') window.ACT_FEEDBACK.clear(batch.key);
        return false;
      }
      P.also = null; P.skip.clear();
      return applyTo(p, skips, here, `applied ${p.name} (${plural(n, 'rule', 'rules')})`, batch || undefined);
    });
  }

  // ---- the editor ----
  // A rule's choices, as the Rules tab's, with the value <cur> set when it is another; Combined run is due a UTC time too.
  function editChoices(k, name, kind, cur, inP, put) {
    const all = typeof cur === 'number' && !kind.some(([v]) => same(v, cur)) ? kind.concat([[cur, fmt(k, cur)]]) : kind;
    const sorted = all.slice().sort((a, b) => (a[0] === null ? -1 : b[0] === null ? 1 : typeof a[0] === 'number' && typeof b[0] === 'number' ? a[0] - b[0] : 0));
    const out = [seg(name, ...sorted.map(([v, w, was = w]) => choice(w, `preset-set-${k}-${was}`, `${name}: ${w}`, inP && same(cur, v), () => put(v))))];
    if (SH.RULE_MAX[k]) out.unshift(SH.ruleNumber(k, name, typeof cur === 'number' ? cur : null, put));
    if (k !== 'pushbatchwhen') return out;
    return out.concat([window.DASH_APP.batchTime(cur, 'preset-set-pushbatchwhen-at', name, put)]);
  }
  // A number the Rules tab steps (Cards at once, Test files at once), from <cur> or the kind's from, and its Off.
  function editStepper(k, name, kind, cur, inP, put) {
    const [lo, hi] = kind.step, v = typeof cur === 'number' ? cur : null, from = v === null ? kind.from : v;
    const shown = !inP ? String(from) : v !== null ? String(v) : fmt(k, null);
    const out = [stepper(name, shown, () => put(Math.max(lo, from - 1)), () => put(Math.min(hi, from + 1)), from > lo, from < hi)];
    return kind.off ? out.concat([seg(name, choice(kind.off, `preset-set-${k}-${kind.off}`, `${name}: ${kind.off}`, inP && cur === null, () => put(null)))]) : out;
  }
  // A seat (k: model, reviewer, judge, tests, fix or testFix) with the Rules row's choices: a CLI the build machine has
  // installed that can run that seat (its modelSettings clis; the Tests seat takes the reviewer's, a fix seat the builder's), a
  // model of that CLI's list with the pack's models for it after them, or Other… typed in (a field alone for a CLI with
  // neither list), and an effort of those that CLI takes there. Default leaves the seat at
  // the seed's (null); a fix seat with Default can name a model alone. v: {cli, model, effort}, {model, effort}, or null. A model typed in is kept as it is typed (no redraw), so Save (P.mark) knows it at once.
  const SEATOF = { model: 'builder', reviewer: 'reviewer', judge: 'judge', tests: 'reviewer', fix: 'builder', testFix: 'builder' };
  const obj = (x) => (x && typeof x === 'object' ? x : null);
  // What the seat k offers with v picked: {clis, cur, of: the CLI picked as installed, listed: its models, alone, typed};
  // null when the build machine names no models. alone: a fix seat with no CLI, which names a model alone.
  function seatOffer(ms, k, v, other) {
    const s = ms[SEATOF[k]] || ms.reviewer, clis = obj(s && s.clis);
    if (!clis) return null;
    const o = obj(v) || {}, cur = { cli: o.cli || '', model: o.model || '', effort: o.effort || null }, of = cur.cli ? obj(clis[cur.cli]) : null;
    const alone = FIXSEATS.includes(k) && !cur.cli;
    const listed = alone
      ? Array.from(new Set(Object.values(obj(s.models) || {}).flatMap((x) => list(x)).filter((m) => typeof m === 'string' && m)))
      : window.CT_SHELL.roleModels(s, cur.cli, of || {}); // Keep catalogue models for a saved CLI that is no longer installed.
    return { clis, cur, of, listed, alone, typed: !!of && (!listed.length || other || (cur.model !== '' && !listed.includes(cur.model))) };
  }
  const seatSel = (k, name, part) => { const x = S.ctx.h('select', 'field board-select'); x.dataset.act = `preset-seat-${k}-${part}`; x.setAttribute('aria-label', `${name} ${part}`); return x; };
  const seatOpt = (x, value, text, on) => { const o = S.ctx.h('option', null, text); o.value = value; o.selected = on; x.append(o); };
  function editSeat(k, name, v, put) {
    const f = seatOffer(obj(S.d.modelSettings) || {}, k, v, P.edit.other.has(k));
    if (!f) return [S.ctx.h('span', 'board-from', 'The build machine names no models yet.')];
    const { clis, cur, of } = f, cli = seatSel(k, name, 'cli');
    seatOpt(cli, '', 'Default', !cur.cli);
    Object.keys(clis).forEach((c) => seatOpt(cli, c, c, c === cur.cli));
    if (cur.cli && !of) seatOpt(cli, cur.cli, `${cur.cli} (not installed)`, true);
    cli.addEventListener('change', () => { P.edit.other.delete(k); put(cli.value ? { cli: cli.value, model: '', effort: null } : null); });
    return [cli, ...seatModel(k, name, f, put), seatEffort(k, name, f, put)];
  }
  // The model menu of a seat (none for a CLI with no list: its field alone; a find field for over 50, parts/rules-modelfind.js), and the field of a model typed in. A fix
  // seat with no CLI (alone) picks Default model (the card's builder: null) or a model alone ({model, effort}).
  function seatModel(k, name, { cur, of, listed, alone, typed }, put) {
    const out = [], typeIn = (x) => { P.edit.set[k] = { ...cur, model: x.trim() }; P.edit.on.add(k); P.mark(); };
    if (of && SH.findsModel(listed)) return [SH.modelFind({ cli: cur.cli, listed, value: cur.model, act: `preset-seat-${k}-model`, label: `${name} model`, pick: (m) => { P.edit.other.delete(k); put({ ...cur, model: m }); }, type: typeIn })];
    if (!of || listed.length) {
      const model = seatSel(k, name, 'model');
      if (!cur.cli) seatOpt(model, '', 'Default model', !cur.model);
      if (cur.cli || alone) {
        if (cur.cli) seatOpt(model, '', 'Pick a model', !typed && cur.model === '');
        listed.forEach((m) => seatOpt(model, m, m, !typed && m === cur.model));
        if (of) seatOpt(model, OTHER, 'Other…', typed);
        else if (cur.model && !(alone && listed.includes(cur.model))) seatOpt(model, cur.model, `${cur.model} (not listed)`, true);
      }
      model.disabled = !cur.cli && !alone;
      const pick = (m) => (!alone ? { ...cur, model: m } : !m ? null : cur.effort ? { model: m, effort: cur.effort } : { model: m });
      model.addEventListener('change', () => { if (model.value === OTHER) P.edit.other.add(k); else P.edit.other.delete(k); put(pick(model.value === OTHER ? '' : model.value)); }); out.push(model);
    }
    if (typed) {
      const t = S.ctx.h('input', 'field rules-field');
      t.type = 'text'; t.value = cur.model; t.placeholder = `a ${cur.cli} model`; t.dataset.act = `preset-seat-${k}-typed`; t.setAttribute('aria-label', `${name} model, typed in`);
      t.addEventListener('input', () => typeIn(t.value));
      out.push(t);
    }
    return out;
  }
  // The effort menu of a seat: the efforts its CLI takes there, and the seat's own when they lack it (a fix seat of a model alone lists none).
  function seatEffort(k, name, { cur, of }, put) {
    const eff = seatSel(k, name, 'effort'), all = list(of && of.efforts);
    seatOpt(eff, '', 'Default effort', !cur.effort);
    all.concat(cur.effort && !all.includes(cur.effort) ? [cur.effort] : []).forEach((x) => seatOpt(eff, x, x, x === cur.effort));
    eff.disabled = !cur.cli || !all.length;
    eff.addEventListener('change', () => put({ ...cur, model: (obj(P.edit.set[k]) || cur).model || cur.model, effort: eff.value || null }));
    return eff;
  }
  // The Cards at once of the editor's lanes: the preset's, else the project's (CAP0 for Off). The editor shows that many
  // lanes; a save keeps no more when the preset holds a cap (setNow), as Apply refuses more lanes than it, else all.
  const editCap = (e) => { const cap = e.on.has('cap') ? e.set.cap : at(ctlNow(), 'cap'); return Number.isInteger(cap) && cap >= 1 ? cap : CAP0; };
  // Lanes: lanesCtl (parts/rules-lanes.js) for editCap, on the preset's lanes (else the project's, none past editCap) and its
  // lane that lends; a change goes in the preset, the tray's kind in the draft: none out of it (a lane div the off pass misses).
  function editLanes(k, cur, inP, put) {
    const e = P.edit, c = ctlNow(), lend = e.on.has('laneLend') ? e.set.laneLend : at(c, 'laneLend');
    if (!inP) e.laneHeld = null; return [lanesCtl({ lanes: inP ? list(cur) : list(at(c, k)).slice(0, editCap(e)), laneLend: lend === true }, editCap(e), put, e)];
  }
  // The rows whose control is the Rules tab's own, by kind: (k, name, the draft e, inP, put) => the elements. A dollar
  // limit set or a label added is always taken (true), so its field empties. The suite machine's (presetMachine,
  // parts/rules-suite.js) keeps an ssh box's fields as typed, with no redraw, and Save waits for them (P.mark).
  const OWN = {
    lanes: (k, name, e, inP, put) => editLanes(k, e.set[k], inP, put),
    machine: (k, name, e, inP, put) => presetMachine(name, e.set[k], inP, ctlNow(), put, (v) => { e.set[k] = v; P.mark(); }),
    // An account a project's host file does not list stays shown, and Apply keeps the project's own then (the preview says so).
    account: (k, name, e, inP, put) => [SH.accountCtl(name, `preset-set-${k}`, inP ? e.set[k] : null, SH.ACCOUNT_DFLT[k], put)],
    usd: (k, name, e, inP, put) => usdCtl(k, inP && typeof e.set[k] === 'number' ? e.set[k] : null, k, (n) => { put(n); return true; }, e.usd),
    labels: (k, name, e, inP, put) => {
      const now = list(inP ? e.set[k] : at(ctlNow(), k));
      return SH.neverCtl(S.d, now, e, 'preset-areas', (a) => { put(now.concat(now.includes(a) ? [] : [a])); return true; }, (a) => put(now.filter((x) => x !== a)));
    },
  };
  function editRow(k) {
    const h = S.ctx.h, e = P.edit, [, name, rawWhat, , kind] = RULE.get(k), what = typeof rawWhat === 'function' ? rawWhat() : rawWhat, inP = e.on.has(k), r = h('div', `rules-row${inP ? '' : ' pre-row-off'}`), box = h('div', 'rules-ctl');
    r.dataset.rule = k;
    // A batch rule's words name the Batch card size in force: the draft's when it is in the preset, else the project's.
    const said = typeof what === 'function' ? what(SH.batchSize({ batchsize: e.on.has('batchsize') ? e.set.batchsize : at(ctlNow(), 'batchsize') })) : what;
    const key = window.DASH_APP.ruleKey(S.ctx, `preset:${k}`, h('span', 'board-label', name), said);
    const lab = h('label', 'pre-inset'), cb = h('input');
    cb.type = 'checkbox'; cb.checked = inP; cb.dataset.act = `preset-in-${k}`; cb.setAttribute('aria-label', `${name} in the preset`);
    // Put in, a rule takes the project's value shown: Lanes only the lanes the editor shows (editLanes), none past its cap.
    cb.addEventListener('change', () => { if (cb.checked) { e.on.add(k); if (!(k in e.set)) e.set[k] = k === 'lanes' ? list(at(ctlNow(), k)).slice(0, editCap(e)) : at(ctlNow(), k); } else e.on.delete(k); draw(); });
    lab.append(cb, ' In preset'); box.append(lab);
    const put = (v) => { if (e.on.has(k)) { e.set[k] = v; draw(); } };  // only In preset puts a rule in
    if (Array.isArray(kind)) box.append(...editChoices(k, name, kind, e.set[k], inP, put));
    else if (kind && kind.step) box.append(...editStepper(k, name, kind, e.set[k], inP, put));
    else if (kind === 'seat') box.append(...editSeat(k, name, inP ? e.set[k] : null, put));
    else if (kind === 'levels') {
      // Each choice turns its level on or off; the list keeps the choices' order.
      const opts = ['P0', 'P1', 'P2', 'P3'].map((x) => [x, x]), lv = list(e.set[k]);
      box.append(seg(name, ...opts.map(([x, w]) => choice(w, `preset-set-${k}-${x}`, `${name}: ${w}`, inP && lv.includes(x),
        () => put(opts.map(([y]) => y).filter((y) => (y === x) !== lv.includes(y)))))));
    } else if (OWN[kind]) box.append(...OWN[kind](k, name, e, inP, put));
    else {
      const t = h('input', 'field'); t.value = list(e.set[k]).join(' '); t.placeholder = 'kinds, one space apart'; t.dataset.act = `preset-set-${k}`;
      t.setAttribute('aria-label', name); t.addEventListener('change', () => put(t.value.split(/\s+/).filter(Boolean))); box.append(t);
    }
    if (!inP) box.querySelectorAll('button, select, input, textarea').forEach((x) => { x.disabled = x !== cb; });
    if (!inP) box.append(h('span', 'board-from', k === 'model' ? "left as the project has it. A project whose machine lacks a seat's CLI keeps its own seat, and the preview says so." : 'left as the project has it'));
    r.append(key, box);
    return r;
  }
  // "<n> of <all> <what>": how many of the rules ks has(k) holds, as the editor's group heads and the setup's steps
  // (rules-setup.js) say it.
  const countOf = (ks, has, what) => `${ks.filter(has).length} of ${ks.length} ${what}`;
  // An editor group's head: its name, a button that closes or opens its rows (e.shut: the groups closed), and how many of its rules ks are in the preset.
  function groupHead(e, g, gname, ks, shut) {
    const h = S.ctx.h, hd = h('div', 'rules-group-head'), t = h('button', 'rules-group-toggle'), name = h('h5', 'rules-group-name');
    // The caret, open or closed, as the Issues list's groups draw it (parts/rules-produce.js).
    t.append(h('span', 'rules-caret', shut ? '▸' : '▾'), gname);
    t.type = 'button'; t.dataset.act = `preset-group-${g}`; t.setAttribute('aria-expanded', String(!shut));
    t.addEventListener('click', () => { e.shut = e.shut || new Set(); if (shut) e.shut.delete(g); else e.shut.add(g); draw(); });
    name.append(t); hd.append(name, h('span', 'rules-group-count', countOf(ks, (k) => e.on.has(k), 'in preset')));
    return hd;
  }
  // The editor's lines above its rows: where the draft is from, the form, what an import skipped and the settings kept with no row.
  function editNotes(e, src, used, form) {
    const h = S.ctx.h, out = [h('p', 'board-from pre-source', [e.id ? null : 'not saved yet', src ? `copy of ${src.name}` : null, e.version ? `version ${e.version}` : null, used.length ? `used by ${usedText(used, S.ctx.only())}` : null].filter(Boolean).join(' · ')), form];
    if (P.skipped && P.skipped.length) out.push(h('p', 'warn-note', `Skipped in the file: ${P.skipped.map((s) => `${s.key}: ${s.why}`).join('; ')}`));
    out.push(h('p', 'rules-hint', 'Each rule is in the preset or not. A rule that is not in the preset stays as the project has it.'));
    const kept = flat(e.keep).map(([k]) => k);
    if (kept.length) out.push(h('p', 'rules-hint pre-kept', `Also in the preset, with no row here: ${kept.join(', ')}. A save keeps them as they are.`));
    return out;
  }
  // The editor, on the right side of Presets in place of the preset picked (P.edit set).
  function editor() {
    const h = S.ctx.h, e = P.edit, src = e.from ? byId(e.from) : null, used = e.id ? usedBy(e.id) : [], main = [], top = h('div', 'pre-dhead');
    top.append(h('h3', 'pre-title', `${e.id ? 'Edit preset' : 'New preset'}: ${e.name || 'no name'}`), ...(e.id ? [deleteBtn({ id: e.id, name: e.name }, 'edit')] : []));
    main.push(top);
    const form = h('div', 'pre-form'), field = (label, v, act, fn) => { const l = h('label'), i = h('input', 'field'); i.value = v; i.dataset.act = act; i.setAttribute('aria-label', label);
      i.addEventListener('input', () => fn(i.value)); l.append(h('span', 'board-label', label), i); return l; };
    form.append(field('Name', e.name, 'preset-name', (v) => { e.name = v; P.mark(); }), field('What it is for', e.what, 'preset-what', (v) => { e.what = v; }));
    main.push(...editNotes(e, src, used, form));
    SETS.forEach(([g, gname]) => {
      const ks = RULES.map(([k]) => k).filter((k) => groupOf(k) === g), grp = h('section', 'rules-group'), shut = e.shut && e.shut.has(g);
      if (ks.length) { grp.dataset.set = g; grp.append(groupHead(e, g, gname, ks, shut), ...(shut ? [] : byPart(g, ks, editRow, (t) => h('h6', 'rules-group-name', t)))); main.push(grp); }
    });
    // The set at the press counts a model typed since the last draw, and, with a cap in the preset, the lanes the editor shows (editCap); a save names the version opened, so a stale draft is refused.
    const setNow = () => withUnshown(toSet(Array.from(e.on).filter((k) => RULE.has(k)).map((k) => [k, e.set[k] === undefined ? null
      : k === 'lanes' && Array.isArray(e.set[k]) && e.on.has('cap') ? e.set[k].slice(0, editCap(e)) : e.set[k]])), e.keep);
    const save = (asNew, what = `saved the preset ${e.name.trim()}`, repo = S.d.repo) => run([['preset', ['save', e.name.trim(), '--what', e.what.trim(), '--from', e.from || '', '--set', JSON.stringify(setNow())]
      .concat(e.id && !asNew ? ['--id', e.id, '--version', String(e.version)] : []), () => { sent(what, repo); }]], what, () => { P.edit = null; P.skipped = null; }, null);
    const acts = h('div', 'rules-ctl'), saves = [];
    // Save is on with a name, each seat in the preset with a CLI has its model, and an ssh suite machine has a target
    // the host takes: set as it is typed, with no redraw. A draw puts its Save buttons and hint on the page (parts/rules-place.js), and the mark is the last draw's.
    const hint = h('span', 'board-from pre-savehint'), count = h('span', 'board-from pre-changed');
    // Of yours, the rules changed against the version opened: one put in or taken out of the preset, or set to
    // another value. A seat's model typed in counts at once, as Save's mark does.
    const changed = () => { const was = e.was || {};
      return Array.from(new Set(Object.keys(was).concat(Array.from(e.on)))).filter((k) => !(k in was) || !e.on.has(k) || !alike(was[k], e.set[k] === undefined ? null : e.set[k])).length; };
    P.mark = () => {
      const seat = ANYSEAT.find((k) => e.on.has(k) && e.set[k] && typeof e.set[k] === 'object' && !String(e.set[k].model || '').trim());
      const box = presetMachineBad(e.on.has('suiteMachine') ? e.set.suiteMachine : null);
      saves.forEach((b) => { b.disabled = !e.name.trim() || !!seat || !!box; });
      hint.textContent = !e.name.trim() ? 'Give the preset a name.' : seat ? `Pick the ${nameOf(seat)}'s model.` : box || '';
      if (e.was) { const n = changed(); count.textContent = n ? `${plural(n, 'rule', 'rules')} changed` : 'No rules changed'; }
    };
    saves.push(button(e.id ? `Save as version ${e.version + 1}` : 'Save', 'btn-primary', 'preset-save', e.id ? `Save the preset as version ${e.version + 1}` : 'Save the preset', () => save(false)));
    if (e.id) saves.push(button('Save as new preset', '', 'preset-save-copy', 'Save as new preset', () => save(true)));
    acts.append(...(e.was ? [count] : []), ...saves, hint);
    P.mark();
    acts.append(button('Discard changes', 'btn-quiet', 'preset-discard', 'Discard the changes and close the editor', () => { P.edit = null; P.skipped = null; draw(); }));
    main.push(acts, h('p', 'rules-would', `A save changes no project.${used.length ? ` ${used.join(' and ')} then show "version ${e.version + 1} is ready".` : ''}`), ...editFoot(e, used, setNow));
    return main;
  }
  // The editor's foot: the projects that use the preset, and the preset file to copy.
  function editFoot(e, used, setNow) {
    const h = S.ctx.h, ub = h('p', 'pre-usedby');
    ub.append(h('span', 'board-label', 'Used by'), ' ', used.length ? h('span', null, used.join(', ')) : h('span', 'board-from', 'no project'));
    // No raw JSON block: the file holds the rules above, and Copy gives it as it is at the press, a name typed since included.
    const fb = h('div'), file = () => JSON.stringify({ conveyorPreset: 1, id: e.id || '(made from the name)', name: e.name, what: e.what, from: e.from, version: e.version + 1, set: setNow() }, null, 2);
    fb.append(h('span', 'board-label', 'The file'), S.ctx.copyActs(file, 'Copy the file'), h('p', 'rules-what', 'Kept in presets.json beside the host file. It holds no issue number, but it can name accounts and the machine that runs the release suite: check them before you share it.'));
    return [ub, fb];
  }

  window.DASH_APP.part('rules-presets', function (shared) {
    ({ S, SETS, partOf, list, same, plural, button, choice, seg, stepper, run, draw, say, guarded, relength, lastRead, lastLine, OVERLAP, TESTSKIPBAD, SOLOBAD, OTHER, CAP0,
      LANE_KINDS, lanesCtl, SUITE_KINDS, presetMachine, presetMachineBad, usdCtl, presetsShown, readOf, fbStart, fbDirect, fbClearMatch } = shared); SH = shared;
    // A row's keys from the Rules tab's own map (ROWKEYS and ROWKEYS_EXTRA, rules-moves.js), as preset keys.
    ROWS = Object.fromEntries(Object.entries(Object.assign({}, shared.ROWKEYS, shared.ROWKEYS_EXTRA))
      .map(([r, ks]) => [r, ks.map((k) => k.replace(/^rules\./, '')).filter((k) => RULE.has(k))]));
    // A rule whose Rules row is in ROWCOPY (panels/rules.js) has that row's name and what it does.
    Object.keys(shared.ROWCOPY).forEach((r) => { const k = (ROWS[r] || [])[0]; if (RULE.has(k)) [RULE.get(k)[1], RULE.get(k)[2]] = shared.ROWCOPY[r]; });
    window.DASH_APP.control.hear(heard);
    RULE.get('batchsize')[4] = shared.BATCH_SIZES.map((n) => [n, shared.batchEntries(n)]);
    return { presetMarks, presetsPanel, retryPreset, presetNow, presetHighlights: highlights, countOf, seatOffer, presetHeard, goneSaid };  // the setup's Step 0 cards show the chips too; its rail, countOf
  });
})();
