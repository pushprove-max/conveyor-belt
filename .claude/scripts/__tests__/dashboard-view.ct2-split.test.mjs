// SPDX-License-Identifier: Apache-2.0
// The rule Split large issues (#270) on Control Tower v2's page (index.html): its row on the Rules destination (the
// control record's rules.split: off, shadow or on), the umbrella in Held on Queue's board, and the Health Status
// measure of the checked cards. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, next, settle, full, act, record, rulesP, ruled, panel, withOpen, dragTo, P, cases } from './dashboard-view.helpers.mjs';
import { v2, queue, telemetryPage } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// The Rules part with the rule as given; none: a record from an engine before the rule.
function rules(split) {
  const d = full(), r = d.panels.rules.data;
  const rs = { ...r.control.rules };
  delete rs.split;
  r.control = { ...r.control, rules: { ...rs, ...(split === 'none' ? {} : { split }) } };
  return d;
}
const row = (w) => ruled(w).querySelector('[data-rule="split"]');
const pressed = (w) => ['split-off', 'split-shadow', 'split-on'].map((a) => act(rulesP(w), a).getAttribute('aria-pressed'));
const sent = async (w, fn) => { fn(); await settle(); return w.posts.splice(0).map((p) => p.body); };

// Bugs this guards: the owner could not set the rule from the Board; the row did not show its three settings with the
// one in force, nor what Shadow means; a change sent nothing, or a word the engine does not take.
test('Rules: Split large issues shows Off, Shadow and On, says what Shadow does, and sends the setting chosen', async () => {
  const w = v2({ tab: 'rules' });
  deliver(w, rules('shadow'));
  assert.deepEqual(pressed(w), ['false', 'true', 'false'], 'shadow is the setting in force');
  assert.match(row(w).textContent, /shadow: the verdict is recorded, and the issue is built whole/);
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'split-shadow').click()), [], 'the setting in force sends nothing');
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'split-on').click()), [{ action: 'rules', args: ['split=on'], repo: 'sample' }]);
  next(w, rules('on'));
  assert.deepEqual(pressed(w), ['false', 'false', 'true']);
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'split-off').click()), [{ action: 'rules', args: ['split=off'], repo: 'sample' }]);
});

// Bug this guards: a record with no rules.split (an engine before the rule) was sent a rule it refuses.
test('Rules: Split large issues, unset, is not sent to an engine that does not know it', () => {
  const w = v2({ tab: 'rules' });
  deliver(w, rules('none'));
  assert.ok(['split-off', 'split-shadow', 'split-on'].every((a) => act(rulesP(w), a).disabled), 'an older engine is sent none of them');
  assert.match(row(w).textContent, /needs a newer Conveyor/);
});

// Bug this guards: the setup (#250) asks every project rule, and it left Split large issues unasked. Its default is
// On; a record that names no rule confirmed but holds Off shows Off until the rule is set (#1968: the setup keeps a
// value the record holds), and a click on On sends it, from the setup (setup: true). It is asked on the first step,
// Queue & intake, with the other rows of that Rules group the record holds.
test('Setup: a project not yet onboarded is asked Split large issues, with On as its default', async () => {
  const w = v2({ tab: 'rules' });
  const d = rules('off');
  d.panels.rules.data.control.onboarded = null;
  deliver(w, d);
  const box = w.document.getElementById('onboard');
  assert.deepEqual(Array.from(box.querySelectorAll('.onboard-body .rules-row'), (r) => r.dataset.rule), ['build', 'never', 'dep-guard', 'start', 'split']);
  assert.equal(act(box, 'onboard-default-split').textContent, 'default: On');
  assert.equal(act(box, 'split-off').getAttribute('aria-pressed'), 'true', 'the row shows the Off the record holds');
  assert.deepEqual(await sent(w, () => act(box, 'split-on').click()), [{ action: 'rules', args: ['split=on'], repo: 'sample', setup: true }]);
  assert.equal(box.querySelector('[data-rule="split"]').dataset.set, 'true');
});

// Bugs this guards (#1130): an umbrella of a split showed as a plain held issue with a Queue button that cleared the
// hold and built nothing, with no word on why; an issue waiting on it named only the umbrella; and a slice in Held only
// because it waits on another issue was labelled held.
// #9 split into #7 (landed today), #63 (in review), #21 (queued), #76 (held by you), #77 (in Held only as it waits on
// #76) and #99 (closed on an earlier day); #30 waits on #9, so its wait line names the same 6 slices.
function umbrellaBoard() {
  const w = queue();
  const d = withOpen({ held: [
    { repo: 'sample', issue: 76, title: 'Split the PROD stack', url: `${P}/76`, priority: 'P2', labels: [], reasons: [{ kind: 'you' }] },
    { repo: 'sample', issue: 9, title: 'Big one', url: `${P}/9`, priority: 'P2', labels: [], reasons: [{ kind: 'you' }], umbrella: [7, 63, 21, 76, 77, 99] },
    { repo: 'sample', issue: 77, title: 'After the stack', url: `${P}/77`, priority: 'P2', labels: [], reasons: [{ kind: 'waits', waitsFor: [76] }] },
    { repo: 'sample', issue: 30, title: 'After the big one', url: `${P}/30`, priority: 'P2', labels: [], reasons: [{ kind: 'waits', waitsFor: [9] }] },
  ] });
  const b = d.panels.board.data;
  b.open.issues = [9, 21, 30, 63, 76, 77].map((issue) => ({ issue, title: `Issue ${issue}`, labels: [] }));
  b.control = { ...b.control, held: [76, 9] };
  b.landed.push({ repo: 'sample', card: 'c6-9', issue: 9, title: 'Big one', url: `${P}/9`, step: 'closed', usd: 0, reviews: 0, split: { result: 'split', slices: 6, filed: [7, 63, 21, 76, 77, 99] } });
  deliver(w, d);
  return { w, card: (n) => panel(w, 'board').querySelector(`.board-col[data-col="held"] .bcard[data-issue="${n}"]`) };
}

test('Board: an umbrella of a split shows its slices with their state and no Queue; a plain held issue keeps its Queue', async () => {
  const { w, card } = umbrellaBoard();
  // The slices are a list of names (app-facts.js names): the first 3 shown, the other 3 behind a "3 more" button.
  const um = card(9).querySelector('.board-umbrella'), more = um.querySelector('button.fact-more');
  assert.deepEqual([Array.from(um.querySelectorAll('a.issue'), (a) => a.textContent), more.textContent], [['#7', '#63', '#21'], '3 more']);
  assert.match(um.textContent, /^Split into #7, #63, #213 more; closes when they land$/);
  assert.deepEqual(Array.from(card(9).querySelectorAll('.board-slice'), (x) => x.textContent),
    ['#7 landed', '#63 building: review 2 of 3', '#21 waiting', '#76 held', '#77 waiting', '#99 landed'],
    'each slice with its state (one being built with its step); one in Held only for a wait is waiting, not held');
  assert.equal(act(card(9), 'release'), null, 'an umbrella has no Queue');
  assert.ok(act(card(76), 'release'), 'a held issue that is no umbrella (here one of its slices) keeps its Queue');
  // Dragged to Queue, the umbrella is not released: the Board says to queue its slices.
  dragTo(w, card(9), panel(w, 'board').querySelector('.board-col[data-col="queue"]'));
  await settle();
  assert.deepEqual(w.posts.splice(0), [], 'no release is sent for an umbrella');
  assert.match(panel(w, 'board').querySelector('.board-note').textContent, /#9 is not built itself: it closes when #7, #63, #21, #76, #77, #99 land\. Queue those instead\./);
  // Bug this guards: the wait line on an umbrella printed its slices as plain text, all at once, with no link.
  const wait = card(30).querySelector('[data-reason="waits"]'), slicesMore = wait.querySelector('button.fact-more');
  const links = () => Array.from(wait.querySelectorAll('a.issue'), (a) => [a.textContent, a.getAttribute('href')]);
  assert.match(wait.textContent, /^Waiting on #9 \(its slices #7, #63, #213 more\)$/);
  assert.deepEqual(links(), [9, 7, 63, 21].map((n) => [`#${n}`, `${P}/${n}`]));
  slicesMore.click();
  assert.deepEqual([links(), wait.querySelector('button.fact-more')], [[9, 7, 63, 21, 76, 77, 99].map((n) => [`#${n}`, `${P}/${n}`]), null],
    '"3 more" opens the other slices in its place, each a link');
});

// Bug this guards (F2 of #2956's review): an opened list was kept by its names' text alone, so opening #9's slices and
// then releasing #76 drew #30's "its slices" list, of the same names, open too, though nobody opened it.
test('Board: opening one list of slices leaves another list of the same slices closed after the Board draws again', async () => {
  const { w, card } = umbrellaBoard();
  card(9).querySelector('.board-umbrella button.fact-more').click();
  w.reply = record({ held: [9] });
  act(card(76), 'release').click();
  await settle();
  assert.equal(card(76), null, 'the Board drew again: #76 left Held');
  const umMore = card(9).querySelector('.board-umbrella button.fact-more'), waitMore = card(30).querySelector('[data-reason="waits"] button.fact-more');
  assert.deepEqual([umMore, waitMore && waitMore.textContent], [null, '3 more'], 'the list opened stays open; the other stays closed');
});

// Bug this guards: the shadow trial had no figures: how many were kept or would split, and how their first reviews went.
test('Health: the split check row gives kept and would-split cards with their first-review GO rate and fix rounds', () => {
  const w = telemetryPage('health');
  const d = full();
  d.panels.health.data.records[0].split = { kept: { cards: 8, reviewed: 8, go: 7, fixes: 2 }, wouldSplit: { cards: 2, reviewed: 2, go: 1, fixes: 3 }, split: 1 };
  deliver(w, d);
  const dd = panel(w, 'health').querySelector('dt[data-check="Split check"]').nextElementSibling;
  assert.match(dd.textContent, /11 checked/);
  assert.match(dd.textContent, /kept 8 \(first-review GO 88%, 0\.25 fix rounds\); would split 2 \(first-review GO 50%, 1\.50 fix rounds\); split into slices 1/);
  // Bug this guards: its GO rate counts a NO-GO the judge accepted no finding of as passed (as Metrics does), with no tip to say so.
  assert.equal(dd.previousElementSibling.title, 'A first review counts as passed when the judge accepted none of its findings.',
    `the Split check row's tip, split ${JSON.stringify(d.panels.health.data.records[0].split)}`);
  // Bug this guards: the tip set only title, and the Board opens a tip on a tap only for data-tip, so a phone never saw it.
  dd.previousElementSibling.click();
  const box = w.document.getElementById('tip');
  assert.equal(box && !box.hidden ? box.textContent : null, 'A first review counts as passed when the judge accepted none of its findings.',
    'a tap on the Split check row opens its tip');
});
