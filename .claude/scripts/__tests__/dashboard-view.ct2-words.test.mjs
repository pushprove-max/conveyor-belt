// SPDX-License-Identifier: Apache-2.0
// Control Tower v2 (index.html), issue 415 (the Board UX audit's UX5, UX8 and UX37): a message for what cannot be read
// says what is not seen and the one thing to try, in the Board's words; a reason an issue is not built leads to where
// it is changed; an empty queue says what is held; a session's action is said in words, its command on tap. Shared
// setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, full, panel, bcard, column, rulesP, withOpen, OPEN, clone, P, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const at = (view, more = '') => v2({ query: `?tab=${view === 'rules' ? 'rules' : 'overview'}&view=${view}${more}` });

// Bug: a control record that did not read said "The control record on the host did not read" (Rules), "Control
// record unreadable" (the Board's state) and "Its control record was not read: no control here" (Projects). And a
// record that does not read (control null: the machine answered) is not an unreachable machine: telling the reader to
// restart, which cannot repair it, was the wrong one thing to try.
test('settings the build machine could not read: Rules, the Board and Projects say so in plain words, with what to try', () => {
  const d = full();
  d.panels.rules.data.control = null;
  d.panels.board.data.state = 'control record unreadable';
  Object.assign(d.panels.machine.data.projects[0], { state: 'control record unreadable', mode: null });
  const r = at('rules');
  deliver(r, d);
  assert.equal(rulesP(r).querySelector('.rules-side .warn-note').textContent,
    "Conveyor could not read its settings on the build machine. You cannot see or change the rules here, and Conveyor picks no new card. Run Conveyor's control command on the build machine: it says what is wrong.");
  const c = at('active');
  deliver(c, d);
  assert.equal(panel(c, 'board-loop').querySelector('.board-state .chip').textContent, 'Settings not read');
  const m = at('projects');  // Telemetry › Projects & Foremen: the machine's projects panel
  deliver(m, d);
  const p = panel(m, 'machine').querySelector('.project');
  assert.equal(p.querySelector('.project-head .chip').textContent, 'Settings not read');
  assert.equal(p.querySelector('.unknown').textContent, "Conveyor could not read its settings on the build machine, so it picks no new card. Run Conveyor's control command on the build machine: it says what is wrong.");
  for (const x of [r, c, m]) assert.doesNotMatch(x.document.body.textContent, /control record/i);
  assert.doesNotMatch(rulesP(r).querySelector('.rules-side').textContent + p.textContent, /cannot reach|Restart/, 'a restart cannot repair settings that do not read');
});

// UX8: each reason leads to where it is changed. Bug: "Skipped by rule" named the rule with no way to it, and "Waits on
// #20" named the issue as plain text.
test('Held & Queued: a rule-skipped card links to Rules, which opens the Rules view; a waiting card links to each issue it waits on', () => {
  const wait = { repo: 'sample', issue: 44, title: 'Second half', url: `${P}/44`, priority: 'P2', labels: [], reasons: [{ kind: 'waits', waitsFor: [20, 22] }] };
  const w = at('board');
  deliver(w, withOpen({ count: 10, split: { ...OPEN.split, labelOrRule: 4 }, held: clone(OPEN.held).concat([wait]) }));
  const chip = bcard(w, 44).querySelector('[data-reason="waits"]');
  assert.equal(chip.textContent, 'Waiting on #20, #22');
  assert.deepEqual(Array.from(chip.querySelectorAll('a.issue'), (a) => a.href), [`${P}/20`, `${P}/22`], 'each issue it waits on is a link to it');
  const link = bcard(w, 23).querySelector('a[data-act="rules-open"]');
  assert.equal(link.closest('.board-why').textContent, 'Skipped by a rule: change it in Rules to queue it.');
  link.click();
  assert.deepEqual(Array.from(w.document.querySelectorAll('#top-nav [aria-current="page"]'), (b) => b.dataset.nav), ['rules'], 'the link opens the Rules destination');
  assert.equal(new URL(w.location.href).searchParams.get('view'), 'rules', 'at its Rules view, whichever view was picked before (parts/rules-studio.js)');
});

// UX21. Bug: the Board's Queue column said a bare "Nothing is queued." with issues held, not saying whether issues are
// held.
test('an empty queue says how many issues are held and links to Held', () => {
  const d = withOpen();
  Object.assign(d.panels.board.data, { queue: [], waits: [] });
  const c = at('board');
  deliver(c, d);
  const held = column(c, 'held').querySelectorAll('.bcard').length;
  const line = column(c, 'queue').querySelector('.board-queue-empty');
  assert.equal(line.textContent, `Nothing queued. Holds keep ${held} issues back: see Held.`);
  assert.equal(line.querySelector('a[data-act="held-see"]').getAttribute('href'), '#board-col-held');
});

// UX5, live check. Bug: Health showed "the usage read failed (rate limited (429); retry after 3536 s); showing the last
// reading" and "origin/main could not be fetched: and the repository exists."
test('Health: a refused usage read and a failed fetch of main are said in plain words', () => {
  const d = full(), hd = d.panels.health.data;
  hd.accounts = { error: null, list: [{ machine: null, name: 'default', email: 'noreply@example.com', usedPct: null, fiveHourPct: null, resetsAt: null,
    readAt: null, error: 'rate limited (429); retry after 3536 s', usedFor: ['not used by the Conveyor'] }] };
  hd.update = { checkedAt: hd.update ? hd.update.checkedAt : null, head: 'abc1234', error: "origin/main could not be fetched: fatal: 'origin' does not appear to be a git repository", moved: null };
  const w = at('health');
  deliver(w, d);
  // The page's words, less the closed "Raw error" folds that hold an error as the host gave it.
  const page = panel(w, 'health').cloneNode(true);
  page.querySelectorAll('details.output').forEach((d) => d.remove());
  const text = page.textContent;
  assert.ok(text.includes('the usage server asked for a pause; try again in 58 min'), text);
  assert.ok(text.includes('The Board could not get main from GitHub.'), text);
  assert.doesNotMatch(text, /rate limited|retry after|origin\/main could not/);
});

// UX37: a session's action in words; the command, path or pattern itself on tap. A word the stream sends ("thinking")
// is shown as it is. On v2 the tap opens Live Activity (parts/belt-inspect.js), whose terminal box holds the action
// whole after its line number, 1.
test('On the Belt: a session\'s action is said as the kind of work, its full text on tap', () => {
  const said = (action) => {
    const d = full();
    d.panels.belt.data.cards[0].live = { turns: 3, lastOutputAt: d.updatedAt, action };
    const w = at('active');
    deliver(w, d);
    // The live line is in the card's Card Inspector (the row shows none).
    panel(w, 'belt').querySelector('li[data-key="sample:c3-63"] [data-act="inspect"]').click();
    const el = w.document.querySelector('#card-inspect .insp-live .live-action');
    el.click();
    return [el.textContent, w.document.querySelector('#live-activity .term-body').textContent.replace(/^1/, '')];
  };
  assert.deepEqual(said('command: npm test'), ['now: running a command', 'command: npm test'], 'a Codex review\'s command');
  assert.deepEqual(said('Edit: .claude/dashboard/app.js'), ['now: changing the code', 'Edit: .claude/dashboard/app.js']);
  assert.deepEqual(said('Grep: verdictSaid'), ['now: reading the code', 'Grep: verdictSaid']);
  assert.deepEqual(said('TodoWrite: plan'), ['now: using TodoWrite', 'TodoWrite: plan'], 'a tool not named is said by its name');
  assert.deepEqual(said('Bash'), ['now: running a command', 'Bash'], 'a tool called with nothing named');
  assert.deepEqual(said('thinking'), ['now: thinking', 'thinking']);
  assert.deepEqual(said('writing'), ['now: writing', 'writing'], 'a word is not taken for the Write tool');
});
