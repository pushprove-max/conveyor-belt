// SPDX-License-Identifier: Apache-2.0
// jsdom tests for Rules -> Landing & push -> GitHub checks (parts/rules-github.js): the group in a project with nothing
// chosen, a setup from choices and one confirm, Cancel, Try again, strings of GitHub and the agent as text, the checks
// after a push with their On and Off, an older engine and a user who is no admin. The rules themselves are tested in
// dashboard-logic.rules-github.test.mjs.
import assert from 'node:assert/strict';
import { deliver, full, settle, act, advance, cases } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const NONE = { card: null, deploy: null, draft: null };
const WF = '.github/workflows/build.yml';
const EVIL = '<img src=x onerror=alert(1)>';
const wf = (o = {}) => ({ path: WF, name: 'Build', needsChange: true, error: null, ...o });
const LIST = { defaultBranch: 'main', private: false, workflows: [], checks: [] };
const job = (o) => ({ purpose: 'card', kind: 'setup', mode: 'new', arg: 'linux', adds: true, reason: '', url: null, workflow: null, ...o });

function snap(control = {}, rules = {}) {
  const d = full(), r = d.panels.rules.data;
  Object.assign(r, { repoUrl: 'https://github.com/o/r', pushCheck: true, packPushCi: null }, rules);
  Object.assign(r.control, { cardChecksWorkflow: null, cardChecksPaths: [], cardChecksWait: 3, cardChecksRepair: true, deployChecksWorkflow: null, pushChecks: [], pushCi: null }, control);
  return d;
}
// The page with the group in view; replies: the answers of its reads, over a project with nothing set up.
async function page(d, replies = {}, o = {}) {
  const w = v2({ list: ['rules'], query: '?tab=rules&group=landing', ...o });
  w.ghReplies = { state: NONE, list: LIST, ...replies };
  deliver(w, d);
  await settle(); await settle();
  return w;
}
const row = (w, key) => shown(w, 'rules').querySelector(`.rules-row[data-rule="${key}"]`);
const dlg = (w) => w.document.querySelector('dialog.rules-gh-modal[open]');
const sent = (w) => w.posts.map((p) => [p.body.action, p.body.args]);
const click = async (box, name) => { act(box, name).click(); await settle(); await settle(); };
const calm = async () => { for (let i = 0; i < 6; i += 1) await settle(); };

// Bugs caught: the group hidden with no push.ci in the project's file; a setup that needs a typed value, a second
// confirm or more than one action; Cancel that starts it; a new check with other systems picked at first than the mockup
// has; the dialogs not on the page until a click.
test('GitHub checks: with no workflow and no push.ci, choices and one confirm set up a check of each card', async () => {
  const w = await page(snap());
  assert.deepEqual(['card-checks', 'push-ci', 'card-checks-repair', 'deploy-checks'].map((k) => Boolean(row(w, k))), [true, true, true, true]);
  assert.deepEqual(['page-title', 'page-project'].map((id) => w.document.getElementById(id).textContent), ['Rules', 'sample'], 'the head of the page reads as the mockup has it');
  assert.equal(w.document.getElementById('sub-rules').firstElementChild.textContent, ' (7 groups)');
  assert.equal(row(w, 'card-checks-paths'), null, 'the limits of the card check show once it is set up');
  assert.match(row(w, 'push-ci').textContent, /None/);
  assert.deepEqual(Array.from(w.document.querySelectorAll('dialog.rules-gh-modal'), (x) => [x.open, act(x, 'gh-confirm').textContent]), [[false, 'Set it up'], [false, 'Write it']]);
  await click(row(w, 'card-checks'), 'card-checks-go');
  assert.equal(dlg(w).querySelector('[role="radio"][aria-checked="true"]').dataset.value, 'new');
  assert.equal(w.document.activeElement.dataset.value, 'new', 'the dialog opens with the focus on its chosen choice');
  assert.equal(dlg(w).querySelector('input, textarea'), null, 'the setup has no text field');
  await click(dlg(w), 'gh-cancel');
  assert.equal(dlg(w), null);
  assert.deepEqual(sent(w), [], 'Cancel sends nothing');

  await click(row(w, 'card-checks'), 'card-checks-go');
  assert.deepEqual(['linux', 'windows', 'macos'].map((k) => act(dlg(w), `gh-os-${k}`).getAttribute('aria-pressed')), ['true', 'true', 'false']);
  await click(dlg(w), 'gh-os-linux');
  await click(dlg(w), 'gh-os-windows');  // the last one stays
  w.ghReplies.state = { ...NONE, card: job({ state: 'running', step: 'merge' }) };
  await click(dlg(w), 'gh-confirm');
  await calm();
  assert.deepEqual(sent(w), [['github-checks', ['setup', 'card', 'new', '--os', 'windows']]]);
  assert.deepEqual(Array.from(row(w, 'card-checks').querySelectorAll('.rules-suite-step'), (x) => x.textContent),
    ['okAdd the workflow file', 'runningMerge the pull request', 'waitingTest run on GitHub']);

  // The job ends while the page looks on: the row takes the workflow from the record it reads then.
  const rec = { ...snap().panels.rules.data.control, cardChecksWorkflow: WF };
  w.ghReplies.state = { ...NONE, card: job({ state: 'done', step: 'test', workflow: WF }) };
  w.replies = { control: { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(rec)) } };
  advance(w, 4100);
  await calm();
  assert.match(row(w, 'card-checks').textContent, /Test run passed/);
  assert.equal(act(row(w, 'card-checks'), 'card-checks-pick').value, WF);
  assert.ok(row(w, 'card-checks-paths'));
});

// Bugs caught: a failed step with no reason; Try again that sends another setup than the one that failed (it goes on at
// its step only with the same arguments); a start that the host refused and the row does not say.
test('GitHub checks: a failed step shows its reason, and Try again starts the same setup', async () => {
  const w = await page(snap(), { state: { ...NONE, card: job({ mode: 'use', arg: WF, state: 'failed', step: 'test', adds: true, reason: `failed at ${EVIL}` }) } });
  const r = row(w, 'card-checks');
  assert.match(r.querySelector('.rules-refused').textContent, /failed at <img src=x onerror=alert\(1\)>/);
  assert.equal(r.querySelector('img'), null);
  assert.deepEqual(Array.from(r.querySelectorAll('.rules-suite-step .chip'), (x) => x.textContent), ['ok', 'ok', 'failed']);
  w.replies = { control: { ok: false, status: 409, text: () => Promise.resolve('conveyor: a job is running already') } };
  await click(r, 'card-checks-go');
  await calm();
  assert.deepEqual(sent(w), [['github-checks', ['setup', 'card', 'use', WF]]]);
  assert.match(row(w, 'card-checks').textContent, /a job is running already/);
});

// Bugs caught: a workflow's name, the agent's summary or its file drawn as HTML; the agent's file added while a key is
// missing; a key page built from the snapshot's address, not the host's; a setup that does not name the draft shown, so a
// later draft goes in; a private repository's cost left out as no list was read.
test('GitHub checks: names, summaries and files of GitHub and the agent show as text, and a missing key holds the setup', async () => {
  const draft = { status: 'ok', summary: `Deploys ${EVIL}`, secrets: ['FLY'], workflow: `name: ${EVIL}`, hash: 'a1' };
  const url = 'https://ghe.example.com/o/r/settings/secrets/actions/new', opened = [];
  const w = await page(snap(), {
    list: { ...LIST, private: true, workflows: [wf({ name: EVIL })], checks: [{ name: EVIL }, { name: 'build' }] }, show: `+name: ${EVIL}`,
    state: { ...NONE, draft, deploy: job({ purpose: 'deploy', kind: 'write', state: 'done' }) }, secrets: { missing: ['FLY'], url },
  });
  w.open = (to) => { opened.push(to); };
  await click(row(w, 'deploy-checks'), 'deploy-checks-go');
  await calm();
  assert.match(dlg(w).textContent, /This repository is private, so the runs use its Actions minutes/);
  await click(dlg(w), 'gh-keys-add');
  assert.deepEqual(opened, [url]);
  await click(dlg(w), 'gh-cancel');
  await click(row(w, 'card-checks'), 'card-checks-go');
  dlg(w).querySelector(`[data-value="${WF}"]`).click();
  const fold = dlg(w).querySelector('details.gh-file');
  fold.open = true; fold.dispatchEvent(new w.Event('toggle'));
  await calm();
  assert.equal(fold.querySelector('pre').textContent, `+name: ${EVIL}`);
  assert.ok(dlg(w).textContent.includes(`${EVIL}. Conveyor adds what it needs to start it.`));
  assert.equal(dlg(w).querySelector('img'), null);
  await click(dlg(w), 'gh-cancel');

  await click(row(w, 'deploy-checks'), 'deploy-checks-go');
  assert.ok(dlg(w).textContent.includes(`Deploys ${EVIL}`));
  assert.match(dlg(w).textContent, /One key is missing on GitHub: FLY/);
  assert.equal(dlg(w).querySelector('img'), null);
  assert.equal(act(dlg(w), 'gh-confirm').disabled, true);
  w.ghReplies.secrets = { missing: [] };
  await click(dlg(w), 'gh-keys-again');
  assert.equal(act(dlg(w), 'gh-confirm').disabled, false);
  // Another tab writes the draft again: the open dialog still sets up the one it shows.
  w.ghReplies.state = { ...w.ghReplies.state, draft: { ...draft, summary: 'Another', hash: 'b2' } };
  await click(dlg(w), 'gh-confirm');
  await calm();
  assert.deepEqual(sent(w), [['github-checks', ['setup', 'deploy', 'write', '--draft', 'a1']]]);
  w.posts.length = 0;

  // The checks to wait for are picked from GitHub's list.
  await click(row(w, 'push-ci'), 'push-ci-pick');
  assert.equal(dlg(w).querySelector('img'), null);
  dlg(w).querySelector(`input[type="checkbox"][aria-label="${EVIL}"]`).click();
  await click(dlg(w), 'gh-save');
  assert.deepEqual(sent(w), [['push-checks', [EVIL]]]);
});

// Bug caught: a new draft with no way to open it while a deployment workflow is in use.
test('GitHub checks: a new draft can be set up beside the workflow in use', async () => {
  const draft = { status: 'ok', summary: 'Deploys to staging', secrets: [], workflow: 'name: d', hash: 'a1' };
  const w = await page(snap({ deployChecksWorkflow: WF }), { state: { ...NONE, draft, deploy: job({ purpose: 'deploy', kind: 'write', state: 'done' }) }, secrets: { missing: [] } });
  assert.equal(act(row(w, 'deploy-checks'), 'deploy-checks-pick').value, WF);
  await click(row(w, 'deploy-checks'), 'deploy-checks-go');
  await calm();
  assert.match(dlg(w).textContent, /Deploys to staging/);
  await click(dlg(w), 'gh-confirm');
  await calm();
  assert.deepEqual(sent(w), [['github-checks', ['setup', 'deploy', 'write', '--draft', 'a1']]]);
});

// Bugs caught: the checks of push.ci not shown while none is chosen on the Board; Off lost with the row's new name.
test('GitHub checks: Checks after a push shows the checks in force and keeps its On and Off', async () => {
  const w = await page(snap({}, { packPushCi: ['ci-gate'] }));
  assert.deepEqual(Array.from(row(w, 'push-ci').querySelectorAll('.rules-ci-pill'), (x) => x.textContent), ['ci-gate']);
  await click(row(w, 'push-ci'), 'push-ci-off');
  assert.deepEqual(sent(w), [['push-ci', ['off']]]);
});

// Bug caught: the last chosen check is unchecked while the switch is On, which stops each release and automatic merge,
// and the row shows no reason and no Off.
test('GitHub checks: Checks after a push with On and no check left says what it stops and keeps Off', async () => {
  const w = await page(snap({ pushCi: true }));
  assert.match(row(w, 'push-ci').querySelector('.rules-refused').textContent, /no release and no automatic merge can start/);
  await click(row(w, 'push-ci'), 'push-ci-off');
  assert.deepEqual(sent(w), [['push-ci', ['off']]]);
  assert.equal(act(row(await page(snap()), 'push-ci'), 'push-ci-off'), null, 'with nothing chosen and no On saved, there is no switch');
});

// Bug caught: GitHub's list cannot be read, and the menu of a set-up row shows no other workflow, no error and no way to
// read it again.
test('GitHub checks: a workflow list that could not be read shows its error, and Read again fills the menu', async () => {
  const w = await page(snap({ cardChecksWorkflow: WF }), { list: new Error(`HTTP 502 ${EVIL}`) });
  await calm();
  const r = () => row(w, 'card-checks');
  assert.match(r().querySelector('.rules-refused').textContent, /could not be read on GitHub: HTTP 502 <img/);
  w.ghReplies.list = { ...LIST, workflows: [wf(), wf({ path: '.github/workflows/other.yml', name: 'Other' })] };
  await click(r(), 'card-checks-list');
  await calm();
  assert.equal(r().querySelector('.rules-refused'), null);
  assert.deepEqual(Array.from(act(r(), 'card-checks-pick').options, (o) => o.textContent), ['Off', 'build.yml', 'other.yml']);
});

// Bug caught: a list opened in one project stays open when Back shows another one, and Save writes it there.
test('GitHub checks: a dialog closes when Rules shows another project', async () => {
  const d = snap(), r = d.panels.rules.data;
  r.repos = ['sample', 'widgetshop'];
  d.panels.machine.data.repos = r.repos;
  r.others = { widgetshop: { ...JSON.parse(JSON.stringify(r)), repo: 'widgetshop', repos: undefined, others: undefined } };
  const w = await page(d, { list: { ...LIST, checks: [{ name: 'build' }] }, paths: { paths: ['ios/'] } }, { query: '?tab=rules&group=landing&project=widgetshop' });
  const to = async (project) => {
    w.history.replaceState(null, '', `?tab=rules&project=${project}`);
    w.dispatchEvent(new w.PopStateEvent('popstate'));
    await calm();
  };
  for (const [key, name] of [['push-ci', 'push-ci-pick'], ['card-checks', 'card-checks-go']]) {
    await click(row(w, key), name);
    assert.ok(dlg(w), `${name} opens a dialog`);
    await to('sample');
    assert.equal(dlg(w), null, `the dialog of ${name} went with its project`);
    await to('widgetshop');
  }
  assert.deepEqual(sent(w), []);
});

// Bugs caught: an older engine or a user who is no admin gets a control that writes.
test('GitHub checks: off for an older engine and for a user who is no admin', async () => {
  const old = snap({ cardChecksWorkflow: WF });
  delete old.panels.rules.data.control.pushChecks;
  const member = 'window.meReply = { ok: true, status: 200, json: () => Promise.resolve({ user: "viewer", role: "member", local: false }) };';
  for (const [w, said] of [[await page(old), /needs a newer Conveyor/], [await page(snap({ cardChecksWorkflow: WF }), {}, { before: member }), /GitHub/]]) {
    const all = ['card-checks', 'push-ci', 'card-checks-repair', 'deploy-checks'].map((k) => row(w, k));
    assert.match(all[0].textContent, said);
    const live = all.flatMap((r) => Array.from(r.querySelectorAll('.rules-ctl :is(button, select)'))).filter((b) => !b.disabled);
    assert.deepEqual(live.map((b) => b.dataset.act), []);
  }
});
