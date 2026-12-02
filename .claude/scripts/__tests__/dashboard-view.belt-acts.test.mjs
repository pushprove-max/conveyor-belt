// SPDX-License-Identifier: Apache-2.0
// On the belt: a card's buttons under its step track (panels/belt.js cardActs; docs/board.md, Tabs and panels: Card buttons). Each
// shows only for a command the snapshot's acts names (actsnap(), lib/snapshot.sh): Skip tests, land for land, Skip
// tests, fix for fix, Stop, keep work and Start over for shut. Each sends its actions.json action, with the card id
// alone, on its second press. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, panel, deliver, next, settle, trackOf, full, cssAt, cssRule, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);

// The snapshot: c3-63 in Review (shut takes it), c4-5 in its Test step (acts: the commands that take it now), c4-6 in
// its Land step waiting for a release run (shut leaves it to land: no command takes it), and c4-7 with no acts read.
function belt(acts) {
  const d = full(), cards = d.panels.belt.data.cards;
  cards[0].acts = ['shut'];
  Object.assign(cards[1], { step: 'tests', acts, track: trackOf('+++>..', 'tests', { tests: { done: 4, of: 10, failed: 0 } }) });
  cards.push({ ...cards[1], card: 'c4-6', issue: 6, title: 'Landing one', step: 'landing', acts: [], track: trackOf('+++++>', 'landing') });
  cards.push({ ...cards[1], card: 'c4-7', issue: 7, title: 'Unread one', acts: undefined });
  return d;
}
const row = (w, card) => panel(w, 'belt').querySelector(`li[data-key="${card}"]`);
const acts = (w, card) => Array.from(row(w, card).querySelectorAll('.card-acts button'), (b) => b.textContent);

// Bug it catches: a card on the belt with no button to end its Test step, stop it or start it over (the owner had to
// run skip-tests, shut and retry --fresh on the host), or a button shown where its command can only be refused: a
// Skip tests on a card in Tests that waits for a test slot or runs its tests before its first review (acts without
// land), Skip tests, fix before the run (or its first try) has a failure, Stop, keep work and Start over on a card
// that waits in its Land step for a release run (acts without shut: shut leaves it to land); or Skip tests, fix gone
// while the run again of a failed first try has no failure of its own yet (acts still has fix).
test('a card in Tests shows Skip tests, land; Skip tests, fix comes only after a failure; Stop and Start over show on every card shut takes', () => {
  const w = boot();
  deliver(w, belt(['shut']));
  assert.deepEqual(acts(w, 'sample:c3-63'), ['Stop, keep work', 'Start over'], 'a card in Review (acts: shut): no Skip tests');
  assert.deepEqual(acts(w, 'widgetshop:c4-5'), ['Stop, keep work', 'Start over'], 'a card in Tests whose run skip-tests would refuse: no Skip tests');
  for (const card of ['widgetshop:c4-6', 'widgetshop:c4-7']) {
    assert.ok(row(w, card).querySelector('.card-acts').hidden, `${card}: a card no command takes (or no acts read) shows no buttons`);
    assert.deepEqual(acts(w, card), [], card);
  }
  next(w, belt(['land', 'other', 'toString', 'shut', 'shut']));
  assert.deepEqual(acts(w, 'widgetshop:c4-5'), ['Skip tests, land', 'Stop, keep work', 'Start over'], 'its run runs with no failure yet; an unknown command is not drawn, nor one twice');
  const land = row(w, 'widgetshop:c4-5').querySelector('[data-act="skip-tests-land"]');
  next(w, belt(['land', 'fix', 'shut']));
  assert.deepEqual(acts(w, 'widgetshop:c4-5'), ['Skip tests, land', 'Skip tests, fix', 'Stop, keep work', 'Start over'], 'after a failure (the track counts none: a first try\'s)');
  assert.ok(row(w, 'widgetshop:c4-5').querySelector('.card-acts').nextElementSibling.classList.contains('track-now'), 'the row is right under the step track');
  assert.notEqual(row(w, 'widgetshop:c4-5').querySelector('[data-act="skip-tests-land"]'), land, 'drawn again when which buttons apply changed');
  const kept = row(w, 'widgetshop:c4-5').querySelector('[data-act="stop-card"]');
  const d = belt(['land', 'fix', 'shut']);
  d.panels.belt.data.cards[1].usd = 9.5;
  next(w, d);
  assert.equal(row(w, 'widgetshop:c4-5').querySelector('[data-act="stop-card"]'), kept, 'a new cost keeps the buttons, so an armed one stays armed');
});

// Bug it catches: a card's buttons in one row that runs off a phone's screen (the row without the class of the
// wrapping rule, or that rule without wrap), or a button under the 44px tap target there (the rule gone, or a button
// that its selector does not match). A stylesheet case: jsdom lays nothing out, so it reads app.css at a phone's width
// and a desk's (cssAt).
test('the row of a card\'s buttons wraps, and on a phone each button is 44px high', () => {
  const w = boot();
  deliver(w, belt(['land', 'fix', 'shut']));
  assert.ok(row(w, 'widgetshop:c4-5').querySelector('.card-acts').classList.contains('answer'), 'the row has the class of the wrapping rule');
  const buttons = Array.from(row(w, 'widgetshop:c4-5').querySelectorAll('.card-acts button'));
  assert.equal(buttons.length, 4);
  for (const b of buttons) assert.ok(b.matches('.card-acts .btn'), `${b.textContent}: matched by the 44px rule's selector`);
  assert.equal(cssRule('.answer')['flex-wrap'], 'wrap', 'the row (.answer card-acts) wraps');
  assert.match(cssAt(390), /\.card-acts \.btn \{ min-height: 44px; \}/, 'a phone: each button 44px high');
  assert.doesNotMatch(cssAt(1440), /\.card-acts \.btn/, 'a desk keeps the site\'s button height');
});

// Bug it catches: a card's button that acts on one press (a stray tap stops a card or drops its work), sends another
// action or another card, or stays out of use after the host refused it.
test('each of a card\'s buttons sends its action with the card id only on its second press, and a refusal gives the buttons back', async () => {
  const w = boot();
  deliver(w, belt(['land', 'fix', 'shut']));
  const flush = async () => { for (let i = 0; i < 5; i += 1) await settle(); };
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('conveyor: card c4-5 is not in its Test step') };
  for (const action of ['skip-tests-land', 'skip-tests-fix', 'stop-card', 'start-over']) {
    const b = row(w, 'widgetshop:c4-5').querySelector(`[data-act="${action}"]`), sent = w.posts.length;
    b.click();
    await flush();
    assert.equal(w.posts.length, sent, `${action}: the first press sends nothing`);
    assert.ok(b.hasAttribute('data-armed') && b.textContent.startsWith('Click again'), `${action}: the first press arms it, and asks: ${b.textContent}`);
    b.click();
    await flush();
    assert.deepEqual(w.posts.slice(sent), [{ url: 'control', body: { action, args: ['c4-5'], repo: 'widgetshop' } }], `${action}: the second press sends it`);
    assert.ok(Array.from(row(w, 'widgetshop:c4-5').querySelectorAll('.card-acts button')).every((x) => !x.disabled), `${action}: refused, its buttons can be pressed again`);
    assert.equal(row(w, 'widgetshop:c4-5').querySelector('.card-acts .answer-note').textContent, 'Not done: conveyor: card c4-5 is not in its Test step');
  }
  // Bug it catches: the host's reply drawn as plain text, its command shown with its backticks.
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('conveyor: issue #63 is shut; `conveyor.sh retry 63` gives it back') };
  const stop = row(w, 'sample:c3-63').querySelector('[data-act="stop-card"]');
  stop.click(); stop.click();
  await flush();
  assert.deepEqual(w.posts.at(-1), { url: 'control', body: { action: 'stop-card', args: ['c3-63'], repo: 'sample' } });
  const said = row(w, 'sample:c3-63').querySelector('.card-acts .answer-note');
  assert.equal(said.querySelector('code') && said.querySelector('code').textContent, 'conveyor.sh retry 63', `the command is a code span: ${said.innerHTML}`);
  assert.ok(!said.textContent.includes('`'), `no backticks shown: ${said.textContent}`);
  assert.ok(Array.from(row(w, 'sample:c3-63').querySelectorAll('.card-acts button')).every((x) => x.disabled), 'sent: its buttons wait for the card to change');
});
