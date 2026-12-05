// SPDX-License-Identifier: Apache-2.0
// Board facts as parts on a card's status lines (parts/board-cards.js, parts/app-track.js), drawn in jsdom: a blocked
// card's failed tests as a state chip, count tiles, the first 3 names as code and an "N more" button (app-facts.js
// names); a card's wait line as a state chip and each issue a link; the tags and lines of a Held or Queue card with each
// lane and rule as code, each slice or issue a link and each state a chip. Two pages: Needs you, and Held & Queued.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, next, settle, full, trackOf, clone, bcard, act, record, cases, countTiles, OPEN, P } from './dashboard-view.helpers.mjs';
import { v2, shown, queue } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const texts = (els) => Array.from(els, (x) => x.textContent);
// Shown: not inside an element with the hidden attribute.
const visible = (el) => !el.closest('[hidden]');

// A blocked card that its tests stopped after 2 fix rounds, with 5 failed cases, and stalled twice.
const CASES = ['depchain', 'depwait', 'deporder', 'depmany', 'depnone'];
let needsW = null;
function needsPage() {
  if (needsW) return needsW;
  const d = full(), b = d.panels.needs.data.cards.blocked[0];
  const track = trackOf('+++!..', '', { records: [{ name: 'tests failed', state: 'failed', sec: 90,
    failures: { of: 9, timeout: null, files: [{ file: 'conveyor/tests/deps.test.sh', cases: CASES.map((name) => ({ name, line: `FAIL [${name}]` })) }] } }] });
  Object.assign(b, { reason: 'tests: the changed tests failed again after their 2 fix rounds (exit 1); nothing landed.', track });
  // The card's own lines (its stalls) come from the Board's row of it.
  d.panels.board.data.blocked[0].stalls = 2;
  // The Board's panel draws a card's own lines under its Needs you row (DASH_APP.cardFoot, panels/board.js).
  needsW = v2({ list: ['needs', 'board'] });
  deliver(needsW, d);
  return needsW;
}
const blocked = () => shown(needsPage(), 'needs').querySelector('li[data-key="blocked:c2-13"]');

// Bug it catches: the failed tests were one sentence, "5 tests failed after 2 fix rounds: depchain, depwait, deporder
// and 2 more": no state chip, the names a comma list, and the other 2 names could not be seen on the Board.
test('Needs you: a blocked card shows its failed tests as a Tests failed chip, count tiles, 3 names as code and an "N more" button that opens the others', () => {
  const said = blocked().querySelector('.why-said');
  const chip = said.querySelector(':scope > .chip');
  assert.deepEqual([chip.textContent, chip.className], ['Tests failed', 'chip chip-bad'], 'the state is a bad chip');
  assert.deepEqual(countTiles(said), ['5 tests', '2 fix rounds'], 'the count of tests and of fix rounds are count tiles');
  const codes = () => texts(said.querySelectorAll('code.fact-test'));
  assert.deepEqual(codes(), CASES.slice(0, 3), 'the first 3 names show, each as code');
  const more = said.querySelector('button.fact-more');
  assert.equal(more.textContent, '2 more', 'one button names how many more');
  more.click();
  assert.deepEqual([codes(), said.querySelector('button.fact-more')], [CASES, null], 'the button opens the others in its place, after the first 3');
  assert.ok(blocked().querySelector(':scope > .why-block'), 'the reason stays in its Why it blocked block');
});

// Bug it catches: "Stalled 2 times: ended for no progress" had its state as a plain word.
test('Needs you: a card that stalled says it as a warn chip, then why it ended in words', () => {
  const p = blocked().querySelector('.board-stalls');
  assert.deepEqual([p.textContent, texts(p.querySelectorAll('.chip-warn'))], ['Stalled 2 times: ended for no progress', ['Stalled 2 times']]);
});

// Held & Queued: #44 waits on 4 issues and is held by you; #45 is skipped by a rule; #50 is an umbrella of 4 slices;
// every lane of an issue (Card 1 to Card 2) holds a card, so the queued issues wait for them.
const WAITS = [20, 22, 24, 26];
let boardW = null;
function boardPage() {
  if (boardW) return boardW;
  const d = full(), b = d.panels.board.data;
  const held = clone(OPEN.held).concat([
    { repo: 'sample', issue: 44, title: 'Second half', url: `${P}/44`, labels: [], reasons: [{ kind: 'you' }, { kind: 'waits', waitsFor: WAITS }] },
    { repo: 'sample', issue: 45, title: 'Skipped one', url: `${P}/45`, labels: [], reasons: [{ kind: 'rule', rule: 'never-build' }] },
    { repo: 'sample', issue: 50, title: 'Umbrella', url: `${P}/50`, umbrella: [90, 91, 92, 93], labels: [], reasons: [{ kind: 'you' }] }]);
  b.open = { ...clone(OPEN), held };
  b.queue.forEach((x) => { x.cardKind = 'issue'; });
  b.laneBusy = [{ kind: 'issue', count: 2, cards: [20, 21], lanes: [1, 2] }];
  Object.assign(b.control, { held: [44, 50] });
  boardW = queue();
  boardW.data = d;
  deliver(boardW, clone(d));
  return boardW;
}
const shownLinks = (el) => Array.from(el.querySelectorAll('a.issue')).filter(visible).map((a) => [a.textContent, a.href]);

// Bug it catches: the wait line was one quiet chip, "Waiting on #20, #22, #24, #26", its state not a chip of its own
// and every issue in one line however many; an issue there must stay a link to it.
test('Held: a card\'s wait line is a Waiting chip, then each issue as a link to it, 3 and an "N more" button for the others', () => {
  const w = boardPage(), line = bcard(w, 44).querySelector('[data-reason="waits"]');
  assert.deepEqual([line.textContent, texts(line.querySelectorAll('.chip-warn'))], ['Waiting on #20, #22, #241 more', ['Waiting']]);
  assert.deepEqual(shownLinks(line), WAITS.slice(0, 3).map((n) => [`#${n}`, `${P}/${n}`]), 'each issue shown is a link to it');
  line.querySelector('button.fact-more').click();
  assert.deepEqual(shownLinks(line), WAITS.map((n) => [`#${n}`, `${P}/${n}`]), 'the button shows the 4th, a link too');
  // Bug it catches: the focus stayed on the button, after the names it opened, so Tab went past #26.
  assert.equal(w.document.activeElement.textContent, '#26', 'the focus goes to the first issue it opened, so Tab goes on from there');
});

// Bug it catches: a redraw of the Board (any snapshot, a hold or a release of another card) drew the list closed again
// and put that one in place of the open one, so the issues it opened went away.
test('Held: a wait line opened with "N more" stays open, the same list, after the Board draws again', () => {
  const w = boardPage();
  const names = () => bcard(w, 44).querySelector('[data-reason="waits"] .fact-names');
  const more = names().querySelector('button.fact-more');
  if (more) more.click();
  const was = names();
  // Bug it catches (F3 of #2956's review): the same data again draws nothing (panels/board.js skips an unchanged
  // part), so the redraw is one of another card's title, and the test checks that it was drawn.
  const d = clone(w.data);
  d.panels.board.data.open.held.find((x) => x.issue === 45).title = 'Skipped one, renamed';
  next(w, d);
  assert.match(bcard(w, 45).textContent, /Skipped one, renamed/, 'the Board drew again');
  assert.equal(names(), was, 'the same list stays on the page');
  assert.deepEqual([shownLinks(names()).length, names().querySelector('button.fact-more')], [4, null], 'with the 4 issues and no button');
});

// Bug it catches: an issue of another repository ("o/r#2") was text with no link, and the state of an issue the card
// waits on ("waiting for #5, o/r#2", "blocked") was words after the link, with no chip.
// Bug it catches (F1 of #2956's review): the snapshot's state "waiting for a yes" (conveyor/pylib/snapshot/cards.py
// depstate) was cut into a "waiting for" chip and "a yes" as a name, and a wait was a quiet chip, not the Board's warn;
// and a state that names an issue and a card ("waiting for #6, c…-0") lost the issue's link.
// Bug it catches (F1 of the follow-up review): another repository's issue of the same owner as the engine writes it
// ("tools #7", snapshot/cards.py needs) was a card's name in a state and plain text in the waits, with no link.
test('Held: a waiting card says the state of each issue it waits on as a chip, and each issue in it as a link', () => {
  const d = full(), b = d.panels.board.data, card = 'c20261101T000000-sample-0', ns = [20, 21, 'other/repo#600', 22, 23, 'tools #8', 24];
  const x = { repo: 'sample', issue: 47, title: 'Waits on five', url: `${P}/47`, priority: 'P2', labels: [], reasons: [{ kind: 'waits', waitsFor: ns }] };
  b.open = { ...clone(OPEN), held: clone(OPEN.held).concat([x]) };
  // The snapshot's waits give the state of each issue it waits on (waitsOn): a state that names issues, one that names
  // an issue and a card, and the snapshot's own "waiting for a yes".
  b.waits = [{ ...x, waitsFor: ns, waitsOn: [{ issue: 20, state: 'waiting for #5, o/r#2' }, { issue: 21, state: 'blocked' },
    { issue: 22, state: 'waiting for a yes' }, { issue: 23, state: `waiting for #6, ${card}` },
    { issue: 24, state: 'waiting for #6, tools #7' }] }];
  const w = queue();
  deliver(w, d);
  const line = bcard(w, x.issue).querySelector('.board-wait');
  line.querySelector('button.fact-more').click();
  const chips = Array.from(line.querySelectorAll('.board-wait-on .chip'), (c) => [c.textContent, c.className]);
  assert.deepEqual(chips, [['waiting for', 'chip chip-warn'], ['blocked', 'chip chip-bad'], ['waiting for a yes', 'chip chip-warn'],
    ['waiting for', 'chip chip-warn'], ['waiting for', 'chip chip-warn']], line.outerHTML);
  assert.deepEqual(Array.from(line.querySelectorAll('.fact-card'), (c) => c.textContent), [card], 'the card it names is a card\'s name');
  // Bug it catches: names()' list place (its last argument) was read as the text between the names, so the card's
  // address and " waits" stood between the issues. ", " stands between them.
  const between = Array.from(line.querySelector(':scope > .fact-names').childNodes).filter((n) => n.nodeType === 3).map((n) => n.textContent);
  assert.deepEqual(between, Array(ns.length - 1).fill(', '), line.textContent);
  assert.deepEqual(Array.from(line.querySelectorAll('a.issue'), (a) => [a.textContent, a.href]),
    [['#20', `${P}/20`], ['#5', `${P}/5`], ['o/r#2', 'https://github.com/o/r/issues/2'], ['#21', `${P}/21`],
      ['other/repo#600', 'https://github.com/other/repo/issues/600'], ['#22', `${P}/22`], ['#23', `${P}/23`], ['#6', `${P}/6`],
      ['tools #8', 'https://github.com/example/tools/issues/8'], ['#24', `${P}/24`], ['#6', `${P}/6`],
      ['tools #7', 'https://github.com/example/tools/issues/7']], 'each issue, of this project or another, a link to it');
});

// Bug it catches: a rule, a lane and a slice were plain words in a chip or a line, and a slice's state a word.
test('Held & Queued: a rule and each lane are code; an umbrella names its slices as links, each slice with a state chip', () => {
  const w = boardPage();
  assert.deepEqual(texts(bcard(w, 45).querySelectorAll('.chip[data-reason="rule"] code.fact-rule')), ['never-build'], 'the rule is code in its chip');
  const lane = Array.from(bcard(w, 20).querySelectorAll('.chip')).find((c) => /^Waits for/.test(c.textContent));
  assert.deepEqual([lane.textContent, texts(lane.querySelectorAll('code.fact-lane'))], ['Waits for Card 1 to Card 2', ['Card 1', 'Card 2']], 'each lane is code');
  const um = bcard(w, 50);
  assert.deepEqual(shownLinks(um.querySelector('.board-umbrella')), [90, 91, 92].map((n) => [`#${n}`, `${P}/${n}`]), 'the first 3 slices are links');
  assert.equal(um.querySelector('.board-umbrella button.fact-more').textContent, '1 more');
  const slice = um.querySelector('.board-slice[data-slice="93"]');
  assert.deepEqual([shownLinks(slice), slice.querySelector('.chip').textContent], [[['#93', `${P}/93`]], slice.dataset.state], 'a slice: its link and its state chip');
});

// Bug it catches: "Released from hold. Still waits on #20, #22, #24, #26." named the issues as text.
test('Held: a card released while it still waits names each issue it waits on as a link', async () => {
  const w = boardPage();
  w.reply = record({ held: [50] });
  act(bcard(w, 44), 'release').click();
  await settle();
  const p = Array.from(bcard(w, 44).querySelectorAll('p')).find((x) => x.textContent.startsWith('Released from hold.'));
  p.querySelector('button.fact-more').click();
  assert.deepEqual(shownLinks(p), WAITS.map((n) => [`#${n}`, `${P}/${n}`]), p.textContent);
});
