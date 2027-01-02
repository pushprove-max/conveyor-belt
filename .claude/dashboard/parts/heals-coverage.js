// SPDX-License-Identifier: Apache-2.0
window.DASH_APP.part('heals-coverage', () => {
  const count = (n) => Number.isSafeInteger(n) && n >= 0;
  const active = (r) => r?.state === 'running' || r?.state === 'queued';
  const knownState = r => active(r) || ['done', 'failed', 'stopped', 'timed out'].includes(r.state);
  function progressKey(r) {
    return JSON.stringify([r.id, r.state, r.start, r.commit, r.batch, r.batches, r.coverage, r.scannedCommits,
      r.activeWindow, r.reviewed, r.total, r.remaining, r.findingCount, r.hasText]);
  }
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

  function outstanding(items = []) {
    const invalid = items.filter(u => u.cause === 'invalid_output').length;
    return invalid ? ` ${invalid} invalid ${invalid === 1 ? 'output' : 'outputs'}.` : '';
  }

  function partial(r, c) {
    return c === undefined
      ? count(r.reviewed) && r.reviewed > 0 && count(r.remaining) && r.remaining > 0 && r.total === r.reviewed + r.remaining
      : consistent(c) && c.reviewedPairs > 0 && (c.remainingPairs > 0 || c.remainingGroups > 0);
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
    if (partial(r, c)) return ['Coverage incomplete', 'warn'];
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
    if (r?.state === 'stopped' && partial(r, c)) lines.push('Stopped.');
    if (r?.state === 'timed out' && partial(r, c)) lines.push('Timed out.');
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
    for (const reason of new Set([r?.partialReason, r?.reason, c?.incompleteReason])) {
      if (reason) lines.push(reason.replace(/ Start the audit again to review them\.$/, ''));
    }
    if (c === undefined && typeof r?.commit === 'string') lines.push(`Revision \`${r.commit.slice(0, 12)}\`.`);
    if (r?.previous) return lines.join(' ');
    if (r?.awaitingResults) return [...lines, 'Waiting for saved results and checkpoint status.'].join(' ');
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
    if (c === undefined && !active(r)) box.append(chip(...stateOf(r, c)), ' ');
    const elapsed = Date.parse(r?.end) - Date.parse(r?.start);
    if (elapsed >= 0) box.append(h('span', 'board-from', `${S.ctx.dur(elapsed / 1000)} · `));
    box.append(text.fill(h('span'), describe(r, c, skippedLabel), text.repoOf(x), new Set(), 'notes'));
    if (active(r)) box.append(' ', h('span', 'audit-age'));
    return box;
  }

  function runningBoxEl(inst, run, x, now, { runningSteps, runState, shaBadge }) {
    const { S, h } = inst.deps;
    const box = h('section', 'sh-chk sh-ssot-running'), head = h('div', 'sh-chk-head');
    box.dataset.key = 'running';
    const t0 = S.ctx.parse(run.start || run.asked);
    const st = runState(inst, run) || ['Running', 'info'];
    head.append(h('h4', 'sh-sub', 'Audit progress'), S.ctx.chip(st[0], st[1]));
    if (t0 !== null) {
      const dur = h('span', 'audit-duration', S.ctx.text.clockTook(Math.max(0, now - t0) / 1000));
      dur.dataset.start = t0;
      head.append(dur);
    }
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

  return { active, knownState, progressKey, outstanding, stale, stateOf, describe, summary, continueButton, runningBoxEl, resumable };
});
