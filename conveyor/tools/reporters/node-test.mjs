// SPDX-License-Identifier: Apache-2.0
// A node:test reporter that gives a card's test step its case progress (conveyor/README.md, The test step): it prints
// `TESTRUN cases=<n>` once for each test file, as the file ends, and writes one empty file per ended case in
// $CONVEYOR_TEST_LOG/cases/ok/ or cases/failed/, named by the sha1 of "<test file>\t<case full name>". A skipped or
// todo case, and a suite, writes no mark. With CONVEYOR_TEST_LOG unset it prints and writes nothing. `conveyor.sh
// setup` copies it to .conveyor/reporters/ and names it in NODE_OPTIONS beside the spec reporter.
// node --test learns a file's nested cases only as it runs them, so a file's count is the cases that ended in it
// (test:complete, as the marks: no skipped or todo case, no suite), printed at the file's end (its test:summary, or
// the stream's end for a run that sends none, as --test-isolation=none): while a file runs, its marks may be ahead of
// the count.
import { createHash } from 'node:crypto';
import { mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { join, relative, resolve } from 'node:path';

const log = process.env.CONVEYOR_TEST_LOG || '';

export function mark(dir, file, name, ok) {
  const id = createHash('sha1').update(`${file}\t${name}`).digest('hex');
  const [to, from] = ok ? ['ok', 'failed'] : ['failed', 'ok'];
  mkdirSync(join(dir, 'cases', to), { recursive: true });
  writeFileSync(join(dir, 'cases', to, id), '');
  // A case marked once and then again the other way (a hook that failed after it) counts once, as its last state.
  rmSync(join(dir, 'cases', from, id), { force: true });
}

// The test file as a path from the run's folder; '' for a test that is not in a file.
const fileOf = (d) => (d && d.file ? relative(process.cwd(), d.file) : '');
// The wrapper test that node --test makes for each file it runs: named as the file, not one of its cases.
const wrapper = (d) => Boolean(d.file) && resolve(String(d.name)) === d.file;

export default async function* conveyorReporter(source) {
  const names = new Map(); // test file -> the names of the tests open at each nesting
  const counts = new Map(); // test file -> its cases that ended, until its count is printed
  for await (const e of source) {
    if (!log) continue;
    const d = e.data || {};
    if (e.type === 'test:summary' && d.file) {
      const f = fileOf(d);
      if (counts.has(f)) yield `TESTRUN cases=${counts.get(f)}\n`;
      counts.delete(f);
      continue;
    }
    if (e.type === 'test:complete') {
      if (!wrapper(d) && !(d.details && d.details.type === 'suite') && !d.skip && !d.todo) counts.set(fileOf(d), (counts.get(fileOf(d)) || 0) + 1);
      continue;
    }
    if (e.type !== 'test:start' && e.type !== 'test:pass' && e.type !== 'test:fail') continue;
    if (wrapper(d)) continue;
    const f = fileOf(d);
    const open = names.get(f) || [];
    open.length = d.nesting;
    open[d.nesting] = String(d.name);
    names.set(f, open);
    if (e.type === 'test:start' || (d.details && d.details.type === 'suite') || d.skip || d.todo) continue;
    try { mark(log, f, open.join(' > '), e.type === 'test:pass'); } catch { /* the run goes on */ }
  }
  for (const n of counts.values()) yield `TESTRUN cases=${n}\n`;
}
