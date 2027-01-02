// SPDX-License-Identifier: Apache-2.0
// The setup box, on Control Tower v2's Rules destination (index.html), asks every project rule the Rules panel draws,
// read from the Rules panel's own rows, and each key of the engine's control-defaults.json is set by a Rules panel row
// or named as not asked (#1789). Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { clone, deliver, next, full, settle, act, cases, startFrom, cssRule, advance } from './dashboard-view.helpers.mjs';
import { v2, shown, two, showAt } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const DEFAULTS = JSON.parse(readFileSync(new URL('../../../conveyor/lib/control-defaults.json', import.meta.url), 'utf8'));
const PRESETS = JSON.parse(readFileSync(new URL('../../../conveyor/lib/presets.json', import.meta.url), 'utf8'));
// v2's page on the Rules destination, scoped to the Rules panel; o: more of boot()'s options.
const RULES = '?tab=rules';
const rulesPage = (o = {}) => v2({ list: ['rules'], query: RULES, ...o });
const box = (w) => w.document.getElementById('onboard');
const steps = (w) => Array.from(box(w).querySelectorAll('.onboard-step'), (s) => s.textContent);
const step = (w) => box(w).querySelector('[aria-current="step"]').textContent;
const asked = (w) => Array.from(box(w).querySelectorAll('.onboard-body .rules-row'), (r) => r.dataset.rule);
const sent = async (w, fn) => { fn(); await settle(); await settle(); return w.posts.splice(0).map((p) => p.body); };
// A project whose record is control-defaults.json, every rule in it, and whose snapshot has each pack setting the
// Rules panel draws (Done without asking, the Split limits, Test before a push, an account): no row is drawn off for an
// older engine.
function snap(onboarded) {
  const d = full();
  d.panels.rules.data.control = { ...clone(DEFAULTS), onboarded };
  const lim = (n) => ({ n, from: 'default', default: n });
  Object.assign(d.panels.rules.data, { repoUrl: 'https://github.com/example/sample-project', standing: ['asked-fix'], pushCheck: true,
    packSplit: { doneWhen: lim(4), files: lim(6), areas: lim(3), chars: lim(3000), partFiles: lim(10) }, accounts: ['second'],
    packReviews: { max: 3, min: 1, minorStop: true } });
  return d;
}
// The Rules panel's rows (shown() throws when the page hides the panel).
const drawnRows = (w) => Array.from(shown(w, 'rules').querySelectorAll('.rules-row'));

// The long help crowded the control and the completed wizard lost its step list.
test('Rule help stays open through refresh and completed setup still lists the groups', () => {
  const w = rulesPage({ query: '?tab=rules&view=rules' }), d = snap(null);
  delete d.panels.rules.data.control.onboarded;
  deliver(w, d);
  const rows = drawnRows(w), start = rows.find((r) => r.dataset.rule === 'start');
  assert.doesNotMatch(start.querySelector('.rules-what').textContent, /Follow-ups/);
  const help = start.querySelector('details');
  assert.equal(help.open, false);
  help.querySelector('summary').click();
  assert.match(help.textContent, /Follow-ups/);
  const update = snap({ at: '2026-11-01T00:00:00Z', rules: rows.map((r) => r.dataset.rule) });
  next(w, update);
  assert.ok(help.isConnected && help.open);
  w.document.getElementById('sub-setup').click();
  const done = w.document.querySelector('.rules-complete');
  assert.match(done.textContent, /Setup complete/);
  assert.match(done.querySelector('.onboard-steps').textContent, /Belt & lanes/);
  // jsdom cannot measure the button stretched by the taller step list.
  assert.equal(cssRule('.onboard-complete')['align-content'], 'start', 'extra grid height stretched the completion rows');
  assert.equal(w.posts.length, 0);
});

test('Reserved cores keeps the typed and stepped preview across refresh without replacing a saved list, and protected Judge levels cannot send a change', () => {
  const w = rulesPage({ query: '?tab=rules&group=belt' }), d = snap(null);
  d.panels.rules.data.cores = { reserved: [0, 2], slots: 3, unavailable: null };
  deliver(w, d);
  const panel = shown(w, 'rules'), cores = panel.querySelector('[data-rule="cores"]');
  const input = cores.querySelector('input'), setting = () => cores.querySelector('code').textContent;
  assert.equal(input.value, '2');
  input.focus();
  input.value = '4';
  input.dispatchEvent(new w.Event('input'));
  const refresh = (slots, value) => {
    const updated = clone(d);
    updated.panels.rules.data.cores.slots = slots;
    next(w, updated);
    assert.match(cores.querySelector('.rules-cores').textContent, new RegExp(`${slots} test slots`));
    assert.equal(cores.querySelector('input').value, value);
  };
  refresh(4, '4');
  assert.equal(w.document.activeElement, input);
  assert.equal(setting(), '"reserveCores": 4');
  input.blur();
  cores.querySelector('button[aria-label="Raise reserved cores"]').click();
  refresh(5, '5');
  assert.equal(setting(), '"reserveCores": 5');
  act(cores, 'cores-default').click();
  refresh(6, '0');
  assert.equal(setting(), '"reserveCores": 0');
  assert.match(cores.querySelector('.rules-cores').textContent, /Cores 0, 2/);
  for (const level of ['P0', 'P1']) {
    const toggle = act(panel, `judge-rare-${level}`);
    assert.equal(toggle.disabled, true);
    toggle.click();
  }
  assert.equal(w.posts.length, 0);
});

test('v2 Rules: switching P3 review fixes leaves P3 queue picks alone', async () => {
  const w = rulesPage({ query: '?tab=rules&group=models' });
  const d = snap({ at: '2026-11-01T00:00:00Z', rules: ['p3fix'] });
  deliver(w, d);
  async function switchFix(current, target) {
    const reviews = shown(w, 'rules').querySelector('[data-set="models"] [data-group="reviews"]');
    assert.equal(act(reviews, `p3fix-${current}`).getAttribute('aria-pressed'), 'true');
    const posts = await sent(w, () => act(reviews, `p3fix-${target}`).click());
    assert.deepEqual(posts.map((p) => [p.action, ...p.args]), [['rules', `p3fix=${target}`]]);
  }
  await switchFix('off', 'on');
  const updated = clone(d);
  updated.panels.rules.data.control.rules.p3fix = true;
  next(w, updated);
  await switchFix('on', 'off');
});

// Every rule the box asks, step by step: each step's rows, then Next (its defaults sent and answered); the last
// step's rows are left shown, Finish not pressed.
async function walk(w) {
  const all = [];
  for (let i = 0; i < steps(w).length; i += 1) {
    all.push(...asked(w));
    if (i < steps(w).length - 1) await sent(w, () => act(box(w), 'onboard-next').click());
  }
  return all;
}

// Bug: the box asked only its own hand list of rules, and each rule row added to the Rules panel later went unasked
// (the Lint check, Merge PR, the suite rules, the dollar limits...). For a record with every rule, it asks each row
// the Rules panel draws but Reserved cores (the machine's), Outside issues and Why the last 50 cards stopped reviewing
// (rows that set nothing), the five Self-heals rows, Release notes, the five account-policy rows (account,
// review-account, codex-account, codex-guard, claude-guard-pool, set on the Rules tab after setup) and the GitHub
// checks rows (set up with their own dialogs on the Rules tab), in at most 7 steps; Finish records each rule asked.
test('v2 Setup: a record with every rule is asked each row the Rules panel draws, but cores, start-outside, reviewstops, the five Self-heals rows, relnotes, the five account-policy rows and the GitHub checks rows', async () => {
  const skipped = ['cores', 'start-outside', 'reviewstops', 'heals-check-first', 'heals-check-second', 'heals-fix-fixer', 'heals-fix-judge', 'heals-fix-second', 'relnotes',
    'account', 'review-account', 'codex-account', 'codex-guard', 'claude-guard-pool', 'card-checks', 'push-ci', 'card-checks-repair', 'deploy-checks'];
  const w = rulesPage();
  deliver(w, snap(null));
  const drawn = drawnRows(w).map((r) => r.dataset.rule);
  assert.ok(['cores', 'lint', 'pr-merge', 'cardusd', 'standing-asked-fix', 'split-files', ...skipped.slice(3)].every((k) => drawn.includes(k)), `the Rules panel draws each kind of row: ${drawn}`);
  assert.ok(!drawn.includes('serena'), 'the Rules panel must not draw the retired serena row');
  assert.ok(steps(w).length <= 7, `at most 7 steps: ${steps(w)}`);
  const all = await walk(w);
  assert.deepEqual([...all].sort(), drawn.filter((k) => !skipped.includes(k)).sort(), `the box asks each Rules row except ${skipped.join(', ')}`);
  assert.ok(['reviewsmax', 'reviewsmin', 'minorstop', 'p3fix'].every((k) => all.includes(k)), `the box asks the review rules: ${all}`);
  // Finish: the last step's defaults, then onboarded.
  const fin = (await sent(w, () => act(box(w), 'onboard-next').click())).at(-1);
  assert.equal(fin.action, 'onboarded');
  assert.equal(w.document.activeElement, w.document.getElementById('page-title'), 'Finish must not lose focus on the hidden panel title');
  assert.deepEqual([...fin.args].sort(), all.filter((k) => k !== 'judge-always').sort(), 'Finish records each rule asked (Always accept is the Judge\'s)');
});

// The Rules panel's rows part with one more row, rules-setup.js as it is: a rule row added to the Rules panel later.
const NEW = "el.append(row('newrule', 'New rule', 'a rule drawn after the setup was written', seg('New rule', choice('On', 'newrule-on', 'New rule: on', true, () => send('rules', ['newrule=on'])))));";
const NEWROW = { 'parts/rules-rows.js': (src) => src.replace('rulesPick(el, d, r);', `rulesPick(el, d, r); ${NEW}`) };

// Bug: a record onboarded before a rule row was added was never asked it (onbTodo read the setup's own list). A record
// that confirmed every other row the Rules panel draws is asked the new rule alone.
test('v2 Setup: a record onboarded before a new rule row is asked that row alone', () => {
  const w = rulesPage({ patch: NEWROW });
  const before = snap(null);
  delete before.panels.rules.data.control.onboarded;  // an engine with no setup record: no box, the rows read
  deliver(w, before);
  const done = drawnRows(w).map((r) => r.dataset.rule).filter((k) => k !== 'newrule');
  next(w, snap({ at: '2026-11-01T00:00:00Z', rules: done }));
  assert.equal(box(w).hidden, true, 'a project set up before gets no box by itself');
  act(w.document.getElementById('onboard-line'), 'onboard-open').click();
  assert.equal(box(w).hidden, false, 'Review opens the box for the rule added');
  assert.deepEqual(steps(w), ['1. Other rules']);
  assert.deepEqual(asked(w), ['newrule']);
});

// Bug: a rule the engine added to control-defaults.json with no Rules panel row and no setup step was never asked, and
// nothing said so. Each key of control-defaults.json (rules.<key> for one of its rules) is set by a row the Rules panel
// draws (its data-keys) or named in the setup's NOT_ASKED with a reason; each key a row names is one of the file's.
test('v2 Setup: each key of control-defaults.json is set by a Rules panel row or in NOT_ASKED with a reason', () => {
  const w = rulesPage();
  deliver(w, snap(null));
  const { NOT_ASKED } = w.DASH_APP.use('rules-setup', {});
  const keys = Object.keys(DEFAULTS).filter((k) => k !== 'rules').concat(Object.keys(DEFAULTS.rules).map((k) => `rules.${k}`));
  const rows = drawnRows(w).map((r) => [r.dataset.rule, (r.dataset.keys || '').split(' ').filter(Boolean)]);
  const byRow = new Set(rows.flatMap(([, ks]) => ks));
  for (const k of keys) {
    assert.ok(byRow.has(k) || (typeof NOT_ASKED[k] === 'string' && NOT_ASKED[k].length > 0),
      `control-defaults.json key ${k} is neither set by a row the Rules panel draws nor in NOT_ASKED with a reason`);
  }
  for (const [row, ks] of rows) ks.forEach((k) => assert.ok(keys.includes(k), `Rules panel row ${row} names ${k}, not a key of control-defaults.json`));
});

const rowOf = (w, k) => box(w).querySelector(`.onboard-body .rules-row[data-rule="${k}"]`);
// Click the step-rail button whose name holds name (no throwaway Next POSTs); a step that is gone fails here.
const toStep = (w, name) => {
  if (!step(w).includes(name)) {
    const btn = Array.from(box(w).querySelectorAll('.onboard-step')).find((b) => b.textContent.includes(name));
    assert.ok(btn, `the setup rail has a step ${name}; steps are ${steps(w)}`);
    btn.click();
  }
  assert.ok(step(w).includes(name), `the setup reaches the step ${name}; it is on ${step(w)}`);
};
const toBelt = (w) => toStep(w, 'Belt & lanes');

test('Opening Setup directly draws Step 0 and Quiet hours before the Rules panel has supplied its clock', () => {
  const w = v2({ query: '?tab=rules&view=setup&repo=sample' });
  deliver(w, snap(null));
  assert.equal(box(w).hidden, false);
  assert.ok(act(box(w), 'onboard-step-0'));
  toBelt(w);
  assert.ok(act(box(w), 'quiet-window'));
});

test('Set up later returns focus to the page title instead of the hidden Rules panel title', () => {
  const w = v2({ query: '?tab=rules&view=setup&repo=sample' });
  deliver(w, snap(null));
  const later = act(box(w), 'onboard-later');
  later.focus();
  later.click();
  assert.equal(w.document.activeElement, w.document.getElementById('page-title'));
});

test('Setup can return directly from a later group to Step 0 without saving the intervening groups', async () => {
  const w = rulesPage();
  deliver(w, snap(null));
  startFrom(w, '');
  toBelt(w);
  assert.deepEqual(await sent(w, () => act(box(w), 'onboard-step-0').click()), []);
  assert.match(step(w), /^0\. Starting preset/);
  assert.ok(act(box(w), 'onboard-start-default'));
});

test('Refreshing a focused split limit keeps the edit and the next click steps from the typed number', async () => {
  const d = snap(null), w = rulesPage({ query: '?tab=rules&group=queue' });
  deliver(w, d);
  const field = act(shown(w, 'rules'), 'number-split-files');
  field.focus();
  field.value = '12';
  field.dispatchEvent(new w.Event('input', { bubbles: true }));
  const refreshed = clone(d);
  refreshed.panels.rules.data.control.rules.healsdays = 42;
  next(w, refreshed);
  assert.equal(w.document.activeElement, field);
  assert.equal(field.value, '12');
  const posts = await sent(w, () => field.nextElementSibling.click());
  assert.deepEqual(posts.map((p) => p.args), [['files=13']]);
});

test('Rules steppers send the typed value and the correct increment, and reject an out-of-range batch size', async () => {
  const d = snap(null), w = rulesPage({ query: '?tab=rules&group=queue' });
  Object.assign(d.panels.rules.data.control.rules, { cardusd: 20, pushbatch: true, batchsize: 3 });
  deliver(w, d);
  const field = (k) => act(shown(w, 'rules'), `number-${k}`);
  const type = (k, value) => {
    const f = field(k);
    f.value = value;
    f.dispatchEvent(new w.Event('input'));
    f.dispatchEvent(new w.Event('change'));
  };
  const args = async (fn) => (await sent(w, fn)).map((p) => [p.action, ...p.args]);
  assert.deepEqual(await args(() => field('split-chars').nextElementSibling.click()), [['split-limits', 'chars=4000']]);
  assert.deepEqual(await args(() => type('pushbatchwhen', '17')), [['rules', 'pushbatchwhen=17']]);
  assert.deepEqual(await args(() => field('cardusd').previousElementSibling.click()), [['rules', 'cardusd=15']]);
  assert.deepEqual(await args(() => type('healsdays', '43')), [['rules', 'healsdays=43']]);
  assert.deepEqual(await args(() => type('batchsize', '21')), []);
  assert.equal(field('batchsize').validity.valid, false);
  assert.deepEqual(await args(() => type('batchsize', '12')), [['rules', 'batchsize=12']]);
});

// Bug it catches: split.partFiles (the files per slice) had no row, so it could only be set by hand in the pack; or its
// row said, as the four others do, that an issue goes to the Judge at this number.
test('Rules: Files per slice shows the limit in force, and a change, Use default and Undo each send split-limits', async () => {
  const d = snap(null), w = rulesPage({ query: '?tab=rules&group=queue' });
  deliver(w, d);
  const row = () => shown(w, 'rules').querySelector('[data-rule="split-partfiles"]');
  const field = () => act(row(), 'number-split-partFiles');
  const args = async (fn) => (await sent(w, fn)).map((p) => [p.action, ...p.args]);
  assert.equal(field().value, '10');
  assert.match(row().textContent, /Split large issues: Files per slice/);
  assert.match(row().textContent, /the Judge is told to keep each slice to this many files, tests included and documentation \(\*\.md\) left out/);
  assert.doesNotMatch(row().textContent, /goes to the Judge/);
  assert.deepEqual(await args(() => {
    field().value = '4';
    field().dispatchEvent(new w.Event('input'));
    field().dispatchEvent(new w.Event('change'));
  }), [['split-limits', 'partFiles=4']]);
  assert.match(row().textContent, /set in the project files/);
  assert.deepEqual(await args(() => act(row(), 'split-partFiles-default').click()), [['split-limits', 'partFiles=default']]);
  assert.equal(field().value, '10', 'Use default shows the schema default again, not a blank field');
  const undo = await sent(w, () => shown(w, 'rules').querySelector('.rules-last [data-act="undo"]').click());
  assert.deepEqual(undo.map((p) => [p.action, p.args, p.undoes]),
    [['split-limits', ['partFiles=4'], [['split-limits', ['partFiles=default']]]]]);
});

// Bug it catches: a snapshot of an older engine, which refuses partFiles, showed an empty Files per slice row.
test('Rules: a snapshot with no partFiles shows the four other split limits only', () => {
  const d = snap(null), w = rulesPage({ query: '?tab=rules&group=queue' });
  const limits = () => drawnRows(w).map((r) => r.dataset.rule).filter((k) => k.startsWith('split-'));
  const four = ['split-donewhen', 'split-files', 'split-areas', 'split-chars'];
  deliver(w, d);
  assert.deepEqual(limits(), [...four, 'split-partfiles']);
  const older = clone(d);
  delete older.panels.rules.data.packSplit.partFiles;
  next(w, older);
  assert.deepEqual(limits(), four);
});

test('v2 Setup: issue limits stay under Split large issues and an old grown setting adds no row', async () => {
  const d = snap({ at: '2026-11-01T00:00:00Z', rules: ['build'] });
  Object.assign(d.panels.rules.data.control.rules, { split: 'off', grown: 'on' });
  const w = rulesPage();
  deliver(w, d);
  const rows = drawnRows(w).map((r) => r.dataset.rule);
  assert.deepEqual(rows.slice(rows.indexOf('split'), rows.indexOf('split') + 6),
    ['split', 'split-donewhen', 'split-files', 'split-areas', 'split-chars', 'split-partfiles']);
  act(w.document.getElementById('onboard-line'), 'onboard-open').click();
  toStep(w, 'Queue & intake');
  assert.ok(!rows.includes('grown'));
  assert.deepEqual(await clickNext(w), [], 'Next keeps the saved split rules without writing defaults');
});

// Bugs: Setup drew the Lanes row for the default's Cards at once (6) while the record ran 8, so a kind given to Card 1
// sent six lanes and dropped Card 8's kinds. A kind dropped on a lane was saved, but the box heard no drop, so Lanes
// stayed unset. A second click on a kind picked in the tray set Lanes and kept the pick, where the Rules panel drops it.
// Next then sent the default of Cards at once (cap off), which cut the lanes just set to six.
test('v2 Setup: Lanes keeps the lanes past the default cap, and Next does not cut them', async () => {
  const d = snap(null);
  Object.assign(d.panels.rules.data.control, { cap: 8, lanes: [[], [], [], [], [], [], [], ['test']] });
  const w = rulesPage();
  deliver(w, d);
  toBelt(w);
  const kind = () => act(box(w), 'lanes-kind-issue');
  kind().click(); kind().click();
  assert.equal(kind().getAttribute('aria-pressed'), 'false', 'a second click on lanes-kind-issue drops the pick');
  assert.equal(rowOf(w, 'lanes').dataset.set, 'false', 'a second click on lanes-kind-issue does not set Lanes');
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [], 'two clicks on lanes-kind-issue send nothing');
  const drop = new w.Event('drop', { bubbles: true, cancelable: true });
  drop.dataTransfer = { getData: () => 'issue' };
  const posts = await sent(w, () => act(box(w), 'lane-1').dispatchEvent(drop));
  assert.deepEqual(posts.map((p) => [p.action, p.args]), [['lanes', ['edit', JSON.stringify([['issue'], null, null, null, null, null, null, null])]]],
    'the drop of GitHub issues on Card 1 sends Card 1 of the eight lanes, Card 8\'s Test fixes kept');
  assert.equal(rowOf(w, 'lanes').dataset.set, 'true', 'the saved drop sets Lanes');
  assert.equal(rowOf(w, 'cap').dataset.set, 'true', 'the saved drop sets Cards at once, at the 8 the lanes were drawn for');
  const nexts = await sent(w, () => act(box(w), 'onboard-next').click());
  assert.deepEqual(nexts.filter((p) => p.action === 'cap'), [], `Next after the lanes drop sends no cap change: ${JSON.stringify(nexts)}`);
});

// Bug: with a preset of Cards at once 2 picked, in a project at cap 3 with Card 3 at Test fixes, Setup drew Lanes for
// the preset's 2 cards: GitHub issues given to Card 1 sent two lanes and the host dropped Card 3's Test fixes, and
// Setup offers no Undo to put them back. A preset holds no lanes, and a click on Lanes keeps Cards at once at its value now,
// so Lanes is drawn at the cap in force whether or not a lane past the preset's cap has kinds.
for (const [shape, lanes, want] of [['Card 3 at Test fixes', [[], [], ['test']], [['issue'], null, null]], ['three open lanes', [[], [], []], [['issue'], null, null]]]) {
  test(`v2 Setup: a preset's Cards at once 2 and a Lanes edit at cap 3 with ${shape}`, async () => {
    const d = snap(null);
    Object.assign(d.panels.rules.data.control, { cap: 3, lanes });
    d.panels.rules.data.presets = { file: 'presets.json', unread: null, skipped: [], here: null,
      presets: [{ id: 'careful', name: 'Careful', from: null, version: 1, set: { cap: 2 } }] };
    const w = rulesPage();
    deliver(w, d);
    startFrom(w, 'preset:careful');
    toBelt(w);
    act(box(w), 'lanes-kind-issue').click();
    const posts = await sent(w, () => act(box(w), 'lane-1').click());
    assert.deepEqual(posts.map((p) => [p.action, p.args]), [['lanes', ['edit', JSON.stringify(want)]]],
      `Careful (cap 2), lanes ${JSON.stringify(lanes)}: GitHub issues on Card 1 sends the edit ${JSON.stringify(want)}`);
  });
}

// Bug: at cap 2 with Card 3 at Test fixes (`control cap 2`, then `control lanes '[[],[],["test"]]'`), Setup on its
// Factory default picked drew Lanes at the cap in force, and GitHub issues given to Card 1 sent
// `lanes '[["issue"],[]]'`: raising Cards at once to 3 then no longer brought back Card 3's Test fixes.
test('v2 Setup: Factory default and a Lanes edit at cap 2 keeps Card 3 saved past it', async () => {
  const d = snap(null);
  Object.assign(d.panels.rules.data.control, { cap: 2, lanes: [[], [], ['test']] });
  // Factory default as the plugin ships it (conveyor/lib/presets.json), so its own cap and rules are the ones picked.
  const factory = PRESETS.presets.find((p) => p.id === 'factory-default');
  d.panels.rules.data.presets = { file: 'presets.json', unread: null, skipped: [], here: null, presets: [factory] };
  const w = rulesPage();
  deliver(w, d);
  // The Factory defaults card picks Factory default (it has no card of its own as a preset).
  startFrom(w, '');
  assert.match(box(w).querySelector('.onboard-start-step').textContent, /: Factory default$/, 'Step 0 holds Factory default');
  toBelt(w);
  act(box(w), 'lanes-kind-issue').click();
  const posts = await sent(w, () => act(box(w), 'lane-1').click());
  assert.deepEqual(posts.map((p) => [p.action, p.args]), [['lanes', ['edit', JSON.stringify([['issue'], null])]]],
    `cap 2, lanes [[],[],["test"]]: GitHub issues on Card 1 sends Card 1 alone, and the host keeps Card 3: ${JSON.stringify(posts)}`);
});

// Bug: at cap 2 with three saved lanes (`control lanes '[[],[],["test"]]'`), Setup drew Lanes for the two cards in
// force, and GitHub issues given to Card 1 sent only two lanes: `control lanes` replaced the list and Card 3's Test
// fixes was lost, with no Undo. A Lanes edit now sends only the lanes it changes, null for each other, and the host
// keeps the rest (t_lanesedit, conveyor/tests/cardlanes.test.sh, runs this input on the host and keeps Card 3).
test('v2 Setup: a preset\'s Cards at once 2 and a Lanes edit at cap 2 keep Card 3\'s Test fixes saved past the cap', async () => {
  const d = snap(null);
  Object.assign(d.panels.rules.data.control, { cap: 2, lanes: [[], [], ['test']] });
  d.panels.rules.data.presets = { file: 'presets.json', unread: null, skipped: [], here: null,
    presets: [{ id: 'careful', name: 'Careful', from: null, version: 1, set: { cap: 2 } }] };
  const w = rulesPage();
  deliver(w, d);
  startFrom(w, 'preset:careful');
  toBelt(w);
  act(box(w), 'lanes-kind-issue').click();
  const posts = await sent(w, () => act(box(w), 'lane-1').click());
  assert.deepEqual(posts.map((p) => [p.action, p.args]), [['lanes', ['edit', JSON.stringify([['issue'], null])]]],
    'Careful (cap 2), cap 2 and lanes [[],[],["test"]]: GitHub issues on Card 1 sends Card 1 alone of the two lanes drawn');
});

const reviewPreset = () => ({ file: 'presets.json', unread: null, skipped: [], here: null,
  presets: [{ id: 'fix', name: 'Fix', from: null, version: 1, set: { rules: { p3fix: true } } }] });

// In Review the preset leaves Cards at once at its default, so Next must still check for lost lanes.
function limits(cap, lanes, onboarded = { at: '2026-11-01T00:00:00Z', rules: ['build'] }) {
  const d = snap(onboarded);
  Object.assign(d.panels.rules.data.control, { cap, lanes });
  if (onboarded) d.panels.rules.data.presets = reviewPreset();
  const w = rulesPage();
  deliver(w, d);
  if (onboarded) {
    act(w.document.getElementById('onboard-line'), 'onboard-open').click();
    startFrom(w, 'preset:fix');
  }
  toBelt(w);
  return w;
}

// Bug (#1968): a record that confirms no rule but holds Cards at once 8 showed it, yet Next measured the lanes against
// the default 6, stayed, and asked to keep Card 8's Test fixes by hand.
test('v2 Setup: a record that confirms no rule keeps its Cards at once, and Next cuts no lane below it', async () => {
  const w = limits(8, [[], [], [], [], [], [], [], ['test']], null);
  const nexts = await clickNext(w);
  assert.ok(!capSent(nexts).length && !step(w).includes('Belt & lanes'),
    `onboard-next with cap 8 held and Card 8 at Test fixes moves on and sends no cap change: ${JSON.stringify(nexts)}`);
});
const clickNext = (w) => sent(w, () => act(box(w), 'onboard-next').click());
function reviewP3(on) {
  const w = rulesPage(), before = snap(null);
  delete before.panels.rules.data.control.onboarded;
  deliver(w, before);
  const rules = drawnRows(w).map((r) => r.dataset.rule).filter((k) => k !== 'p3fix' && k !== 'docsweeps');
  const d = snap({ at: '2026-11-01T00:00:00Z', rules });
  d.panels.rules.data.control.rules.p3fix = on;
  d.panels.rules.data.presets = reviewPreset();
  d.panels.rules.data.presets.presets.push({ id: 'pair', name: 'Pair', from: null, version: 1, set: { cap: 2 } });
  next(w, d);
  act(w.document.getElementById('onboard-line'), 'onboard-open').click();
  return { w, d };
}

test('v2 Setup: Next and Finish keep P3 fixes On and follow record changes before a click', async () => {
  const { w, d } = reviewP3(true);
  const pressed = (value) => act(box(w), `p3fix-${value}`).getAttribute('aria-pressed');
  assert.equal(pressed('on'), 'true');
  assert.equal(act(box(w), 'onboard-keep-p3fix').textContent, 'Keep this value');
  const off = clone(d);
  off.panels.rules.data.control.rules.p3fix = false;
  next(w, off);
  assert.equal(pressed('off'), 'true');
  next(w, clone(d));
  assert.equal(pressed('on'), 'true');
  assert.deepEqual(await clickNext(w), []);
  assert.ok(box(w).querySelector('.onboard-body').contains(w.document.activeElement), 'Next focuses the new step after refresh');
  const finish = await clickNext(w);
  assert.deepEqual(finish.map((p) => p.action), ['onboarded']);
  assert.ok(finish[0].args.includes('p3fix'));
});

test('v2 Setup: clearing a preset without P3 fixes stops Next from turning saved P3 fixes off', async () => {
  const { w } = reviewP3(true);
  startFrom(w, 'preset:pair');
  assert.equal(act(box(w), 'p3fix-off').getAttribute('aria-pressed'), 'true');
  startFrom(w, 'preset:pair');
  assert.equal(act(box(w), 'p3fix-on').getAttribute('aria-pressed'), 'true');
  assert.deepEqual(await clickNext(w), []);
});

test('v2 Setup: choosing default Off explicitly turns saved P3 fixes off', async () => {
  const { w } = reviewP3(true);
  const button = act(box(w), 'onboard-default-p3fix');
  assert.equal(button.textContent, 'default: Off');
  const posts = await sent(w, () => button.click());
  assert.deepEqual(posts.map((p) => [p.action, ...p.args]), [['rules', 'p3fix=off']]);
});

test('v2 Setup: a Step 0 preset overrides saved P3 fixes Off on screen and on Next', async () => {
  const { w } = reviewP3(false);
  startFrom(w, 'preset:fix');
  assert.equal(act(box(w), 'p3fix-on').getAttribute('aria-pressed'), 'true');
  assert.deepEqual((await clickNext(w)).map((p) => [p.action, ...p.args]), [['rules', 'p3fix=on']]);
});
const capSent = (posts) => posts.filter((p) => p.action === 'cap').map((p) => p.args);

// Bugs: Next with Lanes not set sent the default of Cards at once (cap off), which cut the eight lanes shown to six,
// and then marked Lanes as set: Card 8's Test fixes was lost. A fix that kept 8 instead confirmed a Cards at once the
// row did not show (its default, 6). Next now sends nothing and stays, and says which lane it would cut; Keep as shown
// on Lanes then sets both, and Next sends no cap change. The box once also said to set Cards at once, whose row shows
// 6: its first step up saves 7 and cuts Card 8 too, so the box names Keep as shown on Lanes alone.
test('v2 Setup: Next on Belt & lanes does not cut a lane with kinds past the default cap', async () => {
  const w = limits(8, [[], [], [], [], [], [], [], ['test']]);
  assert.deepEqual(await clickNext(w), [], 'onboard-next with cap 8 and Card 8 at Test fixes sends nothing');
  assert.match(step(w), /Belt & lanes/, 'onboard-next with cap 8 and Card 8 at Test fixes stays on Belt & lanes');
  assert.equal(rowOf(w, 'lanes').dataset.set, 'false', 'onboard-next with cap 8 and Card 8 at Test fixes does not set Lanes');
  assert.equal(box(w).querySelector('.rules-note').textContent,
    'Lanes: the default of Cards at once, 6, cuts the kinds of Card 8. Click Keep this value on Lanes first.',
    'onboard-next with cap 8 and Card 8 at Test fixes names Keep as shown on Lanes as the only way on');
  act(box(w), 'onboard-keep-lanes').click();
  const nexts = await clickNext(w);
  assert.ok(!capSent(nexts).length && !step(w).includes('Belt & lanes'),
    `onboard-next after onboard-keep-lanes moves on and sends no cap change: ${JSON.stringify(nexts)}`);
});

// Open lanes past the default's count lose nothing to cap off, listed or not: Next sends the default of Cards at once
// whether the record stores no lanes or eight open ones (a fix that counted the list kept 8 for the second alone).
for (const [shape, lanes] of [['no lanes listed', []], ['eight open lanes', [[], [], [], [], [], [], [], []]], ['two lanes', [['test'], []]]]) {
  test(`v2 Setup: Next on Belt & lanes sends the default cap with ${shape} at cap 8`, async () => {
    const w = limits(8, lanes);
    assert.deepEqual(capSent(await clickNext(w)), [['off', 'keep']], `onboard-next with cap 8 and lanes ${JSON.stringify(lanes)} sends cap off keep`);
  });
}

// Bug: Next checked the lanes of the snapshot only. A `control lanes` saved after it (Card 8 at Test fixes) was not in
// the eight open lanes shown, so Next sent cap off, the host cut Card 8, and Next set Lanes. Next now sends
// `cap off keep`, which the host refuses on the record it holds (t_capkeep): refused, the step stays and Lanes is not set.
test('v2 Setup: Next on Belt & lanes stays when the host refuses a cap that cuts lanes saved after the snapshot', async () => {
  const w = limits(8, [[], [], [], [], [], [], [], []]);
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('conveyor: control cap off keep: it would cut the kinds of Card 8 (control lanes); nothing changed') };
  assert.deepEqual(capSent(await clickNext(w)), [['off', 'keep']], 'onboard-next with cap 8 and eight open lanes shown sends cap off keep');
  assert.match(step(w), /Belt & lanes/, 'onboard-next refused by the host stays on Belt & lanes');
  assert.equal(rowOf(w, 'lanes').dataset.set, 'false', 'onboard-next refused by the host does not set Lanes');
  assert.match(box(w).querySelector('[data-act="onboard-next"] + .af-why[role="alert"]').textContent, /Not done: .*Card 8/, 'onboard-next refused by the host names the lane it would cut');
  assert.equal(box(w).querySelector('.rules-note').textContent, '', 'onboard-next refusal is not duplicated in .rules-note');
});

// Bugs: Keep as shown on a row with a change not saved (an ssh box for the Release suite, a model added in Pick
// settings) set the rule with the saved value, and Next did the same; Keep as shown on Lanes left Cards at once unset,
// so Next sent cap off and cut the lanes kept.
test('v2 Setup: Keep as shown and Next wait while a row shows a change not saved', async () => {
  const d = snap(null), r = d.panels.rules.data;
  r.control.rules.pick = 'on';
  r.packPick = { lists: {}, efforts: { claude: ['low', 'medium', 'high'] } };
  Object.assign(r.control, { cap: 8, lanes: [[], [], [], [], [], [], [], ['test']] });
  const w = rulesPage();
  deliver(w, d);
  const note = () => box(w).querySelector('.rules-note').textContent;
  toStep(w, 'Models & AI');
  assert.equal(act(rowOf(w, 'pick'), 'pick-shadow'), null, 'Setup must not offer the retired Shadow choice');
  const add = act(rowOf(w, 'pick'), 'pick-add-builder');
  add.value = add.options[1].value; add.dispatchEvent(new w.Event('change', { bubbles: true }));
  assert.deepEqual(await sent(w, () => act(box(w), 'onboard-keep-pick').click()), [], 'onboard-keep-pick with a model added sends nothing');
  assert.equal(rowOf(w, 'pick').dataset.set, 'false', 'onboard-keep-pick with a model added does not set Pick settings');
  assert.match(note(), /Auto-pick models by card group: save or cancel the change on screen first/);
  assert.deepEqual(await sent(w, () => act(box(w), 'onboard-next').click()), [], 'onboard-next with a model added sends nothing');
  assert.equal(step(w), '2. Models & AI', 'onboard-next with a model added stays on the step');
  act(box(w), 'pick-cancel').click();
  toBelt(w);
  act(box(w), 'onboard-keep-lanes').click();
  assert.equal(rowOf(w, 'cap').dataset.set, 'true', 'onboard-keep-lanes sets Cards at once, at the 8 the lanes were drawn for');
  const belt = await sent(w, () => act(box(w), 'onboard-next').click());
  assert.ok(!belt.some((p) => p.action === 'cap'), `onboard-next after onboard-keep-lanes sends no cap change: ${JSON.stringify(belt)}`);
  toStep(w, 'Testing & checks');
  const pickKind = (k) => { const s = act(box(w), 'suite-kind'); s.value = k; s.dispatchEvent(new w.Event('change', { bubbles: true })); };
  pickKind('ssh');
  const target = act(box(w), 'suite-ssh-target');
  target.value = 'ci@build.example.com'; target.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.deepEqual(await sent(w, () => act(box(w), 'onboard-keep-suite').click()), [], 'onboard-keep-suite with an ssh box typed sends nothing');
  assert.equal(rowOf(w, 'suite').dataset.set, 'false', 'onboard-keep-suite with an ssh box typed does not set Release suite runs on');
  assert.match(note(), /Release suite runs on: save or cancel the change on screen first/);
  assert.deepEqual(await sent(w, () => act(box(w), 'onboard-next').click()), [], 'onboard-next with an ssh box typed sends nothing');
  pickKind('local');
  const nexts = await sent(w, () => act(box(w), 'onboard-next').click());
  assert.ok(!step(w).includes('Testing & checks') && !nexts.some((p) => p.action === 'suite-machine'),
    `onboard-next once the ssh box is cancelled moves on and sends no suite machine: ${JSON.stringify(nexts)}`);
});

// Bug: a dollar amount typed in Other marked no draft, so Next set the dollar limit rows with the value saved and the
// typed one lost.
test('v2 Setup: Next waits while a dollar limit row has an amount typed in Other', async () => {
  const w = rulesPage();
  deliver(w, snap(null));
  toStep(w, 'Spend & limits');
  act(rowOf(w, 'dayusd'), 'usd-other-dayusd').click();
  const field = act(rowOf(w, 'dayusd'), 'usd-field-dayusd');
  field.value = '37'; field.dispatchEvent(new w.Event('input', { bubbles: true }));
  // Bug: the setup took a click on the pressed Other as a click on the value in force: it dropped 37 and set Off.
  assert.deepEqual(await sent(w, () => act(rowOf(w, 'dayusd'), 'usd-other-dayusd').click()), [], 'usd-other-dayusd (pressed) with 37 typed sends nothing');
  assert.equal(act(rowOf(w, 'dayusd'), 'usd-field-dayusd')?.value, '37', 'usd-other-dayusd (pressed) with 37 typed keeps 37 in Other');
  assert.notEqual(rowOf(w, 'dayusd').dataset.set, 'true', 'usd-other-dayusd (pressed) with 37 typed does not set the row');
  assert.deepEqual(await sent(w, () => act(box(w), 'onboard-next').click()), [], 'onboard-next with 37 typed in Other of dayusd sends nothing');
  assert.equal(step(w), '6. Spend & limits', 'onboard-next with 37 typed in Other of dayusd stays on the step');
  assert.match(box(w).querySelector('.rules-note').textContent, /Project daily dollar limit: save or cancel the change on screen first/);
  assert.deepEqual(await sent(w, () => act(rowOf(w, 'dayusd'), 'usd-set-dayusd').click()), [{ action: 'rules', args: ['dayusd=37'], repo: 'sample', setup: true }], 'usd-set-dayusd with 37 typed sends it');
});

// Bug: Back stayed on while Next's save was out, so a Back during Sending showed the step before, and the save's
// answer then moved two steps past it (from + 1 of the step Next was pressed on).
test('v2 Setup: Back is off while Next saves, and the answer shows the step after the one Next was pressed on', async () => {
  const w = rulesPage();
  deliver(w, snap(null));
  toStep(w, 'Spend & limits');
  const after = steps(w)[steps(w).indexOf(step(w)) + 1];
  act(box(w), 'onboard-next').click();
  assert.equal(act(box(w), 'onboard-back').disabled, true, 'onboard-next on Spend & limits: Back while the save is out');
  act(box(w), 'onboard-back').click();
  await settle(); await settle();
  assert.equal(step(w), after, 'onboard-next then onboard-back on Spend & limits: the step shown once the save returns');
});

// Bug: the setup took the click on the pressed Off before the row could close Other, so Other and its error stayed
// open and the row stayed a draft, not set.
test('v2 Setup: the pressed Off of a dollar row closes Other and its error, and sets the row', async () => {
  const w = rulesPage();
  deliver(w, snap(null));
  toStep(w, 'Spend & limits');
  act(rowOf(w, 'dayusd'), 'usd-other-dayusd').click();
  const field = act(rowOf(w, 'dayusd'), 'usd-field-dayusd');
  field.value = '0'; field.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.deepEqual(await sent(w, () => act(rowOf(w, 'dayusd'), 'usd-set-dayusd').click()), [], 'usd-set-dayusd with 0 typed sends nothing');
  assert.match(rowOf(w, 'dayusd').querySelector('[data-would="dayusd"]').textContent, /from 1 to 100000/, 'usd-set-dayusd with 0 typed says the range');
  assert.deepEqual(await sent(w, () => act(rowOf(w, 'dayusd'), 'dayusd-0').click()), [], 'dayusd-0 (pressed, the default) after 0 refused sends nothing');
  assert.equal(rowOf(w, 'dayusd').querySelector('.rules-usd-other'), null, 'dayusd-0 after 0 refused in Other closes Other');
  assert.equal(rowOf(w, 'dayusd').querySelector('[data-would="dayusd"]'), null, 'dayusd-0 after 0 refused in Other drops its error');
  assert.equal(rowOf(w, 'dayusd').dataset.set, 'true', 'dayusd-0 after 0 refused in Other sets the row');
});

// Bugs: an edit to the target of an ssh box already saved marked no draft (only a redraw did), so Keep as shown and Next set
// Release suite runs on with the old target saved and the new one lost.
test('v2 Setup: an edit to a saved ssh box waits to be saved', async () => {
  const d = snap(null);
  d.panels.rules.data.control.suiteMachine = { kind: 'ssh', target: 'ci@old.example.com' };
  const w = rulesPage();
  deliver(w, d);
  toStep(w, 'Testing & checks');
  const target = act(box(w), 'suite-ssh-target');
  target.value = 'ci@new.example.com'; target.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.deepEqual(await sent(w, () => act(box(w), 'onboard-keep-suite').click()), [], 'onboard-keep-suite with the saved ssh target edited sends nothing');
  assert.equal(rowOf(w, 'suite').dataset.set, 'false', 'onboard-keep-suite with the saved ssh target edited does not set Release suite runs on');
  assert.deepEqual(await sent(w, () => act(box(w), 'onboard-next').click()), [], 'onboard-next with the saved ssh target edited sends nothing');
  assert.equal(step(w), '4. Testing & checks', 'onboard-next with the saved ssh target edited stays on the step');
});

// Bug it catches: an edit to the target of a saved ssh box stayed a draft after the saved target was typed back, so Keep
// as shown and Next still asked to save or cancel a change that was no longer on screen.
test('v2 Setup: a saved ssh target typed back is no draft, and Keep as shown sets the row', async () => {
  const d = snap(null);
  d.panels.rules.data.control.suiteMachine = { kind: 'ssh', target: 'ci@old.example.com' };
  const w = rulesPage();
  deliver(w, d);
  toStep(w, 'Testing & checks');
  const target = act(box(w), 'suite-ssh-target'), type = (v) => { target.value = v; target.dispatchEvent(new w.Event('input', { bubbles: true })); };
  type('ci@new.example.com');
  type('ci@old.example.com');
  assert.equal(rowOf(w, 'suite').querySelector('[data-draft="true"]'), null, 'suite-ssh-target typed back to the saved target leaves no draft mark');
  assert.deepEqual(await sent(w, () => act(box(w), 'onboard-keep-suite').click()), [], 'onboard-keep-suite with the saved target typed back sends nothing');
  assert.equal(rowOf(w, 'suite').dataset.set, 'true', 'onboard-keep-suite with the saved target typed back sets Release suite runs on');
});

// Bug: the setup draws every Rules panel row to read them and to show a step, and the Release suite row started its
// devbox check from each draw: opening the Board for a project with a rule left to confirm could lease a Namespace
// devbox before the step with that row was shown. The setup is drawn on the Rules destination only, whose Rules panel
// checks the machine of its own Release suite row as it shows: that one check, and no other, through the steps up to
// the one with the row (a check from a setup draw while the machine is copied: dashboard-view.ct2-onboard-copy.test.mjs).
test('v2 Setup: the Release suite machine check starts only on the step that shows its row', async () => {
  const d = snap({ at: '2026-11-01T00:00:00Z', rules: ['build'] });
  d.panels.rules.data.control.suiteMachine = { kind: 'devbox' };
  const w = rulesPage();
  deliver(w, d);
  act(w.document.getElementById('onboard-line'), 'onboard-open').click();
  const checks = (posts) => posts.filter((b) => b.action === 'suite-machine-check').length;
  const seen = [[step(w), checks(await sent(w, () => {}))]];
  for (let i = 0; i < 9 && !step(w).includes('Testing & checks'); i += 1) { const n = checks(await sent(w, () => act(box(w), 'onboard-next').click())); seen.push([step(w), n]); }
  assert.deepEqual(seen, seen.map(([s], i) => [s, i === 0 ? 1 : 0]), 'one suite-machine-check, the Rules panel\'s own as the tab shows');
});

// Bug (F2): opening Rules with devbox for releases and GitHub Actions for pushes never sent an Actions readiness
// check, because a single LAST slot kept only the devbox result and every refresh repeated the devbox branch.
test('v2 Rules: devbox release suite with Actions push tests runs both readiness checks without repeating', async () => {
  const seen = [];
  const d = snap({ at: '2026-11-01T00:00:00Z', rules: ['build'] });
  d.panels.rules.data.control.suiteMachine = { kind: 'devbox' };
  d.panels.rules.data.control.pushTestsOn = 'actions';
  const w = rulesPage();
  w.fetch = (url, init) => {
    const body = init?.body ? JSON.parse(init.body) : null;
    if (body?.action === 'suite-machine-check') {
      seen.push(body.args || []);
      const isAct = (body.args || []).includes('--actions');
      const rec = isAct
        ? { kind: 'actions', needs: [{ need: 'Actions enabled', ok: true, detail: 'on' }, { need: 'GitHub login', ok: true, detail: 'ok' }], workflow: { state: 'on_default' }, probe: { state: 'passed' } }
        : { kind: 'devbox', needs: [{ need: 'Namespace login', ok: true, detail: 'ok' }], slots: 4 };
      return Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(rec)) });
    }
    return Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('{}') });
  };
  deliver(w, d);
  for (let i = 0; i < 6; i += 1) await settle();
  assert.deepEqual(seen, [['--no-create'], ['--no-create', '--actions']], 'runs devbox check then Actions check once each');
  // A subsequent refresh must keep both cached results and send neither check again.
  const d2 = snap({ at: '2026-11-01T00:00:00Z', rules: ['build'] });
  d2.panels.rules.data.control.suiteMachine = { kind: 'devbox' };
  d2.panels.rules.data.control.pushTestsOn = 'actions';
  d2.panels.rules.data.readAt = new Date(w.clock + 1000).toISOString();
  next(w, d2);
  for (let i = 0; i < 6; i += 1) await settle();
  assert.deepEqual(seen, [['--no-create'], ['--no-create', '--actions']], 'refresh keeps both cached checks without re-checking');
});

// Bug (E5): returning to an earlier machine limit restored a stale passing Actions readiness check from LASTS without re-checking.
test('v2 Rules: returning to an earlier machine limit re-checks Actions readiness instead of restoring stale Ready', async () => {
  const seen = [];
  let actOk = true;
  const snapFor = (machines) => {
    const d = snap({ at: '2026-11-01T00:00:00Z', rules: ['build'] });
    d.panels.rules.data.control.suiteMachine = { kind: 'actions', machines };
    d.panels.rules.data.control.pushTestsOn = 'actions';
    return d;
  };
  const w = rulesPage();
  w.fetch = (url, init) => {
    const body = init?.body ? JSON.parse(init.body) : null;
    if (body?.action === 'suite-machine-check') {
      seen.push(actOk);
      const rec = { kind: 'actions', needs: [{ need: 'Actions enabled', ok: actOk, detail: actOk ? 'on' : 'off' }, { need: 'GitHub login', ok: true, detail: 'ok' }], workflow: { state: 'on_default' }, probe: { state: 'passed' } };
      return Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(rec)) });
    }
    return Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('{}') });
  };
  deliver(w, snapFor(4));
  for (let i = 0; i < 6; i += 1) await settle();
  assert.deepEqual(seen, [true]);
  assert.match(w.document.querySelector('[data-rule="suite-connection"]')?.textContent || '', /Actions on/);
  actOk = false;
  next(w, snapFor(5));
  for (let i = 0; i < 6; i += 1) await settle();
  assert.deepEqual(seen, [true, false]);
  assert.match(w.document.querySelector('[data-rule="suite-connection"]')?.textContent || '', /Actions off/);
  next(w, snapFor(4));
  for (let i = 0; i < 6; i += 1) await settle();
  assert.deepEqual(seen, [true, false, false], 'returning to 4 machines must run a fresh Actions readiness check');
  assert.match(w.document.querySelector('[data-rule="suite-connection"]')?.textContent || '', /Actions off/);
});

// Bug it catches: with the setup open, each Rules part that changed only its readAt (every refresh of an idle Board)
// rebuilt the setup's rows (onbDraw), so the control in focus was replaced on each poll.
test('v2 Setup: a Rules part that changes only its readAt keeps the open setup\'s rows in place', () => {
  const w = rulesPage();
  deliver(w, snap(null));
  const row = box(w).querySelector('.onboard-body .rules-row');
  assert.ok(row && !box(w).hidden, 'the setup opens with a rule row');
  const d = snap(null);
  d.panels.rules.data.readAt = new Date(w.clock + 1000).toISOString();
  next(w, d);
  assert.equal(box(w).querySelector('.onboard-body .rules-row'), row, 'a part new only in its readAt (+1 s) left the first setup row the same node');
});

// Bug it catches (#3918): on Quiet hours at Off with an empty field, Save in the New rules box must send quiet=off
// with setup and mark the row set, and Finish must confirm quiet so the box and line close. (The Python tests in
// dashboard-server-setup.test.py catch the setup_rule_row() mapping fault.)
test('v2 Setup: Quiet hours as the one new rule at Off with an empty field saves quiet=off and closes the box', async () => {
  const w = rulesPage();
  const before = snap(null);
  delete before.panels.rules.data.control.onboarded;
  deliver(w, before);
  const done = drawnRows(w).map((r) => r.dataset.rule).filter((k) => k !== 'quiet');
  next(w, snap({ at: '2026-11-01T00:00:00Z', rules: done }));
  assert.equal(box(w).hidden, true, 'a project set up before waits for Review');
  act(w.document.getElementById('onboard-line'), 'onboard-open').click();
  assert.equal(box(w).hidden, false, 'Review opens the New rules box');
  assert.deepEqual(asked(w), ['quiet']);
  const input = act(rowOf(w, 'quiet'), 'quiet-window');
  assert.equal(input.value, '', 'Quiet hours at Off opens with an empty field');

  const savedRec = { ...clone(DEFAULTS), onboarded: { at: '2026-11-01T00:00:00Z', rules: done } };
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(savedRec)) };
  const savePosts = await sent(w, () => act(rowOf(w, 'quiet'), 'quiet-save').click());
  assert.deepEqual(savePosts, [{ action: 'rules', args: ['quiet=off'], repo: 'sample', setup: true }], 'Save with an empty field sends quiet=off with setup');
  assert.equal(rowOf(w, 'quiet').dataset.set, 'true', 'saved quiet=off marks Quiet hours set');

  const confirmedRec = { ...clone(DEFAULTS), onboarded: { at: '2026-11-01T00:01:00Z', rules: done.concat(['quiet']) } };
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(confirmedRec)) };
  const finishPosts = await sent(w, () => act(box(w), 'onboard-next').click());
  assert.equal(finishPosts.length, 1, 'Finish sends one onboarded action');
  assert.equal(finishPosts[0].action, 'onboarded');
  assert.equal(finishPosts[0].setup, true);
  assert.ok(finishPosts[0].args.includes('quiet'), 'Finish confirms quiet');
  assert.equal(box(w).hidden, true, 'New rules box closes after quiet is confirmed');
  assert.equal(w.document.getElementById('onboard-line').hidden, true, 'New rules line hides after quiet is confirmed');
});

function actionsFixture(overrides = {}, admin = true) {
  const d = snap({ at: '2026-11-01T00:00:00Z', rules: ['build'] });
  d.panels.rules.data.control.suiteMachine = { kind: 'actions', machines: 12 };
  const w = rulesPage();
  w.DASH_APP.update = { isAdmin: () => admin, adminOnly: (b) => { if (!admin) b.disabled = true; return b; } };
  let checkJson = {
    kind: 'actions', name: 'GitHub Actions (12 machines)', ok: false, machines: 12,
    needs: [
      { need: 'Actions enabled', ok: true, detail: 'enabled' },
      { need: 'GitHub login', ok: true, detail: 'ok' },
      { need: 'Workflow file', ok: false, detail: 'missing on main (run conveyor.sh suite-machine workflow add)' },
    ],
    workflow: { state: 'missing', pr: null, url: null, blob: null },
    probe: { state: 'not_run', runId: null, url: null },
    ...overrides,
  };
  const seenPosts = [];
  const handlers = {
    check: () => ({ ok: true, status: 200, text: JSON.stringify(checkJson) }),
    show: () => ({ ok: true, status: 200, text: 'name: Conveyor release suite\n' }),
    add: () => ({ ok: true, status: 200, text: 'conveyor: suite-machine workflow: pull request #418: https://github.com/example/app/pull/418' }),
    merge: () => ({ ok: true, status: 200, text: 'merged #418' }),
  };
  const origPost = w.fetch;
  w.fetch = (url, init) => {
    const body = init && init.body ? JSON.parse(init.body) : {};
    if (body.action) seenPosts.push(body);
    const reply = (res) => Promise.resolve({ ok: res.ok, status: res.status, headers: new w.Headers(), text: () => Promise.resolve(res.text) });
    if (body.action === 'suite-machine-check') return reply(handlers.check(body));
    if (body.action === 'suite-workflow-show') return reply(handlers.show(body));
    if (body.action === 'suite-workflow-add') return reply(handlers.add(body));
    if (body.action === 'suite-workflow-merge') return reply(handlers.merge(body));
    return origPost(url, init);
  };
  return {
    w, d, seenPosts, handlers,
    setCheck: (next) => { checkJson = { ...checkJson, ...next }; },
    panel: () => w.document.getElementById('panel-rules'),
  };
}

async function flushSetup() {
  for (let i = 0; i < 8; i += 1) await settle();
}

const READY_CHECK = {
  ok: true,
  needs: [
    { need: 'Actions enabled', ok: true, detail: 'enabled' },
    { need: 'GitHub login', ok: true, detail: 'ok' },
    { need: 'Workflow file', ok: true, detail: 'on main' },
    { need: 'Probe job', ok: true, detail: 'passed' },
  ],
  workflow: { state: 'on_default', pr: null, url: null, blob: 'abc' },
  probe: { state: 'passed', runId: 'p1', url: 'https://github.com/example/app/actions/runs/555' },
};

// Bug it catches (#4702): setting up GitHub Actions took separate Add, two-click Merge #n, and Check now steps,
// instead of one Set it up confirmation that chains add -> merge -> full check automatically.
test('Rules: Set up GitHub Actions chains add, merge with returned PR, and full check; Cancel sends nothing', async () => {
  const fx = actionsFixture();
  fx.handlers.check = (body) => {
    if (!body.args || !body.args.includes('--no-create')) fx.setCheck(READY_CHECK);
    return {
      ok: true, status: 200,
      text: JSON.stringify(body.args && body.args.includes('--no-create')
        ? {
          kind: 'actions', name: 'GitHub Actions (12 machines)', ok: false, machines: 12,
          needs: [
            { need: 'Actions enabled', ok: true, detail: 'enabled' },
            { need: 'GitHub login', ok: true, detail: 'ok' },
            { need: 'Workflow file', ok: false, detail: 'missing on main' },
          ],
          workflow: { state: 'missing', pr: null, url: null, blob: null },
          probe: { state: 'not_run', runId: null, url: null },
        }
        : { kind: 'actions', name: 'GitHub Actions (12 machines)', machines: 12, ...READY_CHECK }),
    };
  };
  deliver(fx.w, fx.d);
  await settle(); await settle();
  const panel = fx.panel();
  const rows = Array.from(panel.querySelectorAll('.rules-row[data-parent="suite"]'), (r) => r.dataset.rule);
  assert.equal(rows[0], 'suite-setup', 'Set up GitHub Actions is first row below the menu');
  assert.equal(act(panel, 'suite-wf-add'), null, 'old Add the file button removed');
  assert.equal(act(panel, 'suite-wf-merge'), null, 'old Merge #n button removed');
  assert.match(panel.querySelector('[data-rule="suite-setup"]').textContent, /The release suite cannot run on GitHub yet\./);
  assert.match(panel.querySelector('[data-rule="suite-workflow"]').textContent, /Not in this project/);
  assert.match(panel.querySelector('[data-rule="suite-connection"]').textContent, /Actions on.*Login ready/);

  // Cancel in dialog sends nothing.
  fx.seenPosts.length = 0;
  act(panel, 'suite-wf-setup').click();
  await settle(); await settle();
  const dlg = fx.w.document.querySelector('dialog.rules-wf-modal');
  assert.ok(dlg, 'setup dialog opens');
  assert.match(dlg.textContent, /This adds the file to your repository through a pull request, merges that pull request, and runs one short test job\./);
  assert.match(dlg.textContent, /name: Conveyor release suite/);
  assert.equal(act(dlg, 'suite-wf-confirm').textContent, 'Set it up');
  act(dlg, 'suite-wf-cancel').click();
  assert.equal(fx.w.document.querySelector('dialog.rules-wf-modal'), null, 'Cancel closes dialog');
  assert.deepEqual(fx.seenPosts.map((p) => p.action), ['suite-workflow-show'], 'Cancel sends only the read-only preview, no write request');

  // One press + one confirm chains add -> merge(418) -> full check with no other click.
  fx.seenPosts.length = 0;
  act(panel, 'suite-wf-setup').click();
  await settle(); await settle();
  const dlg2 = fx.w.document.querySelector('dialog.rules-wf-modal');
  act(dlg2, 'suite-wf-confirm').click();
  await flushSetup();
  assert.deepEqual(
    fx.seenPosts.filter((p) => p.action !== 'suite-workflow-show').map((p) => [p.action, p.args]),
    [['suite-workflow-add', []], ['suite-workflow-merge', ['418']], ['suite-machine-check', []]],
    'confirm chains add, merge with returned PR, and full check in order',
  );
  const setupText = fx.panel().querySelector('[data-rule="suite-setup"]').textContent;
  assert.match(setupText, /Workflow file added/);
  assert.match(setupText, /Merged into main/);
  assert.match(setupText, /Test job passed/);
  assert.match(setupText, /GitHub Actions is ready\. Release suites run there\./);
});

// Bug it catches (#4702): when merge is refused (or blocked by repository rules), setup must not run check,
// must show the reason (and Open pull request for rule blocks), and Try again must retry only merge.
test('Rules: Set up GitHub Actions stops on merge refusal and retries merge only', async () => {
  const fx = actionsFixture();
  fx.handlers.merge = () => ({ ok: false, status: 400, text: 'base branch policy prohibits the merge' });
  deliver(fx.w, fx.d);
  await settle(); await settle();
  fx.seenPosts.length = 0;
  act(fx.panel(), 'suite-wf-setup').click();
  await settle(); await settle();
  fx.w.document.querySelector('[data-act="suite-wf-confirm"]').click();
  await flushSetup();
  assert.deepEqual(
    fx.seenPosts.filter((p) => p.action !== 'suite-workflow-show').map((p) => p.action),
    ['suite-workflow-add', 'suite-workflow-merge'],
    'no check runs when merge is refused',
  );
  const sRow = fx.panel().querySelector('[data-rule="suite-setup"]');
  assert.match(sRow.textContent, /The repository's rules did not let Conveyor merge/);
  assert.match(sRow.textContent, /base branch policy prohibits the merge/);
  assert.equal(sRow.querySelector('a').textContent, 'Open pull request');
  assert.equal(sRow.querySelector('a').href, 'https://github.com/example/app/pull/418');
  assert.equal(act(sRow, 'suite-wf-setup').textContent, 'Try again');

  // Try again sends merge only and does not reopen add.
  fx.seenPosts.length = 0;
  fx.handlers.merge = () => ({ ok: true, status: 200, text: 'merged #418' });
  fx.setCheck(READY_CHECK);
  act(sRow, 'suite-wf-setup').click();
  await flushSetup();
  assert.deepEqual(
    fx.seenPosts.map((p) => [p.action, p.args]),
    [['suite-workflow-merge', ['418']], ['suite-machine-check', []]],
    'Try again retries merge only and then runs check',
  );
});

// Bug it catches (#4702): an open workflow PR at first draw must offer Continue setup starting at merge and link a failed job.
test('Rules: Set up GitHub Actions resumes open workflow PR with Continue setup and links failed job', async () => {
  const prFx = actionsFixture({
    needs: [
      { need: 'Actions enabled', ok: true, detail: 'enabled' },
      { need: 'GitHub login', ok: true, detail: 'ok' },
      { need: 'Workflow file', ok: false, detail: 'in pull request #418' },
    ],
    workflow: { state: 'in_pr', pr: 418, url: 'https://github.com/example/app/pull/418', blob: null },
  });
  deliver(prFx.w, prFx.d);
  await settle(); await settle();
  const prRow = prFx.panel().querySelector('[data-rule="suite-setup"]');
  assert.equal(act(prRow, 'suite-wf-setup').textContent, 'Continue setup');
  prFx.seenPosts.length = 0;
  prFx.setCheck({
    needs: [
      { need: 'Actions enabled', ok: true, detail: 'enabled' },
      { need: 'GitHub login', ok: true, detail: 'ok' },
      { need: 'Workflow file', ok: true, detail: 'on main' },
      { need: 'Probe job', ok: false, detail: 'failed (failure)' },
    ],
    workflow: { state: 'on_default', pr: null, url: null, blob: 'abc' },
    probe: { state: 'failed', runId: 'p1', url: 'https://github.com/example/app/actions/runs/555' },
  });
  act(prRow, 'suite-wf-setup').click();
  await flushSetup();
  assert.deepEqual(
    prFx.seenPosts.map((p) => [p.action, p.args]),
    [['suite-workflow-merge', ['418']], ['suite-machine-check', []]],
    'Continue setup starts directly at merge',
  );
  assert.match(prFx.panel().querySelector('[data-rule="suite-setup"]').textContent, /Test job failed/);
  assert.equal(prFx.panel().querySelector('[data-rule="suite-setup"] a').textContent, 'Open job');
  assert.equal(prFx.panel().querySelector('[data-rule="suite-setup"] a').href, 'https://github.com/example/app/actions/runs/555');
  assert.match(prFx.panel().querySelector('[data-rule="suite-workflow"]').textContent, /On main/);
  assert.equal(prFx.panel().querySelector('[data-rule="suite-connection"] a').href, 'https://github.com/example/app/actions/runs/555');
});

// Bug it catches (#4702): outdated workflow file must show the update copy and Update it confirm label.
test('Rules: Set up GitHub Actions shows Update it copy and confirm label for outdated workflow', async () => {
  const outFx = actionsFixture({
    needs: [
      { need: 'Actions enabled', ok: true, detail: 'enabled' },
      { need: 'GitHub login', ok: true, detail: 'ok' },
      { need: 'Workflow file', ok: false, detail: 'older than the template on main' },
    ],
    workflow: { state: 'outdated', pr: null, url: null, blob: 'old' },
  });
  deliver(outFx.w, outFx.d);
  await settle(); await settle();
  const outRow = outFx.panel().querySelector('[data-rule="suite-setup"]');
  assert.match(outRow.textContent, /The workflow file is older than Conveyor's\./);
  assert.equal(act(outRow, 'suite-wf-setup').textContent, 'Update it');
  act(outRow, 'suite-wf-setup').click();
  await settle(); await settle();
  assert.equal(act(outFx.w.document.querySelector('dialog.rules-wf-modal'), 'suite-wf-confirm').textContent, 'Update it');
  act(outFx.w.document.querySelector('dialog.rules-wf-modal'), 'suite-wf-cancel').click();
});

// Bug it catches (#4702): missing GitHub Actions or login scopes must replace the setup button with which one is missing.
test('Rules: Set up GitHub Actions replaces setup button when Actions is off or login lacks scope', async () => {
  const fx = actionsFixture({
    needs: [
      { need: 'Actions enabled', ok: false, detail: 'disabled' },
      { need: 'GitHub login', ok: true, detail: 'ok' },
      { need: 'Workflow file', ok: false, detail: 'missing on main' },
    ],
  });
  deliver(fx.w, fx.d);
  await settle(); await settle();
  const offRow = fx.panel().querySelector('[data-rule="suite-setup"]');
  assert.equal(act(offRow, 'suite-wf-setup'), null, 'button hidden when Actions is off');
  assert.match(offRow.textContent, /GitHub Actions is off/);

  fx.setCheck({
    needs: [
      { need: 'Actions enabled', ok: true, detail: 'enabled' },
      { need: 'GitHub login', ok: false, detail: 'token is missing scope(s): workflow' },
      { need: 'Workflow file', ok: false, detail: 'missing on main' },
    ],
  });
  act(fx.panel(), 'suite-check').click();
  await settle(); await settle();
  const logRow = fx.panel().querySelector('[data-rule="suite-setup"]');
  assert.equal(act(logRow, 'suite-wf-setup'), null, 'button hidden when login is missing scope');
  assert.match(logRow.textContent, /GitHub login cannot complete these steps/);
  assert.match(logRow.textContent, /workflow/);
});

// Bug it catches (#4702): a non-admin must see the Set up GitHub Actions row with its button disabled.
test('Rules: Set up GitHub Actions shows disabled button for non-admin', async () => {
  const memFx = actionsFixture({}, false);
  deliver(memFx.w, memFx.d);
  await settle(); await settle();
  const memRow = memFx.panel().querySelector('[data-rule="suite-setup"]');
  assert.ok(memRow, 'non-admin still sees setup row');
  assert.equal(act(memRow, 'suite-wf-setup').disabled, true, 'non-admin setup button is disabled');
});

// Bug it catches (#4702): when GitHub Actions is already ready at first load, the three original rows stay without the setup row.
test('Rules: Set up GitHub Actions stays hidden when already ready', async () => {
  const readyFx = actionsFixture(READY_CHECK);
  deliver(readyFx.w, readyFx.d);
  await settle(); await settle();
  assert.equal(readyFx.panel().querySelector('[data-rule="suite-setup"]'), null, 'setup row hidden when already ready');
  assert.ok(readyFx.panel().querySelector('[data-rule="suite-machines"]'));
  assert.match(readyFx.panel().querySelector('[data-rule="suite-workflow"]').textContent, /On main/);
  assert.match(readyFx.panel().querySelector('[data-rule="suite-connection"]').textContent, /Test job passed/);
});

// Bug it catches (#4702 E3): opening the page while the test job runs and refreshing to passed must keep the setup row showing Test job passed.
test('Rules: Set up GitHub Actions follows running probe to Test job passed on the setup row', async () => {
  const runFx = actionsFixture({
    needs: [
      { need: 'Actions enabled', ok: true, detail: 'enabled' },
      { need: 'GitHub login', ok: true, detail: 'ok' },
      { need: 'Workflow file', ok: true, detail: 'on main' },
      { need: 'Probe job', ok: false, detail: 'running' },
    ],
    workflow: { state: 'on_default', pr: null, url: null, blob: 'abc' },
    probe: { state: 'running', runId: 'p2', url: 'https://github.com/example/app/actions/runs/556' },
  });
  deliver(runFx.w, runFx.d);
  await settle(); await settle();
  assert.match(runFx.panel().querySelector('[data-rule="suite-setup"]').textContent, /Test job running/);
  runFx.setCheck({ ...READY_CHECK, probe: { state: 'passed', runId: 'p2', url: 'https://github.com/example/app/actions/runs/556' } });
  act(runFx.panel(), 'suite-check').click();
  await settle(); await settle();
  const sRow = runFx.panel().querySelector('[data-rule="suite-setup"]');
  assert.ok(sRow, 'setup row stays visible after following running probe to passed');
  assert.match(sRow.textContent, /Test job passed/);
  assert.match(sRow.textContent, /GitHub Actions is ready\. Release suites run there\./);
  assert.match(runFx.panel().querySelector('[data-rule="suite-connection"]').textContent, /Test job passed/);
});

// Bug it catches (#4702 E4): stale SETUPS state after a failed merge or completed setup must clear when a fresh check reports missing or outdated.
test('Rules: Set up GitHub Actions clears stale setup state when a check finds missing or outdated workflow', async () => {
  const fx = actionsFixture();
  fx.handlers.merge = () => ({ ok: false, status: 400, text: 'merge conflict' });
  deliver(fx.w, fx.d);
  await settle(); await settle();
  act(fx.panel(), 'suite-wf-setup').click();
  await settle(); await settle();
  fx.w.document.querySelector('[data-act="suite-wf-confirm"]').click();
  await flushSetup();
  assert.equal(act(fx.panel().querySelector('[data-rule="suite-setup"]'), 'suite-wf-setup').textContent, 'Try again');

  // PR #418 closed externally -> fresh check reports missing -> clears stale added (#418) and Try again.
  act(fx.panel(), 'suite-check').click();
  await settle(); await settle();
  const clearedRow = fx.panel().querySelector('[data-rule="suite-setup"]');
  assert.doesNotMatch(clearedRow.textContent, /Workflow file added/);
  assert.equal(act(clearedRow, 'suite-wf-setup').textContent, 'Set it up');

  // After setup completes, a later outdated check clears ok chips and shows the outdated prompt.
  fx.handlers.merge = () => ({ ok: true, status: 200, text: 'merged #418' });
  fx.setCheck(READY_CHECK);
  act(clearedRow, 'suite-wf-setup').click();
  await settle(); await settle();
  fx.w.document.querySelector('[data-act="suite-wf-confirm"]').click();
  await flushSetup();
  assert.match(fx.panel().querySelector('[data-rule="suite-setup"]').textContent, /GitHub Actions is ready/);

  // After ACT_FEEDBACK's brief ok state on Check now clears (virtual clock), a later outdated check clears ok chips and shows the outdated prompt.
  advance(fx.w, 3000);
  await settle();
  fx.setCheck({
    ok: false,
    needs: [
      { need: 'Actions enabled', ok: true, detail: 'enabled' },
      { need: 'GitHub login', ok: true, detail: 'ok' },
      { need: 'Workflow file', ok: false, detail: 'older than the template on main' },
    ],
    workflow: { state: 'outdated', pr: null, url: null, blob: 'old' },
    probe: { state: 'not_run', runId: null, url: null },
  });
  act(fx.panel(), 'suite-check').click();
  await flushSetup();
  const outRow = fx.panel().querySelector('[data-rule="suite-setup"]');
  assert.match(outRow.textContent, /The workflow file is older than Conveyor's\./);
  assert.doesNotMatch(outRow.textContent, /Workflow file added/);
  assert.doesNotMatch(outRow.textContent, /Merged into main/);
  assert.equal(act(outRow, 'suite-wf-setup').textContent, 'Update it');
});

// Bug it catches (#4702 E2): switching projects while add is in flight read S.d.repo instead of the starting repo,
// leaving OUT stuck true forever or posting merge to the other project.
test('Rules: Set up GitHub Actions keeps chaining on the repo that started setup after switching projects', async () => {
  const d = two(), r = d.panels.rules.data;
  r.control.suiteMachine = { kind: 'actions', machines: 12 };
  r.repos = ['sample', 'widgetshop'];
  r.others = { widgetshop: { ...JSON.parse(JSON.stringify(r)), repo: 'widgetshop', repos: undefined, others: undefined } };
  const w = v2({ list: ['rules'], query: '?tab=rules&repo=sample' });
  w.DASH_APP.update = { isAdmin: () => true, adminOnly: (b) => b };
  let releaseAdd;
  const seenPosts = [];
  const origPost = w.fetch;
  const missingCheck = {
    kind: 'actions', name: 'GitHub Actions (12 machines)', ok: false, machines: 12,
    needs: [
      { need: 'Actions enabled', ok: true, detail: 'enabled' },
      { need: 'GitHub login', ok: true, detail: 'ok' },
      { need: 'Workflow file', ok: false, detail: 'missing on main' },
    ],
    workflow: { state: 'missing', pr: null, url: null, blob: null },
    probe: { state: 'not_run', runId: null, url: null },
  };
  w.fetch = (url, init) => {
    const body = init && init.body ? JSON.parse(init.body) : {};
    if (body.action) seenPosts.push(body);
    const reply = (ok, text) => Promise.resolve({ ok, status: ok ? 200 : 400, headers: new w.Headers(), text: () => Promise.resolve(text) });
    if (body.action === 'suite-machine-check') {
      return reply(true, JSON.stringify(body.repo === 'sample' && (!body.args || !body.args.includes('--no-create'))
        ? { kind: 'actions', name: 'GitHub Actions (12 machines)', machines: 12, ...READY_CHECK }
        : missingCheck));
    }
    if (body.action === 'suite-workflow-show') return reply(true, 'name: Conveyor release suite\n');
    if (body.action === 'suite-workflow-add') {
      return new Promise((res) => {
        releaseAdd = () => res(reply(true, 'conveyor: suite-machine workflow: pull request #418: https://github.com/example/app/pull/418'));
      });
    }
    if (body.action === 'suite-workflow-merge') return reply(true, 'merged #418');
    return origPost(url, init);
  };
  deliver(w, d);
  await settle(); await settle();
  const panel = () => w.document.getElementById('panel-rules');
  seenPosts.length = 0;
  act(panel(), 'suite-wf-setup').click();
  await settle(); await settle();
  w.document.querySelector('[data-act="suite-wf-confirm"]').click();
  await settle();
  assert.ok(releaseAdd, 'add request is in flight for sample');

  // Switch to widgetshop (no SETUPS entry) before sample's add reply returns.
  showAt(w, 'widgetshop');
  await settle();
  releaseAdd();
  await flushSetup();
  assert.deepEqual(
    seenPosts.filter((p) => ['suite-workflow-add', 'suite-workflow-merge', 'suite-machine-check'].includes(p.action) && (!p.args || !p.args.includes('--no-create')))
      .map((p) => [p.action, p.repo, p.args]),
    [
      ['suite-workflow-add', 'sample', []],
      ['suite-workflow-merge', 'sample', ['418']],
      ['suite-machine-check', 'sample', []],
    ],
    'add, merge, and check stay pinned to sample after switching to widgetshop',
  );
  assert.equal(act(panel(), 'suite-check').disabled, false, 'OUT is cleared so widgetshop Check now is not stuck disabled');
});
