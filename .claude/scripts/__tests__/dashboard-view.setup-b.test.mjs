// SPDX-License-Identifier: Apache-2.0
// Redesign B of the setup of a repository not yet onboarded (#1887, slice 1): the setup is drawn in the Rules tab's
// page before its panels, not as a box over the page; the line and the setup are on the Rules tab only; Set up,
// Finish and Later move the focus; the Rules tab's mark counts it; with All projects there is none. The steps and
// what each sends: dashboard-view.onboard.test.mjs. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { clone, boot, deliver, next, settle, full, act, record, tabBtn, css, cases, pickProject, startFrom } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const box = (w) => w.document.getElementById('onboard');
const shown = (w) => !!box(w) && !box(w).hidden;
const line = (w) => w.document.getElementById('onboard-line');
const mark = (w) => tabBtn(w, 'rules').querySelector('.tab-count').textContent;
// A panel the Rules tab's view leaves out (data-view-off: parts/rules-studio.js) is not on the page.
// The view's first panel: All projects, the machine's settings above each view, is passed over (not the project's).
const firstHead = (w) => w.document.querySelector('#grid .panel:not([hidden]):not([data-view-off]):not(#panel-machine-all) .panel-title');
// One project whose record has onboarded (null: not set up), with the repository's address for the setup's title.
function snap(onboarded = null) {
  const d = full();
  d.panels.rules.data.control = { ...d.panels.rules.data.control, onboarded };
  d.panels.rules.data.repoUrl = 'https://github.com/example/sample-project';
  return d;
}
// Each step's Next, collecting the rules each step asks, up to the last step (Finish, not pressed).
async function walk(w) {
  const asked = new Set();
  for (let i = 0; i < 10; i += 1) {
    box(w).querySelectorAll('.onboard-body .rules-row').forEach((r) => { if (r.dataset.rule !== 'judge-always') asked.add(r.dataset.rule); });
    const nx = act(box(w), 'onboard-next');
    if (nx.textContent === 'Finish') return [...asked];
    nx.click();
    await settle(); await settle();
  }
  throw new Error('the setup never reached Finish');
}

// Bug it catches: the setup was a modal box over whichever tab was shown (Overview here), with a backdrop and
// aria-modal, and the Rules tab's mark did not say it waits. Overview draws no setup and no line; the Rules tab's mark
// is 1 and no tab opens by itself; on the Rules tab the setup is in the page, after the line and before #grid.
test('Setup B: with onboarded null, Overview draws no setup and no line; Rules draws the setup before the panels, with no backdrop or aria-modal', () => {
  const w = boot();
  deliver(w, snap(null));
  assert.ok(!shown(w), 'Overview: no setup');
  assert.ok(!line(w) || line(w).hidden, 'Overview: no line');
  assert.equal(mark(w), '· 1', 'the Rules tab\'s mark is 1');
  assert.equal(tabBtn(w, 'overview').getAttribute('aria-selected'), 'true', 'no tab opens by itself');
  assert.equal(w.document.querySelector('[aria-modal]'), null, 'no element has aria-modal');
  tabBtn(w, 'rules').click();
  assert.ok(shown(w), 'Rules: the setup');
  const grid = w.document.getElementById('grid');
  assert.equal(box(w).nextElementSibling, grid, 'the setup is placed right before #grid');
  assert.equal(line(w).nextElementSibling, box(w), 'the line is right before the setup');
  assert.ok(!grid.contains(box(w)), 'the setup is not in a panel');
  assert.equal(w.document.querySelector('.onboard-back'), null, 'no onboard-back backdrop');
  assert.equal(w.document.querySelector('[aria-modal]'), null, 'no element has aria-modal on the Rules tab');
  assert.equal(w.document.querySelector('[role="dialog"]'), null, 'the setup is no dialog');
  assert.ok(!box(w).contains(w.document.activeElement), 'the setup takes no focus by itself');
  tabBtn(w, 'overview').click();
  assert.ok(!shown(w) && line(w).hidden, 'back on Overview: no setup and no line');
});

// Bug it catches: the mark counted a project set up before, or an older engine's record with no onboarded key.
test('Setup B: the Rules tab\'s mark is 1 only while the record says the project is not set up', () => {
  const w = boot();
  const none = snap(null);
  delete none.panels.rules.data.control.onboarded;
  for (const [d, want, what] of [[snap(null), '· 1', 'onboarded null'], [snap({ at: '2026-11-01T00:00:00Z', rules: [] }), '· 1', 'onboarded with no rule'],
    [snap({ at: '2026-11-01T00:00:00Z', rules: ['build', 'never'] }), '', 'onboarded with rules'], [none, '', 'no onboarded key']]) {
    next(w, d);
    assert.equal(mark(w), want, `the Rules tab's mark with ${what}`);
  }
});

// Bug it catches: Set up left the focus on its button, out of the setup, and the line showed on other tabs.
test('Setup B: the line reads "Conveyor is not set up for this repository yet." with Set up, which moves the focus to the setup\'s title', () => {
  const w = boot({ tab: 'rules' });
  deliver(w, snap(null));
  assert.equal(line(w).hidden, false);
  assert.equal(line(w).querySelector('span').textContent, 'Conveyor is not set up for this repository yet.');
  const open = act(line(w), 'onboard-open');
  assert.equal(open.textContent, 'Set up');
  open.click();
  assert.equal(w.document.activeElement, box(w).querySelector('.onboard-title'), 'Set up with the setup shown: the focus is on its title');
  act(box(w), 'onboard-later').click();
  act(line(w), 'onboard-open').click();
  assert.ok(shown(w), 'Set up shows the setup again after Later');
  assert.equal(w.document.activeElement.id, 'onboard-title', 'Set up after Later: the focus is on the setup\'s title');
});

// Bug it catches: Later left the focus on a hidden button (lost to the page's body) and the line went with the setup.
test('Setup B: Later hides the setup for this visit, keeps the line and moves the focus to the first panel\'s heading', () => {
  const w = boot({ tab: 'rules' });
  deliver(w, snap(null));
  act(box(w), 'onboard-later').click();
  assert.ok(!shown(w), 'Later hides the setup');
  assert.equal(line(w).hidden, false, 'Later keeps the line');
  assert.equal(w.document.activeElement, firstHead(w), 'the focus is on the first panel\'s heading');
  assert.equal(firstHead(w).textContent, 'Rules', 'Later shows the Rules view (parts/rules-studio.js)');
  next(w, snap(null));
  assert.ok(!shown(w), 'a new snapshot in the same visit keeps it hidden');
});

// Bug it catches: Finish sent `onboarded` again on the redraw its reply caused, and left the focus in the setup it
// took away. It sends each confirmed key once, and the focus goes to the first panel's heading.
test('Setup B: Finish sends onboarded with each confirmed key, once, and moves the focus to the first panel\'s heading', async () => {
  const w = boot({ tab: 'rules' });
  const d = snap(null);
  deliver(w, d);
  const asked = await walk(w);
  w.posts.splice(0);
  w.reply = record({ ...clone(d.panels.rules.data.control), onboarded: { at: '2026-11-29T10:00:00.000Z', rules: asked } });
  act(box(w), 'onboard-next').click();
  await settle(); await settle();
  const sent = w.posts.splice(0).map((p) => p.body).filter((b) => b.action === 'onboarded');
  assert.equal(sent.length, 1, `one onboarded change: ${JSON.stringify(sent)}`);
  assert.deepEqual([...sent[0].args].sort(), [...asked].sort(), 'each confirmed key');
  assert.ok(!shown(w), 'the setup is gone');
  assert.equal(line(w).hidden, true, 'the line is gone');
  assert.equal(w.document.activeElement, firstHead(w), 'the focus is on the first panel\'s heading');
  next(w, snap({ at: '2026-11-29T10:00:00.000Z', rules: asked }));
  await settle();
  assert.deepEqual(w.posts.map((p) => p.body).filter((b) => b.action === 'onboarded'), [], 'no second onboarded on the next snapshot');
});

// Bug it catches: with Show at All projects the Rules tab shows the project choice, and the setup of the project left
// in the address was drawn over it.
test('Setup B: with All projects chosen, the Rules tab draws no setup and no line', () => {
  const w = boot({ query: '?tab=rules&repo=widgetshop' });
  const d = snap(null), other = { ...clone(d.panels.rules.data), repo: 'widgetshop' };
  Object.assign(d.panels.rules.data, { repos: ['sample', 'widgetshop'], others: { widgetshop: other } });
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  deliver(w, d);
  assert.equal(w.document.querySelector('#machine-head [data-act="project"]').value, '', 'Show is at All projects');
  assert.ok(w.document.querySelector('#grid [data-act="pick-project"]'), 'the Rules tab shows the project choice');
  assert.ok(!shown(w), 'no setup');
  assert.ok(!line(w) || line(w).hidden, 'no line');
});

// The step shown (its name, without its number) and the rules of its rows (Always accept is part of the Judge's).
const stepName = (w) => box(w).querySelector('[aria-current="step"]').textContent.replace(/^\d+\. /, '');
const stepRows = (w) => Array.from(box(w).querySelectorAll('.onboard-body .rules-row'), (r) => r.dataset.rule).filter((k) => k !== 'judge-always');
// Each group of the Rules panel's index, by its name: the rules of the rows the panel shows for it, read from the one
// group not hidden once its index button is clicked (the hidden groups' rows are in #grid too).
function groups(w) {
  const out = {};
  for (const b of Array.from(w.document.querySelectorAll('#grid [data-act^="rules-set-"]'), (x) => x.dataset.act)) {
    const btn = act(w.document.getElementById('grid'), b);
    btn.click();
    const open = w.document.querySelectorAll('#grid .rules-set:not([hidden])');
    assert.equal(open.length, 1, `${b} shows one group: ${Array.from(open, (s) => s.dataset.set)}`);
    out[btn.textContent] = Array.from(open[0].querySelectorAll('.rules-row'), (r) => r.dataset.rule);
  }
  return out;
}

// #1887 D2. Bug it catches: the setup kept its own list of steps and rules (ONBOARD), apart from the Rules groups, so
// its steps had other names and a rule sat in a step of another group (Approve visible changes in "What needs your
// yes", Start in Landing). The steps are the Rules groups, in this order, each with rows of its group only.
// The steps of such a project (a rule of each group the setup asks there): the groups of SETS in their order; Testing &
// checks has no rule to ask here, so it is no step.
const STEPS = ['1. Queue & intake', '2. Models & AI', '3. Belt & lanes', '4. Landing & push', '5. Spend & limits', '6. Automation & Foreman'];
test('Setup B: the steps are the Rules groups in order, each drawing rows of its group only', async () => {
  const w = boot({ tab: 'rules' });
  // With a rule of each group: Push on landing, Approve visible changes and Land as (Landing & push), a standing
  // kind (Automation & Foreman).
  const d = snap(null), r = d.panels.rules.data;
  r.control = { ...r.control, rules: { ...r.control.rules, push: false, visible: false }, landAs: null, pushCheck: null };
  Object.assign(r, { standing: ['asked-fix'], pushCheck: true });
  deliver(w, d);
  const names = Array.from(box(w).querySelectorAll('.onboard-step'), (s) => s.textContent);
  assert.deepEqual(names, STEPS, 'the steps of a project with no onboarded and a standing kind on');
  const seen = [];
  for (let i = 0; i < names.length; i += 1) {
    seen.push([stepName(w), stepRows(w)]);
    if (i < names.length - 1) { act(box(w), 'onboard-next').click(); await settle(); await settle(); }
  }
  const of = groups(w);
  for (const [name, rows] of seen) {
    assert.ok(of[name], `the step ${name} is a group of the Rules panel: ${Object.keys(of).join(' | ')}`);
    const out = rows.filter((k) => !of[name].includes(k));
    assert.ok(rows.length && !out.length, `the step ${name} draws rows of its group only; not in it: ${out.join(', ')}; the group: ${of[name].join(', ')}`);
  }
  assert.ok(seen.find(([n]) => n === 'Landing & push')[1].includes('visible'), 'Approve visible changes is in Landing & push, its group');
  assert.ok(seen.find(([n]) => n === 'Queue & intake')[1].includes('start'), 'Your issues start in is in Queue & intake, its group');
});

// #1887 D3. Bug it catches: a rule added to a Rules group (SETS of panels/rules.js) was not in that group's step: the
// setup's own list did not name it, so it went to Other rules. The test adds a row, newrule, to the Models group.
const NEW = "el.append(row('newrule', 'New rule', 'a rule in the Models group', seg('New rule', choice('On', 'newrule-on', 'New rule: on', true, () => send('rules', ['newrule=on'])))));";
const IN_MODELS = { 'parts/rules-rows.js': (src) => src.replace('rulesPick(el, d, r);', `rulesPick(el, d, r); ${NEW}`)
  .replace('return { rules, index, pickModels };', "SETS.find(([k]) => k === 'models')[3][0].push('newrule'); return { rules, index, pickModels };") };
test('Setup B: a rule key added to a group of SETS shows in that group\'s step', async () => {
  const w = boot({ tab: 'rules', patch: IN_MODELS });
  deliver(w, snap(null));
  const seen = {};
  for (let i = 0; i < 10; i += 1) {
    seen[stepName(w)] = stepRows(w);
    const nx = act(box(w), 'onboard-next');
    if (nx.textContent === 'Finish') break;
    nx.click(); await settle(); await settle();
  }
  const models = seen['Models & AI'];
  assert.ok(models && models.includes('newrule'), `newrule, added to the Models & AI group, is in the Models & AI step: ${JSON.stringify(seen)}`);
  assert.ok(!seen['Other rules'], `no Other rules step: ${JSON.stringify(seen)}`);
});

// #1887 D2. Bug it catches: a row that no group of SETS has went unasked, or into a step of a group it is not in, or
// unrecorded. The test adds the row newrule to the Rules tab and to no group: it is asked in a last step, Other rules,
// alone, and Finish records it.
const UNGROUPED = { 'parts/rules-rows.js': (src) => src.replace('rulesPick(el, d, r);', `rulesPick(el, d, r); ${NEW}`) };
test('Setup B: a row no group of SETS has is in a last step, Other rules', async () => {
  const w = boot({ tab: 'rules', patch: UNGROUPED });
  // With a rule of each group, as in the D2 case above.
  const d = snap(null), r = d.panels.rules.data;
  r.control = { ...r.control, rules: { ...r.control.rules, push: false, visible: false }, landAs: null, pushCheck: null };
  Object.assign(r, { standing: ['asked-fix'], pushCheck: true });
  deliver(w, d);
  const names = Array.from(box(w).querySelectorAll('.onboard-step'), (s) => s.textContent);
  assert.deepEqual(names, STEPS.concat([`${STEPS.length + 1}. Other rules`]), 'the Rules groups in order, then Other rules');
  const seen = {};
  for (let i = 0; i < names.length; i += 1) {
    seen[stepName(w)] = stepRows(w);
    if (i < names.length - 1) { act(box(w), 'onboard-next').click(); await settle(); await settle(); }
  }
  assert.deepEqual(seen['Other rules'], ['newrule'], `Other rules asks newrule alone: ${JSON.stringify(seen)}`);
  assert.ok(Object.entries(seen).every(([n, rows]) => n === 'Other rules' || !rows.includes('newrule')), `no group's step asks newrule: ${JSON.stringify(seen)}`);
  w.posts.splice(0);
  act(box(w), 'onboard-keep-newrule').click(); await settle(); await settle();
  assert.deepEqual(w.posts.splice(0), [], 'newrule kept as shown sends nothing');
  act(box(w), 'onboard-next').click(); await settle(); await settle();
  const fin = w.posts.splice(0).map((p) => p.body).at(-1);
  assert.ok(fin && fin.action === 'onboarded' && fin.args.includes('newrule'), `Finish records newrule: ${JSON.stringify(fin)}`);
});

// #1887 D6. Bug it catches: with one rule not confirmed, Review opened a step that was not that rule's group, or left
// the focus on its button. Your issues start in (start) is the rule left out: its group is Queue & intake,
// where the setup's own list had it in Landing.
test('Setup B: with onboarded listing each rule but one, the line reads "1 new rule to review." and Review opens that rule\'s step, the focus on the title', async () => {
  const all = boot({ tab: 'rules' });
  deliver(all, snap(null));
  const asked = await walk(all);
  assert.ok(asked.includes('start') && asked.length > 1, `the setup asks start and more: ${asked}`);
  const w = boot({ tab: 'rules' });
  deliver(w, snap({ at: '2026-11-01T00:00:00Z', rules: asked.filter((k) => k !== 'start') }));
  assert.ok(!shown(w), 'a project set up before gets no setup by itself');
  assert.equal(line(w).querySelector('span').textContent, '1 new rule to review.');
  const open = act(line(w), 'onboard-open');
  assert.equal(open.textContent, 'Review');
  open.click();
  assert.ok(shown(w), 'Review shows the setup');
  assert.deepEqual(Array.from(box(w).querySelectorAll('.onboard-step'), (s) => s.textContent), ['1. Queue & intake'], 'the one step, the group of start');
  assert.deepEqual(stepRows(w), ['start']);
  assert.equal(w.document.activeElement, box(w).querySelector('.onboard-title'), 'Review: the focus is on the setup\'s title');
});

// Bug it catches: a step's output drawn as a raw text block (a <pre> or a text area) in place of the Board's parts.
test('Setup B: no step of the setup draws a raw text block', async () => {
  const w = boot({ tab: 'rules' });
  deliver(w, snap(null));
  const seen = [];
  for (let i = 0; i < 10; i += 1) {
    const raw = Array.from(box(w).querySelectorAll('pre, textarea'), (x) => x.tagName);
    seen.push(...raw);
    const nx = act(box(w), 'onboard-next');
    if (nx.textContent === 'Finish') break;
    nx.click();
    await settle(); await settle();
  }
  assert.deepEqual(seen, [], 'no <pre> or <textarea> in any step');
});

// The setup at its step with the Release suite row, the record's suite machine an ssh box.
const SSH = { kind: 'ssh', target: 'me@box.example.com', dir: '~/conveyor-suite' };
async function atSuite(w) {
  const d = snap(null);
  d.panels.rules.data.control.suiteMachine = SSH;
  deliver(w, d);
  for (let i = 0; i < 10 && !box(w).querySelector('[data-rule="suite"]'); i += 1) { act(box(w), 'onboard-next').click(); await settle(); await settle(); }
  const row = box(w).querySelector('[data-rule="suite"]');
  assert.ok(row, 'the setup asks Release suite runs on');
  return row;
}

// Bug it catches: the setup's Release suite row and the Rules panel's shared one radio group (name suite-kind), so
// the page kept only one of the two SSH radios checked, and the arrow keys moved between the two rows.
test('Setup B: the setup\'s Release suite radios are a group apart from the Rules panel\'s', async () => {
  const w = boot({ tab: 'rules' });
  const setup = await atSuite(w), panel = w.document.querySelector('#grid [data-rule="suite"]');
  assert.ok(panel, 'the Rules panel draws the row too');
  const names = (row) => new Set(Array.from(row.querySelectorAll('input[type="radio"]'), (x) => x.name));
  const a = names(setup), b = names(panel);
  assert.equal(a.size, 1, 'one group in the setup\'s row');
  assert.equal(b.size, 1, 'one group in the panel\'s row');
  assert.notDeepEqual([...a], [...b], 'two groups, not one');
  assert.ok(setup.querySelector('input[value="ssh"]').checked, 'the setup\'s SSH stays checked');
  assert.ok(panel.querySelector('input[value="ssh"]').checked, 'the panel\'s SSH stays checked');
});

// Bug it catches: Check the box in the setup drew the host's raw reply in a paragraph, with no Copy button.
test('Setup B: Check the box in the setup shows a refused reply as rows, its raw text only through Copy', async () => {
  const w = boot({ tab: 'rules' });
  const said = 'conveyor: the control record cannot be read\nsee the log';
  const row = await atSuite(w);
  w.reply = { ok: false, status: 409, text: () => Promise.resolve(said) };
  act(row, 'suite-check').click();
  await settle(); await settle();
  const no = box(w).querySelector('[data-rule="suite"] .rules-refused');
  assert.ok(no, 'the setup shows why the check did not run');
  assert.deepEqual(Array.from(no.querySelectorAll('.text-row'), (x) => x.textContent), ['conveyor: the control record cannot be read', 'see the log'], 'one row a line of the reply');
  assert.ok(no.querySelector('.output-copy'), 'a Copy button for the raw text');
  assert.equal(box(w).querySelectorAll('pre, textarea').length, 0, 'no raw text block');
  assert.ok(!Array.from(box(w).querySelectorAll('p, span')).some((x) => x.textContent.includes(said)), 'the raw reply is in no paragraph or span');
});

// Bug it catches: the page loaded on 3D View took the Rules part with the overlay's ctx, which had no textRows; Rules
// opened before the next snapshot kept that ctx, so a refused Check the box threw before it drew the reply or Copy.
test('Setup B: loaded on 3D View, then Rules, a refused Check the box still shows the reply as rows with Copy', async () => {
  const w = boot({ tab: 'belt3d' });
  const d = snap(null);
  d.panels.rules.data.control.suiteMachine = SSH;
  deliver(w, d);
  tabBtn(w, 'rules').click();
  await settle();
  for (let i = 0; i < 10 && !box(w).querySelector('[data-rule="suite"]'); i += 1) { act(box(w), 'onboard-next').click(); await settle(); await settle(); }
  const row = box(w).querySelector('[data-rule="suite"]');
  assert.ok(row, 'the setup asks Release suite runs on');
  w.reply = { ok: false, status: 502, text: () => Promise.resolve('ssh: connect to host box.example.com port 22: Connection refused') };
  act(row, 'suite-check').click();
  await settle(); await settle();
  const no = box(w).querySelector('[data-rule="suite"] .rules-refused');
  assert.ok(no, 'the setup shows why the check did not run');
  assert.deepEqual(Array.from(no.querySelectorAll('.text-row'), (x) => x.textContent), ['ssh: connect to host box.example.com port 22: Connection refused'], 'the reply as a row');
  assert.ok(no.querySelector('.output-copy'), 'a Copy button for the raw text');
});

// Bug it catches: a change under Show reset Later, so a switch away and back opened the setup again in the same visit.
test('Setup B: Set up later stays for the visit after a switch under Show to another project and back', () => {
  const w = boot({ query: '?tab=rules&project=sample&repo=sample' });
  const d = snap(null), r = d.panels.rules.data;
  const other = { ...clone(r), repo: 'widgetshop', control: { ...clone(r.control), onboarded: null } };
  Object.assign(r, { repos: ['sample', 'widgetshop'], others: { widgetshop: other } });
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  deliver(w, d);
  assert.ok(shown(w), 'sample is not set up: the setup is shown');
  act(box(w), 'onboard-later').click();
  assert.ok(!shown(w), 'Later hides the setup');
  pickProject(w, 'widgetshop');
  assert.ok(shown(w), 'widgetshop is not set up and Later was not pressed for it: its setup is shown');
  pickProject(w, 'sample');
  assert.ok(!shown(w), 'back to sample: Later still hides its setup');
  assert.equal(line(w).hidden, false, 'back to sample: the line stays, with Set up');
  act(line(w), 'onboard-open').click();
  assert.ok(shown(w), 'Set up shows the setup again');
});

// Bug it catches: the pick row's own rule set one column at every width, so Settings by card group stacked its label
// above its controls on a desktop and a tablet. jsdom lays nothing out, so the rule is read from app.css: outside any
// @media or @container block, no rule for the pick row sets the row's columns (the base .rules-row's two stay).
test('Setup B: app.css keeps the Settings by card group row in two columns on a desktop and a tablet', () => {
  const text = css.replace(/\/\*[\s\S]*?\*\//g, ''), blocks = [];
  let depth = 0, start = 0;
  for (let i = 0; i < text.length; i += 1) {
    if (text[i] === '{') depth += 1;
    else if (text[i] === '}' && --depth === 0) { blocks.push(text.slice(start, i + 1).trim()); start = i + 1; }
  }
  const own = blocks.filter((b) => !b.startsWith('@') && /^\.rules-row\[data-rule="pick"\]\s*\{/.test(b));
  assert.ok(own.length > 0, 'app.css has the pick row\'s own rule');
  assert.deepEqual(own.filter((x) => /grid-template-columns/.test(x)), [], 'no top-level pick-row rule sets its columns');
});

// Bug it catches: a change under Show from a project set up to one that is not drew the setup and its line, but left
// the Rules tab's mark blank until another event drew the tabs.
test('Setup B: a change under Show to a project not set up marks the Rules tab', () => {
  const w = boot({ query: '?tab=rules&project=sample&repo=sample' });
  const d = snap({ at: '2026-11-01T00:00:00Z', rules: ['build', 'never'] }), r = d.panels.rules.data;
  const other = { ...clone(r), repo: 'widgetshop', control: { ...clone(r.control), onboarded: null } };
  Object.assign(r, { repos: ['sample', 'widgetshop'], others: { widgetshop: other } });
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  deliver(w, d);
  assert.equal(mark(w), '', 'sample is set up: no mark');
  pickProject(w, 'widgetshop');
  assert.equal(mark(w), '· 1', 'widgetshop is not set up: the mark is 1');
  pickProject(w, 'sample');
  assert.equal(mark(w), '', 'back to sample: no mark');
});

// jsdom lays nothing out, so the layout is read from app.css's rules. Bug it catches: the setup kept the box's fixed
// place and width over the page, or a phone row that does not stack, controls under 44px, or a sideways scroll.
test('Setup B: app.css lays the setup out at the grid\'s width on a desktop and a tablet, and stacked on a phone', () => {
  const rule = (sel, text = css) => { const m = new RegExp(`(^|\\n)\\s*${sel.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')} \\{([^}]*)\\}`).exec(text); return m ? m[2] : null; };
  const desk = rule('.onboard');
  assert.ok(desk && !/position:\s*fixed/.test(desk) && !/width:\s*min\(/.test(desk), `.onboard is in the page, not a box over it: ${desk}`);
  assert.match(desk, /margin: var\(--sp-3\) var\(--sp-5\) 0/, 'as wide as the grid of panels (its padding, var(--sp-5))');
  assert.match(rule('.rules-row'), /grid-template-columns: minmax\(16ch, 26ch\) minmax\(0, 1fr\)/, 'a row: label and help left, control right');
  assert.match(rule('.onboard-steps'), /flex-wrap: wrap/, 'the steps wrap');
  const phone = css.slice(css.indexOf('@media (max-width: 700px) {\n  .grid {'));
  const block = phone.slice(0, phone.indexOf('\n}\n'));
  assert.match(rule('.onboard .rules-row', block), /grid-template-columns: minmax\(0, 1fr\)/, 'phone: each row stacked');
  assert.match(rule('.onboard button, .onboard select, .onboard input:not([type="checkbox"]):not([type="radio"])', block), /min-height: 44px/, 'phone: controls 44px or more');
  assert.match(rule('.onboard label:has(input[type="checkbox"], input[type="radio"])', block) || '', /min-height: 44px/, 'phone: a checkbox\'s or radio\'s label (Serena\'s roles) 44px or more');
  assert.match(rule('.onboard', block), /overflow-x: hidden/, 'phone: no sideways scroll');
  assert.match(rule('.onboard', block), /margin: var\(--sp-3\) var\(--sp-3\) 0/, 'phone: as wide as the grid (its padding, var(--sp-3))');
});

// ---- Start from a preset or a project (#1887, slice 3) ----
const DEFAULTS = JSON.parse(readFileSync(new URL('../../../conveyor/lib/control-defaults.json', import.meta.url), 'utf8'));
// Careful holds Cards at once, Land as, the Judge's switch, P3 and Push on landing; Quick holds Lint check alone.
const PRESETS = [
  { id: 'careful', name: 'Careful', from: null, version: 1, set: { cap: 2, landAs: 'pr', judgeOn: false, rules: { P3: false, push: true } } },
  { id: 'quick', name: 'Quick', from: null, version: 1, set: { rules: { lint: false } } },
];
// sample, not set up, every rule at control-defaults.json; presets: the snapshot's presets.presets[] (null: an
// older Conveyor's snapshot, with no presets key); other: widgetshop, a second project on the machine.
function startSnap({ presets = PRESETS, other = true } = {}) {
  const d = snap(null), r = d.panels.rules.data;
  r.control = { ...clone(DEFAULTS), onboarded: null };
  if (presets !== null) r.presets = { file: 'presets.json', unread: null, presets: clone(presets), skipped: [], here: null };
  else delete r.presets;
  if (other) {
    const theirs = { ...clone(DEFAULTS), onboarded: { at: '2026-11-01T00:00:00Z', rules: ['build'] } };
    Object.assign(r, { repos: ['sample', 'widgetshop'], others: { widgetshop: { ...clone(r), repo: 'widgetshop', control: theirs } } });
    d.panels.machine.data.repos = ['sample', 'widgetshop'];
  }
  return d;
}
const START = { query: '?tab=rules&project=sample' };
// Step 0's starter cards, each [its data-act, its name]; what the rail's Step 0 names as picked; a card picked (then
// the first step shows: startFrom).
const cards = (w) => Array.from(box(w).querySelectorAll('.onboard-starter'), (b) => [b.dataset.act, b.querySelector('.onboard-starter-name').textContent]);
const startName = (w) => box(w).querySelector('.onboard-start-step').textContent.replace('0. Starting preset or project: ', '');
const pick = startFrom;
const pressedIn = (w, a) => { const b = act(box(w), a); return b ? b.getAttribute('aria-pressed') : null; };
const buildWords = (w) => box(w).querySelector('.onboard-body .rules-row[data-rule="build"] .rules-key .board-from');
// Each step's Next up to the last step (Finish, not pressed), look() called on each step first; what they sent.
async function nextAll(w, look = () => {}) {
  const sends = [];
  for (let i = 0; i < 10; i += 1) {
    look();
    const nx = act(box(w), 'onboard-next');
    if (nx.textContent === 'Finish') return sends;
    nx.click();
    await settle(); await settle();
    sends.push(...w.posts.splice(0).map((p) => p.body));
  }
  throw new Error('the setup never reached Finish');
}
// Step 0 of a setup with no other project and the presets given: the setup opens on its first step (nothing to pick),
// and Back shows Step 0 with Factory defaults alone.
function noneOnly(presets) {
  const w = boot(START);
  deliver(w, startSnap({ presets, other: false }));
  assert.ok(shown(w), `the setup is drawn (presets ${JSON.stringify(presets)})`);
  assert.match(box(w).querySelector('[aria-current="step"]').textContent, /^1\. /, `it opens on the first step (presets ${JSON.stringify(presets)})`);
  act(box(w), 'onboard-back').click();
  assert.deepEqual(cards(w), [['onboard-start-default', 'Factory defaults']], `Factory defaults alone (presets ${JSON.stringify(presets)})`);
}

// Bug it catches: Step 0 listed only the other projects, no preset. It lists Factory defaults, each preset of
// presets.presets[] and each other project; an entry with no id or no set object is not listed, and a preset with no
// name shows its id.
test('Setup B: Step 0 has a card for Factory defaults, each preset and each other project', () => {
  const w = boot(START);
  const odd = [null, { id: 7, set: {} }, { id: 'arr', set: [] }, { id: 'noset' }, { id: 'unnamed', name: '', set: {} }];
  deliver(w, startSnap({ presets: [...PRESETS, ...odd] }));
  assert.ok(shown(w), 'the setup is drawn');
  assert.equal(box(w).querySelector('.onboard-starters').getAttribute('aria-label'), 'Starting preset or project');
  assert.deepEqual(cards(w), [['onboard-start-default', 'Factory defaults'], ['onboard-start-preset-careful', 'Careful'], ['onboard-start-preset-quick', 'Quick'],
    ['onboard-start-preset-unnamed', 'unnamed'], ['onboard-start-project-widgetshop', 'widgetshop']], 'Factory defaults, each well-formed preset, then the other project');
  assert.equal(startName(w), 'Factory defaults', 'Factory defaults is picked at first');
});

// Bug it catches: with no other project Step 0 was not drawn; with an empty preset list it has Factory defaults alone.
test('Setup B: with no other project and an empty preset list, Step 0 has Factory defaults only', () => noneOnly([]));

// Bug it catches: an older Conveyor's snapshot has no presets key: Step 0 must not break, and has Factory defaults alone.
test('Setup B: with no other project and no presets key, Step 0 has Factory defaults only', () => noneOnly(null));

// Bug it catches: a preset could not fill the setup: each row had to be set again by hand. Picking Careful shows,
// in every step, each row it holds at its value (P3 off, Push on landing on, Land as Pull request, the Judge off,
// Cards at once 2) and each row it does not hold at the default (P2 on, Lint check on); it sends nothing, and each
// step's Next sends those values.
test('Setup B: choosing a preset sets each row that the preset holds to the preset\'s value', async () => {
  const w = boot(START);
  deliver(w, startSnap());
  await settle();
  pick(w, '');
  assert.equal(pressedIn(w, 'rule-P3'), 'true', 'before the pick, P3 shows its default: on');
  w.posts.splice(0);
  pick(w, 'preset:careful');
  await settle();
  assert.deepEqual(w.posts, [], 'picking a preset saves nothing: only Next or a click confirms');
  assert.equal(startName(w), 'Careful');
  const WANT = ['rule-P3', 'rule-P2', 'push-on', 'land-as-pr', 'judge-off', 'lint-on'], seen = {};
  let cap = null, words = null;
  const sends = await nextAll(w, () => {
    WANT.forEach((a) => { const v = pressedIn(w, a); if (v !== null) seen[a] = v; });
    const capRow = box(w).querySelector('.onboard-body .rules-row[data-rule="cap"] .board-value');
    if (capRow) cap = capRow.textContent;
    if (buildWords(w)) words = buildWords(w).textContent;
  });
  assert.deepEqual(seen, { 'rule-P3': 'false', 'rule-P2': 'true', 'push-on': 'true', 'land-as-pr': 'true', 'judge-off': 'true', 'lint-on': 'true' },
    'the rows Careful holds show its values; the rows it does not hold, their defaults');
  assert.equal(cap, '2', 'Cards at once shows Careful\'s 2');
  assert.equal(words, 'As in Careful: click a choice to change it', 'the row says where its value is from');
  const rules = sends.filter((p) => p.action === 'rules').flatMap((p) => p.args);
  // Lint check, a row with no default the setup sends, is kept as shown: nothing to send.
  assert.ok(['P3=off', 'P2=on', 'push=on'].every((x) => rules.includes(x)) && !rules.some((x) => x.startsWith('lint=')), `Next sends the rows as shown: ${JSON.stringify(rules)}`);
  assert.deepEqual(sends.filter((p) => p.action === 'land-as').map((p) => p.args), [['pr']], 'Land as: Pull request');
  // keep: Careful holds no lanes, so the host refuses the cap if it would cut a lane with kinds (t_capkeep).
  assert.deepEqual(sends.filter((p) => p.action === 'cap').map((p) => p.args), [['2', 'keep']], 'Cards at once: 2, keeping the lanes with kinds');
  assert.ok(sends.some((p) => p.action === 'judge' && p.args[0] === 'off'), `the Judge: off (${JSON.stringify(sends.filter((p) => p.action === 'judge'))})`);
});

// Bug it catches: a preset's seat on a CLI the build machine has not installed was sent, and the host refused it, so
// Next on Models could not move on. That seat is not copied: it keeps the reviewer the record holds (#1968: this record
// names no rule confirmed), so nothing is sent for it; the preset's installed seat is sent.
test('Setup B: a preset seat whose CLI is not installed is not sent', async () => {
  const w = boot(START);
  const away = [{ id: 'away', name: 'Away', from: null, version: 1,
    set: { reviewer: { cli: 'nocli', model: 'some-model' }, model: { cli: 'claude', model: 'claude-opus-5-5' } } }];
  deliver(w, startSnap({ presets: away }));
  pick(w, 'preset:away');
  await settle();
  const sends = await nextAll(w);
  assert.deepEqual(sends.filter((p) => p.action === 'reviewer').map((p) => p.args), [], 'Reviewer: the seat the record holds, not the CLI nocli');
  assert.deepEqual(sends.filter((p) => p.action === 'model').map((p) => p.args), [['claude', 'claude-opus-5-5']], 'Builder: the preset\'s installed seat');
});

// Bug it catches: a preset picked and then gone from presets.presets[] (deleted on another Board) kept filling the
// rows from a preset no longer listed; and a project picked after a preset kept the preset's values.
test('Setup B: a preset gone from the list falls back to None; a project picked after a preset drops it', async () => {
  const w = boot(START);
  deliver(w, startSnap());
  pick(w, 'preset:careful');
  await settle();
  assert.equal(pressedIn(w, 'rule-P3'), 'false', 'Careful: P3 off');
  next(w, startSnap({ presets: [PRESETS[1]] }));
  await settle();
  assert.equal(startName(w), 'Factory defaults', 'Step 0 is back on Factory defaults');
  assert.equal(pressedIn(w, 'rule-P3'), 'true', 'P3 shows its default again');
  act(box(w), 'onboard-back').click();
  assert.deepEqual(cards(w).map(([a]) => a), ['onboard-start-default', 'onboard-start-preset-quick', 'onboard-start-project-widgetshop'], 'Careful is no longer listed');
  pick(w, 'preset:quick');
  pick(w, 'widgetshop');
  await settle();
  assert.equal(startName(w), 'widgetshop', 'the project is picked');
  assert.equal(buildWords(w).textContent, 'As in widgetshop: click a choice to change it', 'the rows come from the project, not Quick');
});

// sample's record with the values given (rules: its rules), the preset picked, and the setup moved on to the step at
// (Testing & checks, else Belt & lanes); the changes sent before it dropped.
async function presetLimits(control, preset, at = /Testing & checks/) {
  const w = boot(START), d = startSnap({ presets: [preset] }), c = d.panels.rules.data.control;
  Object.assign(c, control, { rules: { ...c.rules, ...control.rules } });
  deliver(w, d);
  pick(w, `preset:${preset.id}`);
  await settle();
  for (let i = 0; i < 8 && !at.test(box(w).querySelector('[aria-current="step"]').textContent); i += 1) {
    act(box(w), 'onboard-next').click();
    await settle(); await settle();
  }
  assert.match(box(w).querySelector('[aria-current="step"]').textContent, at, 'the setup reached the step');
  w.posts.splice(0);
  return w;
}
const limitsNext = async (w) => { act(box(w), 'onboard-next').click(); await settle(); await settle(); return w.posts.splice(0).map((p) => p.body); };

// Bug it catches: a preset's Cards at once below the lanes kept here skipped the lane-cut check (it held for a
// project's copy, which brings its lanes): Next sent cap 2, and the engine cut Card 3 with its Test fixes, with no Undo.
test('Setup B: Next on Belt & lanes does not cut a lane with kinds past a preset\'s Cards at once', async () => {
  const w = await presetLimits({ cap: 3, lanes: [[], [], ['test']] }, PRESETS[0], /Belt & lanes/);
  const sends = await limitsNext(w);
  assert.deepEqual(sends.filter((p) => p.action === 'cap'), [], `Next on Belt & lanes with cap 3, Card 3 at Test fixes and Careful's cap 2 sends no cap: ${JSON.stringify(sends)}`);
  assert.equal(box(w).querySelector('.rules-note').textContent,
    'Lanes: Cards at once as in Careful, 2, cuts the kinds of Card 3. Click Keep this value on Lanes first.',
    'Next on Belt & lanes with cap 3, Card 3 at Test fixes and Careful\'s cap 2 names the lane and the way on');
});

// Bug it catches: a preset holding Only the Test step runs tests On and no Test step left this project's Off with 1
// card (solo) in place, and the engine refused the pair (solobad in lib/control.sh), so Next on Limits could not move on.
test('Setup B: a preset with Only the Test step runs tests On sets Test step On first', async () => {
  const low = { id: 'low', name: 'Low spend', from: null, version: 1, set: { rules: { teststeponly: true } } };
  const w = await presetLimits({ rules: { teststep: 'solo', teststeponly: false } }, low);
  const rules = (await limitsNext(w)).filter((p) => p.action === 'rules').flatMap((p) => p.args);
  assert.ok(rules.includes('teststep=on') && rules.indexOf('teststep=on') < rules.indexOf('teststeponly=on'),
    `Next on Testing & checks with teststep solo here and Low spend's teststeponly on: Test step On before Only the Test step runs tests On: ${JSON.stringify(rules)}`);
});

// Bug it catches: a preset holding Test step solo and not Only the Test step runs tests kept this project's On, which
// the engine refuses with solo.
test('Setup B: a preset with Test step solo sets Only the Test step runs tests Off first', async () => {
  const one = { id: 'one', name: 'One card', from: null, version: 1, set: { rules: { teststep: 'solo' } } };
  const w = await presetLimits({ rules: { teststep: 'on', teststeponly: true } }, one);
  const rules = (await limitsNext(w)).filter((p) => p.action === 'rules').flatMap((p) => p.args);
  assert.ok(rules.includes('teststeponly=off') && rules.indexOf('teststeponly=off') < rules.indexOf('teststep=solo'),
    `Next on Testing & checks with teststeponly on here and One card's teststep solo: Only the Test step runs tests Off before Test step solo: ${JSON.stringify(rules)}`);
});

// Bug it catches: a preset's Only the Test step runs tests On, or its Skip the Test step On, was sent over this
// project's On of the other rule, with no Off of it first, and the host refused it (testskipbad in lib/control.sh).
for (const [here, set, bad, off] of [[{ testskip: true, teststeponly: false }, { teststeponly: true }, 'teststeponly=on', 'testskip=off'], [{ teststeponly: true, testskip: false }, { testskip: true }, 'testskip=on', 'teststeponly=off']]) {
  test(`Setup B: a preset's ${bad} is not sent over this project's ${off.replace('=off', '')} On`, async () => {
    const w = await presetLimits({ rules: here }, { id: 'p', name: 'P', from: null, version: 1, set: { rules: set } });
    const rules = (await limitsNext(w)).filter((p) => p.action === 'rules').flatMap((p) => p.args);
    assert.ok(!rules.includes(bad) || (rules.includes(off) && rules.indexOf(off) < rules.indexOf(bad)),
      `Next on Testing & checks with ${JSON.stringify(here)} here and a preset's ${JSON.stringify(set)}: ${bad} only after ${off}: ${JSON.stringify(rules)}`);
  });
}
