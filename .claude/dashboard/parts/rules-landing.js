// SPDX-License-Identifier: Apache-2.0
// The Rules panel's Landing & push rows (Send landed cards to, Merge pull request, Test before a push,
// Approve visible changes, and Remote checks). Part of panels/rules.js, which asks for it by name
// (DASH_APP.use) before rules-rows; boot.js loads it before the panels.
(() => {
  'use strict';
  let S, row, seg, choice, send, landNow, landKnown, PRMERGE, prNow, prKnown, pushCheckOn;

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

  function rulesCi(el, c) {
    const h = S.ctx.h;
    const names = Array.isArray(S.d.packPushCi) ? S.d.packPushCi.filter((x) => typeof x === 'string' && x.trim()) : [];
    if (!names.length) return;
    const known = !!c && Object.prototype.hasOwnProperty.call(c, 'pushCi');
    const on = known && c.pushCi !== false;
    const cOn = choice('Remote checks On', 'push-ci-on', 'Remote checks: on', on, () => { if (!on) send('push-ci', ['on']); });
    const cOff = choice('Remote checks Off', 'push-ci-off', 'Remote checks: off', known && !on, () => { if (on) send('push-ci', ['off']); });
    const upd = window.DASH_APP.update;
    if (!known || !upd || typeof upd.adminOnly !== 'function') {
      cOn.disabled = cOff.disabled = true;
    } else {
      upd.adminOnly(cOn);
      upd.adminOnly(cOff);
    }
    const pills = h('div', 'rules-ci-pills');
    names.forEach((n) => pills.append(h('span', 'rules-ci-pill', n)));
    const protectedOk = S.d.ciWorkflowProtected === true;
    pills.append(S.ctx.chip(protectedOk ? 'Workflow protected' : 'Workflow not in lint.policy', protectedOk ? 'ok' : 'warn'));
    pills.append(seg('Remote checks', cOn, cOff));
    el.append(row('push-ci', 'Remote checks',
      'Reads push.ci from .conveyor/project.json. Gates automatic idle merge and Release. Turn Off to use local tests only on this machine.',
      pills,
      !known ? newer(false) : offLine(on, 'remote checks are off on this machine. Idle merge and Release use local tests only')));
  }

  window.DASH_APP.part('rules-landing', function (shared) {
    ({ S, row, seg, choice, send, landNow, landKnown, PRMERGE, prNow, prKnown, pushCheckOn } = shared);
    return { offLine, newer, rulesLand, rulesCheck, rulesCi };
  });
})();
