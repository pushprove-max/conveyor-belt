// SPDX-License-Identifier: Apache-2.0
// jsdom tests of a belt card that waits for its check on GitHub, or whose fix repairs a failed one (panels/belt.js,
// parts/belt-inspect.js). Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { cases, deliver, next, full, iso, settle, T0, openedBy } from './dashboard-view.helpers.mjs';
import { v2, shown, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const RUN = 'https://github.com/example/app/actions/runs/1002';

// The belt with its first card as change makes it; row() is that card's row now.
function belt(change) {
  const w = v2({ query: '?tab=live&view=active' }), d = full(), c = d.panels.belt.data.cards[0];
  change(c);
  deliver(w, d);
  return { w, d, c, row: () => shown(w, 'belt').querySelector(`li[data-key*="${c.card}"]`) };
}
const waits = (c) => Object.assign(c, { step: 'github', acts: ['github', 'shut'], track: { ...c.track, label: '' },
  live: { step: 'github', turns: 0, action: 'waiting on GitHub checks (build.yml)', lastOutputAt: null, actionAt: null,
    github: { workflow: 'build.yml', commit: '4e1b7d0'.padEnd(40, '0'), url: RUN, startedAt: iso(T0 - 370000), jobs: { done: 2, of: 3 } } } });
const buttons = (row) => Array.from(row.querySelectorAll('.card-acts .btn'), (b) => b.textContent);
const github = (box) => Array.from(box.querySelectorAll('.card-acts button')).find((b) => b.textContent === 'Open on GitHub');

// Bugs caught: a card that waits on GitHub showed no run, commit, time, jobs or place, or no way to the run; Land
// without it sent its command on the first click, or sent another one.
test('On the belt: a card that waits on GitHub shows its run, and Land without it sends one command on the second click', async () => {
  const { w, c, row } = belt(waits);
  await settle(); // the page has read who the user is
  assert.ok(Array.from(row().querySelectorAll('.chip'), (x) => x.textContent).includes('Waiting on GitHub'));
  assert.equal(row().querySelector('.github-line').textContent,
    'build.yml on 4e1b7d0 · 6 min so far · 2 of 3 jobs done · uses no place on the belt');
  assert.deepEqual(buttons(row()), ['Inspect', 'Open on GitHub', 'Land without it', 'Stop & keep']);
  assert.deepEqual(openedBy(w, github(row())), [[RUN, '_blank', 'noopener']]);
  const sent = () => w.posts.filter((p) => p.url === 'control').map((p) => p.body);
  row().querySelector('[data-act="skip-github"]').click();
  assert.deepEqual(sent(), []);
  assert.match(row().querySelector('[data-act="skip-github"]').textContent, /^Click again: .*without it$/);
  row().querySelector('[data-act="skip-github"]').click();
  await settle();
  assert.deepEqual(sent(), [{ action: 'skip-github', args: [c.card], repo: c.repo }]);
});

// Bugs caught: a user who is no admin saw a button that the server refuses; the card's Inspector kept the actions it
// drew before GitHub listed the run, with no button to open it.
test('On the belt: Land without it is an admin\'s alone, and the Inspector gets Open on GitHub once GitHub lists the run', async () => {
  const { w, d, c, row } = belt((x) => { waits(x).live.github.url = ''; });
  await settle();
  w.DASH_APP.update.setMe({ role: 'member' });
  assert.deepEqual(buttons(row()), ['Inspect', 'Stop & keep']);
  row().querySelector('[data-act="inspect"]').click();
  $(w, '#card-inspect .insp-tabs [data-tab="seats"]').click();
  assert.equal(github($(w, '#card-inspect')), undefined);
  assert.match($(w, '#card-inspect .github-line').textContent, /GitHub has not listed the run yet/);
  const then = structuredClone(d);
  then.panels.belt.data.cards.find((x) => x.card === c.card).live.github.url = RUN;
  next(w, then);
  assert.deepEqual(openedBy(w, github($(w, '#card-inspect'))), [[RUN, '_blank', 'noopener']]);
  assert.equal($(w, '#card-inspect [data-act="skip-github"]'), null);
});

// Bug caught: a card in the fix of a failed run did not say which job and step failed.
test('On the belt: a card whose fix repairs a failed run names the job, the step and the round', () => {
  const { row } = belt((c) => Object.assign(c, { step: 'fix', acts: ['shut'], live: null,
    githubFix: { workflow: 'build.yml', job: 'windows', jobStep: 'npm run build', fixRound: 1, fixRounds: 3, url: RUN } }));
  const pill = Array.from(row().querySelectorAll('.chip')).find((x) => x.textContent === 'Fixing');
  assert.ok(pill && pill.classList.contains('chip-warn'));
  assert.equal(row().querySelector('.github-line').textContent,
    'build.yml failed: the job windows stopped at "npm run build". A fix session has the log. Fix 1 of 3.');
  assert.deepEqual(buttons(row()), ['Inspect', 'Open on GitHub', 'Stop & keep']);
});
