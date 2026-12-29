// SPDX-License-Identifier: Apache-2.0
// A node:test reporter that gives a card's test step its case progress (conveyor/README.md, The test step): it prints
// `TESTRUN cases=<n>` lines that add up to each test file's count, and writes one empty file per ended case in
// $CONVEYOR_TEST_LOG/cases/ok/ or cases/failed/, named by the sha1 of "<test file>\t<case full name>". A skipped or
// todo case, and a suite, writes no mark. Without CONVEYOR_TEST_LOG it prints only the file's skip and todo counts. `conveyor.sh
// setup` copies it to .conveyor/reporters/ and names it in NODE_OPTIONS beside the spec reporter.
// node --test learns a file's nested cases only as it runs them (its test:plan comes as a level's cases end), so a
// file's count is the cases that ended in it (test:complete, as the marks: no skipped or todo case, no suite),
// printed as they end (at once for the file's first, then at most once each EVERY ms), and the rest at the file's end
// (its test:summary, or the stream's end for a run that sends none, as --test-isolation=none).
import { createHash } from 'node:crypto';
import { mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { join, relative, resolve } from 'node:path';

const log = process.env.CONVEYOR_TEST_LOG || '';
// The least time between two count lines of one running file, in ms: a line for each case would fill the output.
const EVERY = 1000;

export function mark(dir, file, name, ok, ms) {
  const id = createHash('sha1').update(`${file}\t${name}`).digest('hex');
  const [to, from] = ok ? ['ok', 'failed'] : ['failed', 'ok'];
  mkdirSync(join(dir, 'cases', to), { recursive: true });
  writeFileSync(join(dir, 'cases', to, id), '');
  // A case marked once and then again the other way (a hook that failed after it) counts once, as its last state.
  rmSync(join(dir, 'cases', from, id), { force: true });
  if (!Number.isFinite(ms) || ms < 0) throw new Error(`invalid duration for ${file} > ${name}: ${ms}`);
  const record = { file, case: name, result: ok ? 'ok' : 'fail', sec: ms / 1000 };
  mkdirSync(join(dir, 'results'), { recursive: true });
  writeFileSync(join(dir, 'results', id), JSON.stringify(record) + '\n');
}

// The test file as a path from the run's folder; '' for a test that is not in a file.
const fileOf = (d) => (d && d.file ? relative(process.cwd(), d.file) : '');
// The wrapper test that node --test makes for each file it runs: named as the file, not one of its cases.
export const wrapper = (d) => Boolean(d.file) && resolve(String(d.name)) === d.file;

export default async function* conveyorReporter(source) {
  const names = new Map(); // test file -> the names of the tests open at each nesting
  const counts = new Map(); // test file -> {n, shown, at}: its cases that ended, their count printed, when last printed
  for await (const e of source) {
    const d = e.data || {};
    if (e.type === 'test:summary' && d.file) {
      const c = counts.get(fileOf(d));
      if (c && c.n > c.shown) yield `TESTRUN cases=${c.n - c.shown}\n`;
      yield `TESTRUN skip\t${fileOf(d)}\t${d.counts.skipped}\t${d.counts.todo}\n`;
      counts.delete(fileOf(d));
      continue;
    }
    if (!log) continue;
    if (e.type === 'test:complete') {
      if (wrapper(d) || (d.details && d.details.type === 'suite') || d.skip || d.todo) continue;
      const c = counts.get(fileOf(d)) || { n: 0, shown: 0, at: -Infinity };
      counts.set(fileOf(d), c);
      c.n += 1;
      const now = Date.now();
      if (now - c.at >= EVERY) {
        yield `TESTRUN cases=${c.n - c.shown}\n`;
        c.shown = c.n;
        c.at = now;
      }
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
    try {
      mark(log, f, open.join(' > '), e.type === 'test:pass', d.details?.duration_ms);
    } catch (error) { console.error('conveyor: could not record case:', error.message); }
  }
  for (const c of counts.values()) if (c.n > c.shown) yield `TESTRUN cases=${c.n - c.shown}\n`;
}
