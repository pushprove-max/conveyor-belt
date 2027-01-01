// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's shell rules that use no page (parts/ct-shell-rules.js, window.CT_SHELL), called with plain data:
// the destination each key opens, the Action Dock's fold on Plan, the Plan record's saved artifacts, and Start plan's
// seats, body and armed confirmation.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { trackerWords } from './dashboard-logic.tracker.mjs';

const ctx = { window: { DASH_TRACKER: trackerWords([{ repo: 'sample', trackerType: 'github' }, { repo: 'lin', trackerType: 'linear' }]) }, URL };  // the Benchmarks and Code Audits registries come from panels/index.js, loaded before it
vm.runInNewContext(readFileSync(new URL('../../dashboard/panels/index.js', import.meta.url), 'utf8'), ctx);
ctx.window.DASH_BENCH_PAGES = [];
for (const file of ['ct-shell-heals.js', 'ct-shell-figures.js', 'ct-shell-rules.js']) {
  vm.runInNewContext(readFileSync(new URL(`../../dashboard/parts/${file}`, import.meta.url), 'utf8'), ctx);
}
const CT = ctx.window.CT_SHELL;
test('safe controls exclude stale retries, malformed recommendations and truthy safe strings', () => {
  const row = (card, safe, args) => ({ repo: 'sample', card, triage: { safe, recommended: { action: 'retry', args } } });
  const blocked = [row('a', true, [1]), row('b', true, [null]), row('c', 'true', [3]), row('d', true, [4])];
  assert.deepEqual([...CT.safeControls({ blocked }, (x) => x.card === 'a').values()].map((x) => x.args[0]), ['4']);
});
// Its results copied into this realm: an object of the vm's realm has another Object.prototype, so deepEqual refuses it.
const plain = (x) => JSON.parse(JSON.stringify(x));
const PLAN = { id: '0123456789ab', planRev: 3, state: 'done' };

test('Held cards without issues count in Held Intake instead of Ops', () => {
  assert.deepEqual(plain(CT.dockCounts({ heldCards: 2 })), { all: 2, blocked: 0, asks: 0, held: 2, alerts: 0 });
});

test('Needs You counts both question sources and falls back to All when the selected filter is empty', () => {
  const counts = CT.dockCounts({ asks: 2, decisions: 1, pipeline: 1, opened: 2, farDeps: 1, engines: 1 });
  assert.deepEqual(plain(counts), { all: 8, blocked: 0, asks: 3, held: 3, alerts: 2 });
  assert.equal(CT.dockFilter('blocked', counts), 'all');
});

test('Autopilot cannot undo an invalid ruling ID or a command beyond one hold or release', () => {
  const r = { id: 'r-20261214-090000-s-abc123', answer: 'hold 42' };
  assert.ok(CT.canUndoAuto(r));
  assert.ok(CT.canUndoAuto({ ...r, answer: 'release #42' }));
  for (const change of [{ id: 'bad' }, { void: true }, { answer: 'release 42 43' }, { answer: 'retry 42' }]) {
    assert.equal(CT.canUndoAuto({ ...r, ...change }), false);
  }
});

test('Handled today excludes asks, requested fixes and older actions without losing the count beyond recent rulings', () => {
  const action = { source: 'standing', time: '2026-12-14 21:00:00 EST', utc: '2026-12-15T02:00:00Z', answer: 'Retried' };
  const log = CT.autopilotLog({ handledToday: 4, standing: ['push-retry'], recentRulings: [
    action, { ...action, kind: 'asked-fix' }, { ...action, source: 'ask' },
    { ...action, time: '2026-12-13 23:59:00 EST', utc: '2026-12-14T04:59:00Z' },
  ] }, '2026-12-14', [['push-retry', 'Retry push', 'Try again once.']]);
  assert.equal(log.count, 4);
  assert.deepEqual(plain(log.today), [action]);
  assert.deepEqual(plain(log.standing), [{ kind: 'push-retry', label: 'Retry push', description: 'Try again once.', on: true }]);
});
test('a saved keyword cannot show twice with different case or remove a longer phrase', () => {
  const terms = ['Data', 'Data loss'];
  assert.deepEqual(plain(CT.keywordsAfter(terms, 'add', ' data ')), terms);
  assert.deepEqual(plain(CT.keywordsAfter(terms, 'remove', 'Data')), ['Data loss']);
});
test('missing Autopilot data cannot claim OFF or zero handled', () => {
  assert.equal(CT.autopilotLabel(null), 'Autopilot unavailable');
  assert.equal(CT.autopilotLabel({ on: false }), 'Autopilot OFF · — · Rules');
});
// Bug it catches (#4811): with Autopilot on before it handled any item, the button dropped its 0. Off with none, it has the mockup's text.
test('Autopilot ON shows its count at 0, and OFF leaves out a 0 alone', () => {
  assert.equal(CT.autopilotLabel({ on: true, handledToday: 0 }), 'Autopilot ON · 0 · Rules');
  assert.equal(CT.autopilotLabel({ on: false, handledToday: 0 }), 'Autopilot OFF · Rules');
  assert.equal(CT.autopilotLabel({ on: false, handledToday: 4 }), 'Autopilot OFF · 4 · Rules');
});
// Bug it catches (#3790): reading needs.autopilot directly leaked the steered project's data into non-steered views;
// autopilotOf selects byRepo[repo].autopilot, refuses unknown/prototype keys with null, and falls back only without byRepo.
test('autopilotOf selects per-repo data and never leaks steered autopilot when byRepo is present', () => {
  const alpha = { on: true, handledToday: 1 }, beta = { on: false, handledToday: 3 };
  const needs = { autopilot: alpha, byRepo: { alpha: { autopilot: alpha }, beta: { autopilot: beta }, empty: { autopilot: null } } };
  assert.deepEqual(plain(CT.autopilotOf(needs, 'alpha')), alpha);
  assert.deepEqual(plain(CT.autopilotOf(needs, 'beta')), beta);
  assert.equal(CT.autopilotOf(needs, 'empty'), null);
  assert.equal(CT.autopilotOf(needs, 'gamma'), null);
  assert.equal(CT.autopilotOf(needs, '__proto__'), null);
  assert.equal(CT.autopilotOf(needs, 'toString'), null);
  assert.equal(CT.autopilotOf(needs, null), null);
  assert.deepEqual(plain(CT.autopilotOf({ autopilot: alpha }, 'sample')), alpha);
  assert.equal(CT.autopilotOf(null, 'sample'), null);
});
// Bug it catches (#4653): missing or blank connector provenance would render an empty provider badge,
// or drop the answering user when `via` is present.
test('rulingProvenance formats connector user and provider badge and omits empty or missing via', () => {
  for (const via of ['Telegram', 'Slack', 'Discord', 'iMessage']) {
    assert.deepEqual(plain(CT.rulingProvenance({ user: 'owner', via })), {
      user: 'owner', via, label: 'Answered by owner', badge: `via ${via}`,
    });
  }
  assert.deepEqual(plain(CT.rulingProvenance({ user: '  @dev_owner  ', via: '  Telegram  ' })), {
    user: '@dev_owner', via: 'Telegram', label: 'Answered by @dev_owner', badge: 'via Telegram',
  });
  assert.deepEqual(plain(CT.rulingProvenance({ via: 'Slack' })), {
    user: '', via: 'Slack', label: '', badge: 'via Slack',
  });
  assert.deepEqual(plain(CT.rulingProvenance({ user: 42, via: 'iMessage' })), {
    user: '', via: 'iMessage', label: '', badge: 'via iMessage',
  });
  for (const bad of [null, undefined, {}, { user: 'owner' }, { user: 'owner', via: '' }, { user: 'owner', via: '   ' }, { user: 'owner', via: 123 }]) {
    assert.equal(CT.rulingProvenance(bad), null);
  }
});
const SAVED = (o = {}) => ({ decision: false, mockup: false, review: false, filed: false, ...o });

// Bug it catches: DESTS out of the owner's order moves a shortcut (4 not Plan, 9 not Benchmarks), or 0 and other keys
// open one.
test('destByKey: 1 to 9 in the owner\'s order, 4 is Plan, 9 is Benchmarks, any other key none', () => {
  assert.deepEqual(['1', '2', '3', '4', '5', '6', '7', '8', '9'].map((k) => CT.destByKey(k)[0]),
    ['live', 'queue', 'belt3d', 'plan', 'rules', 'tests', 'selfheals', 'telemetry', 'benchmarks']);
  ['0', '10', 'n', '', null].forEach((k) => assert.equal(CT.destByKey(k), null, `key ${k}`));
});

// Bug it catches (#3735): Terminal was not the first destination before Live Floor, had an undefined palette group,
// or failed to route ?tab=terminal.
test('Terminal destination: first before Live Floor, routes cleanly, palette group Operate', () => {
  assert.deepEqual(plain(CT.DESTS.slice(0, 2).map((d) => d[0])), ['terminal', 'live']);
  assert.deepEqual(plain(CT.route('terminal', null, '', {})), { dest: 'terminal', sub: null });
  assert.equal(CT.PALETTE.find((e) => e.dest === 'terminal')?.group, 'Operate');
  assert.deepEqual(plain(CT.badges({ terms: 2 }).terminal), [2, 'info']);
});

// Bug it catches: the dock open over the stepper on entry, a move inside Plan reopening it (so n's choice is lost), or
// a move out of Plan not putting back the state it had before.
test('dockMove: entry to Plan folds and keeps the state, a move in Plan keeps n\'s choice, leaving puts it back', () => {
  const into = CT.dockMove({ open: true, kept: null, at: 'live' }, 'plan');
  assert.deepEqual(plain(into), { open: false, kept: true, at: 'plan' });
  const shown = { ...plain(into), open: true };  // n on Plan
  assert.deepEqual(plain(CT.dockMove(shown, 'plan')), { open: true, kept: true, at: 'plan' });
  assert.deepEqual(plain(CT.dockMove(into, 'queue')), { open: true, kept: null, at: 'queue' });
  assert.deepEqual(plain(CT.dockMove({ open: false, kept: false, at: 'plan' }, 'rules')), { open: false, kept: null, at: 'rules' });
  assert.deepEqual(plain(CT.dockMove({ open: false, kept: null, at: 'live' }, 'tests')), { open: false, kept: null, at: 'tests' });
});

// Bug it catches (#4626): Needs you opened by itself on entry to Terminal (or when moving from Plan with the dock open).
test('dockMove: entry to Terminal folds and keeps the state, switching between Plan and Terminal folds, leaving restores it', () => {
  const into = CT.dockMove({ open: true, kept: null, at: 'live' }, 'terminal');
  assert.deepEqual(plain(into), { open: false, kept: true, at: 'terminal' });
  const shown = { ...plain(into), open: true };  // Needs you opened on Terminal
  assert.deepEqual(plain(CT.dockMove(shown, 'terminal')), { open: true, kept: true, at: 'terminal' });
  assert.deepEqual(plain(CT.dockMove(shown, 'plan')), { open: false, kept: true, at: 'plan' });
  assert.deepEqual(plain(CT.dockMove({ open: true, kept: false, at: 'plan' }, 'terminal')), { open: false, kept: false, at: 'terminal' });
  assert.deepEqual(plain(CT.dockMove(into, 'live')), { open: true, kept: null, at: 'live' });
  assert.deepEqual(plain(CT.dockMove({ open: true, kept: false, at: 'terminal' }, 'queue')), { open: false, kept: null, at: 'queue' });
});

// Bug it catches: Machine Pulse offering Resume for a project whose record says run, or Pause for a paused one, or
// trusting a stale running state over the record's own mode.
test('projectAct: the record\'s mode decides Pause or Resume, else its state', () => {
  assert.equal(CT.projectAct({ mode: 'run', state: 'paused' }), 'pause');
  assert.equal(CT.projectAct({ mode: 'pause', state: 'running' }), 'resume');
  assert.equal(CT.projectAct({ state: 'running' }), 'pause');
  assert.equal(CT.projectAct({ state: 'paused by guard' }), 'resume');
  assert.equal(CT.projectAct({}), 'resume');
});

// Bug it catches: with the Needs you part not read (counts null) each section counted 0, which the dock drew over the
// rows the panel kept from its last read.
test('dockSections: counts not read give each section n null, never 0; read counts sum by section', () => {
  assert.deepEqual(plain(CT.dockSections(['blocked', 'asks'], null)).map((s) => [s.key, s.n]), [['asks', null], ['blocked', null]]);
  assert.deepEqual(plain(CT.dockSections(['blocked', 'asks', 'stuck'], { blocked: 2, asks: 0, stuck: 1 })).map((s) => [s.key, s.n]),
    [['asks', 0], ['blocked', 2], ['alerts', 1]]);
});

// Bug it catches: the Board ignored what `plan list` reports saved (Decisions never done after a decision is stored),
// or took a saved of another shape (a string "true", an extra key) as done.
test('planSaved: the record\'s saved flags, only of the shape plansaved() gives', () => {
  assert.deepEqual(plain(CT.planSaved({ ...PLAN, saved: SAVED({ decision: true, review: true }) })),
    { plan: true, filing: false, decision: true, filed: false, mockup: false, review: true });
  const off = { plan: true, filing: false, decision: false, filed: false, mockup: false, review: false };
  assert.deepEqual(plain(CT.planSaved(PLAN)), off, 'no saved: an older engine');
  assert.deepEqual(plain(CT.planSaved({ ...PLAN, saved: SAVED({ decision: 'true' }) })), off);
  assert.deepEqual(plain(CT.planSaved({ ...PLAN, saved: { ...SAVED({ decision: true }), more: true } })), off);
  assert.deepEqual(plain(CT.planSaved({ id: 'nope', saved: SAVED({ decision: true }) })), { ...off, plan: false });
  assert.deepEqual(plain(CT.planSaved(null)), { ...off, plan: false });
});

// A Rules role as the Rules part gives it (modelSettings.<role>): Claude lists no models (the pack's allowed does).
const ROLE = { agent: 'claude', model: 'claude-opus-5-5', effort: 'max', models: { claude: ['claude-opus-5-5'] }, missing: null,
  clis: { claude: { models: null, efforts: ['low', 'high', 'max'] }, codex: { models: ['gpt-6.1-sol'], efforts: ['minimal', 'low', 'high'] },
    opencode: { models: ['prov/m-2'], efforts: ['low', 'medium'] } } };

// Bug it catches: an effort the new CLI does not take kept (the host refuses the start), or a fallback that skips high.
test('planSeatMove: an effort the new CLI lacks becomes high, else the last one it takes', () => {
  const seat = CT.planSeatOf(ROLE);
  assert.deepEqual(plain(CT.planSeatMove(ROLE, seat, { cli: 'codex' })), { cli: 'codex', model: 'gpt-6.1-sol', effort: 'high', other: false });
  assert.deepEqual(plain(CT.planSeatMove(ROLE, seat, { cli: 'opencode' })), { cli: 'opencode', model: 'prov/m-2', effort: 'medium', other: false });
});

// Bug it catches (#3917): planRoster refused typed/unlisted models on Claude and Codex.
test('planRoster: every installed CLI allows Other and unlisted models without list refusal', () => {
  for (const cli of ['claude', 'codex', 'opencode']) {
    const planner = { cli, model: 'custom-model', other: true, effort: 'high' };
    const ro = CT.planRoster(ROLE, planner);
    assert.deepEqual(plain([ro.typed, ro.other, ro.unlisted, ro.cannot]), [true, true, false, null]);
  }
  assert.match(CT.planRoster(ROLE, { cli: 'antigravity' }).cannot, /not installed/);
});

// Bug it catches: an OpenCode role in force as opencode:<provider>/<model> shown "(not listed)" beside the same model
// its roster lists bare, as the Rules picker strips the mark and Plan did not.
test('planSeatOf: an OpenCode model in force is its roster\'s bare name', () => {
  const role = { ...ROLE, agent: 'opencode', model: 'opencode:prov/m-2', effort: 'low' };
  const seat = CT.planSeatOf(role);
  assert.equal(seat.model, 'prov/m-2');
  assert.equal(CT.planRoster(role, seat).unlisted, false);
});

// Bug it catches: Resume plan offered on a plan whose last turn has its answer (`plan resume` refuses it) or on a live
// run; or kept from one whose run failed, stopped or timed out before it answered.
test('planResumable: only a plan whose last run ended with no answer', () => {
  assert.deepEqual(['new', 'failed', 'stopped', 'timed out', 'done', 'running', '', null].map((state) => CT.planResumable({ ...PLAN, state })),
    [true, true, true, true, false, false, false, false]);
  assert.equal(CT.planResumable(null), false);
  assert.equal(CT.planResumable({ ...PLAN, state: 'done', unanswered: true }), true, 'failed launch after done must allow retry');
});

// Bug it catches: a start armed while the project had no plan still run after a plan was started elsewhere; or an
// OpenCode model sent bare, which `plan start` refuses.
// Issue 3237 (C8). Bug it catches: a start the server took cleared the brief whatever was typed in it while the start
// was in flight, so that text was lost with no word.
test('planStartLeft: a start clears the brief and record it sent, and keeps them when changed since', () => {
  const sent = { brief: 'Plan the pager', record: '#12' };
  assert.deepEqual({ ...CT.planStartLeft({ ...sent }, sent) }, { brief: '', record: '' });
  assert.deepEqual({ ...CT.planStartLeft({ ...sent, brief: 'Plan the pager, and its retries' }, sent) }, { brief: 'Plan the pager, and its retries', record: '#12' });
});

test('planArmedLive and planStartBody: a start is bound to the newest plan; a source names its record', () => {
  const armed = { act: 'start', id: null, rev: CT.planRevOf(null, null) };
  assert.equal(CT.planArmedLive(armed, []), armed);
  assert.equal(CT.planArmedLive(armed, [PLAN]), null, 'a plan made since ends it');
  const planner = CT.planSeatMove(ROLE, CT.planSeatOf(ROLE), { cli: 'opencode' });
  assert.match(CT.planStartBody({ source: 'issue', record: ' ', brief: 'x', planner, targetRepo: 'sample' }, ROLE).error, /Name the GitHub issue/);
  assert.deepEqual(plain(CT.planStartBody({ source: 'issue', record: '#12', brief: 'x', planner, targetRepo: 'sample' }, ROLE).body),
    { cli: 'opencode', model: 'opencode:prov/m-2', effort: 'medium', issue: 12, message: 'From GitHub issue #12:\n\nx' });
  // Bug they catch (#4725): a key of another tracker was refused or sent as its number alone, which names another issue
  // once the project's prefix changes, or the planner was told of a GitHub issue.
  assert.deepEqual(plain(CT.planStartBody({ source: 'issue', record: 'ENG-12', brief: '', planner, targetRepo: 'lin' }, ROLE).body),
    { cli: 'opencode', model: 'opencode:prov/m-2', effort: 'medium', issue: 'ENG-12', message: 'Refine Linear issue ENG-12.' });
  assert.equal(CT.planStartGate({ source: 'issue' }, { project: 'lin' }).title, 'Pick a Linear issue before starting.');
  assert.deepEqual(plain(CT.planRecords([{ number: 12, key: 'ENG-12', title: 'Queue' }, { number: 13, key: 'ENG-13', title: 'Belt' }], 'eng-12')).map((x) => x.key), ['ENG-12']);
  // A cached custom model must not start a paid plan after it leaves the host roster.
  assert.match(CT.planStartBody({ brief: 'x', planner: { ...planner, model: 'prov/gone', other: true } }, ROLE).error, /listed model/);
});

test('planRecords filters the live list by title or number without offering invalid issue links', () => {
  const rows = [{ number: 12, title: 'Queue' }, { number: 7, title: 'Board' }, { number: '7', title: 'Board' }];
  assert.deepEqual(plain(CT.planRecords(rows, ' BOARD ')), [rows[1]]);
  assert.deepEqual(plain(CT.planRecords(rows, '#12')), [rows[0]]);
});

test('planProject never uses another project’s settings while waiting for Rules or after removal', () => {
  const data = { repo: 'a', repos: ['a', 'b'], others: {} };
  assert.equal(CT.planProject(data, 'a', 'b').d, null);
  data.others.b = { repo: 'b' };
  assert.equal(CT.planProject(data, 'a', 'b').d, data.others.b);
  data.repos.pop();
  assert.equal(CT.planProject(data, 'a', 'b').d, data);
});

// A disappearing plan or a blank draft must not silently open the newest plan.
test('planInView opens only the chosen plan', () => {
  const older = { ...PLAN, id: 'ba9876543210' };
  assert.equal(CT.planInView([PLAN, older], older.id), older);
  assert.equal(CT.planInView([PLAN], older.id), null);
  assert.equal(CT.planInView([PLAN, older], null), null);
  assert.equal(CT.planInView(null, older.id), null);
});

// Bug it catches: after Start plan the server returns the new id, but the list read before it holds only the older
// plans, so the stepper showed the newest of them as the plan in view, and kept it when the next read failed.
test('planInView: a started plan the list does not hold yet shows no plan, not the older newest', () => {
  const fresh = { ...PLAN, id: 'feedfacecafe' };
  assert.equal(CT.planInView([PLAN], fresh.id), null, 'the list read before the start');
  assert.equal(CT.planInView([fresh, PLAN], fresh.id), fresh, 'the read that holds it');
  assert.equal(CT.planInView([fresh, PLAN], 'ba9876543210'), null, 'another plan picked since');
});

// Bug it catches: the textarea takes a brief of 20000 characters, but the source's "From <source> <record>:" prefix
// is added after it, so the message passed the server's PLAN_MESSAGE_MAX and Confirm and run got HTTP 400.
test('planStartBody: a message over the server\'s limit with its prefix is refused before it is armed', () => {
  const planner = CT.planSeatMove(ROLE, CT.planSeatOf(ROLE), { cli: 'opencode' }), brief = 'a'.repeat(20000);
  assert.match(CT.planStartBody({ source: 'issue', record: '#12', brief, planner }, ROLE).error, /20000/);
  assert.equal(CT.planStartBody({ source: 'prompt', record: '', brief, planner }, ROLE).body.message, brief, 'a brief of 20000 with no prefix fits');
  // The server counts characters (Python's len): an emoji is one, not the two UTF-16 units of JS's length.
  assert.ok(CT.planStartBody({ source: 'prompt', record: '', brief: '😀'.repeat(15000), planner }, ROLE).body);
});

// Bug it catches: the old Board's KPI tiles linked index.html?tab=overview#panel-<id>; after the swap route() read no
// such hash, so each link opened On the Belt and hid the panel it named.
test('route: an old tile link\'s #panel-<id> opens the view that shows that panel', () => {
  const ids = ['board-loop', 'belt', 'board', 'landed', 'cost'];
  assert.deepEqual(plain(CT.route('overview', null, 'panel-cost', { ids })), { dest: 'telemetry', sub: 'cost' });
  assert.deepEqual(plain(CT.route('overview', null, 'panel-board', { ids })), { dest: 'queue', sub: 'board' });
  assert.deepEqual(plain(CT.route('overview', null, 'panel-landed', { ids })), { dest: 'live', sub: 'landed' });
  assert.deepEqual(plain(CT.route('overview', 'push', 'panel-cost', { ids })), { dest: 'live', sub: 'push' }, 'a view named wins');
  assert.deepEqual(plain(CT.route('overview', null, 'panel-nope', { ids })), { dest: 'live', sub: 'active' }, 'a panel not on the tab');
});

// Bug it catches: Rules opened at ?group= (Rules › Self-heals) or ?rule= with no project shown never reads them, and a
// move to Tests kept both in the address, so a later Rules draw jumped to that group.
test('addressOf: another tab drops Rules\' ?rule= and ?group=; Rules keeps them', () => {
  const at = 'https://dash.test/index.html?tab=rules&view=settings&group=automation&rule=healsdays&project=sample';
  assert.equal(CT.addressOf(at, 'tests', 'explorer'), 'https://dash.test/index.html?tab=tests&view=explorer&project=sample');
  assert.equal(CT.addressOf(at, 'rules', 'settings'), at, 'Rules keeps its own asks');
});

// Bug it catches (#4620): addressOf left Terminal's session/open params on non-terminal tabs and kept one-time dockFilter.
test('addressOf: strips session and open outside terminal, keeps them on terminal, and strips dockFilter', () => {
  const term = 'https://dash.test/index.html?tab=terminal&session=ct-1&open=foreman&dockFilter=blocked&repo=alpha';
  assert.equal(CT.addressOf(term, 'terminal', null), 'https://dash.test/index.html?tab=terminal&session=ct-1&open=foreman&repo=alpha');
  assert.equal(CT.addressOf(term, 'live', 'active'), 'https://dash.test/index.html?tab=overview&repo=alpha&view=active');
  assert.equal(CT.addressOf('https://dash.test/index.html?tab=overview&view=active&dock=open&dockFilter=blocked', 'live', 'active'),
    'https://dash.test/index.html?tab=overview&view=active&dock=open');
});

test('Tests warnings and Explorer count survive a live summary without file rows', () => {
  assert.deepEqual(plain(CT.badges({ warnings: 2 }).tests), [2, 'warn']);
  assert.equal(CT.subFigures('tests', { read: () => ({ testSummary: { active: 7 } }) }).explorer, '7');
});

// Bug it catches: badges() and subFigures() counted deleted historical files (tracked false) and Optimize-removed files
// (removed true) toward the Tests flaky/slower badge and the File Explorer tab count.
test('badges and subFigures: Tests badge and Explorer count include only active tracked test files', () => {
  const files = [
    { file: 'active-slow.test.sh', tracked: true, removed: false, slower: true, flaky: 0 },
    { file: 'legacy-no-flag.test.sh', slower: false, flaky: 2 },
    { file: 'deleted-flaky.test.sh', tracked: false, removed: false, slower: true, flaky: 3 },
    { file: 'opt-removed.test.sh', tracked: false, removed: true, slower: true, flaky: 1 },
    { file: 'active-ok.test.sh', tracked: true, removed: false, slower: false, flaky: 0 },
  ];
  assert.deepEqual(plain(CT.badges({ files }).tests), [2, 'warn'], 'only active tracked flaky/slower files count');
  const onlyDeleted = [{ file: 'deleted-flaky.test.sh', tracked: false, removed: false, slower: true, flaky: 3 }];
  assert.equal(CT.badges({ files: onlyDeleted }).tests, undefined, 'no Tests badge when only deleted files are flaky/slower');
  const figs = CT.subFigures('tests', { read: (id) => (id === 'tests' ? { tests: { files, edits: [] } } : null) });
  assert.equal(figs.explorer, '3', 'Explorer count excludes deleted historical and Optimize-removed files');
  assert.equal(CT.activeTestFile(files[0]), true);
  assert.equal(CT.activeTestFile(files[1]), true, 'older snapshot without tracked stays active');
  assert.equal(CT.activeTestFile(files[2]), false);
  assert.equal(CT.activeTestFile(files[3]), false);
  assert.equal(CT.activeTestFile(null), false);
  assert.equal(CT.historicalTestFile(files[2]), true);
  assert.equal(CT.historicalTestFile({ file: 'gone2.test.sh', tracked: false }), true);
  assert.equal(CT.historicalTestFile(files[3]), false, 'Optimize-removed stays in Removed by Optimize');
  assert.equal(CT.historicalTestFile(files[0]), false);
  assert.equal(CT.historicalTestFile(files[1]), false);
  assert.equal(CT.historicalTestFile(null), false);
});

// Bug it catches (#3606): #top-nav had no edge-overflow check for compact desktop viewports (~1280px) and never
// faded the left edge when scrolled right.
test('navOverflow reports left and right hidden edges accurately', () => {
  assert.deepEqual(plain(CT.navOverflow(0, 500, 500)), { left: false, right: false });
  assert.deepEqual(plain(CT.navOverflow(0, 320, 680)), { left: false, right: true });
  assert.deepEqual(plain(CT.navOverflow(120, 320, 680)), { left: true, right: true });
  assert.deepEqual(plain(CT.navOverflow(360, 320, 680)), { left: true, right: false });
  assert.deepEqual(plain(CT.navOverflow(0, 0, 680)), { left: false, right: false });
  assert.deepEqual(plain(CT.navOverflow(NaN, 320, 680)), { left: false, right: false });
});

test('subFigures rejects invalid input and surfaces reader failures instead of hiding badges', () => {
  assert.throws(() => CT.subFigures('selfheals', null), /figure context/);
  const failure = new Error('declined read failed');
  assert.throws(() => CT.subFigures('selfheals', { read() { throw failure; }, count: () => null }), failure);
});

test('the Code Audits ribbon sums findings beyond the snapshot cap across scanners and projects', () => {
  const read = () => ({ heals: [
    { ssot: { open: [{}], openTotal: 350 }, guards: { open: [{}, {}] } },
    { ssot: { open: [{}] }, fallbacks: { open: [{}], openTotal: 12 } },
  ] });
  assert.equal(CT.subFigures('selfheals', { read, count: () => null }).audits, '365');
});

test('a queued audit in any scanner overrides the summed Code Audits count with LIVE', () => {
  const read = () => ({ heals: [{ ssot: { open: [{}, {}] }, guards: { run: { state: 'queued' }, open: [] } }] });
  assert.equal(CT.subFigures('selfheals', { read, count: () => null }).audits, 'LIVE');
});

// Bug it catches (#3667, #4673): Self-heals had 8 tabs or dropped legacy ?list=docs and ?view=ssot|fallbacks|guards
// routing, or miscounted the consolidated Code Audits ribbon badge across scanners and projects.
test('SUBS.selfheals: six views, legacy ?list=docs and ?view=<scanner> routing, and scoped live ribbon figures', () => {
  assert.deepEqual(plain(CT.subsOf('selfheals')).map(([k, label]) => [k, label]), [
    ['areas', 'Overview & Areas'],
    ['entries', 'Entries'],
    ['docs', 'Docs'],
    ['audits', 'Code Audits'],
    ['tools', 'Checks & Auto-Fix'],
    ['dropped', 'Dropped & Harm'],
  ]);
  assert.deepEqual(plain(CT.route('selfheals', null, '', { list: 'docs', ids: ['selfheals'] })), { dest: 'selfheals', sub: 'docs' });
  assert.deepEqual(plain(CT.route('selfheals', 'entries', '', { list: 'docs', ids: ['selfheals'] })), { dest: 'selfheals', sub: 'entries' });
  assert.deepEqual(plain(CT.route('selfheals', null, '', { ids: ['selfheals'] })), { dest: 'selfheals', sub: 'areas' });
  for (const key of ['patterns', 'ssot', 'fallbacks', 'guards']) {
    assert.deepEqual(plain(CT.route('selfheals', key, '', { ids: ['selfheals'] })), { dest: 'selfheals', sub: 'audits', audit: key });
    assert.equal(CT.addressOf(`https://dash.test/index.html?tab=selfheals&view=${key}&project=sample`, 'selfheals', 'audits'),
      `https://dash.test/index.html?tab=selfheals&view=audits&project=sample&audit=${key}`);
  }
  assert.deepEqual(plain(CT.subsOf('tests')).map(([k]) => k), ['explorer', 'diffscan', 'map', 'history', 'reset', 'trim', 'settings']);
  assert.deepEqual(plain(CT.route('tests', 'patterns', '', { ids: ['tests'] })), { dest: 'selfheals', sub: 'audits', audit: 'patterns' });
  assert.equal(CT.destAddress('https://dash.test/index.html?tab=tests&view=patterns&project=sample'),
    'https://dash.test/index.html?tab=selfheals&view=audits&project=sample&audit=patterns');
  assert.equal(CT.addressOf('https://dash.test/index.html?tab=selfheals&view=audits&audit=guards', 'selfheals', 'entries'),
    'https://dash.test/index.html?tab=selfheals&view=entries');
  assert.equal(CT.addressOf('https://dash.test/index.html?tab=selfheals&list=docs&project=sample', 'selfheals', 'docs'),
    'https://dash.test/index.html?tab=selfheals&project=sample&view=docs');
  assert.equal(CT.addressOf('https://dash.test/index.html?tab=selfheals&list=docs', 'live', 'active'),
    'https://dash.test/index.html?tab=overview&view=active');

  const declined = {
    heals: [
      {
        repo: 'sample',
        entries: [{ id: 'a1', area: 'area:board' }, { id: 'a2', area: 'area:board' }, { id: 'a3', area: 'area:engine' }],
        docs: { entries: [{ id: 'd1' }, { id: 'd2' }] },
        dropped: [{ id: 'x1', dropped: { why: 'harm', time: '2026-12-16T00:00:00Z' } }],
        check: { state: 'running' },
        fallbacks: { run: { state: 'queued' } },
      },
      {
        repo: 'other',
        entries: [{ id: 'b1', area: 'area:board' }],
        docs: { entries: [] },
        dropped: [{ id: 'y1', dropped: { why: 'expired', time: '2026-12-15T00:00:00Z' } }, { id: 'y2', dropped: { why: 'fixed', time: '2026-12-15T00:00:00Z' } }],
        check: { state: 'done' },
        fallbacks: { open: [{}], openTotal: 12 },
      },
    ],
  };
  const allFigs = CT.subFigures('selfheals', { count: () => null, read: (id) => (id === 'declined' ? declined : null), one: null });
  assert.deepEqual(plain(allFigs), { areas: '3', entries: '4', docs: '2', audits: 'LIVE', tools: 'LIVE', dropped: '3' });
  const oneFigs = CT.subFigures('selfheals', { count: () => '1', read: (id) => (id === 'declined' ? declined : null), one: 'other' });
  assert.deepEqual(plain(oneFigs), { areas: '1', entries: '1', docs: '0', audits: '12', dropped: '2' });
  assert.deepEqual(plain(CT.subFigures('selfheals', { count: () => null, read: () => ({}), one: null })), {});

  // Code Audits ribbon badge: summed open count across scoped projects and scanners, or LIVE when any runs/queues.
  const withSsot = {
    heals: [
      { ...declined.heals[0], fallbacks: null, ssot: { run: { state: 'done' }, open: [{ pairId: 'a' }, { pairId: 'b' }], dismissed: [], filed: [] } },
      { ...declined.heals[1], fallbacks: null, ssot: { run: { state: 'running' }, open: [{ pairId: 'c' }], dismissed: [], filed: [] } },
    ],
  };
  assert.equal(CT.subFigures('selfheals', { count: () => null, read: () => withSsot, one: null }).audits, 'LIVE');
  assert.equal(CT.subFigures('selfheals', { count: () => null, read: () => withSsot, one: 'sample' }).audits, '2');
  assert.equal(CT.subFigures('selfheals', { count: () => null, read: () => withSsot, one: 'other' }).audits, 'LIVE');
});

test('Queue links must open the named subview instead of landing on the live floor', () => {
  for (const sub of ['board', 'issues', 'umbrellas', 'forecast']) {
    const url = new URL(CT.destAddress(`https://example.com/?repo=sample#queue/${sub}`));
    assert.equal(url.searchParams.get('repo'), 'sample');
    assert.deepEqual(plain(CT.route(url.searchParams.get('tab'), url.searchParams.get('view'))), { dest: 'queue', sub });
  }
});

// Bug it catches (#3766): bare ?rule=, ?group=, and ?list= URLs auto-opened Terminal instead of staying on their view,
// drawTerminal(null) left stale capability/badge state, and the 30 s periodic refresh helper was missing.
test('Terminal shell rules: shouldAutoOpenTerm, termCapability, and termRefreshDue', () => {
  assert.equal(CT.shouldAutoOpenTerm('https://dash.test/index.html'), true);
  assert.equal(CT.shouldAutoOpenTerm('https://dash.test/index.html?project=sample&repo=sample'), true);
  for (const q of ['?tab=overview', '?view=push', '?notesOf=1', '?notes=1', '?declined=1', '?rule=dayusd', '?group=automation', '?list=docs', '?list=other', '?dock=open', '?dockFilter=blocked', '#panel-cost']) {
    assert.equal(CT.shouldAutoOpenTerm(`https://dash.test/index.html${q}`), false, `excluded: ${q}`);
  }
  assert.deepEqual(plain(CT.termCapability(null)), { valid: false, explicitOff: false, on: false, count: 0 });
  assert.deepEqual(plain(CT.termCapability({})), { valid: false, explicitOff: false, on: false, count: 0 });
  assert.deepEqual(plain(CT.termCapability({ mode: 'off', unlocked: true, sessions: [{ id: '1' }] })), { valid: true, explicitOff: true, on: false, count: 0 });
  assert.deepEqual(plain(CT.termCapability({ mode: 'local', unlocked: false, sessions: [{ id: '1' }] })), { valid: true, explicitOff: false, on: true, count: 0 });
  const waiting = { id: '1', agentState: 'waiting' };
  const cap = CT.termCapability({ mode: 'local', unlocked: true, sessions: [waiting, { ...waiting, id: '2', dead: true }] });
  assert.deepEqual(plain(cap), { valid: true, explicitOff: false, on: true, count: 2, live: 1, liveSessions: [waiting], waitingCount: 1, waitingSessions: [waiting] });
  assert.deepEqual(plain(CT.badges({ terms: cap.count, waitingCount: cap.waitingCount }).terminal), [1, 'warn'], 'dead waits must not inflate the badge');
  assert.equal(CT.termRefreshDue(1000, null), true);
  assert.equal(CT.termRefreshDue(29999, 0), false);
  assert.equal(CT.termRefreshDue(30000, 0), true);
  assert.equal(CT.termRefreshDue(59999, 30000), false);
  assert.equal(CT.termRefreshDue(60000, 30000), true);
});

// Bug it catches (#3766): ensureTermFrame dropped deep-link queries or risked forwarding non-allowlisted params.
test('Terminal deep-link helpers allowlist only open, repo, and session', () => {
  assert.deepEqual(plain(CT.termOpenParams('/terminal?open=%20foreman%20&repo=my%2Frepo&session=s-2&token=secret&tab=terminal')), {
    open: 'foreman',
    repo: 'my/repo',
    session: 's-2',
  });
  assert.deepEqual(plain(CT.termOpenParams('?open=lane-fast&repo=api&evil=1')), { open: 'lane-fast', repo: 'api' });
  assert.deepEqual(plain(CT.termOpenParams({ open: ' foreman ', repo: '  ', session: 42, extra: 'drop' })), { open: 'foreman' });
  assert.equal(CT.termOpenParams('/terminal?foo=bar'), null);
  assert.equal(CT.termOpenParams(''), null);
  assert.equal(CT.termOpenParams([]), null);
  assert.equal(CT.termFrameSrc('/terminal?open=foreman&repo=api&evil=1'), '/terminal?open=foreman&repo=api');
  assert.equal(CT.termFrameSrc('/terminal?evil=1'), '/terminal');
  assert.deepEqual(plain(CT.termOpenMessage({ open: 'foreman', repo: 'api', evil: '1' })), {
    type: 'conveyor-term-open',
    open: 'foreman',
    repo: 'api',
  });
  assert.equal(CT.termOpenMessage({ evil: '1' }), null);
});

// Bug it catches (#3820): Dropped & Harm badge counted only the capped dropped array instead of droppedTotal, or
// failed to fall back to dropped.length when droppedTotal was missing or invalid on older snapshots.
test('droppedCount and SUBS.selfheals dropped figure prefer droppedTotal with fallback to dropped entries', () => {
  const mk = (extra) => ({ dropped: [{ id: 'a', dropped: { why: 'expired', time: '2026-12-16T00:00:00Z' } }, { id: 'b' }], ...extra });
  assert.equal(CT.droppedCount(mk({ droppedTotal: 5500 })), 5500);
  assert.equal(CT.droppedCount(mk({ droppedTotal: 0 })), 0);
  assert.equal(CT.droppedCount(mk({})), 1, 'fallback counts only entries with a dropped object');
  assert.equal(CT.droppedCount(mk({ droppedTotal: null })), 1);
  assert.equal(CT.droppedCount(mk({ droppedTotal: -3 })), 1);
  assert.equal(CT.droppedCount(mk({ droppedTotal: 2.5 })), 1);
  assert.equal(CT.droppedCount(mk({ droppedTotal: '5' })), 1);
  assert.equal(CT.droppedCount(null), 0);
  const declined = {
    heals: [
      { repo: 'sample', ...mk({ droppedTotal: 5500 }) },
      { repo: 'other', ...mk({ droppedTotal: null }) },
    ],
  };
  assert.equal(CT.subFigures('selfheals', { count: () => null, read: (id) => (id === 'declined' ? declined : null), one: null }).dropped, '5501');
  assert.equal(CT.subFigures('selfheals', { count: () => null, read: (id) => (id === 'declined' ? declined : null), one: 'sample' }).dropped, '5500');
  assert.equal(CT.subFigures('selfheals', { count: () => null, read: (id) => (id === 'declined' ? declined : null), one: 'other' }).dropped, '1');
});

// Bug it catches (#3876): paletteEntries dropped non-belt states, duplicated items across states, collided distinct
// issue-0 cards, leaked terminal actions when terminals were off, or broke legacy array callers; Open Pulse missing.
test('paletteEntries indexes all card states with dedup, dynamic actions, terminal gating, and backward compatibility', () => {
  const ref = (c) => (c.issue > 0 ? `#${c.issue}` : c.name || c.card);
  const belt = [{ repo: 'alpha', card: 'c1-10', issue: 10, title: 'On belt' }];
  // Legacy array call stays unchanged (no extra Control/Scope/Terminal actions).
  const legacy = CT.paletteEntries(CT.PALETTE, belt, [{ key: 'g1', name: 'Belt & lanes' }], ref);
  assert.ok(legacy.some((e) => e.label === 'Open Pulse' && e.act === 'pulse'));
  assert.ok(legacy.some((e) => e.label === '#10 On belt' && e.card === 'alpha:c1-10'));
  assert.ok(legacy.some((e) => e.label === 'Rule Group: Belt & lanes' && e.set === 'g1'));
  assert.equal(legacy.some((e) => e.group === 'Control' || e.group === 'Scope' || e.group === 'Terminal'), false);

  const data = {
    belt: [
      { repo: 'alpha', card: 'c1-10', issue: 10, title: 'Belt 10' },
      { repo: 'alpha', card: 'c2-0', issue: 0, name: 'Main is red (a)', title: 'Main red A' },
      { repo: 'alpha', card: 'c3-0', issue: 0, name: 'Main is red (b)', title: 'Main red B' },
    ],
    blocked: [
      { repo: 'alpha', card: 'c1-10', issue: 10, title: 'Dup belt 10' },
      { repo: 'alpha', card: 'c4-11', issue: 11, title: 'Blocked 11' },
    ],
    queue: [
      { repo: 'alpha', card: null, issue: 11, title: 'Dup issue 11' },
      { repo: 'alpha', card: null, issue: 20, title: 'Queued 20' },
    ],
    held: [
      { repo: 'alpha', card: null, issue: 20, title: 'Dup queued 20' },
      { repo: 'alpha', card: null, issue: 30, title: 'Held 30' },
    ],
    landed: [
      { repo: 'alpha', card: 'c5-40', issue: 40, title: 'Landed 40' },
      { repo: 'alpha', card: 'c4-11', issue: 11, title: 'Dup card 11' },
    ],
    repos: ['alpha', 'beta'],
    steered: { repo: 'alpha', mode: 'run', state: 'paused', unpushed: [{ issue: 40 }] },
    machineState: 'paused',
    terminalsOn: true,
  };
  const on = CT.paletteEntries(CT.PALETTE, data, [], ref);
  assert.deepEqual(plain(on.filter((e) => e.ref).map((e) => [e.group, e.label])), [
    ['On the belt · alpha', '#10 Belt 10'],
    ['On the belt · alpha', 'Main is red (a) Main red A'],
    ['On the belt · alpha', 'Main is red (b) Main red B'],
    ['Needs you · alpha', '#11 Blocked 11'],
    ['Queue · alpha', '#20 Queued 20'],
    ['Held · alpha', '#30 Held 30'],
    ['Landed today · alpha', '#40 Landed 40'],
  ]);
  assert.ok(on.some((e) => e.label === 'Pause alpha' && e.act === 'project-toggle' && e.doAct === 'pause'));
  assert.ok(on.some((e) => e.label === 'Resume all projects' && e.act === 'machine-toggle' && e.doAct === 'resume'));
  assert.ok(on.some((e) => e.label === 'Push landed (alpha)' && e.act === 'push-landed' && e.repo === 'alpha'));
  assert.deepEqual(plain(on.filter((e) => e.group === 'Scope').map((e) => e.label)), [
    'Switch scope: All projects',
    'Switch scope: alpha',
    'Switch scope: beta',
  ]);
  assert.deepEqual(plain(on.filter((e) => e.group === 'Terminal').map((e) => e.label)), [
    'Open Foreman terminal (alpha)',
    'Open Fast lane terminal (alpha)',
    'Open Research lane terminal (alpha)',
    'Open Foreman terminal (beta)',
    'Open Fast lane terminal (beta)',
    'Open Research lane terminal (beta)',
  ]);

  const off = CT.paletteEntries(CT.PALETTE, {
    ...data,
    steered: { repo: 'alpha', mode: 'pause', state: 'running', unpushed: [] },
    machineState: 'running',
    terminalsOn: false,
  }, [], ref);
  assert.ok(off.some((e) => e.label === 'Resume alpha' && e.doAct === 'resume'));
  assert.ok(off.some((e) => e.label === 'Pause all projects' && e.doAct === 'pause'));
  assert.equal(off.some((e) => e.act === 'push-landed'), false, 'no Push landed without unpushed commits');
  assert.equal(off.some((e) => e.group === 'Terminal'), false, 'terminal actions hidden when terminals are off');
});

test('a held issue does not hide its unpushed card from Landed today in search', () => {
  const issue = { repo: 'alpha', issue: 50, title: 'Still open' };
  const entries = CT.paletteEntries([], {
    held: [issue],
    landed: [{ ...issue, card: 'c5-50' }],
  }, [], (c) => `#${c.issue}`);
  const hits = CT.paletteHits(entries, '#50');
  assert.ok(hits.some((e) => e.col === 'held' && e.issue === 50));
  assert.ok(hits.some((e) => e.landed === 'alpha/c5-50'));
});

// Bug it catches (#3876): paletteHits ranked unrelated view/rule labels ahead of exact #number matches or broke backtick stripping.
test('paletteHits ranks exact issue-number queries ahead of prefixes, title mentions, and unrelated labels', () => {
  const entries = [
    { label: 'Rules › 42 settings', group: 'Rules' },
    { label: '#99 Mentions `#42` in title', ref: '#99', title: 'Mentions `#42` in title', group: 'Held · alpha' },
    { label: '#420 Prefix match', ref: '#420', title: 'Prefix match', group: 'Queue · alpha' },
    { label: '#42 Exact match', ref: '#42', title: 'Exact match', group: 'On the belt · alpha' },
  ];
  assert.deepEqual(plain(CT.paletteHits(entries, '#42').map((e) => e.label)), [
    '#42 Exact match',
    '#420 Prefix match',
    '#99 Mentions `#42` in title',
  ]);
  assert.deepEqual(plain(CT.paletteHits(entries, '42').map((e) => e.label)), [
    '#42 Exact match',
    '#420 Prefix match',
    '#99 Mentions `#42` in title',
    'Rules › 42 settings',
  ]);
});

// Bug it catches: Command Palette search ignoring entry hint text (e.g. "Pinned at v1.60.0" or "Drift") when filtering update entries.
test('paletteHits matches hint text with backticks stripped', () => {
  const entries = [
    { label: 'Open Conveyor Update details', hint: 'Pinned at `v1.60.0` · Drift', group: 'Update' },
    { label: 'Rules › All projects', group: 'Configure' },
  ];
  assert.deepEqual(plain(CT.paletteHits(entries, 'v1.60.0').map((e) => e.label)), ['Open Conveyor Update details']);
  assert.deepEqual(plain(CT.paletteHits(entries, 'drift').map((e) => e.label)), ['Open Conveyor Update details']);
});

// Bug it catches (#4512): foremanHas must be ordered last, in a tone that asks for nothing, and stay visible under All and Blocked filters.
// Bug it catches (#4811): the Foreman's question fell under Pipeline & System Alerts and the Ops & Deps filter.
test('dockSections places the Foreman’s questions first and foremanHas last, and dockShows shows each under its filter', () => {
  const secs = plain(CT.dockSections(['foremanHas', 'foremanDone', 'blocked', 'alerts', 'asks', 'foremanAsks'], { foremanHas: 2, foremanDone: 1, blocked: 1, alerts: 1, asks: 0, foremanAsks: 1 }));
  assert.deepEqual(secs.map((s) => [s.key, s.title, s.tone, s.n]), [
    ['foremanAsks', 'Questions from the Foreman', 'warn', 1],
    ['asks', 'Active Asks', 'warn', 0],
    ['blocked', 'Blocked, no answer from the Foreman', 'bad', 1],
    ['alerts', 'Pipeline & System Alerts', 'bad', 1],
    ['foremanDone', 'Answered', 'ok', 1],
    ['foremanHas', 'Foreman has it', 'info', 2],
  ]);
  assert.equal(CT.dockShows('asks', 'foremanAsks'), true);
  assert.equal(CT.dockShows('blocked', 'foremanAsks'), false);
  assert.equal(CT.dockShows('all', 'foremanHas'), true);
  assert.equal(CT.dockShows('blocked', 'foremanHas'), true);
  assert.equal(CT.dockShows('asks', 'foremanHas'), false);
  assert.equal(CT.dockShows('alerts', 'foremanHas'), false);
  assert.equal(CT.dockShows('held', 'foremanHas'), false);
  // Bug it catches (#4512 E1): Blocked stays selectable when all blocked cards belong to the Foreman.
  const zero = CT.dockCounts({ blocked: 0 });
  assert.equal(CT.dockFilter('blocked', zero, 1), 'blocked');
  assert.equal(CT.dockFilter('blocked', zero, 0), 'all');
  assert.equal(CT.dockFilter('asks', zero, 1), 'all');
});

// Bug it catches (#4580): badges() always gave telemetry the tone 'bad' and could not distinguish Health warnings from
// faults (or keep Tests warnings separate from Health warnings), and screen-reader text always called them faults.
test('badges, healthCounts and healthSaid distinguish Health warnings from faults', () => {
  assert.deepEqual(plain(CT.badges({ faults: 0, healthWarnings: 2, warnings: 3 }).telemetry), [2, 'warn']);
  assert.deepEqual(plain(CT.badges({ faults: 0, healthWarnings: 2, warnings: 3 }).tests), [3, 'warn']);
  assert.deepEqual(plain(CT.badges({ faults: 1, healthWarnings: 1 }).telemetry), [2, 'bad']);
  assert.deepEqual(plain(CT.badges({ faults: 2 }).telemetry), [2, 'bad']);
  assert.equal(CT.badges({ faults: 0, healthWarnings: 0 }).telemetry, undefined);
  assert.deepEqual(plain(CT.healthCounts({ faults: '2', faultCount: '0' })), { faults: 0, warnings: 2, total: 2 });
  assert.deepEqual(plain(CT.healthCounts({ faults: '2', faultCount: '1' })), { faults: 1, warnings: 1, total: 2 });
  assert.deepEqual(plain(CT.healthCounts({ faults: '2' })), { faults: 2, warnings: 0, total: 2 });
  assert.deepEqual(plain(CT.healthCounts({ faults: '0', faultCount: '0' })), { faults: 0, warnings: 0, total: 0 });
  assert.deepEqual(plain(CT.healthCounts({ faults: '1.5', faultCount: '0' })), { faults: 0, warnings: 0, total: 0 });
  assert.equal(CT.healthSaid(0, 1), '1 Health warning');
  assert.equal(CT.healthSaid(0, 2), '2 Health warnings');
  assert.equal(CT.healthSaid(1, 0), '1 Health fault');
  assert.equal(CT.healthSaid(2, 0), '2 Health faults');
  assert.equal(CT.healthSaid(1, 1), '1 Health fault, 1 warning');
  assert.equal(CT.healthSaid(2, 3), '2 Health faults, 3 warnings');
  assert.equal(CT.healthSaid(0, 0), '');
});

// Bug it catches (#4583): FIGURES.queue had no umbrellas count, so the Umbrellas tab omitted both GitHub parents and
// split-into-cards issues from open.held[].sliceCards.
test('subFigures queue.umbrellas counts GitHub parents and deduplicated split-into-cards issues', () => {
  const read = (board) => (id) => (id === 'board' ? board : null);
  assert.equal(CT.subFigures('queue', { read: read({ open: { umbrellas: [{ issue: 40 }], held: [{ issue: 40, sliceCards: [{ card: 'a' }] }, { issue: 4564, sliceCards: [{ card: 'b' }] }, { issue: 4565, sliceCards: [] }, { issue: 4566 }] } }), count: () => null }).umbrellas, '2');
  assert.equal(CT.subFigures('queue', { read: read({ open: { umbrellas: null, held: [{ issue: 4564, sliceCards: [{ card: 'b' }] }] } }), count: () => null }).umbrellas, '1');
  assert.equal(CT.subFigures('queue', { read: read({ open: { umbrellas: null, held: null } }), count: () => null }).umbrellas, undefined);
});
