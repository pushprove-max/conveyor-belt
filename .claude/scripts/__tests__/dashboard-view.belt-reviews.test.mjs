// SPDX-License-Identifier: Apache-2.0
// A finished review's judge lists on a card row (parts/belt-reviews.js row, put): what a list shows while a new read
// runs, and which list a chip's press opens. belt-reviews.js runs alone in a page with the real BELT_RULES, and
// stand-ins for the panel's ctx: no Board need boot for one row. No other file draws these rows on their own.
import assert from 'node:assert/strict';
import { JSDOM } from 'jsdom';
import { cases, read, settle } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);

// The part in a page of its own, with GET reviews answered by answer(), and its ctx.
function part(answer) {
  const w = new JSDOM('<ul id="list"></ul>', { runScripts: 'outside-only' }).window;
  const parts = {};
  w.DASH_APP = { part: (name, fn) => { parts[name] = fn; } };
  w.DASH_FOCUS = { focusQuiet: () => {} };
  w.fetch = () => answer();
  w.eval(read('parts/belt-rules.js'));
  w.eval(read('parts/belt-reviews.js'));
  const h = (tag, cls, text) => { const e = w.document.createElement(tag); if (cls) e.className = cls; if (text != null) e.textContent = text; return e; };
  const span = (t) => { const s = h('span', 'chip'); s.append(h('span', null, t)); return s; };
  const ctx = { h, chip: span, reviewChip: () => span('NO-GO'), findings: () => '', survived: () => '', loopEnd: () => '',
    filedOf: () => new Map(), patch: (el, kids) => el.replaceChildren(...kids.filter(Boolean)), text: { repoOf: () => null } };
  return { w, ctx, R: parts['belt-reviews'](), J: w.BELT_RULES.JUDGE };
}
const CARD = { repo: 'sample', card: 'c20261201T000000-sample-7', track: null, earlier: null };
const REVIEW = { round: 1, judge: { ran: true, declined: 2 } };
const never = () => new Promise(() => {});
const failed = () => Promise.resolve({ ok: false, status: 502, text: () => Promise.resolve('bad gateway') });

// Bug it catches: put() kept any list of the same sort while a new read ran, an error box too, so after a 502 a new
// review's read showed the old "did not come" and hid "Reading the findings…" until that read ended.
test('a list whose read failed gives way to Reading while a new review is read', async () => {
  let answer = failed;
  const { w, ctx, R, J } = part(() => answer());
  const at = w.document.createElement('div');
  R.put(at, R.sorted(ctx, CARD, REVIEW, 1, J.Declined, false, () => {}));
  await settle();
  R.put(at, R.sorted(ctx, CARD, REVIEW, 1, J.Declined, false, () => {}));
  assert.match(at.textContent, /did not come: bad gateway/, 'the failed read shows its error');
  answer = never;
  // A new review: the card's count of reviews is 2, so its findings are read again.
  R.put(at, R.sorted(ctx, CARD, REVIEW, 2, J.Declined, false, () => {}));
  assert.match(at.textContent, /Reading the findings/);
});

// Bug it catches: a landed card waiting to push has a row On the belt and one in Landed today, both keyed by card and
// round in one open state; a press on Landed's closed Declined chip after one On the belt closed the shared state, so
// the list the owner asked for did not open.
test('a press on a closed chip opens its list though the same review is open in another panel', () => {
  const { w, ctx, R } = part(never);
  const belt = R.row(ctx, CARD, REVIEW, 1, false), landed = R.row(ctx, CARD, REVIEW, 1, false);
  w.document.getElementById('list').append(belt, landed);
  const chip = (li) => li.querySelector('.review-judge > button[data-sort="declined"]');
  chip(belt).click();
  assert.equal(chip(belt).getAttribute('aria-expanded'), 'true');
  assert.equal(chip(landed).getAttribute('aria-expanded'), 'false', 'Landed is not drawn again: its chip shows closed');
  chip(landed).click();
  assert.equal(chip(landed).getAttribute('aria-expanded'), 'true', 'the press opens the list it shows closed');
  assert.ok(landed.querySelector('.review-judge-at > .insp-judge-list'), 'and draws it');
  chip(landed).click();
  assert.equal(chip(landed).getAttribute('aria-expanded'), 'false', 'a second press closes it');
  // Bug it catches: the Belt chip still shows expanded after Landed closed the shared key; its press set the key
  // again, as the key no longer held its label, and left the Belt list open.
  assert.equal(chip(belt).getAttribute('aria-expanded'), 'true', 'Belt is not drawn again: its chip shows open');
  chip(belt).click();
  assert.equal(chip(belt).getAttribute('aria-expanded'), 'false', 'a press on the expanded chip closes its list');
  assert.equal(belt.querySelector('.review-judge-at > .insp-judge-list'), null, 'and takes it away');
});
