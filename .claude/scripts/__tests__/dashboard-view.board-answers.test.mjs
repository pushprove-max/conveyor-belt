// SPDX-License-Identifier: Apache-2.0
// The Board's control answers against the snapshots after them (panels/board.js heard, render): which answer a newer
// snapshot replaces, and what a project switch keeps of one. Shared setup: dashboard-view.helpers.mjs (the snapshot,
// the posts) and dashboard-view.ct2-helpers.mjs (the page).
import assert from 'node:assert/strict';
import { T0, full, iso, clone, next, settle, act, bcard, inCol, record, cases } from './dashboard-view.helpers.mjs';
import { v2, two, showAt, shown } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const DAY = 86400000;

// Bug it catches: an answer that did not change the mode (a Hold, with `mode: run`) was held for minutes against a
// newer snapshot of another mode, as a Pause answer is, so a pause made on the build machine showed as Running and the
// bar offered Pause until the hold ran out.
test('Board: a Hold answer gives way to a newer snapshot that says paused', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' }); next(w, full());
  w.reply = record({ held: [76, 20] });
  act(bcard(w, 20), 'hold').click(); await settle(); await settle();
  const d = full(T0 + 60000), b = d.panels.board.data;
  Object.assign(b, { state: 'paused', control: { ...b.control, mode: 'pause', held: [76, 20] } });
  next(w, d);
  assert.equal(shown(w, 'board-loop').querySelector('.board-state').dataset.state, 'paused');
});

// Bug it catches: a Pause click the engine did not save (the host's run of `control pause` ran out of time while a
// turn held the card records' lock) shows no reason on the Board, or loses it to the snapshots that came while it was
// out, so the owner thinks the belt is paused while it goes on picking.
test('Board: a Pause the host did not save shows the host\'s reason', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' }); next(w, full());
  const why = 'main did not finish in time; the change may or may not have been made';
  let answer;
  w.reply = { ok: false, status: 504, text: () => new Promise((r) => { answer = () => r(why); }) };
  act(shown(w, 'board-loop'), 'pause').click(); await settle();
  // The host's run waits for the turn's lock: the snapshots of the running loop come in while the click is out.
  next(w, full(T0 + 30000)); await settle();
  answer(); await settle(); await settle();
  next(w, full(T0 + 60000)); await settle();
  assert.deepEqual(w.posts.map((p) => p.body.action), ['pause']);
  assert.match(shown(w, 'board-loop').textContent, /Not done: main did not finish in time; the change may or may not have been made/);
});

// Bug it catches: a switch to another project and back kept the Hold's answer but dropped when the card was held, so
// under Time in column the card held just now took its old queue time (two days) and went ahead of one held yesterday.
test('Board: after a switch away and back, a card held just now keeps its hold time', async () => {
  const d = two(), b = d.panels.board.data;
  b.queue[1].since = iso(T0 - DAY);
  b.queue[0].since = iso(T0 - 2 * DAY); b.held[0].since = iso(T0 - DAY);
  b.repos = ['sample', 'widgetshop'];
  b.others = { widgetshop: { ...clone(b), repo: 'widgetshop', repos: undefined, others: undefined } };
  const w = v2({ list: ['board'], query: '?tab=overview&view=board&project=sample&bsort=time' }); next(w, d);
  w.reply = record({ held: [76, 20] });
  act(bcard(w, 20), 'hold').click(); await settle(); await settle();
  // #23 (held by a rule, with no time) sorts last.
  assert.deepEqual(inCol(w, 'held'), [76, 20, 23], 'before the switch');
  showAt(w, 'widgetshop'); showAt(w, 'sample');
  assert.deepEqual(inCol(w, 'held'), [76, 20, 23], 'after the switch back');

  // Back in its snapshot column, #20 used to regain its two-day-old queue time on a switch.
  w.reply = record({ held: [76] }, T0 + 1000);
  act(bcard(w, 20), 'release').click(); await settle(); await settle();
  assert.deepEqual(inCol(w, 'queue'), [21, 20, 22], 'just queued');
  showAt(w, 'widgetshop'); showAt(w, 'sample');
  assert.deepEqual(inCol(w, 'queue'), [21, 20, 22], 'still behind yesterday’s issue after switching back');
});

// Bug it catches: a Pause for one project that timed out after the owner switched to another showed a bare `Not done`
// in the other project's Pause and stop panel, so nothing said the pause failed for the project it was sent to.
test('Board: a Pause that times out after a project switch names its own project', async () => {
  const d = two(), b = d.panels.board.data;
  b.repos = ['sample', 'widgetshop'];
  b.others = { widgetshop: { ...clone(b), repo: 'widgetshop', repos: undefined, others: undefined } };
  const w = v2({ list: ['board'], query: '?tab=overview&view=board&project=sample' }); next(w, d);
  // The host's timeout answer (dashboard_server_handler.py: HTTP 504 with its reason) comes after the switch.
  const why = 'main did not finish in time; the change may or may not have been made';
  let answer;
  w.reply = { ok: false, status: 504, text: () => new Promise((r) => { answer = () => r(why); }) };
  act(shown(w, 'board-loop'), 'pause').click(); await settle();
  showAt(w, 'widgetshop');
  answer(); await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => [p.body.action, p.body.repo]), [['pause', 'sample']]);
  assert.match(shown(w, 'board-loop').textContent, new RegExp(`Not done for sample: ${why}`));
});

// Bug it catches: one busy flag for the whole Board, whatever the project: while a Hold was out for sample, a Hold in
// widgetshop was refused with Wait (its buttons off), though a change to one project does not touch the other's.
test('Board: a change out for one project does not hold an action in another', async () => {
  const d = two(), b = d.panels.board.data;
  b.repos = ['sample', 'widgetshop'];
  b.others = { widgetshop: { ...clone(b), repo: 'widgetshop', repos: undefined, others: undefined } };
  const w = v2({ list: ['board'], query: '?tab=overview&view=board&project=sample' }); next(w, d);
  w.reply = new Promise(() => {});  // sample's Hold stays out for the whole case
  act(bcard(w, 20), 'hold').click(); await settle();
  showAt(w, 'widgetshop');
  act(bcard(w, 20), 'hold').click(); await settle();
  assert.deepEqual(w.posts.map((p) => [p.body.action, p.body.repo]), [['hold', 'sample'], ['hold', 'widgetshop']]);
});

// Self-heals entry h5e3f485c4a98. Bug it catches: clicking a Board pin action (Move up) while a Rules change is
// Sending showed "Wait: the build machine did not answer the last change yet.", and when Rules answered,
// board.js hear() redrew the Board without clearing the Wait message.
test('Board: Wait shown while a Rules change is Sending clears once Rules answers', async () => {
  const d = full();
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, d);
  w.DASH_APP.control.sending(1, 'sample');
  act(bcard(w, 21), 'up').click(); await settle();
  const note = () => shown(w, 'board').querySelector('.board-note');
  assert.match(note().textContent, /^Wait:/, 'Board shows Wait while Rules change is out');
  w.DASH_APP.control.answered(null, 'sample', { ...d.panels.board.data.control, order: [20] }, T0 + 1000, false);
  w.DASH_APP.control.sending(-1, 'sample');
  await settle();
  assert.doesNotMatch(note().textContent, /^Wait:/, 'Wait message must clear once Rules answers');
});

// Bug it catches: a Board change refused while a Rules change is Sending dropped the Undo from the previous Board
// change, or replaced its Done text with Wait after a repeated click instead of bringing the Done line and Undo back.
test('Board: Wait shown while a Rules change is Sending keeps the Undo from before and puts it back once Rules answers', async () => {
  const d = full();
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, d);
  w.reply = record({ held: [76, 20] });
  act(bcard(w, 20), 'hold').click(); await settle(); await settle();
  const note = () => shown(w, 'board').querySelector('.board-note');
  assert.match(note().textContent, /^Done\./, 'Hold Done line shown before Wait');
  assert.ok(note().querySelector('[data-act="undo"]'), 'Hold Done line has Undo');
  w.DASH_APP.control.sending(1, 'sample');
  act(bcard(w, 22), 'up').click(); await settle();
  assert.match(note().textContent, /^Wait: the build machine did not answer the last change yet\./, 'Board shows Wait while Rules change is out');
  assert.ok(note().querySelector('[data-act="undo"]'), 'Undo from before stays on the Wait line');
  // A second refused click while still waiting keeps the original Done text as `was`.
  act(bcard(w, 22), 'up').click(); await settle();
  w.DASH_APP.control.answered(null, 'sample', { ...d.panels.board.data.control, held: [76, 20], order: [22] }, T0 + 1000, false);
  w.DASH_APP.control.sending(-1, 'sample');
  await settle();
  assert.doesNotMatch(note().textContent, /^Wait:/, 'Wait message clears once Rules answers');
  assert.match(note().textContent, /^Done\./, 'Done text from before comes back after Wait clears');
  const undoBtn = note().querySelector('[data-act="undo"]');
  assert.ok(undoBtn, 'Undo button stays usable after Wait clears');
  w.reply = record({ held: [76] });
  undoBtn.click(); await settle(); await settle();
  assert.deepEqual(w.posts.at(-1).body, { action: 'release', args: ['20'], repo: 'sample' }, 'restored Undo still sends the opposite change');
});

// Bug it catches (#4644 slice 4): Board Pause showed "Sending…" in .board-note instead of Pausing in its button,
// and lost progress/Undo when Pause turned into Resume.
test('Board: Pause shows Pausing on its button with no Sending… line, then Started toast with Undo', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, full());
  let resolvePause;
  w.reply = new Promise((r) => { resolvePause = r; });
  const pauseBtn = act(shown(w, 'board-loop'), 'pause');
  pauseBtn.click();
  await settle();
  assert.match(act(shown(w, 'board-loop'), 'pause').textContent, /Pausing/, 'button shows Pausing');
  assert.ok(act(shown(w, 'board-loop'), 'pause').classList.contains('is-run'), 'button has is-run');
  assert.doesNotMatch(shown(w, 'board-loop').querySelector('.board-note').textContent, /Sending/, 'no legacy Sending… line');
  resolvePause(record({ mode: 'pause' }));
  await settle(); await settle();
  const stack = w.document.getElementById('toast-stack');
  assert.ok(stack && /Started/.test(stack.textContent), 'toast reports Started once Pause swaps to Resume');
  assert.ok(stack.textContent.includes('Undo'), 'toast keeps Undo action');
});

// Bug it catches (E3): button() kept lastBtn after non-sending clicks (first click of Stop now), so a later
// keyboard or Undo send() hijacked that unrelated button's label and focus key.
test('Board: non-sending button click clears lastBtn so a later Undo does not hijack it', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, full());
  w.reply = record({ held: [76, 20] });
  act(bcard(w, 20), 'hold').click(); await settle(); await settle();
  const stopBtn = act(shown(w, 'board-loop'), 'stop');
  const stopOrig = stopBtn.textContent;
  stopBtn.click(); // first click only arms Stop now; it does not send
  assert.equal(stopBtn.getAttribute('aria-pressed'), 'true', 'Stop now armed on first click');
  let resolveUndo;
  w.reply = new Promise((r) => { resolveUndo = r; });
  shown(w, 'board').querySelector('[data-act="undo"]').click();
  await settle();
  assert.notEqual(stopBtn.dataset.afPhase, 'run', 'Undo must not bind ACT_FEEDBACK onto Stop now');
  assert.doesNotMatch(stopBtn.textContent, /Resuming/, 'Stop now label must not change to Undo verb');
  assert.ok(stopBtn.textContent.includes('Click again') || stopBtn.textContent === stopOrig);
  resolveUndo(record({ held: [76] }));
  await settle(); await settle();
});

// Bug it catches (E5): fbStart() omitted dest/sub and used Queue for board-loop/board-push, so Show on a toast from
// another view never navigated back to On the Belt or Push & Checks.
test('Board: Pause and Push landed set dest, sub and page on ACT_FEEDBACK for Show navigation', async () => {
  const d = full();
  d.panels.board.data.unpushed = [{ sha: 'abc123456789', subject: 'test commit' }];
  d.panels.board.data.fullTest = { command: true };
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, d);
  let resolvePause;
  w.reply = new Promise((r) => { resolvePause = r; });
  act(shown(w, 'board-loop'), 'pause').click();
  await settle();
  const pState = w.ACT_FEEDBACK.stateOf('board-loop:sample:pause');
  assert.equal(pState.page, 'On the Belt');
  assert.equal(pState.dest, 'live');
  assert.equal(pState.sub, 'active');
  resolvePause(record({ mode: 'pause' }));
  await settle(); await settle();

  // E6: double-clicking guarded Push landed resets the armed prompt before ACT_FEEDBACK locks origLabel.
  w.reply = new Promise(() => {});
  const pushBtn = act(shown(w, 'board-push'), 'push-landed');
  pushBtn.click();
  assert.match(pushBtn.textContent, /Click again/, 'first click arms Push landed');
  pushBtn.click();
  await settle();
  const pushState = w.ACT_FEEDBACK.stateOf('board-guard:sample:push-landed');
  assert.equal(pushState.page, 'Push & Checks');
  assert.equal(pushState.dest, 'live');
  assert.equal(pushState.sub, 'push');
  assert.equal(pushState.origLabel, 'Push landed', 'origLabel must be unarmed text, not confirmation prompt');
});

// Bug it catches (E2): card seat Pick for me inside .board-foot lost its ACT_FEEDBACK ring/Asking state on redraw
// because foot() did not call ACT_FEEDBACK.sync().
test('Board seats: Pick for me inside .board-foot keeps Asking and Try again across redraws', async () => {
  const w = v2({ query: '?tab=live&view=active' });
  next(w, full());
  shown(w, 'belt').querySelector('[data-act="inspect"]').click();
  w.document.querySelector('#card-inspect .insp-tabs [data-tab="seats"]').click();
  let rejectPick;
  w.reply = { ok: false, status: 502, text: () => new Promise((r) => { rejectPick = () => r('judge down'); }) };
  const ask = () => w.document.querySelector('#card-inspect .board-foot [data-act="seats-pick"]');
  assert.ok(ask(), 'Pick for me button rendered in inspector .board-foot');
  ask().click();
  await settle();
  assert.match(ask().textContent, /Asking/, 'Pick for me keeps Asking after .board-foot redraw');
  assert.ok(ask().classList.contains('is-run'), 'Pick for me keeps is-run after redraw');
  rejectPick();
  await settle(); await settle();
  assert.equal(ask().textContent, 'Try again', 'Pick for me keeps Try again after refusal redraw');
  // E1: clicking Try again fires only one judge pick POST.
  w.posts.length = 0;
  w.reply = new Promise(() => {});
  ask().click();
  await settle();
  assert.equal(w.posts.length, 1, 'Try again sends exactly one POST');
});

// Bug it catches (E5): fbPlace('foot:inspect:...') hardcoded live/active and multi-project views omitted
// multiRepo: true, so opening Card Inspector from Push & Checks or acting on a second project while currentRepo()
// returned another project skipped button sync and popped a toast while the button was visible.
test('Board E5: Card Inspector from Push & Checks and multi-repo Push & Checks keep button state with no spurious toast', async () => {
  const d = full();
  const base = d.panels.board.data;
  const beta = { ...clone(base), repo: 'beta', unpushed: [{ sha: 'def123456789', subject: 'beta commit' }], fullTest: { command: true } };
  beta.review[0].repo = 'beta';
  Object.assign(base, { repo: 'alpha', repos: ['alpha', 'beta'], others: { beta } });
  d.panels.belt.data.cards[0].repo = 'beta';
  const w = v2({ query: '?tab=live&view=push&repo=alpha' });
  next(w, d);

  // 1) Push & Checks action on beta while ?repo=alpha makes CT_OVERLAYS.currentRepo() return 'alpha'.
  assert.equal(w.CT_OVERLAYS.currentRepo(), 'alpha');
  const betaPushBox = Array.from(shown(w, 'board-push').querySelectorAll('[data-repo="beta"]')).find((el) => el.querySelector('[data-act="push-landed"]'));
  assert.ok(betaPushBox, 'beta push controls rendered under All projects');
  w.reply = new Promise(() => {});
  const betaPush = act(betaPushBox, 'push-landed');
  const pushFocus = betaPush.dataset.focus;
  betaPush.click();
  betaPush.click();
  await settle();
  const pushSt = w.ACT_FEEDBACK.stateOf(pushFocus);
  assert.ok(pushSt, 'beta push started ACT_FEEDBACK state');
  assert.equal(pushSt.multiRepo, true, 'board-push sets multiRepo: true');
  assert.equal(pushSt.dest, 'live');
  assert.equal(pushSt.sub, 'push');
  assert.match(act(shown(w, 'board-push'), 'push-landed').textContent, /Starting/, 'beta Push landed keeps Starting on button');
  assert.equal(w.document.getElementById('toast-stack')?.textContent || '', '', 'no spurious toast while beta button is visible');

  // 2) Card Inspector opened from Push & Checks (live/push) keeps live/push + multiRepo: true on Pick for me.
  w.ACT_FEEDBACK.clear(pushFocus);
  const inspectBtn = shown(w, 'belt').querySelector('[data-act="inspect"]');
  assert.ok(inspectBtn, 'belt Inspect button exists');
  w.document.documentElement.dataset.ctDest = 'live';
  w.document.documentElement.dataset.ctSub = 'push';
  inspectBtn.click();
  w.document.querySelector('#card-inspect .insp-tabs [data-tab="seats"]').click();
  const ask = () => w.document.querySelector('#card-inspect .board-foot [data-act="seats-pick"]');
  assert.ok(ask(), 'Pick for me button rendered in Card Inspector');
  let rejectPick;
  w.reply = { ok: false, status: 502, text: () => new Promise((r) => { rejectPick = () => r('judge down'); }) };
  ask().click();
  await settle();
  const pickSt = w.ACT_FEEDBACK.stateOf(ask().dataset.focus);
  assert.equal(pickSt.dest, 'live', 'Card Inspector records active dest (live)');
  assert.equal(pickSt.sub, 'push', 'Card Inspector records active sub (push), not hardcoded active');
  assert.equal(pickSt.multiRepo, true, 'Card Inspector sets multiRepo: true');
  assert.match(ask().textContent, /Asking/, 'Pick for me keeps Asking while open from Push & Checks');
  assert.equal(w.document.getElementById('toast-stack')?.textContent || '', '', 'no spurious toast for visible Inspector button');
  rejectPick();
  await settle(); await settle();
  assert.equal(ask().textContent, 'Try again', 'Pick for me shows Try again after refusal');
});

// Bug it catches (E11): board.js onRetry passed `from` (undefined) instead of `where`, and board-seats.js sendAll/pick
// re-read S.from, so clicking Try again after acting in Queue bound feedback to Queue and dropped button progress.
test('Board E11: Try again keeps the original view after acting in another panel', async () => {
  const w = v2({ query: '?tab=live&view=active' });
  next(w, full());

  // 1) Pause on On the Belt (board-loop -> live/active).
  w.reply = { ok: false, status: 500, text: async () => 'pause failed' };
  const pauseBtn = () => act(shown(w, 'board-loop'), 'pause');
  pauseBtn().click();
  await settle(); await settle();
  assert.equal(pauseBtn().textContent, 'Try again');

  // Switch to Queue and act there so S.from becomes 'board'.
  shown(w, 'board');
  bcard(w, 20).click();
  shown(w, 'board-loop');

  let resolvePause;
  w.reply = new Promise((r) => { resolvePause = r; });
  pauseBtn().click();
  await settle();
  const pauseSt = w.ACT_FEEDBACK.stateOf('board-loop:sample:pause');
  assert.equal(pauseSt.page, 'On the Belt', 'Pause retry keeps On the Belt page');
  assert.equal(pauseSt.dest, 'live', 'Pause retry keeps live dest');
  assert.equal(pauseSt.sub, 'active', 'Pause retry keeps active sub');
  assert.match(pauseBtn().textContent, /Pausing/, 'Pause retry keeps Pausing on button');
  assert.equal(w.document.getElementById('toast-stack')?.textContent || '', '', 'no Queue toast for visible Pause button');
  resolvePause(record({ mode: 'pause' }));
  await settle(); await settle();

  // 2) Pick for me in Card Inspector (foot:inspect: -> live/active).
  w.ACT_FEEDBACK.clear('board-loop:sample:pause');
  shown(w, 'belt').querySelector('[data-act="inspect"]').click();
  w.document.querySelector('#card-inspect .insp-tabs [data-tab="seats"]').click();
  const ask = () => w.document.querySelector('#card-inspect .board-foot [data-act="seats-pick"]');
  w.reply = { ok: false, status: 502, text: async () => 'judge down' };
  ask().click();
  await settle(); await settle();
  assert.equal(ask().textContent, 'Try again');

  // Act in Queue so S.from becomes 'board', then return and retry Pick for me.
  shown(w, 'board');
  bcard(w, 20).click();
  shown(w, 'board-loop');
  w.reply = new Promise(() => {});
  const pickFocus = ask().dataset.focus;
  ask().click();
  await settle();
  const pickSt = w.ACT_FEEDBACK.stateOf(pickFocus);
  assert.equal(pickSt.page, 'Card Inspector', 'Pick for me retry keeps Card Inspector page');
  assert.equal(pickSt.dest, 'live', 'Pick for me retry keeps live dest');
  assert.equal(pickSt.sub, 'active', 'Pick for me retry keeps active sub');
  assert.match(ask().textContent, /Asking/, 'Pick for me retry keeps Asking on button');

  // 3) Save (sendAll) in Card Inspector (foot:inspect: -> live/active).
  w.ACT_FEEDBACK.clear(pickFocus);
  w.document.querySelector('#card-inspect .board-foot [data-act="seats"]').click();
  const cliSel = w.document.querySelector('#card-inspect .board-foot select[data-act="seat-cli-builder"]');
  if (cliSel && cliSel.options.length > 1) {
    cliSel.value = cliSel.options[1].value;
    cliSel.dispatchEvent(new w.Event('change', { bubbles: true }));
  }
  const modelSel = w.document.querySelector('#card-inspect .board-foot select[data-act="seat-model-builder"]');
  assert.ok(modelSel && modelSel.options.length > 1, 'builder model picker has a selectable option');
  modelSel.value = modelSel.options[1].value;
  modelSel.dispatchEvent(new w.Event('change', { bubbles: true }));
  const save = () => w.document.querySelector('#card-inspect .board-foot [data-act="seats-save"]');
  w.reply = { ok: false, status: 500, text: async () => 'save failed' };
  save().click();
  await settle(); await settle();
  assert.equal(save().textContent, 'Try again');

  shown(w, 'board');
  bcard(w, 20).click();
  shown(w, 'board-loop');
  w.reply = new Promise(() => {});
  const saveFocus = save().dataset.focus;
  save().click();
  await settle();
  const saveSt = w.ACT_FEEDBACK.stateOf(saveFocus);
  assert.equal(saveSt.page, 'Card Inspector', 'Save retry keeps Card Inspector page');
  assert.equal(saveSt.dest, 'live', 'Save retry keeps live dest');
  assert.equal(saveSt.sub, 'active', 'Save retry keeps active sub');
  assert.match(save().textContent, /Saving/, 'Save retry keeps Saving on button');
});

// Bug it catches (F1): sendAll()'s onRetry dropped each caller's post-success cleanup (S.seats = null and
// S.picks.delete(key)), leaving the Settings form or judge-picked box open after Try again succeeded with 200 OK.
test('Board seats: Save and Apply retry success clears the open Settings form and judge-picked box', async () => {
  const w = v2({ query: '?tab=live&view=active' });
  next(w, full());
  shown(w, 'belt').querySelector('[data-act="inspect"]').click();
  w.document.querySelector('#card-inspect .insp-tabs [data-tab="seats"]').click();

  // 1) Pick for me -> Apply fails with 502 -> Try again succeeds with 200 OK -> picked box closes.
  const seat = { model: 'example-model', why: 'Good fit.' };
  w.reply = { ok: true, status: 200, text: async () => JSON.stringify({ builder: seat, reviewer: seat, judge: seat }) };
  w.document.querySelector('#card-inspect .board-foot [data-act="seats-pick"]').click();
  await settle(); await settle();
  const apply = () => w.document.querySelector('#card-inspect .board-foot [data-act="seats-apply"]');
  assert.ok(apply(), 'Apply button shown after Pick for me');
  w.reply = { ok: false, status: 502, text: async () => 'apply failed' };
  apply().click();
  await settle(); await settle();
  assert.equal(apply().textContent, 'Try again');
  w.reply = record({ cards: {} }, T0 + 1000);
  apply().click();
  await settle(); await settle();
  assert.equal(w.document.querySelector('#card-inspect .board-seats-picked'), null, 'Apply retry success closes picked-settings box');

  // 2) Settings -> Save fails with 502 -> Try again succeeds with 200 OK -> Settings form closes.
  w.document.querySelector('#card-inspect .board-foot [data-act="seats"]').click();
  const cliSel = w.document.querySelector('#card-inspect .board-foot select[data-act="seat-cli-builder"]');
  if (cliSel && cliSel.options.length > 1) {
    cliSel.value = cliSel.options[1].value;
    cliSel.dispatchEvent(new w.Event('change', { bubbles: true }));
  }
  const modelSel = w.document.querySelector('#card-inspect .board-foot select[data-act="seat-model-builder"]');
  assert.ok(modelSel && modelSel.options.length > 1, 'builder model picker has a selectable option');
  modelSel.value = modelSel.options[1].value;
  modelSel.dispatchEvent(new w.Event('change', { bubbles: true }));
  const save = () => w.document.querySelector('#card-inspect .board-foot [data-act="seats-save"]');
  w.reply = { ok: false, status: 502, text: async () => 'save failed' };
  save().click();
  await settle(); await settle();
  assert.equal(save().textContent, 'Try again');
  w.reply = record({ cards: {} }, T0 + 2000);
  save().click();
  await settle(); await settle();
  assert.equal(w.document.querySelector('#card-inspect .board-seats-form'), null, 'Save retry success closes Settings form');
});
