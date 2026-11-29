// SPDX-License-Identifier: Apache-2.0
// Issues by who opened them on the Board: the submitter chip (`You`, `@login · collaborator`, `@login · outside`), the
// Queue panel's Opened by filter, the held list's Opened by groups, the open issues' Opened by filter, sort and column,
// the three start rows of Rules › Picking, and Needs you's walk-through of the held issues of others.
// Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, deliver, settle, full, act, panel, P, heldP, issuesP, groupsOf, groupEl, rowsOf, tabBtn, cases, pickProject } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);

const YOU = { login: 'owner', role: 'you', pastContributor: false };
const PAT = { login: 'pat', role: 'collaborator', pastContributor: false };
const SAM = { login: 'sam', role: 'outside', pastContributor: true };
// One snapshot of every view: queued #20 (yours, a follow-up of pat's issue), #21 (pat's), #22 (sam's, released);
// built, waiting for the deploy, #60 (sam's) and #61 (yours); held #76 (sam's), #35 (pat's, by a label), #77 (yours); open #90 with no by; Needs you's held #50 (pat's), #51 (sam's,
// a label also holds it).
function opened() {
  const d = full();
  const q = d.panels.queue.data;
  q.next = [
    { repo: 'sample', issue: 20, title: 'Mine', url: `${P}/20`, priority: 'P1', by: YOU, from: 'pat' },
    { repo: 'sample', issue: 21, title: 'Teammate', url: `${P}/21`, priority: 'P2', by: PAT },
    { repo: 'sample', issue: 22, title: 'Stranger', url: `${P}/22`, priority: 'P2', by: SAM },
  ];
  q.waiting = [];
  q.awaitingDeploy = [
    { repo: 'sample', issue: 60, title: 'Built for a stranger', url: `${P}/60`, since: null, by: SAM },
    { repo: 'sample', issue: 61, title: 'Built for me', url: `${P}/61`, since: null, by: YOU },
  ];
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
const queueRows = (w) => Array.from(panel(w, 'queue').querySelectorAll('.queue-next > li'), (li) => li.querySelector('.issue').textContent);
const walk = (w) => panel(w, 'needs').querySelector('[data-group="opened"]');

// Bug it catches: the Queue panel did not say who opened a queued issue, so an outside issue the owner released looked
// like their own; and its Opened by filter must leave only that group's rows.
test('Queue: each row has the submitter chip in its tone, released by you and from @login, and Opened by shows only its group', () => {
  const w = boot();
  deliver(w, opened());
  const row = (n) => panel(w, 'queue').querySelector(`.queue-next > li:nth-child(${n})`);
  assert.deepEqual(chipsOf(row(1)).slice(1), [['You', 'quiet'], ['from @pat', 'info']], 'your follow-up of pat\'s issue (#20)');
  assert.deepEqual(chipsOf(row(2)).slice(1), [['@pat · collaborator', 'info']], 'pat\'s issue (#21)');
  assert.deepEqual(chipsOf(row(3)).slice(1), [['@sam · outside · past contributor', 'bad'], ['released by you', 'quiet']], 'sam\'s issue (#22), queued only by your release');
  const seg = Array.from(panel(w, 'queue').querySelectorAll('.queue-by button'), (b) => [b.textContent, b.getAttribute('aria-pressed')]);
  assert.deepEqual(seg, [['All (5)', 'true'], ['You (2)', 'false'], ['Collaborators (1)', 'false'], ['Outside (2)', 'false']]);
  act(panel(w, 'queue'), 'queue-by-outside').click();
  assert.deepEqual(queueRows(w), ['#22'], 'Outside shows sam\'s issue alone');
  assert.equal(act(panel(w, 'queue'), 'queue-by-outside').getAttribute('aria-pressed'), 'true');
  act(panel(w, 'queue'), 'queue-by-you').click();
  assert.deepEqual(queueRows(w), ['#20'], 'You shows your issue alone');
});

// Bug it catches: the Built, waiting for your PROD deploy group ignored Opened by, so sam's built issue stayed listed
// under You, and its rows had no submitter chip.
test('Queue: the Built group has the submitter chip on each row and Opened by shows only its group', () => {
  const w = boot();
  deliver(w, opened());
  const built = () => panel(w, 'queue').querySelector('details.queue-group[data-group="built"]');
  const rows = () => Array.from(built().querySelectorAll('ul > li'), (li) => [li.querySelector('.issue').textContent, chipsOf(li)]);
  assert.deepEqual(rows(), [['#60', [['@sam · outside · past contributor', 'bad'], ['released by you', 'quiet']]], ['#61', [['You', 'quiet']]]]);
  act(panel(w, 'queue'), 'queue-by-you').click();
  assert.deepEqual(rows(), [['#61', [['You', 'quiet']]]], 'You shows your built issue alone');
  act(panel(w, 'queue'), 'queue-by-collaborator').click();
  assert.equal(built(), null, 'Collaborators has no built issue, so no Built group');
});

// Bug it catches: the held list mixed outside issues with the owner's, so one could be queued unread; Opened by is the
// default, outside first, and its outside and collaborator groups offer Read and queue… in place of Queue all. A group
// only a label holds (pat's #35) has no issue for the walk-through, so it keeps Queue all: Read and queue… opened nothing.
test('Held list: grouped by Opened by by default (outside, collaborators, you), Read and queue… on the groups of others, and search by @login', () => {
  const w = boot({ tab: 'rules' });
  deliver(w, opened());
  assert.equal(act(heldP(w), 'held-by').value, 'opened');
  assert.deepEqual(groupsOf(w).map((g) => [g[0], g[1]]), [['Outside', 1], ['Collaborators', 1], ['You', 1]]);
  assert.ok(act(groupEl(w, 'Outside'), 'read-queue'), 'Outside (#76, held by you) offers Read and queue…');
  assert.equal(act(groupEl(w, 'Outside'), 'queue-all'), null, 'Outside has no Queue all');
  assert.equal(act(groupEl(w, 'Collaborators'), 'read-queue'), null, 'Collaborators (#35, held by a label only) has no Read and queue…');
  assert.ok(act(groupEl(w, 'Collaborators'), 'queue-all'), 'Collaborators keeps Queue all');
  assert.equal(act(groupEl(w, 'You'), 'read-queue'), null, 'your own group has Queue all');
  act(groupEl(w, 'You'), 'group').click();
  assert.deepEqual(chipsOf(groupEl(w, 'You').querySelector('[data-issue="77"]')), [['You', 'quiet']], 'a held row has the submitter chip');
  const search = act(heldP(w), 'held-search');
  search.value = '@sa';
  search.dispatchEvent(new w.Event('input'));
  assert.deepEqual(groupsOf(w).map((g) => g[0]), ['Outside'], 'the search @sa finds sam\'s issue');
  assert.deepEqual(rowsOf(groupEl(w, 'Outside')), [76]);
});

// Bug it catches: Read and queue… must open the walk-through on its own group: Outside reads sam's #51 alone.
test('Held list: Read and queue… on Outside opens Needs you\'s walk-through of the outside issues', () => {
  const w = boot({ tab: 'rules' });
  deliver(w, opened());
  act(groupEl(w, 'Outside'), 'read-queue').click();
  assert.equal(tabBtn(w, 'overview').getAttribute('aria-selected'), 'true', 'the page went to Needs you, on Overview');
  assert.match(walk(w).textContent, /Issue 1 of 1\./);
  assert.ok(walk(w).querySelector(`a[href="${P}/51"]`), 'the walk-through shows #51');
  assert.equal(new URL(w.location.href).searchParams.get('walk'), null, 'the address asks once');
});

// Bug it catches: the open issues list could not show only the issues of one group, nor keep that through a reload.
test('Open issues: the Opened by filter from the address shows only its issues, the column says who, and the sort orders by it', () => {
  const w = boot({ query: '?tab=rules&iby=collaborator' });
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
test('Rules › Picking: Your issues, Collaborators\' issues (sends start collaborator) and Outside issues (Held, sends nothing)', async () => {
  const w = boot({ tab: 'rules' });
  const d = opened();
  d.panels.rules.data.control.startCollaborator = 'held';
  deliver(w, d);
  const rules = panel(w, 'rules');
  const row = (k) => rules.querySelector(`.rules-row[data-rule="${k}"]`);
  assert.match(row('start').textContent, /^Your issues start in/);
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
// the issue it shows, and the top band must count the item.
test('Needs you: N issues from others wait for your yes, the top band counts it, and Queue #N releases exactly that issue', async () => {
  const w = boot({ reducedMotion: true });
  deliver(w, opened());
  assert.match(walk(w).textContent, /2 issues from collaborators and outside wait for your yes/);
  assert.equal(w.document.querySelector('#stats .stat[data-stat="needs"] .stat-value').textContent, '3', 'one waiting card, one blocked card and this item');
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
  assert.equal(walk(w).hidden, true, 'Later puts the item off');
});

// Bug it catches: Queue #51 said "Queued #51." while the label awaiting-deploy still kept #51 out of the queue.
test('Needs you: Queue #N on an issue a label also holds says the label still keeps it out of the queue', async () => {
  const w = boot({ reducedMotion: true });
  deliver(w, opened());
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
test('Needs you: the reply to Queue #N does not move the walk on again after Next', async () => {
  const w = boot({ reducedMotion: true });
  deliver(w, opened());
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

// Bug it catches: a second walk-through drawn with the same index and note as the first kept the first one's row, so
// its Queue button still released the outside issue (#51) while the Collaborators walk-through was asked for.
test('Held list: a second Read and queue… shows its own group, and its Queue sends its own issue', async () => {
  const w = boot({ tab: 'rules' });
  const d = opened();
  d.panels.rules.data.control.held.push(35);
  d.panels.rules.data.open.held.find((x) => x.issue === 35).reasons.push({ kind: 'you' });
  deliver(w, d);
  act(groupEl(w, 'Outside'), 'read-queue').click();
  assert.ok(walk(w).querySelector(`a[href="${P}/51"]`), 'the Outside walk-through shows #51');
  tabBtn(w, 'rules').click();
  act(groupEl(w, 'Collaborators'), 'read-queue').click();
  assert.ok(walk(w).querySelector(`a[href="${P}/50"]`), 'the Collaborators walk-through shows #50');
  act(walk(w), 'walk-queue').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => p.body), [{ action: 'release', args: ['50'], repo: 'sample' }], 'its Queue releases #50, not #51');
});

// Bug it catches: after Show moved to another project, the walk-through still showed a project's issue out of view,
// and its Queue still released it.
test('Needs you: a change of Show ends the walk-through', () => {
  const w = boot({ reducedMotion: true });
  const d = opened();
  d.panels.machine.data.repos = ['sample', 'widgetshop'];
  deliver(w, d);
  act(walk(w), 'walk-read').click();
  assert.match(walk(w).textContent, /Issue 1 of 2\./);
  pickProject(w, 'widgetshop');
  assert.equal(act(panel(w, 'needs'), 'walk-queue'), null, 'no Queue #N for a project Show hides');
  pickProject(w, 'sample');
  assert.match(walk(w).textContent, /2 issues from collaborators and outside wait for your yes/, 'the walk-through ended');
});

// Issue 1807: the pick holds again an outside issue whose text someone changed after your yes (edited(), lib/pick.sh).
// Bugs it catches: the held row looked like any other held issue, so the owner could queue the new text unread; or
// there was no way to see what changed since the yes.
test('Held list: a row held again after an edit has the warn chip that names the editor, and Show the change shows both texts', () => {
  const w = boot({ tab: 'rules' });
  const d = opened();
  Object.assign(d.panels.rules.data.open.held.find((x) => x.issue === 76),
    { reasons: [{ kind: 'you', outside: true, changed: 'kim' }], changed: { by: 'kim', before: 'Old text', now: 'New text' } });
  deliver(w, d);
  act(groupEl(w, 'Outside'), 'group').click();
  const row = () => groupEl(w, 'Outside').querySelector('[data-issue="76"]');
  assert.deepEqual(chipsOf(row()), [['@sam · outside · past contributor', 'bad'], ['Changed by @kim after your yes: read it again to build it', 'warn']]);
  assert.equal(row().querySelector('.rules-change'), null, 'the texts start hidden');
  act(row(), 'show-change').click();
  assert.equal(act(row(), 'show-change').getAttribute('aria-expanded'), 'true');
  assert.deepEqual(Array.from(row().querySelectorAll('.rules-change-side'), (s) => [s.querySelector('.reason').textContent, s.querySelector('pre').textContent]),
    [['At your yes', 'Old text'], ['Now', 'New text']], 'the text at your yes beside the text now');
  act(row(), 'show-change').click();
  assert.equal(row().querySelector('.rules-change'), null, 'a second click hides them');
  act(groupEl(w, 'You'), 'group').click();
  assert.equal(act(groupEl(w, 'You'), 'show-change'), null, 'a row not held again has no Show the change');
});
