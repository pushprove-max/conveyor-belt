// SPDX-License-Identifier: Apache-2.0
// A Jest reporter that gives a card's test step its case progress (conveyor/README.md, The test step): it writes one
// empty file per case that passed or failed in $CONVEYOR_TEST_LOG/cases/ok/ or cases/failed/ as the case ends
// (onTestCaseResult, Jest 29.6 and later), named by the sha1 of "<test file>\t<case full name>", and prints
// `TESTRUN cases=<n>` lines that add up to each file's cases that passed or failed: as its cases end (at once for its
// first, then at most once each EVERY ms), and the rest as the file ends, when it marks any case not marked yet (an
// older Jest, which sends a file's cases only at its end). A skipped or todo case writes no mark, and is not counted.
// With CONVEYOR_TEST_LOG unset it prints and writes nothing.
// Given beside Jest's own reporter: `--reporters=default --reporters=./.conveyor/reporters/jest.cjs`.
// Jest tells a reporter no file's cases before they run, so while a file runs its count is the cases ended so far.
'use strict';
const { createHash } = require('node:crypto');
const { mkdirSync, writeFileSync, rmSync } = require('node:fs');
const { join, relative } = require('node:path');

const ended = (c) => c && (c.status === 'passed' || c.status === 'failed');
// The least time between two count lines of one running file, in ms: a line for each case would fill the output.
const EVERY = 1000;

class ConveyorReporter {
  constructor() {
    this.log = process.env.CONVEYOR_TEST_LOG || '';
    this.files = new Map(); // test file -> {ended, shown, at}: its cases ended, their count printed, when last printed
  }

  mark(path, c) {
    const file = relative(process.cwd(), path || '');
    const name = (c.ancestorTitles || []).concat(c.title).join(' > ');
    const id = createHash('sha1').update(`${file}\t${name}`).digest('hex');
    const [to, from] = c.status === 'passed' ? ['ok', 'failed'] : ['failed', 'ok'];
    try {
      mkdirSync(join(this.log, 'cases', to), { recursive: true });
      writeFileSync(join(this.log, 'cases', to, id), '');
      // A case its file's result names the other way than it ended counts once, as the result says.
      rmSync(join(this.log, 'cases', from, id), { force: true });
      const ms = c.duration;
      if (!Number.isFinite(ms) || ms < 0) throw new Error(`invalid duration for ${file} > ${name}: ${ms}`);
      const record = { file, case: name, result: c.status === 'passed' ? 'ok' : 'fail', sec: ms / 1000 };
      mkdirSync(join(this.log, 'results'), { recursive: true });
      writeFileSync(join(this.log, 'results', id), JSON.stringify(record) + '\n');
    } catch (error) { console.error('conveyor: could not record case:', error.message); }
  }

  onTestCaseResult(test, c) {
    if (!this.log || !ended(c)) return;
    const path = (test && test.path) || '';
    this.mark(path, c);
    const f = this.files.get(path) || { ended: 0, shown: 0, at: -Infinity };
    this.files.set(path, f);
    f.ended += 1;
    const now = Date.now();
    if (now - f.at >= EVERY) {
      process.stdout.write(`TESTRUN cases=${f.ended - f.shown}\n`);
      f.shown = f.ended;
      f.at = now;
    }
  }

  onTestFileResult(test, result) {
    if (!this.log) return;
    const path = (result && result.testFilePath) || (test && test.path) || '';
    const cs = ((result && result.testResults) || []).filter(ended);
    const f = this.files.get(path) || { ended: 0, shown: 0 };
    this.files.delete(path);
    // The file's count, as its result names its cases (or as they ended, when more did), less what is printed.
    const n = Math.max(cs.length, f.ended) - f.shown;
    if (n > 0 || f.shown === 0) process.stdout.write(`TESTRUN cases=${n}\n`);
    for (const c of cs) this.mark(path, c);
  }
}

module.exports = ConveyorReporter;
