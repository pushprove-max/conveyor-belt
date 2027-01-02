// SPDX-License-Identifier: Apache-2.0
// The Card Inspector's step rows (Steps & Timeline, "Show the time of every step"): a model, an effort and a cost pill
// on each step that ran a model (issue 3053, slice 2; app-steps.js metaPills, ct-panels.css .tl-meta). The card's
// dollars and records are the snapshot's own (conveyor/pylib/tests/steppills-card.fixture.json, which
// test_snapshot_steppills.py checks against the whole snapshot: a Claude build, the tests, a Claude judge, a Codex
// review, its lint and a running fix). Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { cases, cssAt, deliver, full, iso, next, T0, trackOf } from './dashboard-view.helpers.mjs';
import { v2, shown, inspectSteps } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const SNAP = JSON.parse(readFileSync(new URL('../../../conveyor/pylib/tests/steppills-card.fixture.json', import.meta.url), 'utf8'));
const RECORDS = () => structuredClone(SNAP.records);

// The Card Inspector of the belt card, with the snapshot's records edited by edit, its dollars usd, its finished
// dollars done (done.usd), its earlier attempts earlier, its six steps set from marks (trackOf) when given, and its
// tokens/doneTokens (defaulting to SNAP's); returns its step rows by name plus window/data/card handles.
function rows(edit = (r) => r, usd = SNAP.usd, earlier, done = SNAP.done.usd, marks, tokens = SNAP.tokens, doneTokens = SNAP.done.tokens, reading = true) {
  const w = v2({ query: '?tab=overview', open: ['belt'] }), d = full(), c = d.panels.belt.data.cards[0];
  c.track.records = edit(RECORDS());
  if (marks) c.track.steps = trackOf(marks, null).steps;
  c.usd = usd;
  c.tokens = tokens;
  c.reading = reading;
  c.done = { ...c.done, usd: done, tokens: doneTokens };
  if (earlier) c.earlier = earlier;
  deliver(w, d);
  const det = inspectSteps(w, shown(w, 'belt').querySelector(`li[data-key*="${c.card}"]`));
  const items = Array.from(det.querySelectorAll(':scope > ol.timeline > li.tl-item'));
  return { w, d, c, det, items, row: (name) => items.find((li) => li.querySelector('.tl-label').firstChild.textContent === name), now: items.find((li) => li.dataset.state === 'now') };
}
const pills = (li) => Array.from(li.querySelector(':scope > .tl-meta').children);
const costOf = (li) => pills(li).find((p) => p.classList.contains('tl-cost'));
const tokensOf = (li) => pills(li).find((p) => p.classList.contains('tl-tokens'));

// Bug it catches: the row named no model, effort, cost or tokens (#3050, #4985), or drew them in
// another order or outside the part between the state chip and the lane.
test('Build row: a cli-claude model pill opus-5-5, an eff-medium effort pill, a cost pill and a tokens pill, in order, between its state and its lane', () => {
  const { row } = rows(), li = row('Build'), parts = Array.from(li.children, (e) => e.className.split(' ')[0]);
  assert.ok(parts.indexOf('tl-meta') > parts.indexOf('chip') && parts.indexOf('tl-meta') < parts.indexOf('tl-lane'), `meta between state and lane: ${parts}`);
  const [model, effort, cost, tokens, more] = pills(li);
  assert.equal(more, undefined, 'four pills');
  assert.ok(model.classList.contains('cli-claude') && model.classList.contains('tl-model'), model.className);
  assert.equal(model.querySelector('code').textContent, 'opus-5-5', 'the id without claude-');
  assert.equal(model.title, 'Model: claude-opus-5-5 (Claude Code)');
  assert.ok(effort.classList.contains('eff-medium'), effort.className);
  assert.equal(effort.textContent, 'medium');
  assert.equal(effort.title, 'Effort: medium');
  assert.ok(cost.classList.contains('tl-cost'), cost.className);
  assert.equal(cost.textContent, '$2.40');
  assert.equal(cost.title, 'Cost of this step');
  assert.ok(tokens.classList.contains('tl-tokens'), tokens.className);
  assert.equal(tokens.textContent, '200k tokens');
  assert.equal(tokens.title, 'Tokens of this step');
});

// Bug it catches: the model pill took one colour for every CLI (the Codex review drawn in Claude's), or a step that ran
// no model (Lint, Tests) got pills, or no tl-meta, which shifted its lane out of line with the others.
test('Review row: a cli-codex model pill; Lint and Tests rows: an empty tl-meta', () => {
  const { row } = rows();
  const [model, effort] = pills(row('Review 1'));
  assert.ok(model.classList.contains('cli-codex'), model.className);
  assert.equal(model.textContent, 'gpt-5.6-terra');
  assert.ok(effort.classList.contains('eff-high'), effort.className);
  for (const name of ['Lint', 'Tests']) {
    const meta = row(name).querySelector(':scope > .tl-meta');
    assert.ok(meta, `${name} has a tl-meta`);
    assert.equal(meta.childNodes.length, 0, `${name}'s tl-meta is empty`);
  }
});

// Bug it catches: the running step showed its live record's dollars ($0.03), the card's whole dollars, or the card's
// dollars less only the finished steps drawn in its rows ($0.65), not the card's dollars less the finished dollars the
// snapshot counts in them (done.usd: $0.50), or a cost with no "so far". The three differ in the second case.
test('running Fix row: its cost is the card\'s dollars less the finished steps\', "so far"', () => {
  assert.equal(costOf(rows().now).textContent, `$${(SNAP.usd - SNAP.done.usd).toFixed(2)} so far`, 'the snapshot card as it is');
  assert.equal(costOf(rows((r) => r, 3.1, undefined, 2.6).now).textContent, '$0.50 so far');
});

// Bug it catches: with no dollars on the card, the running row drew a $0.00 or "not priced" pill; tokens still show.
test('running Fix row: with no card usd, no cost pill, and tokens still show', () => {
  const r = rows((rs) => rs, null).now;
  assert.deepEqual(pills(r).map((p) => p.classList[1]), ['tl-model', 'tl-effort', 'tl-tokens'], 'no cost pill, tokens kept');
  assert.equal(tokensOf(r).textContent, '6k tokens so far');
});

// Bug it catches (#4985 E2): before any usage is read (first Build with reading: false, or with reading: true after a
// timed-out split judge with no usage, or a new Fix whose tokens still equal done.tokens), the Inspector showed
// "0 tokens so far" while the belt said "no reading yet"; a landed card closed before Build (reading: false) hid 0 tokens.
test('first Build before usage hides tokens on pill and total until reading arrives; new Fix hides 0 tokens so far', () => {
  const first = (rs) => rs.filter((r) => !['review 1 (NO-GO)', 'judge', 'lint', 'tests passed', 'fix after review 1'].includes(r.name))
    .map((r) => (r.name === 'building' ? { ...r, state: 'now', usd: null, tokens: null } : r));
  const { w, d, det } = rows(first, null, undefined, 0, undefined, { claude: 0, codex: 0 }, { claude: 0, codex: 0 }, false);
  assert.equal(det.querySelector('li.tl-item[data-state="now"] .tl-tokens'), null, 'no 0 tokens so far on first Build');
  assert.doesNotMatch(det.querySelector(':scope > p.tl-total').textContent, /tokens|so far/, 'no 0 tokens so far on total line');
  const timedSplit = rows(first, null, undefined, 0, undefined, { claude: 0, codex: 0 }, { claude: 0, codex: 0 }, true);
  assert.equal(timedSplit.det.querySelector('li.tl-item[data-state="now"] .tl-tokens'), null, 'no 0 tokens so far after timed-out split');
  assert.doesNotMatch(timedSplit.det.querySelector(':scope > p.tl-total').textContent, /tokens|so far/, 'no 0 tokens so far on total line after timed-out split');
  const closed = rows(noneRuns, null, undefined, 0, '++++++', { claude: 0, codex: 0 }, { claude: 0, codex: 0 }, false);
  assert.doesNotMatch(closed.det.querySelector(':scope > p.tl-total').textContent, /tokens/, 'no 0 tokens on closed card with reading false');
  const updated = structuredClone(d);
  Object.assign(updated.panels.belt.data.cards[0], { reading: true, tokens: { claude: 12000, codex: 0 } });
  next(w, updated);
  assert.equal(det.querySelector('li.tl-item[data-state="now"] .tl-tokens').textContent, '12k tokens so far');
  assert.ok(det.querySelector(':scope > p.tl-total').textContent.endsWith(' · 12k tokens so far'));
  const fix = rows((rs) => rs, SNAP.done.usd, undefined, SNAP.done.usd, undefined, SNAP.done.tokens, SNAP.done.tokens, true);
  assert.equal(tokensOf(fix.now), undefined, 'no 0 tokens so far on new Fix before usage');
  assert.ok(fix.det.querySelector(':scope > p.tl-total').textContent.endsWith(' · 211k tokens so far'));
});

// Bug it catches (#4985): running step tokens did not refresh live when card.tokens grew (missing from tabSig).
test('running Fix row: token count grows on a live update', () => {
  const { w, d, c, det } = rows();
  assert.equal(det.querySelector('li.tl-item[data-state="now"] .tl-tokens').textContent, '6k tokens so far');
  const updated = structuredClone(d);
  updated.panels.belt.data.cards[0].tokens = { claude: c.done.tokens.claude + 25000, codex: c.done.tokens.codex };
  next(w, updated);
  assert.equal(det.querySelector('li.tl-item[data-state="now"] .tl-tokens').textContent, '25k tokens so far');
  assert.ok(det.querySelector(':scope > p.tl-total').textContent.endsWith(' · 236k tokens so far'));
});

// Bug it catches: the card's dollars older than its finished steps' gave the running step a negative cost.
test('running Fix row: never below $0.00', () => {
  assert.equal(costOf(rows((r) => r, 1).now).textContent, '$0.00 so far');
});

// Bug it catches (#4985): a step with a model and no known dollars drew "not priced" or "$0.00", or hid its tokens.
test('a step with a model and no usd keeps its tokens; no tokens hides the token pill', () => {
  const { row } = rows((rs) => rs.map((r) => (r.name === 'building' ? { ...r, usd: null }
    : r.name === 'judge' ? { ...r, tokens: null } : r)));
  assert.deepEqual(pills(row('Build')).map((p) => p.textContent), ['opus-5-5', 'medium', '200k tokens']);
  assert.equal(costOf(row('Build')), undefined);
  assert.equal(tokensOf(row('Judge')), undefined);
});

// Bug it catches: an older snapshot with none of the fields threw or drew empty pills.
test('a snapshot with none of the fields draws every row with no pill', () => {
  const old = rows((rs) => rs.map(({ model, effort, usd, tokens, cli, ...r }) => r), SNAP.usd, undefined, SNAP.done.usd, undefined, null, null);
  assert.ok(old.items.length >= 6, `every row is drawn: ${old.items.length}`);
  for (const li of old.items) assert.equal(pills(li).length, 0, `no pill on ${li.querySelector('.tl-label').textContent}`);
});

// Bug it catches (#4985): belt row stepBadges showed token pills even though the belt row already shows the card total.
test('belt stepBadges do not show token pills', () => {
  const { w, c } = rows();
  const badges = shown(w, 'belt').querySelector(`li[data-key*="${c.card}"] .belt-models`);
  assert.ok(badges, 'belt row draws stepBadges');
  assert.equal(badges.querySelectorAll('.tl-tokens').length, 0, 'no token pill in belt stepBadges');
});

// Bug it catches: an earlier attempt's rows (drawn by the same trackDetail, inside its closed line) lost their pills;
// and (E9) an earlier attempt the card's dollars do not count (a split part's kept patch: metrics.py runsof leaves
// issue 0 out) had its $2.40 subtracted, so the running Fix read $0.00 so far, not its $0.50.
test('the rows of an earlier attempt get the same pills, and the running cost subtracts only what the card total counts', () => {
  const build = SNAP.records.find((r) => r.name === 'building');
  const earlier = [{ card: 'c2-63', start: iso(T0 - 7200000), end: iso(T0 - 3600000), sec: 3600, reason: 'timed out', track: { records: [structuredClone(build)] } }];
  const { det, now } = rows((r) => r, SNAP.done.usd + 0.5, earlier);
  const li = det.querySelector(':scope > details.tl-earlier > ol.timeline > li.tl-item');
  assert.deepEqual(pills(li).map((p) => p.textContent), ['opus-5-5', 'medium', '$2.40', '200k tokens']);
  assert.equal(costOf(now).textContent, '$0.50 so far');
});

// The line above the steps (tl-total) of the card drawn by rows(edit, usd), its six steps set from marks (trackOf) when given.
const totalLine = (edit, usd, marks, tokens = SNAP.tokens) => rows(edit, usd, undefined, SNAP.done.usd, marks, tokens).det.querySelector(':scope > p.tl-total');
const noneRuns = (rs) => rs.map((r) => (r.state === 'now' ? { ...r, state: 'done', sec: 60, at: '2026-11-10T02:32:00Z' } : r));

// Bug it catches (slice 3, #4985): the line above the steps left out the card's total cost, its tokens (matching the
// belt row) or the "so far" of a card in flight, or kept a tip that differs from its text.
test('the tl-total line of a card in flight ends with its dollars, tokens and "so far", matching the belt row', () => {
  const { w, c, det } = rows(), flight = det.querySelector(':scope > p.tl-total');
  const beltTok = shown(w, 'belt').querySelector(`li[data-key*="${c.card}"] .live-cost .fact-n`).textContent;
  assert.equal(beltTok, '217k');
  assert.ok(flight.textContent.endsWith(` · $${SNAP.usd.toFixed(2)} · ${beltTok} tokens so far`), flight.textContent);
  assert.equal(flight.title, flight.textContent, 'the tip has the same text');
});

// Bug it catches (E1): a landed card waiting for Push has no running row (track.py adds none for that wait), and the
// line took "no step runs" for "the card has ended" and dropped "so far" while its Push was still to come.
test('the tl-total line keeps "so far" for a card with no running step whose Push is to come', () => {
  const waits = totalLine(noneRuns, SNAP.usd, '+++++.');
  assert.ok(waits.textContent.endsWith(` · $${SNAP.usd.toFixed(2)} · 217k tokens so far`), waits.textContent);
});

// Bug it catches: the line said "so far" on a card whose six steps have all ended, or its tip differs from its text.
test('the tl-total line of a card that has ended ends with its dollars and tokens and no "so far"', () => {
  const ended = totalLine(noneRuns, SNAP.usd, '+-+++!');
  assert.ok(ended.textContent.endsWith(` · $${SNAP.usd.toFixed(2)} · 217k tokens`), ended.textContent);
  assert.equal(ended.title, ended.textContent);
});

// Bug it catches: a card with no dollars got "not priced" or "$0.00"; tokens still show, and with neither nothing shows.
test('the tl-total line shows tokens without usd, cost without tokens, and neither when both are missing', () => {
  const tokOnly = totalLine((r) => r, null, undefined, { claude: 38000, codex: 0 });
  assert.doesNotMatch(tokOnly.textContent, /\$|not priced/, tokOnly.textContent);
  assert.ok(tokOnly.textContent.endsWith(' · 38k tokens so far'), tokOnly.textContent);
  const costOnly = totalLine((r) => r, SNAP.usd, undefined, null);
  assert.ok(costOnly.textContent.endsWith(` · $${SNAP.usd.toFixed(2)} so far`), costOnly.textContent);
  assert.doesNotMatch(costOnly.textContent, /tokens/, costOnly.textContent);
  const none = totalLine((r) => r, null, undefined, null);
  assert.doesNotMatch(none.textContent, /\$|tokens|so far|not priced/, none.textContent);
});

// Bug it catches: on a phone the pills squeezed the name and the lane on one line, or the part had no place in the
// phone's grid and was laid over the name. jsdom lays out no grid (it computes no track or row of a grid item), so
// the test reads the rules that apply at 390 px from the stylesheet (cssAt) instead of a measured layout.
test('at 390 px the tl-meta part is on its own grid line', () => {
  const at = cssAt(390), m = [...at.matchAll(/\.tl-item \{[^}]*grid-template-areas: ([^;]+);/g)].pop();
  assert.ok(m, 'a .tl-item grid at 390 px');
  assert.deepEqual(m[1].match(/"[^"]+"/g), ['"name state time"', '"meta meta meta"', '"lane lane lane"']);
  assert.match(at, /\.tl-item > \.tl-meta \{ grid-area: meta;/, 'the part takes the meta area');
  // The wide grid keeps meta between state and lane, in a fixed 27ch column: a column sized by its own row's pills
  // (max-content) moved that row's lane off the shared time axis.
  assert.match(cssAt(1280), /\.tl-item \{[^}]*grid-template-columns: minmax\(10ch, 16ch\) 11ch 27ch minmax\(0, 1fr\) 9ch; grid-template-areas: "name state meta lane time";/);
});

// Bug it catches (#3053 F1): a tapped pill's tip opened behind the Card Inspector, as the shared tip box (#tip, on
// body) had z-index 30 and the Inspector's #overlay-bg 70. jsdom paints nothing, so the test taps each pill, checks
// the tip opens with the pill's words as a child of body (the root stacking context #overlay-bg is in too), and
// reads both z-indexes from the rules that apply at 390 px.
test('at 390 px a tapped model, effort or cost pill opens its tip above the Card Inspector', () => {
  const { det, row } = rows(), doc = det.ownerDocument, bg = doc.getElementById('overlay-bg');
  assert.ok(bg && !bg.hidden && bg.contains(det), 'the Inspector is open in #overlay-bg');
  for (const pill of pills(row('Build'))) {
    pill.click();
    const box = doc.getElementById('tip');
    assert.ok(box && !box.hidden, `the tip of ${pill.className} opens`);
    assert.equal(box.textContent, pill.title);
    assert.equal(box.parentElement, doc.body, 'the tip box is on body');
    pill.click();
  }
  const z = (sel) => Number([...cssAt(390).matchAll(new RegExp(`(?:^|\\})\\s*\\${sel} \\{[^}]*z-index: (\\d+)`, 'g'))].pop()[1]);
  assert.ok(z('.tip-pop') > z('.overlay-bg'), `tip z-index ${z('.tip-pop')} above the overlay's ${z('.overlay-bg')}`);
});

// Bug it catches: Ctrl+K swapped the Card Inspector for the palette with a pill's tip still open. The Inspector was
// only hidden, so its pill stayed connected and the tip (above #overlay-bg, see the case above) sat over the palette.
test('a pill tip open in the Card Inspector closes when Ctrl+K opens the palette', () => {
  const { det, row } = rows(), doc = det.ownerDocument, w = doc.defaultView;
  pills(row('Build'))[0].click();
  const box = doc.getElementById('tip');
  assert.ok(box && !box.hidden, 'the tip opens');
  doc.body.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'k', ctrlKey: true, bubbles: true, cancelable: true }));
  assert.ok(!doc.getElementById('cmdk').hidden, 'the palette opens');
  assert.ok(box.hidden, 'the tip closed as the palette opened');
});

// Bug it catches (#3102): the Test step's row drew no Hidden tests pill for its hidden run (metaPills not given the
// card's steps: then the notes of the later lines are lost, as the run itself is not seen), the pill was drawn outside
// the row's tl-meta or in another row, or its tapped tip showed a says' backticks in place of a code span, or paired a
// lone backtick in one says with one in the next (the lines joined before their code spans were read). The run's
// record is the one test_snapshot_steppills.py checks the snapshot gives a test line: 2 files, 1 passed. hiddenPill
// reads only the marks of the later lines (a blocked line's hiddenSeen, a landing's landedDiffers), so they go on the
// fixture's later records.
test('the Test step row draws "Hidden tests 1 of 2"; its tip has each says, code spans as code, and both later notes', () => {
  const hidden = { commit: 'a'.repeat(40), patchId: 'b'.repeat(40), pass: false, seen: false,
    files: [{ path: 't/a.test.sh', says: 'A lone ` mark stays as it is.', rc: 0, seconds: 1 }, { path: 't/b.test.sh', says: 'An empty list prints `none`.', rc: 1, seconds: 2 }] };
  const later = { judge: { hiddenSeen: true }, lint: { landedDiffers: true } };
  const { det, items } = rows((rs) => rs.map((r) => (r.name === 'tests passed' ? { ...r, hidden } : { ...r, ...later[r.name] })));
  const got = items.flatMap((li) => pills(li).filter((p) => p.classList.contains('tl-hidden')).map((p) => [li.querySelector('.tl-label').firstChild.textContent, p]));
  assert.equal(got.length, 1, `one Hidden tests pill: ${got.map((x) => x[0])}`);
  const [label, pill] = got[0], said = 'Passed: A lone ` mark stays as it is. · Failed: An empty list prints none. · the builder read the hidden files · the landed change differs from the checked one';
  assert.equal(label, 'Tests');
  assert.equal(pill.textContent, 'Hidden tests 1 of 2');
  assert.equal(pill.title, said);
  pill.click();
  const box = det.ownerDocument.getElementById('tip');
  assert.ok(box && !box.hidden, 'the tip opens');
  assert.equal(box.textContent, said);
  assert.deepEqual(Array.from(box.querySelectorAll('code'), (c) => c.textContent), ['none']);
  pill.click();
});

// Bug it catches: a step's reason linked a file the card adds to the default branch (blob/HEAD) before the card was
// pushed, where the file is not yet: a dead link. The card is on GitHub (repoUrl), so the path would link without the
// Push check (reasonRef in the fill() call of stepSaid).
test('a step reason of a card not pushed yet draws its file as a code span with no link', () => {
  const w = v2({ query: '?tab=overview', open: ['belt'] }), d = full(), c = d.panels.belt.data.cards[0];
  c.repoUrl = 'https://github.com/example/repo';
  c.track.records = RECORDS().map((r) => (r.name === 'building' ? { ...r, why: 'lint: `conveyor/new.js:801` is over the size limit' } : r));
  c.track.steps = trackOf('++++>.', null).steps;
  deliver(w, d);
  const why = inspectSteps(w, shown(w, 'belt').querySelector(`li[data-key*="${c.card}"]`)).querySelector('p.detail-why');
  assert.ok(why, 'the Build row draws its reason');
  assert.deepEqual(Array.from(why.querySelectorAll('code'), (x) => x.textContent), ['conveyor/new.js:801']);
  assert.deepEqual(Array.from(why.querySelectorAll('a'), (a) => a.href), [], 'no link before the Push step is done');
});
