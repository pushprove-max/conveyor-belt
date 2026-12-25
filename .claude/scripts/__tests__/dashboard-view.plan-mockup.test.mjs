// SPDX-License-Identifier: Apache-2.0
// The run banner during a mockup run.
import assert from 'node:assert/strict';
import { deliver, settle, full, cases, advance, tick, T0, cssRule } from './dashboard-view.helpers.mjs';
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
    if (opt?.method === 'POST' && /^api\/plans\/[0-9a-f]{12}\//.test(url)) {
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
test('Full size skips missing previews and Choose saves the displayed option, not the opener', async () => {
  const w = await page({ ...PLAN, decisionNames: ['store'], decisions: [{ id: 'D1', title: 'Store', options: [
    { id: 'A', name: 'Files', visualHtml: '<b>Files</b>' }, { id: 'B', name: 'Table' },
    { id: 'C', name: 'Cache', visualHtml: '<b>Cache</b>' },
  ] }] });
  $(w, '#plan-opt-zoom-A').click();
  const dialog = $(w, 'dialog.opt-preview-modal[open]'), frame = dialog.querySelector('iframe');
  const prev = $(w, '#plan-preview-prev'), next = $(w, '#plan-preview-next');
  assert.ok(prev.disabled);
  next.click();
  assert.ok(next.disabled && frame.srcdoc.endsWith('<b>Cache</b>'));
  assert.equal(frame.getAttribute('sandbox'), '');
  prev.click();
  assert.ok(frame.srcdoc.endsWith('<b>Files</b>'));
  next.click();
  const key = new w.KeyboardEvent('keydown', { key: '1', bubbles: true, cancelable: true });
  dialog.dispatchEvent(key);
  assert.equal(key.defaultPrevented, false, 'shell navigation must ignore the preview');
  assert.equal(w.planPosts.length, 0);
  $(w, '#plan-preview-choose').click();
  await settle();
  assert.equal(dialog.isConnected, false);
  assert.deepEqual(w.planPosts.map(({ body }) => [body.decision, body.option]), [['store', 'C']]);
});
test('run end refreshes the reply before the list changes without replacing the preview or losing typing', async () => {
  const w = await page({ ...PLAN, state: 'running', decisionNames: ['d1'],
    live: { kind: 'talk', run: PLAN.run, startedAt: new Date(T0).toISOString(), alive: true },
    decisions: [{ id: 'D1', title: 'Store', options: [{ id: 'A', name: 'File', visualHtml: '<b>File</b>' }, { id: 'B', name: 'Table' }] }] });
  await settle();
  const frame = $(w, '.opt-preview iframe'), field = $(w, '#plan-reply');
  assert.ok(frame);
  assert.equal(field.disabled, false);
  field.focus();
  field.value = 'Keep typing';
  field.dispatchEvent(new w.Event('input', { bubbles: true }));
  field.setSelectionRange(2, 4);
  assert.equal($(w, '#plan-send-reply').disabled, true);
  w.talkReply = () => ({ messages: [{ role: 'assistant', text: 'Another question?' }] });
  w.logReply = { events: [{ run: PLAN.run, kind: 'end', state: 'done' }], cursor: 1, more: false };
  advance(w, 2000);
  await settle(); await settle();
  assert.match($(w, '.plan-talk').textContent, /Another question/);
  assert.equal($(w, '.opt-preview iframe'), frame);
  const current = $(w, '#plan-reply');
  assert.equal(w.document.activeElement, current);
  assert.deepEqual([current.value, current.selectionStart, current.selectionEnd], ['Keep typing', 2, 4]);
});

test('a live mockup must count up without a refresh and block conflicting actions only until it ends', async () => {
  const idle = { ...PLAN, decisions: [{ id: 'D1', title: 'Store', options: [{ id: 'A', name: 'File' }, { id: 'B', name: 'Table' }] }] };
  const live = { run: 2, kind: 'mockup', startedAt: new Date(T0 - 62000).toISOString(),
    alive: true, lastOutputAt: new Date(T0 - 3000).toISOString(), usd: 0.61 };
  const w = await page({ ...idle, state: 'running', run: live.run, live });
  const bar = () => $(w, '.plan-bar-run').textContent;
  // jsdom converts ch to pixels without laying out the ticking label.
  for (const id of ['#plan-elapsed', '#plan-output-age']) {
    const clock = cssRule(id);
    assert.equal(clock['min-width'], '7ch', 'ticking must not shift the next label');
    assert.equal(clock['font-variant-numeric'], 'tabular-nums');
  }
  assert.ok(bar().includes('The mockup is being created · started ' + w.DASH_APP.stamp(T0 - 62000, { seconds: true })));
  assert.match(bar(), /1m 2s · process alive, last output 3 s ago · \$0\.61 so far/);
  tick(w, 1000);
  assert.match(bar(), /1m 3s · process alive, last output 4 s ago/);
  assert.equal($(w, '#plan-stage-3, #plan-change-text, #plan-mock-create'), null);
  const check = (selector, locked, idleTitle = '') => {
    const b = $(w, selector);
    assert.equal(b.disabled, locked, selector);
    assert.equal(b.title, locked ? 'This plan is running.' : idleTitle, selector);
  };
  const controls = (locked) => {
    for (const act of ['rename', 'copy', 'archive', 'delete']) check(`#plan-${act}-${PLAN.id}`, locked);
    check('#plan-dec-custom', locked);
    $(w, '#plan-back').click();
    const brief = $(w, '#plan-brief');
    brief.value = 'Check run lock';
    brief.dispatchEvent(new w.Event('input', { bubbles: true }));
    check('#plan-start', locked, 'Start planning (Cmd+Enter or Ctrl+Enter)');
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
  assert.equal(retry.textContent, 'Retry last turn Paid run');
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

// Bug it catches (review E1 of #3600): rebar() called syncSig() before a caller's paint(), stamping uncommitted
// dr.source / dr.record changes into view.renderSig so switching to New Idea or picking another issue while a bar note
// showed was skipped by paint().
test('switching source tabs or picking another issue while a start error note shows repaints the composer', async () => {
  const issues = [
    { number: 1, title: 'First issue', body: 'First body', labels: [] },
    { number: 2, title: 'Second issue', body: 'Second body', labels: [] },
  ];
  const d = full();
  d.panels.rules.data.modelSettings.builder.models.claude = [];
  const w = v2({ query: '?tab=plan' }), origFetch = w.fetch;
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([]) });
  w.fetch = (url, opt) => (url.startsWith('api/plans/issues?')
    ? Promise.resolve({ ok: true, json: async () => ({ issues }) })
    : origFetch(url, opt));
  deliver(w, d);
  await settle(); await settle();

  $(w, '#plan-src-issue').click();
  await settle(); await settle();
  $(w, '#gh-1').click();
  const refine = $(w, '#gh-refine-note');
  refine.value = 'Old note for #1';
  refine.dispatchEvent(new w.Event('input', { bubbles: true }));
  // Trigger a start refusal note in #plan-bar (planner has no allowed model for the selected CLI).
  $(w, '#plan-start').click();
  assert.match($(w, '#plan-bar').textContent, /not started/i, 'start error note is visible');

  // Picking issue #2 calls api.edited() -> rebar() then api.paint(): composer must switch to #2 and clear the note field.
  $(w, '#gh-2').click();
  assert.equal($(w, '#gh-sel-num').textContent, 'sample#2', 'issue selection repainted to sample#2');
  assert.equal($(w, '#gh-refine-note').value, '', 'refine note reset for newly picked issue');
  assert.equal($(w, '#gh-refine-note').labels[0].textContent, 'Refinement notes');
  assert.equal($(w, '#plan-bar').hidden, true, 'bar note cleared');

  // Trigger another start error note, then switch to New Idea: composer must show the prompt pane and activate New Idea.
  $(w, '#plan-start').click();
  assert.match($(w, '#plan-bar').textContent, /not started/i, 'start error note is visible before tab switch');
  $(w, '#plan-src-prompt').click();
  assert.equal($(w, '#composer-issue-pane'), null, 'issue pane removed after switching to New idea');
  assert.ok($(w, '#plan-brief'), 'prompt brief shown after switching to New idea');
  assert.equal($(w, '#plan-src-prompt').parentElement.getAttribute('role'), 'group');
  assert.equal($(w, '#plan-src-prompt').getAttribute('aria-pressed'), 'true');
  assert.equal($(w, '#plan-src-issue').getAttribute('aria-pressed'), 'false');

  // Typing in #plan-brief after a start error note clears the bar in place and keeps #plan-brief mounted on idle poll.
  const brief = $(w, '#plan-brief');
  brief.focus();
  brief.value = 'Draft';
  brief.dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '#plan-start').click();
  assert.match($(w, '#plan-bar').textContent, /not started/i);
  const briefAfter = $(w, '#plan-brief');
  briefAfter.focus();
  briefAfter.value = 'Keep mounted';
  briefAfter.dispatchEvent(new w.Event('input', { bubbles: true }));
  briefAfter.setSelectionRange(4, 4);
  assert.equal($(w, '#plan-bar').hidden, true);
  advance(w, 30000); await settle(); await settle();
  assert.equal($(w, '#plan-brief'), briefAfter, 'idle poll keeps #plan-brief mounted after rebar() cleared the note');
  assert.equal(w.document.activeElement, briefAfter, 'idle poll preserves focus on #plan-brief');
});

// Bug it catches (review E3 of #3600): reusePreviews moved the old iframe into a detached .plan-studio before
// el.replaceChildren(studio), disconnecting it from the document and causing browsers to reload srcdoc and flicker.
test('structural redraw on Decisions patches in place so unchanged preview iframes never disconnect from the document', async () => {
  const htmlA = '<style>.a{color:blue}</style><div class="a">Option A</div>';
  const htmlB1 = '<div class="b">B v1</div>';
  const htmlB2 = '<div class="b">B v2</div>';
  const make = (overrides = {}) => ({
    ...PLAN,
    decisions: [{ id: 'D-01', title: 'Store', options: [{ id: 'A', name: 'Files', visualHtml: htmlA }, { id: 'B', name: 'SQLite', visualHtml: htmlB1 }] }],
    decisionNames: ['d1'],
    ...overrides,
  });
  const w = await page(make());
  const frameA = $(w, '#plan-opt-A').closest('.opt-card').querySelector('.opt-preview iframe');
  const frameB = $(w, '#plan-opt-B').closest('.opt-card').querySelector('.opt-preview iframe');
  assert.ok(frameA && frameB, 'both preview iframes mounted');
  $(w, '#plan-opt-zoom-B').click();
  assert.equal($(w, '#plan-preview-choose').disabled, false);

  const mutations = [];
  const obs = new w.MutationObserver((recs) => mutations.push(...recs));
  obs.observe(w.document.body, { childList: true, subtree: true, attributes: true, attributeFilter: ['srcdoc', 'sandbox', 'inert'] });

  const next = make({
    planRev: 2,
    decisions: [{ id: 'D-01', title: 'Store', chosen: 'A', options: [{ id: 'A', name: 'Files', visualHtml: htmlA }, { id: 'B', name: 'SQLite', visualHtml: htmlB2 }] }],
  });
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([next]) });
  advance(w, 30000);
  await settle(); await settle();
  mutations.push(...obs.takeRecords());
  obs.disconnect();
  assert.ok($(w, '#plan-preview-choose').disabled, 'an old preview cannot save a replacement option after refresh');

  const reusedA = $(w, '#plan-opt-A').closest('.opt-card').querySelector('.opt-preview iframe');
  const updatedB = $(w, '#plan-opt-B').closest('.opt-card').querySelector('.opt-preview iframe');
  assert.equal(reusedA, frameA, 'unchanged iframe A keeps node identity');
  assert.equal(frameA.isConnected, true, 'unchanged iframe A stays connected');
  assert.equal(mutations.some((m) => Array.from(m.removedNodes).some((n) => n === frameA || n.contains(frameA))), false,
    'unchanged iframe A and its ancestors are never detached during structural redraw');
  assert.equal(mutations.some((m) => m.type === 'attributes' && m.target === frameA), false,
    'unchanged iframe A attributes are never mutated during structural redraw');
  assert.ok(reusedA.closest('.opt-card').classList.contains('chosen'), 'card A updates chosen class around kept iframe');
  assert.ok(reusedA.closest('.opt-card').querySelector('.badge-chosen'), 'card A shows Chosen badge around kept iframe');
  assert.equal(reusedA.getAttribute('sandbox'), '');
  assert.equal(reusedA.getAttribute('inert'), '');
  assert.ok(reusedA.srcdoc.endsWith(htmlA), 'visualHtml remains untouched inside sandboxed iframe');
  assert.notEqual(updatedB, frameB, 'changed option B replaces its iframe');
  assert.ok(updatedB.srcdoc.endsWith(htmlB2), 'updated iframe B carries new visualHtml');
});

// Bug it catches (review E4 of #3600): with the default "system" theme (no data-theme attribute), renderKey read only
// data-theme, so an OS prefers-color-scheme switch never redrew preview iframes on the next poll.
test('OS prefers-color-scheme change under system theme redraws preview iframes on the next poll', async () => {
  const html = '<div class="a">Option A</div>';
  const w = await page({
    ...PLAN,
    decisions: [{ id: 'D-01', title: 'Store', options: [{ id: 'A', name: 'Files', visualHtml: html }, { id: 'B', name: 'SQLite' }] }],
    decisionNames: ['d1'],
  });
  assert.equal(w.document.documentElement.dataset.theme, undefined, 'default theme is system (no data-theme)');
  const lightFrame = $(w, '#plan-opt-A').closest('.opt-card').querySelector('.opt-preview iframe');
  assert.match(lightFrame.srcdoc, /<meta name="color-scheme" content="light">/, 'initial preview uses light system scheme');

  const origMM = w.matchMedia;
  w.matchMedia = (q) => (q === '(prefers-color-scheme: dark)' ? { matches: true, addEventListener() {} } : origMM(q));
  advance(w, 30000);
  await settle(); await settle();
  const darkFrame = $(w, '#plan-opt-A').closest('.opt-card').querySelector('.opt-preview iframe');
  assert.notEqual(darkFrame, lightFrame, 'OS scheme switch replaces preview iframe with new theme');
  assert.match(darkFrame.srcdoc, /<meta name="color-scheme" content="dark">/, 'redrawn preview uses dark system scheme');
  assert.equal(darkFrame.getAttribute('sandbox'), '');
  assert.equal(darkFrame.getAttribute('inert'), '');
  assert.ok(darkFrame.srcdoc.endsWith(html), 'visualHtml remains untouched after theme redraw');

  // Subsequent idle poll under the same dark system scheme stays a no-op and keeps the iframe mounted.
  advance(w, 30000);
  await settle(); await settle();
  assert.equal($(w, '#plan-opt-A').closest('.opt-card').querySelector('.opt-preview iframe'), darkFrame,
    'unchanged dark system poll preserves preview iframe identity');
});
