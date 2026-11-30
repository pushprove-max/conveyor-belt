// SPDX-License-Identifier: Apache-2.0
// Landed today and Needs you draw a closed "Show the time of every step" as its summary alone, and its steps on its
// first open (issue 1973, D2). Bug it catches: each closed row built every step bar, its tips and its output boxes at
// each draw though the reader opened none, and a row that drew them on open drew them again at each open, or
// lost them at the next redraw of the open row, or drew the card as it was before the last snapshot.
import assert from 'node:assert/strict';
import { T0, iso, boot, panel, expand, deliver, next, full, trackOf, cases, openEvery } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const recs = (names) => names.map((name, i) => ({ name, state: 'done', sec: 60, at: iso(T0 - 1800000 + i * 60000) }));
const labels = (det) => Array.from(det.querySelectorAll(':scope > ol.timeline > li.tl-item .tl-label'), (l) => l.firstChild.textContent);
// Each snapshot is new data, as the feed gives it: the card with these recorded steps.
const landedSnap = (names) => {
  const data = full();
  data.panels.landed.data.cards[0].track = trackOf('++++++', '', { at: null, since: null, records: recs(names) });
  return data;
};
// waitingTitle: the other card of Needs you (a waiting one) changes, so the panel draws again with this card the same.
const blockedSnap = (names, waitingTitle) => {
  const data = full();
  data.panels.needs.data.cards.blocked[0].track = { ...trackOf('++!...', ''), at: null, records: recs(names) };
  if (waitingTitle) data.panels.needs.data.cards.waiting[0].title = waitingTitle;
  return data;
};

test('Landed today: a closed row holds no steps; its first open draws them, a later open reuses them, a redraw keeps them', () => {
  const w = boot({ list: ['landed'] }), first = landedSnap(['building', 'landing']), card = first.panels.landed.data.cards[0].card;
  expand(w, 'landed');  // collapsed, Landed is not drawn until it opens
  deliver(w, first);
  const det = () => panel(w, 'landed').querySelector(`details.track-detail[data-card="${card}"]`);
  assert.equal(det().open, false);
  assert.deepEqual(Array.from(det().children, (n) => n.tagName), ['SUMMARY'], `a closed row is its summary alone: ${det().outerHTML}`);
  // A new snapshot before it is ever opened: the kept shell opens to the card as the last snapshot has it.
  next(w, landedSnap(['building', 'review 1 (GO)', 'landing']));
  const shell = det();
  assert.equal(openEvery(w, shell), shell, 'the shell is filled in place');
  assert.deepEqual(labels(shell), ['Build', 'Review 1', 'Land'], 'its steps, from the newest snapshot');
  const ol = shell.querySelector(':scope > ol.timeline');
  shell.open = false;
  shell.dispatchEvent(new w.Event('toggle'));
  openEvery(w, shell);
  assert.equal(shell.querySelector(':scope > ol.timeline'), ol, 'opened again, it shows the steps it drew, not new ones');
  assert.equal(shell.querySelectorAll(':scope > ol.timeline').length, 1, 'its steps are drawn once');
  // A redraw of the open row (the card changed) keeps it open and filled, with the card's new steps.
  next(w, landedSnap(['building', 'review 1 (GO)', 'review 2 (GO)', 'landing']));
  assert.equal(det().open, true, 'it stays open');
  assert.deepEqual(labels(det()), ['Build', 'Review 1', 'Review 2', 'Land'], 'a redraw of an open row keeps it filled');
  // Bug it catches: a row opened once and closed drew every step again at each redraw (its push result), closed.
  det().open = false;
  det().dispatchEvent(new w.Event('toggle'));
  next(w, landedSnap(['building', 'review 1 (GO)', 'review 2 (GO)', 'landing', 'push']));
  assert.deepEqual(Array.from(det().children, (n) => n.tagName), ['SUMMARY'], `a redraw of a closed row draws no steps: ${det().outerHTML}`);
  assert.deepEqual(labels(openEvery(w, det())), ['Build', 'Review 1', 'Review 2', 'Land', 'Push'], 'opened again, it draws the newest steps');
});

test('Needs you: a blocked card\'s closed steps are drawn on open, and a redraw of the open row keeps them', () => {
  const w = boot({ list: ['needs'] });
  deliver(w, blockedSnap(['building']));
  const det = () => panel(w, 'needs').querySelector('li[data-key="blocked:c2-13"] details.track-detail');
  assert.deepEqual(Array.from(det().children, (n) => n.tagName), ['SUMMARY'], `a closed row is its summary alone: ${det().outerHTML}`);
  // The row is kept through a new snapshot (ctx.renew); its shell opens to the card as the last snapshot has it.
  next(w, blockedSnap(['building', 'review 1 (NO-GO)']));
  assert.deepEqual(labels(openEvery(w, det())), ['Build', 'Review 1'], 'its steps, from the newest snapshot');
  // Bug it catches: the row's record of how it was drawn still held the shell, so the first redraw for another card's
  // change drew the fold anew and took the keyboard off the step it was on.
  const opened = det(), step = opened.querySelector(':scope > ol.timeline > li.tl-item');
  step.focus();
  next(w, blockedSnap(['building', 'review 1 (NO-GO)'], 'Button copy, again'));
  assert.equal(det(), opened, 'a redraw for another card keeps the open fold');
  assert.equal(w.document.activeElement, step, 'and the step that has the keyboard');
  next(w, blockedSnap(['building', 'review 1 (NO-GO)', 'fix 1']));
  assert.equal(det().open, true, 'it stays open');
  assert.equal(labels(det()).length, 3, `a redraw of an open row keeps it filled: ${labels(det())}`);
  // Bug it catches: a fold opened once and closed drew every step again at each redraw of its row, closed.
  det().open = false;
  det().dispatchEvent(new w.Event('toggle'));
  next(w, blockedSnap(['building', 'review 1 (NO-GO)', 'fix 1', 'review 2 (NO-GO)']));
  assert.deepEqual(Array.from(det().children, (n) => n.tagName), ['SUMMARY'], `a redraw of a closed row draws no steps: ${det().outerHTML}`);
  assert.equal(labels(openEvery(w, det())).length, 4, 'opened again, it draws the newest steps');
});
