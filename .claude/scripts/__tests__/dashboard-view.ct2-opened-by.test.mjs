// SPDX-License-Identifier: Apache-2.0
// Issues by who opened them, on Control Tower v2's page (index.html): the submitter chip (`You`, `@login · collaborator`,
// `@login · outside`), Open Issues' Opened by filter, sort and column, the three start rows of Rules' Picking group,
// and Needs you's walk-through of the held issues of others, in the Action Dock. Shared setup:
// dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, settle, full, act, panel, P, issuesP, ruled, cases } from './dashboard-view.helpers.mjs';
import { v2, $, shown, showAt } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

const YOU = { login: 'owner', role: 'you', pastContributor: false };
const PAT = { login: 'pat', role: 'collaborator', pastContributor: false };
const SAM = { login: 'sam', role: 'outside', pastContributor: true };
// One snapshot of every view: held #76 (sam's), #35 (pat's, by a label), #77 (yours); open #90 with no by; Needs
// you's held #50 (pat's), #51 (sam's, a label also holds it).
function opened() {
  const d = full();
  const r = d.panels.rules.data;
  r.control = { ...r.control, held: [76, 77] };
  const [h76, h35] = r.open.held;
  Object.assign(h76, { by: SAM });
  Object.assign(h35, { by: PAT });
  r.open.held.push({ repo: 'sample', card: null, issue: 77, title: 'Parked', url: `${P}/77`, priority: 'P3', labels: [], reasons: [{ kind: 'you' }], by: YOU });
  r.open.issues = [
    { issue: 76, title: 'Split the PROD stack', priority: 'P1', labels: [], created: '2026-11-01T00:00:00Z', by: SAM },
    { issue: 35, title: 'Copy tweak', priority: 'P2', labels: [], created: '2026-11-01T00:00:00Z', by: PAT },
    { issue: 77, title: 'Parked', priority: 'P3', labels: [], created: '2026-11-01T00:00:00Z', by: YOU },
    { issue: 90, title: 'Unknown', priority: 'P3', labels: [], created: '2026-11-01T00:00:00Z' },
  ];
  d.panels.needs.data.cards.opened = [
    { repo: 'sample', issue: 50, title: 'From a teammate', url: `${P}/50`, priority: 'P2', by: PAT, holds: [] },
    { repo: 'sample', issue: 51, title: 'From a stranger', url: `${P}/51`, priority: 'P1', by: SAM, from: 'sam', holds: ['awaiting-deploy'] },
  ];
  return d;
}
const chipsOf = (el) => Array.from(el.querySelectorAll('.chip'), (c) => [c.textContent, c.className.replace('chip chip-', '')]);
// Needs you's Issues from others group, as the dock shows it (shown() throws when the page hides the panel).
const walk = (w) => shown(w, 'needs').querySelector('[data-group="opened"]');
// v2's page on Live Floor, with Needs you in its dock, and the snapshot d.
const dockPage = (d) => { const w = v2({ tab: 'overview', reducedMotion: true }); deliver(w, d); return w; };

// Bug it catches: the open issues list could not show only the issues of one group, nor keep that through a reload.
test('v2 Open Issues: the Opened by filter from the address shows only its issues, the column says who, and the sort orders by it', () => {
  const w = v2({ query: '?tab=overview&view=issues&iby=collaborator' });
  deliver(w, opened());
  const rows = () => Array.from(issuesP(w).querySelectorAll('.rules-issue'), (r) => Number(r.dataset.issue));
  assert.equal(act(issuesP(w), 'iby').value, 'collaborator', 'the filter read from the address');
  assert.deepEqual(rows(), [35], 'iby=collaborator: pat\'s issue alone');
  assert.deepEqual(chipsOf(issuesP(w).querySelector('[data-issue="35"] .rules-by-col')), [['@pat · collaborator', 'info']]);
  const by = act(issuesP(w), 'iby');
  by.value = '';
  by.dispatchEvent(new w.Event('change'));
  assert.equal(new URL(w.location.href).searchParams.get('iby'), null);
  assert.equal(issuesP(w).querySelector('[data-issue="90"] .rules-by-col').textContent, 'opened by: not known');
  const sort = act(issuesP(w), 'isort');
  sort.value = 'opened';
  sort.dispatchEvent(new w.Event('change'));
  assert.deepEqual(rows(), [76, 35, 77, 90], 'outside, collaborators, you, then not known');
  const pick = act(issuesP(w), 'iby');
  pick.value = 'outside';
  pick.dispatchEvent(new w.Event('change'));
  assert.equal(new URL(w.location.href).searchParams.get('iby'), 'outside', 'kept in the address for a reload');
  assert.deepEqual(rows(), [76]);
});

// Bug it catches: Rules had one start row for every issue; a collaborator's start was set nowhere on the Board.
test('v2 Rules › Picking: Your issues, Collaborators\' issues (sends start collaborator) and Outside issues (Held, sends nothing)', async () => {
  const w = v2({ query: '?tab=rules&view=rules' });
  const d = opened();
  d.panels.rules.data.control.startCollaborator = 'held';
  deliver(w, d);
  ruled(w).querySelector('[data-act="rules-set-queue"]').click();
  const rules = panel(w, 'rules');
  const row = (k) => rules.querySelector(`.rules-row[data-rule="${k}"]`);
  assert.equal(row('start-collaborator').closest('[hidden]'), null, 'the Picking rows are in view');
  assert.match(row('start').textContent, /^Your new issues start in/);
  assert.match(row('start-collaborator').textContent, /^Collaborators' issues start in/);
  assert.match(row('start-outside').textContent, /^Outside issues.*always starts held/);
  assert.deepEqual(['start-collaborator-queue', 'start-collaborator-held'].map((a) => act(rules, a).getAttribute('aria-pressed')), ['false', 'true']);
  act(rules, 'start-outside-held').click();
  await settle();
  assert.deepEqual(w.posts, [], 'the Held part of Outside issues sends nothing');
  assert.equal(act(rules, 'start-outside-held').getAttribute('aria-pressed'), 'true');
  act(rules, 'start-collaborator-queue').click();
  await settle();
  assert.deepEqual(w.posts.map((p) => [p.url, p.body.action, p.body.args]), [['control', 'start', ['collaborator', 'queue']]]);
});

// Bug it catches: the held issues of others waited in no list the owner reads; the walk-through must release exactly
// the issue it shows, and the Needs you tile must count the item.
test('v2 Needs you: N issues from others wait for your yes, the tile counts it, and Queue #N releases exactly that issue', async () => {
  const w = dockPage(opened());
  assert.match(walk(w).textContent, /2 issues from collaborators and outside wait for your yes/);
  assert.equal($(w, '#stats .stat[data-stat="needs"] .stat-value').textContent, '3', 'one waiting card, one blocked card and this item');
  act(walk(w), 'walk-read').click();
  assert.match(walk(w).textContent, /Issue 1 of 2\./);
  assert.deepEqual(chipsOf(walk(w)).map((c) => c[0]), ['P2', '@pat · collaborator']);
  act(walk(w), 'walk-queue').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => p.body), [{ action: 'release', args: ['50'], repo: 'sample' }], 'Queue #50 releases #50 alone');
  assert.match(walk(w).textContent, /Issue 2 of 2\..*Queue #51/);
  assert.match(walk(w).textContent, /Queued #50\./);
  act(walk(w), 'walk-next').click();
  assert.match(walk(w).textContent, /That was the last of the 2 issues\./);
  assert.equal(w.posts.length, 1, 'Next queues nothing');
  act(walk(w), 'walk-stop').click();
  act(walk(w), 'walk-later').click();
  assert.equal(panel(w, 'needs').querySelector('[data-group="opened"]').hidden, true, 'Later puts the item off');
});

// Bug it catches: Queue #51 said "Queued #51." while the label awaiting-deploy still kept #51 out of the queue.
test('v2 Needs you: Queue #N on an issue a label also holds says the label still keeps it out of the queue', async () => {
  const w = dockPage(opened());
  act(walk(w), 'walk-read').click();
  act(walk(w), 'walk-next').click();
  act(walk(w), 'walk-queue').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => p.body), [{ action: 'release', args: ['51'], repo: 'sample' }]);
  assert.match(walk(w).textContent, /Released #51 from your hold\. The label awaiting-deploy still keeps it out of the queue\./);
  assert.doesNotMatch(walk(w).textContent, /Queued #51/);
});

// Bug it catches: a Next clicked while Queue #50 waited for its reply moved the walk on once, then the reply moved it
// on again, past an issue the owner never saw.
test('v2 Needs you: the reply to Queue #N does not move the walk on again after Next', async () => {
  const w = dockPage(opened());
  let answer = null;
  w.reply = { ok: true, status: 200, text: () => new Promise((r) => { answer = () => r('released'); }) };
  act(walk(w), 'walk-read').click();
  act(walk(w), 'walk-queue').click();
  await settle();
  act(walk(w), 'walk-next').click();
  assert.match(walk(w).textContent, /Issue 2 of 2\..*Queue #51/);
  answer(); await settle(); await settle();
  assert.match(walk(w).textContent, /Issue 2 of 2\..*Queue #51/, 'the walk still shows #51, not its end');
  assert.match(walk(w).textContent, /Queued #50\./);
});

// Bug it catches: after Show moved to another project, the walk-through still showed a project's issue out of view,
// and its Queue still released it.
test('v2 Needs you: a change of Show ends the walk-through', () => {
  const d = opened();
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  const w = dockPage(d);
  act(walk(w), 'walk-read').click();
  assert.match(walk(w).textContent, /Issue 1 of 2\./);
  showAt(w, 'widgetshop');
  assert.equal(act(panel(w, 'needs'), 'walk-queue'), null, 'no Queue #N for a project Show hides');
  showAt(w, 'sample');
  assert.match(walk(w).textContent, /2 issues from collaborators and outside wait for your yes/, 'the walk-through ended');
});
