// SPDX-License-Identifier: Apache-2.0
// Plan navigation, new drafts and revision checks.
import assert from 'node:assert/strict';
import { deliver, next, settle, fullOn, cases, advance, $, LIST, read, cssRule, cssAt } from './dashboard-view.helpers.mjs';
import { v2, choose } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const full = () => fullOn('github');
const composerClick = (w) => (label) => [...w.document.querySelectorAll('.new-plan button')].find((b) => b.textContent === label).click();

// jsdom does not paint keyboard outlines or measure the prose column.
test('invalid brief borders leave the keyboard ring visible and embedded prose stays readable', () => {
  assert.equal(cssRule(':focus-visible').outline, '2px solid var(--focus)');
  assert.equal(cssRule('.composer-textarea:focus').outline, undefined);
  const invalid = cssRule('.composer-textarea.is-invalid');
  assert.equal(invalid.outline, undefined);
  assert.equal(invalid['border-color'], 'var(--bad)');
  const prose = cssRule('.plan-md');
  assert.equal(prose['font-size'], 'var(--fs-md)');
  assert.equal(prose['max-inline-size'], '74ch');
  assert.equal(cssRule('h3.plan-md-h')['font-size'], 'var(--fs-lg)', '## sections must stand out above ### subsections');
  for (const level of [4, 5, 6]) {
    assert.equal(cssRule(`h${level}.plan-md-h`)['font-size'], prose['font-size'], 'shifted headings must not shrink below prose');
  }
});
const key = (w, k) => w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: k, bubbles: true, cancelable: true }));
const dest = (w) => w.document.documentElement.dataset.ctDest;
const dockShown = (w) => !$(w, '#action-dock').hidden;
// A plan record as `conveyor.sh plan list` gives it (lib/planrun.sh plan.json, with spent).
const PLAN = { id: '0123456789ab', planRev: 1, cli: 'claude', model: 'claude-opus-5-5', effort: 'high', planusd: 5, state: 'done', run: 1, created: '2026-12-08T05:00:00Z', updated: '2026-12-08T05:01:00Z', reason: '', spent: 0.12 };
// A plan whose last run failed before it answered: one the user may run again (CT_SHELL.planResumable).
const FAILED = { ...PLAN, state: 'failed', reason: 'exit 1' };
const reply = (list) => () => ({ ok: true, status: 200, json: () => Promise.resolve(list) });
// The page at query with the snapshot d, each project's plan list from plans ({repo: [records]}; none: no plan).
// A POST is answered 202 with a new plan's id.
async function page(query, plans = {}, d = full(), talk) {
  d.panels.rules.data.modelSettings.builder.models.codex.push('gpt-6.2-sol');
  const w = v2({ query }), fetch = w.fetch;
  w.plansReply = (url) => reply(plans[new URLSearchParams(url.split('?')[1]).get('repo')] || [])();
  if (talk) w.talkReply = () => ({ messages: talk });
  w.planPosts = [];
  w.fetch = (url, opt) => {
    if (url === 'api/plans/issues?repo=sample') return Promise.resolve(reply({ issues: w.issues ?? ISSUES })());
    if (opt?.method !== 'POST' || !/^api\/plans(\/|$)/.test(url)) return fetch(url, opt);
    w.planPosts.push({ url, body: JSON.parse(opt.body) });
    return Promise.resolve({ ok: true, status: 202, text: () => Promise.resolve('{"plan":"fedcba987654","run":1,"runId":"fedcba987654.1"}') });
  };
  deliver(w, d);
  await settle(); await settle();
  if (query === '?tab=plan' && plans.sample?.length) {
    if ($(w, '#plan-start-project')) choose(w, '#plan-start-project', 'sample');
    $(w, '.saved-card .btn-primary').click();
  }
  return w;
}
const step = (w, n) => $(w, `#plan-stage-${n}`);
const at = (w) => $(w, '.onboard-work .plan-stage').dataset.stage;

// Bug it catches: the strip drawn out of the owner's order (Terminal first, hidden when off, then Live Floor through
// Benchmarks), or a key 1 to 9 that opens a destination other than Live Floor through Benchmarks (4 not Plan, 9 not Benchmarks).
test('the strip draws the owner\'s order, keys 1 to 9 open it in that order, and 4 opens Plan', async () => {
  const w = await page('?tab=overview');
  const want = ['live', 'queue', 'belt3d', 'plan', 'rules', 'tests', 'selfheals', 'telemetry', 'benchmarks'];
  assert.deepEqual([...$(w, '#top-nav').children].map((b) => b.dataset.nav), ['terminal', ...want], 'the drawn strip');
  assert.equal($(w, '#nav-terminal').hidden, true, 'Terminal stays hidden when terminals are off');
  assert.deepEqual([...w.document.querySelectorAll('#top-nav .nav-name')].map((s) => s.textContent),
    ['Terminal', 'Live Floor', 'Queue', '3D View', 'Plan', 'Rules', 'Tests', 'Self-heals', 'System', 'Benchmarks'], 'the strip\'s names');
  want.forEach((d, i) => { key(w, String(i + 1)); assert.equal(dest(w), d, `key ${i + 1}`); });
  key(w, '4');
  assert.equal(dest(w), 'plan', 'key 4');
  assert.equal(new URL(w.location.href).searchParams.get('tab'), 'plan');
  assert.ok($(w, '#nav-plan').classList.contains('active'), 'the strip marks Plan');
  assert.ok($(w, '#panel-plan .plan-resume'), 'Plan opens on Saved plans');
});

// Bug it catches: the dock stays open over the workspace, n stops toggling it on Plan, or leaving Plan opens a dock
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

test('Plan must not fold an explicitly requested dock on first load', async () => {
  const w = await page('?tab=plan&dock=open');
  assert.equal(dest(w), 'plan');
  assert.ok(dockShown(w));
  key(w, 'n');
  assert.ok(!dockShown(w));
});

// Bug it catches: a stage opened by a click alone, with no saved plan record: Decisions is reachable from the rail
// or Next before Start plan has saved the plan.
test('with no saved plan the stages after Start plan cannot be opened', async () => {
  const w = await page('?tab=plan');
  assert.ok($(w, '#plan-brief'));
  assert.ok(step(w, 2).disabled && $(w, '#plan-document').disabled && $(w, '#plan-file-step').disabled);
  assert.equal($(w, '.plan-stepper, #plan-next, #plan-chat'), null);
});

// Bug it catches: one draft shared by every project: the stage picked on one project shows on the project steered next.
test('each project keeps its own draft across steering', async () => {
  const d = full(), r = d.panels.rules.data;
  d.panels.machine.data.repos = ['sample', 'b'];
  r.repos = ['sample', 'b']; r.others = { b: { ...JSON.parse(JSON.stringify(r)), repo: 'b', repos: undefined, others: undefined } };
  const w = await page('?tab=plan', { sample: [PLAN], b: [{ ...PLAN, id: 'ba9876543210' }] }, d);
  step(w, 2).click();
  assert.equal(at(w), '2');
  await settle();
  assert.equal($(w, '#page-title').textContent, '2. Decisions');
  // The list used to open under the top bar. jsdom needs a box for the chip beside the page title.
  $(w, '#page-scope').getBoundingClientRect = () => ({ left: 235, bottom: 184 });
  $(w, '#page-scope').click();
  const menu = $(w, '#steer'), position = cssRule('#steer');
  assert.equal(menu.style.getPropertyValue('--chip-left'), '235px');
  assert.equal(menu.style.getPropertyValue('--chip-bottom'), '184px');
  assert.match(position.left, /var\(--chip-left\)/);
  assert.match(position['--menu-top'], /var\(--chip-bottom\)/);
  assert.equal(position.top, 'var(--menu-top)');
  $(w, '[data-act="steer-project"][data-project="b"]').click();
  await settle(); await settle();
  assert.equal($(w, '.plan-studio').dataset.repo, 'b');
  assert.ok($(w, '.plan-resume'), 'b starts on its own saved list');
  assert.equal($(w, '#page-title').textContent, '1. Brief & Plans');
  assert.equal($(w, '#page-scope').textContent, 'b');
  $(w, '#page-scope').click();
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
  choose(w, '#plan-start-project', 'sample');
  $(w, '.saved-card .btn-primary').click();
  assert.equal(at(w), '2');
  $(w, '#page-scope').click();
  $(w, '[data-act="steer-project"][data-project="b"]').click();
  await settle();
  assert.ok(!$(w, '#panel-plan .plan-studio'), 'no workspace is drawn while b\'s part is asked for');
  answer(); await settle(); await settle();
  assert.equal($(w, '.plan-studio').dataset.repo, 'b');
  assert.ok($(w, '.plan-resume'), 'b shows its own saved list');
});

test('on the live feed Plan asks only for Rules and loads issues for the steered project', async () => {
  const d = full(), r = d.panels.rules.data;
  d.panels.machine.data.repos = ['sample', 'b'];
  Object.assign(d.panels.board.data, { repos: ['sample', 'b'], others: {} });
  const b = { ...JSON.parse(JSON.stringify(r)), repo: 'b' };
  delete b.repos; delete b.others;
  r.repos = ['sample', 'b']; r.others = {};
  // No Needs you dock: it asks for the Overview part on every tab (app.alsoAsks), which would hide Plan's own ask.
  const w = v2({ feed: true, query: '?tab=plan', list: LIST.filter((id) => id !== 'needs') });
  w.plansReply = () => reply([])();
  w.partBody = (url) => (url === 'part?repo=b&tab=rules' ? { panels: { rules: { error: null, data: b } } } : null);
  const es = w.sources[0];
  es.readyState = 1; es.emit('open'); es.emit('snapshot', d);
  await settle();
  $(w, '#page-scope').click();
  $(w, '[data-act="steer-project"][data-project="b"]').click();
  await settle(); await settle();
  const fetch = w.fetch;
  w.fetch = (url, opt) => url === 'api/plans/issues?repo=b'
    ? Promise.resolve(reply({ issues: [{ number: 7, title: 'Only in b' }] })()) : fetch(url, opt);
  assert.equal($(w, '#plan-start-project').value, 'b');
  choose(w, '#plan-start-project', '');
  $(w, '#plan-src-issue').click();
  assert.match($(w, '#composer-issue-pane').textContent, /Select a project to load its issues/);
  choose(w, '#plan-start-project', 'b');
  await settle();
  assert.equal($(w, '#gh-list').textContent, '#7 Only in b');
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
const barText = (w) => $(w, '#plan-bar').textContent;

// Bug it catches: a brief of spaces left Start Planning enabled or sent a paid run on no task.
test('Start plan disables on a blank brief and nothing is armed or sent', async () => {
  const w = await page('?tab=plan');
  type(w, '#plan-brief', '   \n ');
  assert.equal($(w, '#plan-start').disabled, true, 'blank brief disables Start planning');
  assert.match($(w, '#plan-start').title, /Write a plan brief before starting/);
  $(w, '#plan-start').click();
  assert.ok(!$(w, '#plan-confirm'), 'no confirmation is armed');
  assert.deepEqual(w.planPosts, []);
});

// Bug it catches: Start plan sent as a resume of the open plan (its old state), or Run turn again sent as a new plan;
// and the brief kept after a start, so the next plan starts from the last one's draft.
test('Start plan makes a new plan from a fresh draft, apart from Run turn again of a saved one', async () => {
  const w = await page('?tab=plan', { sample: [FAILED] });
  $(w, '#plan-back').click();
  type(w, '#plan-brief', 'Add a retry list');
  $(w, '#plan-start').click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts.map((p) => JSON.parse(JSON.stringify(p))), [{ url: 'api/plans',
    body: { repo: 'sample', cli: 'claude', model: 'claude-opus-5-5', effort: 'high', message: 'Add a retry list' } }]);
  assert.match(barText(w), /Started plan fedcba987654, run 1/);
  assert.equal($(w, '#plan-start'), null, 'waiting for the returned ID cannot offer another paid start');
  $(w, '#plan-back').click();
  assert.equal($(w, '#plan-brief').value, '', 'the draft is fresh after the start');
  $(w, '#plan-back').click();
  $(w, '.saved-card .btn-primary').click();
  $(w, `#plan-rerun-${PLAN.id}`).click();
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.deepEqual(JSON.parse(JSON.stringify(w.planPosts[1])), { url: `api/plans/${PLAN.id}/resume`, body: { repo: 'sample', rev: 1 } });
});

// Issue 3237 (C8). Bug it catches: the answer of a start the server took cleared the brief, so text typed in it while
// the start was in flight was lost with no word. The start's answer is held on a promise until the text is typed.
function holdStart(w) {
  const post = w.fetch;
  let go;
  const held = new Promise((r) => { go = r; });
  w.fetch = (url, opt) => (opt && url === 'api/plans' ? held.then(() => post(url, opt)) : post(url, opt));
  return go;
}

test('All projects keeps the issue and notes edited while Refine is in flight', async () => {
  const w = await page('?tab=plan', {}, twoProjects());
  w.issues = [{ number: 7, title: 'Add filters' }];
  const go = holdStart(w);
  $(w, '#plan-src-issue').click();
  choose(w, '#plan-start-project', 'sample');
  await settle();
  $(w, '#gh-7').click();
  $(w, '#plan-start').click();
  await settle();
  type(w, '#gh-refine-note', 'Keep the date filter');
  go();
  await settle(); await settle();
  assert.equal(w.planPosts[0].body.issue, 7);
  $(w, '#plan-back').click();
  assert.equal($(w, '#plan-start-project').value, 'sample');
  assert.equal($(w, '#gh-sel-num').textContent, 'sample#7');
  assert.equal($(w, '#gh-refine-note').value, 'Keep the date filter');
});

test('Start must not erase edits made before its confirmation read returns', async () => {
  const w = await page('?tab=plan');
  let release;
  w.plansReply = () => new Promise((done) => { release = done; });
  type(w, '#plan-brief', 'Plan A');
  $(w, '#plan-start').click();
  type(w, '#plan-brief', 'Plan A and B');
  assert.deepEqual(w.planPosts, []);
  w.plansReply = reply([]);
  release(w.plansReply());
  await settle(); await settle();
  assert.deepEqual(w.planPosts.map((p) => p.body.message), ['Plan A']);
  $(w, '#plan-back').click();
  assert.equal($(w, '#plan-brief').value, 'Plan A and B');
});

test('a brief edited while Start plan is in flight keeps the edit when the start is taken', async () => {
  const w = await page('?tab=plan', { sample: [FAILED] });
  $(w, '#plan-back').click();
  const go = holdStart(w);
  type(w, '#plan-brief', 'Add a retry list');
  $(w, '#plan-start').click();
  await settle();
  type(w, '#plan-brief', 'Add a retry list, and its backoff');
  go();
  await settle(); await settle();
  assert.equal(w.planPosts.length, 1, 'the start was sent');
  $(w, '#plan-back').click();
  assert.equal($(w, '#plan-brief').value, 'Add a retry list, and its backoff', 'the edit made in flight is kept');
});

test('a start reply without a plan ID leaves the brief available for recovery', async () => {
  const w = await page('?tab=plan'), fetch = w.fetch;
  w.fetch = (url, opt) => opt && url === 'api/plans' ? Promise.resolve({ ok: true, text: async () => '{"run":1}' }) : fetch(url, opt);
  type(w, '#plan-brief', 'Keep filters');
  $(w, '#plan-start').click();
  await settle(); await settle();
  assert.equal($(w, '#plan-brief').value, 'Keep filters');
  assert.match(barText(w), /Check Saved plans/);
});

// Bug it catches: a CLI switch that resets the effort the owner picked, though the new CLI takes it.
test('a Planner CLI switch keeps an effort the new CLI takes', async () => {
  const w = await page('?tab=plan');
  choose(w, '#plan-planner-effort', 'low');
  choose(w, '#plan-planner-cli', 'codex');
  choose(w, '#plan-planner-model', 'gpt-6.2-sol');
  assert.equal($(w, '#plan-planner-model').selectedOptions[0].textContent, 'gpt-6.2-sol');
  assert.equal($(w, '#plan-planner-effort').value, 'low');
});

// Bug it catches: the Planner seat with no price beside its name, a price that is not the pack's row of its model
// (the built-in row shown over the pack's), or an unpriced model with a made-up price in place of "No price (not listed)".
test('the Planner seat shows its model\'s price per 1M tokens, or No price (not listed)', async () => {
  const d = full(), rate = (m, i, o) => ({ model: m, input: i, output: o, cacheRead: i / 10 });
  d.panels.rules.data.prices = { builtIn: [rate('claude-opus-5-5', 4, 20)], aliases: {}, names: {},
    overrides: { 'claude-opus-5-5': { input: 5, output: 25, cacheRead: 0.5 } }, seen: [], missing: [] };
  const w = await page('?tab=plan', {}, d), price = () => $(w, '#plan-planner-model').parentElement.querySelector('.plan-seat-price');
  assert.equal(price().textContent, '$5 / $25 per 1M', 'the pack\'s row of claude-opus-5-5');
  assert.equal(price().parentElement.querySelector('strong').textContent, 'Planner:');
  choose(w, '#plan-planner-model', 'claude-sonnet-5-5');
  assert.equal(price().textContent, 'No price (not listed)', 'claude-sonnet-5-5 has no row');
  assert.ok(![...$(w, '#plan-planner-model').options].some((o) => o.textContent === 'Other…'));
});

// Bug it catches: a confirmation armed on one revision of the plan run after the plan changed under it.
test('an armed confirmation ends when the plan\'s planRev changes, and nothing is sent', async () => {
  const d = full();
  const w = await page('?tab=plan', { sample: [FAILED] }, d);
  $(w, `#plan-rerun-${PLAN.id}`).click();
  assert.match(barText(w), /Confirm \(plan 0123456789ab at revision 1\)/);
  w.plansReply = () => reply([{ ...FAILED, planRev: 2 }])();
  w.clock += 31000;
  next(w, d); await settle(); await settle();
  assert.ok(!$(w, '#plan-confirm'), 'the armed confirmation is gone');
  assert.match(barText(w), /The plan changed\. Check the updated plan and confirm again\. You chose “Run the last turn of plan 0123456789ab again” \(plan 0123456789ab at revision 2\)/);
  assert.deepEqual(w.planPosts, []);
});

// Bug it catches: Confirm and run checked the rev against the list the Board keeps for up to 30 s, so a start armed
// while a run was live still started a paid run once that run had ended (a new planRev) inside that window.
test('Start Planning reads the plan list again and sends nothing once the rev changed there', async () => {
  const w = await page('?tab=plan', { sample: [{ ...PLAN, state: 'running', planRev: 2 }] });
  $(w, '#plan-back').click();
  type(w, '#plan-brief', 'Add a retry list');
  w.plansReply = () => reply([{ ...PLAN, planRev: 3 }])();  // the run ended: no list refresh, no clock move
  $(w, '#plan-start').click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts, []);
  assert.match(barText(w), /The plan changed\. Check the updated plan and confirm again\. You chose “Start a new plan on claude · claude-opus-5-5 · high” \(plan 0123456789ab at revision 3\)/);
});

// Bug it catches: Run turn again offered on a plan whose last turn has its answer, which `plan resume` refuses.
test('a plan that answered has no Run turn again', async () => {
  const w = await page('?tab=plan', { sample: [PLAN] });
  assert.match($(w, '.plan-head').textContent, /0123456789ab/);
  assert.ok(!$(w, `#plan-rerun-${PLAN.id}`));
});

test('Stop bypasses a pending poll, survives navigation and shows host refusal for a replacement run', async () => {
  const live = { ...PLAN, state: 'running', round: { state: 'running', round: 2 } };
  const other = { ...live, id: 'ba9876543210' };
  const w = await page('?tab=plan', { sample: [live, other] }, twoProjects());
  $(w, '#plan-back').click();
  $(w, `#plan-resume-${live.id}`).click();
  assert.ok(!$(w, `#plan-stop-${other.id}`));
  const fetch = w.fetch, stop = `api/plans/${live.id}/stop`;
  let poll, finish;
  w.plansReply = (url) => url.includes('repo=sample') ? new Promise((done) => { poll = done; }) : reply([])();
  w.fetch = (url, opt) => {
    if (url !== stop) return fetch(url, opt);
    w.planPosts.push({ url, body: JSON.parse(opt.body) });
    return new Promise((done) => { finish = done; });
  };
  advance(w, 2000);
  assert.ok(poll);
  const run = () => $(w, `#plan-stop-${live.id}`);
  const review = () => $(w, `#plan-stop-review-${live.id}`);
  run().click();
  assert.deepEqual(w.planPosts, [{ url: stop, body: { repo: 'sample', run: 1, rev: 1 } }]);
  assert.equal(run().textContent, 'Stopping');
  assert.equal(run().getAttribute('aria-busy'), 'true');
  assert.ok(run().querySelector('.af-ring'));
  assert.equal(review().textContent, 'Stop');
  $(w, '#plan-document').click();
  $(w, '#page-scope').click();
  $(w, '[data-act="steer-project"][data-project="widgetshop"]').click();
  await settle();
  assert.equal($(w, '.plan-studio').dataset.repo, 'widgetshop');
  $(w, '#page-scope').click();
  $(w, '[data-act="steer-project"][data-project="sample"]').click();
  await settle();
  assert.equal(run().textContent, 'Stopping');
  assert.equal(run().getAttribute('aria-busy'), 'true');
  finish({ ok: false, status: 409, text: async () => 'run 1 is not the live run (run 3 is); nothing stopped' });
  await settle();
  assert.match(barText(w), /refused.*nothing stopped/);
  const newer = { ...live, run: 3, round: { state: 'running', round: 4 } };
  w.plansReply = reply([newer, other]);
  poll(reply([live, other])());
  await settle(); await settle();
  assert.equal(w.planPosts.length, 1);
  assert.match($(w, '.plan-studio').textContent, /run 3, is running/);
  assert.match($(w, '.plan-studio').textContent, /review round 4, is running/);
  // A timeout must not look like a refusal or wait for reconciliation to show a warning.
  w.plansReply = () => new Promise((done) => { poll = done; });
  review().click();
  assert.deepEqual(w.planPosts[1].body, { repo: 'sample', round: 4, rev: 1 });
  finish({ ok: false, status: 504, text: async () => 'Host did not answer' });
  await settle();
  assert.match(barText(w), /unknown.*Check the plan before you retry.*Host did not answer/);
  assert.ok(review().disabled);
  poll(reply([{ ...newer, round: { ...newer.round, state: 'stopped' } }, other])());
  await settle();
  assert.equal(review(), null);
});

test('switching steps during the confirmation read must not silently drop a confirmed retry', async () => {
  const w = await page('?tab=plan', { sample: [FAILED] });
  let release;
  w.plansReply = () => new Promise((done) => { release = done; });
  $(w, `#plan-rerun-${PLAN.id}`).click();
  $(w, '#plan-confirm').click();
  $(w, '#plan-document').click();
  assert.ok($(w, '#plan-document-view'));
  assert.deepEqual(w.planPosts, [], 'retry still requires a fresh list');
  w.plansReply = reply([{ ...PLAN, run: 2, state: 'running' }]);
  release(reply([FAILED])());
  await settle(); await settle();
  assert.deepEqual(w.planPosts.map((p) => p.url), [`api/plans/${PLAN.id}/resume`]);
});

test('leaving an unconfirmed retry by step or project must say which action was dropped', async () => {
  const w = await page('?tab=plan', { sample: [FAILED] }, twoProjects());
  const retry = () => $(w, `#plan-rerun-${PLAN.id}`).click();
  retry();
  $(w, '#plan-document').click();
  assert.match(barText(w), /did not send .*Run the last turn/);
  retry();
  $(w, '#page-scope').click();
  $(w, '[data-act="steer-project"][data-project="widgetshop"]').click();
  await settle();
  assert.equal($(w, '.plan-studio').dataset.repo, 'widgetshop');
  assert.match(barText(w), /did not send .*Run the last turn/);
  assert.deepEqual(w.planPosts, []);
});

test('A changed host or read-only refresh cannot send a pending retry', async () => {
  const d = full(), w = await page('?tab=plan', { sample: [FAILED] }, d);
  const retry = () => $(w, `#plan-rerun-${PLAN.id}`).click();
  retry();
  d.panels.health.data.host = { name: 'second.example.com' };
  next(w, d);
  await settle();
  assert.ok(!$(w, '#plan-confirm'), 'the old host owned the confirmation');
  assert.match(barText(w), /did not send .*Run the last turn/);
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

test('retry opens a dialog instead of an off-screen section and dismissal restores focus without buying a retry', async () => {
  const w = await page('?tab=plan', { sample: [FAILED] });
  for (const label of ['Cancel', 'Close', 'Escape', 'backdrop']) {
    const id = `#plan-rerun-${PLAN.id}`, retry = $(w, id);
    assert.equal(retry.textContent, 'Retry last turn Paid run');
    retry.focus();
    retry.click();
    const dialog = $(w, 'dialog.plan-confirm');
    assert.ok(dialog?.open);
    assert.equal(w.document.activeElement, $(w, '#plan-confirm'));
    assert.match(dialog.textContent, /sample.*0123456789ab at revision 1.*Final cost unknown.*\$0\.12.*\$5\.00/);
    if (label === 'Escape') dialog.dispatchEvent(new w.Event('cancel', { cancelable: true }));
    else if (label === 'backdrop') dialog.dispatchEvent(new w.MouseEvent('click', { clientX: 10 }));
    else [...dialog.querySelectorAll('button')].find((b) => b.textContent === label).click();
    assert.equal(w.document.activeElement, $(w, id));
    assert.ok(!$(w, '.plan-confirm'));
  }
  assert.deepEqual(w.planPosts, []);
});

test('a capped plan opens a blank draft without starting another paid run', async () => {
  const w = await page('?tab=plan', { sample: [{ ...PLAN, spent: 5 }] });
    const start = $(w, '#plan-at-cap');
    assert.equal(start.textContent, 'New plan');
    start.click();
    assert.ok($(w, 'details[open] #plan-brief'), 'New plan at the cost limit must reveal the form');
    assert.equal($(w, '#plan-brief').value, '');
  assert.deepEqual(w.planPosts, []);
});

// Bug it catches: a style attribute in Stage 1 (the mockup's inline styles copied), or a server's text drawn as HTML;
// Switching back to an idea must clear the selected issue.
test('Stage 1 draws no inline style, and a plan\'s text shows as text', async () => {
  const w = await page('?tab=plan', { sample: [{ ...PLAN, title: '<img src=x>' }] });
  const p = $(w, '#panel-plan');
  assert.ok(!p.querySelector('img') && p.textContent.includes('<img src=x>'));
  $(w, '#plan-back').click();
  $(w, '#plan-src-issue').click();
  await settle();
  $(w, '[data-gh="3341"]').click();
  $(w, '#plan-src-prompt').click();
  $(w, '#plan-src-issue').click();
  await settle();
  assert.equal($(w, '#gh-loaded-box'), null, 'a new source starts with no record');
  assert.deepEqual(Array.from(p.querySelectorAll('[style]'), (e) => e.outerHTML.slice(0, 80)), []);
});

// A selected issue must survive navigation and count towards the brief limit.
test('Back keeps the source and brief while Discard clears them without sending a plan', async () => {
  const w = await page('?tab=plan');
  assert.ok($(w, 'section.new-plan #plan-brief'), 'the first brief needs no disclosure');
  const counter = $(w, '.plan-start .composer-foot > small');
  assert.ok(counter && !counter.hidden && counter.textContent.startsWith('0 / '), 'the blank brief must show its character limit');
  w.issues = [{ number: 81, title: 'Keep the queue filter' }];
  $(w, '#plan-src-issue').click();
  await settle();
  $(w, '[data-gh="81"]').click();
  assert.equal($(w, '#gh-refine-note').value, '');
  // The source line alone can put an otherwise valid brief over the limit.
  type(w, '#gh-refine-note', 'x'.repeat(19990));
  assert.match($(w, '.plan-start').textContent, /20,014 \/ 20,000 characters/);
  type(w, '#gh-refine-note', '🧰 fix');
  const used = 'From GitHub issue #81:\n\n'.length + 5;
  assert.ok($(w, '.plan-start').textContent.includes(`${used} / 20,000 characters`));
  $(w, '#plan-back').click();
  assert.equal($(w, '#gh-sel-title').textContent, 'Keep the queue filter');
  assert.equal($(w, '#gh-refine-note').value, '🧰 fix');
  $(w, '#plan-discard').click();
  assert.ok($(w, 'dialog.plan-confirm[open]'));
  $(w, '#plan-discard-confirm').click();
  assert.equal($(w, '#plan-brief').value, '');
  assert.equal($(w, '#composer-issue-pane'), null);
  assert.deepEqual(w.planPosts, []);
});

test('Refine posts the reselected issue number after refresh, switching issues and Clear', async () => {
  const w = await started();
  const click = composerClick(w);
  w.issues = [];
  click('Load GitHub issue');
  await settle();
  assert.match($(w, '#gh-list').textContent, /No open issues/);
  w.issues = ISSUES;
  click('Refresh issues');
  await settle();
  const first = '#3341 area:board P1 Board: Surface stalled release checks in a digest strip';
  click(first);
  assert.equal($(w, '#gh-sel-body').textContent, ISSUES[0].body);
  click('#3334 area:board area:engine Self-heals: show grouped batch preview before queueing');
  assert.equal($(w, '#gh-sel-num').textContent, 'sample#3334');
  assert.equal($(w, '#gh-sel-title').textContent, ISSUES[1].title);
  click('Clear');
  assert.equal($(w, '#gh-loaded-box'), null);
  assert.ok($(w, '#plan-start').disabled);
  click(first);
  click('Refine #3341 → Paid run');
  await settle(); await settle();
  assert.equal(w.planPosts[0].url, 'api/plans');
  assert.equal(w.planPosts[0].body.issue, 3341);
  assert.ok(w.planPosts[0].body.message.trim());
  assert.ok($(w, '.plan-decisions'));
});

// Bug it catches: Saved plans let the owner reach an older plan only by Run turn again, a paid run, and the workspace
// always showed the newest plan; Open opens the plan picked (the mockup's M1905-1907) and sends nothing.
test('Open opens an older plan in the workspace and sends nothing', async () => {
  const older = { ...PLAN, id: 'ba9876543210', created: '2026-12-07T05:00:00Z', saved: { decision: true, filed: false, mockup: false, review: false } };
  const plans = { sample: [{ ...PLAN, saved: { decision: false, filed: false, mockup: false, review: false } }, older] };
  const w = await page('?tab=plan', plans);
  assert.match($(w, '.plan-head').textContent, /Plan 0123456789ab/);
  step(w, 2).click();
  assert.equal($(w, '#plan-dec-lab'), null);
  $(w, '#plan-back').click();
  $(w, `#plan-resume-${older.id}`).click();
  assert.match($(w, '.plan-head').textContent, /Plan ba9876543210/);
  assert.ok($(w, '.plan-decisions'));
  assert.equal(at(w), '2', 'Open shows Decisions');
  $(w, '#plan-back').click();
  assert.ok($(w, '.plan-resume'), 'All Plans goes back to Saved plans');
  assert.ok($(w, `#plan-resume-${PLAN.id}`) && $(w, `#plan-resume-${older.id}`), 'both plans can be opened');
  assert.deepEqual(w.planPosts, [], 'opening a plan runs nothing');
  // A start opens the plan it made: the workspace must not stay on the older one opened before it. The host's list
  // holds the new plan once it is started (`plan list`, newest first).
  type(w, '#plan-brief', 'Add a retry list');
  $(w, '#plan-start').click();
  // The list read after the start waits for the test (gate), so the page is seen before it ends. Confirm and run's
  // own read of the list, made on the click, is answered at once.
  const answered = w.plansReply;
  let gate = null;
  w.plansReply = () => new Promise((res) => { gate = res; });
  await settle(); await settle();
  assert.equal(w.planPosts.length, 1);
  // Bug it catches: the server gave the new plan's id, but the list read before the start holds only older plans,
  // so the workspace showed the newest of them (0123456789ab) as the plan in view during the read and after a failed one.
  const starting = (why) => {
    assert.match($(w, '.plan-head').textContent, /Starting plan…/, why);
    assert.ok($(w, '.plan-head .plan-spinner'), why);
    assert.equal($(w, '.plan-start-brief').textContent, 'Add a retry list', why);
  };
  starting('while the list is read, no older plan shows');
  gate({ ok: false, status: 502, text: () => Promise.resolve('bad gateway') });
  await settle(); await settle();
  starting('a failed read keeps no older plan in view');
  // A copy: the page keeps the list it read, the stub's array itself. The next read is due READ_MS (30 s) on, at the
  // next refresh's draw.
  w.plansReply = answered;
  plans.sample = [{ ...PLAN, id: 'fedcba987654', created: '2026-12-08T05:00:00Z' }, ...plans.sample];
  w.clock += 31000;
  next(w, full());
  await settle(); await settle();
  assert.match($(w, '.plan-head').textContent, /Plan fedcba987654/, 'the read that holds it shows the new plan');
});

const ISSUES = [
  { number: 3341, title: 'Board: Surface stalled release checks in a digest strip', labels: [{ name: 'area:board' }, { name: 'P1' }], body: 'Show the failed checks.' },
  { number: 3334, title: 'Self-heals: show grouped batch preview before queueing', labels: [{ name: 'area:board' }, { name: 'area:engine' }] },
];
// The page whose plan list holds the plan a start makes once the start is POSTed (the host's `plan list`, newest
// first): REVIEWED, whose saved decision and mockup open stage 4.
const REVIEWED = { ...PLAN, id: 'fedcba987654', seatsMax: 6, batchFresh: true, saved: { decision: true, mockup: true, review: false, filed: false } };
async function started() {
  const plans = { sample: [] }, w = await page('?tab=plan', plans), post = w.fetch;
  w.fetch = (url, opt) => { if (opt && url === 'api/plans') plans.sample = [REVIEWED]; return post(url, opt); };
  return w;
}
test('typing in issue search filters immediately and clearing it restores all open issues', async () => {
  const w = await page('?tab=plan');
  $(w, '#plan-src-issue').click();
  await settle();
  assert.equal($(w, '#plan-start').textContent, 'Load & refine issue → Paid run');
  assert.ok($(w, '#plan-start').disabled);
  type(w, '#gh-search', 'batch');
  assert.equal($(w, '[data-gh="3341"]'), null);
  assert.ok($(w, '[data-gh="3334"]'));
  type(w, '#gh-search', '');
  assert.equal(w.document.querySelectorAll('.gh-item').length, 2);
});

test('New plan must not send review seats', async () => {
  const w = await started();
  assert.equal($(w, '#plan-judge-on, .plan-rv-row'), null);
  type(w, '#plan-brief', 'Add a retry list');
  $(w, '#plan-start').click();
  await settle(); await settle();
  assert.equal(w.planPosts[0].url, 'api/plans');
  assert.ok(!('judge' in w.planPosts[0].body), 'no judge seat in the start request');
});


// Bug it catches: the page stayed on stage 1 after the server took the start (the mockup goes to stage 2).
test('Start plan with a brief that the server takes opens stage 2 of the new plan', async () => {
  const w = await started();
  type(w, '#plan-brief', 'Add a retry list');
  $(w, '#plan-start').click();
  await settle(); await settle();
  assert.match($(w, '.plan-head').textContent, /fedcba987654/);
  assert.equal(at(w), '2');
  assert.ok($(w, '.plan-decisions'), 'Decisions is drawn');
});

test('Saved cards keep fallback titles, timestamps and screenshot counts when a rename refreshes the list', async () => {
  const older = { ...PLAN, id: 'ba9876543210', title: 'Retry list', shots: [{}, {}] };
  const plans = { sample: [{ ...PLAN, title: 'Settings layout' }, older, { ...PLAN, id: 'aaaaaaaaaaaa', title: '', spent: null, updated: PLAN.created }] };
  const w = await page('?tab=plan', plans);
  $(w, '#plan-back').click();
  const rows = () => [...w.document.querySelectorAll('.plan-resume-row')];
  assert.equal($(w, '.plan-resume').getAttribute('aria-label'), 'Saved plans');
  assert.deepEqual(rows().map((r) => r.querySelector('.plan-title').textContent), ['Settings layout', 'Retry list', 'Plan aaaaaaaaaaaa']);
  assert.equal(rows()[1].querySelector('time').dateTime, older.updated);
  assert.match(rows()[1].textContent, /2 screenshots/);
  assert.doesNotMatch(rows()[2].textContent, /screenshots/);
  $(w, '#plan-edit-aaaaaaaaaaaa').click();
  assert.equal($(w, '.edit-form input').value, 'Plan aaaaaaaaaaaa', 'Edit dropped the fallback title prefix');
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([plans.sample[0], { ...older, title: 'Retry list, renamed' }, plans.sample[2]]) });
  advance(w, 30000); await settle(); await settle();  // the page's own 30 s list read, while no plan runs
  assert.equal(rows()[1].querySelector('.plan-title').textContent, 'Retry list, renamed', 'the second draw shows the new title');
});

test('document paste attaches image items once on All Plans and leaves text and plan work alone', async () => {
  const w = await page('?tab=plan', { sample: [PLAN] });
  $(w, '#plan-back').click();
  const file = new w.File(['shot'], 'item.png', { type: 'image/png' });
  const item = { type: file.type, getAsFile: () => file };
  const paste = (items, files = []) => {
    const e = new w.Event('paste', { bubbles: true, cancelable: true });
    Object.defineProperty(e, 'clipboardData', { value: { items, files } });
    w.document.dispatchEvent(e);
    return e.defaultPrevented;
  };
  assert.equal(paste([{ type: 'text/plain' }]), false);
  assert.equal(paste([item]), true);
  assert.equal(paste([item], [file]), true);
  await settle(); await settle(); await settle();
  assert.equal(w.document.querySelectorAll('.plan-thumb img').length, 2);
  // jsdom has no layout. Check that the small remove button and Brief get the phone rules.
  const style = w.document.createElement('style');
  style.textContent = cssAt(700);
  w.document.head.append(style);
  const remove = w.getComputedStyle($(w, '.shot-remove'));
  assert.deepEqual([remove.minWidth, remove.minHeight], ['44px', '44px']);
  assert.equal(w.getComputedStyle($(w, '#plan-brief')).fontSize, '16px');
  $(w, '.saved-card .btn-primary').click();
  assert.equal(paste([item]), false);
});

test('Start Planning sends pasted and dropped images in order and leaves out the removed file', async () => {
  const w = await started();
  $(w, '#plan-back').click();
  const click = composerClick(w);
  click('New idea');
  click('Load GitHub issue');
  assert.ok($(w, '#composer-issue-pane'));
  click('New idea');
  assert.equal($(w, '#composer-issue-pane'), null);
  type(w, '#plan-brief', 'Show the queue');
  const file = (name) => new w.File([name], name, { type: 'image/png' });
  const input = $(w, '.shot-bar input');
  let opened = false;
  input.addEventListener('click', () => { opened = true; });
  click('+ Attach image');
  assert.ok(opened);
  Object.defineProperty(input, 'files', { value: [file('remove.png')] });
  input.dispatchEvent(new w.Event('change'));
  for (const [event, key] of [['paste', 'clipboardData'], ['drop', 'dataTransfer']]) {
    const e = new w.Event(event, { bubbles: true, cancelable: true });
    Object.defineProperty(e, key, { value: { files: [file(event + '.png')] } });
    $(w, '#plan-brief').dispatchEvent(e);
    assert.ok(e.defaultPrevented);
  }
  assert.ok($(w, '#plan-start').disabled, 'a paid start must wait for the reads');
  await settle(); await settle(); await settle();
  assert.equal(w.document.querySelectorAll('.plan-thumb img').length, 3);
  click('×');
  $(w, '.plan-thumb img').click();
  assert.equal($(w, '#shot-compare img').alt, 'paste.png');
  // An unchanged list poll keeps the composer mounted; a changed list refresh replaces it without dismissing the lightbox.
  const composer = $(w, '.composer-card');
  advance(w, 30000); await settle(); await settle();
  assert.equal(composer.isConnected, true);
  assert.equal($(w, '#shot-compare img').alt, 'paste.png');
  const prevReply = w.plansReply;
  w.plansReply = (url) => (w.planPosts.length ? prevReply(url) : { ok: true, status: 200, json: () => Promise.resolve([PLAN]) });
  advance(w, 30000); await settle(); await settle();
  assert.equal(composer.isConnected, false);
  assert.equal($(w, '#shot-compare img').alt, 'paste.png');
  $(w, '#shot-compare button').click();
  assert.equal(w.document.activeElement, $(w, '.shot-thumb'));
  click('Start planning → Paid run');
  await settle(); await settle();
  assert.deepEqual(JSON.parse(JSON.stringify(w.planPosts)), [{ url: 'api/plans', body: {
    repo: 'sample', cli: 'claude', model: 'claude-opus-5-5', effort: 'high', message: 'Show the queue',
    shots: ['paste.png', 'drop.png'].map((name) => ({ name, data: w.btoa(name) })),
  } }]);
  assert.ok($(w, '.plan-decisions'));
  $(w, '#plan-back').click();
  assert.equal($(w, '.plan-thumb'), null);
});

// Issue 3267. Bug it catches: the seat menus listed raw model ids (claude-opus-5-5), not the names the pack gives them.
test('the Planner model menu shows the pack\'s model name, with the raw id as its value', async () => {
  const d = full();
  d.panels.rules.data.prices = { overrides: { 'claude-opus-5-5': { name: 'Claude Opus 5.5' } } };
  const w = await page('?tab=plan', {}, d);
  const opts = [...$(w, '#plan-planner-model').options];
  assert.equal(opts.find((o) => o.value === 'claude-opus-5-5').textContent, 'Claude Opus 5.5');
  assert.equal(opts.find((o) => o.value === 'claude-sonnet-5-5').textContent, 'claude-sonnet-5-5');
});

// Issue 3269 (D5, D6). Bug it catches: the workspace draws no plan spend (M1562), or keeps an old figure after
// the plan list gives the plan in view a new `spent`.
test('the workspace shows the plan in view\'s spend of its cap, and the new spend on the next list read', async () => {
  const plans = { sample: [] }, w = await page('?tab=plan', plans);
  const spend = () => [...w.document.querySelectorAll('.plan-tools .fact-measure')].find((m) => m.querySelector('.fact-label').textContent === 'Plan spend');
  const value = () => spend().querySelector('.fact-value').textContent;
  assert.equal(spend(), undefined);
  const read = async (spent) => { plans.sample = [{ ...PLAN, spent }]; advance(w, 30000); await settle(); await settle(); };
  await read(1.25);
  $(w, '#plan-back').click();
  $(w, '.saved-card .btn-primary').click();
  assert.equal(value(), '$1.25 / $5.00');
  await read(2.5);
  assert.equal(value(), '$2.50 / $5.00', 'the next list read shows the new spend');
  // Bug it catches (#3599, #3606): Plan spend stayed frozen at prior settled spend while a draft run ticked live.usd,
  // banners() lacked the drafting label, and changing Planner effort while running duplicated the recorded seat in
  // .plan-bar-run alongside the single .plan-head chip.
  plans.sample = [{ ...PLAN, spent: 2.5, state: 'running', run: 2, draftRun: 2,
    live: { run: 2, kind: 'chat', startedAt: '2026-12-08T05:01:00Z', alive: true, lastOutputAt: '2026-12-08T05:01:55Z', usd: 1.25 } }];
  advance(w, 30000); await settle(); await settle();
  assert.equal(value(), '$3.75 / $5.00', 'in-flight draft spend is added to Plan spend');
  assert.match($(w, '.plan-bar-run').textContent, /Drafting the plan and issues.*\$1\.25 so far/);
  assert.doesNotMatch($(w, '.plan-bar-run').textContent, /claude \/ claude-opus-5-5/, 'matching Planner seat is not repeated in banner');
  const effort = $(w, '#plan-planner-effort');
  effort.value = 'medium';
  effort.dispatchEvent(new w.Event('change', { bubbles: true }));
  assert.equal($(w, '.plan-head .chip-info')?.textContent, 'claude · claude-opus-5-5 · high');
  assert.doesNotMatch($(w, '.plan-bar-run').textContent, /claude\s*[\/·]\s*claude-opus-5-5/,
    'running banner does not repeat the recorded seat shown in .plan-head');
  plans.sample = [{ ...PLAN, spent: 3.75, state: 'done', run: 2, draftRun: 2 }];
  advance(w, 2000); await settle(); await settle();
  assert.equal(value(), '$3.75 / $5.00', 'settled spend does not double-count live.usd');
  await read(null);
  assert.equal(value(), 'not priced');
});

// Bug it catches (#3601 D1, D2): 0 active plans + 1 archived plan showed "No matching plans" with a no-op Clear filters
// button and silently enabled Decisions/Plan top tabs bound to the unopened archived plan.
test('All Plans with 0 active and 1 archived plan shows No active plans yet and keeps top tabs unbound until opened', async () => {
  const archived = { ...PLAN, id: 'aaaaaaaaaaaa', title: 'Archived roadmap plan', archivedAt: PLAN.updated };
  const w = v2({ query: '?tab=plan' });
  w.plansReply = () => reply([archived])();
  deliver(w, full());
  await settle(); await settle();
  assert.equal($(w, '.plan-list-status h2').textContent, 'No active plans yet');
  assert.equal($(w, '#plan-clear'), null, 'no no-op Clear filters button on empty Active');
  assert.equal($(w, '#plan-view-archived').textContent, 'View Archived');
  assert.equal($(w, '#plan-stage-2').disabled, true, 'Decisions tab must not silently bind to an unopened archived plan');
  assert.equal($(w, '#plan-document').disabled, true, 'Plan tab must not silently bind to an unopened archived plan');
  assert.equal($(w, '#plan-subbar-target'), null);
  $(w, '#plan-view-archived').click();
  assert.equal($(w, '#plan-filter-Archived').getAttribute('aria-pressed'), 'true');
  assert.equal($(w, `#plan-title-${archived.id}`).textContent, 'Archived roadmap plan');
  // Explicitly opening the archived plan binds top tabs and displays its short title.
  $(w, `#plan-resume-${archived.id}`).click();
  assert.equal($(w, '#plan-subbar-target').textContent, 'Archived roadmap plan');
  $(w, '#plan-back').click();
  assert.equal($(w, '#plan-stage-2').disabled, false, 'explicitly opened archived plan stays targeted on All Plans');
  assert.equal($(w, '#plan-subbar-target').textContent, 'Archived roadmap plan');
});

// Bug it catches (#3601 D3): Discard draft was enabled when empty, discarded without confirmation when text or
// screenshots existed, and reset Planner CLI/model/effort and cached GitHub issues.
test('Discard draft disables when empty, confirms on non-empty input/screenshots, and keeps Planner and GitHub issues', async () => {
  const w = await page('?tab=plan');
  let issueFetches = 0;
  const baseFetch = w.fetch;
  w.fetch = (url, opt) => {
    if (url === 'api/plans/issues?repo=sample') issueFetches += 1;
    return baseFetch(url, opt);
  };
  assert.equal($(w, '#plan-discard').disabled, true, 'Discard draft is disabled when empty');
  choose(w, '#plan-planner-cli', 'codex');
  choose(w, '#plan-planner-model', 'gpt-6.2-sol');
  choose(w, '#plan-planner-effort', 'low');
  $(w, '#plan-src-issue').click();
  await settle();
  assert.equal(issueFetches, 1);
  assert.equal($(w, '#plan-discard').disabled, true, 'switching tabs with no selection keeps Discard disabled');
  $(w, '[data-gh="3341"]').click();
  assert.equal($(w, '#plan-discard').disabled, false, 'selecting an issue enables Discard draft');
  type(w, '#gh-refine-note', 'Clarify error states');
  // First click opens confirm dialog without discarding yet.
  $(w, '#plan-discard').click();
  assert.ok($(w, 'dialog.plan-confirm[open]'), 'non-empty input requires discard confirmation');
  assert.equal($(w, '#gh-refine-note').value, 'Clarify error states');
  // Background refresh keeps the discard confirmation open.
  advance(w, 30000); await settle(); await settle();
  assert.ok($(w, 'dialog.plan-confirm[open]'), 'discard confirmation survives refresh');
  // Cancel keeps draft intact.
  $(w, '#plan-cancel').click();
  assert.equal($(w, 'dialog.plan-confirm'), null);
  assert.equal($(w, '#gh-refine-note').value, 'Clarify error states');
  // Confirm discards draft while keeping Planner selection and cached GitHub issues.
  $(w, '#plan-discard').click();
  $(w, '#plan-discard-confirm').click();
  assert.equal($(w, '#plan-brief').value, '');
  assert.equal($(w, '#plan-discard').disabled, true);
  assert.equal($(w, '#plan-planner-cli').value, 'codex', 'Planner CLI preserved on discard');
  assert.equal($(w, '#plan-planner-model').value, 'gpt-6.2-sol', 'Planner model preserved on discard');
  assert.equal($(w, '#plan-planner-effort').value, 'low', 'Planner effort preserved on discard');
  $(w, '#plan-src-issue').click();
  assert.equal(issueFetches, 1, 'cached GitHub issues reused without re-fetching after discard');
  assert.ok($(w, '[data-gh="3341"]'), 'cached GitHub issues remain visible');
  // Attaching a screenshot with an empty brief also enables Discard draft and requires confirmation.
  $(w, '#plan-src-prompt').click();
  const file = new w.File(['shot'], 'shot.png', { type: 'image/png' });
  const paste = new w.Event('paste', { bubbles: true, cancelable: true });
  Object.defineProperty(paste, 'clipboardData', { value: { files: [file] } });
  w.document.dispatchEvent(paste);
  await settle(); await settle();
  assert.equal($(w, '#plan-discard').disabled, false, 'attached screenshot enables Discard draft');
  $(w, '#plan-discard').click();
  assert.ok($(w, 'dialog.plan-confirm[open]'), 'attached screenshot requires discard confirmation');
  $(w, '#plan-discard-confirm').click();
  assert.equal($(w, '.plan-thumb'), null);
  assert.equal($(w, '#plan-discard').disabled, true);
});

// Bug it catches (#3601 D4): Start Planning stayed enabled on blank New Idea briefs, and Saved Plan cards used
// Edit/Clone while the open-plan header used Rename/Duplicate and lacked Archive/Unarchive.
test('Start Planning disables on blank New Idea brief and Saved Plan cards match open-plan header actions', async () => {
  const plans = { sample: [{ ...PLAN, title: 'Board filters' }] };
  const w = v2({ query: '?tab=plan' }), fetch = w.fetch, posts = [];
  w.plansReply = () => reply(plans.sample)();
  w.fetch = (url, opt) => {
    if (opt?.method !== 'POST' || !url.startsWith('api/plans/')) return fetch(url, opt);
    const body = JSON.parse(opt.body);
    posts.push([url, body]);
    if (url.endsWith('/archive')) plans.sample = [{ ...plans.sample[0], planRev: body.rev + 1, archivedAt: PLAN.updated }];
    if (url.endsWith('/unarchive')) plans.sample = [{ ...plans.sample[0], planRev: body.rev + 1, archivedAt: null }];
    return Promise.resolve({ ok: true, status: 200, text: async () => '' });
  };
  deliver(w, full());
  await settle(); await settle();
  assert.equal($(w, '#plan-brief').labels[0].textContent, 'Brief');
  assert.match($(w, '#plan-brief').placeholder, /plan brief/i);
  const composer = () => $(w, '#plan-brief').closest('details');
  assert.equal(composer().open, true, 'saved plans must not hide the composer');
  $(w, '#plan-new').click();
  assert.equal(composer().open, false);
  $(w, '#plan-new').click();
  assert.equal(composer().open, true);
  assert.equal($(w, '#plan-start').disabled, true, 'Start planning disabled while New idea brief is blank');
  assert.match($(w, '#plan-start').title, /plan brief/i);
  type(w, '#plan-brief', '   \n ');
  assert.equal($(w, '#plan-start').disabled, true, 'whitespace-only brief keeps Start planning disabled');
  type(w, '#plan-brief', 'Unify empty states');
  assert.equal($(w, '#plan-start').disabled, false, 'typing a brief enables Start planning');
  const cardActs = [...$(w, '.saved-card .card-icon-acts').querySelectorAll('button')].map((b) => b.textContent);
  assert.deepEqual(cardActs, ['Rename', 'Duplicate', 'Archive', 'Delete']);
  $(w, `#plan-resume-${PLAN.id}`).click();
  const headerActs = () => {
    assert.ok($(w, '#plan-header-more-panel').hidden);
    $(w, '#plan-header-more').click();
    assert.equal($(w, '#plan-header-more-panel').hidden, false);
    return [...$(w, '#plan-header-more-panel').querySelectorAll('button')].map((b) => b.textContent);
  };
  assert.deepEqual(headerActs(), ['Rename', 'Move to…', 'Duplicate', 'Archive', 'Delete']);
  // Archive and Unarchive work directly from the open-plan header.
  $(w, `#plan-archive-${PLAN.id}`).click();
  await settle(); await settle();
  assert.deepEqual(posts.splice(0), [[`api/plans/${PLAN.id}/archive`, { repo: 'sample', rev: 1 }]]);
  assert.deepEqual(headerActs(),
    ['Rename', 'Move to…', 'Duplicate', 'Unarchive', 'Delete']);
  $(w, `#plan-unarchive-${PLAN.id}`).click();
  await settle(); await settle();
  assert.deepEqual(posts.splice(0), [[`api/plans/${PLAN.id}/unarchive`, { repo: 'sample', rev: 2 }]]);
  assert.deepEqual(headerActs(),
    ['Rename', 'Move to…', 'Duplicate', 'Archive', 'Delete']);
  $(w, '#plan-back').click();
  assert.ok(composer().open, 'returning to a typed draft must reveal it');
  assert.equal($(w, '#plan-brief').value, 'Unify empty states');
});

// Bug it catches: after POST api/plans returns 202 and before reread() resolves, Plan flashed "No plan open yet"
// above a bare "Working…" pill instead of showing a starting state with a spinner and brief preview.
test('Start plan shows Starting plan… with a spinner and brief preview before reread() resolves', async () => {
  const w = await page('?tab=plan', { sample: [] });
  type(w, '#plan-brief', 'Fix `plan-actions.js` <img src=x>\n\nShow starting state');
  $(w, '#plan-start').click();
  let gate = null;
  w.plansReply = () => new Promise((res) => { gate = res; });
  await settle(); await settle();
  assert.equal(w.planPosts.length, 1);
  assert.ok($(w, '.plan-tools.plan-starting'), 'starting state container is drawn');
  assert.equal($(w, '.plan-tools.plan-starting').getAttribute('role'), 'status');
  assert.equal($(w, '.plan-head .plan-spinner').getAttribute('aria-hidden'), 'true');
  assert.equal($(w, '.plan-head .plan-title').textContent, 'Starting plan…');
  assert.ok(!$(w, '#panel-plan').textContent.includes('No plan open yet'), 'must not flash No plan open yet');
  const preview = $(w, '.plan-start-brief');
  assert.ok(preview, 'brief preview is shown');
  assert.equal(preview.textContent, 'Fix plan-actions.js <img src=x> Show starting state');
  assert.equal(preview.querySelector('code')?.textContent, 'plan-actions.js');
  assert.equal(preview.querySelector('img'), null);
  assert.equal($(w, '#plan-bar').hidden, true, 'no bare Working… pill while starting');
  gate(reply([{ ...PLAN, id: 'fedcba987654' }])());
  await settle(); await settle();
  assert.equal($(w, '.plan-starting'), null, 'starting state clears once the plan is read');
  assert.match($(w, '.plan-head').textContent, /Plan fedcba987654/);
  assert.ok($(w, '.plan-decisions'), 'Decisions opens once reread() resolves');
});

// Issue 3598 (E2). Bug it catches: Revise plan posted POST /draft directly without warning when a decision had an
// unsent customization note, silently dropping that note.
test('Revise plan confirms with unsent-note warning and reseat when a decision has an unsent note', async () => {
  const decisions = [
    { id: 'D-01', title: 'Store', chosen: 'A', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] },
    { id: 'D-02', title: 'Layout', chosen: 'B', options: [{ id: 'A', name: 'Tabs' }, { id: 'B', name: 'Stack' }] },
  ];
  const p = { ...PLAN, planRev: 4, batchFresh: true, decisions, decisionNames: ['d1', 'd2'],
    saved: { decision: true, filed: false, mockup: false, review: false },
    batch: [{ at: 1, title: 'T1', body: 'B1', ui: false, mockupLines: null, mockupRanges: null,
      batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok' }] };
  const w = await page('?tab=plan', { sample: [p] });
  w.draftReply = () => ({ rev: p.planRev, markdown: '# Saved\n', issues: [{ title: 'T1', body: 'B1' }], mockup: null });
  w.logReply = { events: [{ run: 1, kind: 'end', state: 'done' }], cursor: 1 };
  // Type unsent notes on both decisions, then switch to Plan and click Revise plan with a reseated effort.
  const note1 = $(w, '#plan-dec-custom');
  note1.value = 'Use WAL';
  note1.dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '#plan-dec-2').click();
  const note2 = $(w, '#plan-dec-custom');
  note2.value = 'Keep cards compact';
  note2.dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '#plan-document').click();
  await settle(); await settle();
  const effort = $(w, '#plan-planner-effort');
  effort.value = 'medium';
  effort.dispatchEvent(new w.Event('change', { bubbles: true }));
  const input = () => $(w, '#plan-revise-input');
  const message = 'Split @1 into two issues';
  input().value = message;
  input().dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '#plan-revise-send').click();
  await settle();
  assert.deepEqual(w.planPosts, [], 'Revise plan must not post directly while a decision has an unsent note');
  const dialog = $(w, 'dialog.plan-confirm');
  assert.ok(dialog, 'Revise plan opens confirmation dialog when a decision has an unsent note');
  assert.match(dialog.textContent, /Revise plan/, 'confirmation uses Revise plan title');
  assert.match(dialog.textContent, /Split @1 into two issues/, 'confirmation shows the revise instructions');
  assert.match(dialog.textContent, /unsent notes on D-01, D-02/, 'confirmation warns before dropping unsent notes');
  assert.match(dialog.textContent, /claude · claude-opus-5-5 · medium/, 'confirmation shows the reseated seat');
  assert.match(dialog.textContent, /\$0\.12 spent of \$5\.00/, 'confirmation shows plan budget context');
  // Canceling keeps the revise text and sends nothing; confirming posts the revise body with the reseated seat.
  $(w, '#plan-cancel').click();
  assert.equal(w.document.querySelector('dialog.plan-confirm'), null);
  assert.deepEqual(w.planPosts, []);
  assert.equal(input().value, message);
  $(w, '#plan-revise-send').click();
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts, [{ url: `api/plans/${p.id}/draft`,
    body: { repo: 'sample', rev: 4, message, seat: { cli: 'claude', model: 'claude-opus-5-5', effort: 'medium' } } }]);
  assert.equal(input().value, '', 'confirmed revise clears the revise field');
});

// Bug it catches (#3599): #plan-bar used amber warning styling for ok/bad/warn notices, had no Close dismiss button
// for non-busy notices, and did not scroll into view when an error notice appeared off-screen.
test('#plan-bar styles notices by tone, adds Close dismiss when idle, and scrolls off-screen errors into view', async () => {
  const w = await page('?tab=plan', { sample: [PLAN] });
  const st = w.document.createElement('style');
  st.textContent = read('ct-base.css');
  w.document.head.append(st);
  const fetch = w.fetch;
  let postReply = null;
  w.fetch = (url, opt) => {
    if (opt?.method === 'POST' && /^api\/plans(\/|$)/.test(url) && postReply) return postReply(url, opt);
    return fetch(url, opt);
  };
  let scrolls = 0;
  let barRect = { top: -80, bottom: -32, left: 0, right: 600, width: 600, height: 48 };
  const origRect = w.HTMLElement.prototype.getBoundingClientRect;
  w.HTMLElement.prototype.getBoundingClientRect = function () {
    return this.id === 'plan-bar' ? barRect : origRect.call(this);
  };
  w.HTMLElement.prototype.scrollIntoView = function () {
    if (this.id === 'plan-bar') scrolls += 1;
  };
  // Return to 1. Brief and trigger a failed start (off-screen bad notice).
  $(w, '#plan-back').click();
  postReply = () => Promise.resolve({ ok: false, status: 400, text: async () => 'Planner refused the request' });
  type(w, '#plan-brief', 'Add notice tones');
  $(w, '#plan-start').click();
  await settle(); await settle();
  const badBar = $(w, '#plan-bar');
  assert.equal(badBar.dataset.tone, 'bad');
  assert.equal(w.getComputedStyle(badBar).backgroundColor, 'rgb(253, 230, 228)');
  assert.equal(w.getComputedStyle(badBar).borderColor, 'rgb(168, 32, 26)');
  assert.equal(scrolls, 1, 'off-screen error notice scrolls #plan-bar into view once');
  const closeBtn = $(w, '#plan-note-close');
  assert.ok(closeBtn, 'non-busy error notice shows Close dismiss button');
  assert.equal(closeBtn.textContent, 'Close');
  // An idle poll redraw while the same error stays open must not scroll again.
  advance(w, 30000);
  await settle(); await settle();
  assert.equal(scrolls, 1, 'unchanged error notice does not re-scroll on poll');
  // Clicking Close dismisses the notice and hides #plan-bar.
  $(w, '#plan-note-close').click();
  assert.equal($(w, '#plan-bar').hidden, true);
  // Trigger a warn notice (stale armed rev on confirm): styled warn, dismissible, does not scroll.
  $(w, `.saved-card .btn-primary`).click();
  $(w, '#plan-back').click();
  w.plansReply = () => reply([{ ...PLAN, planRev: 2 }])();
  $(w, '#plan-start').click();
  await settle(); await settle();
  const warnBar = $(w, '#plan-bar');
  assert.equal(warnBar.dataset.tone, 'warn');
  assert.equal(w.getComputedStyle(warnBar).backgroundColor, 'rgb(252, 239, 214)');
  assert.equal(w.getComputedStyle(warnBar).borderColor, 'rgb(128, 68, 0)');
  assert.equal(scrolls, 1, 'warn notice does not trigger error scroll');
  assert.ok($(w, '#plan-note-close'), 'warn notice is dismissible');
  $(w, '#plan-note-close').click();
  // Trigger a success notice (ok tone): no Close while busy (reread pending), Close appears once idle, green style, no scroll.
  postReply = null;
  let releaseList = null;
  w.plansReply = () => new Promise((res) => { releaseList = res; });
  w.fetch = (url, opt) => (opt && url === 'api/plans'
    ? Promise.resolve({ ok: true, status: 202, text: async () => '{"plan":"fedcba987654","run":1}' })
    : fetch(url, opt));
  // First reread in confirm() needs to resolve, then POST runs, then finally reread() holds busy=true.
  let listCalls = 0;
  w.plansReply = () => {
    listCalls += 1;
    if (listCalls === 1) return reply([{ ...PLAN, planRev: 2 }])();
    return new Promise((res) => { releaseList = res; });
  };
  $(w, '#plan-start').click();
  await settle(); await settle();
  assert.equal($(w, '#plan-note-close'), null, 'busy notice must not render Close dismiss button');
  releaseList(reply([{ ...PLAN, id: 'fedcba987654', planRev: 1, state: 'running', run: 1 }])());
  await settle(); await settle();
  const okBar = $(w, '#plan-bar');
  assert.equal(okBar.dataset.tone, 'ok');
  assert.equal(w.getComputedStyle(okBar).backgroundColor, 'rgb(224, 243, 232)');
  assert.equal(w.getComputedStyle(okBar).borderColor, 'rgb(21, 128, 61)');
  assert.equal(scrolls, 1, 'ok notice does not scroll #plan-bar');
  assert.ok($(w, '#plan-note-close'), 'idle ok notice renders Close dismiss button');
  $(w, '#plan-note-close').click();
  assert.equal($(w, '#plan-bar').hidden, true);
  // On-screen error notice must not call scrollIntoView.
  barRect = { top: 40, bottom: 90, left: 0, right: 600, width: 600, height: 50 };
  w.plansReply = () => reply([{ ...PLAN, id: 'fedcba987654', planRev: 1, state: 'done', run: 1 }])();
  // The Start button takes no press while it shows "Started", for 2.5 seconds after the good start above.
  advance(w, 2500);
  await settle(); await settle();
  $(w, '#plan-back').click();
  w.fetch = (url, opt) => (opt && url === 'api/plans'
    ? Promise.resolve({ ok: false, status: 400, text: async () => 'On-screen failure' })
    : fetch(url, opt));
  type(w, '#plan-brief', 'Retry while visible');
  $(w, '#plan-start').click();
  await settle(); await settle();
  assert.equal($(w, '#plan-bar').dataset.tone, 'bad');
  assert.equal(scrolls, 1, 'on-screen error notice does not scroll');
});

// Bug it catches (#3599): empty-brief validation gave no highlight on #plan-brief and no inline error next to
// Start Planning ->, leaving the reason hidden in a hover title or off-screen top bar.
test('empty-brief validation highlights #plan-brief and shows an inline error next to Start Planning ->', async () => {
  const w = await page('?tab=plan');
  const st = w.document.createElement('style');
  st.textContent = read('ct-base.css');
  w.document.head.append(st);
  const brief = () => $(w, '#plan-brief');
  const err = () => $(w, '#plan-start-error');
  const start = () => $(w, '#plan-start');
  // Untouched fresh brief has no error highlight yet.
  assert.equal(brief().classList.contains('is-invalid'), false);
  assert.equal(err().hidden, true);
  assert.equal(err().nextElementSibling, start(), 'inline error sits directly next to Start planning ->');
  // Typing whitespace highlights #plan-brief and shows the inline error while keeping Start Planning disabled.
  type(w, '#plan-brief', '   \n ');
  assert.equal(start().disabled, true);
  assert.equal(brief().classList.contains('is-invalid'), true);
  assert.equal(brief().getAttribute('aria-invalid'), 'true');
  assert.equal(w.getComputedStyle(brief()).borderColor, 'rgb(168, 32, 26)');
  assert.equal(err().hidden, false);
  assert.match(err().textContent, /Write a plan brief before starting/);
  // Typing a valid brief clears the highlight and inline error immediately.
  type(w, '#plan-brief', 'Add inline feedback');
  assert.equal(brief().classList.contains('is-invalid'), false);
  assert.equal(brief().getAttribute('aria-invalid'), null);
  assert.equal(err().hidden, true);
  assert.equal(start().disabled, false);
  // Clearing the brief back to empty highlights #plan-brief and shows the inline error again.
  type(w, '#plan-brief', '');
  assert.equal(brief().classList.contains('is-invalid'), true);
  assert.equal(err().hidden, false);
  assert.match(err().textContent, /Write a plan brief before starting/);
  // Blurring an untouched empty brief after a clean switch also shows the inline error.
  $(w, '#plan-src-issue').click();
  $(w, '#plan-src-prompt').click();
  assert.equal(brief().classList.contains('is-invalid'), false);
  brief().dispatchEvent(new w.Event('blur'));
  assert.equal(brief().classList.contains('is-invalid'), true);
  assert.equal(err().hidden, false);
});

// Bug it catches (#3608 D1): selecting an Antigravity model with an embedded effort suffix left #plan-planner-effort
// enabled with a contradictory effort, or disabled Effort on models without a suffix, or posted a mismatched effort.
test('Planner locks Effort with tooltip on embedded-effort models, sends valid payload, and unlocks on suffix-free models', async () => {
  const d = full(), b = d.panels.rules.data.modelSettings.builder;
  b.clis.antigravity = { models: ['gemini-4-neon-high', 'gemini-4-neon-medium', 'gemini-3.1-pro'], efforts: ['low', 'medium', 'high', 'xhigh'] };
  b.models.antigravity = [];
  b.modelEfforts = {
    'gemini-4-neon-high': ['low', 'medium', 'high'],
    'gemini-4-neon-medium': ['low', 'medium', 'high'],
    'gemini-3.1-pro': ['low', 'medium', 'high'],
  };
  const w = await page('?tab=plan', {}, d);
  assert.equal($(w, '#plan-planner-effort').disabled, false, 'Claude model keeps Effort enabled');
  assert.equal($(w, '#plan-planner-effort').title, '');
  choose(w, '#plan-planner-effort', 'low');
  choose(w, '#plan-planner-cli', 'antigravity');
  assert.equal($(w, '#plan-planner-model').value, 'gemini-4-neon-high');
  assert.equal($(w, '#plan-planner-effort').value, 'high', 'Effort syncs to embedded suffix instead of keeping low');
  assert.equal($(w, '#plan-planner-effort').disabled, true, 'Effort locks when model embeds effort');
  assert.match($(w, '#plan-planner-effort').title, /Effort \(high\) is set by the selected model/);
  choose(w, '#plan-planner-model', 'gemini-4-neon-medium');
  assert.equal($(w, '#plan-planner-effort').value, 'medium');
  assert.equal($(w, '#plan-planner-effort').disabled, true);
  assert.match($(w, '#plan-planner-effort').title, /Effort \(medium\) is set by the selected model/);
  type(w, '#plan-brief', 'Use embedded effort model');
  $(w, '#plan-start').click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts.map((p) => JSON.parse(JSON.stringify(p))), [{
    url: 'api/plans',
    body: { repo: 'sample', cli: 'antigravity', model: 'gemini-4-neon-medium', effort: 'medium', message: 'Use embedded effort model' },
  }]);
  // Switching to an Antigravity model without an embedded suffix unlocks Effort again.
  $(w, '#plan-back').click();
  choose(w, '#plan-planner-model', 'gemini-3.1-pro');
  assert.equal($(w, '#plan-planner-effort').disabled, false, 'suffix-free model unlocks Effort');
  assert.equal($(w, '#plan-planner-effort').title, '');
  choose(w, '#plan-planner-effort', 'low');
  assert.equal($(w, '#plan-planner-effort').value, 'low');
});

// Bug it catches (#3608 D2): the redundant .cli-tag pill rendered next to #plan-planner-cli, or .plan-seat-price
// disappeared inside open plans or lacked the "Input / output price per 1M tokens" tooltip.
test('Planner omits .cli-tag and keeps 1M pricing with tooltip visible on both All Plans and open plans', async () => {
  const d = full(), rate = (model, input, output) => ({ model, input, output, cacheRead: input / 10 });
  d.panels.rules.data.prices = { builtIn: [rate('claude-opus-5-5', 4, 20)], aliases: {}, names: {},
    overrides: { 'claude-opus-5-5': { input: 5, output: 25, cacheRead: 0.5 } }, seen: [], missing: [] };
  const w = await page('?tab=plan', { sample: [PLAN] }, d);
  const price = () => $(w, '.inline-seat-bar .plan-seat-price');
  // Open plan screen (dr.screen === 'work').
  assert.equal($(w, '.inline-seat-bar .cli-tag'), null, 'no redundant .cli-tag in open plan');
  assert.equal(price().textContent, '$5 / $25 per 1M', '1M pricing stays visible in open plan');
  assert.equal(price().title, 'Input / output price per 1M tokens');
  choose(w, '#plan-planner-model', 'claude-sonnet-5-5');
  assert.equal(price().textContent, 'No price (not listed)', 'unlisted model shows No price in open plan');
  assert.equal(price().title, 'Input / output price per 1M tokens');
  // All Plans screen (dr.screen === 'list').
  $(w, '#plan-back').click();
  assert.equal($(w, '.inline-seat-bar .cli-tag'), null, 'no redundant .cli-tag on All Plans');
  assert.equal(price().textContent, '$5 / $25 per 1M', '1M pricing stays visible on All Plans');
  assert.equal(price().title, 'Input / output price per 1M tokens');
});

// Bug it catches (#3608 D3, E5, E6): LLM-triggering buttons across Brief, Decisions (including Draft Plan ->),
// Draft, and Retry last turn (bar + run banner) lacked consistent .chip.chip-warn.cost-hint cues, showed stale runUsd
// after reseating, or leaked .cost-hint onto free local actions.
test('all paid Plan buttons render .cost-hint with runUsd or Paid run, drop stale estimates on reseat, and leave free buttons unmarked', async () => {
  const decisions = [
    { id: 'D-01', title: 'Store', chosen: 'A', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] },
    { id: 'D-02', title: 'Layout', chosen: 'A', options: [{ id: 'A', name: 'Tabs' }, { id: 'B', name: 'Stack' }] },
  ];
  const batch = [{ at: 1, title: 'Issue 1', body: 'Details', ui: false, mockupLines: null, mockupRanges: null,
    batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok' }];
  const priced = { ...PLAN, planRev: 4, runUsd: 0.08, batch, batchFresh: false, decisions, decisionNames: ['D-01', 'D-02'],
    saved: { decision: true, mockup: false, review: false, filed: false } };
  const undrafted = { ...priced, id: '111111111111', batch: null, batchFresh: true };
  const resumable = { ...FAILED, id: '222222222222', runUsd: 0.08 };
  const deadRun = { ...PLAN, id: '333333333333', state: 'running', run: 2, runUsd: 0.08,
    live: { kind: 'talk', run: 2, startedAt: '2026-12-08T05:00:00Z', alive: false } };
  const w = await page('?tab=plan', { sample: [priced, undrafted, resumable, deadRun] });
  const st = w.document.createElement('style');
  st.textContent = read('ct-base.css');
  w.document.head.append(st);
  const fetch = w.fetch;
  w.fetch = (url, opt) => (url.startsWith(`api/plans/${priced.id}/draft?`)
    ? Promise.resolve({ ok: true, status: 200, json: async () => ({ rev: 4, markdown: '# Plan\n', mockup: null, issues: [{ title: 'Issue 1', body: 'Details' }] }) })
    : fetch(url, opt));
  const hint = (sel) => $(w, `${sel} .cost-hint`);
  // 2. Decisions: Apply, + 4 More, and Send choices show ~$0.08 using shared chip/chip-warn styles; free controls have no .cost-hint.
  for (const sel of ['#plan-apply', '#plan-more', '#plan-send-choices']) {
    const hEl = hint(sel);
    assert.equal(hEl?.textContent, '~$0.08', `${sel} shows estimated run cost`);
    assert.ok(hEl.classList.contains('chip') && hEl.classList.contains('chip-warn'), `${sel} reuses .chip.chip-warn`);
  }
  assert.equal($(w, '#plan-more').title, 'Generate 4 more options with the planner (paid run, ~$0.08)');
  assert.equal(w.getComputedStyle(hint('#plan-more')).whiteSpace, 'nowrap');
  assert.equal(w.getComputedStyle(hint('#plan-more')).borderRadius, '999px');
  for (const sel of ['#plan-clear', '#plan-dec-prev', '#plan-dec-next']) {
    assert.equal(hint(sel), null, `free control ${sel} has no .cost-hint`);
  }
  // 3. Draft & Review: Draft/Re-draft and Revise plan show Paid run; free actions have no .cost-hint.
  $(w, '#plan-document').click();
  await settle(); await settle();
  for (const sel of ['#plan-rv-draft', '#plan-revise-send']) {
    assert.equal(hint(sel)?.textContent, 'Paid run', `${sel} has no draft price`);
  }
  for (const sel of ['#btn-open-drawer', '#plan-md-copy', '#plan-md-download']) {
    assert.equal(hint(sel), null, `free control ${sel} has no .cost-hint`);
  }
  // A new effort drops the estimate on Decisions and keeps the draft cue.
  choose(w, '#plan-planner-effort', 'medium');
  for (const sel of ['#plan-rv-draft', '#plan-revise-send']) {
    assert.equal(hint(sel)?.textContent, 'Paid run', `${sel} keeps the draft cue after reseat`);
  }
  $(w, '#plan-file-step').click();
  assert.equal(hint('#plan-preflight'), null, 'preflight has no paid run hint');
  $(w, '#plan-stage-2').click();
  for (const sel of ['#plan-apply', '#plan-more', '#plan-send-choices']) {
    assert.equal(hint(sel)?.textContent, 'Paid run', `${sel} drops stale runUsd after reseat`);
  }
  assert.equal($(w, '#plan-more').title, 'Generate 4 more options with the planner (paid run)', '+ 4 More tooltip agrees with cost cue after reseat');
  // Draft plan keeps its cue across a change of seat.
  $(w, '#plan-back').click();
  $(w, `#plan-resume-${undrafted.id}`).click();
  $(w, '#plan-dec-2').click();
  assert.equal(hint('#plan-dec-next')?.textContent, 'Paid run', 'Draft plan -> has no draft price');
  choose(w, '#plan-planner-effort', 'medium');
  assert.equal(hint('#plan-dec-next')?.textContent, 'Paid run', 'Draft plan -> keeps the draft cue after reseat');
  // Retry last turn in #plan-bar (resumable plan) shows ~$0.08 and drops stale runUsd after reseat.
  $(w, '#plan-back').click();
  $(w, `#plan-resume-${resumable.id}`).click();
  assert.equal(hint(`#plan-bar #plan-rerun-${resumable.id}`)?.textContent, '~$0.08', 'bar Retry last turn shows runUsd');
  choose(w, '#plan-planner-effort', 'medium');
  assert.equal(hint(`#plan-bar #plan-rerun-${resumable.id}`)?.textContent, 'Paid run', 'bar Retry last turn drops stale runUsd after reseat');
  // Retry last turn in .run-banner (dead running process) shows ~$0.08.
  $(w, '#plan-back').click();
  $(w, `#plan-resume-${deadRun.id}`).click();
  assert.equal(hint(`.plan-bar-run #plan-rerun-${deadRun.id}`)?.textContent, '~$0.08', 'run-banner Retry last turn shows runUsd');
  // 1. Brief: Start Planning -> shows Paid run; free composer buttons have no .cost-hint.
  $(w, '#plan-back').click();
  assert.equal(hint('#plan-start')?.textContent, 'Paid run');
  for (const sel of ['#plan-discard', '#btn-shot-attach', '#plan-src-issue']) {
    assert.equal(hint(sel), null, `free control ${sel} has no .cost-hint`);
  }
});

// Bug it catches (h738e495ce9b9): Saved Plan cards showed only settled spent while running and patchLive only patched
// open-plan Plan spend, so live polls on 1. Brief never updated .saved-card-spend until a structural redraw.
test('Saved Plan card shows live planner spend and patches .saved-card-spend in place across polls', async () => {
  const running = {
    ...PLAN, name: 'Live draft', state: 'running', run: 2, draftRun: 2, spent: 0.12,
    live: { kind: 'chat', run: 2, startedAt: '2026-12-08T05:01:00Z', alive: true, lastOutputAt: '2026-12-08T05:01:55Z', usd: 1.26 },
  };
  const unpriced = { ...PLAN, id: 'fedcba987654', name: 'New plan', spent: null, shots: [{ name: 'a.png' }] };
  let listNow = [running, unpriced];
  const w = v2({ query: '?tab=plan' });
  w.plansReply = () => reply(listNow)();
  deliver(w, full());
  await settle(); await settle();
  const card = (id) => $(w, `#plan-title-${id}`)?.closest('.saved-card');
  const studio = $(w, '.plan-studio');
  assert.equal(card(running.id).querySelector('.chip.saved-card-spend')?.textContent, '$1.38 / $5.00', 'running card shows settled + live spend');
  assert.equal(card(unpriced.id).querySelector('.saved-card-spend'), null, 'unpriced card omits spend');

  // Live poll changes only live.usd / spent: patchLive updates .saved-card-spend in place without rebuilding .plan-studio.
  listNow = [
    { ...running, live: { ...running.live, usd: 1.88 } },
    { ...unpriced, spent: 0.25 },
  ];
  advance(w, 2000);
  await settle(); await settle();
  assert.equal($(w, '.plan-studio'), studio, 'live spend poll patches Saved plans in place');
  assert.equal(card(running.id).querySelector('.chip.saved-card-spend')?.textContent, '$2.00 / $5.00', 'running card updates live spend in place');
  assert.equal(card(unpriced.id).querySelector('.chip.saved-card-spend')?.textContent, '$0.25 / $5.00', 'newly priced card inserts spend in place');

  // Settling the run keeps settled spend without double-counting a lingering live.usd.
  listNow = [{ ...running, state: 'done', spent: 2.0, live: { ...running.live, alive: false } }, { ...unpriced, spent: 0.25 }];
  advance(w, 2000);
  await settle(); await settle();
  assert.equal(card(running.id).querySelector('.chip.saved-card-spend')?.textContent, '$2.00 / $5.00', 'settled card does not double-count');
});

function twoProjects() {
  const d = full(), r = d.panels.rules.data;
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  r.repos = ['sample', 'widgetshop'];
  r.others = { widgetshop: { ...JSON.parse(JSON.stringify(r)), repo: 'widgetshop', repos: undefined, others: undefined } };
  return d;
}

test('All projects cannot carry issue 7 or its notes across projects or replace the new selection with a late refresh', async () => {
  const d = twoProjects();
  d.panels.rules.data.others.widgetshop.modelSettings.builder.effort = 'medium';
  const w = await page('?tab=plan', {}, d), fetch = w.fetch;
  const asks = [];
  let finish;
  w.fetch = (url, opt) => {
    if (!url.startsWith('api/plans/issues?')) return fetch(url, opt);
    const repo = new URLSearchParams(url.split('?')[1]).get('repo');
    asks.push(repo);
    const result = reply({ issues: [{ number: 7, title: repo + ' title' }] })();
    if (asks.length === 3) return new Promise((resolve) => { finish = () => resolve(result); });
    return Promise.resolve(result);
  };
  $(w, '#plan-src-issue').click();
  assert.deepEqual(asks, []);
  choose(w, '#plan-start-project', 'sample');
  await settle();
  $(w, '#gh-7').click();
  type(w, '#gh-refine-note', 'Only for sample');
  choose(w, '#plan-start-project', 'widgetshop');
  await settle();
  assert.equal($(w, '#gh-loaded-box'), null);
  assert.equal($(w, '#plan-start').disabled, true);
  assert.equal($(w, '#gh-list').textContent, '#7 widgetshop title');
  $(w, '#gh-7').click();
  assert.equal($(w, '#gh-refine-note').value, '');
  choose(w, '#plan-start-project', 'sample');
  choose(w, '#plan-start-project', 'widgetshop');
  await settle();
  $(w, '#gh-7').click();
  assert.deepEqual(asks, ['sample', 'widgetshop', 'sample', 'widgetshop']);
  finish();
  await settle();
  assert.equal($(w, '#gh-list').textContent, '#7 widgetshop title');
  assert.equal($(w, '#gh-sel-title').textContent, 'widgetshop title');
  assert.equal($(w, '#gh-sel-num').textContent, 'widgetshop#7');
  $(w, '#plan-start').click();
  await settle();
  assert.equal(w.planPosts[0].body.repo, 'widgetshop');
  assert.equal(w.planPosts[0].body.issue, 7);
  assert.equal(w.planPosts[0].body.effort, 'medium');
});

test('a writable workspace cannot enable Start for a read-only target project', async () => {
  const w = await page('?tab=plan', {}, twoProjects());
  w.plansReply = () => ({ ...reply([])(), headers: new w.Headers({ 'X-Plan-Access': 'read' }) });
  type(w, '#plan-brief', 'Add board filters');
  choose(w, '#plan-start-project', 'widgetshop');
  await settle();
  assert.equal($(w, '#plan-start').disabled, true);
  assert.match($(w, '.composer-card').textContent, /Read only.*widgetshop/);
});

test('All projects leaked the default list after loading and opened plans under the wrong project', async () => {
  const other = { ...PLAN, id: 'ba9876543210' };
  const w = await page('?tab=plan&view=brief', { sample: [PLAN], widgetshop: [other] }, twoProjects());
  const status = () => $(w, '.plan-resume .plan-list-status').textContent;
  assert.equal(status(), 'Choose a project to see its plans.');
  assert.equal($(w, '.saved-card'), null);
  choose(w, '#plan-start-project', 'widgetshop');
  assert.match(status(), /Reading plans…/);
  await settle();
  assert.equal($(w, '#plan-resume-' + PLAN.id), null);
  assert.ok($(w, '#plan-resume-' + other.id));
  choose(w, '#plan-start-project', '');
  assert.equal(status(), 'Choose a project to see its plans.');
  choose(w, '#plan-start-project', 'widgetshop');
  $(w, '#plan-resume-' + other.id).click();
  await settle();
  assert.equal($(w, '.plan-studio').dataset.repo, 'widgetshop');
  assert.ok($(w, '.plan-head').textContent.includes(other.id));
  $(w, '#plan-back').click();
  assert.equal($(w, '#plan-start-project').value, 'widgetshop', 'Back lost the project of the open plan');
  assert.ok($(w, '#plan-resume-' + other.id));
});

test('All projects lost the saved list after starting a plan in the workspace project and going back', async () => {
  const plans = { sample: [] };
  const w = await page('?tab=plan&view=brief', plans, twoProjects());
  choose(w, '#plan-start-project', 'sample');
  type(w, '#plan-brief', 'Add board filters');
  $(w, '#plan-start').click();
  const started = { ...PLAN, id: 'fedcba987654' };
  plans.sample = [started];
  await settle(); await settle();
  assert.ok($(w, '.plan-head').textContent.includes(started.id));
  $(w, '#plan-back').click();
  assert.equal($(w, '#plan-start-project').value, 'sample');
  assert.ok($(w, '#plan-resume-' + started.id));
});

test('Opening workspace Decisions replaced the chosen project and erased its unsent issue and notes', async () => {
  const w = await page('?tab=plan&view=brief', { sample: [PLAN] }, twoProjects());
  const fetch = w.fetch;
  w.fetch = (url, opt) => url === 'api/plans/issues?repo=widgetshop'
    ? Promise.resolve(reply({ issues: [{ number: 7, title: 'Board filters' }] })())
    : fetch(url, opt);
  choose(w, '#plan-start-project', 'widgetshop');
  $(w, '#plan-src-issue').click();
  await settle();
  $(w, '#gh-7').click();
  type(w, '#gh-refine-note', 'Only for widgetshop');
  step(w, 2).click();
  assert.ok($(w, '.plan-head').textContent.includes(PLAN.id));
  $(w, '#plan-back').click();
  assert.equal($(w, '#plan-start-project').value, 'widgetshop');
  assert.equal($(w, '#gh-sel-num').textContent, 'widgetshop#7');
  assert.equal($(w, '#gh-refine-note').value, 'Only for widgetshop');
});

async function deleteWorkspacePlan(choice) {
  const plans = { sample: [PLAN] };
  const w = await page('?tab=plan&view=brief', plans, twoProjects());
  assert.equal($(w, '#plan-start-project').value, '');
  if (choice) choose(w, '#plan-start-project', choice);
  step(w, 2).click();
  $(w, '#plan-header-more').click();
  $(w, '#plan-delete-' + PLAN.id).click();
  $(w, '#plan-confirm-trash').click();
  plans.sample = [{ ...PLAN, planRev: 2, deletedAt: PLAN.updated }];
  await settle(); await settle();
  return w;
}

test('Decisions without a project choice hid the Trash notice after deleting the workspace plan', async () => {
  const w = await deleteWorkspacePlan();
  assert.deepEqual([...w.document.querySelectorAll('.plan-resume .plan-trash-status')].map((el) => el.textContent),
    ['Moved to Trash. Use Trash to restore this plan.']);
  assert.equal($(w, '#plan-start-project').value, 'sample');
});

test('Choosing another project hid the workspace Trash notice after Delete from Decisions', async () => {
  const w = await deleteWorkspacePlan('widgetshop');
  assert.equal($(w, '#plan-start-project').value, 'widgetshop');
  assert.match($(w, '.plan-resume .plan-trash-status').textContent, /sample.*Moved to Trash\. Use Trash to restore this plan\./s);
});

test('Undo after opening another saved plan left the new workspace locked', async () => {
  const other = { ...PLAN, id: 'ba9876543210' };
  const plans = { sample: [], widgetshop: [PLAN, other] };
  const w = await page('?tab=plan&view=brief', plans, twoProjects());
  choose(w, '#plan-start-project', 'widgetshop');
  await settle();
  $(w, '#plan-archive-' + PLAN.id).click();
  plans.widgetshop[0] = { ...PLAN, planRev: 2, archivedAt: PLAN.updated };
  await settle();
  $(w, '#plan-resume-' + other.id).click();
  await settle();
  $(w, '.toast-stack button').click();
  plans.widgetshop[0] = { ...PLAN, planRev: 3 };
  await settle();
  assert.equal(w.planPosts.at(-1).url, 'api/plans/' + PLAN.id + '/unarchive');
  assert.equal(w.planPosts.at(-1).body.repo, 'widgetshop');
  assert.equal($(w, '#plan-rename-' + other.id).disabled, false);
});

test('an idle default project delayed updates to the running saved plan in the chosen project', async () => {
  const plans = { sample: [], widgetshop: [{ ...PLAN, state: 'running' }] };
  const w = await page('?tab=plan&view=brief', plans, twoProjects());
  choose(w, '#plan-start-project', 'widgetshop');
  await settle();
  assert.match($(w, '.saved-card').textContent, /Running/);
  plans.widgetshop = [{ ...PLAN, spent: 1.23 }];
  advance(w, 2000);
  await settle();
  assert.doesNotMatch($(w, '.saved-card').textContent, /Running/);
  assert.match($(w, '.saved-card-spend').textContent, /1\.23/);
  $(w, '.toast-stack button').click();
  await settle();
  assert.equal($(w, '.plan-studio').dataset.repo, 'widgetshop', 'Open on the completion toast used the idle project');
  assert.ok($(w, '.plan-head').textContent.includes(PLAN.id));
});

// Bug it catches (#3891 D1): with All projects active, Start plan silently sent the new plan to the default project
// instead of requiring a Project choice starting on "Choose a project" with no value.
test('Start plan under All projects requires choosing a project before enabling Start and posts that project', async () => {
  const plans = { sample: [], widgetshop: [PLAN] };
  const w = await page('?tab=plan', plans, twoProjects());
  const project = () => $(w, '#plan-start-project');
  assert.ok(project(), 'required Project select renders under All projects');
  assert.equal(project().required, true, 'Project select is required');
  assert.deepEqual([...project().options].map((o) => [o.value, o.textContent]),
    [['', 'Choose a project'], ['sample', 'sample'], ['widgetshop', 'widgetshop']]);
  assert.equal(project().value, '', 'Project select starts on no value');
  type(w, '#plan-brief', 'Add board filters');
  assert.equal($(w, '#plan-start').disabled, true, 'Start stays disabled until a project is chosen');
  assert.match($(w, '#plan-start').title, /Choose a project before starting/);
  assert.equal($(w, '#plan-brief').classList.contains('is-invalid'), false, 'missing project does not highlight brief as invalid');
  $(w, '#plan-start').click();
  assert.deepEqual(w.planPosts, [], 'no POST is sent without a chosen project');
  choose(w, '#plan-start-project', 'widgetshop');
  await settle();
  assert.equal($(w, '#plan-start').disabled, false, 'Start enables once a project and brief are set');
  const post = w.fetch;
  w.fetch = (url, opt) => {
    if (opt && url === 'api/plans') plans.widgetshop = [{ ...PLAN, id: 'fedcba987654' }, PLAN];
    return post(url, opt);
  };
  $(w, '#plan-start').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.planPosts.map((p) => JSON.parse(JSON.stringify(p))), [{
    url: 'api/plans',
    body: { repo: 'widgetshop', cli: 'claude', model: 'claude-opus-5-5', effort: 'high', message: 'Add board filters' },
  }]);
  assert.equal(new URL(w.location.href).searchParams.get('project'), null, 'global Show stays on All projects');
  assert.equal(new URL(w.location.href).searchParams.get('repo'), 'widgetshop', 'steering switches to the started plan project');
  assert.equal($(w, '.plan-studio').dataset.repo, 'widgetshop', 'workspace opens under the chosen project');
  assert.match($(w, '.plan-head').textContent, /fedcba987654/, 'started plan opens in the chosen project');
});

// Bug it catches (#3891 D1): filtering Show to one project at the top showed an extra Project select in the composer
// instead of starting the plan directly in that selected project.
test('Start plan with one project selected at the top omits the Project field and posts that project', async () => {
  const w = await page('?tab=plan&project=widgetshop', { sample: [], widgetshop: [] }, twoProjects());
  assert.equal($(w, '#plan-start-project'), null, 'no extra Project field when one project is selected at top');
  type(w, '#plan-brief', 'Single project plan');
  assert.equal($(w, '#plan-start').disabled, false, 'Start is enabled once brief is filled');
  $(w, '#plan-start').click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts.map((p) => JSON.parse(JSON.stringify(p))), [{
    url: 'api/plans',
    body: { repo: 'widgetshop', cli: 'claude', model: 'claude-opus-5-5', effort: 'high', message: 'Single project plan' },
  }]);
});

// Bug it catches (#3909): #gh-sel-body rendered loaded GitHub issue bodies as one flat plain-text paragraph instead of
// formatted Markdown through window.PLAN_MD.el().
test('loaded GitHub issue body renders formatted Markdown safely in #gh-sel-body', async () => {
  const w = await started();
  w.issues = [{
    number: 4100,
    title: 'Render issue Markdown',
    labels: [{ name: 'area:board' }],
    body: [
      '## Summary',
      '> Quoted **bold** and ~~old~~',
      '- [x] Done with `code`',
      '',
      '| A | B |',
      '| - | - |',
      '| 1 | 2 |',
      '',
      '<b>literal</b>',
    ].join('\n'),
  }];
  const click = composerClick(w);
  click('Load GitHub issue');
  await settle();
  click('#4100 area:board Render issue Markdown');
  const body = $(w, '#gh-sel-body');
  assert.equal(body.tagName, 'DIV');
  assert.ok(body.classList.contains('plan-md'));
  assert.equal(body.querySelector('h3.plan-md-h').textContent, 'Summary');
  assert.equal(body.querySelector('blockquote strong').textContent, 'bold');
  assert.equal(body.querySelector('blockquote del').textContent, 'old');
  assert.equal(body.querySelector('input.plan-md-check').checked, true);
  assert.equal(body.querySelector('code.why-code').textContent, 'code');
  assert.ok(body.querySelector('.plan-md-table-wrap table.cmp-table'));
  assert.equal(body.querySelector('b'), null);
  assert.match(body.textContent, /<b>literal<\/b>/);
});

// Bug it catches (#4725): the composer of a Linear project offered "Load GitHub issue", showed `#12` for ENG-12 and
// lost the pick, as it looked for the issue by its number.
test('the composer of a Linear project loads a Linear issue by its key and never names GitHub', async () => {
  const w = await page('?tab=plan', { sample: [] }, fullOn('linear'));
  w.issues = [{ number: 12, key: 'ENG-12', url: 'https://example.com/ENG-12', title: 'Slow list', labels: [], body: 'Why it is slow' }];
  const click = composerClick(w), box = () => $(w, '.new-plan');
  assert.match($(w, '#plan-composer-expect').textContent, /does not change Linear\./);
  click('Load Linear issue');
  await settle();
  assert.equal($(w, '#gh-search').getAttribute('aria-label'), 'Search Linear issues');
  assert.match($(w, '#gh-12').textContent, /^ENG-12/);
  $(w, '#gh-12').click();
  assert.equal($(w, '#gh-sel-num').textContent, 'ENG-12');
  assert.match($(w, '#gh-refine-note').placeholder, /refine in this Linear issue\?/);
  assert.match($(w, '#plan-start').textContent, /^Refine ENG-12/);
  assert.doesNotMatch(box().outerHTML, /GitHub/);
  $(w, '#plan-start').click();
  await settle(); await settle();
  assert.equal(w.planPosts.length, 1);
  assert.equal(w.planPosts[0].body.issue, 'ENG-12');
  assert.match(w.planPosts[0].body.message, /ENG-12/);
  assert.doesNotMatch(w.planPosts[0].body.message, /GitHub/);
});

// Bug it catches (#4725): a GitHub #12 picked before the project's tracker was changed stayed picked, so Refine started a
// plan of the local issue 12.
test('a change of the issue tracker drops the picked issue and reads the list of the new tracker', async () => {
  const w = await page('?tab=plan', { sample: [] });
  w.issues = [{ number: 12, title: 'On GitHub', labels: [], body: 'Old' }];
  composerClick(w)('Load GitHub issue');
  await settle();
  $(w, '#gh-12').click();
  assert.match($(w, '#plan-start').textContent, /^Refine #12/);
  w.issues = [{ number: 12, key: '#12', url: null, from: 'local:/store', title: 'In the folder', labels: [], body: 'New' }];
  next(w, fullOn('local'));
  await settle(); await settle();
  assert.equal($(w, '#gh-loaded-box'), null);
  assert.equal($(w, '#plan-start').disabled, true);
  assert.equal($(w, '#gh-list').textContent, '#12 In the folder');
  $(w, '#gh-12').click();
  $(w, '#plan-start').click();
  await settle(); await settle();
  assert.equal(w.planPosts.length, 1);
  assert.equal(w.planPosts[0].body.issue, 12);
  assert.equal(w.planPosts[0].body.issueFrom, 'local:/store');
});

// Bug it catches (#4725): a failed read of a Jira project's issues hid Jira's reason, or named GitHub in its place.
test('a failed issue read of a Jira project shows the reason of Jira and no issue', async () => {
  const w = await page('?tab=plan', { sample: [] }, fullOn('jira')), fetch = w.fetch;
  const why = 'Jira gave no issue list: The site is in maintenance.';
  w.fetch = (url, opt) => (url === 'api/plans/issues?repo=sample'
    ? Promise.resolve({ ok: false, status: 409, text: () => Promise.resolve(why) }) : fetch(url, opt));
  composerClick(w)('Load Jira issue');
  await settle();
  const pane = $(w, '#composer-issue-pane');
  assert.ok(pane.textContent.includes(why), pane.textContent);
  assert.equal(pane.querySelector('.gh-item'), null);
  assert.doesNotMatch($(w, '.new-plan').outerHTML, /GitHub/);
});

// Bug it catches (#4645 E6): an HTTP 200 reply that did not identify the run called fb.fail() (Try again)
// instead of fb.lost() (lost-reply warning).
test('Start plan HTTP 200 non-JSON reply marks ACT_FEEDBACK as lost instead of Try again', async () => {
  const w = await page('?tab=plan', { sample: [] });
  const orig = w.fetch;
  w.fetch = (url, opt) => (opt?.method === 'POST' && url === 'api/plans'
    ? Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('not-json') })
    : orig(url, opt));
  const brief = $(w, '#plan-brief');
  brief.value = 'Check lost reply handling';
  brief.dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '#plan-start').click();
  await settle(); await settle();
  const st = w.window.ACT_FEEDBACK.stateOf('plan:sample:new:start');
  assert.equal(st.phase, 'lost');
  assert.notEqual($(w, '#plan-start').dataset.afRetry, '1');
});
