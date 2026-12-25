// SPDX-License-Identifier: Apache-2.0
// Plan's Markdown part (parts/plan-md.js, window.PLAN_MD), drawn with an element maker of plain objects. Its inline
// pattern is built from the shared text part's code span pattern; these answers hold no code span, so a pattern that
// never matches stands in for it. Keep both capture groups so bold text starts at group 3.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const mdCtx = { window: { DASH_APP: { text: { CODE: /(?!)()()/, unpad: (c) => c } } } };
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-md.js', import.meta.url), 'utf8'), mdCtx);
const mdH = (tag, cls, text) => {
  const kids = text == null ? [] : [String(text)];
  return { tag, cls: cls || null, kids, append: (...xs) => { kids.push(...xs); } };
};
const mdText = (n) => (typeof n === 'string' ? n : n.kids.map(mdText).join(''));
const mdTags = (n) => (typeof n === 'string' ? [] : [n.cls === 'board-from' ? `${n.tag}.board-from` : n.tag, ...n.kids.flatMap(mdTags)]);
const live = (s) => mdCtx.window.PLAN_MD.el(mdH, s, null, true);

// Bug it catches: the live check of an open block read fences at any indent, where the drawing reads them only at an
// indent of 0 to 3: a closer indented 4 spaces ended the block early and showed half of it as code, and a line
// indented 4 spaces that starts with backticks hid the text after it. And the check cut the answer at the open block
// before the length limit was read, so an answer over the limit was drawn as Markdown.
test('PLAN_MD.el live: an open block is read as the drawing reads fences, and the length limit holds', () => {
  const open = live('# Run\n```\npwd\n    ```');
  assert.deepEqual(mdTags(open), ['div', 'h2', 'p.board-from'], 'a closer indented 4 spaces does not close the block');
  assert.equal(mdText(open), 'Runwriting a block');
  const shut = live('# Run\n```\npwd\n    ```\n```\n\n    ```not a fence\nafter');
  assert.deepEqual(mdTags(shut), ['div', 'h2', 'pre', 'code', 'p'], 'an indented line is no opener');
  assert.match(mdText(shut), /after$/);
  const long = live(`# Run\n\`\`\`\n${'x'.repeat(200001)}`);
  assert.deepEqual(mdTags(long), ['div'], 'over the limit the whole answer is plain text');
  assert.match(mdText(long), /^# Run\n```\nx/);
});

// Bug it catches: an open fence inside a list item while streaming placed "writing a block" after the whole list
// instead of inside the item that holds the fence.
test('PLAN_MD.el live: an open fence inside a list item keeps its placeholder inside that item', () => {
  const item = live('- Run\n  ```sh\n  pwd');
  assert.deepEqual(item.kids.map((k) => k.tag), ['ul'], 'the placeholder is not appended after the list');
  const li = item.kids[0].kids[0];
  assert.deepEqual(li.kids.map((k) => (typeof k === 'string' ? k : `${k.tag}.${k.cls}`)), ['Run', 'p.board-from']);
  assert.equal(mdText(li), 'Runwriting a block');
  const firstLine = live('- ```sh\n  pwd');
  assert.deepEqual(firstLine.kids.map((k) => k.tag), ['ul'], 'a first-line bullet fence stays inside its list');
  assert.equal(mdText(firstLine.kids[0].kids[0]), 'writing a block');
  const nested = live('- Outer\n  - Inner\n    ```sh\n    pwd');
  assert.deepEqual(nested.kids.map((k) => k.tag), ['ul']);
  assert.equal(mdText(nested.kids[0].kids[0].kids[1].kids[0]), 'Innerwriting a block');
});

const saved = (s) => mdCtx.window.PLAN_MD.el(mdH, s, null, false);
test('PLAN_MD.el: a declaration keeps Markdown literal through its closing line', () => {
  const declaration = '<!DOCTYPE html SYSTEM\n"**draft**">';
  const d = saved(declaration + '\n**after**');
  assert.equal(mdText(d), declaration + 'after');
});

test('PLAN_MD.el: a short dash row leaves two empty Owner cells instead of splitting the table', () => {
  const t = saved('| Task | Owner |\n| --- | --- |\n| Back up |\n| - |');
  assert.equal(t.kids[0].cls, 'plan-md-table-wrap');
  assert.deepEqual(mdTags(t), ['div', 'div', 'table', 'thead', 'tr', 'th', 'th', 'tbody', 'tr', 'td', 'td', 'tr', 'td', 'td']);
  assert.equal(mdText(t), 'TaskOwnerBack up-');
});

// Bug it catches: the HTML check missed a declaration (<!DOCTYPE ...>), so the line went to the inline parser and its
// asterisks showed as bold, where a line of HTML shows as text.
test('PLAN_MD.el: an HTML declaration line shows as text, its asterisks kept', () => {
  const d = saved('<!DOCTYPE html SYSTEM "**draft**">');
  assert.deepEqual(mdTags(d), ['div', 'p']);
  assert.equal(mdText(d), '<!DOCTYPE html SYSTEM "**draft**">');
});

// Bug it catches: a body row followed by a row of dashes was read as a new header and separator, so the table split in
// two with no body rows.
test('PLAN_MD.el: a table body row of dashes only stays a body row of the same table', () => {
  const t = saved('| Task | Owner |\n| --- | --- |\n| Back up | Ops |\n| - | - |');
  assert.equal(t.kids[0].cls, 'plan-md-table-wrap');
  assert.deepEqual(mdTags(t), ['div', 'div', 'table', 'thead', 'tr', 'th', 'th', 'tbody', 'tr', 'td', 'td', 'tr', 'td', 'td']);
  assert.equal(mdText(t), 'TaskOwnerBack upOps--');
});

// Bug it catches: a rule indented under a list item ended the outer list, so the rule showed at the top level and the
// next nested item started a top-level list of its own.
test('PLAN_MD.el: a rule inside a list item stays in the item and keeps the nested list under it', () => {
  const kidTags = (n) => n.kids.map((k) => (typeof k === 'string' ? 'text' : k.tag));
  const l = saved('- Back up\n  - - -\n  - Restore');
  assert.deepEqual(kidTags(l), ['ul'], 'one top-level list, no top-level rule');
  assert.deepEqual(kidTags(l.kids[0].kids[0]), ['text', 'hr', 'ul'], 'the rule and the nested list are in the item');
  assert.equal(mdText(l), 'Back upRestore');
  assert.deepEqual(kidTags(saved('- Back up\n- - -\n- Restore')), ['ul', 'hr', 'ul'], 'a rule at the list\'s indent still ends it');
});

for (const rule of ['***', '---']) {
  test(`PLAN_MD.el: a blank line before an indented ${rule} must not split the list`, () => {
    const l = saved(`- Back up\n\n  ${rule}\n  - Restore`);
    assert.equal(l.kids.length, 1);
    const item = l.kids[0].kids[0];
    assert.equal(item.kids[1].tag, 'hr');
    assert.equal(item.kids[2].tag, 'ul');
  });
}

test('PLAN_MD.el: a rule under a nested item must not become another bullet', () => {
  const l = saved('- Back up\n  - Copy\n    - - -\n  - Restore');
  const nested = l.kids[0].kids[0].kids[1];
  assert.equal(nested.kids.length, 2);
  assert.equal(nested.kids[0].kids[1].tag, 'hr');
  assert.equal(mdText(l), 'Back upCopyRestore');
});

// The element maker with a click hook, for the lines of saved blocks (buttons); the texts of the nodes of one tag.
const linkH = (tag, cls, text) => Object.assign(mdH(tag, cls, text), { addEventListener() {} });
const mdAll = (n, tag) => (typeof n === 'string' ? [] : [...(n.tag === tag ? [mdText(n)] : []), ...n.kids.flatMap((k) => mdAll(k, tag))]);
const fenced = (w, body) => `\`\`\`${w}\n${body}\n\`\`\``;
const decJson = (id) => JSON.stringify({ id, title: 'Store', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] });
const talkTo = { kind: 'talk', notSaved: new Set(), decisions: new Map([['D-01', 'Store'], ['D-02', 'Store']]), decision: () => {} };

// Review F1 of issue 3221. Bug it catches: one line that the chat's fence read might read apart from the engine's (an
// HTML line, a fence after a list marker) made every block of the answer show as code, so the blocks the engine saved
// had no button. An HTML block that holds a fence line, or one that runs to an end mark of its own, still shows no
// block as saved, as the engine reads no fence in it.
test('PLAN_MD.el: an HTML line or a fence after a list marker leaves the saved blocks of the answer as their lines', () => {
  // t_plandraft's resumed draft (conveyor/tests/plan.test.sh pl_draft, pl_dec mk 2, then the line <html>a page</html>).
  const issues = JSON.stringify([{ title: 'a' }, { title: 'b' }, { title: 'c' }]);
  const draft = `The plan and its issues.\n${fenced('plan', '# Plan')}\n\n${fenced('issues', issues)}\n${fenced('decision', decJson('mk'))}\n<html>a page</html>`;
  const d = mdCtx.window.PLAN_MD.el(linkH, draft, { kind: 'draft', issues: () => {} });
  assert.deepEqual(mdAll(d, 'button'), ['Issues draft: 3 issues'], 'the saved issues block is its button');
  assert.match(mdText(d), /^The plan and its issues\.Plan draft/, 'the saved plan block is drawn under Plan draft');
  // D-01 the engine saves. D-02 opens after "- " on its line: the engine reads it as a block but saves none, as its
  // marked opener keeps the marker (fenceblocks, jq/plandecision.jq), so it is code and is no count of the notes.
  const item = fenced('decision', decJson('D-02')).replace(/\n/g, '\n  ');
  const talk = mdCtx.window.PLAN_MD.el(linkH, `${fenced('decision', decJson('D-01'))}\n\nAlso:\n- ${item}\n- next`, talkTo);
  assert.deepEqual(mdAll(talk, 'button'), ['Decision D-01: Store'], 'the saved block is its button');
  assert.match(mdAll(talk, 'pre')[0], /^\{"id":"D-02"/, 'the block after a list marker is code');
  for (const s of [`<div>\n${fenced('decision', decJson('D-01'))}`, `<pre>\n\n${fenced('decision', decJson('D-01'))}\n</pre>`]) {
    assert.deepEqual(mdAll(mdCtx.window.PLAN_MD.el(linkH, s, talkTo), 'button'), [], `a fence in an HTML block is no saved block: ${s}`);
  }
});

// Reviews E2 and E3 of issue 3221's second follow-up. The engine (pylib/fences.py) saves no block from each answer
// here, so D-01 has no button. Bugs it catches: E3, a tab in the gap after "-" counted one column, so "- \t  Example"
// (five columns, the text one past the marker) put a fence indented six spaces in the item; E2, "2." after a line of
// text, which starts no list there, and a marker four spaces past the item's text, which is that item's text, each
// started an item, and the fence under it showed as a saved block.
test('PLAN_MD.el: a fence under a tab gap, or under a line the engine reads as no item, is no saved block', () => {
  const under = (n) => fenced('decision', decJson('D-01')).replace(/^/gm, ' '.repeat(n));
  const said = {
    'a tab in the gap after "-"': `- \t  Example\n${under(6)}\n<!-- end -->`,
    '"2." after a line of text': `Examples follow:\n2.     Example\n${under(4)}`,
    'a marker four spaces past the item\'s text': `- Outer\n      -     Example\n${under(8)}`,
  };
  for (const [k, s] of Object.entries(said)) assert.deepEqual(mdAll(mdCtx.window.PLAN_MD.el(linkH, s, talkTo), 'button'), [], k);
});
// Reviews F2 and F3 of issue 3221's third follow-up. The engine (pylib/fences.py, its loose read) saves D-01 in the
// list item and D-02 at the margin. Bugs it catches: F2, the chat read "2. Example" as paragraph text after a "==="
// underline, and under "- ## Intro", where para() ends the paragraph, so D-01 had no button; F3, the one-line comment
// "<!-- end -->" cut the saved blocks of the answer from it, so D-02 drew as code.
test('PLAN_MD.el: a numbered item after an underline or a heading item keeps its saved block, and one after a closed comment too', () => {
  const under = (id) => fenced('decision', decJson(id)).replace(/^/gm, '      ');
  const said = {
    'an "===" underline': `Intro\n===\n2. Example\n${under('D-01')}\n<!-- end -->`,
    'a heading after "- "': `- ## Intro\n  2. Example\n${under('D-01')}\n<!-- end -->`,
  };
  for (const [k, s] of Object.entries(said)) {
    assert.deepEqual(mdAll(mdCtx.window.PLAN_MD.el(linkH, `${s}\n${fenced('decision', decJson('D-02'))}`, talkTo), 'button'),
      ['Decision D-01: Store', 'Decision D-02: Store'], k);
  }
});

// Review E6 of issue 3221's follow-up. Bug it catches: a line the engine's fence reader may read in another way (an
// HTML comment, a fence after "1. ") after the last block made every block of the answer code, so the decision the
// engine saved before it had no button. A block after such a line still shows as code.
test('PLAN_MD.el: an odd line after a saved block leaves that block its button, and a block after it code', () => {
  const one = ['Decision D-01: Store'], d1 = fenced('decision', decJson('D-01')), d2 = fenced('decision', decJson('D-02'));
  assert.deepEqual(mdAll(mdCtx.window.PLAN_MD.el(linkH, `${d1}\n\n<!-- end -->`, talkTo), 'button'), one, 'a comment last');
  assert.deepEqual(mdAll(mdCtx.window.PLAN_MD.el(linkH, `${d1}\n\nAn example:\n\n1. \`\`\`json\n   {}\n   \`\`\``, talkTo), 'button'), one, 'a fence after "1. " last');
  assert.deepEqual(mdAll(mdCtx.window.PLAN_MD.el(linkH, `${d1}\n\n<pre>\n\n${d2}\n</pre>`, talkTo), 'button'), one, 'D-02 in the pre block is code');
});

// Review F2 of issue 3221's second follow-up. Bug it catches: after "-" and five spaces the chat put the item's text
// at column 6, so a decision fence indented six spaces under it was a block with a D-01 button. The engine
// (pylib/fences.py item()) puts one space on the marker and reads that fence as indented code: it saved no block.
test('PLAN_MD.el: a fence under an item whose marker has five spaces after it is no saved block', () => {
  const dec = fenced('decision', decJson('D-01')).replace(/^/gm, '      ');
  assert.deepEqual(mdAll(mdCtx.window.PLAN_MD.el(linkH, `-     Example\n${dec}\n<!-- end -->`, talkTo), 'button'), []);
  // An empty bullet keeps the paragraph open, so 2. cannot turn the indented example into a saved decision.
  assert.deepEqual(mdAll(mdCtx.window.PLAN_MD.el(linkH, `- \n 2. Example\n${dec}`, talkTo), 'button'), []);
});

// Bug it catches (#3602): the double-underscore bold regex lacked boundary guards and scanned across __,
// so paths like .claude/scripts/__tests__/foo.test.mjs and Python dunders like __init__.py lost their
// underscores and rendered bold.
test('PLAN_MD.el: double-underscore paths and Python dunders stay literal while real __bold__ still bolds', () => {
  for (const literal of [
    '.claude/scripts/__tests__/foo.test.mjs',
    '__init__.py',
    'pkg/__init__.py',
    'obj.__init__',
    'foo__bar__baz',
    '__tests__/foo.test.mjs',
    'Check __init__.py and __main__.py',
  ]) {
    const d = saved(literal);
    assert.deepEqual(mdAll(d, 'strong'), [], `must not bold ${literal}`);
    assert.deepEqual(mdAll(d, 'em'), [], `must not italicize ${literal}`);
    assert.equal(mdText(d), literal, `must keep underscores in ${literal}`);
  }
  const mixed = saved('Check __init__.py and __bold__ and _italic_ text.');
  assert.deepEqual(mdAll(mixed, 'strong'), ['bold']);
  assert.deepEqual(mdAll(mixed, 'em'), ['italic']);
  assert.equal(mdText(mixed), 'Check __init__.py and bold and italic text.');
  const punct = saved('See __bold__. And (__paren__) and __snake_case__.');
  assert.deepEqual(mdAll(punct, 'strong'), ['bold', 'paren', 'snake_case']);
});

// Bug it catches (#3909): HEAD only matched h1-h4, so ##### and ###### headings rendered as raw paragraph text with hashes.
test('PLAN_MD.el: h1 through h6 headings render as heading elements and seven hashes stay a paragraph', () => {
  const src = ['# H1', '## H2', '### H3', '#### H4', '##### H5', '###### H6', '####### Not a heading'].join('\n\n');
  const d = saved(src);
  assert.deepEqual(mdTags(d), ['div', 'h2', 'h3', 'h4', 'h5', 'h6', 'h6', 'p']);
  assert.deepEqual(d.kids.slice(0, 6).map((k) => k.cls), Array(6).fill('plan-md-h'));
  assert.equal(mdText(d.kids[5]), 'H6');
  assert.equal(mdText(d.kids[6]), '####### Not a heading');
});

// Bug it catches (#3909): plan-md.js had no blockquote parser, so "> ..." lines rendered as literal paragraph text;
// quoted fences must also never produce saved-block buttons and must still cut following decision blocks via odd().
test('PLAN_MD.el: blockquotes render multi-line, nested, and inline content while preserving fence parity', () => {
  const multi = saved('> First line\n> second line\n>\n> > Nested **bold** ~~old~~');
  assert.deepEqual(mdTags(multi), ['div', 'blockquote', 'p', 'blockquote', 'p', 'strong', 'del']);
  assert.equal(mdText(multi.kids[0].kids[0]), 'First line\nsecond line');
  assert.equal(mdText(multi.kids[0].kids[1]), 'Nested bold old');

  const safeQuote = saved('> ## Note\n> - [x] Checked\n> <b>literal</b>');
  assert.deepEqual(mdTags(safeQuote), ['div', 'blockquote', 'h3', 'ul', 'li', 'input', 'p']);
  assert.equal(mdText(safeQuote.kids[0].kids[2]), '<b>literal</b>');

  // Quoted decision fence must show no button and cut a following top-level decision block.
  const quotedFence = `> ${fenced('decision', decJson('D-01')).replace(/\n/g, '\n> ')}\n\n${fenced('decision', decJson('D-02'))}`;
  assert.deepEqual(mdAll(mdCtx.window.PLAN_MD.el(linkH, quotedFence, talkTo), 'button'), [], 'quoted fence cuts later block');
  // A plain blockquote with no fence leaves the following saved decision button intact.
  const plainQuote = `> Just a note\n\n${fenced('decision', decJson('D-01'))}`;
  assert.deepEqual(mdAll(mdCtx.window.PLAN_MD.el(linkH, plainQuote, talkTo), 'button'), ['Decision D-01: Store']);

  // Live streaming unclosed fence inside a blockquote renders the placeholder only when the quote runs to the end.
  const liveQuote = live('> ```sh\n> pwd');
  assert.deepEqual(mdTags(liveQuote), ['div', 'blockquote', 'p.board-from']);
  assert.equal(mdText(liveQuote), 'writing a block');
  const endedQuote = live('> ```sh\n> pwd\n\nDone.');
  assert.deepEqual(mdTags(endedQuote), ['div', 'blockquote', 'pre', 'code', 'p']);
  assert.doesNotMatch(mdText(endedQuote), /writing a block/);
  const endedNestedQuote = live('> > ```sh\n> > pwd\n>\n> Done.');
  assert.deepEqual(mdTags(endedNestedQuote), ['div', 'blockquote', 'blockquote', 'pre', 'code', 'p']);
  assert.doesNotMatch(mdText(endedNestedQuote), /writing a block/);
});

// Bug it catches (#3909 E1): .plan-md sets overflow-wrap: anywhere, so .plan-md-table-wrap must reset it to normal
// or wide table cells collapse and break mid-word instead of scrolling horizontally. Stylesheet text is checked
// directly because no layout engine runs in unit tests.
test('ct-base.css: .plan-md-table-wrap resets overflow-wrap to normal for horizontal scrolling', () => {
  const css = readFileSync(new URL('../../dashboard/ct-base.css', import.meta.url), 'utf8');
  const rule = /^\.plan-md-table-wrap\s*\{([^}]*)\}/m.exec(css);
  assert.ok(rule, '.plan-md-table-wrap rule exists in ct-base.css');
  assert.match(rule[1], /\boverflow-wrap\s*:\s*normal\b/);
  assert.match(rule[1], /\boverflow-x\s*:\s*auto\b/);
});

// Bug it catches (#3909): plan-md.js did not export inline() or parse ~~strikethrough~~ as <del>.
test('PLAN_MD.inline: formats strikethrough, emphasis, links, and code spans with real CODE boundaries', () => {
  const app = { h: mdH, bind: (f) => f(), findingText: {}, num: (v) => typeof v === 'number' && Number.isFinite(v), tagged: (s, lead, text) => text(s) };
  const realCtx = { window: { DASH_APP: { core: (fn) => Object.assign(app, fn(app)) }, sessionStorage: { getItem: () => null, setItem() {} } } };
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/app-text.js', import.meta.url), 'utf8'), realCtx);
  realCtx.window.DASH_APP.text = app.findingText;
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/plan-md.js', import.meta.url), 'utf8'), realCtx);

  const inline = realCtx.window.PLAN_MD.inline;
  assert.equal(typeof inline, 'function');
  const node = inline(mdH, mdH('span'), 'Keep **bold**, *em*, ~~gone~~, **~~both~~**, ~~**also**~~, `~~code~~`, and [doc](https://example.com).');
  assert.deepEqual(mdAll(node, 'strong'), ['bold', 'both', 'also']);
  assert.deepEqual(mdAll(node, 'em'), ['em']);
  assert.deepEqual(mdAll(node, 'del'), ['gone', 'both', 'also']);
  assert.deepEqual(mdAll(node, 'code'), ['~~code~~']);
  assert.equal(mdText(node), 'Keep bold, em, gone, both, also, ~~code~~, and doc (https://example.com).');

  // Non-matching boundaries stay literal without creating <del>.
  for (const s of ['~~ spaced ~~', '~~~triple~~~', '~~a~~~~b~~']) {
    const out = inline(mdH, mdH('span'), s);
    assert.deepEqual(mdAll(out, 'del'), [], `must not strike ${s}`);
    assert.equal(mdText(out), s);
  }
  const two = inline(mdH, mdH('span'), '~~one~~ and ~~two~~');
  assert.deepEqual(mdAll(two, 'del'), ['one', 'two']);
});

// Bug it catches (#3909): task-list items (- [ ] / - [x] / - [X]) rendered raw bracket text instead of disabled checkboxes.
test('PLAN_MD.el: unordered task-list items render disabled checkboxes without breaking non-tasks or ordered lists', () => {
  const src = [
    '- [ ] Todo',
    '- [x] Done with **bold** and ~~old~~',
    '- [X] Uppercase done',
    '- [ ]',
    '- Regular bullet',
    '- [ ]no space',
    '- [a] invalid',
    '- [x] Parent',
    '  - [ ] Child',
    '- [ ] Before rule',
    '  ---',
    '  [x] After rule',
  ].join('\n');
  const d = saved(src);
  const items = d.kids[0].kids;
  assert.equal(items[0].cls, 'plan-md-task');
  assert.deepEqual({ type: items[0].kids[0].type, checked: items[0].kids[0].checked, disabled: items[0].kids[0].disabled, cls: items[0].kids[0].cls },
    { type: 'checkbox', checked: false, disabled: true, cls: 'plan-md-check' });
  assert.equal(mdText(items[0]), 'Todo');

  assert.equal(items[1].cls, 'plan-md-task');
  assert.equal(items[1].kids[0].checked, true);
  assert.deepEqual(mdAll(items[1], 'strong'), ['bold']);
  assert.deepEqual(mdAll(items[1], 'del'), ['old']);

  assert.equal(items[2].cls, 'plan-md-task');
  assert.equal(items[2].kids[0].checked, true);

  assert.equal(items[3].cls, 'plan-md-task');
  assert.equal(items[3].kids.length, 1);

  for (const idx of [4, 5, 6]) {
    assert.equal(items[idx].cls, null);
    assert.deepEqual(mdAll(items[idx], 'input'), []);
  }
  // Nested task item keeps its own checkbox under parent task item.
  const child = items[7].kids.find((k) => k.tag === 'ul').kids[0];
  assert.equal(child.cls, 'plan-md-task');
  assert.equal(child.kids[0].checked, false);
  assert.equal(mdText(child), 'Child');

  // Text after an <hr> inside a task item must not become a second checkbox.
  assert.equal(items[8].kids.filter((k) => typeof k === 'object' && k.tag === 'input').length, 1);
  assert.match(mdText(items[8]), /\[x\] After rule/);

  // Ordered lists and first-line fenced bullet items do not render checkboxes.
  const ord = saved('1. [x] First');
  assert.equal(ord.kids[0].tag, 'ol');
  assert.equal(ord.kids[0].kids[0].cls, null);
  assert.deepEqual(mdAll(ord, 'input'), []);
  const mf = saved('- ```sh\n  pwd\n  ```');
  assert.deepEqual(mdAll(mf, 'input'), []);
});
