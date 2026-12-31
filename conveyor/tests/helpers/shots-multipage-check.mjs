// SPDX-License-Identifier: Apache-2.0
// Verifies t_shotscmdmultipage's served data.js renders the approved failure states in jsdom.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import { pathToFileURL } from 'node:url';

const [logPath, snapPath, testDir, helperPath, fixedNow] = process.argv.slice(2);
const { deliver, full } = await import(pathToFileURL(`${testDir}/dashboard-view.helpers.mjs`).href);
const { v2, shown } = await import(pathToFileURL(`${testDir}/dashboard-view.ct2-helpers.mjs`).href);
const { REL_FAILED, REL_FLAKY, PUSH_FAILED, PUSH_FLAKY } = await import(pathToFileURL(helperPath).href);
const served = fs.readFileSync(logPath, 'utf8').trim().split('\n').map(JSON.parse).filter((e) => typeof e.data === 'string');
assert.equal(served.length, 9, `expected 9 served data.js reads (3 views x 3 widths), got ${served.length}`);
for (const e of served) assert.equal(e.data, served[0].data, 'all Board views must serve the same snapshot');
const sandbox = { window: {} };
vm.runInNewContext(served[0].data, sandbox);
const snap = JSON.parse(JSON.stringify(sandbox.window.DASH));
assert.deepEqual(snap, JSON.parse(fs.readFileSync(snapPath, 'utf8')), 'served data.js must match snap.json');
assert.equal(snap.updatedAt, full(Number(fixedNow)).updatedAt, 'snapshot must use the injected Date.now() clock');
const rowsOf = (el) => [...el.querySelectorAll('.failed-file > summary')].map((s) => s.textContent);
for (const [q, id, check] of [
  ['?tab=overview&view=release', 'release', (el, w) => {
    assert.doesNotMatch(w.document.body.textContent, /Stale:/);
    assert.match(el.textContent, /Ended 5 min ago/);
    assert.match(el.textContent, /Release anyway/);
    assert.match(el.textContent, /Waits for 2 fixes/);
    assert.equal(el.querySelectorAll('.failed-fix').length, 2);
    assert.equal(el.querySelectorAll('.failed-actions .output').length, REL_FAILED.length + REL_FLAKY.length);
    const rows = rowsOf(el);
    assert.equal(rows.length, REL_FAILED.length + REL_FLAKY.length);
    for (const [file, , cases] of REL_FAILED) assert.ok(rows.some((t) => t.includes(file) && t.includes(`${cases.length} ${cases.length === 1 ? 'test fails' : 'tests fail'}`)), file);
    for (const [file, , cases] of REL_FLAKY) assert.ok(rows.some((t) => t.includes(file) && t.includes(`${cases.length} ${cases.length === 1 ? 'test' : 'tests'} flaky`)), file);
  }],
  ['?tab=overview&view=push', 'board-push', (el) => {
    assert.match(el.textContent, /6 tests failed in the last full run, and no card fixes them\./);
    assert.match(el.textContent, /Every commit in that run was already on GitHub, so Conveyor could not tell which card broke them\./);
    assert.match(el.textContent, /Main is 59 commits ahead of this run\./);
    assert.match(el.textContent, /Oldest landed 7 min ago/);
    assert.match(el.textContent, /1 d 17 h ago, 59 commits behind main/);
    assert.doesNotMatch(el.textContent, /No open fix card covers them|Fix card #/);
    assert.match(el.textContent, /Run full test suite/);
    assert.equal(el.querySelectorAll('.failed-actions .output').length, PUSH_FAILED.length + PUSH_FLAKY.length);
    const rows = rowsOf(el);
    assert.equal(rows.length, PUSH_FAILED.length + PUSH_FLAKY.length);
    for (const [file] of PUSH_FAILED) assert.ok(rows.some((t) => t.includes(file) && t.includes('1 test fails')), file);
    for (const [file, names] of PUSH_FLAKY) assert.ok(rows.some((t) => t.includes(file) && t.includes(`${names.length} ${names.length === 1 ? 'test' : 'tests'} flaky`)), file);
  }],
  ['?tab=overview&view=landed', 'landed', (el) => {
    assert.match(el.textContent, /Make the webhook test faster/);
    assert.match(el.querySelector('.landed-built')?.textContent || '', /What it built[\s\S]*The webhook test now reads only the files it checks\./);
    assert.match(el.textContent, /Save a record on GitHub/);
  }],
]) { const w = v2({ query: q }); w.clock = Number(fixedNow); deliver(w, snap); check(shown(w, id), w); }
