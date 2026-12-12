// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Plan destination (index.html): destination 4 of the strip (parts/ct-shell-rules.js DESTS), the
// Action Dock's fold on it (parts/ct-shell.js apply(), CT_SHELL.dockMove) and the Guided Stepper of parts/plan-page.js,
// whose stages open only once the stage before has its saved artifact, and its stage 1, Start plan, with its seats and
// the confirmation dialog bound to the plan's planRev. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, full, cases, cssAt, advance, $, LIST } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const key = (w, k) => w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: k, bubbles: true, cancelable: true }));
const dest = (w) => w.document.documentElement.dataset.ctDest;
const dockShown = (w) => !$(w, '#action-dock').hidden;
// A plan record as `conveyor.sh plan list` gives it (lib/planrun.sh plan.json, with spent).
const PLAN = { id: '0123456789ab', planRev: 1, cli: 'claude', model: 'claude-opus-5-5', effort: 'high', planusd: 5, state: 'done', run: 1, created: '2026-12-08T05:00:00Z', updated: '2026-12-08T05:01:00Z', reason: '', spent: 0.12 };
// A plan whose last run failed before it answered: one the user may run again (CT_SHELL.planResumable).
const FAILED = { ...PLAN, state: 'failed', reason: 'exit 1' };
const reply = (list) => () => ({ ok: true, status: 200, json: () => Promise.resolve(list) });
// The page at query with the snapshot d, each project's plan list from plans ({repo: [records]}; none: no plan).
// A POST to api/plans… (start, resume, stop) is kept in w.planPosts and answered 202 with a new plan's id. The Rules
// part's planModels (MODELS0) lists a Codex model the host's list lacks, so a seat shows which list it reads. The
// records Start plan lists: an open issue and a research report (the Rules part) and a Foreman note of this project
// and one of another (the Health part). The Board part has no open issues, so an issue list read from it (a second
// source of the Rules part's own open.issues) lists none.
const REPORT = { path: 'reports/2026-12-06/audit.md', title: 'Webhook failure audit' };
const NOTE = { at: '2026-12-07T10:00:00Z', card: 'c1-57', text: 'The retry loop drops a card', line: '- 2026-12-07T10:00:00Z · card c1-57 · The retry loop drops a card' };
async function page(query, plans = {}, d = full(), talk) {
  d.panels.rules.data.planModels = { claude: ['claude-opus-5-5', 'claude-sonnet-5-5'], codex: ['gpt-6.2-sol', 'gpt-6.1-sol'] };
  d.panels.rules.data.researchReports = [REPORT];
  d.panels.rules.data.open = { count: 1, issues: [{ repo: 'sample', issue: 41, title: 'Slow release note scan', labels: [] }] };
  d.panels.board.data.open = null;
  d.panels.health.data.pluginBugs = [{ repo: 'sample', projects: ['sample'], count: 1, file: '~/fm/plugin-bugs.md', url: null, notes: [NOTE] },
    { repo: 'other', projects: ['other'], count: 1, file: '~/fo/plugin-bugs.md', url: null, notes: [{ ...NOTE, text: 'Not this project' }] }];
  const w = v2({ query }), fetch = w.fetch;
  w.plansReply = (url) => reply(plans[new URLSearchParams(url.split('?')[1]).get('repo')] || [])();
  if (talk) w.talkReply = () => ({ messages: talk });
  w.planPosts = [];
  w.fetch = (url, opt) => {
    if (!opt || !/^api\/plans(\/|$)/.test(url)) return fetch(url, opt);
    w.planPosts.push({ url, body: JSON.parse(opt.body) });
    return Promise.resolve({ ok: true, status: 202, text: () => Promise.resolve('{"plan":"fedcba987654","run":1,"runId":"fedcba987654.1"}') });
  };
  deliver(w, d);
  await settle(); await settle();
  if (query === '?tab=plan') {
    if (plans.sample?.length) {
      $(w, '.plan-resume-row .btn').click();
      step(w, 1).click();
    } else $(w, '#plan-new').click();
  }
  return w;
}
const step = (w, n) => $(w, `#plan-stage-${n}`);
function newPlan(w) {
  $(w, '#plan-back').click();
  $(w, '#plan-new').click();
}
const at = (w) => $(w, '.plan-studio [aria-current="step"]').dataset.stage;

// Bug it catches: the strip drawn out of the owner's order, or a key that opens a destination other than the one at
// its place in the strip (4 not Plan, 9 not Benchmarks).
test('the strip draws the owner\'s order, keys 1 to 9 open it in that order, and 4 opens Plan', async () => {
  const w = await page('?tab=overview');
  const want = ['live', 'queue', 'belt3d', 'plan', 'rules', 'tests', 'selfheals', 'telemetry', 'benchmarks'];
  assert.deepEqual([...$(w, '#top-nav').children].map((b) => b.dataset.nav), want, 'the drawn strip');
  assert.deepEqual([...w.document.querySelectorAll('#top-nav .nav-name')].map((s) => s.textContent),
    ['Live Floor', 'Queue', '3D View', 'Plan', 'Rules', 'Tests', 'Self-heals', 'Telemetry', 'Benchmarks'], 'the strip\'s names');
  want.forEach((d, i) => { key(w, String(i + 1)); assert.equal(dest(w), d, `key ${i + 1}`); });
  key(w, '4');
  assert.equal(dest(w), 'plan', 'key 4');
  assert.equal(new URL(w.location.href).searchParams.get('tab'), 'plan');
  assert.ok($(w, '#nav-plan').classList.contains('active'), 'the strip marks Plan');
  assert.ok($(w, '#panel-plan .plan-resume'), 'Plan opens on Saved plans');
});

// Bug it catches: the dock stays open over the stepper, n stops toggling it on Plan, or leaving Plan opens a dock
// that was closed before (or keeps closed one that was open).
test('entering Plan folds the Action Dock, n still toggles it, and leaving puts it back as it was', async () => {
  const w = await page('?tab=overview');
  assert.ok(dockShown(w), 'the dock starts open');
  key(w, '4');
  assert.ok(!dockShown(w), 'Plan folds the dock');
  key(w, 'n');
  assert.ok(dockShown(w), 'n shows it on Plan');
  key(w, 'n');
  key(w, '1');
  assert.ok(dockShown(w), 'leaving Plan opens the dock that was open before it');
  key(w, 'n');
  key(w, '4');
  key(w, '1');
  assert.ok(!dockShown(w), 'leaving Plan keeps closed the dock that was closed before it');
});

// Bug it catches: a stage opened by a click alone, with no saved plan record: Decisions is reachable from the rail
// or Next before Start plan has saved the plan.
test('with no saved plan the stages after Start plan cannot be opened', async () => {
  const w = await page('?tab=plan');
  assert.equal(at(w), '1');
  assert.ok(step(w, 2).disabled, 'Decisions is shut');
  assert.ok($(w, '#plan-next').disabled, 'Next is shut');
  step(w, 2).click(); $(w, '#plan-next').click();
  assert.equal(at(w), '1', 'no click moves on');
  assert.match($(w, '.plan-stepper').textContent, /0\/5 stages met/);
});

// Bug it catches: the later .onboard-foot rule (justify-content: flex-end) winning over Plan's, which bunched Previous,
// the line and Next at the right of the foot. ct-shell.css at a wide window (cssAt) in a style element: jsdom lays
// nothing out, but it applies the rules.
test('the stepper foot spaces its controls across the row', async () => {
  const w = await page('?tab=plan'), s = w.document.createElement('style');
  s.textContent = cssAt(1440); w.document.head.append(s);
  assert.equal(w.getComputedStyle($(w, '.plan-foot')).justifyContent, 'space-between');
});

// Bug it catches: inspecting the mockup counts as saving decisions and unlocks Next.
test('a saved plan opens Decisions without unlocking the next action', async () => {
  const w = await page('?tab=plan', { sample: [PLAN] });
  assert.ok(!step(w, 2).disabled, 'Decisions opens');
  assert.ok(!step(w, 3).disabled, 'Mockup can be inspected');
  $(w, '#plan-next').click();
  assert.equal(at(w), '2');
  assert.ok(step(w, 1).classList.contains('plan-step-done'), 'Start plan is done from the saved record');
  assert.ok($(w, '#plan-next').disabled, 'Next is shut until a decision is saved');
  assert.match($(w, '.plan-stepper').textContent, /1\/5 stages met/);
});

// Bug it catches: one draft shared by every project: the stage picked on one project shows on the project steered next.
test('each project keeps its own draft across steering', async () => {
  const d = full(), r = d.panels.rules.data;
  d.panels.machine.data.repos = ['sample', 'b'];
  r.repos = ['sample', 'b']; r.others = { b: { ...JSON.parse(JSON.stringify(r)), repo: 'b', repos: undefined, others: undefined } };
  const w = await page('?tab=plan', { sample: [PLAN], b: [{ ...PLAN, id: 'ba9876543210' }] }, d);
  $(w, '#plan-next').click();
  assert.equal(at(w), '2');
  $(w, '[data-act="steer-project"][data-project="b"]').click();
  await settle(); await settle();
  assert.equal($(w, '.plan-studio').dataset.repo, 'b');
  assert.ok($(w, '.plan-resume'), 'b starts on its own saved list');
  $(w, '[data-act="steer-project"][data-project="sample"]').click();
  await settle();
  assert.equal(at(w), '2', 'sample keeps its stage');
});

// Bug it catches: on the live feed, whose snapshot holds no other project's Rules part, steering showed the first
// project's draft (its Decisions stage) under the new project until GET part answered, as Plan did not wait for it.
test('on the live feed Plan waits for the steered project\'s Rules part, then shows that project\'s own draft', async () => {
  const d = full(), r = d.panels.rules.data;
  d.panels.machine.data.repos = ['sample', 'b'];
  const b = { ...JSON.parse(JSON.stringify(r)), repo: 'b' };
  delete b.repos; delete b.others;
  r.repos = ['sample', 'b']; r.others = {};
  const w = v2({ feed: true, query: '?tab=plan' });
  w.plansReply = () => reply([PLAN])();
  let answer;
  const asked = new Promise((ok) => { answer = ok; });
  w.partBody = (url) => (url === 'part?repo=b&tab=rules' ? { panels: { rules: { error: null, data: b } } } : null);
  const fetch = w.fetch;
  // Holds b's part until the case lets it go: the wait is the moment the old draft showed.
  w.fetch = (url, opt) => (/^part\?repo=b&/.test(url) ? asked.then(() => fetch(url, opt)) : fetch(url, opt));
  const es = w.sources[0];
  es.readyState = 1; es.emit('open'); es.emit('snapshot', d);
  await settle(); await settle();
  $(w, '.plan-resume-row .btn').click();
  assert.equal(at(w), '2');
  $(w, '[data-act="steer-project"][data-project="b"]').click();
  await settle();
  assert.ok(!$(w, '#panel-plan .plan-studio'), 'no stepper is drawn while b\'s part is asked for');
  answer(); await settle(); await settle();
  assert.equal($(w, '.plan-studio').dataset.repo, 'b');
  assert.ok($(w, '.plan-resume'), 'b shows its own saved list');
});

// Bug it catches: Plan reading the Board part too (board in its reads), so on the live feed each steer asked for the
// project's Overview part (GET part?tab=overview) for open issues that the Rules part it waits for already holds.
test('on the live feed Plan asks for the steered project\'s Rules part alone, and lists its issues from it', async () => {
  const d = full(), r = d.panels.rules.data;
  d.panels.machine.data.repos = ['sample', 'b'];
  Object.assign(d.panels.board.data, { repos: ['sample', 'b'], others: {} });
  const b = { ...JSON.parse(JSON.stringify(r)), repo: 'b', open: { count: 1, issues: [{ repo: 'b', issue: 7, title: 'Only in b', labels: [] }] } };
  delete b.repos; delete b.others;
  r.repos = ['sample', 'b']; r.others = {};
  // No Needs you dock: it asks for the Overview part on every tab (app.alsoAsks), which would hide Plan's own ask.
  const w = v2({ feed: true, query: '?tab=plan', list: LIST.filter((id) => id !== 'needs') });
  w.plansReply = () => reply([])();
  w.partBody = (url) => (url === 'part?repo=b&tab=rules' ? { panels: { rules: { error: null, data: b } } } : null);
  const es = w.sources[0];
  es.readyState = 1; es.emit('open'); es.emit('snapshot', d);
  await settle();
  $(w, '[data-act="steer-project"][data-project="b"]').click();
  await settle(); await settle();
  $(w, '#plan-new').click();
  $(w, '#plan-src-issue').click();
  assert.deepEqual(Array.from($(w, '#plan-record').options, (o) => o.textContent), ['Choose a record…', '#7 Only in b']);
  assert.deepEqual((w.partAsks || []).filter((u) => /[?&]repo=b&/.test(u)), ['part?repo=b&tab=rules'], 'no Overview part is asked for');
});

// Bug it catches: the plan list read again only when the Rules part changed, so on an idle project a plan started from
// conveyor.sh never showed in Saved plans.
test('the same Rules part again reads the plan list once it is 30 s old', async () => {
  const d = full();
  const w = await page('?tab=plan', {}, d);
  $(w, '#plan-back').click();
  assert.ok(!$(w, '.plan-resume-row'));
  w.plansReply = () => reply([PLAN])();
  w.clock += 31000;
  next(w, d); await settle(); await settle();
  assert.ok($(w, `#plan-resume-${PLAN.id}`), 'the plan started since is listed');
});

// ---- Stage 1, Start plan ----
const type = (w, sel, v) => { const f = $(w, sel); f.value = v; f.dispatchEvent(new w.Event('input', { bubbles: true })); };
const choose = (w, sel, v) => { const f = $(w, sel); f.value = v; f.dispatchEvent(new w.Event('change', { bubbles: true })); };
const barText = (w) => $(w, '#plan-bar').textContent;

// Bug it catches: a brief of spaces sent to the planner (a paid run on no task), or armed for confirmation.
test('Start plan refuses a blank brief: the bar says why and nothing is armed or sent', async () => {
  const w = await page('?tab=plan');
  type(w, '#plan-brief', '   \n ');
  $(w, '#plan-start').click();
  assert.match(barText(w), /Write a brief before you start a plan/);
  assert.ok(!$(w, '#plan-confirm'), 'no confirmation is armed');
  assert.deepEqual(w.planPosts, []);
});

// Bug it catches: Start plan sent as a resume of the open plan (its old state), or Run turn again sent as a new plan;
// and the brief kept after a start, so the next plan starts from the last one's draft.
test('Start plan makes a new plan from a fresh draft, apart from Run turn again of a saved one', async () => {
  const w = await page('?tab=plan', { sample: [FAILED] });
  newPlan(w);
  type(w, '#plan-brief', 'Add a retry list');
  $(w, '#plan-start').click();
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts.map((p) => JSON.parse(JSON.stringify(p))), [{ url: 'api/plans',
    body: { repo: 'sample', cli: 'claude', model: 'claude-opus-5-5', effort: 'high', message: 'Add a retry list' } }]);
  assert.equal($(w, '#plan-brief').value, '', 'the draft is fresh after the start');
  assert.match(barText(w), /Started plan fedcba987654, run 1/);
  $(w, '#plan-back').click();
  $(w, '.plan-resume-row .btn').click();
  $(w, `#plan-rerun-${PLAN.id}`).click();
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.deepEqual(JSON.parse(JSON.stringify(w.planPosts[1])), { url: `api/plans/${PLAN.id}/resume`, body: { repo: 'sample', rev: 1 } });
});

// Issue 3237 (C8). Bug it catches: the answer of a start the server took cleared the brief, so text typed in it while
// the start was in flight was lost with no word. The start's answer is held on a promise until the text is typed.
test('a brief edited while Start plan is in flight keeps the edit when the start is taken', async () => {
  const w = await page('?tab=plan', { sample: [FAILED] }), post = w.fetch;
  newPlan(w);
  let go;
  const held = new Promise((r) => { go = r; });
  w.fetch = (url, opt) => (opt && url === 'api/plans' ? held.then(() => post(url, opt)) : post(url, opt));
  type(w, '#plan-brief', 'Add a retry list');
  $(w, '#plan-start').click();
  $(w, '#plan-confirm').click();
  await settle();
  type(w, '#plan-brief', 'Add a retry list, and its backoff');
  go();
  await settle(); await settle();
  assert.equal(w.planPosts.length, 1, 'the start was sent');
  assert.equal($(w, '#plan-brief').value, 'Add a retry list, and its backoff', 'the edit made in flight is kept');
});

// Bug it catches: a CLI switch that resets the effort the owner picked, though the new CLI takes it.
test('a Planner CLI switch keeps an effort the new CLI takes', async () => {
  const w = await page('?tab=plan');
  choose(w, '#plan-planner-effort', 'low');
  choose(w, '#plan-planner-cli', 'codex');
  assert.equal($(w, '#plan-planner-model').value, 'gpt-6.2-sol', 'the new CLI starts on the first model a plan runs on it');
  assert.equal($(w, '#plan-planner-effort').value, 'low');
});

// Bug it catches: the Planner seat with no price beside its name, a price that is not the pack's row of its model
// (the built-in row shown over the pack's), or an unpriced model with a made-up price in place of "No price (not listed)".
test('the Planner seat shows its model\'s price per 1M tokens, or No price (not listed)', async () => {
  const d = full(), rate = (m, i, o) => ({ model: m, input: i, output: o, cacheRead: i / 10 });
  d.panels.rules.data.prices = { builtIn: [rate('claude-opus-5-5', 4, 20)], aliases: {}, names: {},
    overrides: { 'claude-opus-5-5': { input: 5, output: 25, cacheRead: 0.5 } }, seen: [], missing: [] };
  const w = await page('?tab=plan', {}, d), price = () => $(w, '#plan-planner-cli').parentElement.querySelector('.plan-seat-price');
  assert.equal(price().textContent, '$5 / $25 per 1M', 'the pack\'s row of claude-opus-5-5');
  assert.equal(price().previousElementSibling.textContent, 'Planner', 'the price is at the right of the strong Planner');
  choose(w, '#plan-planner-model', 'claude-sonnet-5-5');
  assert.equal(price().textContent, 'No price (not listed)', 'claude-sonnet-5-5 has no row');
  // Bug it catches: a name typed in Other… with a trailing space priced as typed, so it missed the row of the model
  // Start plan sends (trimmed, opencode:<model>).
  d.panels.rules.data.prices.overrides['opencode:acme/coder-9'] = { input: 3, output: 15, cacheRead: 0.3 };
  const w2 = await page('?tab=plan', {}, d), price2 = () => $(w2, '#plan-planner-cli').parentElement.querySelector('.plan-seat-price');
  choose(w2, '#plan-planner-cli', 'opencode');
  choose(w2, '#plan-planner-model', '*other');
  type(w2, '#plan-planner-other', 'acme/coder-9 ');
  $(w2, '#plan-planner-other').dispatchEvent(new w2.Event('change', { bubbles: true }));  // the field's blur
  assert.equal(price2().textContent, '$3 / $15 per 1M', 'the row of opencode:acme/coder-9');
});

// Bug it catches: leaving an edited Other… field by a click on Start plan redrew the page on the field's change,
// between mouse down and mouse up, so Start plan was replaced and the click lost: no confirmation opened.
test('a click on Start plan that leaves the Other… field keeps its button and arms the start', async () => {
  const w = await page('?tab=plan');
  type(w, '#plan-brief', 'Add a retry list');
  choose(w, '#plan-planner-cli', 'opencode');  // a CLI that takes a model typed in (Other…)
  choose(w, '#plan-planner-model', '*other');
  type(w, '#plan-planner-other', 'acme/coder-9');
  const b = $(w, '#plan-start');
  b.dispatchEvent(new w.MouseEvent('mousedown', { bubbles: true }));
  $(w, '#plan-planner-other').dispatchEvent(new w.Event('change', { bubbles: true }));  // the field's blur
  assert.ok(b.isConnected, 'Start plan stays in the page while the press is held');
  b.dispatchEvent(new w.MouseEvent('mouseup', { bubbles: true }));
  b.click();
  await settle();
  assert.match(barText(w), /Confirm \(no plan yet\):Start a new plan on opencode · opencode:acme\/coder-9/);
  assert.equal($(w, '#plan-planner-other').value, 'acme/coder-9', 'the redraw after the press keeps the model typed');
});

// Bug it catches: a confirmation armed on one revision of the plan run after the plan changed under it.
test('an armed confirmation ends when the plan\'s planRev changes, and nothing is sent', async () => {
  const d = full();
  const w = await page('?tab=plan', { sample: [FAILED] }, d);
  $(w, `#plan-rerun-${PLAN.id}`).click();
  assert.match(barText(w), /Confirm \(plan 0123456789ab at rev 1\)/);
  w.plansReply = () => reply([{ ...FAILED, planRev: 2 }])();
  w.clock += 31000;
  next(w, d); await settle(); await settle();
  assert.ok(!$(w, '#plan-confirm'), 'the armed confirmation is gone');
  assert.match(barText(w), /The plan changed since you armed "Run the last turn of plan 0123456789ab again" \(now plan 0123456789ab at rev 2\)/);
  assert.deepEqual(w.planPosts, []);
});

// Bug it catches: Confirm and run checked the rev against the list the Board keeps for up to 30 s, so a start armed
// while a run was live still started a paid run once that run had ended (a new planRev) inside that window.
test('Confirm and run reads the plan list again and sends nothing once the rev changed there', async () => {
  const w = await page('?tab=plan', { sample: [{ ...PLAN, state: 'running', planRev: 2 }] });
  newPlan(w);
  type(w, '#plan-brief', 'Add a retry list');
  $(w, '#plan-start').click();
  assert.match(barText(w), /Confirm \(plan 0123456789ab at rev 2\)/);
  w.plansReply = () => reply([{ ...PLAN, planRev: 3 }])();  // the run ended: no list refresh, no clock move
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts, []);
  assert.match(barText(w), /The plan changed since you armed "Start a new plan on claude · claude-opus-5-5 · high" \(now plan 0123456789ab at rev 3\)/);
});

// Bug it catches: Run turn again offered on a plan whose last turn has its answer, which `plan resume` refuses.
test('a plan that answered has no Run turn again', async () => {
  const w = await page('?tab=plan', { sample: [PLAN] });
  assert.match($(w, '.plan-head').textContent, /0123456789ab/);
  assert.ok(!$(w, `#plan-rerun-${PLAN.id}`));
});

test('Stop run and Stop review target only the open plan and refuse replacement jobs even at the same rev', async () => {
  const live = { ...PLAN, state: 'running', round: { state: 'running', round: 2 } };
  const other = { ...live, id: 'ba9876543210' };
  const w = await page('?tab=plan', { sample: [live, other] });
  $(w, '#plan-back').click();
  $(w, `#plan-resume-${live.id}`).click();
  assert.ok(!$(w, `#plan-stop-${other.id}`));
  const stop = async (label, next) => {
    const target = [...w.document.querySelectorAll('.plan-bar-run button')].find((b) => b.textContent === label);
    target.click();
    const confirm = $(w, '#plan-confirm');
    assert.equal(confirm.textContent, 'Confirm action');
    w.plansReply = () => reply([next, other])();
    confirm.click();
    await settle(); await settle();
  };
  await stop('Stop run', live);
  assert.deepEqual(w.planPosts[0].body, { repo: 'sample', run: 1, rev: 1 });
  const newer = { ...live, run: 3 };
  await stop('Stop run', newer);
  await stop('Stop review', { ...newer, round: { state: 'running', round: 4 } });
  assert.equal(w.planPosts.length, 1);
  assert.match(barText(w), /run 3, is running/);
  assert.match(barText(w), /review round 4, is running/);
});

test('A changed host or read-only refresh cannot send a pending retry', async () => {
  const d = full(), w = await page('?tab=plan', { sample: [FAILED] }, d);
  const retry = () => $(w, `#plan-rerun-${PLAN.id}`).click();
  retry();
  d.panels.health.data.host = { name: 'second.example.com' };
  next(w, d);
  await settle();
  assert.ok(!$(w, '#plan-confirm'), 'the old host owned the confirmation');
  retry();
  w.plansReply = () => ({ ...reply([FAILED])(), headers: { get: () => 'read' } });
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts, []);
  assert.ok($(w, `#plan-rerun-${PLAN.id}`).disabled);
});

test('A lost reply keeps retry disabled until the Board reads whether the turn started', async () => {
  const w = await page('?tab=plan', { sample: [FAILED] });
  const fetch = w.fetch, id = `#plan-rerun-${PLAN.id}`;
  let finish;
  const pending = new Promise((done) => { finish = done; });
  w.fetch = (url, opts) => {
    if (!url.endsWith('/resume')) return fetch(url, opts);
    w.plansReply = () => pending;
    return Promise.reject(new Error('timeout'));
  };
  $(w, id).click();
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.ok($(w, id).disabled);
  finish(reply([{ ...PLAN, planRev: 2, run: 2, state: 'running' }])());
  await settle(); await settle();
  assert.ok(!$(w, id));
  assert.ok($(w, `#plan-stop-${PLAN.id}`));
});

test('Cancel and Close restore focus without buying a retry', async () => {
  const w = await page('?tab=plan', { sample: [FAILED] });
  for (const label of ['Cancel', 'Close']) {
    const id = `#plan-rerun-${PLAN.id}`, retry = $(w, id);
    assert.equal(retry.textContent, 'Retry last turn');
    retry.focus();
    retry.click();
    const dialog = $(w, 'dialog[open]');
    assert.equal(w.document.activeElement, $(w, '#plan-confirm'));
    assert.match(dialog.textContent, /sample.*0123456789ab at rev 1.*Final cost unknown.*\$0\.12.*\$5\.00/);
    [...dialog.querySelectorAll('button')].find((b) => b.textContent === label).click();
    assert.equal(w.document.activeElement, $(w, id));
    assert.ok(!$(w, 'dialog[open]'));
  }
  assert.deepEqual(w.planPosts, []);
});

// Bug it catches: Brief loses the original text, New plan reuses the capped brief or Check reviewers hides the seats.
test('Brief opens the original at each spend, including zero and cap, and recovery opens the right form', async () => {
  const plans = ['1.62', '0.00', '0.21', '0.32', '0.53', '0.74', '5.00', '0.80'].map((cost, i) => ({
    ...PLAN, id: String(i + 1).padStart(12, '0'), spent: Number(cost), seatsMax: 6,
    saved: { decision: true, mockup: false, review: false, filed: false },
    round: i === 7 ? { state: 'failed', round: 1 } : null,
  }));
  const w = await page('?tab=plan', { sample: plans }, full(), [{ role: 'user', run: 1, text: 'Keep filters' }]);
  for (const p of plans) {
    $(w, '#plan-back').click();
    $(w, `#plan-resume-${p.id}`).click();
    step(w, 2).click();
    const brief = step(w, 1);
    assert.equal(brief.getAttribute('aria-label'), `Brief $${p.spent.toFixed(2)}`);
    brief.click();
    await settle();
    assert.match($(w, '#plan-original').textContent, /Keep filters/);
    if (p.spent === 5) {
      const start = $(w, '#plan-at-cap');
      assert.equal(start.textContent, 'New plan');
      start.click();
      assert.equal($(w, '#plan-brief').value, '');
    }
  }
  const check = $(w, '#plan-check-reviewers');
  assert.equal(check.textContent, 'Check reviewers');
  check.click();
  assert.ok($(w, '#plan-rv-lens-1'));
  assert.deepEqual(w.planPosts, []);
});

// Bug it catches: a style attribute in Stage 1 (the mockup's inline styles copied), or a server's text drawn as HTML;
// and a record typed for one source kept for the next (an issue number sent as a research report).
test('Stage 1 draws no inline style, and a plan\'s text shows as text', async () => {
  const w = await page('?tab=plan', { sample: [{ ...PLAN, title: '<img src=x>' }] });
  const p = $(w, '#panel-plan');
  assert.ok(!p.querySelector('img') && p.textContent.includes('<img src=x>'));
  newPlan(w);
  $(w, '#plan-src-issue').click();
  choose(w, '#plan-record', '#41');
  $(w, '#plan-src-report').click();
  assert.equal($(w, '#plan-record').value, '', 'a new source starts with no record');
  choose(w, '#plan-record', REPORT.path);
  type(w, '#plan-brief', 'Plan it');
  choose(w, '#plan-rv1-cli', 'opencode');  // a CLI that takes a model typed in (Other…)
  choose(w, '#plan-rv1-model', '*other');
  $(w, '#plan-start').click();
  assert.ok($(w, '#plan-record') && $(w, '#plan-rv1-other') && $(w, '#plan-confirm'), 'the record, Other… field and bar are drawn');
  assert.deepEqual(Array.from(p.querySelectorAll('[style]'), (e) => e.outerHTML.slice(0, 80)), []);
});

// Bug it catches: GitHub issue, Research report and Foreman note showed a text field, so the owner typed the record
// and the brief by hand; the mockup lists the project's records (M1773-1779), and a pick fills the brief (M1862-1865).
// Also: the open issues read from the Board part, a second source of the Rules part's open.issues (page()).
test('each record source lists the project\'s records, and a pick fills the brief that Start plan sends', async () => {
  const w = await page('?tab=plan');
  const options = () => Array.from($(w, '#plan-record').options, (o) => o.textContent);
  $(w, '#plan-src-issue').click();
  assert.equal($(w, '#plan-record').tagName, 'SELECT', 'the record is picked from a list, not typed');
  assert.deepEqual(options(), ['Choose a record…', '#41 Slow release note scan']);
  $(w, '#plan-src-report').click();
  assert.deepEqual(options(), ['Choose a record…', 'Webhook failure audit (reports/2026-12-06/audit.md)']);
  $(w, '#plan-src-note').click();
  assert.deepEqual(options(), ['Choose a record…', '2026-12-07T10:00:00Z · The retry loop drops a card'], 'only this project\'s notes');
  // Bug it catches too: the cases read only the report's and the note's labels, so a pick of either that left the
  // brief as it was passed.
  choose(w, '#plan-record', `${NOTE.at} · card ${NOTE.card}`);
  assert.equal($(w, '#plan-brief').value, NOTE.text, 'a Foreman note fills the brief');
  $(w, '#plan-src-report').click();
  choose(w, '#plan-record', REPORT.path);
  assert.equal($(w, '#plan-brief').value, `Plan from research report ${REPORT.path}: ${REPORT.title}`, 'a Research report fills the brief');
  $(w, '#plan-src-issue').click();
  choose(w, '#plan-record', '#41');
  assert.equal($(w, '#plan-brief').value, 'Plan GitHub issue #41: Slow release note scan');
  $(w, '#plan-start').click();
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.equal(w.planPosts[0].body.message, 'From GitHub issue #41:\n\nPlan GitHub issue #41: Slow release note scan');
});

// Bug it catches: Saved plans let the owner reach an older plan only by Run turn again, a paid run, and the stepper
// always showed the newest plan; Open opens the plan picked (the mockup's M1905-1907) and sends nothing.
test('Open opens an older plan in the stepper and sends nothing', async () => {
  const older = { ...PLAN, id: 'ba9876543210', created: '2026-12-07T05:00:00Z', saved: { decision: true, filed: false, mockup: false, review: false } };
  const plans = { sample: [{ ...PLAN, saved: { decision: false, filed: false, mockup: false, review: false } }, older] };
  const w = await page('?tab=plan', plans);
  assert.match($(w, '.plan-head').textContent, /Plan 0123456789ab/);
  step(w, 2).click();
  assert.ok($(w, '#plan-next').disabled, 'the newest plan has no decision: Next is shut');
  $(w, '#plan-back').click();
  $(w, `#plan-resume-${older.id}`).click();
  assert.match($(w, '.plan-head').textContent, /Plan ba9876543210/);
  assert.ok(!$(w, '#plan-next').disabled, 'the older plan\'s saved decision opens Mockup lab');
  assert.equal(at(w), '2', 'Open shows Decisions');
  assert.ok($(w, '.plan-decisions'), 'Decisions is drawn');
  $(w, '#plan-prev').click();
  assert.ok($(w, '.plan-resume'), 'Previous stage goes back to Saved plans');
  assert.ok($(w, `#plan-resume-${PLAN.id}`) && $(w, `#plan-resume-${older.id}`), 'both plans can be opened');
  assert.deepEqual(w.planPosts, [], 'opening a plan runs nothing');
  // A start opens the plan it made: the stepper must not stay on the older one opened before it. The host's list
  // holds the new plan once it is started (`plan list`, newest first).
  $(w, '#plan-new').click();
  type(w, '#plan-brief', 'Add a retry list');
  $(w, '#plan-start').click();
  // The list read after the start waits for the test (gate), so the page is seen before it ends. Confirm and run's
  // own read of the list, made on the click, is answered at once.
  const answered = w.plansReply;
  let gate = null;
  $(w, '#plan-confirm').click();
  w.plansReply = () => new Promise((res) => { gate = res; });
  await settle(); await settle();
  assert.equal(w.planPosts.length, 1);
  // Bug it catches: the server gave the new plan's id, but the list read before the start holds only older plans,
  // so the stepper showed the newest of them (0123456789ab) as the plan in view during the read and after a failed one.
  const none = (why) => assert.match($(w, '.plan-head').textContent, /No plan open yet/, why);
  none('while the list is read, no older plan shows');
  gate({ ok: false, status: 502, text: () => Promise.resolve('bad gateway') });
  await settle(); await settle();
  none('a failed read keeps no older plan in view');
  // A copy: the page keeps the list it read, the stub's array itself. The next read is due READ_MS (30 s) on, at the
  // next refresh's draw.
  w.plansReply = answered;
  plans.sample = [{ ...PLAN, id: 'fedcba987654', created: '2026-12-08T05:00:00Z' }, ...plans.sample];
  w.clock += 31000;
  next(w, full());
  await settle(); await settle();
  assert.match($(w, '.plan-head').textContent, /Plan fedcba987654/, 'the read that holds it shows the new plan');
});

// ---- Start plan as the mockup draws it (M1758-1822): source cards, the one seat state, the cap, then stage 2 ----
const ISSUES = [41, 42, 43].map((issue) => ({ repo: 'sample', issue, title: `Issue ${issue}`, labels: [] }));
// The page whose plan list holds the plan a start makes once the start is POSTed (the host's `plan list`, newest
// first): REVIEWED, whose saved decision and mockup open stage 4.
const REVIEWED = { ...PLAN, id: 'fedcba987654', seatsMax: 6, batchFresh: true, saved: { decision: true, mockup: true, review: false, filed: false } };
async function started() {
  const plans = { sample: [] }, w = await page('?tab=plan', plans), post = w.fetch;
  w.fetch = (url, opt) => { if (opt && url === 'api/plans') plans.sample = [REVIEWED]; return post(url, opt); };
  return w;
}
const badge = (w, k) => $(w, `#plan-src-${k} .chip`).textContent;

// Bug it catches: the sources drawn as plain buttons with no count (the mockup's cards with a badge, M1758-1783), or a
// badge counted from another list than the record menu's.
test('the GitHub issue card shows the count of open issues, and its click lists them in the record menu', async () => {
  const d = full();
  const w = await page('?tab=plan', {}, d);
  d.panels.rules.data.open = { count: 3, issues: ISSUES };  // page() set one open issue; the next snapshot has 3
  next(w, d); await settle();
  assert.deepEqual(['prompt', 'issue', 'report', 'note'].map((k) => badge(w, k)), ['Empty brief', '3 open', '1 reports', '1 items']);
  $(w, '#plan-src-issue').click();
  assert.deepEqual(Array.from($(w, '#plan-record').options, (o) => o.textContent).slice(1), ['#41 Issue 41', '#42 Issue 42', '#43 Issue 43']);
});

// Bug it catches: Start plan with no Judge switch (the mockup's Enabled, M1806), or a Judge turned off on Start plan
// that Review plan still runs: the two stages kept two seat states. The start route takes no seats (PLAN_KEYS of
// dashboard_server_plans.py), so the start sends none, and the review of the plan it made runs no Judge.
test('Enabled off on the Judge seat: the start holds no judge, and Review plan runs none', async () => {
  const w = await started();
  assert.ok($(w, '#plan-judge-on').checked, 'the Judge starts on');
  $(w, '#plan-judge-on').click();
  type(w, '#plan-brief', 'Add a retry list');
  $(w, '#plan-start').click(); $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.equal(w.planPosts[0].url, 'api/plans');
  assert.ok(!('judge' in w.planPosts[0].body), 'no judge seat in the start request');
  step(w, 4).click();
  assert.equal($(w, '#plan-rv-judge').checked, false, 'stage 4 shows the same Judge, off');
  $(w, '#plan-rv-run').click();
  assert.match(barText(w), /with 1 reviewer/);
  assert.doesNotMatch(barText(w), /and the Judge/);
});

// Bug it catches: Start plan with one Reviewer seat and no rows (the mockup's M1810-1822), or + Add reviewer past the
// most reviewers a review takes.
test('+ Add reviewer on Start plan adds rows up to 6, then is disabled', async () => {
  const w = await page('?tab=plan');
  const rows = () => w.document.querySelectorAll('.plan-start .plan-rv-row').length;
  assert.equal(rows(), 1);
  for (let n = 0; n < 5; n += 1) $(w, '#plan-start-add').click();
  assert.equal(rows(), 6);
  assert.ok($(w, '#plan-start-add').disabled, '+ Add reviewer stops at 6');
  // Each row has its checkbox and a family chip against the Claude planner: a Codex reviewer is another family.
  assert.ok($(w, '#plan-rv-on-6').checked);
  assert.equal($(w, '.plan-start .plan-rv-family').textContent, 'Other family');
});

// Bug it catches: the page stayed on stage 1 after the server took the start (the mockup goes to stage 2).
test('Start plan with a brief that the server takes opens stage 2 of the new plan', async () => {
  const w = await started();
  type(w, '#plan-brief', 'Add a retry list');
  $(w, '#plan-start').click(); $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.match($(w, '.plan-head').textContent, /fedcba987654/);
  assert.equal(at(w), '2');
  assert.ok($(w, '.plan-decisions'), 'Decisions is drawn');
});

// Bug it catches: a chip of a fixed cap (the mockup's sample $5.00), or a cap shown that the start does not send.
test('the Budget cap chip shows the cap typed, and the start sends it', async () => {
  const w = await page('?tab=plan');
  type(w, '#plan-cap', '7.5');
  assert.equal($(w, '#plan-cap-chip').textContent, 'Budget cap: $7.50');
  type(w, '#plan-brief', 'Add a retry list');
  $(w, '#plan-start').click(); $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.equal(w.planPosts[0].body.usd, 7.5);
});

// Issue 3267. Bug it catches: Saved plans showed "Plan <id>" alone, with no title and no spend, so the owner could
// not tell saved plans apart (M1836-1845); and a title changed in the plan list stayed old until the page reloaded.
test('Saved plans shows titles, revisions, updated times and spend, and reads a renamed title on refresh', async () => {
  const older = { ...PLAN, id: 'ba9876543210', title: 'Retry list', spent: 1.25 };
  const plans = { sample: [{ ...PLAN, title: 'Settings layout' }, older, { ...PLAN, id: 'aaaaaaaaaaaa', title: '', spent: null, updated: PLAN.created }] };
  const w = await page('?tab=plan', plans);
  $(w, '#plan-back').click();
  const rows = () => [...w.document.querySelectorAll('.plan-resume-row')];
  const named = w.document.getElementById($(w, '.plan-resume').getAttribute('aria-labelledby'));
  assert.equal(named.textContent, 'Saved plans 3');
  assert.deepEqual(rows().map((r) => r.querySelector('.plan-title').textContent), ['Settings layout', 'Retry list', 'Plan aaaaaaaaaaaa']);
  assert.deepEqual(rows().map((r) => r.querySelector('.num').textContent), plans.sample.map((p) => `${p.id} · rev ${p.planRev}`));
  assert.match(rows()[1].textContent, /2026.*\$1\.25 of \$5\.00/);
  assert.match(rows()[2].textContent, /not priced/, 'a spend with no price says so');
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([plans.sample[0], { ...older, title: 'Retry list, renamed' }, plans.sample[2]]) });
  advance(w, 30000); await settle(); await settle();  // the page's own 30 s list read, while no plan runs
  assert.equal(rows()[1].querySelector('.plan-title').textContent, 'Retry list, renamed', 'the second draw shows the new title');
});

// Issue 3271. Bug it catches: stage 1 with no grounding chip or strip (M1791, M1824-1832), a state taken from no
// plan, or one that stays old after the plan list gives the plan in view a new `ground`.
test('the grounding chip and steps show pending with no plan, then the plan in view\'s ground on each list read', async () => {
  const plans = { sample: [] }, w = await page('?tab=plan', plans);
  const chip = () => $(w, '#plan-ground-chip'), steps = () => [...w.document.querySelectorAll('.plan-start .plan-ground-steps .chip')];
  const tone = (el, t) => el.classList.contains(`chip-${t}`);
  assert.equal(chip().textContent, 'Grounding: pending');
  assert.ok(tone(chip(), 'quiet'), 'pending is quiet');
  assert.deepEqual(steps().map((s) => s.textContent), ['1. Sync read-only worktree', '2. Read pack and area rules', '3. Harvest :root CSS tokens', '4. Generate grounded decisions']);
  assert.equal(w.document.querySelectorAll('.plan-ground-steps > .board-from').length, 3, 'an arrow between each 2 steps');
  const read = async (ground) => { plans.sample = [{ ...PLAN, ground }]; advance(w, 30000); await settle(); await settle(); };
  await read('running');
  $(w, '#plan-back').click();
  $(w, '.plan-resume-row .btn').click();
  step(w, 1).click();
  assert.equal(chip().textContent, 'Grounding: running');
  assert.ok(tone(chip(), 'info') && tone(steps()[0], 'info'), 'running: the chip and step 1 are info');
  assert.ok(steps().slice(1).every((s) => tone(s, 'quiet')), 'steps 2 to 4 stay quiet');
  await read('complete');
  assert.equal(chip().textContent, 'Grounding: complete');
  assert.ok(tone(chip(), 'ok') && tone(steps()[0], 'quiet'), 'complete: the chip is ok and step 1 quiet');
  await read('failed');
  assert.ok(tone(chip(), 'bad') && tone(steps()[0], 'quiet'), 'failed: the chip is bad and step 1 quiet');
});

// Issue 3267. Bug it catches: the seat menus listed raw model ids (claude-opus-5-5), not the names the pack gives them.
test('the Planner model menu shows the pack\'s model name, with the raw id as its value', async () => {
  const d = full();
  d.panels.rules.data.prices = { overrides: { 'claude-opus-5-5': { name: 'Claude Opus 5.5' } } };
  const w = await page('?tab=plan', {}, d);
  choose(w, '#plan-planner-cli', 'claude');
  const opts = [...$(w, '#plan-planner-model').options];
  assert.equal(opts.find((o) => o.value === 'claude-opus-5-5').textContent, 'Claude Opus 5.5');
  assert.equal(opts.find((o) => o.value === 'claude-sonnet-5-5').textContent, 'claude-sonnet-5-5', 'a model the pack does not name keeps its id');
});

// Issue 3269 (D5, D6). Bug it catches: the stepper draws no plan spend on stage 1 (M1562), or keeps an old figure after
// the plan list gives the plan in view a new `spent`.
test('the stepper shows the plan in view\'s spend of its cap on stage 1, and the new spend on the next list read', async () => {
  const plans = { sample: [] }, w = await page('?tab=plan', plans);
  const spend = () => [...w.document.querySelectorAll('.plan-stepper-top .fact-measure')].find((m) => m.querySelector('.fact-label').textContent === 'Plan spend');
  const value = () => spend().querySelector('.fact-value').textContent;
  assert.equal(value(), 'no plan open');
  const read = async (spent) => { plans.sample = [{ ...PLAN, spent }]; advance(w, 30000); await settle(); await settle(); };
  await read(1.25);
  $(w, '#plan-back').click();
  $(w, '.plan-resume-row .btn').click();
  step(w, 1).click();
  assert.equal(at(w), '1', 'the stepper is on stage 1');
  assert.equal(value(), '$1.25 / $5.00');
  await read(2.5);
  assert.equal(value(), '$2.50 / $5.00', 'the next list read shows the new spend');
  await read(null);
  assert.equal(value(), 'not priced');
});

// Issue 3269 (D1, D7). Bug it catches: Start plan shows no cost before a paid run (M1794), counts a plan with no
// runUsd as $0 in the mean, or keeps an old figure after the plan list gives a new `runUsd`.
test('Start plan shows the mean runUsd of the plan list, no estimate with none, and the new mean on the next list read', async () => {
  const plans = { sample: [{ ...PLAN, runUsd: 0.1 }, { ...PLAN, id: 'ba9876543210', runUsd: 0.3 }, { ...PLAN, id: 'abcdefabcdef', runUsd: null }] };
  const w = await page('?tab=plan', plans);
  newPlan(w);
  const btn = () => $(w, '#plan-start');
  assert.equal(btn().textContent, 'Start plan (est. ~$0.20)');
  assert.equal(btn().className, 'btn btn-primary', 'the button keeps its class');
  plans.sample = [{ ...PLAN, runUsd: 0.5 }];
  advance(w, 30000); await settle(); await settle();  // the page's own 30 s list read, while no plan runs
  assert.equal(btn().textContent, 'Start plan (est. ~$0.50)', 'the next list read shows the new figure');
  plans.sample = [PLAN];
  advance(w, 30000); await settle(); await settle();
  assert.equal(btn().textContent, 'Start plan (no estimate)');
});

// Issue 3269 (D2). Bug it catches: the button with its estimate no longer arms the start of a new plan in the bar.
test('a click on Start plan with its estimate shows the confirm of a new plan in the bar', async () => {
  const w = await page('?tab=plan', { sample: [{ ...PLAN, runUsd: 0.16 }] });
  newPlan(w);
  type(w, '#plan-brief', 'Add a retry list');
  const btn = [...w.document.querySelectorAll('button')].find((b) => b.textContent === 'Start plan (est. ~$0.16)');
  btn.click();
  assert.ok($(w, '#plan-confirm'), 'the bar has its confirm');
  assert.match(barText(w), /Start a new plan on claude · claude-opus-5-5 · high/);
});
