// SPDX-License-Identifier: Apache-2.0
// The Rules tab's views (#2538, slice 1: parts/rules-studio.js): a bar above the panels with five view buttons, each
// with a live count, a search of every rule and the preset in force; ?view= and ?rule= pick the view, #grid's
// data-rules-view names it, and the project choice (All projects) hides the bar. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, deliver, next, settle, full, act, rulesP, panel, clone, cssRule, cssBlock, cssVars, cases, iso, T0, pickProject, contrast, STORE } from './dashboard-view.helpers.mjs';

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
    ['rules-view-rules', 'rules-view-presets', 'rules-view-setup', 'rules-view-prices', 'rules-view-projects']);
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
    assert.deepEqual(shownPanels(w), id ? [`panel-${id}`] : [], `${k}: only its panel is left in`);
    if (k === 'setup') assert.equal(bar(w).querySelector('.rules-subnav-note').textContent, 'Conveyor is set up for this project. No new rule waits for review.');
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
// panels above it.
test('Rules views: the layout places only the view\'s panel: Model prices starts on the first row', () => {
  const w = boot({ query: '?tab=rules&view=prices' });
  deliver(w, studio());
  frames(w);
  assert.equal(panel(w, 'rules-prices').dataset.row, '0', `Model prices is on row 0, not below hidden panels: ${panel(w, 'rules-prices').style.gridRow}`);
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
  assert.equal(bar(w).querySelector('.rules-subnav-note'), null, 'no line says the view is empty');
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
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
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

// Bug: Set up later shut the setup but left the Setup view, which shows no panel, so the focus could not go to the
// first panel's heading: the Rules view must show, its heading focused.
test('Rules views: Set up later shows the Rules view and focuses its heading', () => {
  const w = boot({ tab: 'rules' });
  const d = studio();
  d.panels.rules.data.control.onboarded = null;
  deliver(w, d);
  assert.equal(view(w), 'setup');
  act(w.document.getElementById('onboard'), 'onboard-later').click();
  assert.equal(w.document.getElementById('onboard').hidden, true, 'the setup is shut');
  assert.equal(view(w), 'rules');
  assert.equal(w.document.activeElement, rulesP(w).querySelector('.panel-title'), `the focus is on ${w.document.activeElement.id || w.document.activeElement.className}`);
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

// Bug: text in the bar under 4.5:1 on its own ground in either theme: the bar, a count, the picked view, the search's
// prompt and the preset pill (Preset: or No preset). Its colours are read from app.css as the browser would apply
// them (no layout is needed to read a colour); a rule that sets no colour or ground takes the one named beside it.
test('Rules views: the bar, its counts, its search prompt and the preset pill meet 4.5:1 in both themes', () => {
  const themes = { light: cssVars(cssBlock(':root {')), dark: cssVars(cssBlock(':root[data-theme="dark"] {')) };
  const pairs = [['.rules-subnav'], ['.panel-count'], ['.chip-info'], ['.chip-quiet'], ['.rules-subnav-find::placeholder', null, 'var(--surface)'],
    ['.rules-subnav-item[aria-pressed="true"]', cssRule('.btn').color]];
  for (const [sel, color, ground] of pairs) {
    const rule = cssRule(sel), fg = /^var\(--([a-z0-9-]+)\)$/.exec(rule.color || color), bg = /^var\(--([a-z0-9-]+)\)$/.exec(rule.background || ground);
    assert.ok(fg && bg, `${sel}: its colour and its ground are theme variables: ${JSON.stringify(rule)}`);
    for (const [name, theme] of Object.entries(themes)) {
      const ratio = contrast(theme[fg[1]], theme[bg[1]]);
      assert.ok(ratio >= 4.5, `${name}: ${sel} --${fg[1]} on --${bg[1]} is ${ratio.toFixed(2)}:1`);
    }
  }
});
