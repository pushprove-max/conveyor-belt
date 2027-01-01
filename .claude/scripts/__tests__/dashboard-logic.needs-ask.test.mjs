// SPDX-License-Identifier: Apache-2.0
// The words of a card that asks the owner (parts/needs-ask.js) that use no page, run as plain data: what its row says
// once an answer is taken (sentNote), and what a reply to a decision's answer means (answerResult, parts/needs-decisions.js).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const parts = {};
const win = { DASH_APP: { part: (name, make) => { parts[name] = make(); } } };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/needs-ask.js', import.meta.url), 'utf8'), { window: win });
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/needs-decisions.js', import.meta.url), 'utf8'), { window: win });
const { sentNote, choices } = parts['needs-ask'];
const { answerResult } = parts['needs-decisions'];

// Bug it catches: each 2xx read as a plain success, which dropped the reason a Claude picker stayed open; or the
// opposite, a plain success (or one a connector names) read as a warning.
test('A recorded answer is a warning only when its reply says a picker stayed open', () => {
  const result = (said) => ({ ...answerResult({ ok: true, status: 200, said, taken: true }) });
  const warning = "recorded, ruling R7 logged; a session's picker could not be answered: build1 did not answer";
  assert.deepEqual(result(warning), { ok: false, taken: true, msg: warning });
  for (const said of ['recorded, ruling R7 logged', 'recorded, ruling R7 logged (Answered by sam via Chat)']) {
    assert.equal(result(said).ok, true, said);
  }
});

// Bug it catches: the words of a conflict or of a finding (a file dependency.txt, a price) read as a step the owner must
// take before Retry.
test('Only a block that needs the owner first names a step before Retry', () => {
  const [rules, source] = ['parts/needs-actions', 'panels/needs'].map((f) => readFileSync(new URL(`../../dashboard/${f}.js`, import.meta.url), 'utf8'));
  const window = { DASH_APP: { panel() {} } };
  vm.runInNewContext(rules, { window });
  const stepOf = vm.runInNewContext(source + '\nstepOf', { window });
  for (const reason of ['rebase onto main conflicts: CONFLICT (content): Merge conflict in dependency.txt',
    'review: R1 NO-GO: the price of a model is wrong', 'Build stopped\nsign-in']) assert.equal(stepOf({ reason }), null, reason);
  assert.match(stepOf({ reason: 'it depends on #4' }), /^Land, release or close the issue it depends on/);
});

// Issue 4811. Bugs they catch: a question that leaves the owner's count or its recommended answer not first; a question
// shown while a retry already gave its card back; a card nobody works on shown as the Foreman's; a record with no
// question data of an older engine hidden; an answer that never leaves the list, or that counts.
{
  const window = { DASH_APP: {} };
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/needs-actions.js', import.meta.url), 'utf8'), { window });
  const A = window.DASH_APP.needActions, since = '2026-12-30T10:00:00Z';
  const card = (foreman, more = {}) => ({ repo: 'sample', issue: 13, card: 'c1-13', since, reason: 'review stopped', foreman, ...more });
  const question = { question: 'Take it out?', answers: [{ label: 'Keep it' }, { label: 'Take it out', recommended: true }] };
  const asked = card({ note: 'Take it out?', ask: true, since, question });

  test('A blocked card is the Foreman’s question, the Foreman’s work, or the way to the Foreman', () => {
    assert.equal(A.blockedState(asked), 'question');
    assert.deepEqual(Array.from(A.answersOf(asked), (a) => a.label), ['Take it out', 'Keep it']);
    const noAnswers = card({ note: 'Which one?', ask: true, since }), items = A.itemsOf({ kinds: [{ kind: 'blocked', title: 'Blocked cards' }], cards: { waiting: [], blocked: [noAnswers] } });
    assert.equal(A.blockedState(noAnswers), 'asks');
    assert.deepEqual([items.foremanAsks.length, items.blocked.length], [0, 1], 'an older engine’s note with no answers is no question');
    assert.equal(A.blockedState(card({ note: 'Reading the finding', ask: false, since })), 'has');
    assert.equal(A.blockedState(card(null)), 'old');
  });
  test('The Foreman’s question counts, its work and the owner’s answers do not, and an answer leaves after an hour', () => {
    const at = '2026-12-30T10:00:00Z', now = Date.parse(at);
    const d = { kinds: [{ kind: 'blocked', title: 'Blocked cards' }], cards: { waiting: [], blocked: [asked, card({ note: 'Reading', ask: false, since }, { card: 'c1-14', issue: 14 })],
      answered: [{ repo: 'sample', issue: 12, card: 'c1-12', at, answer: 'Keep it' }] }, decisions: [], entries: {} };
    assert.equal(A.sumOf(A.countsOf(d)), 1);
    assert.equal(A.countsOf(d).foremanAsks, 1);
    assert.equal(A.answeredOf(d, now + 59 * 60e3).length, 1);
    assert.equal(A.answeredOf(d, now + 61 * 60e3).length, 0);
    // Bug: an answer given 59 minutes ago was said to leave in 1 hour, or in its last seconds in 0 min.
    assert.deepEqual([5e3, 59 * 60e3, 3599e3].map((ms) => A.answeredWhen(now, now + ms)),
      ['just now · leaves this list in 1 hour', '59 min ago · leaves this list in 1 min', '59 min ago · leaves this list in 1 min']);
    // Bug: the receipt called each instruction a limit, also a requirement and one whose kind the Foreman did not say.
    assert.deepEqual(['limit', 'requirement', null].map((adds) => A.answerDid({ step: 'retry', instruction: true, adds })[0]),
      ['Limit added to the card', 'Requirement added to the card', 'Instruction added to the card']);
    const back = A.itemsOf({ ...d, retried: [{ repo: 'sample', card: 'c1-13' }] });
    assert.equal(back.foremanAsks.length, 0);
    assert.equal(back.blocked.length, 1);
  });
}

test('A covered card alone must not leave the Needs you tile or Overview at zero', () => {
  let tile, panel;
  const window = { DASH_APP: {
    head: ({ tiles }) => { tile = tiles.find((t) => t.key === 'needs'); },
    panel: (mod) => { panel = mod; },
  } };
  for (const file of ['parts/needs-actions', 'head', 'panels/needs']) {
    vm.runInNewContext(readFileSync(new URL(`../../dashboard/${file}.js`, import.meta.url), 'utf8'), { window });
  }
  const needs = { cards: { waiting: [], blocked: [] }, entries: { heldCards: [], covered: [{ card: 'cQ', repo: 'a' }] } };
  const result = tile.read((key) => (key === 'needs' ? needs : { repos: ['a', 'b'] }));
  assert.equal(result.value, 1);
  assert.equal(result.sub, '· a 1 · b 0');
  assert.equal(panel.attention(needs), 1);
});

// Bug it catches: /terminal counts Needs you without parts/push-anyway.js, so its badge threw while a push ran.
test('needsTotal: a push that runs is counted as nothing, on a page with no push-anyway part', () => {
  const window = {};
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/needs-actions.js', import.meta.url), 'utf8'), { window });
  const run = { repo: 'a', card: 'push 7.1', since: 1, landed: 2, pushing: { stage: 'tests', by: 'push', files: [] } };
  const needs = { cards: { waiting: [], blocked: [], pushRuns: [run] }, entries: { covered: [{ card: 'cQ', repo: 'a' }] } };
  assert.equal(window.DASH_APP.needActions.needsTotal(needs), 1);
});

// Bug it catches: with a failed push sent to the Foreman as the only stopped item, the count of /terminal threw while the
// full suite of Push landed ran, as it built the words of Push anyway, which that page does not load.
test('needsTotal: a failed push that the Foreman was asked about is counted as nothing while the suite of Push landed runs, on a page with no push-anyway part', () => {
  const window = {};
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/needs-actions.js', import.meta.url), 'utf8'), { window });
  const failed = { repo: 'a', card: 'cP', push: true, fix: { card: 'cP', state: 'blocked' }, landedAt: 'bbb', pushAskedAt: '2026-12-19T09:00:00Z' };
  const run = { repo: 'a', card: 'push 7.1', landed: 2, fullTest: { running: { how: 'push' } } };
  assert.equal(window.DASH_APP.needActions.needsTotal({ cards: { waiting: [], blocked: [failed], pushRuns: [run] } }), 0);
});

test('A precedent that moves the second answer first must not renumber the answers', () => {
  const ask = { card: 'c3-16', options: ['One', 'Two'], triage: {
    recommended: { action: 'answer', args: ['c3-16'] }, ruling: { answer: 'Two' },
  } };
  const actions = choices(ask, 'asks');
  assert.equal(actions[0].label, 'Option 2: Two');
  assert.equal(actions[0].args[1], 2);
  assert.equal(actions[1].args[1], 1);
  assert.equal(actions[2].action, 'shut');
});

// Bug it catches: an answer the host took was said to make the card go on, though askowner() blocks the card when the
// session that asked has spent its dollar limit (t_decisionusd): the note promised a build that did not resume.
test('sentNote: names the option and that a spent dollar limit blocks the card', () => {
  const s = sentNote(1);
  assert.match(s, /^Sent option 2\./);
  assert.match(s, /dollar limit is spent: then it blocks/, s);
  assert.doesNotMatch(s, /leaves Needs you/, 'a blocked card stays in Needs you');
});
