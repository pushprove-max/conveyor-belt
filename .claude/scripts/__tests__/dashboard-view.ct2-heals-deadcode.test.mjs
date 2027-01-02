// SPDX-License-Identifier: Apache-2.0
// Dead Code pane in the Code Audits hub (parts/heals-deadcode.js, panels/index.js):
// verifies shared registry loading, Test-only and Unreferenced filter chips, Checked callout,
// and that both File held and File & queue submit through the registered deadcode-audit actions.
import assert from 'node:assert/strict';
import { advance, cases, cssAt, full, settle, tick } from './dashboard-view.helpers.mjs';
import { key, live, snap } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const id = '0123456789ab';
const finding = (kind, condition, cardN, withCaller = false) => ({
  pairId: kind + ':' + String(cardN).repeat(16), condition, cardN, scanId: id,
  kind: kind === 'orphan-module' ? 'File' : 'Function',
  fix: withCaller ? 'MOVE-TO-TESTS' : 'DELETE',
  summary: `Dead ${kind} ${cardN}`,
  checked: 'No live references across repository',
  site: { path: `src/m${cardN}.py`, startLine: 1, endLine: 2, quote: `def dead_${cardN}(): return ${cardN}` },
  ...(withCaller ? { caller: { path: `tests/test_m${cardN}.py`, startLine: 4, endLine: 4, quote: `dead_${cardN}()` } } : {}),
  card: { title: `Remove dead ${cardN}`, body: `Remove dead_${cardN}.` },
});
const snapshot = (deadcode) => {
  const data = full();
  data.panels.declined.data.heals = [{ repo: 'sample', entries: [], dropped: [], areas: [], deadcode }];
  return data;
};

test('Dead Code shows the accepted wave before the 42 second snapshot without a second paid start', async () => {
  const stale = snapshot({ open: [] });
  const w = live({ query: '?tab=selfheals&view=deadcode&project=sample' }, stale);
  const pane = w.document.querySelector('.sh-pane-deadcode');
  const run = () => pane.querySelector('[data-act="deadcode-run"]');
  const question = () => pane.querySelector('.sh-audit-confirm');
  const controls = () => pane.querySelector('.vfy-scanbar').cloneNode(true);
  const states = [controls()];
  assert.equal(pane.textContent.match(/Find test-only helpers/g)?.length, 1);
  let answer;
  w.replies = { control: new Promise(resolve => { answer = resolve; }) };
  run().focus();
  const target = run();
  // jsdom dispatches Enter but leaves the native button's default click to the test.
  const enter = button => {
    button.focus();
    assert.equal(key(w, 'Enter', button), true, 'the Board must not intercept Enter');
    button.click();
  };
  enter(target);
  await settle();
  assert.equal(w.document.activeElement, target);
  assert.match(question().textContent, /All areas.*Tests model.*wave/);
  states.push(controls());
  advance(w, 6000);
  assert.equal(question().hidden, false);
  enter(question().querySelector('button'));
  assert.equal(w.document.activeElement, target);
  assert.equal(question().hidden, true);
  target.click();
  await settle();
  // A snapshot must not redirect the next area edit to detached confirmation controls.
  snap(w, snapshot({ open: [finding('orphan-module', 'Unreferenced', 1)] }));
  assert.equal(question().hidden, false);
  const area = pane.querySelector('[data-act="deadcode-area"]');
  area.value = 'src';
  area.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.equal(question().hidden, true);
  assert.equal(run().getAttribute('aria-pressed'), 'false');
  // A retained Run button must confirm the latest default before sending a start without --model.
  const updated = snapshot({ open: [] });
  updated.panels.declined.data.heals[0].testsSeat = { cli: 'codex', model: 'updated-model', effort: 'high' };
  snap(w, updated);
  w.previewReply = { ok: true, status: 200, json: async () => ({
    previewId: null, action: 'deadcode-audit', commit: 'ce81341000000000000000000000000000000000',
    area: 'src', cli: 'codex', model: 'updated-model', effort: 'high', fallbacks: [], skeptic: null,
    coverage: { scannedFiles: 12, handledGroups: 0, remainingCandidates: 2, remainingGroups: 2, batchCount: 1 },
    cost: { state: 'unknown', usd: null, reason: 'No comparable runs yet.', uncertainty: 'Retries and fallbacks can add extra calls.' },
  }) };
  target.click();
  await settle();
  assert.match(question().textContent, /src.*codex:updated-model:high/);
  assert.equal(w.posts.length, 0);
  const start = w.clock, trace = [], fetch = w.fetch;
  const wave = { id, state: 'running', start: new Date(start).toISOString(), batch: 1, batches: 3,
    coverage: { scannedFiles: 12, submittedPairs: 5 } };
  let status = wave;
  w.fetch = async (url, opts) => {
    if (url !== 'api/audit-findings?repo=sample&audit=deadcode&status=progress&id=' + id) return fetch(url, opts);
    trace.push(w.clock - start);
    return status ? { ok: true, json: async () => ({ run: status }) } : { ok: false, text: async () => 'Host offline' };
  };
  enter(target);
  assert.match(pane.textContent, /Starting/);
  advance(w, 2560);
  answer({ ok: true, status: 200, text: async () => id });
  await settle();
  assert.match(pane.querySelector('.sh-audit-wait').textContent, /Started/);
  assert.equal(run().disabled, true);
  run().click();
  states.push(controls());
  tick(w, 440);
  await settle();
  assert.deepEqual(trace, [3000]);
  assert.match(pane.textContent, /Reviewing wave 1 of 3….*5 pairs submitted/s);
  assert.doesNotMatch(pane.querySelector('.audit-coverage').textContent, /Wave 1 of 3|12 files scanned/);
  assert.equal(w.clock - start, 3000, 'Stop and the first wave are visible at publication');
  assert.deepEqual(w.posts.map(p => p.body), [{ action: 'deadcode-audit', args: ['--area', 'src'], repo: 'sample' }]);
  snap(w, stale);
  assert.ok(pane.querySelector('[data-act="deadcode-stop"]'));
  assert.equal(pane.querySelector('.sh-audit-wait'), null);
  status = null;
  tick(w, 1000);
  await settle();
  tick(w, 100);
  assert.match(pane.textContent, /Status unavailable\. Host offline\. No new progress reported/);
  status = { ...wave, id: 'aaaaaaaaaaaa', state: 'done' };
  tick(w, 1000);
  await settle();
  assert.ok(pane.querySelector('[data-act="deadcode-stop"]'));
  status = wave;
  tick(w, 36900);
  await settle();
  snap(w, snapshot({ run: wave }));
  status = { id, state: 'failed' };
  tick(w, 60000);
  assert.match(pane.querySelector('.audit-age').textContent, /No new progress reported/);
  assert.doesNotMatch(pane.textContent, /Status unavailable/);
  await settle();
  assert.match(pane.textContent, /Waiting for saved results/);
  assert.equal(run().disabled, true, 'a paid restart must wait for checkpoint compatibility');
  assert.doesNotMatch(run().textContent, /Start new audit/);
  const reads = trace.length;
  tick(w, 60000);
  assert.equal(trace.length, reads);
  snap(w, snapshot({ run: status, open: [finding('orphan-module', 'Unreferenced', 1)] }));
  assert.doesNotMatch(pane.textContent, /Waiting for saved results/);
  assert.equal(run().disabled, false);
  states.push(controls());
  // jsdom can check wrapping and width constraints but has no layout engine.
  const style = w.document.createElement('style');
  w.document.head.append(style);
  pane.replaceChildren(...states);
  for (const width of [1280, 660, 390]) {
    style.textContent = cssAt(width);
    for (const row of pane.querySelectorAll('.vfy-scan-row, .sh-audit-confirm:not([hidden]), .sh-audit-wait')) {
      assert.equal(w.getComputedStyle(row).flexWrap, 'wrap', `${row.className} at ${width}px`);
    }
    for (const b of pane.querySelectorAll('.btn')) {
      const css = w.getComputedStyle(b);
      assert.equal(css.maxWidth, '100%', `${b.textContent} at ${width}px`);
      assert.equal(css.whiteSpace, 'normal', `${b.textContent} at ${width}px`);
    }
  }
  style.remove();
});

// Bug it catches: heals-deadcode.js missing from DASH_CODE_AUDITS/DASH_PARTS, broken Test-only or Unreferenced chips,
// or File held / File & queue missing or submitting under the wrong action prefix.
test('Dead Code loads from shared registry, filters Test-only/Unreferenced chips, and exposes File held and File & queue', async () => {
  const w = live({ query: '?tab=selfheals&view=deadcode&project=sample' }, snapshot({ open: [] }));
  const get = (selector) => w.document.querySelector(selector);
  const act = (name) => get(`[data-act="deadcode-${name}"]`);
  const badge = () => get('#subribbon [data-sub="audits"] .sub-count').textContent;
  const pillBadge = () => get('.sh-audits-hub [data-audit="deadcode"] .chip').textContent;
  const post = async (name, action, args, reply) => {
    const button = act(name);
    if (reply) {
      w.reply = { ok: true, status: 200, text: async () => reply };
      button.click();
      await settle();
      assert.equal(w.posts.length, 0, name + ' must arm before posting');
    }
    button.click();
    await settle();
    await settle();
    assert.deepEqual(w.posts.splice(0).map(p => p.body), [{ action, args, repo: 'sample' }]);
  };

  // Legacy ?view=deadcode resolves into Code Audits hub via shared DASH_CODE_AUDITS registry.
  const u = new URL(w.location.href);
  assert.equal(u.searchParams.get('view'), 'audits');
  assert.equal(u.searchParams.get('audit'), 'deadcode');
  assert.equal(get('.sh-audits-hub [data-audit="deadcode"]').getAttribute('aria-selected'), 'true');
  assert.equal(get('.sh-pane-deadcode').hidden, false);

  await post('run', 'deadcode-audit', [], id);
  w.ACT_FEEDBACK.clear('deadcode-audit:sample:start');
  snap(w, snapshot({ run: { id, state: 'running' } }));
  assert.equal(badge(), 'LIVE');
  assert.equal(pillBadge(), 'LIVE');
  await post('stop', 'deadcode-audit-stop', [id], id);

  const testOnly = finding('test-only-symbol', 'Test-only', 1, true);
  const unref = finding('unreferenced-symbol', 'Unreferenced', 2, false);
  const orphan = finding('orphan-module', 'Unreferenced', 3, false);
  snap(w, snapshot({ run: { id, state: 'done' }, open: [testOnly, unref, orphan], filed: [], dismissed: [] }));
  assert.equal(get('.sh-pane-deadcode').closest('.panel').querySelector('.panel-rows').textContent, '');
  assert.match(get('.sh-pane-deadcode .vfy-scanbar').textContent, /View findings/);
  assert.equal(badge(), '3');
  assert.equal(pillBadge(), '3');

  // Test-only filter chip keeps only test-only findings and shows Checked + Test caller.
  get('.sh-pane-deadcode [data-cond="Test-only"]').click();
  assert.deepEqual(Array.from(w.document.querySelectorAll('.sh-pane-deadcode .sh-ssot-row'), el => el.dataset.pair), [testOnly.pairId]);
  assert.match(get('.sh-pane-deadcode .sh-ssot-detail').textContent, /Checked: No live references across repository.*Dead site.*Test caller/s);

  // Both File held and File & queue are exposed, enabled, and submit through deadcode-file.
  act('open').click();
  assert.equal(act('file-held').disabled, false);
  assert.equal(act('file-queue').disabled, false);
  await post('file-held', 'deadcode-file', [id, '--cards', '1', '--prio', 'P2', '--held'], 'Card 1, wave 1: #41');

  // Unreferenced filter chip keeps only unreferenced-symbol and orphan-module findings, sorted by pairId.
  get('.sh-pane-deadcode [data-cond="Unreferenced"]').click();
  assert.deepEqual(Array.from(w.document.querySelectorAll('.sh-pane-deadcode .sh-ssot-row'), el => el.dataset.pair), [orphan.pairId, unref.pairId]);
  act('open').click();
  assert.equal(act('file-queue').disabled, false);
  await post('file-queue', 'deadcode-file', [id, '--cards', '3', '--prio', 'P3', '--queue'], 'Card 3, wave 1: #42');
});

// Bug it catches (#4956): Code Audit summary dumped all counters, "1 groups", "1 pairs", unqualified 100%,
// and stored open findings into one flat paragraph instead of a concise outcome with Review details.
test('Dead Code summary reproduces the 81-group example, keeps details behind disclosure, and preserves state on refresh', () => {
  const start = '2027-01-01T12:00:00Z', end = '2027-01-01T12:00:25Z';
  const coverage = {
    scannedFiles: 1200,
    candidateGroupsTotal: 81,
    handledGroups: 80,
    includedGroups: 1,
    submittedPairs: 1,
    reviewedGroups: 1,
    remainingGroups: 0,
    reviewedPairs: 1,
    remainingPairs: 0,
    truncated: false,
    skipped: { binary: 60, generated: 5, tooLarge: 1, vendored: 149 },
  };
  const run = { id, state: 'done', start, end, findingCount: 0, coverage };
  const w = live({ query: '?tab=selfheals&view=deadcode&project=sample' }, snapshot({ run, open: [], filed: [], dismissed: [] }));
  const box = () => w.document.querySelector('.sh-pane-deadcode .audit-coverage');
  const collapsed = () => Array.from(box().children).filter(el => el.tagName !== 'DETAILS').map(el => el.textContent).join(' ');
  const details = () => box().querySelector('details.audit-coverage-details');
  const groups = () => Object.fromEntries(Array.from(details().querySelectorAll('.audit-coverage-group'), g => [
    g.querySelector('.audit-coverage-group-title').textContent,
    Object.fromEntries(Array.from(g.querySelectorAll('.audit-coverage-row'), r => [
      r.querySelector('dt').textContent,
      r.querySelector('dd').textContent,
    ])),
  ]));

  assert.equal(details().open, false, 'Review details starts collapsed');
  assert.equal(box().querySelector('.audit-coverage-title').textContent, 'No findings in this run');
  assert.equal(box().querySelector('.audit-coverage-line').textContent, 'Reviewed 1 group. Of 81 eligible groups, 80 were already handled.');
  assert.match(box().querySelector('.audit-coverage-meta').textContent, /1,200 files scanned.*Under a minute/);
  assert.equal(collapsed().match(/1,200 files scanned/g)?.length, 1);
  assert.equal(collapsed().match(/Under a minute/g)?.length, 1);
  assert.doesNotMatch(collapsed(), /1 groups|1 pairs|100%|stored open|Binary|Vendored|Eligible groups/);
  assert.equal(w.document.querySelector('.sh-pane-deadcode .state-empty').textContent, 'No open dead code findings.');
  assert.match(w.document.querySelector('.sh-pane-deadcode .vfy-kpis').textContent, /Open Verified.*0/);

  assert.deepEqual(groups(), {
    Groups: {
      'Eligible groups': '81',
      'Already handled': '80',
      'Selected this run': '1',
      'Reviewed this run': '1',
      'Remaining': '0',
    },
    Pairs: {
      'Submitted this run': '1',
      'Reviewed': '1',
      'Remaining': '0',
    },
    'File exclusions': {
      Binary: '60',
      Generated: '5',
      'Too large': '1',
      Vendored: '149',
    },
  });

  // Keyboard focus and open state survive live refresh (app-parts.js patch).
  const sum = details().querySelector('summary');
  sum.focus();
  assert.equal(w.document.activeElement, sum);
  details().open = true;
  snap(w, snapshot({ run: { ...run, findingCount: 1 }, open: [finding('orphan-module', 'Unreferenced', 1)], filed: [], dismissed: [] }));
  assert.equal(details().open, true, 'Review details stays open across live refresh');
  assert.equal(w.document.activeElement, details().querySelector('summary'), 'summary keeps focus across live refresh');
  assert.equal(box().querySelector('.audit-coverage-title').textContent, '1 finding in this run');
  assert.doesNotMatch(box().textContent, /stored open/);
  assert.match(w.document.querySelector('.sh-pane-deadcode .vfy-kpis').textContent, /Open Verified.*1/);

  // Singular/many and multiple pairs per group.
  snap(w, snapshot({
    run: {
      id, state: 'done', start, end, findingCount: 2,
      coverage: {
        scannedFiles: 1, candidateGroupsTotal: 4, handledGroups: 1, includedGroups: 3,
        submittedPairs: 7, reviewedGroups: 3, remainingGroups: 0, reviewedPairs: 7, remainingPairs: 0,
        truncated: false, skipped: {},
      },
    },
    open: [], filed: [], dismissed: [],
  }));
  assert.equal(box().querySelector('.audit-coverage-title').textContent, '2 findings in this run');
  assert.equal(box().querySelector('.audit-coverage-line').textContent, 'Reviewed 3 groups (7 pairs). Of 4 eligible groups, 1 was already handled.');
  assert.match(box().querySelector('.audit-coverage-meta').textContent, /1 file scanned/);

  // Truncated audit keeps file exclusion counts inside Review details with no wrong location note or banner duplicate.
  snap(w, snapshot({
    run: {
      id, state: 'done', start, end, findingCount: 0,
      coverage: {
        scannedFiles: 12, candidateGroupsTotal: 4, handledGroups: 0, includedGroups: 2,
        submittedPairs: 2, reviewedGroups: 2, remainingGroups: 0, reviewedPairs: 2, remainingPairs: 0,
        truncated: true, truncationReason: 'max_bytes', skipped: { binary: 1 },
      },
    },
    open: [], filed: [], dismissed: [],
  }));
  assert.equal(groups()['File exclusions'].Binary, '1');
  assert.doesNotMatch(details().textContent, /above|coverage notice/i);
  assert.match(box().querySelector('.audit-coverage-meta').textContent, /12 files scanned/);
  assert.equal(w.document.querySelector('.sh-pane-deadcode .state-empty').textContent, 'No open dead code findings.');
  const trunc = w.document.querySelector('.sh-pane-deadcode .sh-ssot-trunc-text').textContent;
  assert.doesNotMatch(trunc, /12 scanned files|binary/i);

  // Resumed audit must not credit saved findings or saved group reviews solely to the latest run.
  snap(w, snapshot({
    run: {
      id, state: 'done', start, end, resumedFrom: 'aaaaaaaaaaaa', findingCount: 1,
      coverage: {
        scannedFiles: 12, candidateGroupsTotal: 3, handledGroups: 0, includedGroups: 1,
        submittedPairs: 1, reviewedGroups: 3, remainingGroups: 0, reviewedPairs: 3, remainingPairs: 0,
        truncated: false, skipped: {},
      },
    },
    open: [], filed: [], dismissed: [],
  }));
  assert.equal(box().querySelector('.audit-coverage-title').textContent, '1 finding in the continued audit');
  assert.equal(box().querySelector('.audit-coverage-line').textContent, 'Reviewed 3 groups, including saved.');
  assert.doesNotMatch(box().textContent, /in this run|Reviewed this run/);
  assert.equal(groups().Groups['Reviewed (including saved)'], '3');
  assert.equal(groups().Pairs['Submitted this run'], '1');
  assert.equal(groups().Pairs['Reviewed (including saved)'], '3');

  // jsdom has no layout engine and browser tests are forbidden, so these checks verify CSS wrapping
  // and overflow declarations only (not rendered clipping or scrollWidth).
  const style = w.document.createElement('style');
  w.document.head.append(style);
  for (const width of [1280, 660, 390]) {
    style.textContent = cssAt(width);
    for (const isOpen of [false, true]) {
      details().open = isOpen;
      const boxCss = w.getComputedStyle(box());
      assert.equal(boxCss.minWidth, '0px', `audit-coverage min-width at ${width}px open=${isOpen}`);
      assert.equal(boxCss.overflowWrap, 'anywhere', `audit-coverage overflow-wrap at ${width}px open=${isOpen}`);
      for (let anc = box().parentElement; anc && anc !== w.document.body; anc = anc.parentElement) {
        const ancCss = w.getComputedStyle(anc);
        // .page-panel is the Board's rounded shell frame (ct-shell.css), not a summary container.
        if (!anc.classList.contains('page-panel')) {
          assert.ok(!['hidden', 'clip'].includes(ancCss.overflowX),
            `ancestor ${anc.className} must not clip horizontally (got ${ancCss.overflowX}) at ${width}px`);
        }
        assert.notEqual(ancCss.whiteSpace, 'nowrap', `ancestor ${anc.className} must not prevent wrap at ${width}px`);
      }
      if (isOpen) {
        const gridCss = w.getComputedStyle(box().querySelector('.audit-coverage-groups'));
        assert.match(gridCss.gridTemplateColumns, /min\(100%,\s*200px\)/, `responsive grid at ${width}px`);
        const ddCss = w.getComputedStyle(box().querySelector('.audit-coverage-row dd'));
        assert.equal(ddCss.fontVariantNumeric, 'tabular-nums', `aligned tabular numbers at ${width}px`);
        assert.equal(ddCss.textAlign, 'right', `right-aligned numbers at ${width}px`);
      }
    }
  }
  style.remove();
});
