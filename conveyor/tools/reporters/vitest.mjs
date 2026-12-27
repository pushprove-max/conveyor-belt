// SPDX-License-Identifier: Apache-2.0
// A Vitest reporter that gives a card's test step its case progress (conveyor/README.md, The test step): it prints
// `TESTRUN cases=<n>` once per test file as the file's cases are collected (and makes $CONVEYOR_TEST_LOG/cases), and writes one empty file per ended case in
// $CONVEYOR_TEST_LOG/cases/ok/ or cases/failed/, named by the sha1 of "<test file>\t<case full name>". A skipped or
// todo case writes no mark, and is not counted. With CONVEYOR_TEST_LOG unset it prints and writes nothing. Given
// beside Vitest's own reporter: `--reporter=default --reporter=./.conveyor/reporters/vitest.mjs`.
// Vitest 1 and 2 call onCollected and onTaskUpdate; Vitest 3 calls those and onTestModuleCollected and
// onTestCaseResult; Vitest 4 only the last two. A file is counted once and a case's mark has one name, so a Vitest
// that calls both kinds counts each once.
import { createHash } from 'node:crypto';
import { mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { join, relative } from 'node:path';

const skipped = (mode) => mode === 'skip' || mode === 'todo';

export default class ConveyorReporter {
  constructor() {
    this.log = process.env.CONVEYOR_TEST_LOG || '';
    this.counted = new Set(); // the test files counted
    this.tasks = new Map(); // a Vitest 1-3 test's id -> {file, name}
  }

  count(file, n) {
    if (this.counted.has(file)) return;
    this.counted.add(file);
    // cases/ says this run marks its ended cases, so a run whose counted cases all skip at setup shows no total.
    try { mkdirSync(join(this.log, 'cases'), { recursive: true }); } catch { /* the run goes on */ }
    process.stdout.write(`TESTRUN cases=${n}\n`);
  }

  mark(file, name, ok, ms) {
    const id = createHash('sha1').update(`${file}\t${name}`).digest('hex');
    const [to, from] = ok ? ['ok', 'failed'] : ['failed', 'ok'];
    try {
      mkdirSync(join(this.log, 'cases', to), { recursive: true });
      writeFileSync(join(this.log, 'cases', to, id), '');
      // A case marked once and then again the other way (a hook that failed after it) counts once, as its last state.
      rmSync(join(this.log, 'cases', from, id), { force: true });
      if (!Number.isFinite(ms) || ms < 0) throw new Error(`invalid duration for ${file} > ${name}: ${ms}`);
      const record = { file, case: name, result: ok ? 'ok' : 'fail', sec: ms / 1000 };
      mkdirSync(join(this.log, 'results'), { recursive: true });
      writeFileSync(join(this.log, 'results', id), JSON.stringify(record) + '\n');
    } catch (error) { console.error('conveyor: could not record case:', error.message); }
  }

  // Vitest 1-3: each file task, its suites and tests under it (tasks), each test's suite above it (suite).
  onCollected(files) {
    if (!this.log) return;
    for (const f of files || []) {
      const file = relative(process.cwd(), f.filepath);
      let n = 0;
      const walk = (t, path) => {
        for (const c of t.tasks || []) {
          const name = path.concat(c.name);
          if (c.tasks) walk(c, name);
          else {
            this.tasks.set(c.id, { file, name: name.join(' > ') });
            if (!skipped(c.mode)) n++;
          }
        }
      };
      walk(f, []);
      this.count(file, n);
    }
  }

  // Vitest 1-3: [id, result, meta] for each task whose state changed.
  onTaskUpdate(packs) {
    if (!this.log) return;
    for (const [id, result] of packs || []) {
      const t = this.tasks.get(id);
      const s = result && result.state;
      if (t && (s === 'pass' || s === 'fail')) this.mark(t.file, t.name, s === 'pass', result.duration);
    }
  }

  // Vitest 3 and later.
  onTestModuleCollected(m) {
    if (!this.log) return;
    let n = 0;
    for (const t of m.children.allTests()) if (!skipped(t.options && t.options.mode)) n++;
    this.count(relative(process.cwd(), m.moduleId), n);
  }

  onTestCaseResult(t) {
    if (!this.log) return;
    const s = t.result().state;
    if (s === 'passed' || s === 'failed') {
      this.mark(relative(process.cwd(), t.module.moduleId), t.fullName, s === 'passed', t.diagnostic()?.duration);
    }
  }
}
