// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's shared rich text formatters (issue 2777: parts/app-format.js, added to window.DASH_APP.text) on
// the page, in jsdom: the terminal box (termBox), ctx.md's code block (codeBox), the side-by-side and unified diffs,
// a finding's title and card, and the card's "Reviewed lines" fold. Each case boots one page. Shared setup:
// dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, cases, css, deliver, full, panel, settle } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const REPO = 'https://github.com/example/repo';
// Text that, set as HTML, would make elements and run script.
const XSS = '<img src=x onerror="window.pwned=1"><script>window.pwned=2</script>';
// The mockup's sample failure text (M2229) that holds a tag: shown as typed, never as a button.
const M2229 = 'AssertionError: expected <body> to equal <button data-cmd="last">';
const page = () => boot({ list: [] });
// What the page's CSP refuses or what runs text as script: an inline style attribute, an on* handler, and an inline
// <style> element (style-src 'self' refuses it even with no attribute).
const badAttrs = (el) => [el, ...el.querySelectorAll('*')].flatMap((n) => [...(n.localName === 'style' ? ['<style>'] : []), ...Array.from(n.attributes, (a) => a.name)])
  .filter((a) => a === '<style>' || a === 'style' || a.startsWith('on'));
const copies = (w) => {
  const got = [];
  Object.defineProperty(w.navigator, 'clipboard', { configurable: true, value: { writeText: (t) => { got.push(t); return Promise.resolve(); } } });
  return got;
};

// Bug it catches: a formatter that set HTML from its text (innerHTML, as the mockup's string templates do) would make
// an <img> and a <script> of a finding, an output line or a diff, and one that set an inline style would be refused by
// the page's CSP (style-src 'self'). Each formatter's text must show as typed, in text nodes, with no style attribute.
test('Formatters: text with markup shows as typed, with no element made of it and no inline style or handler', () => {
  const w = page(), T = w.DASH_APP.text;
  const built = {
    termBox: T.termBox(`ok\n${XSS}\n${M2229}`),
    codeBox: T.codeBox(XSS, 'html'),
    sideDiff: T.sideDiff('At your yes', XSS, 'Now', `${XSS}\n${M2229}`),
    unifiedDiff: T.unifiedDiff(`@@ -1 +1 @@\n-${XSS}\n+${M2229}`),
    titleEl: T.titleEl(`[P1] lib/a.sh:3 ${XSS}`, REPO, new Set()),
    findingCard: T.findingCard(`[P2] lib/a.sh:3 ${XSS}. Proof: ${M2229}`, REPO, new Set(), 'ct'),
  };
  for (const [name, el] of Object.entries(built)) {
    assert.equal(el.querySelector('img, script, button[data-cmd], body'), null, `${name} made no element of its text: ${el.innerHTML}`);
    assert.ok(el.textContent.includes('<img src=x onerror="window.pwned=1">'), `${name} shows the markup as typed: ${el.textContent}`);
    assert.deepEqual(badAttrs(el), [], `${name} sets no inline style and no handler: ${el.outerHTML}`);
  }
  assert.equal(w.pwned, undefined, 'no script ran');
});

// Bugs it catches: the terminal box showed the build machine's path to the card's folder, a line said 40 times as 40
// rows, no count of the failures on top (they were lost in the output), an AssertionError line (M2229) left out of that
// count and drawn as no failure, no line numbers, tags as bracketed text, and a Wrap that a redraw (the Board draws each
// few seconds) undid. Copy gives the text as it came (the mockup's raw text): its paths and each repeat kept.
test('termBox: card path cut to ., repeats as ×N, failures counted on top, numbered rows, tag chips, Wrap kept over a redraw, Copy', async () => {
  const w = page(), T = w.DASH_APP.text, got = copies(w), card = 'c20261204T000000-sample-7';
  const fails = Array.from({ length: 6 }, (_, i) => `FAIL test ${i + 1}`);
  const text = [`$ cd /home/dev/wt/${card}/src`, ...Array(3).fill('retry: waiting'), 'ok 1 [likely] passed', '[E3] kept [uncertain]', M2229, ...fails, ''].join('\n');
  const box = T.termBox(text, { title: 'Test output', card });
  const rows = Array.from(box.querySelectorAll('.term-body > .t-line'));
  assert.deepEqual(rows.map((r) => r.querySelector('.t-ln').textContent), Array.from({ length: 11 }, (_, i) => String(i + 1)), 'one numbered row a folded line');
  assert.equal(rows[0].querySelector('.t-txt').textContent, '$ cd ./src', "the card's folder is cut to .");
  assert.equal(rows[1].querySelector('.t-txt').textContent, 'retry: waiting ×3', 'three equal lines are one row with ×3');
  assert.deepEqual([2, 3].flatMap((i) => Array.from(rows[i].querySelectorAll('.chip[data-tag]'), (c) => c.dataset.tag)),
    ['likely', 'E3', 'uncertain'], `[likely], [E3] and [uncertain] are chips: ${rows[2].innerHTML} ${rows[3].innerHTML}`);
  assert.equal(rows[4].querySelector('.t-txt').textContent, M2229, 'the tag in the text is shown as typed');
  assert.deepEqual(rows.map((r) => r.className.replace('t-line', '').trim()), ['dim', 'warn', 'ok', '', 'err', 'err', 'err', 'err', 'err', 'err', 'err'], 'each row has its tone, the AssertionError a failure');
  assert.equal(box.querySelector('.term-meta').textContent, '11 lines (13 raw)', 'the head counts the rows and the raw lines');
  assert.equal(box.querySelector('.term-fails-head').textContent, '7 failures', 'the failure lines, the AssertionError one too, are counted on top');
  assert.deepEqual(Array.from(box.querySelectorAll('.term-fails-list li'), (l) => l.textContent), [M2229, ...fails.slice(0, 4), '+2 more failures'], 'the first 5, then the rest counted');
  const wrap = box.querySelector('button.term-wrap'), body = box.querySelector('.term-body');
  assert.deepEqual([wrap.textContent, body.classList.contains('wrap')], ['Wrap', false], 'long lines scroll at first');
  wrap.click();
  assert.deepEqual([wrap.textContent, wrap.getAttribute('aria-pressed'), body.classList.contains('wrap')], ['No wrap', 'true', true], 'Wrap wraps the lines');
  // The redraw: a new box for the same output, drawn over the one the reader set to Wrap.
  const again = T.termBox(text, { title: 'Test output', card, was: box });
  assert.deepEqual([again.querySelector('button.term-wrap').textContent, again.querySelector('.term-body').classList.contains('wrap')], ['No wrap', true], 'a redraw keeps Wrap');
  assert.equal(T.termBox(text, { card }).querySelector('.term-body').classList.contains('wrap'), false, 'a box drawn with no box before it does not wrap');
  box.querySelector('button.output-copy').click();
  await settle();
  assert.equal(got.length, 1, 'Copy puts the text on the clipboard once');
  assert.equal(got[0], text, 'Copy gives the text as it came: the full path and the three equal lines');
  // Odd data: no text is one empty row and no failure list; one line is "1 line".
  const none = T.termBox('');
  assert.deepEqual([none.querySelectorAll('.t-line').length, none.querySelector('.term-fails'), none.querySelector('.term-meta').textContent], [1, null, '1 line']);
});

// Bug it catches: ctx.md drew a ``` block as a bare <pre>: no line numbers, no Wrap and no Copy, or a Copy that did
// nothing or copied the line numbers with the code. The numbers are each line's data-n (CSS draws them), so the code
// element's own text, a selection of it and Copy stay the code alone.
test('ctx.md: a ``` block in Landed today\'s Card text is a numbered code box with its language, Wrap and Copy', async () => {
  const w = boot({ tab: 'overview', open: ['landed'] }), data = full(), got = copies(w);
  // A landed card with no GitHub issue: Landed today draws its body as Card text (ctx.md).
  data.panels.landed.data.cards.unshift({ repo: 'sample', card: 'c20261109T100000-sample-0', issue: 0, title: 'A card with no issue', url: null, step: 'landed',
    time: data.panels.landed.data.cards[0].time, tookSec: 600, usd: 1, reviews: 1, followups: [], sha: 'abd', pushed: true,
    body: ['Run it:', '```sh', 'make <all>', '  run --now', '```'].join('\n'), filed: null, filedUrl: null });
  deliver(w, data);
  const box = panel(w, 'landed').querySelector('.tests-md .code-box');
  assert.ok(box, `the block is a code box: ${panel(w, 'landed').querySelector('.tests-md')?.innerHTML}`);
  assert.equal(box.querySelector('pre code').textContent, 'make <all>\n  run --now', 'the code is kept as typed, its marks escaped');
  assert.deepEqual(Array.from(box.querySelectorAll('.code-line'), (l) => [l.dataset.n, l.textContent]), [['1', 'make <all>'], ['2', '  run --now']]);
  assert.deepEqual([box.querySelector('.term-title').textContent, box.querySelector('.term-meta').textContent], ['sh', '2 lines']);
  box.querySelector('button.term-wrap').click();
  assert.ok(box.querySelector('pre.code-lines').classList.contains('wrap'), 'Wrap wraps the code');
  box.querySelector('button.output-copy').click();
  await settle();
  assert.deepEqual(got, ['make <all>\n  run --now'], 'Copy puts the code alone on the clipboard, no line number');
});

// Bug it catches: ctx.md's inline text drew "[likely]", "[uncertain]" and a line's leading "[E3]" as bracketed text, not
// as the chips the Board's shared tag parts (tagged) draw elsewhere. A quoted "[E3]" inside a sentence stays text.
test('ctx.md: [likely], [uncertain] and a leading [E3] in Landed today\'s Card text are chips', () => {
  const w = boot({ tab: 'overview', open: ['landed'] }), data = full();
  data.panels.landed.data.cards.unshift({ repo: 'sample', card: 'c20261109T100000-sample-0', issue: 0, title: 'A card with no issue', url: null, step: 'landed',
    time: data.panels.landed.data.cards[0].time, tookSec: 600, usd: 1, reviews: 1, followups: [], sha: 'abd', pushed: true,
    body: ['The result is [likely].', '', '- [E3] a mark, **[Uncertain] in bold**', '', 'A quoted [E3] stays text.'].join('\n'), filed: null, filedUrl: null });
  deliver(w, data);
  const md = panel(w, 'landed').querySelector('.tests-md');
  assert.ok(md, 'the card text is drawn by ctx.md');
  assert.deepEqual(Array.from(md.querySelectorAll('.chip'), (c) => [c.dataset.tag, c.textContent, c.parentElement.tagName]),
    [['likely', 'Likely', 'P'], ['E3', 'E3', 'LI'], ['Uncertain', 'Uncertain', 'STRONG']], `each tag is a chip: ${md.innerHTML}`);
  assert.deepEqual(Array.from(md.children, (x) => x.textContent), ['The result is Likely.', 'E3 a mark, Uncertain in bold', 'A quoted [E3] stays text.'],
    'the words around each chip are kept; a quoted [E3] inside a sentence stays text');
});

// Bugs it catches: the side-by-side diff put each text in its pane whole, so a line put in on one side moved every line
// under it down one row, and the lines that were the same no longer faced each other; and with each side its own
// pane, a line that wrapped on one side pushed that side's later rows lower than the other's.
test('sideDiff: same lines face each other, a changed line faces its change, a line on one side faces an empty row', () => {
  const w = page(), T = w.DASH_APP.text;
  const split = T.sideDiff('At your yes', 'a\nb\nc\nd', 'Now', 'a\nB\nc\nx\nd');
  // jsdom has no layout: what keeps a wrapped row's partner on its height is that each row's two cells are one grid
  // row of the split, cells of one grid (left, right, left, right…), never rows of two boxes laid out apart.
  const cells = Array.from(split.children).slice(2);
  assert.deepEqual(Array.from(split.children).slice(0, 2).map((x) => x.className), ['diff-pane-head', 'diff-pane-head'], 'the two heads lead the grid');
  assert.deepEqual(cells.map((x) => x.dataset.side), Array.from({ length: 10 }, (_, i) => (i % 2 ? 'right' : 'left')), 'each row is its left cell then its right cell');
  const side = (s) => cells.filter((x) => x.dataset.side === s).map((x) => [x.className, x.querySelector('.d-n').textContent, x.querySelector('.d-txt').textContent]);
  assert.deepEqual(side('left'), [['d-row d-ctx', '1', 'a'], ['d-row d-del', '2', 'b'], ['d-row d-ctx', '3', 'c'], ['d-row d-gap', '', ''], ['d-row d-ctx', '4', 'd']]);
  assert.deepEqual(side('right'), [['d-row d-ctx', '1', 'a'], ['d-row d-add', '2', 'B'], ['d-row d-ctx', '3', 'c'], ['d-row d-add', '4', 'x'], ['d-row d-ctx', '5', 'd']]);
  assert.deepEqual(Array.from(split.querySelectorAll('.diff-pane-title'), (x) => x.textContent), ['At your yes', 'Now']);
  // A source check, as jsdom has no layout: the grid has two columns, and at 720 px or less (the mockup's phone
  // width) one, with the right head and the right cells ordered after every left one, so the two panes stack whole.
  // Bug it catches: the stacked rule was removed and a phone got two cramped half-width panes.
  assert.match(css, /\.diff-split \{ display: grid; grid-template-columns: minmax\(0, 1fr\) minmax\(0, 1fr\);/, 'the split is a two-column grid');
  // The sheet has more than one 720 px block (the Rules lanes' comes first): the one that names the split.
  const phone = Array.from(css.matchAll(/@media \(max-width: 720px\) \{([^@]*?)\n\}/g), (m) => m[1]).find((b) => b.includes('.diff-split')) ?? '';
  assert.match(phone, /\.diff-split \{ grid-template-columns: minmax\(0, 1fr\); \}/, `at 720 px or less the split is one column: ${phone}`);
  assert.match(phone, /\.diff-split > \.diff-pane-head \+ \.diff-pane-head, \.diff-split > \.d-row\[data-side="right"\] \{ order: 1;/, 'the right pane goes after the left one');
  // Odd data: two empty texts are one empty row each; a side with no lines left faces the other's rows.
  assert.deepEqual(Array.from(T.alignLines([''], ['']), (x) => x.kind), ['same']);
  assert.deepEqual(Array.from(T.alignLines(['a'], ['a', 'b', 'c']), (x) => [x.kind, x.left && x.left.n, x.right && x.right.n]), [['same', 1, 1], ['add', null, 2], ['add', null, 3]]);
  // The limit: over a million cells, the lines are put side by side line for line (no match), each line once.
  const big = Array.from({ length: 1001 }, (_, i) => `l${i}`), rows = T.alignLines(big, ['new', ...big]);
  assert.equal(rows.length, 1002, 'each line of the longer side has a row');
  assert.deepEqual([rows[0].kind, rows[1001].kind, rows[1001].left], ['change', 'add', null], 'line for line, past the limit');
  assert.equal(T.alignLines(big.slice(0, 999), ['new', ...big.slice(0, 999)])[0].kind, 'add', 'under the limit, the lines are matched');
  // The unified diff: a hunk, a line put in and one taken out, each its own row; the file lines are context.
  const u = T.unifiedDiff('--- a/x.sh\n+++ b/x.sh\n@@ -1 +1 @@\n-old\n+new\n same');
  assert.deepEqual(Array.from(u.querySelectorAll('.diff-pane-body > .d-row'), (x) => x.className.replace('d-row ', '')), ['d-ctx', 'd-ctx', 'd-hunk', 'd-del', 'd-add', 'd-ctx']);
});

// Bugs it catches: a finding card lost its level, its [E1] chip, its link to the line, its bold claim or its Proof
// label; its "Reviewed lines" fold read the lines before it was opened, or showed them with no side label, or showed a
// later review's lines of the same place.
test('findingCard: level, ID chip, place link, claim, Proof, and a Reviewed lines fold read when opened, each excerpt under its side label', async () => {
  const w = page(), T = w.DASH_APP.text, T1 = '2026-01-01T00:01:00Z';
  w.excerptsReply = { ok: true, json: () => Promise.resolve({ excerpts: [
    { review: T1, at: 'lib/a.sh:2-3', side: 'new', from: 2, lines: ['two', M2229] },
    { review: T1, at: './lib/a.sh:2–3', side: 'old', from: 2, lines: [XSS] },
    { review: T1, at: 'lib/a.sh:2-3', side: 'fix', from: 7, lines: ['fixed away'] },
    { review: '2026-01-01T00:02:00Z', at: 'lib/a.sh:2-3', side: 'new', from: 2, lines: ['a later review'] }] }) };
  const card = T.findingCard('[P1] [E1] lib/a.sh:2–3 The lock leaks. It is never freed. Proof: `free()` is not called.', REPO, new Set(), 'ct', T.reviewedLines('sample', 'c5-7', T1));
  assert.equal(card.className, 'finding-card');
  assert.equal(card.querySelector('.ct-level').dataset.level, 'P1');
  assert.deepEqual(Array.from(card.querySelectorAll('.ct-ids .chip'), (c) => c.textContent), ['E1']);
  assert.equal(card.querySelector('.ct-head a.ct-at').href, `${REPO}/blob/HEAD/lib/a.sh#L2-L3`, 'the place links to its lines');
  assert.equal(card.querySelector('strong.finding-claim').textContent, 'The lock leaks. ');
  assert.equal(card.querySelector('.finding-sub.proof .finding-label').textContent, 'Proof: ');
  assert.equal(card.querySelector('.finding-sub.proof code').textContent, 'free()', 'a code span in the proof is code, its backticks gone');
  assert.equal(w.excerptsAsks, undefined, 'nothing is read before the fold is opened');
  const fold = card.querySelector('details.finding-lines');
  const opened = new Promise((r) => fold.addEventListener('toggle', r, { once: true }));
  fold.open = true;
  await opened;
  await settle();
  assert.deepEqual(w.excerptsAsks, ['excerpts?repo=sample&card=c5-7']);
  assert.deepEqual(Array.from(fold.querySelectorAll('.finding-lines-note'), (x) => x.textContent),
    ["The change's side", "Main's side: lines the change deleted", 'Before the fix: lines the fix deleted'], 'each excerpt has its side label, the later review left out');
  assert.deepEqual(Array.from(fold.querySelectorAll('code.finding-lines-text'), (x) => x.textContent), [`2 two\n3 ${M2229}`, `2 ${XSS}`, '7 fixed away'], 'each line with its number, its markup as typed');
  // The fetched lines are text: the mockup's tag-bearing text (M2229) and markup make no element and run no script.
  assert.equal(fold.querySelector('img, script, button[data-cmd], body'), null, `no element made of a fetched line: ${fold.innerHTML}`);
  assert.equal(w.pwned, undefined, 'no script ran');
  // A title of a finding: the same parts in one line; a title of another shape is its text.
  const title = T.titleEl('[P2] [E4] lib/b.sh:9 Slow loop.', REPO, new Set());
  assert.deepEqual(Array.from(title.querySelectorAll('.chip'), (c) => c.textContent), ['P2', 'E4']);
  assert.equal(title.querySelector('a code.title-at').textContent, 'lib/b.sh:9');
  assert.equal(T.titleEl('Not a finding', REPO, new Set()).textContent, 'Not a finding');
});

// Bug it catches: the Declined panel drew its findings through findingCard with no "Reviewed lines" fold, so a declined
// finding never showed the lines its review read. A judge's line names its review (review: that review's time, which
// the snapshot adds); a line with none (the owner's, code's) gets no fold.
test('Declined: a judge-declined finding has a Reviewed lines fold of its own review; a line with no review has none', async () => {
  const w = boot({ open: ['declined'] }), data = full(), T1 = '2026-01-01T00:01:00Z';
  const base = { repo: 'sample', repoUrl: REPO, time: data.panels.declined.data.lines[0].time, issue: 7, url: null, built: null, dismissed: null, why: 'not this change' };
  data.panels.declined.data.lines = [
    { ...base, id: 'd00000000000a', card: 'c5-7', finding: '[P1] lib/a.sh:2 The lock leaks.', by: 'judge', round: 1, findings: [], review: T1 },
    { ...base, id: 'd00000000000b', card: 'c5-7', finding: '[P2] lib/b.sh:4 A slow loop.', by: 'owner' },
  ];
  w.excerptsReply = { ok: true, json: () => Promise.resolve({ excerpts: [
    { review: T1, at: 'lib/a.sh:2', side: 'new', from: 2, lines: [M2229] },
    { review: '2026-01-01T00:02:00Z', at: 'lib/a.sh:2', side: 'new', from: 2, lines: ['a later review'] }] }) };
  deliver(w, data);
  const cards = Array.from(panel(w, 'declined').querySelectorAll('.declined-finding'));
  assert.equal(cards.length, 2, `both lines are drawn: ${panel(w, 'declined').innerHTML}`);
  assert.equal(cards[1].querySelector('details.finding-lines'), null, "the owner's line has no review, so no fold");
  const fold = cards[0].querySelector('details.finding-lines');
  assert.ok(fold, `the judge's line has a Reviewed lines fold: ${cards[0].innerHTML}`);
  const opened = new Promise((r) => fold.addEventListener('toggle', r, { once: true }));
  fold.open = true;
  await opened;
  await settle();
  assert.deepEqual(w.excerptsAsks, ['excerpts?repo=sample&card=c5-7'], "the fold reads the line's card");
  assert.deepEqual(Array.from(fold.querySelectorAll('code.finding-lines-text'), (x) => x.textContent), [`2 ${M2229}`], "its own review's lines, the later review's left out");
});
