// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Queue destination on its page in jsdom: the moved rows of All Open Issues at Queue › All Open
// Issues (issue 177): a row Queue, Hold or their Undo moved stays shown as moved until a snapshot made after the change
// shows it. Bug: the row went at once, a snapshot made before the change drew it again as held, and the next one took
// it away. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { T0, deliver, next, settle, full, act, record, issuesP, clone, tick, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

// v2's page at Queue › All Open Issues, the view of the rules-issues panel.
const page = () => v2({ query: '?tab=overview&view=issues' });

// A page of the repository (a name with no folder is a page of docs/), its bold marks taken out and its lines joined. Defined in
// this file, not in the helpers: the bug check puts only the card's test files on main's code, where a new helper is missing.
const guide = (name) => readFileSync(new URL(`../../../${name.includes('/') ? name : `docs/${name}`}`, import.meta.url), 'utf8').replace(/\*\*/g, '').replace(/\s+/g, ' ');
const test = cases(import.meta.url);
const pick = (w, n) => { const box = issuesP(w).querySelector(`.rules-issue[data-issue="${n}"] [data-act="pick"]`); box.checked = true; box.dispatchEvent(new w.Event('change')); };

// Bug: Open issues counted a split umbrella held by you in Queue, as `mine` comes from the record's hold, so picking it
// and clicking Queue sent a release that cleared the split's hold and built nothing. Each case picks the umbrella (76)
// and a plain held issue (79), clicks the enabled Queue 1, and checks that only 79 is released.
async function openQueue(edit) {
  const w = page();
  const d = snap(T0 - 60000, [76, 79]), r = d.panels.rules.data;
  r.open.issues.push({ repo: 'sample', issue: 79, title: 'A plain held one', priority: 'P2', labels: ['P2'], created: '2026-11-02T00:00:00Z' });
  edit(r);
  deliver(w, d);
  for (const n of [76, 79]) pick(w, n);
  const q = act(issuesP(w), 'bulk-release');
  assert.equal(q.textContent, 'Queue 1', 'only the plain held issue is counted in Queue');
  q.click();
  await settle();
  const rel = w.posts.filter((p) => p.body.action === 'release').map((p) => p.body.args);
  assert.deepEqual(rel, [['79']], `only #79 is released: ${JSON.stringify(w.posts.map((p) => p.body))}`);
}
test('All open issues: Queue sends no release for a picked split umbrella with numbered slices', () =>
  openQueue((r) => { r.open.held.find((x) => x.issue === 76).umbrella = [77, 78]; }));
test('All open issues: Queue sends no release for a picked split umbrella whose slices are cards with no issue', () =>
  openQueue((r) => { Object.assign(r.open.held.find((x) => x.issue === 76), { umbrella: [], sliceCards: [{ card: 'c1', state: 'waiting' }] }); }));
// Bug: the split holds its umbrella before its card closes (lib/slices.sh); meanwhile the issue is on the belt, so the
// snapshot leaves it out of open.held and only splitting (its card filed the slices) says it is a split.
test('All open issues: Queue sends no release for a split umbrella whose card has not closed yet', () =>
  openQueue((r) => { r.open.held = r.open.held.filter((x) => x.issue !== 76); r.onBelt = [76]; r.splitting = [76]; }));

// A snapshot the collector began at `begun`, with the record holding `held` (76 by default, as full()).
function snap(begun, held = [76]) {
  const d = full(begun + 20000), r = d.panels.rules.data;
  r.control.held = held;
  r.held = r.held.filter((x) => held.includes(x.issue));
  r.open.held = r.open.held.filter((x) => held.includes(x.issue) || !x.reasons.some((y) => y.kind === 'you'));
  r.open.issues = [{ repo: 'sample', issue: 76, title: 'Split the PROD stack', priority: 'P1', labels: ['P1', 'area:infra'], created: '2026-11-01T00:00:00Z' }];
  return d;
}
const row = (w) => issuesP(w).querySelector('[data-issue="76"]');
// #76 picked and queued from All open issues, the host answering with reply.
async function queued(w, reply) {
  deliver(w, snap(T0 - 60000));
  pick(w, 76);
  w.reply = reply;
  act(issuesP(w), 'bulk-release').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body.action), ['release']);
}

test('All open issues: a queued row stays shown as queued through a snapshot made before the change, and ends its wait with one made after that shows it', async () => {
  const w = page();
  await queued(w, record({ held: [] }, T0));
  assert.ok(row(w).classList.contains('is-pending'), 'shown as moved, not removed');
  assert.match(row(w).textContent, /Queued: this shows in about a minute/);
  assert.ok(guide('board.md').includes('the row says "Queued: this shows in about a minute."'), 'docs/board.md names the note the row shows after Queue');
  w.clock = T0 + 30000;
  next(w, snap(T0 - 1000));
  assert.ok(row(w).classList.contains('is-pending'), 'a snapshot made before the change does not show the row as held again');
  next(w, snap(T0 + 5000, []));
  assert.ok(!row(w).classList.contains('is-pending'), 'a snapshot made after the change that shows it ends the wait');
});

// Issue 288: the live feed's snapshot of the record (readAt) can have begun before the release while data.js around it
// is dated after the answer. Bug: that first update came back "Not queued: ... still shows it held" and the user had to
// press Queue again.
test('All open issues: a Queue answered, then an update dated after it whose record snapshot began before it, keeps the row queued; the next shows it', async () => {
  const w = page();
  await queued(w, record({ held: [] }, T0));
  w.clock = T0 + 30000;
  const stale = snap(T0 + 5000);
  stale.panels.rules.data.readAt = new Date(T0 - 3000).toISOString();
  next(w, stale);
  assert.ok(row(w).classList.contains('is-pending'), 'still shown as queued, not as refused');
  assert.equal(row(w).querySelector('.rules-refused'), null);
  const fresh = snap(T0 + 10000, []);
  fresh.panels.rules.data.readAt = new Date(T0 + 2000).toISOString();
  next(w, fresh);
  assert.ok(!row(w).classList.contains('is-pending'), 'the record snapshot begun after the answer shows it queued');
});

test('All open issues: when the first snapshot made after a Queue still holds the issue the host released, the error says a later hold holds it', async () => {
  const w = page();
  await queued(w, record({ held: [] }, T0));
  w.clock = T0 + 30000;
  next(w, snap(T0 + 5000));
  assert.ok(!row(w).classList.contains('is-pending'));
  assert.match(row(w).querySelector('.rules-refused').textContent, /^Not queued: the host released it, but a later hold holds it again \(/);
});

test('All open issues: a refused Queue brings the row back with the refusal beside it', async () => {
  const w = page();
  await queued(w, { ok: false, status: 409, text: () => Promise.resolve('issue 76 is not held'), headers: { get: () => null } });
  assert.ok(!row(w).classList.contains('is-pending'));
  assert.match(row(w).querySelector('.rules-refused').textContent, /^Not queued: .*issue 76 is not held/);
});

test('All open issues: the Undo of a Queue holds the row again the same way: older snapshots keep it moved, a newer one that holds it ends the wait', async () => {
  const w = page();
  await queued(w, record({ held: [] }, T0));
  w.clock = T0 + 30000;
  next(w, snap(T0 + 5000, []));
  w.reply = record({ held: [76] }, T0 + 30000);
  act(issuesP(w).closest('.panel'), 'undo').click();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.body.action, p.body.args]), [['hold', ['76']]]);
  assert.ok(row(w).classList.contains('is-pending'));
  assert.match(row(w).textContent, /Held by you.*Held: this shows in about a minute/);
  w.clock = T0 + 60000;
  next(w, snap(T0 + 10000, []));
  assert.ok(row(w).classList.contains('is-pending'), 'a snapshot made before the Undo does not show it queued again');
  assert.match(row(w).textContent, /Held by you/);
  next(w, snap(T0 + 40000));
  assert.ok(!row(w).classList.contains('is-pending'), 'one made after it that holds it ends the wait');
  assert.equal(row(w).querySelector('.rules-refused'), null);
});

// Issue 294: every watch refresh gives the Rules part a new readAt (when its record was read). Bug: the part then
// differed from the one drawn, the panels were drawn again and the field in use was replaced, losing its focus.
test('All open issues: a refresh that changes only readAt keeps the search field in place; one that changes what it shows draws it again', () => {
  const w = page();
  const d = snap(T0 - 60000);
  d.panels.rules.data.readAt = new Date(T0 - 70000).toISOString();
  deliver(w, d);
  assert.equal(issuesP(w).closest('.panel').dataset.collapsed, 'false', 'All Open Issues is open at its own view');
  const q = act(issuesP(w), 'iq');
  q.focus();
  const age = () => issuesP(w).querySelector('[data-issue="76"] .rules-age').textContent;
  assert.equal(age(), '8 d 17 h old');
  const again = clone(d);
  again.updatedAt = new Date(T0 - 20000).toISOString();
  again.panels.rules.data.readAt = new Date(T0 - 30000).toISOString();
  next(w, again);
  assert.equal(act(issuesP(w), 'iq'), q, 'the field the user is in is the same node');
  assert.equal(w.document.activeElement, q);
  // Bug (review of issue 294): the open issues' ages were set only when the rows were drawn, so with no row drawn
  // again they stopped. An hour on, the age has moved.
  tick(w, 3600000);
  assert.equal(age(), '8 d 18 h old');
  const moved = clone(again);
  moved.panels.rules.data.cap = 7;
  next(w, moved);
  // A real change draws the panels again in place (parts/rules-place.js): the field and its focus stay.
  assert.equal(act(issuesP(w), 'iq'), q, 'a real change keeps the field the user is in as the node it was');
  assert.equal(w.document.activeElement, q, 'a real change keeps the focus in the field');
});

// Bug (review of issue 294): a refresh that changed only readAt drew nothing and left the part drawn before it as the
// one shown, so Back with the latest part was taken for that refresh and drew nothing: the address said iq=76 and the
// list still used the later search.
test('All open issues: Back after a refresh that changes only readAt draws the open issues the address then searches for', () => {
  const w = page();
  const d = snap(T0 - 60000);
  d.panels.rules.data.readAt = new Date(T0 - 70000).toISOString();
  deliver(w, d);
  const q = act(issuesP(w), 'iq');
  q.value = '77';
  q.dispatchEvent(new w.Event('input'));
  assert.equal(issuesP(w).querySelector('[data-issue="76"]'), null, 'the search for 77 hides #76');
  const again = clone(d);
  again.updatedAt = new Date(T0 - 20000).toISOString();
  again.panels.rules.data.readAt = new Date(T0 - 30000).toISOString();
  next(w, again);
  w.history.replaceState(null, '', 'https://dash.test/index.html?tab=overview&view=issues&iq=76');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  assert.equal(act(issuesP(w), 'iq').value, '76');
  assert.ok(issuesP(w).querySelector('[data-issue="76"]'), 'the list uses the search the address holds');
});

// Bug (second review of issue 294): a refresh that changed only readAt came while another tab was shown, and Back to
// the tab of the open issues then brought that part with another search in the address: it was taken for the refresh
// and drew nothing, so the address said iq=76 and the list still used 77.
test('All open issues: Back from Rules after a refresh there that changes only readAt draws the open issues the address searches for', () => {
  const w = page();
  const d = snap(T0 - 60000);
  d.panels.rules.data.readAt = new Date(T0 - 70000).toISOString();
  deliver(w, d);
  const q = act(issuesP(w), 'iq');
  q.value = '77';
  q.dispatchEvent(new w.Event('input'));
  assert.equal(issuesP(w).querySelector('[data-issue="76"]'), null, 'the search for 77 hides #76');
  w.history.pushState(null, '', 'https://dash.test/index.html?tab=rules&view=rules&iq=77');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  const again = clone(d);
  again.updatedAt = new Date(T0 - 20000).toISOString();
  again.panels.rules.data.readAt = new Date(T0 - 30000).toISOString();
  next(w, again);
  w.history.replaceState(null, '', 'https://dash.test/index.html?tab=overview&view=issues&iq=76');
  w.dispatchEvent(new w.PopStateEvent('popstate'));
  assert.equal(act(issuesP(w), 'iq').value, '76');
  assert.ok(issuesP(w).querySelector('[data-issue="76"]'), 'the list uses the search the address holds');
});
