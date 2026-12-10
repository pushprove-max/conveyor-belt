// SPDX-License-Identifier: Apache-2.0
// One node:test file run alone, as a run of one file runs it: runNodeFile() starts `node --max-old-space-size=4096
// --test <file>` timed by testtime.sh (beside this file's folder), its stderr joined to its stdout. The node:test pool
// worker (conveyor_node_worker.mjs) and the Board pool's run of a file alone (run-board-pool.mjs runAlone(), in
// .claude/scripts/__tests__) both start a file so. It is not given the NODE_TEST_CONTEXT of a node:test run the caller
// is in: with it, node runs no file and passes.
// With <red>, a path (a pool worker's CONVEYOR_TEST_RED, under the rule Stop a card's tests at the first failure),
// node runs with its own default reporter, named, to stdout (unless NODE_OPTIONS names one), and with this file as a second reporter (its default
// export), which makes the file <red> at the first failed case that is not a todo: the pool stops its other workers
// then, while this file runs to its end (conveyor/README.md, Control). This reporter prints nothing.
import fs from 'node:fs';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const TESTTIME = fileURLToPath(new URL('../testtime.sh', import.meta.url));
const SELF = fileURLToPath(import.meta.url);
const env = { ...process.env };
delete env.NODE_TEST_CONTEXT;
// The reporter node gives output to a pipe when none is named: spec from node 23, tap before it.
const OWN = Number(process.versions.node.split('.')[0]) >= 23 ? 'spec' : 'tap';

// runNodeFile(file, who, stdio, red) -> the child process; who is the name its errors give ($0 of its bash -c).
// A NODE_OPTIONS that names a reporter already (as the pack's report settings from `conveyor.sh setup` do, the same
// check as lib/setup.sh's) keeps its own: node runs those beside the red reporter, and a second default one would
// print each case twice.
export const runNodeFile = (file, who, stdio, red = '') => {
  const own = (env.NODE_OPTIONS || '').includes('--test-reporter=') ? '' : ` --test-reporter=${OWN} --test-reporter-destination=stdout`;
  const rep = red ? `${own} --test-reporter="$2" --test-reporter-destination=stderr` : '';
  return spawn('bash', [TESTTIME, file, '--', 'bash', '-c', `exec node --max-old-space-size=4096 --test${rep} "$1" 2>&1`, who, file, SELF],
    { env: red ? { ...env, CONVEYOR_TEST_RED: red } : env, stdio });
};

// The red reporter: a failed case (test:fail), not a todo one, which leaves the run passed.
export default async function* red(source) {
  const to = process.env.CONVEYOR_TEST_RED || '';
  let made = !to;
  for await (const e of source) {
    if (made || e.type !== 'test:fail' || (e.data && e.data.todo)) continue;
    try { fs.writeFileSync(to, ''); made = true; } catch { /* the run goes on, and its file's end line still stops the others */ }
  }
}
