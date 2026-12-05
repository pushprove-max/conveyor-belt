// SPDX-License-Identifier: Apache-2.0
// mockup-diff.mjs (#2037): a Board card lists the differences between its mockup and the Board page in jsdom, with no
// browser. Bug it catches: a card had no way to list them (cards may start no browser), so a Done-when item that asked
// for the side by side could not be met. The cases call main() in-process on files in a temporary folder.
import { test, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { main, compare, limitOf, MOCKUP_SH, address, snapshot, load, boardPage } from '../mockup-diff.mjs';
import { full } from './dashboard-view.helpers.mjs';

const SCRIPT = fileURLToPath(new URL('../mockup-diff.mjs', import.meta.url));
const V2 = fileURLToPath(new URL('../../dashboard/index.html', import.meta.url));
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'mockup-diff-'));
after(() => fs.rmSync(dir, { recursive: true, force: true }));
let n = 0;
const file = (body) => { n += 1; const f = path.join(dir, `p${n}.html`); fs.writeFileSync(f, `<!doctype html><html><body>${body}</body></html>`); return f; };
const diffs = (out) => out.split('\n').filter((l) => /^(only in (mockup|page)|order): /.test(l));
const PAGE = `<h1>Board</h1><nav><button role="tab">Overview</button><button role="tab">Rules</button></nav>
  <details><summary>Needs you</summary><span class="chip">2 cards</span><button>Approve</button></details><h2>Health</h2><a href="#x">Guide</a>`;

// Bug it catches: a match reported as a difference (a false line in the card's reply), or a wrong exit for no difference.
test('two pages with the same headings, buttons, tabs and chips in the same order give exit 0 and no difference line', async () => {
  const mock = file(PAGE), page = file(PAGE.replace(/\n\s*/g, '\n\n   '));
  const { code, out } = await main([mock, page]);
  assert.equal(code, 0, out);
  assert.deepEqual(diffs(out), []);
  // Each page's list, each kind in it, in page order: the whole output, so a list left out of it fails.
  const list = ['heading Board', 'tab Overview', 'tab Rules', 'panel Needs you', 'chip 2 cards', 'button Approve', 'heading Health', 'link Guide'].map((x) => `  ${x}`);
  assert.equal(out, [`mockup ${mock}:`, ...list, `page ${page}:`, ...list].join('\n'));
});

// Bug it catches: an extra item or a swapped pair missed, or a swap of two reported as two missing items.
test('one more button and two swapped headings in the mockup give exit 1, one only-in line and one order line', async () => {
  // Two headings next to each other, swapped: Health then Status in the page, Status then Health in the mockup.
  const page = PAGE.replace('<h2>Health</h2>', '<h2>Health</h2><h2>Status</h2>');
  const mock = PAGE.replace('<h2>Health</h2>', '<h2>Status</h2><h2>Health</h2>').replace('</details>', '<button>Decline</button></details>');
  const { code, out } = await main([file(mock), file(page)]);
  assert.equal(code, 1, out);
  const lines = diffs(out);
  assert.deepEqual(lines.filter((l) => l.startsWith('only in')), ['only in mockup: button Decline'], out);
  assert.equal(lines.filter((l) => l.startsWith('order: heading ')).length, 1, out);
  assert.equal(lines.length, 2, out);
});

// Bug it catches: jsdom's textContent keeps script, style and hidden text, so a hidden panel or a script string would
// show as a difference that no one sees on the page.
test('a hidden panel, a script string and aria-hidden text in the mockup give no line', async () => {
  const mock = PAGE.replace('<h2>Health</h2>', `<details hidden><summary>Secret</summary><button>Ghost</button></details>
    <h2>Health<span aria-hidden="true">↗</span><style>h2 { color: red }</style></h2><template><button>Later</button></template>`)
    .replace('<button>Approve</button>', '<button>Approve<script>var s = "Ghost";</script></button>');
  const { code, out } = await main([file(mock), file(PAGE)]);
  assert.equal(code, 0, out);
  assert.doesNotMatch(out, /Ghost|Secret|Later|↗|color/);
});

// Bug it catches: the page's own scripts not run, so a Board panel or tab that its script draws is missing from the list.
test('a page script, inline or from a local file, draws items that are listed', async () => {
  fs.writeFileSync(path.join(dir, 'draw.js'), 'document.body.insertAdjacentHTML("beforeend", "<button role=\\"tab\\">Tests</button>");');
  const page = file(`${PAGE}<script>document.querySelector('nav').insertAdjacentHTML('beforeend', '<button role="tab">Bench</button>');</script><script src="draw.js"></script>`);
  const { out } = await main([file(PAGE), page]);
  assert.deepEqual(diffs(out), ['only in page: tab Bench', 'only in page: tab Tests']);
});

// Bug it catches: a missing or too large file read as an empty page (exit 1 with every item "only in"), not exit 2.
test('a file that cannot be read gives exit 2 and names the file', async () => {
  const big = path.join(dir, 'big.html');
  // One byte over the limit the store refuses (conveyor/commands/mockup.sh), read from that file.
  fs.writeFileSync(big, Buffer.alloc(limitOf(fs.readFileSync(MOCKUP_SH, 'utf8')) + 1, 32));
  for (const bad of [path.join(dir, 'none.html'), big, dir]) {
    const { code, out } = await main([bad, file(PAGE)]);
    assert.equal(code, 2, `${bad}: ${out}`);
    assert.ok(out.includes(bad), out);
  }
  assert.equal((await main([file(PAGE)])).code, 2, 'one argument');
});

// Bug it catches: a repeated item counted once (a second copy missed), or an empty list breaking the compare.
// Bug it catches: a second copy of the store's limit, which a change of the limit where mockups are stored would miss;
// and a MOCKUP_MAX line of a shape the reader does not know read as some other number.
test('the file limit is the MOCKUP_MAX line of the store, and any other shape is refused with the line', () => {
  assert.equal(limitOf('# x\nMOCKUP_MAX=$((5 * 1024 * 1024))\nf() { :; }\n'), 5242880);
  assert.equal(limitOf('MOCKUP_MAX=$((3 * 1024))'), 3072);
  assert.equal(limitOf('MOCKUP_MAX=100'), 100);
  assert.throws(() => limitOf('# none\n'), /0 lines set MOCKUP_MAX/);
  assert.throws(() => limitOf('MOCKUP_MAX=1\nMOCKUP_MAX=2'), /2 lines set MOCKUP_MAX/);
  assert.throws(() => limitOf('#\nMOCKUP_MAX=${LIMIT:-5}'), /mockup\.sh:2: a MOCKUP_MAX line of an unknown shape: MOCKUP_MAX=\$\{LIMIT:-5\}/);
  assert.throws(() => limitOf('MOCKUP_MAX=$((5 + 1))'), /unknown shape/);
  assert.throws(() => limitOf('MOCKUP_MAX='), /unknown shape/);
});

// Bug it catches: order compared within each kind only, so a link moved ahead of a button (the Board head's Account
// link and Customize button) changed neither list and gave no line.
test('an item moved across an item of another kind gives an order line', () => {
  const x = (kind, text) => ({ kind, text });
  assert.deepEqual(compare([x('link', 'Account'), x('button', 'Customize')], [x('button', 'Customize'), x('link', 'Account')]),
    ['order: link Account']);
});

// Bug it catches: the report read the Board page as it loads, with no view chosen and no data, so a mockup of the
// Rules page's Models & AI was compared with the empty startup view. The page address picks the view and --data gives
// the page a snapshot with review data, read once the page drew it.
test('a page address and --data compare the Rules page at Models & AI, drawn from the snapshot', async () => {
  const d = full(), r = d.panels.rules.data;
  Object.assign(r, { packReviews: { max: 6, min: 2, minorStop: false }, reviewStops: { go: 29, newP2: 14, maxReviews: 4, repeat: 2, other: 1 } });
  const snap = path.join(dir, 'snap.json');
  fs.writeFileSync(snap, JSON.stringify(d));
  const mock = file('<h2>Models &amp; AI</h2><h3>Reviews</h3><span class="chip">Clean review 29</span>');
  const { code, out } = await main([mock, `${V2}?tab=rules&group=models`, '--data', snap]);
  assert.equal(code, 1, out);
  const page = out.slice(out.indexOf(`page ${V2}`)).split('\n');
  for (const x of ['heading Models & AI', 'heading Reviews', 'chip Clean review 29']) assert.ok(page.includes(`  ${x}`), `the page lists ${x}: ${out}`);
  assert.equal(diffs(out).filter((l) => l.startsWith('only in mockup')).length, 0, out);
});

// Bug it catches (the review of #2957): with no --data the Board's page (it loads app.js, which reads data.js) was read
// as its loading page and compared with the mockup with no warning, so the report listed the loading page, not the
// changed Board lines. The input is the finding's: a mockup and the real index.html?tab=rules, no --data.
test('the Board page with no --data is refused with exit 2 and no page list; a page with no app.js is still compared', async () => {
  const mock = file('<h2>Models &amp; AI</h2>');
  const { code, out } = await main([mock, `${V2}?tab=rules`]);
  assert.equal(code, 2, out);
  assert.equal(out, `mockup-diff: ${V2}?tab=rules is the Board's page, which shows no data with no --data <snapshot.json>`);
  for (const [html, board] of [['<script src="app.js"></script>', true], ["<script defer src='./app.js'></script>", true],
    ['<script src=app.js></script>', true], ['<script src="myapp.js"></script>', false], ['<script src="parts/app.js"></script>', false],
    ['<p>app.js</p>', false], ['', false]]) assert.equal(boardPage(html), board, html);
  assert.equal((await main([mock, file('<h2>Models &amp; AI</h2>')])).code, 0);
});

// Bug it catches: a snapshot that is not a JSON object given to the page as its data, or a page that never reads its
// data.js waited on for ever. Bug it catches too: a JSON object with no panels object (the JSON of conveyor.sh
// snapshot), which the page refuses and draws nothing from, was taken, and the report compared the page's empty view.
test('--data refuses a missing, empty or non-object snapshot, one with no panels object, and a page that never reads data.js', async () => {
  const at = (name, text) => { const f = path.join(dir, name); fs.writeFileSync(f, text); return f; };
  for (const [f, re] of [[path.join(dir, 'none.json'), /not a JSON snapshot/], [at('empty.json', ''), /not a JSON snapshot/],
    [at('list.json', '[{"a":1},{"b":2}]'), /a snapshot is a JSON object/], [at('null.json', 'null'), /a snapshot is a JSON object/],
    [at('record.json', '{"repo":"sample","belt":[],"cost":{"week":2}}'), /has a panels object/], [at('nopanels.json', '{}'), /has a panels object/],
    [at('panelsnull.json', '{"panels":null}'), /has a panels object/], [at('panelslist.json', '{"panels":[{"a":1},{"b":2}]}'), /has a panels object/]]) {
    const { code, out } = await main([file(PAGE), file(PAGE), '--data', f]);
    assert.equal(code, 2, `${f}: ${out}`);
    assert.match(out, re, f);
  }
  for (const args of [[file(PAGE), file(PAGE), '--data'], [file(PAGE), '--data', at('ok.json', '{"panels":{}}'), file(PAGE)]]) {
    assert.equal((await main(args)).code, 2, `usage refused: ${args.join(' ')}`);
  }
  await assert.rejects(load(file(PAGE), snapshot(at('ok.json', '{"panels":{}}')), 50), /did not read data\.js in 50 ms/);
});

// Bug it catches: the address part read as part of the file name (the page not found), or a # part lost.
test('address splits a page argument at its first ? or #', () => {
  assert.deepEqual(address('index.html'), { file: 'index.html', at: '' });
  assert.deepEqual(address('index.html?tab=rules&group=models#x'), { file: 'index.html', at: '?tab=rules&group=models#x' });
  assert.deepEqual(address('index.html#top'), { file: 'index.html', at: '#top' });
});

test('compare counts each copy of an item and takes empty lists', () => {
  const b = (text) => ({ kind: 'button', text });
  assert.deepEqual(compare([b('Save'), b('Save'), b('Undo')], [b('Save'), b('Undo')]), ['only in mockup: button Save']);
  assert.deepEqual(compare([], [b('Save')]), ['only in page: button Save']);
  assert.deepEqual(compare([], []), []);
});

// A CLI smoke on the built Board page (index.html; Release is one of its tabs): only the real process shows that the
// Board's timers do not keep it alive and that the exit code and output reach the shell. The Board page is given a
// snapshot, as it is refused with no --data.
test('the command reads the Board page with its scripts run and ends with exit 1 on a difference', () => {
  const snap = path.join(dir, 'cli.json');
  fs.writeFileSync(snap, JSON.stringify(full()));
  const r = spawnSync(process.execPath, [SCRIPT, file('<button role="tab">Release</button><button>Only here</button>'), V2, '--data', snap], { encoding: 'utf8', timeout: 60000 });
  assert.equal(r.status, 1, r.stderr);
  assert.match(r.stdout, /^ {2}tab Release$/m);
  assert.match(r.stdout, /^only in mockup: button Only here$/m);
  assert.doesNotMatch(r.stdout, /only in (mockup|page): tab Release/);
});

// --frames (#2916): a card with a terminal-view mockup reads its <pre> frames as text. Bug it catches: a frame put under
// the wrong heading (the first or the last one, not the nearest before it), its tags or entities kept, a width that
// counts bytes, code points or the wrong line (a wide character is 2 cells, a combining mark 0, as cols() of
// hooks/cells.js counts the terminal view), a role="heading" heading missed, or a frame of the mockup left out.
test('--frames prints each <pre> frame as text under its nearest heading and its width', async () => {
  const f = file(`<h1>Units</h1><p>intro</p><h2>Build &amp; <em>step</em></h2><div><pre>Build  <b>━━━━━━</b>  step 1 of 6
<span class="dim">a &lt; b</span></pre></div><div role="heading">Footer</div><p>x</p><pre>
q quit
終了 終了
ééééééé
</pre><h3>After</h3>`);
  const { code, out } = await main(['--frames', f]);
  assert.equal(code, 0, out);
  const accents = 'é'.repeat(7);
  // The classed run is a mark (#2917); its class has no rule in this mockup.
  assert.equal(out, `## Styles\ndim: no rule\n\n## Build & step\nwidth 26\nBuild  ━━━━━━  step 1 of 6\n{dim}a < b{/}\n\n## Footer\nwidth 9\nq quit\n終了 終了\n${accents}`);
});

// Marks (#2917): a card matches the look of a terminal view to its frame. Bug it catches: the tags of a frame removed
// with their classes (a head, a cost or a badge read as plain text), a nested run's mark lost or closed in the wrong
// place, a mark for an element with no class, a `{` of the text read as a mark, or the width counting the marks.
test('--frames keeps a classed run, a nested classed run and a doubled brace in a frame', async () => {
  const f = file(`<h2>Units</h2><pre><span class="h">HEAD <b>x</b> <span class="c">$1</span></span> {a}
<em>plain</em>  <span class="inv  ok">/units</span>
</pre>`);
  const { code, out } = await main(['--frames', f]);
  assert.equal(code, 0, out);
  assert.equal(out, '## Styles\nh: no rule\nc: no rule\ninv: no rule\nok: no rule\n\n## Units\nwidth 13\n{h}HEAD x {c}$1{/}{/} {{a}}\nplain  {inv ok}/units{/}');
});

// Bug it catches: the `## Styles` line of a class missing its second rule or taking rules out of file order, a
// property other than the five of the look listed, a `var()` value given with no colour from :root (or from a
// `:root[data-theme]` rule), a selector that only ends with the class's letters (`.th` for `h`) read as its rule, or
// a class with no rule left out.
test('--frames lists each class under ## Styles: its rules joined, var() values resolved, no rule for a class with none', async () => {
  const f = file(`<style>:root { --term-head: #93abff; } :root[data-theme="dark"] { --term-head: #000; }
.term .h { color: var(--term-head); padding: 2px; } /* .h { color: red } */ .th { color: green; }</style>
<pre><span class="h">HEAD</span> <span class="spin">◐</span></pre>
<style>@media (min-width: 1px) { pre .h, .k { font-weight: 700; text-decoration: none; margin: 0 } }</style>`);
  const { code, out } = await main(['--frames', f]);
  assert.equal(code, 0, out);
  assert.equal(out.split('\n\n')[0], '## Styles\nh: color: var(--term-head) (#93abff); font-weight: 700; text-decoration: none\nspin: no rule');
});

// Bug it catches: --plain still printing marks or the `## Styles` section, which would make every line of the text
// match of #2916 differ; or a `{` of the text doubled in plain text.
test('--frames --plain prints the frame text with no marks and no ## Styles section', async () => {
  const f = file('<style>.h { color: blue; }</style><h2>Units</h2><pre><span class="h">HEAD</span> {a}</pre>');
  const { code, out } = await main(['--frames', '--plain', f]);
  assert.equal(code, 0, out);
  assert.equal(out, '## Units\nwidth 8\nHEAD {a}');
});

// Bug it catches: a mockup with no frame giving a heading line, an empty line or a non-zero exit, which a card's brief
// would show as a frame; or a Node warning on stderr (a typeless .ts module loaded for the width rule, as
// hooks/elements.ts once was). The process run is the one place the printed output (not only main()'s text) shows as empty.
test('--frames of a mockup with no <pre> prints nothing on stdout or stderr and exits 0', () => {
  const r = spawnSync(process.execPath, [SCRIPT, '--frames', file('<h1>Board</h1><code>x</code>')], { encoding: 'utf8', timeout: 60000 });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout, '');
  assert.equal(r.stderr, '');
});

// Bug it catches: the command ended with process.exit() before Node finished writing to a pipe, so `--frames ... | wc -c`
// of a large mockup (the stored /units mockup) printed 8,192 bytes and cut the last frame. A shell pipe, not
// spawnSync's own reader, is run: spawnSync reads fast enough that the cut does not show.
test('--frames piped to another command writes all of its output', async () => {
  const f = file(`<h2>Big</h2><pre>${`${'x'.repeat(60)}\n`.repeat(400)}</pre><h2>Last</h2><pre>end of the last frame</pre>`);
  const { out } = await main(['--frames', f]);
  const r = spawnSync('bash', ['-c', '"$0" "$1" --frames "$2" | cat | wc -c', process.execPath, SCRIPT, f], { encoding: 'utf8', timeout: 60000 });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(Number(r.stdout.trim()), Buffer.byteLength(`${out}\n`), r.stdout);
});

// Bug it catches: --frames reading a file over the stored-mockup limit, or taking a second file or a misplaced flag
// (--frames, or --plain anywhere but right after --frames).
test('--frames refuses a missing or too big file and any other argument shape', async () => {
  const big = path.join(dir, 'bigframes.html');
  fs.writeFileSync(big, Buffer.alloc(limitOf(fs.readFileSync(MOCKUP_SH, 'utf8')) + 1, 32));
  for (const bad of [path.join(dir, 'none.html'), big]) {
    const { code, out } = await main(['--frames', bad]);
    assert.equal(code, 2, `${bad}: ${out}`);
    assert.ok(out.includes(bad), out);
  }
  const x = file('<pre>x</pre>');
  for (const args of [['--frames'], [x, '--frames'], ['--frames', x, file('')], ['--frames', x, '--plain'], ['--frames', '--plain'], ['--plain', x], [x, x, '--plain']]) {
    assert.equal((await main(args)).code, 2, args.join(' '));
  }
});
