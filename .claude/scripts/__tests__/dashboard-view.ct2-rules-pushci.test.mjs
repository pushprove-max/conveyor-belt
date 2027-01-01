// SPDX-License-Identifier: Apache-2.0
// jsdom tests for Rules -> Landing & push -> GitHub checks (parts/rules-github.js): the group in a project with nothing
// chosen, a setup from choices and one confirm, Cancel, Try again, strings of GitHub and the agent as text, the checks
// after a push with their On and Off, the styles at 390 px, the approved mockup's states, an older engine and a user who
// is no admin. The rules themselves are tested in
// dashboard-logic.rules-github.test.mjs.
import assert from 'node:assert/strict';
import { fileURLToPath } from 'node:url';
import { cssAt, deliver, full, settle, act, advance, cases } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';
import { compare, frame, items, load } from '../mockup-diff.mjs';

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

// Bug caught: a file whose name has a pattern sign was saved as it is, which the card's gate reads as a pattern for other
// files (the gate itself: t_ccliteralpath, conveyor/tests/cardchecks.test.sh).
test('GitHub checks: Choose folders saves release[1].md as a path of that file alone, and shows its name', async () => {
  const w = await page(snap({ cardChecksWorkflow: WF }), { paths: { paths: ['app/', 'release[1].md', 'release1.md'] } });
  await click(row(w, 'card-checks-paths'), 'card-checks-paths-pick');
  dlg(w).querySelector('input[aria-label="release[1].md"]').click();
  await click(dlg(w), 'gh-save');
  assert.deepEqual(sent(w), [['card-checks', ['paths', 'release\\[1].md']]]);

  const saved = await page(snap({ cardChecksWorkflow: WF, cardChecksPaths: ['release\\[1].md'] }), { paths: { paths: ['release[1].md', 'release1.md'] } });
  assert.deepEqual(Array.from(row(saved, 'card-checks-paths').querySelectorAll('.rules-ci-pill'), (x) => x.textContent), ['release[1].md']);
  await click(row(saved, 'card-checks-paths'), 'card-checks-paths-pick');
  assert.deepEqual(Array.from(dlg(saved).querySelectorAll('.gh-list input'), (x) => [x.getAttribute('aria-label'), x.checked]), [['release[1].md', true], ['release1.md', false]]);
});

// Bugs caught, at 390 px: Cancel and Save cut off below a long list, as the dialog did not scroll; a name with no space
// that makes its pill wider than the row.
test('GitHub checks: at 390 px the picker keeps its buttons in view and a long saved name wraps', async () => {
  const LONG = 'x'.repeat(100);
  const w = await page(snap({ cardChecksWorkflow: WF, cardChecksPaths: [LONG] }), { paths: { paths: ['a/', 'b/', 'c/', 'd/', LONG] } }, { width: 390 });
  const st = w.document.createElement('style'); st.textContent = cssAt(390); w.document.head.append(st);
  const css = (el) => w.getComputedStyle(el);
  const pill = row(w, 'card-checks-paths').querySelector('.rules-ci-pill');
  assert.equal(pill.textContent, LONG);
  assert.deepEqual([css(pill).overflowWrap, css(pill.parentElement).maxWidth, css(pill.parentElement).flexWrap], ['anywhere', '100%', 'wrap']);
  await click(row(w, 'card-checks-paths'), 'card-checks-paths-pick');
  const foot = act(dlg(w), 'gh-save').parentElement;
  assert.match(dlg(w).textContent, /Showing 5 of 5/);
  assert.equal(foot, act(dlg(w), 'gh-cancel').parentElement);
  // The dialog is no higher than the screen and is what scrolls, and the buttons stay at the bottom of what it shows.
  assert.equal(foot, dlg(w).lastElementChild);
  assert.ok(parseFloat(css(dlg(w)).maxHeight) <= w.innerHeight, `max-height ${css(dlg(w)).maxHeight} of a screen of ${w.innerHeight}px`);
  assert.deepEqual([css(dlg(w)).overflowY, css(foot).position, css(foot).bottom], ['auto', 'sticky', '0px']);
});

// Bug caught: a button in the Ready to add dialog or on its row that the approved mockup does not have.
test('GitHub checks: a ready draft has Set it up alone on its row, and Cancel and Set it up in its dialog', async () => {
  const draft = { status: 'ok', summary: 'Deploys', secrets: [], workflow: 'name: d', hash: 'a1' };
  const w = await page(snap(), { state: { ...NONE, draft, deploy: job({ purpose: 'deploy', kind: 'write', state: 'done' }) }, secrets: { missing: [] } });
  assert.deepEqual(Array.from(row(w, 'deploy-checks').querySelectorAll('.rules-ctl button'), (b) => b.textContent), ['Set it up']);
  await click(row(w, 'deploy-checks'), 'deploy-checks-go');
  assert.match(dlg(w).querySelector('header').textContent, /Ready to add/);
  assert.deepEqual(Array.from(dlg(w).querySelectorAll('.rules-wf-end button'), (b) => b.textContent), ['Cancel', 'Set it up']);
});

// Bugs caught: a heading, button, chip or fold of the approved mockup's states 1 to 3 that the Board lacks, has in
// another order or has more of (Choose again in the Ready to add dialog); a setup dialog that, once open, lacks the choice
// of the project's own workflow (Use build.yml, Use deploy-test.yml); an address that opens another group, or a pill
// that does not show its own. Each part is all that mockup-diff.mjs lists of it in the mockup, and the choices of a setup,
// which the mockup draws as boxes and the Board as buttons that the keys reach. Each dialog is read once the button of its
// row opened it.
test('GitHub checks: the group and its dialogs have what the mockup has in each state, in its order, and no more', async () => {
  const el = (tag, cls = '') => (...t) => t.map((x) => `<${tag} class="${cls}">${x}</${tag}>`).join('');
  const h3 = el('h3'), h5 = el('h5'), b = el('button'), chip = el('span', 'chip'), fold = el('summary');
  const CARD = 'Check each card on GitHub', DEPLOY = 'Deployment test before a release', other = '.github/workflows/deploy-test.yml';
  const repair = fold('?') + b('On', 'Off'), file = fold('Show the file');
  const mock = {
    1: h5('GitHub checks') + fold('?') + chip('Off') + b('Set it up') + chip('None') + b('Choose checks') + repair + chip('Off') + b('Set it up'),
    2: h3(CARD) + chip('Setup') + b('Make a new check Conveyor writes the file from the setup and test commands that this project already has.',
      'Use build.yml Build for iOS and Windows. Conveyor adds what it needs to start it.', 'Linux', 'Windows', 'macOS') + file + b('Cancel', 'Set it up'),
    '2b': h3(DEPLOY) + chip('Setup') + b('Let Conveyor write it An agent reads how this project deploys and writes the workflow. You see it before it is added. One agent session.',
      'Use deploy-test.yml Deploy to staging and test. Conveyor adds what it needs to start it.', 'Cancel', 'Write it'),
    '2c': h3(DEPLOY) + chip('Ready to add') + b('Add the key on GitHub', 'Check again') + file + b('Cancel', 'Set it up'),
    // The first On and Off, of the checks after a push, are not in the mockup: #4715 keeps them once checks are chosen.
    3: h5('GitHub checks') + fold('?') + chip('Test run passed') + b('Choose folders', '−', '+', 'Choose checks', 'On', 'Off') + repair + chip('Test run passed'),
  };
  const board = `${fileURLToPath(new URL('../../dashboard/index.html', import.meta.url))}?tab=rules&view=rules`;
  const build = wf({ name: 'Build for iOS and Windows' }), deploy = wf({ path: other, name: 'Deploy to staging and test' });
  // The differences of the group and the dialogs, as drawn in one state, from these parts of the mockup; '' skips one.
  // open: the row whose dialog its button opens first. pill: the address names no group, so Rules opens on Models & AI
  // (ruleSet in panels/rules.js), and the pill of Landing & push then shows the group.
  const differ = async (parts, { control = {}, st = {}, secrets = { missing: [] }, workflows = [build, deploy], open = '', pill = false }) => {
    const dom = await load(pill ? board : `${board}&group=landing`, `window.DASH = ${JSON.stringify(snap(control))};`, 30000, {
      'api/me': { user: 'local', role: 'admin', local: true }, 'api/github-checks/state': { data: { ...NONE, ...st } },
      'api/github-checks/secrets': { data: secrets }, 'api/github-checks/list': { data: { ...LIST, workflows } } });
    try {
      const w = dom.window, d = w.document, box = (html) => { const x = d.createElement('div'); x.innerHTML = html; return { body: x }; };
      // Read before any click: a click on the pill would hide that an address opens the wrong group.
      assert.deepEqual(Array.from(d.querySelectorAll('.rules-set:not([hidden])'), (x) => x.dataset.set), [pill ? 'models' : 'landing'],
        `the group that the address ${pill ? 'with no group' : 'with group=landing'} opens`);
      if (pill) { act(d, 'rules-set-landing').click(); await frame(w); }
      if (open) {
        act(d, `${open}-go`).click();
        await frame(w);
        assert.equal(d.querySelectorAll('dialog.rules-gh-modal[open]').length, 1, `the button of ${open} opens its dialog`);
      }
      const group = d.querySelector('.rules-row[data-rule="card-checks"]').closest('.rules-group');
      assert.equal(group.closest('[hidden]'), null, `the group is in view in the states ${parts}`);
      const drawn = [group, ...d.querySelectorAll('dialog.rules-gh-modal')];
      assert.equal(drawn.length, parts.length, `the group and the dialogs of the states ${parts}`);
      return parts.flatMap((p, i) => (p ? compare(items(box(mock[p])), items(box(drawn[i].outerHTML))).map((l) => `${p}: ${l}`) : []));
    } finally { dom.window.close(); }
  };
  const draft = { status: 'ok', summary: 'Deploys', secrets: ['FLY'], workflow: 'name: d', hash: 'a1' };
  // As in the mockup, each setup dialog lists one workflow.
  assert.deepEqual(await differ(['1', '2', ''], { workflows: [build], open: 'card-checks', pill: true }), []);
  assert.deepEqual(await differ(['1', '', '2b'], { workflows: [deploy], open: 'deploy-checks' }), []);
  assert.deepEqual(await differ(['', '', '2c'], { st: { deploy: job({ purpose: 'deploy', kind: 'write', state: 'done' }), draft }, open: 'deploy-checks',
    secrets: { missing: ['FLY'], url: 'https://github.com/o/r/settings/secrets/actions/new' } }), []);
  assert.deepEqual(await differ(['3'], { control: { cardChecksWorkflow: WF, cardChecksPaths: ['ios/', 'Dockerfile'], pushChecks: ['build', 'smoke'], deployChecksWorkflow: other },
    st: { card: job({ state: 'done', step: 'test', workflow: WF }), deploy: job({ purpose: 'deploy', state: 'done', step: 'test', workflow: other }) } }), []);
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
