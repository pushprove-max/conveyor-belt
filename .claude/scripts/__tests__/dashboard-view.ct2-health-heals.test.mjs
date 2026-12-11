// SPDX-License-Identifier: Apache-2.0
// Health's rows through a redraw, a tick and a project change (panels/health.js, parts/health-steps.js): what one
// draw or one answer gave stays true until the data it came from changes.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { panel, deliver, full, cases, settle, tick, iso, pending, refresh, next, T0 } from './dashboard-view.helpers.mjs';
import { telemetryPage, two, showAt, dd } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const health = (d) => d.panels.health.data;
// The page at Health Status with d's data drawn.
function page(d, o = {}) {
  const w = telemetryPage('health', o);
  deliver(w, d);
  return w;
}
// alive.js read again (the page's 15 s refresh) with the stream heard from at heardAt (null: the heartbeat file has none).
function beat(w, heardAt) {
  if (!pending(w, 'alive.js')) refresh(w);
  w.DASH_ALIVE = { at: iso(w.clock), view: 'v1', stream: heardAt === null ? null : { heardAt } };
  pending(w, 'alive.js').dispatchEvent(new w.Event('load'));
}

// Bug it catches: after Record test times answered Done, the redraw built the button enabled again while the plan
// it applied was still the one drawn, so a second press sent it again and its refusal replaced Done.
test('Record test times stays greyed after Done while the same plan is drawn, and Done stays', async () => {
  const d = full();
  Object.assign(health(d).records[0], { untimed: 2, timesPlan: { kind: 'any' } });
  const w = page(d);
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('the card is filed') };
  const button = () => panel(w, 'health').querySelector('[data-act="record-times"]');
  button().click();
  await settle(); await settle();
  assert.match(dd(w, 'Test times').textContent, /Done: the card is filed/);
  assert.equal(button().disabled, true, 'the button is greyed while the plan it applied is drawn');
  button().click();
  await settle(); await settle();
  assert.equal(w.posts.filter((p) => p.url === 'control').length, 1, 'a second press sent the plan again');
  assert.match(dd(w, 'Test times').textContent, /Done: the card is filed/);
  // A new Health read with another plan: the button works again.
  const d2 = full();
  Object.assign(health(d2).records[0], { untimed: 2, timesPlan: { kind: 'card', file: 'tools/times.sh' } });
  next(w, d2);
  assert.equal(button().disabled, false, 'a new plan enables the button');
});

// The Plugin problems notes of two projects, one each.
function plugins(d) {
  const note = (repo) => ({ line: `- 2026-11-09 ${repo} note`, text: `${repo} note`, at: iso(T0), card: '-' });
  health(d).pluginBugs =['sample', 'widgetshop'].map((repo) => ({ repo, projects: [repo], count: 1, file: `$HOME/.conveyor/${repo}/plugin-bugs.md`,
    url: `plugin-bugs/${repo}.md`, notes: [note(repo)] }));
  health(d).records.push({ ...health(d).records[0], repo: 'widgetshop' });
  return d;
}
const noteRow = (w, text) => Array.from(panel(w, 'health').querySelectorAll('.plugin-problems li.row')).find((li) => li.textContent.includes(text));

// Bug it catches: the filed list read the title field again after the answer, so an edit made while the request was
// out showed a title that was never filed.
test('the filed link shows the title that was sent, not one typed during the request', async () => {
  const w = page(plugins(two()));
  w.replies = { 'plugin-preview': { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ title: 'Sent title', body: 'b', repo: 'example/conveyor-belt' })) } };
  noteRow(w, 'sample note').querySelector('[data-act="plugin-file-open"]').click();
  await settle(); await settle();
  let answer;
  w.replies['plugin-file'] = new Promise((r) => { answer = r; });
  noteRow(w, 'sample note').querySelector('[data-act="plugin-file"]').click();
  const title = panel(w, 'health').querySelector('input.plugin-title');
  title.value = 'Typed after the send';
  answer({ ok: true, status: 200, text: () => Promise.resolve('https://github.com/example/conveyor-belt/issues/5') });
  await settle(); await settle(); await settle();
  assert.equal(w.posts.find((p) => p.url === 'plugin-file').body.title, 'Sent title');
  assert.match(panel(w, 'health').querySelector('.plugin-filed').textContent, /Filed "Sent title" as/);
});

// Bug it catches: the dismissed and previewed notes were pruned against the notes of the project shown, so showing
// another project and coming back brought a dismissed note back and lost the preview's edits.
test('a dismissed note and an edited preview of one project stay after another project is shown', async () => {
  const d = plugins(two());
  health(d).pluginBugs[0].notes.push({ line: '- 2026-11-09 sample second', text: 'sample second', at: iso(T0), card: '-' });
  health(d).pluginBugs[0].count = 2;
  const w = page(d);
  w.replies = { 'plugin-preview': { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ title: 'T', body: 'b', repo: 'example/conveyor-belt' })) } };
  showAt(w, 'sample');
  noteRow(w, 'sample note').querySelector('[data-act="plugin-dismiss"]').click();
  noteRow(w, 'sample second').querySelector('[data-act="plugin-file-open"]').click();
  await settle(); await settle();
  panel(w, 'health').querySelector('input.plugin-title').value = 'Edited title';
  showAt(w, 'widgetshop');
  assert.ok(noteRow(w, 'widgetshop note'), 'the other project shows its own note');
  showAt(w, 'sample');
  assert.equal(noteRow(w, 'sample note'), undefined, 'the dismissed note came back');
  const title = panel(w, 'health').querySelector('input.plugin-title');
  assert.equal(title && title.value, 'Edited title', 'the preview and its edit were lost');
});

// Bug it catches (#2628's issue for the Flaky row, left in the Last push row): a failing push's whole log was drawn
// into its closed "Show output" on every draw.
test('a closed Last push Show output holds no output rows until it is opened', () => {
  const d = full();
  const log = Array.from({ length: 23 }, (_, i) => `src/a.ts(${i + 1},1): error TS2322: Type 'x' is not assignable.`).join('\n');
  Object.assign(health(d).records[0], { pushFailingSince: iso(T0 - 600000), pushError: { kind: 'check', check: 'tsc', reason: log } });
  const w = page(d);
  const box = () => dd(w, 'Last push').querySelector(':scope > details.output');
  assert.ok(box(), 'the row has its Show output');
  assert.equal(box().querySelectorAll('li.output-line').length, 0, 'the closed box holds the log');
  box().open = true;
  box().dispatchEvent(new w.Event('toggle'));
  assert.equal(box().querySelectorAll('li.output-line').length, 23, 'the opened box shows each line');
  assert.equal(box().open, true, 'the box stays open after its draw');
});

// Bug it catches: Health's Last push pair skipped the rule of a push in progress (pushPair read it for the Board's
// own pair only, and Health's records had no pushing), so its Push landed and Push now stayed on during a live push.
// Its Dashboard code row then still said to click the greyed pair twice.
test('a Last push row greys Push landed and Push now while a push is under way', () => {
  const d = full();
  Object.assign(health(d).records[0], { steered: true, unpushed: [{ card: 'c5-7', issue: 7, name: '#7', since: iso(T0 - 600000) }],
    pushing: { pid: 42, since: iso(T0 - 60000), sha: 'abc1234def01', stage: 'hook', stale: false } });
  health(d).host.local = true;
  health(d).update = { error: 'main is ahead of origin/main', ahead: 2, head: 'abc1234' };
  // With the Board's panel file too: its part (parts/board-push.js) gives Health the pair (DASH_APP.pushPair).
  const w = page(d, { list: ['health', 'board'] });
  for (const name of ['Last push', 'Dashboard code']) {
    const row = dd(w, name);
    const btn = (t) => Array.from(row.querySelectorAll('button')).find((b) => b.textContent === t);
    assert.ok(btn('Push now') && btn('Push landed'), `${name} has its pair: ${row.textContent}`);
    assert.deepEqual([btn('Push landed').disabled, btn('Push now').disabled], [true, true], `${name}: both buttons are off`);
    assert.match(row.textContent, /a push is under way for this project/);
    assert.doesNotMatch(row.textContent, /click (Push landed|Push now)/, `${name} says to click a greyed button: ${row.textContent}`);
  }
});

// Bug it catches (#3227): a Board the plugin installed drew the project's unpushed commits as its own code "Not
// updated", with "Push main to origin/main by hand", though no push of the project updates it. A checkout's record
// (error and ahead, no install) still draws as before.
test('Dashboard code of an installed Board says Installed with no next step; a checkout record still says Not updated', () => {
  const d = full();
  health(d).update = { checkedAt: iso(T0), head: null, error: null, ahead: null, moved: null, install: '0123456789ab' };
  let row = dd(page(d), 'Dashboard code');
  assert.match(row.textContent, /Installed/);
  assert.match(row.textContent, /The Board runs from the plugin's install 0123456789ab\./);
  assert.doesNotMatch(row.textContent, /Not updated|origin\/main|Next|brought forward/, row.textContent);
  assert.equal(row.querySelectorAll('button').length, 0, 'no Push landed or Push now pair');
  health(d).update = { error: 'main has 2 commit(s) that origin/main does not; it is left as it is', ahead: 2, head: 'abc1234' };
  row = dd(page(d), 'Dashboard code');
  assert.match(row.textContent, /Not updated/);
  assert.match(row.textContent, /main has 2 commits that origin\/main does not\. The Board updates itself after they are pushed\./);
  assert.match(row.textContent, /Push main to origin\/main by hand/);
});

const dataRow = (w) => dd(w, 'Age of the data on this page');

// Bug it catches: when alive.js brought another heard time between data, tick() drew the row again (dataRow) with a
// plain "Next:", not the label the panel's own draw gives it (textParts). The row stays a warning, so the panel is
// not drawn again to put the label back.
test('the Data row drawn again by tick keeps its Next label', () => {
  const d = full();
  health(d).stream = { live: true, heardAt: iso(T0), since: null, error: null };
  const w = page(d);
  const next = () => dataRow(w).querySelector('.check-next');
  assert.ok(next().querySelector('.text-next'), 'the panel draw gives the label');
  beat(w, iso(w.clock));
  tick(w, 1000);
  assert.match(next().textContent, /open its live feed again/, 'tick drew the row again with its new next step');
  assert.ok(next().querySelector('.text-next'), `the row drawn by tick lost the label: ${next().outerHTML}`);
});

// Bug it catches: when alive.js dropped an expired heartbeat, the age jumped back to data.js's heardAt, the time of
// the last content line, which is older than the last beat.
test('the Data row counts from the last heartbeat after alive.js drops it', () => {
  const d = full();
  health(d).stream = { live: true, heardAt: iso(T0 - 600000), since: null, error: null };
  const w = page(d);
  beat(w, iso(w.clock));
  tick(w, 1000);
  w.clock += 200000;
  beat(w, null);
  tick(w, 1000);
  const age = dataRow(w).querySelector('.chip').textContent;
  assert.match(age, /^3 min/, `the age counts from the last beat 201 s before, not from the content line 10 minutes before it: ${age}`);
});

// Bug it catches: the rebuilding note's Behind was the lag counted when stream.json was written, so between two
// writes it kept the same minutes. It counts from keptAt.
test('the rebuilding note ages between stream writes', () => {
  const d = full();
  health(d).stream = { live: true, heardAt: iso(T0), since: null, error: null, rebuilding: [{ repo: 'sample', lag: 120, keptAt: iso(T0 - 120000) }] };
  const w = page(d);
  beat(w, iso(w.clock));
  tick(w, 1000);
  const behind = () => dataRow(w).querySelector('.fact-measure .fact-value').textContent.trim();
  assert.equal(behind(), '2m');
  w.clock += 180000;
  beat(w, iso(w.clock));
  tick(w, 1000);
  assert.equal(behind(), '5m', 'Behind kept the lag of the last write');
});
