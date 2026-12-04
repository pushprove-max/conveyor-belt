// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Queue, its view Held & Queued (the Board panel; the loop bar and Push and tests at their Live
// Floor views), on v2.html's page: the panel keeps its nodes
// through a refresh (#1936, parts/board-rows.js), so a kept card, pin, button, choice or line must act on and show the
// new snapshot, not the one it was first drawn from. The identity of each panel's rows is checked in
// dashboard-inplace.test.mjs. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, next, settle, P, CONTROL, full, bcard, column, act, record, cases, queueCards } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const key = (w, el, k) => el.dispatchEvent(new w.KeyboardEvent('keydown', { key: k, bubbles: true }));
// v2's page on Queue, at Held & Queued; q: more of the address.
const queue = (q = '') => v2({ query: `?tab=overview&view=board${q}` });
// Each panel in the view that shows it (shown()): Held & Queued shows only the Board, the loop bar is Live Floor's On
// the Belt and Push and tests its Push & Checks. Bug it catches: a check that read or clicked a hidden panel.
const board = (w) => shown(w, 'board'), loopP = (w) => shown(w, 'board-loop'), pushP = (w) => shown(w, 'board-push');

// Bug it catches: a held card kept its node when it became an umbrella of a split, and its right arrow still released
// it: the release clears the hold and builds nothing, as an umbrella is never picked.
test('the Board: a kept card\'s arrow keys act on its new snapshot', () => {
  const w = queue();
  deliver(w, full());
  const was = bcard(w, 76);
  const d = full();
  d.panels.board.data.held[0].umbrella = [90, 91];
  next(w, d);
  assert.equal(bcard(w, 76), was, 'the card is the node it was');
  key(w, was, 'ArrowRight');
  assert.deepEqual(w.posts.splice(0), [], 'ArrowRight on #76, now split into #90 and #91, sends no release');
});

// Bug it catches: a held card's Queue, kept when the card came to wait on an issue too, released it with no "Still
// waits on" line, as it read the card's first snapshot.
test('the Board: a kept Queue button releases the card as its new snapshot has it', async () => {
  const w = queue();
  deliver(w, full());
  const was = act(bcard(w, 76), 'release');
  const d = full();
  d.panels.board.data.held[0].reasons = [{ kind: 'you' }, { kind: 'waits', waitsFor: [99] }];
  next(w, d);
  assert.equal(act(bcard(w, 76), 'release'), was, 'Queue is the node it was');
  w.reply = record({ held: [] });
  was.click();
  await settle();
  assert.match(bcard(w, 76).textContent, /Released from hold\. Still waits on #99\./, 'Queue on #76 with reasons [you, waits #99]');
});

// Bug it catches: a kept pin's Move up swapped it with the pin above it in the order of its first draw.
test('the Board: a kept pin\'s Move up swaps it with the pin above it now', () => {
  const w = queue();
  const at = (order) => { const d = full(); d.panels.board.data.control = { ...CONTROL, order }; return queueCards(d, order); };
  deliver(w, at(['c-a', 'c-b', 'c-c']));
  const pin = () => board(w).querySelector('.board-pin[data-card="c-c"]'), was = pin();
  next(w, at(['c-b', 'c-a', 'c-c']));
  assert.equal(pin(), was, 'the pin is the node it was');
  act(was, 'pin-up').click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'order', args: ['--was', '["c-b","c-a","c-c"]', 'c-b', 'c-c', 'c-a'], repo: 'sample' }], 'Move up on c-c over order [c-b, c-a, c-c]');
});

// Bug it catches (F3 of #1936's review): a refresh gave the focus on c-c's Move up to the first Move up in the panel,
// c-b's, so the next Enter moved the wrong pin.
test('the Board: a refresh leaves the focus on the pin\'s own Move up', () => {
  const w = queue();
  const at = (title) => { const d = full(); d.panels.board.data.control = { ...CONTROL, order: ['c-a', 'c-b', 'c-c'] }; d.panels.board.data.queue[0].title = title; return queueCards(d, ['c-a', 'c-b', 'c-c']); };
  deliver(w, at('First title'));
  const up = act(board(w).querySelector('.board-pin[data-card="c-c"]'), 'pin-up');
  up.focus();
  next(w, at('Renamed title'));
  assert.equal(w.document.activeElement, up, 'order [c-a, c-b, c-c], focus on c-c\'s Move up, a queued title changed');
});

// Bug it catches: Resume kept its node from paused to stopped, and its Undo still paused the loop again.
test('the Board: a kept Resume reads its Undo from the loop as it is now', async () => {
  const w = queue();
  const at = (mode, state) => { const d = full(); Object.assign(d.panels.board.data, { state, control: { ...CONTROL, mode } }); return d; };
  deliver(w, at('pause', 'paused'));
  const was = act(loopP(w), 'resume');
  next(w, at('stop', 'stopped'));
  assert.equal(act(loopP(w), 'resume'), was, 'Resume is the node it was');
  w.reply = record({ mode: 'run' });
  was.click();
  await settle();
  assert.equal(act(loopP(w), 'undo'), null, 'Resume from stopped (mode stop): no Undo to pause');
});

// Bug it catches: a kept choice kept the value the owner picked after Clear set it back.
test('the Board: Clear sets a kept choice of the filter row back', () => {
  const w = queue('&bprio=P1');
  deliver(w, full());
  const prio = () => board(w).querySelector('.board-viewbar [data-act="bprio"]'), was = prio();
  assert.equal(was.value, 'P1');
  const text = board(w).querySelector('.board-viewbar [data-filter="text"]');
  text.value = 'nothing like it'; text.dispatchEvent(new w.Event('input'));
  act(column(w, 'held'), 'filter-clear').click();
  assert.equal(prio(), was, 'the choice is the node it was');
  assert.equal(was.value, '', 'and shows Any priority after Clear');
});

// Bug it catches: a card's buttons, turned off while a change was out, stayed off once it was answered, as the card
// kept its node.
test('the Board: a kept card\'s buttons are on again once a change is answered', async () => {
  const w = queue();
  deliver(w, full());
  const hold = act(bcard(w, 21), 'hold');
  w.reply = record({ held: [76, 20] });
  act(bcard(w, 20), 'hold').click();
  assert.equal(hold.disabled, true, 'off while Hold of #20 is out');
  await settle();
  assert.equal(act(bcard(w, 21), 'hold'), hold, 'Hold of #21 is the node it was');
  assert.equal(hold.disabled, false, 'and on once Hold of #20 is answered');
});

// Bug it catches: the empty Queue's line, kept, showed its first count of the issues held back (its words are text of
// its own beside its link); and the line with its "see Held" link was drawn anew when that count changed.
test('the Board: the empty Queue\'s line shows the new count of issues held back', () => {
  const w = queue();
  const at = (skipped) => { const d = full(); Object.assign(d.panels.board.data, { queue: [], skipped }); return d; };
  const d = at(full().panels.board.data.skipped);
  deliver(w, d);
  assert.match(column(w, 'queue').textContent, /Holds keep 2 issues back/);
  const line = () => column(w, 'queue').querySelector('.board-queue-empty'), was = line(), link = act(was, 'held-see');
  next(w, at([]));
  assert.equal(line(), was, 'the line is the node it was (skipped [] after skipped [#23])');
  assert.equal(act(was, 'held-see'), link, 'and its see Held link too');
  assert.match(column(w, 'queue').textContent, /Nothing queued\. Holds keep 1 issue back: see Held\./);
  assert.doesNotMatch(column(w, 'queue').textContent, /2 issues/, 'with skipped [] after skipped [#23]');
});

// Bug it catches: the split line, kept, still began with "does not know" once the host said how the issues split.
test('the Board: the split line shows the split once the host says it', () => {
  const w = queue();
  deliver(w, full());
  const split = () => board(w).querySelector('.board-split');
  assert.match(split().textContent, /^The Board does not know how the open issues split/);
  const d = full();
  d.panels.board.data.open = { count: 6, split: { queued: 3, you: 1, labelOrRule: 1, landed: 0, belt: 2 }, held: [], umbrellas: [] };
  next(w, d);
  assert.match(split().textContent, /^6 open3 queued1 held by you/, 'open.split given after open null');
  assert.doesNotMatch(split().textContent, /does not know/, 'and the line it showed before is gone');
});

// Bug it catches: with no project to steer, each refresh drew Push and tests anew (its "Nothing to steer here" and
// every check run), as only a project's panels were kept.
test('the Board: with no project to steer, a refresh keeps Push and tests and its check runs', () => {
  const w = queue();
  const at = (error) => { const d = full(); d.panels.board.data = { repo: null, repos: ['sample', 'widgetshop'], checkRuns: [{ repo: 'widgetshop', error }] }; return d; };
  deliver(w, at('not read'));
  const body = pushP(w).querySelector('.panel-body'), tile = body.querySelector('.board-checkrun[data-repo="widgetshop"]');
  const own = w.Element.prototype.replaceChildren, on = [];
  w.Element.prototype.replaceChildren = function (...a) { on.push(this); return own.apply(this, a); };
  next(w, at('not read again'));
  assert.deepEqual(on.filter((n) => n === body || body.contains(n)).map((n) => n.className), [], 'no replaceChildren in Push and tests (repo null, the run\'s error changed)');
  assert.equal(body.querySelector('.board-checkrun[data-repo="widgetshop"]'), tile, 'the check run is the node it was');
  assert.match(tile.textContent, /not read again/);
});

// Bug it catches: a part's link, kept when its card moved from Queue to Held, still looked for the card in Queue.
test('the Board: a parent\'s part links to its card in the column it is in now', () => {
  const w = queue();
  const at = (held) => {
    const d = full(), b = d.panels.board.data;
    b.open = { count: 6, split: null, held: [], umbrellas: [{ issue: 40, title: 'The parent', url: `${P}/40`, parts: ['#21'], closed: [], all: 1, done: 0 }] };
    if (held) { b.control = { ...CONTROL, held: [76, 21] }; b.held.push(b.queue.splice(1, 1)[0]); }
    return d;
  };
  deliver(w, at(false));
  next(w, at(true));
  board(w).querySelector('.board-part[data-part="#21"] [data-act="part-card"]').click();
  assert.equal(w.document.activeElement, column(w, 'held').querySelector('.bcard[data-issue="21"]'), 'the link of #21, now held, shows its card in Held');
});

// Bug it catches: a second red run on the same commit, with the same failed cases and a new id, kept Push anyway as
// the first run drew it: its first click armed the first run's id, so no question showed, and the second click sent
// that id, which the host refuses.
test('the Board: a kept Push anyway asks first and sends the id of the red run shown now', () => {
  const w = queue();
  const at = (id) => {
    const d = full(), last = { id, kind: 'run', sha: 'a'.repeat(40), state: 'failed', cases: [{ case: 'x.test: breaks', verdict: 'fix', issue: 101 }] };
    Object.assign(d.panels.board.data, { unpushed: [{ card: 'c1-7', issue: 7 }], fullTest: { command: true, why: null, running: null, last } });
    return d;
  };
  deliver(w, at('0123456789ab'));
  const was = act(pushP(w), 'push-anyway');
  next(w, at('ba9876543210'));
  assert.equal(act(pushP(w), 'push-anyway'), was, 'Push anyway is the node it was');
  was.click();
  assert.match(was.textContent, /^Click again: push 1 landed card over a red suite/, 'the first click on run ba9876543210 (after run 0123456789ab) asks first');
  assert.deepEqual(w.posts.splice(0), [], 'and sends nothing');
  was.click();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action: 'full-test', args: ['anyway', 'ba9876543210'], repo: 'sample' }], 'the second click on run ba9876543210, after run 0123456789ab');
});

// Bug it catches: each refresh took a long column's Show more and Show all out and drew them anew, so the button the
// owner was on lost the focus; a kept pair must show the cards of the new snapshot.
const LONG_COLUMN = { queue: 1000, held: 2000 };
for (const k of ['queue', 'held']) {
  test(`the Board: a refresh keeps ${k}'s Show more and Show all, and they show the new snapshot`, () => {
    const w = queue(), n = LONG_COLUMN[k] + 150;
    const at = (title) => {
      const d = full();
      d.panels.board.data[k] = Array.from({ length: 279 }, (_, i) => ({ repo: 'example', card: null, issue: LONG_COLUMN[k] + i, title: i === 150 ? title : `Issue ${i}`, url: `${P}/${LONG_COLUMN[k] + i}`, priority: 'P2', followup: false, retried: false }));
      return d;
    };
    deliver(w, at('Issue 150'));
    const box = column(w, k).querySelector(':scope > .show-more'), more = act(box, 'list-more'), all = act(box, 'list-all'), said = all.textContent;
    next(w, at('Renamed 150'));
    assert.equal(column(w, k).querySelector(':scope > .show-more'), box, `${k}: Show more's box is the node it was (#${n} renamed)`);
    assert.deepEqual([act(box, 'list-more'), act(box, 'list-all')], [more, all], `${k}: and its two buttons too`);
    assert.match(said, /^Show all \(\d+\)$/);
    assert.equal(all.textContent, said, `${k}: the same count of issues`);
    more.click();
    assert.match(bcard(w, n).textContent, /Renamed 150/, `${k}: Show more after #${n} was renamed shows its new title`);
  });
}

// Bug it catches (F4 and F5 of #1936's review): a refresh gave the focus on Queue's Show more or Show all to Held's,
// and on the second check run's lane Show more to the first run's, as each is the first of its kind in the panel.
test('the Board: a refresh leaves the focus on the Show more or Show all it was on', () => {
  const w = queue();
  const lanes = Array.from({ length: 7 }, (_, i) => ({ name: `lane${i}`, state: 'passed', sec: 1 }));
  const at = (title) => {
    const d = full(), b = d.panels.board.data;
    for (const [k, from] of Object.entries(LONG_COLUMN)) {
      b[k] = Array.from({ length: 279 }, (_, i) => ({ repo: 'example', card: null, issue: from + i, title: i ? `Issue ${i}` : title, url: `${P}/${from + i}`, priority: 'P2', followup: false, retried: false }));
    }
    b.checkRuns = ['sample', 'widgetshop'].map((repo) => ({ repo, name: title, sha: 'abc1234', started: d.updatedAt, ended: null, done: 7, all: 7, counts: { passed: 7 }, lanes }));
    return d;
  };
  deliver(w, at('First'));
  const run = (repo) => pushP(w).querySelector(`.board-checkrun[data-repo="${repo}"]`);
  const own = [['queue Show more', () => act(column(w, 'queue'), 'list-more')], ['queue Show all', () => act(column(w, 'queue'), 'list-all')],
    ['widgetshop lanes Show more', () => act(run('widgetshop'), 'lanes-more')]];
  own.forEach(([what, get], i) => {
    const was = get();
    assert.ok(was, `${what} is drawn`);
    was.focus();
    next(w, at(`Renamed ${i}`));
    assert.equal(w.document.activeElement, was, `focus on ${what}, queue and held of 279 issues each, two check runs of 7 lanes, a title changed`);
  });
});

// Bug it catches: a queued review follow-up renamed with its "[P1] file:line" form kept, had its title drawn anew
// (replaceChildren on the kept title, a part of a kept card) once its new text was set.
test('the Board: a kept follow-up\'s finding title shows its new words in place', () => {
  const w = queue();
  const at = (said) => { const d = full(); d.panels.board.data.queue[0].title = `[P1] conveyor/lib/run.sh:12 ${said}`; return d; };
  deliver(w, at('The run stops early.'));
  const card = bcard(w, 20), title = card.querySelector(':scope > .board-title'), level = title.querySelector(':scope > .chip'), place = title.querySelector(':scope > .title-at');
  assert.ok(level && place, 'the title of #20 is drawn as a finding');
  const own = w.Element.prototype.replaceChildren, on = [];
  w.Element.prototype.replaceChildren = function (...a) { on.push(this); return own.apply(this, a); };
  next(w, at('The run stops too late.'));
  assert.equal(bcard(w, 20), card, 'the card is the node it was');
  assert.equal(card.querySelector(':scope > .board-title'), title, 'and its title too');
  assert.equal(title.querySelector(':scope > .title-said').textContent, 'The run stops too late.', 'the title shows its new words');
  assert.deepEqual([title.querySelector(':scope > .chip'), title.querySelector(':scope > .title-at')], [level, place], 'its level and its place are the nodes they were');
  assert.deepEqual(on.filter((n) => card.contains(n)).map((n) => n.className), [], 'no replaceChildren in #20 ("[P1] conveyor/lib/run.sh:12 The run stops early." renamed)');
});
