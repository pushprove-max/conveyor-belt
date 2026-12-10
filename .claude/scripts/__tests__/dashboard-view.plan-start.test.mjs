// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Plan destination (index.html): destination 4 of the strip (parts/ct-shell-rules.js DESTS), the
// Action Dock's fold on it (parts/ct-shell.js apply(), CT_SHELL.dockMove) and the Guided Stepper of parts/plan-page.js,
// whose stages open only once the stage before has its saved artifact, and its stage 1, Start plan, with its seats and
// the one confirmation bar bound to the plan's planRev. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, full, cases, cssAt, $, LIST } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const key = (w, k) => w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: k, bubbles: true, cancelable: true }));
const dest = (w) => w.document.documentElement.dataset.ctDest;
const dockShown = (w) => !$(w, '#action-dock').hidden;
// A plan record as `conveyor.sh plan list` gives it (lib/planrun.sh plan.json, with spent).
const PLAN = { id: '0123456789ab', planRev: 1, cli: 'claude', model: 'claude-opus-5-5', effort: 'high', planusd: 5, state: 'done', run: 1, created: '2026-12-08T05:00:00Z', updated: '2026-12-08T05:01:00Z', reason: '', spent: 0.12 };
// A plan whose last run failed before it answered: one Resume plan may run again (CT_SHELL.planResumable).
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
async function page(query, plans = {}, d = full()) {
  d.panels.rules.data.planModels = { claude: ['claude-opus-5-5', 'claude-sonnet-5-5'], codex: ['gpt-6.2-sol', 'gpt-6.1-sol'] };
  d.panels.rules.data.researchReports = [REPORT];
  d.panels.rules.data.open = { count: 1, issues: [{ repo: 'sample', issue: 41, title: 'Slow release note scan', labels: [] }] };
  d.panels.board.data.open = null;
  d.panels.health.data.pluginBugs = [{ repo: 'sample', projects: ['sample'], count: 1, file: '~/fm/plugin-bugs.md', url: null, notes: [NOTE] },
    { repo: 'other', projects: ['other'], count: 1, file: '~/fo/plugin-bugs.md', url: null, notes: [{ ...NOTE, text: 'Not this project' }] }];
  const w = v2({ query }), fetch = w.fetch;
  w.plansReply = (url) => reply(plans[new URLSearchParams(url.split('?')[1]).get('repo')] || [])();
  w.planPosts = [];
  w.fetch = (url, opt) => {
    if (!opt || !/^api\/plans(\/|$)/.test(url)) return fetch(url, opt);
    w.planPosts.push({ url, body: JSON.parse(opt.body) });
    return Promise.resolve({ ok: true, status: 202, text: () => Promise.resolve('{"plan":"fedcba987654","run":1,"runId":"fedcba987654.1"}') });
  };
  deliver(w, d);
  await settle(); await settle();
  return w;
}
const step = (w, n) => $(w, `#plan-stage-${n}`);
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
  assert.ok($(w, '#panel-plan .onboard-studio'), 'Plan draws its stepper');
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
  assert.match($(w, '.plan-studio .onboard-rail').textContent, /0\/5 stages met/);
});

// Bug it catches: the later .onboard-foot rule (justify-content: flex-end) winning over Plan's, which bunched Previous,
// the line and Next at the right of the foot. ct-shell.css at a wide window (cssAt) in a style element: jsdom lays
// nothing out, but it applies the rules.
test('the stepper foot spaces its controls across the row', async () => {
  const w = await page('?tab=plan'), s = w.document.createElement('style');
  s.textContent = cssAt(1440); w.document.head.append(s);
  assert.equal(w.getComputedStyle($(w, '.plan-foot')).justifyContent, 'space-between');
});

// Bug it catches: completion counted from the stage reached rather than from the saved artifacts: Mockup lab opening
// once Decisions is shown, though no decision is saved.
test('a saved plan opens Decisions and nothing after it', async () => {
  const w = await page('?tab=plan', { sample: [PLAN] });
  assert.ok(step(w, 1).closest('li').classList.contains('onboard-done'), 'Start plan is done from the saved record');
  assert.ok(!step(w, 2).disabled, 'Decisions opens');
  assert.ok(step(w, 3).disabled, 'Mockup lab stays shut');
  $(w, '#plan-next').click();
  assert.equal(at(w), '2');
  assert.ok($(w, '#plan-next').disabled, 'Next is shut until a decision is saved');
  assert.match($(w, '.plan-studio .onboard-rail').textContent, /1\/5 stages met/);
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
  assert.equal(at(w), '1', 'b starts at its own first stage');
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
  $(w, '#plan-next').click();
  assert.equal(at(w), '2');
  $(w, '[data-act="steer-project"][data-project="b"]').click();
  await settle();
  assert.ok(!$(w, '#panel-plan .plan-studio'), 'no stepper is drawn while b\'s part is asked for');
  answer(); await settle(); await settle();
  assert.equal($(w, '.plan-studio').dataset.repo, 'b');
  assert.equal(at(w), '1', 'b shows its own first stage');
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
  $(w, '#plan-src-issue').click();
  assert.deepEqual(Array.from($(w, '#plan-record').options, (o) => o.textContent), ['Choose a record…', '#7 Only in b']);
  assert.deepEqual((w.partAsks || []).filter((u) => /[?&]repo=b&/.test(u)), ['part?repo=b&tab=rules'], 'no Overview part is asked for');
});

// Bug it catches: the plan list read again only when the Rules part changed, so on an idle project a plan started from
// conveyor.sh never showed and Decisions stayed shut.
test('the same Rules part again reads the plan list once it is 30 s old', async () => {
  const d = full();
  const w = await page('?tab=plan', {}, d);
  assert.ok($(w, '#plan-next').disabled);
  w.plansReply = () => reply([PLAN])();
  w.clock += 31000;
  next(w, d); await settle(); await settle();
  assert.ok(!$(w, '#plan-next').disabled, 'the plan started since opens Decisions');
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
  type(w, '#plan-brief', 'Add a retry list');
  $(w, '#plan-start').click();
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts.map((p) => JSON.parse(JSON.stringify(p))), [{ url: 'api/plans',
    body: { repo: 'sample', cli: 'claude', model: 'claude-opus-5-5', effort: 'high', message: 'Add a retry list' } }]);
  assert.equal($(w, '#plan-brief').value, '', 'the draft is fresh after the start');
  assert.match(barText(w), /Started plan fedcba987654, run 1/);
  $(w, `#plan-rerun-${PLAN.id}`).click();
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.deepEqual(JSON.parse(JSON.stringify(w.planPosts[1])), { url: `api/plans/${PLAN.id}/resume`, body: { repo: 'sample', rev: 1 } });
});

// Bug it catches: a CLI switch that resets the effort the owner picked, though the new CLI takes it.
test('a Planner CLI switch keeps an effort the new CLI takes', async () => {
  const w = await page('?tab=plan');
  choose(w, '#plan-planner-effort', 'low');
  choose(w, '#plan-planner-cli', 'codex');
  assert.equal($(w, '#plan-planner-model').value, 'gpt-6.2-sol', 'the new CLI starts on the first model a plan runs on it');
  assert.equal($(w, '#plan-planner-effort').value, 'low');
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
  assert.ok($(w, '.plan-resume-row'), 'the plan is listed');
  assert.ok(!$(w, `#plan-rerun-${PLAN.id}`));
});

// Bug it catches: the bar showed Stop run for the newest running plan alone, and its stop named only the plan, so a
// stale Stop run stopped the run the plan had started since.
test('each running plan has its own Stop run, armed on its rev, and a run started since is not stopped', async () => {
  const other = { ...PLAN, id: 'ba9876543210', state: 'running', planRev: 4, run: 2 };
  const w = await page('?tab=plan', { sample: [other, { ...PLAN, state: 'running', planRev: 2 }] });
  $(w, `#plan-stop-${PLAN.id}`).click();
  assert.match(barText(w), /Confirm \(plan 0123456789ab at rev 2\):Stop plan 0123456789ab, run 1/);
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  // The stop names the run its bar showed and the rev it was confirmed on, which the host checks: a run started after
  // the Board's last read is at another rev, and is not stopped (t_planrev, conveyor/tests/plan.test.sh).
  assert.deepEqual(JSON.parse(JSON.stringify(w.planPosts)), [{ url: `api/plans/${PLAN.id}/stop`, body: { repo: 'sample', run: 1, rev: 2 } }]);
  $(w, `#plan-stop-${other.id}`).click();
  w.plansReply = () => reply([{ ...other, planRev: 6, run: 3 }])();  // stopped and resumed from the CLI since
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.equal(w.planPosts.length, 1, 'run 3 is not stopped by run 2\'s Stop run');
});

// Bug it catches: a style attribute in Stage 1 (the mockup's inline styles copied), or a server's text drawn as HTML;
// and a record typed for one source kept for the next (an issue number sent as a research report).
test('Stage 1 draws no inline style, and a plan\'s text shows as text', async () => {
  const w = await page('?tab=plan', { sample: [{ ...PLAN, state: '<img src=x>' }] });
  $(w, '#plan-src-issue').click();
  choose(w, '#plan-record', '#41');
  $(w, '#plan-src-report').click();
  assert.equal($(w, '#plan-record').value, '', 'a new source starts with no record');
  choose(w, '#plan-record', REPORT.path);
  type(w, '#plan-brief', 'Plan it');
  choose(w, '#plan-reviewer-cli', 'opencode');  // a CLI that takes a model typed in (Other…)
  choose(w, '#plan-reviewer-model', '*other');
  $(w, '#plan-start').click();
  const p = $(w, '#panel-plan');
  assert.ok($(w, '#plan-record') && $(w, '#plan-reviewer-other') && $(w, '#plan-confirm'), 'the record, Other… field and bar are drawn');
  assert.deepEqual(Array.from(p.querySelectorAll('[style]'), (e) => e.outerHTML.slice(0, 80)), []);
  assert.ok(!p.querySelector('img') && p.textContent.includes('<img src=x>'));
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
// always showed the newest plan; Resume plan opens the plan picked (the mockup's M1905-1907) and sends nothing.
test('Resume plan opens an older plan in the stepper and sends nothing', async () => {
  const older = { ...PLAN, id: 'ba9876543210', created: '2026-12-07T05:00:00Z', saved: { decision: true, filed: false, mockup: false, review: false } };
  const plans = { sample: [{ ...PLAN, saved: { decision: false, filed: false, mockup: false, review: false } }, older] };
  const w = await page('?tab=plan', plans);
  assert.match($(w, '.plan-head').textContent, /Plan 0123456789ab/);
  assert.ok(step(w, 3).disabled, 'the newest plan has no decision: Mockup lab is shut');
  $(w, `#plan-resume-${older.id}`).click();
  assert.match($(w, '.plan-head').textContent, /Plan ba9876543210/);
  assert.ok(!step(w, 3).disabled, 'the older plan\'s saved decision opens Mockup lab');
  assert.equal(at(w), '2', 'Resume plan opens the plan on Decisions (the mockup\'s onOpened, M1906)');
  assert.ok($(w, '.plan-decisions'), 'Decisions is drawn');
  $(w, '#plan-prev').click();
  assert.equal(at(w), '1', 'Previous stage goes back to Saved plans');
  assert.match($(w, '.plan-head').textContent, /Plan ba9876543210/, 'the older plan stays in view');
  assert.ok($(w, `#plan-resume-${PLAN.id}`) && !$(w, `#plan-resume-${older.id}`), 'the newest plan can be opened again');
  assert.deepEqual(w.planPosts, [], 'opening a plan runs nothing');
  // A start opens the plan it made: the stepper must not stay on the older one opened before it. The host's list
  // holds the new plan once it is started (`plan list`, newest first).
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

// A plan of one decision, saved as d1 with no choice: Send choices (#plan-dec-next on the last decision) stores a pick
// of it with `plan pick` (POST api/plans/<id>/pick) before its turn.
const LAYOUT = { id: 'D-02', title: 'Layout', options: [{ id: 'A', name: 'Tabs' }, { id: 'B', name: 'Stack' }] };
const ONE = { ...PLAN, decisions: [LAYOUT], decisionNames: ['d1'] };

// Review E1. Bug it catches: Send choices sent its planner turn to the plan in view once the picks were stored, so a
// plan opened while the pick was on its way got the other plan's choices as a paid turn. Pick B on ONE, Send choices,
// open the older plan before the pick's reply comes: the pick is stored on ONE, no turn goes to any plan, and the bar
// says so.
test('Send choices sends no turn when another plan is in view once its picks are stored', async () => {
  const older = { ...ONE, id: 'ba9876543210', created: '2026-12-07T05:00:00Z' }, w = await page('?tab=plan', { sample: [ONE, older] }), fetch = w.fetch;
  let free;
  const held = new Promise((r) => { free = r; });
  w.fetch = (url, opt) => (/\/pick$/.test(url) ? held.then(() => fetch(url, opt)) : fetch(url, opt));
  step(w, 2).click();
  $(w, '#plan-opt-B').click();
  $(w, '#plan-dec-next').click();
  $(w, '#plan-prev').click(); $(w, `#plan-resume-${older.id}`).click();
  assert.match($(w, '.plan-head').textContent, /Plan ba9876543210/, 'the older plan is in view before the pick is stored');
  free();
  await settle(); await settle(); await settle();  assert.deepEqual(w.planPosts.map((p) => p.url), [`api/plans/${PLAN.id}/pick`], 'only the pick, on the plan it was made on');
  assert.match($(w, '#plan-bar').textContent, /plan 0123456789ab is no longer in view, so no choices were sent/);
});

// Review E2. Bug it catches: a pick stayed in the draft after Send choices stored it, so a choice stored later with
// `plan pick` from the CLI was hidden by the old pick, and the next Send choices stored the old pick again on the new
// planRev. Send B; the list read after it gives A chosen (the CLI's pick): A shows, and Send choices stores nothing.
test('a pick Send choices stored leaves the draft: a later CLI choice shows and is not stored over', async () => {
  const w = await page('?tab=plan', { sample: [ONE] });
  step(w, 2).click();
  $(w, '#plan-opt-B').click();
  w.plansReply = reply([{ ...ONE, planRev: PLAN.planRev + 2, decisions: [{ ...LAYOUT, chosen: 'A' }] }]);
  $(w, '#plan-dec-next').click();
  await settle(); await settle(); await settle();
  const pressed = Array.from(w.document.querySelectorAll('.opt-card[aria-pressed="true"]'), (b) => b.dataset.opt);
  assert.deepEqual(pressed, ['A'], 'the CLI\'s choice shows, not the old draft pick');
  $(w, '#plan-dec-next').click();
  await settle(); await settle();
  assert.equal(w.planPosts.filter((p) => /\/pick$/.test(p.url)).length, 1, 'B is not stored again over A');
});

// Review follow-up of E2. Bug it catches: when one pick of a batch was stored and a later one failed (its rev check,
// after a `plan pick` from the CLI), the stored pick stayed in the draft, so the next Send choices wrote it over the
// CLI's newer choice. Send B for d1 and d2; d1 is stored, d2 is refused; the list read after gives d1 chosen A (the
// CLI's pick): d1 shows A, and the next Send choices stores only d2.
test('a pick stored before a later pick failed leaves the draft: a later CLI choice is not stored over', async () => {
  const STORE = { id: 'D-01', title: 'Store', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] };
  const TWO = { ...PLAN, decisions: [STORE, LAYOUT], decisionNames: ['d1', 'd2'] };
  const w = await page('?tab=plan', { sample: [TWO] }), fetch = w.fetch;
  let refuse = true;
  w.fetch = (url, opt) => (/\/pick$/.test(url) && refuse && JSON.parse(opt.body).decision === 'd2'
    ? (w.planPosts.push({ url, body: JSON.parse(opt.body) }), Promise.resolve({ ok: false, status: 409, text: () => Promise.resolve('the plan changed') }))
    : fetch(url, opt));
  step(w, 2).click();
  $(w, '#plan-opt-B').click();
  $(w, '#plan-dec-2').click();
  $(w, '#plan-opt-B').click();
  w.plansReply = reply([{ ...TWO, planRev: PLAN.planRev + 2, decisions: [{ ...STORE, chosen: 'A' }, LAYOUT] }]);
  $(w, '#plan-dec-next').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.planPosts.map((p) => p.body.decision), ['d1', 'd2'], 'd1 stored, d2 refused');
  $(w, '#plan-dec-1').click();
  const pressed = Array.from(w.document.querySelectorAll('.opt-card[aria-pressed="true"]'), (b) => b.dataset.opt);
  assert.deepEqual(pressed, ['A'], 'the CLI\'s choice of d1 shows, not the stored old pick');
  refuse = false;
  $(w, '#plan-dec-2').click();
  $(w, '#plan-dec-next').click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts.slice(2).filter((p) => /\/pick$/.test(p.url)).map((p) => [p.body.decision, p.body.option]),
    [['d2', 'B']], 'only the refused d2 pick is sent again; d1 B is not stored over A');
});
