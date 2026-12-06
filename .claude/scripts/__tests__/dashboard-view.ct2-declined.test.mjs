// SPDX-License-Identifier: Apache-2.0
// The Declined panel on Control Tower v2's page (index.html), at Live Floor's Declined Findings: how a reason is drawn;
// what an F<n> of the judge's reason means; when a line leaves the panel; "Dismiss all shown (n)" and "Dismiss all
// (n)"; the views between the open lines, every line and one card's lines; and the self-heals lists it leaves to the
// Self-heals page. Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, deliver, next, settle, full, tick, P, cases, act, moreText } from './dashboard-view.helpers.mjs';
import { v2, shown } from './dashboard-view.ct2-helpers.mjs';
// v2's page at Live Floor's Declined Findings, the view that shows Declined.
const DECL = '?tab=overview&view=declined';
// A panel as a user shows it on v2: shown() opens the view that shows it, or throws when none does.
const panel = shown;

const test = cases(import.meta.url);
const FINDINGS = [{ n: 1, finding: '[P1] a.txt:2 reads the old word. Proof: a.txt:2 still says it' }, { n: 2, finding: '[P1] a.txt:2 the old word again. Proof: none new' }];
const REPO = 'https://github.com/example/sample-project';
const line = (over) => ({ repo: 'sample', repoUrl: REPO, id: 'd00000000000a', time: iso(T0 - 60000), card: 'c3-63', issue: 63, url: `${P}/63`, finding: '[P1] a.txt:2 the old word again',
  by: 'judge', why: 'the same as F1, so this is F1 again with nothing new', built: null, dismissed: null, round: 2, findings: FINDINGS, ...over });
const rowOf = (w, finding) => Array.from(panel(w, 'declined').querySelectorAll('.rows > .row')).find((r) => r.querySelector('.title').textContent === finding);

// Bug: the judge's "this is F1 again" names a finding by its place in the review, and nothing on the panel says which
// finding that is or which review it was in.
test("Declined: an F1 in the judge's reason shows the card's first finding of that review, with its round, on hover and on click", () => {
  const w = v2({ query: DECL });
  const data = full();
  data.panels.declined.data.lines = [line()];
  deliver(w, data);
  const row = rowOf(w, '[P1] a.txt:2 the old word again');
  const reason = row.querySelector('.reason');
  assert.equal(reason.querySelector('.why-text').textContent, 'the same as F1, so this is F1 again with nothing new', 'the reason reads as the judge wrote it');
  const refs = Array.from(reason.querySelectorAll('button[data-act="finding"]'));
  assert.deepEqual(refs.map((b) => b.textContent), ['F1', 'F1']);
  const says = 'F1, review round 2: [P1] a.txt:2 reads the old word.';
  assert.equal(refs[0].title, says, 'hover: its file and line, its first sentence and its round');
  const said = row.querySelector('.finding-said');
  assert.equal(said.hidden, true, 'nothing is opened before a click');
  refs[1].click();
  assert.equal(said.hidden, false);
  assert.equal(said.textContent, says, 'click: the same, under the reason');
  assert.equal(refs[1].getAttribute('aria-expanded'), 'true');
  refs[1].click();
  assert.equal(said.hidden, true, 'a second click hides it');
  assert.equal(refs[1].getAttribute('aria-expanded'), 'false');
});

// Bugs: an F<n> whose finding is not in the card's records links to another finding, or is dropped from the reason;
// a reason not the judge's has its F<n> turned into a finding of a review it never read.
// Bug: the shared text helper (app-text.js sentences(), fill(), proofAt()) paired single backticks only, so a span in
// double backticks round a command with single backticks in it showed stray backticks, drew the command as text, and a
// "Proof:" inside the span was taken as the start of the proof. The Self-heals page draws through the same fill().
test('Declined: code in double backticks, with single backticks in it, is one code span in the reason and the finding', () => {
  const w = v2({ query: DECL });
  const data = full();
  const span = 'rm -r `x` Proof: y';
  data.panels.declined.data.lines = [line({ finding: `[P2] a.txt:2 It runs \`\` ${span} \`\` once. Proof: a.txt:2 runs it`,
    why: `the hook stops \`\` ${span} \`\`, and \`a.txt:2\` too`, by: 'owner', round: null, findings: null })];
  deliver(w, data);
  const row = panel(w, 'declined').querySelector('.rows > .row');
  const why = row.querySelector('.why-text');
  assert.deepEqual(Array.from(why.querySelectorAll('code'), (c) => c.textContent), [span, 'a.txt:2'], `the reason's code spans, for: ${why.textContent}`);
  assert.equal(why.textContent, `the hook stops ${span}, and a.txt:2 too`, 'no backtick is left on show');
  const f = row.querySelector('.declined-finding');
  assert.ok(Array.from(f.querySelectorAll('code'), (c) => c.textContent).includes(span), `the finding's span is one code span: ${f.textContent}`);
  assert.equal(f.querySelector('.declined-proof').textContent, 'Proof: a.txt:2 runs it', 'the proof starts at the Proof: outside the span');
  // The span keeps its own backticks round x; outside the code spans none is left on show.
  const shown = f.cloneNode(true);
  for (const c of shown.querySelectorAll('code')) c.remove();
  assert.ok(!shown.textContent.includes('`'), `no backtick is left on show outside code in the finding: ${f.textContent}`);
});

test('Declined: an F<n> with no matching finding is shown as written, with "finding not found" on hover', () => {
  const w = v2({ query: DECL });
  const data = full();
  data.panels.declined.data.lines = [line({ why: 'F3 said it first; F1 is another', findings: FINDINGS }),
    line({ id: 'd00000000000b', finding: '[P2] b.txt:1 lost round', why: 'this is F1 again', round: null, findings: null }),
    line({ id: 'd00000000000c', finding: '[P2] c.txt:1 by the owner', by: 'owner', why: 'not F1', round: null, findings: null })];
  deliver(w, data);
  const first = rowOf(w, '[P1] a.txt:2 the old word again').querySelector('.reason');
  assert.equal(first.querySelector('.why-text').textContent, 'F3 said it first; F1 is another');
  const missing = first.querySelector('.finding-ref.is-missing');
  assert.equal(missing.textContent, 'F3');
  assert.equal(missing.title, 'finding not found');
  assert.equal(missing.tagName, 'SPAN', 'nothing to open');
  assert.deepEqual(Array.from(first.querySelectorAll('button[data-act="finding"]'), (b) => b.textContent), ['F1'], 'the F<n> that is found still opens');
  const lost = rowOf(w, '[P2] b.txt:1 lost round').querySelector('.reason');
  assert.equal(lost.querySelector('.why-text').textContent, 'this is F1 again');
  assert.equal(lost.querySelector('.is-missing').title, 'finding not found', 'a line whose review was not found');
  assert.equal(rowOf(w, '[P2] b.txt:1 lost round').querySelector('.finding-said'), null);
  const owner = rowOf(w, '[P2] c.txt:1 by the owner').querySelector('.reason');
  assert.equal(owner.querySelector('.why-text').textContent, 'not F1');
  assert.equal(owner.querySelector('.finding-ref'), null, "the owner's reason is not the judge's numbering");
});

// Bug: a reason was one plain paragraph after "Why: ", its backticks shown as raw text, its file and line not linked,
// and nothing said whether the judge or the code declined it.
test("Declined: a reason is its own block, led by who declined it, a line a sentence, backticked text as code, a file and line linked", () => {
  const w = v2({ query: DECL });
  const data = full();
  const why = 'In `t_stackfixround`, #7 is away. The remaining point repeats the declined finding at `conveyor/lib/claim.sh:99`.';
  data.panels.declined.data.lines = [
    line({ why, findings: FINDINGS.concat({ n: 3, finding: '[P3] conveyor/lib/claim.sh:99 drops the wait. Proof: none' }) }),
    line({ id: 'd00000000000d', finding: '[P2] d.txt:1 by the code', by: 'code', why: 'follow-up of a follow-up', round: null, findings: null })];
  deliver(w, data);
  const judge = rowOf(w, '[P1] a.txt:2 the old word again').querySelector('.reason');
  assert.equal(judge.querySelector('strong.why-label').textContent, 'Why the judge declined it');
  assert.equal(judge.dataset.by, 'judge', 'the rule is in the colour of who declined it');
  const lines = Array.from(judge.querySelectorAll('.why-line'), (l) => l.textContent);
  assert.deepEqual(lines, ['In t_stackfixround, #7 is away. ', 'The remaining point repeats the declined finding at conveyor/lib/claim.sh:99.'], 'a line a sentence');
  assert.deepEqual(Array.from(judge.querySelectorAll('code'), (c) => c.textContent), ['t_stackfixround', 'conveyor/lib/claim.sh:99']);
  assert.ok(!judge.textContent.includes('`'), 'no backtick is shown');
  assert.equal(judge.querySelector('.why-text').textContent, why.replaceAll('`', ''), 'the text is never changed');
  const at = judge.querySelector('a.why-at');
  assert.equal(at.href, 'https://github.com/example/sample-project/blob/HEAD/conveyor/lib/claim.sh#L99', 'the file and line on GitHub');
  assert.equal(at.querySelector('code').textContent, 'conveyor/lib/claim.sh:99');
  assert.equal(at.title, 'F3, review round 2: [P3] conveyor/lib/claim.sh:99 drops the wait.', 'hover: the finding it names');
  const code = rowOf(w, '[P2] d.txt:1 by the code').querySelector('.reason');
  assert.equal(code.querySelector('strong.why-label').textContent, 'Why the code declined it');
  assert.equal(code.dataset.by, 'code');
});

// Bugs: a `file:line` naming a declined finding of an earlier card showed nothing on hover (only the same review's
// findings were searched); a main-red fix card's reason (issue 0, no issue url) linked no file:line; a short
// `issues.sh:636` linked the repository root's issues.sh, not the conveyor/lib/issues.sh the findings name; when two
// declined findings start at the same file:line, hover named only the first one found, which can be the wrong one.
test('Declined: a reason links a file:line on a main-red fix card, finds the full path of a short one, and names the findings of another card', () => {
  const w = v2({ query: DECL });
  const data = full();
  data.panels.declined.data.lines = [
    line({ why: 'This repeats the declined finding at `conveyor/lib/claim.sh:99`. Also `issues.sh:636` and `nowhere.sh:3`.',
      finding: '[P2] conveyor/lib/issues.sh:630 reads the old list', round: 1, findings: [{ n: 1, finding: '[P2] conveyor/lib/issues.sh:630 reads the old list' }] }),
    line({ id: 'd00000000000e', time: iso(T0 - 120000), card: 'c4-red', issue: 0, name: 'Main is red (0123456789ab)', url: null, finding: '[P3] e.txt:1 a red nit',
      by: 'code', why: 'The proof needs `conveyor/lib/snapshot.sh:525`.', round: null, findings: null }),
    line({ id: 'd000000000010', finding: '[P1] conveyor/lib/rules.sh:80 one switch resets its row', why: 'Earlier cards declined this finding at `conveyor/lib/rules.sh:20`.',
      round: null, findings: null })];
  const old = (id, finding) => line({ id, time: iso(T0 - 9 * 86400000), card: 'c1-250', issue: 250, url: `${P}/250`, finding, round: 1, findings: null });
  data.panels.declined.data.rest = [line({ id: 'd00000000000f', time: iso(T0 - 9 * 86400000), card: 'c1-380', issue: 380, url: `${P}/380`,
    finding: '[P2] conveyor/lib/claim.sh:99 shows a ready card waiting. Proof: none', round: 1, findings: null }),
    old('d000000000011', '[P1] conveyor/lib/rules.sh:20 a default leaves the rule unset. Proof: none'),
    // Bug: a finding with the cleanup mark after its level was not found as one that starts at its file:line.
    old('d000000000012', '[P1][cleanup] conveyor/lib/rules.sh:20 a click changes its row. Proof: none'),
    // Bug: nor was one with a review's id before that mark, though the finding's own heading (HEAD_RE) takes it.
    old('d000000000014', '[P3] [E1][cleanup] conveyor/lib/rules.sh:20 an id before the mark. Proof: none'),
    // Declined after the reason below was written (#409), so it cannot be the finding the reason names.
    line({ id: 'd000000000013', time: iso(T0 - 30000), card: 'c1-260', issue: 260, url: `${P}/260`,
      finding: '[P1] conveyor/lib/rules.sh:20 a later finding. Proof: none', round: 1, findings: null })];
  deliver(w, data);
  const judge = rowOf(w, '[P2] conveyor/lib/issues.sh:630 reads the old list').querySelector('.reason');
  const links = Array.from(judge.querySelectorAll('a.why-at'));
  assert.deepEqual(links.map((a) => a.href), [`${REPO}/blob/HEAD/conveyor/lib/claim.sh#L99`, `${REPO}/blob/HEAD/conveyor/lib/issues.sh#L636`],
    'the short path is the full one the findings name; one no finding names is not linked');
  assert.equal(links[0].title, 'Declined on #380: [P2] conveyor/lib/claim.sh:99 shows a ready card waiting.', "hover: the earlier card's finding it names");
  assert.equal(judge.querySelectorAll('code').length, 3, 'the unlinked span is still code');
  const red = rowOf(w, '[P3] e.txt:1 a red nit').querySelector('.reason a.why-at');
  assert.equal(red.href, `${REPO}/blob/HEAD/conveyor/lib/snapshot.sh#L525`, "a main-red fix card's reason links to its repository");
  const both = rowOf(w, '[P1] conveyor/lib/rules.sh:80 one switch resets its row').querySelector('.reason a.why-at');
  assert.equal(both.title, '3 findings start at conveyor/lib/rules.sh:20: Declined on #250: [P1] conveyor/lib/rules.sh:20 a default leaves the rule unset.'
    + ' Declined on #250: [P1][cleanup] conveyor/lib/rules.sh:20 a click changes its row.'
    + ' Declined on #250: [P3] [E1][cleanup] conveyor/lib/rules.sh:20 an id before the mark.', 'hover names every finding at that line declined before the reason, not one picked of them, and none declined after it');
});

// Bug it catches: a code span that quotes two places (`a.sh:5, b.test.sh:9-12`) was one span that lineUrl refuses, so
// neither place, in the finding's proof (the shared fill) or in the judge's reason (this panel's own loop), linked to
// its line on GitHub.
test('Declined: each place of a code span that lists two places links to its own line, in the proof and in the reason', () => {
  const w = v2({ query: DECL });
  const data = full();
  const two = '`conveyor/lib/a.sh:5, conveyor/tests/b.test.sh:9-12`';
  const finding = `[P2] conveyor/lib/a.sh:5 the poll reads late. Proof: ${two} both read the list first`;
  data.panels.declined.data.lines = [line({ finding, why: `see ${two}`, findings: null })];
  deliver(w, data);
  const row = rowOf(w, finding.replaceAll('`', ''));
  assert.ok(row, `the row of: ${finding}`);
  const want = [[`${REPO}/blob/HEAD/conveyor/lib/a.sh#L5`, 'conveyor/lib/a.sh:5'], [`${REPO}/blob/HEAD/conveyor/tests/b.test.sh#L9-L12`, 'conveyor/tests/b.test.sh:9-12']];
  const links = (el) => Array.from(el.querySelectorAll('a'), (a) => [a.href, a.textContent]);
  const proof = row.querySelector('.declined-proof');
  assert.deepEqual(links(proof), want, `the proof's links of: ${finding}`);
  assert.equal(proof.textContent, 'Proof: conveyor/lib/a.sh:5, conveyor/tests/b.test.sh:9-12 both read the list first', `the proof reads as written, for: ${finding}`);
  const reason = row.querySelector('.reason .why-text');
  assert.deepEqual(links(reason), want, `the reason's links of: see ${two}`);
  assert.equal(reason.textContent, 'see conveyor/lib/a.sh:5, conveyor/tests/b.test.sh:9-12', `the reason reads as written, for: see ${two}`);
});

// Bug: the shared renderer (app-text.js sentences) took only single-backtick spans, so a reason or finding that put a
// command holding a backtick in double backticks showed the outer backticks raw and cut the code at the inner one;
// and a "Proof:" inside such a span was taken for the finding's proof.
test('Declined: a span in double backticks is one code span with its inner backticks, and its "Proof:" is not the proof', () => {
  const w = v2({ query: DECL });
  const data = full();
  const finding = '[P2] a.txt:3 It runs ``echo `Proof: x` | sh`` twice. Proof: Run it.';
  data.panels.declined.data.lines = [line({ finding, why: 'The command ``a `b` c`` and `` `d` `` are code.', by: 'owner', round: null, findings: null })];
  deliver(w, data);
  const row = rowOf(w, '[P2] a.txt:3 It runs echo `Proof: x` | sh twice. Proof: Run it.');
  const f = row.querySelector('.declined-finding');
  assert.equal(f.querySelector('strong.declined-claim').textContent, 'It runs echo `Proof: x` | sh twice. ', `the claim of ${finding} keeps its code span whole`);
  assert.equal(f.querySelector('.declined-proof').textContent, 'Proof: Run it.', `the proof of ${finding} starts at its Proof: outside code`);
  assert.deepEqual(Array.from(f.querySelectorAll('strong code'), (c) => c.textContent), ['echo `Proof: x` | sh']);
  const r = row.querySelector('.reason');
  assert.deepEqual(Array.from(r.querySelectorAll('code'), (c) => c.textContent), ['a `b` c', '`d`'],
    'double-backtick spans are code without their outer backticks or padding spaces');
  assert.equal(r.querySelector('.why-text').textContent, 'The command a `b` c and `d` are code.');
});

// Bug (#412): a finding was one long bold paragraph with its backticks shown raw, and in it and in its reason code and
// file paths read like the prose round them; a bare path (no backticks) was not linked.
const LONG = '[P2] src/services/fold-cutover-preflight.ts:338 The hash check accepts a box count the manifest refuses. Proof: Set `componentInnerBoxes: 2` in the fixture. '
  + 'The manifest at shared/taxonomy/verification-pipeline-capture-fields.ts:239 allows only 0 and 1.';
const LONG_WHY = 'The proof runs with `componentInnerBoxes: 2`, and the manifest range at shared/taxonomy/verification-pipeline-capture-fields.ts:239 (`[1, 0, 1, \'integer\']`) says no.';
// A finding the review gave an id ("[E1]") between its level and its file, as the fix reviews do.
const TAGGED = '[P2] [E1] conveyor/lib/snapshot.sh:716 The snapshot drops a line. Proof: Run it twice.';
// A finding the reviewer marked as changing no behaviour, the mark right after its level (prompts.sh REVIEWT).
const CLEAN = '[P3][cleanup] lib/a.sh:1 The second check is redundant. Proof: line 2 makes it.';
// A finding with both the cleanup mark and an id after its level.
const BOTH = '[P3][cleanup] [E3] lib/a.sh:2 The third check is redundant. Proof: line 3 makes it.';
// One case, so one Board render: cases share no state, as the runner (dashboard-view.helpers.mjs) gives each case to
// whichever of its workers is free, and these checks only read the rows.
test('Declined: a finding and its reason draw a level badge, a file link, a bold claim, a Proof label, and code and paths as code', () => {
  const w = v2({ query: DECL });
  const data = full();
  data.panels.declined.data.lines = [line({ finding: LONG, why: LONG_WHY, by: 'owner', round: null, findings: null }),
    line({ id: 'd00000000000b', finding: TAGGED, why: 'not worth it', by: 'owner', round: null, findings: null }),
    line({ id: 'd00000000000c', finding: CLEAN, why: 'not worth it', by: 'owner', round: null, findings: null }),
    line({ id: 'd00000000000d', finding: BOTH, why: 'not worth it', by: 'owner', round: null, findings: null })];
  // Bug #437: the panel kept its own copy of this formatting, so a review's output and a blocked card's reason drew the
  // same kind of text another way. It draws through the Board's shared helper (app.js findingText), and draws as before.
  const used = new Set();
  for (const k of ['fill', 'codeEl', 'proofAt']) {
    const was = w.DASH_APP.text[k];
    w.DASH_APP.text[k] = (...a) => { used.add(k === 'proofAt' ? k : `${k}:${a[a.length - 1]}`); return was(...a); };
  }
  deliver(w, data);
  for (const k of ['codeEl:declined-at', 'codeEl:why-at', 'fill:declined', 'proofAt']) assert.ok(used.has(k), `the finding, its file and its reason draw through the shared helper: ${k}`);
  const long = rowOf(w, LONG.replaceAll('`', ''));
  const f = long.querySelector('.declined-finding');
  const badge = f.querySelector('.declined-head .declined-level');
  assert.equal(badge.textContent, '[P2]');
  assert.equal(badge.dataset.level, 'P2', 'the badge takes the P2 colour');
  const file = f.querySelector('.declined-head a.declined-at');
  assert.equal(file.href, `${REPO}/blob/HEAD/src/services/fold-cutover-preflight.ts#L338`, 'the file and line link to that line');
  assert.equal(f.querySelector('strong.declined-claim').textContent, 'The hash check accepts a box count the manifest refuses. ', 'the claim alone is bold');
  const proof = f.querySelector('.declined-proof');
  assert.equal(proof.querySelector('.declined-proof-label').textContent, 'Proof: ');
  assert.equal(proof.querySelectorAll('.declined-line').length, 2, 'a proof sentence a line');
  const codes = Array.from(proof.querySelectorAll('code'), (c) => c.textContent);
  assert.deepEqual(codes, ['componentInnerBoxes: 2', 'shared/taxonomy/verification-pipeline-capture-fields.ts:239'], 'backticked text and the bare path are code, without backticks');
  assert.deepEqual(Array.from(proof.querySelectorAll('a.declined-at'), (a) => a.href), [`${REPO}/blob/HEAD/shared/taxonomy/verification-pipeline-capture-fields.ts#L239`],
    'the bare manifest path links to its line');
  // Bug (#435): a finding's code spans also took a declined-code class that no stylesheet, script or test used.
  assert.deepEqual(Array.from(f.querySelectorAll('code'), (c) => c.className), Array(f.querySelectorAll('code').length).fill('why-code'),
    'each code span takes only the shared why-code style');
  // Bug: the Declined styles took the class names of the review rows in Show output and Health (.finding-head,
  // .finding-at, .finding-proof), so each one's rules changed the other's layout.
  assert.equal(f.querySelector('.finding-head, .finding-at, .finding-proof'), null, "the review rows' class names are not used");
  // The reason: its backticked spans are code and a bare file path is a code link.
  const r = long.querySelector('.reason');
  assert.deepEqual(Array.from(r.querySelectorAll('code:not(a code)'), (c) => c.textContent), ['componentInnerBoxes: 2', "[1, 0, 1, 'integer']"]);
  assert.deepEqual(Array.from(r.querySelectorAll('a.why-at'), (a) => [a.href, a.textContent]),
    [[`${REPO}/blob/HEAD/shared/taxonomy/verification-pipeline-capture-fields.ts#L239`, 'shared/taxonomy/verification-pipeline-capture-fields.ts:239']]);
  // The finding and its reason, drawn, are the stored text without its backticks.
  assert.equal(f.textContent, LONG.replaceAll('`', ''));
  assert.equal(long.querySelector('.why-text').textContent, LONG_WHY.replaceAll('`', ''));
  // Bug: a finding with a review id after its level ("[P2] [E1] <file>:<line>") lost its badge, bold claim and Proof.
  const t = rowOf(w, TAGGED.replace('[E1]', 'E1')).querySelector('.declined-finding');
  assert.equal(t.querySelector('.declined-level').dataset.level, 'P2', 'a review id after the level: the badge is kept');
  // Bug it catches: the [E1] id was drawn as bracketed text, not as the chip the Board draws for it elsewhere.
  assert.deepEqual(Array.from(t.querySelector('.declined-ids').childNodes, (n) => [n.nodeName, n.textContent, n.className || '']),
    [['SPAN', 'E1', 'chip chip-quiet'], ['#text', ' ', '']], `the finding ${TAGGED}: its E1 id is a chip`);
  assert.equal(t.querySelector('.declined-head a.declined-at').href, `${REPO}/blob/HEAD/conveyor/lib/snapshot.sh#L716`);
  assert.equal(t.querySelector('strong.declined-claim').textContent, 'The snapshot drops a line. ');
  assert.equal(t.querySelector('.declined-proof-label').textContent, 'Proof: ');
  assert.equal(t.textContent, TAGGED.replace('[E1]', 'E1'), 'the text is the finding as written, its E1 chip with no brackets');
  // Bug: a finding with the reviewer's no-behaviour mark ("[P3][cleanup] <file>:<line>") was drawn as plain prose.
  const c = rowOf(w, CLEAN).querySelector('.declined-finding');
  assert.equal(c.querySelector('.declined-level').dataset.level, 'P3', 'the cleanup mark after the level: the badge is kept');
  assert.equal(c.querySelector('.declined-ids').textContent, '[cleanup] ');
  assert.equal(c.querySelector('.declined-head a.declined-at').href, `${REPO}/blob/HEAD/lib/a.sh#L1`);
  assert.equal(c.querySelector('strong.declined-claim').textContent, 'The second check is redundant. ');
  assert.equal(c.textContent, CLEAN, 'the text is the finding as written');
  // Bug it catches: a head that reads one mark at most after the level loses the [E3] after "[cleanup]", and the place.
  const shown = BOTH.replace('[E3]', 'E3'), b = rowOf(w, shown)?.querySelector('.declined-finding');
  assert.ok(b, `the finding ${BOTH} is drawn as ${shown}`);
  assert.deepEqual(Array.from(b.querySelector('.declined-ids').childNodes, (n) => [n.nodeName, n.textContent]),
    [['#text', '[cleanup] '], ['SPAN', 'E3'], ['#text', ' ']], `the finding ${BOTH}: its cleanup mark as written, its E3 id a chip`);
  assert.equal(b.querySelector('.declined-head a.declined-at').href, `${REPO}/blob/HEAD/lib/a.sh#L2`, `the finding ${BOTH}: its place links to its line`);
});

// Audit UX14. Bug: a line left the panel 7 days after its time with no word before, and said "More than 7 days old"
// only after it had gone. An open line with 2 days or less left says when it goes; one with more, or one dismissed or
// filed (it has already left), says nothing of it.
test('Declined: an open line with 2 days or less left says "Expires in …" before it leaves the panel; others do not', () => {
  const w = v2({ query: `${DECL}&declined=all` });
  const data = full();
  const DAY = 86400000;
  data.panels.declined.data.lines = [line({ id: 'd00000000001a', finding: '[P2] soon.txt:1 going', time: iso(T0 - 5.5 * DAY) }),
    line({ id: 'd00000000001b', finding: '[P2] fresh.txt:1 staying', time: iso(T0 - 3 * DAY) })];
  data.panels.declined.data.rest = [line({ id: 'd00000000001c', finding: '[P2] gone.txt:1 dismissed', time: iso(T0 - 6 * DAY), dismissed: { time: iso(T0 - DAY), by: 'owner' } }),
    line({ id: 'd00000000001d', finding: '[P2] filed.txt:1 filed', time: iso(T0 - 6 * DAY), built: 91 })];
  deliver(w, data);
  const expires = (f) => rowOf(w, f).querySelector('.expires')?.textContent ?? null;
  assert.equal(expires('[P2] soon.txt:1 going'), 'Expires in 1 d 12 h');
  assert.equal(expires('[P2] fresh.txt:1 staying'), null, 'more than 2 days left: no note');
  assert.equal(expires('[P2] gone.txt:1 dismissed'), null, 'a dismissed line has already left');
  assert.equal(expires('[P2] filed.txt:1 filed'), null, 'a filed line has already left');
});

// Audit UX14. Bug: a line is unchanged in the snapshot until it leaves, and the Board does not draw a panel again for
// an unchanged part, so a line that crossed into its last 2 days with the page open never said it was going, and a
// note shown counted nothing down. The clock alone, with no new snapshot, brings the note in and moves it on.
test('Declined: the clock brings in "Expires in …" when a line comes within 2 days of leaving, and counts it down', () => {
  const w = v2({ query: DECL });
  const data = full();
  const DAY = 86400000, HOUR = 3600000;
  data.panels.declined.data.lines = [line({ id: 'd00000000003a', finding: '[P2] later.txt:1 going later', time: iso(T0 - 4.5 * DAY) })];
  deliver(w, data);
  const expires = () => rowOf(w, '[P2] later.txt:1 going later').querySelector('.expires')?.textContent ?? null;
  assert.equal(expires(), null, '2 days 12 h left: no note yet');
  tick(w, 0.5 * DAY + HOUR);
  assert.equal(expires(), 'Expires in 1 d 23 h', 'within 2 days now: the note comes with no new snapshot');
  tick(w, 12 * HOUR);
  assert.equal(expires(), 'Expires in 1 d 11 h', 'and counts down');
});

// Audit UX14. Bugs: "Dismiss all shown" carried no count and looked like "Show every line", the harmless button
// beside it, and took every line on one click. It is in the heading, coloured as a warning, names its count and sends
// on a second click; a click armed for some lines never sends others: when a snapshot brings a new line between the
// two clicks, the button disarms and names the new count, and sends nothing until clicked twice again.
test('Declined: "Dismiss all shown (n)" sits in the heading as a warning, asks once, and never dismisses lines its count did not name', async () => {
  const w = v2({ query: DECL });
  const data = full();
  deliver(w, data);
  const all = () => panel(w, 'declined').querySelector('.panel-head button[data-act="dismiss-all"]');
  assert.equal(all().textContent, 'Dismiss all shown (1)');
  assert.ok(all().classList.contains('btn-warn'), 'coloured as a warning');
  assert.ok(!panel(w, 'declined').querySelector('button[data-act="declined-all"]').classList.contains('btn-warn'), 'Show every line is not');
  all().click();
  await settle();
  assert.equal(w.posts.length, 0, 'the first click only asks');
  assert.equal(all().textContent, 'Click again to dismiss the line for good', 'the second click names that it cannot be undone (issue 407)');
  assert.equal(all().getAttribute('aria-pressed'), 'true');
  assert.match(panel(w, 'declined').querySelector('.foot .answer-note').textContent, /Click again to dismiss the line shown/);
  // A new line arrives before the second click.
  const more = full();
  more.panels.declined.data.lines.unshift(line({ id: 'd00000000002a', finding: '[P2] new.txt:1 a new line', round: null, findings: null, by: 'owner', why: 'not now' }));
  next(w, more);
  assert.equal(all().textContent, 'Dismiss all shown (2)', 'disarmed, with the new count');
  all().click();
  await settle();
  assert.equal(w.posts.length, 0, 'the click after the change only asks again');
  all().click();
  await settle();
  assert.deepEqual(w.posts.splice(0).flatMap((p) => p.body.args).sort(), ['d00000000002a', 'd0123456789ab']);
  assert.equal(all(), null, 'nothing left to dismiss: no button in the heading');
});

// Bug it catches: "File as issue" kept its own armed state with no time limit, so a first click left it armed for
// good and a stray click minutes later filed the finding (a build). Through ctx.twice, as Dismiss, it disarms after 5 s.
test('Declined: with a fake clock, "File as issue" disarms 5 s after its first click, and the next click only arms it again', async () => {
  const w = v2({ query: DECL });
  deliver(w, full());
  const b = panel(w, 'declined').querySelector('.rows > .row button[data-act="build"]');
  assert.equal(b.dataset.guard, 'spend', 'it is guarded as a cost, by the shared rule');
  b.click();
  await settle();
  assert.equal(b.textContent, 'Click again to file it as an issue');
  assert.equal(b.getAttribute('aria-pressed'), 'true');
  // 5 s on the fake clock: the arming's timer, and only it, runs.
  const arm = w.timeouts.filter((t) => t.ms === 5000);
  assert.equal(arm.length, 1, 'the first click set one 5 s timer');
  w.timeouts = w.timeouts.filter((t) => t.ms !== 5000);
  w.clock += 5000;
  arm[0].fn();
  assert.equal(b.textContent, 'Build this finding (costs a build)', '5 s later it says "Build this finding (costs a build)" again');
  assert.equal(b.getAttribute('aria-pressed'), 'false');
  b.click();
  await settle();
  assert.equal(b.textContent, 'Click again to file it as an issue', 'the next click arms it again');
  assert.equal(w.posts.length, 0, 'nothing was posted');
});

// Issue 141. Bug: a main-red fix card has no issue (issue 0), so its declined lines, opened from its declined count,
// said "Showing the line of #0 only"; the note and the line's head show the card's name.
test('Declined: a main-red fix card\'s lines are shown by its name, never as "#0"', () => {
  const w = v2({ query: `${DECL}&declined=c9-mainred` });
  const data = full();
  data.panels.declined.data.lines = [line({ card: 'c9-mainred', issue: 0, name: 'Main is red (0123456789ab)', url: null })];
  deliver(w, data);
  const text = panel(w, 'declined').textContent;
  assert.match(text, /Showing the line of Main is red \(0123456789ab\) only/);
  assert.doesNotMatch(text, /#0\b/);
  assert.equal(rowOf(w, '[P1] a.txt:2 the old word again').querySelector('.issue').textContent, 'Main is red (0123456789ab)');
});

// Issue 457: "Dismiss all (n)" takes every line the panel counts, drawn or not. n open lines of one project, the
// newest first, the panel at its own size (it draws fewer).
const many = (n) => Array.from({ length: n }, (_, i) => line({ id: `d${i.toString(16).padStart(12, '0')}`, time: iso(T0 - (i + 1) * 60000), finding: `[P3] f${i}.txt:1 a nit`, round: null, findings: null }));
const every = (w) => panel(w, 'declined').querySelector('.panel-head button[data-act="dismiss-every"]');
const count = (w) => w.document.querySelector('#panel-declined .panel-count').textContent;

// Bug: the only bulk button dismissed the lines drawn (5 at Small), so a panel of 111 took one click a screenful.
test('Declined: "Dismiss all (n)" sends every open line, drawn or not, in one request, and the count drops to 0', async () => {
  const w = v2({ query: DECL });
  const data = full();
  data.panels.declined.data.lines = many(12);
  deliver(w, data);
  assert.ok(panel(w, 'declined').querySelectorAll('.rows > .row').length < 12, 'the panel draws fewer lines than it counts');
  assert.equal(count(w), '12');
  assert.equal(every(w).textContent, 'Dismiss all (12)');
  assert.ok(every(w).classList.contains('btn-warn'), 'coloured as a warning');
  every(w).click();
  await settle();
  assert.equal(w.posts.length, 0, 'the first click only asks');
  assert.equal(every(w).textContent, 'Click again to dismiss the 12 lines for good');
  every(w).click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'dismiss', args: many(12).map((x) => x.id), repo: 'sample' } }]);
  assert.equal(count(w), '0');
  assert.equal(every(w), null, 'nothing left to dismiss');
});

// The host takes at most 400 ids in one dismiss (dashboard_server.py control_ok). Bug: 401 lines in one request are
// refused whole, and none is dismissed.
test('Declined: "Dismiss all (n)" over 401 lines sends them 400 at most a request, each id once', async () => {
  const w = v2({ query: DECL });
  const data = full();
  data.panels.declined.data.lines = many(401);
  deliver(w, data);
  every(w).click(); every(w).click();
  await settle();
  const posts = w.posts.splice(0);
  assert.deepEqual(posts.map((p) => [p.body.repo, p.body.args.length]), [['sample', 400], ['sample', 1]]);
  assert.deepEqual(posts.flatMap((p) => p.body.args), many(401).map((x) => x.id), 'every line, each once');
  assert.equal(count(w), '0');
});

// Bug: a line that arrives between the two clicks is dismissed though the count the owner confirmed did not name it.
test('Declined: "Dismiss all (n)" never dismisses a line that arrived between its two clicks', async () => {
  const w = v2({ query: DECL });
  const data = full();
  data.panels.declined.data.lines = many(8);
  deliver(w, data);
  every(w).click();
  await settle();
  const more = full();
  more.panels.declined.data.lines = [line({ id: 'd00000000002a', finding: '[P2] new.txt:1 a new line', round: null, findings: null })].concat(many(8));
  next(w, more);
  assert.equal(every(w).textContent, 'Dismiss all (9)', 'disarmed, with the new count');
  every(w).click();
  await settle();
  assert.equal(w.posts.length, 0, 'the click after the change only asks again');
  assert.equal(count(w), '9', 'the new line is not dismissed');
});

// Bug: "Show 5 more" drew every shown row again, so an F-number explanation the owner had opened closed, and the rows
// were new nodes.
test('Declined: with 12 lines, Show 5 more keeps the first 5 rows as the same nodes, an open F1 open, and focuses the first new row', () => {
  const w = v2({ query: DECL });
  const data = full();
  data.panels.declined.data.lines = Array.from({ length: 12 }, (_, i) => line({ id: `d${i.toString(16).padStart(12, '0')}`, time: iso(T0 - (i + 1) * 60000), finding: `[P3] f${i}.txt:1 a nit` }));
  deliver(w, data);
  const p = panel(w, 'declined'), rows = () => Array.from(p.querySelectorAll('.rows > .row'));
  const before = rows();
  assert.equal(before.length, 5);
  // Bug it guards (#2986): the shared list's option to put its buttons above the rows (the Self-heals page's) must not
  // move them on any other list: Declined keeps Show 5 more and Show all, both shown, after its last row, no count line.
  const box = act(p, 'list-more').parentElement;
  assert.ok(before[4].compareDocumentPosition(box) & w.Node.DOCUMENT_POSITION_FOLLOWING, 'the buttons follow the last row');
  assert.deepEqual(Array.from(box.children, (x) => [x.textContent, x.hidden]), [['Show 5 more', false], ['Show all (12)', false]], 'the two buttons only, each shown, no count line');
  assert.equal(box.hidden, false);
  before[2].querySelector('button[data-act="finding"]').click();
  const said = before[2].querySelector('.finding-said');
  assert.equal(said.hidden, false, 'the F1 explanation is open');
  act(p, 'list-more').click();
  const after = rows();
  assert.equal(after.length, 10);
  assert.ok(before.every((r, i) => after[i] === r), 'the first 5 rows are the same nodes');
  assert.equal(said.hidden, false, 'the F1 explanation is still open');
  assert.equal(said.textContent, 'F1, review round 2: [P1] a.txt:2 reads the old word.');
  assert.equal(w.document.activeElement, after[5], 'the focus is on the first new row');
});

// Bug: the shared list's "Show all (58)" and the panel foot's own Show all were both drawn, and the foot counted the
// rows drawn ("6 of 10"), never the 58 lines.
test('Declined: with 58 lines it shows one Show all control, and the count says 58', () => {
  const w = v2({ query: DECL });
  const data = full();
  data.panels.declined.data.lines = many(58);
  deliver(w, data);
  const p = panel(w, 'declined');
  const showAlls = () => Array.from(p.querySelectorAll('button')).filter((b) => /^Show all/.test(b.textContent) && !b.closest('[hidden]'));
  assert.deepEqual(showAlls().map((b) => b.textContent), ['Show all (58)']);
  assert.equal(p.querySelector('.panel-rows').textContent, '5 of 58');
  act(p, 'list-more').click();
  assert.deepEqual(showAlls().map((b) => b.textContent), ['Show all (58)'], 'still one after Show 5 more');
  assert.equal(p.querySelector('.panel-rows').textContent, '10 of 58');
  assert.deepEqual(moreText(p), ['Show 5 more', 'Show all (58)']);
});

// The pool is indexed once a render (each project's lines by time, their paths parsed once); a reason's F-numbers and
// file links must read as they did when each row filtered the whole pool. Lines of two projects share a path, one line
// has no readable time and one is older than the others (no later finding can be the one it names). The expected
// values were drawn by the panel before the index. Bug caught: a row that names a finding of the other project, of a
// later time or of itself, or that loses one of its own project's.
test('Declined: with lines of two projects, each row\'s F-number and file links are those drawn before the pool index', () => {
  const A = 'https://github.com/example/sample-project', B = 'https://github.com/example/other-project';
  const F = [{ n: 1, finding: '[P1] a.txt:2 reads the old word. Proof: a.txt:2 still says it' }, { n: 2, finding: '[P2] lib/b.sh:9 drops the code. Proof: none' }];
  const mk = (i, repo, url, over) => line({ repo, repoUrl: url, id: `d0000000000${i.toString(16)}`, time: iso(T0 - (20 - i) * 60000), card: `c${i}-${60 + i}`, issue: 60 + i, url: `${P}/${60 + i}`,
    finding: `[P2] lib/b.sh:${i} finding ${i}. Proof: none`, why: 'F1 again', findings: F, ...over });
  const w = v2({ query: DECL });
  const data = full();
  data.panels.declined.data.lines = [
    mk(1, 'sample', A, { finding: '[P1] lib/b.sh:9 first at nine. Proof: x' }),
    mk(2, 'other', B, { finding: '[P1] lib/b.sh:9 other project at nine. Proof: x' }),
    mk(3, 'sample', A, { finding: '[P2] lib/b.sh:9 second at nine. Proof: x' }),
    mk(4, 'sample', A, { why: 'repeats the declined finding at `lib/b.sh:9`; F2 said it' }),
    mk(5, 'other', B, { why: 'see `lib/b.sh:9` and F1, and `a.txt:2`', time: 'not a time' }),
    mk(6, 'other', B, { why: 'see lib/b.sh:9 and F3' }),
    mk(7, 'sample', A, { why: 'see `a.txt:2` and `lib/b.sh:9`; F1', by: 'code' }),
    mk(8, 'sample', A, { why: 'later one at `lib/b.sh:9`', time: iso(T0 - 25 * 60000) }),
  ].reverse();
  data.panels.declined.data.rest = [];
  deliver(w, data);
  act(panel(w, 'declined'), 'list-all').click();
  const drawn = Array.from(panel(w, 'declined').querySelectorAll('.rows > .row'), (r) => [r.querySelector('.title').textContent,
    Array.from(r.querySelectorAll('a, .finding-ref'), (a) => [a.textContent, a.getAttribute('href'), a.title || null])]);
  assert.deepEqual(drawn, [
    ['[P2] lib/b.sh:8 finding 8. Proof: none', [
      ['#68', `${P}/68`, null],
      ['lib/b.sh:8', `${A}/blob/HEAD/lib/b.sh#L8`, null],
      ['lib/b.sh:9', `${A}/blob/HEAD/lib/b.sh#L9`, 'F2, review round 2: [P2] lib/b.sh:9 drops the code.'],
    ]],
    ['[P2] lib/b.sh:7 finding 7. Proof: none', [
      ['#67', `${P}/67`, null],
      ['lib/b.sh:7', `${A}/blob/HEAD/lib/b.sh#L7`, null],
      ['lib/b.sh:9', `${A}/blob/HEAD/lib/b.sh#L9`, '2 findings start at lib/b.sh:9: Declined on #63: [P2] lib/b.sh:9 second at nine. Declined on #61: [P1] lib/b.sh:9 first at nine.'],
    ]],
    ['[P2] lib/b.sh:6 finding 6. Proof: none', [
      ['#66', `${P}/66`, null],
      ['lib/b.sh:6', `${B}/blob/HEAD/lib/b.sh#L6`, null],
      ['lib/b.sh:9', `${B}/blob/HEAD/lib/b.sh#L9`, '2 findings start at lib/b.sh:9: F2, review round 2: [P2] lib/b.sh:9 drops the code. Declined on #62: [P1] lib/b.sh:9 other project at nine.'],
      ['F3', null, 'finding not found'],
    ]],
    ['[P2] lib/b.sh:5 finding 5. Proof: none', [
      ['#65', `${P}/65`, null],
      ['lib/b.sh:5', `${B}/blob/HEAD/lib/b.sh#L5`, null],
      ['lib/b.sh:9', `${B}/blob/HEAD/lib/b.sh#L9`, 'F2, review round 2: [P2] lib/b.sh:9 drops the code.'],
      ['F1', null, 'F1, review round 2: [P1] a.txt:2 reads the old word.'],
    ]],
    ['[P2] lib/b.sh:4 finding 4. Proof: none', [
      ['#64', `${P}/64`, null],
      ['lib/b.sh:4', `${A}/blob/HEAD/lib/b.sh#L4`, null],
      ['lib/b.sh:9', `${A}/blob/HEAD/lib/b.sh#L9`, '3 findings start at lib/b.sh:9: F2, review round 2: [P2] lib/b.sh:9 drops the code. Declined on #63: [P2] lib/b.sh:9 second at nine. Declined on #61: [P1] lib/b.sh:9 first at nine.'],
      ['F2', null, 'F2, review round 2: [P2] lib/b.sh:9 drops the code.'],
    ]],
    ['[P2] lib/b.sh:9 second at nine. Proof: x', [
      ['#63', `${P}/63`, null],
      ['lib/b.sh:9', `${A}/blob/HEAD/lib/b.sh#L9`, null],
      ['F1', null, 'F1, review round 2: [P1] a.txt:2 reads the old word.'],
    ]],
    ['[P1] lib/b.sh:9 other project at nine. Proof: x', [
      ['#62', `${P}/62`, null],
      ['lib/b.sh:9', `${B}/blob/HEAD/lib/b.sh#L9`, null],
      ['F1', null, 'F1, review round 2: [P1] a.txt:2 reads the old word.'],
    ]],
    ['[P1] lib/b.sh:9 first at nine. Proof: x', [
      ['#61', `${P}/61`, null],
      ['lib/b.sh:9', `${A}/blob/HEAD/lib/b.sh#L9`, null],
      ['F1', null, 'F1, review round 2: [P1] a.txt:2 reads the old word.'],
    ]],
  ]);
});

// The panel's views (panels/declined.js): the panel's open lines, every line, one card's lines; the buttons between
// them and what "Dismiss all shown (n)" takes in each. Two open lines (the collector's lines) and, in the rest, one
// dismissed and one 8 days old, never built or dismissed.
function views() {
  const d = full(), x = d.panels.declined.data;
  const at = (id, days, card, over = {}) => ({ repo: 'sample', id, time: iso(T0 - days * 86400000 - 60000), card, issue: 4, url: `${P}/4`,
    finding: `[P3] ${id}.txt:1 a word`, by: 'judge', why: 'taste', built: null, dismissed: null, ...over });
  x.lines = [at('d0000000000a1', 0, 'c2-4'), at('d0000000000a2', 1, 'c3-5')];
  x.rest = [at('d0000000000b1', 2, 'c2-4', { dismissed: { time: iso(T0 - 3600000), by: 'Board user owner' } }), at('d0000000000b2', 8, 'c2-4')];
  return d;
}
const button = (w, a) => panel(w, 'declined').querySelector(`button[data-act="${a}"]`);

// Bug it catches: the buttons between the views kept old words ("Show the panel's lines", "Show every line" with no
// count, "Back to the list"), not the names the mockup gives them: "Open ≤7d (n)", "Show every line (n)", "Show all cards".
test('Declined: the views are named Open ≤7d (n), Show every line (n) and Show all cards', () => {
  const w = v2({ query: `${DECL}&declined=c2-4` });
  deliver(w, views());
  assert.equal(button(w, 'declined-all').textContent, 'Show every line (4)', 'one card\'s view: 2 lines + 2 in the rest');
  assert.equal(button(w, 'declined-list').textContent, 'Show all cards');
  button(w, 'declined-list').click();
  assert.equal(button(w, 'declined-all').textContent, 'Show every line (4)', 'the panel\'s view');
  assert.equal(button(w, 'declined-list'), null, 'the panel\'s view shows every card already');
  button(w, 'declined-all').click();
  assert.equal(button(w, 'declined-panel').textContent, 'Open ≤7d (2)', 'every line\'s view: the 2 open lines');
});

// Bug it catches: in Show every line, "Dismiss all shown" counted and sent a line more than 7 days old (Expired), which
// is not open: it is to send only the open lines shown.
test('Declined: Dismiss all shown in Show every line sends the open lines shown, not one more than 7 days old', async () => {
  const w = v2({ query: `${DECL}&declined=all` });
  deliver(w, views());
  assert.equal(button(w, 'dismiss-all').textContent, 'Dismiss all shown (2)', '2 open, 1 dismissed, 1 expired');
  button(w, 'dismiss-all').click();
  button(w, 'dismiss-all').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'dismiss', args: ['d0000000000a1', 'd0000000000a2'], repo: 'sample' } }]);
});

// Bug it catches: a line was old only once a snapshot put it in the rest, so a line in the snapshot's lines that turned
// 7 days old before the next snapshot stayed open: Dismiss all shown still sent it, and Open ≤7d still counted it.
test('Declined: a line that turns 7 days old after the snapshot leaves Dismiss all shown and Open ≤7d', async () => {
  const w = v2({ query: `${DECL}&declined=all` });
  const d = views();
  d.panels.declined.data.lines[1].time = iso(T0 - 7 * 86400000 + 30000); // 30 s before it turns 7 days old
  deliver(w, d);
  assert.equal(button(w, 'dismiss-all').textContent, 'Dismiss all shown (2)', 'both lines open at the snapshot');
  tick(w, 60000); // the clock goes past its 7 days; no new snapshot
  assert.equal(button(w, 'dismiss-all').textContent, 'Dismiss all shown (1)', 'the expired line is no longer open');
  assert.equal(button(w, 'declined-panel').textContent, 'Open ≤7d (1)', 'the expired line is not counted');
  button(w, 'dismiss-all').click();
  button(w, 'dismiss-all').click();
  await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'control', body: { action: 'dismiss', args: ['d0000000000a1'], repo: 'sample' } }]);
});

// The self-heals lists (issue 1694): the part holds each project's self-heals, docs and dropped lists for the
// Self-heals page, and the panel draws none of them.
const entry = (over) => ({ repo: 'sample', repoUrl: REPO, id: 'h00000000000a', time: iso(T0 - 600000), card: 'c3-63', issue: 63, url: `${P}/63`, area: 'area:engine',
  finding: '[P2] lib/a.sh:3 the poll waits one turn more. Proof: lib/a.sh:3', why: 'a slower turn, no wrong result', effect: 'self-heals', ...over });
const heals = () => [{ repo: 'sample', repoUrl: REPO, sorted: { time: iso(T0 - 3600000), ended: iso(T0 - 3500000), items: 3, moved: 2 },
  areas: [{ area: 'area:engine', count: 1 }], entries: [entry()],
  docs: { areas: [{ area: 'area:board', count: 1 }], entries: [entry({ id: 'd00000000000a', area: 'area:board', effect: 'docs drift', finding: '[P3] docs/board.md:9 omits the tab' })] },
  dropped: [entry({ id: 'h0000000000dd', finding: '[P2] lib/c.sh:9 an old wait', dropped: { time: iso(T0 - 86400000), why: 'expired' }, left: iso(T0 - 86400000) })] }];

// Bugs it catches: the panel opened with the Self-heals list, the Docs list and "Expired from the list" (each entry as
// its raw text, with batch buttons) above its first declined finding, though the Self-heals page shows them; a project
// with self-heals entries and no declined line showed the panel as ready, with no declined finding in it. It also
// catches a removal that took the lists or the sort line off the Self-heals page too.
test('Declined: with self-heals, docs and dropped entries, the panel draws its declined findings and none of those lists; the Self-heals page draws them', () => {
  const w = v2({ query: DECL });
  const data = full();
  data.panels.declined.data.heals = heals();
  deliver(w, data);
  const el = panel(w, 'declined');
  assert.equal(el.querySelectorAll('.rows > .row').length, 1, 'the declined line is drawn');
  assert.match(el.querySelector('.rows > .row').textContent, /no mark here/);
  const said = el.textContent;
  for (const s of ['Self-heals list', 'Docs list', 'Expired from the list', 'the poll waits one turn more', 'omits the tab', 'an old wait', 'The sort of the queued follow-ups'])
    assert.equal(said.includes(s), false, `the panel shows "${s}"`);
  assert.equal(el.querySelector('[data-act="heals-batch"], [data-act="heals-docs"], [data-part="heals"], [data-part="docs"], .heals-dropped'), null, 'no list, heading or batch button of the self-heals');
  // The same sample on the Self-heals page: the lists the panel no longer draws are still drawn there, with the sort line.
  const t = v2({ tab: 'selfheals' });
  deliver(t, data);
  const tab = panel(t, 'selfheals'), all = (sel) => Array.from(tab.querySelectorAll(sel));
  assert.equal(tab.dataset.state, 'ready');
  assert.equal(tab.querySelector('.sh-tile[data-tile="on"] .sh-tile-n').textContent, '1', 'the tile of the entries on the list');
  assert.deepEqual(all('.sh-area').map((c) => c.dataset.area), ['area:engine'], 'the area cards');
  assert.deepEqual(all('.sh-entries .sh-row').map((r) => r.dataset.key), ['sample:h00000000000a'], 'the entries');
  assert.match(tab.querySelector('.sh-docs').textContent, /omits the tab/, 'the Docs list');
  assert.match(tab.querySelector('.sh-sorted').textContent, /^The sort of the queued follow-ups ran .+ ago, and moved 2 of 3 to the lists\.$/, 'the sort line');
  // The dropped entry h0000000000dd is still drawn on the page: Dropped entries counts it and opens it, expired.
  const drop = tab.querySelector('.sh-dropped-link');
  assert.equal(drop && drop.textContent, 'Dropped entries (1) ›', 'the Dropped entries button');
  drop.click();
  assert.deepEqual(all('.sh-dropped li').map((li) => [li.querySelector('.sh-row-title').textContent, li.querySelector('.sh-gone-why').textContent]),
    [['an old wait', 'expired']], 'the dropped entry h0000000000dd, opened from Dropped entries');
  data.panels.declined.data.lines = [];
  data.panels.declined.data.rest = [];
  next(w, data);
  assert.equal(panel(w, 'declined').dataset.state, 'empty', 'with no declined line the panel is empty, self-heals or not');
});
