// SPDX-License-Identifier: Apache-2.0
// The Rules tab's views (#2538, slice 1: parts/rules-studio.js): a bar above the panels with five view buttons, each
// with a live count, a search of every rule and the preset in force; ?view= and ?rule= pick the view, #grid's
// data-rules-view names it, and the project choice (All projects) hides the bar. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, deliver, next, settle, full, act, rulesP, panel, clone, cssRule, cssBlock, cssVars, cssAt, cases, iso, T0, pickProject, contrast, STORE } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const grid = (w) => w.document.getElementById('grid');
const bar = (w) => w.document.getElementById('rules-subnav');
const barShown = (w) => !!bar(w) && !bar(w).hidden;
const view = (w) => grid(w).dataset.rulesView;
const viewBtn = (w, k) => act(bar(w), `rules-view-${k}`);
const badge = (w, k) => { const c = viewBtn(w, k).querySelector('.panel-count'); return c ? c.textContent : null; };
const address = (w, k) => new URL(w.location.href).searchParams.get(k);
const shownPanels = (w) => Array.from(grid(w).querySelectorAll(':scope > .panel[data-tab="rules"]:not([data-view-off])'), (p) => p.id);
const frames = (w) => { while (w.frames.length) w.frames.shift()(); };
const shownRules = (w) => Array.from(rulesP(w).querySelectorAll('.rules-row')).filter((r) => !r.closest('[hidden]')).map((r) => r.dataset.rule);
// A preset in force that two rows of the Rules panel differ from (Cards at once and the Test step), two presets listed,
// one model run with no price, and two projects.
function studio(now = T0) {
  const d = full(now), r = d.panels.rules.data;
  const SOLO = { id: 'solo', name: 'Solo', from: null, version: 1, what: 'One card at a time.', builtin: true, set: { cap: 1, rules: { teststep: 'solo' } } };
  const TEAM = { id: 'team', name: 'Team', from: null, version: 1, what: 'Three cards.', builtin: true, set: { cap: 3 } };
  r.control = { ...r.control, cap: 3, rules: { ...r.control.rules, teststep: 'on' }, preset: { id: 'solo', version: 1, at: iso(T0), set: SOLO.set, was: null } };
  r.presets = { file: 'presets.json', unread: null, presets: [SOLO, TEAM], skipped: [], here: null };
  r.repos = ['sample'];
  r.prices = { builtIn: [], overrides: {}, names: {}, seen: [{ model: 'claude-sonnet-4.6', sessions: 3, routes: [], as: null }] };
  return d;
}

// Bugs: a view button that showed another view or none, a view not kept in ?view= (a reload lost it), a count that is
// not the panel's own figure (the Rules count must equal Modified from preset's, the Presets count the presets listed),
// Projects left collapsed, or the bar drawn after the panels. The CSS rules are read as text: jsdom lays out no page,
// so it cannot show which panel display: none hides.
test('Rules views: each button shows its view in #grid[data-rules-view] and ?view=, with its live count; Projects opens Projects and Foremen', () => {
  const w = boot({ tab: 'rules' });
  deliver(w, studio());
  assert.ok(bar(w), 'the bar is drawn');
  assert.ok(bar(w).compareDocumentPosition(grid(w)) & w.Node.DOCUMENT_POSITION_FOLLOWING, 'the bar is above #grid');
  assert.equal(bar(w).hidden, false);
  assert.deepEqual(Array.from(bar(w).querySelectorAll('.rules-subnav-views button'), (b) => b.dataset.act),
    ['rules-view-rules', 'rules-view-lanes', 'rules-view-presets', 'rules-view-setup', 'rules-view-prices', 'rules-view-projects']);
  assert.equal(view(w), 'rules', 'a set-up project opens on Rules');
  assert.equal(address(w, 'view'), null, 'the default is not written to the address');
  const modified = /\((\d+)\)/.exec(act(rulesP(w), 'rules-modified').textContent)[1];
  assert.deepEqual([badge(w, 'rules'), modified], ['2', '2'], 'Rules counts the rows Modified from preset counts');
  assert.equal(badge(w, 'presets'), '2');
  assert.equal(badge(w, 'setup'), null, 'no rule to review: no count');
  assert.equal(badge(w, 'projects'), '1');
  assert.deepEqual([badge(w, 'prices'), panel(w, 'rules-prices').querySelectorAll('.rules-unpriced').length], ['1', 1], 'Model prices counts the models it lists with no price');
  assert.equal(bar(w).querySelector('.rules-subnav-side .chip').textContent, 'Preset: Solo');
  // The rule that hides a panel the view leaves out is read as text: jsdom lays out no page.
  assert.equal(cssRule('#grid[data-rules-view] > .panel[data-view-off]').display, 'none', 'a panel left out does not show');
  assert.equal(cssRule('#onboard:has(~ #grid[data-rules-view]:not([data-rules-view="setup"]))').display, 'none', 'the setup box shows only in setup');
  assert.equal(panel(w, 'machine').dataset.collapsed, 'true', 'Projects and Foremen starts collapsed');
  for (const [k, id] of [['presets', 'rules-presets'], ['prices', 'rules-prices'], ['setup', null], ['projects', 'machine'], ['rules', 'rules']]) {
    viewBtn(w, k).click();
    assert.equal(view(w), k, `${k}: #grid names it`);
    assert.equal(address(w, 'view'), k, `${k}: the address keeps it`);
    assert.deepEqual(Array.from(bar(w).querySelectorAll('[aria-pressed="true"]'), (b) => b.dataset.act), [`rules-view-${k}`]);
    // Bug it catches: All projects, the machine's own settings, pinned above each view pushed one project's rules below
    // the fold; it shows above Projects only.
    assert.deepEqual(shownPanels(w), (k === 'projects' ? ['panel-machine-all'] : []).concat(id ? [`panel-${id}`] : []), `${k}: only its panel is left in, and All projects in Projects`);
    // full()'s record has no onboarded key (an older engine): a line, not the Setup complete card.
    if (k === 'setup') assert.equal(bar(w).querySelector('.rules-subnav-note').textContent, 'This project\'s engine keeps no setup. Set its rules in the Rules view.');
    if (k === 'projects') assert.equal(panel(w, 'machine').dataset.collapsed, 'false', 'the Projects view opens it');
  }
  viewBtn(w, 'projects').click();
  assert.equal(view(w), 'projects');
  // Live: a snapshot with another preset list redraws the counts.
  const d = studio(T0 + 20000);
  d.panels.rules.data.presets.presets.pop();
  next(w, d);
  assert.equal(badge(w, 'presets'), '1');
  assert.equal(view(w), 'projects', 'a refresh keeps the view');
});

// Bug: the badges and the preset pill kept the snapshot's figures after a change made here, until the next snapshot:
// a Test step set to the preset's Solo leaves one rule that differs, and the Rules count must say 1 at once.
test('Rules views: a change made on the Board redraws the counts at once', () => {
  const w = boot({ tab: 'rules' });
  deliver(w, studio());
  assert.equal(badge(w, 'rules'), '2');
  act(rulesP(w), 'teststep-solo').click();
  assert.equal(badge(w, 'rules'), '1', 'the Rules count follows the change, before any snapshot');
});

// Bug: the panels a view hides still took rows in the grid, so Model prices started below the empty rows of the
// panels above it. All projects shows in Projects only, so the view's panel starts on the first row.
test('Rules views: the layout places only the view\'s panel: Model prices starts on the first row', () => {
  const w = boot({ query: '?tab=rules&view=prices' });
  deliver(w, studio());
  frames(w);
  assert.equal(panel(w, 'rules-prices').dataset.row, '0', `Model prices is first, not below hidden panels: ${panel(w, 'rules-prices').style.gridRow}`);
  viewBtn(w, 'rules').click();
  frames(w);
  assert.equal(rulesP(w).dataset.row, '0', 'a view picked is laid out again, its panel first');
});

// Bug: a link or a reload with ?view= or ?rule= opened another view: ?rule= must open Rules at the rule's group, over a
// ?view= for another view; a ?view= the Board does not know falls back to the default.
test('Rules views: ?view=prices opens Model prices; ?rule=lanes opens Rules at Belt & lanes; an unknown ?view= opens Rules', () => {
  const w = boot({ query: '?tab=rules&view=prices' });
  deliver(w, studio());
  assert.equal(view(w), 'prices');
  assert.equal(viewBtn(w, 'prices').getAttribute('aria-pressed'), 'true');
  const r = boot({ query: '?tab=rules&view=presets&rule=lanes' });
  deliver(r, studio());
  assert.equal(view(r), 'rules');
  assert.equal(address(r, 'view'), 'rules');
  assert.equal(rulesP(r).querySelector('.rules-row[data-rule="lanes"]').closest('.rules-set').hidden, false, 'the group of Lanes shows');
  const u = boot({ query: '?tab=rules&view=everything' });
  deliver(u, studio());
  assert.equal(view(u), 'rules');
});

// Bug: a Projects address left Projects and Foremen collapsed (only the button opened it).
test('Rules views: ?view=projects opens Projects and Foremen', () => {
  const w = boot({ query: '?tab=rules&view=projects' });
  deliver(w, studio());
  assert.equal(view(w), 'projects');
  assert.equal(panel(w, 'machine').dataset.collapsed, 'false');
});

// Bug: with the Rules panel collapsed, a rule link picked the Rules view and left the panel shut, so the rule's group
// did not show.
test('Rules views: ?rule=lanes opens a collapsed Rules panel at Belt & lanes', () => {
  const w = boot({ query: '?tab=rules&view=presets&rule=lanes' });
  rulesP(w).querySelector('.tool.collapse').click();
  assert.equal(rulesP(w).dataset.collapsed, 'true', 'Rules starts collapsed');
  deliver(w, studio());
  assert.equal(view(w), 'rules');
  assert.equal(rulesP(w).dataset.collapsed, 'false', 'the rule link opens Rules');
  const lanes = rulesP(w).querySelector('.rules-row[data-rule="lanes"]');
  assert.ok(lanes, 'Rules is drawn');
  assert.equal(lanes.closest('.rules-set').hidden, false, 'the group of Lanes shows');
});

// Bug: with every Rules data panel collapsed none had drawn, so no panel's ctx could expand Rules: the rule link picked
// the Rules view and left it shut. Kept collapsed in the stored layout, as a reload finds it.
const DATA_FOLDED = { [STORE]: JSON.stringify({ tabs: { rules: { collapsed: ['rules-presets', 'rules', 'rules-prices', 'machine'] } } }) };
test('Rules views: ?rule=lanes opens Rules when Presets, Rules and Model prices all start collapsed', () => {
  const w = boot({ query: '?tab=rules&view=presets&rule=lanes', store: DATA_FOLDED });
  assert.equal(rulesP(w).dataset.collapsed, 'true', 'Rules starts collapsed');
  deliver(w, studio());
  assert.equal(view(w), 'rules');
  assert.equal(rulesP(w).dataset.collapsed, 'false', 'the rule link opens Rules');
  assert.equal(rulesP(w).querySelector('.rules-row[data-rule="lanes"]').closest('.rules-set').hidden, false, 'the group of Lanes shows');
});

// Bug: the same layout left Projects and Foremen shut on a ?view=projects reload.
test('Rules views: ?view=projects opens Projects and Foremen when the Rules data panels all start collapsed', () => {
  const w = boot({ query: '?tab=rules&view=projects', store: DATA_FOLDED });
  deliver(w, studio());
  assert.equal(view(w), 'projects');
  assert.equal(panel(w, 'machine').dataset.collapsed, 'false', 'the Projects view opens it');
});

// Bug: ?view=setup on a project set up before, with new rules to review, showed an empty view: the setup opened only
// from the Setup button.
test('Rules views: ?view=setup opens the review of new rules, as the Setup button does', () => {
  const w = boot({ query: '?tab=rules&view=setup' });
  const d = studio();
  d.panels.rules.data.control.onboarded = { at: iso(T0), rules: ['cap'] };
  deliver(w, d);
  assert.equal(view(w), 'setup');
  assert.equal(w.document.getElementById('onboard').hidden, false, 'the setup is open');
  assert.equal(bar(w).querySelector('.onboard-complete'), null, 'no Setup complete card over the review');
});

// Bug: the search sat in the Rules panel only, so from another view a rule could not be found; typing here must show
// the Rules view and filter it over every rule (not only those Modified from preset left), and a refresh while the
// owner types keeps the field and its focus. Then the two fields must say the same: the panel's search or a group
// picked there changes the bar's.
test('Rules views: typing in Search any rule shows the Rules view and filters it live; a refresh keeps the focus', () => {
  const w = boot({ tab: 'rules' });
  deliver(w, studio());
  act(rulesP(w), 'rules-modified').click();
  assert.equal(act(rulesP(w), 'rules-modified').getAttribute('aria-pressed'), 'true', 'Modified from preset is on');
  viewBtn(w, 'presets').click();
  const find = act(bar(w), 'rules-subnav-find');
  find.focus();
  find.value = 'Weekly';
  find.dispatchEvent(new w.Event('input'));
  assert.equal(view(w), 'rules');
  assert.equal(address(w, 'view'), 'rules');
  assert.deepEqual(shownRules(w), ['guard'], 'filtered as the panel search filters');
  assert.equal(act(rulesP(w), 'rules-find').value, 'Weekly', 'the panel search shows the same text');
  next(w, studio(T0 + 20000));
  assert.equal(w.document.activeElement, act(bar(w), 'rules-subnav-find'), 'the focus stays in the field');
  assert.equal(act(bar(w), 'rules-subnav-find').value, 'Weekly');
  assert.deepEqual(shownRules(w), ['guard']);
  const own = act(rulesP(w), 'rules-find');
  own.value = 'Lanes';
  own.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.equal(act(bar(w), 'rules-subnav-find').value, 'Lanes', 'the panel search shows in the bar');
  act(rulesP(w), 'rules-set-models').click();
  assert.equal(act(bar(w), 'rules-subnav-find').value, '', 'a group picked clears the bar search, as it clears the panel one');
});

// Bugs: with All projects (the project choice) the bar hid the panel that holds the choice, as a view showed another
// panel; the bar must hide, #grid must lose data-rules-view, and the choice must still pick a project. The Presets
// count must be the picked project's (one preset here), not the first project's two.
test('Rules views: All projects hides the bar and every panel shows; picking a project shows the bar again', async () => {
  const w = boot({ query: '?tab=rules&view=prices' });
  const d = studio(), shop = { ...clone(d.panels.rules.data), repo: 'widgetshop' };
  shop.presets.presets.pop();
  Object.assign(d.panels.rules.data, { repos: ['sample', 'widgetshop'], others: { widgetshop: shop } });
  const m = d.panels.machine.data;
  Object.assign(m, { repos: ['sample', 'widgetshop'], projects: [m.projects[0], { ...m.projects[0], repo: 'widgetshop' }] });
  deliver(w, d);
  assert.equal(barShown(w), false, 'no bar over the project choice');
  assert.equal(view(w), undefined, 'every panel shows');
  const pick = w.document.querySelector('#grid [data-act="pick-project"][data-project="widgetshop"]');
  assert.ok(pick, 'the choice is drawn');
  pick.click();
  await settle();
  assert.equal(w.document.querySelector('#machine-head [data-act="project"]').value, 'widgetshop');
  assert.equal(barShown(w), true);
  assert.equal(view(w), 'prices', 'the view in the address shows again');
  assert.equal(badge(w, 'presets'), '1', 'widgetshop lists one preset');
  // Bug it catches: filtered to one project, the Projects button counted every project (2) where its panel lists 1.
  assert.deepEqual([badge(w, 'projects'), panel(w, 'machine').querySelector('.panel-count').textContent], ['1', '1'], 'the Projects count is the panel\'s');
  pickProject(w, '');
  assert.equal(barShown(w), false, 'All projects in the head hides it again');
  assert.equal(view(w), undefined);
});

// Bug: a project not set up opened on Rules with its setup hidden (the setup's box shows only in Setup); with no
// ?view= it must open on Setup, count the rules to review, and the line's Set up must show the Setup view.
test('Rules views: a project not set up opens on Setup with its count; Set up on the line shows Setup', () => {
  const w = boot({ tab: 'rules' });
  const d = studio();
  d.panels.rules.data.control.onboarded = null;
  deliver(w, d);
  assert.equal(view(w), 'setup');
  assert.equal(w.document.getElementById('onboard').hidden, false, 'the setup is open');
  assert.ok(Number(badge(w, 'setup')) > 0, `the rules to review are counted: ${badge(w, 'setup')}`);
  assert.equal(bar(w).nextElementSibling.id, 'onboard-line', 'the bar is above the setup line');
  viewBtn(w, 'rules').click();
  assert.equal(view(w), 'rules');
  act(w.document.getElementById('onboard-line'), 'onboard-open').click();
  assert.equal(view(w), 'setup');
});

// Bug: with Rules hidden in Customize, Set up later still showed the Rules view, which then showed no panel, so the
// focus went nowhere: the first view whose panel shows (Presets) must show, its heading focused.
test('Rules views: Set up later with Rules hidden in Customize shows Presets and focuses its heading', () => {
  const w = boot({ tab: 'rules', store: { [STORE]: JSON.stringify({ tabs: { rules: { hidden: ['rules'] } } }) } });
  const d = studio();
  d.panels.rules.data.control.onboarded = null;
  deliver(w, d);
  assert.equal(view(w), 'setup');
  act(w.document.getElementById('onboard'), 'onboard-later').click();
  assert.equal(view(w), 'presets');
  const head = panel(w, 'rules-presets').querySelector('.panel-title');
  assert.equal(w.document.activeElement, head, `the focus is on ${w.document.activeElement.id || w.document.activeElement.className}`);
});

// Bug: a tile or a view button whose panel is hidden in Customize showed an empty view and said nothing (Active preset
// with Presets hidden; each group tile with Rules hidden). The bar must say the panel is hidden and where to show it.
const notes = (w) => Array.from(bar(w).querySelectorAll('.rules-subnav-note'), (p) => p.textContent);
test('Rules views: Active preset with Presets hidden in Customize says Presets is not on the page', () => {
  const w = boot({ tab: 'rules', store: { [STORE]: JSON.stringify({ tabs: { rules: { hidden: ['rules-presets'] } } }) } });
  deliver(w, studio());
  assert.deepEqual(notes(w), [], 'the Rules view shows its panel: no note');
  act(bar(w), 'rules-tile-preset').click();
  assert.equal(view(w), 'presets');
  assert.deepEqual(notes(w), ['Presets is not on the page. Use Customize to show it again.']);
  viewBtn(w, 'prices').click();
  assert.deepEqual(notes(w), [], 'a view whose panel shows has no note');
});
test('Rules views: each group tile with Rules hidden in Customize says Rules is not on the page', () => {
  const w = boot({ tab: 'rules', store: { [STORE]: JSON.stringify({ tabs: { rules: { hidden: ['rules'] } } }) } });
  deliver(w, studio());
  for (const k of ['belt', 'models', 'landing', 'spend']) {
    viewBtn(w, 'prices').click();
    act(bar(w), `rules-tile-${k}`).click();
    assert.deepEqual([view(w), notes(w)], ['rules', ['Rules is not on the page. Use Customize to show it again.']], `the ${k} tile`);
  }
});

// Bug: text in the bar under 4.5:1 on its own ground in either theme: the bar, a count, the picked view, the search's
// prompt and the preset pill (Preset: or No preset). Its colours are read from app.css as the browser would apply
// them (no layout is needed to read a colour); a rule that sets no colour or ground takes the one named beside it.
test('Rules views: the bar, its counts, its search prompt and the preset pill meet 4.5:1 in both themes', () => {
  readable([['.rules-subnav'], ['.panel-count'], ['.chip-info'], ['.chip-quiet'], ['.rules-subnav-find::placeholder', null, 'var(--surface)'],
    ['.rules-subnav-item[aria-pressed="true"]', cssRule('.btn').color]]);
});
// Each [selector, colour, ground] of pairs is 4.5:1 or more in the light and the dark theme.
function readable(pairs) {
  const themes = { light: cssVars(cssBlock(':root {')), dark: cssVars(cssBlock(':root[data-theme="dark"] {')) };
  for (const [sel, color, ground] of pairs) {
    const rule = cssRule(sel), fg = /^var\(--([a-z0-9-]+)\)$/.exec(rule.color || color), bg = /^var\(--([a-z0-9-]+)\)$/.exec(rule.background || ground);
    assert.ok(fg && bg, `${sel}: its colour and its ground are theme variables: ${JSON.stringify(rule)}`);
    for (const [name, theme] of Object.entries(themes)) {
      const ratio = contrast(theme[fg[1]], theme[bg[1]]);
      assert.ok(ratio >= 4.5, `${name}: ${sel} --${fg[1]} on --${bg[1]} is ${ratio.toFixed(2)}:1`);
    }
  }
}

// ---- #2538, slice 2: the summary strip, the group pills with their cards, and the Undo bar ----
const tile = (w, k) => act(bar(w), `rules-tile-${k}`);
const shownSets = (w) => Array.from(rulesP(w).querySelectorAll('.rules-set')).filter((s) => !s.closest('[hidden]')).map((s) => s.dataset.set);
const undoBar = (w) => w.document.getElementById('rules-undo-bar');
const barUndo = (w) => (undoBar(w) && !undoBar(w).hidden ? act(undoBar(w), 'undo-bar') : null);
const sent = async (w, fn) => { fn(); await settle(); await settle(); return w.posts.splice(0).map((p) => p.body); };
// The same snapshot with another weekly use: a change that draws the panels again, and no rule with it.
const used = (pct) => { const d = studio(); d.panels.rules.data.limit = { pct }; return d; };

// Bugs: a tile that showed another view or group, a value not the one in force, or a jump that kept the search text
// or Modified from preset, so the group picked showed only some of its rules.
test('Rules summary: the five tiles show the value in force and jump to Presets or to their group of Rules', () => {
  const w = boot({ tab: 'rules' });
  deliver(w, studio());
  assert.deepEqual(Array.from(bar(w).querySelectorAll('.rules-summary .rules-tile'), (b) => [b.querySelector('.rules-tile-name').textContent, b.querySelector('.rules-tile-value').textContent]),
    [['Active preset', 'Solo, 2 rules differ'], ['Belt & lanes', '3 cards at once'], ['Models & AI', `Builder: ${w.DASH.panels.rules.data.modelSettings.builder.model}`],
      ['Landing & push', 'Landed cards go to main'], ['Spend & limits', `Pause at ${w.DASH.panels.rules.data.control.guard}% of the weekly limit`]]);
  tile(w, 'preset').click();
  assert.deepEqual([view(w), address(w, 'view')], ['presets', 'presets'], 'Active preset shows Presets');
  act(bar(w), 'rules-subnav-find').value = 'Weekly';
  act(bar(w), 'rules-subnav-find').dispatchEvent(new w.Event('input'));
  act(rulesP(w), 'rules-modified').click();
  tile(w, 'landing').click();
  assert.deepEqual([view(w), address(w, 'view')], ['rules', 'rules'], 'a group tile shows Rules');
  assert.deepEqual(shownSets(w), ['landing'], 'only Landing & push shows');
  assert.deepEqual(shownRules(w), ['visible', 'push', 'land-as', 'pr-merge', 'push-check', 'pushbatch'].filter((k) => rulesP(w).querySelector(`[data-rule="${k}"]`)), 'every rule of the group, with no search and no filter');
  assert.deepEqual([act(rulesP(w), 'rules-find').value, act(bar(w), 'rules-subnav-find').value, act(rulesP(w), 'rules-modified').getAttribute('aria-pressed')], ['', '', 'false']);
  assert.equal(act(rulesP(w), 'rules-set-landing').getAttribute('aria-pressed'), 'true', 'its pill is the one pressed');
  // Bug: Belt & lanes or Models & AI opened another group (only their text and focus were checked).
  for (const k of ['belt', 'models']) {
    tile(w, k).click();
    assert.deepEqual([view(w), shownSets(w), act(rulesP(w), `rules-set-${k}`).getAttribute('aria-pressed')], ['rules', [k], 'true'], `the ${k} tile shows its own group`);
  }
});

// Bug: a name with a code span (a preset named with backticks) showed its backticks, in a tile and in the Undo bar.
test('Rules summary: a preset name in backticks shows as a code span in its tile and in the Undo bar', () => {
  const w = boot({ tab: 'rules' }), d = studio();
  d.panels.rules.data.presets.presets[0].name = 'Build `fast`';
  w.localStorage.setItem('conveyor-board-rules-last', JSON.stringify({ sample: { what: 'applied Build `fast`', at: iso(T0), repo: 'sample', undo: [['cap', ['2']]] } }));
  deliver(w, d);
  for (const [where, el] of [['tile', tile(w, 'preset').querySelector('.rules-tile-value')], ['Undo bar', undoBar(w).querySelector('.rules-last-what')]]) {
    assert.deepEqual([Array.from(el.querySelectorAll('code'), (c) => c.textContent), el.textContent.includes('`')], [['fast'], false], `${where}: ${el.textContent}`);
  }
});

// Bug: a tile pressed with the Rules panel collapsed showed an empty Rules view.
test('Rules summary: a group tile opens a collapsed Rules panel at its group', () => {
  const w = boot({ tab: 'rules', store: DATA_FOLDED });
  deliver(w, studio());
  tile(w, 'spend').click();
  assert.deepEqual([view(w), rulesP(w).dataset.collapsed], ['rules', 'false']);
  assert.deepEqual(shownSets(w), ['spend']);
});

// Odd data. Bugs: a tile that threw, or said a value the record does not hold, with no preset in force, no models
// named, no weekly pause and the Pull request choice; and a value that stayed stale after a change made here.
test('Rules summary: no preset, no models and no pause each say so; a change shows in its tile at once', async () => {
  const w = boot({ tab: 'rules' }), d = full(), r = d.panels.rules.data;
  delete r.modelSettings;
  r.control = { ...r.control, guard: null, landAs: 'pr', cap: 1 };
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ ...r.control, cap: 2 })) };
  deliver(w, d);
  const value = (k) => tile(w, k).querySelector('.rules-tile-value').textContent;
  assert.deepEqual(['preset', 'belt', 'models', 'landing', 'spend'].map(value),
    ['No preset', '1 card at once', 'No models named yet', 'Landed cards go to a pull request', 'No weekly limit pause']);
  await sent(w, () => act(rulesP(w).querySelector('[data-rule="cap"]'), 'cards at once-up').click());
  assert.equal(value('belt'), '2 cards at once', 'the record the host answered with shows in the tile');
});

// Bugs: the groups were a list on the left with no mark of the groups that differ from the preset, a part of a group
// was not a card, and a refresh took the focus off a pill, a tile or a control in a card.
test('Rules pills: a dot marks each group with a rule that differs from the preset; pills, tiles and cards keep the focus across a refresh', () => {
  const w = boot({ tab: 'rules' });
  deliver(w, studio());
  const pills = Array.from(rulesP(w).querySelectorAll('.rules-index .rules-index-item'));
  assert.deepEqual(pills.filter((b) => b.querySelector('.rules-dot')).map((b) => b.dataset.act), ['rules-set-belt', 'rules-set-testing'], 'Cards at once and the Test step differ');
  assert.equal(act(rulesP(w), 'rules-set-belt').getAttribute('aria-label'), 'Show the Belt & lanes rules: 1 rule differs from the preset in force');
  assert.equal(act(rulesP(w), 'rules-set-belt').textContent, 'Belt & lanes', 'the dot adds no text');
  const groups = Array.from(rulesP(w).querySelectorAll('.rules-group'));
  assert.ok(groups.length > 7 && groups.every((g) => g.classList.contains('rules-card')), 'each part of a group is a card');
  const refresh = (pct, el, why) => {
    el.focus();
    next(w, used(pct));
    const a = w.document.activeElement;
    assert.ok(a.isConnected && a.dataset.act === el.dataset.act, `${why}: the focus is on ${a.dataset.act || a.tagName} after a refresh`);
    return a;
  };
  refresh(41, act(rulesP(w), 'rules-set-belt'), 'a pill');
  refresh(42, tile(w, 'models'), 'a tile');
  act(rulesP(w), 'rules-set-belt').click();
  const inCard = refresh(43, rulesP(w).querySelector('.rules-card[data-group="concurrency"] [data-rule="cap"] button'), 'a control in a card');
  assert.ok(inCard.closest('.rules-card[data-group="concurrency"]'), 'in the same card');
});

// Bugs: Undo only in the Rules panel's head, gone from view in another view or far down the tab; or a bar's Undo that
// skipped undoAsk (it turned a Build choice off and skipped queued issues on one click).
test('Rules Undo bar: shows with an Undo in each view, and asks again before it skips queued issues', async () => {
  const w = boot({ tab: 'rules' });
  deliver(w, studio());
  assert.equal(barUndo(w), null, 'no change made here: no bar');
  assert.ok(grid(w).compareDocumentPosition(undoBar(w)) & w.Node.DOCUMENT_POSITION_FOLLOWING, 'the bar is under #grid');
  // Read as text: jsdom lays out no page. Bug: sticky left the bar under the panels of a short view (Setup with only
  // its line), not at the foot of the window; fixed pins it there, and #grid leaves room under the panels for it.
  assert.deepEqual([cssRule('.rules-undo-bar').position, cssRule('.rules-undo-bar').bottom], ['fixed', '0'], 'pinned to the window');
  assert.ok(cssRule('#grid:has(+ .rules-undo-bar:not([hidden]))')['padding-bottom'], 'room under the panels');
  // Bug: a long preset name wrapped the bar on a phone to more than the room left for it, so it covered the last
  // controls even at the foot of the page; the bar is never taller than that room, and scrolls in itself.
  assert.deepEqual([cssRule('.rules-undo-bar')['max-height'], cssRule('.rules-undo-bar')['overflow-y']],
    [cssRule('#grid:has(+ .rules-undo-bar:not([hidden]))')['padding-bottom'], 'auto'], 'the bar is at most as tall as the room under the panels');
  // The two share one variable; with it not set, both rules are invalid and neither holds (jsdom draws no layout, so
  // the stylesheet text is what this can check).
  // Bug: the variable set only in an @media block (min-width: 600px) left both rules with no value on a phone. It is read
  // from the plain :root rules that a window of that width uses (cssAt), never from any block of the stylesheet.
  const room = /^var\(--([a-z0-9-]+)\)$/.exec(cssRule('.rules-undo-bar')['max-height']);
  const rootVars = (width) => cssVars(cssAt(width).split('}').filter((b) => /^\s*:root\s*\{/.test(b)).join('}'));
  for (const width of [320, 1280]) assert.match(String(room && rootVars(width)[room[1]]), /^\d+(\.\d+)?rem$/, `${width}px: the room under the panels is a set height`);
  const p2 = () => act(rulesP(w), 'rule-P2');
  p2().click();
  assert.deepEqual(await sent(w, () => p2().click()), [{ action: 'rules', args: ['P2=off'], repo: 'sample' }]);
  tile(w, 'preset').click();
  assert.match(undoBar(w).textContent, /^Last change here: P2 off, /, 'the bar shows in Presets');
  assert.deepEqual(await sent(w, () => barUndo(w).click()), [{ action: 'rules', args: ['P2=on'], repo: 'sample' }], 'turning it on asks once');
  assert.deepEqual(await sent(w, () => barUndo(w).click()), [], 'turning P2 off again: the first click sends nothing');
  assert.equal(barUndo(w).textContent, 'Undo: skip 2', 'armed, the bar names the count');
  assert.deepEqual(await sent(w, () => barUndo(w).click()), [{ action: 'rules', args: ['P2=off'], repo: 'sample' }], 'the second click sends');
});

// Bugs: the bar's Undo after a click in the setup went as a setup action (setup: true, which the host refuses for
// most changes); and a bar hidden while its Undo was armed kept that button, so the page's reload waited on it.
test('Rules Undo bar: its Undo goes from the Rules panel after a setup click; hidden, it keeps no armed Undo', async () => {
  const w = boot({ tab: 'rules' });
  deliver(w, studio());
  const p2 = () => act(rulesP(w), 'rule-P2');
  p2().click();
  await sent(w, () => p2().click());
  w.document.getElementById('onboard').click();
  assert.deepEqual(await sent(w, () => barUndo(w).click()), [{ action: 'rules', args: ['P2=on'], repo: 'sample' }], 'no setup: true');
  await sent(w, () => barUndo(w).click());
  assert.ok(undoBar(w).querySelector('[data-armed]'), 'armed: turning P2 off again skips queued issues');
  w.document.getElementById('tab-overview').click();
  assert.deepEqual([undoBar(w).hidden, undoBar(w).querySelector('[data-armed]')], [true, null], 'hidden on Overview, with no armed Undo left in it');
});

// Bug (self-heals list): the bar's Undo always went from the Rules panel, so the host's refusal of it, clicked in
// Presets or Projects, was said in the Rules panel, which those views hide. It is said in the panel the view shows, and
// in a view with no Rules panel of its own (Projects) on the bar's own line.
test('Rules Undo bar: the host\'s refusal of its Undo shows in the view it was clicked in', async () => {
  const w = boot({ tab: 'rules' });
  deliver(w, studio());
  const p2 = () => act(rulesP(w), 'rule-P2');
  p2().click();
  await sent(w, () => p2().click());
  const said = 'conveyor: rules: the record changed since; nothing changed';
  w.reply = { ok: false, status: 400, text: () => Promise.resolve(said) };
  const note = (el) => (el.querySelector('.rules-note') || { textContent: '' }).textContent;
  for (const [k, where] of [['presets', () => panel(w, 'rules-presets')], ['projects', () => undoBar(w)]]) {
    viewBtn(w, k).click();
    assert.equal(view(w), k);
    assert.deepEqual(await sent(w, () => barUndo(w).click()), [{ action: 'rules', args: ['P2=on'], repo: 'sample' }], `${k}: the bar's Undo sends`);
    assert.ok(note(where()).includes(said), `${k}: the refusal "${said}" of the bar's Undo shows in the view: ${note(where())}`);
    assert.equal(note(rulesP(w)), '', `${k}: the hidden Rules panel holds no line`);
  }
});

// Bug (review E3): with the view's panel collapsed (Presets here), the bar's Undo still went from it, so the host's
// refusal was said in its hidden body. It is said on the bar's own line.
test('Rules Undo bar: the host\'s refusal of its Undo shows on the bar when the view\'s panel is collapsed', async () => {
  const w = boot({ tab: 'rules' });
  deliver(w, studio());
  const p2 = () => act(rulesP(w), 'rule-P2');
  p2().click();
  await sent(w, () => p2().click());
  viewBtn(w, 'presets').click();
  panel(w, 'rules-presets').querySelector('.tool.collapse').click();
  assert.equal(panel(w, 'rules-presets').dataset.collapsed, 'true', 'Presets is collapsed');
  const said = 'conveyor: rules: the record changed since; nothing changed';
  w.reply = { ok: false, status: 400, text: () => Promise.resolve(said) };
  assert.deepEqual(await sent(w, () => barUndo(w).click()), [{ action: 'rules', args: ['P2=on'], repo: 'sample' }], 'the bar\'s Undo sends');
  const line = undoBar(w).querySelector(':scope > .rules-note');
  assert.ok(line && line.textContent.includes(said), `the refusal "${said}" of the bar's Undo, clicked in Presets collapsed, is on the bar: ${line && line.textContent}`);
});

// Bug (review E4): an Undo of the bar that left no Undo for the new last change (a preset's `preset undo --at`) hid
// the bar, and the answer on its line with it, in Projects (a view with no Rules panel of its own). The answer is the
// success line itself (review E8: "Sending…" left on the line passed a check for any text). Then (review E7) another
// project picked, one with no Undo: the bar showed the first project's answer there.
test('Rules Undo bar: the answer to its Undo stays in Projects with no Undo left, for its own project only', async () => {
  const AT = '2026-11-28T19:19:01Z', last = { what: 'applied Bug bash (2 rules)', at: iso(T0 - 60000), repo: 'sample', undo: [['preset', ['undo', '--at', AT]]] };
  const w = boot({ tab: 'rules', store: { 'conveyor-board-rules-last': JSON.stringify({ sample: last }) } });
  const d = studio(), m = d.panels.machine.data;
  Object.assign(d.panels.rules.data, { repos: ['sample', 'widgetshop'], others: { widgetshop: { ...clone(d.panels.rules.data), repo: 'widgetshop' } } });
  Object.assign(m, { repos: ['sample', 'widgetshop'], projects: [m.projects[0], { ...m.projects[0], repo: 'widgetshop' }] });
  deliver(w, d);
  pickProject(w, 'sample');
  viewBtn(w, 'projects').click();
  assert.deepEqual(await sent(w, () => barUndo(w).click()), [{ action: 'preset', args: ['undo', '--at', AT], repo: 'sample' }], 'the bar\'s Undo sends the preset undo');
  const line = () => undoBar(w).querySelector(':scope > .rules-note'), text = () => (line() ? line().textContent : null);
  assert.equal(barUndo(w), null, 'no Undo is left for the new last change');
  const done = 'Done. Queue forecast updates in about a minute.';
  assert.deepEqual([undoBar(w).hidden, text()], [false, done], 'the success line of the bar\'s Undo shows in Projects');
  pickProject(w, 'widgetshop');
  assert.ok(undoBar(w).hidden && text() !== done, `widgetshop, with no Undo, shows no bar with sample's answer: hidden ${undoBar(w).hidden}, line ${text()}`);
});

// Bug: the bar's Undo of a Lanes change sent the lanes back over a `control lanes` saved since (lanesStill skipped).
test('Rules Undo bar: hides over lanes changed since, and its Undo held from before sends nothing', async () => {
  const w = boot({ tab: 'rules' }), lanes = (l) => { const d = studio(); d.panels.rules.data.control = { ...d.panels.rules.data.control, cap: 2, lanes: l }; return d; };
  const d = lanes([[], []]);
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify(d.panels.rules.data.control)) };
  deliver(w, d);
  const row = rulesP(w).querySelector('[data-rule="lanes"]');
  act(row, 'lanes-kind-issue').click();
  await sent(w, () => act(rulesP(w).querySelector('[data-rule="lanes"]'), 'lane-1').click());
  const held = barUndo(w);
  assert.ok(held, 'the bar has the Lanes change\'s Undo');
  next(w, lanes([['red'], []]));
  await settle();
  assert.equal(barUndo(w), null, 'no bar over the lanes changed since');
  assert.deepEqual(await sent(w, () => held.click()), [], 'its Undo held from before sends nothing');
  assert.match(rulesP(w).querySelector('.rules-note').textContent, /^Not undone: the lanes changed since that change/, 'and says why');
});

// Bug: tile, pill, card or Undo bar text under 4.5:1 on its own ground in either theme. A card is also a .rules-group,
// whose own ground comes later in app.css: the card's rule names both classes, so it is the one that applies.
test('Rules summary: the tiles, the pill picked, the cards and the Undo bar meet 4.5:1 in both themes', () => {
  readable([['.rules-tile-name', null, 'var(--surface)'], ['.rules-tile-value', cssRule('.btn').color, 'var(--surface)'],
    ['.rules-index-item[aria-pressed="true"]'], ['.rules-group.rules-card'], ['.rules-undo-bar'], ['.rules-last', 'var(--text)']]);
});
