// SPDX-License-Identifier: Apache-2.0
// The Rules panel's Landing & push rows (Send landed cards to, Merge pull request, Test before a push,
// and Approve visible changes; the group GitHub checks is parts/rules-github.js). Part of panels/rules.js, which asks
// for it by name (DASH_APP.use) before rules-rows; boot.js loads it before the panels.
(() => {
  'use strict';
  let S, row, seg, choice, button, send, draw, landNow, landKnown, PRMERGE, prNow, prKnown, pushCheckOn, pushActionsStatus, pushActionsSetup, suiteAgain;

  function openReleaseSuite() {
    S.ruleSet = 'testing';
    S.ruleFind = '';
    if (draw) draw();
    const target = document.querySelector('[data-rule="suite"]');
    if (target && typeof target.scrollIntoView === 'function') target.scrollIntoView({ block: 'center' });
  }

  const offLine = (on, text) => (on ? null : S.ctx.h('span', 'board-from rules-off', `off: ${text}`));
  const newer = (known) => (known ? null : S.ctx.h('span', 'board-from', 'needs a newer Conveyor'));

  function rulesLand(el, c) {
    const h = S.ctx.h;
    // Send landed cards to: Main pushes main to the default branch; Pull request pushes it to conveyor/landing and keeps one pull
    // request open into the default branch. The record's value, else the pack's (landNow).
    const land = landNow(c), landK = landKnown();
    const lMain = choice('Main', 'land-as-main', 'Send landed cards to:main', land === 'main', () => { if (land !== 'main') send('land-as', ['main'], null, ['land-as', ['pr']]); });
    const lPr = choice('Pull request', 'land-as-pr', 'Send landed cards to:one pull request', land === 'pr', () => { if (land !== 'pr') send('land-as', ['pr'], null, ['land-as', ['main']]); });
    lMain.disabled = lPr.disabled = !landK;
    el.append(row('land-as', 'Send landed cards to', 'where the push sends the cards that landed',
      seg('Send landed cards to', lMain, lPr), landK ? (land === 'pr' ? h('span', 'board-from', 'one pull request from conveyor/landing collects the cards; merge it to close their issues') : null) : newer(landK)));
    // Merge pull request: who merges that pull request. Button (the default): only you, with Merge the pull request on the Overview tab; Release:
    // the release merges it before it tags; Idle: Conveyor merges it when nothing is on the belt and nothing can be
    // picked, once the test files changed by its cards succeed. The record's value, else the pack's (prNow).
    const pm = prNow(c), pmK = prKnown();
    const pms = [['button', 'Button'], ['release', 'Release'], ['idle', 'Idle']].map(([v, t]) =>
      choice(t, `pr-merge-${v}`, `Merge pull request: ${PRMERGE[v]}`, pm === v, () => { if (pm !== v) send('pr-merge', [v], null, ['pr-merge', [pm]]); }));
    pms.forEach((b) => { b.disabled = !pmK; });
    el.append(row('pr-merge', 'Merge pull request', 'who merges the pull request of Send landed cards to',
      seg('Merge pull request', ...pms), pmK ? S.ctx.text.measure('Merged', PRMERGE[pm]) : newer(pmK)));
  }

  function rulesCheck(el, c, r) {
    // Test before a push: On (the default of a new pack) runs the test files changed by the landings since the last
    // push, those that failed in that push, and (for cards without an issue left to the push) linked test files before each push, and a file that fails holds it; Off pushes with no test first, but not while Batch pushes after combined tests is On,
    // whose run still comes first (and the line says so). The pack's push.check sets it until a change here, which the control record keeps over the pack.
    const checkOn = pushCheckOn(c), checkKnown = typeof S.d.pushCheck === 'boolean';
    const cOn = choice('Test before push On', 'push-check-on', 'Test before a push: on', checkOn, () => { if (!checkOn) send('push-check', ['on']); });
    const cOff = choice('Test before push Off', 'push-check-off', 'Test before a push: off', !checkOn, () => { if (checkOn) send('push-check', ['off']); });
    cOn.disabled = cOff.disabled = !checkKnown;
    el.append(row('push-check', 'Test before a push', 'the test files changed by the landings, those that failed in the last push, and (for cards without an issue left to the push) linked test files run before each push, and one that fails holds the push',
      seg('Test before a push', cOn, cOff), checkKnown ? offLine(checkOn, r.pushbatch === true ? 'Batch pushes after combined tests is On, so its tests still run before each push' : 'a push runs no test first') : newer(checkKnown)));
    // Off still holds the review to the issue's visible change and approval conditions.
    const yesOn = r.visible !== false, yesKnown = typeof r.visible === 'boolean';
    const yOn = choice('On', 'visible-on', 'Approve visible changes: on', yesOn, () => { if (!yesOn) send('rules', ['visible=on'], null, ['rules', ['visible=off']]); });
    const yOff = choice('Off', 'visible-off', 'Approve visible changes: off', !yesOn, () => { if (yesOn) send('rules', ['visible=off'], null, ['rules', ['visible=on']]); });
    yOn.disabled = yOff.disabled = !yesKnown;
    el.append(row('visible', 'Approve visible changes', 'a change customers or staff will see waits for your yes',
      seg('Approve visible changes', yOn, yOff), yesKnown ? offLine(yesOn, 'a change still waits for your yes if it differs from what the issue or your approval specifies') : newer(yesKnown)));
  }

  function rulesPushTestsOn(el, c) {
    const h = S.ctx.h;
    const known = !!c && (c.pushTestsOn === 'local' || c.pushTestsOn === 'actions');
    const now = known ? c.pushTestsOn : 'local';
    const sel = h('select', 'field board-select');
    sel.dataset.act = 'push-tests-on';
    sel.setAttribute('aria-label', 'Push tests run on');
    sel.disabled = !known;
    [['local', 'This machine'], ['actions', 'GitHub Actions']].forEach(([v, label]) => {
      const o = h('option', null, label);
      o.value = v; o.selected = v === now;
      sel.append(o);
    });
    sel.addEventListener('change', () => {
      const next = sel.value === 'actions' ? 'actions' : 'local';
      if (known && next !== now) send('push-tests-on', [next], null, ['push-tests-on', [now]]);
    });
    const r = row('push-tests-on', 'Push tests run on',
      'Where the tests before a push run. The same test files run in both places. On GitHub, the landed commits first go to a temporary branch, conveyor/push-test, so GitHub can test them. The privacy check runs before that. Each push that has test files starts one GitHub run. That is free for a public repository, and a private one uses its Actions minutes. A push waits until this place is ready. It never moves the tests to another place by itself.',
      sel, known ? null : newer(known));
    el.append(r);
    if (!known || now !== 'actions') return;
    if (suiteAgain) suiteAgain(c);
    const st = pushActionsStatus ? pushActionsStatus(c) : { ready: false, machines: 12, wfState: '', admin: false, busy: false };
    const child = h('div', 'rules-row'), head = h('div', 'rules-key'), ctlBox = h('div', 'rules-ctl');
    child.dataset.rule = 'push-tests-on-setup';
    child.dataset.parent = 'push-tests-on';
    if (st.ready) {
      head.append(h('span', 'board-label', 'GitHub Actions'),
        h('span', 'rules-what', `Uses the workflow file, the connection and the machine limit (${st.machines}) of Release test suite. A small push uses only as many machines as it needs.`));
      const openBtn = button('Open Release test suite', 'btn-quiet', 'push-tests-open-suite', 'Open Release test suite', openReleaseSuite);
      ctlBox.append(S.ctx.chip('Ready', 'ok'), openBtn);
    } else {
      head.append(h('span', 'board-label', 'Set up GitHub Actions'),
        h('span', 'rules-what', 'Adds the workflow file, merges the pull request, and runs one short test job. The release suite can then use it too.'));
      const chipText = st.wfState === 'in_pr' ? `In pull request #${st.wfPr}` : st.wfState === 'outdated' ? 'Update ready' : st.pState === 'running' ? 'Test job running' : st.pState === 'failed' ? 'Test job failed' : st.checked ? 'Not in this project' : 'Not checked';
      const chipTone = st.wfState === 'in_pr' || st.pState === 'running' ? 'info' : st.pState === 'failed' ? 'bad' : st.checked ? 'warn' : 'quiet';
      const btnLabel = st.wfState === 'in_pr' || (st.wfState === 'on_default' && st.pState === 'not_run') ? 'Continue setup' : st.wfState === 'outdated' ? 'Update it' : st.pState === 'failed' ? 'Try again' : 'Set it up';
      const setupBtn = button(btnLabel, 'btn-primary', 'push-tests-setup', btnLabel, () => { if (pushActionsSetup) pushActionsSetup(c, setupBtn); });
      setupBtn.disabled = !st.admin || st.busy || !!S.probe;
      if (!st.admin) setupBtn.title = 'Only an admin sets up GitHub Actions.';
      ctlBox.append(S.ctx.chip(chipText, chipTone), setupBtn);
    }
    child.append(head, ctlBox);
    el.append(child);
  }

  window.DASH_APP.part('rules-landing', function (shared) {
    ({ S, row, seg, choice, button, send, draw, landNow, landKnown, PRMERGE, prNow, prKnown, pushCheckOn, pushActionsStatus, pushActionsSetup, suiteAgain } = shared);
    return { offLine, newer, rulesLand, rulesCheck, rulesPushTestsOn };
  });
})();
