// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's shell rules that use no page (parts/ct-shell-rules.js, window.CT_SHELL), called with plain data:
// the destination each key opens, the Action Dock's fold on Plan, the Plan record's saved artifacts, and Start plan's
// seats, body and armed confirmation. The stepper's stages (planStages) are in dashboard-logic.plan.test.mjs, but for
// stage 3 from a record's mockup versions (PLAN_MOCKUP.savedOf), beside planSaved.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const src = readFileSync(new URL('../../dashboard/parts/ct-shell-rules.js', import.meta.url), 'utf8');
const ctx = { window: { DASH_BENCH_PAGES: [] }, URL };  // the Benchmarks views come from panels/index.js, loaded before it
vm.runInNewContext(src, ctx);
const CT = ctx.window.CT_SHELL;
// Its results copied into this realm: an object of the vm's realm has another Object.prototype, so deepEqual refuses it.
const plain = (x) => JSON.parse(JSON.stringify(x));
const PLAN = { id: '0123456789ab', planRev: 3, state: 'done' };
const SAVED = (o = {}) => ({ decision: false, mockup: false, review: false, filed: false, ...o });

// Bug it catches: DESTS out of the owner's order moves a shortcut (4 not Plan, 9 not Benchmarks), or 0 and other keys
// open one.
test('destByKey: 1 to 9 in the owner\'s order, 4 is Plan, 9 is Benchmarks, any other key none', () => {
  assert.deepEqual(['1', '2', '3', '4', '5', '6', '7', '8', '9'].map((k) => CT.destByKey(k)[0]),
    ['live', 'queue', 'belt3d', 'plan', 'rules', 'tests', 'selfheals', 'telemetry', 'benchmarks']);
  ['0', '10', 'n', '', null].forEach((k) => assert.equal(CT.destByKey(k), null, `key ${k}`));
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

// Bug it catches (review E1 of the Open Mockup lab fix): a batch that needs no mockup saves mockup: true with no
// version, and with D-02 cleared the stage button and Next stage opened a Mockup lab with no version to show; while a
// plan that lists mockup v1 must still open it with D-02 unpicked.
test('PLAN_MOCKUP.savedOf: stage 3 opens before every pick only on a listed mockup version', () => {
  // Its rules reach no page until el() draws; it adds a window listener as it loads.
  const mctx = { window: { CT_SHELL: CT, addEventListener: () => {} } };
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-mockup.js', import.meta.url), 'utf8'), mctx);
  const rec = (mockups) => ({ ...PLAN, saved: SAVED({ mockup: true, review: true }), mockups });  // D-02 unpicked
  const open3 = (mockups) => CT.planStages(mctx.window.PLAN_MOCKUP.savedOf(rec(mockups)), 3).at === 3;
  assert.equal(open3([{ name: 'v1', sha256: 'c'.repeat(64) }]), true, 'mockup v1 opens stage 3');
  assert.equal(open3([]), false, 'no version: stage 3 stays shut');
  assert.equal(open3([{ name: 'v1', sha256: 'not-a-sha' }]), false, 'a version the lab cannot read: stage 3 stays shut');
});

// A Rules role as the Rules part gives it (modelSettings.<role>): Claude lists no models (the pack's allowed does).
const ROLE = { agent: 'claude', model: 'claude-opus-5-5', effort: 'max', allowed: { claude: ['claude-opus-5-5'] }, missing: null,
  clis: { claude: { models: null, efforts: ['low', 'high', 'max'] }, codex: { models: ['gpt-6.1-sol'], efforts: ['minimal', 'low', 'high'] },
    opencode: { models: ['prov/m-2'], efforts: ['low', 'medium'] } } };
// The Rules part's planModels: the models a plan runs on Claude and Codex (MODELS0), not the host's Codex list.
const PM = { claude: ['claude-opus-5-5'], codex: ['gpt-6.2-sol'] };

// Bug it catches: an effort the new CLI does not take kept (the host refuses the start), or a fallback that skips high.
test('planSeatMove: an effort the new CLI lacks becomes high, else the last one it takes', () => {
  const seat = CT.planSeatOf(ROLE);
  assert.deepEqual(plain(CT.planSeatMove(ROLE, seat, { cli: 'codex' }, PM)), { cli: 'codex', model: 'gpt-6.2-sol', effort: 'high', other: false });
  assert.deepEqual(plain(CT.planSeatMove(ROLE, seat, { cli: 'opencode' }, PM)), { cli: 'opencode', model: 'prov/m-2', effort: 'medium', other: false });
});

// Bug it catches: a Codex seat offered the host's or the pack's Codex models, which `plan start` refuses (planseat()
// takes MODELS0's alone), and its MODELS0 models left out; or Other… offered for a CLI that takes no name typed in.
test('planRoster: a Claude or Codex seat picks from planModels alone, and one off that list cannot start', () => {
  const codex = CT.planRoster(ROLE, { cli: 'codex', model: 'gpt-6.2-sol' }, PM);
  assert.deepEqual(plain([codex.models, codex.typed, codex.cannot]), [['gpt-6.2-sol'], false, null]);
  const host = CT.planRoster(ROLE, { cli: 'codex', model: 'gpt-6.1-sol', other: true }, PM);
  assert.deepEqual(plain([host.unlisted, host.other]), [true, false]);
  assert.match(host.cannot, /a plan runs codex on gpt-6.2-sol, not gpt-6.1-sol/);
  assert.match(CT.planRoster(ROLE, { cli: 'codex', model: 'gpt-6.2-sol' }, null).cannot, /names no codex models a plan runs on/);
  assert.equal(CT.planRoster(ROLE, { cli: 'opencode' }, PM).typed, true, 'OpenCode takes a name typed in');
});

// Bug it catches: an OpenCode role in force as opencode:<provider>/<model> shown "(not listed)" beside the same model
// its roster lists bare, as the Rules picker strips the mark and Plan did not.
test('planSeatOf: an OpenCode model in force is its roster\'s bare name', () => {
  const role = { ...ROLE, agent: 'opencode', model: 'opencode:prov/m-2', effort: 'low' };
  const seat = CT.planSeatOf(role);
  assert.equal(seat.model, 'prov/m-2');
  assert.equal(CT.planRoster(role, seat, PM).unlisted, false);
});

// Bug it catches: Resume plan offered on a plan whose last turn has its answer (`plan resume` refuses it) or on a live
// run; or kept from one whose run failed, stopped or timed out before it answered.
test('planResumable: only a plan whose last run ended with no answer', () => {
  assert.deepEqual(['new', 'failed', 'stopped', 'timed out', 'done', 'running', '', null].map((state) => CT.planResumable({ ...PLAN, state })),
    [true, true, true, true, false, false, false, false]);
  assert.equal(CT.planResumable(null), false);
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
  assert.match(CT.planStartBody({ source: 'issue', record: ' ', brief: 'x', planner }, ROLE).error, /Name the GitHub issue/);
  assert.deepEqual(plain(CT.planStartBody({ source: 'issue', record: '#12', brief: 'x', planner }, ROLE).body),
    { cli: 'opencode', model: 'opencode:prov/m-2', effort: 'medium', message: 'From GitHub issue #12:\n\nx' });
  // A cached custom model must not start a paid plan after it leaves the host roster.
  assert.match(CT.planStartBody({ brief: 'x', planner: { ...planner, model: 'prov/gone', other: true } }, ROLE).error, /listed model/);
});

// Bug it catches: a source's records read from another project (the Rules part of the project steered, or a Foreman
// note of a project it shares a Foreman with), issues read from the Board part (a second source of the Rules part's
// open.issues), two notes of one time and card given one id (the second could not be picked), or a list not read
// shown as empty.
test('planRecords: each source lists project repo\'s own records, each id once; null when its part is not read', () => {
  const steered = { repo: 'a', open: { issues: [{ issue: 1, title: 'A one' }] }, others: { b: { repo: 'b', open: { issues: [{ issue: 7, title: ' B seven ' }, { issue: 'x' }] } } } };
  const note = { at: '2026-12-07T10:00:00Z', card: 'c1-5', text: 'Loop drops a card' };
  const health = { pluginBugs: [{ repo: 'a', file: '~/f/plugin-bugs.md', notes: [{ ...note, text: 'Not b' }] },
    { repo: 'b', file: '~/f/plugin-bugs.md', notes: [note, { ...note, text: 'Second' }, { at: null, card: '-', text: 'Bare' }] }] };
  const rules = { repo: 'b', researchReports: [{ path: 'reports/q.md', title: 'Queue latency' }, { path: '' }] };
  assert.deepEqual(plain(CT.planRecords('issue', { rules: steered }, 'b')), [{ id: '#7', label: '#7 B seven', brief: 'Plan GitHub issue #7: B seven' }]);
  assert.equal(CT.planRecords('issue', { board: steered }, 'b'), null, 'the Board part is not the source of the issue list');
  assert.deepEqual(plain(CT.planRecords('report', { rules }, 'b')),
    [{ id: 'reports/q.md', label: 'Queue latency (reports/q.md)', brief: 'Plan from research report reports/q.md: Queue latency' }]);
  assert.deepEqual(plain(CT.planRecords('note', { health }, 'b')).map((r) => [r.id, r.brief]),
    [['2026-12-07T10:00:00Z · card c1-5', 'Loop drops a card'], ['2026-12-07T10:00:00Z · card c1-5 (2)', 'Second'], ['Bare', 'Bare']]);
  assert.deepEqual(['issue', 'report', 'note'].map((k) => CT.planRecords(k, {}, 'b')), [null, null, null]);
  assert.equal(CT.planRecords('prompt', { health, rules: steered }, 'b'), null);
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
