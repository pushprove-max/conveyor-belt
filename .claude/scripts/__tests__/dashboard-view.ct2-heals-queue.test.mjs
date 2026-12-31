// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab's Real bug rows (parts/heals-page.js, fillRow, detailEl, barEl): a Real bug row gets Queue harm
// card on its meta line and in its detail panel, which sends `heals harm <id>` on its second click, and the selection
// bar reads Queue N harm cards with only Real bug rows checked (issue 3052, part 2). Also the batch sheet's count of
// cards (parts/heals-cards.js countOf): asked once for a set of entries kept, never while a filing is on its way; and
// what the sheet says when its filing gets no answer (parts/heals-sheet.js afterNoAnswer): the list read again. And
// where the focus goes after the sheet's Cancel, Self-heals list (closeSheet) and Add (addEntry).
// Shared setup: dashboard-view.helpers.mjs (the snapshot, the posts) and dashboard-view.ct2-helpers.mjs (the page).
import assert from 'node:assert/strict';
import { T0, full, deliver, next, refresh, settle, later, advance, lostBody, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const AT = new Date(T0 - 86400000).toISOString();
// An entry of the list with its judge's effect (harm: a Real bug), found at src/<id>.js:4.
const ENTRY = (id, effect) => ({ repo: 'sample', id, area: 'area:board', effect, why: 'w', time: AT, finding: `[P1] src/${id}.js:4 the ${id} row lags` });
// The page with the three entries, or page w given a new snapshot of them; bug1: what bug1 carries more (a check mark);
// now: the snapshot's time.
function show(w = v2({ query: '?tab=selfheals&view=entries' }), bug1 = {}, now = T0) {
  const d = full(now);
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
    entries: [{ ...ENTRY('bug1', 'harm'), ...bug1 }, ENTRY('bug2', 'harm'), ENTRY('cln', 'cleanup')], docs: { areas: [], entries: [] }, dropped: [] }];
  deliver(w, d);
  return w;
}
// The list's rows by their entry id (read from the place each row shows).
const rows = (w) => new Map(Array.from(w.document.querySelectorAll('.sh-entries .sh-rows > li.sh-row'), (li) => [/src\/(\w+)\.js/.exec(li.querySelector('.sh-at').textContent)[1], li]));
const queue = (li) => li.querySelector('.sh-row-meta button[data-act="harm"]');
const barUp = (w) => w.document.querySelector('.sh-bar button[data-act="harm"]');
const check = (w, id) => { const b = rows(w).get(id).querySelector('.sh-check'); b.checked = true; b.dispatchEvent(new w.Event('change')); };

for (const refuse of [false, true]) {
  test(`Move up to harm confirms 25 entries and ${refuse ? 'stops on wave two with unfinished rows selected' : 'waits for each reply before sending the next wave'}`, async () => {
    const w = v2({ query: '?tab=selfheals&view=entries' }), d = full(T0);
    const ids = Array.from({ length: 25 }, (_, i) => `e${i}`);
    d.panels.declined.data.heals = [{ repo: 'sample', areas: [], entries: ids.map((id) => ENTRY(id, 'cleanup')), docs: { areas: [], entries: [] }, dropped: [] }];
    deliver(w, d);
    w.document.querySelector('.sh-entries [data-act="pick-matching"]').click();
    w.posts.splice(0);
    let reply;
    w.reply = new Promise((resolve) => { reply = resolve; });
    barUp(w).click();
    assert.equal(barUp(w).textContent, 'Click again to move 25 up to harm (25 cards)');
    assert.equal(w.posts.length, 0);
    barUp(w).click();
    const requests = () => w.posts.filter((p) => p.body.action === 'heals').map((p) => p.body.args);
    const status = () => pageNote(w);
    for (const [i, size] of (refuse ? [10, 10] : [10, 10, 5]).entries()) {
      await settle();
      assert.equal(requests().length, i + 1);
      const [verb, ...files] = requests()[i];
      assert.equal(verb, 'harm');
      assert.equal(files.length, size);
      assert.equal(barUp(w).textContent, `Moving up ${i * 10 + 1} of 25`);
      assert.equal(status(), '', 'no second progress display in page note');
      const ok = !refuse || i !== 1;
      reply({ ok, status: ok ? 200 : 409, text: async () => ok ? 'filed' : 'queue full' });
      w.reply = new Promise((resolve) => { reply = resolve; });
    }
    await settle();
    const sent = requests().flatMap((args) => args.slice(1));
    if (refuse) {
      assert.equal(requests().length, 2);
      assert.equal(barUp(w).textContent, 'Try the 15 again');
      assert.match(barUp(w).nextElementSibling?.textContent || '', /10 moved up, 10 not moved up, 5 not sent/);
      // E2: per-entry refusal reason renders on failed entry rows via ACT_FEEDBACK.rowState().
      const failedRow = [...rows(w)].filter(([, li]) => li.classList.contains('is-bad'));
      assert.equal(failedRow.length, 10, 'all 10 entries in refused wave are marked bad');
      assert.match(failedRow[0][1].querySelector('.af-state .af-why')?.textContent || '', /queue full/, 'failed entry row shows refusal reason');
      // F8: removing .af-state before updating main.lastChild prevents duplicating p.sh-row-meta across run -> bad redraws.
      for (const [, li] of rows(w)) {
        assert.equal(li.querySelectorAll('p.sh-row-meta').length, 1, 'row keeps a single p.sh-row-meta line');
        assert.ok(li.querySelectorAll('.af-state').length <= 1, 'row keeps at most one .af-state');
      }
      const selected = [...rows(w)].filter(([, li]) => li.querySelector('.sh-check').checked).map(([id]) => id);
      assert.deepEqual(selected.sort(), ids.filter((id) => !sent.slice(0, 10).includes(id)).sort());
    } else assert.deepEqual(sent.sort(), ids.sort());
  });
}

test('Drop keeps the completed wave and identifies the unanswered wave on timeout', async () => {
  const w = show();
  w.DASH_APP.healsMax.drop = 1;
  check(w, 'bug1'); check(w, 'bug2');
  const drop = () => w.document.querySelector('.sh-bar button[data-act="drop"]');
  // A lost body must not strand Drop after the first wave's 200.
  w.replies = { control: lostBody() };
  drop().click(); drop().click();
  w.replies = { control: new Promise(() => {}) };
  await settle();
  assert.equal(drop().textContent, 'Dropping 2 of 2');
  assert.equal(pageNote(w), '', 'no second progress display in page note');
  advance(w, 110000);
  await settle();
  assert.match(drop().nextElementSibling?.textContent || '', /1 of 2 dropped\. Wave 2: No answer from the Board\./);
});

// Bug it catches: a Real bug row with no button of its own, or one drawn on a row of another kind.
test('Real bug row: Queue harm card on its meta line, none on a row of another kind', () => {
  const rs = rows(show());
  assert.equal(rs.get('bug1').querySelector('.sh-days-ring').textContent, '∞', 'a real bug must not show an expiry date');
  assert.equal(rs.get('cln').querySelector('.sh-days-ring').textContent, '29d', 'the ring should count days left, not age');
  assert.equal(queue(rs.get('bug1')) && queue(rs.get('bug1')).textContent, 'Queue harm card');
  assert.ok(queue(rs.get('bug1')).matches('button.btn'), 'Queue harm card is a site button');
  assert.equal(rs.get('cln').querySelector('.sh-row-meta button'), null, 'a Cleanup row has no button');
});

// Bug it catches: Queue harm card files on its first click (a stray tap), a refresh or the row's own click that drops
// the armed state, or a command other than `heals harm <id>`.
test('Real bug row: Queue harm card sends heals harm <id> on its second click only', async () => {
  const w = show();
  w.posts.splice(0);
  queue(rows(w).get('bug1')).click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [], 'the first click sends nothing');
  assert.equal(queue(rows(w).get('bug1')).textContent, 'Click again to file its own follow-up card');
  queue(rows(w).get('bug1')).click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.url, p.body]), [['control', { action: 'heals', args: ['harm', 'bug1'], repo: 'sample' }]]);
  assert.match(w.document.querySelector('#toast-stack .toast.ok')?.textContent || '', /1 harm card queued.*sent to main/);
  assert.equal(pageNote(w), '', 'no duplicate note line');
});

// Bug it catches (review E1): a refresh between the two clicks that puts a check chip before the button (Check which
// are fixed marks the entry open) shifted the unkeyed button, so the second click armed a new one and sent nothing.
test('Real bug row: a refresh that adds a check chip keeps Queue harm card armed', async () => {
  const w = show();
  w.posts.splice(0);
  queue(rows(w).get('bug1')).click();
  refresh(w); show(w, { check: { verdict: 'open', time: AT } });
  await settle();
  assert.ok(rows(w).get('bug1').querySelector('.sh-row-meta > .chip'), 'the refresh drew the check chip');
  assert.equal(queue(rows(w).get('bug1')).textContent, 'Click again to file its own follow-up card');
  queue(rows(w).get('bug1')).click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => [p.url, p.body]), [['control', { action: 'heals', args: ['harm', 'bug1'], repo: 'sample' }]]);
});

// Bug it catches: the detail panel of a Real bug (its button, or its hint: review E3) still reads Move up to harm, or
// another kind's panel reads Queue harm card.
test('Detail panel: a Real bug reads Queue harm card, another kind keeps Move up to harm', () => {
  const w = show(), up = () => w.document.querySelector('.sh-detail button[data-act="harm"]').textContent;
  const hint = () => w.document.querySelector('.sh-detail .sh-acts + .sh-hint').textContent;
  rows(w).get('bug2').querySelector('.sh-open').click();
  assert.equal(up(), 'Queue harm card');
  assert.match(hint(), /^Queue its harm card when/);
  rows(w).get('cln').querySelector('.sh-open').click();
  assert.equal(up(), 'Move up to harm');
  assert.match(hint(), /^Move up to harm when/);
});

// Bug it catches: the bar keeps Move up to harm with only Real bug rows checked, or says Queue harm cards for mixed rows.
test('Selection bar: Queue 2 harm cards with two Real bug rows checked, Move up to harm with mixed rows', () => {
  const w = show();
  check(w, 'bug1'); check(w, 'bug2');
  assert.equal(barUp(w).textContent, 'Queue 2 harm cards');
  check(w, 'cln');
  assert.equal(barUp(w).textContent, 'Move up to harm');
});

// Bug it catches (issue 3139): the sheet asked `heals batch --count` again on each redraw of a new snapshot, and while
// its filing was on its way; each count of a large batch is a long run on the build machine under the list's lock.
test('Batch sheet: 5 draws of one set of kept entries send 1 count, and none while the filing is on its way', async () => {
  const w = v2({ query: '?tab=selfheals&sheet=batch%7Csample%7Carea%3Aboard' });
  let answer;
  w.replies = { control: new Promise((r) => { answer = r; }) };
  // Each count asked: its command, then its ids sorted (the sheet sends them in its own order).
  const counts = () => w.posts.filter((p) => p.url === 'control' && p.body.args.includes('--count')).map((p) => [...p.body.args.slice(0, 3), ...p.body.args.slice(3).sort()]);
  for (let i = 0; i < 5; i += 1) { if (i) refresh(w); show(w, {}, T0 + i * 60000); await settle(); }
  assert.deepEqual(counts(), [['batch', 'area:board', '--count', 'bug1', 'bug2', 'cln']]);
  answer({ ok: true, status: 200, text: () => Promise.resolve('2') });
  await settle(); await settle(); await settle();
  const queueBtn = () => w.document.querySelector('.sh-sheet [data-act="sheet-queue"]');
  assert.equal(queueBtn().textContent, 'File 2 batch cards and queue');
  let filed;
  w.replies.control = new Promise((r) => { filed = r; });
  w.posts.splice(0);
  queueBtn().click(); await settle();
  queueBtn().click(); await settle();
  assert.equal(w.posts.length, 1, 'the second click sends the filing');
  assert.ok(w.posts[0].body.args.includes('--queue'));
  // A new set of kept entries and a new snapshot while the filing is on its way: no count is asked.
  const box = w.document.querySelector('.sh-sheet-row[data-key="sample:cln"] input.sh-check');
  box.checked = false; box.dispatchEvent(new w.Event('change'));
  refresh(w); show(w, {}, T0 + 5 * 60000); await settle();
  assert.deepEqual(counts(), [], 'no count while the filing is on its way');
  w.replies.control = Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('1') });
  filed({ ok: false, status: 500, text: () => Promise.resolve('refused') });
  await settle(); await settle(); await settle();
  assert.deepEqual(counts(), [['batch', 'area:board', '--count', 'bug1', 'bug2']],'the set kept now is counted once the filing ends');
});

// The Board's clock when it answers the list read again (X-Answered-At, in s): a snapshot is new enough from this on.
const SEEN = Math.ceil(T0 / 1000);
// The list a read again (GET part?tab=heals) gives, in a publication stamped now (updatedAt: a --publish stamps the
// snapshot it keeps with its own time): the entries left (those ids of the three), held (each id a batch card holds,
// with that card) and the start of the snapshot the list is of, at (its readAt, in s). docs: the list is the docs list.
function listAgain(w, left, held, at, docs = false) {
  const all = [ENTRY('bug1', 'harm'), ENTRY('bug2', 'harm'), ENTRY('cln', 'cleanup')], one = { entries: all.filter((e) => left.includes(e.id)), batched: held };
  w.partBody = () => ({ updatedAt: new Date(SEEN * 1000).toISOString(), panels: { declined: { error: null, data: { heals: [{ repo: 'sample', readAt: new Date(at * 1000).toISOString(),
    ...(docs ? { entries: [], batched: {}, docs: { areas: [], ...one } } : { ...one, docs: { areas: [], entries: [], batched: {} } }) }] } } } });
}
// The page with the three entries on the docs list, none on the Self-heals list.
function showDocs(w) {
  const d = full(T0);
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [], entries: [], batched: {},
    docs: { areas: [], batched: {}, entries: [ENTRY('bug1', 'harm'), ENTRY('bug2', 'harm'), ENTRY('cln', 'cleanup')] }, dropped: [] }];
  deliver(w, d);
}
// The batch sheet of area:board (bug1, bug2 and cln kept, counted as 2 cards) whose File and queue gets no answer: end
// ends the call ({yes, no}: its resolve and reject; by default the call fails); the list read again is listAgain's
// (left, held, at). docs: the docs sheet of the docs list.
async function fileUnanswered(left, held = {}, at = SEEN, { end = (c) => c.no(new Error('network error')), docs = false } = {}) {
  const w = v2({ query: docs ? '?tab=selfheals&list=docs&sheet=docs%7Csample%7Carea%3Aboard' : '?tab=selfheals&sheet=batch%7Csample%7Carea%3Aboard' });
  w.replies = { control: Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('2') }) };
  if (docs) showDocs(w); else show(w);
  await settle(); await settle(); await settle();
  listAgain(w, left, held, at, docs);
  const base = w.fetch;  // the shared stub's part answer has no headers: X-Answered-At, as the Board's
  w.fetch = (url, opt) => base(url, opt).then((r) => (/^part\?/.test(url) ? { ...r, headers: { get: (n) => (n === 'X-Answered-At' ? String(SEEN) : null) } } : r));
  let ctl;
  w.replies.control = new Promise((yes, no) => { ctl = { yes, no }; });
  const queueBtn = () => w.document.querySelector('.sh-sheet [data-act="sheet-queue"]');
  queueBtn().click(); await settle();
  queueBtn().click(); await settle();
  end(ctl, w); await settle(); await settle(); await settle();
  return w;
}
const pageNote = (w) => Array.from(w.document.querySelectorAll('.sh-note')).find((n) => !n.closest('.sh-sheet')).textContent;
// The page's note (not the sheet's) where the reader can see it: in no hidden pane. null: none is shown.
const shownNote = (w) => { const n = Array.from(w.document.querySelectorAll('.sh-note')).find((x) => !x.closest('.sh-sheet') && !x.closest('[hidden]')); return n ? n.textContent : null; };

test('Batch sheet: a failed refresh cannot confirm that kept entries survived an unanswered filing', async () => {
  const w = await fileUnanswered(['bug1', 'bug2', 'cln'], {}, SEEN, { end(c, page) {
    const kept = page.partBody;
    page.partBody = () => ({ ...kept(), refreshError: 'sample offline' });
    c.no(new Error('network error'));
  } });
  assert.match(w.document.querySelector('.sh-sheet .af-sum').textContent, /not known whether the entries were filed/);
  assert.equal(w.document.querySelector('.sh-sheet .sh-note').textContent, '', 'no duplicate progress in sh-note');
});

test('Batch sheet: a timed-out filing checks the list instead of claiming nothing was filed', async () => {
  const w = await fileUnanswered([], { bug1: 101, bug2: 102, cln: 'c-103' }, SEEN, {
    end: (_, page) => advance(page, (page.DASH_LIMITS.default + 10) * 1000),
  });
  assert.ok(w.partAsks.includes('part?repo=sample&tab=heals'));
  assert.match(pageNote(w), /^Filed: .*3 kept entries left it/);
});

// Bug it catches (issue 3139): a filing whose call ended with no answer said "Not filed" though the build machine had
// filed every entry; the list read again shows that they left it. The cards are those that hold them (3), not the
// count the sheet asked before the filing (2): the filing can file another number.
test('Batch sheet: no answer, and the list read again has none of the kept entries: the note says they were filed in the 3 cards that hold them', async () => {
  const w = await fileUnanswered([], { bug1: 101, bug2: 102, cln: 'c-103' });
  assert.ok((w.partAsks || []).includes('part?repo=sample&tab=heals'), `the list is read again: ${w.partAsks}`);
  const drawer = w.document.querySelector('.sh-drawer');
  assert.ok(!drawer || drawer.hidden, 'the sheet ends, as after a filing that answered');
  const t = pageNote(w);
  assert.match(t, /^Filed: .*3 kept entries left it, filed in 3 cards\./, t);
  assert.ok(!t.includes('Not filed'), t);
});

// Bug it catches (issue 3139, review): the list read at once can be the snapshot from before the filing marked its
// entries, in a publication stamped after the answer (a --publish keeps the old snapshot under a fresh updatedAt); the
// sheet said "Nothing was filed" from it. It waits for a list whose snapshot (readAt) began after the Board's answer.
test('Batch sheet: no answer, and the list read again is from before the answer: the sheet waits, then judges the new one', async () => {
  const w = await fileUnanswered(['bug1', 'bug2', 'cln'], {}, SEEN - 60);
  const t = w.document.querySelector('.sh-sheet .af-sum').textContent;
  assert.equal(w.document.querySelector('.sh-sheet .sh-note').textContent, '', 'no duplicate progress in sh-note');
  assert.ok(!t.includes('Nothing was filed'), t);
  assert.match(t, /Waiting for the next read of the list/, t);
  listAgain(w, [], { bug1: 101, bug2: 101, cln: 101 }, SEEN);
  later(w); await settle(); await settle(); await settle();
  assert.match(pageNote(w), /^Filed: .*3 kept entries left it, filed in 1 card\./);
});

// Bug it catches: with no answer and every kept entry still on the list, the note said "Nothing was filed" and to try
// again, though the build machine can have made the GitHub issue and stopped before it marked the entries
// (healsbatchone(), conveyor/lib/heals.sh): a second filing then made a second issue. The note says that it is not known,
// and to look for the issue before filing again.
test('Batch sheet: no answer, and the list read again still has all kept entries: the note says to look for an issue first', async () => {
  const w = await fileUnanswered(['bug1', 'bug2', 'cln']);
  const t = w.document.querySelector('.sh-sheet .af-sum').textContent;
  assert.equal(w.document.querySelector('.sh-sheet .sh-note').textContent, '', 'no duplicate progress in sh-note');
  assert.ok(!t.includes('Nothing was filed'), t);
  assert.match(t, /3 kept entries are still on the list/, t);
  assert.match(t, /look for that issue on GitHub before you file again/, t);
});

// Bug it catches (issue 3139): with no answer and only some kept entries gone, the sheet must give both numbers and
// keep only the entries that stayed, so a second filing does not send the filed ones again.
test('Batch sheet: no answer, and the list read again has one kept entry: the note gives 2 of 3 and the sheet keeps that entry', async () => {
  const w = await fileUnanswered(['cln'], { bug1: 101, bug2: 101 });
  const t = w.document.querySelector('.sh-sheet .af-sum').textContent;
  assert.equal(w.document.querySelector('.sh-sheet .sh-note').textContent, '', 'no duplicate progress in sh-note');
  assert.match(t, /^2 of 3 entries were filed; 1 is still on the list\. The filed ones are in 1 card\./);
  // Bug it catches too: the build machine can have made the GitHub issue of the entry still on the list and stopped
  // before it marked it (healsbatchone(), conveyor/lib/heals.sh); with no warning, a second filing made a second issue.
  assert.match(t, /look for that issue on GitHub before you file it again/, t);
  assert.deepEqual(Array.from(w.document.querySelectorAll('.sh-sheet-row'), (li) => li.dataset.key), ['sample:cln']);
});

// Bug it catches: the Board's 504 ("the change may or may not have been made") or 502 (the host did not answer) is an
// HTTP answer, so the sheet said "Not filed" for a filing that can have run. It reads the list again. One case for each
// status, the bodies dashboard_server_handler.py sends, so that a sheet that drops either one fails.
for (const [status, said] of [[504, 'devbox did not finish in time; the change may or may not have been made'], [502, 'devbox did not answer']]) {
  test(`Batch sheet: the Board answers ${status}, the filing not known: the sheet reads the list again, and never says Not filed`, async () => {
    const w = await fileUnanswered([], { bug1: 101, bug2: 101, cln: 101 }, SEEN, {
      end: (c) => c.yes({ ok: false, status, text: () => Promise.resolve(said) }) });
    assert.ok((w.partAsks || []).includes('part?repo=sample&tab=heals'), `the list is read again: ${w.partAsks}`);
    assert.match(pageNote(w), /^Filed: .*3 kept entries left it, filed in 1 card\./);
  });
}

// Bug it catches: the answer's body that fails to read after its headers (the connection drops) left the sheet on
// "Sending…" for good. It reads the list again, as for no answer.
test('Batch sheet: the answer body fails to read: the sheet reads the list again, not left on Sending', async () => {
  const w = await fileUnanswered([], { bug1: 101, bug2: 101, cln: 101 }, SEEN, {
    end: (c) => c.yes({ ok: true, status: 200, text: () => Promise.reject(new Error('connection reset')) }) });
  assert.match(pageNote(w), /^Filed: .*3 kept entries left it, filed in 1 card\./);
});

// Bug it catches: the filing of the last entries got no answer and the Board then received the empty list; the empty
// view drew no note, so the reader never saw what the list read again found.
test('Batch sheet: no answer, all filed, and the list then empty: the empty view shows the note', async () => {
  const w = await fileUnanswered([], { bug1: 101, bug2: 101, cln: 101 });
  const d = full(T0 + 1000);
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
    entries: [], batched: { bug1: 101, bug2: 101, cln: 101 }, docs: { areas: [], entries: [], batched: {} }, dropped: [] }];
  next(w, d); await settle();
  assert.match(shownNote(w) || '', /^Filed: .*3 kept entries left it, filed in 1 card\./, 'the empty view shows the note');
});

// Bug it catches: a docs filing with no answer put its note in the Self-heals list pane, which the Docs sub-tab hides.
test('Docs sheet: no answer, and the list read again has none of the kept entries: the note shows on the Docs sub-tab', async () => {
  const w = await fileUnanswered([], { bug1: 101, bug2: 101, cln: 101 }, SEEN, { docs: true });
  assert.match(shownNote(w) || '', /^Filed: .*3 kept entries left it, filed in 1 card\./, 'the note is in no hidden pane');
});

// Bug it catches (issue 3539): the Docs batch sheet hardcoded 1 card and never asked `heals docs --count`, so its
// button and footer did not show the split card count.
test('Docs sheet: asks heals docs --count and shows the multi-card count on the button and footer', async () => {
  const w = v2({ query: '?tab=selfheals&list=docs&sheet=docs%7Csample%7Carea%3Aboard' });
  let answer;
  w.replies = { control: new Promise((r) => { answer = r; }) };
  showDocs(w); await settle();
  const counts = () => w.posts.filter((p) => p.url === 'control' && p.body.args.includes('--count')).map((p) => [...p.body.args.slice(0, 3), ...p.body.args.slice(3).sort()]);
  assert.deepEqual(counts(), [['docs', 'area:board', '--count', 'bug1', 'bug2', 'cln']]);
  assert.equal(w.document.querySelector('.sh-sheet [data-act="sheet-queue"]').textContent, 'File docs sweep cards and queue');
  answer({ ok: true, status: 200, text: () => Promise.resolve('2') });
  await settle(); await settle(); await settle();
  assert.equal(w.document.querySelector('.sh-sheet [data-act="sheet-queue"]').textContent, 'File 2 docs sweep cards and queue');
  assert.match(w.document.querySelector('.sh-sheet .sh-sheet-said').textContent, /2\s*cards estimated/);
  assert.ok(w.document.querySelector('.sh-sheet-card + .sh-sheet-entries'), 'the card editor must precede a long entry list');
  w.document.querySelector('.sh-sheet-head button').click();
  await settle();
  assert.ok(w.document.querySelector('.sh-drawer').hidden, 'Close must hide the drawer');
  assert.equal(w.posts.filter(p => p.url === 'control').length, 1, 'Close must not send another request after the count');
});

// Bug it catches: a sheet the address opened (a reload) had no control in focus as its drawer opened, so the drawer
// gave the focus back to the page's body when Cancel or Self-heals list closed it, and a keyboard user had to tab in again.
[['Cancel', '[data-act="sheet-cancel"]'], ['Self-heals list', '.sh-crumb-list']].forEach(([name, sel]) => {
  test(`Batch sheet opened by a reload: ${name} gives the focus to the area's Review batch`, async () => {
    const w = show(v2({ query: '?tab=selfheals&sheet=batch%7Csample%7Carea%3Aboard' })), doc = w.document;
    await settle();
    const b = doc.querySelector(`.sh-sheet ${sel}`);
    b.focus(); b.click();
    await settle();
    assert.ok(doc.querySelector('.sh-drawer').hidden, 'the sheet is still open');
    assert.ok(doc.activeElement && doc.activeElement.matches('.sh-area[data-area="area:board"] .sh-area-batch'), `the focus is on ${doc.activeElement && doc.activeElement.outerHTML.slice(0, 80)}`);
  });
});

// Bug it catches: Add gave the focus to the new check box with the drawer left where it was (preventScroll), so after a
// scroll down the list of other areas the focused check box, above that list, was out of view.
test('Batch sheet: Add focuses the added entry\'s check box with the drawer scrolled to it', async () => {
  const w = show(v2({ query: '?tab=selfheals&view=areas' }), { area: 'area:engine' }), doc = w.document;
  doc.querySelector('.sh-area[data-area="area:board"] .sh-area-batch').click();
  await settle();
  doc.querySelector('.sh-sheet [data-act="sheet-more"]').click();
  await settle();
  const calls = [], was = w.HTMLElement.prototype.focus;
  w.HTMLElement.prototype.focus = function (o) { calls.push([this.dataset.focus, Boolean(o && o.preventScroll)]); return was.call(this, o); };
  try { doc.querySelector('.sh-sheet [data-act="sheet-add"]').click(); await settle(); } finally { w.HTMLElement.prototype.focus = was; }
  // The first focus of the check box is Add's; a later redraw may keep the focus there without a scroll.
  assert.deepEqual(calls.find(([k]) => k === 'keep:sample:bug1'), ['keep:sample:bug1', false]);
});

// Bug it catches: after a reload (or another filing removing the original area's last entry while the sheet is open),
// the sheet's original area has no Review batch button left, so openerOf() returned null and Cancel or Self-heals list
// dropped focus back to document.body.
[['Cancel', '[data-act="sheet-cancel"]'], ['Self-heals list', '.sh-crumb-list']].forEach(([name, sel]) => {
  test(`Batch sheet whose original area has no entries left: ${name} focuses a live control in the Self-heals panel`, async () => {
    const w = v2({ query: '?tab=selfheals&sheet=batch%7Csample%7Carea%3Aboard' }), doc = w.document;
    w.history.replaceState({ sheet: 'batch|sample|area:board', sheetKeys: ['sample:bug1'] }, '', w.location.href);
    const d = full(T0);
    d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
      entries: [{ ...ENTRY('bug1', 'harm'), area: 'area:engine' }], docs: { areas: [], entries: [] }, dropped: [] }];
    deliver(w, d);
    await settle();
    assert.equal(doc.querySelector('.sh-drawer').hidden, false, 'sheet restored from history with the other area entry');
    const b = doc.querySelector(`.sh-sheet ${sel}`);
    b.focus(); b.click();
    await settle();
    assert.ok(doc.querySelector('.sh-drawer').hidden, 'the sheet closed');
    assert.ok(doc.activeElement && doc.activeElement !== doc.body && doc.activeElement.matches('.sh-area[data-area="area:engine"] .sh-area-batch'),
      `focus dropped to ${doc.activeElement && doc.activeElement.outerHTML.slice(0, 80)}`);
  });
});

test('Entries smart selection and bulk Drop selected keep all matching entries across pages', async () => {
  const w = v2({ query: '?tab=selfheals&view=entries' }), doc = w.document, d = full(T0);
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
    entries: Array.from({ length: 120 }, (_, i) => ENTRY(`e${i}`, 'cleanup')), docs: { areas: [], entries: [] }, dropped: [] }];
  deliver(w, d);
  await settle();

  const pickBar = doc.querySelector('.sh-entries .sh-pick-bar');
  assert.equal(pickBar.querySelector('.sh-pick').textContent, 'Select all visible (50)');
  assert.equal(pickBar.querySelector('[data-act="pick-400"]').textContent, 'First 400 (1 wave)');
  assert.equal(pickBar.querySelector('[data-act="pick-matching"]').textContent, 'All matching (120)');

  pickBar.querySelector('[data-act="pick-all"]').click();
  await settle();
  assert.equal(doc.querySelector('.sh-bar .sh-bar-n').textContent, '50 selected');
  assert.equal(barUp(w).disabled, false);
  assert.equal(pickBar.querySelector('[data-act="pick-clear"]').textContent, 'Clear (50)');
  pickBar.querySelector('.vfy-selbar button').click();
  assert.equal(doc.querySelector('.sh-entries .vfy-dock').hidden, true, 'Invert clears a fully checked page');
  assert.equal(doc.querySelector('.sh-bar .sh-harm-hint'), null);

  // All matching selects all 120; bulk Drop selected confirms on second click and sends heals drop.
  pickBar.querySelector('[data-act="pick-matching"]').click();
  await settle();
  assert.equal(doc.querySelector('.sh-bar .sh-bar-n').textContent, '120 selected');
  w.posts.splice(0);
  const dropBtn = () => doc.querySelector('.sh-bar button[data-act="drop"]');
  assert.equal(dropBtn().textContent, 'Drop selected');
  dropBtn().click(); await settle();
  assert.deepEqual(w.posts, [], 'first click only arms Drop selected');
  assert.equal(dropBtn().textContent, 'Click again to drop 120 entries');
  dropBtn().click(); await settle(); await settle(); await settle();
  assert.equal(w.posts.length, 1);
  assert.equal(w.posts[0].body.args[0], 'drop');
  assert.equal(w.posts[0].body.args.length, 1 + 120);
});

// Bug it catches (#3668): batch sheet with > 400 entries failed to run sequential file-grouped waves with live progress
// and distinct per-wave titles, failed to retain only unfiled entries on wave 2 failure, or lacked First 100 /
// First 400 / All / None quick-keep buttons.
test('Batch sheet > 400: quick-keep buttons, sequential wave progress, and partial failure retention', async () => {
  const w = v2({ query: '?tab=selfheals&view=areas' }), doc = w.document, d = full(T0);
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
    entries: Array.from({ length: 420 }, (_, i) => ({
      ...ENTRY(`h${i}`, 'cleanup'),
      finding: `[P2] src/${i < 250 ? 'alpha' : 'beta'}.js:${i + 1} row ${i} lags`,
    })), docs: { areas: [], entries: [] }, dropped: [] }];
  deliver(w, d);
  await settle();

  doc.querySelector('.sh-area[data-area="area:board"] .sh-area-batch').click();
  await settle();
  // Quick-keep buttons: First 100, First 400, All, None.
  doc.querySelector('.sh-sheet [data-act="sheet-keep-100"]').click(); await settle();
  assert.match(doc.querySelector('.sh-sheet .sh-sheet-n').textContent, /Entries kept 100 of 420/);
  doc.querySelector('.sh-sheet [data-act="sheet-keep-none"]').click(); await settle();
  assert.match(doc.querySelector('.sh-sheet .sh-sheet-n').textContent, /Entries kept 0 of 420/);
  doc.querySelector('.sh-sheet [data-act="sheet-keep-400"]').click(); await settle();
  assert.match(doc.querySelector('.sh-sheet .sh-sheet-n').textContent, /Entries kept 400 of 420/);
  doc.querySelector('.sh-sheet [data-act="sheet-keep-all"]').click(); await settle();
  assert.match(doc.querySelector('.sh-sheet .sh-sheet-n').textContent, /Entries kept 420 of 420/);

  // A redraw between waves must not reset a P1 selection to the sheet's initial P2.
  const priority = doc.querySelector('.sh-sheet-prio');
  assert.equal(priority.value, 'P2');
  priority.value = 'P1';
  priority.dispatchEvent(new w.Event('change'));
  // File all 420: wave 1 (250 alpha) succeeds, wave 2 (170 beta) fails -> sheet retains only the 170 unfiled beta entries
  // and keeps wave 1's filed card line visible in both the sheet note and the page note.
  let wave1, wave2;
  w.posts.splice(0);
  w.replies = { control: new Promise((r) => { wave1 = r; }) };
  const qBtn = () => doc.querySelector('.sh-sheet [data-act="sheet-queue"]');
  qBtn().click(); await settle();
  qBtn().click(); await settle();
  assert.equal(qBtn().textContent, 'Filing 1 of 420');
  assert.equal(doc.querySelector('.sh-sheet .sh-note').textContent, '', 'no duplicate wave progress in sheet note');
  w.replies.control = new Promise((r) => { wave2 = r; });
  wave1({ ok: true, status: 200, text: () => Promise.resolve('filed #301') });
  await settle(); await settle();
  assert.equal(qBtn().textContent, 'Filing 251 of 420');
  assert.equal(doc.querySelector('.sh-sheet .sh-note').textContent, '', 'no duplicate wave progress in sheet note');
  w.replies = {};
  wave2({ ok: false, status: 500, text: () => Promise.resolve('gh rate limit') });
  await settle(); await settle(); await settle();

  const filePosts = w.posts.filter((p) => p.url === 'control' && p.body.args.includes('--queue'));
  assert.deepEqual(filePosts.map((p) => p.body.args.slice(7).length), [250, 170], 'file cohesion splits 250 alpha and 170 beta into 2 waves');
  const titleOf = (p) => p.body.args[p.body.args.indexOf('--title') + 1];
  assert.deepEqual(filePosts.map((p) => p.body.args[p.body.args.indexOf('--prio') + 1]), ['P1', 'P1']);
  assert.deepEqual(filePosts.map(titleOf), [
    'Self-heals batch: board (wave 1 of 2, 250 entries)',
    'Self-heals batch: board (wave 2 of 2, 170 entries)',
  ], 'each wave carries its own wave number and entry count in --title');
  assert.equal(qBtn().textContent, 'Try the 170 again');
  assert.match(qBtn().nextElementSibling?.textContent || '', /250 filed, 170 not filed/);
  assert.equal(doc.querySelector('.sh-sheet .sh-note').textContent, 'Filed 250 entries in 1 of 2 waves: filed #301.', 'sheet note keeps earlier wave card lines');
  assert.equal(pageNote(w), 'Filed 250 entries in 1 of 2 waves: filed #301.', 'page note keeps earlier wave card lines after partial failure');
  assert.match(doc.querySelector('.sh-sheet .sh-sheet-n').textContent, /Entries kept 170 of 170/, 'only unfiled wave 2 entries remain in sheet');
});

// Bug it catches (D1): filing in 3 waves must count entries (not waves), show each entry outcome, and retry only failed/unsent entries.
test('Batch sheet 3 waves: counts items across waves, shows per-entry outcomes, and Retry sends only failed entries', async () => {
  const w = v2({ query: '?tab=selfheals&view=areas' }), doc = w.document, d = full(T0);
  w.DASH_APP.healsMax.batch = 2;
  const entries = Array.from({ length: 5 }, (_, i) => ({ ...ENTRY(`w${i}`, 'cleanup'), finding: `[P2] src/f${i}.js:${i + 1} row ${i} lags` }));
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
    entries, docs: { areas: [], entries: [] }, dropped: [] }];
  deliver(w, d); await settle();
  doc.querySelector('.sh-area[data-area="area:board"] .sh-area-batch').click(); await settle();
  let wave1, wave2, wave3;
  const qBtn = () => doc.querySelector('.sh-sheet [data-act="sheet-queue"]');
  w.posts.splice(0);
  w.replies = { control: new Promise((r) => { wave1 = r; }) };
  qBtn().click(); await settle(); qBtn().click(); await settle();
  assert.equal(qBtn().textContent, 'Filing 1 of 5');
  w.replies.control = new Promise((r) => { wave2 = r; });
  wave1({ ok: true, status: 200, text: () => Promise.resolve('filed #501') });
  await settle(); await settle();
  assert.equal(qBtn().textContent, 'Filing 3 of 5');
  w.replies.control = new Promise((r) => { wave3 = r; });
  wave2({ ok: false, status: 500, text: () => Promise.resolve('rate limit') });
  await settle(); await settle(); await settle();
  assert.equal(qBtn().textContent, 'Try the 3 again');
  assert.equal(qBtn().nextElementSibling?.textContent, '2 filed, 2 not filed, 1 not sent');
  assert.equal(doc.querySelectorAll('.sh-sheet .sh-sheet-row.is-done').length, 2, 'wave 1 entries show Filed');
  assert.equal(doc.querySelectorAll('.sh-sheet .sh-sheet-row.is-bad').length, 2, 'wave 2 entries show Not filed');
  assert.equal(doc.querySelectorAll('.sh-sheet .sh-sheet-row.is-wait').length, 1, 'wave 3 entry shows Not sent');
  w.posts.splice(0);
  w.replies = { control: Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('filed #502') }) };
  qBtn().click(); await settle(); await settle(); await settle();
  const retried = w.posts.filter((p) => p.url === 'control' && p.body.args.includes('--queue')).flatMap((p) => p.body.args.slice(7));
  assert.deepEqual(retried.sort(), ['w2', 'w3', 'w4'], 'Retry sends only failed and unsent entries');
  assert.match(doc.querySelector('#toast-stack .toast.ok')?.textContent || '', /5 entries filed/);
});

// Bug it catches (D2): single multi-item sheet request must show an unnumbered ring without marks, count confirmed marks when present, and keep result toast after close.
test('Batch sheet single multi-item request: unnumbered ring without marks, counts confirmed marks, and shows toast after close', async () => {
  const w = v2({ query: '?tab=selfheals&view=areas' }), doc = w.document, d = full(T0);
  const entries = ['s0', 's1', 's2'].map((id) => ENTRY(id, 'cleanup'));
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
    entries, batched: {}, docs: { areas: [], entries: [] }, dropped: [] }];
  deliver(w, d); await settle();
  doc.querySelector('.sh-area[data-area="area:board"] .sh-area-batch').click(); await settle();
  let resolveReq;
  w.replies = { control: new Promise((r) => { resolveReq = r; }) };
  const hBtn = () => doc.querySelector('.sh-sheet [data-act="sheet-held"]');
  hBtn().click(); await settle(); hBtn().click(); await settle();
  assert.equal(hBtn().textContent, 'Filing', 'unnumbered ring when no snapshot marks confirm yet');
  assert.equal(hBtn().querySelector('.af-fill'), null, 'no fill bar when 0 confirmed');
  d.panels.declined.data.heals[0].batched = { s0: 700, s1: 700 };
  next(w, d); await settle();
  assert.equal(hBtn().textContent, 'Filing 2 of 3', 'counts confirmed entries from snapshot marks');
  resolveReq({ ok: true, status: 200, text: () => Promise.resolve('filed #700') });
  await settle(); await settle(); await settle();
  const drawer = doc.querySelector('.sh-drawer');
  assert.ok(!drawer || drawer.hidden, 'sheet closes after filing');
  assert.match(doc.querySelector('#toast-stack .toast.ok')?.textContent || '', /3 entries filed.*filed #700/);
});

// Bug it catches (D3): Audit patterns showed nothing while running and put refusals in S.note instead of beside the button.
test('Audit patterns shows running state at button and refusal beside the button', async () => {
  const w = v2({ query: '?tab=selfheals&view=tools' }), doc = w.document, d = full(T0);
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
    entries: [ENTRY('a1', 'cleanup')], docs: { areas: [], entries: [] }, dropped: [] }];
  deliver(w, d); await settle();
  let resolveReq;
  w.replies = { control: new Promise((r) => { resolveReq = r; }) };
  const btn = () => doc.querySelector('[data-act="heals-audit"]');
  btn().click(); await settle(); btn().click(); await settle();
  assert.equal(btn().textContent, 'Starting');
  assert.equal(btn().disabled, true);
  resolveReq({ ok: false, status: 409, text: () => Promise.resolve('scan already running') });
  await settle(); await settle();
  assert.equal(btn().textContent, 'Try again');
  assert.match(btn().nextElementSibling?.textContent || '', /scan already running/);
  assert.equal(pageNote(w), '', 'no duplicate refusal in page note');
});

// Bug it catches (#3668, review E3): when wave 1 of a multi-wave filing succeeded and wave 2 got no answer (504),
// finishFiling dropped wave 1's filed card lines and never read priorFiled in afterNoAnswer/judgeList.
test('Batch sheet > 400: wave 2 no-answer keeps wave 1 filed cards in both sheet note and final page note', async () => {
  const w = v2({ query: '?tab=selfheals&view=areas' }), doc = w.document, d = full(T0);
  const entries = Array.from({ length: 420 }, (_, i) => ({
    ...ENTRY(`h${i}`, 'cleanup'),
    finding: `[P2] src/${i < 250 ? 'alpha' : 'beta'}.js:${i + 1} row ${i} lags`,
  }));
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
    entries, docs: { areas: [], entries: [] }, dropped: [] }];
  deliver(w, d);
  await settle();

  doc.querySelector('.sh-area[data-area="area:board"] .sh-area-batch').click();
  await settle();
  const base = w.fetch;
  w.fetch = (url, opt) => base(url, opt).then((r) => (/^part\?/.test(url) ? { ...r, headers: { get: (n) => (n === 'X-Answered-At' ? String(SEEN) : null) } } : r));
  const betaHeld = Object.fromEntries(entries.slice(250).map((e) => [e.id, 302]));
  const partAt = (at, left, held) => () => ({ updatedAt: new Date(SEEN * 1000).toISOString(), panels: { declined: { error: null, data: { heals: [{
    repo: 'sample', readAt: new Date(at * 1000).toISOString(), entries: left, batched: held, docs: { areas: [], entries: [], batched: {} },
  }] } } } });
  w.partBody = partAt(SEEN - 60, entries.slice(250), {});

  let wave1, wave2;
  w.replies = { control: new Promise((r) => { wave1 = r; }) };
  const qBtn = () => doc.querySelector('.sh-sheet [data-act="sheet-queue"]');
  qBtn().click(); await settle();
  qBtn().click(); await settle();
  w.replies.control = new Promise((r) => { wave2 = r; });
  wave1({ ok: true, status: 200, text: () => Promise.resolve('filed #301') });
  await settle(); await settle();
  w.replies = {};
  wave2({ ok: false, status: 504, text: () => Promise.resolve('devbox did not finish in time') });
  await settle(); await settle(); await settle();

  assert.match(doc.querySelector('.sh-sheet .af-sum').textContent,
    /^Filed 250 entries in 1 of 2 waves: filed #301\. Wave 2 of 2: the build machine did not answer\. Waiting for the next read of the list/);
  assert.equal(doc.querySelector('.sh-sheet .sh-note').textContent, '', 'no duplicate progress in sh-note');
  w.partBody = partAt(SEEN, [], betaHeld);
  later(w); await settle(); await settle(); await settle();

  const drawer = doc.querySelector('.sh-drawer');
  assert.ok(!drawer || drawer.hidden, 'sheet closes once wave 2 is verified filed');
  assert.match(pageNote(w), /^Filed 250 entries in 1 of 2 waves: filed #301\. Wave 2 of 2: the build machine did not answer, but the list was read again: the 170 kept entries left it, filed in 1 card\.$/);
  assert.match(doc.querySelector('#toast-stack .toast.ok')?.textContent || '', /420 entries filed/, 'recovery ok count covers both waves');
});

// Bug it catches (E3): fileSheet() hardcoded sub='areas', so a batch sheet opened from Entries failed onSameView()
// and spawned a toast over the open drawer instead of painting progress on the sheet button.
test('Batch sheet opened from Entries uses ctSub=entries and keeps progress on the button with no toast over the drawer', async () => {
  const w = show();
  check(w, 'bug1'); check(w, 'bug2');
  w.document.querySelector('.sh-bar [data-act="heals-batch"]').click();
  await settle();
  assert.equal(w.document.documentElement.dataset.ctSub, 'entries');
  let resolveReq;
  w.replies = { control: new Promise((r) => { resolveReq = r; }) };
  const qBtn = () => w.document.querySelector('.sh-sheet [data-act="sheet-queue"]');
  qBtn().click(); await settle();
  qBtn().click(); await settle();
  assert.equal(qBtn().textContent, 'Filing', 'progress paints on sheet button in Entries view');
  assert.equal(w.document.querySelector('#toast-stack .toast.run'), null, 'no toast spawned over open drawer');
  resolveReq({ ok: false, status: 409, text: () => Promise.resolve('queue paused') });
  await settle(); await settle();
  assert.equal(qBtn().textContent, 'Try again', 'Retry paints on sheet button in Entries view');
  assert.match(w.document.querySelector('.sh-sheet-row .af-why')?.textContent || '', /queue paused/);
});

// Bug it catches (E5): detailEl() called ACT_FEEDBACK.apply() before appending buttons to acts, and drawDetail()
// never synced detailDrawerEl(), dropping refusal reasons in the narrow-viewport detail drawer.
test('Detail drawer at narrow viewport renders refusal reason beside Move up to harm', async () => {
  const w = v2({ query: '?tab=selfheals&view=entries' }), d = full();
  w.matchMedia = (q) => ({ matches: /max-width:\s*900px/.test(q), media: q, addEventListener() {}, removeEventListener() {}, addListener() {}, removeListener() {} });
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
    entries: [ENTRY('bug1', 'bug')], docs: { areas: [], entries: [] }, dropped: [] }];
  deliver(w, d);
  await settle();
  w.document.querySelector('.sh-row[data-key="sample:bug1"] .sh-open').click();
  await settle();
  const drawer = w.document.querySelector('#overlay-bg .sh-detail-drawer');
  assert.ok(drawer && !drawer.hidden, 'narrow-viewport detail drawer opens');
  w.replies = { control: { ok: false, status: 409, text: () => Promise.resolve('cannot queue now') } };
  const up = () => drawer.querySelector('button[data-act="harm"]');
  up().click(); up().click();
  await settle(); await settle();
  assert.equal(up().textContent, 'Try again');
  assert.match(up().nextElementSibling?.textContent || '', /cannot queue now/, 'refusal reason renders in detail drawer');
});

// Bug it catches (E7): Start and Stop buttons shared data-focus ('heals-check', 'heals-fix'), so Start feedback
// overwrote the Stop button once a running check/fix snapshot arrived.
test('Self-heals check Start and Stop keep distinct data-focus so Start ok does not overwrite Stop check', async () => {
  const w = v2({ query: '?tab=selfheals&view=tools' }), d = full(T0);
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
    entries: [ENTRY('bug1', 'bug')], docs: { areas: [], entries: [] }, dropped: [] }];
  deliver(w, d);
  await settle();
  w.replies = { control: { ok: true, status: 200, text: () => Promise.resolve('started') } };
  const btn = () => w.document.querySelector('.sh-check-btn');
  assert.equal(btn().dataset.focus, 'heals-check');
  btn().click(); btn().click();
  await settle(); await settle();
  assert.match(btn().textContent, /Check started/);
  const running = full(T0 + 1000);
  running.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
    entries: [ENTRY('bug1', 'bug')], docs: { areas: [], entries: [] }, dropped: [],
    check: { id: 'chk1', state: 'running', started: new Date(T0).toISOString(), counts: {} } }];
  next(w, running);
  await settle();
  assert.equal(btn().dataset.act, 'heals-check-stop');
  assert.equal(btn().dataset.focus, 'heals-check-stop', 'Stop button has distinct data-focus');
  assert.equal(btn().textContent, 'Stop check', 'Start ok feedback does not overwrite Stop check');
  assert.equal(btn().disabled, false, 'Stop check remains enabled');
});

// Bug it catches (E10): ctrl.ok({ detail }) populated st.detail and rendered a duplicate .af-sum beside visible
// buttons even though detail is toast-only on main.
test('ACT_FEEDBACK ok({ detail }) keeps message in toast only without adding .af-sum beside a visible button', async () => {
  const w = show();
  const btn = queue(rows(w).get('bug1'));
  btn.dataset.focus = 'e10-detail-btn';
  const ctrl = w.ACT_FEEDBACK.start({ key: 'e10-detail', focus: 'e10-detail-btn', btn, repo: 'sample', page: 'Self-heals', dest: 'selfheals', sub: 'entries', running: 'Pausing', done: 'Started' });
  ctrl.ok({ detail: 'Paused until 18:00' });
  await settle();
  assert.equal(Boolean(btn.nextElementSibling?.classList.contains('af-sum')), false, 'toast-only detail does not inject .af-sum beside visible button');
  assert.match(w.document.querySelector('#toast-stack .toast.ok')?.textContent || '', /Paused until 18:00/, 'detail renders in ok toast');
});

// Bug it catches (E11): twice() checked b.dataset.afPhase unconditionally, leaving guarded buttons permanently
// unclickable after ctrl.lost() re-enabled them and restored onclick.
test('twice() button remains re-armable after ctrl.lost() on Move up to harm', async () => {
  const w = show();
  w.replies = { control: Promise.reject(new Error('network down')) };
  const up = () => queue(rows(w).get('bug1'));
  up().click(); up().click();
  await settle(); await settle();
  assert.equal(up().dataset.afPhase, 'lost');
  assert.equal(up().disabled, false, 'button re-enabled after lost answer');
  w.posts.splice(0);
  w.replies = { control: { ok: true, status: 200, text: () => Promise.resolve('queued #401') } };
  up().click();
  assert.equal(w.posts.length, 0, 'first click after lost re-arms twice()');
  assert.equal(up().dataset.armed, '', 'twice() arms after lost');
  up().click();
  await settle(); await settle();
  assert.equal(w.posts.length, 1, 'second click after lost sends request');
  assert.equal(w.posts[0].body.args[0], 'harm');
});

// Bug it catches (E12): Self-heals ACT_FEEDBACK.start() omitted multiRepo: true, so acting on a non-first project
// while Show: All projects was active failed onSameView() and spawned a toast instead of painting inline feedback.
test('Batch sheet on non-first project under All projects keeps inline progress, refusal, and Retry on the button', async () => {
  const w = v2({ query: '?tab=selfheals&view=entries' }), d = full(T0);
  d.panels.declined.data.heals = [
    { repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
      entries: [ENTRY('s1', 'harm')], docs: { areas: [], entries: [] }, dropped: [] },
    { repo: 'other', repoUrl: 'https://github.com/example/other', sorted: null, days: 30, areas: [],
      entries: [{ ...ENTRY('o1', 'harm'), repo: 'other' }], docs: { areas: [], entries: [] }, dropped: [] },
  ];
  deliver(w, d);
  await settle();
  const box = rows(w).get('o1').querySelector('.sh-check');
  box.checked = true; box.dispatchEvent(new w.Event('change'));
  w.document.querySelector('.sh-bar [data-act="heals-batch"]').click();
  await settle();
  let resolveReq;
  w.replies = { control: new Promise((r) => { resolveReq = r; }) };
  const qBtn = () => w.document.querySelector('.sh-sheet [data-act="sheet-queue"]');
  qBtn().click(); await settle();
  qBtn().click(); await settle();
  assert.equal(qBtn().textContent, 'Filing', 'progress paints on sheet button for non-first project');
  assert.equal(w.document.querySelector('#toast-stack .toast.run'), null, 'no toast spawned over open drawer for non-first project');
  resolveReq({ ok: false, status: 409, text: () => Promise.resolve('other paused') });
  await settle(); await settle();
  assert.equal(qBtn().textContent, 'Try again', 'Retry paints on sheet button for non-first project');
  assert.match(w.document.querySelector('.sh-sheet-row .af-why')?.textContent || '', /other paused/);
});

// Bug it catches (F1): fillRow() updated main.lastChild before removing an existing .af-state sibling, so a harm row
// in a batch action duplicated .sh-row-meta and its Queue harm card button on every run -> bad redraw.
test('Harm rows in a batch action keep one .sh-row-meta and one Queue harm card button across state changes', async () => {
  const w = show();
  check(w, 'bug1'); check(w, 'bug2');
  let resolveReq;
  w.replies = { control: new Promise((r) => { resolveReq = r; }) };
  const drop = () => w.document.querySelector('.sh-bar button[data-act="drop"]');
  drop().click(); drop().click();
  await settle();
  const bug1 = () => rows(w).get('bug1');
  assert.equal(bug1().querySelectorAll('p.sh-row-meta').length, 1, 'one p.sh-row-meta while running');
  assert.equal(bug1().querySelectorAll('button[data-act="harm"]').length, 1, 'one Queue harm card button while running');
  resolveReq({ ok: false, status: 409, text: () => Promise.resolve('cannot drop') });
  await settle(); await settle();
  assert.equal(bug1().querySelectorAll('p.sh-row-meta').length, 1, 'one p.sh-row-meta after failure');
  assert.equal(bug1().querySelectorAll('button[data-act="harm"]').length, 1, 'one Queue harm card button after failure');
  assert.equal(bug1().querySelectorAll('.af-state').length, 1, 'one .af-state after failure');
});

// Bug it catches (F2, F7): Self-heals cleared BAR_FB_KEYS only inside barEl() when rs.length > 0 and after fillRow()
// ran, leaving stale .is-bad/.af-state badges, an error toast, and afRetry=1 (bypassing twice()) on clear or uncheck.
test('Self-heals Entries: pick-clear, unchecking all rows, and unchecking one row clear failed Drop feedback before row redraw', async () => {
  const failTwo = async () => {
    const w = show();
    check(w, 'bug1'); check(w, 'bug2');
    w.replies = { control: { ok: false, status: 409, text: () => Promise.resolve('drop blocked') } };
    const drop = () => w.document.querySelector('.sh-bar button[data-act="drop"]');
    drop().click(); drop().click();
    await settle(); await settle();
    assert.equal(drop().textContent, 'Try again');
    assert.ok(rows(w).get('bug1').classList.contains('is-bad'));
    assert.ok(rows(w).get('bug2').classList.contains('is-bad'));
    return w;
  };
  const assertCleared = (w, reselect = false) => {
    assert.equal(w.ACT_FEEDBACK.stateOf('heals:drop:bar-drop'), null, 'bar-drop feedback cleared');
    assert.equal(w.document.querySelector('#toast-stack .toast.bad'), null, 'no stale error toast');
    for (const id of ['bug1', 'bug2']) {
      const li = rows(w).get(id);
      assert.equal(li.classList.contains('is-bad'), false, `${id} drops .is-bad`);
      assert.equal(li.querySelector('.af-state'), null, `${id} drops .af-state`);
    }
    if (reselect) {
      check(w, 'bug1'); check(w, 'bug2');
      const drop = w.document.querySelector('.sh-bar button[data-act="drop"]');
      assert.equal(drop.textContent, 'Drop selected');
      assert.equal(drop.dataset.afRetry, undefined, 're-selection does not restore afRetry');
      w.posts.splice(0);
      drop.click();
      assert.equal(w.posts.length, 0, 'first click re-arms twice() instead of dropping immediately');
      assert.match(drop.textContent, /Click again to drop 2 entries/);
    }
  };
  // 1. Top pick bar Clear (2)
  const w1 = await failTwo();
  w1.document.querySelector('.sh-entries [data-act="pick-clear"]').click();
  await settle();
  assertCleared(w1, true);
  // 2. Uncheck both rows manually
  const w2 = await failTwo();
  for (const id of ['bug1', 'bug2']) {
    const b = rows(w2).get(id).querySelector('.sh-check');
    b.checked = false; b.dispatchEvent(new w2.Event('change'));
  }
  await settle();
  assertCleared(w2, true);
  // 3. Uncheck 1 of 2 rows: clears before fillRow() so neither row keeps stale badges on that draw
  const w3 = await failTwo();
  const b1 = rows(w3).get('bug1').querySelector('.sh-check');
  b1.checked = false; b1.dispatchEvent(new w3.Event('change'));
  assertCleared(w3, false);
});

// Bug it catches (F3): leave() and sheetEl() cleared only phase === 'bad', leaving phase === 'lost' active after
// afterNoAnswer/judgeList finished, which spawned a stale toast on close and kept stale lost state on reopen or toggle.
test('Batch sheet: closing or changing kept entries after judgeList ends in lost clears the lost feedback state', async () => {
  // 1. Close via Cancel, verify no stale toast, and reopen the same area sheet cleanly.
  const w1 = await fileUnanswered(['cln'], { bug1: 101, bug2: 101 });
  const q1 = () => w1.document.querySelector('.sh-sheet [data-act="sheet-queue"]');
  assert.equal(q1().dataset.afPhase, 'lost');
  w1.document.querySelector('.sh-sheet [data-act="sheet-cancel"]').click();
  await settle(); await settle();
  assert.equal(w1.ACT_FEEDBACK.stateOf('heals-sheet:batch:sample:area:board:queue'), null, 'lost feedback cleared on close');
  assert.equal(w1.document.querySelector('#toast-stack .toast.warn, #toast-stack .toast.bad'), null, 'no stale lost toast after close');
  // Reopen the same area sheet (cln is still on the list)
  w1.document.querySelector('.sh-area[data-area="area:board"] .sh-area-batch')?.click();
  await settle();
  if (w1.document.querySelector('.sh-sheet')) {
    assert.equal(q1().dataset.afPhase, undefined, 'reopened sheet has no stale lost button phase');
    assert.equal(w1.document.querySelector('.sh-sheet .af-sum'), null, 'reopened sheet has no stale lost summary');
  }
  // 2. Toggle kept entry on an open sheet in lost state
  const w2 = await fileUnanswered(['bug1', 'bug2', 'cln']);
  const q2 = () => w2.document.querySelector('.sh-sheet [data-act="sheet-queue"]');
  assert.equal(q2().dataset.afPhase, 'lost');
  const toggle = w2.document.querySelector('.sh-sheet-row .sh-check');
  toggle.checked = false; toggle.dispatchEvent(new w2.Event('change'));
  await settle();
  assert.equal(w2.ACT_FEEDBACK.stateOf('heals-sheet:batch:sample:area:board:queue'), null, 'lost feedback cleared when kept entries change');
  assert.equal(q2().dataset.afPhase, undefined, 'button drops stale lost phase after kept change');
  assert.equal(w2.document.querySelector('.sh-sheet .af-sum'), null, 'summary drops stale lost message after kept change');
});

// Bug it catches (F1): replacing Self-heals tool buttons in toolsBar left the old button's .af-sum and .af-why
// siblings orphaned beside Stop check, Choose ... first, or another project's button.
test('Self-heals check Start .af-sum is removed when replaced by Stop check and does not linger after okTimer', async () => {
  const w = v2({ query: '?tab=selfheals&view=tools' }), d = full(T0);
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
    entries: [ENTRY('bug1', 'bug')], docs: { areas: [], entries: [] }, dropped: [] }];
  deliver(w, d);
  await settle();
  w.replies = { control: { ok: true, status: 200, text: () => Promise.resolve('started') } };
  const btn = () => w.document.querySelector('.sh-check-btn');
  const head = () => btn().closest('.sh-chk-head');
  btn().click(); btn().click();
  await settle(); await settle();
  assert.equal(head().querySelector('.af-sum[data-for-focus="heals-check"]')?.textContent, 'started');
  const running = full(T0 + 1000);
  running.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
    entries: [ENTRY('bug1', 'bug')], docs: { areas: [], entries: [] }, dropped: [],
    check: { id: 'chk1', state: 'running', started: new Date(T0).toISOString(), counts: {} } }];
  next(w, running);
  await settle();
  assert.equal(btn().dataset.focus, 'heals-check-stop');
  assert.equal(head().querySelector('.af-sum'), null, 'old Start .af-sum removed when Stop check replaces button');
  assert.equal(head().querySelector('.af-why'), null, 'no stale .af-why beside Stop check');
  advance(w, 3000);
  await settle();
  assert.equal(head().querySelector('.af-sum'), null, 'no orphaned .af-sum remains after okTimer fires');
});

// Bug it catches (F1, E1, E2): refusing Run check now, Run comment fix, or Audit patterns (409) and switching Show to All
// projects or another project left the previous project's .af-why refusal span orphaned or repainted sample's refusal
// and Try again button onto the other project's buttons via multiRepo: true + sync().
test('Self-heals tool button refusals clear when switching to All projects or another project and restore on return', async () => {
  const mk = (now) => {
    const d = full(now);
    d.panels.machine.data.repos = ['sample', 'other'];
    const list = (repo) => ({ repo, repoUrl: `https://github.com/example/${repo}`, sorted: null, days: 30, areas: [],
      entries: [{ ...ENTRY('bug1', 'bug'), repo }], docs: { areas: [], entries: [] }, dropped: [],
      fixable: { ids: ['bug1'], estimate: 0.05 } });
    d.panels.declined.data.heals = [list('sample'), list('other')];
    return d;
  };
  const w = v2({ query: '?tab=selfheals&view=tools&project=sample' });
  deliver(w, mk(T0));
  await settle();
  w.replies = { control: { ok: false, status: 409, text: () => Promise.resolve('sample refused') } };
  for (const sel of ['.sh-check-btn', '.sh-fixrun-btn', '.sh-audit']) {
    const b = () => w.document.querySelector(sel);
    b().click(); b().click();
    await settle(); await settle();
    assert.match(b().closest('.sh-chk-head').querySelector('.af-why')?.textContent || '', /sample refused/, `${sel} shows refusal on sample`);
  }
  w.CT_OVERLAYS.setProject('');
  await settle();
  for (const sel of ['.sh-check-btn', '.sh-fixrun-btn', '.sh-audit']) {
    const b = w.document.querySelector(sel);
    assert.match(b.textContent, /^Choose /, `${sel} switches to Choose ... first on All projects`);
    assert.equal(b.closest('.sh-chk-head').querySelector('.af-why'), null, `${sel} clears sample .af-why on All projects`);
  }
  w.CT_OVERLAYS.setProject('other');
  await settle();
  assert.equal(w.CT_OVERLAYS.currentRepo(), 'other', 'switched Show to other project');
  for (const sel of ['.sh-check-btn', '.sh-fixrun-btn', '.sh-audit']) {
    const b = w.document.querySelector(sel);
    assert.equal(b.disabled, false, `${sel} is enabled on other project`);
    assert.ok(b.dataset.focus, `${sel} keeps its data-focus on other project`);
    assert.equal(b.closest('.sh-chk-head').querySelector('.af-why'), null, `${sel} has no sample .af-why on other project`);
    assert.equal(b.dataset.afRetry, undefined, `${sel} does not carry sample Try again on other project`);
    assert.notEqual(b.textContent, 'Try again', `${sel} shows its own label on other project`);
  }
  w.CT_OVERLAYS.setProject('sample');
  await settle();
  assert.equal(w.CT_OVERLAYS.currentRepo(), 'sample', 'switched Show back to sample project');
  for (const sel of ['.sh-check-btn', '.sh-fixrun-btn', '.sh-audit']) {
    const b = w.document.querySelector(sel);
    assert.match(b.closest('.sh-chk-head').querySelector('.af-why')?.textContent || '', /sample refused/, `${sel} restores sample refusal on return`);
  }
});

// Bug it catches (F1): removing heals-fix-land when savedCount drops to 0 left its .af-why refusal orphaned in toolsBar.
test('Self-heals Land the saved work removes its .af-why sibling when cleared', async () => {
  const mk = (kept) => {
    const d = full(T0);
    d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
      entries: [ENTRY('bug1', 'bug')], docs: { areas: [], entries: [] }, dropped: [],
      fixable: { ids: ['bug1'], estimate: 0.05 },
      fix: { id: 'fix1', state: 'stopped', started: new Date(T0).toISOString(), counts: {},
        landing: [{ step: 'judge', landed: false, kept }], entries: [{ id: 'bug1', file: 'src/bug1.js', result: 'open', step: 'judge' }] } }];
    return d;
  };
  const w = v2({ query: '?tab=selfheals&view=tools' });
  deliver(w, mk(true));
  await settle();
  w.replies = { control: { ok: false, status: 409, text: () => Promise.resolve('cannot land yet') } };
  const land = () => w.document.querySelector('[data-act="heals-fix-land"]');
  const head = () => w.document.querySelector('.sh-fixrun-btn').closest('.sh-chk-head');
  land().click(); land().click();
  await settle(); await settle();
  assert.match(head().querySelector('.af-why[data-for-focus="heals-fix-land"]')?.textContent || '', /cannot land yet/);
  next(w, mk(false));
  await settle();
  assert.equal(land(), null, 'land button removed when savedCount drops to 0');
  assert.equal(head().querySelector('.af-why[data-for-focus="heals-fix-land"]'), null, 'orphaned .af-why removed with land button');
});

// Bug it catches (F2): leave() and sheetEl() only cleared phase 'bad', so a 504 + failed refresh (unknown()) left
// phase 'lost' active, spawning a non-expiring warning toast on Cancel and stale 0 of 3 filed / .af-sum / Waiting
// chips when reopening or changing kept entries.
test('Batch sheet: Cancel after unknown() clears lost state without warning toast and reopens clean', async () => {
  const w = await fileUnanswered(['bug1', 'bug2', 'cln'], {}, SEEN, { end: (c, page) => {
    const kept = page.partBody;
    page.partBody = () => ({ ...kept(), refreshError: 'sample offline' });
    c.yes({ ok: false, status: 504, text: () => Promise.resolve('devbox did not finish in time; the change may or may not have been made') });
  } });
  const qBtn = () => w.document.querySelector('.sh-sheet [data-act="sheet-queue"]');
  assert.equal(qBtn().textContent, '0 of 3 filed');
  assert.match(w.document.querySelector('.sh-sheet .af-sum')?.textContent || '', /not known whether the entries were filed/);
  assert.ok(w.document.querySelector('.sh-sheet-row .af-state'), 'Waiting chips shown while lost');
  w.document.querySelector('.sh-sheet [data-act="sheet-cancel"]').click();
  await settle(); await settle();
  assert.equal(w.document.querySelector('#toast-stack .toast.warn'), null, 'Cancel after unknown() does not spawn a permanent warning toast');
  w.document.querySelector('.sh-area[data-area="area:board"] [data-act="heals-batch"]').click();
  await settle();
  assert.notEqual(qBtn().textContent, '0 of 3 filed', 'reopened sheet button is not stuck on 0 of 3 filed');
  assert.equal(w.document.querySelector('.sh-sheet .af-sum'), null, 'reopened sheet has no stale .af-sum');
  assert.equal(w.document.querySelector('.sh-sheet-row .af-state'), null, 'reopened sheet has no stale Waiting chips');
});

// Bug it catches (F2): unchecking an entry in an open batch sheet after unknown() left stale 0 of 3 filed, .af-sum,
// and Waiting row chips because sheetEl() only checked st.phase === 'bad'.
test('Batch sheet: unchecking an entry after unknown() clears stale lost state', async () => {
  const w = await fileUnanswered(['bug1', 'bug2', 'cln'], {}, SEEN, { end: (c, page) => {
    const kept = page.partBody;
    page.partBody = () => ({ ...kept(), refreshError: 'sample offline' });
    c.yes({ ok: false, status: 504, text: () => Promise.resolve('devbox did not finish in time; the change may or may not have been made') });
  } });
  const qBtn = () => w.document.querySelector('.sh-sheet [data-act="sheet-queue"]');
  assert.equal(qBtn().textContent, '0 of 3 filed');
  const box = w.document.querySelector('.sh-sheet-row[data-key="sample:bug1"] .sh-check');
  box.checked = false;
  box.dispatchEvent(new w.Event('change'));
  await settle();
  assert.notEqual(qBtn().textContent, '0 of 3 filed', 'changing kept selection clears stale lost button label');
  assert.equal(w.document.querySelector('.sh-sheet .af-sum'), null, 'changing kept selection clears stale .af-sum');
  assert.equal(w.document.querySelector('.sh-sheet-row .af-state'), null, 'changing kept selection clears stale Waiting chips');
});

// Bug it catches (h41f9000e4323): leave(true) kept both sheet feedback keys after File and queue succeeded (or
// judgeList confirmed), so a prior File held failure leaked and spawned a stale .toast.bad after closing.
test('Batch sheet: succeeding on File and queue clears prior File held error without spawning a stale error toast', async () => {
  const w = show(v2({ query: '?tab=selfheals' }));
  await settle();
  w.document.querySelector('.sh-area[data-area="area:board"] [data-act="heals-batch"]').click();
  await settle();
  w.replies = { control: { ok: false, status: 409, text: () => Promise.resolve('held refused') } };
  const heldBtn = () => w.document.querySelector('.sh-sheet [data-act="sheet-held"]');
  const queueBtn = () => w.document.querySelector('.sh-sheet [data-act="sheet-queue"]');
  heldBtn().click(); heldBtn().click();
  await settle(); await settle();
  assert.equal(w.ACT_FEEDBACK.stateOf('heals-sheet:batch:sample:area:board:held')?.phase, 'bad');
  w.replies = { control: { ok: true, status: 200, text: () => Promise.resolve('queued 3') } };
  queueBtn().click(); queueBtn().click();
  await settle(); await settle();
  assert.equal(w.ACT_FEEDBACK.stateOf('heals-sheet:batch:sample:area:board:held'), null, 'prior File held error cleared on close');
  assert.equal(w.document.querySelector('#toast-stack .toast.bad'), null, 'no stale error toast after File and queue succeeded');
});

// Bug it catches (h41f9000e4323): judgeList confirmation path at line 589 also called leave(true), leaking a prior
// File held failure after an unanswered File and queue was confirmed filed.
test('Batch sheet: judgeList confirming File and queue clears prior File held error without spawning a stale error toast', async () => {
  const w = show(v2({ query: '?tab=selfheals&sheet=batch%7Csample%7Carea%3Aboard' }));
  w.replies = { control: Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('2') }) };
  await settle(); await settle(); await settle();
  const heldBtn = () => w.document.querySelector('.sh-sheet [data-act="sheet-held"]');
  const queueBtn = () => w.document.querySelector('.sh-sheet [data-act="sheet-queue"]');
  w.replies.control = Promise.resolve({ ok: false, status: 409, text: () => Promise.resolve('held refused') });
  heldBtn().click(); heldBtn().click();
  await settle(); await settle();
  assert.equal(w.ACT_FEEDBACK.stateOf('heals-sheet:batch:sample:area:board:held')?.phase, 'bad');
  listAgain(w, [], { bug1: 101, bug2: 101, cln: 101 }, SEEN, false);
  const base = w.fetch;
  w.fetch = (url, opt) => base(url, opt).then((r) => (/^part\?/.test(url) ? { ...r, headers: { get: (n) => (n === 'X-Answered-At' ? String(SEEN) : null) } } : r));
  w.replies.control = Promise.reject(new Error('network error'));
  queueBtn().click(); queueBtn().click();
  await settle(); await settle(); await settle();
  assert.equal(w.ACT_FEEDBACK.stateOf('heals-sheet:batch:sample:area:board:held'), null, 'prior File held error cleared after judgeList confirms');
  assert.equal(w.document.querySelector('#toast-stack .toast.bad'), null, 'no stale error toast after judgeList confirms');
});
