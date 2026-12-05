// SPDX-License-Identifier: Apache-2.0
// Control Tower v2 (index.html), issue 1883 (redesign B): plain words and help lines on Overview and Rules. Each label of
// the issue's first table says what it means, each help line of its second table is drawn once under the part it
// explains and only while that part shows its data, the note under Pause after current shows at desktop width, and
// the head line's tiles with their longer labels still fit the head line. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, deliver, next, settle, full, expand, act, tiles, shownTiles, trackOf, $, css, cases } from './dashboard-view.helpers.mjs';
import { v2, v2Open, pulseHead, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// One running project, sample, with each part the issue words drawn: the machine's cap, a review the judge read, a
// landed card's steps, an open issue, no weekly pause set, a landing pull request, nothing that waits for a push, the pack's Done-when limit, a cost row by
// card group, the metrics side by side, the live feed, a snapshot 90 s old, and the next version's notes on main.
function one() {
  const d = full(), b = d.panels.board.data, r = d.panels.rules.data;
  d.panels.machine.data.cap = 10;
  d.panels.belt.data.cards[0].reviews[0].judge = { ran: true, accepted: 1, declined: 1 };
  // A landed card whose steps are on record: its closed step list.
  d.panels.landed.data.cards[0].track = { steps: trackOf('+++++.', null).steps, at: null, detail: [] };
  r.open.issues = [{ repo: 'sample', issue: 76, title: 'Sample open issue', url: 'https://github.com/example/sample/issues/76', priority: 'P1', labels: ['P1'], created: '2026-11-01T00:00:00Z' }];
  b.control = { ...b.control, guard: null };
  b.landingPr = { number: 12, url: 'https://github.com/example/sample-project/pull/12', cards: 3, merge: null };
  b.unpushed = [];
  r.packSplit = { doneWhen: { n: 5, from: 'pack', default: 4 }, files: { n: 6, from: 'default', default: 6 }, areas: { n: 3, from: 'default', default: 3 },
    chars: { n: 3000, from: 'default', default: 3000 } };
  d.panels.cost.data.cards.picks = [{ repo: 'sample', group: 'docs', model: 'claude-sonnet-5-5', effort: null, cards: 2, usd: 1, estimate: 0, landed: 1, firstTry: 1, reviews: 1, open: 0 }];
  d.panels.metrics.data.compare = { projects: [{ repo: 'sample', landed: 7, leadSec: 7110, usd: 14 }], machine: { landed: 7, leadSec: 7110, usd: 14 } };
  d.panels.health.data.stream = { live: true, heardAt: iso(T0), since: null, error: null, writtenAt: iso(T0) };
  d.panels.health.data.records[0].snapshotAt = iso(T0 - 90000);
  Object.assign(d.panels.release.data.records[0].release, { notes: true, written: ['1.3.0'] });
  // The snapshot of sample is behind its card records: Needs you says so under its groups.
  d.panels.needs.data.behind = [{ repo: 'sample', at: iso(T0 - 60000) }];
  return d;
}
// The text an element holds itself (not its children's: a count in a heading, a chip beside a label).
const own = (el) => Array.from(el.childNodes).filter((n) => n.nodeType === 3).map((n) => n.textContent).join('').trim();
const owns = (root, sel) => Array.from(root.querySelectorAll(sel), own);
// Each row [selector, new text, old text]: the new text is on the page under that selector, the old one is not. A
// panel's row is read in the v2 view that shows the panel (shown()), and the machine head's in an open Machine Pulse
// (pulseHead()): a part the view hides is not what a user reads.
const words = (w, rows) => rows.forEach(([sel, now, was]) => {
  const id = (sel.match(/^#panel-([\w-]+)/) || [])[1];
  const root = id ? shown(w, id) : sel.startsWith('#machine-head') ? pulseHead(w) : w.document;
  const got = owns(root, sel);
  assert.ok(got.includes(now), `${sel} says "${now}": ${JSON.stringify(got)}`);
  assert.ok(!got.includes(was), `${sel} no longer says "${was}": ${JSON.stringify(got)}`);
});

const OVERVIEW = [
  ['#stats .stat-label', 'Cost today', 'Today'], ['#stats .stat-label', 'Cost, 7 days', '7 days'],
  ['#stats .stat-label', 'Cost per landed card', 'Per landed card'], ['#stats .stat-label', 'Cards building', 'On the belt'],
  ['#stats .stat-label', 'Waiting to build', 'Queued'], ['#machine-head span', 'Slots', 'cards building now'],
  ['#panel-board-loop .board-label', 'This project', 'Conveyor'], ['#panel-board-loop .board-label', 'Weekly Claude limit used', 'Weekly limit'],
  ['#panel-board-loop .board-from', 'no automatic pause set', 'no guard'],
  ['#panel-belt summary', 'Show the time of every step', 'Every step'], ['#panel-landed summary', 'Show the time of every step', 'Every step'],
  ['#panel-board summary', 'Why an issue is held, and how to free it', 'What these mean'],
  ['#panel-board h3.board-head', 'Held (not built)', 'Held'], ['#panel-board h3.board-head', 'Queue (builds next)', 'Queue'],
  ['#panel-rules-issues option', 'Builds next', 'Next up'], ['#panel-rules-produce h4.board-label', 'Builds next, in this order', 'Next up'],
  ['#panel-cost .figure-label', 'Cost of cards today', 'Cards today'], ['#panel-cost .figure-label', 'Cost of cards, last 7 days', 'Cards, last 7 days'],
  ['#panel-cost .figure-label', 'Cost per landed card (7 days)', 'Per landed card (7 days)'],
  ['#panel-cost h3.group-title', 'Cost by card group and builder model', 'Pick settings, by group and builder'],
  ['#panel-metrics th', 'Issue opened to landed (median)', 'Time to land (median)'],
  ['#panel-metrics .figure-label', 'Card picked to landed (median)', 'Cycle time, median'],
  ['#panel-metrics figcaption.group-title', 'Why cards stopped, 7 days', 'Block reasons, 7 days'],
  ['#panel-declined .btn', 'Build this finding (costs a build)', 'File as issue'], ['#panel-declined .btn', 'Dismiss (do not build)', 'Dismiss'],
  ['#panel-health dt', 'Age of the data on this page', 'Data'], ['#panel-health dt', 'Snapshot (state record of Conveyor)', 'Snapshot'],
  ['#panel-release .btn', 'Run the full test suite', 'Run suite'], ['#panel-board-push .btn', 'Merge the pull request', 'Merge'],
];
// The rule names #2536 made plain, each [new, old]: the Rules tab and the setup both draw the new one and not the old.
const RENAMED = [['Auto-pick models by card group', 'Settings by card group'], ['Card account', 'Account'],
  ['Your new issues start in', 'Your issues start in'], ['Skip Test step at 1 card at once', 'Test step'],
  ['Run tests in the Test step only', 'Only the Test step runs tests'], ['Auto-push landed cards', 'Push on landing'],
  ['Batch pushes after combined tests', 'Push after a combined test run'], ['Merge pull request', 'Merge PR'],
  ['Auto-retry review findings', 'Review retry'], ['Auto-file docs sweeps', 'Automatic docs sweeps'],
  ['Auto-file harm batches', 'Harm batches']];
// The descriptions #2536 rewrote, by the row's data-rule. Bug it catches: a row that cuts or drops a sentence of its
// description (such as the pick row's "A seat set on a single card always wins.") on the Rules tab or in the setup.
const REWORDED = {
  account: 'Claude login for new cards. Running cards keep their current login.',
  'review-account': 'Separate Claude login for reviews. Used only when the Reviewer runs on Claude.',
  pick: 'Let the Judge choose Builder, Reviewer and Judge models for each card group from your allowed lists. A seat set on a single card always wins.',
  start: 'Choose if issues you open enter the queue right away or wait in Held. Follow-ups still enter the queue unless a Foreman command is filing them.',
  teststep: 'Skip the Test step while Cards at once is 1, because no two cards can overlap. Runs again automatically above 1.',
  teststeponly: 'Stop build and fix sessions from running test commands. Sessions read the last Test step output instead.',
  'suite-mode': 'Default way a release runs its test files unless you pick another mode when starting the release.',
  'standing-review-retry': 'Land cards and turn review findings into follow-ups instead of blocking. Retry older review-blocked cards once without waking the Foreman.',
};
// The description each row of <root> with a REWORDED key draws, by that key.
const reworded = (root) => Object.fromEntries(Object.keys(REWORDED).map((k) => [k, root.querySelector(`[data-rule="${k}"] .rules-what`)])
  .filter(([, el]) => el).map(([k, el]) => [k, el.textContent]));
const RULES = [
  ['#panel-rules .rules-index-item', 'Belt & lanes', 'Capacity'], ['#panel-rules .rules-set-name', 'Belt & lanes', 'Capacity'],
  ['#panel-rules .rules-index-item', 'Queue & intake', 'Picking'], ['#panel-rules .rules-set-name', 'Queue & intake', 'Picking'],
  ['#panel-rules .rules-set-what', 'Three roles work on each card: Builder, Reviewer and Judge.', 'Three seats for each card.'],
  ['#panel-rules .rules-set-what', 'How many cards run at the same time, and on which cores.', 'Build slots and machine limits.'],
  ['#panel-rules .board-label', 'Pause at the weekly Claude limit', 'Weekly pause'],
  ['#panel-rules .rules-what', 'Conveyor starts no new card when your weekly Claude use reaches this percent.', 'pause when the weekly Claude limit reaches'],
  ['#panel-rules .board-label', 'Findings the Judge always accepts', 'Always accept'],
  ...RENAMED.map(([now, was]) => ['#panel-rules .board-label', now, was]),
  ['#panel-rules .board-label', 'Wait for the issues it depends on', 'Dependency guard'], ['#panel-rules .board-label', 'Send landed cards to', 'Land as'],
  ['#panel-rules .board-from', 'set in the project files (.conveyor)', 'set in the pack'],
  ['#panel-rules .board-label', 'Split an issue at this many Done-when items', 'Split large issues: Done-when items'],
];

// Bug it catches: a label of the first table left in its old words (a question, a code name or a word that does not
// say what it counts) on Overview, or its old text still shown beside the new one.
test('Overview: for one running project, each new label of the table is on the page and its old text is not', () => {
  const w = v2Open('overview');  // each panel opened: a collapsed panel draws no label
  deliver(w, one());
  words(w, OVERVIEW);
});

// Bug it catches: the same, on the Rules tab.
test('Rules: for one running project, each new label of the table is on the page and its old text is not', () => {
  const w = v2({ tab: 'rules' });
  deliver(w, one());
  words(w, RULES);
  assert.deepEqual(reworded(w.document.getElementById('panel-rules')), REWORDED, 'each rewritten Rules row draws its whole description');
});

// Bug it catches: the setup kept "5. Your yes", "keep as shown" and "Later", or a rule of its steps kept its old name;
// the setup draws the Rules tab's rows, so each renamed rule is checked on the step that asks it.
test('Setup: the step names, Keep this value, Set up later, the rule names of its steps and its help line', async () => {
  const w = v2({ tab: 'rules' });
  const d = one(), c = d.panels.rules.data.control;
  // Each step has a rule to ask, as in dashboard-view.ct2-onboard.test.mjs: rules the record leaves to the pack or unset.
  d.panels.rules.data.control = { ...c, rules: { ...c.rules, push: false, visible: false, pick: 'off' }, landAs: null, account: null, reviewAccount: null, pushCheck: null, onboarded: null };
  Object.assign(d.panels.rules.data, { repoUrl: 'https://github.com/example/sample-project', packLandAs: 'pr', pushCheck: true });
  deliver(w, d);
  const box = w.document.getElementById('onboard');
  assert.ok(box && !box.hidden, 'a project with no onboarded opens the setup');
  assert.deepEqual(Array.from(box.querySelectorAll('.onboard-step'), own), ['1. Queue & intake', '2. Models & AI', '3. Belt & lanes', '4. Landing & push', '5. Spend & limits']);
  assert.equal(own(act(box, 'onboard-later')), 'Set up later');
  const seen = { label: new Set(), what: new Set(), from: new Set(), keep: new Set(), reworded: {} };
  const steps = box.querySelectorAll('.onboard-step').length;
  for (let i = 0; i < steps; i += 1) {
    Object.assign(seen.reworded, reworded(box));
    owns(box, '.board-label').forEach((x) => seen.label.add(x));
    owns(box, '.rules-what').forEach((x) => seen.what.add(x));
    owns(box, '.board-from').forEach((x) => seen.from.add(x));
    owns(box, '.onboard-default').forEach((x) => seen.keep.add(x));
    if (i < steps - 1) { act(box, 'onboard-next').click(); await settle(); }
  }
  for (const [now, was] of [['Pause at the weekly Claude limit', 'Weekly pause'], ['Findings the Judge always accepts', 'Always accept'],
    ['Wait for the issues it depends on', 'Dependency guard'], ['Send landed cards to', 'Land as'],
    ['Split an issue at this many Done-when items', 'Split large issues: Done-when items'],
    // The renamed rows that this setup asks (it draws no Testing & checks, Merge or Automation row).
    ...RENAMED.filter(([now]) => ['Auto-pick models by card group', 'Card account', 'Your new issues start in', 'Auto-push landed cards'].includes(now))]) {
    assert.ok(seen.label.has(now) && !seen.label.has(was), `#onboard .board-label says "${now}", not "${was}": ${[...seen.label].join(' | ')}`);
  }
  assert.ok(seen.what.has('Conveyor starts no new card when your weekly Claude use reaches this percent.'), [...seen.what].join(' | '));
  // The rewritten rows this setup asks (as the labels above) draw their whole description, as on the Rules tab.
  assert.deepEqual(seen.reworded, { account: REWORDED.account, 'review-account': REWORDED['review-account'], pick: REWORDED.pick, start: REWORDED.start }, 'the setup draws each rewritten description whole');
  assert.ok(seen.from.has('set in the project files (.conveyor)') && !seen.from.has('set in the pack'), [...seen.from].join(' | '));
  assert.ok(seen.keep.has('Keep this value') && !seen.keep.has('keep as shown'), [...seen.keep].join(' | '));
  // F1 of the #1883 follow-up: the setup's help line is counted in the whole box after each draw (a second copy past
  // the count's next sibling passed when only that sibling was read), and after the same snapshot is drawn again.
  const setupOnce = (after) => {
    const at = w.document.getElementById('onboard'), got = Array.from(at.querySelectorAll('.help-line'), (p) => p.textContent);
    assert.deepEqual(got, ['Each rule shows its default. Press the default to keep it.'], `after ${after}, #onboard draws its help line once: ${JSON.stringify(got)}`);
    const by = at.querySelector('.help-line').previousElementSibling;
    assert.ok(by && by.matches('.onboard-count'), `after ${after}, the help line sits after .onboard-count, not ${by && by.outerHTML.slice(0, 80)}`);
  };
  setupOnce('the five steps');
  next(w, d);  // the same snapshot again
  setupOnce('the same snapshot again');
  time(w, '24-hour');  // every panel drawn again whole (redrawAll)
  setupOnce('a draw whole');
});

// The pages the help lines are read on: Overview's app.js tab with each of its panels opened, and Telemetry › Projects &
// Foremen, where v2 shows the machine's projects panel (the old Board had it on the Rules tab).
const PROJECTS = '?tab=overview&view=projects';
const OPENED = { overview: () => v2Open('overview'), projects: () => v2({ query: PROJECTS, open: ['machine'] }) };
// Each help line of the second table: [the panel, the page it is on (OPENED), the text]. Where it sits is checked
// apart (AT).
const HELP = [
  ['needs', 'overview', 'This list can be older than the belt. The Health panel shows the age of the data.'],
  ['belt', 'overview', 'Each card goes through Build, Review, Test, Land and Push. A project with Run the Test step Off has no Test. ▶ marks the step in work.'],
  ['belt', 'overview', 'The count is cards building, of the Cards at once limit in Rules. Fix N is fix round N.'],
  ['belt', 'overview', 'The judge decides which review findings the builder must fix.'],
  ['board', 'overview', 'Rules that skip issues: Build issues and Never build, on the Rules page.'],
  ['rules-issues', 'overview', 'Select issues. Hold stops them. Queue lets Conveyor pick them. Order first builds them first.'],
  ['cost', 'overview', 'Dollars at list prices. ~ marks an estimate.'],
  ['metrics', 'overview', '90th: 9 of 10 cards were faster than this.'],
  ['metrics', 'overview', 'lead: issue opened to landed. cycle: card picked to landed. — means no data.'],
  ['metrics', 'overview', 'A blocked card stopped before it landed. It waits in the panel Needs you.'],
  ['declined', 'overview', 'The judge did not send these findings to the builder. P0 is the most serious level, P3 the least.'],
  ['lanes', 'overview', 'A lane is a worktree of the project for work outside the belt.'],
  ['machine', 'projects', 'A Foreman is a Claude Code session that watches one project and brings you what needs you.'],
  ['release', 'overview', 'A release needs release notes and a full test suite run with no failures on the newest commit of main. Release without tests needs only the notes.'],
  ['board-push', 'overview', 'With the rule Auto-push landed cards On (Rules page), Conveyor pushes each card by itself.'],
  ['board-push', 'overview', 'Push landed tests main, then pushes the landed cards. A green run of the same commit is not run again. A failed case that passed its one rerun does not stop the push.'],
];
// Where a line sits: the element just before it (or, for beforeend, its parent), as a selector the element matches.
const AT = {
  'This list can be older than the belt. The Health panel shows the age of the data.': ['previous', '.behind'],
  'Each card goes through Build, Review, Test, Land and Push. A project with Run the Test step Off has no Test. ▶ marks the step in work.': ['previous', '.panel-head'],
  'The count is cards building, of the Cards at once limit in Rules. Fix N is fix round N.': ['previous', '.help-line'],
  'The judge decides which review findings the builder must fix.': ['previous', '.review-judge-at'],
  'Rules that skip issues: Build issues and Never build, on the Rules page.': ['parent', 'details.board-meanings'],
  'Select issues. Hold stops them. Queue lets Conveyor pick them. Order first builds them first.': ['previous', '.board-from'],
  '90th: 9 of 10 cards were faster than this.': ['previous', '[data-tile="cycle"] .tile-sub'],
  'lead: issue opened to landed. cycle: card picked to landed. — means no data.': ['previous', 'h3.group-title'],
  'A blocked card stopped before it landed. It waits in the panel Needs you.': ['previous', 'figcaption.group-title'],
  'A Foreman is a Claude Code session that watches one project and brings you what needs you.': ['previous', 'h3.group-title'],
  'With the rule Auto-push landed cards On (Rules page), Conveyor pushes each card by itself.': ['previous', '.board-push-why'],
};
const lines = (w, id) => Array.from(shown(w, id).querySelectorAll('p.board-from.help-line'), (p) => p.textContent);
const time = (w, value) => { const r = $(w, `#customize input[name="choice-time"][value="${value}"]`); r.checked = true; r.dispatchEvent(new w.Event('change', { bubbles: true })); };
// Each help line of the tab once, at its place (AT), as the page is now (after: which draw it follows).
const helpOnce = (w, tab, after) => {
  for (const [id, , text] of HELP.filter((x) => x[1] === tab)) {
    assert.equal(lines(w, id).filter((x) => x === text).length, 1, `after ${after}, #panel-${id} draws "${text}" once: ${JSON.stringify(lines(w, id))}`);
    const p = Array.from(shown(w, id).querySelectorAll('p.help-line')).find((x) => x.textContent === text);
    const [rel, sel] = AT[text] || ['previous', '.panel-head'];
    const by = rel === 'parent' ? p.parentElement : p.previousElementSibling;
    assert.ok(by && by.matches(sel), `after ${after}, #panel-${id}: "${text}" sits ${rel === 'parent' ? 'in' : 'after'} ${sel}, not ${by && by.outerHTML.slice(0, 80)}`);
  }
};
const helpCase = (tab) => () => {
  const w = OPENED[tab]();  // each panel opened: a collapsed panel draws no help line
  const d = one();
  deliver(w, d);
  const ids = [...new Set(HELP.filter((x) => x[1] === tab).map(([id]) => id))];
  const renders = new Map(ids.map((id) => [id, Number(shown(w, id).dataset.renders)]));
  next(w, d);  // the same snapshot again: each panel's same(), not drawn whole
  for (const id of ids) assert.equal(Number(shown(w, id).dataset.renders), renders.get(id), `${id} was not drawn whole for the same snapshot`);
  helpOnce(w, tab, 'the same snapshot again');
  time(w, '24-hour');  // every panel drawn again whole (redrawAll)
  for (const id of ids) assert.ok(Number(shown(w, id).dataset.renders) > renders.get(id), `${id} was drawn again`);
  helpOnce(w, tab, 'a draw whole');
};
// Bug it catches: a help line missing, drawn twice after a second draw of the same snapshot (or after a draw whole),
// or put under another part than the one it explains.
test('Overview: each help line of the table is drawn once, under its part, after two draws of the same snapshot', helpCase('overview'));
test('Projects & Foremen: the Foremen help line is drawn once, under its heading, after two draws of the same snapshot', helpCase('projects'));

// Bug it catches: a panel file whose help is not a list of [selector, 'afterend' or 'beforeend', text] taken as it is,
// so a line goes to a place the page does not draw it in, or with no text; the page refuses it and names the panel.
test('a panel\'s help lines: any other shape is refused with the panel\'s name', () => {
  const w = v2();
  const mod = (help) => ({ id: 'zz-help', title: 'Help check', help, render() {}, empty() {}, error() {}, isEmpty: () => false });
  for (const bad of ['a line', [['.panel-head', 'afterend']], [['.panel-head', 'afterbegin', 'A line.']], [['', 'afterend', 'A line.']], [['.panel-head', 'afterend', '']],
    [['.panel-head', 'afterend', 'A line.'], 'a line']]) {
    assert.throws(() => w.DASH_APP.panel(mod(bad)), /panel zz-help: help is a list of \[selector, 'afterend' or 'beforeend', text\]/, `help ${JSON.stringify(bad)} is refused`);
  }
});

// Bug it catches: a help line on a panel that has no data: an empty panel or one in its error state says what is
// wrong and nothing more. Declined and Lanes are empty; every other panel with a help line is in error. On v2 the belt
// with no card stays drawn (its count, its List | Stages toggle and an empty state inside: panels/belt.js isEmpty), so
// it is not one of them.
test('a panel with no data, empty or in error, has no help line', () => {
  const d = one();
  d.panels.declined.data = { ...d.panels.declined.data, lines: [], rest: [] };
  d.panels.lanes.data = { ...d.panels.lanes.data, records: [] };
  for (const id of ['needs', 'cost', 'metrics', 'release', 'board', 'machine', 'rules']) d.panels[id] = { error: 'GitHub did not answer', data: null };
  for (const tab of ['overview', 'projects']) {
    const w = OPENED[tab]();  // each panel opened: a collapsed one would stay in its loading state
    deliver(w, d);
    for (const [id] of HELP.filter((x) => x[1] === tab && x[0] !== 'belt')) {
      assert.ok(['empty', 'error'].includes(shown(w, id).dataset.state), `#panel-${id} is ${shown(w, id).dataset.state}`);
      assert.deepEqual(lines(w, id), [], `#panel-${id} in its ${shown(w, id).dataset.state} state has no help line`);
    }
  }
});

// Bug it catches: a help line under a part of a drawn panel that has no data: the Foremen heading over the line that
// says they could not be read, All open issues with no issue, the chart of why cards stopped with no blocked card, and
// Needs you while no snapshot is behind its card records.
const PART_HELP = {
  overview: [['needs', 'This list can be older than the belt. The Health panel shows the age of the data.'],
    ['rules-issues', 'Select issues. Hold stops them. Queue lets Conveyor pick them. Order first builds them first.'],
    ['metrics', 'A blocked card stopped before it landed. It waits in the panel Needs you.']],
  projects: [['machine', 'A Foreman is a Claude Code session that watches one project and brings you what needs you.']],
};
const noPartData = (tab) => () => {
  const d = one();
  delete d.panels.needs.data.behind;
  d.panels.rules.data.open.issues = [];
  d.panels.metrics.data.records[0].week = { ...d.panels.metrics.data.records[0].week, blocked: 0, blocks: {} };
  Object.assign(d.panels.machine.data, { foremen: null, foremenError: 'conveyor/host.json records are not understood' });
  const w = v2(tab === 'projects' ? { query: PROJECTS } : { tab });
  deliver(w, d);
  for (const [id, text] of PART_HELP[tab]) {
    // All open issues starts closed and a closed panel is not drawn: open each panel in the view that shows it, or an
    // undrawn or hidden body meets the check.
    shown(w, id);
    assert.ok(Number(expand(w, id).dataset.renders) > 0, `#panel-${id} is drawn`);
    assert.ok(!lines(w, id).includes(text), `#panel-${id} (${shown(w, id).dataset.state}) has no line "${text}": ${JSON.stringify(lines(w, id))}`);
  }
};
test('Overview: a part with no data (no snapshot behind, no open issue, no blocked card) has no help line', noPartData('overview'));
test('Projects & Foremen: the Foremen that could not be read have no help line', noPartData('projects'));

// Bug it catches: the note under "Pause <project> after current" (Pause and stop, in Live Floor's On the Belt) hidden
// at desktop width, as it was before at each width but a phone's. The page has index.html's stylesheet,
// ct-shell.css; jsdom applies no @media rule, so what shows is what a desktop shows. The old Board's note under "Pause
// all projects" (its head) is not checked: v2's Machine Pulse hides it at each width (ct-shell.css, #pulse-pop .machine).
test('at desktop width the note under Pause <project> after current shows', () => {
  const w = v2({ width: 1440 });
  deliver(w, one());
  const st = w.document.createElement('style'); st.textContent = css; w.document.head.append(st);
  const n = shown(w, 'board-loop').querySelector('.board-bar .phone-note');
  assert.match(n.textContent, /^Pause after current: /);
  for (let e = n; e; e = e.parentElement) assert.notEqual(w.getComputedStyle(e).display, 'none', `${e.className || e.tagName} of the note "${n.textContent.slice(0, 40)}" shows`);
  // A stylesheet rule with no layout to measure in jsdom: a help line is at most 80 characters wide.
  assert.match(css, /\n\.help-line \{ max-width: 80ch;/);
});

// Bug it catches: the head tiles' longer labels ("Cost per landed card", "Waiting to build") making a tile end past
// the head line at a tablet width: fitHead measures the tiles as drawn and drops whole tiles until the rest fit.
// jsdom lays nothing out: a tile is as wide as its longer line, its label or its figure, at 8 px a character, plus 24 px.
test('at a head line 760px wide, no tile\'s right edge is past the head line\'s right edge', () => {
  const w = v2({ width: 760 });
  deliver(w, one());
  const box = $(w, '#stats');
  Object.defineProperty(box, 'clientWidth', { configurable: true, get: () => 760 });
  const width = (t) => 24 + 8 * Math.max(t.querySelector('.stat-label').textContent.length, t.querySelector('.stat-fig').textContent.trim().length);
  for (const t of tiles(w)) t.getBoundingClientRect = () => ({ left: 0, top: 0, right: width(t), bottom: 40, width: width(t), height: 40 });
  w.dispatchEvent(new w.Event('resize'));
  assert.ok(tiles(w).reduce((s, t) => s + width(t), 0) > 760, 'the seven tiles with their new labels do not all fit: the case tests the fit');
  let right = 0;
  for (const t of tiles(w).filter((x) => !x.hidden)) {
    right += width(t);
    assert.ok(right <= 760, `the tile ${t.dataset.stat} ends at ${right}px, past the head line's 760px: ${shownTiles(w).join()}`);
  }
  assert.ok(shownTiles(w).includes('today'), `Cost today always shows: ${shownTiles(w).join()}`);
  // Up to 1100px Needs you is the top row's pill alone, with no tile (issue 2959, parts/ct-top.js place()).
  assert.ok(!shownTiles(w).includes('needs'), `no Needs you tile at 760px: ${shownTiles(w).join()}`);
});
