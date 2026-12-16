// SPDX-License-Identifier: Apache-2.0
// The run banner during a mockup run.
import assert from 'node:assert/strict';
import { deliver, settle, full, cases, advance, tick, T0 } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const SAVED = { decision: true, filed: false, mockup: true, review: false };
const PLAN = { id: '0123456789ab', planRev: 1, cli: 'claude', model: 'claude-opus-5-5', effort: 'high', planusd: 5, state: 'done', run: 1,
  created: '2026-12-08T05:00:00Z', updated: '2026-12-08T05:01:00Z', reason: '', spent: 0.12, saved: SAVED };
async function page(plan) {
  const w = v2({ query: '?tab=plan' }), fetch = w.fetch;
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([plan]) });
  w.planPosts = [];
  w.fetch = (url, opt) => {
    if (opt && /^api\/plans\/[0-9a-f]{12}\//.test(url)) {
      w.planPosts.push({ url, body: JSON.parse(opt.body) });
      if (url.endsWith('/resume')) return Promise.resolve({ ok: false, status: 409, text: () => Promise.resolve('Its CLI still runs') });
      return Promise.resolve({ ok: true, status: 202, text: () => Promise.resolve(`{"plan":"${PLAN.id}","run":2,"runId":"${PLAN.id}.2"}`) });
    }
    return fetch(url, opt);
  };
  deliver(w, full());
  await settle(); await settle();
  $(w, '.saved-card .btn-primary').click();
  return w;
}
test('a live mockup must count up without a refresh and block conflicting actions only until it ends', async () => {
  const idle = { ...PLAN, decisions: [{ id: 'D1', title: 'Store', options: [{ id: 'A', name: 'File' }, { id: 'B', name: 'Table' }] }] };
  const live = { run: 2, kind: 'mockup', startedAt: new Date(T0 - 62000).toISOString(),
    alive: true, lastOutputAt: new Date(T0 - 3000).toISOString(), usd: 0.61 };
  const w = await page({ ...idle, state: 'running', run: live.run, live });
  const bar = () => $(w, '.plan-bar-run').textContent;
  assert.ok(bar().includes('The mockup is being created · started ' + w.DASH_APP.stamp(T0 - 62000, { seconds: true })));
  assert.match(bar(), /1m 2s · process alive, last output 3 s ago · \$0\.61 so far/);
  tick(w, 1000);
  assert.match(bar(), /1m 3s · process alive, last output 4 s ago/);
  assert.equal($(w, '#plan-stage-3, #plan-change-text, #plan-mock-create'), null);
  const check = (selector, locked) => {
    const b = $(w, selector);
    assert.equal(b.disabled, locked, selector);
    assert.equal(b.title, locked ? 'A run of this plan is in flight' : '', selector);
  };
  const controls = (locked) => {
    for (const act of ['rename', 'copy', 'archive', 'delete']) check(`#plan-${act}-${PLAN.id}`, locked);
    check('#plan-dec-custom', locked);
    $(w, '#plan-back').click();
    const brief = $(w, '#plan-brief');
    brief.value = 'Check run lock';
    brief.dispatchEvent(new w.Event('input', { bubbles: true }));
    check('#plan-start', locked);
  };
  controls(true);
  // When the planner and review share a number, only the review owns this output and cost.
  const both = { ...idle, state: 'running', run: 2, round: { state: 'running', round: 2 },
    live: { ...live, kind: 'review', usd: null, lastOutputAt: null } };
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([both]) });
  advance(w, 30000); await settle(); await settle();
  $(w, '#plan-back').click();
  $(w, '#plan-resume-' + PLAN.id).click();
  const stop = $(w, '#plan-stop-review-' + PLAN.id);
  assert.equal(stop.disabled, false);
  assert.match(stop.parentElement.textContent, /Review round 2 is running/);
  assert.doesNotMatch(stop.parentElement.textContent, /last output|so far/);
  assert.doesNotMatch($(w, '#plan-stop-' + PLAN.id).parentElement.textContent, /Review round/);
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([idle]) });
  advance(w, 30000); await settle(); await settle();
  assert.equal($(w, '.plan-bar-run'), null);
  controls(false);
  // A dead mockup runner used to leave only Stop run and block the retry at confirmation.
  const dead = { ...idle, state: 'running', run: live.run, live: { ...live, alive: false } };
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([dead]) });
  advance(w, 30000); await settle(); await settle();
  $(w, '#plan-back').click();
  $(w, '#plan-resume-' + PLAN.id).click();
  assert.equal($(w, '.plan-bar-run .chip-warn').textContent, "the run's process is gone");
  assert.doesNotMatch(bar(), /Stop run|process alive/);
  const retry = $(w, '.plan-bar-run button');
  assert.equal(retry.textContent, 'Retry last turn');
  retry.click();
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.equal(w.planPosts[0].url, `api/plans/${PLAN.id}/resume`);
  assert.equal(w.planPosts[0].body.rev, PLAN.planRev);
  // A surviving CLI blocks resume. The refusal used to leave no way to stop it.
  const stopRun = $(w, '.plan-bar-run button');
  assert.equal(stopRun.textContent, 'Stop');
  // Bug it catches: refusedRetry lived on dr.note, so a refused stop or switching screens/editing the draft cleared
  // dr.note and hid Stop behind Retry last turn again.
  const prevFetch = w.fetch;
  let failStop = true;
  w.fetch = (url, opt) => {
    if (failStop && opt && url.endsWith('/stop')) {
      w.planPosts.push({ url, body: JSON.parse(opt.body) });
      failStop = false;
      return Promise.resolve({ ok: false, status: 500, text: () => Promise.resolve('stop failed temporarily') });
    }
    return prevFetch(url, opt);
  };
  stopRun.click();
  await settle(); await settle();
  assert.equal($(w, '.plan-bar-run button').textContent, 'Stop', 'Stop stays available after a refused stop');
  // Switching to All Plans and editing the brief clears dr.note, yet Stop must stay visible on reopen.
  $(w, '#plan-back').click();
  const brief = $(w, '#plan-brief');
  brief.value = 'edit'; brief.dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '#plan-resume-' + PLAN.id).click();
  assert.equal($(w, '.plan-bar-run button').textContent, 'Stop', 'Stop stays available after screen switch and draft edit');
  $(w, '.plan-bar-run button').click();
  await settle(); await settle();
  assert.equal(w.planPosts.at(-1).url, `api/plans/${PLAN.id}/stop`);
  assert.equal(w.planPosts.at(-1).body.run, live.run);
  assert.equal(w.planPosts.at(-1).body.rev, PLAN.planRev);
});
