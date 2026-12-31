// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination (index.html): Presets on this machine's row of another project, once the host
// answered a Change preset for it and later snapshots come (parts/rules-presets.js heardOver()).
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { advance, deliver, next, full, settle, act, panel, cases, TA, T0, record, clone } from './dashboard-view.helpers.mjs';
import { v2, showAt } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const { pick } = TA;
const iso = (t) => new Date(t).toISOString();

test('Preset review applies only checked rows and cannot overwrite on the first click or without the reviewed version', async () => {
  const d = full(), r = d.panels.rules.data;
  r.control.cap = 2;
  r.control.rules.healsdays = 30;
  r.presets = { file: 'presets.json', unread: null, skipped: [], here: null, presets: [
    { id: 'solo', name: 'Solo', version: 3, builtin: false, set: { cap: 1, rules: { healsdays: 14 } } }] };
  const w = v2({ query: '?tab=rules&view=presets&repo=sample' });
  deliver(w, d);
  const p = panel(w, 'rules-presets'), click = (key) => act(p, `preset-${key}`).click();
  click('pick-solo');
  assert.equal(p.querySelectorAll('.pre-diff .pre-group:not(.pre-part)').length, 2);
  click('row-healsdays');
  click('apply');
  await settle(); await settle();
  assert.deepEqual(w.posts.map((x) => x.body.args), [['apply', 'solo', '--version', '3', '--skip', 'healsdays']]);
  pick(act(p, 'preset-over-pick'), 'solo');
  click('overwrite');
  assert.equal(w.posts.length, 1);
  click('overwrite');
  await settle(); await settle();
  assert.deepEqual(w.posts.slice(1).map((x) => x.body.args), [['save', 'Solo', '--id', 'solo', '--version', '3']]);
});

// The summary omitted the newer version and preset cards omitted their model seats.
test('Preset summary shows the applied version and the available model changes', () => {
  const d = full(), r = d.panels.rules.data, w = v2({ query: '?tab=rules&view=presets&repo=sample' });
  const model = { cli: 'codex', model: 'gpt-new', effort: 'high' };
  r.control.preset = { id: 'team', version: 2, set: { model: r.control.model } };
  r.presets = { presets: [{ id: 'team', name: 'Team', version: 3, set: { model } }] };
  deliver(w, d);
  const bar = w.document.getElementById('rules-subnav'), p = panel(w, 'rules-presets');
  assert.equal(bar.querySelectorAll('.rules-tile-detail').length, 5);
  assert.match(act(bar, 'rules-tile-preset').textContent, /v2 applied · v3 ready/);
  assert.match(act(bar, 'rules-tile-models').textContent, /claude-opus-5-5.*gpt-6.1-sol/);
  assert.ok(bar.querySelector('.rules-last'));
  assert.equal(p.querySelector('.pre-card .cli-codex').textContent, model.model);
  act(p, 'preset-pick-team').click();
  const change = p.querySelector('.pre-diff [data-rule="model"]');
  assert.match(change.querySelector('.pre-now').textContent, /claude-opus-5-5/);
  assert.match(change.querySelector('.pre-after').textContent, /gpt-new/);
  assert.ok(act(change, 'preset-row-model').checked);
});

test('Editing preset numbers across groups leaves project rules untouched and saves both edits together', async () => {
  const d = full(), r = d.panels.rules.data;
  r.presets = { file: 'presets.json', unread: null, skipped: [], here: null, presets: [] };
  Object.assign(r.control.rules, { cardusd: 20, healsdays: 30 });
  const w = v2({ query: '?tab=rules&view=presets&repo=sample' });
  deliver(w, d);
  const p = panel(w, 'rules-presets');
  act(p, 'preset-save-rules').click();
  // The preset editor used to print the whole explanation beside the control.
  const key = act(p, 'preset-in-teststeponly').closest('.rules-row').querySelector('.rules-key');
  assert.doesNotMatch(key.querySelector('.rules-what').textContent, /Sessions read/);
  key.querySelector('summary').click();
  assert.match(key.querySelector('details[open]').textContent, /Sessions read/);
  act(p, 'number-cardusd').nextElementSibling.click();
  const days = act(p, 'number-healsdays');
  days.value = '42';
  days.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter' }));
  assert.equal(w.posts.length, 0);
  act(p, 'preset-save').click();
  await settle(); await settle();
  const [post] = w.posts;
  assert.equal(post.body.action, 'preset');
  const args = post.body.args, set = JSON.parse(args[args.indexOf('--set') + 1]);
  assert.equal(set.rules.cardusd, 25);
  assert.equal(set.rules.healsdays, 42);
});

// The Telemetry panel was the only place that mounted the projects and waiting wakes.
test('Rule Drift shows two rules modified in another project after applying its preset', () => {
  const d = full(), r = d.panels.rules.data, w = v2({ query: '?tab=rules&view=presets&repo=sample' });
  const set = { cap: 1, dayusd: 20 };
  r.presets = { presets: [{ id: 'solo', name: 'Solo', version: 1, set }] };
  r.others = { widgetshop: { ...clone(r), repo: 'widgetshop', repos: undefined, others: undefined } };
  Object.assign(r.others.widgetshop.control, { cap: 3, dayusd: 50, preset: { id: 'solo', version: 1, set } });
  deliver(w, d);
  const table = panel(w, 'rules-presets').querySelector('.pre-projects');
  assert.deepEqual(Array.from(table.querySelectorAll('th'), (th) => th.textContent),
    ['Project', 'Preset in Force', 'Rule Drift', 'Change Preset']);
  assert.equal(table.querySelector('tr[data-repo="widgetshop"]').cells[2].textContent, '2 rules modified');
});

test('All projects matrix keeps the pause remedy, landed count and unreadable settings advice', () => {
  const d = full(), projects = d.panels.machine.data.projects, w = v2({ query: '?tab=rules&view=projects' });
  Object.assign(projects[0], { mode: 'pause', state: 'paused', landedToday: 7 });
  projects.push({ ...projects[0], repo: 'second', state: null, mode: null });
  deliver(w, d);
  const [paused, unread] = panel(w, 'machine-all').querySelectorAll('.allp-matrix tbody tr');
  assert.match(paused.textContent, /Paused by you \(Pause sample\). Resume sample to pick again/);
  assert.match(paused.textContent, /Landed today\s*7/);
  assert.match(unread.textContent, /State not read.*could not read its settings.*Run Conveyor's control command/);
});

test('All projects quick amounts edit the draft and only Save posts it', async () => {
  const d = full(), w = v2({ query: '?tab=rules&view=projects' });
  d.panels.machine.data.dayUsd = 100;
  deliver(w, d);
  const p = panel(w, 'machine-all'), field = act(p, 'allp-usd');
  const buttons = [...field.closest('.rules-row').querySelectorAll('button')].filter((b) => b.textContent.startsWith('$'));
  assert.deepEqual(buttons.map((b) => b.textContent), ['$50', '$80', '$120', '$200', '$500']);
  buttons[2].click();
  assert.equal(field.value, '120');
  assert.equal(buttons[2].getAttribute('aria-pressed'), 'true');
  assert.equal(w.posts.length, 0);
  act(p, 'allp-save').click();
  await settle();
  assert.deepEqual(w.posts.map((x) => x.body), [{ action: 'daylimit', usd: 120 }]);
});

test('All projects redraw keeps focus on the second Foreman link outside the matrix', async () => {
  const d = full(), m = d.panels.machine.data;
  m.projects.push({ ...clone(m.projects[0]), repo: 'second' });
  m.foremen.push({ projects: ['second'], group: false, held: false, waiting: [] });
  const w = v2({
    query: '?tab=rules&view=projects',
    before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "local", enrolled: true, unlocked: false }) };',
  });
  deliver(w, d);
  await settle();
  const link = () => panel(w, 'machine-all').querySelector('.foremen a[data-repo="second"]');
  link().focus();
  const update = clone(d);
  update.panels.machine.data.projects[0].rules.dayusd = 20;
  next(w, update);
  assert.ok(w.document.activeElement === link(), 'focus moved away from the second Foreman');
});

test('Headroom warns like the matrix at $18 spent of a $20 limit', () => {
  const d = full(), w = v2({ query: '?tab=rules&view=projects' });
  const project = d.panels.machine.data.projects[0];
  project.rules.dayusd = 20;
  project.todayUsd = 18;
  deliver(w, d);
  const p = panel(w, 'machine-all');
  for (const table of ['.allp-matrix', '.allp-own']) {
    assert.equal(p.querySelector(`${table} progress`).style.accentColor, 'var(--warn)', table);
  }
});

test('All projects keeps the matrix and pending wakes current while a limit is being typed', () => {
  const d = full(), m = d.panels.machine.data, w = v2({ query: '?tab=rules&view=projects&repo=sample' });
  m.dayUsd = 100;
  m.projects[0].rules.dayusd = 20;
  m.projects[0].todayUsd = 10;
  m.projects[0].models.judge = { on: true, model: 'gemini-pro', effort: 'high' };
  m.projects.push({ ...m.projects[0], repo: 'second', todayUsd: 5 });
  m.todayUsd = 15;
  deliver(w, d);
  const p = panel(w, 'machine-all'), field = act(p, 'allp-usd');
  // Machine settings left all the help visible and the matrix lost seat colours and spend context.
  const key = field.closest('.rules-row').querySelector('.rules-key');
  assert.doesNotMatch(key.querySelector('.rules-what').textContent, /At 90%/);
  key.querySelector('summary').click();
  assert.match(key.querySelector('details[open]').textContent, /At 90%/);
  const seats = p.querySelector('.allp-matrix .project-models');
  assert.match(seats.querySelector('.chip.cli-claude').textContent, /opus/);
  assert.match(seats.querySelector('.chip.cli-codex').textContent, /gpt/);
  assert.match(seats.querySelector('.chip.cli-antigravity').textContent, /gemini/);
  const spend = () => p.querySelector('.allp-matrix tbody tr:last-child').cells[2];
  assert.equal(spend().querySelector('progress').position, 0.25);
  assert.equal(spend().querySelector('.chip-warn'), null);
  assert.equal(p.querySelectorAll('.allp-matrix tbody tr').length, 2);
  assert.match(p.querySelector('.allp-matrix').textContent, /claude-opus-5-5/);
  assert.match(p.querySelector('.foremen').textContent, /blocked: #13/);
  field.focus();
  field.value = '130';
  field.dispatchEvent(new w.Event('input'));
  const update = clone(d), machine = update.panels.machine.data;
  machine.projects[1].todayUsd = 10;
  machine.projects[1].todayLeftOut = 2;
  machine.todayUsd += 5;
  machine.foremen[0].waiting = [];
  next(w, update);
  assert.equal(w.document.activeElement, field);
  assert.equal(field.value, '130');
  assert.ok(key.querySelector('details').open);
  assert.equal(spend().querySelector('progress').position, 0.5);
  assert.match(spend().querySelector('.chip-warn').textContent, /2 unpriced/);
  assert.match(p.querySelector('.allp-matrix tbody tr:last-child').textContent, /\$10\.00/);
  assert.equal(p.querySelector('.allp-own tbody tr:last-child .allp-room').textContent, '$10.00');
  assert.equal(p.querySelector('.allp-shares span:last-child').style.width, '50%');
  assert.doesNotMatch(p.querySelector('.foremen').textContent, /blocked: #13/);
});

// A policy or limit change rebuilds the boxes and used to lose the open help and keyboard focus.
test('All projects keeps focus on the same help when a project turns its limit off', () => {
  const d = full(), w = v2({ query: '?tab=rules&view=projects&repo=sample' });
  d.panels.machine.data.projects[0].rules.dayusd = 20;
  deliver(w, d);
  const p = panel(w, 'machine-all'), help = () => p.querySelector('.rules-box:has(.allp-own) summary');
  help().click();
  help().focus();
  const update = clone(d);
  update.panels.machine.data.projects[0].rules.dayusd = 0;
  next(w, update);
  assert.equal(w.document.activeElement, help());
  assert.ok(help().parentElement.open);
  assert.equal(p.querySelector('.allp-matrix progress'), null);
});

test('All projects increment changes the daily limit draft without posting until Save', async () => {
  const d = full(), w = v2({ query: '?tab=rules&view=projects&repo=sample' });
  d.panels.machine.data.dayUsd = 100;
  deliver(w, d);
  const p = panel(w, 'machine-all'), field = act(p, 'allp-usd');
  field.nextElementSibling.click();
  assert.equal(field.value, '110');
  assert.equal(w.posts.length, 0);
  act(p, 'allp-save').click();
  await settle();
  assert.deepEqual(w.posts.map((x) => x.body), [{ action: 'daylimit', usd: 110 }]);
});

test('Factory default v4: retired bugproof, mutwhen and mutmin must not show false changes or offer Put back', () => {
  const d = full(), r = d.panels.rules.data;
  const shipped = JSON.parse(readFileSync(new URL('../../../conveyor/lib/presets.json', import.meta.url), 'utf8')).presets;
  const preset = shipped.find((p) => p.id === 'factory-default');
  const set = clone(preset.set);
  Object.assign(set.rules, { bugproof: false, mutwhen: 'off', mutmin: 70 });
  r.presets = { presets: [{ ...preset, builtin: true }] };
  Object.assign(r.control, clone(set), { preset: { id: preset.id, version: 4, set } });
  const w = v2({ query: '?tab=rules&repo=sample' });
  deliver(w, d);
  const bar = panel(w, 'rules-presets').querySelector('.pre-bar');
  assert.match(bar.textContent, /sample has this preset's rules/);
  assert.equal(bar.querySelector('[data-act="preset-putback"]'), null);
});

// Bug it catches: the answer stood while each snapshot held the record it was answered over, so after
// `conveyor.sh preset undo` put widgetshop's old record back, the row named the undone preset for good.
test('Presets on this machine: a snapshot read after the answer shows the record an undo put back', async () => {
  const d = full(), r = d.panels.rules.data;
  r.presets = { file: 'presets.json', unread: null, skipped: [], here: null, presets: [
    { id: 'solo', name: 'Solo', from: null, version: 1, what: 'One card.', builtin: false, set: { cap: 1 } },
    { id: 'bash', name: 'Bug bash', from: null, version: 1, what: 'Many cards.', builtin: false, set: { cap: 8 } }] };
  r.others = { widgetshop: { ...clone(r), repo: 'widgetshop', repos: undefined, others: undefined } };
  r.others.widgetshop.control.preset = { id: 'solo', version: 1, set: { cap: 1 }, at: '2026-11-09T16:00:00Z' };
  const w = v2({ query: '?tab=rules&repo=sample' });
  deliver(w, d);
  const row = () => panel(w, 'rules-presets').querySelector('.pre-projects tr[data-repo="widgetshop"]');
  const cur = () => row().children[1].textContent;  // the Preset cell
  pick(act(row(), 'preset-to-widgetshop'), 'bash');
  w.reply = record({ cap: 8, preset: { id: 'bash', version: 1, set: { cap: 8 }, at: '2026-11-09T17:00:00Z' } }, T0);
  act(row(), 'preset-change-widgetshop').click();
  await settle(); await settle(); await settle();
  assert.equal(cur(), 'Bug bash', 'widgetshop\'s row does not name the preset the host answered with');
  // Snapshots of the same part, begun at another time (updatedAt: the project's part names no readAt of its own).
  // One begun before the answer (after the first, T0 - 20s) still holds the old record: the answer stands.
  d.updatedAt = iso(T0 - 10000);
  next(w, clone(d)); await settle();
  assert.equal(cur(), 'Bug bash', 'a snapshot read before the answer replaced the answer');
  // The undo put the same old record back; a snapshot begun after the answer shows it.
  d.updatedAt = iso(T0 + 60000);
  next(w, clone(d)); await settle();
  assert.equal(cur(), 'Solo', 'a snapshot read after the answer, with the record the undo put back, still shows the undone preset');
});

// Bug it catches: each key typed in Find a preset worked out the length of every Rules panel again (relength() of all),
// and each one's clip() cleared its cached cut, though only the Presets panel's rows changed. A panel's clip() toggles
// its body's `scrolls` class each time it runs, so each body that toggles it is a panel clipped again.
test('Find a preset: a key typed clips the Presets panel alone', () => {
  const d = full();
  d.panels.rules.data.presets = { file: 'presets.json', unread: null, skipped: [], here: null, presets: [
    { id: 'solo', name: 'Solo', from: null, version: 1, what: 'One card.', builtin: false, set: { cap: 1 } }] };
  const w = v2({ query: '?tab=rules&repo=sample' });
  deliver(w, d);
  const clipped = new Set();
  w.document.querySelectorAll('.panel-body').forEach((body) => {
    const list = body.classList, toggle = list.toggle.bind(list);
    list.toggle = (name, on) => { if (name === 'scrolls') clipped.add(body.id); return toggle(name, on); };
  });
  const find = act(panel(w, 'rules-presets'), 'preset-find');
  find.value = 'so';
  find.dispatchEvent(new w.Event('input'));
  assert.deepEqual([...clipped], ['panel-rules-presets-body']);
});

// Bug it catches (#3766): Projects and Foremen showed Open Foreman links when mode === 'off', did not redraw when
// terminal mode flipped, dropped non-first projects on group Foremen, and opened a new tab instead of switching to the
// in-Board Terminal tab on plain click.
test('Projects and Foremen gate Open Foreman on terminals mode, keep group links, and route plain clicks in-Board', async () => {
  const d = full();
  d.panels.machine.data.repos = ['api', 'web'];
  d.panels.machine.data.projects = [
    { ...d.panels.machine.data.projects[0], repo: 'api' },
    { ...d.panels.machine.data.projects[0], repo: 'web' },
  ];
  d.panels.machine.data.foremen = [
    { projects: ['api', 'web'], group: true, held: false, waiting: [] },
  ];
  const w = v2({
    query: '?tab=overview&view=projects',
    before: 'window.termsReply = { ok: true, status: 200, json: async () => ({ mode: "off", enrolled: false, unlocked: false }) };',
  });
  deliver(w, d);
  await settle();
  await settle();
  const p = () => panel(w, 'machine');
  assert.equal(p().querySelectorAll('a[data-act="open-foreman"]').length, 0, 'links hidden while terminals are off');

  w.termsReply = { ok: true, status: 200, json: async () => ({ mode: 'local', enrolled: true, unlocked: false }) };
  w.dispatchEvent(new w.Event('focus'));
  await settle();
  await settle();
  const apiLink = p().querySelector('.project[data-project="api"] a[data-act="open-foreman"]');
  const webLink = p().querySelector('.project[data-project="web"] a[data-act="open-foreman"]');
  const fmLinks = p().querySelectorAll('.foremen > li[data-projects="api web"] a[data-act="open-foreman"]');
  assert.ok(apiLink && webLink, 'expected Open Foreman links on both projects when terminals are enabled');
  assert.equal(apiLink.textContent, 'Open Foreman');
  assert.equal(apiLink.getAttribute('href'), '/terminal?open=foreman&repo=api');
  assert.equal(webLink.getAttribute('href'), '/terminal?open=foreman&repo=web');
  assert.equal(apiLink.target, '_blank');
  assert.equal(apiLink.rel, 'noopener');
  assert.equal(fmLinks.length, 2, 'group Foreman preserves a link for every project in the group');
  assert.equal(fmLinks[0].getAttribute('href'), '/terminal?open=foreman&repo=api');
  assert.equal(fmLinks[0].textContent, 'Open Foreman (api)');
  assert.equal(fmLinks[0].dataset.projects, 'api web');
  assert.equal(fmLinks[1].getAttribute('href'), '/terminal?open=foreman&repo=web');
  assert.equal(fmLinks[1].textContent, 'Open Foreman (web)');
  assert.equal(fmLinks[1].dataset.projects, 'api web');

  // Shift-click and middle-click keep native new-tab behavior.
  const shiftEv = new w.MouseEvent('click', { bubbles: true, cancelable: true, shiftKey: true });
  apiLink.dispatchEvent(shiftEv);
  assert.equal(shiftEv.defaultPrevented, false, 'Shift-click keeps native new-tab navigation');
  assert.equal(w.document.documentElement.dataset.ctDest, 'telemetry');
  const midEv = new w.MouseEvent('click', { bubbles: true, cancelable: true, button: 1 });
  apiLink.dispatchEvent(midEv);
  assert.equal(midEv.defaultPrevented, false, 'middle-click keeps native new-tab navigation');
  assert.equal(w.document.documentElement.dataset.ctDest, 'telemetry');

  // Plain click switches to the in-Board Terminal tab and forwards allowlisted params into #term-frame.
  const plainEv = new w.MouseEvent('click', { bubbles: true, cancelable: true });
  fmLinks[1].dispatchEvent(plainEv);
  assert.equal(plainEv.defaultPrevented, true, 'plain click opens in-Board Terminal tab');
  assert.equal(w.document.documentElement.dataset.ctDest, 'terminal');
  const frame = w.document.getElementById('term-frame');
  assert.ok(frame, 'mounts #term-frame');
  assert.equal(frame.getAttribute('src'), '/terminal?open=foreman&repo=web');

  // Flipping back to mode=off redraws machine and hides Foreman links again.
  w.termsReply = { ok: true, status: 200, json: async () => ({ mode: 'off', enrolled: false, unlocked: false }) };
  w.dispatchEvent(new w.Event('focus'));
  await settle();
  await settle();
  assert.equal(p().querySelectorAll('a[data-act="open-foreman"]').length, 0, 'links hide again when mode flips to off');
});

// Self-heals entry h71d21e472ce6. Bug it catches: apSpend() (panels/machine.js) passed d.todayUsd instead of
// d.todayExact to meterOver(), so with $450 exact and $1 estimated ($451 total), saving a new limit of $501 (pause
// mark $450.90) kept the warning colour on .allp-meter though the engine counts the exact $450 alone.
test('All projects daily limit: after Save, the bar colour uses todayExact rather than todayUsd', async () => {
  const d = full();
  d.panels.machine.data = { ...d.panels.machine.data, state: 'paused by all-projects daily limit',
    dayUsd: 500, todayUsd: 451, todayEstimate: 1, todayExact: 450 };
  const w = v2({ query: '?tab=rules&repo=sample' });
  deliver(w, d);
  const meter = () => panel(w, 'machine-all').querySelector('.allp-meter');
  assert.equal(meter().classList.contains('over'), true, 'paused snapshot before Save must show warning colour');
  const field = act(panel(w, 'machine-all'), 'allp-usd');
  field.value = '501';
  field.dispatchEvent(new w.Event('input'));
  act(panel(w, 'machine-all'), 'allp-save').click();
  await settle(); await settle(); await settle();
  assert.equal(meter().classList.contains('over'), false, 'after Save to $501 (pause at $450.90), $450 exact must drop .over even with $1 estimated');
});

// Self-heals entries h0b7f07ff7ebe/haee81b155d0a, hc668b268dcf1.
// Bug it catches: Presets kept separate descriptions for cap, push and split instead of reading ROWCOPY (the ROWCOPY
// check below fails without that fix). The drift-mark loop checks that wiring ROWS from shared ROWKEYS_EXTRA keeps
// preset drift marks on Lanes and the three review rows.
test('Presets marks Lanes and review rows for drift via ROWKEYS_EXTRA and reads ROWCOPY for cap, push and split', async () => {
  const d = full(), r = d.panels.rules.data;
  r.control.lanes = [['issue'], ['test']];
  r.control.laneLend = false;
  r.control.rules = { ...r.control.rules, reviewsmax: 5, reviewsmin: 2, minorstop: false };
  r.control.preset = { id: 'solo', version: 1, set: { lanes: [['issue']], laneLend: true, rules: { reviewsmax: 3, reviewsmin: 1, minorstop: true } }, at: '2026-11-09T16:00:00Z' };
  r.presets = { file: 'presets.json', unread: null, skipped: [], here: null, presets: [] };
  const w = v2({ query: '?tab=rules&repo=sample' });
  deliver(w, d);
  // Shared ROWKEYS_EXTRA: drift marks appear on Lanes and the three review rows in the Rules panel.
  for (const rowKey of ['lanes', 'reviewsmax', 'reviewsmin', 'minorstop']) {
    const rr = panel(w, 'rules').querySelector(`.rules-row[data-rule="${rowKey}"]`);
    assert.equal(rr && rr.dataset.drift, 'true', `${rowKey} row lost its preset drift mark`);
  }
  // Shared ROWCOPY: editor descriptions for cap, push and split match the Rules rows.
  act(panel(w, 'rules-presets'), 'preset-new').click();
  await settle();
  for (const k of ['cap', 'push', 'split']) {
    const rWhat = panel(w, 'rules').querySelector(`.rules-row[data-rule="${k}"] .rules-what`).textContent;
    const eWhat = panel(w, 'rules-presets').querySelector(`.pre-detail .rules-row[data-rule="${k}"] .rules-what`).textContent;
    assert.equal(eWhat, rWhat, `${k} description in Presets editor diverged from Rules ROWCOPY`);
  }
});

// Shared fixture for Presets on this machine with sample + widgetshop (Solo, Bug bash, Tight).
function twoPresets() {
  const d = full(), r = d.panels.rules.data;
  r.repos = ['sample', 'widgetshop'];
  r.presets = { file: 'presets.json', unread: null, skipped: [], here: null, presets: [
    { id: 'solo', name: 'Solo', from: null, version: 1, what: 'One card.', builtin: false, set: { cap: 1 } },
    { id: 'bash', name: 'Bug bash', from: null, version: 1, what: 'Many cards.', builtin: false, set: { cap: 8 } },
    { id: 'tight', name: 'Tight', from: null, version: 1, what: 'Two cards.', builtin: false, set: { cap: 2 } }] };
  r.others = { widgetshop: { ...clone(r), repo: 'widgetshop', repos: undefined, others: undefined } };
  r.others.widgetshop.control.preset = { id: 'solo', version: 1, set: { cap: 1 }, at: '2026-11-09T16:00:00Z' };
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  d.panels.machine.data.projects.push({ ...clone(d.panels.machine.data.projects[0]), repo: 'widgetshop' });
  return d;
}

test('Preset export timeout reports a failed read without warning about a possible change', async () => {
  const w = v2({ query: '?tab=rules&repo=sample' });
  deliver(w, twoPresets());
  const presets = panel(w, 'rules-presets');
  act(presets, 'preset-pick-solo').click();
  w.replies = { control: new Promise(() => {}) };
  act(presets, 'preset-export-solo').click();
  advance(w, 110000);
  await settle();
  assert.equal(presets.querySelector('.af-sum[role="status"]').textContent, 'Cannot read the answer from the host.');
  assert.equal(presets.querySelector('.rules-note').textContent, '', 'legacy note stays empty');
});

// Bug it catches (ha4ea5ea27946): heardOver dropped the confirmed preset when an older snapshot read before the answer
// differed from x.over (e.g. a CLI `control cap 2` read before Change preset applied Bug bash).
test('Presets on this machine: an older snapshot with a CLI cap change predating Change preset keeps Bug bash', async () => {
  const d = twoPresets(), w = v2({ query: '?tab=rules&repo=sample' });
  deliver(w, d);
  const row = () => panel(w, 'rules-presets').querySelector('.pre-projects tr[data-repo="widgetshop"]');
  const cur = () => row().children[1].textContent;
  pick(act(row(), 'preset-to-widgetshop'), 'bash');
  w.reply = record({ cap: 8, preset: { id: 'bash', version: 1, set: { cap: 8 }, at: '2026-11-09T17:00:00Z' } }, T0);
  act(row(), 'preset-change-widgetshop').click();
  await settle(); await settle(); await settle();
  assert.equal(cur(), 'Bug bash');
  // Snapshot read BEFORE the Change preset reply (T0 - 10s), carrying an earlier CLI cap=2 while still Solo.
  const older = clone(d);
  older.updatedAt = iso(T0 - 10000);
  older.panels.rules.data.others.widgetshop.control.cap = 2;
  next(w, older); await settle();
  assert.equal(cur(), 'Bug bash', 'older snapshot with cap=2 predating the answer reverted Bug bash to Solo');
});

// Bug it catches (h63c0d394f3c3): applying two presets in a row before the first snapshot arrives caused the in-flight
// snapshot of the first apply (read before the second reply) to differ from x.over and revert the second preset.
test('Presets on this machine: an in-flight snapshot of an earlier preset apply does not revert a second preset apply', async () => {
  const d = twoPresets(), w = v2({ query: '?tab=rules&repo=sample' });
  deliver(w, d);
  const row = () => panel(w, 'rules-presets').querySelector('.pre-projects tr[data-repo="widgetshop"]');
  const cur = () => row().children[1].textContent;
  const bashRec = { cap: 8, preset: { id: 'bash', version: 1, set: { cap: 8 }, at: '2026-11-09T17:00:00Z' } };
  const tightRec = { cap: 2, preset: { id: 'tight', version: 1, set: { cap: 2 }, at: '2026-11-09T17:01:00Z' } };
  pick(act(row(), 'preset-to-widgetshop'), 'bash');
  w.reply = record(bashRec, T0);
  act(row(), 'preset-change-widgetshop').click();
  await settle(); await settle(); await settle();
  assert.equal(cur(), 'Bug bash');
  pick(act(row(), 'preset-to-widgetshop'), 'tight');
  w.reply = record(tightRec, T0 + 5000);
  act(row(), 'preset-change-widgetshop').click();
  await settle(); await settle(); await settle();
  assert.equal(cur(), 'Tight');
  // Snapshot of the first apply (Bug bash), read at T0 + 2s (before Tight's reply at T0 + 5s).
  const firstSnap = clone(d);
  firstSnap.updatedAt = iso(T0 + 2000);
  Object.assign(firstSnap.panels.rules.data.others.widgetshop.control, bashRec);
  next(w, firstSnap); await settle();
  assert.equal(cur(), 'Tight', 'in-flight snapshot of the first apply reverted the newer second preset');
});

// Bugs it catches (hb0461b50a62e, h8cbb66d89966): applying Bug bash to a project not yet opened in this tab left
// S.kept without an entry for it, so selecting that project in Show before its next snapshot reverted both its Preset
// cell and Preset in use to Solo.
test('Presets on this machine: switching to a never-opened project after Change preset keeps the confirmed preset', async () => {
  const d = twoPresets(), w = v2({ query: '?tab=rules&repo=sample' });
  deliver(w, d);
  const row = (r = 'widgetshop') => panel(w, 'rules-presets').querySelector(`.pre-projects tr[data-repo="${r}"]`);
  const cur = (r = 'widgetshop') => row(r).children[1].textContent;
  const inUse = () => panel(w, 'rules-presets').querySelector('.pre-bar .chip').textContent;
  pick(act(row(), 'preset-to-widgetshop'), 'bash');
  w.reply = record({ cap: 8, preset: { id: 'bash', version: 1, set: { cap: 8 }, at: '2026-11-09T17:00:00Z' } }, T0);
  act(row(), 'preset-change-widgetshop').click();
  await settle(); await settle(); await settle();
  assert.equal(cur(), 'Bug bash');
  // Select widgetshop in Show before its next snapshot arrives.
  showAt(w, 'widgetshop');
  await settle();
  assert.equal(cur('widgetshop'), 'Bug bash', 'widgetshop Preset cell reverted to Solo after switching to widgetshop');
  assert.equal(inUse(), 'Bug bash', 'Preset in use reverted to Solo after switching to widgetshop');
  // A snapshot read after the answer replaces it (e.g. CLI preset undo restored Solo).
  const after = clone(d);
  after.updatedAt = iso(T0 + 60000);
  next(w, after); await settle();
  assert.equal(cur('widgetshop'), 'Solo');
  assert.equal(inUse(), 'Solo');
});

// Self-heals entry h60af7ac2b48b. Bug it catches: saving or deleting a preset redrew the Presets panel locally without
// updating its header count (putCount()), so the panel header stayed at the old count until the next snapshot.
test('Presets panel header count updates immediately after saving and deleting a preset', async () => {
  const d = full();
  d.panels.rules.data.presets = { file: 'presets.json', unread: null, skipped: [], here: null, presets: [
    { id: 'solo', name: 'Solo', from: null, version: 1, what: 'One card.', builtin: false, set: { cap: 1 } }] };
  const w = v2({ query: '?tab=rules&view=presets&repo=sample' });
  deliver(w, d);
  const count = () => w.document.querySelector('#page-title + .panel-count').textContent;
  assert.equal(count(), '1', 'initial header count matches the 1 preset');
  act(panel(w, 'rules-presets'), 'preset-new').click();
  const name = act(panel(w, 'rules-presets'), 'preset-name');
  name.value = 'Fast';
  name.dispatchEvent(new w.Event('input'));
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ id: 'fast', name: 'Fast', from: null, version: 1, what: '', builtin: false, set: { cap: 2 } })) };
  act(panel(w, 'rules-presets'), 'preset-save').click();
  await settle(); await settle(); await settle();
  assert.equal(count(), '2', 'header count must update to 2 immediately after saving a new preset');
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('deleted') };
  act(panel(w, 'rules-presets'), 'preset-delete-card-fast').click();
  act(panel(w, 'rules-presets'), 'preset-delete-card-fast').click();
  await settle(); await settle(); await settle();
  assert.equal(count(), '1', 'header count must update back to 1 immediately after deleting a preset');
});

// Bug it catches: All projects Save and Update Check now lacked ACT_FEEDBACK progress/result states or kept legacy "Working…".
test('All projects Save and Update Check now show ACT_FEEDBACK states and no legacy Working… text', async () => {
  const d = full();
  d.panels.machine.data.dayUsd = 100;
  d.panels.machine.data.conveyorUpdate = {
    mode: 'auto', channel: 'releases', when: 'idle', checkMinutes: 30, windowUtc: '03:00-05:00',
    policy: { mode: 'auto', channel: 'releases', when: 'idle', checkMinutes: 30, windowUtc: '03:00-05:00' },
    running: { version: 'v1.0.0', commit: 'a'.repeat(40) },
  };
  const w = v2({ query: '?tab=rules&view=projects&repo=sample' });
  w.DASH_APP.update = {
    isAdmin: () => true,
    postUpdate: (_p, _b, _m, opts) => new Promise((res) => {
      w._resolveUpd = (r) => { opts?.onResult?.(r); res(r.ok); };
    }),
  };
  deliver(w, d);
  const p = () => panel(w, 'machine-all');
  const field = act(p(), 'allp-usd');
  field.value = '150';
  field.dispatchEvent(new w.Event('input'));
  let answerSave;
  w.reply = new Promise((r) => { answerSave = r; });
  act(p(), 'allp-save').click();
  await settle();
  const saveBtn = () => act(p(), 'allp-save');
  assert.ok(saveBtn().classList.contains('is-run'), 'Save shows running state');
  assert.match(saveBtn().textContent, /Saving/);
  answerSave({ ok: true, status: 200, text: () => Promise.resolve('ok') });
  await settle(); await settle();
  assert.ok(saveBtn().classList.contains('is-ok'), 'Save shows green ok state');
  assert.match(saveBtn().textContent, /Saved/);
  assert.match(p().querySelector('.allp-ctl .board-note').textContent, /Saved:.*\$150/, 'host fact stays in note');

  const chkBtn = () => act(p(), 'upd-check');
  chkBtn().click();
  await settle();
  assert.ok(chkBtn().classList.contains('is-run'), 'Check now shows running state');
  assert.match(chkBtn().textContent, /Checking/);
  assert.doesNotMatch(chkBtn().textContent, /Working…/, 'legacy Working… is removed');
  w._resolveUpd({ ok: false, lost: false, error: 'Not done: update check failed' });
  await settle(); await settle();
  assert.equal(chkBtn().textContent, 'Try again');
  assert.match(p().querySelector('.af-why[role="alert"]').textContent, /update check failed/);
});

// Bug it catches: Presets Export called ask() directly without ACT_FEEDBACK, so the button showed no progress/result.
test('Presets Export button shows Exporting/Exported via ACT_FEEDBACK and keeps fact note', async () => {
  const d = full();
  d.panels.rules.data.presets = { file: 'presets.json', unread: null, skipped: [], here: null, presets: [] };
  const w = v2({ query: '?tab=rules&view=presets&repo=sample' });
  deliver(w, d);
  let answer;
  w.reply = new Promise((r) => { answer = r; });
  const expBtn = () => act(panel(w, 'rules-presets'), 'preset-export-rules');
  expBtn().click();
  await settle();
  assert.ok(expBtn().classList.contains('is-run'), 'Export shows running state');
  assert.match(expBtn().textContent, /Exporting/);
  answer({ ok: true, status: 200, text: () => Promise.resolve('{"name":"test"}') });
  await settle(); await settle();
  assert.ok(expBtn().classList.contains('is-ok'), 'Export shows ok state');
  assert.match(expBtn().textContent, /Exported/);
  assert.match(panel(w, 'rules-presets').querySelector('.rules-note').textContent, /Exported the current rules/);
});

// Bug it catches (E1a): All-projects update switches did not show their new value immediately while api/update/policy
// was pending or failed to revert on refusal.
test('All projects update mode switch shows new value while pending and reverts on refusal', async () => {
  const d = full();
  d.panels.machine.data.conveyorUpdate = {
    mode: 'auto', channel: 'releases', when: 'idle', checkMinutes: 30, windowUtc: '03:00-05:00',
    policy: { mode: 'auto', channel: 'releases', when: 'idle', checkMinutes: 30, windowUtc: '03:00-05:00' },
    running: { version: 'v1.0.0', commit: 'a'.repeat(40) },
  };
  const w = v2({ query: '?tab=rules&view=projects&repo=sample' });
  w.DASH_APP.update = {
    isAdmin: () => true,
    postUpdate: (_p, _b, _m, opts) => new Promise((res) => {
      w._resolveUpd = (r) => { opts?.onResult?.(r); res(r.ok); };
    }),
  };
  deliver(w, d);
  const p = () => panel(w, 'machine-all');
  const modeBtn = (val) => p().querySelector(`[data-act="upd-mode"][data-val="${val}"]`);
  modeBtn('notify').click();
  await settle();
  assert.equal(modeBtn('notify').getAttribute('aria-pressed'), 'true', 'Notify only pressed immediately while pending');
  assert.equal(modeBtn('auto').getAttribute('aria-pressed'), 'false', 'Auto-update unpressed while pending');
  assert.ok(p().querySelector('.rules-seg[aria-label="Conveyor update mode"] + .af-ctl-state .af-ring'), 'ring beside switch');
  w._resolveUpd({ ok: false, lost: false, error: 'Not done: policy refused' });
  await settle(); await settle();
  assert.equal(modeBtn('auto').getAttribute('aria-pressed'), 'true', 'Auto-update returns on refusal');
  assert.match(p().querySelector('.rules-seg[aria-label="Conveyor update mode"] + .af-why[role="alert"]').textContent, /policy refused/);
});

// Bug it catches (E2): clicking Try again on All projects daily limit Save fired both addEventListener and onclick,
// sending two duplicate POST /machine requests for one click.
test('All projects daily limit Try again sends one POST /machine request', async () => {
  const d = full();
  d.panels.machine.data.dayUsd = 100;
  const w = v2({ query: '?tab=rules&view=projects&repo=sample' });
  deliver(w, d);
  const p = () => panel(w, 'machine-all');
  const field = act(p(), 'allp-usd');
  field.value = '150';
  field.dispatchEvent(new w.Event('input'));
  const saves = () => w.posts.filter((x) => x.body?.action === 'daylimit').length;
  w.reply = { ok: false, status: 400, text: () => Promise.resolve('limit rejected') };
  act(p(), 'allp-save').click();
  await settle(); await settle();
  assert.equal(saves(), 1);
  assert.equal(act(p(), 'allp-save').textContent, 'Try again');
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('ok') };
  act(p(), 'allp-save').click();
  await settle(); await settle();
  assert.equal(saves(), 2, 'Try again must send exactly one additional POST /machine');
});

// Bug it catches (E5): Change preset for another project and Also apply to dropped ACT_FEEDBACK when repo !== S.d.repo.
test('Presets Change preset for another project and Also apply to show ACT_FEEDBACK', async () => {
  const d = twoPresets(), w = v2({ query: '?tab=rules&view=presets&repo=sample' });
  deliver(w, d);
  const p = () => panel(w, 'rules-presets');
  const otherRow = () => p().querySelector('.pre-projects tr[data-repo="widgetshop"]');
  let answer;
  w.reply = new Promise((r) => { answer = r; });
  act(otherRow(), 'preset-change-widgetshop').click();
  await settle();
  assert.ok(act(otherRow(), 'preset-change-widgetshop').classList.contains('is-run'), 'other project Change preset shows running');
  assert.match(act(otherRow(), 'preset-change-widgetshop').textContent, /Applying/);
  answer({ ok: false, status: 400, text: () => Promise.resolve('other refused') });
  await settle(); await settle();
  assert.equal(act(otherRow(), 'preset-change-widgetshop').textContent, 'Try again');
  assert.match(otherRow().querySelector('.af-why[role="alert"]').textContent, /other refused/);

  // Also apply to on Apply shows progress and refusal when the other repo fails.
  act(p(), 'preset-pick-bash').click();
  act(p(), 'preset-also').click();
  w.reply = new Promise((r) => { answer = r; });
  act(p(), 'preset-apply').click();
  await settle();
  assert.ok(act(p(), 'preset-apply').classList.contains('is-run'), 'Apply shows running while writing other repo');
  answer({ ok: false, status: 400, text: () => Promise.resolve('also refused') });
  await settle(); await settle();
  assert.equal(act(p(), 'preset-apply').textContent, 'Try again');
  assert.match(p().querySelector('.pre-acts .af-why[role="alert"]').textContent, /also refused/);
});

// Bug it catches (E9): after a Presets redraw, Export these rules passed a detached button ref to fbDirect, so
// ACT_FEEDBACK treated the visible button as out of view and popped a floating toast.
test('Presets Export these rules after a redraw targets the live button without a floating toast', async () => {
  const d = full();
  d.panels.rules.data.presets = { file: 'presets.json', unread: null, skipped: [], here: null, presets: [
    { id: 'solo', name: 'Solo', from: null, version: 1, what: 'One card.', builtin: true, set: { cap: 1 } }] };
  const w = v2({ query: '?tab=rules&view=presets&repo=sample' });
  deliver(w, d);
  // Picking a preset redraws via placed()/carry(), detaching the closed-over expCur node.
  act(panel(w, 'rules-presets'), 'preset-pick-solo').click();
  await settle();
  let answer;
  w.reply = new Promise((r) => { answer = r; });
  const expBtn = () => act(panel(w, 'rules-presets'), 'preset-export-rules');
  expBtn().click();
  await settle();
  assert.ok(expBtn().classList.contains('is-run'), 'live Export these rules button shows running state');
  assert.equal(w.document.querySelector('.af-toast'), null, 'no out-of-view toast for visible button');
  answer({ ok: true, status: 200, text: () => Promise.resolve('{"name":"test"}') });
  await settle(); await settle();
  assert.ok(expBtn().classList.contains('is-ok'));
});

// Bug it catches (E10): clicking Try again on a refused guarded Delete button re-armed silently instead of retrying
// on the first click.
test('Presets refused guarded Delete retries on the first Try again click', async () => {
  const d = full();
  d.panels.rules.data.presets = { file: 'presets.json', unread: null, skipped: [], here: null, presets: [
    { id: 'mine', name: 'Mine', from: null, version: 1, what: 'Custom.', builtin: false, set: { cap: 2 } }] };
  const w = v2({ query: '?tab=rules&view=presets&repo=sample' });
  deliver(w, d);
  const p = () => panel(w, 'rules-presets');
  const deletes = () => w.posts.filter((x) => x.body?.action === 'preset' && x.body?.args?.[0] === 'delete').length;
  w.reply = { ok: false, status: 400, text: () => Promise.resolve('delete blocked') };
  act(p(), 'preset-delete-card-mine').click(); // arm
  act(p(), 'preset-delete-card-mine').click(); // send
  await settle(); await settle();
  assert.equal(deletes(), 1);
  assert.equal(act(p(), 'preset-delete-card-mine').textContent, 'Try again');
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('deleted') };
  act(p(), 'preset-delete-card-mine').click(); // single Try again click
  await settle(); await settle();
  assert.equal(deletes(), 2, 'single Try again click must send delete immediately without re-arming');
});

// Bug it catches (F7): clearing inline ACT_FEEDBACK state after the 2.5 s ok timer detached the focused button inside
// .rules-seg, resetting document.activeElement to document.body before redraw could restore focus.
test('All projects Conveyor update mode keeps focus on Notify only when ok timer clears feedback', async () => {
  const d = full();
  d.panels.machine.data.conveyorUpdate = {
    policy: { mode: 'auto', channel: 'releases', when: 'idle', checkMinutes: 60 },
  };
  const w = v2({ query: '?tab=rules&view=projects&repo=sample' });
  const timers = [];
  const origSetTimeout = w.setTimeout.bind(w);
  w.setTimeout = (fn, ms, ...rest) => {
    if (ms === 2500) { timers.push(fn); return timers.length; }
    return origSetTimeout(fn, ms, ...rest);
  };
  w.DASH_APP.update = {
    isAdmin: () => true,
    postUpdate: (_p, _b, _m, opts) => new Promise((res) => {
      w._resolveUpd = (r) => { opts?.onResult?.(r); res(r.ok); };
    }),
  };
  deliver(w, d);
  const p = () => panel(w, 'machine-all');
  const notifyBtn = () => p().querySelector('[data-act="upd-mode"][data-val="notify"]');
  notifyBtn().click();
  await settle();
  w._resolveUpd({ ok: true, lost: false });
  await settle(); await settle();
  notifyBtn().focus();
  assert.equal(w.document.activeElement, notifyBtn(), 'Notify only focused after save');
  assert.ok(timers.length > 0, '2.5 s ok timer scheduled');
  for (const fn of timers.splice(0)) fn();
  await settle();
  assert.equal(w.document.activeElement, notifyBtn(), 'Notify only keeps focus after ok timer clears feedback');
});
