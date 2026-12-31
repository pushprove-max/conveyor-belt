// SPDX-License-Identifier: Apache-2.0
// Board jsdom tests for Plan Design Mode element picker (parts/plan-picker.js).
import assert from 'node:assert/strict';
import { deliver, settle, full, cases, advance } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const SHA_A = 'a'.repeat(64);
const SHA_B = 'b'.repeat(64);
const MOCK_HTML = [
  '<!doctype html>',
  '<html><body>',
  '<button>Confirm order</button>',
  '<div class="tab"',
  ' role="tab">Overview</div>',
  '<script>el.innerHTML = "<button>Script only</button>"</script>',
  '</body></html>',
].join('\n');

const PLAN = {
  id: '0123456789ab',
  planRev: 2,
  cli: 'claude',
  model: 'claude-opus-5-5',
  effort: 'high',
  planusd: 5,
  state: 'done',
  run: 1,
  created: '2026-12-08T05:00:00Z',
  updated: '2026-12-08T05:01:00Z',
  reason: '',
  spent: 0.12,
  batchFresh: true,
  saved: { decision: true, filed: false, mockup: true, review: false },
  mockups: [{ name: 'checkout-v1.html', sha256: SHA_A }],
  batch: [
    {
      at: 1,
      title: 'Checkout UI',
      body: '## What customers or staff will see\nShows confirm button.\n\nMockup lines: M3-5\n\n## Done when\n- Button works.',
      ui: true,
      mockupLines: 'Mockup lines: M3-5',
      mockupRanges: [[3, 5]],
      batchMockup: 'checkout-v1.html',
      batchMockupSha: SHA_A,
      seen: 'change',
      section: 'Shows confirm button.',
      approved: false,
      benefit: 'ok',
    },
  ],
};

function installPorts(w) {
  const sent = [];
  w.MessageChannel = class FakeMessageChannel {
    constructor() {
      this.port1 = { postMessage: (msg) => sent.push(msg), close: () => {} };
      this.port2 = {};
    }
  };
  return sent;
}

async function openDraft(plan, sourceText = MOCK_HTML, deferSource = false) {
  const w = v2({ query: '?tab=plan' }), origFetch = w.fetch;
  const sent = installPorts(w);
  let curPlan = plan;
  let resolveSource = null;
  const posts = [];
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([curPlan]) });
  w.fetch = (url, opt) => {
    if (opt?.method === 'POST') {
      posts.push({ url, body: JSON.parse(opt.body) });
      return Promise.resolve({ ok: true, status: 202, text: () => Promise.resolve(`{"plan":"${PLAN.id}","run":2,"runId":"${PLAN.id}.2"}`) });
    }
    if (url.startsWith(`api/plans/${PLAN.id}/draft?`)) {
      return Promise.resolve({
        ok: true,
        status: 200,
        json: async () => ({ rev: curPlan.planRev, markdown: '# Plan\nBody.', mockup: curPlan.batch?.[0]?.batchMockup || '', issues: [{ title: 'Checkout UI', body: 'Body.' }] }),
      });
    }
    if (url.startsWith('plan/mockup?') && url.includes('source=1')) {
      const resp = {
        ok: true,
        status: 200,
        headers: new w.Headers({ 'Content-Type': 'text/plain; charset=utf-8' }),
        text: async () => sourceText,
      };
      return deferSource ? new Promise((r) => { resolveSource = () => r(resp); }) : Promise.resolve(resp);
    }
    return origFetch(url, opt);
  };
  deliver(w, full());
  await settle(); await settle();
  $(w, '.saved-card .btn-primary').click();
  $(w, '#plan-document').click();
  await settle(); await settle();
  return { w, sent, posts, resolveSource: () => resolveSource?.(), setPlan: (p) => { curPlan = p; } };
}

function sendMsg(w, frame, data, origin = 'null', source = frame.contentWindow) {
  w.dispatchEvent(new w.MessageEvent('message', { data, origin, source }));
}

// Bug it catches: plan-picker.js accepting spoofed messages from another window, a non-null origin, a wrong channel
// token or digest, or an unbounded/malformed payload; or adding allow-same-origin to the preview iframe sandbox.
test('validateMessage enforces event.source, null origin, token, digest and bounded payload schema', async () => {
  const { w } = await openDraft(PLAN);
  const frame = $(w, 'iframe.plan-picker-frame');
  assert.equal(frame.getAttribute('sandbox'), 'allow-scripts');
  assert.ok(!frame.getAttribute('sandbox').includes('allow-same-origin'));
  const parsed = w.PLAN_PICKER.parseHash(frame.getAttribute('src').slice(frame.getAttribute('src').indexOf('#')));
  assert.ok(parsed && /^[0-9a-f]{32}$/.test(parsed.token) && parsed.digest === SHA_A);
  const session = { frame, token: parsed.token, digest: SHA_A };
  const ok = { type: 'cb-pick-select', token: parsed.token, digest: SHA_A, line: 3, n: 1, tag: 'button', label: 'Confirm order' };
  assert.deepEqual(JSON.parse(JSON.stringify(w.PLAN_PICKER.validateMessage({ source: frame.contentWindow, origin: 'null', data: ok }, session))),
    { type: 'cb-pick-select', line: 3, n: 1, tag: 'button', label: 'Confirm order' });
  assert.equal(w.PLAN_PICKER.validateMessage({ source: w, origin: 'null', data: ok }, session), null, 'wrong source');
  assert.equal(w.PLAN_PICKER.validateMessage({ source: frame.contentWindow, origin: 'http://localhost', data: ok }, session), null, 'non-null origin');
  assert.equal(w.PLAN_PICKER.validateMessage({ source: frame.contentWindow, origin: 'null', data: { ...ok, token: '0'.repeat(32) } }, session), null, 'wrong token');
  assert.equal(w.PLAN_PICKER.validateMessage({ source: frame.contentWindow, origin: 'null', data: { ...ok, digest: SHA_B } }, session), null, 'wrong digest');
  assert.equal(w.PLAN_PICKER.validateMessage({ source: frame.contentWindow, origin: 'null', data: { ...ok, line: 0 } }, session), null, 'line below 1');
  assert.equal(w.PLAN_PICKER.validateMessage({ source: frame.contentWindow, origin: 'null', data: { ...ok, tag: 'BAD_TAG' } }, session), null, 'invalid tag');
  assert.equal(w.PLAN_PICKER.validateMessage({ source: frame.contentWindow, origin: 'null', data: { ...ok, label: 'x'.repeat(201) } }, session), null, 'oversized label');
  assert.equal(w.PLAN_PICKER.validateMessage({ source: frame.contentWindow, origin: 'null', data: { type: 'cb-pick-ready', token: parsed.token, digest: SHA_A, lines: ['bad'] } }, session), null, 'non-integer line list');
  w.PLAN_PICKER.disposeSession(PLAN.id);
});

// Bug it catches: element picks failing to match multi-line role="tab" control rows via their start-tag line, missing
// "Not in preview" labeling for script-drawn controls, losing stale-digest notes on mockup replacement, or auto-submitting
// Revise when appending notes.
test('syncs picks and control rows, marks script controls Not in preview, preserves stale notes and appends to Revise without submitting', async () => {
  const { w, sent, posts, setPlan } = await openDraft(PLAN);
  const frame = $(w, 'iframe.plan-picker-frame');
  const { token } = w.PLAN_PICKER.parseHash(frame.getAttribute('src').slice(frame.getAttribute('src').indexOf('#')));
  frame.dispatchEvent(new w.Event('load'));

  // Spoofed message must be ignored before the real ready event arrives.
  sendMsg(w, frame, { type: 'cb-pick-select', token: '0'.repeat(32), digest: SHA_A, line: 3, n: 1, tag: 'button', label: 'Spoof' });
  assert.equal($(w, '#plan-picker-comp-title').textContent, 'Select an element or control row to pin a note');

  // Ready reports lines 3 (button) and 4 (start tag of multi-line role="tab"); line 6 script-drawn button is absent.
  sendMsg(w, frame, { type: 'cb-pick-ready', token, digest: SHA_A, lines: [3, 4] });
  const row3 = $(w, '.plan-picker-ctl[data-line="3"]');
  const row5 = $(w, '.plan-picker-ctl[data-line="5"]');
  const row6 = $(w, '.plan-picker-ctl[data-line="6"]');
  assert.ok(row3 && row5 && row6);
  assert.equal(row5.dataset.from, '4', 'multi-line role="tab" exposes its start-tag line as data-from');
  assert.match(row6.textContent, /Not in preview/);
  assert.doesNotMatch(row3.textContent, /Not in preview/);

  // Picking stamped line 4 from iframe highlights row 5 (whose start tag is line 4).
  sendMsg(w, frame, { type: 'cb-pick-select', token, digest: SHA_A, line: 4, n: 2, tag: 'div', label: 'Overview' });
  assert.ok($(w, '.plan-picker-ctl[data-line="5"]').classList.contains('hl'));
  assert.match($(w, '#plan-picker-comp-title').textContent, /M5 div "Overview"/);

  // Clicking the script-drawn row clears preview highlight and allows pinning a note directly from the row.
  row6.click();
  assert.ok(sent.some((m) => m.type === 'clear-highlight'));
  assert.match($(w, '#plan-picker-comp-sub').textContent, /Not in preview/);
  const noteInput = $(w, '#plan-picker-note-input');
  noteInput.value = 'Show this on desktop';
  noteInput.dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '#plan-picker-pin').click();
  assert.match($(w, '#plan-picker-count').textContent, /^1 note$/);
  assert.match($(w, '.plan-picker-note').textContent, /M6 button "Script only"/);
  assert.ok(sent.some((m) => m.type === 'set-badges' && m.badges.length === 1 && m.badges[0].num === 1));

  // Toggle Interact / Design Mode (Pick) and mobile Preview / Notes switch.
  $(w, '#plan-picker-interact').click();
  assert.equal($(w, '.plan-picker-card').dataset.mode, 'interact');
  assert.ok(sent.some((m) => m.type === 'set-mode' && m.mode === 'interact'));
  $(w, '#plan-picker-pick').click();
  assert.equal($(w, '.plan-picker-card').dataset.mode, 'pick');
  $(w, '#plan-picker-tab-notes').click();
  assert.equal($(w, '.plan-picker-card').dataset.mobileTab, 'notes');

  // Idle poll redraw preserves the mounted iframe node without disconnecting or replacing it.
  advance(w, 30000);
  await settle(); await settle();
  assert.equal($(w, 'iframe.plan-picker-frame'), frame);

  // Replacing mockup digest marks earlier note stale instead of dropping it.
  const nextPlan = {
    ...PLAN,
    planRev: 3,
    mockups: [{ name: 'checkout-v2.html', sha256: SHA_B }],
    batch: [{ ...PLAN.batch[0], batchMockup: 'checkout-v2.html', batchMockupSha: SHA_B }],
  };
  setPlan(nextPlan);
  advance(w, 30000);
  await settle(); await settle();
  assert.equal(w.document.querySelectorAll('.plan-picker-note').length, 1, 'earlier note must not be dropped');
  assert.ok($(w, '.plan-picker-note').classList.contains('is-stale'));
  assert.match($(w, '.plan-picker-note').textContent, new RegExp(`Stale \\(${SHA_A.slice(0, 8)}\\)`));

  // Add 1 note to Revise appends formatted text without auto-submitting POST /draft.
  $(w, '#plan-picker-add-revise').click();
  const revise = $(w, '#plan-revise-input');
  assert.match(revise.value, new RegExp(`- M6 button "Script only" \\(checkout-v1\\.html, stale ${SHA_A.slice(0, 8)}\\): Show this on desktop`));
  assert.equal($(w, '#plan-revise-send').disabled, false);
  assert.equal(posts.length, 0, 'Add N notes to Revise must never auto-submit');

  // Removing the note empties the list and disables Add 0 notes to Revise.
  $(w, '.plan-picker-note button').click();
  assert.match($(w, '#plan-picker-count').textContent, /^0 notes$/);
  assert.equal($(w, '#plan-picker-add-revise').disabled, true);
  w.PLAN_PICKER.disposeSession(PLAN.id);
});

// Bug it catches: pre-draft plans (batch: null, filing: null) staying stuck on "Reading the mockup" after readDoc()
// resolves (E1), and structural paint() redraws detaching/reloading the mounted picker iframe (E2).
test('pre-draft plan repaints after readDoc resolves without detaching the mounted picker iframe', async () => {
  const preDraft = {
    ...PLAN,
    batch: null,
    filing: null,
    batchFresh: false,
    mockups: [{ name: 'checkout-v1.html', sha256: SHA_A }],
  };
  const { w, resolveSource } = await openDraft(preDraft, MOCK_HTML, true);
  const frame = $(w, 'iframe.plan-picker-frame');
  assert.match($(w, '.plan-picker-ctls').textContent, /Reading the mockup/);

  let detachCount = 0;
  const obs = new w.MutationObserver((recs) => {
    for (const r of recs) {
      for (const n of r.removedNodes) {
        if (n === frame || (n && typeof n.contains === 'function' && n.contains(frame))) detachCount += 1;
      }
    }
  });
  obs.observe(w.document.body, { childList: true, subtree: true });
  try {
    resolveSource();
    await settle(); await settle();
    obs.takeRecords().forEach((r) => {
      for (const n of r.removedNodes) {
        if (n === frame || (n && typeof n.contains === 'function' && n.contains(frame))) detachCount += 1;
      }
    });
    assert.ok($(w, '.plan-picker-ctl[data-line="3"]'), 'control rows repaint once readDoc resolves on pre-draft plan');
    assert.ok($(w, '.plan-picker-ctl[data-line="5"]'));
    assert.equal($(w, 'iframe.plan-picker-frame'), frame);
    assert.equal(frame.isConnected, true);
    assert.equal(detachCount, 0, 'structural redraw must keep picker iframe connected without detaching it');
  } finally {
    obs.disconnect();
    w.PLAN_PICKER.disposeSession(preDraft.id);
  }
});

// Bug it catches: pinning a note from a multi-line role="tab" row omitting start-tag line `from` in set-badges (E3),
// keeping the old mockup's selection after digest replacement (E4), and counting stale notes on the new mockup's row (E5).
test('uses start-tag line for multi-line badges, clears selection on digest change and excludes stale notes from row counts', async () => {
  const { w, sent, setPlan } = await openDraft(PLAN);
  const frame = $(w, 'iframe.plan-picker-frame');
  const { token } = w.PLAN_PICKER.parseHash(frame.getAttribute('src').slice(frame.getAttribute('src').indexOf('#')));
  frame.dispatchEvent(new w.Event('load'));
  sendMsg(w, frame, { type: 'cb-pick-ready', token, digest: SHA_A, lines: [3, 4] });

  // E3: Pin a note from multi-line role="tab" row M5 (start-tag line 4) and verify set-badges uses line 4.
  $(w, '.plan-picker-ctl[data-line="5"]').click();
  const noteInput = $(w, '#plan-picker-note-input');
  noteInput.value = 'Adjust tab spacing';
  noteInput.dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '#plan-picker-pin').click();
  const badgeMsg = [...sent].reverse().find((m) => m.type === 'set-badges');
  assert.ok(badgeMsg && badgeMsg.badges.length === 1);
  assert.equal(badgeMsg.badges[0].line, 4, 'multi-line role="tab" badge must target its start-tag line');

  // Keep a note on line 6 and keep line 6 selected while replacing mockup v1 with v2.
  const row6 = $(w, '.plan-picker-ctl[data-line="6"]');
  row6.click();
  noteInput.value = 'Check script control';
  noteInput.dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '#plan-picker-pin').click();
  assert.match($(w, '.plan-picker-ctl[data-line="6"]').textContent, /1 note/);
  noteInput.value = 'Unpinned draft';
  noteInput.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.equal($(w, '#plan-picker-pin').disabled, false);

  const nextPlan = {
    ...PLAN,
    planRev: 3,
    mockups: [{ name: 'checkout-v2.html', sha256: SHA_B }],
    batch: [{ ...PLAN.batch[0], batchMockup: 'checkout-v2.html', batchMockupSha: SHA_B }],
  };
  setPlan(nextPlan);
  advance(w, 30000);
  await settle(); await settle();

  // E4: Selection from v1 must be cleared on v2 so Pin note cannot stamp v2's digest onto v1's anchor.
  assert.equal($(w, '#plan-picker-comp-title').textContent, 'Select an element or control row to pin a note');
  assert.equal($(w, '#plan-picker-pin').disabled, true);

  // E5: Stale v1 note on line 6 stays in the notes list, but does not replace v2 row 6's chip with "1 note".
  assert.equal(w.document.querySelectorAll('.plan-picker-note.is-stale').length, 2);
  const v2Row6 = $(w, '.plan-picker-ctl[data-line="6"]');
  assert.doesNotMatch(v2Row6.textContent, /1 note/);
  assert.match(v2Row6.textContent, /No issue/);
  w.PLAN_PICKER.disposeSession(PLAN.id);
});
