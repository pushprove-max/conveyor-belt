// SPDX-License-Identifier: Apache-2.0
// Cases of tools/healsproof.mjs, its proof() called in this process: the JavaScript and TypeScript part of the proof
// that a change of a file altered only its comments (healsproof(), conveyor/lib/healsproof.sh). A fix that passes it may
// land with no review, so a change of code that passes would land unreviewed code on main.
// conveyor/tests/healsproof.test.sh runs the command.
import test from 'node:test';
import assert from 'node:assert/strict';
import { copyFileSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { proof } from './healsproof.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = resolve(HERE, '../..'); // the checkout, whose node_modules holds acorn and typescript

const MJS = '// Counts the rows.\nexport function count(rows) {\n  /* each row */\n  return rows.length; // the count\n}\n';
const JS = '#!/usr/bin/env node\n// Main.\nwith (Math) { console.log(max(1, 2)); }\n';
const TS = '/** The id of a row. */\nexport type Id = number;\n// the first row\nexport const first: Id = 1;\n';
const TSX = '// The badge.\nexport const B = (p: { n: number }) => <b>{p.n}</b>;\n';

function check(kind, before, after, want, fn = proof) {
  const r = fn(kind, before, after, ROOT);
  assert.equal(r.code, want, `proof .${kind} of <<${before}>> to <<${after}>> gave ${JSON.stringify(r)}, not ${want}`);
  if (want === 1) assert.match(r.why, /the code differs/);
}

// Bug caught: a proof that compared text or positions failed a comment fix that moves the code below it.
test('a changed comment of a .mjs or .js file passes', () => {
  check('mjs', MJS, MJS.replace('each row', 'each row\n     of the list'), 0);
  check('mjs', MJS, MJS.replace('the count', ''), 0);
  check('js', JS, JS.replace('Main.', 'The main file.'), 0);
});

// Bug caught: a proof that did not compare the acorn trees passed a changed line of code; a .js script (not a module)
// had no proof.
test('a changed line of code of a .mjs or .js file fails', () => {
  check('mjs', MJS, MJS.replace('rows.length', 'rows.length - 1'), 1);
  check('mjs', MJS, MJS.replace('export ', ''), 1);
  check('js', JS, JS.replace('max(1, 2)', 'max(1, 3)'), 1);
});

// Bug caught: a proof that compared text failed a comment fix of a .ts or .tsx file.
test('a changed comment of a .ts or .tsx file passes', () => {
  check('ts', TS, TS.replace('The id of a row.', 'The id of a row of the list.'), 0);
  check('ts', TS, TS.replace('the first row', 'the row the list starts with'), 0);
  check('tsx', TSX, TSX.replace('The badge.', 'The badge of a count.'), 0);
});

// Bug caught: a proof by the transpiled JavaScript passed a changed type, which a transpile drops; one that did not
// compare at all passed a changed line of code.
test('a changed line of code or type of a .ts or .tsx file fails', () => {
  check('ts', TS, TS.replace('= 1;', '= 2;'), 1);
  check('ts', TS, TS.replace('= number', '= string'), 1);
  check('tsx', TSX, TSX.replace('{p.n}', '{p.n + 1}'), 1);
});

// Bug caught: a text that does not parse passed, or threw in place of a fail with its reason.
test('a text that does not parse fails', () => {
  check('mjs', MJS, MJS.replace('rows.length;', 'rows.length(;'), 2);
  check('ts', TS, TS.replace('= 1;', '= (1;'), 2);
});

// Bug caught: an installed engine (install(), lib/install.sh) has no node_modules, and the proof looked for acorn and
// typescript only from its own folder, so it failed every .mjs and .ts change; it must look from the project's folder.
test('a copy of the tool with no node_modules above it finds the parsers from the folder it is given', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'healsproof-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  copyFileSync(join(HERE, 'healsproof.mjs'), join(dir, 'healsproof.mjs'));
  const copy = (await import(join(dir, 'healsproof.mjs'))).proof;
  check('mjs', MJS, MJS.replace('the count', 'the row count'), 0, copy);
  check('ts', TS, TS.replace('the first row', 'the row the list starts with'), 0, copy);
  // With no folder that holds the package, the fail names the missing package, not a parse error.
  const r = copy('ts', TS, TS, dir);
  assert.equal(r.code, 2, JSON.stringify(r));
  assert.match(r.why, /^no proof: the package typescript is not found/);
});
