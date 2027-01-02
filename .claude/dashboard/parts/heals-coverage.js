// SPDX-License-Identifier: Apache-2.0
window.DASH_APP.part('heals-coverage', () => {
  const count = (n) => Number.isSafeInteger(n) && n >= 0;
  const posInt = (n) => (Number.isSafeInteger(n) && n > 0 ? n : null);
  const isObj = (v) => Boolean(v && typeof v === 'object' && !Array.isArray(v));
  const fmt = (n) => n.toLocaleString('en-US');
  const qty = (n, one, many = `${one}s`) => `${fmt(n)} ${n === 1 ? one : many}`;
  const countRow = (label, n) => count(n) ? [label, fmt(n), false] : [label, 'Unknown', true];
  const active = (r) => r?.state === 'running' || r?.state === 'queued';
  const knownState = r => active(r) || ['done', 'failed', 'stopped', 'timed out'].includes(r.state);
  function progressKey(r) {
    return JSON.stringify([r.id, r.state, r.start, r.commit, r.batch, r.batches, r.coverage, r.scannedCommits,
      r.activeWindow, r.reviewed, r.total, r.remaining, r.findingCount, r.hasText]);
  }
  const isNum = (v) => typeof v === 'number' && Number.isFinite(v);
  // Action records store asked as a microsecond integer (EPOCHREALTIME) or legacy ISO string.
  const runTime = (v) => {
    const ms = isNum(v) ? v / 1000 : Date.parse(v);
    return Number.isFinite(ms) ? ms : null;
  };
  function cmpAsked(a, b) {
    if (isNum(a) && isNum(b)) return a > b ? 1 : a < b ? -1 : 0;
    const am = runTime(a), bm = runTime(b);
    if (am === null || bm === null) return null;
    return am > bm ? 1 : am < bm ? -1 : 0;
  }
  function isNewer(prev, next) {
    if (!prev || !next || prev.id === next.id) return false;
    const ps = Date.parse(prev.start), ns = Date.parse(next.start);
    if (!Number.isFinite(ns)) return false;
    if (!Number.isFinite(ps) || ns > ps) return true;
    if (ns < ps) return false;
    return cmpAsked(next.asked, prev.asked) === 1;
  }
  const FRESH_RANK = { waiting: 0, pending: 1, unavailable: 1, error: 1, stale: 2, live: 3, final: 4 };
  function costKey(r) {
    const c = r?.cost;
    if (!c || typeof c !== 'object') return '';
    return JSON.stringify([c.usd, c.state, c.freshness, c.complete, c.estimated, c.pendingCall, c.unpriced,
      c.error, c.model, c.cli, c.effort]);
  }
  function costStale(prev, next, opts) {
    if (!prev || !next || prev.id !== next.id) return false;
    const pc = prev.cost, nc = next.cost;
    if (!isObj(pc)) return false;
    if (!isObj(nc)) return true;
    if (nc.state === 'error') return false;
    if (pc.state === 'error') return !opts?.fresh;
    const ps = isNum(pc.seq) ? pc.seq : null;
    const ns = isNum(nc.seq) ? nc.seq : null;
    const plb = isNum(pc.liveBytes) ? pc.liveBytes : null;
    const nlb = isNum(nc.liveBytes) ? nc.liveBytes : null;
    const pcDone = isNum(pc.completed) ? pc.completed : null;
    const ncDone = isNum(nc.completed) ? nc.completed : null;
    const pcAtt = isNum(pc.attempts) ? pc.attempts : null;
    const ncAtt = isNum(nc.attempts) ? nc.attempts : null;
    const pr = FRESH_RANK[pc.freshness] ?? -1, nr = FRESH_RANK[nc.freshness] ?? -1;
    const pu = isNum(pc.usd) ? pc.usd : null;
    const nu = isNum(nc.usd) ? nc.usd : null;
    const sameWave = (pcDone === null || ncDone === null || pcDone === ncDone)
      && (pcAtt === null || ncAtt === null || pcAtt === ncAtt)
      && nr <= pr
      && !(pr === FRESH_RANK.final && nr === FRESH_RANK.final);
    const regressed = (plb !== null && nlb !== null && nlb < plb)
      || nr < pr
      || (pu !== null && nu !== null && nu < pu);
    if (ps !== null && ns !== null && ps !== ns) {
      if (ns < ps) return true;
      // Within the same wave (no new attempt, completion, or higher freshness), liveBytes is only a lower bound
      // (measured before parse), so a sample that parsed earlier usage must not roll back liveBytes, freshness, or usd.
      return sameWave && regressed;
    }
    if (sameWave && regressed) return true;
    if (ps !== null && ns !== null && ps === ns && plb !== null && nlb !== null && plb !== nlb) return nlb < plb;
    const pt = Date.parse(pc.updatedAt || ''), nt = Date.parse(nc.updatedAt || '');
    if (Number.isFinite(pt) && Number.isFinite(nt) && pt !== nt) return nt < pt;
    if (pcDone !== null && ncDone !== null && pcDone !== ncDone) return ncDone < pcDone;
    if (pcAtt !== null && ncAtt !== null && pcAtt !== ncAtt) return ncAtt < pcAtt;
    if (pr !== nr) return nr < pr;
    if (pu !== null && nu !== null && pu !== nu) return nu < pu;
    return false;
  }
  function costDisplay(cost, isActive, money) {
    if (!isObj(cost)) return null;
    const fmt = typeof money === 'function' ? money : (v, est) => `${est ? '~' : ''}$${v.toFixed(2)}`;
    if (cost.state === 'unavailable') {
      return { label: 'Pricing unavailable', tone: 'warn', title: 'No price is available for this call.' };
    }
    if (cost.state === 'error') {
      const why = typeof cost.error === 'string' && cost.error ? cost.error : 'Cannot read usage snapshot.';
      return { label: 'Usage unavailable', tone: 'warn', title: why };
    }
    const usd = typeof cost.usd === 'number' && Number.isFinite(cost.usd) ? cost.usd : null;
    if (usd === null) {
      if (cost.pendingCall || cost.state === 'pending') {
        return { label: 'Active call pending', tone: 'quiet', title: 'Waiting for the provider to report usage for the active call.' };
      }
      return { label: 'Waiting for usage', tone: 'quiet', title: 'No usage reported yet for this run.' };
    }
    const est = Boolean(cost.estimated);
    const subCent = usd > 0 && usd < 0.01;
    const amt = usd === 0 ? '$0.00' : subCent ? '<$0.01' : fmt(usd, false);
    const exact = usd === 0 ? '$0.00' : `$${usd < 0.000001 ? usd.toExponential(2) : (subCent && Number(usd.toFixed(6)) >= 0.01 ? String(usd) : usd.toFixed(6).replace(/0+$/, '').replace(/\.$/, '.00'))}`;
    let label = `${est ? '~' : ''}${amt}${est ? ' est.' : ''}`;
    const notes = [`${exact}${est ? ' estimated' : ''}`];
    if (cost.pendingCall && isActive) {
      label += ' · active call pending';
      notes.push('active call pending');
    } else if (cost.state === 'partial') {
      label += ' · partial';
      if (cost.unpriced > 0) notes.push(`${cost.unpriced} unpriced ${cost.unpriced === 1 ? 'call' : 'calls'}`);
      else notes.push('some usage unavailable');
    } else if (est) {
      notes.push('from live or partial usage');
    }
    const tone = cost.state === 'partial' && !cost.pendingCall ? 'warn' : 'quiet';
    return { label, tone, title: notes.join(' · ') };
  }
  function modelCostEls(ctx, run, repo) {
    if (!run) return [];
    const model = (isObj(run.cost) && run.cost.model) || run.model;
    const info = costDisplay(run.cost, active(run), ctx.money);
    if (!model && !info) return [];
    const wrap = ctx.h('span', 'audit-model-cost');
    if (model) {
      const m = ctx.chip(ctx.modelName(model, repo), 'quiet');
      m.classList.add('audit-model');
      wrap.append(m);
    }
    if (info) {
      const c = ctx.chip(info.label, info.tone);
      c.classList.add('audit-cost');
      if (run.cost?.state) c.dataset.costState = run.cost.state;
      if (info.title) c.title = info.title;
      wrap.append(c);
    }
    return [wrap];
  }
  function stale(prev, next) {
    if (!prev || !next) return false;
    if (prev.id !== next.id) return isNewer(next, prev) && Number.isFinite(Date.parse(next.start));
    if (!active(prev) && active(next)) return true;
    if (!active(next)) return false;
    const before = prev.coverage?.reviewedPairs ?? prev.reviewed;
    const after = next.coverage?.reviewedPairs ?? next.reviewed;
    const prevSub = prev.coverage?.submittedPairs;
    const nextSub = next.coverage?.submittedPairs;
    const sameReviewed = count(before) && count(after) && after === before;
    return (prev.state === 'running' && next.state === 'queued') ||
      (count(before) && (!count(after) || after < before)) ||
      (count(prevSub) && (!count(nextSub) || nextSub < prevSub)) ||
      (count(prev.batch) && (!count(next.batch) || next.batch < prev.batch)) ||
      (sameReviewed && posInt(prev.activeWindow) !== null &&
        (posInt(next.activeWindow) === null || next.activeWindow < prev.activeWindow));
  }

  function consistent(c) {
    return c && [c.candidateGroupsTotal, c.handledGroups, c.reviewedGroups, c.remainingGroups,
      c.reviewedPairs, c.remainingPairs].every(count)
      && c.candidateGroupsTotal === c.handledGroups + c.reviewedGroups + c.remainingGroups;
  }

  function accounting(r, c, items = []) {
    const list = Array.isArray(items) ? items : [];
    const isActive = active(r);
    const resumed = Boolean(r?.resumedFrom || (r?.continueId && !r?.partialReason));
    const invalid = list.filter((u) => u?.cause === 'invalid_output').length;
    const isInt = (u) => u?.cause === 'timed_out' || u?.cause === 'stopped' || u?.cause === 'interrupted';
    const explicitInterrupted = isActive ? 0 : list.filter(isInt).length;
    const otherUnjudged = list.filter((u) => u?.cause !== 'invalid_output' && !isInt(u)).length;
    const ok = consistent(c);
    const expected = ok ? c.reviewedPairs + c.remainingPairs : null;
    const reviewed = ok ? c.reviewedPairs : null;
    const remaining = ok ? c.remainingPairs : null;
    const submitted = ok && count(c.submittedPairs) ? c.submittedPairs : null;
    let interrupted = explicitInterrupted;
    let neverSubmitted = null;
    if (!isActive && !resumed && ok && submitted !== null && submitted >= reviewed && submitted <= expected) {
      const submittedUnreviewed = submitted - reviewed;
      const tracked = invalid + explicitInterrupted + otherUnjudged;
      if (submittedUnreviewed >= tracked) {
        interrupted = explicitInterrupted + (submittedUnreviewed - tracked);
        neverSubmitted = expected - submitted;
      }
    }
    return { expected, reviewed, remaining, submitted, invalid, interrupted, neverSubmitted, otherUnjudged };
  }

  function outstanding(items = []) {
    const invalid = items.filter(u => u.cause === 'invalid_output').length;
    const interrupted = items.filter(u => u.cause === 'timed_out' || u.cause === 'stopped' || u.cause === 'interrupted').length;
    return [
      invalid ? `${invalid} invalid ${invalid === 1 ? 'output' : 'outputs'}.` : '',
      interrupted ? `${interrupted} interrupted.` : '',
    ].filter(Boolean).map(s => ` ${s}`).join('');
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

  function waveProgress(run, hasCov = true) {
    if (!hasCov) return null;
    const batch = posInt(run?.batch), batches = posInt(run?.batches);
    if (batch === null || batches === null || batches <= 1) return null;
    const cur = Math.min(batch, batches);
    return {
      cur,
      batches,
      label: `Wave ${cur} of ${batches}`,
      desc: `Reviewing wave ${cur} of ${batches}…`,
    };
  }

  function skipName(skippedLabel, key, n, cap) {
    const raw = typeof skippedLabel === 'function' ? skippedLabel(key, n) : '';
    const text = typeof raw === 'string' && raw ? raw.replace(/^\d+\s+/, '') : '';
    const clean = text || String(key).replace(/([a-z0-9])([A-Z])/g, '$1 $2').replace(/[_-]+/g, ' ').trim().toLowerCase() || 'other';
    return cap ? cap(clean) : clean;
  }

  function elapsedText(r, dur, cap) {
    if (typeof dur !== 'function') return null;
    const ms = Date.parse(r?.end) - Date.parse(r?.start);
    if (!Number.isFinite(ms) || ms < 0) return null;
    const raw = dur(ms / 1000);
    return raw ? (cap ? cap(raw) : raw) : null;
  }

  function findingsText(n, resumed) {
    const scope = resumed ? 'in the continued audit' : 'in this run';
    return n === 0 ? `No findings ${scope}` : `${qty(n, 'finding')} ${scope}`;
  }

  function showsPairs(r, c) {
    return !active(r) && !complete(r, c) && consistent(c) && (c.remainingPairs > 0 || c.remainingGroups > 0);
  }

  function sentence(s) {
    return s && !/[.!?]$/.test(s) ? `${s}.` : s;
  }

  function nextActionText(r, c) {
    if (r?.previous) return null;
    if (r?.awaitingResults) return null;
    if (resumable(r, c)) {
      const scope = [r.area || 'all areas', r.diffSpec || r.since, r.source].filter(Boolean).join(', ');
      return `Continue uses the saved scope (${scope}) and ${r.model} without repeating already credited decisions. Remaining work can incur charges.`;
    }
    if (!active(r) && !complete(r, c)) {
      const revChanged = /revision/i.test(r?.checkpointReason || '');
      const base = c === undefined
        ? (revChanged
          ? 'No compatible checkpoint. Previous evidence windows cannot be credited to a new revision. Choose Run scan for a new scan.'
          : 'No compatible checkpoint. Choose Run scan for a new scan.')
        : (revChanged
          ? 'No compatible checkpoint. Previous decisions cannot be credited to the new revision. Use the run button for a new audit; existing Dismissed, Filed, and Landed findings stay excluded.'
          : 'No compatible checkpoint. Use the run button for a new audit; existing Dismissed, Filed, and Landed findings stay excluded.');
      return r?.checkpointReason ? `${sentence(r.checkpointReason)} ${base}` : base;
    }
    return null;
  }

  function groupLine(c, resumed = false) {
    const { candidateGroupsTotal: total, handledGroups: handled, reviewedGroups: reviewed, reviewedPairs: pairs } = c;
    if (total === 0) return 'No eligible groups found.';
    if (reviewed === 0 && handled === total) {
      return `No groups needed review. All ${qty(total, 'eligible group')} ${total === 1 ? 'was' : 'were'} already handled.`;
    }
    const pairNote = count(pairs) && pairs !== reviewed ? ` (${qty(pairs, 'pair')})` : '';
    const lead = `Reviewed ${qty(reviewed, 'group')}${pairNote}${resumed ? ', including saved' : ''}.`;
    if (handled > 0) {
      return `${lead} Of ${qty(total, 'eligible group')}, ${fmt(handled)} ${handled === 1 ? 'was' : 'were'} already handled.`;
    }
    return lead;
  }

  function incompleteHeading(r, c, isPattern) {
    const noun = isPattern ? 'Scan' : 'Audit';
    if (r?.awaitingResults) return 'Waiting for saved results';
    if (partial(r, c)) {
      if (r?.state === 'stopped') return 'Stopped with work remaining';
      if (r?.state === 'timed out') return 'Timed out with work remaining';
      return 'Coverage incomplete';
    }
    if (r?.state === 'done') return 'Coverage incomplete';
    if (/daily spending limit|budget/i.test(r?.reason || r?.partialReason)) return 'Spending limit reached';
    if (r?.state === 'stopped') return `${noun} stopped`;
    if (r?.state === 'timed out') return `${noun} timed out`;
    return `${noun} failed`;
  }

  function summarize(r, c, skippedLabel, opts = {}) {
    const isPattern = c === undefined;
    const isActive = active(r);
    const isComplete = complete(r, c);
    const resumed = Boolean(r?.resumedFrom || (r?.continueId && !r?.partialReason));
    const findings = isPattern ? undefined : (r?.findingCount ?? c?.findingCount);
    const acct = isPattern ? { invalid: 0, interrupted: 0, neverSubmitted: null, otherUnjudged: 0 } : accounting(r, c, opts.unjudged);
    const invalid = acct.invalid;
    const meta = [];
    const causes = [];
    const groups = [];
    let heading, line;

    const elapsed = elapsedText(r, opts.dur, opts.cap);
    if (isPattern) {
      const hasWindows = count(r?.total) && count(r?.reviewed) && count(r?.remaining) && r.reviewed + r.remaining === r.total;
      const found = count(opts.patternsFound) ? opts.patternsFound : Array.isArray(r?.patterns) ? r.patterns.length : undefined;
      if (isActive) {
        heading = opts.unavailable ? 'Status unavailable' : (r?.state === 'queued' ? 'Scan queued' : 'Scan running');
        if (hasWindows) {
          const win = posInt(r?.activeWindow) ? `Reviewing window ${fmt(r.activeWindow)}. ` : '';
          line = `${win}Reviewed ${fmt(r.reviewed)} of ${qty(r.total, 'evidence window')}. ${fmt(r.remaining)} remaining.`;
        } else line = 'Finding commits and evidence.';
      } else if (isComplete) {
        if (count(found)) {
          const scope = resumed ? 'in the continued scan' : 'in this scan';
          heading = found === 0 ? `No patterns ${scope}` : `${qty(found, 'pattern')} ${scope}`;
        } else {
          heading = 'Scan complete';
        }
        line = r.total === 0 ? 'No evidence windows to review.' : `Reviewed ${fmt(r.reviewed)} of ${qty(r.total, 'evidence window')}.`;
      } else {
        heading = incompleteHeading(r, c, true);
        if (hasWindows && r.remaining > 0) {
          line = `Reviewed ${fmt(r.reviewed)} of ${qty(r.total, 'evidence window')}. ${fmt(r.remaining)} remaining.`;
        } else if (hasWindows) {
          line = `Reviewed ${fmt(r.reviewed)} of ${qty(r.total, 'evidence window')}.`;
        } else line = 'Evidence coverage unknown.';
      }
      if (count(r?.scannedCommits)) meta.push(`${qty(r.scannedCommits, 'commit')} scanned`);
      if (elapsed) meta.push(elapsed);
      if (resumed) meta.push('Continued review');
      if (typeof r?.commit === 'string' && r.commit) meta.push(`Revision \`${r.commit.slice(0, 12)}\``);
      const winRows = [
        countRow('Total windows', r?.total),
        countRow('Reviewed', r?.reviewed),
        countRow('Remaining', r?.remaining),
      ];
      if (isActive && posInt(r?.activeWindow)) winRows.push(['Active window', fmt(r.activeWindow), false]);
      if (isComplete && !count(found)) winRows.push(['Patterns in this scan', 'Unknown', true]);
      groups.push({ title: 'Evidence windows', rows: winRows });
    } else {
      const ok = consistent(c);
      const hasRunningCov = Boolean(opts.hasProgress && r?.state !== 'queued' && count(c?.scannedFiles));
      const wave = waveProgress(r, !hasRunningCov)?.label || null;
      if (isActive) {
        heading = opts.unavailable ? 'Status unavailable' : (r?.state === 'queued' ? 'Audit queued' : 'Audit running');
        if (ok) {
          line = `${wave ? `${wave}. ` : ''}Reviewed ${fmt(c.reviewedPairs)} of ${qty(c.reviewedPairs + c.remainingPairs, 'pair')}. ${fmt(c.remainingPairs)} remaining.`;
        } else if (c && count(c.submittedPairs)) {
          line = `${wave ? `${wave}. ` : ''}${qty(c.submittedPairs, 'pair')} submitted this run.`;
        } else {
          line = `${wave ? `${wave}. ` : ''}Finding eligible groups.`;
        }
      } else if (isComplete) {
        heading = count(findings) ? findingsText(findings, resumed) : 'Run finished';
        line = groupLine(c, resumed);
      } else {
        heading = incompleteHeading(r, c, false);
        if (ok && (c.remainingPairs > 0 || c.remainingGroups > 0)) {
          line = `Reviewed ${fmt(c.reviewedPairs)} of ${qty(c.reviewedPairs + c.remainingPairs, 'pair')}. ${fmt(c.remainingPairs)} remaining across ${qty(c.remainingGroups, 'group')}.`;
        } else if (ok) {
          line = groupLine(c, resumed);
        } else if (c) {
          line = count(c.candidateGroupsTotal) ? 'Review count unknown.' : 'Eligible group count and review count unknown.';
        } else {
          line = 'Coverage unknown.';
        }
      }
      if (count(c?.scannedFiles) && !hasRunningCov) meta.push(`${qty(c.scannedFiles, 'file')} scanned`);
      if (!isComplete && count(findings)) meta.push(findingsText(findings, resumed));
      if (elapsed) meta.push(elapsed);
      if (resumed) meta.push('Continued review');

      groups.push({
        title: 'Groups',
        rows: [
          countRow('Eligible groups', c?.candidateGroupsTotal),
          countRow('Already handled', c?.handledGroups),
          countRow(resumed ? 'Selected' : 'Selected this run', c?.includedGroups),
          countRow(resumed ? 'Reviewed (including saved)' : 'Reviewed this run', c?.reviewedGroups),
          countRow('Remaining', c?.remainingGroups),
        ],
      });
      const pairRows = [
        countRow('Submitted this run', c?.submittedPairs),
        countRow(resumed ? 'Reviewed (including saved)' : 'Reviewed', c?.reviewedPairs),
        countRow('Remaining', c?.remainingPairs),
      ];
      if (invalid > 0) pairRows.push(['Invalid outputs', fmt(invalid), false]);
      if (!isActive && acct.interrupted > 0) pairRows.push(['Interrupted', fmt(acct.interrupted), false]);
      if (!isActive && count(acct.neverSubmitted) && (acct.neverSubmitted > 0 || isComplete)) {
        pairRows.push(['Never submitted', fmt(acct.neverSubmitted), false]);
      }
      if (!isActive && !count(findings)) {
        pairRows.push([resumed ? 'Findings in continued audit' : 'Findings in this run', 'Unknown', true]);
      }
      groups.push({ title: 'Pairs', rows: pairRows });

      const skippedObj = c && isObj(c.skipped) ? c.skipped : null;
      const skippedEntries = skippedObj ? Object.entries(skippedObj).filter(([, n]) => count(n) && n > 0) : null;
      if (!skippedEntries) {
        groups.push({ title: 'File exclusions', rows: [['Excluded files', 'Unknown', true]] });
      } else if (!skippedEntries.length) {
        groups.push({ title: 'File exclusions', rows: [['Excluded files', '0', false]] });
      } else {
        groups.push({
          title: 'File exclusions',
          rows: skippedEntries.map(([k, n]) => [skipName(skippedLabel, k, n, opts.cap), fmt(n), false]),
        });
      }
    }

    for (const reason of new Set([r?.partialReason, r?.reason, c?.incompleteReason])) {
      if (reason) causes.push(reason.replace(/ Start the audit again to review them\.$/, ''));
    }
    if (invalid > 0) causes.push(`${qty(invalid, 'invalid output')}.`);
    if (!isActive && acct.interrupted > 0) causes.push(`${fmt(acct.interrupted)} interrupted.`);
    if (!isActive && count(acct.neverSubmitted) && acct.neverSubmitted > 0) causes.push(`${fmt(acct.neverSubmitted)} never submitted.`);
    if (!isActive && acct.otherUnjudged > 0) causes.push(`${fmt(acct.otherUnjudged)} other unjudged.`);
    if (r?.awaitingResults && !r?.previous) causes.push('Waiting for saved results and checkpoint status.');
    const action = nextActionText(r, c);
    return { heading, line, meta, causes, action, groups, showChip: isPattern && !isActive };
  }

  function describe(r, c, skippedLabel, opts = {}) {
    const model = summarize(r, c, skippedLabel, opts);
    return [
      sentence(model.heading),
      sentence(model.line),
      ...model.meta.map(sentence),
      ...model.causes.map(sentence),
      sentence(model.action),
    ].filter(Boolean).join(' ');
  }

  function summary(S, r, c, x, skippedLabel, opts = {}) {
    const { h, chip, text } = S.ctx;
    const repo = text.repoOf(x);
    const model = summarize(r, c, skippedLabel, { ...opts, dur: S.ctx.dur, cap: S.ctx.cap });
    const box = h('div', 'audit-coverage');
    box.setAttribute('role', 'status');
    box.dataset.key = 'coverage';

    const head = h('div', 'audit-coverage-head');
    if (model.showChip) head.append(chip(...stateOf(r, c)));
    head.append(h('strong', 'audit-coverage-title', model.heading));
    box.append(head);

    if (model.line) box.append(text.fill(h('p', 'audit-coverage-line'), model.line, repo, new Set(), 'notes'));
    if (model.meta.length || active(r) || (!active(r) && isObj(r?.cost))) {
      const meta = h('div', 'audit-coverage-meta');
      model.meta.forEach((m, i) => {
        if (i) meta.append(h('span', 'audit-coverage-sep', '·'));
        meta.append(text.fill(h('span'), m, repo, new Set(), 'notes'));
      });
      if (!active(r) && isObj(r?.cost)) {
        if (model.meta.length) meta.append(h('span', 'audit-coverage-sep', '·'));
        meta.append(...modelCostEls(S.ctx, r, repo));
      }
      if (active(r)) meta.append(h('span', 'audit-age'));
      box.append(meta);
    }
    model.causes.forEach((msg) => box.append(text.fill(h('p', 'audit-coverage-cause'), msg, repo, new Set(), 'notes')));
    if (model.action) box.append(text.fill(h('p', 'audit-coverage-action'), model.action, repo, new Set(), 'notes'));

    if (model.groups.length) {
      const det = h('details', 'audit-coverage-details');
      det.dataset.key = 'coverage-details';
      const sum = h('summary', null, 'Review details');
      const grid = h('div', 'audit-coverage-groups');
      model.groups.forEach((g) => {
        const sec = h('div', 'audit-coverage-group');
        sec.append(h('h5', 'audit-coverage-group-title', g.title));
        const dl = h('dl', 'audit-coverage-rows');
        g.rows.forEach(([label, value, unknown]) => {
          const row = h('div', 'audit-coverage-row');
          row.append(h('dt', null, label), h('dd', unknown ? 'is-unknown' : null, value));
          dl.append(row);
        });
        sec.append(dl);
        grid.append(sec);
      });
      det.append(sum, grid);
      box.append(det);
    }
    return box;
  }

  function runningBoxEl(inst, run, x, now, { runningSteps, runState, shaBadge }) {
    const { S, h } = inst.deps;
    const box = h('section', 'sh-chk sh-ssot-running'), head = h('div', 'sh-chk-head');
    box.dataset.key = 'running';
    const t0 = S.ctx.parse(run.start || run.asked);
    const t1 = S.ctx.parse(run.end);
    const st = inst.progress?.error?.() ? ['Status unavailable', 'warn'] : runState(inst, run) || ['Running', 'info'];
    head.append(h('h4', 'sh-sub', 'Audit progress'), S.ctx.chip(st[0], st[1]));
    if (t0 !== null) {
      const endMs = t1 !== null && t1 >= t0 ? t1 : null;
      const dur = h('span', 'audit-duration', S.ctx.text.clockTook(Math.max(0, (endMs ?? now) - t0) / 1000));
      dur.dataset.start = t0;
      if (endMs !== null) dur.dataset.end = endMs;
      head.append(dur);
    }
    const badge = shaBadge(inst, run.commit, x.repoUrl);
    if (badge) head.append(badge);
    head.append(...modelCostEls(S.ctx, run, x.repo));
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

  return { active, knownState, progressKey, costKey, costStale, costDisplay, modelCostEls, accounting, outstanding, nextActionText, isNewer, runTime, sentence, stale, stateOf, describe, summary, continueButton, runningBoxEl, resumable, waveProgress, showsPairs };
});
