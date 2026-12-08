// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Plan destination (index.html): destination 9 of the strip (parts/ct-shell-rules.js DESTS), the
// Action Dock's fold on it (parts/ct-shell.js apply(), CT_SHELL.dockMove) and the Guided Stepper of parts/plan-page.js,
// whose stages open only once the stage before has its saved artifact. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, next, settle, full, cases, cssAt, $ } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const key = (w, k) => w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: k, bubbles: true, cancelable: true }));
const dest = (w) => w.document.documentElement.dataset.ctDest;
const dockShown = (w) => !$(w, '#action-dock').hidden;
// A plan record as `conveyor.sh plan list` gives it (lib/planrun.sh plan.json, with spent).
const PLAN = { id: '0123456789ab', planRev: 1, cli: 'claude', model: 'claude-opus-5-5', effort: 'high', planusd: 5, state: 'done', run: 1, created: '2026-12-08T05:00:00Z', updated: '2026-12-08T05:01:00Z', reason: '', spent: 0.12 };
const reply = (list) => () => ({ ok: true, status: 200, json: () => Promise.resolve(list) });
// The page at query with the snapshot d, each project's plan list from plans ({repo: [records]}; none: no plan).
async function page(query, plans = {}, d = full()) {
  const w = v2({ query });
  w.plansReply = (url) => reply(plans[new URLSearchParams(url.split('?')[1]).get('repo')] || [])();
  deliver(w, d);
  await settle(); await settle();
  return w;
}
const step = (w, n) => $(w, `#plan-stage-${n}`);
const at = (w) => $(w, '.plan-studio [aria-current="step"]').dataset.stage;

// Bug it catches: Plan added in the middle of DESTS, or the keys still read '12345678', moves a shortcut or leaves 9
// opening nothing.
test('keys 1 to 8 open the same destinations as before and 9 opens Plan', async () => {
  const w = await page('?tab=overview');
  const want = ['live', 'queue', 'belt3d', 'tests', 'selfheals', 'benchmarks', 'telemetry', 'rules'];
  want.forEach((d, i) => { key(w, String(i + 1)); assert.equal(dest(w), d, `key ${i + 1}`); });
  key(w, '9');
  assert.equal(dest(w), 'plan', 'key 9');
  assert.equal(new URL(w.location.href).searchParams.get('tab'), 'plan');
  assert.ok($(w, '#nav-plan').classList.contains('active'), 'the strip marks Plan');
  assert.ok($(w, '#panel-plan .onboard-studio'), 'Plan draws its stepper');
});

// Bug it catches: the dock stays open over the stepper, n stops toggling it on Plan, or leaving Plan opens a dock
// that was closed before (or keeps closed one that was open).
test('entering Plan folds the Action Dock, n still toggles it, and leaving puts it back as it was', async () => {
  const w = await page('?tab=overview');
  assert.ok(dockShown(w), 'the dock starts open');
  key(w, '9');
  assert.ok(!dockShown(w), 'Plan folds the dock');
  key(w, 'n');
  assert.ok(dockShown(w), 'n shows it on Plan');
  key(w, 'n');
  key(w, '1');
  assert.ok(dockShown(w), 'leaving Plan opens the dock that was open before it');
  key(w, 'n');
  key(w, '9');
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
