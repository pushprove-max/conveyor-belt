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
import { main, compare, limitOf, MOCKUP_SH } from '../mockup-diff.mjs';

const SCRIPT = fileURLToPath(new URL('../mockup-diff.mjs', import.meta.url));
const BOARD = fileURLToPath(new URL('../../dashboard/index.html', import.meta.url));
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

test('compare counts each copy of an item and takes empty lists', () => {
  const b = (text) => ({ kind: 'button', text });
  assert.deepEqual(compare([b('Save'), b('Save'), b('Undo')], [b('Save'), b('Undo')]), ['only in mockup: button Save']);
  assert.deepEqual(compare([], [b('Save')]), ['only in page: button Save']);
  assert.deepEqual(compare([], []), []);
});

// A CLI smoke on the built Board page: only the real process shows that the Board's timers do not keep it alive and
// that the exit code and output reach the shell.
test('the command reads the Board page with its scripts run and ends with exit 1 on a difference', () => {
  const r = spawnSync(process.execPath, [SCRIPT, file('<button role="tab">Overview</button><button>Only here</button>'), BOARD], { encoding: 'utf8', timeout: 60000 });
  assert.equal(r.status, 1, r.stderr);
  assert.match(r.stdout, /^ {2}tab Overview$/m);
  assert.match(r.stdout, /^only in mockup: button Only here$/m);
  assert.doesNotMatch(r.stdout, /only in (mockup|page): tab Overview/);
});
