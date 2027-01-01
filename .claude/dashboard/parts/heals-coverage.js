// SPDX-License-Identifier: Apache-2.0
window.DASH_APP.part('heals-coverage', () => {
  const count = (n) => Number.isSafeInteger(n) && n >= 0;
  const active = (r) => r?.state === 'running' || r?.state === 'queued';
  function stale(prev, next) {
    if (!prev || !next) return false;
    if (prev.id !== next.id) return Date.parse(prev.start) > Date.parse(next.start);
    if (!active(prev) && active(next)) return true;
    if (!active(next)) return false;
    const before = prev.coverage?.reviewedPairs ?? prev.reviewed;
    const after = next.coverage?.reviewedPairs ?? next.reviewed;
    return (prev.state === 'running' && next.state === 'queued') ||
      (count(before) && (!count(after) || after < before)) ||
      (count(prev.batch) && (!count(next.batch) || next.batch < prev.batch));
  }

  function consistent(c) {
    return c && [c.candidateGroupsTotal, c.handledGroups, c.reviewedGroups, c.remainingGroups,
      c.reviewedPairs, c.remainingPairs].every(count)
      && c.candidateGroupsTotal === c.handledGroups + c.reviewedGroups + c.remainingGroups;
  }

  function complete(r, c) {
    if (r?.state !== 'done' || r.reason) return false;
    if (c === undefined) return count(r.total) && r.reviewed === r.total && r.remaining === 0 && !r.partialReason;
    return consistent(c) && !c.truncated && !c.incompleteReason && !c.remainingPairs && !c.remainingGroups;
  }

  function stateOf(r, c, states = {}) {
    if (complete(r, c)) return ['Done', 'ok'];
    if (!r || r.state === 'done') return ['Coverage incomplete', 'warn'];
    if (r.state === 'queued') return ['Queued', 'quiet'];
    if (r.state === 'running') return ['Running', 'info'];
    if (/daily spending limit|budget/i.test(r.reason || r.partialReason)) return ['Spending limit', 'warn'];
    return states[r.state] || [r.state === 'timed out' ? 'Timed out' : r.state === 'stopped' ? 'Stopped' : 'Failed', 'warn'];
  }

  function resumable(r, c) {
    if (r?.canContinue !== true || !['stopped', 'timed out', 'failed'].includes(r.state) || !/^[a-f0-9]{12}$/.test(r.id)
      || !/^(?:[a-f0-9]{40}|[a-f0-9]{64})$/.test(r.commit)) return false;
    return c === undefined ? count(r.reviewed) && count(r.remaining) && r.remaining > 0 && r.total === r.reviewed + r.remaining
      : consistent(c) && !c.truncated && c.remainingPairs > 0 && c.remainingGroups > 0;
  }

  function continueButton(S, r, c, repo, go) {
    if (!resumable(r, c)) return null;
    const b = S.ctx.h('button', 'btn btn-primary audit-continue', 'Continue');
    b.type = 'button';
    b.dataset.act = 'audit-continue';
    b.dataset.key = b.dataset.focus = `continue:${repo}:${r.id}`;
    window.DASH_APP.update.adminOnly(b);
    return S.ctx.twice(b, 'spend', `Confirm paid review at ${r.commit.slice(0, 7)}`, () => go(b));
  }

  function describe(r, c, skippedLabel) {
    const lines = [];
    if (complete(r, c)) lines.push('100% reviewed.');
    if (r?.resumedFrom || (r?.continueId && !r.partialReason)) lines.push('Continued review.');
    if (c === undefined) {
      if (count(r.scannedCommits)) lines.push(`${r.scannedCommits} commits scanned.`);
      if (count(r.total) && count(r.reviewed) && count(r.remaining) && r.reviewed + r.remaining === r.total) {
        lines.push(`Reviewed ${r.reviewed} of ${r.total} evidence windows. ${r.remaining} remaining.`);
        if (r.activeWindow) lines.push(`Reviewing window ${r.activeWindow}.`);
      } else lines.push(active(r) ? 'Finding commits and evidence.' : 'Evidence coverage unknown.');
    } else if (c) {
      if (!active(r)) lines.push(`Scanned ${c.scannedFiles} files.`);
      if (count(c.candidateGroupsTotal)) lines.push(`${c.candidateGroupsTotal} eligible groups.`);
      else lines.push('Eligible group count unknown.');
      if (count(c.handledGroups)) lines.push(`${c.handledGroups} already handled.`);
      if (count(c.includedGroups)) lines.push(`${c.includedGroups} groups selected.`);
      if (count(c.submittedPairs)) lines.push(`${c.submittedPairs} pairs submitted this run.`);
      if (consistent(c)) {
        lines.push(`${c.reviewedGroups} groups reviewed. ${c.remainingGroups} groups remaining.`);
        lines.push(`${c.reviewedPairs} of ${c.reviewedPairs + c.remainingPairs} pairs reviewed. ${c.remainingPairs} pairs remaining.`);
      } else lines.push('Review count unknown.');
      const findings = r?.findingCount ?? c.findingCount;
      if (count(findings)) lines.push(`${findings} verified findings in this run.`);
      if (!c.truncated) {
        const skipped = Object.entries(c.skipped || {}).filter(([, n]) => n > 0).map(([k, n]) => skippedLabel(k, n));
        if (skipped.length) lines.push(`Files skipped: ${skipped.join(', ')}.`);
      }
    } else if (active(r)) lines.push('Finding eligible groups.');
    else lines.push('Coverage unknown.');
    const reason = r?.partialReason || r?.reason || c?.incompleteReason;
    if (reason) lines.push(reason);
    if (typeof r?.commit === 'string') lines.push(`Revision \`${r.commit.slice(0, 12)}\`.`);
    if (r?.previous) return lines.join(' ');
    if (resumable(r, c)) {
      const scope = [r.area || 'all areas', r.diffSpec || r.since, r.source].filter(Boolean).join(', ');
      lines.push(`Continue uses the saved scope (${scope}) and ${r.model}. Remaining work can incur charges.`);
    } else if (!active(r) && !complete(r, c)) {
      if (r?.checkpointReason) lines.push(r.checkpointReason);
      lines.push(c === undefined ? 'No compatible checkpoint. Choose Run scan for a new scan.'
        : 'No compatible checkpoint. Use the run button for a new audit.');
    }
    return lines.join(' ');
  }

  function summary(S, r, c, x, skippedLabel) {
    const { h, chip, text } = S.ctx;
    const box = h('div', 'audit-coverage sh-hint');
    box.setAttribute('role', 'status');
    box.dataset.key = 'coverage';
    if (c === undefined) box.append(chip(...stateOf(r, c)), ' ');
    const elapsed = Date.parse(r?.end) - Date.parse(r?.start);
    if (elapsed >= 0) box.append(h('span', 'board-from', `${S.ctx.dur(elapsed / 1000)} · `));
    box.append(text.fill(h('span'), describe(r, c, skippedLabel), text.repoOf(x), new Set(), 'notes'));
    return box;
  }

  function runningBoxEl(inst, run, x, now, { runningSteps, runState, shaBadge }) {
    const { S, h } = inst.deps;
    const box = h('section', 'sh-chk sh-ssot-running'), head = h('div', 'sh-chk-head');
    box.dataset.key = 'running';
    const t0 = S.ctx.parse(run.start), dur = t0 !== null ? ` · ${S.ctx.dur(Math.max(0, now - t0) / 1000)}` : '';
    const st = runState(inst, run) || ['Running', 'info'];
    const queued = run.state === 'queued';
    head.append(h('h4', 'sh-sub', queued ? 'Queued audit' : 'Running audit'), S.ctx.chip(`${st[0]}${dur}`, st[1]));
    const badge = shaBadge(inst, run.commit, x.repoUrl);
    if (badge) head.append(badge);
    if (run.model) head.append(S.ctx.chip(S.ctx.modelName(run.model, x.repo), 'quiet'));
    const { pct, steps } = runningSteps(inst, run);
    const bar = h('span', 'meter sh-ssot-meter'), fill = h('span', 'meter-fill');
    bar.setAttribute('role', 'progressbar');
    bar.setAttribute('aria-label', 'Pairs reviewed');
    if (pct !== null) bar.setAttribute('aria-valuenow', String(Math.floor(pct * 100)));
    bar.setAttribute('aria-valuemin', '0'); bar.setAttribute('aria-valuemax', '100');
    fill.style.transform = `scaleX(${pct ?? 0})`;
    bar.append(fill);
    const grid = h('div', 'sh-chk-steps');
    steps.forEach((s) => {
      const card = h('div', 'sh-chk-step'), top = h('p', 'sh-chk-step-name');
      card.dataset.step = s.key;
      top.append(h('strong', null, s.title), S.ctx.chip(s.status, s.tone));
      card.append(top, h('p', 'sh-chk-step-what', s.desc));
      grid.append(card);
    });
    box.append(head, bar, grid);
    return box;
  }

  // Run scan sent and not yet shown in the data: runBox()'s look, with a bar that goes on, and the build machine's answer.
  function sentBox(s, { S, NAME, progress, SENDING, filled }) {
    const h = S.ctx.h, el = h('div', 'vfy-scanlive tests-patterns-live'), head = h('div', 'tests-box-head');
    head.append(h('span', 'board-label', NAME), progress(`${s.state === 'sending' ? 'Sending' : 'Started'}: ${NAME}`));
    if (s.state === 'sending') head.append(h('span', 'board-from', SENDING));
    el.append(head);
    if (s.state === 'started') el.append(h('pre', 'tests-out', 'Started. Select Show output when the log is ready.'), ...(s.text ? [filled('p', 'board-from', s.text, null)] : []));
    return el;
  }
  // A scan that runs or waits: a bar of its time used, Show output, Stop and Copy.
  function runBox(a, { S, NAME, actNow, button, copy, send }) {
    const h = S.ctx.h, el = h('div', 'vfy-scanlive tests-patterns-live'), head = h('div', 'tests-box-head'), btns = h('div', 'tests-box-btns');
    const text = S.texts.get(a.id) || '';
    el.dataset.id = a.id;
    head.append(S.ctx.chip(a.state === 'queued' ? 'Queued' : 'Running', 'info'), h('span', 'board-label', NAME), ...actNow(a, false));
    const out = a.hasText && !text ? S.showOutput(a) : h('pre', 'tests-out', text || 'Started. No output yet.');
    out.setAttribute('aria-live', 'polite');
    if (text) btns.append(button('Copy log', 'btn-quiet', 'pattern-copy', `Copy the text: ${NAME}`, () => copy(text)));
    const stop = button(S.stopping.has(a.id) ? 'Stopping…' : 'Stop scan', 'btn-armed', 'pattern-stop', `Stop: ${NAME}`,
      () => send('pattern-scan', ['stop', a.id], (t) => `Stop sent: ${NAME}. ${t}`, () => S.stopping.add(a.id)));
    stop.dataset.focus = `pattern-stop:${S.d.repo}:${a.id}`;
    btns.append(stop);
    head.append(btns);
    el.append(head, out);
    return el;
  }

  return { stale, stateOf, describe, summary, continueButton, runningBoxEl, resumable, runBox, sentBox };
});
