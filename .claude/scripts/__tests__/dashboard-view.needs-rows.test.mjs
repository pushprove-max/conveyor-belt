// SPDX-License-Identifier: Apache-2.0
// Needs you (panels/needs.js) on Control Tower v2's page: an answer to a decision and its kept draft, the walk-through of
// issues from others, and the rows a new snapshot or Show more keeps in place. Each case names the bug it catches.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, settle, deliver, next, full, cases, trackOf, openEvery, clone, EMPTY } from './dashboard-view.helpers.mjs';
import { v2, $, shown, showAt, two } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// Needs uses Rules when it draws nonempty rows.
const needsPage = () => v2({ query: '?tab=overview', list: ['rules', 'needs'], open: ['needs'] });
const body = (w) => shown(w, 'needs');
// The drafts this tab keeps through a reload (parts/app-text.js keep(), kind 'draft').
const drafts = (w) => Object.keys((JSON.parse(w.sessionStorage.getItem('conveyor-board-kept') || '{}').items) || {}).filter((k) => k.startsWith('draft\n'));
const decision = (w) => body(w).querySelector('[data-group="decisions"] li');
const type = (w, f, text) => { f.value = text; f.dispatchEvent(new w.Event('input', { bubbles: true })); };
const flush = async () => { for (let i = 0; i < 5; i += 1) await settle(); };

// Bug it catches: the draft was forgotten only on a 2xx, so an answer the host recorded before its 500 ("answer
// recorded, ruling NOT logged") came back in the field after a reload.
test('Answer: a 500 after the host recorded the answer forgets its draft', async () => {
  const w = needsPage();
  deliver(w, full());
  type(w, decision(w).querySelector('input.field'), 'Ship on Monday');
  assert.equal(drafts(w).length, 1, 'the typed answer is kept as a draft');
  w.replies = { answer: { ok: false, status: 500, text: () => Promise.resolve('answer recorded, ruling NOT logged') } };
  decision(w).querySelector('button.btn-primary').click();
  await flush();
  assert.equal(decision(w).querySelector('.af-why').textContent, 'answer recorded, ruling NOT logged');
  assert.equal(decision(w).querySelector('button.btn-primary').disabled, true, 'recorded 500 does not allow retrying');
  assert.deepEqual(drafts(w), [], 'no draft is kept for an answer the host recorded');
});

// Bug it catches: a 200 that says a Claude picker stayed open showed the usual success message, so the owner never
// learned of the open picker; and the reason must not go when the answered row leaves Needs you.
test('Answer: a 200 with a picker left open shows the reason, also after the row leaves', async () => {
  const w = needsPage(), d = full();
  deliver(w, d);
  type(w, decision(w).querySelector('input.field'), 'Ship on Monday');
  const said = "recorded, ruling R7 logged; a session's picker could not be answered: cannot look in /srv/app/.claude/metrics for the decision ledger";
  w.replies = { answer: { ok: true, status: 200, text: () => Promise.resolve(said) } };
  decision(w).querySelector('button.btn-primary').click();
  await flush();
  assert.equal(decision(w).querySelector('.af-why').textContent, said);
  assert.equal(decision(w).querySelector('button.btn-primary').disabled, true, 'a recorded answer is not sent again');
  assert.deepEqual(drafts(w), [], 'no draft is kept for a recorded answer');
  const after = clone(d);
  after.panels.needs.data.decisions = [];
  after.updatedAt = after.panels.needs.updatedAt = iso(T0 + 60000);
  next(w, after);
  await flush();
  assert.equal(decision(w), null, 'the answered row left');
  const toast = w.document.querySelector('#toast-stack .toast');
  assert.match(toast?.textContent || '', /Answered with warning.*cannot look in \/srv\/app\/\.claude\/metrics/s);
});

// Bug it catches: a refusal whose body could not be read (r.text() rejected) skipped lock(false), so the options,
// the field and Answer stayed disabled until a reload.
test('Answer: a refusal whose body cannot be read unlocks the controls', async () => {
  const w = needsPage();
  deliver(w, full());
  w.replies = { answer: { ok: false, status: 409, text: () => Promise.reject(new Error('the body was lost')) } };
  decision(w).querySelector('button.btn-option').click();
  await flush();
  const li = decision(w);
  assert.deepEqual(Array.from(li.querySelectorAll('button, input'), (b) => b.disabled), [false, false, false, false], li.outerHTML);
  assert.equal(li.querySelector('.af-why').textContent, 'Not recorded: the build machine answered 409');
});

// Bug it catches: every 5xx forgot the draft, so after a time-out that may have recorded nothing ("the answer may not
// be recorded") a reload lost the answer the owner typed.
test('Answer: a 500 that may not have recorded the answer keeps its draft', async () => {
  const w = needsPage();
  deliver(w, full());
  type(w, decision(w).querySelector('input.field'), 'Ship on Monday');
  w.replies = { answer: { ok: false, status: 500, text: () => Promise.resolve('decision.sh did not finish in 15 s; the answer may not be recorded') } };
  decision(w).querySelector('button.btn-primary').click();
  await flush();
  assert.equal(decision(w).querySelector('.af-why').textContent, 'decision.sh did not finish in 15 s; the answer may not be recorded');
  assert.equal(drafts(w).length, 1, 'the typed answer is still kept as a draft');
});

// Bug it catches: Approve and Decline forgot their drafts only on a 2xx, so a decline the host did before its ruling
// log write failed (500 "...; ruling NOT logged") came back in the field after a reload, and the note said "Not done".
test('Decline: a 500 after the host declined forgets its drafts', async () => {
  const w = needsPage();
  deliver(w, full());
  const row = () => body(w).querySelector('li[data-key="waiting:c1-12"]');
  type(w, row().querySelector('input[aria-label="Why not, for #12"]'), 'Not this week');
  assert.equal(drafts(w).length, 1, 'the typed reason is kept as a draft');
  w.replies = { control: { ok: false, status: 500, text: () => Promise.resolve('declined #12; ruling NOT logged') } };
  row().querySelector('[data-act="decline"]').click();
  row().querySelector('[data-act="decline"]').click();
  await flush();
  assert.deepEqual(drafts(w), [], 'no draft is kept for a decline the host did');
  assert.equal(row().querySelector('.af-why').textContent, 'declined #12; ruling NOT logged');
  assert.equal(row().querySelector('[data-act="decline"]').disabled, true, 'recorded 500 does not allow retrying');
});

// One issue from outside on sample, held by holds.
const opened = (holds) => { const d = two(); d.panels.needs.data.cards.opened = [{ repo: 'sample', issue: 50, title: 'From outside', by: { role: 'outside', login: 'someone' }, holds }]; return d; };

// Bug it catches: the note read the labels of the issue as the walk-through began, so a label put on during it was
// missed and the note said "Queued #50." though the label kept the issue out of the queue.
test('Walk-through: Queue #N names a hold label that a snapshot brought after the walk began', async () => {
  const w = needsPage();
  deliver(w, opened([]));
  body(w).querySelector('[data-act="walk-read"]').click();
  next(w, opened(['awaiting-deploy']));
  body(w).querySelector('[data-act="walk-queue"]').click();
  await flush();
  assert.equal(body(w).querySelector('[data-group="opened"] .answer-note').textContent,
    'Released #50 from your hold. The label awaiting-deploy still keeps it out of the queue.');
});

// Bug it catches: only a draw of Needs you checked Show, and another tab does not draw it while the Action Dock is
// closed, so Show changed to widgetshop and back to sample on Rules left the walk-through of sample open.
test('Walk-through: a change of Show made on another tab ends it, even when Show comes back', () => {
  const w = needsPage(), dock = () => $(w, '#pill-needs');
  deliver(w, opened([]));
  showAt(w, 'sample');
  body(w).querySelector('[data-act="walk-read"]').click();
  assert.ok(body(w).querySelector('[data-act="walk-queue"]'), 'the walk-through shows its issue');
  shown(w, 'rules');
  dock().click();
  assert.equal(dock().getAttribute('aria-expanded'), 'false', 'the Action Dock is closed, so Needs you is not drawn');
  showAt(w, 'widgetshop');
  showAt(w, 'sample');
  dock().click();
  assert.equal(body(w).querySelector('[data-act="walk-queue"]'), null, 'the walk-through ended');
  assert.ok(body(w).querySelector('[data-act="walk-read"]'), 'Read them shows again');
});

// Bug it catches: an issue the newest snapshot no longer listed got the labels it had when the walk began (none), so
// the note said "Queued #50." though a label put on since could still hold it.
test('Walk-through: Queue #N of an issue the snapshot no longer lists does not say it is queued', async () => {
  const w = needsPage();
  deliver(w, opened([]));
  body(w).querySelector('[data-act="walk-read"]').click();
  const gone = two();
  gone.panels.needs.data.cards.opened = [];
  next(w, gone);
  body(w).querySelector('[data-act="walk-queue"]').click();
  await flush();
  assert.equal(body(w).querySelector('[data-group="opened"] .answer-note').textContent,
    'Released #50 from your hold. Needs you no longer lists it, so the Board cannot tell if a label keeps it out of the queue.');
});

// Bug it catches: Back and Forward changed Show without setProject(), so a walk-through of sample came back after
// Back to widgetshop and Forward to sample, while the Action Dock was closed.
test('Walk-through: a change of Show by Back and Forward ends it', () => {
  const w = needsPage(), dock = () => $(w, '#pill-needs');
  deliver(w, opened([]));
  showAt(w, 'sample');
  body(w).querySelector('[data-act="walk-read"]').click();
  assert.ok(body(w).querySelector('[data-act="walk-queue"]'), 'the walk-through shows its issue');
  shown(w, 'rules');
  dock().click();
  assert.equal(dock().getAttribute('aria-expanded'), 'false', 'the Action Dock is closed, so Needs you is not drawn');
  // A history move: the address changes with no setProject(), then the page hears popstate.
  const move = (repo) => {
    const u = new URL(w.location.href);
    u.searchParams.set('project', repo); u.searchParams.set('repo', repo);
    w.history.pushState(null, '', u.href);
    w.dispatchEvent(new w.PopStateEvent('popstate'));
  };
  move('widgetshop');
  move('sample');
  dock().click();
  assert.equal(body(w).querySelector('[data-act="walk-queue"]'), null, 'the walk-through ended');
});

test('Land it requires kept work and a second click before retry --land', async () => {
  const w = needsPage(), d = full();
  const [card] = d.panels.needs.data.cards.blocked;
  card.reason = 'review 2: the change needs another review after 1 reviews';
  deliver(w, d);
  const land = () => body(w).querySelector('[data-act="land"]');
  assert.equal(land(), null);
  const ready = clone(d);
  ready.panels.needs.data.cards.blocked[0].canLand = true;
  next(w, ready);
  assert.equal(land().textContent, 'Land it');
  land().click();
  assert.match(land().textContent, /again.*follow-ups/i);
  assert.equal(w.posts.length, 0);
  land().click();
  await settle();
  assert.deepEqual(w.posts, [{ url: 'control', body: { repo: 'sample', action: 'retry', args: ['13', '--land'] } }]);
});

// The blocked card with an output and a Foreman note.
const withOutput = (note) => { const d = full(), c = d.panels.needs.data.cards.blocked[0]; c.tail = 'step one\nstep two failed'; c.foreman = { note, ask: false, since: c.since }; return d; };

// Bug it catches: a waiting card read from its records has no changed-file list; the full snapshot adds it, renew drew
// the answer box anew, and the Condition field being typed in lost the focus.
test('Waiting row: the changed-file list a full snapshot adds keeps the focus and caret in Condition', () => {
  const w = needsPage(), d = full();
  d.panels.needs.data.cards.waiting[0].fromRecords = true;
  deliver(w, d);
  const field = () => body(w).querySelector('li[data-key] input[aria-label^="Condition for the yes"]');
  field().focus();
  type(w, field(), 'only on staging');
  field().setSelectionRange(5, 5);
  const d2 = full();
  d2.panels.needs.data.cards.waiting[0].files = { count: 2, paths: ['app.js', 'app.css'] };
  next(w, d2);
  assert.match(body(w).textContent, /2 files changed/, 'the full snapshot drew the file list');
  assert.equal(w.document.activeElement, field(), `the Condition field has the focus: ${w.document.activeElement.outerHTML}`);
  assert.equal(field().value, 'only on staging');
  assert.equal(field().selectionStart, 5, 'and its caret where it was');
});

// Bug it catches: each draw took the output out and put the same node back, so the key on its Copy button was lost.
test('Blocked row: a new Foreman note keeps the focus on the output it did not change', () => {
  const w = needsPage();
  deliver(w, withOutput('looking at the logs'));
  const copy = body(w).querySelector('[data-group="foremanHas"] li[data-key="blocked:c2-13"] details.output button');
  copy.focus();
  assert.equal(w.document.activeElement, copy);
  next(w, withOutput('fix card filed'));
  assert.equal(body(w).querySelector('[data-group="foremanHas"] li[data-key="blocked:c2-13"] details.output button'), copy, 'the output is the node it was');
  assert.equal(w.document.activeElement, copy, 'and its Copy button keeps the focus');
});

// Bug it catches: the count was part of the row's key, so a second queued card of the kind drew the row anew.
test('No lane row: a new count shows in the row it was', () => {
  const w = needsPage(), at = (n) => { const d = full(); d.panels.needs.data.unserved = [{ repo: 'sample', kind: 'docs', count: n }]; return d; };
  deliver(w, at(1));
  const row = body(w).querySelector('[data-group="unserved"] li');
  next(w, at(2));
  assert.equal(body(w).querySelector('[data-group="unserved"] li'), row, 'the row is the node it was');
  assert.equal(row.querySelector('.title').textContent, 'No lane takes docs cards: 2 queued.');
});

// Six blocked cards, so Show 5 more pages them; each has steps to show.
const six = () => {
  const d = full(), c = d.panels.needs.data.cards.blocked[0];
  d.panels.needs.data.cards.blocked = Array.from({ length: 6 }, (_, i) => ({ ...c, card: `c2-${13 + i}`, issue: 13 + i, url: `${c.url.replace(/\d+$/, '')}${13 + i}`,
    since: iso(Date.parse(c.since) - i * 60000), track: { ...trackOf('++!...', ''), at: null, records: [{ name: 'building', state: 'done', sec: 60, at: c.since }] } }));
  return d;
};

// Bug it catches: Show 5 more drew the rows with the open timelines of the last panel draw, so one opened since then
// was drawn as a closed shell and lost its steps.
test('Blocked rows: Show 5 more keeps a timeline opened since the last draw open', () => {
  const w = needsPage();
  deliver(w, six());
  const det = () => body(w).querySelector('li[data-key="blocked:c2-13"] details.track-detail');
  openEvery(w, det());
  assert.equal(det().open, true);
  body(w).querySelector('[data-group="blocked"] .show-more [data-act="list-more"]').click();
  assert.equal(body(w).querySelectorAll('[data-group="blocked"] li[data-key^="blocked:"]').length, 6, 'the sixth card shows');
  assert.equal(det().open, true, 'the timeline opened since the last draw stays open');
  assert.ok(det().querySelector(':scope > ol.timeline'), `and keeps its steps: ${det().outerHTML}`);
});

// The blocked card c2-13 with these recorded steps; waitingTitle: the waiting card changes, so the panel draws again
// with c2-13 the same.
const stepsSnap = (names, waitingTitle) => {
  const data = full();
  const records = names.map((name, i) => ({ name, state: 'done', sec: 60, at: iso(T0 - 1800000 + i * 60000) }));
  data.panels.needs.data.cards.blocked[0].track = { ...trackOf('++!...', ''), at: null, records };
  if (waitingTitle) data.panels.needs.data.cards.waiting[0].title = waitingTitle;
  return data;
};
const SETUP = ['picked', 'worktree ready', 'building'];
const timeline = (w) => body(w).querySelector('li[data-key="blocked:c2-13"] details.track-detail');
const setupFold = (det) => det.querySelector(':scope > ol.timeline .tl-parts');
const close = (w, det) => { det.open = false; det.dispatchEvent(new w.Event('toggle')); };

// Bug it catches: a timeline a snapshot drew again while it was open (its card changed) kept no record of itself, so
// after it closed and another card's change redrew Needs you, opening it took back the first timeline's nodes, without
// the fold the owner opened in the newer one.
test('Blocked row: a timeline drawn again while open, closed and redrawn, opens with the fold opened in the newer one', () => {
  const w = needsPage();
  deliver(w, stepsSnap(SETUP));
  openEvery(w, timeline(w));
  next(w, stepsSnap([...SETUP, 'review 1 (NO-GO)']));
  assert.equal(timeline(w).open, true, 'the changed card is drawn again open');
  const fold = setupFold(timeline(w));
  fold.open = true;
  close(w, timeline(w));
  next(w, stepsSnap([...SETUP, 'review 1 (NO-GO)'], 'Button copy, again'));
  const again = openEvery(w, timeline(w));
  assert.equal(setupFold(again), fold, `the fold of the newer timeline, not the first one's: ${again.outerHTML.slice(0, 600)}`);
  assert.equal(fold.open, true, 'the Setup fold the owner opened stays open');
});

// Bug it catches: a timeline taken back on open (only its card's data was compared) kept the clock times of the Time it
// was drawn in, so after a switch to 24-hour its step tips still read 12-hour.
test('Blocked row: a closed timeline opened again after a Time change shows its step times in the new Time', () => {
  const w = needsPage();
  deliver(w, stepsSnap(SETUP));
  const steps = (d) => d.querySelector(':scope > ol.timeline').textContent;
  assert.match(steps(openEvery(w, timeline(w))), / [AP]M\b/, 'drawn first in 12-hour Time');
  close(w, timeline(w));
  next(w, stepsSnap(SETUP, 'Button copy, again'));
  $(w, '#customize-open').click();
  const t = $(w, '#customize input[name="choice-time"][value="24-hour"]');
  t.checked = true;
  t.dispatchEvent(new w.Event('change', { bubbles: true }));
  const again = openEvery(w, timeline(w));
  assert.doesNotMatch(steps(again), / [AP]M\b/, `opened again, its step times are 24-hour: ${steps(again).slice(0, 300)}`);
});

// Bug it catches: an empty Needs you drawn again for a new part (here only its behind changed) was cleared and drawn
// whole, so the fourth fix card's link, opened with "1 more" and holding the focus, was a new node and the focus left.
test('Needs you: an empty panel drawn again keeps the focus in the fix cards it opened', () => {
  const d = full(), retrying = [1, 2, 3, 4].map((i) => ({ repo: 'sample', repoUrl: 'https://github.com/example/sample', fix: 100 + i }));
  d.panels.needs.data = { ...clone(EMPTY.needs), retrying };
  const w = needsPage(); next(w, d);
  const line = () => body(w).querySelector('.needs-retrying');
  line().querySelector('.fact-more').click();
  line().querySelectorAll('a')[3].focus();
  const e = clone(d);
  e.panels.needs.data.behind = [{ repo: 'sample', at: iso(T0) }];
  next(w, e);
  assert.ok(body(w).querySelector('.behind'), 'the new part was drawn');
  assert.equal(w.document.activeElement, line().querySelectorAll('a')[3], 'the focus left the fourth fix card');
});

// Self-heals entry hd61f5a57dfc7. Bug it catches: opening and closing a blocked card's step timeline left a filled
// timeline inside details.block-more while a Foreman-note refresh built a fresh row with an empty trackShell; because
// .block-more was not in INNER, renew() replaced the whole fold and detached details.output, dropping focus off Copy.
test('Blocked row: a Foreman note refresh keeps focus on Copy after the step timeline was opened and closed', () => {
  const withNoteAndSteps = (note) => {
    const d = withOutput(note);
    d.panels.needs.data.cards.blocked[0].track = { ...trackOf('++!...', ''), at: null,
      records: [{ name: 'building', state: 'done', sec: 60, at: iso(T0 - 1800000) }] };
    return d;
  };
  const w = needsPage();
  deliver(w, withNoteAndSteps('looking at the logs'));
  const more = body(w).querySelector('li[data-key="blocked:c2-13"] > details.block-more');
  more.open = true;
  openEvery(w, timeline(w));
  close(w, timeline(w));
  const copy = body(w).querySelector('li[data-key="blocked:c2-13"] details.output button');
  copy.focus();
  assert.equal(w.document.activeElement, copy);
  next(w, withNoteAndSteps('fix card filed'));
  assert.equal(body(w).querySelector('li[data-key="blocked:c2-13"] details.output button'), copy, 'the output stays in place');
  assert.equal(w.document.activeElement, copy, 'Copy keeps focus across a Foreman note refresh after timeline open/close');
});

// Bug it catches (F1): needsWalkRow called ACT_FEEDBACK.apply(queue, ...) before appending queue to acts,
// so again() redrawing after a refusal dropped .af-why beside Try again.
test('Walk-through: refused Queue #N keeps .af-why beside Try again after row redraw', async () => {
  const w = needsPage();
  deliver(w, opened([]));
  body(w).querySelector('[data-act="walk-read"]').click();
  w.replies = { control: { ok: false, status: 409, text: () => Promise.resolve('hold conflict') } };
  body(w).querySelector('[data-act="walk-queue"]').click();
  await flush();
  const q = body(w).querySelector('[data-act="walk-queue"]');
  assert.equal(q.textContent, 'Try again');
  assert.equal(q.parentElement.querySelector(`.af-why[data-for-focus="${q.dataset.focus}"]`)?.textContent, 'Not queued: hold conflict');
});

// Bug it catches (F3): a taken 500 response on Walk-through Queue #N was prefixed with "Not queued:".
test('Walk-through: taken 500 on Queue #N omits Not queued prefix', async () => {
  const w = needsPage();
  deliver(w, opened([]));
  body(w).querySelector('[data-act="walk-read"]').click();
  w.replies = { control: { ok: false, status: 500, text: () => Promise.resolve('released #50; ruling NOT logged') } };
  body(w).querySelector('[data-act="walk-queue"]').click();
  await flush();
  const q = body(w).querySelector('[data-act="walk-queue"]');
  assert.equal(q.parentElement.querySelector(`.af-why[data-for-focus="${q.dataset.focus}"]`)?.textContent, 'released #50; ruling NOT logged');
  assert.equal(body(w).querySelector('[data-group="opened"] .answer-note').textContent, 'released #50; ruling NOT logged');
});
