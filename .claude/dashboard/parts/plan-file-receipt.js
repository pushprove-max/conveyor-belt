// SPDX-License-Identifier: Apache-2.0
// Filing receipt and ambiguous-issue resolution modal for Plan's Preflight & File step.
// It loads before plan-file.js (panels/index.js DASH_PARTS), which calls window.PLAN_FILE_RECEIPT.receiptEl.
(() => {
  'use strict';
  function resolveEl(h, ctx, api, filing, x, multi, deps) {
    const { repo, digest, tracker } = filing, { name } = deps.trackerOf('', filing);
    const row = h('div', 'plan-bar-row');
    const ref = deps.issueRef(x.at, multi);
    const answer = { journalSha: digest, at: x.at };
    const queueBlocked = Boolean(filing?.queue && !filing?.queued && api.noRelease);
    function match() {
      if (queueBlocked) return;
      const box = h('dialog', 'modal-card plan-confirm');
      const head = h('div', 'plan-start-foot');
      const label = h('label', 'plan-name', tracker ? 'Issue key or link' : 'Issue link');
      const input = h('input', 'field');
      const error = h('div', 'why-block');
      input.type = tracker ? 'text' : 'url';
      input.maxLength = 2048;
      label.append(input);
      error.setAttribute('role', 'alert');
      const close = () => {
        box.remove();
        ctx.focusQuiet(document.getElementById('plan-found'));
      };
      box.setAttribute('aria-label', `Match ${ref}`);
      head.append(
        h('h2', 'grow', `Match ${ref}`),
        api.button(h, 'Close', 'btn btn-quiet', 'plan-match-close', false, close),
      );
      box.append(head, label, error, api.button(h, tracker ? 'Check issue' : 'Check link', 'btn btn-primary', 'plan-check-link', false, () => {
        const got = window.DASH_TRACKER.foundIssue(filing, input.value);
        if (!got) return deps.fill(ctx, error, tracker ? `Use the key or link of another issue in ${name}.` : `Use the link of another issue in ${repo}.`);
        close();
        api.resolve({ ...answer, resolution: 'found', url: got.url }, `Claim issue ${got.ref} for ${ref} after verification. Finish the remaining work.`);
      }));
      box.addEventListener('cancel', close);
      document.body.append(box);
      if (box.showModal) box.showModal();
      else box.open = true;
      ctx.focusQuiet(input);
    }
    const found = api.button(h, 'Found issue', 'btn', 'plan-found', api.busy || queueBlocked, match);
    const absent = api.button(h, 'Checked · no issue', 'btn btn-primary', 'plan-absent', api.busy || queueBlocked, () =>
      api.resolve({ ...answer, resolution: 'absent' }, `You checked ${name} and found no ${ref}. Create it now. Finish the remaining work.`));
    if (queueBlocked) found.title = absent.title = deps.NO_RELEASE_WHY;
    row.append(found, absent);
    return row;
  }
  // The filing journal of plan p: what to do next, then an issue a line.
  function receiptEl(h, ctx, api, filing, list, multi, deps) {
    const p = api.plan;
    const stop = filing.state === 'stopped' || filing.ended;
    const r = h('div', `why-block plan-file-receipt${stop ? ' plan-file-stopped' : ''}`);
    r.dataset.by = stop ? 'code' : 'owner';
    r.append(h('strong', 'why-label', `Filing receipt (${filing.ended ? 'its command ended' : filing.state})`));
    deps.recovery(p, filing, multi).forEach((l) => r.append(deps.fill(ctx, h('span', 'why-line plan-file-step'), l)));
    const a = filing.issues.find((j) => j.state === 'ambiguous');
    if (filing.state === 'stopped' && a && filing.repo && filing.digest) {
      const x = list[a.at - 1];
      r.append(
        deps.fill(ctx, h('strong'), `Check the title and body in ${filing.tracker ? deps.trackerOf('', filing).name : filing.repo} before you continue.`),
        deps.fill(ctx, h('span'), x.title),
        deps.mdBody(h, x.body),
        resolveEl(h, ctx, api, filing, x, multi, deps),
      );
    }
    if (filing.queue && filing.queued) {
      let queuedCount = 0;
      const bheld = [];
      filing.issues.forEach((j) => {
        const rel = deps.releaseState(list[j.at - 1], j, filing, multi);
        if (rel === 'queued') queuedCount += 1;
        else if (rel === 'benefit-hold') bheld.push(`${deps.issueRef(j.at, multi)} (${window.DASH_TRACKER.issueKeyOf(j.key, j.number)})`);
      });
      const summary = bheld.length
        ? `${queuedCount ? `${queuedCount} queued` : 'No issue queued'}; held for no live benefit: ${bheld.join(', ')}.`
        : queuedCount ? `${queuedCount} ${queuedCount === 1 ? 'issue' : 'issues'} queued.` : '';
      if (summary) r.append(deps.fill(ctx, h('span', 'why-line plan-file-step'), summary));
    }
    filing.issues.forEach((j) => {
      const [at, said] = deps.record(j, filing, list[j.at - 1], multi);
      const row = h('span', 'why-line plan-file-record');
      row.dataset.at = String(j.at);
      row.append(h('strong', null, `${at} `), deps.fill(ctx, h('span'), said));
      r.append(row);
    });
    return r;
  }
  window.PLAN_FILE_RECEIPT = { receiptEl };
})();
