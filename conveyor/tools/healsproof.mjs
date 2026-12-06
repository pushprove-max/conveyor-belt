// SPDX-License-Identifier: Apache-2.0
// node healsproof.mjs <kind> <before> <after>: the code proof of a JavaScript or TypeScript file for healsproof()
// (conveyor/lib/healsproof.sh). <kind> is js, mjs, ts or tsx; <before> and <after> are files with the text before and
// after a change. js and mjs: the two acorn trees with each node's start and end removed (a .mjs file parses only as a
// module, a .js file as a module or else as a script). ts and tsx: the TypeScript compiler's printer output of each
// text with comments removed; the printer keeps the types, which a transpile would drop. Exit 0 when the two are equal,
// 1 with `<why>` on stdout when they differ, 2 with `<why>` when a text does not parse, or acorn or typescript is missing.
// acorn and typescript are looked for from the current folder first (the project checkout the proof runs in, where its
// node_modules is), then from this file's folder: an installed engine (install(), lib/install.sh) has no node_modules.
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { pathToFileURL } from 'node:url';

// need <package> <folder>: the package as require() finds it from <folder>, else from this file's folder.
function need(name, from) {
  for (const base of [`${from}/`, import.meta.url]) {
    const req = createRequire(base);
    let at;
    try {
      at = req.resolve(name);
    } catch {
      continue;
    }
    return req(at);
  }
  throw Object.assign(new Error(`the package ${name} is not found from ${from} or from ${import.meta.url}`), { missing: true });
}

function jsShape(kind, text, from) {
  const acorn = need('acorn', from);
  const opts = { ecmaVersion: 'latest', allowHashBang: true };
  let tree;
  try {
    tree = acorn.parse(text, { ...opts, sourceType: 'module' });
  } catch (err) {
    if (kind === 'mjs') throw err;
    tree = acorn.parse(text, { ...opts, sourceType: 'script' });
  }
  return JSON.stringify(tree, (k, v) => {
    if (k === 'start' || k === 'end') return undefined;
    return typeof v === 'bigint' ? `${v}n` : v;
  });
}

function tsShape(kind, text, from) {
  const ts = need('typescript', from);
  const sk = kind === 'tsx' ? ts.ScriptKind.TSX : ts.ScriptKind.TS;
  const sf = ts.createSourceFile(`proof.${kind}`, text, ts.ScriptTarget.Latest, false, sk);
  const bad = sf.parseDiagnostics;
  if (!Array.isArray(bad)) throw new Error('the TypeScript parser gave no list of its errors');
  if (bad.length) throw new Error(ts.flattenDiagnosticMessageText(bad[0].messageText, ' '));
  return ts.createPrinter({ removeComments: true }).printFile(sf);
}

const SHAPES = { js: jsShape, mjs: jsShape, ts: tsShape, tsx: tsShape };

// proof <kind> <before text> <after text> <folder>: {code: 0} when the code of the two texts is equal; else
// {code: 1, why} when it differs, {code: 2, why} when a text does not parse or a parser is missing.
export function proof(kind, before, after, from) {
  if (!SHAPES[kind]) return { code: 2, why: `no proof for .${kind}` };
  let a;
  let b;
  try {
    a = SHAPES[kind](kind, before, from);
    b = SHAPES[kind](kind, after, from);
  } catch (err) {
    const msg = String(err.message).split('\n')[0];
    return { code: 2, why: err.missing ? `no proof: ${msg}` : `the text does not parse as .${kind}: ${msg}` };
  }
  if (a === b) return { code: 0 };
  const what = kind.startsWith('t') ? 'printer output' : 'syntax tree';
  return { code: 1, why: `the code differs, not only its comments (.${kind} ${what})` };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [kind, before, after] = process.argv.slice(2);
  if (!SHAPES[kind] || !before || !after) {
    console.log('usage: node healsproof.mjs js|mjs|ts|tsx <before> <after>');
    process.exit(2);
  }
  let r;
  try {
    r = proof(kind, readFileSync(before, 'utf8'), readFileSync(after, 'utf8'), process.cwd());
  } catch (err) {
    r = { code: 2, why: `the text cannot be read: ${err.message}` };
  }
  if (r.why) console.log(r.why);
  process.exit(r.code);
}
