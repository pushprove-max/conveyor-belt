// SPDX-License-Identifier: Apache-2.0
// v2's Rules page, Models & AI: its first card, Reviews (the mockup the owner approved for #2873), on the page in jsdom.
// Most reviews per card and Least reviews per card (the control record's rules.reviewsmax and rules.reviewsmin,
// sent as `control rules reviewsmax=<n>`), Minor findings end the reviews (rules.minorstop) and Why the last 50 cards
// stopped reviewing (the snapshot's reviewStops). The value in force and the chips, with no page:
// dashboard-logic.ct2-rules.test.mjs. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { boot, clone, deliver, next, act, cases, full, ruled, settle, startFrom } from './dashboard-view.helpers.mjs';
import { v2, flat } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const sent = async (w, fn) => { fn(); await settle(); await settle(); return w.posts.splice(0).map((p) => p.body); };
// The Rules view with a record that sets no review rule, a pack of 6 reviews at most, 2 at least and minor findings
// not ending them, and the stops of the last cards.
function page() {
  const d = full(), r = d.panels.rules.data;
  r.control = { ...r.control, rules: { ...r.control.rules, reviewsmax: null } };
  Object.assign(r, { packReviews: { max: 6, min: 2, minorStop: false }, reviewStops: { go: 29, newP2: 14, maxReviews: 4, repeat: 2, other: 1 } });
  const w = v2({ query: '?tab=rules&view=rules' });
  deliver(w, d);
  return w;
}
const row = (w, k) => ruled(w).querySelector(`.rules-row[data-rule="${k}"]`);
const buttons = (w, k) => Array.from(row(w, k).querySelectorAll('.rules-seg button'), (b) => [b.textContent, b.getAttribute('aria-pressed')]);
const pressed = (w, k) => buttons(w, k).filter(([, p]) => p === 'true').map(([t]) => t);
const N = ['1', '2', '3', '4', '5', '6', '8', '10'];

// Bugs it catches: Models & AI with no Reviews card, or not first; a row missing, out of the mockup's order or under
// another name; other buttons than 1, 2, 3, 4, 5, 6, 8 and 10, or no Custom field; a record that sets no rule shown at
// the default 3 where the pack's 6 is in force; and chips missing a reason or its count.
test('v2 Rules: Models & AI opens with Reviews, its four rows as the mockup draws them', () => {
  const w = page();
  const models = ruled(w).querySelector('.rules-set[data-set="models"]');
  assert.equal(models.querySelector('.rules-group').dataset.group, 'reviews', 'Reviews is the first card of Models & AI');
  assert.equal(flat(models.querySelector('.rules-group .rules-group-name')), 'Reviews');
  assert.deepEqual(Array.from(models.querySelectorAll('.rules-group[data-group="reviews"] .rules-row'), (x) => [x.dataset.rule, x.querySelector('.board-label').textContent]),
    [['reviewsmax', 'Most reviews per card'], ['reviewsmin', 'Least reviews per card'], ['minorstop', 'Minor findings end the reviews'], ['reviewstops', 'Why the last 50 cards stopped reviewing']]);
  for (const k of ['reviewsmax', 'reviewsmin']) {
    assert.deepEqual(buttons(w, k).map(([t]) => t), N, `${k}: the mockup's buttons`);
    assert.equal(act(row(w, k), `${k}-custom`).type, 'number', `${k} has a Custom number field`);
    assert.equal(act(row(w, k), `${k}-set`).textContent, 'Set');
  }
  assert.deepEqual([pressed(w, 'reviewsmax'), pressed(w, 'reviewsmin'), pressed(w, 'minorstop')], [['6'], ['2'], ['Off']], "the pack's values, pressed, with the record setting none");
  assert.match(flat(row(w, 'reviewsmax')), /6: the pack's setting/);
  assert.match(flat(row(w, 'reviewsmin')), /A clean review always ends the reviews/, 'Least says a clean review ends them');
  assert.deepEqual(Array.from(row(w, 'reviewstops').querySelectorAll('.chip'), (c) => flat(c)),
    ['Clean review 29', 'Minor findings 14', 'Limit of 6 reached 4', 'Repeat finding 2', 'Conflict or test fix 1']);
});

// Bugs it catches: Custom with Set sending nothing, another rule or another number; a number out of 1 to 50 sent (the
// engine refuses it) with no word of the range; a button press sending the value in force again; an older engine (a
// snapshot with no packReviews, whose control rules refuses the three) sent a rule, or its rows drawn as if it took them.
test('v2 Rules: Custom 12 with Set sends reviewsmax=12; 51 sends nothing and says the range', async () => {
  const w = page();
  const field = act(row(w, 'reviewsmax'), 'reviewsmax-custom');
  field.value = '51'; field.dispatchEvent(new w.Event('input'));
  assert.deepEqual(await sent(w, () => act(row(w, 'reviewsmax'), 'reviewsmax-set').click()), [], 'Custom 51 is sent none');
  assert.match(flat(row(w, 'reviewsmax')), /a whole number from 1 to 50/);
  field.value = '12'; field.dispatchEvent(new w.Event('input'));
  assert.deepEqual(await sent(w, () => act(row(w, 'reviewsmax'), 'reviewsmax-set').click()), [{ action: 'rules', args: ['reviewsmax=12'], repo: 'sample' }]);
  assert.deepEqual(await sent(w, () => act(row(w, 'minorstop'), 'minorstop-on').click()), [{ action: 'rules', args: ['minorstop=on'], repo: 'sample' }]);
  assert.deepEqual(pressed(w, 'reviewsmax'), ['12'], 'the 12 sent shows pressed, a button of its own');
  assert.deepEqual(await sent(w, () => act(row(w, 'reviewsmax'), 'reviewsmax-12').click()), [], 'the most in force is not sent again');
  next(w, full());
  for (const k of ['reviewsmax', 'reviewsmin', 'minorstop']) {
    assert.ok(Array.from(row(w, k).querySelectorAll('button, input')).every((x) => x.disabled), `an older engine: ${k} disabled`);
    assert.match(flat(row(w, k)), /needs a newer Conveyor/);
  }
  assert.deepEqual(await sent(w, () => act(row(w, 'reviewsmax'), 'reviewsmax-4').click()), [], 'an older engine is sent none');
});

// Bug it catches: the engine's refusal of a Least over Most (reviewsbad(), pylib/control/rules.py) lost, shown far
// from the row, or the row left showing the refused value as saved.
test('v2 Rules: a Least over Most is refused, with the engine\'s reason under Least reviews per card', async () => {
  const w = page();
  const why = 'conveyor: control rules: reviewsmin 8 is more than reviewsmax 6; nothing changed';
  w.reply = { ok: false, status: 409, text: () => Promise.resolve(why) };
  assert.deepEqual(await sent(w, () => act(row(w, 'reviewsmin'), 'reviewsmin-8').click()), [{ action: 'rules', args: ['reviewsmin=8'], repo: 'sample' }]);
  assert.equal(flat(row(w, 'reviewsmin').querySelector('.rules-refused')), `Not saved: ${why}`);
  assert.deepEqual(pressed(w, 'reviewsmin'), ['2'], 'the least in force stays pressed');
});

// Bugs it catches: the Setup Wizard's Models & AI step without the three review rules (a project set up never sees
// them), asking the figures row, which sets nothing; or a preset picked on Step 0 whose review rules are not copied,
// or one it does not hold sent at a default that overrides the pack's value.
test('Setup Wizard: Models & AI asks the three review rules and copies a preset\'s', async () => {
  const DEFAULTS = JSON.parse(readFileSync(new URL('../../../conveyor/lib/control-defaults.json', import.meta.url), 'utf8'));
  const REVIEWS = { id: 'reviews', name: 'Reviews', from: null, version: 1, set: { rules: { reviewsmax: 5, minorstop: false } } };
  const w = boot({ query: '?tab=rules&project=sample' }), d = full(), r = d.panels.rules.data, box = () => w.document.getElementById('onboard');
  r.control = { ...clone(DEFAULTS), onboarded: null };
  Object.assign(r, { repoUrl: 'https://github.com/example/sample-project', packReviews: { max: 3, min: 1, minorStop: true }, presets: { file: 'presets.json', unread: null, presets: [REVIEWS], skipped: [], here: null } });
  deliver(w, d);
  startFrom(w, 'preset:reviews');
  await settle();
  const at = () => box().querySelector('[aria-current="step"]').textContent;
  for (let i = 0; i < 3 && !/Models & AI/.test(at()); i += 1) { act(box(), 'onboard-next').click(); await settle(); await settle(); }
  assert.match(at(), /Models & AI/, 'the setup reached Models & AI');
  w.posts.splice(0);
  const asked = Array.from(box().querySelectorAll('.onboard-body .rules-row'), (x) => x.dataset.rule);
  assert.deepEqual(asked.slice(0, 3), ['reviewsmax', 'reviewsmin', 'minorstop'], `Models & AI asks the review rules first: ${asked}`);
  assert.ok(!asked.includes('reviewstops'), 'the figures row is not asked');
  act(box(), 'onboard-next').click(); await settle(); await settle();
  const review = w.posts.splice(0).flatMap((p) => p.body.args || []).filter((x) => /^(reviewsmax|reviewsmin|minorstop)=/.test(x));
  assert.deepEqual(review, ['reviewsmax=5', 'minorstop=off'], "Next sends the preset's two review rules, and no reviewsmin");
});
