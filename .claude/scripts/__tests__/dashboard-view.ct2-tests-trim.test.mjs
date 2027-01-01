// SPDX-License-Identifier: Apache-2.0
// The page of Tests › Trim Tests (index.html; parts/tests-trim.js): what each button sends, that a name of a test case is
// text, and that a press keeps its place. Its rules are in dashboard-logic.tests-trim.test.mjs.
import assert from 'node:assert/strict';
import { deliver, settle, cases, TA } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const ID = '0123456789ab', XSS = 'one <img src=x onerror=alert(1)>', SEAT = { cli: 'claude', model: 'm', effort: null };
const file = (f, sec, o = {}) => ({ file: f, cases: ['one'], lastRun: { sec, time: '2026-11-01T00:00:00Z' }, ...o });
const RESULT = { id: ID, state: 'done', fresh: true, whole: false, cases: [
  { case: XSS, verdict: 'remove', reason: 'Same check as <b>two</b>.', other: 'two', sec: 5, after: null },
  { case: 'two', verdict: 'keep', reason: 'It guards a file.', protects: 'a <i>file</i> is lost', sec: 5, after: null }] };
// The settle lets the page read who uses it: until then each button that an admin presses is off.
async function show(trim, files = [file('t/a.test.sh', 90), file('t/b.test.sh', 70), file('t/c.test.sh', 2)], seat = SEAT) {
  const d = TA.snap(), w = v2({ query: '?tab=tests&view=trim' });
  Object.assign(d.panels.tests.data.tests, { trim: { scanned: Object.keys(trim.files || {}), ...trim }, files });
  d.panels.tests.data.control = { ...d.panels.tests.data.control, tests: seat };
  deliver(w, d);
  await settle();
  return w;
}
const view = (w) => TA.tp(w).querySelector('section.tests-trim');
const act = (w, a) => view(w).querySelector(`[data-act="${a}"]`);
const sent = async (w, a) => { w.posts.splice(0); act(w, a).click(); await settle(); await settle(); return w.posts.map((p) => p.body).filter((b) => b.action === 'tests-trim').map((b) => b.args); };

// Bug it catches: the scan asked about files the owner did not choose, each a paid call, or ran with no Tests model.
test('Trim Tests: Find unneeded tests sends the chosen files; with no Tests model it is off and says where to set one', async () => {
  const w = await show({});
  assert.deepEqual(await sent(w, 'trim-find'), [['scan', 't/a.test.sh', 't/b.test.sh']]);
  const no = await show({}, undefined, null);
  assert.ok(act(no, 'trim-find').disabled);
  assert.match(view(no).textContent, /Set the Tests model first\. It is on this tab, in the view Test Settings & Auto-file\./);
});

// Bug it catches: the head said All projects over the tests of the one project on the Board, where the mockup names it.
test('Trim Tests: with one project on the Board, the head names it', async () => {
  assert.equal((await show({})).document.getElementById('page-project').textContent, 'sample');
});

// Bug it catches: a running scan with no way to end it, or a second scan started over it.
test('Trim Tests: a running scan shows its progress and Stop', async () => {
  const w = await show({ progress: { done: 1, total: 3 } });
  assert.match(view(w).textContent, /Reading 2 of 3 files/);
  assert.ok(act(w, 'trim-find').disabled);
  assert.deepEqual(await sent(w, 'trim-stop'), [['stop']]);
});

// Bug it catches: a case name or a model's text drawn as HTML, so a test file of a project runs code on the Board.
test('Trim Tests: a case name, a reason and a risk with HTML show as text', async () => {
  const w = await show({ files: { 't/a.test.sh': RESULT } });
  assert.equal(view(w).querySelectorAll('img, b, i').length, 0);
  assert.equal(view(w).querySelector('.tests-trim-ct > code').textContent, XSS);
  assert.match(view(w).textContent, /Same check as <b>two<\/b>/);
  assert.match(view(w).textContent, /Protects: a <i>file<\/i> is lost/);
});

// Bug it catches: a changed verdict shown but not sent, or the focus lost after each press of a long review.
test('Trim Tests: a changed verdict is in the cards and the saved choices, and keeps the focus', async () => {
  const w = await show({ files: { 't/a.test.sh': RESULT } });
  const two = () => [...view(w).querySelectorAll('.tests-trim-case')][1];
  two().querySelector('[data-act="trim-direct"]').focus();
  two().querySelector('[data-act="trim-direct"]').click();
  assert.equal(two().querySelector('[data-act="trim-direct"]').getAttribute('aria-pressed'), 'true');
  assert.equal(w.document.activeElement, two().querySelector('[data-act="trim-direct"]'));
  const want = { groups: [{ name: 't', files: [{ file: 't/a.test.sh', id: ID, sec: 90, picks: { two: 'direct' } }] }] };
  for (const [button, word] of [['trim-save', 'save'], ['trim-cards', 'cards']]) {
    const [[got, json]] = await sent(w, button);
    assert.deepEqual([got, JSON.parse(json)], [word, want]);
  }
});

// Bug it catches: Put back sent for another case, or shown again for a case whose card is there already.
test('Trim Tests: Put back sends its case; a case with a Put back card shows that card', async () => {
  const removed = [{ case: XSS, reason: 'why' }, { case: 'two', reason: 'why' }];
  const files = [file('t/a.test.sh', 90, { optimize: [{ issue: 4, state: 'landed', landed: '2026-10-30T00:00:00Z' }] })];
  const w = await show({ cards: [{ event: 'card', id: ID, issue: 4, name: 'Loop', files: [{ file: 't/a.test.sh', id: 'ba9876543210', sec: 100, removed }] },
    { event: 'back', id: 'aaaaaaaaaaaa', of: ID, file: 't/a.test.sh', case: 'two', issue: 5 }] }, files);
  assert.equal(view(w).querySelectorAll('[data-act="trim-back"]').length, 1);
  assert.deepEqual(await sent(w, 'trim-back'), [['back', ID, 't/a.test.sh', XSS]]);
});
