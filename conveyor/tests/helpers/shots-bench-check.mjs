// SPDX-License-Identifier: Apache-2.0
// Verifies shots.sh's GET /bench replies are valid, contain no real project names, and draw the Benchmarks pages.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { pathToFileURL } from 'node:url';

const [logPath, testDir] = process.argv.slice(2);
const lines = fs.readFileSync(logPath, 'utf8').trim().split('\n').map(JSON.parse);
const entry = lines.find((e) => 'benchHistStatus' in e);
assert.ok(entry, 'cdp.log has no bench probe entry');
assert.equal(entry.benchNoRepoStatus, 400, 'GET /bench with no repo must answer 400');
assert.equal(entry.benchHistStatus, 200, 'GET /bench?repo=sample must answer 200');
assert.equal(entry.benchMissStatus, 404, 'GET /bench?repo=sample&run=missing must answer 404');
assert.equal(entry.benchRunStatus, 200, 'GET /bench?repo=sample&run=<live> must answer 200');
assert.equal(entry.benchEndedStatus, 200, 'GET /bench?repo=sample&run=<ended> must answer 200');

const rawAll = entry.benchHistBody + entry.benchRunBody + entry.benchEndedBody;
for (const real of ['django', 'sympy', 'sphinx', 'matplotlib', 'scikit-learn', 'astropy', 'pytest', 'pylint', 'requests', 'seaborn', 'flask', 'conveyor-belt']) {
  assert.ok(!rawAll.toLowerCase().includes(real), `bench example data names real project: ${real}`);
}

const hist = JSON.parse(entry.benchHistBody);
const liveShow = JSON.parse(entry.benchRunBody);
const endedShow = JSON.parse(entry.benchEndedBody);
assert.ok(hist.runs.some((r) => r.state === 'running'), 'example history needs a running run');
assert.ok(hist.runs.some((r) => r.state === 'done'), 'example history needs ended runs');
assert.ok(hist.arms.length >= 2, 'example history needs arms');
const shows = { [liveShow.run.id]: liveShow, [endedShow.run.id]: endedShow };

const { deliver, full, settle, act, panel } = await import(pathToFileURL(`${testDir}/dashboard-view.helpers.mjs`).href);
const { v2 } = await import(pathToFileURL(`${testDir}/dashboard-view.ct2-helpers.mjs`).href);

async function open(view) {
  const w = v2({ query: `?tab=bench&view=${view}` });
  w.benchBody = (url) => {
    const m = /&run=([^&]+)$/.exec(url);
    return m ? shows[decodeURIComponent(m[1])] || null : hist;
  };
  deliver(w, full());
  await settle();
  await settle();
  return panel(w, 'bench');
}

const score = await open('score');
assert.ok(score.querySelector('table.bench-runs'), 'Scoreboard did not draw the run table');
assert.ok(act(score, 'plan-next'), 'Scoreboard did not draw Plan this run');

const run = await open('run');
assert.ok(act(run, 'stop-run'), 'Live run did not draw Stop the run');

const task = await open('task');
assert.ok(act(task, 'run-again'), 'Task page did not draw Run this task again');

const plan = await open('plan');
assert.ok(act(plan, 'start'), 'Plan a run did not draw Start the run');
